import AVFoundation
import CoreMedia
import CoreVideo
import QuartzCore
import UIKit

/// 画中画浮窗主题。
enum PipTheme: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        case .system: return "跟随系统"
        }
    }

    /// 实际渲染用的深浅色：跟随系统时按设备系统外观解析（不受 App 内主题选择影响）。
    var resolvedIsDark: Bool {
        switch self {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let style = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.traitCollection.userInterfaceStyle
                ?? scenes.first?.traitCollection.userInterfaceStyle
                ?? UITraitCollection.current.userInterfaceStyle
            return style == .dark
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

    /// 译文基准字号相对浮窗高度的比例；原文按该字号 0.80 倍显示。
    var translationScale: CGFloat {
        switch self {
        case .small: return 0.080
        case .medium: return 0.096
        case .large: return 0.108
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

/// 浮窗空态样式：音频聆听引导 / 屏幕内容翻译的「选择翻译区」引导。
enum PipEmptyState: Equatable {
    case audio
    case regionSelection(title: String, subtitle: String)
}

/// 浮窗字幕版式：
/// - transcript：音视频翻译，原文 + 分割线 + 译文两个窗格逐词揭示、写满后整行上滚；
/// - screenTranslation：屏幕内容翻译，顶部选区小地图 + 下方只显示译文字幕（无原文与分割线），
///   译文按原句换行、整段静态排版不上滚。
enum PipRenderMode: Equatable {
    case transcript
    case screenTranslation
}

/// 屏幕内容翻译：浮窗顶部选区小地图的数据。
struct PipSelectionMap: Equatable {
    /// 选区矩形，归一化 0...1，原点在左上角。
    var rect: CGRect
    /// 共享画面的宽高比（宽 / 高），决定小地图外框形状。
    var screenAspect: CGFloat
}

/// 把字幕行列表渲染成画中画视频帧（CMSampleBuffer）。
///
/// 版面为上下两个独立区域：上方原文、下方译文。每个区域是一个「从左上角开始、从左到右逐词出现、
/// 到右边缘自然换行」的文本流：每个词（中文每字）按宽度逐行排布，排满一行后该行内容即冻结，
/// 后续新词只往新行追加，旧行永远不会重排；写满可见行数（原文 3 行、译文 4 行）后整行整体上滚。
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

    /// 排版后的一行：`tokens` 用于逐词揭示裁切，`text` 为预先拼好的整行文本。
    private struct FlowLine {
        var tokens: [String]
        var text: String
    }

    /// 排版参数签名：字号 / 栏宽 / 字重变化时 rebuilding 排版。
    private struct LayoutSignature: Equatable {
        var fontSize: CGFloat
        var width: CGFloat
        var weight: CGFloat
    }

    /// 单个文本流窗格的排版 / 揭示 / 滚动状态。
    private struct ScrollChannel {
        /// 已定稿文本的固定排版：冻结的完整行 + 当前未排满的开放行（tokens）。
        var frozenLines: [FlowLine] = []
        var openTokens: [String] = []
        /// 已并入排版的定稿句子（按行 id），用于增量追加与变更检测。
        var consumedTexts: [Int: String] = [:]
        var committedUnitCount = 0
        var layoutSignature: LayoutSignature?
        /// 揭示进度：整个流（已定稿 + 实时）末尾尚未揭示的 token 数（可含小数）。
        var streamUnits = 0
        var unrevealedUnits: CGFloat = 0
        var revealLastTick: CFTimeInterval = 0
        var revealIsRunning = false
        /// 滚动：按整行行距滚动，`offset` 为内容向上滚动的像素数（以浮窗内容行坐标计）。
        var offset: CGFloat = 0
        var targetOffset: CGFloat = 0
        var scrollFrom: CGFloat = 0
        var scrollStart: CFTimeInterval = 0
        var scrollDuration: CFTimeInterval = 0
        var isAnimating = false
        /// 目标行数短暂减少（实时文本修订导致尾行抖动）的起始时间与目标值；
        /// 只有持续减少超过阈值才真正回退，避免原文上下抖动。
        var lowerTargetSince: CFTimeInterval = 0
        var lowerTargetValue: CGFloat = 0
    }

    /// 逐词漏出的基准间隔（每个词 / 中文字符）。
    private static let revealUnitInterval: CFTimeInterval = 0.10
    /// 一批新文字的总揭示时长上限与最短单步间隔：长句自动加快，避免一句要等两三秒才露完。
    private static let revealMaxDuration: CFTimeInterval = 1.1
    private static let revealMinUnitInterval: CFTimeInterval = 0.035
    /// 新行出现时整行上滚的缓动时长。
    private static let scrollAnimationDuration: CFTimeInterval = 0.28
    /// 译文字幕框显示行数、原文字幕框显示行数。
    private static let translationVisibleLines = 4
    private static let sourceVisibleLines = 3
    /// 扣除行高安全系数后，仍保证 N 行完整放得下。
    private static let textBlockSafety: CGFloat = 1.05
    /// 行间距相对字号的增量比例。
    private static let lineSpacingRatio: CGFloat = 0.12
    /// 中文字间距相对字号的增量比例：小字号下中文不至于挤在一起。
    private static let cjkTrackingRatio: CGFloat = 0.04

    private var sourceScroll = ScrollChannel()
    private var translationScroll = ScrollChannel()
    private var hasRendered = false

    /// 最近一次渲染后是否还有未完成的动画（逐词揭示或整行上滚），控制器据此决定是否继续请求下一帧。
    private(set) var isAnimating = false

    /// 清空排版与滚动状态（重新开始 / 停止画中画时调用）。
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
    ///   - emptyState: 尚无文字时显示的引导样式（音频聆听 / 屏幕内容翻译的选择翻译区）。
    ///   - mode: 字幕版式（音视频双窗格 / 屏幕内容翻译）。
    ///   - selectionMap: 屏幕内容翻译顶部选区小地图数据；nil 时不绘制小地图。
    func makeFrame(
        lines: [PipSubtitleLine],
        liveSource: String,
        liveTranslation: String,
        appearance: PipAppearance,
        size: CGSize,
        pts: CMTime,
        emptyState: PipEmptyState = .audio,
        mode: PipRenderMode = .transcript,
        selectionMap: PipSelectionMap? = nil
    ) -> CMSampleBuffer? {
        guard size.width > 0, size.height > 0 else { return nil }
        guard let image = renderImage(
            lines: lines,
            liveSource: liveSource,
            liveTranslation: liveTranslation,
            appearance: appearance,
            size: size,
            emptyState: emptyState,
            mode: mode,
            selectionMap: selectionMap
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
        size: CGSize,
        emptyState: PipEmptyState,
        mode: PipRenderMode,
        selectionMap: PipSelectionMap?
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
            // 顶部留白略大于底部：字幕整体下移一点，避免贴上边缘。
            let topInset = max(20, size.height * 0.075)
            let bottomInset = max(10, size.height * 0.030)
            let contentRect = CGRect(
                x: insetX,
                y: topInset,
                width: size.width - insetX * 2,
                height: size.height - topInset - bottomInset
            )

            // 空态：还没听到音频内容时的引导文案。
            let hasHistoryText = lines.contains { line in
                !line.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !line.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let hasLiveText = !liveSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !liveTranslation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            // 屏幕内容翻译：顶部选区小地图 + 下方静态译文（无原文、无分割线）。
            // 译文按原句换行、整段适配不滚动；尚无文字时小地图照常显示，下方显示引导文案。
            if mode == .screenTranslation {
                sourceScroll = ScrollChannel()
                translationScroll = ScrollChannel()
                isAnimating = false
                let mapHeight = selectionMap == nil ? 0 : (contentRect.height * 0.28).rounded()
                let mapGap = max(6, size.height * 0.022)
                let textTop = contentRect.minY
                    + (mapHeight > 0 ? mapHeight + mapGap : max(6, size.height * 0.026))
                let textRect = CGRect(
                    x: contentRect.minX,
                    y: textTop,
                    width: contentRect.width,
                    height: max(1, contentRect.maxY - textTop)
                )
                if let selectionMap, mapHeight > 0 {
                    drawSelectionMap(
                        selectionMap,
                        in: CGRect(
                            x: contentRect.minX,
                            y: contentRect.minY,
                            width: contentRect.width,
                            height: mapHeight
                        ),
                        colors: colors,
                        size: size
                    )
                }
                guard hasHistoryText || hasLiveText else {
                    hasRendered = false
                    drawEmptyState(in: textRect, colors: colors, size: size, state: emptyState)
                    return
                }
                let translation: String = {
                    let live = liveTranslation.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !live.isEmpty { return live }
                    return lines
                        .map { $0.translation.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")
                }()
                // 译文基准字号比双窗格模式再放大一档，缩到可读下限后不再继续缩小（超出部分截断）。
                let baseScreen = max(16, size.height * appearance.fontSize.translationScale * 1.25)
                drawStaticTranslation(
                    translation,
                    in: textRect,
                    colors: colors,
                    baseFontSize: baseScreen,
                    minimumFontSize: max(12, baseScreen * 0.72)
                )
                hasRendered = true
                return
            }

            guard hasHistoryText || hasLiveText else {
                sourceScroll = ScrollChannel()
                translationScroll = ScrollChannel()
                hasRendered = false
                isAnimating = false
                drawEmptyState(in: contentRect, colors: colors, size: size, state: emptyState)
                return
            }

            let now = CACurrentMediaTime()
            isAnimating = false
            // 两窗格文字统一再下移一点；分栏与分割线位置保持不动。
            let textTopPadding = max(6, size.height * 0.026)

            let baseTranslation = max(14, size.height * appearance.fontSize.translationScale)
            let baseSource = max(12, baseTranslation * 0.80)

            var sourceChannel = sourceScroll
            var translationChannel = translationScroll

            if appearance.showSource {
                // 上下分栏：原文区约占 37.5%（3 行），译文区约占 62.5%（4 行），中间细线分隔。
                let gap = max(12, size.height * 0.020)
                let usableHeight = max(1, contentRect.height - gap)
                let sourceHeight = (usableHeight * 0.375).rounded()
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
                    history: lines,
                    live: liveSource,
                    pick: { $0.source },
                    in: sourceRect,
                    baseFontSize: baseSource,
                    weight: .regular,
                    color: colors.secondaryText,
                    visibleLines: Self.sourceVisibleLines,
                    channel: &sourceChannel,
                    now: now,
                    topPadding: textTopPadding
                )
                drawPane(
                    history: lines,
                    live: liveTranslation,
                    pick: { $0.translation },
                    in: translationRect,
                    baseFontSize: baseTranslation,
                    weight: .regular,
                    color: colors.primaryText,
                    visibleLines: Self.translationVisibleLines,
                    channel: &translationChannel,
                    now: now,
                    topPadding: textTopPadding
                )
            } else {
                // 不显示原文：译文占满整个内容区。
                sourceChannel = ScrollChannel()
                drawPane(
                    history: lines,
                    live: liveTranslation,
                    pick: { $0.translation },
                    in: contentRect,
                    baseFontSize: baseTranslation,
                    weight: .regular,
                    color: colors.primaryText,
                    visibleLines: Self.translationVisibleLines,
                    channel: &translationChannel,
                    now: now,
                    topPadding: textTopPadding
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

    /// 静态译文绘制（屏幕内容翻译）：按原句换行（句间保留换行符，句内按宽度折行、遵守中文避头尾规则），
    /// 从基准字号起逐步缩小让整段译文放进内容区；不滚动、不逐词漏出，文字直接一次性上屏。
    /// 缩到可读下限仍放不下时不再继续缩小，尾部截断。
    private func drawStaticTranslation(
        _ text: String,
        in rect: CGRect,
        colors: PipColors,
        baseFontSize: CGFloat,
        minimumFontSize: CGFloat
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, rect.width > 1, rect.height > 1 else { return }
        let minSize = max(10, minimumFontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        // 遵守中日韩文本换行规则（标点不落行首、数字与拉丁词不拆开）。
        paragraph.lineBreakStrategy = .standard
        var size = baseFontSize
        var attributed = NSAttributedString()
        var measuredHeight: CGFloat = 0
        while true {
            let font = UIFont.systemFont(ofSize: size, weight: .regular)
            paragraph.lineSpacing = max(1, size * Self.lineSpacingRatio)
            // 句间（段落）间距与句内行距一致，整段排版疏密均匀。
            paragraph.paragraphSpacing = max(1, size * Self.lineSpacingRatio)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: colors.primaryText,
                .paragraphStyle: paragraph,
            ]
            attributed = styledLine(trimmed, attrs: attrs)
            measuredHeight = attributed.boundingRect(
                with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).height
            if ceil(measuredHeight) <= rect.height || size <= minSize { break }
            size = max(minSize, size * 0.94)
        }
        attributed.draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
            context: nil
        )
    }

    /// 屏幕内容翻译顶部：选区小地图。整屏轮廓 + 蓝色虚线选区框，与 App 内「选区」页的「待翻译区域」样式一致。
    private func drawSelectionMap(
        _ map: PipSelectionMap,
        in band: CGRect,
        colors: PipColors,
        size: CGSize
    ) {
        guard band.width > 1, band.height > 1 else { return }
        let aspect = min(max(map.screenAspect, 0.3), 4)
        var mapWidth = band.height * aspect
        var mapHeight = band.height
        if mapWidth > band.width {
            mapWidth = band.width
            mapHeight = band.width / aspect
        }
        let screenRect = CGRect(
            x: band.midX - mapWidth / 2,
            y: band.midY - mapHeight / 2,
            width: mapWidth,
            height: mapHeight
        )
        let outlineWidth = max(1.5, size.height * 0.008)
        let outline = UIBezierPath(
            roundedRect: screenRect,
            cornerRadius: min(screenRect.width, screenRect.height) * 0.12
        )
        colors.secondaryText.withAlphaComponent(0.14).setFill()
        outline.fill()
        colors.secondaryText.withAlphaComponent(0.42).setStroke()
        outline.lineWidth = outlineWidth
        outline.stroke()

        let clamped = map.rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else { return }
        let selectionRect = CGRect(
            x: screenRect.minX + clamped.minX * screenRect.width,
            y: screenRect.minY + clamped.minY * screenRect.height,
            width: clamped.width * screenRect.width,
            height: clamped.height * screenRect.height
        )
        let selection = UIBezierPath(
            roundedRect: selectionRect,
            cornerRadius: max(2, min(selectionRect.width, selectionRect.height) * 0.12)
        )
        let blue = UIColor(red: 0.10, green: 0.38, blue: 0.98, alpha: 1)
        blue.withAlphaComponent(0.20).setFill()
        selection.fill()
        blue.setStroke()
        selection.lineWidth = max(2, size.height * 0.011)
        let dash = max(4, size.height * 0.024)
        selection.setLineDash([dash, dash * 0.66], count: 2, phase: 0)
        selection.stroke()
    }

    // MARK: - 固定行文本流窗格

    /// 在 `paneRect` 内绘制一个固定行文本流窗格：
    /// 新词只追加到当前行末尾，放不下就换行并冻结上一行（旧行永不重排）；
    /// 写满 `visibleLines` 行后，每多一行就整体平滑上滚一个行距，只保留最新若干整行。
    private func drawPane(
        history: [PipSubtitleLine],
        live: String,
        pick: (PipSubtitleLine) -> String,
        in paneRect: CGRect,
        baseFontSize: CGFloat,
        weight: UIFont.Weight,
        color: UIColor,
        visibleLines: Int,
        channel: inout ScrollChannel,
        now: CFTimeInterval,
        topPadding: CGFloat = 0
    ) {
        guard paneRect.height > 1, paneRect.width > 1 else {
            channel = ScrollChannel()
            return
        }

        let fontSize = fittedFontSize(
            base: baseFontSize,
            weight: weight,
            maxLines: visibleLines,
            paneHeight: paneRect.height
        )
        let font = UIFont.systemFont(ofSize: fontSize, weight: weight)
        let spacing = max(1, fontSize * Self.lineSpacingRatio)
        let lineHeight = font.lineHeight
        let pitch = lineHeight + spacing
        let attrs = textAttributes(size: fontSize, weight: weight, color: color)

        // ---- 排版参数变化：按当前历史重建 ----
        let signature = LayoutSignature(fontSize: fontSize, width: paneRect.width, weight: weight.rawValue)
        let rebuilt = channel.layoutSignature != nil && channel.layoutSignature != signature
        if rebuilt {
            rebuildLayout(
                &channel,
                history: history,
                pick: pick,
                signature: signature,
                attrs: attrs,
                width: paneRect.width
            )
        } else if channel.layoutSignature == nil {
            channel.layoutSignature = signature
        }

        // ---- 把新定稿的句子增量并入固定排版（旧行保持冻结）----
        syncCommitted(&channel, history: history, pick: pick, attrs: attrs, width: paneRect.width)

        // ---- 实时文本（未定稿）接在开放行末尾，作为临时尾行 ----
        var tailText = live.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastCommitted = history.last.map {
            pick($0).trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? ""
        if !tailText.isEmpty, !lastCommitted.isEmpty {
            if Self.isEcho(tailText, of: lastCommitted) {
                tailText = ""
            } else if tailText.lowercased().hasPrefix(lastCommitted.lowercased()) {
                tailText = String(tailText.dropFirst(lastCommitted.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let liveTokens = Self.segmentTokens(tailText)

        // ---- 揭示进度（按 token 计数，尚未揭示的 token 都在流末尾）----
        let streamUnits = channel.committedUnitCount + liveTokens.count
        if streamUnits != channel.streamUnits {
            let previous = channel.streamUnits
            let wasIdle = channel.unrevealedUnits <= 0
            if streamUnits > previous {
                if previous == 0 {
                    // 首次出现文字：立即露出第一个词。
                    channel.unrevealedUnits = CGFloat(max(0, streamUnits - 1))
                } else {
                    channel.unrevealedUnits += CGFloat(streamUnits - previous)
                }
            } else {
                channel.unrevealedUnits = min(channel.unrevealedUnits, CGFloat(streamUnits))
            }
            channel.streamUnits = streamUnits
            if wasIdle || previous == 0 {
                channel.revealLastTick = now
            }
        }
        if channel.revealLastTick == 0 { channel.revealLastTick = now }
        if channel.unrevealedUnits > 0 {
            let delta = max(0, now - channel.revealLastTick)
            let remaining = max(1, Int(ceil(channel.unrevealedUnits)))
            let interval = Self.revealInterval(forUnitCount: remaining)
            channel.unrevealedUnits = max(0, channel.unrevealedUnits - CGFloat(delta / interval))
        }
        channel.revealLastTick = now
        channel.revealIsRunning = channel.unrevealedUnits > 0

        // ---- 组装尾行：开放行 + 实时 token 继续按宽度换行 ----
        var tailLines: [FlowLine] = []
        var openTokens = channel.openTokens
        for token in liveTokens {
            if openTokens.isEmpty {
                openTokens = [token]
                continue
            }
            let candidate = openTokens + [token]
            if measureLine(Self.joinTokens(candidate), attrs: attrs) <= paneRect.width {
                openTokens.append(token)
            } else {
                tailLines.append(FlowLine(tokens: openTokens, text: Self.joinTokens(openTokens)))
                openTokens = [token]
            }
        }
        if !openTokens.isEmpty {
            tailLines.append(FlowLine(tokens: openTokens, text: Self.joinTokens(openTokens)))
        }

        let allLines = channel.frozenLines + tailLines
        let totalLines = allLines.count
        guard totalLines > 0 else {
            channel.offset = 0
            channel.targetOffset = 0
            channel.scrollFrom = 0
            channel.isAnimating = false
            return
        }

        // ---- 把未揭示的 token 从末尾倒扣到各行上 ----
        let totalTokens = allLines.reduce(0) { $0 + $1.tokens.count }
        let hiddenCount: Int = channel.unrevealedUnits > 0
            ? min(totalTokens, Int(ceil(channel.unrevealedUnits)))
            : 0
        var visibleCounts = [Int](repeating: 0, count: totalLines)
        var hiddenRemaining = hiddenCount
        for index in stride(from: totalLines - 1, through: 0, by: -1) {
            let count = allLines[index].tokens.count
            if hiddenRemaining <= 0 {
                visibleCounts[index] = count
            } else if hiddenRemaining >= count {
                visibleCounts[index] = 0
                hiddenRemaining -= count
            } else {
                visibleCounts[index] = count - hiddenRemaining
                hiddenRemaining = 0
            }
        }
        // 已露出的最后一行：只有这一行的首个词开始露出时，上一行才真正写满，才允许上滚。
        let revealedEnd = visibleCounts.lastIndex(where: { $0 > 0 }) ?? -1
        let revealedLineCount = revealedEnd + 1

        // ---- 滚动：按已露出的行数整行上滚；内容变少时直接对齐 ----
        var target = max(0, CGFloat(revealedLineCount - visibleLines)) * pitch
        if rebuilt {
            channel.offset = target
            channel.targetOffset = target
            channel.scrollFrom = target
            channel.isAnimating = false
            channel.lowerTargetSince = 0
            channel.lowerTargetValue = 0
        } else {
            if target < channel.targetOffset - 0.5 {
                // 实时文本修订时尾行行数可能瞬时少一行：短时间内不回退，避免整块上下抖动；
                // 只有持续 0.5s 都更少才真正收回滚动。
                let isSamePending = channel.lowerTargetSince > 0
                    && abs(channel.lowerTargetValue - target) <= 0.5
                if isSamePending, now - channel.lowerTargetSince >= 0.5 {
                    channel.offset = target
                    channel.targetOffset = target
                    channel.scrollFrom = target
                    channel.isAnimating = false
                    channel.lowerTargetSince = 0
                    channel.lowerTargetValue = 0
                } else {
                    if !isSamePending {
                        channel.lowerTargetSince = now
                        channel.lowerTargetValue = target
                    }
                    target = channel.targetOffset
                }
            } else {
                channel.lowerTargetSince = 0
                channel.lowerTargetValue = 0
            }
            if abs(target - channel.targetOffset) > 0.5 {
                if target > channel.targetOffset {
                    channel.scrollFrom = channel.offset
                    channel.targetOffset = target
                    channel.scrollStart = now
                    channel.scrollDuration = Self.scrollAnimationDuration
                    channel.isAnimating = true
                } else {
                    channel.offset = target
                    channel.targetOffset = target
                    channel.scrollFrom = target
                    channel.isAnimating = false
                }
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
                channel.offset = target
            }
        }

        // ---- 逐行绘制（整行随滚动整体上移，行内文字不重排）----
        // 文字区域从 topPadding 之下开始，裁剪区域同步下移：旧行越过文字区上沿后整行不再绘制，
        // 既不残留在顶部留白里，也不做半截截断。
        let textTop = paneRect.minY + topPadding
        let textRect = CGRect(
            x: paneRect.minX,
            y: textTop,
            width: paneRect.width,
            height: max(1, paneRect.maxY - textTop)
        )
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.clip(to: textRect)
        let topLine = Int(floor(max(0, channel.offset) / pitch))
        let renderStart = max(0, min(revealedEnd + 1, topLine) - 1)
        let renderEnd = min(totalLines - 1, max(revealedEnd + 1, renderStart + visibleLines + 1))
        guard renderStart <= renderEnd else {
            context.restoreGState()
            return
        }
        for index in renderStart...renderEnd {
            let line = allLines[index]
            let visible = visibleCounts[index]
            guard visible > 0 else { continue }
            let text: String
            if visible == line.tokens.count {
                text = line.text
            } else {
                text = Self.joinTokens(Array(line.tokens.prefix(visible)))
            }
            guard !text.isEmpty else { continue }
            let y = textTop + CGFloat(index) * pitch - channel.offset
            // 顶行一开始上移就整行消失，只画完整处在文字区内的行；新行从底部滑入。
            guard y >= textTop - 0.5, y <= paneRect.maxY else { continue }
            styledLine(text, attrs: attrs).draw(at: CGPoint(x: paneRect.minX, y: y))
        }
        context.restoreGState()
    }

    /// 按当前历史重建一个通道的固定排版（仅排版参数变化或已消费句被改写时调用）。
    private func rebuildLayout(
        _ channel: inout ScrollChannel,
        history: [PipSubtitleLine],
        pick: (PipSubtitleLine) -> String,
        signature: LayoutSignature,
        attrs: [NSAttributedString.Key: Any],
        width: CGFloat
    ) {
        channel.frozenLines = []
        channel.openTokens = []
        channel.consumedTexts = [:]
        channel.committedUnitCount = 0
        channel.streamUnits = 0
        channel.unrevealedUnits = 0
        channel.revealLastTick = 0
        channel.revealIsRunning = false
        channel.offset = 0
        channel.targetOffset = 0
        channel.scrollFrom = 0
        channel.isAnimating = false
        channel.lowerTargetSince = 0
        channel.lowerTargetValue = 0
        channel.layoutSignature = signature

        for line in history {
            let text = pick(line).trimmingCharacters(in: .whitespacesAndNewlines)
            channel.consumedTexts[line.id] = text
            appendCommittedTokens(
                Self.segmentTokens(text),
                to: &channel,
                attrs: attrs,
                width: width
            )
        }
    }

    /// 把历史里尚未排版的定稿句子按顺序追加进固定排版；历史窗口淘汰旧句不影响已冻结的行。
    private func syncCommitted(
        _ channel: inout ScrollChannel,
        history: [PipSubtitleLine],
        pick: (PipSubtitleLine) -> String,
        attrs: [NSAttributedString.Key: Any],
        width: CGFloat
    ) {
        var current: [(id: Int, text: String)] = []
        current.reserveCapacity(history.count)
        for line in history {
            current.append((line.id, pick(line).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let currentIDs = Set(current.map(\.id))

        // 历史窗口淘汰旧句：只清理已消费记录，已冻结的排版行保留，不重排。
        channel.consumedTexts = channel.consumedTexts.filter { currentIDs.contains($0.key) }

        // 已消费的句子文本被改写（同一 id 内容变化）：按当前历史重建该通道。
        for entry in current {
            if let consumed = channel.consumedTexts[entry.id], consumed != entry.text {
                if let signature = channel.layoutSignature {
                    rebuildLayout(
                        &channel,
                        history: history,
                        pick: pick,
                        signature: signature,
                        attrs: attrs,
                        width: width
                    )
                }
                return
            }
        }

        // 按顺序追加新定稿的句子。
        for entry in current where channel.consumedTexts[entry.id] == nil {
            channel.consumedTexts[entry.id] = entry.text
            appendCommittedTokens(
                Self.segmentTokens(entry.text),
                to: &channel,
                attrs: attrs,
                width: width
            )
        }
    }

    /// 把一批 token 逐词追加到固定排版：放得下就加到开放行，放不下就冻结当前行并换行。
    private func appendCommittedTokens(
        _ tokens: [String],
        to channel: inout ScrollChannel,
        attrs: [NSAttributedString.Key: Any],
        width: CGFloat
    ) {
        for token in tokens where !token.isEmpty {
            if channel.openTokens.isEmpty {
                channel.openTokens = [token]
                continue
            }
            let candidate = channel.openTokens + [token]
            if measureLine(Self.joinTokens(candidate), attrs: attrs) <= width {
                channel.openTokens.append(token)
            } else {
                channel.frozenLines.append(FlowLine(
                    tokens: channel.openTokens,
                    text: Self.joinTokens(channel.openTokens)
                ))
                channel.openTokens = [token]
            }
        }
        channel.committedUnitCount += tokens.count
    }

    private func measureLine(_ text: String, attrs: [NSAttributedString.Key: Any]) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return styledLine(text, attrs: attrs).size().width
    }

    /// 生成带字间距的富文本：
    /// - 汉字 / 假名 / 谚文追加轻微字间距；
    /// - 中文标点同样追加字间距：带 kern 时系统按全角字宽绘制标点，避免半角宽度导致与前后文字挤在一起；
    /// - 中文语境下模型输出的半角标点统一换成全角标点；
    /// - 拉丁文保持原样。
    /// 排版测量与绘制共用此函数，保证换行结果与实际渲染宽度一致。
    private func styledLine(
        _ text: String,
        attrs: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        let characters = Self.cjkNormalizedPunctuation(Array(text))
        let result = NSMutableAttributedString(string: String(characters), attributes: attrs)
        guard let font = attrs[.font] as? UIFont else { return result }
        let tracking = font.pointSize * Self.cjkTrackingRatio
        var location = 0
        for character in characters {
            let length = character.utf16.count
            if Self.isCJKSpacingCharacter(character) || Self.cjkPunctuation.contains(character) {
                result.addAttribute(
                    .kern,
                    value: tracking,
                    range: NSRange(location: location, length: length)
                )
            }
            location += length
        }
        return result
    }

    private static func isCJKSpacingCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
    }

    /// 中文语境下把半角标点换成全角标点；数字 / 拉丁词内部（3.5、12:30、Hello, world）以及省略号不替换。
    private static func cjkNormalizedPunctuation(_ characters: [Character]) -> [Character] {
        guard characters.contains(where: { isCJKSpacingCharacter($0) }) else { return characters }
        var result = characters
        for index in characters.indices {
            guard let fullWidth = asciiToFullWidthPunctuation[characters[index]] else { continue }
            if characters[index] == ".", (index > 0 && characters[index - 1] == ".")
                || (index + 1 < characters.count && characters[index + 1] == ".") {
                continue
            }
            let previous = index > 0 ? characters[index - 1] : nil
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            let previousIsChinese = previous.map { isCJKSpacingCharacter($0) || cjkPunctuation.contains($0) } ?? false
            let nextIsChinese = next.map { isCJKSpacingCharacter($0) || cjkPunctuation.contains($0) } ?? false
            if previousIsChinese || nextIsChinese {
                result[index] = fullWidth
            }
        }
        return result
    }

    /// 中文标点（全角形式）。
    private static let cjkPunctuation: Set<Character> = [
        "，", "。", "、", "；", "：", "？", "！", "…", "—", "·", "～",
        "（", "）", "【", "】", "《", "》", "〈", "〉", "「", "」", "『", "』", "“", "”", "‘", "’"
    ]

    /// 中文语境下半角标点到全角标点的映射。
    private static let asciiToFullWidthPunctuation: [Character: Character] = [
        ",": "，", ".": "。", "!": "！", "?": "？", ";": "；", ":": "："
    ]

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
            let spacing = max(1, size * Self.lineSpacingRatio)
            let block = font.lineHeight * CGFloat(maxLines) + spacing * CGFloat(maxLines - 1)
            if block * Self.textBlockSafety <= paneHeight { break }
            size *= 0.97
            attempts += 1
        }
        return size
    }

    // MARK: - 分词 / 拼行

    /// 把一行 token 按语言习惯拼成显示文本（拉丁词之间补空格，中文直接相连）。
    private static func joinTokens(_ tokens: [String]) -> String {
        var result = ""
        for token in tokens where !token.isEmpty {
            if !result.isEmpty,
               let left = result.last,
               let right = firstContentCharacter(of: token),
               needsSpace(between: left, and: right) {
                result += " "
            }
            result += token
        }
        return result
    }

    private static func needsSpace(between left: Character, and right: Character) -> Bool {
        if left.isWhitespace || right.isWhitespace { return false }
        if isCJKCharacter(left) || isCJKCharacter(right) { return false }
        // 右侧以标点开头时不额外加空格。
        if let scalar = right.unicodeScalars.first,
           CharacterSet.punctuationCharacters.contains(scalar) {
            return false
        }
        return true
    }

    /// token 的第一个正文字符（跳过开引号 / 开括号），用于判断与上一 token 之间是否需要空格。
    private static func firstContentCharacter(of token: String) -> Character? {
        for character in token {
            if character.isWhitespace { continue }
            if openingPunctuation.contains(character) { continue }
            return character
        }
        return nil
    }

    /// 把文本切成 token：拉丁按词、中文按字；空白丢弃（拼行时按语言补空格），
    /// 闭标点并入前一个 token（不会出现在行首），开标点并入后一个 token（不会孤立在行尾）。
    private static func segmentTokens(_ text: String) -> [String] {
        let chars = Array(text)
        guard !chars.isEmpty else { return [] }
        var tokens: [String] = []
        var pendingPrefix = ""
        var word = ""

        func flushWord() {
            guard !word.isEmpty else { return }
            tokens.append(pendingPrefix + word)
            pendingPrefix = ""
            word = ""
        }

        func attachClosing(_ character: Character) {
            if !word.isEmpty {
                word.append(character)
            } else if !tokens.isEmpty, pendingPrefix.isEmpty {
                tokens[tokens.count - 1].append(character)
            } else {
                pendingPrefix.append(character)
            }
        }

        var index = 0
        while index < chars.count {
            let character = chars[index]
            if character.isWhitespace || character.isNewline {
                flushWord()
                index += 1
                continue
            }
            let nextIsWordChar: Bool = {
                guard index + 1 < chars.count else { return false }
                let next = chars[index + 1]
                return next.isLetter || next.isNumber
            }()

            // 数字中的小数点 / 千分位逗号留在数字内（3.5、1,000 不拆开）。
            if (character == "." || character == ","),
               !word.isEmpty,
               word.last?.isNumber == true,
               nextIsWordChar {
                word.append(character)
                index += 1
                continue
            }
            if openingPunctuation.contains(character) {
                flushWord()
                pendingPrefix.append(character)
                index += 1
                continue
            }
            if closingPunctuation.contains(character) {
                flushWord()
                attachClosing(character)
                index += 1
                continue
            }
            if isCJKCharacter(character) {
                flushWord()
                tokens.append(pendingPrefix + String(character))
                pendingPrefix = ""
                index += 1
                continue
            }
            if character == "'" || character == "’" || character == "-" || character == "_" {
                if !word.isEmpty, nextIsWordChar {
                    word.append(character)
                    index += 1
                    continue
                }
                flushWord()
                if character == "’" {
                    attachClosing(character)
                } else {
                    tokens.append(pendingPrefix + String(character))
                    pendingPrefix = ""
                }
                index += 1
                continue
            }
            // 拉丁字母、数字、emoji、其它符号：并入当前词。
            if word.isEmpty {
                word = pendingPrefix
                pendingPrefix = ""
            }
            word.append(character)
            index += 1
        }
        flushWord()
        if !pendingPrefix.isEmpty {
            tokens.append(pendingPrefix)
        }
        return tokens
    }

    private static let openingPunctuation: Set<Character> = [
        "“", "‘", "「", "『", "（", "【", "《", "〈", "(", "[", "{", "«", "‹"
    ]

    private static let closingPunctuation: Set<Character> = [
        "”", "’", "」", "』", "）", "】", "》", "〉", ")", "]", "}", "»", "›",
        "，", "。", "！", "？", "、", "；", "：", "…", "—", ",", ".", "!", "?", ";", ":", "%"
    ]

    private static func isCJKCharacter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x3000...0x303F).contains(value)
            || (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
            || (0xFF00...0xFFEF).contains(value)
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

    /// 空态：音频聆听引导 / 屏幕内容翻译的「选择翻译区」引导。
    private func drawEmptyState(in rect: CGRect, colors: PipColors, size: CGSize, state: PipEmptyState) {
        switch state {
        case .audio:
            let titleSize = max(15, size.height * 0.100)
            let subSize = max(12, size.height * 0.072)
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
        case .regionSelection(let title, let subtitle):
            drawRegionGuide(in: rect, colors: colors, size: size, title: title, subtitle: subtitle)
        }
    }

    /// 屏幕内容翻译空态：标题 + 提示文字（居中；选区小地图由顶部区域单独绘制）。
    private func drawRegionGuide(
        in rect: CGRect,
        colors: PipColors,
        size: CGSize,
        title: String,
        subtitle: String
    ) {
        let titleSize = max(15, size.height * 0.100)
        let subSize = max(12, size.height * 0.072)
        let titleAttrs = textAttributes(size: titleSize, weight: .semibold, color: colors.primaryText, alignment: .center)
        let subAttrs = textAttributes(size: subSize, weight: .regular, color: colors.secondaryText, alignment: .center)
        let titleHeight = cappedHeight(title, attrs: titleAttrs, width: rect.width, maxLines: 1, fontSize: titleSize)
        let subHeight = cappedHeight(subtitle, attrs: subAttrs, width: rect.width, maxLines: 2, fontSize: subSize)
        let spacing = max(6, size.height * 0.032)
        let total = titleHeight + spacing + subHeight
        var y = rect.minY + max(0, (rect.height - total) / 2)

        (title as NSString).draw(
            with: CGRect(x: rect.minX, y: y, width: rect.width, height: titleHeight),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: titleAttrs,
            context: nil
        )
        y += titleHeight + spacing
        (subtitle as NSString).draw(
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
        style.lineSpacing = max(1, size * Self.lineSpacingRatio)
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
        let lineSpacing = max(1, fontSize * Self.lineSpacingRatio)
        return min(ceil(bounding.height), (lineHeight + lineSpacing) * CGFloat(maxLines))
    }

    private func colors(for theme: PipTheme) -> PipColors {
        if theme.resolvedIsDark {
            return PipColors(
                backgroundTop: UIColor(red: 0.055, green: 0.07, blue: 0.105, alpha: 1),
                backgroundBottom: UIColor(red: 0.115, green: 0.135, blue: 0.19, alpha: 1),
                primaryText: .white,
                secondaryText: UIColor(white: 1, alpha: 0.58),
                accent: UIColor(red: 0.32, green: 0.56, blue: 1.0, alpha: 1)
            )
        } else {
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
