import SwiftUI

enum AppTab: Hashable {
    case home
    case conversation
    case language
    case profile
}

/// 根视图：底部导航（系统默认的 Liquid Glass 标签栏）+ 四个 Tab。
/// Interpreter 与 ConversationController 提升到这里，切换 Tab 时同传 / 对话不中断。
struct RootView: View {
    @StateObject private var interpreter = Interpreter()
    @StateObject private var conversation = ConversationController()
    @State private var selection: AppTab = .home

    var body: some View {
        TabView(selection: $selection) {
            Tab("首页", systemImage: "house", value: AppTab.home) {
                HomeView(interpreter: interpreter)
            }

            Tab("对话", systemImage: "person.2.fill", value: AppTab.conversation) {
                ConversationView(conversation: conversation)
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
