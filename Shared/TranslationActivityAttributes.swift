import ActivityKit
import Foundation

/// App 与 Widget Extension 共用：定义实时活动的静态属性与动态状态。
struct TranslationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var isPaused: Bool
        var english: String
        var chinese: String
        var startedAt: Date
    }

    var sourceLanguage: String
    var targetLanguage: String
}
