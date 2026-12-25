import AVFoundation
import Combine
import Foundation

/// 译文播报音色预设：不同的系统中文语音 + 音高 / 语速组合。
enum SpeechVoiceStyle: String, CaseIterable, Identifiable, Sendable {
    case standardFemale = "standardFemale"
    case gentleFemale = "gentleFemale"
    case brightFemale = "brightFemale"
    case calmMale = "calmMale"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standardFemale: return "标准女声"
        case .gentleFemale: return "温柔女声"
        case .brightFemale: return "清亮女声"
        case .calmMale: return "沉稳男声"
        }
    }

    var subtitle: String {
        switch self {
        case .standardFemale: return "系统默认音高与语速，清晰稳妥"
        case .gentleFemale: return "音高略高、语速放慢，适合长时间听"
        case .brightFemale: return "语调明亮、节奏稍快，信息密度更高"
        case .calmMale: return "低沉男声，适合讲解与纪录片"
        }
    }

    var symbol: String {
        switch self {
        case .standardFemale: return "waveform"
        case .gentleFemale: return "leaf.fill"
        case .brightFemale: return "sun.max.fill"
        case .calmMale: return "moon.stars.fill"
        }
    }

    /// AVSpeechUtterance.pitchMultiplier（0.5–2.0）。
    var pitch: Float {
        switch self {
        case .standardFemale: return 1.0
        case .gentleFemale: return 1.04
        case .brightFemale: return 1.12
        case .calmMale: return 0.80
        }
    }

    /// 相对 AVSpeechUtteranceDefaultSpeechRate 的倍率。
    var rate: Float {
        switch self {
        case .standardFemale: return 1.12
        case .gentleFemale: return 1.06
        case .brightFemale: return 1.20
        case .calmMale: return 1.06
        }
    }
}

/// 从本机已安装的中文语音里为每个预设挑选合适的发音人。
/// 有任何男声时“沉稳男声”用真正的男声；没有时退回女声再压低音高。
///
/// 系统语音列表（`speechVoices()`）枚举与排序较慢，这里整个进程只算一次并缓存，
/// 避免 SwiftUI 每次刷新列表都重新计算导致卡顿。
enum VoiceCatalog {
    private static let allChineseVoices: [AVSpeechSynthesisVoice] = makeChineseVoices()
    private static let presetVoices: [SpeechVoiceStyle: AVSpeechSynthesisVoice] = makePresetVoices(from: allChineseVoices)

    private static func makeChineseVoices() -> [AVSpeechSynthesisVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh") }
        return all.sorted { lhs, rhs in
            if lhs.quality.rawValue != rhs.quality.rawValue {
                return lhs.quality.rawValue > rhs.quality.rawValue
            }
            let lhsMainland = lhs.language == "zh-CN"
            let rhsMainland = rhs.language == "zh-CN"
            if lhsMainland != rhsMainland { return lhsMainland }
            return lhs.name < rhs.name
        }
    }

    private static func makePresetVoices(from voices: [AVSpeechSynthesisVoice]) -> [SpeechVoiceStyle: AVSpeechSynthesisVoice] {
        let mainland = voices.filter { $0.language == "zh-CN" }
        let pool = mainland.isEmpty ? voices : mainland
        let female = pool.filter { $0.gender != .male }
        let male = pool.filter { $0.gender == .male }
        let fallback = AVSpeechSynthesisVoice(language: "zh-CN") ?? pool.first

        var map: [SpeechVoiceStyle: AVSpeechSynthesisVoice] = [:]
        for style in SpeechVoiceStyle.allCases {
            let picked: AVSpeechSynthesisVoice?
            switch style {
            case .standardFemale:
                picked = female.first ?? pool.first ?? fallback
            case .gentleFemale:
                picked = female.count > 2 ? female[2] : (female.first ?? pool.first ?? fallback)
            case .brightFemale:
                picked = female.count > 1 ? female[1] : (female.first ?? pool.first ?? fallback)
            case .calmMale:
                picked = male.first ?? female.first ?? pool.first ?? fallback
            }
            if let picked {
                map[style] = picked
            }
        }
        return map
    }

    /// 本机所有中文语音：高质量优先，其次普通话（zh-CN）。结果已缓存。
    static func chineseVoices() -> [AVSpeechSynthesisVoice] {
        allChineseVoices
    }

    static func voice(for style: SpeechVoiceStyle) -> AVSpeechSynthesisVoice? {
        presetVoices[style]
    }

    /// 在后台提前触发语音列表缓存，避免首次打开音色页或首次播报时卡一下。
    static func warmUp() {
        _ = allChineseVoices
        _ = presetVoices
    }

    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium:
            return "高级"
        case .enhanced:
            return "增强"
        default:
            return "标准"
        }
    }
}

/// 音色设置页的试听播放器，与正式播报分开，避免打断正在进行的翻译。
/// 试听时主动激活 `.playback` 音频会话：即使手机处于静音档，也走扬声器出声。
@MainActor
final class VoicePreviewPlayer: NSObject, ObservableObject {
    @Published private(set) var speakingStyle: SpeechVoiceStyle?

    private let synthesizer = AVSpeechSynthesizer()
    private var currentUtteranceID: ObjectIdentifier?
    private var ownsAudioSession = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func play(sample: String, style: SpeechVoiceStyle) {
        activateSessionIfNeeded()

        // 先停掉上一条；didCancel 会用 utterance 身份过滤旧回调，不会误清掉新的试听状态。
        synthesizer.stopSpeaking(at: .immediate)

        let utterance = AVSpeechUtterance(string: sample)
        utterance.voice = VoiceCatalog.voice(for: style) ?? AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * style.rate
        utterance.pitchMultiplier = style.pitch
        utterance.postUtteranceDelay = 0.05
        utterance.volume = 1.0

        currentUtteranceID = ObjectIdentifier(utterance)
        speakingStyle = style
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        currentUtteranceID = nil
        speakingStyle = nil
        deactivateSession()
    }

    // MARK: - 音频会话

    private func activateSessionIfNeeded() {
        guard !ownsAudioSession else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // 与正式播报保持同一套类别/选项，避免来回切换时互相打断。
            try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true)
            ownsAudioSession = true
        } catch {
            ownsAudioSession = false
        }
    }

    private func deactivateSession() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

extension VoicePreviewPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.currentUtteranceID == id else { return }
            self.currentUtteranceID = nil
            self.speakingStyle = nil
            self.deactivateSession()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.currentUtteranceID == id else { return }
            self.currentUtteranceID = nil
            self.speakingStyle = nil
            self.deactivateSession()
        }
    }
}
