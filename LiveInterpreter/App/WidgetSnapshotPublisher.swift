import Foundation
import UIKit
import WidgetKit

/// 主 App 侧的小组件快照发布器：写快照 + 节流刷新时间线。
/// 每句译文都写一次，但刷新时间线最多约 0.6 秒一次，在跟上译文速度的同时避免被 WidgetKit 限流。
@MainActor
final class WidgetSnapshotPublisher {
    private var snapshot: SubtitleSnapshot
    private var lastReloadAt = Date.distantPast
    private var trailingTask: Task<Void, Never>?
    private let minimumReloadInterval: TimeInterval = 0.6
    /// 本机回环桥：小组件从 127.0.0.1 读取最新快照，不依赖 App Group。
    private let bridge = WidgetSnapshotServer()
    private var activeObserver: NSObjectProtocol?

    init() {
        snapshot = SubtitleSnapshotStore.load()
        bridge.start()
        bridge.update(snapshot)

        // 视频切画中画后回到前台 / 从后台返回时，确保回环桥仍在并把最新快照同步给小组件。
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appDidBecomeActive()
            }
        }
    }

    deinit {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    private func appDidBecomeActive() {
        bridge.start()
        persist()
        reloadNow()
    }

    /// 新一次同传开始：清空上一次的字幕。
    func start(language: String) {
        snapshot.phase = .running
        snapshot.sourceLanguage = language
        snapshot.lines = []
        snapshot.updatedAt = Date()
        persist()
        reloadNow()
    }

    /// 新译文生成：插到最前面，只保留最近 4 句。
    func append(source: String, translation: String) {
        let line = SubtitleLine(source: source, translation: translation)
        snapshot.lines.insert(line, at: 0)
        if snapshot.lines.count > SubtitleSnapshot.maxLines {
            snapshot.lines.removeLast(snapshot.lines.count - SubtitleSnapshot.maxLines)
        }
        snapshot.phase = .running
        snapshot.updatedAt = Date()
        persist()
        reloadThrottled()
    }

    func setPhase(_ phase: SubtitleSnapshot.Phase) {
        snapshot.phase = phase
        // 结束 / 未开始时清空字幕，避免同传结束后小组件还残留上一次的译文。
        if phase == .finished || phase == .idle {
            snapshot.lines = []
        }
        snapshot.updatedAt = Date()
        persist()
        reloadNow()
    }

    /// 心跳：只刷新时间戳，防止长时间没有新句子时被误判为“已结束”；不需要触发时间线刷新。
    func touch() {
        snapshot.updatedAt = Date()
        persist()
    }

    private func persist() {
        SubtitleSnapshotStore.save(snapshot)
        bridge.update(snapshot)
    }

    private func reloadNow() {
        trailingTask?.cancel()
        trailingTask = nil
        lastReloadAt = Date()
        WidgetCenter.shared.reloadTimelines(ofKind: SubtitleWidgetKind.name)
    }

    private func reloadThrottled() {
        let elapsed = Date().timeIntervalSince(lastReloadAt)
        guard elapsed >= minimumReloadInterval else {
            guard trailingTask == nil else { return }
            let delay = minimumReloadInterval - elapsed
            trailingTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.trailingTask = nil
                self?.lastReloadAt = Date()
                WidgetCenter.shared.reloadTimelines(ofKind: SubtitleWidgetKind.name)
            }
            return
        }
        reloadNow()
    }
}
