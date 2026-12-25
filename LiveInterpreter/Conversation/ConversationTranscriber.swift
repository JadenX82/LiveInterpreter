import AVFoundation
import Foundation
import Speech

enum ConversationTranscriberError: LocalizedError {
    case unsupportedLocale(ConversationLanguage)

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale(let language):
            return "当前设备不支持\(language.displayName)的语音识别模型。"
        }
    }
}

/// 对话 / 自动识别模式的多语言转写：为每种候选语言各建一条独立「通道」（lane），
/// 每条通道一个 `SpeechTranscriber` + 一个 `SpeechAnalyzer` + 一个 `AnalyzerInputConverter`，
/// 并行处理同一路音频。
///
/// 为什么每条通道必须独立 analyzer / converter：
/// 不同语言的 `SpeechTranscriber` 对输入音频格式（采样率 / 声道）要求可能不同，把多个
/// transcriber 塞进同一个 `SpeechAnalyzer`、共用一个 `AnalyzerInputConverter` 时，转换出的
/// 音频往往只匹配其中一个模块，其余模块收不到正确格式的输入、完全不产生结果（甚至每个
/// buffer 都转换失败被丢弃）。独立通道保证每个 transcriber 都拿到自己需要的格式，是自动识别
/// 能否出结果的关键。
///
/// iOS 26+ 的 SpeechTranscriber 没有原生的自动语言检测，每个 transcriber 只认单一语言；
/// 错配语言的 transcriber 会输出“看起来自信”的乱码，因此对定稿文本做字符特征校验 + 置信度
/// 过滤，只接受「文本特征与该通道语言一致 且 置信度足够高」的结果，其余视为乱码丢弃。
final class ConversationTranscriber {
    /// (检测到的语言, 定稿文本)。回调在内部任务上触发，调用方自行切回主线程。
    var onUtterance: ((ConversationLanguage, String) -> Void)?
    /// 实时（非定稿）文本，用于界面逐字刷新。同样在内部任务上触发。
    var onPartial: ((ConversationLanguage, String) -> Void)?

    private struct Lane {
        let language: ConversationLanguage
        let transcriber: SpeechTranscriber
        let analyzer: SpeechAnalyzer
        let inputStream: AsyncStream<AnalyzerInput>
        let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
        var converter: AnalyzerInputConverter?
        var resultsTask: Task<Void, Never>?
    }

    private var lanes: [Lane] = []
    private var isPrepared = false

    init(languages: [ConversationLanguage]) {
        for language in languages {
            let locale = Locale(identifier: language.speechLocaleIdentifier)
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: [.transcriptionConfidence]
            )
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: nil)
            let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
            lanes.append(
                Lane(
                    language: language,
                    transcriber: transcriber,
                    analyzer: analyzer,
                    inputStream: stream,
                    inputContinuation: continuation,
                    converter: nil,
                    resultsTask: nil
                )
            )
        }
    }

    // MARK: - 生命周期

    func prepare() async throws {
        guard !isPrepared else { return }

        // 1) 一次性下载所有语言模型。
        let allTranscribers = lanes.map { $0.transcriber }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: allTranscribers) {
            try await request.downloadAndInstall()
        }

        // 2) 每条通道建立各自的格式转换器（不同语言 transcriber 对输入格式要求不同）。
        for index in lanes.indices {
            lanes[index].converter = try await AnalyzerInputConverter.converter(
                compatibleWith: [lanes[index].transcriber]
            )
        }

        // 3) 启动各通道分析器。
        for index in lanes.indices {
            try await lanes[index].analyzer.start(inputSequence: lanes[index].inputStream)
        }

        // 4) 读取各通道结果。
        for index in lanes.indices {
            let language = lanes[index].language
            let transcriber = lanes[index].transcriber
            let task = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        if result.isFinal {
                            let confidence = Self.averageConfidence(of: result.text)
                            self?.handleFinal(text: text, language: language, confidence: confidence)
                        } else {
                            let partial = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !partial.isEmpty {
                                self?.onPartial?(language, partial)
                            }
                        }
                    }
                } catch {
                    // 会话结束或取消时结果流会抛错，忽略。
                }
            }
            lanes[index].resultsTask = task
        }
        isPrepared = true
    }

    /// 音频线程调用：把 PCM 分别转换格式并推进各通道分析器。
    func append(_ buffer: AVAudioPCMBuffer) {
        for index in lanes.indices {
            guard let converter = lanes[index].converter else { continue }
            do {
                for input in try converter.convert(buffer, at: nil) {
                    lanes[index].inputContinuation.yield(input)
                }
            } catch {
                // 单块转换失败直接丢弃。
            }
        }
    }

    func finish() async {
        guard isPrepared else { return }
        isPrepared = false
        for index in lanes.indices {
            lanes[index].resultsTask?.cancel()
            lanes[index].resultsTask = nil
            lanes[index].inputContinuation.finish()
            await lanes[index].analyzer.cancelAndFinishNow()
            lanes[index].converter = nil
        }
    }

    // MARK: - 自动检测仲裁

    private func handleFinal(text: String, language: ConversationLanguage, confidence: Double?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // 字符特征校验：只接受文本特征与该 transcriber 语言一致的结果。
        guard Self.detectedLanguage(for: trimmed) == language else { return }
        // 置信度过滤：错配语言的 transcriber 会输出低置信度的“乱码”（如英文语音被日文/韩文
        // transcriber 转成假名/谚文、被中文 transcriber 转成汉字），用引擎置信度兜底丢弃。
        if let confidence, confidence < Self.minimumConfidence { return }
        onUtterance?(language, trimmed)
    }

    /// 平均整段文本的每词置信度（0-1）；读不到置信度时返回 nil（不参与过滤，交给字符特征仲裁兜底）。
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

    /// 错配语言乱码的置信度下限：实测匹配语言平均 ≥ 0.84、错配语言 ≤ 0.21，0.3 作为安全分界。
    private static let minimumConfidence: Double = 0.3

    /// 根据字符特征判断一段文本最可能是哪种语言；无法判断时返回 nil。
    static func detectedLanguage(for text: String) -> ConversationLanguage? {
        var han = 0, kana = 0, hangul = 0, latin = 0, letterCount = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            switch value {
            case 0x4E00...0x9FFF: han += 1; letterCount += 1        // 汉字（中 / 日共用）
            case 0x3040...0x30FF: kana += 1; letterCount += 1       // 平假名 / 片假名
            case 0xAC00...0xD7AF: hangul += 1; letterCount += 1     // 谚文
            case 0x41...0x5A, 0x61...0x7A: latin += 1; letterCount += 1  // 拉丁字母
            default: break
            }
        }
        guard letterCount > 0 else { return nil }
        if hangul > 0, hangul >= max(han, latin) { return .korean }
        if kana > 0 { return .japanese }
        if han > latin { return .chinese }
        if latin > han { return .english }
        return nil
    }
}
