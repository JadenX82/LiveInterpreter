import ActivityKit
import Foundation

/// App 与 Widget Extension 共用：定义实时活动的静态属性与动态状态。
struct TranslationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var isPaused: Bool
        /// 原文（英语 / 日语 / 韩语）。
        var source: String
        /// 简体中文译文。
        var translation: String
        var startedAt: Date
        /// 最近几句字幕（最新在前，最多 4 句）。
        /// 实时活动由系统跨进程同步，桌面小组件即使拿不到 App Group，也能据此显示状态与字幕。
        var history: [SubtitleLine]
        /// 最近一次状态或字幕更新时间；主 App 心跳会刷新它，用于判断会话是否已失联。
        var updatedAt: Date
    }

    var sourceLanguage: String
    var targetLanguage: String

    var sourceDisplayName: String {
        if sourceLanguage == "auto" { return "自动识别" }
        return SourceLanguage(rawValue: sourceLanguage)?.displayName ?? "英语"
    }
}
