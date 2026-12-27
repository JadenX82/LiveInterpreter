import AVFoundation
import CoreMedia
import CoreVideo
import QuartzCore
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

    /// 译文基准字号相对浮窗高度的比例；原文按该字号 0.62 倍显示。
    var translationScale: CGFloat {
        switch self {
        case .small: return 0.079
        case .medium: return 0.095
        case .large: return 0.114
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
///
/// 版面为上下两个独立区域：上方原文、下方译文，各自是一个「最新在底部、旧句向上滚动」的
/// 自动滚动列表。滚动位置带缓动动画（由 SubtitlePipController 按帧驱动刷新）。
/// 仅由主线程（SubtitlePipController）调用。
final class SubtitlePipRenderer {

    /// 一帧浮窗的配色方案。
    private struct PipColors {
        let backgroundTop: UIColor
        let backgroundBottom: UIColor
        let primaryText: UIColor
        let secondaryText: UIColor
        let accent: UIColor
    }

    /// 窗格里的一条文本。
    private struct PaneEntry {
        let text: String
        let isLive: Bool
    }

    /// 单个滚动窗格的动画状态。
    private struct ScrollChannel {
        /// 当前帧实际使用的滚动量（内容向上滚动的像素数）。
        var offset: CGFloat = 0
        var animationFrom: CGFloat = 0
        var animationTo: CGFloat = 0
        var startTime: CFTimeInterval = 0
        var duration: CFTimeInterval = 0
        var isAnimating = false
        /// 上一帧内容总高度，用于检测新内容导致的增长量并平滑上滚。
        var lastContentHeight: CGFloat = 0
        /// 上一帧最新一条的文本 / 是否为实时行 / 条目数：用于判断「新句进入」并触发滑入动画。
        var lastNewestText: String = ""
        var lastNewestWasLive = false
        var lastEntryCount = 0
    }

    private var sourceScroll = ScrollChannel()
    private var translationScroll = ScrollChannel()
    private var hasRendered = false

    /// 最近一次渲染后是否还有未完成的滚动动画，控制器据此决定是否继续请求下一帧。
    private(set) var isAnimating = false

    /// 清空滚动状态（重新开始 / 停止画中画时调用）。
    func resetScroll() {
        sourceScroll = ScrollChannel()
        translationScroll = ScrollChannel()
        hasRendered = false
        isAnimating = false
    }

    /// 生成一帧字幕画面。
    /// - Parameters:
    ///   - lines: 已翻译完成的句子，按「旧 → 新」排列。
    ///   - liveSource: 正在识别（未定稿）的原文，追加为最新一条。
    ///   - liveTranslation: 实时原文对应的临时译文（未定稿），追加为译文区最新一条。
    ///   - appearance: 主题 / 字号 / 是否显示原文。
    ///   - size: 渲染像素尺寸（已是显示尺寸的若干倍，缩小显示后依然清晰）。
    ///   - pts: 该帧的展示时间戳，需单调递增。
    func makeFrame(
        lines: [PipSubtitleLine],
        liveSource: String,
        liveTranslation: String,
        appearance: PipAppearance,
        size: CGSize,
        pts: CMTime
    ) -> CMSampleBuffer? {
        guard size.width > 0, size.height > 0 else { return nil }
        guard let image = renderImage(
            lines: lines,
            liveSource: liveSource,
            liveTranslation: liveTranslation,
            appearance: appearance,
            size: size
        ),
        let pixelBuffer = makePixelBuffer(from: image, size: size)
        else { return nil }
        return makeSampleBuffer(from: pixelBuffer, pts: pts)
    }

    // MARK: - 绘制

    private func renderImage(
        lines: [PipSubtitleLine],
        liveSource: String,
        liveTranslation: String,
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

            // 全出血渐变背景：圆角由系统画中画容器裁切，这里不再画内圆角（避免「框套框」）。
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

            let insetX = max(20, size.width * 0.040)
            let insetY = max(14, size.height * 0.036)
            let contentRect = CGRect(
                x: insetX,
                y: insetY,
                width: size.width - insetX * 2,
                height: size.height - insetY * 2
            )

            let sourceEntries = makeEntries(history: lines.map(\.source), live: liveSource)
            let translationEntries = makeEntries(history: lines.map(\.translation), live: liveTranslation)

            // 空态：还没听到音频内容时的引导文案。
            guard !sourceEntries.isEmpty || !translationEntries.isEmpty else {
                sourceScroll = ScrollChannel()
                translationScroll = ScrollChannel()
                hasRendered = false
                isAnimating = false
                drawEmptyState(in: contentRect, colors: colors, size: size)
                return
            }

            let now = CACurrentMediaTime()
            isAnimating = false

            let baseTranslation = max(14, size.height * appearance.fontSize.translationScale)
            let baseSource = max(12, baseTranslation * 0.62)

            var sourceChannel = sourceScroll
            var translationChannel = translationScroll

            if appearance.showSource {
                // 上下分栏：原文区约占 39%，译文区约占 61%，中间细线分隔；两区各容纳约 4 条字幕。
                let gap = max(12, size.height * 0.020)
                let usableHeight = max(1, contentRect.height - gap)
                let sourceHeight = (usableHeight * 0.39).rounded()
                let sourceRect = CGRect(
                    x: contentRect.minX,
                    y: contentRect.minY,
                    width: contentRect.width,
                    height: sourceHeight
                )
                let translationRect = CGRect(
                    x: contentRect.minX,
                    y: sourceRect.maxY + gap,
                    width: contentRect.width,
                    height: usableHeight - sourceHeight
                )

                // 分栏分隔线（居中于两区之间的间隙）。
                let dividerHeight = max(1.5, size.height * 0.003)
                colors.secondaryText.withAlphaComponent(0.16).setFill()
                cg.fill(
                    CGRect(
                        x: contentRect.minX,
                        y: sourceRect.maxY + (gap - dividerHeight) / 2,
                        width: contentRect.width,
                        height: dividerHeight
                    )
                )

                drawPane(
                    entries: sourceEntries,
                    in: sourceRect,
                    baseFontSize: baseSource,
                    weight: .regular,
                    color: colors.secondaryText,
                    spacingRatio: 0.42,
                    channel: &sourceChannel,
                    now: now
                )
                drawPane(
                    entries: translationEntries,
                    in: translationRect,
                    baseFontSize: baseTranslation,
                    weight: .semibold,
                    color: colors.primaryText,
                    spacingRatio: 0.36,
                    channel: &translationChannel,
                    now: now
                )
            } else {
                // 不显示原文：译文占满整个内容区。
                sourceChannel = ScrollChannel()
                drawPane(
                    entries: translationEntries,
                    in: contentRect,
                    baseFontSize: baseTranslation,
                    weight: .semibold,
                    color: colors.primaryText,
                    spacingRatio: 0.36,
                    channel: &translationChannel,
                    now: now
                )
            }

            sourceScroll = sourceChannel
            translationScroll = translationChannel
            if sourceChannel.isAnimating || translationChannel.isAnimating {
                isAnimating = true
            }
            hasRendered = true
        }
    }

    // MARK: - 滚动窗格

    /// 在 `paneRect` 内绘制一个自动滚动窗格：最新一条贴在底部，旧内容向上滚出并被裁切。
    /// 内容不足一屏时底部对齐；超出后滚动量随新内容增加并带缓动追赶。
    private func drawPane(
        entries: [PaneEntry],
        in paneRect: CGRect,
        baseFontSize: CGFloat,
        weight: UIFont.Weight,
        color: UIColor,
        spacingRatio: CGFloat,
        channel: inout ScrollChannel,
        now: CFTimeInterval
    ) {
        guard !entries.isEmpty, paneRect.height > 1, paneRect.width > 1 else {
            channel = ScrollChannel()
            return
        }

        // 字号自适应：先确定最新一条的基准字号（若单独就放不下窗格，则逐步缩小直到能完整显示）；
        // 历史句在该基准上按「越旧越小、越近越大」逐级递减字号。
        var newestFontSize = baseFontSize
        var heights: [CGFloat] = []
        for _ in 0..<6 {
            heights = entries.enumerated().map { index, entry in
                let distance = entries.count - 1 - index
                let size = fontSizeForDistance(distance, newestFontSize: newestFontSize)
                return measureHeight(entry.text, fontSize: size, weight: weight, width: paneRect.width)
            }
            if let newestHeight = heights.last, newestHeight <= paneRect.height {
                break
            }
            newestFontSize *= 0.90
        }

        let count = entries.count
        let spacing = max(2, newestFontSize * spacingRatio)
        let contentHeight = heights.reduce(0, +) + spacing * CGFloat(max(0, count - 1))

        // 滚动动画状态机：
        // offset 表示「内容比贴底状态额外上移了多少」，稳态为 0（最新一条贴底）。
        // 内容变高时，先把整个新内容按上一帧的视觉位置显示（offset = 增长量），
        // 再缓动回 0，视觉上就是旧句平滑上滚、新句从底部滑入。
        let newestText = entries.last?.text ?? ""
        let newestIsLive = entries.last?.isLive ?? false

        if !hasRendered {
            channel.offset = 0
            channel.animationFrom = 0
            channel.animationTo = 0
            channel.isAnimating = false
        } else {
            let growth = contentHeight - channel.lastContentHeight
            let countChanged = count != channel.lastEntryCount
            // 实时行在同一句内逐字变长：不算新句，不触发整条滑入，避免持续抖动。
            let liveExtended = newestIsLive && channel.lastNewestWasLive
                && newestText.hasPrefix(channel.lastNewestText)
                && !countChanged
            let newestChanged = newestText != channel.lastNewestText || countChanged
            if newestChanged && !liveExtended {
                // 新句进入 / 窗格末尾条目切换：即使总高度近似不变（窗格固定显示 4 条），
                // 也按最新一条的高度从底部滑入，再缓动回贴底，保留平滑滚动观感。
                let slide = min(channel.offset + (heights.last ?? 0) + spacing, max(0, contentHeight - 1))
                channel.animationFrom = slide
                channel.animationTo = 0
                channel.startTime = now
                channel.duration = 0.24
                channel.isAnimating = true
            } else if growth > 0.5 {
                let start = min(channel.offset + growth, max(0, contentHeight - 1))
                channel.animationFrom = start
                channel.animationTo = 0
                channel.startTime = now
                channel.duration = 0.24
                channel.isAnimating = true
            } else if growth < -0.5 {
                // 内容变少（清空/替换为更短文本）：直接贴底，不做反向动画。
                channel.offset = 0
                channel.animationFrom = 0
                channel.animationTo = 0
                channel.isAnimating = false
            }
            if channel.isAnimating {
                let elapsed = now - channel.startTime
                let progress: CGFloat = channel.duration > 0
                    ? CGFloat(min(1, max(0, elapsed / channel.duration)))
                    : 1
                // ease-out cubic：起步快、收尾稳，滚动不生硬。
                let inverse = 1 - progress
                let eased = 1 - inverse * inverse * inverse
                channel.offset = channel.animationFrom + (channel.animationTo - channel.animationFrom) * eased
                if progress >= 1 {
                    channel.offset = 0
                    channel.isAnimating = false
                }
            } else {
                channel.offset = 0
            }
        }
        channel.lastContentHeight = contentHeight
        channel.lastNewestText = newestText
        channel.lastNewestWasLive = newestIsLive
        channel.lastEntryCount = count

        // 当前上下文处于 UIKit 绘制环境，直接使用 NSString.draw 即可。
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.clip(to: paneRect)

        var y = paneRect.maxY - contentHeight + channel.offset
        for index in 0..<count {
            let entry = entries[index]
            let height = heights[index]
            let distance = count - 1 - index
            let alpha: CGFloat
            if distance == 0 {
                // 最新一条；未定稿的实时行略淡，和已落定的字幕区分开。
                alpha = entry.isLive ? 0.88 : 1.0
            } else {
                alpha = max(0.28, 0.78 - 0.15 * CGFloat(distance - 1))
            }
            let drawRect = CGRect(x: paneRect.minX, y: y, width: paneRect.width, height: height)
            // 完全滚出窗格的条目直接跳过，减少无谓绘制。
            if y + height > paneRect.minY - 0.5, y < paneRect.maxY + 0.5 {
                let entryFontSize = fontSizeForDistance(distance, newestFontSize: newestFontSize)
                let attrs = textAttributes(
                    size: entryFontSize,
                    weight: weight,
                    color: color.withAlphaComponent(alpha)
                )
                (entry.text as NSString).draw(
                    with: drawRect,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: attrs,
                    context: nil
                )
            }
            y += height + spacing
        }

        context.restoreGState()
    }

    /// 历史句字号随「距最新一句的条数」递减：最新一句保持基准字号，越旧越小，但幅度平缓
    /// （每远一条约为上一档的 0.92 倍，最低 0.80 倍），避免历史句缩得过小。
    private func fontSizeForDistance(_ distance: Int, newestFontSize: CGFloat) -> CGFloat {
        let scale = max(0.80, pow(0.92, CGFloat(distance)))
        return newestFontSize * scale
    }

    /// 组装一个窗格的条目：历史文本 + 实时文本（若与最后一条相同则不重复）。
    private func makeEntries(history: [String], live: String) -> [PaneEntry] {
        var entries: [PaneEntry] = []
        for text in history {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            entries.append(PaneEntry(text: trimmed, isLive: false))
        }
        let liveTrimmed = live.trimmingCharacters(in: .whitespacesAndNewlines)
        if !liveTrimmed.isEmpty {
            if entries.last?.text != liveTrimmed {
                entries.append(PaneEntry(text: liveTrimmed, isLive: true))
            }
        }
        // 上下两个窗格各只显示最近 4 条字幕：更早的条目直接退出渲染，
        // 新句从底部进入、旧句向上移出，保证每窗稳定约 4 行。
        if entries.count > 4 {
            entries = Array(entries.suffix(4))
        }
        return entries
    }

    /// 测量文本在给定宽度下的完整高度（不截断行数，长句自动换行后由窗格滚动容纳）。
    private func measureHeight(_ text: String, fontSize: CGFloat, weight: UIFont.Weight, width: CGFloat) -> CGFloat {
        let attrs = textAttributes(size: fontSize, weight: weight, color: .white)
        let bounding = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs,
            context: nil
        )
        return ceil(bounding.height)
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
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = max(1, size * 0.12)
        return [
            .font: UIFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: style
        ]
    }

    /// 仅用于空态文案：测量高度并限制最多 `maxLines` 行。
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
