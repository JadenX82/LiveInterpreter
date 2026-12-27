import CoreVideo
import Foundation
import Translation
import Vision

/// 屏幕内容翻译控制器：编排「ScreenCaptureKit 采集屏幕 → Vision OCR → 翻译 → 画中画浮窗」全链路。
///
/// 时序（与同传一致，先画中画再弹系统面板，避免面板把 App 切到 inactive 打断画中画启动）：
/// 1. `begin` 同步拉起画中画浮窗；
/// 2. 画中画成功启动后，弹系统共享面板（SCContentSharingPicker）；
/// 3. 用户选「整个屏幕」后开始采集视频帧，主 App 内直接 Vision OCR 出屏幕文字；
/// 4. Translation framework 翻译后刷新浮窗。
///
/// iOS 27 已不再支持 ReplayKit 广播扩展，这里改用官方推荐的 ScreenCaptureKit 采集视频帧，
/// OCR 跑在主 App 进程内，省去独立扩展与进程间通信。
@MainActor
final class ScreenContentController: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle
        case preparing
        case running
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var liveSource = ""
    @Published var errorMessage: String?

    /// 画中画浮窗（渲染「原文 + 译文」）。
    let pip = SubtitlePipController()

    private let capture = ScreenVideoCapture()
    private let ocrProcessor = ScreenOCRProcessor()
    /// 后台静音保活：切到其他 App 后让进程不被系统挂起，
    /// 否则 ScreenCaptureKit 停帧、OCR/翻译停止，浮窗会一直停在最后一帧。
    private let keepAlive = AudioKeepAlive(categoryOptions: [.mixWithOthers])
    private var translator: TranslationEngine?
    private var currentTranslation = ""
    private var translationTask: Task<Void, Never>?
    private var pipStartTimeoutTask: Task<Void, Never>?
    private var sourceLanguage: SourceLanguage = .english

    override init() {
        super.init()

        // 视频帧 → OCR（在采集队列上执行，OCR 处理器内部加锁保证线程安全）。
        capture.onFrame = { [weak self] pixelBuffer in
            self?.ocrProcessor.process(pixelBuffer)
        }
        // OCR 文本 → 主线程翻译 + 浮窗。
        ocrProcessor.onText = { [weak self] text in
            Task { @MainActor [weak self] in
                self?.handleOCRText(text)
            }
        }
        pip.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorMessage = "浮窗启动失败：\(message)"
            }
        }
    }

    var isBusy: Bool {
        switch status {
        case .preparing, .running: return true
        case .idle, .failed: return false
        }
    }

    // MARK: - 启动

    /// 开启屏幕内容翻译（同步入口，必须在用户手势链里调用）。
    func begin(sourceLanguage: SourceLanguage) {
        guard !isBusy else { return }
        self.sourceLanguage = sourceLanguage
        ocrProcessor.setSourceLanguage(sourceLanguage)
        ocrProcessor.setLanguages(Self.visionLanguages(for: sourceLanguage))
        ocrProcessor.reset()
        status = .preparing
        errorMessage = nil
        liveSource = ""
        currentTranslation = ""

        // cleanup() 会摘掉 onFrame，每次开启都要重新挂上（否则第二次开启不再触发 OCR）。
        capture.onFrame = { [weak self] pixelBuffer in
            self?.ocrProcessor.process(pixelBuffer)
        }

        pip.onDidStart = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipStartTimeoutTask?.cancel()
                self.pipStartTimeoutTask = nil
                guard self.status == .preparing else { return }
                await self.prepareAndPresent()
            }
        }

        pip.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipStartTimeoutTask?.cancel()
                self.pipStartTimeoutTask = nil
                self.status = .failed(message)
                self.errorMessage = "浮窗启动失败：\(message)"
            }
        }

        // 超时诊断：画中画若被静默拒绝，提示用户查看诊断日志。
        pipStartTimeoutTask?.cancel()
        pipStartTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            if self.status == .preparing, !self.pip.isActive, self.pip.lastErrorMessage == nil {
                self.errorMessage = "浮窗启动无响应，请点「画中画诊断」查看并反馈日志。"
            }
        }

        if pip.isActive {
            Task { [weak self] in
                await self?.prepareAndPresent()
            }
        } else {
            pip.start()
        }
    }

    /// 画中画启动成功后：校验翻译语言包 → 建翻译引擎 → 弹系统共享面板选屏幕。
    private func prepareAndPresent() async {
        pip.log("准备屏幕内容翻译：\(sourceLanguage.pairTitle)")
        do {
            try await ensureTranslationAvailable(for: sourceLanguage)
            translator = TranslationEngine(source: sourceLanguage)
            pip.log("翻译引擎就绪")
        } catch {
            pip.log("翻译语言包检查失败：\(error.localizedDescription)")
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
            await cleanup()
            return
        }

        capture.onStarted = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.status == .preparing else { return }
                self.status = .running
                self.pip.log("屏幕采集已开始（拉起系统共享）")
            }
        }
        capture.onFirstFrame = { [weak self] in
            Task { @MainActor [weak self] in
                self?.pip.log("收到屏幕首帧画面")
            }
        }
        capture.onStopped = { [weak self] error in
            Task { @MainActor [weak self] in
                await self?.captureDidStop(error)
            }
        }

        // 关键：开启静音保活循环播放。用户选了屏幕共享后会切到其他 App 看内容，
        // App 进后台若无音频在播就会被系统挂起 → 停帧、OCR/翻译停止、浮窗定格。
        keepAlive.start()
        pip.log("静音保活已启动（后台保持采集与翻译运行）")
        capture.presentPicker()
    }

    // MARK: - OCR → 翻译 → 浮窗

    private func handleOCRText(_ text: String) {
        guard status == .running else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != liveSource else { return }

        pip.log("OCR 识别到屏幕文字：\(Self.preview(trimmed))")
        liveSource = trimmed
        // 原文先上屏；上一屏的译文不要继续挂在新原文下面，避免「新原文 + 旧译文」错位看起来像乱码。
        currentTranslation = ""
        pip.update(source: trimmed, translation: "")

        // 屏幕没变化时 OCR 处理器已去重；这里再取消旧的翻译任务，只保留最新一屏。
        translationTask?.cancel()
        translationTask = Task { [weak self] in
            await self?.translate(trimmed)
        }
    }

    private func translate(_ text: String) async {
        guard status == .running, let translator else { return }
        do {
            let translation = try await translator.translate(text)
            guard !translation.isEmpty, status == .running, liveSource == text else { return }
            currentTranslation = translation
            errorMessage = nil
            pip.log("翻译完成：\(Self.preview(translation))")
            pip.update(source: liveSource, translation: translation)
        } catch is CancellationError {
            // 屏幕内容更新时旧翻译任务会被主动取消，属于正常流程，不当作错误。
        } catch {
            guard !Task.isCancelled else { return }
            pip.log("翻译失败：\(error.localizedDescription)")
            errorMessage = "翻译失败：\(error.localizedDescription)"
        }
    }

    /// 诊断日志里预览长文本：换行压成「 / 」，截断到 40 字，避免日志面板刷屏。
    private static func preview(_ text: String, limit: Int = 40) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " / ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    private func captureDidStop(_ error: Error?) async {
        guard status == .preparing || status == .running else { return }
        await cleanup()
        if let error {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
        } else {
            status = .idle
        }
    }

    // MARK: - 停止

    func stop() async {
        pipStartTimeoutTask?.cancel()
        pipStartTimeoutTask = nil
        await cleanup()
        status = .idle
    }

    private func cleanup() async {
        translationTask?.cancel()
        translationTask = nil
        capture.onFrame = nil
        capture.onStarted = nil
        capture.onFirstFrame = nil
        capture.onStopped = nil
        await capture.stop()
        keepAlive.stop()
        translator = nil
        liveSource = ""
        currentTranslation = ""
        ocrProcessor.reset()
        pip.stop()
    }

    // MARK: - 前置检查

    private func ensureTranslationAvailable(for language: SourceLanguage) async throws {
        let target = Locale.Language(identifier: "zh-Hans")
        let status = await LanguageAvailability().status(from: language.translationLanguage, to: target)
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

    private static func visionLanguages(for language: SourceLanguage) -> [String] {
        // 同时带上简体中文：屏幕上很常见中文 UI/内容，只用外语模型识别会把中文
        // 误认成 `‡Е‡Л`、`†∞їД` 这类伪字符再送去翻译。中文行随后会按「已是目标语言」跳过。
        switch language {
        case .japanese: return ["ja-JP", "zh-Hans"]
        case .korean: return ["ko-KR", "zh-Hans"]
        case .english: return ["en-US", "zh-Hans"]
        }
    }
}

