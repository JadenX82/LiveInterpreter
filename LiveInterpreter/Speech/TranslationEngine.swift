import Foundation
import Translation

@MainActor
enum TranslationPair {
    /// 正向译文固定为简体中文。
    static let target = TranslationDirection.chineseTranslationLanguage

    static func source(_ language: SourceLanguage) -> Locale.Language {
        language.resolvedTranslationLanguage
    }
}

enum TranslationEngineError: LocalizedError {
    case notInstalled(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let pair):
            return "\(pair) 语言包尚未安装，请先在「语言」页下载对应语言包。"
        case .unsupported(let pair):
            return "当前系统不支持\(pair)的翻译。"
        }
    }
}

/// 本地翻译：走 Apple Translation framework，不联网、不产生 API 费用。
/// 语言包需要在「语言」页通过 .translationTask + prepareTranslation() 走一次系统下载授权。
///
/// 粤语特殊处理：Apple 的 Translation 框架目前不向第三方 App 暴露粤语模型
/// （`LanguageAvailability` 对 yue / yue-Hant-HK / zh-HK 等标识均返回 unsupported）。
/// 系统确实提供可用粤语模型时走 Apple；否则粤语方向自动改用内置离线词表转换，
/// 避免「当前系统不支持粤语 → 中文」直接不可用。
@MainActor
final class TranslationEngine {
    private enum Backend {
        case apple(TranslationSession)
        case cantoneseFallback(TranslationDirection)
    }

    private let backend: Backend

    init(source: SourceLanguage, direction: TranslationDirection) {
        if TranslationLanguageCatalog.usesLocalFallback(for: source, direction: direction) {
            backend = .cantoneseFallback(direction)
        } else {
            let session = TranslationSession(
                installedSource: source.resolvedTranslationSourceLanguage(direction: direction),
                target: source.resolvedTranslationTargetLanguage(direction: direction),
                preferredStrategy: .lowLatency
            )
            backend = .apple(session)
        }
    }

    func translate(_ text: String) async throws -> String {
        switch backend {
        case .apple(let session):
            let response = try await session.translate(text)
            return response.targetText
        case .cantoneseFallback(let direction):
            return CantoneseFallbackTranslator.translate(text, direction: direction)
        }
    }
}
