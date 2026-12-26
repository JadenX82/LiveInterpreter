import Foundation
import SwiftUI
import WidgetKit

/// 桌面小组件：实时展示最新原文与译文，背景随系统浅色 / 深色模式切换。
struct SubtitleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SubtitleWidgetKind.name, provider: SubtitleProvider()) { entry in
            SubtitleWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("实时翻译字幕")
        .description("在桌面查看最新的原文与译文；浅色、深色模式自动适配。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - 时间线

struct SubtitleEntry: TimelineEntry {
    let date: Date
    let snapshot: SubtitleSnapshot
}

struct SubtitleProvider: TimelineProvider {
    func placeholder(in context: Context) -> SubtitleEntry {
        SubtitleEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (SubtitleEntry) -> Void) {
        if context.isPreview {
            completion(SubtitleEntry(date: Date(), snapshot: .preview))
            return
        }
        Task {
            let snapshot = await Self.currentSnapshot()
            completion(SubtitleEntry(date: Date(), snapshot: snapshot))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SubtitleEntry>) -> Void) {
        Task {
            let snapshot = await Self.currentSnapshot()
            let entry = SubtitleEntry(date: Date(), snapshot: snapshot)
            let policy: TimelineReloadPolicy
            switch snapshot.phase {
            case .running, .paused:
                // 同传进行中：小组件每 0.5 秒自轮询一次回环桥。主 App 在后台时，
                // WidgetCenter 的时间线刷新可能被系统限流或延迟，这里靠小组件自己拉取兜底，
                // 让字幕跟手滚动；App 失联超过 180 秒后（见 normalize）自动回到「已结束」。
                policy = .after(Date().addingTimeInterval(0.5))
            case .finished, .idle:
                policy = .never
            }
            completion(Timeline(entries: [entry], policy: policy))
        }
    }

    /// 小组件展示用的快照，优先级：
    /// 1. 主 App 的本机回环桥（实时状态 + 最近 4 句，不依赖 App Group）；
    /// 2. App Group 共享快照（付费账号签名时可用）；
    /// 3. 小组件自己沙箱内缓存的最近一次快照（主 App 不可达时延续显示）。
    static func currentSnapshot() async -> SubtitleSnapshot {
        if let live = await fetchBridgeSnapshot() {
            SubtitleSnapshotStore.saveLocalCache(live)
            return normalize(live)
        }
        let shared = SubtitleSnapshotStore.load()
        if shared.updatedAt > .distantPast {
            return normalize(shared)
        }
        if let cached = SubtitleSnapshotStore.loadLocalCache() {
            return normalize(cached)
        }
        return .empty
    }

    /// 超过 3 分钟没有心跳（主 App 被杀 / 崩溃 / 被挂起）时，把进行中或暂停中的会话按已结束展示。
    /// 转成「已结束」时必须同时清空字幕，否则会出现「已结束却残留旧字幕」的错位。
    private static func normalize(_ snapshot: SubtitleSnapshot) -> SubtitleSnapshot {
        var result = snapshot
        if result.phase == .running || result.phase == .paused {
            if Date().timeIntervalSince(result.updatedAt) > 180 {
                result.phase = .finished
                result.lines = []
            }
        }
        return result
    }

    /// 从主 App 的本机回环桥读取最新快照；首次超时（约 0.15 秒）会自动重试一次，
    /// 避免主 App 刚被系统唤醒、监听还没来得及 accept 时读到旧缓存。回环地址响应极快，
    /// 缩短超时能降低单次轮询的等待，让字幕滚动更跟手。
    private static func fetchBridgeSnapshot() async -> SubtitleSnapshot? {
        if let snapshot = await fetchBridgeOnce(timeout: 0.15) {
            return snapshot
        }
        try? await Task.sleep(for: .milliseconds(40))
        return await fetchBridgeOnce(timeout: 0.25)
    }

    private static func fetchBridgeOnce(timeout: TimeInterval) async -> SubtitleSnapshot? {
        var request = URLRequest(url: SubtitleBridge.url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 0.3
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(SubtitleSnapshot.self, from: data)
        } catch {
            return nil
        }
    }
}

extension SubtitleSnapshot {
    static let preview = SubtitleSnapshot(
        phase: .running,
        sourceLanguage: "英语",
        lines: [
            SubtitleLine(
                source: "The new update makes listening to foreign videos much easier.",
                translation: "这次更新让看外语视频、听播客轻松多了。"
            ),
            SubtitleLine(
                source: "The translation appears right on your Home Screen.",
                translation: "译文会直接显示在你的主屏幕上。"
            )
        ],
        updatedAt: Date()
    )
}

// MARK: - 配色

private extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

private struct WidgetColors {
    let primary: Color
    let secondary: Color
    let tertiary: Color
    let accent: Color
    let hairline: Color
    let statusRunning: Color
    let statusPaused: Color
    let statusIdle: Color

    init(_ scheme: ColorScheme) {
        if scheme == .dark {
            primary = .white
            secondary = Color.white.opacity(0.68)
            tertiary = Color.white.opacity(0.44)
            accent = Color(hex: 0x5FE3D8)
            hairline = Color.white.opacity(0.14)
            statusRunning = Color(hex: 0x4ADE80)
            statusPaused = Color(hex: 0xFF6B6B)
            statusIdle = Color(hex: 0x94A3B8)
        } else {
            primary = Color(hex: 0x14283F)
            secondary = Color(hex: 0x56667C)
            tertiary = Color(hex: 0x7E8CA0)
            accent = Color(hex: 0x0E8B8C)
            hairline = Color(hex: 0x14283F, opacity: 0.09)
            statusRunning = Color(hex: 0x16A34A)
            statusPaused = Color(hex: 0xDC2626)
            statusIdle = Color(hex: 0x94A3B8)
        }
    }
}

private struct SubtitleWidgetBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                LinearGradient(
                    colors: [Color(hex: 0x0A0F20), Color(hex: 0x101A33), Color(hex: 0x1B1545)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(hex: 0x14D6C4, opacity: 0.30), Color.clear],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 220
                )
                RadialGradient(
                    colors: [Color(hex: 0x5B5BF5, opacity: 0.28), Color.clear],
                    center: .bottomTrailing,
                    startRadius: 0,
                    endRadius: 240
                )
            } else {
                LinearGradient(
                    colors: [Color(hex: 0xFFFFFF), Color(hex: 0xF1FBFA), Color(hex: 0xEDF0FF)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(hex: 0x14C8B8, opacity: 0.20), Color.clear],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 210
                )
                RadialGradient(
                    colors: [Color(hex: 0x4B50E6, opacity: 0.14), Color.clear],
                    center: .bottomTrailing,
                    startRadius: 0,
                    endRadius: 230
                )
            }
        }
    }
}

