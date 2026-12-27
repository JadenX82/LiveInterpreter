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

    /// 最新一句译文相对浮窗高度的比例（历史句按 0.78 倍缩小，逐句向上滚动）。
    /// 相比之前调小，保证浮窗里能同时容纳多句、而不是一句就占满。
    var translationScale: CGFloat {
        switch self {
        case .small: return 0.074
        case .medium: return 0.090
        case .large: return 0.110
        }
    }
}

/// 画中画浮窗外观配置。
struct PipAppearance: Equatable {
    var theme: PipTheme = .dark
    var showSource: Bool = true
    var fontSize: PipFontSize = .medium
}

/// 浮窗里的一句字幕（原文 + 译文）。
struct PipSubtitleLine: Equatable {
    var source: String
    var translation: String
}

/// 把字幕行列表渲染成画中画视频帧（CMSampleBuffer）。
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

    /// 排版后的一个字幕块（原文在上、译文在下）。
    private struct Block {
        var source: String
        var translation: String
        var sourceAttrs: [NSAttributedString.Key: Any]
        var translationAttrs: [NSAttributedString.Key: Any]
        var sourceHeight: CGFloat
        var translationHeight: CGFloat
        var gap: CGFloat
        var spacing: CGFloat
        var height: CGFloat
        var showSource: Bool
        var showTranslation: Bool
    }

    /// 生成一帧字幕画面。
    /// - Parameters:
    ///   - lines: 已翻译完成的句子，按「旧 → 新」排列；最底部最新一句字号最大，旧句依次缩小、变淡、向上滚动。
    ///   - liveSource: 正在识别（未定稿）的原文，显示在列表最底部。
    ///   - appearance: 主题 / 字号 / 是否显示原文。
    ///   - size: 渲染像素尺寸（已是显示尺寸的若干倍，缩小显示后依然清晰）。
    ///   - pts: 该帧的展示时间戳，需单调递增。
    func makeFrame(
        lines: [PipSubtitleLine],
        liveSource: String,
        appearance: PipAppearance,
        size: CGSize,
        pts: CMTime
    ) -> CMSampleBuffer? {
        guard size.width > 0, size.height > 0 else { return nil }
        guard let image = renderImage(lines: lines, liveSource: liveSource, appearance: appearance, size: size),
              let pixelBuffer = makePixelBuffer(from: image, size: size)
        else { return nil }
        return makeSampleBuffer(from: pixelBuffer, pts: pts)
    }

    // MARK: - 绘制

    private func renderImage(
        lines: [PipSubtitleLine],
        liveSource: String,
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

            // 顶部状态条：只保留左侧圆点 +「实时翻译」，右上角不再显示状态文字。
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
            ("实时翻译" as NSString).draw(
                at: CGPoint(x: dotRect.maxX + 5, y: headerY),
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

            // 组装要显示的条目：已完成句子（旧 → 新）+ 正在识别的原文。
            var items = lines
            let live = liveSource.trimmingCharacters(in: .whitespacesAndNewlines)
            if !live.isEmpty {
                if items.last?.source == live {
                    // 正在识别的原文与最后一句相同，不重复显示。
                } else {
                    items.append(PipSubtitleLine(source: live, translation: ""))
                }
            }
            items = items.filter {
                !$0.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !$0.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }

            // 空态：还没听到音频内容时的引导文案。
            guard !items.isEmpty else {
                drawEmptyState(in: contentRect, colors: colors, size: size)
                return
            }

            // 基准字号：正常情况下取外观设置；若最新一句单独就放不下，逐步缩小直到放下。
            var base = max(10, size.height * appearance.fontSize.translationScale)
            var blocks: [Block] = []
            for _ in 0..<5 {
                blocks = layoutBlocks(
                    items: items,
                    base: base,
                    appearance: appearance,
                    colors: colors,
                    width: contentRect.width,
                    maxHeight: contentRect.height
                )
                if !blocks.isEmpty { break }
                base *= 0.88
            }
            guard !blocks.isEmpty else { return }

            let totalHeight = blocks.reduce(0) { $0 + $1.height }
                + blocks.dropLast().reduce(0) { $0 + $1.spacing }
            var y = contentRect.minY + max(0, (contentRect.height - totalHeight) / 2)

            for (index, block) in blocks.enumerated() {
                if block.showSource {
                    (block.source as NSString).draw(
                        with: CGRect(x: contentRect.minX, y: y, width: contentRect.width, height: block.sourceHeight),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                        attributes: block.sourceAttrs,
                        context: nil
                    )
                    y += block.sourceHeight + block.gap
                }
                if block.showTranslation {
                    (block.translation as NSString).draw(
                        with: CGRect(x: contentRect.minX, y: y, width: contentRect.width, height: block.translationHeight),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                        attributes: block.translationAttrs,
                        context: nil
                    )
                    y += block.translationHeight
                }
                if index < blocks.count - 1 {
                    y += block.spacing
                }
            }
        }
    }

    // MARK: - 多句排版（逐句向上滚动）

    /// 从最新一句往回排版：最新句用基准字号，旧句缩小并变淡；放不下更旧的句子就停止。
    /// 返回「旧 → 新」（从上到下）的块列表。
    private func layoutBlocks(
        items: [PipSubtitleLine],
        base: CGFloat,
        appearance: PipAppearance,
        colors: PipColors,
        width: CGFloat,
        maxHeight: CGFloat
    ) -> [Block] {
        guard !items.isEmpty else { return [] }
        let newestIndex = items.count - 1
        var blocksNewestFirst: [Block] = []
        var usedHeight: CGFloat = 0

        for index in stride(from: newestIndex, through: 0, by: -1) {
            let item = items[index]
            let isNewest = index == newestIndex
            let distance = newestIndex - index

            // 历史句依次缩小、变淡；最新句保持完整亮度。
            let scale: CGFloat = isNewest ? 1.0 : 0.78
            let alpha: CGFloat = isNewest ? 1.0 : max(0.40, 0.74 - 0.10 * CGFloat(max(0, distance - 1)))

            let translationSize = base * scale
            let sourceSize = translationSize * 0.56
            let source = item.source.trimmingCharacters(in: .whitespacesAndNewlines)
            let translation = item.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            let showSource = appearance.showSource && !source.isEmpty
            let showTranslation = !translation.isEmpty
            guard showSource || showTranslation else { continue }

            let translationAttrs = textAttributes(
                size: translationSize,
                weight: .semibold,
                color: colors.primaryText.withAlphaComponent(alpha)
            )
            let sourceAttrs = textAttributes(
                size: sourceSize,
                weight: .regular,
                color: colors.secondaryText.withAlphaComponent(alpha)
            )

            // 最新句可换两行，历史句压成一行，像字幕列表一样逐句堆叠。
            let translationLines = isNewest ? 2 : 1
            let sourceLines = 1
            let translationHeight = showTranslation
                ? cappedHeight(translation, attrs: translationAttrs, width: width, maxLines: translationLines, fontSize: translationSize)
                : 0
            let sourceHeight = showSource
                ? cappedHeight(source, attrs: sourceAttrs, width: width, maxLines: sourceLines, fontSize: sourceSize)
                : 0
            let gap = (showSource && showTranslation) ? max(2, sourceSize * 0.36) : 0
            let blockHeight = sourceHeight + translationHeight + gap
            let spacing = isNewest ? max(6, base * 0.42) : max(4, base * 0.26)

            // 最底部的最新一句必须能放下；更旧的句子放不下就丢弃。
            let needed = blocksNewestFirst.isEmpty ? blockHeight : blockHeight + spacing
            if usedHeight + needed > maxHeight {
                if blocksNewestFirst.isEmpty {
                    return []
                }
                break
            }

            blocksNewestFirst.append(
                Block(
                    source: source,
                    translation: translation,
                    sourceAttrs: sourceAttrs,
                    translationAttrs: translationAttrs,
                    sourceHeight: sourceHeight,
                    translationHeight: translationHeight,
                    gap: gap,
                    spacing: spacing,
                    height: blockHeight,
                    showSource: showSource,
                    showTranslation: showTranslation
                )
            )
            usedHeight += needed
        }

        return blocksNewestFirst.reversed()
    }

    /// 空态：还没听到音频内容时的占位引导。
    private func drawEmptyState(in rect: CGRect, colors: PipColors, size: CGSize) {
        let titleSize = max(15, size.height * 0.105)
        let subSize = max(10, size.height * 0.056)
        let titleAttrs = textAttributes(size: titleSize, weight: .semibold, color: colors.primaryText)
        let subAttrs = textAttributes(size: subSize, weight: .regular, color: colors.secondaryText)
        let title = "正在聆听音频" as NSString
        let sub = "播放视频 / 播客 / 直播即可" as NSString
        let titleHeight = cappedHeight("正在聆听音频", attrs: titleAttrs, width: rect.width, maxLines: 2, fontSize: titleSize)
        let subHeight = cappedHeight("播放视频 / 播客 / 直播即可", attrs: subAttrs, width: rect.width, maxLines: 2, fontSize: subSize)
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
