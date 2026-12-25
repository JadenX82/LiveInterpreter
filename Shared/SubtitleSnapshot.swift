import Foundation

/// App 与桌面小组件共用的快照模型。
/// 主 App 在每句译文生成后写入最新字幕；桌面小组件只负责读取展示。

enum SubtitleWidgetKind {
    /// WidgetKit 用的 kind 标识，`WidgetCenter.reloadTimelines(ofKind:)` 与 `StaticConfiguration` 共用。
    static let name = "SubtitleWidget"
}

struct SubtitleLine: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var source: String
    var translation: String

    init(id: UUID = UUID(), source: String, translation: String) {
        self.id = id
        self.source = source
        self.translation = translation
    }
}

struct SubtitleSnapshot: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case idle
        case running
        case paused
        case finished
    }

    /// 桌面小组件最多展示的行数。
    static let maxLines = 4

    var phase: Phase
    /// 源语言显示名，例如「英语」。
    var sourceLanguage: String
    /// 最新一句在前。
    var lines: [SubtitleLine]
    var updatedAt: Date

    static let empty = SubtitleSnapshot(
        phase: .idle,
        sourceLanguage: "英语",
        lines: [],
        updatedAt: .distantPast
    )
}

/// 通过 App Group 在 App 与 Widget 扩展之间共享快照。
/// 说明：未签名的包在自签时需要保留 App Group 能力；若不可用，读写会退回到各自的标准存储（桌面组件显示引导态）。
enum SubtitleSnapshotStore {
    static let appGroupID = "group.com.example.liveinterpreter"
    private static let storageKey = "widget.subtitleSnapshot.v1"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static func load() -> SubtitleSnapshot {
        guard let data = defaults.data(forKey: storageKey),
              let snapshot = try? JSONDecoder().decode(SubtitleSnapshot.self, from: data)
        else { return .empty }
        return snapshot
    }

    static func save(_ snapshot: SubtitleSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: storageKey)
    }

    // MARK: - 小组件扩展自己的本地缓存（不依赖 App Group）

    private static let localCacheKey = "widget.localSnapshot.v1"

    /// 小组件成功读到最新快照后，顺手存进扩展自己沙箱的 UserDefaults；
    /// 主 App 不可达（回环桥超时 / App 被系统挂起）时用它延续显示，并按心跳时间判断是否已结束。
    static func loadLocalCache() -> SubtitleSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: localCacheKey),
              let snapshot = try? JSONDecoder().decode(SubtitleSnapshot.self, from: data)
        else { return nil }
        return snapshot
    }

    static func saveLocalCache(_ snapshot: SubtitleSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: localCacheKey)
    }
}
