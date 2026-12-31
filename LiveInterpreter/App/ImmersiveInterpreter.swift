import AVFoundation
import Foundation
import Speech
import Translation
import UIKit

/// 沉浸式翻译浮窗：独立的「采集音源 → 转写 → 翻译 → 浮窗显示」功能。
/// 采集视频、播客、直播等正在播放的声音（系统共享面板选来源），只采声音、不采画面；
/// 与同声同传互斥（两者都占用系统音频采集），但不播报，
/// 只把「原文 + 译文」悬浮到画中画，并在灵动岛 / 锁屏显示运行状态。识别与翻译复用同一套系统 Speech + Translation 引擎，
/// 译文固定为简体中文。
@MainActor
final class ImmersiveInterpreter: ObservableObject {
    enum Status: Equatable {
        case idle
        case preparing
        case listening
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    /// 实时（未定稿）原文，浮窗里跟手显示。
    @Published private(set) var liveSource = ""
    /// 实时原文（未去重/未处理），供临时翻译使用。
    private var liveRawSource = ""
    @Published var errorMessage: String?

    /// 画中画浮窗（渲染原文 + 译文）。
    let pip = SubtitlePipController()
    /// 灵动岛 / 锁屏状态卡片（只显示状态，不显示字幕）。
    private let liveActivity = LiveActivityController()
    /// 本次会话的语言方向描述，供采集开始后在灵动岛显示。
    private var activeLanguagePair = ""
    /// 是否启用源语言自动识别（仅外语 → 中文）。
    private var activeAutoDetect = false
    /// 自动识别当前生效的语言（临时翻译按它取对应翻译引擎）。
    private var activeDetectedLanguage: SourceLanguage = .english

    private let capture = SystemAudioCapture()
    /// 后台静音保活：只混音、不压低正在播放的原声；避免切到其他 App 后本 App 被挂起导致转写中断。
    /// 会话模式与画中画保持一致（moviePlayback），不切换 spokenAudio，避免让其他播放中的音频被暂停。
    private let keepAlive = AudioKeepAlive(categoryOptions: [.mixWithOthers], sessionMode: .default)
    private var engine: TranscriptionEngine?
    /// 自动识别时的多语言并行识别器。
    private var autoEngine: AutoSourceTranscriber?
    /// 各源语言对应的定稿翻译引擎。
    private var translators: [SourceLanguage: TranslationEngine] = [:]
    /// 各源语言对应的实时原文预览翻译引擎：与定稿翻译分开，避免临时请求堵塞定稿队列、也避免同一会话并发调用。
    private var previewTranslators: [SourceLanguage: TranslationEngine] = [:]
    private var pipelineTask: Task<Void, Never>?
    private var sentenceContinuation: AsyncStream<(language: SourceLanguage, text: String)>.Continuation?
    private var pendingFinalText = ""
    private var pendingFinalLanguage: SourceLanguage = .english
    /// cleanup 是否正在执行，避免画中画关闭回调与采集停止回调并发重入。
    private var isCleaningUp = false
    /// 最近一次收到识别文本的时间：用于识别「切换到新的音视频」。
    private var lastTranscriptAt = Date.distantPast
    /// 语音停顿超过该时长后再次出现语音，视为切到了新的音视频内容，清空上一段字幕。
    private static let newContentSilenceGap: TimeInterval = 4
    private var flushTask: Task<Void, Never>?
    /// 画中画启动超时诊断任务。
    private var pipStartTimeoutTask: Task<Void, Never>?

    /// 最近一次译文（仅用于日志/去重）。
    private var currentTranslation = ""

    /// 实时原文的临时翻译状态：volatile 原文变化后节流翻译，先给浮窗译文让用户即时看到效果。
    private var provisionalTask: Task<Void, Never>?
    private var provisionalDirty = false
    /// 每次定稿 / 重置时自增，正在进行的临时翻译返回后据此丢弃过期结果。
    private var provisionalGeneration = 0
    private var lastProvisionalSource = ""
    private var didLogFirstVolatile = false
    private static let provisionalDebounceMilliseconds: UInt64 = 220

