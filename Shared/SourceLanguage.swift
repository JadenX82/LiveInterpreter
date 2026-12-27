import Foundation

/// 翻译方向：
/// - 正向 `foreignToChinese`：所选外语 → 中文
/// - 反向 `chineseToForeign`：中文 → 所选外语
/// 同传同译、沉浸式翻译共用该方向；对话翻译始终自动双向互译，不受此开关影响。
enum TranslationDirection: String, CaseIterable, Identifiable, Sendable {
    case foreignToChinese = "foreignToChinese"
    case chineseToForeign = "chineseToForeign"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .foreignToChinese: return "外语 → 中文"
        case .chineseToForeign: return "中文 → 外语"
        }
    }

    var isReverse: Bool { self == .chineseToForeign }

    /// 中文（简体）的 Translation framework 标识。
    static let chineseTranslationIdentifier = "zh-Hans"
    /// 中文（普通话）的 Speech 区域标识。
    static let chineseSpeechLocaleIdentifier = "zh-CN"
    static let chineseDisplayName = "中文"
    static let chineseNativeName = "普通话"

    static let chineseTranslationLanguage = Locale.Language(identifier: chineseTranslationIdentifier)
}

/// 支持的外语（正向为源语言，反向为译文语言）。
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

    /// 正向（外语 → 中文）的语言对标题；反向请用 `pairTitle(direction:)`。
    var pairTitle: String { "\(displayName) → 中文" }

    // MARK: - 按方向解析语言对

    /// 语言对标题，例如「英语 → 中文」/「中文 → 英语」。
    func pairTitle(direction: TranslationDirection) -> String {
        switch direction {
        case .foreignToChinese:
            return "\(displayName) → \(TranslationDirection.chineseDisplayName)"
        case .chineseToForeign:
            return "\(TranslationDirection.chineseDisplayName) → \(displayName)"
        }
    }

    /// 实际"说话"的语言（语音识别使用的语言）。
    func sourceDisplayName(direction: TranslationDirection) -> String {
        switch direction {
        case .foreignToChinese: return displayName
        case .chineseToForeign: return TranslationDirection.chineseDisplayName
        }
    }

    func sourceNativeName(direction: TranslationDirection) -> String {
        switch direction {
        case .foreignToChinese: return nativeName
        case .chineseToForeign: return TranslationDirection.chineseNativeName
        }
    }

    func sourceSpeechLocaleIdentifier(direction: TranslationDirection) -> String {
        switch direction {
        case .foreignToChinese: return speechLocaleIdentifier
        case .chineseToForeign: return TranslationDirection.chineseSpeechLocaleIdentifier
        }
    }

    /// 译文语言（播报 / 浮窗译文使用的语言）。
    func targetDisplayName(direction: TranslationDirection) -> String {
        switch direction {
        case .foreignToChinese: return TranslationDirection.chineseDisplayName
        case .chineseToForeign: return displayName
        }
    }

    func targetNativeName(direction: TranslationDirection) -> String {
        switch direction {
        case .foreignToChinese: return TranslationDirection.chineseNativeName
        case .chineseToForeign: return nativeName
        }
    }

    /// Translation framework 的源语言。
    func translationSourceLanguage(direction: TranslationDirection) -> Locale.Language {
        switch direction {
        case .foreignToChinese: return translationLanguage
        case .chineseToForeign: return TranslationDirection.chineseTranslationLanguage
        }
    }

    /// Translation framework 的目标语言。
    func translationTargetLanguage(direction: TranslationDirection) -> Locale.Language {
        switch direction {
        case .foreignToChinese: return TranslationDirection.chineseTranslationLanguage
        case .chineseToForeign: return translationLanguage
        }
    }
}

/// 方向栏下拉菜单里可选的语言（中文 + 各外语）。
/// 同传同译、沉浸式翻译与对话翻译的方向选择统一使用这套选项，
/// 保证三个功能的下拉菜单内容一致、可自由选择「中 → 外」或「外 → 中」。
enum LanguageChoice: String, CaseIterable, Identifiable, Hashable, Sendable {
    case chinese = "zh"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chinese: return TranslationDirection.chineseDisplayName
        case .english: return SourceLanguage.english.displayName
        case .japanese: return SourceLanguage.japanese.displayName
        case .korean: return SourceLanguage.korean.displayName
        }
    }

    var nativeName: String {
        switch self {
        case .chinese: return TranslationDirection.chineseNativeName
        case .english: return SourceLanguage.english.nativeName
        case .japanese: return SourceLanguage.japanese.nativeName
        case .korean: return SourceLanguage.korean.nativeName
        }
    }

    /// 对应的外语；中文返回 nil。
    var sourceLanguage: SourceLanguage? {
        switch self {
        case .chinese: return nil
        case .english: return .english
        case .japanese: return .japanese
        case .korean: return .korean
        }
    }

    /// 由外语生成对应菜单项。
    init(sourceLanguage: SourceLanguage) {
        switch sourceLanguage {
        case .english: self = .english
        case .japanese: self = .japanese
        case .korean: self = .korean
        }
    }
}
