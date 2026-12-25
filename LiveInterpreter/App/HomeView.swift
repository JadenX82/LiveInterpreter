import SwiftUI
import Translation
import UIKit

struct HomeView: View {
    @StateObject private var interpreter = Interpreter()
    @State private var prepareConfiguration: TranslationSession.Configuration?
    @State private var wantsPrepare = false
    @State private var prepareMessage: String?
    @State private var showVoicePicker = false

    var body: some View {
        NavigationStack {
            ZStack {
                background
                ScrollView {
                    VStack(spacing: 16) {
                        statusCard
                        if let message = interpreter.errorMessage {
                            errorBanner(message)
                        }
                        controlCard
                        languageCard
                        voiceCard
                        subtitleCard
                        hintFooter
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("耳译")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        DiagnosticsView(diagnostics: interpreter.diagnostics)
                    } label: {
                        Image(systemName: "waveform.path.ecg")
                    }
                    .accessibilityLabel("延迟诊断")
                }
            }
        }
        .sheet(isPresented: $showVoicePicker) {
            VoicePickerView(selected: $interpreter.voiceStyle)
        }
        .translationTask(prepareConfiguration) { session in
            guard wantsPrepare else { return }
            do {
                // 首次会弹出系统下载授权；已安装时立即返回。
                try await session.prepareTranslation()
                wantsPrepare = false
                prepareMessage = "语言包已就绪，可以开始翻译。"
            } catch {
                prepareMessage = "语言包准备失败：\(error.localizedDescription)"
            }
        }
        .onChange(of: interpreter.sourceLanguage) { _, _ in
            prepareMessage = nil
            prepareConfiguration = nil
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
            }
        }
        .padding(16)
        .cardSurface()
    }

    // MARK: - 语言卡片

    private var languageCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("翻译语言", systemImage: "globe")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("译文：简体中文")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("源语言", selection: $interpreter.sourceLanguage) {
                ForEach(SourceLanguage.allCases) { language in
                    Text(language.displayName).tag(language)
                }
            }
            .pickerStyle(.segmented)
            .disabled(interpreter.isBusy)

            Button {
                prepareMessage = nil
                wantsPrepare = true
                prepareConfiguration = TranslationSession.Configuration(
                    source: interpreter.sourceLanguage.translationLanguage,
                    target: TranslationPair.target,
                    preferredStrategy: .lowLatency
                )
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle")
                    Text("准备 \(interpreter.sourceLanguage.pairTitle) 语言包")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(
                    Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(interpreter.isBusy)

            if let prepareMessage {
                Text(prepareMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .cardSurface()
    }

    // MARK: - 音色卡片

    private var voiceCard: some View {
        Button {
            showVoicePicker = true
        } label: {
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
                    Text(interpreter.voiceStyle.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }

                Spacer()

                Text("更换")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Palette.teal)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .cardSurface()
        }
        .buttonStyle(.plain)
    }

    // MARK: - 字幕卡片

    private var subtitleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("实时字幕", systemImage: "text.bubble")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if interpreter.status == .listening {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Palette.teal)
                            .frame(width: 6, height: 6)
                        Text("聆听中")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if interpreter.liveSource.isEmpty && interpreter.lines.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("等待声音…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                if !interpreter.liveSource.isEmpty {
                    Text(interpreter.liveSource)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            Palette.teal.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }

                ForEach(recentLines) { line in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(line.source)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(line.translation)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(16)
        .cardSurface()
    }

    private var recentLines: [Interpreter.Line] {
        Array(interpreter.lines.suffix(8).reversed())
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

    private var hintFooter: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
            Text("在系统共享面板里选择“整个屏幕”，才能采集其他 App 的音频；受 DRM 保护的内容可能没有声音。")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    // MARK: - 状态文案

    private var statusHeadline: String {
        switch interpreter.status {
        case .idle:
            return "准备就绪"
        case .preparing:
            return "等待选择共享屏幕"
        case .listening:
            return "同传进行中"
        case .paused:
            return "已暂停"
        case .failed:
            return "出现错误"
        }
    }

    private var statusDetail: String {
        switch interpreter.status {
        case .idle:
            return "耳机里听原声，译文按句插入并压低原声"
        case .preparing:
            return "在系统面板里选“整个屏幕”，才会带上其他 App 的音频"
        case .listening:
            return "可切到其他 App，灵动岛会显示进度"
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

// MARK: - 卡片与按钮样式

private extension View {
    func cardSurface(cornerRadius: CGFloat = 24) -> some View {
        self
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.06), radius: 14, x: 0, y: 8)
    }
}

private struct PrimaryActionButtonStyle: ButtonStyle {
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

private struct SecondaryActionButtonStyle: ButtonStyle {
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

private struct DangerActionButtonStyle: ButtonStyle {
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

#Preview {
    HomeView()
}
