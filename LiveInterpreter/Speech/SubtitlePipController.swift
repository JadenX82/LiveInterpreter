import AVFoundation
import AVKit
import Combine
import UIKit

/// 沉浸式翻译浮窗：用画中画（PiP）把「原文 + 译文」悬浮在其他 App 之上。
/// 原理：把字幕渲染成视频帧喂给 AVSampleBufferDisplayLayer，再交给系统 PiP 展示。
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

    private let displayLayer = AVSampleBufferDisplayLayer()
    private var pipController: AVPictureInPictureController?
    private let renderer = SubtitlePipRenderer()

    private var currentSource = ""
    private var currentTranslation = ""
    private var renderSize = CGSize(width: 480, height: 270)
    private var frameIndex: Int64 = 0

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

        // PiP 即使内容是纯视频、没有音轨，也强制要求一个「已激活的 .playback 音频会话」，
        // 否则 startPictureInPicture() 会静默失败、isActive 永远为 false —— 表现就是开关点了没反应。
        let session = AVAudioSession.sharedInstance()
        do {
            // 纯字幕画中画无音轨，用默认 mode；.mixWithOthers 避免抢占其他 App（如视频）的声音。
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            log("音频会话激活成功（.playback + .mixWithOthers）")
        } catch {
            lastErrorMessage = "音频会话激活失败：\(error.localizedDescription)"
            log("音频会话激活失败：\(error.localizedDescription)")
        }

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

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension SubtitlePipController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        // 系统要求播放时补一帧，避免画中画窗口空白或只显示加载指示器。
        if playing {
            refresh()
        }
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        // 实时字幕流是「直播」性质：返回无限时长，避免系统判定“播放结束”而关闭浮窗，
        // 也避免因有限时长对不上当前时点而一直转加载圈。
        return CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        return false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        renderSize = CGSize(width: Int(newRenderSize.width), height: Int(newRenderSize.height))
        refresh()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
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
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // 用户点 PiP 的“返回 App”：交给系统切回主界面即可。
        completionHandler(true)
    }
}
