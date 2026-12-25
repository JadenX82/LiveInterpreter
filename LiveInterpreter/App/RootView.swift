import SwiftUI

enum AppTab: Hashable {
    case home
    case language
    case profile
}

/// 根视图：底部导航（系统默认的 Liquid Glass 标签栏）+ 三个 Tab。
/// Interpreter 提升到这里，切换 Tab 时同传与字幕不中断。
struct RootView: View {
    @StateObject private var interpreter = Interpreter()
    @State private var selection: AppTab = .home

    var body: some View {
        TabView(selection: $selection) {
            Tab("首页", systemImage: "house", value: AppTab.home) {
                HomeView(interpreter: interpreter)
            }

            Tab("语言", systemImage: "globe", value: AppTab.language) {
                LanguageView(interpreter: interpreter)
            }

            Tab("我的", systemImage: "person.crop.circle", value: AppTab.profile) {
                ProfileView(interpreter: interpreter)
            }
        }
    }
}

#Preview {
    RootView()
}
