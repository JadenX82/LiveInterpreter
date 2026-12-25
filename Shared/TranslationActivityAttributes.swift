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
    }

    var sourceLanguage: String
    var targetLanguage: String

    var sourceDisplayName: String {
        SourceLanguage(rawValue: sourceLanguage)?.displayName ?? "英语"
    }
}
