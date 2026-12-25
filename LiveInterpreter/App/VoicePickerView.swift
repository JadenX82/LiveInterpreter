import AVFoundation
import SwiftUI

/// 音色选择页：4 个预设可试听，底部列出本机可用的中文语音与下载更高质量语音的提示。
struct VoicePickerView: View {
    @Binding var selected: SpeechVoiceStyle
    var previewEnabled: Bool = true

    @Environment(\.dismiss) private var dismiss
    @StateObject private var preview = VoicePreviewPlayer()
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var didLoadVoices = false

    private let sample = "这是耳译AI的试听示例，原声会被压低，译文按句播放。"

    /// 每个预设对应的实际发音人；读取的是缓存映射，不在列表循环里反复枚举系统语音。
    private var currentVoiceID: String? {
        VoiceCatalog.voice(for: selected)?.identifier
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(SpeechVoiceStyle.allCases) { style in
                        row(for: style)
                    }
                } header: {
                    Text("播报音色")
                } footer: {
                    Text(previewEnabled
                         ? "音色基于系统中文语音合成，并叠加不同的音高与语速；点右侧按钮可立即试听。"
                         : "同传进行中可切换音色；试听需等本次同传结束或暂停后再进行。")
                }

                Section("本机可用的中文语音") {
                    if !didLoadVoices {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在读取本机语音…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else if voices.isEmpty {
                        Text("未找到中文语音，请先在系统设置中安装中文语音。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(voices, id: \.identifier) { voice in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(voice.name)
                                        .font(.subheadline)
                                    Text("\(voice.language) · \(VoiceCatalog.qualityLabel(voice))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if voice.identifier == currentVoiceID {
                                    Text("当前")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Palette.teal)
                                }
                            }
                        }
                    }
                }

                Section("获得更好听的音色") {
                    Text("打开「设置 → 辅助功能 → 朗读内容 → 声音 → 中文」，下载“增强”或“高级”语音。耳译AI会自动优先选用音质更高的中文语音；刚下载的新语音重新打开耳译AI后生效。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("音色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        preview.stop()
                        dismiss()
                    }
                }
            }
            .task {
                guard !didLoadVoices else { return }
                voices = VoiceCatalog.chineseVoices()
                didLoadVoices = true
            }
            .onDisappear {
                preview.stop()
            }
        }
    }

    private func row(for style: SpeechVoiceStyle) -> some View {
        HStack(spacing: 12) {
            Button {
                selected = style
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: style.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Palette.teal)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(style.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(style.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 6)

                    if selected == style {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Palette.teal)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                if preview.speakingStyle == style {
                    preview.stop()
                } else {
                    preview.play(sample: sample, style: style)
                }
            } label: {
                Image(systemName: preview.speakingStyle == style ? "stop.fill" : "play.fill")
                    .font(.caption.weight(.semibold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .tint(Palette.teal)
            .disabled(!previewEnabled)
            .opacity(previewEnabled ? 1 : 0.35)
            .accessibilityLabel(preview.speakingStyle == style ? "停止试听" : "试听\(style.title)")
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    VoicePickerView(selected: .constant(.standardFemale))
}
