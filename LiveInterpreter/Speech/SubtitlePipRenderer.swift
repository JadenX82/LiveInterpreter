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

/// 浮窗里的一句字幕（原文 + 译文）。`id` 单调递增、创建后不变，用于识别同一句在实时行与定稿行之间的衔接。
struct PipSubtitleLine: Equatable {
    let id: Int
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

    /// 窗格里的一条文本（一句字幕）。
    private struct PaneEntry {
        /// 稳定标识：历史句用「行 id + 句序号」，实时行用「live + 句序号」，
        /// 用于区分「真的来了新句」与「同一句的实时文本被改写」。
        let key: String
        let text: String
        let isLive: Bool
        /// 是否为一段的起始句：绘制时在它前面多留一点空隙，形成分段效果。
        let startsParagraph: Bool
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
        /// 上一帧最新一条的文本 / 标识 / 是否为实时行 / 条目数：用于判断「新句进入」并触发滑入动画。
        var lastNewestText: String = ""
        var lastNewestKey: String = ""
        var lastNewestWasLive = false
        var lastEntryCount = 0
        /// 字号平滑过渡状态：目标字号变化时缓动过去，避免整窗字号瞬间跳变。
        var currentFontSize: CGFloat = 0
        var fontSizeAnimationFrom: CGFloat = 0
        var fontSizeAnimationTo: CGFloat = 0
        var fontSizeAnimationStart: CFTimeInterval = 0
        var fontSizeAnimationDuration: CFTimeInterval = 0
        var isFontSizeAnimating = false
        /// 最新一条「逐词漏出」状态：按词（中文按字）从左向右逐个露出，旧句保持完整。
        /// `revealProgress` 为已揭示的词数（可含小数，随时间推进）；`revealUnitEnds` 为每个词
        /// 结束时在 UTF-16 中的位置，用于裁切出已揭示前缀而不改变整句换行排版。
        var revealText: String = ""
        var revealUnitEnds: [Int] = []
        var revealProgress: CGFloat = 0
        var revealLastTick: CFTimeInterval = 0
        var revealIsRunning = false
    }

    /// 逐词漏出的节拍：每个词（中文每字）间隔。
    private static let revealUnitInterval: CFTimeInterval = 0.10
    /// 段落间距相对字号的额外增量比例。
    private static let paragraphExtraRatio: CGFloat = 0.22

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

