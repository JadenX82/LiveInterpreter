import AVFoundation
import Foundation
import Speech

enum TranscriptionError: LocalizedError {
    case unsupportedLocale(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale(let name):
            return "当前设备不支持\(name)的语音识别模型。"
        }
    }
}

/// 把 SCK 采到的 PCM 喂给 SpeechAnalyzer，流式拿到 volatile / final 文本。
/// 断句交给 SpeechTranscriber 自带的 endpointing，骨架里不再单独做 VAD。
final class TranscriptionEngine {
    /// (文本, 是否为最终结果)。回调在内部任务上触发，调用方自行切回主线程。
    var onResult: ((String, Bool) -> Void)?

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let inputStream: AsyncStream<AnalyzerInput>
    private let inputContinuation: AsyncStream<AnalyzerInput>.Continuation

    private var converter: AnalyzerInputConverter?
    private var resultsTask: Task<Void, Never>?
    private var isPrepared = false

    init(locale: Locale, fastResults: Bool = false) {
        let created: SpeechTranscriber
        if fastResults {
            // .fastResults：缩小上下文窗口换取更低的结果延迟（准确率略降，实时字幕场景更看重跟手）；
            // .volatileResults：持续吐出临时结果，供上层实时翻译，不必等整段定稿。
            created = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [.transcriptionConfidence]
            )
        } else {
            created = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: [.transcriptionConfidence]
            )
        }
        self.transcriber = created
        // .userInitiated：识别任务以用户发起优先级调度，减少排队带来的结果延迟；
        // .lingering：会话结束后短期内保留已加载的模型，下次开始同传更快进入状态。
        self.analyzer = SpeechAnalyzer(
            modules: [created],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.inputStream = stream
        self.inputContinuation = continuation
    }

    /// 解析出设备支持的指定语音识别语言资源，再创建引擎。
    /// - Parameters:
    ///   - speechLocaleIdentifiers: 语音区域标识候选（按优先级排列），
    ///     例如 ["en-US"]、["ja-JP"]、["yue-CN", "yue-Hant-HK", ...]。
    ///     取第一个被设备支持的；都不支持才报错。
    ///   - displayName: 报错时展示的语言名，例如「中文」「英语」。
    ///   - fastResults: 是否启用低延迟模式（实时字幕推荐开启）。
    static func make(
        speechLocaleIdentifiers: [String],
        displayName: String,
        fastResults: Bool = false
    ) async throws -> TranscriptionEngine {
        var resolved: Locale?
        for identifier in speechLocaleIdentifiers {
            let requested = Locale(identifier: identifier)
            if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) {
                resolved = locale
                break
            }
        }
        // 兜底：直接在系统支持列表里按标识 / 语言代码匹配，
        // 兼容粤语在不同系统版本上的写法差异（yue-CN / yue-Hant-HK / yue-HK / zh-yue 等）。
        if resolved == nil {
            let supported = await SpeechTranscriber.supportedLocales
            for identifier in speechLocaleIdentifiers {
                let normalized = identifier.replacingOccurrences(of: "_", with: "-").lowercased()
                if let match = supported.first(where: { locale in
                    locale.identifier(.bcp47).lowercased() == normalized
                        || locale.language.minimalIdentifier.lowercased() == normalized
                }) {
                    resolved = match
                    break
                }
            }
            if resolved == nil {
                for identifier in speechLocaleIdentifiers {
                    let language = Locale.Language(identifier: identifier)
                    let code = (language.languageCode?.identifier ?? "").lowercased()
                    // 中文只在明确地区精确匹配，避免把粤语候选误配到普通话模型。
                    guard !code.isEmpty, code != "zh" else { continue }
                    if let match = supported.first(where: { locale in
                        let supportedCode = (locale.language.languageCode?.identifier ?? "").lowercased()
                        return supportedCode == code
                    }) {
                        resolved = match
                        break
                    }
                }
            }
        }
        guard let locale = resolved else {
            throw TranscriptionError.unsupportedLocale(displayName)
        }
        return TranscriptionEngine(locale: locale, fastResults: fastResults)
    }

    /// 下载系统语音模型、建立输入格式、启动分析会话。
    func prepare() async throws {
        guard !isPrepared else { return }

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        // 由 Speech 框架生成与当前转写模块匹配的格式转换器（内部已含重采样）。
        converter = try await AnalyzerInputConverter.converter(compatibleWith: [transcriber])

        try await analyzer.start(inputSequence: inputStream)

        let transcriber = self.transcriber
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    // 定稿结果做置信度过滤：丢弃明显低置信度的误识别（背景噪音、含混音节等），
                    // 减少错字被送进翻译。volatile（实时原文）不过滤，保持字幕跟手。
                    if result.isFinal,
                       let confidence = Self.averageConfidence(of: result.text),
                       confidence < Self.minimumConfidence {
                        continue
                    }
                    self?.onResult?(text, result.isFinal)
                }
            } catch {
                // 会话结束或取消时结果流会抛错，骨架里直接忽略。
            }
        }
        isPrepared = true
    }

    /// 平均整段文本的每词置信度（0-1）；读不到置信度时返回 nil（不参与过滤，直接放行）。
    private static func averageConfidence(of text: AttributedString) -> Double? {
        var values: [Double] = []
        for run in text.runs {
            if let value = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self] {
                values.append(value)
            }
        }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// 单语言同传的置信度下限：正常识别通常 ≥ 0.84，0.3 作为安全分界，只拦截明显的误识别。
    private static let minimumConfidence: Double = 0.3

    /// 音频线程调用：转换格式并推进分析器。
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        do {
            for input in try converter.convert(buffer, at: nil) {
                inputContinuation.yield(input)
            }
        } catch {
            // 单块转换失败直接丢弃，不中断整个会话。
        }
    }

    /// 结束会话；之后要重开请新建实例。
    func finish() async {
        guard isPrepared else { return }
        isPrepared = false
        resultsTask?.cancel()
        resultsTask = nil
        inputContinuation.finish()
        await analyzer.cancelAndFinishNow()
        converter = nil
    }
}
