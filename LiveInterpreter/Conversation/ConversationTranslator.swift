import Foundation
import Translation

/// 对话模式的双向翻译：外语 → 中文、中文 → 外语，两个方向的 TranslationSession。
@MainActor
final class ConversationTranslator {
    private let foreignToChinese: TranslationSession
    private let chineseToForeign: TranslationSession

    init(foreign: ConversationLanguage) {
        foreignToChinese = TranslationSession(
            installedSource: foreign.translationLanguage,
            target: ConversationLanguage.chinese.translationLanguage,
            preferredStrategy: .lowLatency
        )
        chineseToForeign = TranslationSession(
            installedSource: ConversationLanguage.chinese.translationLanguage,
            target: foreign.translationLanguage,
            preferredStrategy: .lowLatency
        )
    }

    /// 按说话语言决定方向：中文 → 对方语言；外语 → 中文。
    func translate(_ text: String, from source: ConversationLanguage) async throws -> String {
        if source.isChinese {
            let response = try await chineseToForeign.translate(text)
            return response.targetText
        } else {
            let response = try await foreignToChinese.translate(text)
            return response.targetText
        }
    }
}
