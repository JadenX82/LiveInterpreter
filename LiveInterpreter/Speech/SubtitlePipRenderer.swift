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
        case .small: return 0.105
        case .medium: return 0.13
        case .large: return 0.155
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

    /// 一帧浮窗的配色方案。
    private struct PipColors {
        let backgroundTop: UIColor
        let backgroundBottom: UIColor
        let primaryText: UIColor
        let secondaryText: UIColor
        let accent: UIColor
    }

    /// 生成一帧字幕画面。
    /// - Parameters:
    ///   - source: 原文（屏幕识别出的外文），`appearance.showSource` 为 false 时忽略。
    ///   - translation: 译文（中文），浮窗主信息。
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
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let colors = colors(for: appearance.theme)
            let rect = CGRect(origin: .zero, size: size)
            let cg = ctx.cgContext

            // 全出血渐变背景：圆角由系统画中画容器裁切，这里不再画内圆角（避免「框套框」）；
            // 实底不透明，放在任何桌面/App 上都清晰可读。
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [colors.backgroundTop.cgColor, colors.backgroundBottom.cgColor] as CFArray,
                locations: [0, 1]
            )
            if let gradient {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: rect.height),
                    options: []
                )
            } else {
                colors.backgroundTop.setFill()
                cg.fill(rect)
            }

            let inset = max(10, size.height * 0.062)
            let headerFontSize = max(9, size.height * 0.054)
            let headerY = max(8, size.height * 0.052)
            let dotRadius = max(2.2, size.height * 0.013)

            // 顶部状态条：左侧圆点 +「屏幕翻译」，右侧状态文字。
            let dotRect = CGRect(
                x: inset,
                y: headerY + (headerFontSize - dotRadius * 2) / 2,
                width: dotRadius * 2,
                height: dotRadius * 2
            )
            colors.accent.setFill()
            cg.fillEllipse(in: dotRect)

            let headerAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: headerFontSize, weight: .medium),
                .foregroundColor: colors.secondaryText
            ]
            ("屏幕翻译" as NSString).draw(
                at: CGPoint(x: dotRect.maxX + 5, y: headerY),
                withAttributes: headerAttrs
            )

            let trimmedTranslation = translation.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasContent = !trimmedTranslation.isEmpty || !trimmedSource.isEmpty

            let statusText = (hasContent ? "实时" : "识别中") as NSString
            let statusSize = statusText.size(withAttributes: headerAttrs)
            statusText.draw(
                at: CGPoint(x: rect.maxX - inset - statusSize.width, y: headerY),
                withAttributes: headerAttrs
            )

            // 内容区域：去掉顶部状态条与左右/底部安全边距。
            let contentTop = headerY + headerFontSize + max(6, size.height * 0.038)
            let contentRect = CGRect(
                x: inset,
                y: contentTop,
                width: size.width - inset * 2,
                height: size.height - contentTop - inset * 0.8
            )

            // 空态：还没识别到文字时的引导文案（屏幕翻译没有「声音」，不能用旧文案）。
            guard hasContent else {
                drawEmptyState(in: contentRect, colors: colors, size: size)
                return
            }

            let showSource = appearance.showSource && !trimmedSource.isEmpty
            let maxTranslationLines = 3
            let maxSourceLines = 2

            var translationSize = max(14, size.height * appearance.fontSize.translationScale)
            var sourceSize = max(10, translationSize * 0.52)
            var spacing = max(4, sourceSize * 0.5)

            var tAttrs = textAttributes(size: translationSize, weight: .semibold, color: colors.primaryText)
            var sAttrs = textAttributes(size: sourceSize, weight: .regular, color: colors.secondaryText)
            var tHeight = cappedHeight(trimmedTranslation, attrs: tAttrs, width: contentRect.width, maxLines: maxTranslationLines, fontSize: translationSize)
            var sHeight = showSource
                ? cappedHeight(trimmedSource, attrs: sAttrs, width: contentRect.width, maxLines: maxSourceLines, fontSize: sourceSize)
                : 0

            // 屏幕上的文字往往是一整页：内容放不下时逐步缩字号，尽量整段显示而不是一上来就截断。
            var iterations = 0
            while sHeight + (showSource ? spacing : 0) + tHeight > contentRect.height, iterations < 7 {
                translationSize *= 0.88
                sourceSize *= 0.88
                spacing *= 0.88
                tAttrs = textAttributes(size: translationSize, weight: .semibold, color: colors.primaryText)
                sAttrs = textAttributes(size: sourceSize, weight: .regular, color: colors.secondaryText)
                tHeight = cappedHeight(trimmedTranslation, attrs: tAttrs, width: contentRect.width, maxLines: maxTranslationLines, fontSize: translationSize)
                sHeight = showSource
                    ? cappedHeight(trimmedSource, attrs: sAttrs, width: contentRect.width, maxLines: maxSourceLines, fontSize: sourceSize)
                    : 0
                iterations += 1
            }

            let totalHeight = tHeight + (showSource ? sHeight + spacing : 0)
            var y = contentRect.minY + max(0, (contentRect.height - totalHeight) / 2)

            if showSource {
                (trimmedSource as NSString).draw(
                    with: CGRect(x: contentRect.minX, y: y, width: contentRect.width, height: sHeight),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: sAttrs,
                    context: nil
                )
                y += sHeight + spacing
            }

            (trimmedTranslation as NSString).draw(
                with: CGRect(x: contentRect.minX, y: y, width: contentRect.width, height: tHeight),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: tAttrs,
                context: nil
            )
        }
    }

    /// 空态：还没识别到屏幕文字时的占位引导。
    private func drawEmptyState(in rect: CGRect, colors: PipColors, size: CGSize) {
        let titleSize = max(15, size.height * 0.105)
        let subSize = max(10, size.height * 0.056)
        let titleAttrs = textAttributes(size: titleSize, weight: .semibold, color: colors.primaryText)
        let subAttrs = textAttributes(size: subSize, weight: .regular, color: colors.secondaryText)
        let title = "正在识别屏幕文字" as NSString
        let sub = "切换到要翻译的页面即可" as NSString
        let titleHeight = cappedHeight("正在识别屏幕文字", attrs: titleAttrs, width: rect.width, maxLines: 2, fontSize: titleSize)
        let subHeight = cappedHeight("切换到要翻译的页面即可", attrs: subAttrs, width: rect.width, maxLines: 2, fontSize: subSize)
        let spacing = max(6, size.height * 0.032)
        let total = titleHeight + spacing + subHeight
        var y = rect.minY + max(0, (rect.height - total) / 2)

        title.draw(
            with: CGRect(x: rect.minX, y: y, width: rect.width, height: titleHeight),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: titleAttrs,
            context: nil
        )
        y += titleHeight + spacing
        sub.draw(
            with: CGRect(x: rect.minX, y: y, width: rect.width, height: subHeight),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: subAttrs,
            context: nil
        )
    }

    private func textAttributes(size: CGFloat, weight: UIFont.Weight, color: UIColor) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        style.lineSpacing = max(1, size * 0.12)
        return [
            .font: UIFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: style
        ]
    }

    /// 测量文本在给定宽度下的高度，并限制最多 `maxLines` 行（超出由绘制时的 truncatesLastVisibleLine 截断）。
    private func cappedHeight(
        _ text: String,
        attrs: [NSAttributedString.Key: Any],
        width: CGFloat,
        maxLines: Int,
        fontSize: CGFloat
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let bounding = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs,
            context: nil
        )
        let lineHeight = (attrs[.font] as? UIFont)?.lineHeight ?? fontSize * 1.2
        let lineSpacing = max(1, fontSize * 0.12)
        return min(ceil(bounding.height), (lineHeight + lineSpacing) * CGFloat(maxLines))
    }

    private func colors(for theme: PipTheme) -> PipColors {
        switch theme {
        case .dark:
            return PipColors(
                backgroundTop: UIColor(red: 0.055, green: 0.07, blue: 0.105, alpha: 1),
                backgroundBottom: UIColor(red: 0.115, green: 0.135, blue: 0.19, alpha: 1),
                primaryText: .white,
                secondaryText: UIColor(white: 1, alpha: 0.58),
                accent: UIColor(red: 0.32, green: 0.56, blue: 1.0, alpha: 1)
            )
        case .light:
            return PipColors(
                backgroundTop: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1),
                backgroundBottom: UIColor(red: 0.93, green: 0.945, blue: 0.975, alpha: 1),
                primaryText: UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1),
                secondaryText: UIColor(red: 0.36, green: 0.39, blue: 0.45, alpha: 1),
                accent: UIColor(red: 0.31, green: 0.34, blue: 0.85, alpha: 1)
            )
        }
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

        // CGBitmapContext（y 向上）直接画 CGImage 即为正立：图像顶部落在内存高行，
        // 而 CVPixelBuffer 第 0 行就是顶部行，显示出来方向正确。
        // 之前额外做了 translate + scale(1, -1) 翻转，导致浮窗里文字整体上下颠倒。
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
