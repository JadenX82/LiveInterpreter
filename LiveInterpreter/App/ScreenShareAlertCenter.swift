import UIKit
import UserNotifications

/// 画中画被用户点击关闭后的「屏幕共享」提示中心。
///
/// - App 在前台：直接弹系统样式 `UIAlertController`，只显示「好」按钮；
/// - App 在后台：iOS 不允许后台 App 直接弹窗，改用本地通知（带「好」「前往应用程序」两个操作）；
///   点「好」结束屏幕共享，点「前往应用程序」由系统打开 App，回到 App 后再显示只有「好」的提示。
final class ScreenShareAlertCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ScreenShareAlertCenter()

    static let title = "屏幕共享"
    static let message = "即听同传的直播已停止，因为：屏幕录制及翻译已结束"

    private static let categoryIdentifier = "SCREEN_SHARE_STOPPED"
    private static let stopActionIdentifier = "SCREEN_SHARE_STOP"
    private static let openActionIdentifier = "SCREEN_SHARE_OPEN"
    private static let notificationIdentifier = "screen-share-stopped"

    /// 用户点提示里的「好」：宿主结束屏幕共享（停止采集、翻译与音频会话）。
    var onStopRequested: (() -> Void)?

    private var isRegistered = false
    private var isPresentingAlert = false

    /// 注册通知分类并成为通知代理（需在 App 启动早期调用一次）。
    func register() {
        guard !isRegistered else { return }
        isRegistered = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let stop = UNNotificationAction(identifier: Self.stopActionIdentifier, title: "好", options: [])
        let open = UNNotificationAction(
            identifier: Self.openActionIdentifier,
            title: "前往应用程序",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [stop, open],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        center.setNotificationCategories([category])
    }

    /// 首次开始沉浸式翻译时请求通知权限：后台提示依赖本地通知才能送达。
    func requestAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func isNotificationAuthorized() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }

    /// App 在前台：弹系统样式提示，只保留「好」按钮。
    @MainActor
    func presentForegroundAlert(onStop: @escaping () -> Void) {
        guard !isPresentingAlert, let top = Self.topViewController() else { return }
        isPresentingAlert = true
        let alert = UIAlertController(title: Self.title, message: Self.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { [weak self] _ in
            self?.isPresentingAlert = false
            onStop()
        })
        top.present(alert, animated: true)
    }

    /// App 在后台：发送带「好」「前往应用程序」的本地通知。
    func deliverBackgroundNotification() {
        let content = UNMutableNotificationContent()
        content.title = Self.title
        content.body = Self.message
        content.categoryIdentifier = Self.categoryIdentifier
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: Self.notificationIdentifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// 取消提示：移除通知并关闭前台提示（会话被其他方式结束时调用）。
    @MainActor
    func cancelPrompt() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationIdentifier])
        guard isPresentingAlert, let top = Self.topViewController() else { return }
        if let alert = top.presentedViewController as? UIAlertController {
            alert.dismiss(animated: false)
        }
        isPresentingAlert = false
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first { $0.isKeyWindow } ?? windows.first { !$0.isHidden }
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !(presented is UIAlertController) {
            top = presented
        }
        return top
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // 前台提示走 UIAlertController，这里不再重复显示通知横幅。
        completionHandler([])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        switch response.actionIdentifier {
        case Self.stopActionIdentifier:
            Task { @MainActor [weak self] in
                self?.onStopRequested?()
            }
        default:
            // 点「前往应用程序」或通知本身：系统打开 App，回到前台后由宿主继续补弹只有「好」的提示。
            break
        }
        completionHandler()
    }
}