            let sourceEntries = makeEntries(history: lines, live: liveSource)
            let translationEntries = makeEntries(history: lines, live: liveTranslation)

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
            let baseSource = max(12, baseTranslation * 0.68)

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
            if sourceChannel.isAnimating || translationChannel.isAnimating
                || sourceChannel.isFontSizeAnimating || translationChannel.isFontSizeAnimating
                || sourceChannel.revealIsRunning || translationChannel.revealIsRunning {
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

        let count = entries.count

        // 目标基准字号：按「已定稿字幕占用的总高度」自适应缩小（三行放不下时逐级缩）；
        // 实时行不参与判定，避免逐字增长时整窗字号每帧跟着缩放。
        var targetFontSize = baseFontSize
        let fitCount = entries.lastIndex(where: { !$0.isLive }).map { $0 + 1 } ?? 0
        if fitCount > 0 {
            for _ in 0..<8 {
                var total: CGFloat = 0
                for index in 0..<fitCount {
                    let distance = count - 1 - index
                    let probeSize = fontSizeForDistance(distance, newestFontSize: targetFontSize)
                    total += measureHeight(
                        entries[index].text,
                        fontSize: probeSize,
                        weight: weight,
                        width: paneRect.width
                    )
                    if index > 0 {
                        total += max(2, targetFontSize * spacingRatio)
                        if entries[index].startsParagraph {
                            total += max(4, targetFontSize * Self.paragraphExtraRatio)
                        }
                    }
                }
                if total <= paneRect.height { break }
                targetFontSize *= 0.95
            }
        }

        // 字号平滑过渡：目标字号变化时用 0.22s ease-out 缓动过去，不再瞬间跳字号。
        if channel.currentFontSize <= 0 {
            channel.currentFontSize = targetFontSize
        }
        if channel.isFontSizeAnimating {
            if abs(channel.fontSizeAnimationTo - targetFontSize) > 0.25 {
                channel.fontSizeAnimationFrom = channel.currentFontSize
                channel.fontSizeAnimationTo = targetFontSize
                channel.fontSizeAnimationStart = now
            }
        } else if abs(channel.currentFontSize - targetFontSize) > 0.25 {
            channel.fontSizeAnimationFrom = channel.currentFontSize
            channel.fontSizeAnimationTo = targetFontSize
            channel.fontSizeAnimationStart = now
            channel.fontSizeAnimationDuration = 0.22
            channel.isFontSizeAnimating = true
        }
        if channel.isFontSizeAnimating {
            let elapsed = now - channel.fontSizeAnimationStart
            let progress: CGFloat = channel.fontSizeAnimationDuration > 0
                ? CGFloat(min(1, max(0, elapsed / channel.fontSizeAnimationDuration)))
                : 1
            let inverse = 1 - progress
            let eased = 1 - inverse * inverse * inverse
            channel.currentFontSize = channel.fontSizeAnimationFrom
                + (channel.fontSizeAnimationTo - channel.fontSizeAnimationFrom) * eased
            if progress >= 1 {
                channel.currentFontSize = channel.fontSizeAnimationTo
                channel.isFontSizeAnimating = false
            }
        }

        let newestFontSize = channel.currentFontSize
        let heights = entries.enumerated().map { index, entry in
            let distance = count - 1 - index
            let size = fontSizeForDistance(distance, newestFontSize: newestFontSize)
            return measureHeight(entry.text, fontSize: size, weight: weight, width: paneRect.width)
        }
        let spacing = max(2, newestFontSize * spacingRatio)
        // 段落间距：不同段落（定稿段 / 实时段）之间多留一点空隙，段落内的句子保持紧凑。
        let paragraphExtra = max(4, newestFontSize * Self.paragraphExtraRatio)
        let gaps: [CGFloat] = (0..<count).map { index in
            guard index > 0 else { return 0 }
            return spacing + (entries[index].startsParagraph ? paragraphExtra : 0)
        }
        let contentHeight = heights.reduce(0, +) + gaps.reduce(0, +)

        // 滚动动画：
        // - 只在「新句开始」时播一次滑入（末尾从定稿切换为新的实时行，或直接上来新定稿句）；
        // - 实时行逐字增长/修订时直接贴底跟随，不重复启动动画，避免画面一跳一跳。
        let newestText = entries.last?.text ?? ""
        let newestKey = entries.last?.key ?? ""
        let newestIsLive = entries.last?.isLive ?? false
        if !hasRendered {
            channel.offset = 0
            channel.animationFrom = 0
            channel.animationTo = 0
            channel.isAnimating = false
        } else {
            // 只有「真的来了新的一条」才触发上滚滑入：同一句的实时改写 / 临时译文重译
            // 条目标识不变，不再反复触发下滑再上滑，避免中文新句漏出过程中上下跳。
            let continuedFromLive = channel.lastNewestWasLive && !newestIsLive
            let newLineStarted = !continuedFromLive
                && newestKey != channel.lastNewestKey
                && newestText != channel.lastNewestText
            if newLineStarted, !channel.isAnimating, count > 1 {
                let slide = min((heights.last ?? 0) + (gaps.last ?? spacing), max(0, contentHeight - 1))
                channel.animationFrom = slide
                channel.animationTo = 0
                channel.startTime = now
                channel.duration = 0.24
                channel.isAnimating = true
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
        // 逐词漏出：只对最新一条生效（中文按字、拉丁文字按词），从左向右逐个露出；
        // 旧句保持完整，随新句上滚。实时行改写 / 实时行定稿时沿用同一揭示进度，避免整句重头闪现。
        let revealUnitEnds = Self.revealUnitEnds(in: newestText)
        let totalUnits = revealUnitEnds.count
        let continuesReveal: Bool = {
            guard totalUnits > 0, !channel.revealText.isEmpty else { return false }
            if newestText == channel.revealText { return true }
            if newestKey == channel.lastNewestKey { return true }
            if newestText.hasPrefix(channel.revealText) || channel.revealText.hasPrefix(newestText) { return true }
            // 实时行定稿：同一条字幕从实时行转为历史句，沿用原揭示进度。
            return channel.lastNewestWasLive && !newestIsLive
        }()
        if !continuesReveal {
            // 新句：立即露出第一个词，后续按节拍逐词出现。
            channel.revealProgress = totalUnits > 0 ? 1 : 0
            channel.revealIsRunning = totalUnits > 1
        } else if channel.revealIsRunning {
            if newestText != channel.revealText {
                // 文本有增改：已揭示的词数保持，剩余新词继续逐个露出。
                channel.revealProgress = min(CGFloat(totalUnits), max(1, channel.revealProgress))
            } else {
                let delta = max(0, now - channel.revealLastTick)
                channel.revealProgress += delta / Self.revealUnitInterval
            }
            if channel.revealProgress > CGFloat(totalUnits) {
                channel.revealProgress = CGFloat(totalUnits)
            }
            channel.revealIsRunning = channel.revealProgress < CGFloat(totalUnits)
        } else {
            // 已全部揭示过：同一文本保持全显；文本变长时从新增的词继续逐个露出。
            let shownBefore = Int(channel.revealProgress.rounded(.down))
            if totalUnits > shownBefore {
                channel.revealProgress = CGFloat(max(1, shownBefore))
                channel.revealIsRunning = true
            } else {
                channel.revealProgress = CGFloat(totalUnits)
                channel.revealIsRunning = false
            }
        }
        channel.revealText = newestText
        channel.revealUnitEnds = revealUnitEnds
        channel.revealLastTick = now

        // 当前帧最新一条需要露出的 UTF-16 前缀长度；nil 表示整条完整显示。
        let newestRevealLength: Int?
        if totalUnits > 0, channel.revealProgress < CGFloat(totalUnits) {
            let shown = min(totalUnits, max(1, Int(channel.revealProgress.rounded(.down))))
            newestRevealLength = revealUnitEnds[shown - 1]
        } else {
            newestRevealLength = nil
        }

        channel.lastContentHeight = contentHeight
        channel.lastNewestText = newestText
        channel.lastNewestKey = newestKey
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
            y += gaps[index]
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
                drawEntry(
                    entry.text,
                    in: drawRect,
                    fontSize: entryFontSize,
                    weight: weight,
                    color: color.withAlphaComponent(alpha),
                    revealLength: distance == 0 ? newestRevealLength : nil,
                    context: context
                )
            }
            y += height
        }

        context.restoreGState()
    }

