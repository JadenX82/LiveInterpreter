import Combine
import Foundation

/// 记录每句译文的延迟时间点（只在内存保留最近 20 句），供诊断面板查看与导出。
@MainActor
final class DiagnosticsStore: ObservableObject {
    struct Trace: Identifiable {
        let id: UUID
        let source: String
        let translation: String
        let finalizedAt: Date
        var translatedAt: Date?
        var spokenAt: Date?
        var finishedAt: Date?
        var isDropped = false

        /// 定稿 → 译文返回（包含翻译队列等待 + 翻译本身）。
        var toTranslationMs: Double? {
            translatedAt.map { $0.timeIntervalSince(finalizedAt) * 1000 }
        }

        /// 定稿 → 开始出声（可测的端到端延迟，不含 ASR 自身的处理时间）。
        var toSpeechMs: Double? {
            spokenAt.map { $0.timeIntervalSince(finalizedAt) * 1000 }
        }

        /// 播报时长。
        var speechDurationMs: Double? {
            guard let spokenAt, let finishedAt else { return nil }
            return finishedAt.timeIntervalSince(spokenAt) * 1000
        }
    }

    @Published private(set) var traces: [Trace] = []
    @Published private(set) var droppedCount = 0

    /// 同传事件日志（内存保留最近 300 条）：按时间顺序记录开始、采集、切片、翻译、起播、暂停、结束等
    /// 关键节点，供同声传译页的「同传诊断日志」查看、复制与清空。
    @Published private(set) var events: [String] = []
    private static let maxEventCount = 300
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    func log(_ message: String, at date: Date = Date()) {
        events.append("\(Self.timestampFormatter.string(from: date)) \(message)")
        if events.count > Self.maxEventCount {
            events.removeFirst(events.count - Self.maxEventCount)
        }
    }

    func clearEvents() {
        events.removeAll()
    }

    var exportText: String {
        events.joined(separator: "\n")
    }

    @discardableResult
    func record(source: String, translation: String, finalizedAt: Date, translatedAt: Date) -> UUID {
        let trace = Trace(
            id: UUID(),
            source: source,
            translation: translation,
            finalizedAt: finalizedAt,
            translatedAt: translatedAt
        )
        traces.insert(trace, at: 0)
        if traces.count > 20 {
            traces.removeLast(traces.count - 20)
        }
        return trace.id
    }

    func markSpoken(_ id: UUID?, at date: Date = Date()) {
        guard let id, let index = traces.firstIndex(where: { $0.id == id }) else { return }
        var trace = traces[index]
        trace.spokenAt = date
        traces[index] = trace
    }

    func markFinished(_ id: UUID?, at date: Date = Date()) {
        guard let id, let index = traces.firstIndex(where: { $0.id == id }) else { return }
        var trace = traces[index]
        trace.finishedAt = date
        traces[index] = trace
    }

    func markDropped(_ id: UUID?) {
        guard let id, let index = traces.firstIndex(where: { $0.id == id }) else { return }
        var trace = traces[index]
        guard !trace.isDropped else { return }
        trace.isDropped = true
        traces[index] = trace
        droppedCount += 1
    }

    /// 尚未生成 Trace 就被丢弃（例如翻译期间用户暂停）时累计一次。
    func noteDrop() {
        droppedCount += 1
    }

    func exportCSV() -> String {
        var rows = ["序号,原文,译文,定稿到译文返回(ms),定稿到开始播报(ms),播报时长(ms),是否丢弃"]
        for (index, trace) in traces.enumerated() {
            let fields: [String] = [
                "\(index + 1)",
                trace.source,
                trace.translation,
                Self.format(trace.toTranslationMs),
                Self.format(trace.toSpeechMs),
                Self.format(trace.speechDurationMs),
                trace.isDropped ? "是" : "否"
            ]
            rows.append(fields.map(Self.escape).joined(separator: ","))
        }
        return rows.joined(separator: "\n")
    }

    private static func format(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: "%.0f", value)
    }

    private static func escape(_ field: String) -> String {
        let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
