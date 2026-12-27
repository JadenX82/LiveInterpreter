import SwiftUI

/// 根视图（主屏）：无底部导航，顶部问候 + 右上角「语言 / 我的」+ 三张正方形功能卡片。
/// 同传（Interpreter）、对话（ConversationController）、沉浸式屏幕翻译（ScreenContentController）
/// 三个实例都提升到这里，保证切页时各自状态不中断。
struct RootView: View {
    @StateObject private var interpreter = Interpreter()
    @StateObject private var conversation = ConversationController()
    @StateObject private var screenContent = ScreenContentController()

    @AppStorage(AppearanceKey.storageKey) private var appearanceRaw = AppTheme.light.rawValue

    @State private var showLanguage = false
    @State private var showProfile = false

    private var currentTheme: AppTheme {
        AppTheme(rawValue: appearanceRaw) ?? .light
    }

    var body: some View {
        NavigationStack {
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
            .toolbar(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(currentTheme.colorScheme)
        .sheet(isPresented: $showLanguage) {
            LanguageView(interpreter: interpreter)
        }
        .sheet(isPresented: $showProfile) {
            ProfileView(interpreter: interpreter)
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
                } else if screenContent.isBusy {
                    HStack(spacing: 5) {
                        Circle().fill(Palette.purple).frame(width: 6, height: 6)
                        Text("浮窗中")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 12) {
                NavigationLink {
                    InterpreterView(interpreter: interpreter, screenContent: screenContent)
                } label: {
                    FeatureCard(
                        title: "同传同译",
                        subtitle: "实时互译播报",
                        systemImage: "waveform",
                        colors: [Palette.blue, Palette.teal]
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    ConversationView(conversation: conversation)
                } label: {
                    FeatureCard(
                        title: "对话翻译",
                        subtitle: "面对面互译",
                        systemImage: "person.2.fill",
                        colors: [Palette.teal, Palette.green]
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    ImmersiveView(controller: screenContent, sourceLanguage: interpreter.sourceLanguage)
                } label: {
                    FeatureCard(
                        title: "沉浸式翻译",
                        subtitle: "屏幕文字翻译",
                        systemImage: "pip.enter",
                        colors: [Palette.indigo, Palette.purple]
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 使用提示

    private var tipCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("如何开始", systemImage: "lightbulb.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.teal)
            Text("戴耳机点「同传」，在系统面板选「整个屏幕」，切到想听的 App，译文会念进耳朵并压低原声；「浮窗」则只把双语字幕悬浮到其他 App 之上，不播报。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .cardSurface()
    }
}

#Preview {
    RootView()
}
