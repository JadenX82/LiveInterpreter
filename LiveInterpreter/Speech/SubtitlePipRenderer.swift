import AVFoundation
import CoreMedia
import CoreVideo
import UIKit

/// 画中画浮窗主题。
enum PipTheme: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        }
    }
}

/// 画中画浮窗字号档位。
enum PipFontSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }

    /// 译文相对浮窗高度的比例。
    var translationScale: CGFloat {
        switch self {
        case .small: return 0.115
        case .medium: return 0.14
        case .large: return 0.165
        }
    }
}

/// 画中画浮窗外观配置。
struct PipAppearance: Equatable {
    var theme: PipTheme = .dark
    var showSource: Bool = true
    var fontSize: PipFontSize = .medium
}

/// 把「原文 + 译文」渲染成画中画视频帧（CMSampleBuffer）。
/// 绘制用 UIKit 的离屏渲染，线程安全，可在任意队列调用。
final class SubtitlePipRenderer {

    /// 生成一帧字幕画面。
    /// - Parameters:
    ///   - source: 原文（如英文），`appearance.showSource` 为 false 时忽略。
    ///   - translation: 译文（如中文），浮窗主信息。
    ///   - appearance: 主题 / 字号 / 是否显示原文。
    ///   - size: 浮窗渲染尺寸（由系统 PiP 决定，缩放时变化）。
    ///   - pts: 该帧的展示时间戳，需单调递增。
    func makeFrame(
        source: String,
        translation: String,
        appearance: PipAppearance,
        size: CGSize,
        pts: CMTime
    ) -> CMSampleBuffer? {
        guard size.width > 0, size.height > 0 else { return nil }
        guard let image = renderImage(source: source, translation: translation, appearance: appearance, size: size),
              let pixelBuffer = makePixelBuffer(from: image, size: size)
        else { return nil }
        return makeSampleBuffer(from: pixelBuffer, pts: pts)
    }

    // MARK: - 绘制

    private func renderImage(
        source: String,
        translation: String,
        appearance: PipAppearance,
        size: CGSize
    ) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)

            // 半透明圆角背景。
            let bgColor: UIColor
            switch appearance.theme {
            case .dark:
                bgColor = UIColor(white: 0.05, alpha: 0.82)
            case .light:
                bgColor = UIColor(white: 0.97, alpha: 0.88)
            }
            let cornerRadius = min(size.width, size.height) * 0.14
            let bgPath = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
            bgColor.setFill()
            bgPath.fill()

            // 文字颜色。
            let primaryColor: UIColor = appearance.theme == .dark ? .white : UIColor(white: 0.08, alpha: 1)
            let secondaryColor: UIColor = appearance.theme == .dark
                ? UIColor(white: 1, alpha: 0.62)
                : UIColor(white: 0.25, alpha: 0.85)

            let translationFontSize = max(14, size.height * appearance.fontSize.translationScale)
            let sourceFontSize = max(10, translationFontSize * 0.58)
            let inset = max(8, size.height * 0.075)
            let textRect = rect.insetBy(dx: inset, dy: inset)
            let spacing = max(4, size.height * 0.02)

            // 逐行测量并自下而上布局：译文是主信息，靠近底部；原文小字叠在其上。
            let translationAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: translationFontSize, weight: .semibold),
                .foregroundColor: primaryColor,
                .paragraphStyle: centeredParagraph()
            ]
            let sourceAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: sourceFontSize, weight: .regular),
                .foregroundColor: secondaryColor,
                .paragraphStyle: centeredParagraph()
            ]

            var trimmedTranslation = translation.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
            // 空状态：尚无字幕时显示占位文案，避免浮窗一片空白。
            if trimmedTranslation.isEmpty {
                trimmedTranslation = "等待声音…"
            }

            // 先放译文，再在其上方放原文。
            let translationHeight = Self.measure(trimmedTranslation, attributes: translationAttrs, width: textRect.width)
            var y = textRect.maxY - translationHeight

            // 原文（可选）。
            var sourceHeight: CGFloat = 0
            if appearance.showSource, !trimmedSource.isEmpty {
                sourceHeight = Self.measure(trimmedSource, attributes: sourceAttrs, width: textRect.width)
                y -= sourceHeight + spacing
            }

            // 整体上移，让内容在浮窗内垂直居中。
            let totalHeight = translationHeight + (sourceHeight > 0 ? sourceHeight + spacing : 0)
            let offset = max(0, (textRect.height - totalHeight) / 2)
            y += offset

            // 绘制原文。
            if appearance.showSource, !trimmedSource.isEmpty {
                let sourceRect = CGRect(x: textRect.minX, y: y, width: textRect.width, height: sourceHeight)
                (trimmedSource as NSString).draw(in: sourceRect, withAttributes: sourceAttrs)
                y += sourceHeight + spacing
            }

            // 绘制译文。
            let translationRect = CGRect(x: textRect.minX, y: y, width: textRect.width, height: translationHeight)
            (trimmedTranslation as NSString).draw(in: translationRect, withAttributes: translationAttrs)
        }
    }

    private func centeredParagraph() -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        return style
    }

    /// 用属性字符串测量在给定宽度下的换行后高度（上限 4 行，超出截断）。
    private static func measure(_ text: String, attributes: [NSAttributedString.Key: Any], width: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let constraint = CGSize(width: width, height: .greatestFiniteMagnitude)
        let bounding = (text as NSString).boundingRect(
            with: constraint,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes,
            context: nil
        )
        // 限制最多 4 行，避免单句把浮窗撑爆。
        let font = attributes[.font] as? UIFont ?? UIFont.systemFont(ofSize: 17)
        let lineHeight = font.lineHeight
        return min(ceil(bounding.height), lineHeight * 4)
    }

    // MARK: - UIImage → CVPixelBuffer

    private func makePixelBuffer(from image: UIImage, size: CGSize) -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            // 画中画内容源要求 IOSurface 支撑的像素缓冲，否则 displayLayer 可能不渲染首帧。
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pixelBufferOut: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(size.width),
            Int(size.height),
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBufferOut
        )
        guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut, let cgImage = image.cgImage else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        // CGContext 原点在左下，UIKit 图片原点在左上，做一次翻转。
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(cgImage, in: CGRect(origin: .zero, size: size))
        return pixelBuffer
    }

    // MARK: - CVPixelBuffer → CMSampleBuffer

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer, pts: CMTime) -> CMSampleBuffer? {
        var formatDescriptionOut: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescriptionOut
        ) == noErr, let formatDescription = formatDescriptionOut else {
            return nil
        }

        var timingInfo = CMSampleTimingInfo(
            duration: CMTime.invalid,
            presentationTimeStamp: pts,
            decodeTimeStamp: CMTime.invalid
        )
        var sampleBufferOut: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBufferOut
        )
        guard status == noErr, let sampleBuffer = sampleBufferOut else { return nil }
        // 标记「立即显示」：字幕帧不等时间基推进就呈现，避免浮窗启动瞬间空白/转圈。
        CMSetAttachment(
            sampleBuffer,
            key: kCMSampleAttachmentKey_DisplayImmediately as CFString,
            value: kCFBooleanTrue,
            attachmentMode: kCMAttachmentMode_ShouldPropagate
        )
        return sampleBuffer
    }
}
