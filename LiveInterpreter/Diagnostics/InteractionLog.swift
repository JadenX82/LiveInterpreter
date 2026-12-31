import Combine
import Foundation
import SwiftUI
import UIKit

/// 首页卡片交互诊断日志：记录点按、长按、拖动换位等事件，落盘到 UserDefaults，
/// 供首页底部的「卡片交互诊断日志」入口查看、复制，排查卡片点按无反应等问题。
final class InteractionLog: ObservableObject {
    static let shared = InteractionLog()

    @Published private(set) var lines: [String] = []

    private let storageKey = "diag.cardInteraction"
    private let maxLines = 300
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: storageKey) {
            lines = saved
        }
    }

    func log(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)"
        lines.append(line)
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
        UserDefaults.standard.set(lines, forKey: storageKey)
        NSLog("[CardInteraction] %@", message)
    }

    func clear() {
        lines.removeAll()
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    var exportText: String {
        lines.joined(separator: "\n")
    }
}

/// 卡片交互诊断面板：查看、复制、清空日志。
struct InteractionLogSheet: View {
    @ObservedObject private var store = InteractionLog.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if store.lines.isEmpty {
                    Text("暂无日志：回到首页点按或长按拖动卡片后再来查看。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("卡片交互诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    if !store.lines.isEmpty {
                        Button("清空", role: .destructive) {
                            store.clear()
                        }
                        Button("复制") {
                            UIPasteboard.general.string = store.exportText
                        }
                    }
                }
            }
        }
    }
}
