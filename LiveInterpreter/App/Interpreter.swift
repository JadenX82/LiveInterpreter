import AVFoundation
import Combine
import Foundation
import Speech
import Translation

enum InterpreterError: LocalizedError {
    case speechNotAuthorized
    case translationNotInstalled(String)
    case translationUnsupported(String)

    var errorDescription: String? {
        switch self {
        case .speechNotAuthorized:
            return "未获得语音识别权限，请到系统设置里允许“即听同传”使用语音识别。"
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
        /// 原文 / 译文按当前语速估算的朗读时长（秒），用于逐字字幕与语音同步。
        let sourceDuration: TimeInterval
        let translationDuration: TimeInterval

        init(
            source: String,
            translation: String,
            sourceDuration: TimeInterval,
            translationDuration: TimeInterval
        ) {
            self.source = source
            self.translation = translation
            self.sourceDuration = sourceDuration
            self.translationDuration = translationDuration
        }
    }

    /// 已定稿、等待翻译的句子；记录定稿时刻，用于诊断端到端延迟。
    private struct PendingSentence: Sendable {
        let text: String
        let finalizedAt: Date
    }

    private static let sourceLanguageKey = "interpreter.sourceLanguage"
    private static let directionKey = "interpreter.direction"
    private static let voiceStyleKey = "interpreter.voiceStyle"
    private static let speechRateKey = "interpreter.speechRate"
    private static let englishAccentKey = "interpreter.englishAccent"

    @Published private(set) var status: Status = .idle
    @Published private(set) var lines: [Line] = []
    @Published private(set) var liveSource = ""
    @Published var errorMessage: String?

    /// 所选外语：英语 / 日语 / 韩语 / 粤语。切换后持久化。
    @Published var sourceLanguage: SourceLanguage {
        didSet {
            guard sourceLanguage != oldValue else { return }
            UserDefaults.standard.set(sourceLanguage.rawValue, forKey: Self.sourceLanguageKey)
        }
    }

    /// 翻译方向：正向「外语 → 中文」，反向「中文 → 所选外语」。全局共用，切换后持久化。
    /// 同传进行中不能切换（语言包与引擎在开始时按当前方向建立）。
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
    private let liveActivity = LiveActivityController()
    let diagnostics = DiagnosticsStore()

    private var translator: TranslationEngine?
    /// 预翻译用的第二个翻译会话：在实时原文（volatile）阶段提前翻译，定稿命中时直接复用，缩短播报延迟。
    private var speculativeTranslator: TranslationEngine?
    private var engine: TranscriptionEngine?
    /// 本次同传的译文播报语言（开始时按方向固定，播报时透传给 SpeechPlayer）。
    private var targetSpeechLanguage: SpeechLanguage = .chinese
    private var pipelineTask: Task<Void, Never>?
    private var sentenceContinuation: AsyncStream<PendingSentence>.Continuation?
    /// 累积尚未翻译的 final 片段，合并被断句切碎的短句，提升翻译准确率。
    private var pendingFinalText = ""
    private var flushTask: Task<Void, Never>?
    /// volatile 预翻译状态：串行任务只翻译最新实时原文，缓存按归一化原文匹配。
    private var speculativeTask: Task<Void, Never>?
    private var speculativeSource = ""
    private var speculativeTranslation: String?
    private var speculativeTranslationKey = ""

    /// 同声增量播报：把 volatile 实时原文按“稳定前缀”切成片段，边识别边翻译边播报，不等整句 final。
    /// 字幕仍按整句显示；`partialTranslator` 专用于片段翻译，串行任务保证片段顺序。
    private var partialTranslator: TranslationEngine?
    private var partialTask: Task<Void, Never>?
    private var partialLastVolatile = ""
    private var partialCommittedSource = ""
    private var partialGeneration = 0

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
        let savedDirection = UserDefaults.standard.string(forKey: Self.directionKey)
            .flatMap(TranslationDirection.init(rawValue:)) ?? .foreignToChinese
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

        // 灵动岛 / 锁屏按钮（LiveActivityIntent）触发的控制指令。
        liveActivity.onCommand = { [weak self] command in
            Task { @MainActor [weak self] in
                guard let self, self.liveActivity.isActive else { return }
                switch command {
                case .pause: await self.pause()
                case .resume: await self.resume()
                case .stop: await self.stop()
                }
            }
        }
    }

