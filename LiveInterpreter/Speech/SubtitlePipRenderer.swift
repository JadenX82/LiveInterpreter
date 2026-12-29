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

    /// 译文基准字号相对浮窗高度的比例；原文按该字号 0.68 倍显示。
    var translationScale: CGFloat {
        switch self {
        case .small: return 0.094
        case .medium: return 0.113
        case .large: return 0.136
        }
    }
}

/// 画中画浮窗外观配置。
struct PipAppearance: Equatable {
    var theme: PipTheme = .dark
    var showSource: Bool = true
    var fontSize: PipFontSize = .medium
}

/// 浮窗里的一句字幕（原文 + 译文）。`id` 单调递增、创建后不变。
struct PipSubtitleLine: Equatable {
    let id: Int
    var source: String
    var translation: String
}

/// 把字幕行列表渲染成画中画视频帧（CMSampleBuffer）。
///
/// 版面为上下两个独立区域：上方原文、下方译文。每个区域是一个「从左上角开始、从左到右逐词出现、
/// 到右边缘自动换行」的连续文本流：文字未满屏时始终顶部对齐；写满可见行数（原文 3 行、译文 4 行）后，
/// 新文字继续追加在末尾，已有内容整体平滑上滚。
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

    /// 单个文本流窗格的动画 / 揭示状态。
    private struct ScrollChannel {
        /// 当前帧实际使用的滚动量（内容向上滚动的像素数）与滚动缓动参数。
        var offset: CGFloat = 0
        var targetOffset: CGFloat = 0
        var scrollFrom: CGFloat = 0
        var scrollStart: CFTimeInterval = 0
        var scrollDuration: CFTimeInterval = 0
        var isAnimating = false
        /// 上一帧完整文本与揭示进度。
        var flowText = ""
        var totalUnits = 0
        /// 尚未揭示的词数（可含小数）：新文字追加时累加，随时间按节拍递减到 0。
        var unrevealedUnits: CGFloat = 0
        var revealLastTick: CFTimeInterval = 0
        var revealIsRunning = false
    }

    /// 逐词漏出的基准间隔（每个词 / 中文字符）。
    private static let revealUnitInterval: CFTimeInterval = 0.10
    /// 一批新文字的总揭示时长上限与最短单步间隔：长句自动加快，避免一句要等两三秒才露完。
    private static let revealMaxDuration: CFTimeInterval = 1.1
    private static let revealMinUnitInterval: CFTimeInterval = 0.035
    /// 内容超出可见行数时，上滚缓动时长。
    private static let scrollAnimationDuration: CFTimeInterval = 0.22
    /// 译文字幕框显示行数、原文字幕框显示行数。
    private static let translationVisibleLines = 4
    private static let sourceVisibleLines = 3
    /// 扣除行高安全系数后，仍保证 N 行完整放得下。
    private static let textBlockSafety: CGFloat = 1.05

    private var sourceScroll = ScrollChannel()
    private var translationScroll = ScrollChannel()
    private var hasRendered = false

    /// 最近一次渲染后是否还有未完成的动画（逐词揭示或上滚），控制器据此决定是否继续请求下一帧。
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
    ///   - liveSource: 正在识别（未定稿）的原文，追加在原文流末尾。
    ///   - liveTranslation: 实时原文对应的临时译文（未定稿），追加在译文流末尾。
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

            let sourceText = flowText(history: lines, live: liveSource) { $0.source }
            let translationText = flowText(history: lines, live: liveTranslation) { $0.translation }

            // 空态：还没听到音频内容时的引导文案。
            guard !sourceText.isEmpty || !translationText.isEmpty else {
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
            let baseSource = max(12, baseTranslation * 0.68)

            var sourceChannel = sourceScroll
            var translationChannel = translationScroll

            if appearance.showSource {
                // 上下分栏：原文区约占 34%（3 行），译文区约占 66%（4 行），中间细线分隔。
                let gap = max(12, size.height * 0.020)
                let usableHeight = max(1, contentRect.height - gap)
                let sourceHeight = (usableHeight * 0.34).rounded()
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
                    text: sourceText,
                    in: sourceRect,
                    baseFontSize: baseSource,
                    weight: .regular,
                    color: colors.secondaryText,
                    visibleLines: Self.sourceVisibleLines,
                    channel: &sourceChannel,
                    now: now
                )
                drawPane(
                    text: translationText,
                    in: translationRect,
                    baseFontSize: baseTranslation,
                    weight: .semibold,
                    color: colors.primaryText,
                    visibleLines: Self.translationVisibleLines,
                    channel: &translationChannel,
                    now: now
                )
            } else {
                // 不显示原文：译文占满整个内容区。
                sourceChannel = ScrollChannel()
                drawPane(
                    text: translationText,
                    in: contentRect,
                    baseFontSize: baseTranslation,
                    weight: .semibold,
                    color: colors.primaryText,
                    visibleLines: Self.translationVisibleLines,
                    channel: &translationChannel,
                    now: now
                )
            }

            sourceScroll = sourceChannel
            translationScroll = translationChannel
            if sourceChannel.isAnimating || translationChannel.isAnimating
                || sourceChannel.revealIsRunning || translationChannel.revealIsRunning {
                isAnimating = true
            }
            hasRendered = true
        }
    }

    // MARK: - 连续文本流窗格

    /// 在 `paneRect` 内绘制一个连续文本流窗格：文字从左上角开始左对齐排布、到右边缘自动换行，
    /// 逐词从左到右露出；写满 `visibleLines` 行后整体平滑上滚，只显示最新的若干整行。
    private func drawPane(
        text: String,
        in paneRect: CGRect,
        baseFontSize: CGFloat,
        weight: UIFont.Weight,
        color: UIColor,
        visibleLines: Int,
        channel: inout ScrollChannel,
        now: CFTimeInterval
    ) {
        guard paneRect.height > 1, paneRect.width > 1, !text.isEmpty else {
            channel = ScrollChannel()
            return
        }

        let fontSize = fittedFontSize(
            base: baseFontSize,
            weight: weight,
            maxLines: visibleLines,
            paneHeight: paneRect.height
        )
        let attrs = textAttributes(size: fontSize, weight: weight, color: color)
        let nsText = text as NSString
        let unitEnds = Self.revealUnitEnds(in: text)
        let totalUnits = unitEnds.count

        // ---- 揭示进度（按词 / 字计数，从文本末尾往前统计）----
        // 用「尚未揭示的词数」而不是「已揭示词数」，这样历史句被控制器裁掉开头时，
        // 已显示内容与进度都不会错位。
        let trimmedPrefix = totalUnits < channel.totalUnits
        if channel.flowText != text {
            let wasIdle = channel.unrevealedUnits <= 0
            if channel.totalUnits == 0, totalUnits > 0 {
                // 首次出现文字：立即露出第一个词。
                channel.unrevealedUnits = CGFloat(totalUnits - 1)
                channel.revealLastTick = now
            } else if totalUnits > channel.totalUnits {
                channel.unrevealedUnits += CGFloat(totalUnits - channel.totalUnits)
            } else if totalUnits == 0 {
                channel.unrevealedUnits = 0
            } else {
                channel.unrevealedUnits = min(channel.unrevealedUnits, CGFloat(totalUnits))
            }
            if wasIdle, channel.unrevealedUnits > 0 {
                channel.revealLastTick = now
            }
            channel.flowText = text
            channel.totalUnits = totalUnits
        }
        if channel.revealLastTick == 0 { channel.revealLastTick = now }
        if channel.unrevealedUnits > 0 {
            let delta = max(0, now - channel.revealLastTick)
            let remaining = max(1, Int(ceil(channel.unrevealedUnits)))
            let interval = Self.revealInterval(forUnitCount: remaining)
            channel.unrevealedUnits = max(0, channel.unrevealedUnits - delta / interval)
        }
        channel.revealLastTick = now
        channel.revealIsRunning = channel.unrevealedUnits > 0

        // ---- 当前帧已揭示到第几个字符 ----
        let shownUnits: Int
        if channel.unrevealedUnits <= 0 || totalUnits == 0 {
            shownUnits = totalUnits
        } else {
            shownUnits = max(0, totalUnits - Int(ceil(channel.unrevealedUnits)))
        }
        let revealLength: Int = shownUnits >= totalUnits
            ? nsText.length
            : (shownUnits > 0 ? unitEnds[shownUnits - 1] : 0)

        guard revealLength > 0 else {
            channel.offset = 0
            channel.targetOffset = 0
            channel.isAnimating = false
            return
        }

        // ---- 用 TextKit 排版整段文本，再按前缀绘制已揭示的字形 ----
        let storage = NSTextStorage(
            attributedString: NSAttributedString(string: text, attributes: attrs)
        )
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(
            size: CGSize(width: paneRect.width, height: .greatestFiniteMagnitude)
        )
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else { return }

        let revealedGlyphs: Int
        if revealLength >= nsText.length {
            revealedGlyphs = glyphCount
        } else {
            revealedGlyphs = min(glyphCount, layoutManager.glyphIndexForCharacter(at: revealLength))
        }
        guard revealedGlyphs > 0 else { return }

        // 已揭示内容占用的总高度：最后一行字形所在行的下边缘。
        let lastLineRect = layoutManager.lineFragmentUsedRect(
            forGlyphAt: revealedGlyphs - 1,
            effectiveRange: nil
        )
        let contentBottom = lastLineRect.maxY

        // ---- 滚动：内容超出可见高度才向上滚，且平滑缓动 ----
        let target = max(0, contentBottom - paneRect.height)
        if trimmedPrefix {
            // 旧句从开头裁掉时内容整体前移，直接对齐避免回弹抖动。
            channel.offset = target
            channel.targetOffset = target
            channel.isAnimating = false
        } else {
            if abs(target - channel.targetOffset) > 0.5 {
                channel.scrollFrom = channel.offset
                channel.targetOffset = target
                channel.scrollStart = now
                channel.scrollDuration = Self.scrollAnimationDuration
                channel.isAnimating = true
            }
            if channel.isAnimating {
                let elapsed = now - channel.scrollStart
                let progress: CGFloat = channel.scrollDuration > 0
                    ? CGFloat(min(1, max(0, elapsed / channel.scrollDuration)))
                    : 1
                // ease-out cubic：起步快、收尾稳。
                let inverse = 1 - progress
                let eased = 1 - inverse * inverse * inverse
                channel.offset = channel.scrollFrom
                    + (channel.targetOffset - channel.scrollFrom) * eased
                if progress >= 1 {
                    channel.offset = channel.targetOffset
                    channel.isAnimating = false
                }
            } else if abs(channel.offset - target) > 0.5 {
                channel.targetOffset = target
                channel.offset = target
            }
        }

        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.clip(to: paneRect)
        layoutManager.drawGlyphs(
            forGlyphRange: NSRange(location: 0, length: revealedGlyphs),
            at: CGPoint(x: paneRect.minX, y: paneRect.minY - channel.offset)
        )
        context.restoreGState()
    }

    /// 字号自适应：保证 `maxLines` 行完整放进 `paneHeight`，从基准字号起只缩不放。
    private func fittedFontSize(
        base: CGFloat,
        weight: UIFont.Weight,
        maxLines: Int,
        paneHeight: CGFloat
    ) -> CGFloat {
        var size = base
        var attempts = 0
        while attempts < 40 {
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            let spacing = max(1, size * 0.12)
            let block = font.lineHeight * CGFloat(maxLines) + spacing * CGFloat(maxLines - 1)
            if block * Self.textBlockSafety <= paneHeight { break }
            size *= 0.97
            attempts += 1
        }
        return size
    }

    /// 组装一个窗格的连续文本流：历史句 + 实时行，句与句之间不强制换行，仅按语言习惯拼接
    /// （拉丁文字之间补一个空格，中文 / 中日韩之间直接相连）。
    private func flowText(
        history: [PipSubtitleLine],
        live: String,
        pick: (PipSubtitleLine) -> String
    ) -> String {
        var parts: [String] = []
        for line in history {
            let text = pick(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.append(text) }
        }
        var liveText = live.trimmingCharacters(in: .whitespacesAndNewlines)
        if !liveText.isEmpty, let last = parts.last {
            if Self.isEcho(liveText, of: last) {
                liveText = ""
            } else if liveText.lowercased().hasPrefix(last.lowercased()) {
                liveText = String(liveText.dropFirst(last.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if !liveText.isEmpty { parts.append(liveText) }
        return Self.joinedFlow(parts)
    }

    private static func joinedFlow(_ parts: [String]) -> String {
        var result = ""
        for part in parts where !part.isEmpty {
            if result.isEmpty {
                result = part
                continue
            }
            if let left = result.last, let right = part.first, needsSpace(between: left, and: right) {
                result += " "
            }
            result += part
        }
        return result
    }

    private static func needsSpace(between left: Character, and right: Character) -> Bool {
        if left.isWhitespace || right.isWhitespace { return false }
        if isCJKCharacter(left) || isCJKCharacter(right) { return false }
        // 右侧以标点开头（引号、括号等）时不额外加空格。
        if let scalar = right.unicodeScalars.first,
           CharacterSet.punctuationCharacters.contains(scalar) {
            return false
        }
        return true
    }

    /// `live` 是否是 `previous` 的回声：忽略空白、标点与大小写后，live 被 previous 包含
    /// （相等，或只是定稿句被截断的前半段）。live 比 previous 更长（真的说出了新内容）不算回声。
    private static func isEcho(_ live: String, of previous: String) -> Bool {
        let a = live.lowercased().filter { $0.isLetter || $0.isNumber }
        let b = previous.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !a.isEmpty, !b.isEmpty else { return false }
        return b.contains(a)
    }

    // MARK: - 逐词漏出

    /// 逐词漏出的单步间隔：默认 `revealUnitInterval`；待揭示词数多时按总时长上限加快，
    /// 但不低于 `revealMinUnitInterval`，避免一批文字等待过久。
    private static func revealInterval(forUnitCount count: Int) -> CFTimeInterval {
        let remaining = max(1, count)
        let paced = revealMaxDuration / CFTimeInterval(remaining)
        return min(revealUnitInterval, max(revealMinUnitInterval, paced))
    }

    /// 把文本切成揭示单元：拉丁文字按词（连续字母 / 数字），中日韩文字按字，
    /// 空白与标点并入前一单元；返回每个单元结束时在 UTF-16 中的位置（前缀长度）。
    private static func revealUnitEnds(in text: String) -> [Int] {
        var ends: [Int] = []
        var offset = 0
        var inWord = false
        for character in text {
            offset += character.utf16.count
            if character.isWhitespace || character.isNewline {
                if !ends.isEmpty { ends[ends.count - 1] = offset }
                inWord = false
                continue
            }
            if isCJKCharacter(character) {
                ends.append(offset)
                inWord = false
                continue
            }
            if character.isLetter || character.isNumber {
                if inWord, !ends.isEmpty {
                    ends[ends.count - 1] = offset
                } else {
                    ends.append(offset)
                    inWord = true
                }
                continue
            }
            // 标点 / 符号：并入前一个单元，避免标点单独跳出。
            if !ends.isEmpty {
                ends[ends.count - 1] = offset
            } else {
                ends.append(offset)
            }
            inWord = false
        }
        return ends
    }

    private static func isCJKCharacter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
    }

    /// 空态：还没听到音频内容时的占位引导。
    private func drawEmptyState(in rect: CGRect, colors: PipColors, size: CGSize) {
        let titleSize = max(15, size.height * 0.105)
        let subSize = max(10, size.height * 0.056)
        let titleAttrs = textAttributes(size: titleSize, weight: .semibold, color: colors.primaryText, alignment: .center)
        let subAttrs = textAttributes(size: subSize, weight: .regular, color: colors.secondaryText, alignment: .center)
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

    private func textAttributes(
        size: CGFloat,
        weight: UIFont.Weight,
        color: UIColor,
        alignment: NSTextAlignment = .left
    ) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        // 字幕统一左对齐：原文与译文都从左上角逐词流出；空态文案仍居中。
        style.alignment = alignment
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
