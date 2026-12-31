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

    private static let sourceLanguageKey = "interpreter.sourceLanguage"
    private static let sourceAutoDetectKey = "interpreter.sourceAutoDetect"
    private static let directionKey = "interpreter.direction"
    private static let voiceStyleKey = "interpreter.voiceStyle"
    private static let speechRateKey = "interpreter.speechRate"
    private static let englishAccentKey = "interpreter.englishAccent"

    @Published private(set) var status: Status = .idle
    @Published private(set) var lines: [Line] = []
    @Published private(set) var liveSource = ""
    @Published var errorMessage: String?

    /// 所选外语：英语 / 日语 / 韩语。切换后持久化。
    @Published var sourceLanguage: SourceLanguage {
        didSet {
            guard sourceLanguage != oldValue else { return }
            UserDefaults.standard.set(sourceLanguage.rawValue, forKey: Self.sourceLanguageKey)
        }
    }

    /// 源语言「自动识别」：仅在外语 → 中文方向生效，自动区分英语 / 日语 / 韩语。切换后持久化。
    @Published var sourceAutoDetect: Bool {
        didSet {
            guard sourceAutoDetect != oldValue else { return }
            UserDefaults.standard.set(sourceAutoDetect, forKey: Self.sourceAutoDetectKey)
        }
    }

    /// 翻译方向：正向「外语 → 中文」（含自动识别），反向「中文 → 所选外语」。全局共用，切换后持久化。
    /// 同传进行中不能切换（语言包与引擎在开始时按当前方向建立）。
    @Published var direction: TranslationDirection {
        didSet {
            guard direction != oldValue else { return }
            if direction == .chineseToForeign { sourceAutoDetect = false }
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

    /// 各源语言对应的翻译引擎（自动识别时按识别出的语言取用；手动选择时只有一个）。
    private var translators: [SourceLanguage: TranslationEngine] = [:]
    private var engine: TranscriptionEngine?
    /// 源语言自动识别时的多语言并行识别器。
    private var autoEngine: AutoSourceTranscriber?
    /// 自动识别当前生效的语言（切换时重置增量播报状态）。
    private var autoDetectLanguage: SourceLanguage?
    /// 本次同传的译文播报语言（开始时按方向固定，播报时透传给 SpeechPlayer）。
    private var targetSpeechLanguage: SpeechLanguage = .chinese

    /// 同声增量播报：把 volatile 实时原文按“稳定前缀”切成片段，边识别边翻译边播报，不等整句 final。
    /// 字幕与语音共用同一片段：片段翻译完成后进入播报队列，并在真正起播时才上屏（见 pendingLines），
    /// 因此字幕不会跑在语音前面；串行翻译任务保证片段顺序。
    private var partialTask: Task<Void, Never>?
    private var partialLastVolatile = ""
    private var partialCommittedSource = ""
    private var partialGeneration = 0
    /// 已翻译、等待起播时上屏的字幕行（键 = 诊断 / 播报 id）。
    private var pendingLines: [UUID: Line] = [:]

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
        let savedAutoDetect = UserDefaults.standard.bool(forKey: Self.sourceAutoDetectKey)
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
        self.sourceAutoDetect = savedAutoDetect && savedDirection == .foreignToChinese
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
            guard let self else { return }
            self.diagnostics.log("开始播报")
            self.diagnostics.markSpoken(id)
            self.revealLineIfNeeded(id)
        }
        player.onFinish = { [weak self] id in
            guard let self else { return }
            self.diagnostics.log("播报完成")
            self.diagnostics.markFinished(id)
            // 兜底：个别情况下未收到 onStart 就播完，字幕仍在待上屏队列里，此时补上屏，避免漏字幕。
            self.revealLineIfNeeded(id)
        }
        player.onDrop = { [weak self] id in
            guard let self else { return }
            self.diagnostics.log("播报被丢弃")
            if let id {
                self.pendingLines.removeValue(forKey: id)
            }
            self.diagnostics.markDropped(id)
        }
        // 播报声音电平 → 灵动岛声波柱高度（同传聆听中随真实播报声音起伏）。
        player.onVoiceLevel = { [weak self] levels in
            self?.liveActivity.updateWaveLevels(levels)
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
        resetPartialPlayback()

        let language = sourceLanguage
        let currentDirection = direction
        let autoDetect = sourceAutoDetect && currentDirection == .foreignToChinese
        diagnostics.log(
            "开始同传：\(autoDetect ? "自动识别" : language.displayName) \(currentDirection == .foreignToChinese ? "外→中" : "中→外") · \(AppInfo.versionDisplay)"
        )
        do {
            try await ensureSpeechAuthorization()
            if autoDetect {
                // 自动识别需要同时具备英 / 日 / 韩 → 中文的语言包。
                for candidate in SourceLanguage.autoDetectCandidates {
                    try await ensureTranslationAvailable(for: candidate, direction: currentDirection)
                }
            } else {
                try await ensureTranslationAvailable(for: language, direction: currentDirection)
            }

            // fastResults：低延迟模式，实时原文与定稿更早吐出，缩短播报等待（沉浸式同款）。
            let warmupTranslator: TranslationEngine?
            if autoDetect {
                let auto = AutoSourceTranscriber(languages: SourceLanguage.autoDetectCandidates, fastResults: true)
                auto.onResult = { [weak self] detected, text, isFinal in
                    Task { @MainActor [weak self] in
                        self?.handleAutoTranscript(detected, text: text, isFinal: isFinal)
                    }
                }
                try await auto.prepare()
                autoEngine = auto
                engine = nil
                var map: [SourceLanguage: TranslationEngine] = [:]
                for candidate in SourceLanguage.autoDetectCandidates {
                    map[candidate] = TranslationEngine(source: candidate, direction: .foreignToChinese)
                }
                translators = map
                targetSpeechLanguage = .chinese
                warmupTranslator = map[.english]
                capture.onBuffer = { buffer in
                    auto.append(buffer)
                }
            } else {
                // 按当前方向建转写与翻译引擎：正向 外语→中文，反向 中文→所选外语。
                let transcription = try await TranscriptionEngine.make(
                    speechLocaleIdentifiers: language.sourceSpeechLocaleIdentifierCandidates(direction: currentDirection),
                    displayName: language.sourceDisplayName(direction: currentDirection),
                    fastResults: true
                )
                transcription.onResult = { [weak self] text, isFinal in
                    Task { @MainActor [weak self] in
                        self?.handleTranscript(text, isFinal: isFinal, language: language)
                    }
                }
                try await transcription.prepare()
                engine = transcription
                autoEngine = nil
                let translation = TranslationEngine(source: language, direction: currentDirection)
                translators = [language: translation]
                targetSpeechLanguage = SpeechLanguage(direction: currentDirection, foreign: language)
                warmupTranslator = translation
                capture.onBuffer = { buffer in
                    transcription.append(buffer)
                }
            }

            // 后台预热翻译会话：用户确认共享内容的空档先跑一次固定短语翻译，把本地翻译模型
            // 首次调用的冷启动提前，缩短第一段译文到播报的等待。挂在串行翻译链起点，
            // 首段翻译自然排在它之后，不会并发调用同一个会话。
            let warmupText = currentDirection == .foreignToChinese ? "Hello." : "你好。"
            partialTask = Task { [weak self] in
                guard let translator = warmupTranslator else { return }
                _ = try? await translator.translate(warmupText)
            }

            // 播报译文时压低其他 App；仅在本 App 真正发声时生效。
            try player.activateSession()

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
            diagnostics.log("开始失败：\(message)")
            errorMessage = message
            status = .failed(message)
            await cleanup()
        }
    }

    func pause() async {
        guard status == .listening else { return }
        diagnostics.log("暂停")
        player.stop()
        status = .paused
        liveSource = ""
        resetPartialPlayback()
        // 暂停同时暂停源音视频：以独占音频会话中断其他 App，
        // 让正在播放的视频 / 画中画 / 音乐随之暂停。
        player.suspendOtherAudio()
        await liveActivity.setPaused(true)
    }

    func resume() async {
        guard status == .paused else { return }
        diagnostics.log("继续")
        status = .listening
        // 归还音频会话并通知源 App 恢复播放；再以混音配置激活并重启静音保活。
        player.resumeOtherAudio()
        keepAlive.restartAfterSessionReset()
        await liveActivity.setPaused(false)
    }

    func stop() async {
        diagnostics.log("结束同传")
        await cleanup()
        status = .idle
    }

    // MARK: - 采集回调

    private func captureDidStart() async {
        guard status == .preparing else { return }
        diagnostics.log("采集已开始")
        status = .listening
        // 采集真正开始后再启动后台保活，保证切后台后播报与采集都不被系统中断。
        keepAlive.start()
        // 灵动岛 / 锁屏显示当前状态（同传中 / 已暂停）。
        await liveActivity.start(
            feature: .simultaneous,
            languagePair: languagePairTitle
        )
    }

    private func captureDidStop(_ error: Error?) async {
        guard status == .preparing || status == .listening || status == .paused else { return }
        await cleanup()
        if let error {
            let message = Self.describe(error)
            diagnostics.log("采集已停止：\(message)")
            errorMessage = message
            status = .failed(message)
        } else {
            diagnostics.log("采集已停止")
            status = .idle
        }
    }

    /// 错误文案附带系统域名与错误码，便于排查「无法开始流播放」这类系统框架报错。
    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(error.localizedDescription)（\(nsError.domain) \(nsError.code)）"
    }

    // MARK: - 转写 → 翻译 → 播报

    private func handleTranscript(_ raw: String, isFinal: Bool, language: SourceLanguage) {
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
            diagnostics.log("识别定稿 len=\(text.count)")
            flushPartialOnFinal(text, language: language)
        } else {
            advancePartialPlayback(for: text, language: language)
        }
    }

    /// 自动识别出说话语言：语言与当前生效的不一致时记录并清空上一句增量状态，从新语言重新开始。
    private func handleAutoTranscript(_ language: SourceLanguage, text: String, isFinal: Bool) {
        if autoDetectLanguage != language {
            resetPartialPlayback()
            autoDetectLanguage = language
            diagnostics.log("自动识别语言：\(language.displayName)")
            liveSource = ""
        }
        handleTranscript(text, isFinal: isFinal, language: language)
    }

    // MARK: - 同声增量播报（不等整句 final，边说边翻译边播）

    /// 片段长度范围（感知单位：中文按字、英文按词），按正常语速约对应 2~6 秒语音：
    /// 下限攒够才切，避免片段过碎、翻译与合成调用过密；上限是没遇到标点时的强制切点，
    /// 避免一大段迟迟不播。字幕与语音共用同一片段，范围决定“一句字幕 = 一段语音”的长度。
    /// 每句首段用更短的范围：开口后尽快切出第一段送翻译与合成，缩短“开始说话→第一声播报”的等待；
    /// 后续片段仍用标准范围，字幕长度与译文完整度保持不变。
    private static func partialLimits(for text: String, isFirstSegment: Bool) -> (min: Int, max: Int) {
        if isFirstSegment {
            // 每句首段只压短到 4 个感知单位，但上限放宽（英 10 词 / 中 14 字）：
            // 有标点时仍在标点后立刻切出首段；没有标点的常见短句（8~9 词）等 final 整句翻译，
            // 避免按词数从句子中间硬切导致译文碎片化、念起来不自然。
            return containsCJK(text) ? (min: 4, max: 14) : (min: 4, max: 10)
        }
        return containsCJK(text) ? (min: 10, max: 24) : (min: 6, max: 16)
    }
    /// 可安全切分的标点：在这些标点之后立刻成段，语义更完整。
    private static let partialPunctuation: Set<Character> = [
        "，", "。", "！", "？", "；", "：", "、", "…", ",", ".", "!", "?", ";", ":", "\n"
    ]

    /// 去掉片段开头的标点与空白：识别结果偶尔在句首带出逗号 / 句号，或强制切点恰好落在标点前，
    /// 片段以标点开头会让字幕与译文出现前导标点（如“，所以…”）。只清理开头，句尾标点原样保留。
    private static func strippingLeadingPunctuation(_ text: String) -> String {
        let trimmed = text.drop { ch in
            partialPunctuation.contains(ch) || ch.isWhitespace
        }
        return String(trimmed)
    }

    /// volatile 文本推进：取连续两版实时原文的最长公共前缀作为“已稳定”部分，
    /// 在稳定前缀里按标点 / 长度切出片段，送翻译并立即播报，不等整句 final。
    private func advancePartialPlayback(for text: String, language: SourceLanguage) {
        let previous = partialLastVolatile
        partialLastVolatile = text
        guard !previous.isEmpty else { return }

        let chars = Array(text)
        let stableCount = Self.commonPrefixCount(previous, text)
        guard stableCount > 0 else { return }
        let stableText = String(chars.prefix(stableCount))

        let committed = partialCommittedSource
        let isFirstSegment = committed.isEmpty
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
        let limits = Self.partialLimits(for: pending, isFirstSegment: isFirstSegment)
        guard Self.perceivedLength(pending) >= limits.min else { return }

        let cut = Self.partialCutIndex(
            in: chars,
            committedCount: committedCount,
            stableCount: stableCount,
            limits: limits
        )
        guard cut > committedCount else { return }
        let chunk = String(chars[committedCount..<cut])
        partialCommittedSource = String(chars[..<cut])
        diagnostics.log("切片\(isFirstSegment ? "（首段）" : "")：\(chunk)")
        enqueuePartialSpeech(chunk, language: language)
    }

    /// 在已稳定区间里选切点：优先标点后（语义完整），否则攒到最大长度强制切（英文尽量切在空格）。
    private static func partialCutIndex(
        in chars: [Character],
        committedCount: Int,
        stableCount: Int,
        limits: (min: Int, max: Int)
    ) -> Int {
        let text = String(chars[committedCount..<stableCount])
        var punctuationCut = 0
        var index = committedCount
        while index < stableCount {
            if partialPunctuation.contains(chars[index]) {
                let cut = index + 1
                if perceivedLength(String(chars[committedCount..<cut])) >= limits.min {
                    punctuationCut = cut
                }
            }
            index += 1
        }
        if punctuationCut > committedCount { return punctuationCut }

        guard perceivedLength(text) >= limits.max else { return committedCount }
        if containsCJK(text) {
            return min(stableCount, committedCount + limits.max)
        }
        if let space = chars[committedCount..<stableCount].lastIndex(of: " "), space > committedCount {
            return space
        }
        return stableCount
    }

    /// final 到来时，把还没播过的剩余原文作为最后一段送翻译播报，并清空本句增量状态。
    private func flushPartialOnFinal(_ text: String, language: SourceLanguage) {
        let remaining = Self.remainingText(after: partialCommittedSource, in: text)
        partialLastVolatile = ""
        partialCommittedSource = ""
        enqueuePartialSpeech(remaining, language: language)
    }

    /// final 文本中「尚未播报」的部分。
    /// 识别在 final 阶段常会修正 volatile 里的拼写 / 大小写 / 数字写法（如 volatile 的 "2." 变成
    /// final 的 "2.0"、"developvelopment" 修正为 "development"），此时 final 不再以已播前缀开头，
    /// 若简单按公共前缀裁剪就会把已播内容重新翻译播报（听感上就是同一句重复播报）。
    /// 这里改为按规范化 token（小写英文 / 数字串按词、汉字逐字）对齐：
    /// 找已播内容尾部在 final 中最长的连续匹配，从匹配结束处继续；匹配不够长时再退回公共前缀。
    private static func remainingText(after committed: String, in final: String) -> String {
        guard !committed.isEmpty else { return final }
        if final.hasPrefix(committed) { return String(final.dropFirst(committed.count)) }
        if final.lowercased().hasPrefix(committed.lowercased()) {
            return String(final.dropFirst(committed.count))
        }

        let committedTokens = alignmentTokens(committed).map(\.value)
        let finalTokens = alignmentTokens(final)
        let limit = min(committedTokens.count, finalTokens.count)
        var bestEnd: String.Index?
        var bestLength = 0
        if limit > 0 {
            for k in stride(from: limit, through: 1, by: -1) {
                let suffix = committedTokens[(committedTokens.count - k)...]
                // 同一长度下取 final 里最靠后的匹配，避免句中重复出现的同词被误判为已播结尾。
                for start in stride(from: finalTokens.count - k, through: 0, by: -1) {
                    var matched = true
                    for offset in 0..<k
                    where finalTokens[start + offset].value != suffix[suffix.startIndex + offset] {
                        matched = false
                        break
                    }
                    if matched {
                        bestEnd = finalTokens[start + k - 1].end
                        bestLength = k
                        break
                    }
                }
                if bestEnd != nil { break }
            }
        }
        let threshold = max(2, committedTokens.count / 3)
        if let bestEnd, bestLength >= threshold {
            return String(final[bestEnd...])
        }
        let common = commonPrefixCount(committed, final)
        return String(final.dropFirst(common))
    }

    private struct AlignmentToken {
        let value: String
        let end: String.Index
    }

    /// 对齐用 token：字母 / 数字连续串按词（小写），汉字 / 假名 / 谚文逐字，标点与空白丢弃。
    private static func alignmentTokens(_ text: String) -> [AlignmentToken] {
        var tokens: [AlignmentToken] = []
        var buffer = ""
        func flush(end: String.Index) {
            guard !buffer.isEmpty else { return }
            tokens.append(AlignmentToken(value: buffer.lowercased(), end: end))
            buffer = ""
        }
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            let next = text.index(after: index)
            if isCJKCharacter(ch) {
                flush(end: index)
                tokens.append(AlignmentToken(value: String(ch).lowercased(), end: next))
            } else if ch.isLetter || ch.isNumber {
                buffer.append(ch)
            } else {
                flush(end: index)
            }
            index = next
        }
        if !buffer.isEmpty {
            tokens.append(AlignmentToken(value: buffer.lowercased(), end: text.endIndex))
        }
        return tokens
    }

    private static func isCJKCharacter(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
    }

    /// 片段串行翻译 → 生成字幕行并入播报队列（顺序由链式任务保证）。
    /// 字幕行先挂在 `pendingLines`，等该片段真正起播（SpeechPlayer.onStart）时才上屏，
    /// 保证字幕与语音一一对应、同步出现；片段在队列里被丢弃时其字幕也不会提前出现。
    private func enqueuePartialSpeech(_ text: String, language: SourceLanguage) {
        let chunk = Self.strippingLeadingPunctuation(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chunk.isEmpty else { return }
        let generation = partialGeneration
        let finalizedAt = Date()
        let segmentLanguage = language
        diagnostics.log("翻译开始：\(chunk)")
        let previous = partialTask
        partialTask = Task { [weak self] in
            await previous?.value
            guard let self, self.partialGeneration == generation,
                  self.status == .listening,
                  let translator = self.translators[segmentLanguage]
            else { return }
            guard let translation = try? await translator.translate(chunk),
                  !translation.isEmpty,
                  self.partialGeneration == generation,
                  self.status == .listening
            else {
                self.diagnostics.log("翻译未返回，丢弃：\(chunk)")
                self.diagnostics.noteDrop()
                return
            }
            let translatedAt = Date()
            self.diagnostics.log(
                "翻译完成 +\(Int(translatedAt.timeIntervalSince(finalizedAt) * 1000))ms：\(translation)"
            )
            let sourceSpeech: SpeechLanguage
            switch self.targetSpeechLanguage {
            case .chinese:
                sourceSpeech = .foreign(segmentLanguage)
            case .foreign:
                sourceSpeech = .chinese
            }
            // 字幕逐字节奏只看播报语速档位，与之前整句字幕的估算口径一致。
            let revealDuration = Self.revealDuration(
                for: chunk,
                language: sourceSpeech,
                rate: self.speechRate.rate
            )
            let traceID = self.diagnostics.record(
                source: chunk,
                translation: translation,
                finalizedAt: finalizedAt,
                translatedAt: translatedAt
            )
            self.pendingLines[traceID] = Line(
                source: chunk,
                translation: translation,
                sourceDuration: revealDuration,
                translationDuration: revealDuration
            )
            self.player.speak(translation, id: traceID, language: self.targetSpeechLanguage)
        }
    }

    /// 播报开始 / 播完时把对应字幕行上屏：字幕出现时机 = 语音出声时机（幂等，上屏后即从待办移除）。
    private func revealLineIfNeeded(_ id: UUID?) {
        guard let id, let line = pendingLines.removeValue(forKey: id) else { return }
        lines.append(line)
        if lines.count > 60 {
            lines.removeFirst(lines.count - 60)
        }
    }

    /// 丢弃在途的增量片段任务、待上屏字幕与当前句增量状态（暂停、结束、重新开始时调用）。
    private func resetPartialPlayback() {
        partialGeneration &+= 1
        partialTask?.cancel()
        partialTask = nil
        partialLastVolatile = ""
        partialCommittedSource = ""
        autoDetectLanguage = nil
        pendingLines.removeAll()
    }

    private static func commonPrefixCount(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        let limit = min(left.count, right.count)
        var count = 0
        while count < limit, left[count] == right[count] { count += 1 }
        return count
    }

    /// 中英感知的“句长”：中文 / 日文 / 韩文等无空格语言按字数，英文等按单词数，
    /// 让片段阈值对各类语言语义一致（一个字 ≈ 一个词的信息量）。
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
            case .japanese, .korean:
                base = Double(max(cjkCount, 1)) / 4.2
            }
        }
        return min(max(base / speed, 0.35), 30)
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

    // MARK: - 控制

    private func cleanup() async {
        resetPartialPlayback()
        // 先摘掉回调，避免停止采集时再次触发 onStopped 形成递归。
        capture.onBuffer = nil
        capture.onStarted = nil
        capture.onStopped = nil
        capture.onLog = nil
        capture.prepareAttempt = nil
        await capture.stop()
        capture.flushPendingAudio()

        await engine?.finish()
        engine = nil
        await autoEngine?.finish()
        autoEngine = nil
        translators.removeAll()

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

    /// 是否处于「自动识别」（仅外语 → 中文方向有效）。
    var isAutoDetectingSource: Bool {
        sourceAutoDetect && direction == .foreignToChinese
    }

    /// 当前语言对描述，例如「英语 → 中文」「自动识别 → 中文」或「中文 → 英语」。
    var languagePairTitle: String {
        isAutoDetectingSource ? "自动识别 → \(TranslationDirection.chineseDisplayName)" : sourceLanguage.pairTitle(direction: direction)
    }

    /// 当前方向栏左侧（源语言）。
    var sourceChoice: LanguageChoice {
        if isAutoDetectingSource { return .auto }
        return direction == .foreignToChinese
            ? LanguageChoice(sourceLanguage: sourceLanguage)
            : .chinese
    }

    /// 当前方向栏右侧（译文语言）。
    var targetChoice: LanguageChoice {
        direction == .foreignToChinese
            ? .chinese
            : LanguageChoice(sourceLanguage: sourceLanguage)
    }

    /// 从下拉菜单选择源语言：选自动识别 / 外语即「外语 → 中文」，选中文即「中文 → 外语」。
    func selectSourceLanguage(_ choice: LanguageChoice) {
        guard !isBusy else { return }
        if choice == .auto {
            sourceAutoDetect = true
            direction = .foreignToChinese
        } else if let foreign = choice.sourceLanguage {
            sourceAutoDetect = false
            sourceLanguage = foreign
            direction = .foreignToChinese
        } else {
            sourceAutoDetect = false
            direction = .chineseToForeign
        }
    }

    /// 从下拉菜单选择译文语言：选中文即「外语 → 中文」，选外语即「中文 → 该外语」。
    func selectTargetLanguage(_ choice: LanguageChoice) {
        guard !isBusy, choice != .auto else { return }
        if let foreign = choice.sourceLanguage {
            sourceAutoDetect = false
            sourceLanguage = foreign
            direction = .chineseToForeign
        } else {
            direction = .foreignToChinese
        }
    }
}
