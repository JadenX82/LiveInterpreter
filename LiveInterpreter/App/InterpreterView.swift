import SwiftUI
import UIKit

/// 「同传」页：状态、开始/暂停/结束、播报音色与实时字幕。
/// 与沉浸式浮窗互斥（两者都占用系统音频 / 屏幕采集）。
struct InterpreterView: View {
    @ObservedObject var interpreter: Interpreter
    @ObservedObject var immersive: ImmersiveInterpreter
    let onBack: () -> Void
    @State private var showVoicePicker = false
    @State private var showDiagnostics = false
    @State private var failureMessage = ""
    @State private var showFailureAlert = false
    @State private var headerProgress: CGFloat = 0
    @State private var languagePickerSide: LanguagePickerSide?

    var body: some View {
        ZStack {
            background
            ScrollView {
                VStack(spacing: 16) {
                    directionBar
                    statusCard
                    if let message = interpreter.errorMessage {
                        errorBanner(message)
                    }
                    voiceCard
                    controlCard
                    subtitleCard
                    diagnosticsButton
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                headerScrollProgress(for: geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, progress in
                headerProgress = progress
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PageHeader(title: "同声传译", onBack: onBack, backdrop: .interpreter, scrollProgress: headerProgress)
        }
        .languagePickerOverlay(
            side: $languagePickerSide,
            title: { $0 == .source ? "选择源语言" : "选择译文语言" },
            subtitle: { $0 == .source ? "左侧为要识别的说话语言" : "右侧为翻译后播出的语言" },
            options: { $0 == .source ? LanguageChoice.sourceCases : LanguageChoice.allCases },
            selected: { $0 == .source ? interpreter.sourceChoice : interpreter.targetChoice },
            onSelect: { side, choice in
                if side == .source {
                    interpreter.selectSourceLanguage(choice)
                } else {
                    interpreter.selectTargetLanguage(choice)
                }
            }
        )
        .sheet(isPresented: $showVoicePicker) {
            VoicePickerView(
                speechRate: $interpreter.speechRate,
                englishAccent: $interpreter.englishAccent,
                previewEnabled: !interpreter.isBusy
            )
        }
        .sheet(isPresented: $showDiagnostics) {
            InterpreterDiagnosticsSheet(diagnostics: interpreter.diagnostics)
        }
        .onChange(of: interpreter.status) { _, newStatus in
            guard case .failed(let message) = newStatus else { return }
            // 同传启动失败或采集中断时，除页面横幅外再弹窗 + 震动明确提醒。
            failureMessage = message
            showFailureAlert = true
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        .alert("同传失败", isPresented: $showFailureAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(failureMessage)
        }
    }

    // MARK: - 背景

    private var background: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()
            LinearGradient(
                colors: [Palette.teal.opacity(0.20), Palette.indigo.opacity(0.14), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - 翻译方向栏

    private var directionBar: some View {
        LanguageDirectionBar(
            source: interpreter.sourceChoice,
            target: interpreter.targetChoice,
            isLocked: interpreter.isBusy || immersive.isBusy,
            activePicker: $languagePickerSide,
            onSelectSource: { interpreter.selectSourceLanguage($0) },
            onSelectTarget: { interpreter.selectTargetLanguage($0) },
            onSwap: {
                interpreter.direction = interpreter.direction.isReverse
                    ? .foreignToChinese
                    : .chineseToForeign
            }
        )
    }

    // MARK: - 状态卡片

    private var statusCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: statusGradient,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 54, height: 54)
                Image(systemName: statusIcon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(statusHeadline)
                    .font(.headline)
                Text(statusDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .cardSurface()
    }

    // MARK: - 操作卡片

    private var controlCard: some View {
        VStack(spacing: 12) {
            if interpreter.isBusy {
                HStack(spacing: 12) {
                    if interpreter.status == .listening {
                        Button {
                            Task { await interpreter.pause() }
                        } label: {
                            Label("暂停", systemImage: "pause.fill")
                        }
                        .buttonStyle(SecondaryActionButtonStyle())
                    } else if interpreter.status == .paused {
                        Button {
                            Task { await interpreter.resume() }
                        } label: {
                            Label("继续", systemImage: "play.fill")
                        }
                        .buttonStyle(SecondaryActionButtonStyle())
                    }

                    Button(role: .destructive) {
                        Task { await interpreter.stop() }
                    } label: {
                        Label("结束", systemImage: "stop.fill")
                    }
                    .buttonStyle(DangerActionButtonStyle())
                }
            } else {
                Button {
                    Task { await interpreter.start() }
                } label: {
                    Label("开始同传", systemImage: "play.fill")
                }
                .buttonStyle(PrimaryActionButtonStyle(colors: [Palette.teal, Palette.indigo]))
                .disabled(immersive.isBusy)
                .opacity(immersive.isBusy ? 0.5 : 1)
            }
        }
        .padding(16)
        .cardSurface()
    }

    // MARK: - 音色卡片

    /// 音色卡片：仅右侧「更换」可点击，整行不再响应触摸，避免返回手势起手落在卡片上时误触音色设置。
    private var voiceCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Palette.teal.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: interpreter.voiceStyle.symbol)
                    .font(.headline)
                    .foregroundStyle(Palette.teal)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("播报音色")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(voiceSummary)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            Spacer(minLength: 8)

            Button {
                showVoicePicker = true
            } label: {
                HStack(spacing: 4) {
                    Text("更换")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Palette.teal)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更换播报音色")
        }
        .padding(.leading, 16)
        .padding(.vertical, 16)
        .padding(.trailing, 12)
        .cardSurface()
    }

    // MARK: - 诊断日志入口

    private var diagnosticsButton: some View {
        Button {
            showDiagnostics = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "stethoscope")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.teal)
                Text("同传诊断日志")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.teal.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("同传诊断日志")
    }

    // MARK: - 字幕卡片

    private var subtitleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("实时字幕", systemImage: "text.bubble")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                subtitleStatus
            }

            if interpreter.lines.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text(emptySubtitleHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                ForEach(recentLines) { line in
                    let isLatest = line.id == recentLines.first?.id
                    VStack(alignment: .leading, spacing: 3) {
                        TypewriterText(
                            text: line.source,
                            font: isLatest ? .subheadline.weight(.medium) : .caption,
                            color: Color(uiColor: .secondaryLabel),
                            animated: isLatest,
                            duration: line.sourceDuration
                        )
                        TypewriterText(
                            text: line.translation,
                            font: isLatest ? .title3.weight(.semibold) : .body.weight(.medium),
                            color: .primary,
                            animated: isLatest,
                            duration: line.translationDuration
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(16)
        .cardSurface()
    }

    /// 字幕卡片右上角状态：聆听中为闪烁红点，暂停中为不闪的黄点。
    @ViewBuilder
    private var subtitleStatus: some View {
        switch interpreter.status {
        case .listening:
            statusIndicator(text: "聆听中", dotColor: .red, blinking: true)
        case .paused:
            statusIndicator(text: "暂停中", dotColor: .yellow, blinking: false)
        default:
            EmptyView()
        }
    }

    private func statusIndicator(text: String, dotColor: Color, blinking: Bool) -> some View {
        HStack(spacing: 5) {
            PhaseAnimator([false, true]) { phase in
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .opacity(blinking && phase ? 0.2 : 1)
            } animation: { _ in
                .easeInOut(duration: 0.55)
            }
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private var recentLines: [Interpreter.Line] {
        Array(interpreter.lines.suffix(8).reversed())
    }

    /// 字幕区空态提示：等待用户确认共享屏幕时，把引导放到实时字幕页里。
    private var emptySubtitleHint: String {
        interpreter.status == .preparing ? "请开始共享屏幕，等待声音" : "等待声音…"
    }

    // MARK: - 其他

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

    // MARK: - 状态文案

    private var statusHeadline: String {
        switch interpreter.status {
        case .idle:
            return "准备就绪"
        case .preparing:
            return "准备中"
        case .listening:
            return "同传进行中"
        case .paused:
            return "已暂停"
        case .failed:
            return "出现错误"
        }
    }

    /// 当前语言对描述，例如「英语 → 中文」「自动识别 → 中文」或「中文 → 英语」。
    private var sourceDescription: String {
        interpreter.languagePairTitle
    }

    /// 播报音色摘要：中文译文用神经女声，反向（外语译文）用系统外语语音。
    private var voiceSummary: String {
        if interpreter.direction.isReverse {
            return "系统\(interpreter.sourceLanguage.displayName)语音 · \(interpreter.speechRate.title)"
        }
        return "\(interpreter.voiceStyle.title) · \(interpreter.speechRate.title)"
    }

    private var statusDetail: String {
        switch interpreter.status {
        case .idle:
            return "\(sourceDescription) · 耳机里听原声，译文按句插入并压低原声"
        case .preparing:
            return sourceDescription
        case .listening:
            return "\(sourceDescription) · 可切到其他 App 或画中画看视频，灵动岛与锁屏会同步显示状态"
        case .paused:
            return "点继续恢复翻译，或结束本次同传"
        case .failed(let message):
            return message
        }
    }

    private var statusIcon: String {
        switch interpreter.status {
        case .idle, .listening:
            return "waveform"
        case .preparing:
            return "dot.radiowaves.left.and.right"
        case .paused:
            return "pause.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        }
    }

    private var statusGradient: [Color] {
        switch interpreter.status {
        case .idle:
            return [Palette.teal, Palette.indigo]
        case .preparing, .paused:
            return [.orange, .yellow]
        case .listening:
            return [.green, Palette.teal]
        case .failed:
            return [.red, .orange]
        }
    }
}

/// 同传诊断日志面板：按时间顺序展示开始、采集、切片、翻译、播报等事件，支持复制与清空。
struct InterpreterDiagnosticsSheet: View {
    @ObservedObject var diagnostics: DiagnosticsStore
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                if diagnostics.events.isEmpty {
                    Text("暂无日志，开始一次同传后这里会记录识别、翻译与播报各环节的时间点。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(diagnostics.events.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("同传诊断日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    Button("清空", role: .destructive) {
                        diagnostics.clearEvents()
                        copied = false
                    }
                    .disabled(diagnostics.events.isEmpty)
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = diagnostics.exportText
                        copied = true
                    }
                    .disabled(diagnostics.events.isEmpty)
                }
            }
        }
    }
}
