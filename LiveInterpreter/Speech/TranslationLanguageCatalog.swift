import Foundation
import Translation

/// Apple Translation 粤语语言标识的解析。
///
/// iOS 27 起系统翻译提供独立的粤语模型（Apple 显示为「中文（粤语，繁体）」），
/// 但 `Locale.Language` 的具体标识可能随系统版本变化（`yue-Hant-HK`、`yue-Hant`、`yue` 等）。
/// 按 WWDC24 的建议，以 `LanguageAvailability.supportedLanguages` 返回的语言对象为准：
/// 列表里有粤语就使用系统给出的语言对象创建会话与查询状态；
/// 列表里没有粤语时回退到繁体中文（香港）`zh-Hant-HK`，保持可用。
@MainActor
enum TranslationLanguageCatalog {
    private static var didRefresh = false
    private static var resolvedCantonese: Locale.Language?

    /// 查询一次系统支持的翻译语言并解析粤语模型（结果缓存）。
    static func refresh() async {
        guard !didRefresh else { return }
        didRefresh = true
        let supported = await LanguageAvailability().supportedLanguages
        resolvedCantonese = pickCantonese(in: supported)
    }

    /// 解析后的粤语翻译语言：系统支持独立粤语模型时为其语言对象，否则回退 `zh-Hant-HK`。
    static var cantonese: Locale.Language {
        if let resolvedCantonese { return resolvedCantonese }
        return Locale.Language(identifier: SourceLanguage.cantoneseFallbackTranslationIdentifier)
    }

    private static func pickCantonese(in languages: [Locale.Language]) -> Locale.Language? {
        let candidates = languages.filter {
            ($0.languageCode?.identifier ?? "").lowercased() == "yue"
        }
        guard !candidates.isEmpty else { return nil }
        // 优先繁体 + 香港（「中文（粤语，繁体）」），其次任意粤语变体。
        return candidates.first {
            ($0.script?.identifier ?? "").lowercased() == "hant"
                && ($0.region?.identifier ?? "").uppercased() == "HK"
        } ?? candidates.first {
            ($0.script?.identifier ?? "").lowercased() == "hant"
        } ?? candidates.first
    }
}

extension SourceLanguage {
    /// 解析后的本语言 Translation 语言对象（粤语使用系统粤语模型）。
    @MainActor
    var resolvedTranslationLanguage: Locale.Language {
        self == .cantonese ? TranslationLanguageCatalog.cantonese : translationLanguage
    }

    /// 解析后的 Translation 源语言（粤语使用系统粤语模型）。
    @MainActor
    func resolvedTranslationSourceLanguage(direction: TranslationDirection) -> Locale.Language {
        switch direction {
        case .foreignToChinese:
            return resolvedTranslationLanguage
        case .chineseToForeign:
            return TranslationDirection.chineseTranslationLanguage
        }
    }

    /// 解析后的 Translation 目标语言（粤语使用系统粤语模型）。
    @MainActor
    func resolvedTranslationTargetLanguage(direction: TranslationDirection) -> Locale.Language {
        switch direction {
        case .foreignToChinese:
            return TranslationDirection.chineseTranslationLanguage
        case .chineseToForeign:
            return resolvedTranslationLanguage
        }
    }
}
