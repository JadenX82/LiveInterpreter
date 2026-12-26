import Foundation
import Translation

enum TranslationPair {
    /// 译文固定为简体中文。
    static let target = Locale.Language(identifier: "zh-Hans")

    static func source(_ language: SourceLanguage) -> Locale.Language {
        language.translationLanguage
    }
}

enum TranslationEngineError: LocalizedError {
    case notInstalled(SourceLanguage)
    case unsupported(SourceLanguage)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let language):
            return "\(language.pairTitle) 语言包尚未安装，请先在「语言」页下载对应语言包。"
        case .unsupported(let language):
            return "当前系统不支持\(language.pairTitle)的翻译。"
        }
    }
}

/// 本地翻译：走 Apple Translation framework，不联网、不产生 API 费用。
/// 语言包需要在「语言」页通过 .translationTask + prepareTranslation() 走一次系统下载授权。
@MainActor
final class TranslationEngine {
    private let session: TranslationSession

    init(source: SourceLanguage) {
        session = TranslationSession(
            installedSource: source.translationLanguage,
            target: TranslationPair.target,
            preferredStrategy: .lowLatency
        )
    }

    func translate(_ text: String) async throws -> String {
        let response = try await session.translate(text)
        return response.targetText
    }
}
