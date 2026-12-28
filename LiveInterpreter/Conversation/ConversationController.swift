import AVFoundation
import Foundation
import Speech
import Translation

enum ConversationError: LocalizedError {
    case microphoneNotAuthorized
    case speechNotAuthorized
    case translationNotInstalled(String)

    var errorDescription: String? {
        switch self {
        case .microphoneNotAuthorized:
            return "未获得麦克风权限，请到系统设置里允许「即听同传」使用麦克风。"
        case .speechNotAuthorized:
            return "未获得语音识别权限，请到系统设置里允许「即听同传」使用语音识别。"
        case .translationNotInstalled(let pair):
            return "\(pair) 语言包尚未安装，请先到「语言」页下载。"
        }
    }
}

/// 对话模式编排：麦克风采集 → 自动检测（中文 + 对方语言）→ 双向翻译 → 分声道播报。
@MainActor
final class ConversationController: ObservableObject {
    enum Status: Equatable {
        case idle
        case preparing
        case listening
        case failed(String)
    }

    /// 一轮对话（气泡）。isMine 表示是否我方说的话，决定气泡左右；播报声道按「说话方 / 听话方」分配。
    struct Turn: Identifiable, Equatable {
        let id = UUID()
        let isMine: Bool
        let source: String
        let translation: String
        let language: ConversationLanguage
    }

    private static let foreignLanguageKey = "conversation.foreignLanguage"
    private static let directionKey = "conversation.direction"

    @Published private(set) var status: Status = .idle
    @Published private(set) var turns: [Turn] = []
    @Published private(set) var liveText = ""
    @Published private(set) var liveLanguage: ConversationLanguage?
    @Published private(set) var errorMessage: String?

    /// 对方语言（英 / 日 / 韩），决定「我说话翻译成什么」；默认英语。
    @Published var foreignLanguage: ConversationLanguage {
        didSet {
            guard foreignLanguage != oldValue else { return }
            UserDefaults.standard.set(foreignLanguage.rawValue, forKey: Self.foreignLanguageKey)
        }
    }

    /// 翻译方向：正向「外语 → 中文」时「我」说中文、对方说所选外语；
    /// 反向「中文 → 外语」时「我」说所选外语、对方说中文。切换后持久化。
    @Published var direction: TranslationDirection {
        didSet {
            guard direction != oldValue else { return }
            UserDefaults.standard.set(direction.rawValue, forKey: Self.directionKey)
        }
    }

    var isListening: Bool { status == .listening }
    var isBusy: Bool { status == .listening || status == .preparing }

    /// 「我」的语言（右侧气泡、右耳播报）：正向为中文，反向为所选外语。
    var myLanguage: ConversationLanguage {
        direction == .foreignToChinese ? .chinese : foreignLanguage
    }

    /// 对方的语言（左侧气泡、左耳播报）。
    var otherLanguage: ConversationLanguage {
        direction == .foreignToChinese ? foreignLanguage : .chinese
    }

    /// 方向栏左侧（我的语言）菜单项。
    var myChoice: LanguageChoice {
        LanguageChoice(rawValue: myLanguage.rawValue) ?? .chinese
    }

    /// 方向栏右侧（对方语言）菜单项。
    var otherChoice: LanguageChoice {
        LanguageChoice(rawValue: otherLanguage.rawValue) ?? .english
    }

    private let capture = MicrophoneCapture()
    private let speaker = ConversationSpeaker()
    /// 灵动岛 / 锁屏状态卡片（只显示状态，不显示字幕）。
    private let liveActivity = LiveActivityController()
    private var transcriber: ConversationTranscriber?
    private var translator: ConversationTranslator?

    private var pipelineTask: Task<Void, Never>?
    private var utteranceContinuation: AsyncStream<(ConversationLanguage, String)>.Continuation?

    /// 播报期间抑制麦克风喂入（防回环）。用独立线程安全标志，供音频队列与主线程共同访问。
    private let suppressFlag = ThreadSafeFlag()

    init() {
        let savedForeign = UserDefaults.standard.string(forKey: Self.foreignLanguageKey)
            .flatMap(ConversationLanguage.init(rawValue:))
        let savedDirection = UserDefaults.standard.string(forKey: Self.directionKey)
            .flatMap(TranslationDirection.init(rawValue:)) ?? .foreignToChinese
        self.foreignLanguage = savedForeign ?? .english
        self.direction = savedDirection
        // 语速档复用同传的设置（键一致）。
        let savedRate = SpeechRatePreset.resolveSaved(
            UserDefaults.standard.string(forKey: "interpreter.speechRate")
        )
        self.speaker.ratePreset = savedRate

        let flag = self.suppressFlag
        self.speaker.onSpeakingChanged = { speaking in
            flag.set(speaking)
        }

        // 灵动岛 / 锁屏按钮：结束本次对话翻译。
        liveActivity.onCommand = { [weak self] command in
            guard command == .stop else { return }
            Task { @MainActor [weak self] in
                guard let self, self.liveActivity.isActive else { return }
                await self.stop()
            }
        }
    }

    // MARK: - 生命周期

