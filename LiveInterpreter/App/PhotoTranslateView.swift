import AVFoundation
import SwiftUI
import UIKit

/// 「拍照翻译」页：进入即开启后置摄像头，拍照后在本机完成文字识别与翻译，展示原文与译文。
struct PhotoTranslateView: View {
    let onBack: () -> Void

    @StateObject private var camera = CameraController()
    @StateObject private var translator = PhotoTranslator()
    @State private var languagePickerSide: LanguagePickerSide?
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var showCaptureError = false
    @State private var showFullText = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()
            content(isLandscape: isLandscape)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PageHeader(title: "拍照翻译", onBack: handleBack, backdrop: .grouped)
        }
        .languagePickerOverlay(
            side: $languagePickerSide,
            title: { $0 == .source ? "选择源语言" : "选择译文语言" },
            subtitle: { $0 == .source ? "照片中要识别的文字语言" : "翻译后的目标语言" },
            options: { side in side == .source ? LanguageChoice.sourceCases : LanguageChoice.allCases },
            selected: { $0 == .source ? translator.sourceChoice : translator.targetChoice },
            onSelect: { side, choice in
                if side == .source {
                    translator.selectSourceLanguage(choice)
                } else {
                    translator.selectTargetLanguage(choice)
                }
            }
        )
        .onAppear { camera.start() }
        .onDisappear {
            camera.stop()
            copyResetTask?.cancel()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if isCameraStage { camera.start() }
            } else if phase == .background {
                camera.stop()
            }
        }
        .alert("拍照失败", isPresented: $showCaptureError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("未能获取照片，请重试。")
        }
        .sheet(isPresented: $showFullText) {
            fullTextSheet
        }
    }

    /// 横屏判定：iPhone 横屏时垂直尺寸类别为紧凑；不依赖 GeometryReader，避免旋转过程中布局反复协商。
    private var isLandscape: Bool {
        verticalSizeClass == .compact
    }

    private var isCameraStage: Bool {
        if case .camera = translator.stage { return true }
        return false
    }

    // MARK: - 页面布局

    private func content(isLandscape: Bool) -> some View {
        // 用 AnyLayout 只切换排布方向，不换子视图结构：旋转时取景层 UIView 保持同一实例，不销毁重建。
        let layout = isLandscape
            ? AnyLayout(HStackLayout(spacing: 0))
            : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            viewfinder
                .padding(.leading, isLandscape ? 12 : 16)
                .padding(.trailing, isLandscape ? 8 : 16)
            VStack(spacing: isLandscape ? 14 : 12) {
                if isLandscape {
                    Spacer(minLength: 0)
                }
                languageRow
                    .padding(.horizontal, isLandscape ? 0 : 16)
                    .disabled(!isCameraStage)
                    .opacity(isCameraStage ? 1 : 0.45)
                if isLandscape {
                    stageControls(isLandscape: true)
                    Spacer(minLength: 0)
                } else {
                    // 竖屏底部操作区固定高度：拍照后取景框不上下跳动。
                    ZStack {
                        if isCameraStage {
                            shutterBar
                        } else {
                            stageControls(isLandscape: false)
                        }
                    }
                    .frame(height: 102)
                }
            }
            // 横屏右侧控制区收窄，把宽度让给取景框。
            .frame(width: isLandscape ? 210 : nil)
            .padding(.trailing, isLandscape ? 12 : 0)
        }
        .padding(.top, isLandscape ? 8 : 6)
        .padding(.bottom, isLandscape ? 8 : 0)
    }

    private var viewfinder: some View {
        ZStack {
            viewfinderContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.06, green: 0.07, blue: 0.09))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    /// 取景框内容：拍照后不跳页，直接在取景框内冻结照片、播放识别动画并叠加译文。
    @ViewBuilder
    private var viewfinderContent: some View {
        switch translator.stage {
        case .camera:
            cameraLiveContent
        case .processing(let image, let step):
            capturedPhoto(image)
                .overlay { ScanAnimationOverlay(step: step) }
        case .result(let image, let result):
            capturedPhoto(image, lines: result.lines)
                .overlay(alignment: .top) {
                    detectedBadge(result)
                        .padding(.top, 16)
                        .padding(.horizontal, 16)
                }
        case .failure(let image, let message):
            capturedPhoto(image)
                .overlay { failureOverlay(message) }
        }
    }

    @ViewBuilder
    private var cameraLiveContent: some View {
        switch camera.state {
        case .ready:
            CameraPreviewView(
                session: camera.session,
                device: camera.device,
                onCaptureAngleChange: camera.updateCaptureRotationAngle
            )
            .overlay { viewfinderOverlay }
        case .idle, .preparing:
            cameraNotice(
                systemImage: "camera.fill",
                title: "正在开启相机…",
                message: nil,
                showsProgress: true,
                actionTitle: nil
            )
        case .denied:
            cameraNotice(
                systemImage: "camera.fill",
                title: "无法使用相机",
                message: "请在系统设置中允许「即听同传」访问相机，即可拍照翻译。",
                showsProgress: false,
                actionTitle: "前往设置"
            )
        case .unavailable:
            cameraNotice(
                systemImage: "camera.fill",
                title: "相机不可用",
                message: "当前设备没有可用的摄像头，请在 iPhone 上使用拍照翻译。",
                showsProgress: false,
                actionTitle: nil
            )
        }
    }

    private func cameraNotice(
        systemImage: String,
        title: String,
        message: String?,
        showsProgress: Bool,
        actionTitle: String?
    ) -> some View {
        VStack(spacing: 10) {
            if showsProgress {
                ProgressView()
                    .tint(.white)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.75))
            }
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
            if let message {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 36)
            }
            if let actionTitle {
                Button(action: openSettings) {
                    Text(actionTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(height: 40)
                        .background(Palette.blue, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var viewfinderOverlay: some View {
        ZStack {
            ScanCorners()
                .stroke(Color.white.opacity(0.92), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                .padding(52)
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("将文字放入取景框内，点按快门拍照")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
            }
        }
    }

    private var languageRow: some View {
        HStack(spacing: 8) {
            languagePill(
                side: .source,
                choice: translator.sourceChoice,
                accessibilityName: "源语言"
            )

            Button {
                translator.toggleDirection()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换翻译方向")

            languagePill(
                side: .target,
                choice: translator.targetChoice,
                accessibilityName: "译文语言"
            )
        }
    }

    private func languagePill(
        side: LanguagePickerSide,
        choice: LanguageChoice,
        accessibilityName: String
    ) -> some View {
        Button {
            languagePickerSide = side
        } label: {
            HStack(spacing: 5) {
                Text(choice.displayName)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 6, x: 0, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(accessibilityName)：\(choice.displayName)")
    }

    private var shutterBar: some View {
        VStack(spacing: 6) {
            Button(action: capture) {
                ZStack {
                    Circle()
                        .strokeBorder(Palette.blue.opacity(0.22), lineWidth: 4)
                        .frame(width: 70, height: 70)
                    Circle()
                        .fill(Palette.blue)
                        .frame(width: 56, height: 56)
                    if camera.isCapturing {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(camera.state != .ready || camera.isCapturing)
            .opacity(camera.state == .ready ? 1 : 0.4)
            .accessibilityLabel("拍照")

            Text("点按快门拍照，自动识别并翻译文字")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    // MARK: - 拍照后（取景框内叠加）

    /// 冻结的取景画面：按照片铺满取景框（与相机预览一致），有译文时在对应文字位置叠加译文。
    private func capturedPhoto(
        _ image: UIImage,
        lines: [PhotoTranslator.TranslatedLine] = []
    ) -> some View {
        GeometryReader { geometry in
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                if !lines.isEmpty {
                    let imageRect = Self.filledRect(imageSize: image.size, in: geometry.size)
                    ForEach(lines) { line in
                        TranslatedLineChip(line: line, imageRect: imageRect)
                    }
                }
            }
        }
    }

    /// 照片按 scaledToFill 铺满容器后，图片实际占据的矩形（超出容器的部分被裁剪）。
    private static func filledRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = max(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: (container.width - size.width) / 2,
            y: (container.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }

    private func detectedBadge(_ result: PhotoTranslator.Result) -> some View {
        let text: String = {
            if let detected = result.detectedSource {
                return "检测到 \(detected.displayName) · 译文 → \(result.targetLanguage.displayName)"
            }
            return "译文 → \(result.targetLanguage.displayName)"
        }()
        return Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.black.opacity(0.55), in: Capsule())
    }

    private func failureOverlay(_ message: String) -> some View {
        ZStack {
            Color.black.opacity(0.3)
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("翻译未完成")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 24)
        }
        .allowsHitTesting(false)
    }

    // MARK: - 拍照后的操作区

    @ViewBuilder
    private func stageControls(isLandscape: Bool) -> some View {
        switch translator.stage {
        case .camera:
            shutterBar
        case .processing:
            processingControl
        case .result(_, let result):
            resultControls(result, isLandscape: isLandscape)
        case .failure:
            failureControls(isLandscape: isLandscape)
        }
    }

    private var processingControl: some View {
        ProgressView()
            .tint(Palette.blue)
            .controlSize(.large)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
    }

    @ViewBuilder
    private func resultControls(_ result: PhotoTranslator.Result, isLandscape: Bool) -> some View {
        let height: CGFloat = isLandscape ? 42 : 48
        if isLandscape {
            VStack(spacing: 8) {
                primaryAction("重新拍照", systemImage: "camera.fill", height: height) { retake() }
                secondaryAction(
                    copied ? "已复制" : "复制译文",
                    systemImage: copied ? "checkmark" : "doc.on.doc",
                    tint: copied ? Palette.teal : .primary,
                    height: height
                ) { copy(result.translatedText) }
                secondaryAction("原文与译文", systemImage: "doc.text", height: height) {
                    showFullText = true
                }
            }
        } else {
            HStack(spacing: 8) {
                secondaryAction(
                    copied ? "已复制" : "复制译文",
                    systemImage: copied ? "checkmark" : "doc.on.doc",
                    tint: copied ? Palette.teal : .primary,
                    height: height
                ) { copy(result.translatedText) }
                secondaryAction("全文", systemImage: "doc.text", height: height) {
                    showFullText = true
                }
                primaryAction("重新拍照", systemImage: "camera.fill", height: height) { retake() }
            }
            .padding(.horizontal, 16)
        }
    }

    private func failureControls(isLandscape: Bool) -> some View {
        primaryAction("重新拍照", systemImage: "camera.fill", height: isLandscape ? 42 : 48) { retake() }
            .padding(.horizontal, isLandscape ? 0 : 16)
    }

    private func primaryAction(
        _ title: String,
        systemImage: String,
        height: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Palette.blue, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func secondaryAction(
        _ title: String,
        systemImage: String,
        tint: Color = .primary,
        height: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 6, x: 0, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 原文与译文

    @ViewBuilder
    private var fullTextSheet: some View {
        if case .result(_, let result) = translator.stage {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 14) {
                        sourceCard(result)
                        translationCard(result)
                    }
                    .padding(16)
                }
                .scrollIndicators(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle("原文与译文")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showFullText = false }
                    }
                }
            }
        }
    }

    private func sourceCard(_ result: PhotoTranslator.Result) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("原文")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.blue)
                if let detected = result.detectedSource {
                    Text("检测到 \(detected.displayName)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                }
            }
            Text(result.sourceText)
                .font(.system(size: 15))
                .foregroundStyle(.primary)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(16)
        .background(cardBackground)
    }

    private func translationCard(_ result: PhotoTranslator.Result) -> some View {
        let text = result.translatedText
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Text("译文")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.teal)
                    Text("→ \(result.targetLanguage.displayName)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    copy(text)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(copied ? Palette.teal : Palette.blue)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.primary.opacity(0.05), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "已复制译文" : "复制译文")
            }
            Text(text)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
                .lineSpacing(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(16)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .shadow(color: Color.black.opacity(0.05), radius: 10, x: 0, y: 4)
    }

    // MARK: - 操作

    private func capture() {
        camera.capturePhoto { image in
            guard let image else {
                showCaptureError = true
                return
            }
            camera.stop()
            Task { await translator.translate(image: image) }
        }
    }

    /// 顶栏返回：取景中返回首页；识别中 / 结果 / 失败时先取消当前识别并回到取景继续拍。
    private func handleBack() {
        if isCameraStage {
            onBack()
        } else {
            retake()
        }
    }

    private func retake() {
        copyResetTask?.cancel()
        copied = false
        showFullText = false
        translator.reset()
        camera.start()
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        copied = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - 识别动画与译文叠加

/// 点阵微粒：均匀细小底点 + 稀疏冷白闪烁亮点，叠在识别画面上，轻且不遮挡内容。
private struct DotMatrixOverlay: View {
    @State private var twinkle = false

    var body: some View {
        ZStack {
            Canvas { context, size in
                // 均匀底点：11pt 网格，直径约 1.8pt，透明度 30%。
                let step: CGFloat = 11
                let radius: CGFloat = 0.9
                var dots = Path()
                var y = step / 2
                while y < size.height {
                    var x = step / 2
                    while x < size.width {
                        dots.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                        x += step
                    }
                    y += step
                }
                context.fill(dots, with: .color(.white.opacity(0.30)))
            }
            Canvas { context, size in
                // 稀疏亮点：两组错开的网格，偏冷蓝白。
                let grids: [(x: CGFloat, y: CGFloat, stepX: CGFloat, stepY: CGFloat)] = [
                    (5, 9, 37, 41),
                    (21, 27, 53, 47),
                ]
                var dots = Path()
                for grid in grids {
                    var y = grid.y
                    while y < size.height {
                        var x = grid.x
                        while x < size.width {
                            dots.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                            x += grid.stepX
                        }
                        y += grid.stepY
                    }
                }
                context.fill(dots, with: .color(Color(red: 0.67, green: 0.84, blue: 1).opacity(0.9)))
            }
            .opacity(twinkle ? 0.95 : 0.28)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                twinkle = true
            }
        }
    }
}

/// 识别 / 翻译进行中的取景动画：扫描光带上下往复、四角标线呼吸闪烁，底部显示当前步骤。
private struct ScanAnimationOverlay: View {
    let step: PhotoTranslator.Step
    @State private var atBottom = false
    @State private var pulse = false

    var body: some View {
        GeometryReader { geometry in
            let bandHeight: CGFloat = 110
            let travel = max(geometry.size.height - bandHeight, 0)
            ZStack(alignment: .top) {
                Color.black.opacity(0.18)
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Palette.blue.opacity(0), Palette.blue.opacity(0.42)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: bandHeight)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(Color.white)
                            .frame(height: 2)
                            .shadow(color: Palette.blue, radius: 6)
                            .shadow(color: Palette.blue.opacity(0.9), radius: 14)
                    }
                }
                .frame(maxWidth: .infinity)
                .offset(y: atBottom ? travel : 0)
                ScanCorners()
                    .stroke(
                        Palette.blue.opacity(pulse ? 0.95 : 0.5),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
                    )
                    .padding(52)
                DotMatrixOverlay()
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.85)
                        Text(step == .recognizing ? "正在识别文字…" : "正在翻译…")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(.bottom, 16)
                }
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) {
                    atBottom = true
                    pulse = true
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// 叠加在照片对应文字位置上的译文条目：出现时淡入并轻微放大。
private struct TranslatedLineChip: View {
    let line: PhotoTranslator.TranslatedLine
    let imageRect: CGRect
    @State private var shown = false

    var body: some View {
        let boxWidth = max(line.box.width * imageRect.width + 6, 12)
        let boxHeight = max(line.box.height * imageRect.height + 4, 12)
        let centerX = imageRect.minX + line.box.midX * imageRect.width
        let centerY = imageRect.minY + (1 - line.box.midY) * imageRect.height
        let fontSize = min(max(boxHeight * 0.52, 8), 20)
        Text(line.translated)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(Color.black.opacity(0.86))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(chipBackground)
            .frame(maxWidth: boxWidth)
            .environment(\.colorScheme, .light)
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.94)
            .position(x: centerX, y: centerY)
            .onAppear {
                withAnimation(.easeOut(duration: 0.26).delay(Double(line.id % 6) * 0.035)) {
                    shown = true
                }
            }
    }

    /// 轻微毛玻璃：浅色超薄材质 + 少量白色提亮 + 细描边，紧贴文字而不压满整行。
    private var chipBackground: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(0.30))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.5), lineWidth: 0.5)
            )
    }
}

