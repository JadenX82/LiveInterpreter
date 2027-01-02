import SwiftUI
import UIKit

/// 界面里反复用到的品牌色。
enum Palette {
    static let teal = Color(red: 0.04, green: 0.60, blue: 0.62)
    static let indigo = Color(red: 0.31, green: 0.34, blue: 0.85)

    /// 主屏功能卡片渐变色（参考图蓝 / 绿 / 紫）。
    static let blue = Color(red: 0.10, green: 0.38, blue: 0.98)
    static let green = Color(red: 0.15, green: 0.62, blue: 0.42)
    static let purple = Color(red: 0.55, green: 0.36, blue: 0.92)
    /// 拍照翻译卡片渐变起点：玫红，配紫色组成玫紫渐变，和其他卡片的冷色渐变区分开。
    static let pink = Color(red: 0.93, green: 0.36, blue: 0.62)
}

/// 外观主题：浅色 / 深色 / 跟随系统。默认浅色。
enum AppTheme: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "浅色"
        case .dark: return "深色"
        case .system: return "跟随系统"
        }
    }

    var icon: String {
        switch self {
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

/// 把外观设置应用到当前窗口（含 sheet 等系统弹层）：
/// 全 App 统一由窗口的 overrideUserInterfaceStyle 驱动，SwiftUI 页面与系统弹层都继承窗口样式；
/// 「跟随系统」写 `.unspecified` 清除覆盖，恢复跟随系统外观。
/// 切换时用窗口快照交叉溶解，让浅色 / 深色 / 跟随系统之间的变化柔和过渡，而不是瞬间跳变。
@MainActor
enum AppearanceApplier {
    /// 过渡时长（秒）。
    private static let transitionDuration: TimeInterval = 0.35

    /// 应用外观设置；`animated` 为 false 时立即生效（启动恢复用）。
    static func apply(_ rawValue: String, animated: Bool = true) {
        let theme = AppTheme(rawValue: rawValue) ?? .light
        let style: UIUserInterfaceStyle
        switch theme {
        case .light: style = .light
        case .dark: style = .dark
        case .system: style = .unspecified
        }
        // 延后到下一轮主循环：让本次外观选择的视图更新先完成，再对窗口做整体过渡。
        DispatchQueue.main.async {
            apply(style: style, animated: animated)
        }
    }

    private static func apply(style: UIUserInterfaceStyle, animated: Bool) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                guard window.overrideUserInterfaceStyle != style else { continue }
                let change = { window.overrideUserInterfaceStyle = style }
                if animated {
                    UIView.transition(
                        with: window,
                        duration: transitionDuration,
                        options: [.transitionCrossDissolve, .allowUserInteraction],
                        animations: change
                    )
                } else {
                    change()
                }
            }
        }
    }
}

/// 外观设置的持久化键。
enum AppearanceKey {
    static let storageKey = "app.appearance"
}
