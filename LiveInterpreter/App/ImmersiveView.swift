import SwiftUI
import UIKit

/// 「沉浸式翻译」页（音视频翻译 / 屏幕内容翻译）：参考简洁卡片式模板重新设计。
/// 首页两张功能卡片（音视频翻译 / 屏幕内容翻译）→「去设置」进入各自设置页：
/// 音视频翻译（功能说明 + 浮窗效果预览 + 语言方向 + 显示原文 / 背景色 / 字号）→ 底部「立即开启」；
/// 屏幕内容翻译（顶部「选区 / 设置」分段：选区页拖动选区框，设置页复用音视频翻译的浮窗与语言设置）。
struct ImmersiveView: View {
    @ObservedObject var immersive: ImmersiveInterpreter
    @ObservedObject var interpreter: Interpreter
    @ObservedObject var screen: ScreenContentInterpreter
    let onBack: () -> Void

    /// 页面内三段：功能首页 ↔ 音视频翻译设置页 / 屏幕内容翻译页。
    private enum Page {
        case home
        case settings
        case screen
    }

    /// 屏幕内容翻译页内的两段：选区 ↔ 设置。
    private enum ScreenTab: String, CaseIterable, Identifiable {
        case selection
        case settings

        var id: String { rawValue }
        var title: String { self == .selection ? "选区" : "设置" }
    }

