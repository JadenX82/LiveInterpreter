import AVFoundation
import Foundation

/// 播报语言：中文（端侧神经音色优先）或所选外语（系统 TTS）。
enum SpeechLanguage: Equatable, Sendable {
    case chinese
    case foreign(SourceLanguage)

    init(direction: TranslationDirection, foreign: SourceLanguage) {
        switch direction {
        case .foreignToChinese: self = .chinese
        case .chineseToForeign: self = .foreign(foreign)
        }
    }
}

/// 译文播报 + 压低原声。
/// 原理：自己的 AVAudioSession 用 .playback + [.mixWithOthers, .duckOthers]，
/// 只有在本 App 真正发声（朗读译文）时，系统才会把其他 App 的音频压下去，播完自动恢复。
///
/// 中文译文优先用端侧神经网络音色（`NeuralVoiceEngine`，原生 AI 女声）离线合成，
/// 再用 AVAudioPlayer 播出；英文内容、模型缺失或合成失败时回退到系统 `AVSpeechSynthesizer`。
/// 反向翻译（中文 → 外语）时按目标外语选择系统 TTS 音色（英 / 日 / 韩）。
@MainActor
final class SpeechPlayer: NSObject {
    private struct Pending {
        let id: UUID?
        let text: String
        let language: SpeechLanguage
    }

