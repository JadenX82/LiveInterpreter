import AVFoundation
import AVKit
import Combine
import UIKit

/// 沉浸式翻译浮窗：用画中画（PiP）把「原文 + 译文」悬浮在其他 App 之上。
/// 原理：把字幕渲染成视频帧喂给 AVSampleBufferDisplayLayer，再通过 AVPictureInPictureVideoCallViewController
/// 呈现到系统画中画窗口。这是 iOS 15+ 视频通话画中画的标准方案（iOS 上唯一可靠的
/// AVSampleBufferDisplayLayer 画中画方式；直接 sampleBufferDisplayLayer 构造器是 macOS 用的，
/// 在 iOS 上会静默失败）。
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

    /// 画中画内容源视图：以 AVSampleBufferDisplayLayer 作为 backing layer，承载字幕帧。
    private let sourceView = SampleBufferVideoCallView()
    /// 画中画窗口的呈现控制器。
    private var videoCallViewController: AVPictureInPictureVideoCallViewController?
    /// 动画锚点 view：挂在 key window 上，供系统确定画中画动画的源 frame 与恢复目标。
    private weak var sourceAnchorView: UIView?
    private var pipController: AVPictureInPictureController?
    private let renderer = SubtitlePipRenderer()

    private var currentSource = ""
    private var currentTranslation = ""
    private var renderSize = CGSize(width: 480, height: 270)
    private var frameIndex: Int64 = 0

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

        // 画中画窗口内容：sourceView 挂到 AVPictureInPictureVideoCallViewController。
        sourceView.frame = CGRect(origin: .zero, size: renderSize)
        let videoCallVC = AVPictureInPictureVideoCallViewController()
        videoCallVC.preferredContentSize = renderSize
        videoCallVC.view.addSubview(sourceView)
        sourceView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoCallViewController = videoCallVC

        // 动画锚点：挂到 key window，作为画中画动画的源 frame / 恢复目标。
        attachAnchor()

        let contentSource = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceAnchorView ?? sourceView,
            contentViewController: videoCallVC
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
        videoCallViewController = nil
        detachAnchor()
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

    /// 把动画锚点 view 挂到 key window（全屏透明 view，让画中画从全屏缩入角落）。
    private func attachAnchor() {
        guard let window = Self.keyWindow else {
            log("未找到 keyWindow，动画锚点回退为 sourceView")
            return
        }
        let anchor = UIView()
        anchor.isUserInteractionEnabled = false
        anchor.backgroundColor = .clear
        anchor.frame = window.bounds
        window.addSubview(anchor)
        sourceAnchorView = anchor
        log("动画锚点已挂到 keyWindow（frame=\(window.bounds)）")
    }

    private func detachAnchor() {
        sourceAnchorView?.removeFromSuperview()
        sourceAnchorView = nil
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
        videoCallViewController = nil
        detachAnchor()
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
        videoCallViewController = nil
        detachAnchor()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // 用户点 PiP 的“返回 App”：交给系统切回主界面即可。
        completionHandler(true)
    }
}

/// 源视图：layerClass 为 AVSampleBufferDisplayLayer，用于视频通话画中画的字幕渲染。
final class SampleBufferVideoCallView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }
}