    @State private var page: Page = .home
    @State private var screenTab: ScreenTab = .selection
    /// 选区参考方向（竖屏 / 横屏）与对应选区（归一化 0...1，相对共享画面），两种方向各自保存。
    @State private var selectionOrientation: ScreenOrientation = ScreenSelectionStore.loadOrientation()
    @State private var selectionRect: CGRect = ScreenSelectionStore.load(ScreenSelectionStore.loadOrientation())
    /// 顶部胶囊与横竖屏切换的滑块动画命名空间。
    @Namespace private var screenTabIndicator
    @Namespace private var orientationIndicator
    /// 设置页进入进度：0 = 完全在屏幕右侧外，1 = 完全进入（与全 App 推入转场一致）。
    @State private var settingsProgress: CGFloat = 0
    /// 是否正在通过左边缘右滑返回首页。
    @State private var isDraggingBack = false
    @EnvironmentObject private var nestedNavigation: NestedEdgeBackCoordinator
    @State private var showHelp = false
    @State private var showDiagnostics = false
    /// 设置页语言方向：当前展开底部选择弹层的一侧。
    @State private var languagePickerSide: LanguagePickerSide?
    /// 顶部栏背景渐显进度：0 透明，1 已显示与页面一致的底色。
    @State private var headerProgress: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)

            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                homePage
                    .overlay {
                        if page != .home {
                            Color.black
                                .opacity(0.12 * settingsProgress)
                                .ignoresSafeArea()
                                .allowsHitTesting(false)
                        }
                    }
                    .offset(x: page == .home ? 0 : -width * 0.30 * settingsProgress)
                    .allowsHitTesting(page == .home)

                if page == .settings {
                    settingsPage
                        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                        .overlay(alignment: .leading) {
                            // 页面左边缘投影，随页面一起移动（与 PushNavigation 推入观感一致）。
                            pushShadow
                        }
                        .offset(x: width * (1 - settingsProgress))
                        .allowsHitTesting(settingsProgress >= 0.999 && !isDraggingBack)
                        .zIndex(1)
                }

                if page == .screen {
                    screenPage
                        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                        .overlay(alignment: .leading) {
                            pushShadow
                        }
                        .offset(x: width * (1 - settingsProgress))
                        .allowsHitTesting(settingsProgress >= 0.999 && !isDraggingBack)
                        .zIndex(1)
                }
            }
            .simultaneousGesture(settingsEdgeSwipeBack(width: width))
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .onAppear {
            nestedNavigation.consumesEdgeBack = page != .home
        }
        .onChange(of: page) { _, newPage in
            nestedNavigation.consumesEdgeBack = newPage != .home
            headerProgress = 0
        }
        .onChange(of: immersive.pip.appearance) { _, newValue in
            // 音视频与屏幕内容翻译的浮窗共用同一套外观偏好（显示原文 / 背景色 / 字号）。
            if screen.pip.appearance != newValue {
                screen.pip.appearance = newValue
            }
        }
        .onDisappear {
            nestedNavigation.consumesEdgeBack = false
        }
        .sheet(isPresented: $showHelp) { helpSheet }
        .languagePickerOverlay(
            side: $languagePickerSide,
            title: { $0 == .source ? "选择源语言" : "选择译文语言" },
            subtitle: { $0 == .source ? "左侧为要识别的说话语言" : "右侧为翻译后播出的语言" },
            options: { $0 == .source ? LanguageChoice.sourceCases : LanguageChoice.allCases },
            selected: { $0 == .source ? interpreter.sourceChoice : interpreter.targetChoice },
            onSelect: { side, choice in
                screen.errorMessage = nil
                if side == .source {
                    interpreter.selectSourceLanguage(choice)
                } else {
                    interpreter.selectTargetLanguage(choice)
                }
            }
        )
        .sheet(isPresented: $showDiagnostics) {
            PipDiagnosticsSheet(
                log: immersive.pip.diagnosticLog,
                isSupported: immersive.pip.isSupported,
                isActive: immersive.pip.isActive
            )
        }
    }

    // MARK: - 顶部栏

    private var headerTitle: String {
        switch page {
        case .home: return "沉浸式翻译"
        case .settings: return "音视频翻译"
        case .screen: return "屏幕内容翻译"
        }
    }

    /// 推入页（设置页 / 屏幕内容翻译页）左边缘投影。
    private var pushShadow: some View {
        LinearGradient(
            colors: [Color.black.opacity(0.02), Color.black.opacity(0.20)],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: 14)
        .offset(x: -14)
        .allowsHitTesting(false)
    }

    private var header: some View {
        ZStack {
            Text(headerTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: page)

            HStack(spacing: 0) {
                HeaderXButton(accessibilityLabel: "返回") {
                    if page == .home {
                        onBack()
                    } else {
                        closePage()
                    }
                }

                Spacer(minLength: 0)

                Button {
                    showHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("使用说明")
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 8)
        // 固定顶部栏：停靠顶部时透明，向上滚动时渐显与页面一致的底色，避免内容与标题、按钮重叠。
        .scrollFadeHeaderBackground(.grouped, progress: headerProgress)
    }

    // MARK: - 首页

    private var homePage: some View {
        ViewThatFits(in: .vertical) {
            homeContent(mockupScale: 1)
            homeContent(mockupScale: 0.8)
            homeContent(mockupScale: 0.68)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// 首页内容（整页固定、不滚动）：空间不足时由 ViewThatFits 选用更小的样机比例，保证两张卡片完整显示。
    private func homeContent(mockupScale: CGFloat) -> some View {
        VStack(spacing: 14) {
            if let error = immersive.errorMessage, !error.isEmpty {
                errorBanner(error)
            }
            if let error = screen.errorMessage, !error.isEmpty {
                errorBanner(error)
            }
            audioVideoCard(mockupScale: mockupScale)
            screenContentCard(mockupScale: mockupScale)
            diagnosticsButton
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    // MARK: - 音视频翻译卡片

    private func audioVideoCard(mockupScale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("音视频翻译")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(.primary)
            Text("实时翻译播客、生肉视频、直播内容")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 4)

            AudioVideoMockup(appearance: immersive.pip.appearance, scale: mockupScale)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 6)
                .accessibilityHidden(true)

            if immersive.isBusy {
                runningStrip(onStop: { Task { await immersive.stop() } })
                    .frame(height: 40)
            } else {
                actionRow(
                    primaryTitle: "快捷开启",
                    isEnabled: true,
                    onSettings: {
                        openPage(.settings)
                    },
                    onPrimary: { beginTranslation() }
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .immersiveCard()
    }

    // MARK: - 屏幕内容翻译卡片

    private func screenContentCard(mockupScale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("屏幕内容翻译")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(.primary)
            Text("框选区域，实时翻译屏幕文本内容")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 4)

            ScreenContentMockup(scale: mockupScale)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 6)
                .accessibilityHidden(true)

            if screen.isBusy {
                runningStrip(onStop: { Task { await screen.stop() } })
                    .frame(height: 40)
            } else {
                actionRow(
                    primaryTitle: "快捷开启",
                    isEnabled: true,
                    onSettings: {
                        openPage(.screen)
                    },
                    onPrimary: { beginScreenTranslation() }
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .immersiveCard()
    }

    // MARK: - 卡片底部操作行（去设置 ｜ 快捷开启）

    private func actionRow(
        primaryTitle: String,
        isEnabled: Bool,
        onSettings: @escaping () -> Void,
        onPrimary: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: onSettings) {
                Text("去设置")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 16)

            Button(action: onPrimary) {
                Text(primaryTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isEnabled ? Palette.blue : Color.secondary.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
        }
    }

    /// 翻译运行中的状态条：首页卡片内与设置页底部共用。
    private func runningStrip(onStop: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Palette.teal)
                .frame(width: 8, height: 8)
            Text("翻译中，可切到其他 App 看内容")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 6)
            Button(action: onStop) {
                Text("停止")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.red, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 设置页

    private var settingsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                introBanner
                if let error = immersive.errorMessage, !error.isEmpty {
                    errorBanner(error)
                }
                previewCard()
                languageRow()
                settingsCard()
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            headerScrollProgress(for: geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, progress in
            headerProgress = progress
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            startBar(
                isBusy: immersive.isBusy,
                onStart: { beginTranslation() },
                onStop: { Task { await immersive.stop() } }
            )
        }
    }

    private var introBanner: some View {
        HStack(spacing: 8) {
            Text("功能介绍")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.blue)
            Text("实时翻译播客、生肉视频、直播内容")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Palette.blue.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    // MARK: - 浮窗效果预览

    private func previewCard(compact: Bool = false, showsSource: Bool = true) -> some View {
        let appearance = immersive.pip.appearance
        let isDark = appearance.theme.resolvedIsDark
        let sample = previewSample
        let textSize = previewTextSize(for: appearance.fontSize) - (compact ? 1 : 0)
        let cornerRadius: CGFloat = compact ? 16 : 18
        return VStack(alignment: .leading, spacing: 6) {
            if showsSource && appearance.showSource {
                Text(sample.source)
                    .font(.system(size: textSize))
                    .foregroundStyle(isDark ? Color.white.opacity(0.58) : Color(red: 0.36, green: 0.39, blue: 0.45))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(sample.translation)
                .font(.system(size: textSize, weight: .medium))
                .foregroundStyle(isDark ? Color.white : Color(red: 0.08, green: 0.09, blue: 0.12))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(compact ? 13 : 16)
        .frame(maxWidth: .infinity, minHeight: compact ? 130 : 164, alignment: .topLeading)
        .background(
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.055, green: 0.07, blue: 0.105), Color(red: 0.115, green: 0.135, blue: 0.19)]
                    : [Color.white, Color(red: 0.93, green: 0.945, blue: 0.975)],
                startPoint: .top,
                endPoint: .bottom
            ),
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(isDark ? 0.08 : 0.05), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.05), radius: compact ? 8 : 10, x: 0, y: 4)
        .animation(.easeInOut(duration: 0.2), value: appearance)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("浮窗效果预览")
    }

    private func previewTextSize(for size: PipFontSize) -> CGFloat {
        switch size {
        case .small: return 13
        case .medium: return 15
        case .large: return 17.5
        }
    }

    /// 预览样例文字：按当前翻译方向展示，英文 / 日语 / 韩语均取对应译文。
    private var previewSample: (source: String, translation: String) {
        let chinese = "您好，欢迎使用沉浸式翻译功能。您可以在下方设置浮窗展示偏好。"
        let english = "Hi, welcome to Immersive translation. Set your floating window preferences below."
        if interpreter.direction == .foreignToChinese {
            return (english, chinese)
        }
        switch interpreter.sourceLanguage {
        case .english:
            return (chinese, english)
        case .japanese:
            return (chinese, "こんにちは。没入型翻訳機能へようこそ。下記でフローティングウィンドウの表示設定ができます。")
        case .korean:
            return (chinese, "안녕하세요. 몰입형 번역 기능에 오신 것을 환영합니다. 아래에서 플로팅 창 표시 설정을 변경할 수 있습니다.")
        }
    }

    // MARK: - 语言方向（设置页）

    private var isDirectionLocked: Bool {
        immersive.isBusy || interpreter.isBusy || screen.isBusy
    }

    private func languageRow(compact: Bool = false) -> some View {
        HStack(spacing: compact ? 8 : 10) {
            languagePill(
                side: .source,
                choice: interpreter.sourceChoice,
                accessibilityName: "源语言",
                compact: compact
            )

            Button {
                interpreter.direction = interpreter.direction.isReverse
                    ? .foreignToChinese
                    : .chineseToForeign
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: compact ? 15 : 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: compact ? 32 : 36, height: compact ? 40 : 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDirectionLocked)
            .opacity(isDirectionLocked ? 0.4 : 1)
            .accessibilityLabel("切换翻译方向")

            languagePill(
                side: .target,
                choice: interpreter.targetChoice,
                accessibilityName: "译文语言",
                compact: compact
            )
        }
    }

    private func languagePill(
        side: LanguagePickerSide,
        choice: LanguageChoice,
        accessibilityName: String,
        compact: Bool = false
    ) -> some View {
        let cornerRadius: CGFloat = compact ? 12 : 14
        return Button {
            languagePickerSide = side
        } label: {
            HStack(spacing: 5) {
                Text(choice.displayName)
                    .font(.system(size: compact ? 14 : 15, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 42 : 46)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 6, x: 0, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDirectionLocked)
        .opacity(isDirectionLocked ? 0.55 : 1)
        .accessibilityLabel("\(accessibilityName)：\(choice.displayName)")
    }

    // MARK: - 浮窗设置卡片

    private func settingsCard(compact: Bool = false, showsSourceToggle: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsSourceToggle {
                Toggle("显示原文", isOn: showSourceBinding)
                    .font(.system(size: compact ? 14 : 15))
                    .tint(Palette.blue)
                    .frame(minHeight: compact ? 28 : 32)
            }

            Text("背景色")
                .font(.system(size: compact ? 13 : 14))
                .foregroundStyle(.primary)
                .padding(.top, showsSourceToggle ? (compact ? 14 : 18) : 0)
                .padding(.bottom, compact ? 8 : 10)

            HStack(spacing: 8) {
                ForEach(PipTheme.allCases) { theme in
                    themeOption(theme, compact: compact)
                }
            }

            Text("译文字号")
                .font(.system(size: compact ? 13 : 14))
                .foregroundStyle(.primary)
                .padding(.top, compact ? 14 : 18)
                .padding(.bottom, compact ? 8 : 10)

            Picker("译文字号", selection: fontSizeBinding) {
                ForEach(PipFontSize.allCases) { size in
                    Text(size.title).tag(size)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(compact ? 13 : 16)
        .immersiveCard()
    }

    private func themeOption(_ theme: PipTheme, compact: Bool = false) -> some View {
        let selected = immersive.pip.appearance.theme == theme
        return Button {
            immersive.pip.appearance.theme = theme
        } label: {
            VStack(spacing: compact ? 6 : 8) {
                ThemeSwatch(theme: theme)
                Text(theme.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Palette.blue : Color.primary.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 64 : 76)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Palette.blue.opacity(0.07) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        selected ? Palette.blue : Color.primary.opacity(0.10),
                        lineWidth: selected ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.title)\(selected ? "，已选中" : "")")
    }

    private var showSourceBinding: Binding<Bool> {
        Binding(
            get: { immersive.pip.appearance.showSource },
            set: { immersive.pip.appearance.showSource = $0 }
        )
    }

    private var fontSizeBinding: Binding<PipFontSize> {
        Binding(
            get: { immersive.pip.appearance.fontSize },
            set: { immersive.pip.appearance.fontSize = $0 }
        )
    }

    // MARK: - 底部「立即开启」

    private func startBar(
        isBusy: Bool,
        onStart: @escaping () -> Void,
        onStop: @escaping () -> Void
    ) -> some View {
        Group {
            if isBusy {
                runningStrip(onStop: onStop)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            } else {
                Button(action: onStart) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text("立即开启")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(
                        Palette.blue,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
            }
        }
        .background(
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    // MARK: - 屏幕内容翻译页（选区 / 设置）

    private var screenPage: some View {
        VStack(spacing: 0) {
            screenTabPicker
                .padding(.top, 4)
                .padding(.bottom, 6)
            ZStack(alignment: .top) {
                switch screenTab {
                case .selection:
                    screenSelectionTab
                        .transition(screenTabTransition(edge: .leading))
                case .settings:
                    screenSettingsTab
                        .transition(screenTabTransition(edge: .trailing))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            startBar(
                isBusy: screen.isBusy,
                onStart: { beginScreenTranslation() },
                onStop: { Task { await screen.stop() } }
            )
        }
    }

    /// 顶部胶囊切换页面时的左右平滑入场 / 出场转场（选区在左、设置在右）。
    private func screenTabTransition(edge: Edge) -> AnyTransition {
        .asymmetric(
            insertion: .move(edge: edge).combined(with: .opacity),
            removal: .move(edge: edge).combined(with: .opacity)
        )
    }

    private var screenTabPicker: some View {
        HStack(spacing: 0) {
            ForEach(ScreenTab.allCases) { tab in
                let selected = screenTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.28)) {
                        screenTab = tab
                    }
                } label: {
                    Text(tab.title)
                        .font(.system(size: 14, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Palette.blue : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                                    .shadow(color: Color.black.opacity(0.08), radius: 4, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "screenTab", in: screenTabIndicator)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .frame(width: 200)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    /// 选区页：可拖动选区框的手机示意 + 横竖屏切换 + 语言方向（参考图 1 布局，整体紧凑一档）。
    private var screenSelectionTab: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if let error = screen.errorMessage, !error.isEmpty {
                        errorBanner(error)
                            .padding(.bottom, 10)
                    }
                    Spacer(minLength: 10)
                    ScreenSelectionEditor(selection: $selectionRect, orientation: selectionOrientation) { rect in
                        ScreenSelectionStore.save(rect, for: selectionOrientation)
                        if screen.isBusy {
                            screen.updateSelection(rect)
                        }
                    }
                    Spacer(minLength: 10)
                    orientationSwitch
                    Spacer(minLength: 10)
                    languageRow(compact: true)
                    Spacer(minLength: 10)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: proxy.size.height)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                headerScrollProgress(for: geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, progress in
                headerProgress = progress
            }
        }
    }

    /// 手机示意下方：竖屏 / 横屏切换。
    private var orientationSwitch: some View {
        HStack(spacing: 0) {
            ForEach(ScreenOrientation.allCases) { mode in
                let selected = selectionOrientation == mode
                Button {
                    switchOrientation(to: mode)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.symbolName)
                            .font(.system(size: 12, weight: .semibold))
                        Text(mode.title)
                            .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    }
                    .foregroundStyle(selected ? Palette.blue : Color.secondary)
                    .frame(width: 82, height: 32)
                    .background {
                        if selected {
                            Capsule()
                                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                                .shadow(color: Color.black.opacity(0.08), radius: 4, x: 0, y: 1)
                                .matchedGeometryEffect(id: "orientation", in: orientationIndicator)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .frame(maxWidth: .infinity)
    }

    /// 切换横屏 / 竖屏：各自恢复该方向上次的选区；运行中立即按新选区重新识别。
    private func switchOrientation(to mode: ScreenOrientation) {
        guard mode != selectionOrientation else { return }
        ScreenSelectionStore.save(selectionRect, for: selectionOrientation)
        let rect = ScreenSelectionStore.load(mode)
        withAnimation(.easeInOut(duration: 0.26)) {
            selectionOrientation = mode
            selectionRect = rect
        }
        ScreenSelectionStore.saveOrientation(mode)
        if screen.isBusy {
            screen.updateSelection(rect)
        }
    }

    /// 设置页：复用音视频翻译的浮窗效果预览、语言方向与显示偏好设置（整体紧凑一档）。
    private var screenSettingsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let error = screen.errorMessage, !error.isEmpty {
                    errorBanner(error)
                }
                previewCard(compact: true, showsSource: false)
                languageRow(compact: true)
                settingsCard(compact: true, showsSourceToggle: false)
            }
            .padding(.horizontal, 14)
            .padding(.top, 2)
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            headerScrollProgress(for: geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, progress in
            headerProgress = progress
        }
    }

    // MARK: - 诊断（次要入口）

    private var diagnosticsButton: some View {
        Button {
            showDiagnostics = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "stethoscope")
                Text("画中画诊断")
                Spacer()
                if let error = immersive.pip.lastErrorMessage, !error.isEmpty {
                    Text("异常")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange, in: Capsule())
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(12)
            .background(
                Color.secondary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("画中画诊断")
    }

    // MARK: - 错误提示

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            Color.orange.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    // MARK: - 使用说明

    private var helpSheet: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "使用说明", trailingTitle: "我知道了") {
                showHelp = false
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if page == .screen {
                        screenHelpSteps
                    } else {
                        helpStep(1, "开启翻译", "在「沉浸式翻译」页点「快捷开启」，或在设置页点「立即开启」。")
                        helpStep(2, "选择音源", "在系统弹出的共享面板中，选择正在播放视频、播客或直播的 App。")
                        helpStep(3, "查看字幕", "字幕浮窗会悬浮在屏幕上，上方为原文、下方为译文；可拖动位置、调整大小。")
                        helpStep(4, "结束翻译", "关闭浮窗，或在页面 / 灵动岛点「停止」即可结束翻译。")
                        Text("提示：本功能只采集音视频的声音，不采集画面；音频与识别翻译均在本机完成，不会上传。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func helpStep(_ index: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(index)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Palette.blue, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var screenHelpSteps: some View {
        helpStep(1, "选择翻译区", "在「屏幕内容翻译」页的「选区」中拖动矩形框，框选要翻译的区域；下方可切换「竖屏 / 横屏」，也可切到「设置」调整浮窗样式与语言方向。")
        helpStep(2, "选择共享内容", "点「快捷开启」或「立即开启」，在系统共享面板中选择正在浏览的网页、文章、文档、短信、邮件等。")
        helpStep(3, "查看译文", "切到要翻译的内容后自动开始识别，画中画浮窗显示所选区域的原文与译文并随内容变化更新；停留在本 App 时暂不识别，浮窗会提示不要遮挡识别区域。")
        helpStep(4, "结束翻译", "关闭浮窗，或在页面 / 首页点「停止」即可结束屏幕共享。")
        Text("提示：本功能只采集你选择的屏幕内容，在本机完成文字识别与翻译，不读取声音，也不会上传内容。")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
    }

    // MARK: - 开启

    private func beginTranslation() {
        if screen.isBusy {
            immersive.errorMessage = "屏幕内容翻译正在运行，请先停止后再开启音视频翻译。"
            return
        }
        immersive.begin(
            sourceLanguage: interpreter.sourceLanguage,
            direction: interpreter.direction,
            autoDetect: interpreter.isAutoDetectingSource
        )
    }

    private func beginScreenTranslation() {
        guard !screen.isBusy else { return }
        if immersive.isBusy {
            screen.errorMessage = "音视频翻译正在运行，请先停止后再开启屏幕内容翻译。"
            return
        }
        if interpreter.isAutoDetectingSource {
            screen.errorMessage = "屏幕内容翻译暂不支持自动识别，请在语言栏选择英语、日语或韩语。"
            return
        }
        ScreenSelectionStore.save(selectionRect, for: selectionOrientation)
        ScreenSelectionStore.saveOrientation(selectionOrientation)
        // 浮窗外观与音视频翻译保持一致（两处设置共用同一份偏好）。
        screen.pip.appearance = immersive.pip.appearance
        screen.begin(
            sourceLanguage: interpreter.sourceLanguage,
            direction: interpreter.direction,
            selection: selectionRect
        )
    }

    // MARK: - 首页 ↔ 推入页转场

    /// 进入推入页（音视频翻译设置页 / 屏幕内容翻译页）：与全 App 推入转场一致（新页从右滑入，首页左移 30% 并压暗）。
    private func openPage(_ target: Page) {
        guard page == .home else { return }
        if target == .screen {
            screen.errorMessage = nil
        }
        page = target
        settingsProgress = 0
        // 先让目标页以「屏幕外」状态完成一帧布局，再驱动滑入动画。
        DispatchQueue.main.async {
            guard page == target else { return }
            withAnimation(AppPageTransition.animation) {
                settingsProgress = 1
            }
        }
    }

    /// 返回沉浸式翻译首页：反向播放推入转场，动画结束后再切回首页。
    private func closePage() {
        guard page != .home else { return }
        guard settingsProgress > 0.001 else {
            page = .home
            return
        }
        withAnimation(AppPageTransition.animation) {
            settingsProgress = 0
        } completion: {
            guard page != .home, settingsProgress <= 0.001 else { return }
            page = .home
        }
    }

    /// 推入页左边缘右滑返回首页：跟手拖动，松手按位移/速度判定完成或回弹。
    /// 此手势由本页消费，外层 PushNavigation 通过 nestedNavigation 不再响应，避免直接退出整个沉浸式翻译页。
    private func settingsEdgeSwipeBack(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                guard page != .home else { return }
                if !isDraggingBack {
                    guard settingsProgress >= 0.999,
                          value.startLocation.x <= AppPageTransition.edgeWidth,
                          value.translation.width > 0,
                          abs(value.translation.width) > abs(value.translation.height) * 1.2
                    else { return }
                    isDraggingBack = true
                }
                let pulled = value.translation.width / width
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    settingsProgress = min(1, max(0, 1 - pulled))
                }
            }
            .onEnded { value in
                guard isDraggingBack, page != .home else { return }
                isDraggingBack = false
                let predicted = value.predictedEndTranslation.width
                if predicted > width * 0.33 || settingsProgress < 0.55 {
                    closePage()
                } else {
                    withAnimation(AppPageTransition.animation) {
                        settingsProgress = 1
                    }
                }
            }
    }
}

// MARK: - 卡片外观

private extension View {
    /// 白色圆角卡片（浅色白 / 深色 #1C1C1E 自适应）＋柔和投影。
    func immersiveCard() -> some View {
        self
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .shadow(color: Color.black.opacity(0.05), radius: 12, x: 0, y: 4)
    }
}

// MARK: - 手机样机外壳

/// 手机外观壳：圆角深色边框 + 灵动岛，内部为模拟屏幕内容。
private struct PhoneMockupFrame<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(width: 92, height: 194)
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(alignment: .top) {
                Capsule()
                    .fill(Color.black)
                    .frame(width: 28, height: 8)
                    .padding(.top, 5)
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .fill(Color(red: 0.09, green: 0.09, blue: 0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 6)
    }
}

// MARK: - 音视频翻译样机

private struct AudioVideoMockup: View {
    let appearance: PipAppearance
    var scale: CGFloat = 1

    var body: some View {
        PhoneMockupFrame {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.16, green: 0.34, blue: 0.78),
                        Color(red: 0.34, green: 0.24, blue: 0.66),
                        Color(red: 0.09, green: 0.11, blue: 0.21)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Circle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 70, height: 70)
                    .blur(radius: 9)
                    .offset(x: -24, y: -58)
                Circle()
                    .fill(Palette.teal.opacity(0.30))
                    .frame(width: 56, height: 56)
                    .blur(radius: 10)
                    .offset(x: 30, y: -24)

                // 简化的「正在播放的人物」剪影。
                VStack(spacing: -3) {
                    Circle()
                        .fill(Color.white.opacity(0.82))
                        .frame(width: 22, height: 22)
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.white.opacity(0.82))
                        .frame(width: 46, height: 30)
                }
                .offset(y: -20)

                // 左下角画中画字幕浮窗：随「显示原文 / 背景色 / 字号」实时变化。
                VStack {
                    Spacer()
                    HStack {
                        MiniPipPreview(appearance: appearance)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.leading, 5)
                .padding(.bottom, 9)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 100, height: 202)
        .scaleEffect(scale)
        .frame(width: 100 * scale, height: 202 * scale)
    }
}

/// 样机里的迷你字幕浮窗，配色与画中画渲染保持一致。
private struct MiniPipPreview: View {
    let appearance: PipAppearance

    private var isDark: Bool { appearance.theme.resolvedIsDark }

    private var translationSize: CGFloat {
        switch appearance.fontSize {
        case .small: return 5.6
        case .medium: return 6.4
        case .large: return 7.4
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1.5) {
            if appearance.showSource {
                Text("Hello everyone")
                    .font(.system(size: translationSize * 0.82))
                    .foregroundStyle(isDark ? Color.white.opacity(0.58) : Color(red: 0.36, green: 0.39, blue: 0.45))
                    .lineLimit(1)
            }
            Text("大家好，欢迎收看")
                .font(.system(size: translationSize, weight: .medium))
                .foregroundStyle(isDark ? Color.white : Color(red: 0.08, green: 0.09, blue: 0.12))
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3.5)
        .frame(width: 76, alignment: .leading)
        .background(
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.055, green: 0.07, blue: 0.105), Color(red: 0.115, green: 0.135, blue: 0.19)]
                    : [Color.white, Color(red: 0.93, green: 0.945, blue: 0.975)],
                startPoint: .top,
                endPoint: .bottom
            ),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.25), radius: 4, x: 0, y: 2)
    }
}

// MARK: - 屏幕内容翻译样机（占位）

private struct ScreenContentMockup: View {
    var scale: CGFloat = 1

    var body: some View {
        PhoneMockupFrame {
            ZStack {
                Color(red: 0.96, green: 0.97, blue: 0.99)

                VStack(spacing: 0) {
                    HStack {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 6, weight: .semibold))
                            .foregroundStyle(Color(red: 0.40, green: 0.43, blue: 0.50))
                        Spacer()
                        Capsule()
                            .fill(Color.black.opacity(0.55))
                            .frame(width: 30, height: 4)
                        Spacer()
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 6, weight: .semibold))
                            .foregroundStyle(Color(red: 0.40, green: 0.43, blue: 0.50))
                    }
                    .padding(.horizontal, 7)
                    .padding(.top, 19)
                    Spacer()
                }

                // 选区框：蓝色虚线 + 四角手柄 + 「待翻译区域」。
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Palette.blue.opacity(0.10))
                    .frame(width: 78, height: 54)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Palette.blue, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    )
                    .overlay(alignment: .topLeading) { selectionHandle() }
                    .overlay(alignment: .topTrailing) { selectionHandle() }
                    .overlay(alignment: .bottomLeading) { selectionHandle() }
                    .overlay(alignment: .bottomTrailing) { selectionHandle() }
                    .overlay(
                        Text("待翻译区域")
                            .font(.system(size: 5.5, weight: .medium))
                            .foregroundStyle(Palette.blue)
                    )
                    .offset(y: -12)

                VStack(spacing: 4) {
                    Capsule()
                        .fill(Color.black.opacity(0.10))
                        .frame(width: 56, height: 4)
                    Capsule()
                        .fill(Color.black.opacity(0.07))
                        .frame(width: 44, height: 4)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Palette.blue)
                        .frame(width: 66, height: 14)
                        .padding(.top, 3)
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 100, height: 202)
        .scaleEffect(scale)
        .frame(width: 100 * scale, height: 202 * scale)
    }

    private func selectionHandle() -> some View {
        Circle()
            .fill(Palette.blue)
            .frame(width: 5, height: 5)
    }
}

// MARK: - 背景色选项缩略图

private struct ThemeSwatch: View {
    let theme: PipTheme

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(fill)
            .overlay {
                VStack(spacing: 2) {
                    Capsule()
                        .fill(lineColor)
                        .frame(width: 12, height: 2)
                    Capsule()
                        .fill(lineColor.opacity(0.7))
                        .frame(width: 9, height: 2)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
            )
            .frame(width: 26, height: 20)
    }

    private var fill: AnyShapeStyle {
        switch theme {
        case .light:
            return AnyShapeStyle(Color.white)
        case .dark:
            return AnyShapeStyle(Color(red: 0.12, green: 0.14, blue: 0.20))
        case .system:
            return AnyShapeStyle(
                LinearGradient(
                    colors: [Color.white, Color(red: 0.12, green: 0.14, blue: 0.20)],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                )
            )
        }
    }

    private var lineColor: Color {
        switch theme {
        case .light: return Color.primary.opacity(0.35)
        case .dark: return Color.white.opacity(0.75)
        case .system: return Color.primary.opacity(0.55)
        }
    }
}

/// 画中画启动诊断面板：展示关键状态与完整启动日志，便于真机排查「浮窗不弹」。
struct PipDiagnosticsSheet: View {
    let log: [String]
    let isSupported: Bool
    let isActive: Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("状态") {
                    LabeledContent("设备支持画中画", value: isSupported ? "是" : "否")
                    LabeledContent("当前浮窗", value: isActive ? "已开启" : "未开启")
                }
                Section("启动日志") {
                    if log.isEmpty {
                        Text("暂无日志，请先开启一次浮窗。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(log, id: \.self) { line in
                            Text(line)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("画中画诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !log.isEmpty {
                        Button("复制日志") {
                            UIPasteboard.general.string = log.joined(separator: "\n")
                        }
                    }
                }
            }
        }
    }
}