    // MARK: - 逐词漏出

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

    /// 绘制一条字幕。完整显示沿用 NSString.draw；逐词漏出时先用完整文本排版，
    /// 再按已揭示前缀裁切绘制，换行位置与整句排版一致，不会逐词重排跳动。
    private func drawEntry(
        _ text: String,
        in rect: CGRect,
        fontSize: CGFloat,
        weight: UIFont.Weight,
        color: UIColor,
        revealLength: Int?,
        context: CGContext
    ) {
        let attrs = textAttributes(size: fontSize, weight: weight, color: color)
        let nsText = text as NSString
        if let revealLength, revealLength > 0, revealLength < nsText.length {
            drawRevealedEntry(nsText, revealLength: revealLength, in: rect, attributes: attrs, context: context)
            return
        }
        nsText.draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs,
            context: nil
        )
    }

    /// 裁切绘制 `revealLength` 之前的前缀内容：完整显示已揭示的整行，当前行只露到已揭示字形。
    private func drawRevealedEntry(
        _ text: NSString,
        revealLength: Int,
        in rect: CGRect,
        attributes: [NSAttributedString.Key: Any],
        context: CGContext
    ) {
        guard rect.width > 1, rect.height > 1 else { return }
        let storage = NSTextStorage(
            attributedString: NSAttributedString(string: text as String, attributes: attributes)
        )
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: rect.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else { return }
        let charIndex = min(max(0, revealLength), text.length - 1)
        let revealGlyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)

        var clipRects: [CGRect] = []
        var cursor = 0
        while cursor < glyphCount {
            var lineGlyphRange = NSRange(location: 0, length: 0)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: cursor, effectiveRange: &lineGlyphRange)
            let lineEnd = NSMaxRange(lineGlyphRange)
            if revealGlyphIndex >= lineEnd {
                clipRects.append(CGRect(
                    x: rect.minX + fragment.minX,
                    y: rect.minY + fragment.minY,
                    width: fragment.width,
                    height: fragment.height
                ))
                cursor = lineEnd
                continue
            }
            if revealGlyphIndex > cursor {
                let glyphRange = NSRange(location: cursor, length: revealGlyphIndex - cursor)
                let partial = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
                let width = min(fragment.width, max(0, partial.maxX - fragment.minX))
                if width > 0 {
                    clipRects.append(CGRect(
                        x: rect.minX + fragment.minX,
                        y: rect.minY + fragment.minY,
                        width: width,
                        height: fragment.height
                    ))
                }
            }
            break
        }
        guard !clipRects.isEmpty else { return }
        context.saveGState()
        context.clip(to: clipRects)
        layoutManager.drawGlyphs(
            forGlyphRange: NSRange(location: 0, length: glyphCount),
            at: CGPoint(x: rect.minX, y: rect.minY)
        )
        context.restoreGState()
    }

    /// 历史句字号随「距最新一句的条数」递减：最新一句保持基准字号，越旧越小，但幅度平缓
    /// （每远一条约为上一档的 0.92 倍，最低 0.80 倍），避免历史句缩得过小。
    private func fontSizeForDistance(_ distance: Int, newestFontSize: CGFloat) -> CGFloat {
        let scale = max(0.80, pow(0.92, CGFloat(distance)))
        return newestFontSize * scale
    }

    /// 组装一个窗格的条目：历史文本 + 实时文本，各自按「段落 → 句子」拆成独立条目。
    /// 每条是一句（过长时分句），段落首句带 `startsParagraph` 标记用于留出分段空隙。
    private func makeEntries(history: [PipSubtitleLine], live: String) -> [PaneEntry] {
        var entries: [PaneEntry] = []
        for line in history {
            let sentences = splitSentences(line.source)
            for (index, sentence) in sentences.enumerated() {
                entries.append(PaneEntry(
                    key: "h-\(line.id)-\(index)",
                    text: sentence,
                    isLive: false,
                    startsParagraph: index == 0
                ))
            }
        }
        let liveSentences = splitSentences(live)
        for (index, sentence) in liveSentences.enumerated() {
            // 实时文本的首句若与最后一条历史重复（定稿与实时交接的瞬间），跳过避免重复显示。
            if index == 0, entries.last?.text == sentence { continue }
            entries.append(PaneEntry(
                key: "l-\(index)",
                text: sentence,
                isLive: true,
                startsParagraph: index == 0
            ))
        }
        // 上下两个窗格各只显示最近 3 条（句）：更早的条目直接退出渲染，
        // 新句从底部进入、旧句向上移出，配合更大字号保证每窗稳定显示约 3 行。
        if entries.count > 3 {
            entries = Array(entries.suffix(3))
        }
        return entries
    }

    // MARK: - 断句 / 分段

    /// 句末标点：中文句号 / 叹号 / 问号、英文叹号 / 问号、省略号（英文句点单独判断）。
    private static let sentenceFinals: Set<Character> = ["。", "！", "？", "!", "?", "…"]
    /// 紧跟在句末标点后的收尾符号（引号、括号等），归入当前句。
    private static let closingCharacters: Set<Character> = ["”", "’", "」", "』", "）", ")", "】", "]", "》", "〉", "\"", "'"]
    /// 次级断句符：单句过长时在这些标点处拆成较短的分句。
    private static let clauseSeparators: Set<Character> = ["，", "、", ",", "；", ";", "：", ":"]
    /// 常见英文缩写：其后的句点不算句末。
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "inc", "ltd", "no", "fig"
    ]

    /// 把一段文本按「段落 → 句子」拆分并返回每一句。
    ///
    /// - 换行符视为段落边界；
    /// - 「。！？!?…」以及英文句点（排除小数点、常见缩写、连续点号）视为句末；
    /// - 单句仍然过长时按逗号 / 顿号 / 分号等次级标点拆成较短分句，避免一行塞进太多字；
    /// - 没有任何标点的超长 ASR 文本按字数（中文）或词边界（拉丁文字）兜底切分。
    private func splitSentences(_ raw: String) -> [String] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result: [String] = []
        for paragraphPart in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let paragraph = String(paragraphPart).trimmingCharacters(in: .whitespaces)
            guard !paragraph.isEmpty else { continue }
            for sentence in splitParagraphIntoSentences(paragraph) {
                result.append(contentsOf: splitLongSentence(sentence))
            }
        }
        return result
    }

    /// 段落内按句末标点拆句。
    private func splitParagraphIntoSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            current.append(ch)
            if isSentenceBoundary(chars, at: index) {
                var next = index + 1
                while next < chars.count {
                    let candidate = chars[next]
                    if Self.sentenceFinals.contains(candidate)
                        || candidate == "."
                        || Self.closingCharacters.contains(candidate) {
                        current.append(candidate)
                        next += 1
                    } else {
                        break
                    }
                }
                appendMeaningful(current, to: &sentences)
                current = ""
                index = next
            } else {
                index += 1
            }
        }
        appendMeaningful(current, to: &sentences)
        return sentences
    }

    /// 判断 `chars[index]` 是否为一句话的结束位置。
    private func isSentenceBoundary(_ chars: [Character], at index: Int) -> Bool {
        let ch = chars[index]
        if Self.sentenceFinals.contains(ch) { return true }
        guard ch == "." else { return false }
        // 连续点号（省略号）：只在最后一个点判定，避免 "..." 被拆成三句。
        if index + 1 < chars.count, chars[index + 1] == "." { return false }
        // 小数点 / 版本号：前后都是数字时不断句。
        if index > 0, chars[index - 1].isNumber,
           index + 1 < chars.count, chars[index + 1].isNumber {
            return false
        }
        // 后一个字符是字母（域名、e.g. 等）不断句。
        if index + 1 < chars.count, chars[index + 1].isLetter { return false }
        // 常见缩写与单个大写字母缩写（J. K.）后的句点不断句。
        var word = ""
        var cursor = index - 1
        while cursor >= 0, chars[cursor].isLetter {
            word = String(chars[cursor]) + word
            cursor -= 1
        }
        if !word.isEmpty {
            if Self.abbreviations.contains(word.lowercased()) { return false }
            if word.count == 1, let only = word.first, only.isUppercase { return false }
            // e.g. / i.e. 这类带点缩写中间的句点不断句。
            if word.count == 1, cursor >= 0, chars[cursor] == "." { return false }
        }
        return true
    }

    private func appendMeaningful(_ text: String, to array: inout [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 只有标点（如单独残留的 "."）不单独成条。
        guard trimmed.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        array.append(trimmed)
    }

    /// 单句过长时再拆分：优先按逗号 / 顿号 / 分号等标点切成短分句并就近合并；
    /// 仍超长则按字数（中文）或词边界（拉丁文字）兜底切分，避免一行显示过多文字。
    private func splitLongSentence(_ sentence: String) -> [String] {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let limit = entryLengthLimit(for: trimmed)
        if measuredLength(trimmed) <= limit { return [trimmed] }

        let clauses = splitByClauseSeparators(trimmed)
        guard clauses.count > 1 else { return hardWrap(trimmed, limit: limit) }

        var merged: [String] = []
        var buffer = ""
        for clause in clauses {
            let candidate = buffer + clause
            if buffer.isEmpty || measuredLength(candidate) <= limit {
                buffer = candidate
            } else {
                merged.append(buffer)
                buffer = clause
            }
        }
        if !buffer.isEmpty { merged.append(buffer) }
        return merged.flatMap { hardWrap($0, limit: entryLengthLimit(for: $0)) }
    }

    /// 按次级标点（逗号、顿号、分号、冒号）拆分，标点保留在前一个分句末尾。
    private func splitByClauseSeparators(_ text: String) -> [String] {
        var clauses: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if Self.clauseSeparators.contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { clauses.append(trimmed) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { clauses.append(tail) }
        return clauses
    }

    /// 单条（句 / 分句）的长度上限：中文按字数（约一行），拉丁文字按字符数（约两行），
    /// 超过就按逗号等次级标点或词边界继续拆分，避免一行显示过多文字。
    private func entryLengthLimit(for text: String) -> Int {
        containsCJK(text) ? 24 : 64
    }

    /// 用于比较的长度：忽略空白字符。
    private func measuredLength(_ text: String) -> Int {
        text.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
    }

    /// 无标点的超长句兜底切分：中文按字数切，拉丁文字尽量在空白处断行。
    private func hardWrap(_ text: String, limit: Int) -> [String] {
        guard measuredLength(text) > limit else { return [text] }
        let cjk = containsCJK(text)
        var chunks: [String] = []
        var current = ""
        for ch in text {
            if !ch.isWhitespace, measuredLength(current) >= limit {
                if cjk {
                    chunks.append(current)
                    current = String(ch)
                } else if let spaceIndex = current.lastIndex(of: " ") {
                    let head = String(current[..<spaceIndex]).trimmingCharacters(in: .whitespaces)
                    let tail = String(current[current.index(after: spaceIndex)...])
                    if head.isEmpty {
                        chunks.append(current)
                        current = String(ch)
                    } else {
                        chunks.append(head)
                        current = tail + String(ch)
                    }
                } else {
                    chunks.append(current)
                    current = String(ch)
                }
            } else {
                current.append(ch)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { chunks.append(tail) }
        return chunks.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
    }

    private func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            return (0x4E00...0x9FFF).contains(value)      // 汉字
                || (0x3040...0x30FF).contains(value)      // 平假名 / 片假名
                || (0xAC00...0xD7AF).contains(value)      // 谚文
        }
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
        // 字幕统一左对齐：原文与译文都从左边缘逐词漏出；空态文案仍居中。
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
