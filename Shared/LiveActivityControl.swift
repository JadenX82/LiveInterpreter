import Foundation

/// 灵动岛 / 锁屏按钮 → 主 App 的控制指令通道。
/// 按钮 Intent 用 LiveActivityIntent，系统在主 App 进程内执行，因此 NotificationCenter 可以直达。
extension Notification.Name {
    static let liveActivityControl = Notification.Name("com.example.liveinterpreter.liveActivityControl")
}

enum LiveActivityCommand: String {
    case pause
    case resume
    case stop
}

extension NotificationCenter {
    static func postLiveActivityCommand(_ command: LiveActivityCommand) {
        NotificationCenter.default.post(
            name: .liveActivityControl,
            object: nil,
            userInfo: ["command": command.rawValue]
        )
    }
}
