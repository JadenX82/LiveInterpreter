import ImageIO
import Translation
import UIKit

/// 拍照翻译：照片在本机完成 Vision 文字识别 + 系统本地翻译，不联网、不上传。
/// 语言方向与屏幕内容翻译一致：只支持中文与英语 / 日语 / 韩语互译，不支持自动识别。
@MainActor
final class PhotoTranslator: ObservableObject {
    struct Result: Equatable {
        let sourceText: String
        let translatedText: String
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

    /// 当前外语与翻译方向（中文 ↔ 该外语）。
    private(set) var sourceLanguage: SourceLanguage = .english
    private(set) var direction: TranslationDirection = .foreignToChinese

    private var translator: TranslationEngine?
    private var generation = 0

    /// 单次送往系统翻译的文本块上限，超长文档自动分块，避免单次请求过长。
    private static let chunkLimit = 320

    // MARK: - 语言方向（与同传 / 沉浸式一致）

    /// 方向栏左侧（源语言）。
    var sourceChoice: LanguageChoice {
        direction == .foreignToChinese ? LanguageChoice(sourceLanguage: sourceLanguage) : .chinese
    }

    /// 方向栏右侧（译文语言）。
    var targetChoice: LanguageChoice {
        direction == .foreignToChinese ? .chinese : LanguageChoice(sourceLanguage: sourceLanguage)
    }

    /// 从语言面板选择源语言：选外语即「外语 → 中文」，选中文即「中文 → 外语」。
    func selectSourceLanguage(_ choice: LanguageChoice) {
        if let foreign = choice.sourceLanguage {
            sourceLanguage = foreign
            direction = .foreignToChinese
        } else if choice == .chinese {
            direction = .chineseToForeign
        } else {
            return
        }
        invalidateTranslator()
    }

    /// 从语言面板选择译文语言：选中文即「外语 → 中文」，选外语即「中文 → 该外语」。
    func selectTargetLanguage(_ choice: LanguageChoice) {
        if let foreign = choice.sourceLanguage {
            sourceLanguage = foreign
            direction = .chineseToForeign
        } else if choice == .chinese {
            direction = .foreignToChinese
        } else {
            return
        }
        invalidateTranslator()
    }

    /// 左右对调翻译方向（中文 ⇄ 当前外语）。
    func toggleDirection() {
        direction = direction.isReverse ? .foreignToChinese : .chineseToForeign
        invalidateTranslator()
    }

    private func invalidateTranslator() {
        translator = nil
    }

    // MARK: - 拍照翻译

    /// 回到取景状态（重拍 / 重新进入）。
    func reset() {
        generation &+= 1
        stage = .camera
    }

    /// 处理一张刚拍下的照片：本机 OCR → 语言包检查 → 系统翻译。
    func translate(image: UIImage) async {
        generation &+= 1
        let current = generation
        stage = .processing(image: image, step: .recognizing)

        guard let cgImage = image.cgImage else {
            stage = .failure(image: image, message: "照片读取失败，请重新拍摄。")
            return
        }

        let languages = ScreenTextRecognizer.recognitionLanguages(for: sourceLanguage, direction: direction)
        let recognized = await ScreenTextRecognizer.recognizeText(
            in: cgImage,
            orientation: image.cgImagePropertyOrientation,
            languages: languages
        )
        guard current == generation else { return }

        let sourceText = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceText.isEmpty else {
            stage = .failure(image: image, message: "未识别到文字，请对准文字重新拍摄。")
            return
        }

        stage = .processing(image: image, step: .translating)
        do {
            let engine = try await readyTranslator()
            let translatedText = try await translateLongText(sourceText, using: engine)
            guard current == generation else { return }
            stage = .result(
                image: image,
                result: Result(
                    sourceText: sourceText,
                    translatedText: translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
        } catch {
            guard current == generation else { return }
            stage = .failure(image: image, message: error.localizedDescription)
        }
    }

    // MARK: - 翻译准备（与屏幕内容翻译一致）

    private func readyTranslator() async throws -> TranslationEngine {
        if let translator {
            return translator
        }
        let pair = sourceLanguage.pairTitle(direction: direction)
        let source = sourceLanguage.resolvedTranslationSourceLanguage(direction: direction)
        let target = sourceLanguage.resolvedTranslationTargetLanguage(direction: direction)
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
        let engine = TranslationEngine(source: sourceLanguage, direction: direction)
        translator = engine
        return engine
    }

    /// 逐块翻译长文本：按识别行聚合到块上限，超长行尽量在句末标点或空白处切开。
    private func translateLongText(_ text: String, using engine: TranslationEngine) async throws -> String {
        var translated: [String] = []
        for chunk in Self.chunks(of: text, limit: Self.chunkLimit) {
            translated.append(try await engine.translate(chunk))
        }
        return translated.joined(separator: "\n")
    }

    private static func chunks(of text: String, limit: Int) -> [String] {
        let lines = text.split(separator: "\n").map(String.init)
        var chunks: [String] = []
        var current = ""
        for line in lines {
            let candidate = current.isEmpty ? line : current + " " + line
            if candidate.count <= limit {
                current = candidate
                continue
            }
            if !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            var rest = line
            while rest.count > limit {
                let cut = splitIndex(in: rest, limit: limit)
                chunks.append(String(rest.prefix(cut)))
                rest = String(rest.dropFirst(cut))
            }
            current = rest
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// 在不超过 `limit` 的范围内找断句点：优先句末标点，其次逗号 / 空白，找不到直接按上限切。
    private static func splitIndex(in text: String, limit: Int) -> Int {
        let prefix = String(text.prefix(limit))
        let strong: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";"]
        let weak: Set<Character> = ["，", ",", "、", " "]
        if let index = prefix.lastIndex(where: { strong.contains($0) }) {
            let cut = prefix.distance(from: prefix.startIndex, to: index) + 1
            if cut >= limit / 2 { return cut }
        }
        if let index = prefix.lastIndex(where: { weak.contains($0) }) {
            let cut = prefix.distance(from: prefix.startIndex, to: index) + 1
            if cut >= limit / 2 { return cut }
        }
        return max(1, limit)
    }
}

private extension UIImage {
    /// UIImage 方向 → Vision 需要的 CGImagePropertyOrientation（相机照片常带旋转信息）。
    var cgImagePropertyOrientation: CGImagePropertyOrientation {
        switch imageOrientation {
        case .up: return .up
        case .upMirrored: return .upMirrored
        case .down: return .down
        case .downMirrored: return .downMirrored
        case .left: return .left
        case .leftMirrored: return .leftMirrored
        case .right: return .right
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