    // MARK: - 生命周期

    func start() async {
        guard !isBusy else { return }
        status = .preparing
        errorMessage = nil
        liveSource = ""
        resetSpeculativeTranslation()
        resetPartialPlayback()

        let language = sourceLanguage
        let currentDirection = direction
        do {
            try await ensureSpeechAuthorization()
            try await ensureTranslationAvailable(for: language, direction: currentDirection)

            // 按当前方向建转写与翻译引擎：正向 外语→中文，反向 中文→所选外语。
            // fastResults：低延迟模式，实时原文与定稿更早吐出，缩短播报等待（沉浸式同款）。
            let transcription = try await TranscriptionEngine.make(
                speechLocaleIdentifiers: language.sourceSpeechLocaleIdentifierCandidates(direction: currentDirection),
                displayName: language.sourceDisplayName(direction: currentDirection),
                fastResults: true
            )
            transcription.onResult = { [weak self] text, isFinal in
                Task { @MainActor [weak self] in
                    self?.handleTranscript(text, isFinal: isFinal)
                }
            }
            try await transcription.prepare()
            engine = transcription
            translator = TranslationEngine(source: language, direction: currentDirection)
            speculativeTranslator = TranslationEngine(source: language, direction: currentDirection)
            partialTranslator = TranslationEngine(source: language, direction: currentDirection)
            targetSpeechLanguage = SpeechLanguage(direction: currentDirection, foreign: language)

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

            // 采集启动前按尝试切换音频会话配置：其他 App（视频 / 音乐，尤其是先开视频再开同传）正在播放时，
            // 当前音频会话模式可能让 SCStream 启动失败（-3802）。与沉浸式翻译保持一致，
            // 依次尝试 default → spokenAudio → moviePlayback；首轮保留 duck 以便播报时压低原声，
            // 备用尝试改用不带 duck 的混合模式。
            capture.prepareAttempt = { attempt in
                let session = AVAudioSession.sharedInstance()
                let options: AVAudioSession.CategoryOptions = attempt == 0
                    ? [.mixWithOthers, .duckOthers]
                    : [.mixWithOthers]
                let modes: [AVAudioSession.Mode] = [.default, .spokenAudio, .moviePlayback]
                let mode = modes[min(max(attempt, 0), modes.count - 1)]
                do {
                    try session.setCategory(.playback, mode: mode, options: options)
                    try session.setActive(true)
                } catch {
                    // 配置失败不阻断采集，沿用现有会话继续尝试。
                }
            }

            // 弹出系统共享面板；用户确认“整个屏幕”后才真正开始采集。
            capture.presentPicker()
        } catch {
            let message = Self.describe(error)
            errorMessage = message
            status = .failed(message)
            await cleanup()
        }
    }

    func pause() async {
        guard status == .listening else { return }
        player.stop()
        status = .paused
        liveSource = ""
        flushPendingFinal()
        resetSpeculativeTranslation()
        resetPartialPlayback()
        await liveActivity.setPaused(true)
    }

    func resume() async {
        guard status == .paused else { return }
        status = .listening
        await liveActivity.setPaused(false)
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
        // 灵动岛 / 锁屏显示当前状态（同传中 / 已暂停）。
        await liveActivity.start(
            feature: .simultaneous,
            languagePair: sourceLanguage.pairTitle(direction: direction)
        )
    }

    private func captureDidStop(_ error: Error?) async {
        guard status == .preparing || status == .listening || status == .paused else { return }
        await cleanup()
        if let error {
            let message = Self.describe(error)
            errorMessage = message
            status = .failed(message)
        } else {
            status = .idle
        }
    }

    /// 错误文案附带系统域名与错误码，便于排查「无法开始流播放」这类系统框架报错。
    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(error.localizedDescription)（\(nsError.domain) \(nsError.code)）"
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