    init() {
        // 画中画启动失败时转发到本对象，让界面能显示具体错误。
        pip.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorMessage = "浮窗启动失败：\(message)"
            }
        }
        // 灵动岛 / 锁屏按钮：结束本次沉浸式翻译。
        liveActivity.onCommand = { [weak self] command in
            guard command == .stop else { return }
            Task { @MainActor [weak self] in
                guard let self, self.liveActivity.isActive else { return }
                await self.stop()
            }
        }
        // 画中画被用户手动关闭或系统意外退出：正常结束后台采集与翻译，不弹窗、不震动。
        pip.onDidStop = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handlePictureInPictureClosed()
            }
        }
    }

    /// 画中画被关闭：停止采集与翻译并结束实时活动，不弹窗、不震动。
    /// App 内点「结束」与在画中画上按关闭都走这里收尾。
    private func handlePictureInPictureClosed() async {
        guard isBusy, !isCleaningUp else { return }
        pip.log("画中画已关闭，停止采集并结束本次翻译")
        await cleanup()
        status = .idle
        errorMessage = nil
    }

    var isBusy: Bool {
        switch status {
        case .preparing, .listening: return true
        case .idle, .failed: return false
        }
    }

    // MARK: - 生命周期

    /// 开启沉浸式浮窗（同步入口，必须在用户手势链里调用）。
    /// 关键时序：startPictureInPicture 要求 App 的 UIScene 处于 foregroundActive。
    /// 若在画中画启动途中弹出共享面板 / 授权弹窗，App 会切到 inactive，导致画中画启动被系统
    /// 拒绝（表现就是“开关开了但浮窗不出现”）。因此这里先同步拉起画中画，等它真正启动成功
    /// （didStart 回调）后再弹共享面板；启动失败则不弹面板、直接透出错误。
    func begin(sourceLanguage: SourceLanguage, direction: TranslationDirection = .foreignToChinese, autoDetect: Bool = false) {
        guard !isBusy else { return }
        status = .preparing
        errorMessage = nil
        let auto = autoDetect && direction == .foreignToChinese
        activeAutoDetect = auto
        activeDetectedLanguage = sourceLanguage
        activeLanguagePair = auto ? "自动识别 → \(TranslationDirection.chineseDisplayName)" : sourceLanguage.pairTitle(direction: direction)
        liveSource = ""
        liveRawSource = ""
        currentTranslation = ""
        didLogFirstVolatile = false
        lastTranscriptAt = Date()
        cancelProvisionalTranslation()
        pip.resetSubtitles()

        // 画中画启动成功后才弹共享面板，避免面板打断画中画启动。
        pip.onDidStart = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipStartTimeoutTask?.cancel()
                self.pipStartTimeoutTask = nil
                guard self.status == .preparing else { return }
                await self.prepareAndPresent(sourceLanguage: sourceLanguage, direction: direction)
            }
        }

        // 画中画启动失败：透出错误，不弹共享面板。
        pip.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipStartTimeoutTask?.cancel()
                self.pipStartTimeoutTask = nil
                self.errorMessage = "浮窗启动失败：\(message)"
                self.status = .failed(message)
            }
        }

        // 超时诊断：若 5 秒内系统既未回调启动成功、也未回调失败，说明画中画被静默拒绝，
        // 提示用户查看诊断日志定位。
        pipStartTimeoutTask?.cancel()
        pipStartTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            if self.status == .preparing, !self.pip.isActive, self.pip.lastErrorMessage == nil {
                self.errorMessage = "画中画启动无响应（系统未回调），请点「画中画诊断」查看并反馈日志。"
            }
        }

        if pip.isActive {
            // 画中画已在运行：直接弹共享面板。
            Task { [weak self] in
                await self?.prepareAndPresent(sourceLanguage: sourceLanguage, direction: direction)
            }
        } else {
            // 同步拉起画中画：确保 startPictureInPicture 在用户手势链、App foregroundActive 时被调用。
            pip.start()
        }
    }

    /// 异步完成剩余初始化：授权 → 建引擎 → 弹共享面板选音源。
    private func prepareAndPresent(sourceLanguage: SourceLanguage, direction: TranslationDirection) async {
        pip.log("准备音视频翻译：\(activeLanguagePair)")
        do {
            try await ensureSpeechAuthorization()
            if activeAutoDetect {
                for candidate in SourceLanguage.autoDetectCandidates {
                    try await ensureTranslationAvailable(for: candidate, direction: .foreignToChinese)
                }

                let auto = AutoSourceTranscriber(languages: SourceLanguage.autoDetectCandidates, fastResults: true)
                auto.onResult = { [weak self] detected, text, isFinal in
                    Task { @MainActor [weak self] in
                        self?.handleTranscript(text, isFinal: isFinal, language: detected)
                    }
                }
                try await auto.prepare()
                autoEngine = auto
                engine = nil
                var map: [SourceLanguage: TranslationEngine] = [:]
                var previewMap: [SourceLanguage: TranslationEngine] = [:]
                for candidate in SourceLanguage.autoDetectCandidates {
                    map[candidate] = TranslationEngine(source: candidate, direction: .foreignToChinese)
                    previewMap[candidate] = TranslationEngine(source: candidate, direction: .foreignToChinese)
                }
                translators = map
                previewTranslators = previewMap
                pip.log("语音识别（自动识别：英语 / 日语 / 韩语）与翻译引擎就绪")

                // 定稿句子按顺序进入翻译队列（AsyncStream 保证 FIFO），携带对应语言的翻译引擎。
                let (stream, continuation) = AsyncStream.makeStream(of: (language: SourceLanguage, text: String).self)
                sentenceContinuation = continuation
                pipelineTask = Task { [weak self] in
                    for await item in stream {
                        await self?.translateAndShow(item.text, language: item.language)
                    }
                }

                capture.onBuffer = { buffer in
                    auto.append(buffer)
                }
            } else {
                try await ensureTranslationAvailable(for: sourceLanguage, direction: direction)
                let transcription = try await TranscriptionEngine.make(
                    speechLocaleIdentifiers: sourceLanguage.sourceSpeechLocaleIdentifierCandidates(direction: direction),
                    displayName: sourceLanguage.sourceDisplayName(direction: direction),
                    fastResults: true
                )
                transcription.onResult = { [weak self] text, isFinal in
                    Task { @MainActor [weak self] in
                        self?.handleTranscript(text, isFinal: isFinal, language: sourceLanguage)
                    }
                }
                try await transcription.prepare()
                engine = transcription
                autoEngine = nil
                translators = [sourceLanguage: TranslationEngine(source: sourceLanguage, direction: direction)]
                previewTranslators = [sourceLanguage: TranslationEngine(source: sourceLanguage, direction: direction)]
                pip.log("语音识别与翻译引擎就绪")

                // 定稿句子按顺序进入翻译队列（AsyncStream 保证 FIFO）。
                let (stream, continuation) = AsyncStream.makeStream(of: (language: SourceLanguage, text: String).self)
                sentenceContinuation = continuation
                pipelineTask = Task { [weak self] in
                    for await item in stream {
                        await self?.translateAndShow(item.text, language: item.language)
                    }
                }

                capture.onBuffer = { buffer in
                    transcription.append(buffer)
                }
            }
            capture.onCaptureStarting = { [weak self] in
                let other = AVAudioSession.sharedInstance().isOtherAudioPlaying
                Task { @MainActor [weak self] in
                    self?.pip.log("共享已确认，开始采集（otherAudio=\(other)）")
                }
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
            capture.onLog = { [weak self] message in
                Task { @MainActor in
                    self?.pip.log("采集：\(message)")
                }
            }
            capture.prepareAttempt = { [weak self] attempt in
                // 画中画启动时音频会话是 .playback + .moviePlayback；开始采集前按尝试顺序切换模式，
                // 兼容系统音频采集与画中画共存（default → spokenAudio → moviePlayback）。
                let session = AVAudioSession.sharedInstance()
                let modes: [AVAudioSession.Mode] = [.default, .spokenAudio, .moviePlayback]
                let names = ["default", "spokenAudio", "moviePlayback"]
                let index = min(max(attempt, 0), modes.count - 1)
                do {
                    try session.setCategory(.playback, mode: modes[index], options: [.mixWithOthers])
                    try session.setActive(true)
                    let message = "音频会话：.playback + .\(names[index]) + .mixWithOthers"
                    Task { @MainActor in self?.pip.log(message) }
                } catch {
                    let message = "音频会话配置失败：\(error.localizedDescription)"
                    Task { @MainActor in self?.pip.log(message) }
                }
            }

            capture.presentPicker()
        } catch {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
            await cleanup()
        }
    }

    func stop() async {
        pipStartTimeoutTask?.cancel()
        pipStartTimeoutTask = nil
        // 与在画中画上按关闭完全同一套逻辑：只请求系统关闭浮窗，
        // 等 didStop 回调后由 onDidStop → handlePictureInPictureClosed 统一收尾。
        if pip.stop() { return }
        // 没有浮窗时（启动失败 / 未启动）直接清理。
        await cleanup()
        status = .idle
    }

    // MARK: - 采集回调

    private func captureDidStart() async {
        guard status == .preparing else { return }
        status = .listening
        // 采集真正开始后再启动后台保活，保证切到视频/播客 App 后转写与翻译不被系统中断。
        let session = AVAudioSession.sharedInstance()
        let otherBefore = session.isOtherAudioPlaying
        keepAlive.start()
        let otherAfter = session.isOtherAudioPlaying
        pip.log("音源采集已开始（后台保活已启动，otherAudio=\(otherBefore)→\(otherAfter)）")
        await liveActivity.start(feature: .immersive, languagePair: activeLanguagePair)
    }

    private func captureDidStop(_ error: Error?) async {
        guard status == .preparing || status == .listening else { return }
        if let error {
            pip.log("采集停止（错误）：\(error.localizedDescription)")
        }
        await cleanup()
        if let error {
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
        } else {
            status = .idle
        }
    }

    // MARK: - 转写 → 翻译 → 浮窗

    private func handleTranscript(_ raw: String, isFinal: Bool, language: SourceLanguage) {
        switch status {
        case .preparing, .listening: break
        case .idle, .failed: return
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        // 语音停顿一段时间后重新出现内容：视为切到了新的音视频，先清空上一段内容的字幕，
        // 避免旧视频的字幕一直留在浮窗里与新内容混在一起。
        let now = Date()
        if status == .listening,
           lastTranscriptAt != .distantPast,
           now.timeIntervalSince(lastTranscriptAt) >= Self.newContentSilenceGap {
            resetSubtitlesForNewContent()
        }
        lastTranscriptAt = now

        if language != activeDetectedLanguage {
            activeDetectedLanguage = language
            if activeAutoDetect {
                pip.log("自动识别语言：\(language.displayName)")
            }
            cancelProvisionalTranslation()
        }
        liveRawSource = text
        liveSource = text
        if isFinal {
            // 定稿：临时译文作废（世代自增丢弃在途结果），由定稿翻译队列负责最终译文。
            provisionalGeneration += 1
            provisionalDirty = false
            lastProvisionalSource = ""
            pip.log("转写定稿（\(text.count)字）：\(Self.preview(text))")
            if pip.isActive {
                pip.updateLiveSource(text)
            }
            enqueueFinal(text, language: language)
        } else {
            if !didLogFirstVolatile {
                didLogFirstVolatile = true
                pip.log("收到实时原文：\(Self.preview(text))")
            }
            // 未定稿：原文立即进原文区，并异步翻译出临时译文进译文区，不等整句定稿。
            if pip.isActive {
                pip.updateLiveSource(text)
                scheduleProvisionalTranslation()
            }
        }
    }

    /// 把 final 文本并入待翻译缓冲：句末标点或足够长的句子立即翻译，短碎句等一个合并窗口。
    /// 与同传同策略，保证翻译准确率；浮窗不播报，合并窗口略短，出译文更快。
    private func enqueueFinal(_ text: String, language: SourceLanguage) {
        let merged: String
        if pendingFinalText.isEmpty {
            merged = text
        } else {
            merged = Self.mergeText(pendingFinalText, text)
        }
        pendingFinalText = merged
        pendingFinalLanguage = language

        flushTask?.cancel()
        if Self.hasSentenceEnding(text) || Self.perceivedLength(merged) >= Self.flushLengthThreshold {
            flushFinal()
        } else {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Self.mergeWindowMilliseconds))
                guard !Task.isCancelled else { return }
                self?.flushFinal()
            }
        }
    }

    private func flushFinal() {
        flushTask?.cancel()
        flushTask = nil
        let text = pendingFinalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = pendingFinalLanguage
        pendingFinalText = ""
        guard !text.isEmpty else { return }
        sentenceContinuation?.yield((language: language, text: text))
    }

    private func flushPendingFinal() {
        flushTask?.cancel()
        flushTask = nil
        pendingFinalText = ""
    }

    // MARK: - 实时预览翻译（volatile → 临时译文）

    /// 收到新的实时原文后触发预览翻译：220ms 防抖合并高频 volatile 更新；
    /// 同一时间只保留一个翻译循环，循环在翻译期间若又来了新原文，翻译完会立刻追上最新文本。
    private func scheduleProvisionalTranslation() {
        provisionalDirty = true
        guard provisionalTask == nil else { return }
        let generation = provisionalGeneration
        provisionalTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Self.provisionalDebounceMilliseconds))
                guard let self, !Task.isCancelled else { return }
                guard self.provisionalGeneration == generation, self.provisionalDirty else { break }
                self.provisionalDirty = false
                let source = self.liveRawSource
                let sourceLanguage = self.activeDetectedLanguage
                guard self.status == .listening,
                      !source.isEmpty,
                      source != self.lastProvisionalSource,
                      let previewTranslator = self.previewTranslators[sourceLanguage]
                else { continue }
                self.lastProvisionalSource = source
                do {
                    let translation = try await previewTranslator.translate(source)
                    guard !translation.isEmpty,
                          !Task.isCancelled,
                          self.provisionalGeneration == generation,
                          self.status == .listening,
                          self.activeDetectedLanguage == sourceLanguage
                    else { continue }
                    // 仅当实时原文仍是这段文本时才更新，避免过期的临时译文盖住新句子。
                    if self.liveRawSource == source {
                        self.pip.updateLiveTranslation(translation, forSource: source)
                    }
                } catch {
                    // 临时翻译失败不提示用户，等定稿翻译兜底。
                }
            }
            self?.provisionalTask = nil
        }
    }

    /// 切换到新的音视频内容：清空浮窗字幕与在途翻译状态，从头开始显示新内容。
    private func resetSubtitlesForNewContent() {
        pip.log("语音停顿超过 \(Int(Self.newContentSilenceGap))s 后出现新内容，清空上一段字幕")
        flushPendingFinal()
        cancelProvisionalTranslation()
        lastProvisionalSource = ""
        didLogFirstVolatile = false
        liveSource = ""
        liveRawSource = ""
        currentTranslation = ""
        pip.resetSubtitles()
    }

    private func cancelProvisionalTranslation() {
        provisionalGeneration += 1
        provisionalDirty = false
        lastProvisionalSource = ""
        provisionalTask?.cancel()
        provisionalTask = nil
    }

    private func translateAndShow(_ sentence: String, language: SourceLanguage) async {
        guard status == .listening, let translator = translators[language] else { return }
        do {
            let translation = try await translator.translate(sentence)
            guard !translation.isEmpty, status == .listening else { return }
            currentTranslation = translation
            // 逐句追加：旧句自动向上滚动，最新一句在底部。
            pip.appendSentence(source: sentence, translation: translation)
            pip.log("翻译完成：\(Self.preview(translation))")
        } catch {
            pip.log("翻译失败：\(error.localizedDescription)")
            errorMessage = "翻译失败：\(error.localizedDescription)"
        }
    }

    private static func preview(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " / ")
        return flat.count > 40 ? String(flat.prefix(40)) + "…" : flat
    }

    // MARK: - 清理

    private func cleanup() async {
        guard !isCleaningUp else { return }
        isCleaningUp = true
        defer { isCleaningUp = false }
        // 先立刻关闭画中画浮窗，避免等待采集 / 语音引擎收尾时浮窗迟迟不消失。
        pip.stop()
        flushPendingFinal()
        cancelProvisionalTranslation()
        // 先摘掉回调，避免停止采集时再次触发 onStopped 形成递归。
        capture.onBuffer = nil
        capture.onCaptureStarting = nil
        capture.onStarted = nil
        capture.onStopped = nil
        capture.onLog = nil
        capture.prepareAttempt = nil
        await capture.stop()
        capture.flushPendingAudio()

        sentenceContinuation?.finish()
        sentenceContinuation = nil
        pipelineTask?.cancel()
        pipelineTask = nil

        await engine?.finish()
        engine = nil
        await autoEngine?.finish()
        autoEngine = nil
        translators.removeAll()
        previewTranslators.removeAll()
        keepAlive.stop()

        liveSource = ""
        liveRawSource = ""
        currentTranslation = ""
        await liveActivity.end()
        // 停用本 App 的音频会话并通知其他 App：若此前因会话激活被打断，可尽快恢复播放。
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: - 前置检查（与同传一致）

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

    private func ensureTranslationAvailable(for language: SourceLanguage, direction: TranslationDirection) async throws {
        let pair = language.pairTitle(direction: direction)
        let source = language.resolvedTranslationSourceLanguage(direction: direction)
        let target = language.resolvedTranslationTargetLanguage(direction: direction)
        // 系统偶发在模型已安装时仍返回 .supported（翻译守护进程未就绪或模型正在刷新），
        // 短间隔复查几次，避免误报「语言包尚未安装」（与同传一致）。
        var status = await LanguageAvailability().status(from: source, to: target)
        var attempt = 0
        while status == .supported, attempt < 3 {
            attempt += 1
            try? await Task.sleep(for: .milliseconds(250))
            status = await LanguageAvailability().status(from: source, to: target)
        }
        switch status {
        case .installed:
            return
        case .supported:
            // 复查仍未就绪：主动准备一次（模型其实存在时会立即成功；确实缺失时走系统下载流程）。
            let session = TranslationSession(
                installedSource: source,
                target: target,
                preferredStrategy: .lowLatency
            )
            do {
                try await session.prepareTranslation()
                return
            } catch {
                throw InterpreterError.translationNotInstalled(pair)
            }
        case .unsupported:
            throw InterpreterError.translationUnsupported(pair)
        @unknown default:
            throw InterpreterError.translationUnsupported(pair)
        }
    }

    // MARK: - 碎句合并（与同传同策略）

    /// 定稿碎句合并窗口（毫秒）。浮窗有实时预览译文兜底，这里比同传更短，尽快落定。
    private static let mergeWindowMilliseconds: UInt64 = 320
    private static let flushLengthThreshold = 20

    private static func hasSentenceEnding(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return "。！？.!?…；;".contains(last)
    }

    /// 合并两个 final 片段：先做重复 / 重叠去重，再在拉丁字母 / 数字之间补空格（英文等空格分词语言），
    /// 中文 / 日文 / 韩文直接拼接，避免 “Hello” + “world” 变成 “Helloworld”。
    private static func mergeText(_ lhs: String, _ rhs: String) -> String {
        if lhs == rhs { return lhs }
        if rhs.hasPrefix(lhs) { return rhs }
        if lhs.hasSuffix(rhs) { return lhs }

        guard let last = lhs.last, let first = rhs.first else { return lhs + rhs }
        if isAsciiAlphaNumeric(last), isAsciiAlphaNumeric(first) {
            return lhs + " " + rhs
        }
        return lhs + rhs
    }

    /// 中英感知的“句长”：中文 / 日文 / 韩文等无空格语言按字数，英文等按单词数。
    private static func perceivedLength(_ text: String) -> Int {
        if containsCJK(text) {
            return text.count
        }
        return text.split(whereSeparator: { $0.isWhitespace }).count
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            return (0x4E00...0x9FFF).contains(value)      // 汉字
                || (0x3040...0x30FF).contains(value)      // 平假名 / 片假名
                || (0xAC00...0xD7AF).contains(value)      // 谚文
        }
    }

    private static func isAsciiAlphaNumeric(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first
        else { return false }
        let value = scalar.value
        return (0x30...0x39).contains(value)      // 0-9
            || (0x41...0x5A).contains(value)      // A-Z
            || (0x61...0x7A).contains(value)      // a-z
    }
}
