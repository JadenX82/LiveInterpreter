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
    private static var resolvedCantonese: Locale.Language?
    /// 粤语各方向是否有可用的 Apple 翻译模型；false 时走内置离线词表转换。
    private static var forwardUsesLocalFallback = false
    private static var reverseUsesLocalFallback = false

    /// 指定粤语方向是否改走内置离线转换（Apple 无可用粤语模型时）。
    static func usesLocalFallback(for language: SourceLanguage, direction: TranslationDirection) -> Bool {
        guard language == .cantonese else { return false }
        switch direction {
        case .foreignToChinese: return forwardUsesLocalFallback
        case .chineseToForeign: return reverseUsesLocalFallback
        }
    }

    /// 查询系统支持的翻译语言并解析粤语模型（解析成功后缓存；失败时下次再试）。
    ///
    /// 不同系统版本 / 地区返回的粤语标识写法不一致（`yue-Hant-HK`、`yue-Hant`、`yue`、
    /// 旧式 `zh-yue`，甚至个别版本把它标成 `zh-Hant-HK`），这里不靠写死的标识，
    /// 而是：
    /// 1. 优先从 `LanguageAvailability().supportedLanguages` 里按语言代码 / 标识含 `yue` 挑出粤语模型；
    /// 2. 列表里没有时，再用常见粤语标识逐个探测与简体中文的双向可用性；
    /// 3. 只要系统提供独立的粤语模型就优先用它（而非回退到香港繁体中文）。
    static func refresh() async {
        guard resolvedCantonese == nil else { return }
        let availability = LanguageAvailability()
        let chinese = TranslationDirection.chineseTranslationLanguage
        let supported = await availability.supportedLanguages

        let supportedCantonese = supported.filter(isCantonese).sorted(by: preferCantonese)
        let probes = [
            "yue-Hant-HK", "yue-Hant", "yue", "yue-HK", "yue-CN", "yue-Hans-CN",
            "zh-yue", "zh-HK", "zh-Hant-HK"
        ].map { Locale.Language(identifier: $0) }

        var ordered: [Locale.Language] = []
        var seen = Set<String>()
        for language in supportedCantonese + probes {
            let key = language.minimalIdentifier.lowercased()
            if seen.insert(key).inserted { ordered.append(language) }
        }

        var best: (language: Locale.Language, score: Int)?
        var forwardAvailable = false
        var reverseAvailable = false
        for language in ordered {
            let toChinese = await availability.status(from: language, to: chinese)
            let fromChinese = await availability.status(from: chinese, to: language)
            let likelyCantoneseModel = isStrongCantonese(language) || isHongKongChinese(language)
            var score = 0
            if toChinese != .unsupported { score += 2 }
            if fromChinese != .unsupported { score += 1 }
            if likelyCantoneseModel {
                if toChinese != .unsupported { forwardAvailable = true }
                if fromChinese != .unsupported { reverseAvailable = true }
            }
            // 真正可用的粤语模型（yue）优先于 zh-Hant-HK 之类的回退写法。
            if score > 0, isStrongCantonese(language) { score += 10 }
            if score > (best?.score ?? 0) {
                best = (language, score)
            }
            if score >= 13 { break }
        }
        // 没有任何粤语模型可用时（第三方 Translation 框架不支持粤语），该方向改走本地词表转换。
        forwardUsesLocalFallback = !forwardAvailable
        reverseUsesLocalFallback = !reverseAvailable
        resolvedCantonese = best?.language ?? ordered.first
    }

    /// 解析后的粤语翻译语言：系统提供独立粤语模型时为其语言对象，否则回退到香港繁体中文。
    static var cantonese: Locale.Language {
        if let resolvedCantonese { return resolvedCantonese }
        return Locale.Language(identifier: SourceLanguage.cantoneseFallbackTranslationIdentifier)
    }

    /// 是否为系统返回的粤语语言对象（兼容 `yue` / `zh-yue` / 被标成 `zh-Hant-HK` 的写法）。
    private static func isCantonese(_ language: Locale.Language) -> Bool {
        if isStrongCantonese(language) { return true }
        let code = (language.languageCode?.identifier ?? "").lowercased()
        let region = (language.region?.identifier ?? "").uppercased()
        return code == "zh" && region == "HK"
    }

    /// 香港中文写法（`zh-HK` / `zh-Hant-HK`）：不一定是独立粤语模型，但用于兼容系统标识。
    private static func isHongKongChinese(_ language: Locale.Language) -> Bool {
        let code = (language.languageCode?.identifier ?? "").lowercased()
        let region = (language.region?.identifier ?? "").uppercased()
        return code == "zh" && region == "HK"
    }

    /// 明确以 `yue`（粤语）为语言代码的模型。
    private static func isStrongCantonese(_ language: Locale.Language) -> Bool {
        let identifier = language.maximalIdentifier.lowercased()
        let minimal = language.minimalIdentifier.lowercased()
        let code = (language.languageCode?.identifier ?? "").lowercased()
        let region = (language.region?.identifier ?? "").uppercased()
        return code == "yue"
            || identifier.contains("yue")
            || minimal.hasPrefix("yue")
            || region == "YUE"
    }

    /// 粤语候选排序：繁体 + 香港优先，其次繁体，再次其他变体。
    private static func preferCantonese(_ lhs: Locale.Language, _ rhs: Locale.Language) -> Bool {
        func rank(_ language: Locale.Language) -> Int {
            let script = (language.script?.identifier ?? "").lowercased()
            let region = (language.region?.identifier ?? "").uppercased()
            if script == "hant" && region == "HK" { return 0 }
            if script == "hant" { return 1 }
            return 2
        }
        return rank(lhs) < rank(rhs)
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
