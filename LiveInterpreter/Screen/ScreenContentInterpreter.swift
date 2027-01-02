import AVFoundation
import CoreGraphics
import Foundation
import Translation
import UIKit

/// 屏幕内容翻译：共享屏幕 → 按选区裁切画面 → 本机 OCR → 系统翻译 → 画中画浮窗。
/// 复用沉浸式翻译的画中画浮窗（SubtitlePipController）与系统屏幕共享面板（SystemAudioCapture 屏幕模式）；
/// 不采集声音、不做语音识别，适合浏览外文网页、文章、电子文档、图书、短信、邮件、代码等。
@MainActor
final class ScreenContentInterpreter: ObservableObject {
    enum Status: Equatable {
        case idle
        case preparing
        case listening
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published var errorMessage: String?

    /// 画中画浮窗（复用音视频翻译的浮窗能力，版式改为只显示译文、静态不上滚）。
    let pip = SubtitlePipController(renderMode: .screenTranslation)
    private let capture = SystemAudioCapture(mode: .screen)
    /// 后台静音保活：切到其他 App 浏览内容时保持进程与共享会话活跃，混音且不压低原声。
    private let keepAlive = AudioKeepAlive(categoryOptions: [.mixWithOthers], sessionMode: .default)
    private var translator: TranslationEngine?
    private var sourceLanguage: SourceLanguage = .english
    private var direction: TranslationDirection = .foreignToChinese
    /// 当前选区（归一化 0...1，相对共享画面）。运行中可在 App 内调整，下一帧按新选区识别。
    private var selection: CGRect = ScreenSelectionStore.load()
    /// 选区对应的屏幕方向；切换竖屏 / 横屏时同步，用于浮窗顶部小地图的默认外框比例。
    private var selectionOrientation: ScreenOrientation = ScreenSelectionStore.loadOrientation()
    /// 共享画面宽高比（宽 / 高）：默认按选区方向取示意比例，收到后台画面后按真实帧校正。
    private var screenAspect: CGFloat = 0
    private var isCleaningUp = false
    private var pipStartTimeoutTask: Task<Void, Never>?
    private var warmupTask: Task<Void, Never>?
    /// OCR 与翻译串行处理：处理中只保留最新一帧，避免积压。
    private var isProcessingFrame = false
    private var pendingFrame: CGImage?
    private var lastRecognizedText = ""
    /// 选区清空 / 切换时自增，丢弃在途的过期识别与翻译结果。
    private var generation = 0
    /// 是否处于后台（App 已最小化）。只有 App 在后台时才识别：
    /// 前台时共享画面里会包含本 App 界面与画中画浮窗，识别结果会被自身界面干扰。
    private var isAppInBackground = false
    private var lifecycleObservers: [NSObjectProtocol] = []
    private static let foregroundHintTitle = "暂不识别内容"
    private static let foregroundHintSubtitle = "为保证翻译效果，请将浮窗始终置于识别区域外"

    private var foregroundHintState: PipEmptyState {
        .regionSelection(title: Self.foregroundHintTitle, subtitle: Self.foregroundHintSubtitle)
    }

    private var recognizingEmptyState: PipEmptyState {
        .regionSelection(title: "选择翻译区", subtitle: "正在识别所选区域…")
    }

