import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// 实时活动：灵动岛（紧凑 / 展开 / 最小）+ 锁屏卡片。
struct TranslationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TranslationActivityAttributes.self) { context in
            LockScreenView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(context.state.isPaused ? .orange : .green)
                            .frame(width: 8, height: 8)
                        Text("\(context.attributes.sourceDisplayName) → 中文")
                            .font(.caption2.weight(.semibold))
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.isPaused ? "已暂停" : "翻译中")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.source.isEmpty ? "正在聆听…" : context.state.source)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(context.state.translation.isEmpty ? "…" : context.state.translation)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 10) {
                        if context.state.isPaused {
                            Button(intent: ResumeTranslationIntent()) {
                                Label("继续", systemImage: "play.fill")
                                    .frame(maxWidth: .infinity)
                            }
                        } else {
                            Button(intent: PauseTranslationIntent()) {
                                Label("暂停", systemImage: "pause.fill")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        Button(intent: StopTranslationIntent()) {
                            Label("结束", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
            } compactLeading: {
                Image(systemName: context.state.isPaused ? "pause.fill" : "waveform")
                    .foregroundStyle(.white)
            } compactTrailing: {
                Text(compactText(context.state.translation))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            } minimal: {
                Image(systemName: context.state.isPaused ? "pause.fill" : "waveform")
            }
        }
    }

    /// 紧凑区只放得下几个字，取译文末尾 5 个字。
    private func compactText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "翻译中" }
        return "…" + String(trimmed.suffix(5))
    }
}

private struct LockScreenView: View {
    let context: ActivityViewContext<TranslationActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("实时翻译", systemImage: "waveform")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(context.state.isPaused ? "已暂停" : "进行中")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text(context.state.source.isEmpty ? "等待声音…" : context.state.source)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Text(context.state.translation.isEmpty ? "…" : context.state.translation)
                .font(.subheadline.weight(.semibold))
                .lineLimit(3)

            HStack(spacing: 8) {
                if context.state.isPaused {
                    Button(intent: ResumeTranslationIntent()) {
                        Label("继续", systemImage: "play.fill")
                    }
                } else {
                    Button(intent: PauseTranslationIntent()) {
                        Label("暂停", systemImage: "pause.fill")
                    }
                }
                Button(intent: StopTranslationIntent()) {
                    Label("结束", systemImage: "stop.fill")
                }
            }
            .buttonStyle(.bordered)
            .font(.caption2)
        }
        .padding(14)
        .activityBackgroundTint(Color.black.opacity(0.75))
        .activitySystemActionForegroundColor(.white)
    }
}
