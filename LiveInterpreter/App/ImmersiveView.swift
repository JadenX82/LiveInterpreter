import SwiftUI
import UIKit

/// 「沉浸式浮窗」页：开启画中画双语字幕（采集 → 转写 → 翻译 → 悬浮显示，不播报）。
/// 设置区带与画中画实际渲染一致的实时预览。
struct ImmersiveView: View {
    @ObservedObject var immersive: ImmersiveInterpreter
    let sourceLanguage: SourceLanguage

    private let sampleSource = "This upgrade is a game changer for our workflow."
    private let sampleTranslation = "这次升级彻底改变了我们的工作方式。"

    var body: some View {
        ZStack {
            background
            ScrollView {
                VStack(spacing: 16) {
                    toggleCard
                    if let error = immersive.errorMessage {
                        errorBanner(error)
                    }
                    settingsCard
                    infoCard
                }
                .padding(16)
            }
        }
        .navigationTitle("沉浸式翻译")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(Color(uiColor: .systemGroupedBackground), for: .navigationBar)
    }

    // MARK: - 背景

    private var background: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()
            LinearGradient(
                colors: [Palette.indigo.opacity(0.16), Palette.purple.opacity(0.12), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - 开关卡片

    private var toggleCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Palette.purple.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "pip.enter")
                    .font(.headline)
                    .foregroundStyle(Palette.purple)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("悬浮双语字幕")
                    .font(.headline)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("", isOn: toggleBinding)
                .labelsHidden()
                .disabled(!immersive.pip.isSupported)
        }
        .padding(16)
        .cardSurface()
    }

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { immersive.isBusy },
            set: { newValue in
                if newValue != immersive.isBusy {
                    if newValue {
                        // 同步拉起画中画：保证 startPictureInPicture 在用户手势链里被调用。
                        immersive.begin(sourceLanguage: sourceLanguage)
                    } else {
                        Task { await immersive.stop() }
                    }
                }
            }
        )
    }

    private var statusText: String {
        if immersive.isBusy {
            return "浮窗翻译中，可切到其他 App 看视频"
        }
        if let error = immersive.errorMessage, !error.isEmpty {
            return "启动失败：\(error)"
        }
        if !immersive.pip.isSupported {
            return "当前设备不支持画中画"
        }
        return "开启后选音源，原文与译文悬浮显示，不播报"
    }

    // MARK: - 设置卡片

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            PipPreview(
                appearance: immersive.pip.appearance,
                source: sampleSource,
                translation: sampleTranslation
            )

            Divider()

            Toggle("显示原文", isOn: showSourceBinding)
                .font(.subheadline)

            VStack(alignment: .leading, spacing: 8) {
                Text("浮窗主题")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("浮窗主题", selection: themeBinding) {
                    ForEach(PipTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("译文字号")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("译文字号", selection: fontSizeBinding) {
                    ForEach(PipFontSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(16)
        .cardSurface()
    }

    private var showSourceBinding: Binding<Bool> {
        Binding(
            get: { immersive.pip.appearance.showSource },
            set: { immersive.pip.appearance.showSource = $0 }
        )
    }

    private var themeBinding: Binding<PipTheme> {
        Binding(
            get: { immersive.pip.appearance.theme },
            set: { immersive.pip.appearance.theme = $0 }
        )
    }

    private var fontSizeBinding: Binding<PipFontSize> {
        Binding(
            get: { immersive.pip.appearance.fontSize },
            set: { immersive.pip.appearance.fontSize = $0 }
        )
    }

    // MARK: - 说明

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("使用说明", systemImage: "info.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.indigo)
            Text("开启后在系统面板选「整个屏幕」，字幕即以画中画形式悬浮在其他 App 之上，可拖动位置、双指缩放、点关闭结束。识别复用同传的源语言设置，全程不播报。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .cardSurface()
    }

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
}

/// 浮窗效果预览（与画中画实际渲染一致的配色与层级）。
struct PipPreview: View {
    let appearance: PipAppearance
    let source: String
    let translation: String

    var body: some View {
        VStack(spacing: 8) {
            if appearance.showSource {
                Text(source)
                    .font(.system(size: sourceSize))
                    .foregroundStyle(secondaryColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            Text(translation)
                .font(.system(size: translationSize, weight: .semibold))
                .foregroundStyle(primaryColor)
                .multilineTextAlignment(.center)
                .lineLimit(3)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var backgroundColor: Color {
        appearance.theme == .dark ? Color.black.opacity(0.85) : Color.white.opacity(0.95)
    }

    private var primaryColor: Color {
        appearance.theme == .dark ? .white : Color(white: 0.08)
    }

    private var secondaryColor: Color {
        appearance.theme == .dark ? Color.white.opacity(0.62) : Color(white: 0.25).opacity(0.85)
    }

    private var translationSize: CGFloat {
        switch appearance.fontSize {
        case .small: return 17
        case .medium: return 20
        case .large: return 23
        }
    }

    private var sourceSize: CGFloat {
        translationSize * 0.58
    }
}
