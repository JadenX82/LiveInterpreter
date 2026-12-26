import Foundation
import Translation

/// 本地翻译：走 Apple Translation framework，不联网、不产生 API 费用。
/// 语言包需要在「语言」页通过 .translationTask + prepareTranslation() 走一次系统下载授权。
@MainActor
final class TranslationEngine {
    private let session: TranslationSession

    /// 建立指定方向（源语言 → 目标语言）的翻译会话。
    init(source: SourceLanguage, target: SourceLanguage) {
        session = TranslationSession(
            installedSource: source.translationLanguage,
            target: target.translationLanguage,
            preferredStrategy: .lowLatency
        )
    }

    func translate(_ text: String) async throws -> String {
        let response = try await session.translate(text)
        return response.targetText
    }
}