    /// 诊断回调：开始播报 / 播完 / 被丢弃或打断。
    var onStart: ((UUID?) -> Void)?
    var onFinish: ((UUID?) -> Void)?
    var onDrop: ((UUID?) -> Void)?
    /// 播报声音电平：随真实播报声音起伏的 4 根声波柱高度（0~1），无声音时回调全 0。
    var onVoiceLevel: (([Float]) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var pending: [Pending] = []
    private var currentID: UUID?
    /// 当前正在合成的 utterance。代理回调按对象身份过滤，避免旧回调误伤新一句的状态。
    private var currentUtterance: AVSpeechUtterance?
    /// 神经网络音色当前的播放器与打断令牌：stop / 新句会让过期合成结果自动作废。
    private var neuralPlayer: AVAudioPlayer?
    private var neuralToken = 0
    /// 分块流式播报：一句译文切成若干块，逐块合成、逐块播放（播当前块时后台合成下一块），
    /// 首块合成完立即起播，不必等整段音频合成完。
    private var neuralChunks: [String] = []
    private var neuralChunkIndex = 0
    /// 本句是否已经通知过 onStart（只在第一块起播时通知一次）。
    private var neuralStarted = false
    private var isBusy = false

    /// 当前正在播放的神经语音块的响度包络（每 ~40ms 一个 0~1 电平）与电平轮询任务。
    private var chunkEnvelope: [Float] = []
    private var levelTask: Task<Void, Never>?
    /// 上报给灵动岛的平滑后电平：每次更新只向上次靠拢一部分，避免柱高骤起骤落像“闪”。
    private var smoothedLevels: [Float] = [0, 0, 0, 0]
    private static let silentLevels: [Float] = [0, 0, 0, 0]
    /// 系统语音无法读取真实电平，播报期间用固定起伏图案近似“正在说话”。
    private static let systemSpeechPattern: [[Float]] = [
        [0.45, 0.85, 0.50, 0.70],
        [0.80, 0.40, 0.90, 0.55],
        [0.50, 0.90, 0.60, 0.85],
        [0.90, 0.50, 0.75, 0.40]
    ]
    private var systemLevelPhase = 0

    /// 音频会话是否处于激活状态。画中画 / 后台场景下，视频 App 会抢占会话并触发系统中断，
    /// 这里只信自己维护的标志：被中断后置为 false，下次播报前重新激活，避免“字幕在走、却没声音”。
    private var isSessionActive = false
    private var interruptionObserver: NSObjectProtocol?

    /// 当前播报音色（由 Interpreter 根据用户选择设置）。
    var style: SpeechVoiceStyle = .standardFemale

    /// 播报语速档位（X0.8 / X1.0 / X1.25 / X1.5）。
    var ratePreset: SpeechRatePreset = .normal

    /// 英文播报口音（仅当待播报内容为英文时生效）。
    var englishAccent: EnglishAccent = .american

    /// 待播队列上限：增量播报按片段入队，适当放大避免片段密集时丢内容；超过仍丢最旧的，避免越积越晚。
    private let maxPending = 6

    override init() {
        super.init()
        synthesizer.delegate = self
        observeInterruptions()
    }

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    // MARK: - 音频会话

    /// 激活播报会话。幂等：已激活时直接返回，避免频繁 setCategory 触发不必要的路由抖动。
    func activateSession() throws {
        guard !isSessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers])
        try session.setActive(true)
        isSessionActive = true
    }

    func deactivateSession() {
        isSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 暂停 / 恢复源音视频（借用音频会话中断）

    /// 暂停同传时调用：以非混音配置独占音频会话，系统会中断其他 App 的音频，
    /// 正在播放的视频 / 画中画 / 音乐随之被暂停。清掉会话标志，恢复后按标准配置重新激活。
    func suspendOtherAudio() {
        isSessionActive = false
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    /// 恢复同传时调用：还原混音 + 压低配置，先取消激活并通知其他 App（系统通知其恢复播放），
    /// 再以混音配置重新激活，供保活与后续译文播报使用。
    func resumeOtherAudio() {
        isSessionActive = false
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers])
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setActive(true)
    }

    /// 播报前兜底：若会话因画中画 / 后台被系统或视频 App 抢占（标志被置 false），重新激活。
    /// 这样每次出声前都保证 duckOthers 生效，且不会出现“有字幕无声音”。
    private func ensureSessionActive() {
        if !isSessionActive {
            try? activateSession()
        } else {
            // 标志仍为 true，但后台时系统可能已悄悄把会话失活（未触发 interruption 通知）。
            // setActive 幂等且代价低，每次出声前再确认一次，避免“字幕在走、却没声音”。
            try? AVAudioSession.sharedInstance().setActive(true)
        }
    }

    /// 监听系统音频会话中断：中断结束后（如画中画视频暂停、来电结束）自动恢复会话。
    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let userInfo = note.userInfo,
                  let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw)
            else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.isSessionActive = false
                case .ended:
                    if let optionsRaw = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt {
                        let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                        if options.contains(.shouldResume) {
                            try? self.activateSession()
                        }
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    // MARK: - 播报

    func speak(_ text: String, id: UUID? = nil, language: SpeechLanguage = .chinese) {
        let trimmed = SpeechRepeatFilter.collapse(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.isEmpty else { return }

        if pending.count >= maxPending {
            let dropped = pending.removeFirst()
            onDrop?(dropped.id)
        }
        pending.append(Pending(id: id, text: trimmed, language: language))
        drainIfNeeded()
        prewarmQueuedNeuralIfNeeded()
    }

    /// 立刻停止并清空队列。
    /// 同步重置内部状态，不依赖 `didCancel` / 播放器回调——即使系统没有回调，也不会卡在“正在播报”。
    func stop() {
        if let currentID {
            onDrop?(currentID)
        }
        for item in pending {
            onDrop?(item.id)
        }
        pending.removeAll()
        currentID = nil
        currentUtterance = nil
        neuralToken &+= 1
        neuralChunks = []
        neuralChunkIndex = 0
        neuralStarted = false
        chunkEnvelope = []
        stopLevelLoop()
        neuralPlayer?.delegate = nil
        neuralPlayer?.stop()
        neuralPlayer = nil
        isBusy = false
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func drainIfNeeded() {
        guard !isBusy, !pending.isEmpty else { return }

        // 播报前确保音频会话激活：画中画 / 后台场景下会话可能被视频 App 抢占，
        // 重新激活既保证能出声，也让 duckOthers 在播报时重新压低原声。
        ensureSessionActive()

        let item = pending.removeFirst()
        currentID = item.id
        isBusy = true

        switch item.language {
        case .chinese:
            if Self.isPredominantlyEnglish(item.text) {
                // 中文译文里夹带整句英文时，沿用英文口音播报。
                speakWithSystem(item.text, language: .foreign(.english))
            } else if !NeuralVoiceEngine.hasModel(for: style) {
                speakWithSystem(item.text, language: .chinese)
            } else {
                speakWithNeural(item.text)
            }
        case .foreign(let language):
            speakWithSystem(item.text, language: .foreign(language))
        }
        prewarmQueuedNeuralIfNeeded()
    }

    /// 队列里还有下一句待播时，后台提前合成其神经语音第一块（命中 NeuralVoice 缓存），
    /// 当前句播完即可直接出声，去掉句间合成等待。
    private func prewarmQueuedNeuralIfNeeded() {
        guard isBusy, let next = pending.first, case .chinese = next.language else { return }
        guard !Self.isPredominantlyEnglish(next.text), NeuralVoiceEngine.hasModel(for: style) else { return }
        let chunks = NeuralVoiceEngine.speechChunks(for: next.text)
        if let first = chunks.first {
            NeuralVoiceEngine.shared.prewarm(text: first, style: style, speed: neuralSpeed)
        }
    }

    /// 当前音色与语速档位对应的神经语音合成倍率（与 speakWithNeural 保持一致）。
    private var neuralSpeed: Float {
        max(0.5, min(2.0, ratePreset.neuralSpeed * style.rate))
    }

    /// 中文译文：按块流式合成播放（首块合成完即起播，后续块在播放当前块时后台合成）；失败时回退系统语音。
    private func speakWithNeural(_ text: String) {
        neuralToken &+= 1
        neuralChunks = NeuralVoiceEngine.speechChunks(for: text)
        neuralChunkIndex = 0
        neuralStarted = false
        smoothedLevels = Self.silentLevels
        requestNeuralChunk(token: neuralToken)
    }

    /// 请求并播放当前块：缓存命中直接起播，否则后台合成完成后起播。
    private func requestNeuralChunk(token: Int) {
        guard token == neuralToken, isBusy, neuralChunkIndex < neuralChunks.count else { return }
        let chunk = neuralChunks[neuralChunkIndex]
        let fallback = neuralChunks[neuralChunkIndex...].joined()
        let style = self.style
        let speed = neuralSpeed
        if let cached = NeuralVoiceEngine.shared.cachedWAV(text: chunk, style: style, speed: speed) {
            playNeural(cached, fallbackText: fallback)
            return
        }
        NeuralVoiceEngine.shared.synthesize(text: chunk, style: style, speed: speed) { [weak self] result in
            guard let self, self.neuralToken == token, self.isBusy else { return }
            switch result {
            case .success(let wav):
                self.playNeural(wav, fallbackText: fallback)
            case .failure:
                self.speakWithSystem(fallback, language: .chinese)
            }
        }
    }

    private func playNeural(_ wav: Data, fallbackText: String) {
        guard let player = try? AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue) else {
            speakWithSystem(fallbackText, language: .chinese)
            return
        }
        player.delegate = self
        player.volume = 1.0
        player.prepareToPlay()
        neuralPlayer = player
        if player.play() {
            if !neuralStarted {
                neuralStarted = true
                onStart?(currentID)
            }
            chunkEnvelope = Self.envelopeLevels(of: wav)
            startLevelLoop()
            prewarmNextNeuralChunk()
        } else {
            player.delegate = nil
            neuralPlayer = nil
            speakWithSystem(fallbackText, language: .chinese)
        }
    }

    /// 当前块起播后，后台提前合成下一块，播完即可无缝接上。
    private func prewarmNextNeuralChunk() {
        let next = neuralChunkIndex + 1
        guard next < neuralChunks.count else { return }
        NeuralVoiceEngine.shared.prewarm(text: neuralChunks[next], style: style, speed: neuralSpeed)
    }

    // MARK: - 播报声音电平（驱动灵动岛声波）

    /// 起播后每 0.3 秒读取一次当前实际输出电平并回调，让灵动岛声波随真实声音起伏。
    /// 不能更快：实时活动更新过于频繁会被系统合并甚至丢弃（实测 0.15 秒反而完全不动），
    /// 0.3 秒是可靠刷新节奏，靠单次更明显的电平变化来提升闪动感。
    private func startLevelLoop() {
        levelTask?.cancel()
        levelTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled, let self else { break }
                self.emitVoiceLevels()
            }
        }
    }

    private func stopLevelLoop() {
        levelTask?.cancel()
        levelTask = nil
        smoothedLevels = Self.silentLevels
        onVoiceLevel?(Self.silentLevels)
    }

    private func emitVoiceLevels() {
        guard let onVoiceLevel else { return }
        let target: [Float]
        if let player = neuralPlayer {
            target = currentNeuralLevels(player)
        } else if synthesizer.isSpeaking {
            // 系统语音读不到电平：播报期间用起伏图案近似“正在说话”。
            systemLevelPhase = (systemLevelPhase + 1) % Self.systemSpeechPattern.count
            target = Self.systemSpeechPattern[systemLevelPhase]
        } else {
            target = Self.silentLevels
        }
        var next = Self.silentLevels
        for index in 0..<4 {
            let old = smoothedLevels[index]
            let new = index < target.count ? target[index] : 0
            // 每 0.3 秒才更新一次，平滑系数取得较高：紧跟最新电平、单次柱高变化更明显，看起来是“跳”而不是“爬”。
            let factor: Float = new > old ? 0.85 : 0.70
            next[index] = old + (new - old) * factor
        }
        smoothedLevels = next
        onVoiceLevel(next)
    }

    /// 按当前播放进度从响度包络取 4 个时间点（约 -120ms ~ +160ms），作为 4 根声波柱的高度。
    /// 跨度拉开一些，4 根柱子高低错落，单次刷新前后对比更明显。
    private func currentNeuralLevels(_ player: AVAudioPlayer) -> [Float] {
        let env = chunkEnvelope
        guard !env.isEmpty, player.duration > 0 else { return Self.silentLevels }
        let progress = min(1, max(0, player.currentTime / player.duration))
        let center = Int(progress * Double(env.count))
        let offsets = [-3, -1, 2, 4]
        return offsets.map { offset in
            let index = min(env.count - 1, max(0, center + offset))
            return env[index]
        }
    }

    /// 从 WAV（`makeWAV` 生成的 16 位单声道 PCM，44 字节头）计算每 ~40ms 的响度包络（0~1）：
    /// 取每帧 RMS 并做相邻帧平滑，再按整段 90 分位响度归一化并压缩动态，避免电平频繁顶满 / 触底。
    private static func envelopeLevels(of wav: Data) -> [Float] {
        guard wav.count > 44 else { return [] }
        let rawRate = wav.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self)
        }
        let sampleRate = max(8000, Int(UInt32(littleEndian: rawRate)))
        let window = max(1, sampleRate * 4 / 100)
        let sampleCount = (wav.count - 44) / 2
        guard sampleCount > 0 else { return [] }

        var rawLevels: [Float] = []
        rawLevels.reserveCapacity(sampleCount / window + 1)
        wav.withUnsafeBytes { bytes in
            var index = 0
            while index < sampleCount {
                let end = min(index + window, sampleCount)
                var sumSquares: Float = 0
                for i in index..<end {
                    let value = Float(bytes.loadUnaligned(fromByteOffset: 44 + i * 2, as: Int16.self)) / 32767
                    sumSquares += value * value
                }
                rawLevels.append(sqrt(sumSquares / Float(end - index)))
                index = end
            }
        }
        guard !rawLevels.isEmpty else { return [] }

        // 相邻 3 帧加权平滑，避免辅音 / 爆破音造成单帧尖峰。
        var smoothed = rawLevels
        if rawLevels.count >= 3 {
            for i in 1..<(rawLevels.count - 1) {
                smoothed[i] = rawLevels[i - 1] * 0.25 + rawLevels[i] * 0.5 + rawLevels[i + 1] * 0.25
            }
        }
        // 用整段 90 分位响度归一化（不同句子响度差异大），并保留基础高度，
        // 让柱高在 0.2~1 之间柔和起伏，不会频繁触底缩成小点。
        let sorted = rawLevels.sorted()
        let reference = max(sorted[Int(Double(sorted.count - 1) * 0.9)], 0.01)
        let floor: Float = 0.2
        return smoothed.map { value in
            let normalized = min(1, max(0, value / reference))
            let shaped = Float(pow(Double(normalized), 0.8))
            return floor + (1 - floor) * shaped
        }
    }

    private func speakWithSystem(_ text: String, language: SpeechLanguage) {
        neuralChunks = []
        neuralChunkIndex = 0
        neuralStarted = false
        chunkEnvelope = []
        smoothedLevels = Self.silentLevels
        let utterance = AVSpeechUtterance(string: text)
        switch language {
        case .chinese:
            utterance.voice = VoiceCatalog.voice(for: style) ?? AVSpeechSynthesisVoice(language: "zh-CN")
            utterance.pitchMultiplier = VoiceCatalog.pitch(for: style)
        case .foreign(let foreign):
            switch foreign {
            case .english:
                // 英文内容按「英文播报口音」选音色（美式 / 英式），音高保持原样。
                utterance.voice = VoiceCatalog.englishVoice(for: englishAccent, style: style)
                    ?? AVSpeechSynthesisVoice(language: englishAccent.languageIdentifier)
            case .japanese, .korean:
                // 日 / 韩译文用系统对应语言的离线语音，音高保持原样。
                utterance.voice = AVSpeechSynthesisVoice(language: foreign.speechSynthesisLocaleIdentifier)
            }
            utterance.pitchMultiplier = 1.0
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * ratePreset.rate
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0
        currentUtterance = utterance
        synthesizer.speak(utterance)
        startLevelLoop()
    }

    /// 待播报文本是否以英文为主：有拉丁字母，且不含汉字 / 假名 / 谚文。
    static func isPredominantlyEnglish(_ text: String) -> Bool {
        var hasLatin = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if (0x4E00...0x9FFF).contains(value)
                || (0x3040...0x30FF).contains(value)
                || (0xAC00...0xD7AF).contains(value) {
                return false
            }
            if (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value) {
                hasLatin = true
            }
        }
        return hasLatin
    }
}