    func start() async {
        guard status != .listening else { return }
        status = .preparing
        errorMessage = nil
        liveText = ""
        liveLanguage = nil

        let foreign = foreignLanguage
        do {
            try await ensureMicrophonePermission()
            try await ensureSpeechAuthorization()
            try await ensureTranslationAvailable(foreign: foreign)

            let transcriber = ConversationTranscriber(languages: [.chinese, foreign])
            transcriber.onUtterance = { [weak self] language, text in
                Task { @MainActor [weak self] in
                    self?.handleUtterance(language: language, text: text)
                }
            }
            transcriber.onPartial = { [weak self] language, text in
                Task { @MainActor [weak self] in
                    self?.handlePartial(language: language, text: text)
                }
            }
            try await transcriber.prepare()
            self.transcriber = transcriber
            self.translator = ConversationTranslator(foreign: foreign)

            let (stream, continuation) = AsyncStream.makeStream(of: (ConversationLanguage, String).self)
            utteranceContinuation = continuation
            pipelineTask = Task { [weak self] in
                for await (language, text) in stream {
                    await self?.translateAndSpeak(language: language, text: text)
                }
            }

            try speaker.activateSession()

            // 音频队列回调里只访问线程安全标志与局部转写器，避免跨隔离访问主线程属性。
            let flag = self.suppressFlag
            let activeTranscriber = transcriber
            capture.onBuffer = { buffer in
                guard !flag.get() else { return }
                activeTranscriber.append(buffer)
            }
            try capture.start()

            status = .listening
            await liveActivity.start(
                feature: .conversation,
                languagePair: "\(myChoice.displayName) ⇄ \(otherChoice.displayName)"
            )
        } catch {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
            await stop()
        }
    }

    func stop() async {
        let wasListening = status == .listening || status == .preparing
        capture.onBuffer = nil
        capture.stop()
        capture.flush()

        utteranceContinuation?.finish()
        utteranceContinuation = nil
        pipelineTask?.cancel()
        pipelineTask = nil

        await transcriber?.finish()
        transcriber = nil
        translator = nil

        speaker.stop()
        speaker.deactivateSession()
        await liveActivity.end()

        liveText = ""
        liveLanguage = nil
        if wasListening {
            status = .idle
        }
    }

    // MARK: - 转写回调

    private func handlePartial(language: ConversationLanguage, text: String) {
        guard status == .listening else { return }
        liveText = text
        // 只在中 / 外语之间选择当前识别语言；判不出就保留原值。
        if let detected = ConversationTranscriber.detectedLanguage(for: text) {
            liveLanguage = detected
        }
    }

    private func handleUtterance(language: ConversationLanguage, text: String) {
        guard status == .listening else { return }
        liveText = text
        liveLanguage = language
        utteranceContinuation?.yield((language, text))
    }

    // MARK: - 翻译 + 播报

    private func translateAndSpeak(language: ConversationLanguage, text: String) async {
        guard status == .listening, let translator else { return }
        let mineLanguage = myLanguage
        let sessionForeign = foreignLanguage
        let isMine = language == mineLanguage
        let translatedLanguage: ConversationLanguage = language.isChinese ? sessionForeign : .chinese
        do {
            let translation = try await translator.translate(text, from: language)
            guard !translation.isEmpty, status == .listening else { return }

            turns.append(Turn(
                isMine: isMine,
                source: text,
                translation: translation,
                language: language
            ))
            if turns.count > 60 {
                turns.removeFirst(turns.count - 60)
            }

            // 分声道播报：译文给没说话的一方——我说话 → 译文进对方左耳；对方说话 → 译文进我右耳。
            // 语言与声道解耦后，反向方向（我说外语）也能正确分耳。
            let toRight = !isMine
            if translatedLanguage.isChinese {
                speaker.speakChinese(translation, toRight: toRight)
            } else {
                speaker.speakForeign(translation, language: sessionForeign, toRight: toRight)
            }
        } catch {
            // 翻译失败静默跳过，不打断对话流。
        }
    }

    // MARK: - 方向栏下拉选择

    /// 从下拉菜单选择「我的语言」：选中文即正向（外语 → 中文）；选外语即反向（中文 → 该外语，对方说中文）。
    func selectMyLanguage(_ choice: LanguageChoice) {
        guard !isBusy, choice != .cantonese else { return }
        if let foreign = choice.sourceLanguage,
           let conversationForeign = ConversationLanguage(rawValue: foreign.rawValue) {
            foreignLanguage = conversationForeign
            direction = .chineseToForeign
        } else {
            direction = .foreignToChinese
        }
    }

    /// 从下拉菜单选择「对方语言」：选外语即正向；选中文即反向。
    func selectOtherLanguage(_ choice: LanguageChoice) {
        guard !isBusy, choice != .cantonese else { return }
        if let foreign = choice.sourceLanguage,
           let conversationForeign = ConversationLanguage(rawValue: foreign.rawValue) {
            foreignLanguage = conversationForeign
            direction = .foreignToChinese
        } else {
            direction = .chineseToForeign
        }
    }

    // MARK: - 权限与语言包

    private func ensureMicrophonePermission() async throws {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return
        case .denied:
            throw ConversationError.microphoneNotAuthorized
        case .undetermined:
            let granted = await AVAudioApplication.requestRecordPermission()
            guard granted else { throw ConversationError.microphoneNotAuthorized }
        @unknown default:
            throw ConversationError.microphoneNotAuthorized
        }
    }

    private func ensureSpeechAuthorization() async throws {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return }
        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard granted == .authorized else {
            throw ConversationError.speechNotAuthorized
        }
    }

    private func ensureTranslationAvailable(foreign: ConversationLanguage) async throws {
        let availability = LanguageAvailability()
        let toChinese = await availability.status(
            from: foreign.translationLanguage,
            to: ConversationLanguage.chinese.translationLanguage
        )
        let toForeign = await availability.status(
            from: ConversationLanguage.chinese.translationLanguage,
            to: foreign.translationLanguage
        )
        if toChinese != .installed || toForeign != .installed {
            throw ConversationError.translationNotInstalled("中文 ↔ \(foreign.displayName)")
        }
    }

    // MARK: - 采集抑制（线程安全标志）

    /// 简单的线程安全布尔标志，供主线程与音频回调队列共用。
    final class ThreadSafeFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        func set(_ newValue: Bool) {
            lock.lock()
            value = newValue
            lock.unlock()
        }

        func get() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }
}
