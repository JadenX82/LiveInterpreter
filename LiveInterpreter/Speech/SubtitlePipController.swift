import AVFoundation
import AVKit
import Combine
import ObjectiveC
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
    /// 画中画被用户手动关闭或意外退出时的回调（主动调用 stop() 不触发），
    /// 宿主据此结束采集并提示用户结束屏幕共享。
    var onDidStop: (() -> Void)?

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

    /// 已翻译完成的句子（旧 → 新），上下两个窗格各自向上滚动显示。
    private var history: [PipSubtitleLine] = []
    /// 历史句的单调 id：保证同一条字幕在滚动淘汰 / 替换时标识稳定。
    private var nextLineID = 1
    /// 正在识别（未定稿）的原文，显示在原文区最底部。
    private var liveSource = ""
    /// 实时原文对应的临时译文（未定稿），显示在译文区最底部，先出译文降低体感延迟。
    private var liveTranslation = ""
    /// 临时译文对应的原文快照：用于判断它是否已经过期（原文已切到新的一句时清掉，避免与定稿译文重复）。
    private var liveTranslationSource = ""
    /// 滚动动画是否已排下一帧，避免重复调度。
    private var animationFrameScheduled = false
    /// 系统给出的浮窗显示尺寸（didTransitionToRenderSize）。实际渲染按 renderScale 超采样，
    /// 否则 380×211 之类的低分辨率帧被放大显示，文字会明显发虚。
    private var displaySize = CGSize(width: 320, height: 180)
    private let renderScale: CGFloat = 3
    private static let maxHistoryLines = 6
    /// didTransitionToRenderSize 连续回调时合并成一次重绘。
    private var pendingSizeRefresh: DispatchWorkItem?
    /// 实时原文更新很快（转写会不断吐出片段），合并节流避免频繁渲染高分辨率整帧。
    private var lastLiveRenderAt = Date.distantPast
    private var pendingLiveRefresh: DispatchWorkItem?
    private var renderSize: CGSize {
        CGSize(width: displaySize.width * renderScale, height: displaySize.height * renderScale)
    }
    private var frameIndex: Int64 = 0
    private var isPaused = false
    /// 本次启动是否已收到 willStart 回调（看门狗据此判断系统是否真的受理了启动请求）。
    private var willStartNotified = false
    /// 是否是宿主主动调用 stop() 触发的停止（避免把主动停止误当成用户关窗弹提示）。
    private var isStoppingByHost = false
    /// 启动画中画前 window 上已有的直接子视图，用于识别系统随后插入的占位层。
    private var preStartWindowSubviews: Set<ObjectIdentifier> = []
    /// 占位层清理轮询的代号：启动成功 / 停止时自增，让旧的轮询自动退出。
    private var placeholderCleanupGeneration = 0
    /// stop 后等待 didStop 的兜底任务：系统未回调时强制收尾。
    private var stopFallbackWorkItem: DispatchWorkItem?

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
        willStartNotified = false
        isStoppingByHost = false
        // 每次启动浮窗都从空白字幕开始，绝不残留上一次翻译的内容。
        resetSubtitles()

        // PiP 强制要求「已激活的 .playback 音频会话」，否则启动静默失败。
        let session = AVAudioSession.sharedInstance()
        do {
            log("启动画中画前 otherAudio=\(session.isOtherAudioPlaying)")
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
            log("音频会话激活成功（.playback + .moviePlayback + .mixWithOthers，otherAudio=\(session.isOtherAudioPlaying)）")
        } catch {
            lastErrorMessage = "音频会话激活失败：\(error.localizedDescription)"
            log("音频会话激活失败：\(error.localizedDescription)")
        }

        // displayLayer 上屏：必须真正「可见」且不被遮挡，否则系统静默忽略启动。
        attachSourceView()
        guard sourceView.superview != nil else {
            lastErrorMessage = "画中画源视图未能上屏"
            log("sourceView 未加入 window，启动中止")
            return
        }

        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        // 只在控制器创建时配置一次：与 Agora 商用 SDK 的 AgoraPIPController 做法一致。
        // 不要再在 willStart / didStart 里重复设置——系统已建好浮窗 UI 后再改 controlsStyle，
        // 会把关闭按钮一起隐藏，点击浮窗被系统当成「返回 App」而直接退出画中画。
        configureControlsOnce(for: controller)
        pipController = controller

        // 先喂一帧，避免启动瞬间黑屏。
        refresh()

        let ready = displayLayer.isReadyForDisplay
        log("首帧入队：isReadyForDisplay=\(ready)，readyForMoreMediaData=\(displayLayer.isReadyForMoreMediaData)，layerStatus=\(displayLayer.status.rawValue)")
        log("App 状态：applicationState=\(UIApplication.shared.applicationState.rawValue)，sceneActivation=\(Self.sceneActivationDescription)")
        log("isPictureInPicturePossible=\(controller.isPictureInPicturePossible)")
        if !controller.isPictureInPicturePossible {
            lastErrorMessage = "当前上下文暂不支持画中画（音频会话或后台模式未就绪）"
        }

        // 关键：displayLayer 的首帧要等下一轮 RunLoop 才真正渲染出来。
        // 之前同步 enqueue 后立刻 startPictureInPicture()，系统在「内容源尚未 ready」时
        // 会直接忽略启动请求（既不回调 willStart，也不回调 failed）。
        // 这里等 isReadyForDisplay 变 true（最多 1.2s）后再启动。
        waitUntilDisplayLayerReady(deadline: Date().addingTimeInterval(1.2)) { [weak self] ready in
            guard let self, let controller = self.pipController else { return }
            self.log("等待结束：displayLayer.isReadyForDisplay=\(ready)，准备启动")
            self.log("启动前：possible=\(controller.isPictureInPicturePossible)，app=\(UIApplication.shared.applicationState.rawValue)，sceneActivation=\(Self.sceneActivationDescription)")
            controller.startPictureInPicture()
            self.log("startPictureInPicture() 已调用")
            self.startWatchdog()
        }
    }

    /// 请求系统关闭画中画浮窗（与用户在浮窗上关闭走同一套系统关闭流程）。
    /// 返回 true 表示已交给系统关闭，didStop 回调后会由 onDidStop 统一触发宿主收尾；
    /// 返回 false 表示当前没有浮窗，调用方需要自行收尾。
    /// 关键：调用 stopPictureInPicture() 后必须保留控制器引用直到 didStop 回调，
    /// 否则系统收拢浮窗的动画会丢失宿主而拖慢（表现为点了结束后浮窗迟迟不消失）。
    @discardableResult
    func stop() -> Bool {
        log("stop() 调用")
        // 宿主主动停止：系统关闭途中不再走「返回 App」还原；收尾逻辑与手动关闭统一由 onDidStop 触发。
        isStoppingByHost = true
        stopFallbackWorkItem?.cancel()
        stopFallbackWorkItem = nil
        placeholderCleanupGeneration += 1
        pendingSizeRefresh?.cancel()
        pendingSizeRefresh = nil
        pendingLiveRefresh?.cancel()
        pendingLiveRefresh = nil
        isActive = false
        guard let controller = pipController else {
            finishStop()
            return false
        }
        // 画中画还没真正启动（启动途中被结束）：没有系统浮窗需要关闭，直接交给调用方收尾。
        guard controller.isPictureInPictureActive else {
            finishStop()
            return false
        }
        // 把透明锚点放到浮窗停靠位置：系统关闭浮窗时原地淡出，不会缩向角落或跳到屏幕顶部。
        attachSourceView(preStartAlpha: 0, atTop: false)
        controller.stopPictureInPicture()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isStoppingByHost, self.pipController === controller else { return }
            self.log("didStop 超时未回调，强制完成画中画收尾")
            self.finishStop()
            self.onDidStop?()
        }
        stopFallbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        return true
    }

    /// 统一收尾：释放控制器、移除源视图、清空字幕。可由 didStop 或兜底任务调用。
    private func finishStop() {
        stopFallbackWorkItem?.cancel()
        stopFallbackWorkItem = nil
        placeholderCleanupGeneration += 1
        pendingSizeRefresh?.cancel()
        pendingSizeRefresh = nil
        pendingLiveRefresh?.cancel()
        pendingLiveRefresh = nil
        isStoppingByHost = false
        isActive = false
        pipController = nil
        cleanupSourceView()
        displayLayer.flush()
        resetSubtitles()
    }

    /// 更新正在识别的实时原文（未定稿），显示在原文区最底部；不写入历史。
    /// 保留当前临时译文，等对应的新译文到达后再替换，避免译文区闪烁。
    func updateLiveSource(_ text: String) {
        liveSource = text
        guard isActive else { return }
        let now = Date()
        if now.timeIntervalSince(lastLiveRenderAt) >= 0.12 {
            lastLiveRenderAt = now
            refresh()
            return
        }
        guard pendingLiveRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingLiveRefresh = nil
            self.lastLiveRenderAt = Date()
            self.refresh()
        }
        pendingLiveRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// 更新实时原文的临时译文（未定稿），显示在译文区最底部；定稿后由 appendSentence 落定。
    /// `source` 为该译文对应的原文快照，用于后续判断译文是否已过期。
    func updateLiveTranslation(_ translation: String, forSource source: String) {
        liveTranslation = translation
        liveTranslationSource = source
        guard isActive else { return }
        pendingLiveRefresh?.cancel()
        pendingLiveRefresh = nil
        lastLiveRenderAt = Date()
        refresh()
    }

    /// 追加一句已翻译完成的字幕：旧句自动向上滚动，最新一句贴底显示。
    func appendSentence(source: String, translation: String) {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty || !translation.isEmpty else { return }

        if let last = history.last, last.source == source {
            history[history.count - 1] = PipSubtitleLine(id: last.id, source: source, translation: translation)
        } else {
            history.append(PipSubtitleLine(id: nextLineID, source: source, translation: translation))
            nextLineID += 1
        }
        if history.count > Self.maxHistoryLines {
            history.removeFirst(history.count - Self.maxHistoryLines)
        }
        // 新一句已定稿：清掉已并入定稿的实时原文 / 临时译文；
        // 若原文已切到下一句、临时译文仍停留在这一句，也要清掉临时译文，避免与定稿译文重复显示。
        if liveSource.isEmpty || Self.textsOverlap(source, liveSource) {
            liveSource = ""
            liveTranslation = ""
            liveTranslationSource = ""
        } else if !liveTranslationSource.isEmpty, Self.textsOverlap(source, liveTranslationSource) {
            liveTranslation = ""
            liveTranslationSource = ""
        }
        pendingLiveRefresh?.cancel()
        pendingLiveRefresh = nil
        if isActive { refresh() }
    }

    /// 清空字幕历史（重新开启 / 停止时调用）。
    func resetSubtitles() {
        history.removeAll()
        nextLineID = 1
        liveSource = ""
        liveTranslation = ""
        liveTranslationSource = ""
        pendingLiveRefresh?.cancel()
        pendingLiveRefresh = nil
        renderer.resetScroll()
    }

    /// 两段文本是否属于同一句（相等或互为前缀 / 包含，覆盖实时文本增长与定稿标点微调）。
    private static func textsOverlap(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs.contains(rhs) || rhs.contains(lhs) || lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs)
    }

    // MARK: - 私有

    private func refresh() {
        guard pipController != nil, !isStoppingByHost else { return }
        frameIndex += 1
        let pts = CMTime(value: frameIndex, timescale: 30)
        guard let sampleBuffer = renderer.makeFrame(
            lines: history,
            liveSource: liveSource,
            liveTranslation: liveTranslation,
            appearance: appearance,
            size: renderSize,
            pts: pts
        ) else { return }
        displayLayer.flush()
        displayLayer.enqueue(sampleBuffer)
        // 有滚动动画时约 60fps 继续刷新，让新句平滑上滚而不是硬跳。
        if renderer.isAnimating {
            scheduleAnimationFrame()
        }
    }

    private func scheduleAnimationFrame() {
        guard !animationFrameScheduled else { return }
        animationFrameScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { [weak self] in
            guard let self else { return }
            self.animationFrameScheduled = false
            guard self.pipController != nil, self.renderer.isAnimating else { return }
            self.refresh()
        }
    }

    /// 源视图尺寸：只作为系统画中画弹入 / 收起的动画锚点，取很小一块以免系统占位快照在屏幕上形成残影。
    private static let sourceAnchorSize = CGSize(width: 16, height: 9)

    /// 把 sourceView（承载 displayLayer）挂到 key window 顶层。
    /// 1. 必须放在 window 顶层，否则系统判定「内容源不在屏幕上」，startPictureInPicture() 静默无响应；
    /// 2. 锚点保持很小并放在屏幕顶部居中：系统画中画从顶部弹出落到屏幕底部，
    ///    同时避免源视图尺寸接近浮窗、系统占位快照叠加时出现「双框重叠」残影；
    /// 3. alpha = preStartAlpha（start 传入 0），isHidden = false、isUserInteractionEnabled = false。
    private func attachSourceView(preStartAlpha: CGFloat = 0, atTop: Bool = true) {
        guard let window = Self.keyWindow else {
            log("未找到 keyWindow，画中画可能无法启动")
            return
        }
        sourceView.alpha = preStartAlpha
        sourceView.isHidden = false
        sourceView.isUserInteractionEnabled = false
        let size = Self.sourceAnchorSize
        let frame: CGRect
        if atTop {
            frame = CGRect(
                x: (window.bounds.width - size.width) / 2,
                y: window.bounds.minY,
                width: size.width,
                height: size.height
            )
        } else {
            // 关闭画中画时把锚点做成与浮窗停靠位置完全重合的透明矩形：
            // 系统收拢动画原地淡出，不再平移或缩小。
            frame = dockedAnchorFrame(in: window)
        }
        sourceView.frame = frame
        if sourceView.superview !== window {
            window.addSubview(sourceView)
        }
        sourceView.setNeedsLayout()
        sourceView.layoutIfNeeded()
        window.layoutIfNeeded()
        preStartWindowSubviews = Set(window.subviews.map(ObjectIdentifier.init))
        log("displayLayer 宿主视图已上屏（frame=\(sourceView.frame)，锚点=\(atTop ? "顶部" : "浮窗停靠位")，window 顶层，alpha=\(sourceView.alpha)）")
    }

    /// 浮窗停靠时的矩形：优先用 App 窗口树里检测到的画中画窗口真实 frame，
    /// 找不到时按当前浮窗渲染尺寸在屏幕底部居中估算（仅用作关闭动画锚点）。
    private func dockedAnchorFrame(in window: UIWindow) -> CGRect {
        if let detected = detectedPipWindowFrame(in: window) {
            return detected
        }
        let bounds = window.bounds
        let pipSize = CGSize(
            width: CGFloat(max(1, displaySize.width)),
            height: CGFloat(max(1, displaySize.height))
        )
        let width = min(bounds.width - 16, max(120, pipSize.width))
        let height = (width * pipSize.height / max(1, pipSize.width)).rounded()
        let bottomInset = window.safeAreaInsets.bottom + 12
        return CGRect(
            x: bounds.midX - width / 2,
            y: bounds.maxY - height - bottomInset,
            width: width,
            height: height
        )
    }

    /// 在 App 已连接场景的窗口里找系统画中画浮窗（非主窗口、位于屏幕下半部、宽高比与浮窗渲染尺寸一致）。
    private func detectedPipWindowFrame(in window: UIWindow) -> CGRect? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let aspect = CGFloat(max(1, displaySize.width)) / CGFloat(max(1, displaySize.height))
        for candidate in windows {
            guard candidate !== window, !candidate.isHidden, candidate.alpha > 0.01 else { continue }
            let frame = window.convert(candidate.frame, from: nil)
            guard frame.width > 100, frame.width <= window.bounds.width else { continue }
            guard frame.height > 1, abs(frame.width / frame.height - aspect) < 0.2 else { continue }
            guard frame.midY > window.bounds.midY else { continue }
            log("检测到画中画窗口：\(type(of: candidate)) frame=\(frame) level=\(candidate.windowLevel.rawValue)")
            return frame
        }
        return nil
    }

    /// 轮询等待 displayLayer 完成首帧渲染（isReadyForDisplay），超时返回 false。
    private func waitUntilDisplayLayerReady(deadline: Date, completion: @escaping (Bool) -> Void) {
        if displayLayer.isReadyForDisplay || Date() >= deadline {
            completion(displayLayer.isReadyForDisplay)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self else { completion(false); return }
            self.waitUntilDisplayLayerReady(deadline: deadline, completion: completion)
        }
    }

    /// 启动看门狗：若 0.8s 内系统连 willStart 都没回调，先把源视图恢复为 alpha=1（兜底：系统可能因
    /// 源视图完全透明而不受理启动），再重试一次 startPictureInPicture()；再等 1.2s 仍无响应，
    /// 就把关键状态写进日志并上报错误，避免「点了没反应」无从排查。
    private func startWatchdog() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, let controller = self.pipController,
                  !self.willStartNotified, !controller.isPictureInPictureActive,
                  !self.isStoppingByHost else { return }
            let previousAlpha = self.sourceView.alpha
            if previousAlpha < 1 {
                self.sourceView.alpha = 1
                self.log("alpha=\(previousAlpha) 未被系统受理，已恢复 alpha=1 重试")
            }
            self.log("0.8s 内未收到 willStart，重试一次 startPictureInPicture()（app=\(UIApplication.shared.applicationState.rawValue)，possible=\(controller.isPictureInPicturePossible)，readyForDisplay=\(self.displayLayer.isReadyForDisplay)，layerStatus=\(self.displayLayer.status.rawValue)，alpha=\(self.sourceView.alpha)）")
            controller.startPictureInPicture()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, let controller = self.pipController,
                      !self.willStartNotified, !controller.isPictureInPictureActive else { return }
                self.log("重试后仍无回调：app=\(UIApplication.shared.applicationState.rawValue)，possible=\(controller.isPictureInPicturePossible)，readyForDisplay=\(self.displayLayer.isReadyForDisplay)，layerStatus=\(self.displayLayer.status.rawValue)，sourceInWindow=\(self.sourceView.superview != nil)，sourceHidden=\(self.sourceView.isHidden)，sourceAlpha=\(self.sourceView.alpha)")
                if self.lastErrorMessage == nil {
                    self.lastErrorMessage = "画中画启动无响应（系统未回调）"
                    self.onError?("画中画启动无响应（系统未回调）")
                }
            }
        }
    }

    private static var sceneActivationDescription: String {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .map { "\($0.activationState)" }
            .joined(separator: ",")
    }

    /// 画中画启动完成后的收尾清理。
    ///
    /// 系统的「此视频正以画中画播放。」占位文案及底部 16:9 起飞源视图只在启动过渡期间出场，
    /// 启动成功后系统已接管图层渲染，这里把源视图设为近乎透明并移出屏幕（保留原尺寸，
    /// 避免改变 displayLayer.bounds 影响渲染），再清掉系统占位层。
    private func concealSourceViewAfterStart() {
        let size = sourceView.bounds.size
        sourceView.alpha = 0.001
        sourceView.frame = CGRect(x: -size.width, y: -size.height, width: size.width, height: size.height)
        for subview in sourceView.subviews {
            subview.isHidden = true
        }
        log("已隐藏源视图并移出屏幕，去除系统画中画占位文案")
        // 启动已成功：停止高频清理，之后只做只针对占位文案的定向清理，避免误隐藏授权弹窗 / 共享面板。
        placeholderCleanupGeneration += 1
        hideSystemPlaceholder(aggressive: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.pipController != nil else { return }
            self.hideSystemPlaceholder(aggressive: false)
        }
    }

    /// 启动过渡期间高频清理系统占位快照：系统可能在 willStart 后的任意时刻重新叠加
    /// 一张与画中画窗口重叠的占位快照，造成「起始位置两个框重叠闪一下」的残影。
    private func beginPlaceholderCleanup() {
        placeholderCleanupGeneration += 1
        let generation = placeholderCleanupGeneration
        hideSystemPlaceholder(aggressive: true)
        stepPlaceholderCleanup(generation: generation, remainingSteps: 80)
    }

    private func stepPlaceholderCleanup(generation: Int, remainingSteps: Int) {
        guard remainingSteps > 0, pipController != nil, !isActive,
              generation == placeholderCleanupGeneration else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
            guard let self, self.pipController != nil, !self.isActive,
                  generation == self.placeholderCleanupGeneration else { return }
            self.hideSystemPlaceholder(aggressive: true)
            self.stepPlaceholderCleanup(generation: generation, remainingSteps: remainingSteps - 1)
        }
    }

    /// 隐藏系统插入的「此视频正以画中画播放。」占位层。
    /// aggressive=true 时额外隐藏 window 上新增的直接子视图（仅启动过渡期使用）。
    private func hideSystemPlaceholder(aggressive: Bool = true) {
        guard let window = sourceView.superview ?? Self.keyWindow else { return }
        var hidden = 0
        // 源视图上若被系统叠了占位子视图，先隐藏它们。
        for subview in sourceView.subviews where !subview.isHidden {
            subview.isHidden = true
            hidden += 1
        }
        if aggressive {
            // 启动过渡期 window 上新出现的直接子视图（非我们的源视图）基本就是系统占位层。
            for subview in window.subviews
            where subview !== sourceView && !preStartWindowSubviews.contains(ObjectIdentifier(subview)) {
                subview.isHidden = true
                hidden += 1
            }
        }
        // 文本匹配兜底：占位层若嵌在既有视图内部也能找到。
        for view in Self.placeholderViews(in: window) where view !== sourceView {
            view.isHidden = true
            hidden += 1
        }
        if hidden > 0, aggressive {
            log("已隐藏系统画中画占位层（\(hidden) 处）")
        }
    }

    private static func placeholderViews(in view: UIView) -> [UIView] {
        var found: [UIView] = []
        if let label = view as? UILabel, let text = label.text,
           text.contains("画中画") || text.lowercased().contains("picture in picture") {
            found.append(label)
        } else if let accessibility = view.accessibilityLabel,
                  accessibility.contains("画中画") || accessibility.lowercased().contains("picture in picture") {
            found.append(view)
        }
        for subview in view.subviews {
            found.append(contentsOf: placeholderViews(in: subview))
        }
        return found
    }

    /// 从 window 中移除 sourceView。
    private func cleanupSourceView() {
        sourceView.removeFromSuperview()
    }

    /// 隐藏浮窗上无用的系统播放控件（快进/快退 10 秒、播放/暂停、直播角标、进度条），保留关闭/恢复按钮。
    /// - `requiresLinearPlayback = true`：公开 API，禁止跳转/拖动进度；
    /// - `controlsStyle = 1`：私有 KVC，隐藏播放控制与进度条（0=全部显示，1=隐藏播放控件，2=全部隐藏）。
    ///   关键：只在控制器创建时设置一次（与 Agora `AgoraPIPController setup:` 完全一致）。
    ///   iOS 26 上若在 willStart/didStart 之后再设置一次，会把关闭按钮一并隐藏，点击浮窗即触发
    ///   restoreUserInterfaceForPictureInPictureStop 并停止画中画——这就是之前「点一下浮窗就退出」的原因。
    ///   运行时先确认实例存在 `_controlsStyle` 变量再写，未来系统移除该属性时安全跳过。
    private func configureControlsOnce(for controller: AVPictureInPictureController) {
        controller.requiresLinearPlayback = true
        guard Self.supportsControlsStyle(on: controller) else {
            log("控件样式：系统未提供 controlsStyle，仅启用 requiresLinearPlayback=true")
            return
        }
        controller.setValue(NSNumber(value: 1), forKey: "controlsStyle")
        if let applied = controller.value(forKey: "controlsStyle") as? NSNumber {
            log("控件样式：已一次性设置 controlsStyle=1（回读=\(applied.intValue)）+ requiresLinearPlayback=true")
        } else {
            log("控件样式：已一次性设置 controlsStyle=1 + requiresLinearPlayback=true")
        }
    }

    private static func supportsControlsStyle(on controller: AVPictureInPictureController) -> Bool {
        var current: AnyClass? = type(of: controller)
        while let cls = current {
            if class_getInstanceVariable(cls, "_controlsStyle") != nil { return true }
            current = class_getSuperclass(cls)
        }
        return false
    }

    /// 诊断：记录启动后的 App 窗口数量与各窗口类名 / 位置（用于确认画中画浮窗是否在 App 窗口树内）。
    private func logWindowSummary(reason: String) {
        let all = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let details = all.map { w in
            "\(type(of: w)) frame=\(w.frame) level=\(w.windowLevel.rawValue) alpha=\(w.alpha) hidden=\(w.isHidden) key=\(w.isKeyWindow)"
        }.joined(separator: " | ")
        log("窗口摘要[\(reason)] App 窗口总数=\(all.count) \(details)")
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    /// 记录一条诊断日志（也供 ImmersiveInterpreter 写入采集/转写/翻译环节的事件）。
    func log(_ message: String) {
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
        willStartNotified = true
        log("willStartPictureInPicture：系统已受理启动")
        // 注意：这里不要再设置 controlsStyle（只在创建控制器时设置一次），否则 iOS 26 会把关闭按钮一起隐藏。
        // 占位文案在 willStart 阶段就会叠加在源视图上：以 25ms 间隔持续清理到 didStart，
        // 避免过渡期间残留快照与画中画窗口重叠形成双框残影。
        beginPlaceholderCleanup()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        log("didStartPictureInPicture：画中画已启动")
        lastErrorMessage = nil
        isActive = true
        refresh()
        concealSourceViewAfterStart()
        // 诊断：启动后确认 App 侧窗口数量（PiP 浮窗由系统进程承载，不在 App 窗口树内）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.pipController != nil else { return }
            self.logWindowSummary(reason: "didStart+0.8s")
        }
        onDidStart?()
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        log("willStopPictureInPicture：画中画即将停止")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        log("didStopPictureInPicture：画中画已停止")
        finishStop()
        // 无论是宿主主动停止还是用户手动关闭画中画，都走同一条收尾链路：
        // onDidStop → 宿主 handlePictureInPictureClosed → cleanup。
        onDidStop?()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        log("failedToStartPictureInPicture：\(error.localizedDescription)")
        lastErrorMessage = error.localizedDescription
        onError?(error.localizedDescription)
        finishStop()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        log("restoreUserInterfaceForPictureInPictureStop：收到返回 App 请求（applicationState=\(UIApplication.shared.applicationState.rawValue)）")
        // 宿主主动停止时直接完成，不再触发还原动画（否则收拢到锚点会拖慢关闭）。
        if isStoppingByHost {
            log("restore 请求：宿主主动停止，直接完成")
            completionHandler(true)
            return
        }
        // 兜底：画中画浮窗悬浮在本 App 页面上方时 App 仍在前台（PiP 是系统浮层，不会切走 App）。
        // 若系统在控件被精简后把「点一下浮窗」误判成返回 App，这里拒绝还原，保持浮窗不退出；
        // 用户可用页内「停止」按钮停止，或把浮窗拖到屏幕底部关闭。
        // 只有 App 确实在后台（用户正在其他 App 里，主动点浮窗的「返回 App」）才允许还原。
        if UIApplication.shared.applicationState != .background {
            log("restore 请求：App 不在后台，拒绝还原并保持浮窗（避免点击浮窗误退出）")
            completionHandler(false)
            return
        }
        // 用户点 PiP 的「返回 App」：把 displayLayer 重新挂回 key window（此时恢复可见，便于缩回动画）。
        attachSourceView(preStartAlpha: 1)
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
        displaySize = size
        // 系统会连续回调多次尺寸变化，合并成一次高分辨率重绘，避免每帧都渲染 3 倍图。
        pendingSizeRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSizeRefresh = nil
            self?.refresh()
        }
        pendingSizeRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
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
