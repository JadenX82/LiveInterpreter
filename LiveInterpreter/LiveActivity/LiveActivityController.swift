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
    /// 灵动岛声波：4 根柱子的实时电平（0~1），由播报声音包络驱动（SpeechPlayer.onVoiceLevel）。
    private static let silentLevels: [Float] = [0, 0, 0, 0]
    private var waveLevels: [Float] = [0, 0, 0, 0]
    private var waveUpdateInFlight = false
    private var waveUpdatePending = false
    /// 聆听中兜底轻波动：一段时间没有播报声音时也让声波轻微呼吸，避免灵动岛图标看起来停住不动。
    private var idleWaveTask: Task<Void, Never>?
    private var lastVoiceAt = Date.distantPast
    private var idlePhase = 0.0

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
            waveLevels: waveLevels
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
        waveLevels = Self.silentLevels
        waveUpdateInFlight = false
        waveUpdatePending = false
        lastVoiceAt = Date.distantPast
        startedAt = Date()
        updatedAt = startedAt

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("[LiveActivity] activities disabled")
            return
        }

        let attributes = TranslationActivityAttributes(feature: feature)
        do {
            activity = try Activity.request(attributes: attributes, content: content(), pushType: nil)
            if feature == .simultaneous {
                startIdleWave()
            }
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
            waveLevels = Self.silentLevels
            stopIdleWave()
        } else if activity != nil {
            startIdleWave()
        }
        guard let activity else { return }
        await activity.update(content())
    }

    /// 结束后立即从灵动岛 / 锁屏移除。
    func end() async {
        stopIdleWave()
        waveLevels = Self.silentLevels
        guard let activity else { return }
        self.activity = nil
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    // MARK: - 灵动岛声波（随播报声音电平）

    /// 更新声波柱高度（0~1 × 4）：只在同传、非暂停且有变化时刷新实时活动。
    /// 播报中 SpeechPlayer 约每 0.3 秒回调一次；这里做变化阈值过滤与串行更新，避免刷新堆积。
    func updateWaveLevels(_ levels: [Float]) {
        guard feature == .simultaneous, !isPaused, activity != nil else { return }
        guard levels.count == 4 else { return }
        let clamped = levels.map { min(1, max(0, $0)) }
        let changed = zip(clamped, waveLevels).contains { abs($0 - $1) >= 0.02 }
        guard changed else { return }
        if clamped.contains(where: { $0 > 0.01 }) {
            lastVoiceAt = Date()
        }
        waveLevels = clamped
        scheduleWaveUpdate()
    }

    /// 聆听中轻波动：只在同传、非暂停、且最近 0.35 秒内没有播报声音电平时，推动 4 根柱子做小幅呼吸起伏。
    /// 节奏与播报电平一致（每 0.3 秒一次）：更快会被系统合并 / 丢弃更新，反而看起来一动不动。
    private func startIdleWave() {
        guard feature == .simultaneous, idleWaveTask == nil else { return }
        idleWaveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled, let self else { break }
                self.emitIdleWaveIfNeeded()
            }
        }
    }

    private func stopIdleWave() {
        idleWaveTask?.cancel()
        idleWaveTask = nil
    }

    private func emitIdleWaveIfNeeded() {
        guard feature == .simultaneous, !isPaused, activity != nil else { return }
        guard Date().timeIntervalSince(lastVoiceAt) >= 0.35 else { return }
        idlePhase += 1.5
        // 幅度拉到 0.15~0.90（约 4~13 像素柱高），每次刷新都有可见的起伏。
        waveLevels = (0..<4).map { index in
            let phase = idlePhase + Double(index) * 1.4
            return Float(0.15 + 0.75 * (0.5 + 0.5 * sin(phase)))
        }
        scheduleWaveUpdate()
    }

    private func scheduleWaveUpdate() {
        guard !waveUpdateInFlight else {
            waveUpdatePending = true
            return
        }
        waveUpdateInFlight = true
        let next = content()
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let activity = self.activity {
                await activity.update(next)
            }
            self.waveUpdateInFlight = false
            if self.waveUpdatePending {
                self.waveUpdatePending = false
                self.scheduleWaveUpdate()
            }
        }
    }
}