/// 屏幕 OCR 处理器（非 actor，线程安全）：节流 + Vision 识别 + 去重。
/// 在采集队列上被调用，内部用锁保护状态，识别出文本后通过 `onText` 抛给主线程。
final class ScreenOCRProcessor {
    /// OCR 节流间隔：屏幕帧率再高也没必要每帧识别。
    private let ocrInterval: TimeInterval = 0.8
    /// 只识别屏幕中部内容区，避开状态栏（时间/电量/信号）、顶部导航标题和底部标签栏——
    /// 这些 UI 文字被当成正文后，翻译出来就是满屏「16:44 / !!!! / 你润滑」这类乱码。
    /// Vision 坐标原点在左下：y=0.10、高 0.78 → 覆盖 10%~88%，即顶部 12%、底部 10% 不识别。
    private let contentRegion = CGRect(x: 0.02, y: 0.10, width: 0.96, height: 0.78)
    /// 浮窗原文最多显示两行；OCR 文本按两行、约 76 字符裁剪，避免整屏文字把字号压成蚂蚁字。
    private let maxLines = 2
    private let maxCharacters = 76
    private let lock = NSLock()
    /// Vision 识别放独立队列执行：`.accurate` 识别一帧可能要几百毫秒到一秒，
    /// 直接跑在 SCStream 的帧回调队列上会把采集堵死。识别期间新帧直接丢弃，只取下一帧最新画面。
    private let ocrQueue = DispatchQueue(label: "com.example.liveinterpreter.screenocr", qos: .userInitiated)

