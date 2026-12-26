import Foundation
import SwiftUI

/// 诊断面板：最近 20 句的延迟数据 + 丢句统计 + CSV 导出。
struct DiagnosticsView: View {
    @ObservedObject var diagnostics: DiagnosticsStore

    var body: some View {
        List {
            Section("最近 20 句（定稿 → 出声）") {
                if diagnostics.traces.isEmpty {
                    Text("还没有记录，开始翻译后自动采集。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(diagnostics.traces) { trace in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(trace.translation)
                            .font(.subheadline)
                        Text(trace.source)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack(spacing: 10) {
                            metric("译文", trace.toTranslationMs)
                            metric("出声", trace.toSpeechMs)
                            metric("播报", trace.speechDurationMs)
                            if trace.isDropped {
                                Text("已丢弃")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("统计与导出") {
                Text("丢弃句数：\(diagnostics.droppedCount)")
                    .font(.subheadline)
                Text("上下文命中 \(diagnostics.contextHits) 次 · 回退 \(diagnostics.contextFallbacks) 次")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ShareLink("导出 CSV", item: diagnostics.exportCSV())
            }
        }
        .navigationTitle("延迟诊断")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func metric(_ title: String, _ ms: Double?) -> some View {
        let value = ms.map { String(format: "%.0f", $0) } ?? "—"
        return Text("\(title) \(value) ms")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}
