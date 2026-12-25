import ActivityKit
import Foundation

/// 管理实时活动（灵动岛 + 锁屏）。按句更新，不做逐字刷新。
@MainActor
final class LiveActivityController {
    private var activity: Activity<TranslationActivityAttributes>?
    private var isPaused = false
    private var source = ""
    private var translation = ""
    private var startedAt = Date()

    private func makeState() -> TranslationActivityAttributes.ContentState {
        TranslationActivityAttributes.ContentState(
            isPaused: isPaused,
            source: source,
            translation: translation,
            startedAt: startedAt
        )
    }

    /// 开始新活动；顺手清掉上次残留的（App 被杀后活动可能还挂着）。
    func start(sourceLanguage: String) async {
        for stale in Activity<TranslationActivityAttributes>.activities {
            await stale.end(nil, dismissalPolicy: .immediate)
        }
        activity = nil
        isPaused = false
        source = ""
        translation = ""
        startedAt = Date()

        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let attributes = TranslationActivityAttributes(
            sourceLanguage: sourceLanguage,
            targetLanguage: "zh-Hans"
        )
        let content = ActivityContent(state: makeState(), staleDate: nil)
        do {
            activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
        } catch {
            // 实时活动失败不应该拖垮翻译主流程。
            print("[LiveActivity] request failed: \(error)")
        }
    }

    func update(source: String, translation: String) async {
        self.source = source
        self.translation = translation
        guard let activity else { return }
        await activity.update(ActivityContent(state: makeState(), staleDate: nil))
    }

    func setPaused(_ paused: Bool) async {
        isPaused = paused
        guard let activity else { return }
        await activity.update(ActivityContent(state: makeState(), staleDate: nil))
    }

    func end() async {
        guard let activity else { return }
        self.activity = nil
        await activity.end(nil, dismissalPolicy: .immediate)
    }
}
