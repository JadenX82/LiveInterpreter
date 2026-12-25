import AVFoundation
import SwiftUI

/// 音色与语速设置页（布局参考系统设置风格的分组卡片）：
/// - 音色：标准女声（端侧离线神经网络语音，固定不可选）
/// - 播报语速：X0.8 / X1.0 / X1.2 / X1.25
/// - 英文播报口音：美式 / 英式（仅影响英文内容的播报）
/// 底部提供「试听当前音色」按钮，用当前音色与语速朗读示例句。
struct VoicePickerView: View {
    @Binding var speechRate: SpeechRatePreset
    @Binding var englishAccent: EnglishAccent
    var previewEnabled: Bool = true

    @Environment(\.dismiss) private var dismiss
    @StateObject private var preview = VoicePreviewPlayer()

    private let sample = "这是耳译AI的试听示例，原声会被压低，译文按句播放。"

    private var isPreviewing: Bool {
        preview.speakingStyle != nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        settingsCard
                        previewButton

                        Text(previewEnabled
                             ? "试听会使用标准女声与当前语速朗读示例句；同传进行中也可切换语速与口音，设置立即用于后续播报。"
                             : "同传进行中可切换语速与口音；试听需等本次同传结束或暂停后再进行。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10)

                        Text("播报音色为端侧离线神经网络女声「小雅」（sherpa-onnx），自然亲切；试听与播报都不联网、不上传文本。英文内容仍用系统英文女声按所选口音播报。")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("音色与语速")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        preview.stop()
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("返回")
                }
            }
            .onChange(of: speechRate) { _, _ in stopPreviewIfPlaying() }
            .onChange(of: englishAccent) { _, _ in stopPreviewIfPlaying() }
            .onDisappear {
                preview.stop()
            }
        }
    }

    // MARK: - 设置卡片

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 22) {
            settingSection(title: "音色", hint: "离线神经网络，不联网") {
                HStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(uiColor: .systemBlue))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("标准女声")
                            .font(.system(size: 16, weight: .semibold))
                        Text("小雅 · 自然亲切")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            }

            settingSection(title: "播报语速") {
                SegmentedOptionBar(
                    options: SpeechRatePreset.allCases,
                    selection: $speechRate,
                    label: \.title
                )
            }

            settingSection(title: "英文播报口音", hint: "仅影响英文内容") {
                SegmentedOptionBar(
                    options: EnglishAccent.allCases,
                    selection: $englishAccent,
                    label: \.title
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    private func settingSection<Content: View>(
        title: String,
        hint: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.system(size: 17))
                    .foregroundStyle(.primary)
                if let hint {
                    Text(hint)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            content()
        }
    }

    // MARK: - 试听

    private var previewButton: some View {
        Button {
            if isPreviewing {
                preview.stop()
            } else {
                preview.play(sample: sample, style: .standardFemale, rate: speechRate)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isPreviewing ? "stop.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text(isPreviewing ? "停止试听" : "试听当前音色")
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(Color(uiColor: .systemBlue))
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
        }
        .buttonStyle(.plain)
        .disabled(!previewEnabled)
        .opacity(previewEnabled ? 1 : 0.4)
        .accessibilityLabel(isPreviewing ? "停止试听" : "试听当前音色")
    }

    private func stopPreviewIfPlaying() {
        guard isPreviewing else { return }
        preview.stop()
    }
}

/// 分段选择条：浅灰胶囊轨道 + 白色选中滑块 + 蓝色选中文字。
private struct SegmentedOptionBar<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumbNamespace

    private let blue = Color(uiColor: .systemBlue)

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? blue : Color.primary.opacity(0.72))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(thumbFill)
                                    .shadow(
                                        color: Color.black.opacity(colorScheme == .dark ? 0 : 0.08),
                                        radius: 3,
                                        x: 0,
                                        y: 1
                                    )
                                    .matchedGeometryEffect(id: "thumb", in: thumbNamespace)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label(option))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(
            Capsule(style: .continuous)
                .fill(trackFill)
        )
        .animation(.snappy(duration: 0.22), value: selection)
    }

    private var trackFill: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 1, alpha: 0.08)
                : UIColor(red: 0.945, green: 0.945, blue: 0.96, alpha: 1)
        })
    }

    private var thumbFill: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 1, alpha: 0.18)
                : UIColor.white
        })
    }
}

#Preview {
    VoicePickerView(
        speechRate: .constant(.normal),
        englishAccent: .constant(.american)
    )
}
