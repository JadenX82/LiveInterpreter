import Foundation

/// 支持的源语言（译文固定为简体中文）。
enum SourceLanguage: String, CaseIterable, Identifiable, Sendable {
    case english = "en"
    case japanese = "ja"
    case korean = "ko"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "英语"
        case .japanese: return "日语"
        case .korean: return "韩语"
        }
    }

    /// 该语言自己的写法，用于语言列表的副标题。
    var nativeName: String {
        switch self {
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        }
    }

    /// SpeechTranscriber 使用的区域标识。
    var speechLocaleIdentifier: String {
        switch self {
        case .english: return "en-US"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        }
    }

    /// Translation framework 使用的语言标识。
    var translationIdentifier: String { rawValue }

    var translationLanguage: Locale.Language {
        Locale.Language(identifier: translationIdentifier)
    }

    var pairTitle: String { "\(displayName) → 中文" }
}
