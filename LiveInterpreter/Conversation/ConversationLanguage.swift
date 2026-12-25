import Foundation

/// 对话模式可能出现的语言（自动检测范围）：中文（我方） + 英 / 日 / 韩（对方）。
/// 与同传的 `SourceLanguage`（只含外语）分开，这里额外包含「中文」这一侧。
enum ConversationLanguage: String, CaseIterable, Identifiable, Sendable {
    case chinese = "zh"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chinese: return "中文"
        case .english: return "英语"
        case .japanese: return "日语"
        case .korean: return "韩语"
        }
    }

    var nativeName: String {
        switch self {
        case .chinese: return "中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        }
    }

    /// SpeechTranscriber 使用的区域标识。
    var speechLocaleIdentifier: String {
        switch self {
        case .chinese: return "zh-CN"
        case .english: return "en-US"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        }
    }

    /// Translation framework 使用的语言标识（中文固定为简体）。
    var translationLanguage: Locale.Language {
        switch self {
        case .chinese: return Locale.Language(identifier: "zh-Hans")
        case .english: return Locale.Language(identifier: "en")
        case .japanese: return Locale.Language(identifier: "ja")
        case .korean: return Locale.Language(identifier: "ko")
        }
    }

    /// 是否为中文（我方）。
    var isChinese: Bool { self == .chinese }

    /// 对方外语候选（不含中文）。
    static let foreignCases: [ConversationLanguage] = [.english, .japanese, .korean]
}
