import AVFoundation
import Foundation

/// 译文播报 + 压低原声。
/// 原理：自己的 AVAudioSession 用 .playback + [.mixWithOthers, .duckOthers]，
/// 只有在本 App 真正发声（朗读译文）时，系统才会把其他 App 的音频压下去，播完自动恢复。
@MainActor
final class SpeechPlayer: NSObject {
    private let synthesizer = AVSpeechSynthesizer()
    private var pending: [String] = []
    private var isBusy = false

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

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if pending.count >= maxPending {
            pending.removeFirst()
        }
        pending.append(trimmed)
        drainIfNeeded()
    }

    func stop() {
        pending.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        isBusy = false
    }

    private func drainIfNeeded() {
        guard !isBusy, !pending.isEmpty else { return }

        let text = pending.removeFirst()
        isBusy = true

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        // TODO: 按原句时长估算语速，做真正的“语速自适应”。骨架先固定 1.12x。
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.12
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0.05
        synthesizer.speak(utterance)
    }
}

extension SpeechPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isBusy = false
            self?.drainIfNeeded()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isBusy = false
            self?.drainIfNeeded()
        }
    }
}
