import AVFoundation
import Combine
import Foundation
import Speech
import Translation

enum InterpreterError: LocalizedError {
    case speechNotAuthorized
    case translationNotInstalled(SourceLanguage)
    case translationUnsupported(SourceLanguage)
    case autoTranslationNotInstalled(String)

    var errorDescription: String? {
        switch self {
        case .speechNotAuthorized:
            return "未获得语音识别权限，请到系统设置里允许“耳译AI”使用语音识别。"
        case .translationNotInstalled(let language):
            return "\(language.pairTitle) 语言包尚未安装，请先在「语言」页下载“\(language.pairTitle)”语言包。"
        case .translationUnsupported(let language):
            return "当前系统不支持\(language.pairTitle)的翻译。"
        case .autoTranslationNotInstalled(let name):
            return "自动识别需要英、日、韩 → 中文 的语言包，其中「\(name)」尚未安装，请先到「语言」页下载。"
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

    /// 已定稿、等待翻译的句子；记录定稿时刻与检测语言（自动识别模式按语言决定翻译方向）。
    private struct PendingSentence: Sendable {
        let text: String
        let finalizedAt: Date
        let language: ConversationLanguage
    }

    private static let sourceLanguageKey = "interpreter.sourceLanguage"
    private static let autoDetectSourceKey = "interpreter.autoDetectSource"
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

    /// 自动识别源语言：开启后自动检测中 / 英 / 日 / 韩，外语译成中文、中文直接透传；
    /// 关闭后使用 `sourceLanguage` 手动指定。切换后持久化。
    @Published var autoDetectSource: Bool {
        didSet {
            guard autoDetectSource != oldValue else { return }
            UserDefaults.standard.set(autoDetectSource, forKey: Self.autoDetectSourceKey)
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

    /// 播报语速档位（X0.8 / X1.0 / X1.2 / X1.25）。切换后保存并立即作用于后续播报。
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
    private let liveActivity = LiveActivityController()
    private let widgets = WidgetSnapshotPublisher()
    let diagnostics = DiagnosticsStore()

    private var activeTranslator: ActiveTranslator?
    private var activeTranscriber: ActiveTranscriber?
    private var pipelineTask: Task<Void, Never>?
    private var sentenceContinuation: AsyncStream<PendingSentence>.Continuation?
    /// 累积尚未翻译的 final 片段，合并被断句切碎的短句，提升翻译准确率。
    private var pendingFinalText = ""
    /// 当前积压片段所属语言；语言切换时先 flush 旧片段，避免跨语言合并导致翻译方向错误。
    private var pendingFinalLanguage: ConversationLanguage?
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
        let savedAutoDetect = UserDefaults.standard.bool(forKey: Self.autoDetectSourceKey)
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
        self.autoDetectSource = savedAutoDetect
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
        let auto = autoDetectSource
        do {
            try await ensureSpeechAuthorization()
            if auto {
                try await ensureAutoTranslationAvailable()
            } else {
                try await ensureTranslationAvailable(for: language)
            }

            // 建立转写与翻译引擎：自动识别用多语言并行转写，手动用单语言转写。
            let transcriber: ActiveTranscriber
            let translator: ActiveTranslator
            if auto {
                let multi = ConversationTranscriber(
                    languages: [.chinese, .english, .japanese, .korean]
                )
                multi.onUtterance = { [weak self] detected, text in
                    Task { @MainActor [weak self] in
                        self?.handleTranscript(language: detected, text: text, isFinal: true)
                    }
                }
                multi.onPartial = { [weak self] detected, text in
                    Task { @MainActor [weak self] in
                        self?.handleTranscript(language: detected, text: text, isFinal: false)
                    }
                }
                try await multi.prepare()
                transcriber = .auto(multi)
                translator = .auto(AutoDetectTranslationEngine())
            } else {
                let single = try await TranscriptionEngine.make(source: language)
                let fixedLanguage = language.conversationLanguage
                single.onResult = { [weak self] text, isFinal in
                    Task { @MainActor [weak self] in
                        self?.handleTranscript(language: fixedLanguage, text: text, isFinal: isFinal)
                    }
                }
                try await single.prepare()
                transcriber = .manual(single)
                translator = .manual(TranslationEngine(source: language))
            }
            activeTranscriber = transcriber
            activeTranslator = translator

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

            let active = transcriber
            capture.onBuffer = { buffer in
                active.append(buffer)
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
        let languageTag = autoDetectSource ? "auto" : sourceLanguage.rawValue
        let languageName = autoDetectSource ? "自动识别" : sourceLanguage.displayName
        await liveActivity.start(sourceLanguage: languageTag)
        widgets.start(language: languageName)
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

    private func handleTranscript(language: ConversationLanguage, text raw: String, isFinal: Bool) {
        // 暂停 / 失败 / 空闲时不再刷新实时字幕，避免界面和状态对不上。
        switch status {
        case .preparing, .listening:
            break
        case .idle, .paused, .failed:
            return
        }

        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        if isFinal {
            liveSource = text
            enqueueFinal(text, language: language)
        } else if ConversationTranscriber.detectedLanguage(for: text) == language {
            // 实时（非定稿）字幕：用字符特征过滤，避免多语言并行转写时错配语言的
            // transcriber 输出乱码，导致字幕在多种语言间乱跳。
            liveSource = text
        }
    }

    /// 把 final 文本并入待翻译缓冲：句末标点或足够长的句子立即翻译，短碎句等一个极短的合并窗口。
    /// 系统断句有时会把一句完整的话切成多个 final 片段，逐段翻译会缺上下文、也不够连贯；
    /// 合并后既能提高翻译准确率，也减少翻译请求积压带来的延迟。
    private func enqueueFinal(_ text: String, language: ConversationLanguage) {
        // 语言切换时先发出旧语言积压的片段，避免跨语言合并。
        if let pending = pendingFinalLanguage, pending != language, !pendingFinalText.isEmpty {
            flushFinal()
        }
        let merged: String
        if pendingFinalText.isEmpty {
            merged = text
        } else {
            merged = Self.mergeText(pendingFinalText, text)
        }
        pendingFinalText = merged
        pendingFinalLanguage = language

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
        let language = pendingFinalLanguage ?? .english
        pendingFinalText = ""
        pendingFinalLanguage = nil
        guard !text.isEmpty else { return }
        sentenceContinuation?.yield(
            PendingSentence(text: text, finalizedAt: Date(), language: language)
        )
    }

    /// 丢弃尚未定稿翻译的 final 片段（暂停 / 结束时调用，避免旧句残留到下一次）。
    private func flushPendingFinal() {
        flushTask?.cancel()
        flushTask = nil
        pendingFinalText = ""
        pendingFinalLanguage = nil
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
        guard status == .listening, let translator = activeTranslator else {
            diagnostics.noteDrop()
            return
        }
        do {
            let translation = try await translator.translate(sentence.text, from: sentence.language)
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

            // 自动识别下检测为中文时：原文即中文，只显示字幕、不再播报（否则会复读原文）。
            if !sentence.language.isChinese {
                player.speak(translation, id: traceID)
            }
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

        await activeTranscriber?.finish()
        activeTranscriber = nil
        activeTranslator = nil

        player.stop()
        player.deactivateSession()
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

    /// 自动识别模式需要英、日、韩 → 中文 三组语言包都已安装（中文原文无需翻译包）。
    private func ensureAutoTranslationAvailable() async throws {
        let availability = LanguageAvailability()
        for language in [ConversationLanguage.english, .japanese, .korean] {
            let status = await availability.status(
                from: language.translationLanguage,
                to: ConversationLanguage.chinese.translationLanguage
            )
            if status != .installed {
                throw InterpreterError.autoTranslationNotInstalled(language.displayName)
            }
        }
    }

}

// MARK: - 转写 / 翻译引擎封装（顶层声明，避免继承 @MainActor 隔离导致音频线程调用冲突）

/// 转写引擎：手动模式用单语言 `TranscriptionEngine`，自动识别用多语言 `ConversationTranscriber`。
private enum ActiveTranscriber {
    case manual(TranscriptionEngine)
    case auto(ConversationTranscriber)

    func prepare() async throws {
        switch self {
        case .manual(let engine):
            try await engine.prepare()
        case .auto(let transcriber):
            try await transcriber.prepare()
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        switch self {
        case .manual(let engine):
            engine.append(buffer)
        case .auto(let transcriber):
            transcriber.append(buffer)
        }
    }

    func finish() async {
        switch self {
        case .manual(let engine):
            await engine.finish()
        case .auto(let transcriber):
            await transcriber.finish()
        }
    }
}

/// 翻译引擎：手动模式固定源语言，自动识别按检测语言动态选会话、中文透传。
/// 翻译只在主线程编排层调用，因此整体标记 @MainActor，避免与底层 @MainActor 翻译会话跨隔离。
@MainActor
private enum ActiveTranslator {
    case manual(TranslationEngine)
    case auto(AutoDetectTranslationEngine)

    func translate(_ text: String, from language: ConversationLanguage) async throws -> String {
        switch self {
        case .manual(let engine):
            return try await engine.translate(text)
        case .auto(let engine):
            return try await engine.translate(text, from: language)
        }
    }
}
