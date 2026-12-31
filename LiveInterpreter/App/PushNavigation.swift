import SwiftUI

/// 全 App 页面转场规格（定稿参数，所有通过卡片进入的二级页面统一复用）。
///
/// | 项目 | 值 |
/// |---|---|
/// | 进入动画 | 0.35s |
/// | 返回动画 | 0.35s |
/// | 曲线 | `timingCurve(0.25, 0.46, 0.45, 1)` |
/// | 手势 | 左边缘右滑跟手返回，松手按位移/速度判定完成或回弹 |
///
/// 约定：任何新增页面从卡片进入时都走 `PushNavigation`，不要退回系统
/// `NavigationStack` 推入，也不要另写淡入淡出；改时长/曲线只改这里。
enum AppPageTransition {
    /// 进入动画与返回动画共用的时长（秒）。
    static let duration: Double = 0.35
    /// 缓动曲线：cubic-bezier(0.25, 0.46, 0.45, 1)（easeOutQuad），收尾利落。
    static let animation: Animation = .timingCurve(0.25, 0.46, 0.45, 1, duration: duration)
    /// 左边缘返回手势的起始判定宽度（pt）。
    static let edgeWidth: CGFloat = 26
}

/// 详情页内嵌套子页面的返回协调：子页面（如沉浸式翻译 → 音视频翻译设置页）存在时由子页面
/// 接管左边缘右滑返回，外层 PushNavigation 不再响应，避免直接退出整个详情页。
@MainActor
final class NestedEdgeBackCoordinator: ObservableObject {
    /// 嵌套子页面当前是否消费左边缘返回手势。
    @Published var consumesEdgeBack = false
}

/// 自建横向推入 / 退出转场容器（替代 NavigationStack 的 push 跳转）。
///
/// - 进入二级页：新页面从右侧滑入，底层页面向左移动 30% 并逐渐压暗；
/// - 返回：反向播放；同时支持从屏幕左边缘向右拖动、跟手拖拽返回；
/// - 不使用系统导航栈，避免转场时带动底层页面偏移 / 抽帧。
struct PushNavigation<Route: Hashable, Root: View, Detail: View>: View {
    @Binding var route: Route?

    private let root: () -> Root
    private let detail: (Route) -> Detail

    /// 正在展示的详情页；退出动画播放期间仍保留，动画结束后才清空。
    @State private var presentedRoute: Route?
    /// 详情页进入进度：0 = 完全在屏幕右侧外，1 = 完全进入。
    @State private var progress: CGFloat = 0
    /// 是否已通过左边缘拖拽激活返回手势。
    @State private var isDraggingBack = false
    /// 供详情页内的嵌套子页面注册边缘返回接管状态。
    @StateObject private var nestedBack = NestedEdgeBackCoordinator()

    private static var pushAnimation: Animation { AppPageTransition.animation }

    private static var popAnimation: Animation { AppPageTransition.animation }

    init(
        route: Binding<Route?>,
        @ViewBuilder root: @escaping () -> Root,
        @ViewBuilder detail: @escaping (Route) -> Detail
    ) {
        self._route = route
        self.root = root
        self.detail = detail
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)

            ZStack {
                root()
                    .overlay {
                        if presentedRoute != nil {
                            Color.black
                                .opacity(0.12 * progress)
                                .ignoresSafeArea()
                                .allowsHitTesting(false)
                        }
                    }
                    .offset(x: presentedRoute == nil ? 0 : -width * 0.30 * progress)
                    .allowsHitTesting(presentedRoute == nil)

                if let presentedRoute {
                    detail(presentedRoute)
                        .environmentObject(nestedBack)
                        .overlay(alignment: .leading) {
                            // 新页面左边缘的投影，随页面一起移动，完全进入后移出屏幕不可见。
                            LinearGradient(
                                colors: [Color.black.opacity(0.02), Color.black.opacity(0.20)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 14)
                            .offset(x: -14)
                            .allowsHitTesting(false)
                        }
                        .offset(x: width * (1 - progress))
                        // 仅在完全展示、且不在边缘右滑返回时才接收触摸：
                        // 1) 返回滑出 / 推入过程中屏蔽触摸，避免点首页卡片误触滑出页面上的按钮；
                        // 2) 左边缘右滑返回时同步禁用内容交互，否则起手落在全宽按钮（如「播报音色」）上会同时在松手时触发按钮点击。
                        .allowsHitTesting(progress >= 0.999 && !isDraggingBack)
                        .disabled(!(progress >= 0.999 && !isDraggingBack))
                        .zIndex(1)
                }
            }
            .simultaneousGesture(edgeSwipeBack(width: width))
        }
        .onChange(of: route) { _, newRoute in
            if let newRoute {
                open(newRoute)
            } else if presentedRoute != nil {
                closeAnimated()
            }
        }
    }

    // MARK: - 转场

    private func open(_ newRoute: Route) {
        presentedRoute = newRoute
        progress = 0
        // 先让新页面以「屏幕外」状态完成一帧布局，再驱动滑入动画。
        DispatchQueue.main.async {
            withAnimation(Self.pushAnimation) {
                progress = 1
            }
        }
    }

    private func closeAnimated() {
        guard presentedRoute != nil else { return }
        guard progress > 0.001 else {
            finishClose()
            return
        }
        withAnimation(Self.popAnimation) {
            progress = 0
        } completion: {
            guard progress <= 0.001 else { return }
            finishClose()
        }
    }

    private func finishClose() {
        presentedRoute = nil
        if route != nil {
            route = nil
        }
    }

    // MARK: - 左边缘右滑返回

    private func edgeSwipeBack(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                guard presentedRoute != nil, !nestedBack.consumesEdgeBack else { return }
                if !isDraggingBack {
                    // 只有从屏幕左边缘起手、且以横向右滑为主时才接管。
                    guard value.startLocation.x <= AppPageTransition.edgeWidth,
                          value.translation.width > 0,
                          abs(value.translation.width) > abs(value.translation.height) * 1.2
                    else { return }
                    isDraggingBack = true
                }
                let pulled = value.translation.width / width
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    progress = min(1, max(0, 1 - pulled))
                }
            }
            .onEnded { value in
                guard isDraggingBack, presentedRoute != nil else { return }
                isDraggingBack = false
                let predicted = value.predictedEndTranslation.width
                if predicted > width * 0.33 || progress < 0.55 {
                    closeAnimated()
                } else {
                    withAnimation(Self.pushAnimation) {
                        progress = 1
                    }
                }
            }
    }
}
