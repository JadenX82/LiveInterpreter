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
        ocrProcessor.setLanguages(Self.visionLanguages(for: sourceLanguage))
        status = .preparing
        errorMessage = nil
        liveSource = ""
        currentTranslation = ""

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
        do {
            try await ensureTranslationAvailable(for: sourceLanguage)
            translator = TranslationEngine(source: sourceLanguage)
        } catch {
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
            }
        }
        capture.onStopped = { [weak self] error in
            Task { @MainActor [weak self] in
                await self?.captureDidStop(error)
            }
        }

        capture.presentPicker()
    }

    // MARK: - OCR → 翻译 → 浮窗

    private func handleOCRText(_ text: String) {
        guard status == .running else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != liveSource else { return }

        liveSource = trimmed
        // 原文立即进浮窗，译文保持上一句，体现“跟手”。
        pip.update(source: trimmed, translation: currentTranslation)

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
            guard !translation.isEmpty, status == .running else { return }
            currentTranslation = translation
            pip.update(source: liveSource, translation: translation)
        } catch {
            errorMessage = "翻译失败：\(error.localizedDescription)"
        }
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
        capture.onStopped = nil
        await capture.stop()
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
        switch language {
        case .japanese: return ["ja-JP"]
        case .korean: return ["ko-KR"]
        case .english: return ["en-US"]
        }
    }
}

/// 屏幕 OCR 处理器（非 actor，线程安全）：节流 + Vision 识别 + 去重。
/// 在采集队列上被调用，内部用锁保护状态，识别出文本后通过 `onText` 抛给主线程。
final class ScreenOCRProcessor {
    /// OCR 节流间隔：屏幕帧率再高也没必要每帧识别。
    private let ocrInterval: TimeInterval = 0.8
    private let lock = NSLock()

    private var lastOCRAt = Date.distantPast
    private var recognitionLanguages: [String] = ["en-US"]
    private var lastSentText = ""

    var onText: ((String) -> Void)?

    func setLanguages(_ languages: [String]) {
        lock.lock()
        recognitionLanguages = languages
        lock.unlock()
    }

    func reset() {
        lock.lock()
        lastSentText = ""
        lock.unlock()
    }

    /// 处理一帧屏幕画面：节流后交给 Vision OCR（同步执行）。
    func process(_ pixelBuffer: CVPixelBuffer) {
        let now = Date()
        lock.lock()
        guard now.timeIntervalSince(lastOCRAt) >= ocrInterval else {
            lock.unlock()
            return
        }
        lastOCRAt = now
        let languages = recognitionLanguages
        lock.unlock()

        recognize(pixelBuffer, languages: languages)
    }

    private func recognize(_ pixelBuffer: CVPixelBuffer, languages: [String]) {
        let request: VNRecognizeTextRequest = VNRecognizeTextRequest { [weak self] request, error in
            guard error == nil, let self else { return }
            self.handleResults(request)
        }
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            // 单帧识别失败（如尺寸异常）直接跳过，等下一帧。
        }
    }

    private func handleResults(_ request: VNRequest) {
        guard let observations = request.results as? [VNRecognizedTextObservation], !observations.isEmpty else { return }

        // Vision 坐标系原点在左下，按 midY 降序即“从上到下”排列屏幕文字。
        let lines = observations
            .compactMap { obs -> (String, CGFloat)? in
                guard let candidate = obs.topCandidates(1).first,
                      !candidate.string.isEmpty
                else { return nil }
                return (candidate.string, obs.boundingBox.midY)
            }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }

        guard !lines.isEmpty else { return }
        let text = lines.joined(separator: "\n")

        lock.lock()
        let duplicate = text == lastSentText
        lastSentText = text
        lock.unlock()

        if !duplicate {
            onText?(text)
        }
    }
}
