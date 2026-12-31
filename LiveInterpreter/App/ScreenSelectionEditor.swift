import SwiftUI

/// 「屏幕内容翻译 · 选区」页的手机示意选区编辑器：
/// 在示意屏幕上拖动矩形框移动选区、拖动四角 / 四边中点手柄调整大小；
/// 支持竖屏 / 横屏两种示意画布，选区以归一化坐标（0...1，相对共享画面）保存，
/// 供 ScreenContentInterpreter 裁切 OCR 使用。
struct ScreenSelectionEditor: View {
    @Binding var selection: CGRect
    var orientation: ScreenOrientation = .portrait
    /// 一次拖动结束时回调（用于持久化与通知运行中的识别引擎）。
    var onCommit: (CGRect) -> Void = { _ in }

    /// 拖动起始时的选区：拖动过程中基于它叠加位移，避免累计误差。
    @State private var dragStart: CGRect?
    private let minSide: CGFloat = ScreenSelectionStore.minimumSide

    /// 示意屏幕内容区（手机内屏）尺寸：随竖屏 / 横屏切换（横屏宽度控制在一屏内不溢出）。
    private var screenSize: CGSize {
        orientation == .portrait
            ? CGSize(width: 180, height: 378)
            : CGSize(width: 328, height: 158)
    }

    private var isLandscape: Bool { orientation == .landscape }

