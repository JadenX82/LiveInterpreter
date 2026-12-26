import AVFoundation
import Combine
import Foundation
import Speech
import Translation

enum InterpreterError: LocalizedError {
    case speechNotAuthorized
    case translationNotInstalled(SourceLanguage)
    case translationUnsupported(SourceLanguage)

    var errorDescription: String? {
        switch self {
        case .speechNotAuthorized:
            return "未获得语音识别权限，请到系统设置里允许“耳译AI”使用语音识别。"
        case .translationNotInstalled(let language):
            return "\(language.pairTitle) 语言包尚未安装，请先在「语言」页下载“\(language.pairTitle)”语言包。"
        case .translationUnsupported(let language):
            return "当前系统不支持\(language.pairTitle)的翻译。"
        }
    }
}

/// 编排层：采集 → 转写 → 翻译 → 实时活动 → 播报（压低原声）。
@MainActor
final class Interpreter: ObservableObject {
    enum Status: Equatable {
        case idle
        case preparing
        case listening
        case paused
        case failed(String)
    }

    struct Line: Identifiable, Equatable {
        let id = UUID()
        let source: String
        let translation: String

        init(source: String, translation: String) {
            self.source = source
            self.translation = translation
        }
    }

    /// 已定稿、等待翻译的句子；记录定稿时刻，用于诊断端到端延迟。
    private struct PendingSentence: Sendable {
        let text: String
        let finalizedAt: Date
    }

    private static let sourceLanguageKey = "interpreter.sourceLanguage"
    private static let voiceStyleKey = "interpreter.voiceStyle"
    private static let speechRateKey = "interpreter.speechRate"
    private static let englishAccentKey = "interpreter.englishAccent"

    @Published private(set) var status: Status = .idle
    @Published private(set) var lines: [Line] = []
    @Published private(set) var liveSource = ""
    @Published var errorMessage: String?

    /// 源语言：英语 / 日语 / 韩语，译文固定为简体中文。切换后持久化。
    @Published var sourceLanguage: SourceLanguage {
        didSet {
            guard sourceLanguage != oldValue else { return }
            UserDefaults.standard.set(sourceLanguage.rawValue, forKey: Self.sourceLanguageKey)
        }
    }

    /// 译文播报音色。切换后保存并立即作用于后续播报。
    @Published var voiceStyle: SpeechVoiceStyle {
        didSet {
            guard voiceStyle != oldValue else { return }
            UserDefaults.standard.set(voiceStyle.rawValue, forKey: Self.voiceStyleKey)
            player.style = voiceStyle
            NeuralVoiceEngine.shared.warmUp(style: voiceStyle)
        }
    }

    /// 播报语速档位（X0.8 / X1.0 / X1.25 / X1.5）。切换后保存并立即作用于后续播报。
    @Published var speechRate: SpeechRatePreset {
        didSet {
            guard speechRate != oldValue else { return }
            UserDefaults.standard.set(speechRate.rawValue, forKey: Self.speechRateKey)
            player.ratePreset = speechRate
        }
    }

    /// 英文播报口音（美式 / 英式）。切换后保存；仅影响英文内容的播报。
    @Published var englishAccent: EnglishAccent {
        didSet {
            guard englishAccent != oldValue else { return }
            UserDefaults.standard.set(englishAccent.rawValue, forKey: Self.englishAccentKey)
            player.englishAccent = englishAccent
        }
    }

    private let capture = SystemAudioCapture()
    private let player = SpeechPlayer()
    /// 后台静音保活：同传期间循环播放静音，防止切后台后译文播报无声、进程被挂起。
    private let keepAlive = AudioKeepAlive()
    private let liveActivity = LiveActivityController()
    private let widgets = WidgetSnapshotPublisher()
    let diagnostics = DiagnosticsStore()

    private var translator: TranslationEngine?
    private var engine: TranscriptionEngine?
    private var pipelineTask: Task<Void, Never>?
    private var sentenceContinuation: AsyncStream<PendingSentence>.Continuation?
    /// 累积尚未翻译的 final 片段，合并被断句切碎的短句，提升翻译准确率。
    private var pendingFinalText = ""
    private var flushTask: Task<Void, Never>?
    private var controlObserver: NSObjectProtocol?
    /// 心跳任务：每分钟刷新一次实时活动与小组件的时间戳，避免长时间静音被误判为“已结束”。
    private var heartbeatTask: Task<Void, Never>?
    /// 本次同传是否已经写入过桌面小组件快照；用于只在真正开始后收尾。
    private var widgetSessionActive = false

    var isBusy: Bool {
        switch status {
        case .preparing, .listening, .paused:
            return true
        case .idle, .failed:
            return false
        }
    }

