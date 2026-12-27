import SwiftUI
import WidgetKit

/// 实时活动扩展：只提供灵动岛 + 锁屏状态卡片（不再包含桌面小组件）。
@main
struct LiveInterpreterLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        TranslationLiveActivity()
    }
}
