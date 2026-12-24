import AVFoundation
import Foundation
import Speech

enum TranscriptionError: LocalizedError {
    case unsupportedLocale
    case noAudioFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale:
            return "当前设备不支持英语（美国）的语音识别模型。"
        case .noAudioFormat:
            return "无法获取语音分析所需的音频格式。"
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

    init(locale: Locale) {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: [.audioTimeRange]
        )
        self.transcriber = transcriber
        self.analyzer = SpeechAnalyzer(modules: [transcriber])

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.inputStream = stream
        self.inputContinuation = continuation
    }

    /// 解析出设备支持的 en-US 资源，再创建引擎。
    static func makeEnglish() async throws -> TranscriptionEngine {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw TranscriptionError.unsupportedLocale
        }
        return TranscriptionEngine(locale: locale)
    }

    /// 下载系统语音模型、建立输入格式、启动分析会话。
    func prepare() async throws {
        guard !isPrepared else { return }

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriptionError.noAudioFormat
        }
        converter = AnalyzerInputConverter(analyzerFormat: format)

        try await analyzer.start(inputSequence: inputStream)

        let transcriber = self.transcriber
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    self?.onResult?(text, result.isFinal)
                }
            } catch {
                // 会话结束或取消时结果流会抛错，骨架里直接忽略。
            }
        }
        isPrepared = true
    }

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
