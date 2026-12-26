import Foundation

/// 支持的语言。中文是反向翻译的固定一端，英 / 日 / 韩是可选的外语。
enum SourceLanguage: String, CaseIterable, Identifiable, Sendable {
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

    /// 该语言自己的写法，用于语言列表的副标题。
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

    /// Translation framework 使用的语言标识。
    var translationIdentifier: String { rawValue }

    var translationLanguage: Locale.Language {
        Locale.Language(identifier: translationIdentifier)
    }

    /// 同传模式下可选的「外语」列表：中文是翻译的固定一端，不参与语言选择。
    static var foreignLanguages: [SourceLanguage] {
        [.english, .japanese, .korean]
    }

    /// 语言对标题，例如「英语 → 中文」「中文 → 英语」。
    func pairTitle(to target: SourceLanguage) -> String {
        "\(displayName) → \(target.displayName)"
    }
}

/// 同传翻译方向。
enum TranslationDirection: String, CaseIterable, Identifiable, Sendable {
    /// 外语 → 简体中文（默认）。
    case toChinese
    /// 中文 → 外语（反向翻译）。
    case fromChinese

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toChinese: return "外译中"
        case .fromChinese: return "中译外"
        }
    }

    /// 该方向下译文播报使用的语言（决定播报音色）。
    var spokenLanguage: SpokenLanguage {
        switch self {
        case .toChinese: return .chinese
        case .fromChinese: return .foreign
        }
    }
}

/// 译文播报语言：决定 SpeechPlayer 选用哪套系统 / 神经网络音色。
enum SpokenLanguage: Equatable, Sendable {
    /// 中文译文（走端侧神经网络「小雅」，缺失时系统普通话）。
    case chinese
    /// 外语译文（英 / 日 / 韩，按具体语言选系统语音）。
    case foreign
}