    init() {
        let savedLanguage = UserDefaults.standard.string(forKey: Self.sourceLanguageKey)
            .flatMap(SourceLanguage.init(rawValue:)) ?? .english
        let savedVoice = SpeechVoiceStyle.resolveSaved(
            UserDefaults.standard.string(forKey: Self.voiceStyleKey)
        )
        let savedRate = SpeechRatePreset.resolveSaved(
            UserDefaults.standard.string(forKey: Self.speechRateKey)
        )
        let savedAccent = EnglishAccent.resolveSaved(
            UserDefaults.standard.string(forKey: Self.englishAccentKey)
        )

        self.sourceLanguage = savedLanguage
        self.voiceStyle = savedVoice
        self.speechRate = savedRate
        self.englishAccent = savedAccent
        self.player.style = savedVoice
        self.player.ratePreset = savedRate
        self.player.englishAccent = savedAccent

        // 后台预热系统中文语音列表，避免首播 / 首次打开音色页时卡顿。
        DispatchQueue.global(qos: .utility).async {
            VoiceCatalog.warmUp()
        }
        // 提前加载当前音色的离线神经网络模型，缩短第一句译文的等待。
        NeuralVoiceEngine.shared.warmUp(style: savedVoice)

        player.onStart = { [weak self] id in
            self?.diagnostics.markSpoken(id)
        }
        player.onFinish = { [weak self] id in
            self?.diagnostics.markFinished(id)
        }
        player.onDrop = { [weak self] id in
            self?.diagnostics.markDropped(id)
        }

        // 灵动岛 / 锁屏按钮（LiveActivityIntent）会 post 这条通知。
        controlObserver = NotificationCenter.default.addObserver(
            forName: .interpreterControl,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?["command"] as? String,
                  let command = InterpreterCommand(rawValue: raw)
            else { return }
            Task { @MainActor [weak self] in
                await self?.handle(command)
            }
        }
    }

    deinit {
        if let controlObserver {
            NotificationCenter.default.removeObserver(controlObserver)
        }
    }

    // MARK: - 生命周期

