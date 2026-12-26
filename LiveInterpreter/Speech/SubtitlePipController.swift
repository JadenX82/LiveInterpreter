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
    }

    // MARK: - 控制

    /// 启动画中画浮窗。需在用户交互（按钮点击）中调用，否则系统可能拒绝启动。
    func start() {
        guard isSupported, pipController == nil else { return }
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        pipController = controller

        // 先喂一帧，避免启动瞬间黑屏。
        refresh()
        controller.startPictureInPicture()
    }

    /// 停止画中画浮窗。
    func stop() {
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
        // 字幕流无需暂停/播放，忽略。
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        // 给一个足够长的时间范围，表示内容持续可用，避免系统判定“播放结束”而关闭浮窗。
        return CMTimeRange(start: .zero, duration: CMTime(seconds: 86_400, preferredTimescale: 600))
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
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = true
        refresh()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = false
        pipController = nil
        displayLayer.flush()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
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
