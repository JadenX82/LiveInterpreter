import ImageIO
import NaturalLanguage
import Translation
import UIKit

/// 拍照翻译：照片在本机完成 Vision 文字识别 + 系统本地翻译，不联网、不上传。
/// 源语言支持「自动识别」：自动判断照片中的中文 / 英语 / 日语 / 韩语，再按方向栏翻译。
@MainActor
final class PhotoTranslator: ObservableObject {
    struct TranslatedLine: Identifiable, Equatable {
        let id: Int
        let text: String
        let translated: String
        /// Vision 归一化坐标（原点在左下），与照片显示区域对应。
        let box: CGRect
    }

    struct Result: Equatable {
        let sourceText: String
        let translatedText: String
        let lines: [TranslatedLine]
        /// 自动识别出的源语言；手动选择源语言时为 nil。
        let detectedSource: LanguageChoice?
        /// 实际使用的译文语言。
        let targetLanguage: LanguageChoice
    }

    enum Step: Equatable {
        case recognizing
        case translating
    }

    /// 页面三态：取景拍照 → 识别 / 翻译中 → 结果（或失败，保留照片供重拍参考）。
    enum Stage {
        case camera
        case processing(image: UIImage, step: Step)
        case result(image: UIImage, result: Result)
        case failure(image: UIImage, message: String)
    }

    @Published private(set) var stage: Stage = .camera

    /// 方向栏左侧（源语言，默认自动识别）与右侧（译文语言，默认中文）。
    @Published private(set) var sourceChoice: LanguageChoice = .auto
    @Published private(set) var targetChoice: LanguageChoice = .chinese

    /// 最近选中的外语：自动识别到中文时译成它，也用于中文与外语之间切换方向。
    private var lastForeign: SourceLanguage = .english

    private var translator: TranslationEngine?
    private var translatorKey = ""
    private var generation = 0

    /// 行级批量翻译每批最多行数；照片长边缩到该像素内再做 OCR 与叠加显示。
    private static let batchLimit = 24
    private static let maxPixelDimension: CGFloat = 2400

    // MARK: - 语言方向（与同传 / 沉浸式一致）

    /// 从语言面板选择源语言：选自动识别 / 外语即翻译成中文，选中文即翻译成外语。
    func selectSourceLanguage(_ choice: LanguageChoice) {
        switch choice {
        case .auto:
            sourceChoice = .auto
            targetChoice = .chinese
        case .chinese:
            sourceChoice = .chinese
            if targetChoice == .chinese {
                targetChoice = LanguageChoice(sourceLanguage: lastForeign)
            }
        case .english, .japanese, .korean:
            if let foreign = choice.sourceLanguage {
                lastForeign = foreign
                sourceChoice = choice
                targetChoice = .chinese
            }
        }
        invalidateTranslator()
    }

    /// 从语言面板选择译文语言：选中文即自动识别 / 外语 → 中文，选外语即中文 → 该外语。
    func selectTargetLanguage(_ choice: LanguageChoice) {
        guard choice != .auto else { return }
        if let foreign = choice.sourceLanguage {
            lastForeign = foreign
            targetChoice = choice
            sourceChoice = .chinese
        } else {
            targetChoice = .chinese
            if sourceChoice == .chinese {
                sourceChoice = .auto
            }
        }
        invalidateTranslator()
    }

    /// 左右对调翻译方向（自动识别到外语 → 中文；中文 ⇄ 当前外语）。
    func toggleDirection() {
        if sourceChoice == .auto {
            sourceChoice = .chinese
            targetChoice = LanguageChoice(sourceLanguage: lastForeign)
        } else {
            let oldSource = sourceChoice
            sourceChoice = targetChoice
            targetChoice = oldSource
            if let foreign = sourceChoice.sourceLanguage {
                lastForeign = foreign
            }
        }
        invalidateTranslator()
    }

    private func invalidateTranslator() {
        translator = nil
        translatorKey = ""
    }

    // MARK: - 拍照翻译

    /// 回到取景状态（重拍 / 重新进入）。
    func reset() {
        generation &+= 1
        stage = .camera
    }

    /// 处理一张刚拍下的照片：本机 OCR → 语言判断 → 语言包检查 → 系统批量翻译（行级，供原图叠加）。
    func translate(image: UIImage) async {
        generation &+= 1
        let current = generation
        guard let upright = Self.uprightImage(image, maxDimension: Self.maxPixelDimension),
              let cgImage = upright.cgImage else {
            stage = .failure(image: image, message: "照片读取失败，请重新拍摄。")
            return
        }
        stage = .processing(image: upright, step: .recognizing)

        let languages: [String]?
        switch sourceChoice {
        case .auto:
            // 让 Vision 自动判断文字语言（中 / 英 / 日 / 韩）。
            languages = nil
        case .chinese:
            languages = ScreenTextRecognizer.recognitionLanguages(for: .english, direction: .chineseToForeign)
        case .english, .japanese, .korean:
            languages = ScreenTextRecognizer.recognitionLanguages(
                for: sourceChoice.sourceLanguage ?? .english,
                direction: .foreignToChinese
            )
        }
        let recognized = await ScreenTextRecognizer.recognizeLines(
            in: cgImage,
            languages: languages
        )
        guard current == generation else { return }

        guard !recognized.isEmpty else {
            stage = .failure(image: upright, message: "未识别到文字，请对准文字重新拍摄。")
            return
        }

        let sourceText = recognized.map(\.text).joined(separator: "\n")
        let detected = sourceChoice == .auto ? Self.detectLanguage(in: sourceText) : nil
        let plan = resolvePlan(detected: detected)

        stage = .processing(image: upright, step: .translating)
        do {
            let engine = try await readyTranslator(foreign: plan.foreign, direction: plan.direction)
            var translated: [String] = []
            for start in stride(from: 0, to: recognized.count, by: Self.batchLimit) {
                let end = min(start + Self.batchLimit, recognized.count)
                let batch = recognized[start..<end].map(\.text)
                translated.append(contentsOf: try await engine.translateBatch(batch))
            }
            guard current == generation else { return }

            let lines = zip(recognized, translated).enumerated().map { index, pair in
                TranslatedLine(
                    id: index,
                    text: pair.0.text,
                    translated: pair.1.trimmingCharacters(in: .whitespacesAndNewlines),
                    box: pair.0.box
                )
            }
            let translatedText = lines.map(\.translated).joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            stage = .result(
                image: upright,
                result: Result(
                    sourceText: sourceText,
                    translatedText: translatedText,
                    lines: lines,
                    detectedSource: detected,
                    targetLanguage: plan.target
                )
            )
        } catch {
            guard current == generation else { return }
            stage = .failure(image: upright, message: error.localizedDescription)
        }
    }

