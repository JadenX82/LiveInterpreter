import AVFoundation
import Foundation
import Speech

/// 原文「自动识别」：并行运行英语 / 日语 / 韩语三条独立识别通道（`SpeechTranscriber` 只认单一语言），
/// 再用字符特征 + 置信度仲裁出当前说话的语言与文本。
/// 仅在「外语 → 中文」方向使用；中文 → 外语仍由用户手动指定目标语。
final class AutoSourceTranscriber {
    /// (检测到的源语言, 文本, 是否为最终结果)。回调在内部任务上触发，调用方自行切回主线程。
    var onResult: ((SourceLanguage, String, Bool) -> Void)?

    /// 错配语言的乱码置信度上限很低（实测 ≤ 0.21），匹配语言通常 ≥ 0.84。
    /// 当前语言沿用结果的门槛较低，避免弱读被漏掉；首次判定 / 切换语言要求更高门槛。
    private static let keepConfidence: Double = 0.3
    private static let switchConfidence: Double = 0.5
    /// 读不到置信度属性时的中性估计；此时切换改用「连续多次一致」来判定。
    private static let neutralConfidence: Double = 0.6
    /// 当前语言超过该时长没有可信结果，视为已停说，允许其他语言接管。
    private static let activeFreshness: TimeInterval = 1.5
    /// 连续挑战计数的时间窗口：两次一致间隔超过该值则重新计数。
    private static let challengerWindow: TimeInterval = 2.5
    /// 当前语言仍在活跃产出时，新语言的置信度需高出该幅度才允许切换。
    private static let switchAdvantage: Double = 0.1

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
    private var activeConfidence: Double = 0
    private var activeLastAt = Date.distantPast
    /// 正在挑战当前语言的候选语言与连续一致次数。
    private var challenger: SourceLanguage?
    private var challengerCount = 0
    private var challengerLastAt = Date.distantPast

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
        activeConfidence = 0
        activeLastAt = .distantPast
        challenger = nil
        challengerCount = 0
        challengerLastAt = .distantPast
        arbitrationLock.unlock()
    }

    // MARK: - 仲裁

    private func handle(text: String, isFinal: Bool, attributed: AttributedString, language: SourceLanguage) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // 字符特征校验：只接受与该通道语言一致的结果（日文含假名、韩文含谚文、英文含拉丁字母）。
        guard Self.detectedLanguage(for: trimmed) == language else { return }
        // 过短结果不参与仲裁：错配语言的通道常吐 1 个假名 / 1 个字母的乱码
        // （实测英语语音下日语通道只给出「あ」），一旦被接受就会把错误语言锁成当前语言。
        guard Self.isSubstantial(trimmed) else { return }

        let measured = Self.averageConfidence(of: attributed)
        let confidence = measured ?? Self.neutralConfidence
        guard arbitrate(
            language: language,
            confidence: confidence,
            isFinal: isFinal,
            hasMeasuredConfidence: measured != nil
        ) else { return }

        onResult?(language, trimmed, isFinal)
    }

    /// 决定这次结果是否采信、是否切换当前语言。
    /// 思路：当前语言「宽进」（刷新活跃时间即可继续沿用），换语言「严出」——
    /// 新语言要置信度更高且连续多次一致，或当前语言已经停说，才允许切换。
    /// 这样英语语音下日语 / 韩语通道的偶尔乱码（低置信度）就无法抢占当前语言。
    private func arbitrate(
        language: SourceLanguage,
        confidence: Double,
        isFinal: Bool,
        hasMeasuredConfidence: Bool
    ) -> Bool {
        let now = Date()
        arbitrationLock.lock()
        defer { arbitrationLock.unlock() }

        // 1) 就是当前语言：按较低门槛沿用，按时刷新活跃时间与置信度。
        if activeLanguage == language {
            guard confidence >= Self.keepConfidence || isFinal else { return false }
            challenger = nil
            challengerCount = 0
            activeLastAt = now
            activeConfidence = activeConfidence == 0
                ? confidence
                : activeConfidence * 0.6 + confidence * 0.4
            return true
        }

        // 2) 首次判定或切换：要求更高的置信度。
        guard confidence >= Self.switchConfidence else { return false }
        let activeAge = now.timeIntervalSince(activeLastAt)
        let activeFresh = activeLanguage != nil && activeAge < Self.activeFreshness
        let hasAdvantage = !hasMeasuredConfidence || confidence >= activeConfidence + Self.switchAdvantage
        // 当前语言仍在持续产出可信结果、新语言又没明显更高置信度：视为错配通道的干扰。
        guard !activeFresh || hasAdvantage else {
            challenger = nil
            challengerCount = 0
            return false
        }

        if challenger == language, now.timeIntervalSince(challengerLastAt) < Self.challengerWindow {
            challengerCount += 1
        } else {
            challenger = language
            challengerCount = 1
        }
        challengerLastAt = now

        // 首次判定只需一次高置信结果；切换需要连续两次一致（读不到置信度时三次），
        // 但当前语言已停说且新语言置信度很高时，一次即可接管。
        let needed = activeLanguage == nil ? 1 : (hasMeasuredConfidence ? 2 : 3)
        let strongTakeover = !activeFresh && hasMeasuredConfidence && confidence >= 0.8
        guard challengerCount >= needed || strongTakeover else { return false }

        activeLanguage = language
        activeConfidence = confidence
        activeLastAt = now
        challenger = nil
        challengerCount = 0
        return true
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
    /// 按主导文字系统判断，句子里夹少量外来词不影响结论：
    /// 例如英语句子里混进一个假名时，仍判为英语而不是日语。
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
        if hangul >= 2, hangul >= max(han, latin) { return .korean }
        if kana >= 2, kana + han >= latin { return .japanese }
        if latin >= 4, latin > han + kana + hangul { return .english }
        return nil
    }
}