    func start() async {
        guard !isBusy else { return }
        status = .preparing
        errorMessage = nil
        liveSource = ""

        let language = sourceLanguage
        do {
            try await ensureSpeechAuthorization()
            try await ensureTranslationAvailable(for: language)

            // 建立单语言转写与翻译引擎（译文固定为简体中文）。
            let transcription = try await TranscriptionEngine.make(source: language)
            transcription.onResult = { [weak self] text, isFinal in
                Task { @MainActor [weak self] in
                    self?.handleTranscript(text, isFinal: isFinal)
                }
            }
            try await transcription.prepare()
            engine = transcription
            translator = TranslationEngine(source: language)

            // 已定稿的句子按顺序进入翻译队列（AsyncStream 保证 FIFO）。
            let (stream, continuation) = AsyncStream.makeStream(of: PendingSentence.self)
            sentenceContinuation = continuation
            pipelineTask = Task { [weak self] in
                for await sentence in stream {
                    await self?.translateAndSpeak(sentence)
                }
            }

            // 播报译文时压低其他 App；仅在本 App 真正发声时生效。
            try player.activateSession()

            capture.onBuffer = { buffer in
                transcription.append(buffer)
            }
            capture.onStarted = { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.captureDidStart()
                }
            }
            capture.onStopped = { [weak self] error in
                Task { @MainActor [weak self] in
                    await self?.captureDidStop(error)
                }
            }

            // 弹出系统共享面板；用户确认“整个屏幕”后才真正开始采集。
            capture.presentPicker()
        } catch {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
            await cleanup()
        }
    }

    func pause() async {
        guard status == .listening else { return }
        player.stop()
        status = .paused
        liveSource = ""
        flushPendingFinal()
        await liveActivity.setPaused(true)
        widgets.setPhase(.paused)
    }

    func resume() async {
        guard status == .paused else { return }
        status = .listening
        await liveActivity.setPaused(false)
        widgets.setPhase(.running)
    }

    func stop() async {
        await cleanup()
        status = .idle
    }

    // MARK: - 采集回调

    private func captureDidStart() async {
        guard status == .preparing else { return }
        status = .listening
        // 采集真正开始后再启动后台保活，保证切后台后播报与采集都不被系统中断。
        keepAlive.start()
        await liveActivity.start(sourceLanguage: sourceLanguage.rawValue)
        widgets.start(language: sourceLanguage.displayName)
        widgetSessionActive = true
        startHeartbeat()
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                await self?.heartbeat()
            }
        }
    }

    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    /// 同传进行中或暂停时每分钟刷新一次时间戳；App 失联后时间戳停更，小组件据此回落为「已结束」。
    private func heartbeat() async {
        guard isBusy else { return }
        await liveActivity.refresh()
        widgets.touch()
    }

    private func captureDidStop(_ error: Error?) async {
        guard status == .preparing || status == .listening || status == .paused else { return }
        await cleanup()
        if let error {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
        } else {
            status = .idle
        }
    }

    // MARK: - 转写 → 翻译 → 播报

    private func handleTranscript(_ raw: String, isFinal: Bool) {
        // 暂停 / 失败 / 空闲时不再刷新实时字幕，避免界面和状态对不上。
        switch status {
        case .preparing, .listening:
            break
        case .idle, .paused, .failed:
            return
        }

        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        liveSource = text
        // 实时原文推送到灵动岛：译文翻译完成前就逐句滚动，灵动岛是真正的实时字幕通道。
        Task { await liveActivity.updateSource(text) }
        if isFinal {
            enqueueFinal(text)
        }
    }

    /// 把 final 文本并入待翻译缓冲：句末标点或足够长的句子立即翻译，短碎句等一个极短的合并窗口。
    /// 系统断句有时会把一句完整的话切成多个 final 片段，逐段翻译会缺上下文、也不够连贯；
    /// 合并后既能提高翻译准确率，也减少翻译请求积压带来的延迟。
    private func enqueueFinal(_ text: String) {
        let merged: String
        if pendingFinalText.isEmpty {
            merged = text
        } else {
            merged = Self.mergeText(pendingFinalText, text)
        }
        pendingFinalText = merged

        flushTask?.cancel()
        if Self.hasSentenceEnding(text) || merged.count >= 40 {
            flushFinal()
        } else {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                self?.flushFinal()
            }
        }
    }

    private func flushFinal() {
        flushTask?.cancel()
        flushTask = nil
        let text = pendingFinalText.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingFinalText = ""
        guard !text.isEmpty else { return }
        sentenceContinuation?.yield(
            PendingSentence(text: text, finalizedAt: Date())
        )
    }

    /// 丢弃尚未定稿翻译的 final 片段（暂停 / 结束时调用，避免旧句残留到下一次）。
    private func flushPendingFinal() {
        flushTask?.cancel()
        flushTask = nil
        pendingFinalText = ""
    }

    /// 是否以句末标点结尾（中文 / 英文 / 日文 / 韩文通用）。
    private static func hasSentenceEnding(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return "。！？.!?…；;".contains(last)
    }

    /// 合并两个 final 片段：拉丁字母 / 数字之间补空格（英文等空格分词语言），
    /// 中文 / 日文 / 韩文直接拼接，避免 “Hello” + “world” 变成 “Helloworld”。
    private static func mergeText(_ lhs: String, _ rhs: String) -> String {
        guard let last = lhs.last, let first = rhs.first else { return lhs + rhs }
        if isAsciiAlphaNumeric(last), isAsciiAlphaNumeric(first) {
            return lhs + " " + rhs
        }
        return lhs + rhs
    }

    private static func isAsciiAlphaNumeric(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first
        else { return false }
        let value = scalar.value
        return (0x30...0x39).contains(value)      // 0-9
            || (0x41...0x5A).contains(value)      // A-Z
            || (0x61...0x7A).contains(value)      // a-z
    }

    private func translateAndSpeak(_ sentence: PendingSentence) async {
        guard status == .listening, let translator else {
            diagnostics.noteDrop()
            return
        }
        do {
            let translation = try await translator.translate(sentence.text)
            guard !translation.isEmpty, status == .listening else {
                diagnostics.noteDrop()
                return
            }

            let translatedAt = Date()
            lines.append(Line(source: sentence.text, translation: translation))
            if lines.count > 60 {
                lines.removeFirst(lines.count - 60)
            }

            let traceID = diagnostics.record(
                source: sentence.text,
                translation: translation,
                finalizedAt: sentence.finalizedAt,
                translatedAt: translatedAt
            )

            // 按句更新实时活动与桌面小组件。
            await liveActivity.update(source: sentence.text, translation: translation)
            widgets.append(source: sentence.text, translation: translation)
            player.speak(translation, id: traceID)
        } catch {
            diagnostics.noteDrop()
            errorMessage = "翻译失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 控制

    private func handle(_ command: InterpreterCommand) async {
        switch command {
        case .pause:
            await pause()
        case .resume:
            await resume()
        case .stop:
            await stop()
        }
    }

    private func cleanup() async {
        stopHeartbeat()
        flushPendingFinal()
        // 先摘掉回调，避免停止采集时再次触发 onStopped 形成递归。
        capture.onBuffer = nil
        capture.onStarted = nil
        capture.onStopped = nil
        await capture.stop()
        capture.flushPendingAudio()

        sentenceContinuation?.finish()
        sentenceContinuation = nil
        pipelineTask?.cancel()
        pipelineTask = nil

        await engine?.finish()
        engine = nil
        translator = nil

        player.stop()
        player.deactivateSession()
        keepAlive.stop()
        await liveActivity.end()

        liveSource = ""
        if widgetSessionActive {
            widgetSessionActive = false
            widgets.setPhase(.finished)
        }
    }

    // MARK: - 前置检查

    private func ensureSpeechAuthorization() async throws {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return }

        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard granted == .authorized else {
            throw InterpreterError.speechNotAuthorized
        }
    }

    private func ensureTranslationAvailable(for language: SourceLanguage) async throws {
        let status = await LanguageAvailability().status(from: language.translationLanguage, to: TranslationPair.target)
        switch status {
        case .installed:
            return
        case .supported:
            throw InterpreterError.translationNotInstalled(language)
        case .unsupported:
            throw InterpreterError.translationUnsupported(language)
        @unknown default:
            throw InterpreterError.translationUnsupported(language)
        }
    }

}
