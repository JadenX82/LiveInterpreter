import Foundation
import Translation

enum TranslationPair {
    static let source = Locale.Language(identifier: "en")
    static let target = Locale.Language(identifier: "zh-Hans")
}

enum TranslationEngineError: LocalizedError {
    case notInstalled
    case unsupported

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "翻译语言包尚未安装，请先在首页点“下载 / 准备英→中语言包”。"
        case .unsupported:
            return "当前系统不支持英语到简体中文的翻译。"
        }
    }
}

/// 本地翻译：走 Apple Translation framework，不联网、不产生 API 费用。
/// 语言包需要在首页通过 .translationTask + prepareTranslation() 走一次系统下载授权。
@MainActor
final class TranslationEngine {
    private let session: TranslationSession

    init() {
        session = TranslationSession(
            installedSource: TranslationPair.source,
            target: TranslationPair.target,
            preferredStrategy: .lowLatency
        )
    }

    func translate(_ text: String) async throws -> String {
        let response = try await session.translate(text)
        return response.targetText
    }
}
