import Foundation
import Translation

extension SourceLanguage {
    /// 本语言 Translation 语言对象。
    var resolvedTranslationLanguage: Locale.Language {
        translationLanguage
    }

    /// Translation 源语言。
    func resolvedTranslationSourceLanguage(direction: TranslationDirection) -> Locale.Language {
        switch direction {
        case .foreignToChinese:
            return resolvedTranslationLanguage
        case .chineseToForeign:
            return TranslationDirection.chineseTranslationLanguage
        }
    }

    /// Translation 目标语言。
    func resolvedTranslationTargetLanguage(direction: TranslationDirection) -> Locale.Language {
        switch direction {
        case .foreignToChinese:
            return TranslationDirection.chineseTranslationLanguage
        case .chineseToForeign:
            return resolvedTranslationLanguage
        }
    }
}