extension SpeechPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance === utterance else { return }
            self.onStart?(self.currentID)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.finishCurrent(utterance, dropped: false)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.finishCurrent(utterance, dropped: true)
        }
    }

    @MainActor
    private func finishCurrent(_ utterance: AVSpeechUtterance, dropped: Bool) {
        guard currentUtterance === utterance else { return }
        let id = currentID
        currentUtterance = nil
        currentID = nil
        isBusy = false
        stopLevelLoop()
        if dropped {
            onDrop?(id)
        } else {
            onFinish?(id)
        }
        drainIfNeeded()
    }
}

extension SpeechPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.finishNeural(player, dropped: !flag)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            self?.finishNeural(player, dropped: true)
        }
    }

    @MainActor
    private func finishNeural(_ player: AVAudioPlayer, dropped: Bool) {
        guard neuralPlayer === player else { return }
        neuralPlayer?.delegate = nil
        neuralPlayer = nil
        guard !dropped else {
            completeNeuralItem(dropped: true)
            return
        }
        // 当前块播完：还有下一块就接着播（下一块多半已在播放期间合成好），整句播完才通知上层。
        neuralChunkIndex += 1
        if neuralChunkIndex < neuralChunks.count {
            requestNeuralChunk(token: neuralToken)
        } else {
            completeNeuralItem(dropped: false)
        }
    }

    @MainActor
    private func completeNeuralItem(dropped: Bool) {
        let id = currentID
        neuralChunks = []
        neuralChunkIndex = 0
        neuralStarted = false
        chunkEnvelope = []
        currentUtterance = nil
        currentID = nil
        isBusy = false
        stopLevelLoop()
        if dropped {
            onDrop?(id)
        } else {
            onFinish?(id)
        }
        drainIfNeeded()
    }
}
