import Foundation
import SwiftUI

// MARK: - 卡片表面（液态玻璃）

extension View {
    /// 液态玻璃卡片：磨砂材质 + 高光描边 + 柔和投影。
    func cardSurface(cornerRadius: CGFloat = 24) -> some View {
        self
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.06), radius: 14, x: 0, y: 8)
    }
}

// MARK: - 功能入口卡片（横向长方形）

/// 主屏的功能卡片（横向长方形）：渐变底 + 液态玻璃光斑 + 图标 + 标题 + 副标题。
struct FeatureCard: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let colors: [Color]
    /// 是否显示右上角箭头；「即将上线」等占位卡片不显示。
    var showsArrow: Bool = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(
                    LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                )

            // 液态玻璃光斑（半透明圆形磨砂层，贴边会被圆角裁剪）。
            // 大光斑改放在右下角，避开右上角箭头角标；小光斑仍在左下角。
            Circle()
                .fill(Color.white.opacity(0.20))
                .frame(width: 110, height: 110)
                .offset(x: 116, y: 92)
            Circle()
                .fill(Color.white.opacity(0.10))
                .frame(width: 70, height: 70)
                .offset(x: -32, y: 84)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.24))
                        Image(systemName: systemImage)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 38, height: 38)
                    Spacer(minLength: 0)
                    if showsArrow {
                        ZStack {
                            Circle()
                                .fill(Color.white.opacity(0.24))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.95))
                        }
                        .frame(width: 26, height: 26)
                    }
                }
                Spacer(minLength: 0)
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.top, 4)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: colors.first?.opacity(0.34) ?? .clear, radius: 14, x: 0, y: 8)
    }
}

// MARK: - 逐字字幕

/// 字幕逐字显现：先用完整文本占位，再从左侧逐字露出；占位尺寸不变，打字过程中换行与卡片高度不跳动。
/// 仅最新一条（`animated == true`）播放逐字动画，其余直接整段显示。
/// 总时长由调用方按当前播报语速估算传入，标点处停顿更久，中英文使用同一套从左到右的显现方式。
struct TypewriterText: View {
    let text: String
    let font: Font
    let color: Color
    var animated: Bool = true
    /// 完整显现所需秒数；<= 0 时直接显示全文。
    var duration: TimeInterval = 0

    @State private var revealedCount = 0

    private struct TaskKey: Equatable {
        let text: String
        let animated: Bool
        let duration: TimeInterval
    }

    var body: some View {
        let characters = Array(text)
        let shown = String(characters.prefix(min(max(revealedCount, 0), characters.count)))

        Text(text)
            .font(font)
            .foregroundStyle(color)
            .hidden()
            .overlay(alignment: .topLeading) {
                Text(shown)
                    .font(font)
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .task(id: TaskKey(text: text, animated: animated, duration: duration)) {
                let total = characters.count
                guard animated, total > 0, duration > 0 else {
                    revealedCount = total
                    return
                }
                let weights = Self.weights(for: characters)
                let totalWeight = weights.reduce(0, +)
                guard totalWeight > 0 else {
                    revealedCount = total
                    return
                }
                revealedCount = 1
                for index in 1..<total {
                    if Task.isCancelled { return }
                    let delay = duration * weights[index - 1] / totalWeight
                    try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                    if Task.isCancelled { return }
                    revealedCount = index + 1
                }
            }
    }

    /// 标点 / 空格按停顿分配更多或更少时间，使逐字节奏接近朗读节奏。
    private static func weights(for characters: [Character]) -> [Double] {
        characters.map { character in
            if character.isWhitespace { return 0.25 }
            if "，,、；;：:".contains(character) { return 2.2 }
            if "。！？.!?…".contains(character) { return 3.2 }
            if "“”\"'（）()《》".contains(character) { return 0.1 }
            return 1.0
        }
    }
}

// MARK: - 圆形玻璃按钮（右上角设置 / 返回）

struct GlassCircleButton: View {
    let systemImage: String
    var accessibilityLabel: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 42)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel ?? systemImage)
    }
}

