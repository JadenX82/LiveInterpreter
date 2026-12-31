import ActivityKit
import Foundation

/// 管理实时活动（灵动岛 + 锁屏状态卡片）。
/// 只展示「当前在跑哪个功能 + 是否暂停 + 语言方向 + 计时」，不携带字幕内容。
/// 每个功能模块（同传 / 对话 / 沉浸式）各持有一个实例，运行时互不干扰。
@MainActor
final class LiveActivityController {
    private var activity: Activity<TranslationActivityAttributes>?
    private var feature: TranslationFeature = .simultaneous
    private var languagePair = ""
    private var isPaused = false
    private var startedAt = Date()
    private var updatedAt = Date()
    /// 灵动岛声波相位与驱动任务：同传聆听中每 0.8 秒递增一次相位并刷新实时活动，
    /// 灵动岛里的声波柱随相位改变高度，形成起伏动画（实时活动不支持常驻循环动画，只能靠状态更新驱动）。
    private var wavePhase = 0
    private var waveTask: Task<Void, Never>?

    /// 当前是否有实时活动在显示（供控制指令判断是否属于自己）。
    var isActive: Bool { activity != nil }

    /// 灵动岛 / 锁屏按钮触发的控制指令回调，由持有它的功能模块设置。
    var onCommand: ((LiveActivityCommand) -> Void)?

    private var commandObserver: NSObjectProtocol?

    init() {
        commandObserver = NotificationCenter.default.addObserver(
            forName: .liveActivityControl,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?["command"] as? String,
                  let command = LiveActivityCommand(rawValue: raw)
            else { return }
            Task { @MainActor [weak self] in
                self?.onCommand?(command)
            }
        }
    }

    deinit {
        if let commandObserver {
            NotificationCenter.default.removeObserver(commandObserver)
        }
    }

    private func content() -> ActivityContent<TranslationActivityAttributes.ContentState> {
        ActivityContent(state: makeState(), staleDate: nil)
    }

    private func makeState() -> TranslationActivityAttributes.ContentState {
        TranslationActivityAttributes.ContentState(
            isPaused: isPaused,
            languagePair: languagePair,
            startedAt: startedAt,
            updatedAt: updatedAt,
            wavePhase: wavePhase
        )
    }

    /// 开始新的实时活动；顺手清掉上次残留的（App 被杀后活动可能还挂着）。
    func start(feature: TranslationFeature, languagePair: String) async {
        for stale in Activity<TranslationActivityAttributes>.activities {
            await stale.end(nil, dismissalPolicy: .immediate)
        }
        activity = nil
        self.feature = feature
        self.languagePair = languagePair
        isPaused = false
        wavePhase = 0
        startedAt = Date()
        updatedAt = startedAt

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("[LiveActivity] activities disabled")
            return
        }

        let attributes = TranslationActivityAttributes(feature: feature)
        do {
            activity = try Activity.request(attributes: attributes, content: content(), pushType: nil)
            startWaveLoop()
        } catch {
            // 实时活动失败不应该拖垮翻译主流程。
            print("[LiveActivity] request failed: \(error)")
        }
    }

    /// 暂停 / 继续：更新状态并刷新灵动岛与锁屏。
    func setPaused(_ paused: Bool) async {
        guard isPaused != paused else { return }
        isPaused = paused
        updatedAt = Date()
        if paused {
            stopWaveLoop()
        } else {
            startWaveLoop()
        }
        guard let activity else { return }
        await activity.update(content())
    }

    /// 结束后立即从灵动岛 / 锁屏移除。
    func end() async {
        stopWaveLoop()
        guard let activity else { return }
        self.activity = nil
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    // MARK: - 灵动岛声波动画

    /// 仅同声传译（声波图形）在聆听中驱动波形；暂停 / 结束时停掉。
    private func startWaveLoop() {
        guard feature == .simultaneous, !isPaused, activity != nil, waveTask == nil else { return }
        waveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 800_000_000)
                guard !Task.isCancelled, let self else { break }
                self.advanceWave()
            }
        }
    }

    private func stopWaveLoop() {
        waveTask?.cancel()
        waveTask = nil
    }

    private func advanceWave() {
        guard feature == .simultaneous, !isPaused, let activity else {
            stopWaveLoop()
            return
        }
        wavePhase = (wavePhase + 1) % 8
        let next = content()
        Task {
            await activity.update(next)
        }
    }
}
