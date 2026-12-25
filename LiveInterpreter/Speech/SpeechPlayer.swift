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
    private var isBusy = false

    /// 当前播报音色（由 Interpreter 根据用户选择设置）。
    var style: SpeechVoiceStyle = .standardFemale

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

    func stop() {
        for item in pending {
            onDrop?(item.id)
        }
        pending.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        // didCancel 回调会清掉 currentID / isBusy 并继续排空队列。
    }

    private func drainIfNeeded() {
        guard !isBusy, !pending.isEmpty else { return }

        let item = pending.removeFirst()
        currentID = item.id
        isBusy = true

        let utterance = AVSpeechUtterance(string: item.text)
        utterance.voice = VoiceCatalog.voice(for: style) ?? AVSpeechSynthesisVoice(language: "zh-CN")
        // 音色预设决定音高与语速；真正的“按原句时长自适应语速”留作后续优化。
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * style.rate
        utterance.pitchMultiplier = style.pitch
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0.05
        synthesizer.speak(utterance)
    }
}

extension SpeechPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.onStart?(self.currentID)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let id = self.currentID
            self.currentID = nil
            self.isBusy = false
            self.onFinish?(id)
            self.drainIfNeeded()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let id = self.currentID
            self.currentID = nil
            self.isBusy = false
            self.onDrop?(id)
            self.drainIfNeeded()
        }
    }
}
