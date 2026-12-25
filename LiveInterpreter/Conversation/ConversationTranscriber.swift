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

/// 对话模式的多语言转写：并行运行中 / 英 / 日 / 韩四个 SpeechTranscriber，
/// 用字符特征仲裁「自动检测」当前说话语言，输出定稿文本。
///
/// iOS 26+ 的 SpeechTranscriber 没有原生的自动语言检测，每个 transcriber 只认单一语言；
/// 错配语言的 transcriber 会输出“看起来自信”的乱码，因此这里对每句定稿文本做字符特征校验，
/// 只接受「文本特征 == 该 transcriber 语言」的结果，其余视为乱码丢弃。
///
/// 已知限制：中文与日文共享汉字，纯汉字文本会被中文 transcriber 收下；日文语音通常会让
/// 日文 transcriber 输出含假名的文本（判为日文），但中文 transcriber 可能把日语识别成汉字。
/// 真机测试若发现中↔日混淆，再引入更严格的仲裁。
final class ConversationTranscriber {
    /// (检测到的语言, 定稿文本)。回调在内部任务上触发，调用方自行切回主线程。
    var onUtterance: ((ConversationLanguage, String) -> Void)?
    /// 实时（非定稿）文本，用于界面逐字刷新。同样在内部任务上触发。
    var onPartial: ((ConversationLanguage, String) -> Void)?

    private var transcribers: [ConversationLanguage: SpeechTranscriber] = [:]
    private let analyzer: SpeechAnalyzer
    private var converter: AnalyzerInputConverter?
    private let inputStream: AsyncStream<AnalyzerInput>
    private let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private var resultsTasks: [Task<Void, Never>] = []
    private var isPrepared = false

    init(languages: [ConversationLanguage]) {
        var modules: [SpeechTranscriber] = []
        for language in languages {
            let locale = Locale(identifier: language.speechLocaleIdentifier)
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: [.transcriptionConfidence]
            )
            transcribers[language] = transcriber
            modules.append(transcriber)
        }
        self.analyzer = SpeechAnalyzer(modules: modules, options: nil)

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.inputStream = stream
        self.inputContinuation = continuation
    }

    // MARK: - 生命周期

    func prepare() async throws {
        guard !isPrepared else { return }
        let modules = Array(transcribers.values)

        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }

        converter = try await AnalyzerInputConverter.converter(compatibleWith: modules)

        try await analyzer.start(inputSequence: inputStream)

        for (language, transcriber) in transcribers {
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
            resultsTasks.append(task)
        }
        isPrepared = true
    }

    /// 音频线程调用：把麦克风 PCM 转换格式并推进分析器。
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        do {
            for input in try converter.convert(buffer, at: nil) {
                inputContinuation.yield(input)
            }
        } catch {
            // 单块转换失败直接丢弃。
        }
    }

    func finish() async {
        guard isPrepared else { return }
        isPrepared = false
        for task in resultsTasks {
            task.cancel()
        }
        resultsTasks.removeAll()
        inputContinuation.finish()
        await analyzer.cancelAndFinishNow()
        converter = nil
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
