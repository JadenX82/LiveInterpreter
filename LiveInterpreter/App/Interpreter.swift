import AVFoundation
import Combine
import Foundation
import Speech
import Translation

enum InterpreterError: LocalizedError {
    case speechNotAuthorized
    case translationNotInstalled(String)   // 语言对标题，如「英语 → 中文」
    case translationUnsupported(String)

    var errorDescription: String? {
        switch self {
        case .speechNotAuthorized:
            return "未获得语音识别权限，请到系统设置里允许“耳译AI”使用语音识别。"
        case .translationNotInstalled(let pair):
            return "\(pair) 语言包尚未安装，请先在「语言」页下载“\(pair)”语言包。"
        case .translationUnsupported(let pair):
            return "当前系统不支持\(pair)的翻译。"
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
    private static let directionKey = "interpreter.translationDirection"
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

    /// 翻译方向：外译中（默认）/ 中译外。切换后持久化。
    @Published var direction: TranslationDirection {
        didSet {
            guard direction != oldValue else { return }
            UserDefaults.standard.set(direction.rawValue, forKey: Self.directionKey)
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
    private let widgets = WidgetSnapshotPublisher()
    let diagnostics = DiagnosticsStore()

    private var translator: TranslationEngine?
    private var engine: TranscriptionEngine?
    private var pipelineTask: Task<Void, Never>?
    private var sentenceContinuation: AsyncStream<PendingSentence>.Continuation?
    /// 累积尚未翻译的 final 片段，合并被断句切碎的短句，提升翻译准确率。
    private var pendingFinalText = ""
    private var flushTask: Task<Void, Never>?
    /// 翻译上下文窗口：最近 K 句「原文」，用于拼接重译提升跨句连贯性（代词 / 省略句）。
    private var contextWindow: [String] = []
    /// 上次定稿句子的时间戳，用于「停顿清空」判断。
    private var lastContextFinalizedAt: Date?

    // MARK: 上下文窗口调优参数（阶段二）
    /// 上下文窗口大小：保留最近 K 句上文。
    private static let contextWindowSize = 2
    /// 停顿清空阈值：相邻两句定稿间隔超过该秒数即清空窗口，避免跨主题串上下文。
    private static let contextGapResetSeconds: TimeInterval = 5
    /// 拼接翻译的输入长度上限：超过后只保留最近 1 句上文，控制单次翻译文本量与切分风险。
    private static let contextMaxInputLength = 500
    /// 句末标点集（切分当前句译文用）。
    private static let sentenceEnders: Set<Character> = ["。", "！", "？", ".", "!", "?", "…", "；", ";"]
    /// 心跳任务：每分钟刷新一次小组件的时间戳，避免长时间静音被误判为“已结束”。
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

    /// 当前语言对（源语言，目标语言）。
    var sourceTargetPair: (source: SourceLanguage, target: SourceLanguage) {
        switch direction {
        case .toChinese: return (sourceLanguage, .chinese)
        case .fromChinese: return (.chinese, sourceLanguage)
        }
    }

    /// 当前语言对标题，例如「英语 → 中文」/「中文 → 英语」。
    var currentPairTitle: String {
        let pair = sourceTargetPair
        return pair.source.pairTitle(to: pair.target)
    }

    /// 按方向设置译文播报语言（决定音色）。
    private func applySpokenLanguage() {
        player.outputLanguage = direction.spokenLanguage
    }

    init() {
        let savedLanguage = UserDefaults.standard.string(forKey: Self.sourceLanguageKey)
            .flatMap(SourceLanguage.init(rawValue:)) ?? .english
        let savedDirection = UserDefaults.standard.string(forKey: Self.directionKey)
            .flatMap(TranslationDirection.init(rawValue:)) ?? .toChinese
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
        self.direction = savedDirection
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

    }

    // MARK: - 生命周期

    func start() async {
        guard !isBusy else { return }
        status = .preparing
        errorMessage = nil
        liveSource = ""
        clearContext()

        let pair = sourceTargetPair
        do {
            try await ensureSpeechAuthorization()
            try await ensureTranslationAvailable()

            // 按方向建立转写与翻译引擎：外译中 = 外语 → 中文；中译外 = 中文 → 外语。
            let transcription = try await TranscriptionEngine.make(source: pair.source)
            transcription.onResult = { [weak self] text, isFinal in
                Task { @MainActor [weak self] in
                    self?.handleTranscript(text, isFinal: isFinal)
                }
            }
            try await transcription.prepare()
            engine = transcription
            translator = TranslationEngine(source: pair.source, target: pair.target)
            applySpokenLanguage()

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
        clearContext()
        widgets.setPhase(.paused)
    }

    func resume() async {
        guard status == .paused else { return }
        status = .listening
        widgets.setPhase(.running)
    }

    func stop() async {
        // 先置空闲，让翻译队列里尚未完成的句子在 translateAndSpeak 的 guard 处被拦截，
        // 避免 cleanup 清空字幕之后又有译文写回小组件、造成「已结束却残留字幕」。
        status = .idle
        await cleanup()
    }

    // MARK: - 采集回调

    private func captureDidStart() async {
        guard status == .preparing else { return }
        status = .listening
        // 采集真正开始后再启动后台保活，保证切后台后播报与采集都不被系统中断。
        keepAlive.start()
        widgets.start(language: sourceTargetPair.source.displayName)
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
        widgets.touch()
    }

    private func captureDidStop(_ error: Error?) async {
        guard status == .preparing || status == .listening || status == .paused else { return }
        // 先置状态，拦截翻译队列里尚未完成句子的后续写回（与 stop() 同理），
        // 避免 cleanup 清空字幕之后又有译文写回小组件。
        if let error {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
        } else {
            status = .idle
        }
        await cleanup()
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
        if isFinal {
            enqueueFinal(text)
        }
    }

    /// 合并窗口：等待相邻 final 片段合并的时长（毫秒）。
    /// 系统端点检测有时把一句完整的话切成多个 final 片段，这个窗口让它们重新拼回完整句，
    /// 减少“碎句”导致的翻译割裂。比旧值（350ms）更长，能兜住正常语速下的句中停顿。
    private static let mergeWindowMilliseconds: UInt64 = 650

    /// 触发立即 flush 的句长阈值（中英感知的“字 / 词”数），达到后即使没有句末标点也不再等，
    /// 避免句子无限累积、播报越拖越晚。
    private static let flushLengthThreshold = 20

    /// 把 final 文本并入待翻译缓冲：句末标点或足够长的句子立即翻译，短碎句等一个合并窗口。
    /// 合并后句子更完整、上下文更足，翻译准确率更高、播报更连贯。
    private func enqueueFinal(_ text: String) {
        let merged: String
        if pendingFinalText.isEmpty {
            merged = text
        } else {
            merged = Self.mergeText(pendingFinalText, text)
        }
        pendingFinalText = merged

        flushTask?.cancel()
        if Self.hasSentenceEnding(text) || Self.perceivedLength(merged) >= Self.flushLengthThreshold {
            flushFinal()
        } else {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Self.mergeWindowMilliseconds))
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

    /// 合并两个 final 片段：先做重复 / 重叠去重，再在拉丁字母 / 数字之间补空格（英文等空格分词语言），
    /// 中文 / 日文 / 韩文直接拼接，避免 “Hello” + “world” 变成 “Helloworld”。
    private static func mergeText(_ lhs: String, _ rhs: String) -> String {
        // 去重：端点检测偶尔会把同一段话重发（lhs 是 rhs 的前缀、或 rhs 是 lhs 的重复）。
        if lhs == rhs { return lhs }
        if rhs.hasPrefix(lhs) { return rhs }
        if lhs.hasSuffix(rhs) { return lhs }

        guard let last = lhs.last, let first = rhs.first else { return lhs + rhs }
        if isAsciiAlphaNumeric(last), isAsciiAlphaNumeric(first) {
            return lhs + " " + rhs
        }
        return lhs + rhs
    }

    /// 中英感知的“句长”：中文 / 日文 / 韩文等无空格语言按字数，英文等按单词数，
    /// 让 flush 阈值对各类语言语义一致（一个字 ≈ 一个词的信息量）。
    private static func perceivedLength(_ text: String) -> Int {
        if containsCJK(text) {
            return text.count
        }
        return text.split(whereSeparator: { $0.isWhitespace }).count
    }

    /// 是否包含中日韩文字（用于判断按字数还是按单词数计长）。
    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            return (0x4E00...0x9FFF).contains(value)      // 汉字
                || (0x3040...0x30FF).contains(value)      // 平假名 / 片假名
                || (0xAC00...0xD7AF).contains(value)      // 谚文
        }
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
        // 停顿超过阈值：清空上下文窗口，新主题第一句走单句翻译，避免跨主题串上下文。
        if let last = lastContextFinalizedAt,
           sentence.finalizedAt.timeIntervalSince(last) > Self.contextGapResetSeconds {
            contextWindow.removeAll()
        }
        do {
            // 带上下文窗口的翻译：拼接最近 K 句上文 + 当前句整体翻译，再切出当前句译文。
            let translation = try await translateWithContext(sentence.text, engine: translator)
            guard !translation.isEmpty, status == .listening else {
                diagnostics.noteDrop()
                return
            }

            // 翻译成功后再把当前句推入上下文窗口，供下一句使用；记录定稿时刻用于停顿判断。
            appendContext(sentence.text)
            lastContextFinalizedAt = sentence.finalizedAt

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

            // 按句更新桌面小组件。
            widgets.append(source: sentence.text, translation: translation)
            player.speak(translation, id: traceID)
        } catch {
            diagnostics.noteDrop()
            errorMessage = "翻译失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 翻译上下文窗口

    /// 带上下文窗口的翻译：把最近 K 句上文 + 当前句拼成整块文本翻译，让翻译器在句间建立上下文，
    /// 再按「换行 → 句末标点 → 回退」三级切出当前句译文。上文译文只陪跑，不播报、不显示。
    private func translateWithContext(_ text: String, engine: TranslationEngine) async throws -> String {
        let joined = (contextWindow + [text]).joined(separator: "\n")
        // 拼接总长超限时只保留最近 1 句上文，控制单次翻译文本量、降低延迟与切分风险。
        let segments = joined.count > Self.contextMaxInputLength
            ? Array(contextWindow.suffix(1))
            : contextWindow

        guard !segments.isEmpty else {
            // 无上文（窗口为空）时直接单句翻译，无需拼接。
            return try await engine.translate(text)
        }

        let contextInput = (segments + [text]).joined(separator: "\n")
        let full = try await engine.translate(contextInput)

        if let current = Self.extractCurrentSegment(full, originalText: text, expectedSegments: segments.count + 1) {
            diagnostics.noteContextHit()
            return current
        }

        // 切分失败：回退单句翻译，保证不劣化。
        diagnostics.noteContextFallback()
        return try await engine.translate(text)
    }

    /// 从整块译文中切出「当前句」的译文。
    /// 一级按换行切（段数需与输入段数一致）；二级按句末标点切取最后一句；
    /// 结果疑似含上文残留（远长于原文）时返回 nil，交由调用方回退。
    private static func extractCurrentSegment(
        _ translated: String,
        originalText: String,
        expectedSegments: Int
    ) -> String? {
        let trimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var candidate: String?

        // 一级：按换行切，段数与输入一致时取最后一段。
        let lines = trimmed
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if lines.count == expectedSegments {
            candidate = lines.last
        }

        // 二级：按句末标点切，取最后一个非空句。
        if candidate == nil {
            candidate = splitSentences(trimmed).last
        }

        guard let result = candidate, !result.isEmpty else { return nil }

        // 长度校验：切出的当前句译文不应远长于原文（避免把上文译文也切进来）。
        if result.count > max(originalText.count * 3, 30) {
            return nil
        }
        return result
    }

    /// 按句末标点把文本切成句子（中文 / 英文 / 日文 / 韩文通用）。
    private static func splitSentences(_ text: String) -> [String] {
        // 英文省略号 "..." 视作一个省略号，避免被拆成三个空句。
        let normalized = text.replacingOccurrences(of: "...", with: "…")
        var sentences: [String] = []
        var current = ""
        for ch in normalized {
            current.append(ch)
            if sentenceEnders.contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { sentences.append(trimmed) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences
    }

    /// 把当前句推入上下文窗口（FIFO，超出窗口大小则移除最旧的）。
    private func appendContext(_ text: String) {
        contextWindow.append(text)
        if contextWindow.count > Self.contextWindowSize {
            contextWindow.removeFirst(contextWindow.count - Self.contextWindowSize)
        }
    }

    /// 清空上下文窗口（暂停 / 停止后调用，避免跨主题串上下文）。
    private func clearContext() {
        contextWindow.removeAll()
        lastContextFinalizedAt = nil
    }

    // MARK: - 控制

    private func cleanup() async {
        stopHeartbeat()
        flushPendingFinal()
        clearContext()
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

        liveSource = ""
        // 清空 App 内实时字幕：结束 / 失败后首页「实时字幕」卡片应回到空态，
        // 不能残留上一次同传的译文（小组件快照已在 setPhase 里清空，这里补 App 内这一份）。
        lines.removeAll()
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

    private func ensureTranslationAvailable() async throws {
        let pair = sourceTargetPair
        let pairTitle = pair.source.pairTitle(to: pair.target)
        let status = await LanguageAvailability().status(
            from: pair.source.translationLanguage,
            to: pair.target.translationLanguage
        )
        switch status {
        case .installed:
            return
        case .supported:
            throw InterpreterError.translationNotInstalled(pairTitle)
        case .unsupported:
            throw InterpreterError.translationUnsupported(pairTitle)
        @unknown default:
            throw InterpreterError.translationUnsupported(pairTitle)
        }
    }

}