// MARK: - 相机取景层

/// 相机实时取景层（AVCaptureVideoPreviewLayer）：用系统 RotationCoordinator 跟随设备朝向，
/// 竖屏 / 横屏都能得到正向的预览，并把拍照角度回传给控制器。
private struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let device: AVCaptureDevice?
    let onCaptureAngleChange: (CGFloat) -> Void

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }

        private var device: AVCaptureDevice?
        private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
        private var previewAngleObservation: NSKeyValueObservation?
        private var captureAngleObservation: NSKeyValueObservation?
        var onCaptureAngleChange: ((CGFloat) -> Void)?

        func attach(device: AVCaptureDevice?) {
            guard let device, self.device !== device else { return }
            self.device = device
            buildCoordinatorIfNeeded()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            buildCoordinatorIfNeeded()
        }

        /// 协调器按重力给出预览 / 拍照角度（主队列回调），竖持 90°，横持 0° / 180°。
        /// 整个视图生命周期只建一次；配置完成前（未入窗）保持为空，入窗后再建。
        private func buildCoordinatorIfNeeded() {
            guard window != nil, rotationCoordinator == nil, let device else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            rotationCoordinator = coordinator
            applyPreviewAngle(coordinator.videoRotationAngleForHorizonLevelPreview)
            previewAngleObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                // 放到下一轮主队列再写 connection：避免在系统旋转 / 布局过程当中同步改预览连接。
                DispatchQueue.main.async { self?.applyPreviewAngle(angle) }
            }
            captureAngleObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelCapture
                DispatchQueue.main.async { self?.onCaptureAngleChange?(angle) }
            }
            onCaptureAngleChange?(coordinator.videoRotationAngleForHorizonLevelCapture)
        }

        private func applyPreviewAngle(_ angle: CGFloat) {
            guard let connection = previewLayer.connection,
                  connection.isVideoRotationAngleSupported(angle) else { return }
            if connection.videoRotationAngle != angle {
                connection.videoRotationAngle = angle
            }
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.onCaptureAngleChange = onCaptureAngleChange
        view.attach(device: device)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.onCaptureAngleChange = onCaptureAngleChange
        uiView.attach(device: device)
    }
}

/// 取景框四角标线。
private struct ScanCorners: Shape {
    func path(in rect: CGRect) -> Path {
        let length = min(rect.width, rect.height) * 0.2
        var path = Path()
        // 左上
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + length))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + length, y: rect.minY))
        // 右上
        path.move(to: CGPoint(x: rect.maxX - length, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + length))
        // 右下
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - length))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - length, y: rect.maxY))
        // 左下
        path.move(to: CGPoint(x: rect.minX + length, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - length))
        return path
    }
}
