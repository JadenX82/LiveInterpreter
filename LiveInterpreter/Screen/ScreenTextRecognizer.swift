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

    /// 识别画面中的文字：按从上到下、从左到右拼接为多行文本；无文字或失败时返回空串。
    /// `orientation` 用于相机照片等带旋转信息的图片（默认 `.up`）。
    static func recognizeText(
        in image: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        languages: [String]
    ) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = languages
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
                    let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                    let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: text)
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }
}
