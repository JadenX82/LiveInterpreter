import AVFoundation
import Foundation
import Speech

/// 原文「自动识别」：并行运行英语 / 日语 / 韩语三条独立识别通道（`SpeechTranscriber` 只认单一语言），
/// 再用字符特征 + 置信度仲裁出当前说话的语言与文本。
/// 仅在「外语 → 中文」方向使用；中文 → 外语仍由用户手动指定目标语。
final class AutoSourceTranscriber {
    /// (检测到的源语言, 文本, 是否为最终结果)。回调在内部任务上触发，调用方自行切回主线程。
    var onResult: ((SourceLanguage, String, Bool) -> Void)?

    /// 错配语言的乱码置信度下限：匹配语言通常 ≥ 0.84、错配语言 ≤ 0.21，0.3 作为安全分界。
    private static let minimumConfidence: Double = 0.3
    /// 切换语言时，新语言的实时（volatile）结果需距上一次有效结果超过该间隔，避免两种语言互相抢占。
    private static let languageSwitchGrace: TimeInterval = 2.0

    private struct Lane {
        let language: SourceLanguage
        let transcriber: SpeechTranscriber
        let analyzer: SpeechAnalyzer
        let inputStream: AsyncStream<AnalyzerInput>
        let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
        var converter: AnalyzerInputConverter?
        var resultsTask: Task<Void, Never>?
    }

    private var lanes: [Lane] = []
    private var isPrepared = false

    /// 当前生效的语言（用于过滤其他通道的实时结果）。只在 `arbitrationLock` 内读写。
    private let arbitrationLock = NSLock()
    private var activeLanguage: SourceLanguage?
    private var lastAcceptedAt = Date.distantPast

    init(languages: [SourceLanguage] = SourceLanguage.autoDetectCandidates, fastResults: Bool = true) {
        for language in languages {
            let locale = Locale(identifier: language.speechLocaleIdentifier)
            let reporting: Set<SpeechTranscriber.ReportingOption> = fastResults
                ? [.volatileResults, .fastResults]
                : [.volatileResults]
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: reporting,
                attributeOptions: [.transcriptionConfidence]
            )
            let analyzer = SpeechAnalyzer(
                modules: [transcriber],
                options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
            )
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

        // 1) 一次性下载所有候选语言的语音模型。
        let transcribers = lanes.map { $0.transcriber }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: transcribers) {
            try await request.downloadAndInstall()
        }

        // 2) 每条通道建立各自的格式转换器并启动分析器（不同语言对输入格式要求可能不同）。
        for index in lanes.indices {
            lanes[index].converter = try await AnalyzerInputConverter.converter(
                compatibleWith: [lanes[index].transcriber]
            )
            try await lanes[index].analyzer.start(inputSequence: lanes[index].inputStream)
        }

        // 3) 读取各通道结果。
        for index in lanes.indices {
            let language = lanes[index].language
            let transcriber = lanes[index].transcriber
            let task = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        self?.handle(
                            text: text,
                            isFinal: result.isFinal,
                            attributed: result.text,
                            language: language
                        )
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
        arbitrationLock.lock()
        activeLanguage = nil
        lastAcceptedAt = .distantPast
        arbitrationLock.unlock()
    }

    // MARK: - 仲裁

    private func handle(text: String, isFinal: Bool, attributed: AttributedString, language: SourceLanguage) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // 字符特征校验：只接受与该通道语言一致的结果（日文含假名、韩文含谚文、英文含拉丁字母）。
        guard Self.detectedLanguage(for: trimmed) == language else { return }
        // 过短结果不参与仲裁：错配语言的通道常吐 1 个假名 / 1 个字母的乱码
        // （实测英语语音下日语通道只给出「あ」），这类结果一旦被接受就会把错误语言锁成当前语言，
        // 并不断刷新 lastAcceptedAt，把正确语言的输出一直挡在切换冷静期之外。
        guard Self.isSubstantial(trimmed) else { return }
        // 置信度过滤：错配语言的通道会输出低置信度的“乱码”。
        if let confidence = Self.averageConfidence(of: attributed), confidence < Self.minimumConfidence {
            return
        }

        if !isFinal {
            let now = Date()
            arbitrationLock.lock()
            let canAccept: Bool
            if let active = activeLanguage, active != language {
                canAccept = now.timeIntervalSince(lastAcceptedAt) >= Self.languageSwitchGrace
            } else {
                canAccept = true
            }
            if canAccept {
                activeLanguage = language
                lastAcceptedAt = now
            }
            arbitrationLock.unlock()
            guard canAccept else { return }
        } else {
            arbitrationLock.lock()
            activeLanguage = language
            lastAcceptedAt = Date()
            arbitrationLock.unlock()
        }

        onResult?(language, trimmed, isFinal)
    }

    /// 平均整段文本的每词置信度（0-1）；读不到置信度时返回 nil（交给字符特征仲裁兜底）。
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

    /// 结果是否足够“实质”，可用于判定 / 切换语言：
    /// 日语至少 2 个假名、韩语至少 2 个谚文、英语至少 4 个拉丁字母；更短的片段（如单个「あ」「a」）视为噪声。
    private static func isSubstantial(_ text: String) -> Bool {
        var kana = 0, hangul = 0, latin = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            switch value {
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF: hangul += 1
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            default: break
            }
        }
        if kana >= 2 || hangul >= 2 || latin >= 4 { return true }
        return false
    }

    /// 根据字符特征判断一段文本属于哪种外语；无法判断时返回 nil。
    static func detectedLanguage(for text: String) -> SourceLanguage? {
        var han = 0, kana = 0, hangul = 0, latin = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            switch value {
            case 0x4E00...0x9FFF: han += 1
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF: hangul += 1
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            default: break
            }
        }
        if hangul > 0, hangul >= max(han, latin) { return .korean }
        if kana > 0 { return .japanese }
        if latin > 0, latin >= han { return .english }
        return nil
    }
}