    init() {
        screenAspect = Self.defaultScreenAspect(for: selectionOrientation)
        // 画中画启动失败时转发到本对象，让界面能显示具体错误。
        pip.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorMessage = "浮窗启动失败：\(message)"
            }
        }
        // 画中画被用户手动关闭或系统意外退出：结束屏幕采集与识别。
        pip.onDidStop = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handlePictureInPictureClosed()
            }
        }
    }

    var isBusy: Bool {
        switch status {
        case .preparing, .listening: return true
        case .idle, .failed: return false
        }
    }

    // MARK: - 生命周期

    /// 开启屏幕内容翻译（同步入口，必须在用户手势链里调用，保证画中画能启动）。
    /// 先拉起画中画浮窗（显示「选择翻译区」引导），启动成功后再弹系统共享面板选屏幕内容。
    func begin(sourceLanguage: SourceLanguage, direction: TranslationDirection, selection: CGRect) {
        guard !isBusy else { return }
        self.sourceLanguage = sourceLanguage
        self.direction = direction
        self.selection = ScreenSelectionStore.clamped(selection)
        syncSelectionOrientation()
        syncSelectionMap()
        status = .preparing
        errorMessage = nil
        isProcessingFrame = false
        pendingFrame = nil
        lastRecognizedText = ""
        generation &+= 1
        startObservingAppLifecycle()
        pip.resetSubtitles()
        pip.setEmptyState(.regionSelection(title: "选择翻译区", subtitle: "请选择要共享的屏幕内容"))

        // 画中画启动成功后才弹共享面板，避免面板打断画中画启动。
        pip.onDidStart = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipStartTimeoutTask?.cancel()
                self.pipStartTimeoutTask = nil
                guard self.status == .preparing else { return }
                await self.prepareAndPresent()
            }
        }

        // 画中画启动失败：透出错误，不弹共享面板。
        pip.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipStartTimeoutTask?.cancel()
                self.pipStartTimeoutTask = nil
                self.errorMessage = "浮窗启动失败：\(message)"
                self.status = .failed(message)
            }
        }

        // 超时诊断：若 5 秒内系统既未回调启动成功、也未回调失败，提示查看诊断日志。
        pipStartTimeoutTask?.cancel()
        pipStartTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            if self.status == .preparing, !self.pip.isActive, self.pip.lastErrorMessage == nil {
                self.errorMessage = "画中画启动无响应（系统未回调），请稍后重试或反馈日志。"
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

    /// 异步完成剩余初始化：校验语言包 → 建翻译引擎 → 弹共享面板选屏幕内容。
    private func prepareAndPresent() async {
        pip.log("准备屏幕内容翻译：\(sourceLanguage.pairTitle(direction: direction))")
        do {
            try await ensureTranslationAvailable()
            let engine = TranslationEngine(source: sourceLanguage, direction: direction)
            translator = engine
            pip.log("翻译引擎就绪（屏幕内容翻译：本机 OCR + 系统翻译）")
            // 预热翻译会话：用户确认共享内容期间先跑一次固定短语翻译，缩短第一段译文等待。
            let warmupText = direction == .foreignToChinese ? "Hello." : "你好。"
            warmupTask = Task { _ = try? await engine.translate(warmupText) }

            capture.onFrame = { [weak self] image in
                Task { @MainActor [weak self] in
                    self?.handleFrame(image)
                }
            }
            capture.onCaptureStarting = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.pip.log("共享已确认，开始采集屏幕画面")
                }
            }
            capture.onStarted = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.captureDidStart()
                }
            }
            capture.onStopped = { [weak self] error in
                Task { @MainActor [weak self] in
                    await self?.captureDidStop(error)
                }
            }
            capture.onLog = { [weak self] message in
                Task { @MainActor in
                    self?.pip.log("采集：\(message)")
                }
            }
            capture.prepareAttempt = { [weak self] attempt in
                // 画中画启动时音频会话是 .playback + .moviePlayback；开始采集前按尝试顺序切换模式，
                // 兼容系统屏幕采集与画中画共存（default → spokenAudio → moviePlayback）。
                let session = AVAudioSession.sharedInstance()
                let modes: [AVAudioSession.Mode] = [.default, .spokenAudio, .moviePlayback]
                let names = ["default", "spokenAudio", "moviePlayback"]
                let index = min(max(attempt, 0), modes.count - 1)
                do {
                    try session.setCategory(.playback, mode: modes[index], options: [.mixWithOthers])
                    try session.setActive(true)
                    let message = "音频会话：.playback + .\(names[index]) + .mixWithOthers"
                    Task { @MainActor in self?.pip.log(message) }
                } catch {
                    let message = "音频会话配置失败：\(error.localizedDescription)"
                    Task { @MainActor in self?.pip.log(message) }
                }
            }

            capture.presentPicker()
        } catch {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
            await cleanup()
        }
    }

    func stop() async {
        pipStartTimeoutTask?.cancel()
        pipStartTimeoutTask = nil
        // 与在画中画上按关闭同一套逻辑：等 didStop 回调后由 onDidStop 统一收尾。
        if pip.stop() { return }
        await cleanup()
        status = .idle
    }

    /// 运行中调整选区：下一帧按新选区重新识别，旧译文立即失效；浮窗顶部小地图同步更新。
    func updateSelection(_ rect: CGRect) {
        let clamped = ScreenSelectionStore.clamped(rect)
        syncSelectionOrientation()
        guard clamped != selection else {
            syncSelectionMap()
            return
        }
        selection = clamped
        lastRecognizedText = ""
        pendingFrame = nil
        generation &+= 1
        pip.log("切换翻译区")
        syncSelectionMap()
        guard status == .listening else { return }
        pip.updateLiveTranslation("", forSource: "")
    }

    /// 把当前选区与整屏宽高比同步到浮窗顶部小地图。
    private func syncSelectionMap() {
        pip.selectionMap = PipSelectionMap(rect: selection, screenAspect: screenAspect)
    }

    /// 竖屏 ↔ 横屏切换后恢复该方向的示意比例，下一帧收到共享画面后再按真实比例校正。
    private func syncSelectionOrientation() {
        let orientation = ScreenSelectionStore.loadOrientation()
        guard orientation != selectionOrientation else { return }
        selectionOrientation = orientation
        screenAspect = Self.defaultScreenAspect(for: orientation)
    }

    private static func defaultScreenAspect(for orientation: ScreenOrientation) -> CGFloat {
        orientation == .portrait ? 390.0 / 844.0 : 844.0 / 390.0
    }

    // MARK: - 采集回调

    private func captureDidStart() {
        guard status == .preparing else { return }
        status = .listening
        keepAlive.start()
        pendingFrame = nil
        lastRecognizedText = ""
        generation &+= 1
        if isAppInBackground {
            pip.setEmptyState(recognizingEmptyState)
            pip.log("屏幕采集已开始（后台保活已启动），应用已在后台，开始识别")
        } else {
            pip.setEmptyState(foregroundHintState)
            pip.log("屏幕采集已开始（后台保活已启动），应用在前台暂不识别；切到要翻译的 App 后自动开始")
        }
    }

    // MARK: - 前后台切换（App 最小化后才识别）

    private func startObservingAppLifecycle() {
        stopObservingAppLifecycle()
        isAppInBackground = UIApplication.shared.applicationState == .background
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appDidEnterBackground()
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appWillEnterForeground()
            }
        })
    }

    private func stopObservingAppLifecycle() {
        let center = NotificationCenter.default
        lifecycleObservers.forEach { center.removeObserver($0) }
        lifecycleObservers.removeAll()
    }

    /// App 进入后台（最小化）：开始识别屏幕内容，浮窗切回识别状态。
    private func appDidEnterBackground() {
        isAppInBackground = true
        guard status == .listening else { return }
        pendingFrame = nil
        lastRecognizedText = ""
        generation &+= 1
        pip.log("应用进入后台，开始识别屏幕内容")
        pip.setEmptyState(recognizingEmptyState)
        pip.updateLiveTranslation("", forSource: "")
    }

    /// App 回到前台（未最小化）：暂停识别，浮窗显示提示文案。
    private func appWillEnterForeground() {
        isAppInBackground = false
        guard status == .listening else { return }
        pendingFrame = nil
        lastRecognizedText = ""
        generation &+= 1
        pip.log("应用回到前台，暂停识别屏幕内容")
        pip.setEmptyState(foregroundHintState)
        pip.updateLiveTranslation("", forSource: "")
    }

    private func captureDidStop(_ error: Error?) async {
        guard status == .preparing || status == .listening else { return }
        if let error {
            pip.log("屏幕采集停止（错误）：\(error.localizedDescription)")
        }
        await cleanup()
        if let error {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
        } else {
            status = .idle
        }
    }

    /// 画中画被关闭：停止采集与识别并收尾，不弹窗、不震动。
    private func handlePictureInPictureClosed() async {
        guard isBusy, !isCleaningUp else { return }
        pip.log("画中画已关闭，停止屏幕内容翻译")
        await cleanup()
        status = .idle
        errorMessage = nil
    }

    // MARK: - 画面帧 → 选区裁切 → OCR → 翻译 → 浮窗

    private func handleFrame(_ image: CGImage) {
        // 只识别后台（已最小化）时的画面；前台时直接丢弃，画中画保持提示文案。
        guard status == .listening, isAppInBackground else { return }
        // 后台共享画面反映其他 App 的实际方向：按真实帧宽高比校正小地图外框。
        if image.height > 0 {
            let aspect = CGFloat(image.width) / CGFloat(image.height)
            if abs(aspect - screenAspect) > 0.02 {
                screenAspect = aspect
                syncSelectionMap()
            }
        }
        if isProcessingFrame {
            pendingFrame = image
            return
        }
        isProcessingFrame = true
        Task { @MainActor [weak self] in
            await self?.processFrame(image)
            guard let self else { return }
            self.isProcessingFrame = false
            if let next = self.pendingFrame, self.status == .listening, self.isAppInBackground {
                self.pendingFrame = nil
                self.handleFrame(next)
            } else {
                self.pendingFrame = nil
            }
        }
    }

    private func processFrame(_ image: CGImage) async {
        guard status == .listening,
              isAppInBackground,
              let translator,
              let cropped = crop(image, to: selection)
        else { return }
        let started = Date()
        let languages = ScreenTextRecognizer.recognitionLanguages(for: sourceLanguage, direction: direction)
        let recognized = await ScreenTextRecognizer.recognizeText(in: cropped, languages: languages)
        guard status == .listening, isAppInBackground else { return }
        let text = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            // 选区里暂时没有文字：清掉旧译文，浮窗回到「选择翻译区」引导。
            if !lastRecognizedText.isEmpty {
                lastRecognizedText = ""
                generation &+= 1
                pip.updateLiveTranslation("", forSource: "")
            }
            return
        }
        guard text != lastRecognizedText else { return }
        generation &+= 1
        let currentGeneration = generation
        do {
            // 按原句切分后逐句翻译，浮窗里每句译文独立成行（句内超宽再自动折行），
            // 避免 OCR 视觉折行把同一句译文切碎。
            let sentences = Self.sentenceSegments(fromOCRText: text)
            let translated: [String]
            if sentences.count > 1 {
                translated = try await translator.translateBatch(sentences)
            } else {
                translated = [try await translator.translate(text)]
            }
            let translation = translated
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            guard status == .listening,
                  isAppInBackground,
                  generation == currentGeneration,
                  !translation.isEmpty
            else { return }
            lastRecognizedText = text
            // 屏幕内容翻译的浮窗只显示译文：按原句换行的整段译文一次性上屏。
            pip.updateLiveTranslation(translation, forSource: text)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            pip.log("屏幕识别翻译（\(text.count)字，\(sentences.count)句，端到端 +\(ms)ms）：\(Self.preview(translation))")
        } catch {
            pip.log("翻译失败：\(error.localizedDescription)")
        }
    }

    /// 按归一化选区裁切共享画面（CGImage 裁剪坐标原点在左上角，y 向下）。
    private func crop(_ image: CGImage, to normalized: CGRect) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let rect = CGRect(
            x: floor(normalized.minX * width),
            y: floor(normalized.minY * height),
            width: max(1, floor(normalized.width * width)),
            height: max(1, floor(normalized.height * height))
        ).intersection(bounds)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return nil }
        return image.cropping(to: rect.integral)
    }

    private static func preview(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " / ")
        return flat.count > 40 ? String(flat.prefix(40)) + "…" : flat
    }

    // MARK: - OCR 文本 → 原文句子

    /// 把屏幕 OCR 文本整理成「原文句子」数组，供逐句翻译并在浮窗里按原句换行：
    /// 1. 按换行拆出 OCR 的视觉行；
    /// 2. 把视觉折行拼回段落（行尾连字符去连字符、中文直接相连、拉丁文之间补空格）；
    /// 3. 按句末标点切句（排除小数点与常见缩写）；整段没有任何句末标点时退回按 OCR 行分段。
    static func sentenceSegments(fromOCRText text: String) -> [String] {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return [] }

        var paragraph = ""
        for line in lines {
            guard let last = paragraph.last, let first = line.first else {
                paragraph += line
                continue
            }
            if last == "-", first.isLowercase {
                paragraph.removeLast()
                paragraph += line
            } else if Self.isCJKText(last) || Self.isCJKText(first) {
                paragraph += line
            } else {
                paragraph += " " + line
            }
        }

        let sentences = Self.splitSentences(paragraph)
        if sentences.count > 1 || Self.containsSentenceTerminator(paragraph) {
            return sentences
        }
        return lines
    }

    /// 按句末标点切句；紧跟的闭引号 / 闭括号并入前一句。
    private static func splitSentences(_ text: String) -> [String] {
        let chars = Array(text)
        var sentences: [String] = []
        var current = ""
        var index = 0
        while index < chars.count {
            current.append(chars[index])
            let isTerminator = Self.isSentenceTerminator(chars, at: index)
            index += 1
            guard isTerminator else { continue }
            while index < chars.count, Self.closingSentencePunctuation.contains(chars[index]) {
                current.append(chars[index])
                index += 1
            }
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { sentences.append(trimmed) }
            current = ""
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences
    }

    private static let sentenceTerminators: Set<Character> = ["。", "！", "？", "!", "?", "；", ";"]
    private static let closingSentencePunctuation: Set<Character> = [
        "”", "’", "」", "』", "）", "】", "》", "〉", ")", "]", "}", "\""
    ]
    /// 常见英文缩写：其后句点不视为句末。
    private static let sentenceAbbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "no", "fig",
        "etc", "eg", "ie", "e.g", "i.e", "a.m", "p.m", "u.s", "u.k"
    ]

    private static func isSentenceTerminator(_ chars: [Character], at index: Int) -> Bool {
        let character = chars[index]
        if sentenceTerminators.contains(character) { return true }
        guard character == "." else { return false }
        // 小数点（3.5）、域名 / 编号中的句点不切句：后面不是空白或已是文本结尾。
        if index > 0, chars[index - 1].isNumber { return false }
        if index + 1 < chars.count {
            let next = chars[index + 1]
            guard next.isWhitespace || next.isNewline else { return false }
        }
        var start = index
        while start > 0, (chars[start - 1].isLetter || chars[start - 1] == ".") {
            start -= 1
        }
        let word = String(chars[start..<index]).lowercased()
        if sentenceAbbreviations.contains(word) { return false }
        // 单个大写字母（人名缩写 J. / 机构缩写 U.S. 等）后的句点不切句。
        if word.count == 1, let only = chars[start..<index].first, only.isUppercase { return false }
        return true
    }

    private static func containsSentenceTerminator(_ text: String) -> Bool {
        let chars = Array(text)
        for index in chars.indices where Self.isSentenceTerminator(chars, at: index) {
            return true
        }
        return false
    }

    private static func isCJKText(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x3000...0x303F).contains(value)
            || (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
            || (0xFF00...0xFFEF).contains(value)
    }

    // MARK: - 清理

    private func cleanup() async {
        guard !isCleaningUp else { return }
        isCleaningUp = true
        defer { isCleaningUp = false }
        // 先立刻关闭画中画浮窗，避免等待采集收尾时浮窗迟迟不消失。
        pip.stop()
        warmupTask?.cancel()
        warmupTask = nil
        stopObservingAppLifecycle()
        generation &+= 1
        isProcessingFrame = false
        pendingFrame = nil
        lastRecognizedText = ""
        // 先摘掉回调，避免停止采集时再次触发 onStopped 形成递归。
        capture.onFrame = nil
        capture.onBuffer = nil
        capture.onCaptureStarting = nil
        capture.onStarted = nil
        capture.onStopped = nil
        capture.onLog = nil
        capture.prepareAttempt = nil
        await capture.stop()
        translator = nil
        keepAlive.stop()
        // 停用本 App 的音频会话并通知其他 App，尽快恢复其他 App 的声音播放。
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: - 前置检查（与沉浸式翻译一致）

    private func ensureTranslationAvailable() async throws {
        let pair = sourceLanguage.pairTitle(direction: direction)
        let source = sourceLanguage.resolvedTranslationSourceLanguage(direction: direction)
        let target = sourceLanguage.resolvedTranslationTargetLanguage(direction: direction)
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
}
