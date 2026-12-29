import AVFoundation
import Foundation

/// 对话模式的分声道播报：默认中文译文走右声道（我方右耳）、外语译文走左声道（对方左耳）；
/// 反向方向（我说外语）时按「说话方 / 听话方」对调声道。
///
/// - 中文方向复用端侧神经网络音色（`NeuralVoiceEngine` 合成双声道 WAV，仅右声道有声）；
/// - 外语方向用系统语音离线合成（英文 / 日文 / 韩文），经 `AVSpeechSynthesizer.write` 拿到 PCM
///   再包成双声道 WAV（仅左声道有声）。
/// 用「物理双声道」而非 `AVAudioPlayer.pan` 实现分耳，任何输出路由（含蓝牙 AirPods）都能可靠分离。
///
/// 对话模式需要边采集麦克风边播报，音频会话用 `.playAndRecord`；播报期间会通过
/// `onSpeakingChanged` 通知上层抑制麦克风喂入，避免把译文播报声再采回来形成回环。
@MainActor
final class ConversationSpeaker: NSObject {
    /// 任一方向开始 / 结束播报时回调（用于上层在播报期间抑制麦克风采集）。
    var onSpeakingChanged: ((Bool) -> Void)?

    /// 播报语速档位（复用同传的 X0.8 / X1.0 / X1.25 / X1.5）。
    var ratePreset: SpeechRatePreset = .normal

    // 中文方向（右耳）
    private var chinesePlayer: AVAudioPlayer?
    private var chineseToken = 0

    // 外语方向（左耳）
    private let foreignSynthesizer = AVSpeechSynthesizer()
    private var foreignPlayer: AVAudioPlayer?
    private var foreignBuffers: [AVAudioPCMBuffer] = []
    private var foreignToken = 0
    /// 外语译文目标声道（true = 右耳「我」，false = 左耳「对方」）。
    private var foreignToRight = false

    private var isSessionActive = false
    private var activePlayerCount = 0
    private var lastSpeakingState = false

    override init() {
        super.init()
        foreignSynthesizer.delegate = self
    }

    // MARK: - 音频会话

