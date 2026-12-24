import AppIntents
import Foundation

/// 实时活动上的交互按钮。
/// 使用 LiveActivityIntent：系统会在不打开 App 的情况下唤醒 App 进程执行 perform()，不会把前台让给 App。
/// 注意：这三个类型同时编进 App 与 Widget Extension 两个 target。

struct PauseTranslationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "暂停翻译"
    static let description = IntentDescription("暂停译文播报")
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        NotificationCenter.postInterpreterControl(.pause)
        return .result()
    }
}

struct ResumeTranslationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "继续翻译"
    static let description = IntentDescription("继续译文播报")
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        NotificationCenter.postInterpreterControl(.resume)
        return .result()
    }
}

struct StopTranslationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "结束翻译"
    static let description = IntentDescription("停止采集并结束实时活动")
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        NotificationCenter.postInterpreterControl(.stop)
        return .result()
    }
}
