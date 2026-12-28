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
@MainActor
final class TranslationEngine {
    private let session: TranslationSession

    init(source: Locale.Language, target: Locale.Language) {
        session = TranslationSession(
            installedSource: source,
            target: target,
            preferredStrategy: .lowLatency
        )
    }

    convenience init(source: SourceLanguage, direction: TranslationDirection) {
        self.init(
            source: source.resolvedTranslationSourceLanguage(direction: direction),
            target: source.resolvedTranslationTargetLanguage(direction: direction)
        )
    }

    func translate(_ text: String) async throws -> String {
        let response = try await session.translate(text)
        return response.targetText
    }
}
