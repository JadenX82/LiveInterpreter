import ActivityKit
import Foundation

/// 实时活动（灵动岛 / 锁屏）对应的功能模块。
enum TranslationFeature: String, Codable, Hashable, Sendable {
    /// 同传同译（外语 → 中文 / 中文 → 外语，带译文播报）。
    case simultaneous
    /// 对话翻译（面对面双向互译）。
    case conversation
    /// 沉浸式翻译（音视频浮窗）。
    case immersive

    var title: String {
        switch self {
        case .simultaneous: return "同传同译"
        case .conversation: return "对话翻译"
        case .immersive: return "沉浸式翻译"
        }
    }

    /// 灵动岛紧凑区 / 锁屏上的短状态文字。
    var runningStatus: String {
        switch self {
        case .simultaneous: return "同传中"
        case .conversation: return "对话中"
        case .immersive: return "悬浮中"
        }
    }

    /// 状态图标（SF Symbol）。
    var symbolName: String {
        switch self {
        case .simultaneous: return "waveform"
        case .conversation: return "bubble.left.and.bubble.right.fill"
        case .immersive: return "pip.fill"
        }
    }
}

/// App 与实时活动扩展共用：静态属性（功能类型） + 动态状态（是否暂停、语言方向、开始时间）。
/// 只承载「状态」，不携带字幕文本。
struct TranslationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 是否已暂停（目前仅同传同译支持暂停）。
        var isPaused: Bool
        /// 语言方向，例如「英语 → 中文」「中文 ⇄ 英语」。
        var languagePair: String
        /// 本次会话开始时间，用于灵动岛 / 锁屏上的计时。
        var startedAt: Date
        /// 最近一次状态更新时间（暂停时用于冻结计时）。
        var updatedAt: Date
        /// 画中画被关闭后的提示正文；非 nil 时灵动岛 / 锁屏改为展示「已结束」提示。
        var notice: String? = nil
    }

    var feature: TranslationFeature
}