/// 顶部栏左上角返回按钮：统一的「‹」样式（与沉浸式翻译页一致）。
struct HeaderXButton: View {
    var accessibilityLabel: String = "返回"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - 翻译方向栏（源语言 ⇄ 译文语言）

/// 功能页顶部的语言方向栏：左「源语言」、中间可点按切换方向、右「译文语言」。
/// 两侧标签都是下拉菜单（源语言可选：自动识别 / 中文 / 英语 / 日语 / 韩语；译文语言不含自动识别），
/// 用户可直接选择翻译方向；同声传译、沉浸式翻译与对话翻译共用同一套下拉样式。
/// 底部弹层选择语言时，标记当前选的是源语言还是译文语言。
enum LanguagePickerSide: String, Identifiable {
    case source
    case target

    var id: String { rawValue }
}

/// 语言选择底部面板：标题 + 说明 + 带彩色字标的语言列表 + 取消。
/// 直接绘制在页面最上层的自绘浮层里（不依赖系统 sheet 的 detent）：高度只包住内容、贴底显示，
/// 不会出现系统弹层被拉高、底部大片留白、取消按钮被挤出屏幕的问题。
/// 同声传译 / 沉浸式翻译的方向栏与对话翻译共用。
private struct LanguagePickerPanel: View {
    let title: String
    let subtitle: String
    let options: [LanguageChoice]
    let selected: LanguageChoice
    let onSelect: (LanguageChoice) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.primary.opacity(0.22))
                .frame(width: 36, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 12)

            Text(title)
                .font(.system(size: 16, weight: .bold))

            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
                .padding(.bottom, 14)

