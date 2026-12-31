import SwiftUI
import UIKit
import Combine

/// 「沉浸式翻译」页（音视频翻译）：功能介绍 → 「音视频翻译」模块（快捷开启）→ 外观设置 → 诊断。
/// 点「快捷开启」直接拉起画中画并弹系统共享面板选音源。
/// 只采集视频 / 播客 / 直播等正在播放的声音（不采集屏幕画面），转写 → 翻译 → 浮窗显示，
/// 链路复用 ImmersiveInterpreter，本页只负责交互编排。
struct ImmersiveView: View {
    @ObservedObject var immersive: ImmersiveInterpreter
    @ObservedObject var interpreter: Interpreter
    let onBack: () -> Void

    @State private var showDiagnostics = false

    var body: some View {
        ZStack {
            background
            ScrollView {
                VStack(spacing: 16) {
                    introCard
                    directionBar
                    if let error = immersive.errorMessage, !error.isEmpty {
                        errorBanner(error)
                    }
                    featureModuleCard
                    screenModuleCard
                    appearanceCard
                    diagnosticsButton
                }
                .padding(16)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PageHeader(title: "沉浸式翻译", onBack: onBack)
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

    // MARK: - 功能介绍

    private var introCard: some View {
        HStack(spacing: 8) {
            Text("功能介绍")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.purple)
            Text("实时翻译播客、生肉视频、直播内容")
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
            Palette.purple.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    // MARK: - 翻译方向栏

    private var directionBar: some View {
        LanguageDirectionBar(
            source: interpreter.sourceChoice,
            target: interpreter.targetChoice,
            isLocked: immersive.isBusy || interpreter.isBusy,
            onSelectSource: { interpreter.selectSourceLanguage($0) },
            onSelectTarget: { interpreter.selectTargetLanguage($0) },
            onSwap: {
                interpreter.direction = interpreter.direction.isReverse
                    ? .foreignToChinese
                    : .chineseToForeign
            }
        )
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
                    Text("只采集声音，不采集画面")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if immersive.isBusy {
                runningControl
            } else {
                Button {
                    immersive.begin(
                        sourceLanguage: interpreter.sourceLanguage,
                        direction: interpreter.direction,
                        autoDetect: interpreter.isAutoDetectingSource
                    )
                } label: {
                    Label("快捷开启", systemImage: "pip.enter")
                }
                .buttonStyle(PrimaryActionButtonStyle(colors: [Palette.indigo, Palette.purple]))
            }
        }
        .padding(16)
        .cardSurface()
    }

    // MARK: - 屏幕内容翻译模块（占位：样式与音视频翻译一致，暂不提供交互）

    private var screenModuleCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Palette.purple.opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: "text.viewfinder")
                        .font(.headline)
                        .foregroundStyle(Palette.purple)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("屏幕内容翻译")
                        .font(.headline)
                    Text("识别屏幕文字，翻译后悬浮显示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "hourglass")
                Text("即将上线")
            }
            .font(.headline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Color.secondary.opacity(0.10), in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel("屏幕内容翻译，即将上线")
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
