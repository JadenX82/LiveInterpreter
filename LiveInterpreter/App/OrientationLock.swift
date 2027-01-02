import SwiftUI
import UIKit

/// 全局屏幕方向锁：默认允许除倒置外的所有方向，拍照翻译页显示期间锁定竖屏。
final class OrientationLockDelegate: NSObject, UIApplicationDelegate {
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.mask
    }
}

enum OrientationLock {
    /// 锁定竖屏（拍照翻译页进入时调用）。
    static func lockPortrait() {
        apply(.portrait)
    }

    /// 恢复默认方向（拍照翻译页退出时调用）。
    static func unlock() {
        apply(.allButUpsideDown)
    }

    private static func apply(_ mask: UIInterfaceOrientationMask) {
        OrientationLockDelegate.mask = mask
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let scene else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}