            VStack(spacing: 2) {
                ForEach(options) { option in
                    Button {
                        onSelect(option)
                    } label: {
                        row(option)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)

            Button {
                onCancel()
            } label: {
                Text("取消")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.82))
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(
                        Color(uiColor: .secondarySystemFill),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity)
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: 24,
                topTrailingRadius: 24,
                style: .continuous
            )
            .fill(Color(uiColor: .systemBackground))
            .shadow(color: Color.black.opacity(0.16), radius: 22, x: 0, y: -6)
            .ignoresSafeArea(edges: .bottom)
        }
        .accessibilityElement(children: .contain)
    }

    private func row(_ option: LanguageChoice) -> some View {
        let isSelected = option == selected
        return HStack(spacing: 12) {
            icon(option)
            VStack(alignment: .leading, spacing: 1) {
                Text(option.displayName)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(caption(for: option))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.teal)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isSelected ? Palette.teal.opacity(0.10) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func caption(for option: LanguageChoice) -> String {
        option == .auto ? "英语 / 日语 / 韩语 自动判断" : option.nativeName
    }

    private func icon(_ option: LanguageChoice) -> some View {
        ZStack {
            if option == .auto {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Palette.teal, Palette.blue],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Circle().fill(iconColor(for: option))
                Text(glyph(for: option))
                    .font(.system(size: glyphSize(for: option), weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    private func iconColor(for option: LanguageChoice) -> Color {
        switch option {
        case .auto: return Palette.teal
        case .chinese: return Color(red: 0.94, green: 0.42, blue: 0.35)
        case .english: return Color(red: 0.25, green: 0.48, blue: 0.88)
        case .japanese: return Color(red: 0.89, green: 0.42, blue: 0.66)
        case .korean: return Color(red: 0.55, green: 0.44, blue: 0.88)
        }
    }

    private func glyph(for option: LanguageChoice) -> String {
        switch option {
        case .auto: return "自"
        case .chinese: return "文"
        case .english: return "EN"
        case .japanese: return "あ"
        case .korean: return "한"
        }
    }

    private func glyphSize(for option: LanguageChoice) -> CGFloat {
        switch option {
        case .auto: return 12
        case .chinese, .japanese: return 14
        case .english: return 11.5
        case .korean: return 12.5
        }
    }
}

/// 浮层宿主：半透明遮罩 + 底部面板；点遮罩或取消关闭，选择后先收起再回调。
private struct LanguagePickerOverlayHost: View {
    @Binding var side: LanguagePickerSide?
    let title: (LanguagePickerSide) -> String
    let subtitle: (LanguagePickerSide) -> String
    let options: (LanguagePickerSide) -> [LanguageChoice]
    let selected: (LanguagePickerSide) -> LanguageChoice
    let onSelect: (LanguagePickerSide, LanguageChoice) -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            if let current = side {
                Color.black.opacity(0.34)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { side = nil }
                    .transition(.opacity)
                    .zIndex(0)

                LanguagePickerPanel(
                    title: title(current),
                    subtitle: subtitle(current),
                    options: options(current),
                    selected: selected(current),
                    onSelect: { choice in
                        side = nil
                        onSelect(current, choice)
                    },
                    onCancel: { side = nil }
                )
                .transition(.move(edge: .bottom))
                .zIndex(1)
            }
        }
        .animation(.easeOut(duration: 0.24), value: side)
    }
}

extension View {
    /// 在页面最上层挂载语言选择底部面板（自绘浮层，覆盖顶部栏与底部操作栏）。
    func languagePickerOverlay(
        side: Binding<LanguagePickerSide?>,
        title: @escaping (LanguagePickerSide) -> String,
        subtitle: @escaping (LanguagePickerSide) -> String,
        options: @escaping (LanguagePickerSide) -> [LanguageChoice],
        selected: @escaping (LanguagePickerSide) -> LanguageChoice,
        onSelect: @escaping (LanguagePickerSide, LanguageChoice) -> Void
    ) -> some View {
        overlay {
            LanguagePickerOverlayHost(
                side: side,
                title: title,
                subtitle: subtitle,
                options: options,
                selected: selected,
                onSelect: onSelect
            )
        }
    }
}

struct LanguageDirectionBar: View {
    /// 当前源语言（说话语言）。
    let source: LanguageChoice
    /// 当前译文语言（翻译后语言）。
    let target: LanguageChoice
    /// 正在翻译（同传 / 浮窗进行中）时锁定方向，避免运行中切换导致引擎与设置不一致。
    let isLocked: Bool
    /// 当前展开语言选择面板的一侧；由所在页面持有并在页面最上层挂载浮层。
    @Binding var activePicker: LanguagePickerSide?
    let onSelectSource: (LanguageChoice) -> Void
    let onSelectTarget: (LanguageChoice) -> Void
    let onSwap: () -> Void

    /// 两侧语言块统一高度，避免中英文行高不同导致左右一高一低。
    @ScaledMetric(relativeTo: .headline) private var chipHeight: CGFloat = 54

    var body: some View {
        HStack(spacing: 12) {
            chip(
                choice: source,
                emphasized: true,
                accessibilityName: "源语言",
                isLocked: isLocked
            )

            Button(action: onSwap) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.teal)
                    .frame(width: 38, height: 38)
                    .background(Palette.teal.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(isLocked)
            .opacity(isLocked ? 0.45 : 1)
            .accessibilityLabel("切换翻译方向")

            chip(
                choice: target,
                emphasized: false,
                accessibilityName: "译文语言",
                isLocked: isLocked
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .cardSurface()
    }

    private func chip(
        choice: LanguageChoice,
        emphasized: Bool,
        accessibilityName: String,
        isLocked: Bool
    ) -> some View {
        Button {
            activePicker = emphasized ? .source : .target
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Text(choice.displayName)
                        .font(.headline)
                        .foregroundStyle(emphasized ? Palette.teal : Color.primary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(choice.nativeName)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: chipHeight)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemBackground).opacity(emphasized ? 0.9 : 0.6))
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .disabled(isLocked)
        .opacity(isLocked ? 0.55 : 1)
        .accessibilityLabel("\(accessibilityName)：\(choice.displayName)")
        .accessibilityHint("点按打开语言选择面板")
    }
}

// MARK: - 顶部栏滚动渐显背景

/// 固定顶部栏在向上滚动时渐显的底色：与所在页面的背景保持一致。
enum PageHeaderBackdrop {
    /// 分组背景（设置、沉浸式翻译、语言包、关于）。
    case grouped
    /// 纯色背景（对话翻译）。
    case plain
    /// 首页：分组背景 + 蓝紫斜向渐变。
    case home
    /// 同声传译页：分组背景 + 青靛斜向渐变。
    case interpreter
}

/// 顶部栏渐显进度：停在顶部（offset ≤ 0）为 0，向上滚动达到 threshold 后为 1。
func headerScrollProgress(for offset: CGFloat, threshold: CGFloat = 28) -> CGFloat {
    min(max(offset / threshold, 0), 1)
}

extension View {
    /// 固定顶部栏背景：停在顶部时透明，向上滚动时按进度逐渐显出与当前页面一致的底色。
    func scrollFadeHeaderBackground(_ backdrop: PageHeaderBackdrop, progress: CGFloat) -> some View {
        background {
            PageHeaderBackdropView(backdrop: backdrop)
                .ignoresSafeArea(edges: .top)
                .opacity(min(max(progress, 0), 1))
                .allowsHitTesting(false)
        }
    }
}

/// 顶部栏渐显底色的绘制：渐变页面取与页面背景同方向、同比例的顶部色带，
/// 使顶栏显色后与下方页面背景无缝衔接。
private struct PageHeaderBackdropView: View {
    let backdrop: PageHeaderBackdrop

    var body: some View {
        ZStack {
            baseColor
            switch backdrop {
            case .grouped, .plain:
                EmptyView()
            case .home:
                gradient(colors: [Palette.blue.opacity(0.14), Palette.purple.opacity(0.10), Color.clear])
            case .interpreter:
                gradient(colors: [Palette.teal.opacity(0.20), Palette.indigo.opacity(0.14), Color.clear])
            }
        }
    }

    private var baseColor: Color {
        switch backdrop {
        case .grouped, .home, .interpreter:
            return Color(uiColor: .systemGroupedBackground)
        case .plain:
            return Color(uiColor: .systemBackground)
        }
    }

    /// 页面背景是铺满整屏的 topLeading → bottomTrailing 渐变；顶栏只覆盖屏幕顶部一小段，
    /// 因此把终点按屏高比例拉到顶栏之外，让顶栏内的渐变位置与页面背景一致。
    private func gradient(colors: [Color]) -> some View {
        LinearGradient(
            colors: colors,
            startPoint: .topLeading,
            endPoint: UnitPoint(x: 1, y: 6.7)
        )
    }
}

// MARK: - 分组卡片（设置 / 语言包 / 关于等自建滚动页）

/// 分组区块：可选标题 + 圆角卡片 + 可选尾部说明，外观对齐系统 insetGrouped。
/// 设置、语言包、关于三页用 ScrollView + 这几个组件代替 List：
/// List 在自建推入转场里首次出现要临时创建大量 cell，容易抽帧、内容闪一下才出现。
struct GroupedSection<Content: View>: View {
    private let header: String?
    private let footer: String?
    private let content: Content

    init(header: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.header = header
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header {
                GroupedSectionText(header)
                    .padding(.bottom, 6)
            }
            VStack(spacing: 0) {
                content
            }
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            if let footer {
                GroupedSectionText(footer)
                    .padding(.top, 6)
            }
        }
    }
}

/// 分组标题 / 尾部说明文字。
private struct GroupedSectionText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 卡片内一行：统一左右 16pt 内边距、最小 44pt 行高，底部可选分隔线。
struct GroupedRow<Content: View>: View {
    private let showsDivider: Bool
    private let content: Content

    init(showsDivider: Bool = true, @ViewBuilder content: () -> Content) {
        self.showsDivider = showsDivider
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            if showsDivider {
                Rectangle()
                    .fill(Color(uiColor: .separator))
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
    }
}

// MARK: - 页面顶部栏（自建转场用）

/// 自建页面顶部栏：居中的标题 + 左侧圆形返回按钮。
/// 子页面不走 NavigationStack 的推入转场，避免系统转场把上一页横向推走。
struct PageHeader: View {
    let title: String
    let onBack: () -> Void
    /// 与所在页面一致的顶部底色。
    var backdrop: PageHeaderBackdrop = .grouped
    /// 顶部栏背景渐显进度：0 透明，1 完全显示底色。
    var scrollProgress: CGFloat = 0

    var body: some View {
        content.scrollFadeHeaderBackground(backdrop, progress: scrollProgress)
    }

    private var content: some View {
        ZStack {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack {
                HeaderXButton(accessibilityLabel: "返回", action: onBack)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 8)
    }
}

/// Sheet 内自建顶部栏：居中标题 + 右侧文本按钮（如「完成」）。
struct SheetHeader: View {
    let title: String
    var trailingTitle: String = "完成"
    let onTrailing: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Button(action: onTrailing) {
                    Text(trailingTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(minWidth: 60, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 48)
        .padding(.leading, 16)
        .padding(.trailing, 6)
    }
}

// MARK: - 按钮样式

struct PrimaryActionButtonStyle: ButtonStyle {
    let colors: [Color]

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: Capsule()
            )
            .shadow(color: colors.first?.opacity(0.30) ?? .clear, radius: 12, x: 0, y: 6)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

struct SecondaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.teal)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Palette.teal.opacity(0.14), in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct DangerActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Color.red.opacity(0.12), in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
