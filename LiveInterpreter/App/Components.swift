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

// MARK: - 正方形功能入口卡片

/// 主屏的正方形功能卡片：渐变底 + 液态玻璃光斑 + 图标 + 标题 + 副标题。
struct FeatureCard: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let colors: [Color]

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(
                    LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                )

            // 液态玻璃光斑（半透明圆形磨砂层，贴边会被圆角裁剪）。
            Circle()
                .fill(Color.white.opacity(0.20))
                .frame(width: 110, height: 110)
                .offset(x: 66, y: -70)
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
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                Spacer(minLength: 0)
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(14)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: colors.first?.opacity(0.34) ?? .clear, radius: 14, x: 0, y: 8)
    }
}

// MARK: - 圆形玻璃按钮（右上角语言 / 我的）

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

// MARK: - 页面顶部栏（自建转场用）

/// 自建页面顶部栏：居中的标题 + 左侧圆形返回按钮。
/// 子页面不走 NavigationStack 的推入转场，避免系统转场把上一页横向推走。
struct PageHeader: View {
    let title: String
    var showsBarBackground: Bool = false
    let onBack: () -> Void

    var body: some View {
        if showsBarBackground {
            content.background(.bar)
        } else {
            content
        }
    }

    private var content: some View {
        ZStack {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack {
                GlassCircleButton(systemImage: "chevron.left", accessibilityLabel: "返回", action: onBack)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 16)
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

            HStack {
                Spacer(minLength: 0)
                Button(trailingTitle, action: onTrailing)
                    .font(.system(size: 17, weight: .semibold))
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 16)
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
