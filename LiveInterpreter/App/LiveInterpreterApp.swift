import SwiftUI
import UserNotifications

@main
struct LiveInterpreterApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// 画中画被关闭后的系统通知：即使 App 已切到后台 / 正在观看其他 App 的视频，
/// 也会在手机屏幕上弹出提示，告知本次翻译已结束。
final class PipClosedNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PipClosedNotifier()

    private static let requestIdentifier = "pip.closed.notice"

    private override init() {
        super.init()
    }

    /// App 启动时调用：接管通知展示并请求通知权限。
    func prepare() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// 发送「画中画已关闭」通知；通知权限不可用或发送失败时返回 false，由调用方回退到应用内提示。
    func notifyClosed() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let granted: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            granted = true
        case .notDetermined:
            granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            granted = false
        }
        guard granted else { return false }

        let content = UNMutableNotificationContent()
        content.title = "画中画已关闭"
        content.body = "本次翻译已结束"
        content.sound = .default

        center.removeDeliveredNotifications(withIdentifiers: [Self.requestIdentifier])
        let request = UNNotificationRequest(
            identifier: Self.requestIdentifier,
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    /// App 恰好在前台时也以系统横幅展示，避免通知被静默丢弃。
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