    /// 对话模式会话：边录音边播放。输入走手机内置麦克风，输出允许 AirPods（A2DP）或扬声器。
    /// 只用 .allowBluetoothA2DP（不用 .allowBluetooth），避免把蓝牙耳机切到 HFP 通话模式抢走输入路由。
    func activateSession() throws {
        guard !isSessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers]
        )
        try session.setActive(true)
        isSessionActive = true
    }

    func deactivateSession() {
        isSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 播报

    /// 中文译文播到指定耳朵（默认右耳给「我」）。
    /// 用「单声道有声、另一声道静音」的物理双声道实现，不依赖 pan。
    func speakChinese(_ text: String, toRight: Bool = true) {
        chineseToken &+= 1
        let token = chineseToken
        stopActivePlayer(&chinesePlayer)
        let speed = max(0.5, min(2.0, ratePreset.rate * SpeechRatePreset.naturalNeuralSpeed))
        NeuralVoiceEngine.shared.synthesizeSplit(text: text, style: .standardFemale, speed: speed, toRight: toRight) { [weak self] result in
            guard let self, self.chineseToken == token else { return }
            if case .success(let wav) = result,
               let player = try? AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue) {
                player.delegate = self
                player.prepareToPlay()
                self.chinesePlayer = player
                self.beginPlayer(player)
            }
        }
    }

    /// 外语译文播到指定耳朵（默认左耳给对方）。
    func speakForeign(_ text: String, language: ConversationLanguage, toRight: Bool = false) {
        foreignToken &+= 1
        let token = foreignToken
        stopActivePlayer(&foreignPlayer)
        foreignBuffers = []
        foreignToRight = toRight

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.foreignVoice(for: language) ?? AVSpeechSynthesisVoice(language: language.speechLocaleIdentifier)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * ratePreset.rate
        utterance.pitchMultiplier = 1.0

        foreignSynthesizer.write(utterance) { [weak self] buffer in
            guard let self, self.foreignToken == token else { return }
            if let pcm = buffer as? AVAudioPCMBuffer, let copy = Self.copyBuffer(pcm) {
                self.foreignBuffers.append(copy)
            }
        }
    }

    func stop() {
        chineseToken &+= 1
        foreignToken &+= 1
        chinesePlayer?.delegate = nil
        chinesePlayer?.stop()
        chinesePlayer = nil
        foreignPlayer?.delegate = nil
        foreignPlayer?.stop()
        foreignPlayer = nil
        foreignBuffers = []
        foreignSynthesizer.stopSpeaking(at: .immediate)
        activePlayerCount = 0
        notifySpeakingState()
    }

    // MARK: - 播放器状态

    /// 停掉某个方向仍在播放的旧 player，并正确递减计数（避免连续说话时计数泄漏）。
    private func stopActivePlayer(_ player: inout AVAudioPlayer?) {
        guard let current = player else { return }
        current.delegate = nil
        if current.isPlaying {
            current.stop()
            if activePlayerCount > 0 { activePlayerCount &-= 1 }
        }
        player = nil
    }

    private func beginPlayer(_ player: AVAudioPlayer) {
        if player.play() {
            activePlayerCount &+= 1
            notifySpeakingState()
        } else {
            player.delegate = nil
            clearPlayerReference(player)
        }
    }

    /// 播放结束 / 解码错误时调用：释放引用并递减计数。只有 begin 成功过的 player 才会收到回调。
    private func finishPlayer(_ player: AVAudioPlayer) {
        clearPlayerReference(player)
        if activePlayerCount > 0 {
            activePlayerCount &-= 1
        }
        notifySpeakingState()
    }

    private func clearPlayerReference(_ player: AVAudioPlayer) {
        if player === chinesePlayer { chinesePlayer = nil }
        if player === foreignPlayer { foreignPlayer = nil }
    }

    private func notifySpeakingState() {
        let speaking = activePlayerCount > 0
        if speaking != lastSpeakingState {
            lastSpeakingState = speaking
            onSpeakingChanged?(speaking)
        }
    }

    // MARK: - 外语 TTS → WAV

    private static func foreignVoice(for language: ConversationLanguage) -> AVSpeechSynthesisVoice? {
        switch language {
        case .chinese:
            return nil
        case .english:
            return VoiceCatalog.englishVoice(for: .american, style: .standardFemale)
        case .japanese:
            return AVSpeechSynthesisVoice(language: "ja-JP")
        case .korean:
            return AVSpeechSynthesisVoice(language: "ko-KR")
        }
    }

    private static func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let format = buffer.format
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength)
        else { return nil }
        copy.frameLength = buffer.frameLength
        let count = Int(buffer.frameLength)
        let channels = Int(format.channelCount)
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for channel in 0..<channels {
                memcpy(dst[channel], src[channel], count * MemoryLayout<Float>.size)
            }
        } else if let src = buffer.int16ChannelData, let dst = copy.int16ChannelData {
            for channel in 0..<channels {
                memcpy(dst[channel], src[channel], count * MemoryLayout<Int16>.size)
            }
        }
        return copy
    }

    private static func monoSamples(from buffers: [AVAudioPCMBuffer]) -> (samples: [Float], sampleRate: Int)? {
        guard let first = buffers.first else { return nil }
        let format = first.format
        let sampleRate = Int(format.sampleRate)
        let channels = Int(format.channelCount)

        var channelSamples: [[Float]] = Array(repeating: [], count: channels)
        for buffer in buffers {
            if let data = buffer.floatChannelData {
                for channel in 0..<channels {
                    channelSamples[channel].append(contentsOf: UnsafeBufferPointer(start: data[channel], count: Int(buffer.frameLength)))
                }
            } else if let data = buffer.int16ChannelData {
                for channel in 0..<channels {
                    for i in 0..<Int(buffer.frameLength) {
                        channelSamples[channel].append(Float(data[channel][i]) / 32768.0)
                    }
                }
            }
        }
        guard !channelSamples[0].isEmpty else { return nil }

        let mono: [Float]
        if channels == 1 {
            mono = channelSamples[0]
        } else {
            let count = channelSamples[0].count
            mono = (0..<count).map { i in channelSamples.reduce(0.0) { $0 + $1[i] } / Float(channels) }
        }
        return (mono, sampleRate)
    }

    private func finishForeignWrite() {
        guard !foreignBuffers.isEmpty else { return }
        guard let (samples, sampleRate) = Self.monoSamples(from: foreignBuffers) else {
            foreignBuffers = []
            return
        }
        foreignBuffers = []
        // 外语译文按目标声道输出：只有目标声道有声，物理保证分耳。
        let wav = NeuralVoiceEngine.makeSplitWAV(samples: samples, sampleRate: sampleRate, toRight: foreignToRight)
        if let player = try? AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue) {
            player.delegate = self
            player.prepareToPlay()
            foreignPlayer = player
            beginPlayer(player)
        }
    }
}

extension ConversationSpeaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.finishForeignWrite()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.foreignBuffers = []
        }
    }
}

extension ConversationSpeaker: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.finishPlayer(player)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            self?.finishPlayer(player)
        }
    }
}
