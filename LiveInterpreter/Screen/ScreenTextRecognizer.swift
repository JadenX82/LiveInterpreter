import CoreGraphics
import Foundation
import ImageIO
import Vision

/// 屏幕 / 照片文本识别：用系统 Vision 在本机做 OCR，不联网、不上传。
enum ScreenTextRecognizer {
    /// 传给 Vision 的识别语言（首选语言在前，附英文兜底，兼容中英混排的页面 / 代码）。
    static func recognitionLanguages(for language: SourceLanguage, direction: TranslationDirection) -> [String] {
        switch direction {
        case .chineseToForeign:
            return ["zh-Hans", "en-US"]
        case .foreignToChinese:
            switch language {
            case .english: return ["en-US", "zh-Hans"]
            case .japanese: return ["ja-JP", "en-US"]
            case .korean: return ["ko-KR", "en-US"]
            }
        }
    }

    /// 识别画面中的每一行文字及位置（Vision 归一化坐标，原点在左下）；无文字或失败时返回空数组。
    /// `languages` 为 nil 时让 Vision 自动判断文字语言。
    static func recognizeLines(
        in image: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        languages: [String]? = nil
    ) async -> [RecognizedLine] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                if let languages {
                    request.recognitionLanguages = languages
                } else {
                    request.automaticallyDetectsLanguage = true
                }
                let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
                do {
                    try handler.perform([request])
                    let observations = (request.results ?? []).sorted { lhs, rhs in
                        // Vision 坐标原点在左下：y 大的在上；同一行先左后右。
                        if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.02 {
                            return lhs.boundingBox.midY > rhs.boundingBox.midY
                        }
                        return lhs.boundingBox.minX < rhs.boundingBox.minX
                    }
                    let lines = observations.compactMap { observation -> RecognizedLine? in
                        guard let candidate = observation.topCandidates(1).first else { return nil }
                        let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return nil }
                        return RecognizedLine(text: text, box: observation.boundingBox)
                    }
                    continuation.resume(returning: lines)
                } catch {
                    continuation.resume(returning: [])
                }
            }
        }
    }

    /// 识别画面中的文字：按从上到下、从左到右拼接为多行文本；无文字或失败时返回空串。
    /// `orientation` 用于相机照片等带旋转信息的图片（默认 `.up`）。
    static func recognizeText(
        in image: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        languages: [String]
    ) async -> String {
        let lines = await recognizeLines(in: image, orientation: orientation, languages: languages)
        return lines.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 识别到的一行文字及其在图片中的位置（归一化坐标，原点在左下）。
struct RecognizedLine: Equatable {
    let text: String
    let box: CGRect
}
