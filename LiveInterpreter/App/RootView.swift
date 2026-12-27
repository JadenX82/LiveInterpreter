import SwiftUI

/// 根视图（主屏）：无底部导航，顶部问候 + 右上角「语言 / 我的」+ 三张正方形功能卡片。
/// 同传（Interpreter）、对话（ConversationController）、沉浸式音视频翻译（ImmersiveInterpreter）
/// 三个实例都提升到这里，保证切页时各自状态不中断。
/// 子页面用自定义 route + 淡入淡出切换，不启用 NavigationStack 的横向推入转场。
struct RootView: View {
    @StateObject private var interpreter = Interpreter()
    @StateObject private var conversation = ConversationController()
    @StateObject private var immersive = ImmersiveInterpreter()

    @AppStorage(AppearanceKey.storageKey) private var appearanceRaw = AppTheme.light.rawValue

    @State private var showLanguage = false
    @State private var showProfile = false
    @State private var route: AppRoute?

    private var currentTheme: AppTheme {
        AppTheme(rawValue: appearanceRaw) ?? .light
    }

    var body: some View {
        ZStack {
            home
            if let route {
                page(for: route)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .preferredColorScheme(currentTheme.colorScheme)
        .sheet(isPresented: $showLanguage) {
            LanguageView(interpreter: interpreter)
        }
        .sheet(isPresented: $showProfile) {
            ProfileView(interpreter: interpreter)
        }
    }

    // MARK: - 首页

    private var home: some View {
        ZStack {
            background
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    featureGrid
                    tipCard
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 32)
            }
        }
    }

    // MARK: - 路由（淡入淡出）

    private func open(_ route: AppRoute) {
        withAnimation(.easeInOut(duration: 0.22)) {
            self.route = route
        }
    }

    private func close(_ route: AppRoute) {
        withAnimation(.easeInOut(duration: 0.22)) {
            if self.route == route {
                self.route = nil
            }
        }
    }

    @ViewBuilder
    private func page(for route: AppRoute) -> some View {
        switch route {
        case .interpreter:
            InterpreterView(interpreter: interpreter, immersive: immersive) {
                close(.interpreter)
            }
        case .conversation:
            ConversationView(conversation: conversation) {
                close(.conversation)
            }
        case .immersive:
            ImmersiveView(immersive: immersive, sourceLanguage: interpreter.sourceLanguage) {
                close(.immersive)
            }
        }
    }

    // MARK: - 背景

    private var background: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()
            LinearGradient(
                colors: [Palette.blue.opacity(0.14), Palette.purple.opacity(0.10), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - 顶部问候

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image("BrandIcon")
                .resizable()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: Palette.indigo.opacity(0.22), radius: 10, x: 0, y: 5)

            VStack(alignment: .leading, spacing: 3) {
                Text("即听同传")
                    .font(.title2.weight(.bold))
                Text("同传 · 对话 · 悬浮字幕")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            GlassCircleButton(systemImage: "globe", accessibilityLabel: "语言") {
                showLanguage = true
            }
            GlassCircleButton(systemImage: "person.fill", accessibilityLabel: "我的") {
                showProfile = true
            }
        }
    }

    // MARK: - 功能卡片

    private var featureGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("开始使用")
                    .font(.headline)
                Spacer()
                if interpreter.isBusy {
                    HStack(spacing: 5) {
                        Circle().fill(Palette.teal).frame(width: 6, height: 6)
                        Text("同传中")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if immersive.isBusy {
                    HStack(spacing: 5) {
                        Circle().fill(Palette.purple).frame(width: 6, height: 6)
                        Text("浮窗中")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    open(.interpreter)
                } label: {
                    FeatureCard(
                        title: "同传同译",
                        subtitle: "实时互译播报",
                        systemImage: "waveform",
                        colors: [Palette.blue, Palette.teal]
                    )
                }
                .buttonStyle(.plain)

                Button {
                    open(.conversation)
                } label: {
                    FeatureCard(
                        title: "对话翻译",
                        subtitle: "面对面互译",
                        systemImage: "person.2.fill",
                        colors: [Palette.teal, Palette.green]
                    )
                }
                .buttonStyle(.plain)

                Button {
                    open(.immersive)
                } label: {
                    FeatureCard(
                        title: "沉浸式翻译",
                        subtitle: "音视频实时字幕",
                        systemImage: "pip.enter",
                        colors: [Palette.indigo, Palette.purple]
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 功能介绍

    private var tipCard: some View {
        HStack(spacing: 8) {
            Text("功能介绍")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.blue)
            Text("实时同传播报、面对面翻译、音视频字幕")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Palette.blue.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }
}

#Preview {
    RootView()
}

/// 首页可进入的二级页面。
private enum AppRoute: Hashable {
    case interpreter
    case conversation
    case immersive
}
