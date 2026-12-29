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

    private func makeState(notice: String? = nil) -> TranslationActivityAttributes.ContentState {
        TranslationActivityAttributes.ContentState(
            isPaused: isPaused,
            languagePair: languagePair,
            startedAt: startedAt,
            updatedAt: updatedAt,
            notice: notice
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
        startedAt = Date()
        updatedAt = startedAt

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("[LiveActivity] activities disabled")
            return
        }

        let attributes = TranslationActivityAttributes(feature: feature)
        do {
            activity = try Activity.request(attributes: attributes, content: content(), pushType: nil)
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
        guard let activity else { return }
        await activity.update(content())
    }

    /// 结束后立即从灵动岛 / 锁屏移除。
    func end() async {
        guard let activity else { return }
        self.activity = nil
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    /// 画中画被关闭：把实时活动切换为「已结束」提示。
    /// 注意：实时活动一旦 end 就会立刻从灵动岛消失，所以这里先保持活动运行并更新为提示状态，
    /// 等 duration 秒后再结束，让灵动岛 / 锁屏完整展示提示。
    func showClosedNotice(title: String, body: String, duration: TimeInterval = 4) async {
        guard let activity else { return }
        let noticeState = makeState(notice: body)
        let content = ActivityContent(state: noticeState, staleDate: nil)
        let alert = AlertConfiguration(
            title: LocalizedStringResource(stringLiteral: title),
            body: LocalizedStringResource(stringLiteral: body),
            sound: .default
        )
        await activity.update(content, alertConfiguration: alert)
        self.activity = nil
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            await activity.end(content, dismissalPolicy: .immediate)
        }
    }
}
