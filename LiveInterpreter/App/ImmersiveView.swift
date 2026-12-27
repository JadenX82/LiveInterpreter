import SwiftUI
import UIKit
import Combine

/// 「沉浸式翻译」页（音视频翻译，讯飞交互模式）：
/// 示例图轮播 → 「音视频翻译」功能模块（快捷开启）→ 引导浮层确认 → 外观设置 → 诊断。
/// 点「快捷开启」先弹引导浮层，用户点「开始」后才拉起画中画并弹系统共享面板选音源。
/// 只采集视频 / 播客 / 直播等正在播放的声音（不采集屏幕画面），转写 → 翻译 → 浮窗显示，
/// 链路复用 ImmersiveInterpreter，本页只负责交互编排。
struct ImmersiveView: View {
    @ObservedObject var immersive: ImmersiveInterpreter
    let sourceLanguage: SourceLanguage

    @State private var showGuide = false
    @State private var showDiagnostics = false
    @State private var sampleIndex = 0

    private let carouselTimer = Timer.publish(every: 3.2, on: .main, in: .common).autoconnect()

    /// 示例图轮播素材：视频 / 播客 / 直播里的原声 + 中文译文，展示浮窗的实际效果。
    private static let samples: [(source: String, translation: String)] = [
        ("Today we're talking about how AI changes the way we learn.", "今天我们聊聊 AI 如何改变我们的学习方式。"),
        ("この曲は去年の夏にリリースされました。", "这首歌是去年夏天发行的。"),
        ("오늘 라이브 방송에 와 주셔서 감사합니다.", "感谢大家来到今天的直播。"),
    ]

    var body: some View {
        ZStack {
            background
            ScrollView {
                VStack(spacing: 16) {
                    heroPreview
                    if let error = immersive.errorMessage, !error.isEmpty {
                        errorBanner(error)
                    }
                    featureModuleCard
                    appearanceCard
                    diagnosticsButton
                }
                .padding(16)
            }
            if showGuide {
                guideOverlay
            }
        }
        .navigationTitle("沉浸式翻译")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onReceive(carouselTimer) { _ in
            withAnimation(.easeInOut(duration: 0.35)) {
                sampleIndex = (sampleIndex + 1) % Self.samples.count
            }
        }
        .sheet(isPresented: $showDiagnostics) {
            PipDiagnosticsSheet(
                log: immersive.pip.diagnosticLog,
                isSupported: immersive.pip.isSupported,
                isActive: immersive.pip.isActive
            )
        }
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

    // MARK: - 示例图轮播（浮窗效果预览）

    private var heroPreview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("悬浮双语字幕", systemImage: "pip.enter")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.purple)
                Spacer()
                carouselDots
            }
            let sample = Self.samples[sampleIndex]
            PipPreview(
                appearance: immersive.pip.appearance,
                source: sample.source,
                translation: sample.translation
            )
            .id(sampleIndex)
        }
        .padding(16)
        .cardSurface()
    }

    private var carouselDots: some View {
        HStack(spacing: 6) {
            ForEach(0..<Self.samples.count, id: \.self) { index in
                Circle()
                    .fill(index == sampleIndex ? Color.primary : Color.secondary.opacity(0.28))
                    .frame(width: 6, height: 6)
            }
        }
    }

    // MARK: - 音视频翻译模块（快捷开启）

    private var featureModuleCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Palette.purple.opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: "waveform")
                        .font(.headline)
                        .foregroundStyle(Palette.purple)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("音视频翻译")
                        .font(.headline)
                    Text("采集视频、播客、直播的声音并实时翻译")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("开启后在系统共享面板选择内容来源，App 只采集声音、不采集画面。正在播放的外语会实时转写并翻译成中文，以浮窗悬浮显示，可拖动、双指缩放；不播报、不打断原声。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if immersive.isBusy {
                runningControl
            } else {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showGuide = true
                    }
                } label: {
                    Label("快捷开启", systemImage: "pip.enter")
                }
                .buttonStyle(PrimaryActionButtonStyle(colors: [Palette.indigo, Palette.purple]))
            }
        }
        .padding(16)
        .cardSurface()
    }

    private var runningControl: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Palette.teal)
                .frame(width: 8, height: 8)
            Text("翻译中，可切到其他 App 看内容")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            Button("停止") {
                Task { await immersive.stop() }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
            .background(Color.red, in: Capsule())
        }
    }

    // MARK: - 引导浮层（确认后才真正开始）

    private var guideOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showGuide = false
                    }
                }

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(Palette.indigo.opacity(0.24))
                        .frame(width: 64, height: 64)
                    Image(systemName: "pip.enter")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 6) {
                    Text("开始音视频翻译")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    Text("将在系统面板选择要翻译的内容来源。App 只采集声音、不采集画面，正在播放的外语会实时转写并翻译成中文，以浮窗悬浮显示。开始后切到视频、播客或直播即可。")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    showGuide = false
                    immersive.begin(sourceLanguage: sourceLanguage)
                } label: {
                    Label("开始", systemImage: "play.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            LinearGradient(
                                colors: [Palette.indigo, Palette.purple],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showGuide = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(14)
            }
            .padding(28)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    // MARK: - 浮窗外观设置

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("浮窗外观", systemImage: "paintbrush")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.indigo)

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
                Color.secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
        .buttonStyle(.plain)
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
