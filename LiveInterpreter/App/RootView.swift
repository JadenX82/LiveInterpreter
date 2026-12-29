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
    @State private var showInteractionLog = false
    @State private var route: AppRoute?

    /// 功能卡片顺序（持久化，逗号分隔的 FeatureKind rawValue）。
    @AppStorage(FeatureOrderKey.storageKey) private var featureOrderRaw = FeatureKind.allCases.map(\.rawValue).joined(separator: ",")

    /// 自定义长按拖动换位状态：正在拖动的卡片、手指在卡片内的抓取点、手指在棋盘坐标系中的位置。
    @State private var dragKind: FeatureKind?
    @State private var dragGrip: CGSize = .zero
    @State private var dragLocation: CGPoint?

    /// 手势按压状态：按下时刻与是否已因滑动超出阈值而放弃点按 / 长按。
    @State private var pressBeganAt: Date?
    @State private var pressMoved = false
    /// 本次触摸锁定的卡片：按下时由落点换算一次，之后拖动换位改变顺序也不再重新换算。
    @State private var pressKind: FeatureKind?
    /// 长按计时任务：按住到时长自动抬起卡片并开始抖动，不等手指移动触发下一次手势回调。
    @State private var longPressTask: Task<Void, Never>?
    /// 按下期间手指在棋盘中的最新位置（长按触发时用来确定抓取点）。
    @State private var pressLocation: CGPoint?
    /// 抖动起始时刻：按下卡片的一刻就开始计时，抬起后沿用同一相位避免抖动跳变。
    @State private var dragStartedAt = Date()
    /// 本次拖动是否真的发生过换位：用于松手时区分「点按」（未换位且位移很小）与「拖动」。
    @State private var dragDidReorder = false

    /// 按下后多久抬起卡片（放大 + 进入拖动）；抖动本身从按下那一刻就开始。
    private let longPressDuration: TimeInterval = 0.10
    /// 抬起后多久内松手且未移动、未换位仍按点按处理；超过则只落回原位，不打开页面。
    private let tapMaxDuration: TimeInterval = 0.20
    private let dragSlop: CGFloat = 12

    private var currentTheme: AppTheme {
        AppTheme(rawValue: appearanceRaw) ?? .light
    }

    var body: some View {
        ZStack {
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
            .sheet(isPresented: $showInteractionLog) {
                InteractionLogSheet()
            }

            if let notice = immersive.shareEndedNotice {
                shareEndedOverlay(notice)
            }
        }
        .task {
            PipClosedNotifier.shared.prepare()
        }
    }

    /// 画中画被关闭（App 在前台时）的提示卡片：标题 + 简短文案 + 带品牌色背景的「知道了」按钮。
    private func shareEndedOverlay(_ notice: String) -> some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture {}
            VStack(spacing: 16) {
                Text("画中画已关闭")
                    .font(.headline.weight(.semibold))
                Text(notice)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    immersive.shareEndedNotice = nil
                } label: {
                    Text("知道了")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule(style: .continuous).fill(Palette.indigo))
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.12), radius: 24, x: 0, y: 12)
            .padding(.horizontal, 36)
            .preferredColorScheme(currentTheme.colorScheme)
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
                    VStack(alignment: .leading, spacing: 12) {
                        tipCard
                        diagnosticsLink
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 32)
            }
            .scrollDisabled(dragKind != nil)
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

    private let featureSpacing: CGFloat = 12
    /// 卡片宽高比（宽 : 高），大于 1 形成横向长方形。
    private let cardAspectRatio: CGFloat = 1.15
    /// 棋盘宽高比：按 353pt 常见内容宽折算两行卡片 + 行间距后的整体高度，供 GeometryReader 拿到确定高度。
    private var boardAspectRatio: CGFloat {
        let referenceWidth: CGFloat = 353
        let cellWidth = (referenceWidth - featureSpacing) / 2
        let boardHeight = cellWidth / cardAspectRatio * 2 + featureSpacing
        return referenceWidth / boardHeight
    }
    private let featureBoardSpace = "featureBoard"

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

            featureBoard
        }
    }

    private var featureOrder: [FeatureKind] {
        FeatureKind.decodeOrder(featureOrderRaw)
    }

    /// 2×2 棋盘：所有卡片顶左对齐后用 offset 定位，拖动时由手指位置直接驱动，不经过系统拖拽会话，
    /// 避免系统拖拽预览带来的白底圆角/描边方框，也让跟手和换位动画更顺滑。
    /// 手势挂在整个棋盘上、按落点换算卡片（不依赖卡片 offset 后的命中区域，避免 hit-test 与视觉位置不一致）。
    private var featureBoard: some View {
        GeometryReader { geo in
            let cellWidth = max(0, (geo.size.width - featureSpacing) / 2)
            let cell = CGSize(width: cellWidth, height: cellWidth / cardAspectRatio)
            let order = featureOrder

            ZStack(alignment: .topLeading) {
                ForEach(order) { kind in
                    let index = order.firstIndex(of: kind) ?? 0
                    TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isWiggling(kind))) { timeline in
                        card(kind)
                            .rotationEffect(.degrees(wiggleAngle(at: timeline.date, for: kind)))
                    }
                    .animation(.easeOut(duration: 0.16), value: dragKind == kind)
                    .frame(width: cell.width, height: cell.height)
                    .offset(cardOffset(kind, index: index, cell: cell))
                    .zIndex(dragKind == kind ? 10 : 0)
                    .scaleEffect(dragKind == kind ? 1.05 : 1)
                    .shadow(
                            color: Color.black.opacity(dragKind == kind ? 0.22 : 0),
                            radius: dragKind == kind ? 22 : 0,
                            x: 0,
                            y: dragKind == kind ? 14 : 0
                        )
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(kind.title)，\(kind.subtitle)")
                        .accessibilityAddTraits(kind.route != nil ? [.isButton] : [])
                        .accessibilityHint(kind.route != nil ? "点按进入，长按拖动可换位置" : "长按拖动可换位置")
                        .accessibilityAction {
                            openCard(kind)
                        }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: featureBoardSpace)
            .contentShape(Rectangle())
            .simultaneousGesture(boardGesture(cell: cell, order: order))
        }
        .aspectRatio(boardAspectRatio, contentMode: .fit)
        .sensoryFeedback(.selection, trigger: featureOrder)
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.7), trigger: dragKind) { _, newValue in
            newValue != nil
        }
        .onAppear {
            InteractionLog.shared.log("board appear order=\(featureOrderRaw) app=\(AppInfo.versionDisplay)")
        }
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

    /// 按落点换算出对应的卡片：取离落点最近的格子。越界坐标会被夹到棋盘内。
    private func card(at point: CGPoint, cell: CGSize, order: [FeatureKind]) -> FeatureKind {
        guard !order.isEmpty else { return .comingSoon }
        let strideX = cell.width + featureSpacing
        let strideY = cell.height + featureSpacing
        let col = min(max(Int(((point.x - cell.width / 2) / strideX).rounded()), 0), 1)
        let maxRow = max(0, (order.count - 1) / 2)
        let row = min(max(Int(((point.y - cell.height / 2) / strideY).rounded()), 0), maxRow)
        return order[min(row * 2 + col, order.count - 1)]
    }

    /// 是否处于抖动状态：按下卡片即开始抖动（尚未滑动取消）；抬起进入拖动后继续抖动，松手回正。
    private func isWiggling(_ kind: FeatureKind) -> Bool {
        if dragKind == kind { return true }
        return dragKind == nil && pressKind == kind && !pressMoved
    }

    /// 模拟 iOS 主屏「编辑抖动」：约 0.32s 一个来回，左右摆幅并不对称（-2.0° → +1.7° → -1.3° → +2.0° → -2.0°），
    /// 段内 smoothstep 缓动；起手 0.03s 内由 0° 渐入，避免突然跳一下。非抖动状态返回 0°。
    private func wiggleAngle(at date: Date, for kind: FeatureKind) -> Double {
        guard isWiggling(kind) else { return 0 }
        let period = 0.32
        let keys: [Double] = [-2.0, 1.7, -1.3, 2.0, -2.0]
        let elapsed = max(0, date.timeIntervalSince(dragStartedAt))
        let phase = (elapsed.truncatingRemainder(dividingBy: period)) / period
        let scaled = phase * Double(keys.count - 1)
        let index = min(Int(scaled), keys.count - 2)
        let t = scaled - Double(index)
        let eased = t * t * (3 - 2 * t)
        let angle = keys[index] + (keys[index + 1] - keys[index]) * eased
        let ramp = min(1, elapsed / 0.03)
        return angle * (ramp * ramp * (3 - 2 * ramp))
    }

    /// 卡片相对棋盘左上角的偏移：静止时在各自格子，拖动时直接跟随手指（保持抓取点不跳），并被限制在棋盘范围内。
    private func cardOffset(_ kind: FeatureKind, index: Int, cell: CGSize) -> CGSize {
        if dragKind == kind, let location = dragLocation {
            let maxX = cell.width + featureSpacing
            let maxY = cell.height + featureSpacing
            let x = min(max(location.x - dragGrip.width, 0), maxX)
            let y = min(max(location.y - dragGrip.height, 0), maxY)
            return CGSize(width: x, height: y)
        }
        let origin = slotOrigin(index, cell: cell)
        return CGSize(width: origin.x, height: origin.y)
    }

    private func slotOrigin(_ index: Int, cell: CGSize) -> CGPoint {
        let col = index % 2
        let row = index / 2
        return CGPoint(
            x: CGFloat(col) * (cell.width + featureSpacing),
            y: CGFloat(row) * (cell.height + featureSpacing)
        )
    }

    /// 棋盘手势：单个 DragGesture 同时判定点按与长按拖动，卡片由落点换算得到。
    /// - 按下即开始抖动；按住满 0.10s 且未提前滑动 → 由计时任务抬起卡片（放大）并进入拖动换位；
    /// - 0.20s 内松手、位移未超过阈值且未换位 → 点按打开（含快速点按与略慢但仍在抬起初期的点按）；
    /// - 超过 0.20s 后松手（按住抖了一会儿）→ 只落回原位，不打开页面；
    /// - 0.10s 内明显滑动 → 放弃本次触摸，交给外层 ScrollView 滚动。
    private func boardGesture(cell: CGSize, order: [FeatureKind]) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(featureBoardSpace))
            .onChanged { value in
                // 每次新手势开始时按落点锁定卡片；捕获的 order 只用于首次换算。
                if pressKind == nil {
                    if dragKind != nil {
                        InteractionLog.shared.log("drag reset stale kind=\(dragKind?.rawValue ?? "nil")")
                        dragKind = nil
                        dragLocation = nil
                        dragGrip = .zero
                    }
                    pressKind = card(at: value.startLocation, cell: cell, order: order)
                }
                guard let kind = pressKind else { return }
                handleTouchChanged(kind, value: value, cell: cell)
            }
            .onEnded { value in
                longPressTask?.cancel()
                longPressTask = nil
                guard let kind = pressKind else {
                    pressBeganAt = nil
                    pressMoved = false
                    pressLocation = nil
                    return
                }
                handleTouchEnded(kind, value: value)
                pressKind = nil
            }
    }

    private func handleTouchChanged(_ kind: FeatureKind, value: DragGesture.Value, cell: CGSize) {
        if dragKind != nil {
            guard dragKind == kind else { return }
            updateDrag(kind, location: value.location, cell: cell)
            return
        }
        if pressBeganAt == nil {
            let now = Date()
            pressBeganAt = now
            dragStartedAt = now
            pressMoved = false
            pressLocation = value.startLocation
            InteractionLog.shared.log("press down kind=\(kind.rawValue) at=\(fmt(point: value.startLocation))")
            scheduleLongPress(kind: kind, cell: cell)
        }
        pressLocation = value.location
        if distance(value.translation) > dragSlop {
            if !pressMoved {
                pressMoved = true
                longPressTask?.cancel()
                longPressTask = nil
                InteractionLog.shared.log("press cancel kind=\(kind.rawValue) moved=\(fmt(distance(value.translation))) (>\(Int(dragSlop))) → let scroll")
            }
        }
    }

    /// 按住不动满 longPressDuration 后自动抬起卡片：之前的实现只在手指移动产生新回调时才检查时长，
    /// 导致「按住不动没反应，一动才抖」。
    private func scheduleLongPress(kind: FeatureKind, cell: CGSize) {
        longPressTask?.cancel()
        longPressTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(longPressDuration * 1_000_000_000))
            guard !Task.isCancelled, dragKind == nil, !pressMoved, pressKind == kind,
                  pressBeganAt != nil, let location = pressLocation else { return }
            beginDrag(kind, at: location, cell: cell)
        }
    }

    private func handleTouchEnded(_ kind: FeatureKind, value: DragGesture.Value) {
        longPressTask?.cancel()
        longPressTask = nil
        let moved = distance(value.translation)
        let duration = pressBeganAt.map { Date().timeIntervalSince($0) } ?? 0
        if dragKind == kind {
            if !dragDidReorder, moved <= dragSlop, duration <= tapMaxDuration {
                // 抬起后很快松手且没移动、没换位：仍算点按，避免把正常点按吃掉；
                // 真正按住看抖动再松手（超过 tapMaxDuration）只落回原位，不打开页面。
                InteractionLog.shared.log("tap detected kind=\(kind.rawValue) moved=\(fmt(moved)) duration=\(fmt(duration))s (lifted)")
                endDrag()
                openCard(kind)
            } else {
                InteractionLog.shared.log("drag release kind=\(kind.rawValue) moved=\(fmt(moved)) duration=\(fmt(duration))s")
                endDrag()
            }
        } else if dragKind == nil, !pressMoved {
            InteractionLog.shared.log("tap detected kind=\(kind.rawValue) moved=\(fmt(moved)) duration=\(fmt(duration))s")
            openCard(kind)
        } else if dragKind == nil {
            if pressMoved {
                InteractionLog.shared.log("press end after scroll kind=\(kind.rawValue)")
            } else {
                InteractionLog.shared.log("press end no action kind=\(kind.rawValue) moved=\(fmt(moved)) duration=\(fmt(duration))s")
            }
        }
        pressBeganAt = nil
        pressMoved = false
        pressLocation = nil
    }

    private func openCard(_ kind: FeatureKind) {
        guard dragKind == nil, let target = kind.route else {
            InteractionLog.shared.log("open ignored kind=\(kind.rawValue) dragKind=\(dragKind?.rawValue ?? "nil") hasRoute=\(kind.route != nil)")
            return
        }
        InteractionLog.shared.log("open page kind=\(kind.rawValue) → \(target)")
        route = target
    }

    private func beginDrag(_ kind: FeatureKind, at location: CGPoint, cell: CGSize) {
        let order = featureOrder
        guard let index = order.firstIndex(of: kind) else { return }
        let origin = slotOrigin(index, cell: cell)
        InteractionLog.shared.log("drag begin kind=\(kind.rawValue) index=\(index) loc=\(fmt(point: location)) cell=\(fmt(cell.width))x\(fmt(cell.height))")
        dragDidReorder = false
        withAnimation(.snappy(duration: 0.2)) {
            dragKind = kind
            dragGrip = CGSize(width: location.x - origin.x, height: location.y - origin.y)
            dragLocation = location
        }
    }

    private func updateDrag(_ kind: FeatureKind, location: CGPoint, cell: CGSize) {
        // 跟手更新：不加动画，避免手指拖动出现延迟感。
        dragLocation = location

        // 卡片中心最接近哪个格子，就换到哪个位置。
        let order = featureOrder
        guard let from = order.firstIndex(of: kind) else { return }
        let strideX = cell.width + featureSpacing
        let strideY = cell.height + featureSpacing
        let centerX = location.x - dragGrip.width + cell.width / 2
        let centerY = location.y - dragGrip.height + cell.height / 2
        let col = min(max(Int(((centerX - cell.width / 2) / strideX).rounded()), 0), 1)
        let maxRow = max(0, (order.count - 1) / 2)
        let row = min(max(Int(((centerY - cell.height / 2) / strideY).rounded()), 0), maxRow)
        let target = min(row * 2 + col, order.count - 1)
        guard target != from else { return }

        InteractionLog.shared.log("drag reorder kind=\(kind.rawValue) \(from) → \(target)")
        dragDidReorder = true
        withAnimation(.snappy(duration: 0.24)) {
            moveCard(kind, to: target)
        }
    }

    private func endDrag() {
        longPressTask?.cancel()
        longPressTask = nil
        guard dragKind != nil else { return }
        withAnimation(.snappy(duration: 0.26)) {
            dragKind = nil
            dragLocation = nil
        }
        dragGrip = .zero
        dragDidReorder = false
        InteractionLog.shared.log("drag end order=\(featureOrderRaw)")
    }

    private func distance(_ translation: CGSize) -> CGFloat {
        sqrt(translation.width * translation.width + translation.height * translation.height)
    }

    private func fmt(point: CGPoint) -> String {
        String(format: "(%.0f,%.0f)", point.x, point.y)
    }

    private func fmt(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }

    private func fmt(_ value: TimeInterval) -> String {
        String(format: "%.2f", value)
    }

    /// 把卡片移动到指定下标并持久化；只调整顺序，不提供删除。
    private func moveCard(_ kind: FeatureKind, to targetIndex: Int) {
        var order = featureOrder
        guard let from = order.firstIndex(of: kind), from != targetIndex, order.indices.contains(targetIndex) else { return }
        order.remove(at: from)
        order.insert(kind, at: min(targetIndex, order.count))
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

    /// 首页底部：卡片交互诊断日志入口（查看 / 复制 / 清空）。
    private var diagnosticsLink: some View {
        Button {
            showInteractionLog = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "ladybug")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.blue)
                Text("卡片交互诊断日志")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.blue.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("卡片交互诊断日志")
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
