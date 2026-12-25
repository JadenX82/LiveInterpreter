import AVFoundation
import Combine
import Foundation
import Speech
import Translation

enum InterpreterError: LocalizedError {
    case speechNotAuthorized
    case translationNotInstalled
    case translationUnsupported

    var errorDescription: String? {
        switch self {
        case .speechNotAuthorized:
            return "未获得语音识别权限，请到系统设置里允许“耳译”使用语音识别。"
        case .translationNotInstalled:
            return "英→中翻译语言包尚未安装，请先在首页点“下载 / 准备英→中语言包”。"
        case .translationUnsupported:
            return "当前系统不支持英语到简体中文的翻译。"
        }
    }
}

/// 编排层：采集 → 转写 → 翻译 → 实时活动 → 播报（压低原声）。
@MainActor
final class Interpreter: ObservableObject {
    enum Status: Equatable {
        case idle
        case preparing
        case listening
        case paused
        case failed(String)
    }

    struct Line: Identifiable, Equatable {
        let id = UUID()
        let english: String
        let chinese: String

        init(english: String, chinese: String) {
            self.english = english
            self.chinese = chinese
        }
    }

    /// 已定稿、等待翻译的句子；记录定稿时刻，用于诊断端到端延迟。
    private struct PendingSentence: Sendable {
        let text: String
        let finalizedAt: Date
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lines: [Line] = []
    @Published private(set) var liveEnglish = ""
    @Published var errorMessage: String?

    private let capture = SystemAudioCapture()
    private let translator = TranslationEngine()
    private let player = SpeechPlayer()
    private let liveActivity = LiveActivityController()
    let diagnostics = DiagnosticsStore()

    private var engine: TranscriptionEngine?
    private var pipelineTask: Task<Void, Never>?
    private var sentenceContinuation: AsyncStream<PendingSentence>.Continuation?
    private var controlObserver: NSObjectProtocol?

    var isBusy: Bool {
        switch status {
        case .preparing, .listening, .paused:
            return true
        case .idle, .failed:
            return false
        }
    }

    init() {
        player.onStart = { [weak self] id in
            self?.diagnostics.markSpoken(id)
        }
        player.onFinish = { [weak self] id in
            self?.diagnostics.markFinished(id)
        }
        player.onDrop = { [weak self] id in
            self?.diagnostics.markDropped(id)
        }

        // 灵动岛 / 锁屏按钮（LiveActivityIntent）会 post 这条通知。
        controlObserver = NotificationCenter.default.addObserver(
            forName: .interpreterControl,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?["command"] as? String,
                  let command = InterpreterCommand(rawValue: raw)
            else { return }
            Task { @MainActor [weak self] in
                await self?.handle(command)
            }
        }
    }

    deinit {
        if let controlObserver {
            NotificationCenter.default.removeObserver(controlObserver)
        }
    }

    // MARK: - 生命周期

    func start() async {
        guard !isBusy else { return }
        status = .preparing
        errorMessage = nil
        liveEnglish = ""

        do {
            try await ensureSpeechAuthorization()
            try await ensureTranslationAvailable()

            let transcription = try await TranscriptionEngine.makeEnglish()
            transcription.onResult = { [weak self] text, isFinal in
                Task { @MainActor [weak self] in
                    self?.handleTranscript(text, isFinal: isFinal)
                }
            }
            try await transcription.prepare()
            engine = transcription

            // 已定稿的句子按顺序进入翻译队列（AsyncStream 保证 FIFO）。
            let (stream, continuation) = AsyncStream.makeStream(of: PendingSentence.self)
            sentenceContinuation = continuation
            pipelineTask = Task { [weak self] in
                for await sentence in stream {
                    await self?.translateAndSpeak(sentence)
                }
            }

            // 播报译文时压低其他 App；仅在本 App 真正发声时生效。
            try player.activateSession()

            capture.onBuffer = { [weak transcription] buffer in
                transcription?.append(buffer)
            }
            capture.onStarted = { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.captureDidStart()
                }
            }
            capture.onStopped = { [weak self] error in
                Task { @MainActor [weak self] in
                    await self?.captureDidStop(error)
                }
            }

            // 弹出系统共享面板；用户确认“整个屏幕”后才真正开始采集。
            capture.presentPicker()
        } catch {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
            await cleanup()
        }
    }

    func pause() async {
        guard status == .listening else { return }
        player.stop()
        status = .paused
        await liveActivity.setPaused(true)
    }

    func resume() async {
        guard status == .paused else { return }
        status = .listening
        await liveActivity.setPaused(false)
    }

    func stop() async {
        await cleanup()
        status = .idle
    }

    // MARK: - 采集回调

    private func captureDidStart() async {
        guard status == .preparing else { return }
        status = .listening
        await liveActivity.start()
    }

    private func captureDidStop(_ error: Error?) async {
        guard status == .preparing || status == .listening || status == .paused else { return }
        await cleanup()
        if let error {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
        } else {
            status = .idle
        }
    }

    // MARK: - 转写 → 翻译 → 播报

    private func handleTranscript(_ raw: String, isFinal: Bool) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        liveEnglish = text
        if isFinal {
            sentenceContinuation?.yield(PendingSentence(text: text, finalizedAt: Date()))
        }
    }

    private func translateAndSpeak(_ sentence: PendingSentence) async {
        guard status == .listening else {
            diagnostics.noteDrop()
            return
        }
        do {
            let chinese = try await translator.translate(sentence.text)
            guard !chinese.isEmpty, status == .listening else {
                diagnostics.noteDrop()
                return
            }

            let translatedAt = Date()
            lines.append(Line(english: sentence.text, chinese: chinese))
            if lines.count > 60 {
                lines.removeFirst(lines.count - 60)
            }

            let traceID = diagnostics.record(
                english: sentence.text,
                chinese: chinese,
                finalizedAt: sentence.finalizedAt,
                translatedAt: translatedAt
            )

            // 按句更新实时活动：每 2–4 秒一次，不做逐字刷新。
            await liveActivity.update(english: sentence.text, chinese: chinese)
            player.speak(chinese, id: traceID)
        } catch {
            diagnostics.noteDrop()
            errorMessage = "翻译失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 控制

    private func handle(_ command: InterpreterCommand) async {
        switch command {
        case .pause:
            await pause()
        case .resume:
            await resume()
        case .stop:
            await stop()
        }
    }

    private func cleanup() async {
        // 先摘掉回调，避免停止采集时再次触发 onStopped 形成递归。
        capture.onBuffer = nil
        capture.onStarted = nil
        capture.onStopped = nil
        await capture.stop()
        capture.flushPendingAudio()

        sentenceContinuation?.finish()
        sentenceContinuation = nil
        pipelineTask?.cancel()
        pipelineTask = nil

        await engine?.finish()
        engine = nil

        player.stop()
        player.deactivateSession()
        await liveActivity.end()

        liveEnglish = ""
    }

    // MARK: - 前置检查

    private func ensureSpeechAuthorization() async throws {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return }

        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard granted == .authorized else {
            throw InterpreterError.speechNotAuthorized
        }
    }

    private func ensureTranslationAvailable() async throws {
        let status = await LanguageAvailability().status(from: TranslationPair.source, to: TranslationPair.target)
        switch status {
        case .installed:
            return
        case .supported:
            throw InterpreterError.translationNotInstalled
        case .unsupported:
            throw InterpreterError.translationUnsupported
        @unknown default:
            throw InterpreterError.translationUnsupported
        }
    }
}
