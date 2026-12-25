import Foundation
import Translation

extension SourceLanguage {
    /// 映射到「自动识别 / 对话」共用的语言枚举（该枚举额外包含中文一侧）。
    /// 同传源语言只含外语，因此这里不会返回中文。
    ///
    /// 注意：`ConversationLanguage` 只在主 App target 编译，故本映射不放进 Shared，
    /// 避免小组件 target 引用不到该类型。
    var conversationLanguage: ConversationLanguage {
        switch self {
        case .english: return .english
        case .japanese: return .japanese
        case .korean: return .korean
        }
    }
}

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

/// 自动识别模式的多语言翻译：外语（英 / 日 / 韩）→ 中文，按检测语言选择对应的
/// TranslationSession；检测为中文时直接透传原文（无需翻译）。
///
/// 每个语言各自一个会话并惰性创建，避免同时持有过多会话。
@MainActor
final class AutoDetectTranslationEngine {
    private var sessions: [ConversationLanguage: TranslationSession] = [:]

    func translate(_ text: String, from language: ConversationLanguage) async throws -> String {
        if language.isChinese {
            return text
        }
        let session = try session(for: language)
        let response = try await session.translate(text)
        return response.targetText
    }

    private func session(for language: ConversationLanguage) throws -> TranslationSession {
        if let cached = sessions[language] {
            return cached
        }
        let session = TranslationSession(
            installedSource: language.translationLanguage,
            target: ConversationLanguage.chinese.translationLanguage,
            preferredStrategy: .lowLatency
        )
        sessions[language] = session
        return session
    }
}
