import SwiftUI
import Translation

struct HomeView: View {
    @StateObject private var interpreter = Interpreter()
    @State private var prepareConfiguration: TranslationSession.Configuration?
    @State private var wantsPrepare = false
    @State private var prepareMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 9, height: 9)
                        Text(statusText)
                            .font(.subheadline)
                    }
                    if let message = interpreter.errorMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        Task { await interpreter.start() }
                    } label: {
                        Label("开始翻译（先选要共享的屏幕）", systemImage: "waveform")
                    }
                    .disabled(interpreter.isBusy)

                    if interpreter.status == .listening {
                        Button("暂停") {
                            Task { await interpreter.pause() }
                        }
                    } else if interpreter.status == .paused {
                        Button("继续") {
                            Task { await interpreter.resume() }
                        }
                    }

                    if interpreter.status == .listening || interpreter.status == .paused {
                        Button(role: .destructive) {
                            Task { await interpreter.stop() }
                        } label: {
                            Text("结束")
                        }
                    }

                    Button("下载 / 准备英→中语言包") {
                        prepareMessage = nil
                        wantsPrepare = true
                        prepareConfiguration = TranslationSession.Configuration(
                            source: TranslationPair.source,
                            target: TranslationPair.target,
                            preferredStrategy: .lowLatency
                        )
                    }
                    if let prepareMessage {
                        Text(prepareMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("系统共享面板里选“整个屏幕”才会带上其他 App 的音频；受 DRM 保护的内容可能无声。")
                }

                Section("实时字幕") {
                    if interpreter.liveEnglish.isEmpty && interpreter.lines.isEmpty {
                        Text("等待声音…")
                            .foregroundStyle(.secondary)
                    }
                    if !interpreter.liveEnglish.isEmpty {
                        Text(interpreter.liveEnglish)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(interpreter.lines) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.english)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(line.chinese)
                                .font(.body)
                        }
                    }
                }

                Section("诊断") {
                    NavigationLink("延迟诊断") {
                        DiagnosticsView(diagnostics: interpreter.diagnostics)
                    }
                }
            }
            .navigationTitle("耳译")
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
    }

    private var statusText: String {
        switch interpreter.status {
        case .idle:
            return "未开始"
        case .preparing:
            return "准备中：在系统共享面板里选择“整个屏幕”"
        case .listening:
            return "翻译中（可切到其他 App）"
        case .paused:
            return "已暂停"
        case .failed(let message):
            return message
        }
    }

    private var statusColor: Color {
        switch interpreter.status {
        case .idle:
            return .gray
        case .preparing, .paused:
            return .orange
        case .listening:
            return .green
        case .failed:
            return .red
        }
    }
}

#Preview {
    HomeView()
}
