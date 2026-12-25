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
/// 有男声时“沉稳男声”用真正的男声；没有时退回女声再压低音高。
enum VoiceCatalog {
    /// 本机所有中文语音：高质量优先，其次普通话（zh-CN）。
    static func chineseVoices() -> [AVSpeechSynthesisVoice] {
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

    static func voice(for style: SpeechVoiceStyle) -> AVSpeechSynthesisVoice? {
        let voices = chineseVoices()
        let mainland = voices.filter { $0.language == "zh-CN" }
        let pool = mainland.isEmpty ? voices : mainland
        let female = pool.filter { $0.gender != .male }
        let male = pool.filter { $0.gender == .male }
        let fallback = AVSpeechSynthesisVoice(language: "zh-CN")

        switch style {
        case .standardFemale:
            return female.first ?? pool.first ?? fallback
        case .gentleFemale:
            if female.count > 2 { return female[2] }
            return female.first ?? pool.first ?? fallback
        case .brightFemale:
            if female.count > 1 { return female[1] }
            return female.first ?? pool.first ?? fallback
        case .calmMale:
            return male.first ?? female.first ?? pool.first ?? fallback
        }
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
@MainActor
final class VoicePreviewPlayer: NSObject, ObservableObject {
    @Published private(set) var speakingStyle: SpeechVoiceStyle?

    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func play(sample: String, style: SpeechVoiceStyle) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: sample)
        utterance.voice = VoiceCatalog.voice(for: style)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * style.rate
        utterance.pitchMultiplier = style.pitch
        utterance.postUtteranceDelay = 0.05
        speakingStyle = style
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        speakingStyle = nil
    }
}

extension VoicePreviewPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.speakingStyle = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.speakingStyle = nil
        }
    }
}
