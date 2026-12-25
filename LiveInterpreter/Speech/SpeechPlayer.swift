import AVFoundation
import Foundation

/// 译文播报 + 压低原声。
/// 原理：自己的 AVAudioSession 用 .playback + [.mixWithOthers, .duckOthers]，
/// 只有在本 App 真正发声（朗读译文）时，系统才会把其他 App 的音频压下去，播完自动恢复。
@MainActor
final class SpeechPlayer: NSObject {
    private struct Pending {
        let id: UUID?
        let text: String
    }

    /// 诊断回调：开始播报 / 播完 / 被丢弃或打断。
    var onStart: ((UUID?) -> Void)?
    var onFinish: ((UUID?) -> Void)?
    var onDrop: ((UUID?) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var pending: [Pending] = []
    private var currentID: UUID?
    /// 当前正在合成的 utterance。代理回调按对象身份过滤，避免旧回调误伤新一句的状态。
    private var currentUtterance: AVSpeechUtterance?
    private var isBusy = false

    /// 当前播报音色（由 Interpreter 根据用户选择设置）。
    var style: SpeechVoiceStyle = .standardFemale

    /// 播报语速档位（X0.8 / X1.0 / X1.2）。
    var ratePreset: SpeechRatePreset = .normal

    /// 英文播报口音（仅当待播报内容为英文时生效）。
    var englishAccent: EnglishAccent = .american

    /// 待播队列上限：超过就丢最旧的，避免译文越积越晚。
    private let maxPending = 2

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - 音频会话

    func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers])
        try session.setActive(true)
    }

    func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 播报

    func speak(_ text: String, id: UUID? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if pending.count >= maxPending {
            let dropped = pending.removeFirst()
            onDrop?(dropped.id)
        }
        pending.append(Pending(id: id, text: trimmed))
        drainIfNeeded()
    }

    /// 立刻停止并清空队列。
    /// 同步重置内部状态，不依赖 `didCancel` 回调——即使系统没有回调，也不会卡在“正在播报”。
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
        isBusy = false
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func drainIfNeeded() {
        guard !isBusy, !pending.isEmpty else { return }

        let item = pending.removeFirst()
        currentID = item.id
        isBusy = true

        let utterance = AVSpeechUtterance(string: item.text)
        if Self.isPredominantlyEnglish(item.text) {
            // 英文内容按「英文播报口音」选音色（美式 / 英式），音高保持原样。
            utterance.voice = VoiceCatalog.englishVoice(for: englishAccent, style: style)
                ?? AVSpeechSynthesisVoice(language: englishAccent.languageIdentifier)
            utterance.pitchMultiplier = 1.0
        } else {
            // 中文译文：女声 / 男声两档；标准男声在无原生男声时下沉音高。
            utterance.voice = VoiceCatalog.voice(for: style) ?? AVSpeechSynthesisVoice(language: "zh-CN")
            utterance.pitchMultiplier = VoiceCatalog.pitch(for: style)
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * ratePreset.rate
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0.05
        currentUtterance = utterance
        synthesizer.speak(utterance)
    }

    /// 待播报文本是否以英文为主：有拉丁字母，且不含汉字 / 假名 / 谚文。
    private static func isPredominantlyEnglish(_ text: String) -> Bool {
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
        if dropped {
            onDrop?(id)
        } else {
            onFinish?(id)
        }
        drainIfNeeded()
    }
}