    private var lastOCRAt = Date.distantPast
    private var recognitionLanguages: [String] = ["en-US", "zh-Hans"]
    private var sourceLanguage: SourceLanguage = .english
    private var lastSentText = ""
    /// 当前是否有一轮识别在跑（同一时刻只跑一轮，避免识别任务堆积）。
    private var isRecognizing = false

    var onText: ((String) -> Void)?

    func setLanguages(_ languages: [String]) {
        lock.lock()
        recognitionLanguages = languages
        lock.unlock()
    }

    func setSourceLanguage(_ language: SourceLanguage) {
        lock.lock()
        sourceLanguage = language
        lock.unlock()
    }

    func reset() {
        lock.lock()
        lastSentText = ""
        lock.unlock()
    }

    /// 处理一帧屏幕画面：节流后交给 Vision OCR。
    func process(_ pixelBuffer: CVPixelBuffer) {
        let now = Date()
        lock.lock()
        guard !isRecognizing, now.timeIntervalSince(lastOCRAt) >= ocrInterval else {
            lock.unlock()
            return
        }
        lastOCRAt = now
        isRecognizing = true
        let languages = recognitionLanguages
        let source = sourceLanguage
        lock.unlock()

        ocrQueue.async { [weak self] in
            guard let self else { return }
            self.recognize(pixelBuffer, languages: languages, source: source)
            self.lock.lock()
            self.isRecognizing = false
            self.lock.unlock()
        }
    }

