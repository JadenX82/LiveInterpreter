import AVFoundation
import AVKit
import Combine
import UIKit

/// 沉浸式翻译浮窗：用画中画（PiP）把「原文 + 译文」悬浮在其他 App 之上。
/// 方案：把字幕渲染成视频帧喂给 AVSampleBufferDisplayLayer，再通过
/// `AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:playbackDelegate:)`
/// 呈现到系统画中画窗口。这是 iOS 15+ 官方支持的「播放器式」画中画：
/// 前台调用 startPictureInPicture() 立即弹窗，App 本体保持全屏、不退后台，
/// 符合「App 需全屏、浮窗只显示字幕」的产品形态。
///
/// （视频通话方案 AVPictureInPictureVideoCallViewController 会把整个 App 缩小到角落，
///   且前台启动会延迟到 App 退后台才触发，不符合本需求，已弃用。）
@MainActor
final class SubtitlePipController: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isSupported = false
    /// 最近一次启动失败的提示，透出到主界面，方便定位「开关点了没反应」。
    @Published private(set) var lastErrorMessage: String?
    /// 画中画启动诊断日志：记录每一步，供真机排查「浮窗不弹」。
    @Published private(set) var diagnosticLog: [String] = []

    /// 启动失败时回调，供宿主（ImmersiveInterpreter）转发到界面。
    var onError: ((String) -> Void)?
    /// 画中画成功启动后的回调：宿主（ImmersiveInterpreter）据此再弹共享面板，
    /// 避免共享面板/授权弹窗在画中画启动途中弹出、把 App 切到 inactive 而打断启动。
    var onDidStart: (() -> Void)?

    /// 浮窗外观设置，改动后持久化并（若浮窗已开启）立即重绘。
    @Published var appearance: PipAppearance {
        didSet {
            guard appearance != oldValue else { return }
            Self.save(appearance)
            if isActive { refresh() }
        }
    }

    private static let themeKey = "pip.theme"
    private static let showSourceKey = "pip.showSource"
    private static let fontSizeKey = "pip.fontSize"

    /// 承载 AVSampleBufferDisplayLayer 的宿主视图。displayLayer 必须「上屏」（挂到 window 视图层级），
    /// 否则 startPictureInPicture() 会因「内容源不在屏幕上」而静默无响应。
    private let sourceView = SampleBufferVideoCallView()
    private var pipController: AVPictureInPictureController?
    private let renderer = SubtitlePipRenderer()

    private var currentSource = ""
    private var currentTranslation = ""
    private var renderSize = CGSize(width: 480, height: 270)
    private var frameIndex: Int64 = 0
    private var isPaused = false

    private var displayLayer: AVSampleBufferDisplayLayer {
        sourceView.sampleBufferDisplayLayer
    }

    override init() {
        self.appearance = Self.load()
        super.init()
        isSupported = AVPictureInPictureController.isPictureInPictureSupported()
        displayLayer.videoGravity = .resizeAspect
        log("初始化完成，isPictureInPictureSupported=\(isSupported)")
    }

    // MARK: - 控制

    /// 启动画中画浮窗。需在用户交互（按钮点击）中调用，否则系统可能拒绝启动。
    func start() {
        diagnosticLog.removeAll()
        log("start() 调用，isSupported=\(isSupported)")
        guard isSupported, pipController == nil else {
            if !isSupported { log("isSupported=false，启动被拦截（开关应已禁用）") }
            if pipController != nil { log("pipController 已存在，重复启动被忽略") }
            return
        }
        lastErrorMessage = nil

        // PiP 强制要求「已激活的 .playback 音频会话」，否则启动静默失败。
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            log("音频会话激活成功（.playback + .mixWithOthers）")
        } catch {
            lastErrorMessage = "音频会话激活失败：\(error.localizedDescription)"
            log("音频会话激活失败：\(error.localizedDescription)")
        }

        // displayLayer 上屏：挂到 key window 最底层，满足「内容源必须在屏幕上」的硬性要求。
        attachSourceView()

        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        pipController = controller

        // 先喂一帧，避免启动瞬间黑屏。
        refresh()

        log("isPictureInPicturePossible=\(controller.isPictureInPicturePossible)")
        if !controller.isPictureInPicturePossible {
            lastErrorMessage = "当前上下文暂不支持画中画（音频会话或后台模式未就绪）"
        }
        controller.startPictureInPicture()
        log("startPictureInPicture() 已调用")
    }

    /// 停止画中画浮窗。
    func stop() {
        log("stop() 调用")
        pipController?.stopPictureInPicture()
        pipController = nil
        cleanupSourceView()
        isActive = false
        displayLayer.flush()
    }

    /// 更新当前字幕；浮窗已开启时立即重绘。
    func update(source: String, translation: String) {
        currentSource = source
        currentTranslation = translation
        if isActive { refresh() }
    }

    // MARK: - 私有

    private func refresh() {
        guard pipController != nil else { return }
        frameIndex += 1
        let pts = CMTime(value: frameIndex, timescale: 30)
        guard let sampleBuffer = renderer.makeFrame(
            source: currentSource,
            translation: currentTranslation,
            appearance: appearance,
            size: renderSize,
            pts: pts
        ) else { return }
        displayLayer.flush()
        displayLayer.enqueue(sampleBuffer)
    }

    /// 把 sourceView（承载 displayLayer）挂到 key window 最底层，让它在视图层级中「上屏」。
    /// 关键：源视图必须「非全屏」——Apple 文档明确「源视图全屏 → 用户退后台时画中画自动启动」，
    /// 若用全屏 frame，前台 startPictureInPicture() 会被系统挂起、延迟到退后台才触发（表现就是「必须退后台才弹窗」）。
    /// 因此这里用字幕帧的渲染尺寸（16:9 小窗口）作 frame，插到最底层不遮挡 App 界面。
    private func attachSourceView() {
        guard let window = Self.keyWindow else {
            log("未找到 keyWindow，画中画可能无法启动")
            return
        }
        sourceView.frame = CGRect(origin: .zero, size: renderSize)
        sourceView.alpha = 1
        window.insertSubview(sourceView, at: 0)
        log("displayLayer 宿主视图已挂到 keyWindow（frame=\(sourceView.frame)，非全屏）")
    }

    /// 从 window 中移除 sourceView。
    private func cleanupSourceView() {
        sourceView.removeFromSuperview()
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    private func log(_ message: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        diagnosticLog.append("[\(stamp)] \(message)")
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    // MARK: - 持久化

    private static func load() -> PipAppearance {
        var appearance = PipAppearance()
        if let theme = UserDefaults.standard.string(forKey: themeKey).flatMap(PipTheme.init(rawValue:)) {
            appearance.theme = theme
        }
        if let fontSize = UserDefaults.standard.string(forKey: fontSizeKey).flatMap(PipFontSize.init(rawValue:)) {
            appearance.fontSize = fontSize
        }
        if UserDefaults.standard.object(forKey: showSourceKey) != nil {
            appearance.showSource = UserDefaults.standard.bool(forKey: showSourceKey)
        }
        return appearance
    }

    private static func save(_ appearance: PipAppearance) {
        UserDefaults.standard.set(appearance.theme.rawValue, forKey: themeKey)
        UserDefaults.standard.set(appearance.showSource, forKey: showSourceKey)
        UserDefaults.standard.set(appearance.fontSize.rawValue, forKey: fontSizeKey)
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension SubtitlePipController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        log("willStartPictureInPicture：系统开始处理画中画启动")
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        log("didStartPictureInPicture：画中画已启动")
        lastErrorMessage = nil
        isActive = true
        refresh()
        onDidStart?()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        log("didStopPictureInPicture：画中画已停止")
        isActive = false
        pipController = nil
        cleanupSourceView()
        displayLayer.flush()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        log("failedToStartPictureInPicture：\(error.localizedDescription)")
        lastErrorMessage = error.localizedDescription
        onError?(error.localizedDescription)
        isActive = false
        pipController = nil
        cleanupSourceView()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // 用户点 PiP 的「返回 App」：把 displayLayer 重新挂回 key window。
        attachSourceView()
        completionHandler(true)
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension SubtitlePipController: AVPictureInPictureSampleBufferPlaybackDelegate {
    /// 用户点画中画窗口的播放 / 暂停按钮：字幕流无暂停语义，收到播放请求时补一帧确保有内容。
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        log("setPlaying(\(playing))")
        isPaused = !playing
        if playing { refresh() }
    }

    /// 返回可播放时间范围。字幕是「直播式」内容，用无限时长表示持续可用，避免系统判定播放结束而关闭浮窗。
    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    /// 字幕流始终处于「播放中」，返回 false 让画中画 UI 显示播放状态。
    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        isPaused
    }

    /// 画中画窗口尺寸变化（如双指缩放）：更新渲染尺寸并按新尺寸重绘字幕。
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        let size = CGSize(width: Int(newRenderSize.width), height: Int(newRenderSize.height))
        log("didTransitionToRenderSize：\(size)")
        guard size.width > 0, size.height > 0 else { return }
        self.renderSize = size
        refresh()
    }

    /// 用户点快进 / 快退：字幕流不支持跳转，直接完成。
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        log("skipByInterval（忽略）")
        completionHandler()
    }
}

/// 源视图：layerClass 为 AVSampleBufferDisplayLayer，承载字幕帧并作为画中画内容源。
final class SampleBufferVideoCallView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }
}
