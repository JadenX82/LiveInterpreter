import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// 实时活动：灵动岛（紧凑 / 展开 / 最小） + 锁屏状态卡片。
/// 只展示「功能 + 状态 + 语言方向 + 计时」与暂停 / 继续 / 结束按钮，不显示字幕。
struct TranslationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TranslationActivityAttributes.self) { context in
            LockScreenView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        if context.attributes.feature == .simultaneous && !context.state.isPaused {
                            LiveWaveform(levels: context.state.waveLevels)
                        } else {
                            Image(systemName: context.attributes.feature.symbolName)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(liveAccentColor(isPaused: context.state.isPaused))
                        }
                        Text(context.attributes.feature.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(liveAccentColor(isPaused: context.state.isPaused))
                            .frame(width: 7, height: 7)
                        Text(liveStatusText(feature: context.attributes.feature, isPaused: context.state.isPaused))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }

                DynamicIslandExpandedRegion(.center) {
                    HStack(spacing: 8) {
                        Text(context.state.languagePair)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 4)
                        ElapsedText(state: context.state)
                    }
                    .padding(.top, 2)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    ControlButtons(
                        feature: context.attributes.feature,
                        isPaused: context.state.isPaused
                    )
                    .padding(.top, 2)
                }
            } compactLeading: {
                if context.attributes.feature == .simultaneous && !context.state.isPaused {
                    LiveWaveform(levels: context.state.waveLevels)
                } else {
                    Image(systemName: liveCompactSymbol(name: context.attributes.feature.symbolName, isPaused: context.state.isPaused))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(liveAccentColor(isPaused: context.state.isPaused))
                }
            } compactTrailing: {
                Text(liveStatusText(feature: context.attributes.feature, isPaused: context.state.isPaused))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            } minimal: {
                if context.attributes.feature == .simultaneous && !context.state.isPaused {
                    LiveWaveform(levels: context.state.waveLevels)
                } else {
                    Image(systemName: liveCompactSymbol(name: context.attributes.feature.symbolName, isPaused: context.state.isPaused))
                        .foregroundStyle(liveAccentColor(isPaused: context.state.isPaused))
                }
            }
        }
    }
}

// MARK: - 灵动岛动态声波

/// 四根声波柱：高度由播报声音包络电平（0~1）决定，App 在播报期间按真实电平刷新实时活动，
/// 柱高随声音起伏；没有声音时收成低点，停止波动。
private struct LiveWaveform: View {
    let levels: [Float]

    var body: some View {
        HStack(alignment: .center, spacing: 1.5) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .fill(Color(red: 0.30, green: 0.90, blue: 0.78))
                    .frame(width: 2, height: barHeight(for: index))
            }
        }
        .frame(width: 15, height: 14)
        .animation(.easeOut(duration: 0.12), value: levels)
    }

    private func barHeight(for index: Int) -> CGFloat {
        let level = index < levels.count ? CGFloat(min(1, max(0, levels[index]))) : 0
        return 3 + level * 11
    }
}

// MARK: - 锁屏卡片

private struct LockScreenView: View {
    let context: ActivityViewContext<TranslationActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.08, green: 0.78, blue: 0.72),
                                    Color(red: 0.29, green: 0.31, blue: 0.96)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: context.attributes.feature.symbolName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text("即听同传 · \(context.attributes.feature.title)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(context.state.languagePair)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(liveAccentColor(isPaused: context.state.isPaused))
                            .frame(width: 7, height: 7)
                        Text(liveStatusText(feature: context.attributes.feature, isPaused: context.state.isPaused))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    ElapsedText(state: context.state)
                }
            }

            ControlButtons(
                feature: context.attributes.feature,
                isPaused: context.state.isPaused
            )
        }
        .padding(14)
        .activityBackgroundTint(Color.black.opacity(0.78))
        .activitySystemActionForegroundColor(.white)
    }
}

// MARK: - 公共部件

private struct ElapsedText: View {
    let state: TranslationActivityAttributes.ContentState

    var body: some View {
        Text(
            timerInterval: state.startedAt...Date(),
            pauseTime: state.isPaused ? state.updatedAt : nil,
            countsDown: false
        )
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.white.opacity(0.68))
    }
}

private struct ControlButtons: View {
    let feature: TranslationFeature
    let isPaused: Bool

    var body: some View {
        HStack(spacing: 10) {
            // 仅同声传译支持暂停 / 继续；对话与沉浸式只提供结束。
            if feature == .simultaneous {
                if isPaused {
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
            }
            Button(intent: StopTranslationIntent()) {
                Label("结束", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
        .tint(.white)
    }
}

// MARK: - 状态辅助

private func liveStatusText(feature: TranslationFeature, isPaused: Bool) -> String {
    isPaused ? "已暂停" : feature.runningStatus
}

private func liveCompactSymbol(name: String, isPaused: Bool) -> String {
    isPaused ? "pause.fill" : name
}

private func liveAccentColor(isPaused: Bool) -> Color {
    isPaused ? .orange : Color(red: 0.30, green: 0.90, blue: 0.78)
}