    private enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var unitPoint: UnitPoint {
            switch self {
            case .topLeft: return UnitPoint(x: 0, y: 0)
            case .top: return UnitPoint(x: 0.5, y: 0)
            case .topRight: return UnitPoint(x: 1, y: 0)
            case .right: return UnitPoint(x: 1, y: 0.5)
            case .bottomRight: return UnitPoint(x: 1, y: 1)
            case .bottom: return UnitPoint(x: 0.5, y: 1)
            case .bottomLeft: return UnitPoint(x: 0, y: 1)
            case .left: return UnitPoint(x: 0, y: 0.5)
            }
        }
    }

    var body: some View {
        phone
            .frame(maxWidth: .infinity)
    }

    private var phone: some View {
        ZStack {
            GeometryReader { proxy in
                let size = proxy.size
                ZStack(alignment: .topLeading) {
                    Color(red: 0.96, green: 0.97, blue: 0.99)
                    hint
                    selectionOverlay(in: size)
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
            }
            .clipShape(RoundedRectangle(cornerRadius: isLandscape ? 24 : 32, style: .continuous))

            // 灵动岛
            VStack {
                Capsule()
                    .fill(Color.black)
                    .frame(width: isLandscape ? 50 : 60, height: isLandscape ? 14 : 18)
                    .padding(.top, isLandscape ? 8 : 10)
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)

            // 底部指示条
            VStack {
                Spacer(minLength: 0)
                Capsule()
                    .fill(Color.black.opacity(0.82))
                    .frame(width: isLandscape ? 56 : 64, height: 4)
                    .padding(.bottom, isLandscape ? 5 : 6)
            }
            .allowsHitTesting(false)
        }
        .frame(width: screenSize.width, height: screenSize.height)
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: isLandscape ? 32 : 40, style: .continuous)
                .fill(Color(red: 0.07, green: 0.075, blue: 0.085))
        )
        .overlay(
            RoundedRectangle(cornerRadius: isLandscape ? 32 : 40, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 12, x: 0, y: 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "翻译选区示意（\(orientation.title)），当前选区占画面 \(Int((ScreenSelectionStore.clamped(selection).width * 100).rounded()))% 宽、\(Int((ScreenSelectionStore.clamped(selection).height * 100).rounded()))% 高"
        )
    }

    /// 屏幕底部提示文案。
    private var hint: some View {
        VStack {
            Spacer(minLength: 0)
            Text(isLandscape ? "拖动选区框调整需要翻译的区域" : "拖动绘制矩形框调整需要\n翻译的区域")
                .font(.system(size: isLandscape ? 10.5 : 11.5))
                .foregroundStyle(Color(red: 0.62, green: 0.64, blue: 0.68))
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, isLandscape ? 10 : 22)
        .allowsHitTesting(false)
    }

    private func selectionOverlay(in size: CGSize) -> some View {
        let rect = pixelRect(in: size)
        return ZStack {
            // 选区矩形：拖动移动。
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Palette.blue.opacity(0.10))
                .frame(width: rect.width, height: rect.height)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Palette.blue, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                )
                .overlay(
                    Text("待翻译区域")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.blue)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("screen"))
                        .onChanged { value in
                            let start = dragStart ?? selection
                            if dragStart == nil { dragStart = start }
                            selection = movedRect(
                                from: start,
                                dx: value.translation.width / size.width,
                                dy: value.translation.height / size.height
                            )
                        }
                        .onEnded { _ in
                            dragStart = nil
                            onCommit(selection)
                        }
                )
                .position(x: rect.midX, y: rect.midY)

            // 8 个手柄：四角 + 四边中点。
            ForEach(Array(Handle.allCases.enumerated()), id: \.offset) { _, handle in
                let point = handlePoint(handle, rect: rect)
                Circle()
                    .fill(Palette.blue)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("screen"))
                            .onChanged { value in
                                let start = dragStart ?? selection
                                if dragStart == nil { dragStart = start }
                                selection = resizedRect(
                                    from: start,
                                    handle: handle,
                                    dx: value.translation.width / size.width,
                                    dy: value.translation.height / size.height
                                )
                            }
                            .onEnded { _ in
                                dragStart = nil
                                onCommit(selection)
                            }
                    )
                    .position(x: point.x, y: point.y)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: "screen")
    }

    private func pixelRect(in size: CGSize) -> CGRect {
        let clamped = ScreenSelectionStore.clamped(selection)
        return CGRect(
            x: clamped.minX * size.width,
            y: clamped.minY * size.height,
            width: clamped.width * size.width,
            height: clamped.height * size.height
        )
    }

    private func handlePoint(_ handle: Handle, rect: CGRect) -> CGPoint {
        CGPoint(
            x: rect.minX + handle.unitPoint.x * rect.width,
            y: rect.minY + handle.unitPoint.y * rect.height
        )
    }

    /// 拖动矩形内部：整体平移，限制在屏幕范围内。
    private func movedRect(from rect: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
        let x = min(max(0, rect.minX + dx), 1 - rect.width)
        let y = min(max(0, rect.minY + dy), 1 - rect.height)
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    /// 拖动某个手柄：只移动对应边，限制在屏幕范围内且保持最小尺寸。
    private func resizedRect(from rect: CGRect, handle: Handle, dx: CGFloat, dy: CGFloat) -> CGRect {
        var left = rect.minX
        var right = rect.maxX
        var top = rect.minY
        var bottom = rect.maxY
        switch handle {
        case .topLeft: left += dx; top += dy
        case .top: top += dy
        case .topRight: right += dx; top += dy
        case .right: right += dx
        case .bottomRight: right += dx; bottom += dy
        case .bottom: bottom += dy
        case .bottomLeft: left += dx; bottom += dy
        case .left: left += dx
        }
        left = min(max(0, left), 1)
        right = min(max(0, right), 1)
        top = min(max(0, top), 1)
        bottom = min(max(0, bottom), 1)
        if right - left < minSide {
            switch handle {
            case .left, .topLeft, .bottomLeft:
                left = max(0, right - minSide)
            default:
                right = min(1, left + minSide)
            }
            if right - left < minSide {
                left = 0
                right = minSide
            }
        }
        if bottom - top < minSide {
            switch handle {
            case .top, .topLeft, .topRight:
                top = max(0, bottom - minSide)
            default:
                bottom = min(1, top + minSide)
            }
            if bottom - top < minSide {
                top = 0
                bottom = minSide
            }
        }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