        // 粤语识别结果可能输出繁体 / 简繁混排，实时字幕统一显示简体中文；
        // 送入翻译的仍是识别原文本（保留繁体/粤语用字，避免粤语→普通话词表失配）。
        liveSource = subtitleSourceText(text)
        if isFinal {
            flushPartialOnFinal(text)
            enqueueFinal(text)
        } else {
            scheduleSpeculativeTranslation(for: text)
            advancePartialPlayback(for: text)
        }
    }

    /// 合并窗口：等待相邻 final 片段合并的时长（毫秒）。
    /// 系统端点检测有时把一句完整的话切成多个 final 片段，这个窗口让它们重新拼回完整句，
    /// 减少“碎句”导致的翻译割裂；配合 volatile 预翻译把合并等待与翻译耗时重叠，窗口从 650ms 收紧到 200ms，
    /// 再收紧到 100ms（句末标点 / 长句仍立即 flush，仅无标点的短碎句等这一小段），尽量缩短定稿到播报的等待。
    private static let mergeWindowMilliseconds: UInt64 = 100

    /// 触发立即 flush 的句长阈值（中英感知的“字 / 词”数），达到后即使没有句末标点也不再等，
    /// 避免句子无限累积、播报越拖越晚。
    private static let flushLengthThreshold = 16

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

    // MARK: - volatile 预翻译（压缩定稿后的等待）

    /// 收到未定稿的实时原文后，在第二个翻译会话里提前翻译当前文本并缓存。
    /// 翻译内容始终来自定稿原文：定稿文本与缓存一致（忽略大小写 / 末尾标点）时直接复用预翻译结果，
    /// 未命中再走正式翻译，因此不改变发给翻译引擎的文本，也不影响准确率。
    private func scheduleSpeculativeTranslation(for text: String) {
        let key = Self.speculationKey(text)
        guard Self.perceivedLength(key) >= 4, key != speculativeTranslationKey else { return }
        speculativeSource = text
        guard speculativeTask == nil else { return }

        speculativeTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.status == .listening, let translator = self.speculativeTranslator else { break }
                let source = self.speculativeSource
                let key = Self.speculationKey(source)
                guard !key.isEmpty, key != self.speculativeTranslationKey else { break }
                do {
                    let translation = try await translator.translate(source)
                    guard !translation.isEmpty else { break }
                    self.speculativeTranslation = translation
                    self.speculativeTranslationKey = key
                } catch {
                    break
                }
                // 翻译期间若又来了新的实时原文，继续追平；否则本轮结束。
                if self.speculativeSource == source { break }
            }
            self?.speculativeTask = nil
        }
    }

    // MARK: - 同声增量播报（不等整句 final，边说边翻译边播）

    /// 片段最小长度（感知字数：中文按字、英文按词）：攒够才切，避免过碎过频的合成/播报。
    private static let partialMinLength = 8
    /// 片段最大长度（感知字数）：没有标点时强制切分的上限，避免一大段迟迟不播。
    private static let partialMaxLength = 22
    /// 可安全切分的标点：在这些标点之后立刻成段，语义更完整。
    private static let partialPunctuation: Set<Character> = [
        "，", "。", "！", "？", "；", "：", "、", "…", ",", ".", "!", "?", ";", ":", "\n"
    ]

    /// volatile 文本推进：取连续两版实时原文的最长公共前缀作为“已稳定”部分，
    /// 在稳定前缀里按标点 / 长度切出片段，送翻译并立即播报，不等整句 final。
    private func advancePartialPlayback(for text: String) {
        let previous = partialLastVolatile
        partialLastVolatile = text
        guard !previous.isEmpty else { return }

        let chars = Array(text)
        let stableCount = Self.commonPrefixCount(previous, text)
        guard stableCount > 0 else { return }
        let stableText = String(chars.prefix(stableCount))

        let committed = partialCommittedSource
        let committedCount: Int
        if stableText.hasPrefix(committed) {
            committedCount = committed.count
        } else {
            // 识别修正了已播前缀：从新文本的公共前缀处重新记录，避免重复播报。
            committedCount = Self.commonPrefixCount(committed, stableText)
            partialCommittedSource = String(stableText.prefix(committedCount))
        }
        guard stableCount > committedCount else { return }

        let pending = String(chars[committedCount..<stableCount])
        guard Self.perceivedLength(pending) >= Self.partialMinLength else { return }

        let cut = Self.partialCutIndex(
            in: chars,
            committedCount: committedCount,
            stableCount: stableCount
        )
        guard cut > committedCount else { return }
        let chunk = String(chars[committedCount..<cut])
        partialCommittedSource = String(chars[..<cut])
        enqueuePartialSpeech(chunk)
    }

    /// 在已稳定区间里选切点：优先标点后（语义完整），否则攒到最大长度强制切（英文尽量切在空格）。
    private static func partialCutIndex(
        in chars: [Character],
        committedCount: Int,
        stableCount: Int
    ) -> Int {
        let text = String(chars[committedCount..<stableCount])
        var punctuationCut = 0
        var index = committedCount
        while index < stableCount {
            if partialPunctuation.contains(chars[index]) {
                let cut = index + 1
                if perceivedLength(String(chars[committedCount..<cut])) >= partialMinLength {
                    punctuationCut = cut
                }
            }
            index += 1
        }
        if punctuationCut > committedCount { return punctuationCut }

        guard perceivedLength(text) >= partialMaxLength else { return committedCount }
        if containsCJK(text) {
            return min(stableCount, committedCount + partialMaxLength)
        }
        if let space = chars[committedCount..<stableCount].lastIndex(of: " "), space > committedCount {
            return space
        }
        return stableCount
    }

    /// final 到来时，把还没播过的剩余原文作为最后一段送翻译播报，并清空本句增量状态。
    private func flushPartialOnFinal(_ text: String) {
        let committed = partialCommittedSource
        let remaining: String
        if committed.isEmpty {
            remaining = text
        } else if text.hasPrefix(committed) {
            remaining = String(text.dropFirst(committed.count))
        } else {
            // 识别修正了已播前缀：从公共前缀之后继续，避免重复播报已播内容。
            let common = Self.commonPrefixCount(committed, text)
            remaining = String(text.dropFirst(common))
        }
        partialLastVolatile = ""
        partialCommittedSource = ""
        enqueuePartialSpeech(remaining)
    }

    /// 片段串行翻译并立即播报（走独立的 partialTranslator，顺序由链式任务保证）。
    private func enqueuePartialSpeech(_ text: String) {
        let chunk = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chunk.isEmpty else { return }
        let generation = partialGeneration
        let previous = partialTask
        partialTask = Task { [weak self] in
            await previous?.value
            guard let self, self.partialGeneration == generation,
                  self.status == .listening, let translator = self.partialTranslator
            else { return }
            guard let translation = try? await translator.translate(chunk),
                  !translation.isEmpty,
                  self.partialGeneration == generation,
                  self.status == .listening
            else { return }
            self.player.speak(translation, language: self.targetSpeechLanguage)
        }
    }

    /// 丢弃在途的增量片段任务并清空本句增量状态（暂停、结束、重新开始时调用）。
    private func resetPartialPlayback() {
        partialGeneration &+= 1
        partialTask?.cancel()
        partialTask = nil
        partialLastVolatile = ""
        partialCommittedSource = ""
    }

    private static func commonPrefixCount(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        let limit = min(left.count, right.count)
        var count = 0
        while count < limit, left[count] == right[count] { count += 1 }
        return count
    }

    /// 优先复用 volatile 阶段的预翻译结果（含仍在进行的预翻译任务），未命中再走正式翻译。
    private func translationFor(_ text: String, using translator: TranslationEngine) async throws -> String {
        let key = Self.speculationKey(text)
        if !key.isEmpty {
            if speculativeTranslationKey == key, let cached = speculativeTranslation {
                return cached
            }
            if speculativeTask != nil, Self.speculationKey(speculativeSource) == key {
                await speculativeTask?.value
                if speculativeTranslationKey == key, let cached = speculativeTranslation {
                    return cached
                }
            }
        }
        return try await translator.translate(text)
    }

    /// 预翻译缓存匹配键：去掉首尾空白与末尾标点、转小写，兼容定稿与实时原文在末尾标点 / 大小写上的差异。
    private static func speculationKey(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trailing: Set<Character> = [".", ",", "!", "?", ";", ":", "。", "，", "！", "？", "；", "：", "、", "…"]
        while let last = trimmed.last, trailing.contains(last) || last.isWhitespace {
            trimmed.removeLast()
        }
        return trimmed.lowercased()
    }

    /// 丢弃在途与已缓存的预翻译（暂停、结束或重新开始时调用）。
    private func resetSpeculativeTranslation() {
        speculativeTask?.cancel()
        speculativeTask = nil
        speculativeSource = ""
        speculativeTranslation = nil
        speculativeTranslationKey = ""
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

    // MARK: - 字幕逐字显现时长

    /// 按语言估算一段文字的基准朗读时长（X1.0 正常速度），字幕按这个时长逐字显现。
    /// 中文 / 日文 / 韩文按字数，英文按词数；再按播报语速档位（X0.8 / X1.0 / X1.25 / X1.5）等比缩放，
    /// 与播报语音的倍率保持一致，不再跟随原文说话语速。
    /// clamp 到合理区间，防止极短句闪没或长句拖太久。
    private static func revealDuration(for text: String, language: SpeechLanguage, rate: Float) -> TimeInterval {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let speed = max(0.5, Double(rate))
        let cjkCount = trimmed.unicodeScalars.filter { isCJK($0) }.count
        let base: Double
        switch language {
        case .chinese:
            let latinWords = trimmed.split(whereSeparator: { $0.isWhitespace }).filter { word in
                word.unicodeScalars.contains { isLatinLetter($0) }
            }.count
            base = Double(cjkCount) / 4.6 + Double(latinWords) / 2.6
        case .foreign(let foreign):
            switch foreign {
            case .english:
                let words = trimmed.split(whereSeparator: { $0.isWhitespace }).count
                base = Double(words) / 2.6
            case .japanese, .korean, .cantonese:
                base = Double(max(cjkCount, 1)) / 4.2
            }
        }
        return min(max(base / speed, 0.35), 30)
    }

    /// 字幕里显示的原文：粤语识别（外语 → 中文）时统一转成简体中文。
    private func subtitleSourceText(_ text: String) -> String {
        guard sourceLanguage == .cantonese, direction == .foreignToChinese else { return text }
        return CantoneseFallbackTranslator.simplified(text)
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
    }

    private static func isLatinLetter(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value)
    }

    private func translateAndSpeak(_ sentence: PendingSentence) async {
        guard status == .listening, let translator else {
            diagnostics.noteDrop()
            return
        }
        do {
            let translation = try await translationFor(sentence.text, using: translator)
            guard !translation.isEmpty, status == .listening else {
                diagnostics.noteDrop()
                return
            }

            // 粤语播报（中文 → 粤语）：字幕直接显示简体中文（普通话原文），
            // 粤语转换文本只用于语音播报，避免字幕出现粤语口语/繁体字。
            let subtitleTranslation: String
            if targetSpeechLanguage == .foreign(.cantonese) {
                subtitleTranslation = CantoneseFallbackTranslator.simplified(sentence.text)
            } else {
                subtitleTranslation = translation
            }

            let translatedAt = Date()
            let sourceSpeech: SpeechLanguage
            switch targetSpeechLanguage {
            case .chinese:
                sourceSpeech = .foreign(sourceLanguage)
            case .foreign:
                sourceSpeech = .chinese
            }
            // 字幕逐字节奏只看播报语速档位：X1.0 = 正常速度，X0.8 / X1.25 / X1.5 等比缩放，
            // 与播报语音的倍率一致，不再跟随原文说话语速。
            let revealDuration = Self.revealDuration(
                for: sentence.text,
                language: sourceSpeech,
                rate: speechRate.rate
            )
            lines.append(
                Line(
                    source: subtitleSourceText(sentence.text),
                    translation: subtitleTranslation,
                    sourceDuration: revealDuration,
                    translationDuration: revealDuration
                )
            )
            if lines.count > 60 {
                lines.removeFirst(lines.count - 60)
            }

            // 字幕按整句显示与诊断；播报已由增片段路径（advancePartialPlayback / flushPartialOnFinal）完成，
            // 这里不再重复播报整句。
            _ = diagnostics.record(
                source: sentence.text,
                translation: translation,
                finalizedAt: sentence.finalizedAt,
                translatedAt: translatedAt
            )
        } catch {
            diagnostics.noteDrop()
            errorMessage = "翻译失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 控制

    private func cleanup() async {
        flushPendingFinal()
        resetSpeculativeTranslation()
        resetPartialPlayback()
        // 先摘掉回调，避免停止采集时再次触发 onStopped 形成递归。
        capture.onBuffer = nil
        capture.onStarted = nil
        capture.onStopped = nil
        capture.onLog = nil
        capture.prepareAttempt = nil
        await capture.stop()
        capture.flushPendingAudio()

        sentenceContinuation?.finish()
        sentenceContinuation = nil
        pipelineTask?.cancel()
        pipelineTask = nil

        await engine?.finish()
        engine = nil
        translator = nil
        speculativeTranslator = nil
        partialTranslator = nil

        player.stop()
        player.deactivateSession()
        keepAlive.stop()

        liveSource = ""
        // 结束同传 / 屏幕共享停止后清空字幕，避免残留上一次的原文与译文。
        lines.removeAll()
        await liveActivity.end()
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

    private func ensureTranslationAvailable(for language: SourceLanguage, direction: TranslationDirection) async throws {
        let pair = language.pairTitle(direction: direction)
        await TranslationLanguageCatalog.refresh()
        // Apple 不向第三方 App 提供粤语模型时，改用内置离线转换，不阻断同传。
        if TranslationLanguageCatalog.usesLocalFallback(for: language, direction: direction) { return }
        let source = language.resolvedTranslationSourceLanguage(direction: direction)
        let target = language.resolvedTranslationTargetLanguage(direction: direction)
        // 系统偶发在模型已安装时仍返回 .supported（翻译守护进程未就绪或模型正在刷新），
        // 短间隔复查几次，避免误报「语言包尚未安装」。
        var status = await LanguageAvailability().status(from: source, to: target)
        var attempt = 0
        while status == .supported, attempt < 3 {
            attempt += 1
            try? await Task.sleep(for: .milliseconds(250))
            status = await LanguageAvailability().status(from: source, to: target)
        }
        switch status {
        case .installed:
            return
        case .supported:
            // 复查仍未就绪：主动准备一次（模型其实存在时会立即成功；确实缺失时走系统下载流程）。
            let session = TranslationSession(
                installedSource: source,
                target: target,
                preferredStrategy: .lowLatency
            )
            do {
                try await session.prepareTranslation()
                return
            } catch {
                throw InterpreterError.translationNotInstalled(pair)
            }
        case .unsupported:
            throw InterpreterError.translationUnsupported(pair)
        @unknown default:
            throw InterpreterError.translationUnsupported(pair)
        }
    }

    // MARK: - 方向栏下拉选择

    /// 当前方向栏左侧（源语言）。
    var sourceChoice: LanguageChoice {
        direction == .foreignToChinese
            ? LanguageChoice(sourceLanguage: sourceLanguage)
            : .chinese
    }

    /// 当前方向栏右侧（译文语言）。
    var targetChoice: LanguageChoice {
        direction == .foreignToChinese
            ? .chinese
            : LanguageChoice(sourceLanguage: sourceLanguage)
    }

    /// 从下拉菜单选择源语言：选中文即「中文 → 外语」，选外语即「该外语 → 中文」。
    func selectSourceLanguage(_ choice: LanguageChoice) {
        guard !isBusy else { return }
        if let foreign = choice.sourceLanguage {
            sourceLanguage = foreign
            direction = .foreignToChinese
        } else {
            direction = .chineseToForeign
        }
    }

    /// 从下拉菜单选择译文语言：选中文即「外语 → 中文」，选外语即「中文 → 该外语」。
    func selectTargetLanguage(_ choice: LanguageChoice) {
        guard !isBusy else { return }
        if let foreign = choice.sourceLanguage {
            sourceLanguage = foreign
            direction = .chineseToForeign
        } else {
            direction = .foreignToChinese
        }
    }
}
