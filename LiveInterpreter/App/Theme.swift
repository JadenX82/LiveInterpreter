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
/// 系统弹层不继承父视图的 `preferredColorScheme`，直接设置窗口的 overrideUserInterfaceStyle 才能让设置页一起变色；
/// 「跟随系统」写 `.unspecified` 清除覆盖，恢复跟随系统外观。
@MainActor
enum AppearanceApplier {
    static func apply(_ rawValue: String) {
        let theme = AppTheme(rawValue: rawValue) ?? .light
        let style: UIUserInterfaceStyle
        switch theme {
        case .light: style = .light
        case .dark: style = .dark
        case .system: style = .unspecified
        }
        // 延后到下一轮主循环：确保在 SwiftUI 自身的 preferredColorScheme 更新之后再写入窗口样式，
        // 尤其切到「跟随系统」时不会被旧的强制样式盖回去。
        DispatchQueue.main.async {
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                for window in windowScene.windows {
                    window.overrideUserInterfaceStyle = style
                }
            }
        }
    }
}

/// 外观设置的持久化键。
enum AppearanceKey {
    static let storageKey = "app.appearance"
}