// MARK: - 入口视图

struct SubtitleWidgetEntryView: View {
    let entry: SubtitleEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) {
                SubtitleWidgetBackground()
            }
    }

    @ViewBuilder
    private var content: some View {
        let colors = WidgetColors(colorScheme)
        switch family {
        case .systemSmall:
            SmallLayout(entry: entry, colors: colors)
        case .systemMedium:
            MediumLayout(entry: entry, colors: colors)
        default:
            LargeLayout(entry: entry, colors: colors)
        }
    }
}

// MARK: - 公共部件

private struct WidgetHeader: View {
    let snapshot: SubtitleSnapshot
    let colors: WidgetColors

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x14C8B8), Color(hex: 0x4B50E6)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "waveform")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 20, height: 20)

            Text("耳译AI")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(colors.secondary)

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(statusColor)
            }
        }
    }

    private var statusText: String {
        switch snapshot.phase {
        case .running: return "同传中"
        case .paused: return "已暂停"
        case .finished: return "已结束"
        case .idle: return "未开始"
        }
    }

    /// 右上角状态圆点：未开始 / 已结束为灰色，同传中为绿色，已暂停为红色。
    private var statusColor: Color {
        switch snapshot.phase {
        case .running: return colors.statusRunning
        case .paused: return colors.statusPaused
        case .finished, .idle: return colors.statusIdle
        }
    }
}