    private func recognize(_ pixelBuffer: CVPixelBuffer, languages: [String], source: SourceLanguage) {
        let request: VNRecognizeTextRequest = VNRecognizeTextRequest { [weak self] request, error in
            guard error == nil, let self else { return }
            self.handleResults(request, source: source)
        }
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        // 自动判断每行文字的语言：中文行按中文识别（不误读成伪字符），外文行才进入翻译。
        request.automaticallyDetectsLanguage = true
        request.regionOfInterest = contentRegion
        // 过滤掉过小的字（UI 图标旁的小标签等），正文/字幕远大于这个高度。
        request.minimumTextHeight = 0.01

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            // 单帧识别失败（如尺寸异常）直接跳过，等下一帧。
        }
    }

    private struct RecognizedLine {
        let text: String
        let midY: CGFloat
        let minX: CGFloat
    }

    private func handleResults(_ request: VNRequest, source: SourceLanguage) {
        guard let observations = request.results as? [VNRecognizedTextObservation], !observations.isEmpty else { return }

        // 1) 过滤噪声行：图标/艺术字/中文 UI（已是目标语言）等，只留下可读的源语言正文。
        let lines: [RecognizedLine] = observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            // 置信度过低的多半是图案/艺术字，不是可读正文
            guard candidate.confidence >= 0.45 else { return nil }
            let text = Self.clean(candidate.string)
            guard Self.isMeaningful(text, source: source) else { return nil }
            return RecognizedLine(text: text, midY: obs.boundingBox.midY, minX: obs.boundingBox.minX)
        }
        guard !lines.isEmpty else { return }

        // 2) Vision 原点在左下：midY 降序 = 屏幕上到下；同一行内从左到右。
        let ordered = lines.sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 0.008 { return lhs.midY > rhs.midY }
            return lhs.minX < rhs.minX
        }

        // 3) 屏内去重，只保留最靠上的两行并限制总字数，保证浮窗字号够大、内容可读。
        var picked: [String] = []
        var seen = Set<String>()
        var total = 0
        for line in ordered {
            guard picked.count < maxLines else { break }
            let key = line.text.lowercased()
            guard !seen.contains(key) else { continue }
            if !picked.isEmpty, total + line.text.count > maxCharacters { break }
            picked.append(line.text)
            seen.insert(key)
            total += line.text.count
            if total >= maxCharacters { break }
        }
        guard !picked.isEmpty else { return }

        let text = picked.joined(separator: "\n")

        lock.lock()
        let duplicate = text == lastSentText
        lastSentText = text
        lock.unlock()

        if !duplicate {
            onText?(text)
        }
    }

    /// 清理 OCR 文本：去掉控制字符 / 非法字符（例如日志里出现过的 U+FFFE 乱码占位符），折叠连续空白。
    private static func clean(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.illegalCharacters.contains(scalar)
                || scalar.value == 0xFFFE
                || scalar.value == 0xFFFF {
                continue
            }
            scalars.append(scalar)
        }
        return String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// 是否是值得翻译的正文行：
    /// 1. 字母占比、置信度够高，过滤时间/数字/符号噪声；
    /// 2. 书写系统与所选源语言一致，过滤西里尔/希腊等误读字符；
    /// 3. 已经包含大量中文的行直接跳过（目标语言，无需翻译）；
    /// 4. 对英文再做「像正常单词」的校验，过滤 `NLXF`、`iTia` 这类图标/艺术字碎片。
    private static func isMeaningful(_ text: String, source: SourceLanguage) -> Bool {
        guard text.count >= 3 else { return false }

        var totalLetters = 0
        var latin = 0
        var han = 0
        var kana = 0
        var hangul = 0
        var visible = 0
        for scalar in text.unicodeScalars where !scalar.properties.isWhitespace {
            visible += 1
            guard CharacterSet.letters.contains(scalar) else { continue }
            totalLetters += 1
            switch scalar.value {
            case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F:
                latin += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF:
                han += 1
            case 0x3040...0x30FF:
                kana += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
                hangul += 1
            default:
                break
            }
        }
        guard totalLetters >= 3 else { return false }
        // 字母占可见字符比例过低 → 图标、进度条、符号噪声
        guard Double(totalLetters) / Double(max(visible, 1)) >= 0.55 else { return false }

        switch source {
        case .english:
            // 英文正文应几乎全是拉丁字母：西里尔/希腊/数学符号等误读直接丢掉
            guard Double(latin) / Double(totalLetters) >= 0.8 else { return false }
            // 中文（目标语言）无需翻译
            if han >= 2, Double(han) / Double(totalLetters) >= 0.4 { return false }
            guard looksLikeEnglishWords(text) else { return false }
        case .japanese:
            // 日文应有假名；纯汉字行视为中文跳过
            guard Double(kana + han) / Double(totalLetters) >= 0.5 else { return false }
            if kana == 0, Double(han) / Double(totalLetters) >= 0.6 { return false }
        case .korean:
            guard Double(hangul) / Double(totalLetters) >= 0.4 else { return false }
            if han > hangul { return false }
        }
        return true
    }

    /// 英文行「像正常单词」的校验：
    /// - 至少有一个 ≥5 字母且含元音的单词，或至少两个 ≥3 字母且含元音的单词
    ///   （过滤 `SE+`、`App E`、`iTia` 这类碎片，同时保留 `Look at this` 这种短字幕）；
    /// - 不允许出现 ≥4 字母却完全不含元音的假词（如 `NLXF`、`RU572PK`）。
    private static func looksLikeEnglishWords(_ text: String) -> Bool {
        let tokens = text.split { !$0.isLetter && $0 != "'" && $0 != "-" }
        guard !tokens.isEmpty else { return false }
        let vowels = CharacterSet(charactersIn: "aeiouyAEIOUY")

        var hasLongWord = false
        var shortWordCount = 0
        for token in tokens {
            let s = String(token)
            let hasVowel = s.unicodeScalars.contains { vowels.contains($0) }
            if s.count >= 4, !hasVowel {
                return false
            }
            if hasVowel, s.count >= 5 {
                hasLongWord = true
            } else if hasVowel, s.count >= 3 {
                shortWordCount += 1
            }
        }
        return hasLongWord || shortWordCount >= 2
    }
}
