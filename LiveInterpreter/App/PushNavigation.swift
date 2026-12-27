import SwiftUI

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

    private static var pushAnimation: Animation {
        .timingCurve(0.25, 0.46, 0.45, 0.94, duration: 0.55)
    }

    private static var popAnimation: Animation {
        .timingCurve(0.25, 0.46, 0.45, 0.94, duration: 0.65)
    }

    /// 左边缘手势的起始判定宽度（pt）。
    private static var edgeWidth: CGFloat { 26 }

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
                guard presentedRoute != nil else { return }
                if !isDraggingBack {
                    // 只有从屏幕左边缘起手、且以横向右滑为主时才接管。
                    guard value.startLocation.x <= Self.edgeWidth,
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