private struct EmptyStateView: View {
    let snapshot: SubtitleSnapshot
    let colors: WidgetColors
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            Image(systemName: "waveform.badge.mic")
                .font(.system(size: compact ? 20 : 26, weight: .semibold))
                .foregroundStyle(colors.accent)
            Text(title)
                .font(.system(size: compact ? 12 : 14, weight: .semibold))
                .foregroundStyle(colors.primary)
            Text(message)
                .font(.system(size: compact ? 10 : 11))
                .foregroundStyle(colors.secondary)
                .lineLimit(compact ? 2 : 3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: String {
        switch snapshot.phase {
        case .idle: return "等待开始同传"
        case .finished: return "同传已结束"
        case .running, .paused: return "正在聆听…"
        }
    }

    private var message: String {
        switch snapshot.phase {
        case .idle: return "在耳译AI 里点「开始同传」，最新译文会出现在这里。"
        case .finished: return "字幕已清除，下次开始同传后会实时显示。"
        case .running, .paused: return "声音进来后，译文会按句刷新。"
        }
    }
}

// MARK: - 小尺寸

private struct SmallLayout: View {
    let entry: SubtitleEntry
    let colors: WidgetColors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader(snapshot: entry.snapshot, colors: colors)

            Spacer(minLength: 6)

            if let line = entry.snapshot.lines.first {
                Text(line.translation)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(colors.primary)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(line.source)
                    .font(.system(size: 11))
                    .foregroundStyle(colors.secondary)
                    .lineLimit(1)
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                EmptyStateView(snapshot: entry.snapshot, colors: colors, compact: true)
            }

            Spacer(minLength: 0)

            if !entry.snapshot.lines.isEmpty {
                Text("\(entry.snapshot.sourceLanguage) → 中文")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(colors.tertiary)
            }
        }
    }
}

// MARK: - 中尺寸

private struct MediumLayout: View {
    let entry: SubtitleEntry
    let colors: WidgetColors

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(snapshot: entry.snapshot, colors: colors)

            if entry.snapshot.lines.isEmpty {
                EmptyStateView(snapshot: entry.snapshot, colors: colors)
                    .frame(maxHeight: .infinity, alignment: .leading)
            } else {
                let lines = Array(entry.snapshot.lines.prefix(2))
                ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                    if index > 0 {
                        Rectangle()
                            .fill(colors.hairline)
                            .frame(height: 1)
                    }
                    LineRow(
                        line: line,
                        colors: colors,
                        emphasized: index == 0,
                        translationLimit: index == 0 ? 2 : 1
                    )
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - 大尺寸

private struct LargeLayout: View {
    let entry: SubtitleEntry
    let colors: WidgetColors

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WidgetHeader(snapshot: entry.snapshot, colors: colors)

            if entry.snapshot.lines.isEmpty {
                EmptyStateView(snapshot: entry.snapshot, colors: colors)
                    .frame(maxHeight: .infinity, alignment: .leading)
            } else {
                let lines = Array(entry.snapshot.lines.prefix(SubtitleSnapshot.maxLines))
                ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                    if index > 0 {
                        Rectangle()
                            .fill(colors.hairline)
                            .frame(height: 1)
                    }
                    LineRow(line: line, colors: colors, emphasized: index == 0, translationLimit: 2)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct LineRow: View {
    let line: SubtitleLine
    let colors: WidgetColors
    let emphasized: Bool
    let translationLimit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(line.translation)
                .font(.system(size: emphasized ? 15 : 13, weight: emphasized ? .semibold : .regular))
                .foregroundStyle(emphasized ? colors.primary : colors.secondary)
                .lineLimit(translationLimit)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
            Text(line.source)
                .font(.system(size: 10))
                .foregroundStyle(colors.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
