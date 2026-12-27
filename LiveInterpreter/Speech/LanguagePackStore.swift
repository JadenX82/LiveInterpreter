import Foundation

/// 记录用户在「语言」页删除（移除）的语言包。
///
/// Apple 的 Translation 框架只提供下载/准备（`prepareTranslation()`）与状态查询，
/// 没有卸载已下载语言包的公开 API（语言包由 iOS 系统统一管理，第三方 App 无法直接删除系统资源）。
/// 因此这里在 App 层维护「已删除」标记：
/// - 删除后「语言」页显示为「已删除」，需要时可重新下载；
/// - 标记只影响「语言」页的展示与按钮状态，不阻断翻译：
///   系统模型仍在时翻译照常可用；系统模型确实不存在时由系统可用性检查提示下载；
/// - 重新下载成功后清除标记，恢复为已安装。
enum LanguagePackStore {
    private static let removedKey = "languagePacks.removed"

    /// 被用户删除的语言包（存放 `SourceLanguage.rawValue`）。
    private static var removed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: removedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: removedKey) }
    }

    static func isRemoved(_ language: SourceLanguage) -> Bool {
        removed.contains(language.rawValue)
    }

    /// 对话翻译的外语是否已被删除；中文不是 `SourceLanguage`，始终不受影响。
    static func isRemoved(conversation language: ConversationLanguage) -> Bool {
        guard let source = SourceLanguage(rawValue: language.rawValue) else { return false }
        return isRemoved(source)
    }

    static func markRemoved(_ language: SourceLanguage) {
        var current = removed
        current.insert(language.rawValue)
        removed = current
    }

    static func markInstalled(_ language: SourceLanguage) {
        var current = removed
        current.remove(language.rawValue)
        removed = current
    }
}