    // MARK: - 语言判断与翻译方向

    private struct Plan {
        let foreign: SourceLanguage
        let direction: TranslationDirection
        let target: LanguageChoice
    }

    /// 结合方向栏与（自动识别时的）检测结果，确定实际翻译语言对。
    private func resolvePlan(detected: LanguageChoice?) -> Plan {
        switch sourceChoice {
        case .auto:
            if let detected, detected != .chinese, let foreign = detected.sourceLanguage {
                return Plan(foreign: foreign, direction: .foreignToChinese, target: .chinese)
            }
            // 自动识别到中文：译为最近选中的外语（默认英语）。
            let foreign = targetChoice.sourceLanguage ?? lastForeign
            return Plan(
                foreign: foreign,
                direction: .chineseToForeign,
                target: LanguageChoice(sourceLanguage: foreign)
            )
        case .chinese:
            let foreign = targetChoice.sourceLanguage ?? lastForeign
            return Plan(
                foreign: foreign,
                direction: .chineseToForeign,
                target: LanguageChoice(sourceLanguage: foreign)
            )
        case .english, .japanese, .korean:
            let foreign = sourceChoice.sourceLanguage ?? .english
            return Plan(foreign: foreign, direction: .foreignToChinese, target: .chinese)
        }
    }

    /// 判断文字主要语言：优先系统语言识别，失败时按字符集统计兜底。
    private static func detectLanguage(in text: String) -> LanguageChoice {
        if let dominant = NLLanguageRecognizer.dominantLanguage(for: text) {
            switch dominant {
            case .simplifiedChinese, .traditionalChinese: return .chinese
            case .japanese: return .japanese
            case .korean: return .korean
            case .english: return .english
            default: break
            }
        }
        var han = 0, kana = 0, hangul = 0, latin = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D:
                kana += 1
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F:
                hangul += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
                han += 1
            case 0x41...0x5A, 0x61...0x7A:
                latin += 1
            default:
                break
            }
        }
        if kana > 0 { return .japanese }
        if hangul > 0 && hangul >= han && hangul >= latin { return .korean }
        if han > 0 && han >= latin { return .chinese }
        if latin > 0 { return .english }
        if hangul > 0 { return .korean }
        if han > 0 { return .chinese }
        return .english
    }

    // MARK: - 翻译准备（与屏幕内容翻译一致）

    private func readyTranslator(foreign: SourceLanguage, direction: TranslationDirection) async throws -> TranslationEngine {
        let key = "\(foreign.rawValue)-\(direction.rawValue)"
        if let translator, translatorKey == key {
            return translator
        }
        let pair = foreign.pairTitle(direction: direction)
        let source = foreign.resolvedTranslationSourceLanguage(direction: direction)
        let target = foreign.resolvedTranslationTargetLanguage(direction: direction)
        // 系统偶发在模型已安装时仍返回 .supported（翻译守护进程未就绪或模型正在刷新），
        // 短间隔复查几次，避免误报「语言包尚未安装」。
        var status = await LanguageAvailability().status(from: source, to: target)
        var attempt = 0
        while status == .supported, attempt < 3 {
            attempt += 1
            try? await Task.sleep(for: .milliseconds(250))
            status = await LanguageAvailability().status(from: source, to: target)
        }
        switch status {
        case .installed:
            break
        case .supported:
            let session = TranslationSession(
                installedSource: source,
                target: target,
                preferredStrategy: .lowLatency
            )
            do {
                try await session.prepareTranslation()
            } catch {
                throw InterpreterError.translationNotInstalled(pair)
            }
        case .unsupported:
            throw InterpreterError.translationUnsupported(pair)
        @unknown default:
            throw InterpreterError.translationUnsupported(pair)
        }
        let engine = TranslationEngine(source: foreign, direction: direction)
        translator = engine
        translatorKey = key
        return engine
    }

    // MARK: - 照片预处理

    /// 把照片转成正向、最长边不超过 `maxDimension` 的图：显示、OCR 与译文叠加共用同一套坐标。
    private static func uprightImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let ratio = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(
            width: max(1, (size.width * ratio).rounded()),
            height: max(1, (size.height * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
