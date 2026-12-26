import ActivityKit
import Foundation

/// 管理实时活动（灵动岛 + 锁屏）。按句更新，不做逐字刷新。
/// 同时把最近几句字幕写进实时活动状态，桌面小组件可直接读取，
/// 不再完全依赖 App Group（免费证书重签时 App Group 往往不可用）。
@MainActor
final class LiveActivityController {
    private var activity: Activity<TranslationActivityAttributes>?
    private var isPaused = false
    private var source = ""
    private var translation = ""
    private var startedAt = Date()
    private var updatedAt = Date()
    /// 最新一句在前，最多 4 句；每句做长度裁剪，保证实时活动数据不超过系统 4 KB 上限。
    private var history: [SubtitleLine] = []

    private static let maxFieldLength = 90

    private func makeState() -> TranslationActivityAttributes.ContentState {
        TranslationActivityAttributes.ContentState(
            isPaused: isPaused,
            source: source,
            translation: translation,
            startedAt: startedAt,
            history: history,
            updatedAt: updatedAt
        )
    }

    private func content() -> ActivityContent<TranslationActivityAttributes.ContentState> {
        ActivityContent(state: makeState(), staleDate: nil)
    }

    private static func clip(_ text: String, limit: Int = maxFieldLength) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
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
        updatedAt = startedAt
        history = []

        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let attributes = TranslationActivityAttributes(
            sourceLanguage: sourceLanguage,
            targetLanguage: "zh-Hans"
        )
        do {
            activity = try Activity.request(attributes: attributes, content: content(), pushType: nil)
        } catch {
            // 实时活动失败不应该拖垮翻译主流程。
            print("[LiveActivity] request failed: \(error)")
        }
    }

    /// 新译文到达：更新当前句，并把最近几句写进 history（最新在前）。
    func update(source: String, translation: String) async {
        self.source = source
        self.translation = translation
        let line = SubtitleLine(
            source: Self.clip(source),
            translation: Self.clip(translation)
        )
        history.insert(line, at: 0)
        if history.count > SubtitleSnapshot.maxLines {
            history.removeLast(history.count - SubtitleSnapshot.maxLines)
        }
        updatedAt = Date()
        guard let activity else { return }
        await activity.update(content())
    }

    /// 转写过程中的实时原文更新：只更新 source 与 updatedAt，不动 translation / history，
    /// 让灵动岛在译文翻译完成前就逐句滚动显示原文——这是真正的实时字幕通道。
    func updateSource(_ text: String) async {
        let clipped = Self.clip(text)
        guard clipped != source else { return }
        source = clipped
        updatedAt = Date()
        guard let activity else { return }
        await activity.update(content())
    }

    func setPaused(_ paused: Bool) async {
        isPaused = paused
        updatedAt = Date()
        guard let activity else { return }
        await activity.update(content())
    }

    /// 心跳：内容不变，只刷新 updatedAt，让小组件能区分“同传仍在进行、只是暂时没声音”和“App 已失联”。
    func refresh() async {
        updatedAt = Date()
        guard let activity else { return }
        await activity.update(content())
    }

    func end() async {
        guard let activity else { return }
        self.activity = nil
        await activity.end(nil, dismissalPolicy: .immediate)
    }
}
