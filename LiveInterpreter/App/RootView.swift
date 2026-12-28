import SwiftUI

/// 根视图（主屏）：无底部导航，顶部问候 + 右上角「语言 / 我的」+ 2×2 功能卡片（含「即将上线」占位卡，长按拖动可换位，不支持删除）。
/// 同传（Interpreter）、对话（ConversationController）、沉浸式音视频翻译（ImmersiveInterpreter）
/// 三个实例都提升到这里，保证切页时各自状态不中断。
/// 子页面用自定义 route + PushNavigation 实现横向推入转场与左边缘右滑返回。
struct RootView: View {
    @StateObject private var interpreter = Interpreter()
    @StateObject private var conversation = ConversationController()
    @StateObject private var immersive = ImmersiveInterpreter()

    @AppStorage(AppearanceKey.storageKey) private var appearanceRaw = AppTheme.light.rawValue

    @State private var showLanguage = false
    @State private var showProfile = false
    @State private var route: AppRoute?

    /// 功能卡片顺序（持久化，逗号分隔的 FeatureKind rawValue）。
    @AppStorage(FeatureOrderKey.storageKey) private var featureOrderRaw = FeatureKind.allCases.map(\.rawValue).joined(separator: ",")
    /// 长按拖动时当前悬停的目标卡片，用于高亮提示。
    @State private var dropTarget: FeatureKind?

    private var currentTheme: AppTheme {
        AppTheme(rawValue: appearanceRaw) ?? .light
    }

    var body: some View {
        PushNavigation(route: $route) {
            home
        } detail: { item in
            page(for: item)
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

    // MARK: - 路由（推入 / 返回由 PushNavigation 驱动动画）

    @ViewBuilder
    private func page(for item: AppRoute) -> some View {
        switch item {
        case .interpreter:
            InterpreterView(interpreter: interpreter, immersive: immersive) {
                route = nil
            }
        case .conversation:
            ConversationView(conversation: conversation) {
                route = nil
            }
        case .immersive:
            ImmersiveView(immersive: immersive, interpreter: interpreter) {
                route = nil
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

    // MARK: - 功能卡片（2×2，长按拖动换位）

    private let featureColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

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
                } else {
                    Text("长按卡片拖动可换位")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            LazyVGrid(columns: featureColumns, spacing: 12) {
                ForEach(featureOrder) { kind in
                    featureCell(kind)
                }
            }
        }
    }

    private var featureOrder: [FeatureKind] {
        FeatureKind.decodeOrder(featureOrderRaw)
    }

    @ViewBuilder
    private func featureCell(_ kind: FeatureKind) -> some View {
        Group {
            if let target = kind.route {
                Button {
                    route = target
                } label: {
                    card(kind)
                }
                .buttonStyle(.plain)
                .accessibilityHint("长按拖动可换位置")
            } else {
                card(kind)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(kind.title)，\(kind.subtitle)")
            }
        }
        .draggable(kind.rawValue)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let dragged = FeatureKind(rawValue: raw) else { return false }
            withAnimation(.snappy(duration: 0.28)) {
                dropTarget = nil
                moveCard(dragged, onto: kind)
            }
            return true
        } isTargeted: { isTargeted in
            if isTargeted {
                dropTarget = kind
            } else if dropTarget == kind {
                dropTarget = nil
            }
        }
        .scaleEffect(dropTarget == kind ? 1.04 : 1)
        .overlay {
            if dropTarget == kind {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.95), lineWidth: 3)
            }
        }
        .animation(.snappy(duration: 0.18), value: dropTarget)
    }

    private func card(_ kind: FeatureKind) -> some View {
        FeatureCard(
            title: kind.title,
            subtitle: kind.subtitle,
            systemImage: kind.systemImage,
            colors: kind.colors,
            showsArrow: kind.route != nil
        )
    }

    /// 长按拖动后把卡片移到目标卡片的位置；只调整顺序，不提供删除。
    private func moveCard(_ dragged: FeatureKind, onto target: FeatureKind) {
        guard dragged != target else { return }
        var order = featureOrder
        guard let from = order.firstIndex(of: dragged), let to = order.firstIndex(of: target) else { return }
        order.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        featureOrderRaw = order.map(\.rawValue).joined(separator: ",")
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

/// 首页功能卡片类型；rawValue 用于持久化卡片顺序。
private enum FeatureKind: String, CaseIterable, Identifiable {
    case interpreter
    case conversation
    case immersive
    case comingSoon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .interpreter: return "同传同译"
        case .conversation: return "对话翻译"
        case .immersive: return "沉浸式翻译"
        case .comingSoon: return "即将上线"
        }
    }

    var subtitle: String {
        switch self {
        case .interpreter: return "实时互译播报"
        case .conversation: return "面对面互译"
        case .immersive: return "音视频实时字幕"
        case .comingSoon: return "敬请期待"
        }
    }

    var systemImage: String {
        switch self {
        case .interpreter: return "waveform"
        case .conversation: return "person.2.fill"
        case .immersive: return "pip.enter"
        case .comingSoon: return "sparkles"
        }
    }

    var colors: [Color] {
        switch self {
        case .interpreter: return [Palette.blue, Palette.teal]
        case .conversation: return [Palette.teal, Palette.green]
        case .immersive: return [Palette.indigo, Palette.purple]
        case .comingSoon:
            return [
                Color(red: 0.52, green: 0.55, blue: 0.62),
                Color(red: 0.36, green: 0.39, blue: 0.47)
            ]
        }
    }

    /// 可进入的二级页面；nil 表示暂未开放（仅占位、可参与换位，不可点按进入）。
    var route: AppRoute? {
        switch self {
        case .interpreter: return .interpreter
        case .conversation: return .conversation
        case .immersive: return .immersive
        case .comingSoon: return nil
        }
    }

    /// 解析持久化的顺序：去重、丢弃未知项，并把缺失的卡片补到末尾。
    static func decodeOrder(_ raw: String) -> [FeatureKind] {
        var seen = Set<FeatureKind>()
        var result: [FeatureKind] = []
        for token in raw.split(separator: ",") {
            if let kind = FeatureKind(rawValue: String(token)), seen.insert(kind).inserted {
                result.append(kind)
            }
        }
        for kind in FeatureKind.allCases where seen.insert(kind).inserted {
            result.append(kind)
        }
        return result
    }
}

/// 首页功能卡片顺序的持久化键。
private enum FeatureOrderKey {
    static let storageKey = "home.featureOrder"
}
