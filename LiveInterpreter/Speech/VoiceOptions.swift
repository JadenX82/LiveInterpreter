import AVFoundation
import Combine
import Foundation

/// 译文播报音色：只保留「标准女声」一档（端侧离线神经网络女声，不再内置男声模型）。
/// 旧版本保存过「温柔女声 / 清亮女声 / 沉稳男声 / 标准男声」等取值，读取时统一迁移到女声。
enum SpeechVoiceStyle: String, CaseIterable, Identifiable, Sendable {
    case standardFemale = "standardFemale"

    var id: String { rawValue }

    /// 把本地保存的音色（含旧版各档取值）统一解析为唯一的女声音色。
    static func resolveSaved(_ raw: String?) -> SpeechVoiceStyle {
        .standardFemale
    }

    var title: String { "标准女声" }

    /// 音色页上的选项名（现在只有女声，不再提供男声）。
    var pickerTitle: String { "女声" }

    var subtitle: String { "离线神经网络女声，自然亲切" }

    var symbol: String { "waveform" }

    /// 音高倍率：女声保持原声（不再有降调男声）。
    var pitch: Float { 1.0 }

    /// 相对 AVSpeechUtteranceDefaultSpeechRate 的倍率。
    var rate: Float { 1.0 }
}

/// 播报语速：对应音色页的 X0.8 / X1.0 / X1.25 / X1.5 四档，倍率作用于系统默认语速。
enum SpeechRatePreset: String, CaseIterable, Identifiable, Sendable {
    case slow = "0.8"
    case normal = "1.0"
    case extraFast = "1.25"
    case veryFast = "1.5"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slow: return "X0.8"
        case .normal: return "X1.0"
        case .extraFast: return "X1.25"
        case .veryFast: return "X1.5"
        }
    }

    /// 相对 AVSpeechUtteranceDefaultSpeechRate 的倍率。
    var rate: Float {
        switch self {
        case .slow: return 0.8
        case .normal: return 1.0
        case .extraFast: return 1.25
        case .veryFast: return 1.5
        }
    }

    /// 神经女声各档实际合成倍率（按实机试听反馈：Build 19 各档整体上调约 18%，Build 22 仅默认档 X1.0 再上调 5%）。
    /// 模型原生 speed 1.0 实测约 6 字/秒；与原文说话语速无关，系统 TTS 不乘这里。
    var neuralSpeed: Float {
        switch self {
        case .slow: return 0.90
        case .normal: return 1.20
        case .extraFast: return 1.28
        case .veryFast: return 1.76
        }
    }

    static func resolveSaved(_ raw: String?) -> SpeechRatePreset {
        guard let raw else { return .normal }
        if raw == "1.2" { return .extraFast }   // 旧版 X1.2 档迁移到 X1.25
        return SpeechRatePreset(rawValue: raw) ?? .normal
    }
}

/// 英文播报口音：只影响英文内容的播报语音（中文译文播报仍使用普通话语音）。
enum EnglishAccent: String, CaseIterable, Identifiable, Sendable {
    case american = "en-US"
    case british = "en-GB"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .american: return "美式"
        case .british: return "英式"
        }
    }

    var languageIdentifier: String { rawValue }

    static func resolveSaved(_ raw: String?) -> EnglishAccent {
        guard let raw else { return .american }
        switch raw {
        case EnglishAccent.british.rawValue, "british":
            return .british
        default:
            return .american
        }
    }
}

/// 为本机挑选中文播报语音（现只保留女声，作为神经网络音色缺失时的系统回退）。
///
/// 关键点（也是旧版「温柔女声 / 清亮女声 / 沉稳男声」听起来不对的原因）：
/// - iOS 17 起 `speechVoices()` 会混入 Eddy、Grandma、Grandpa、Reed、Rocky、Sandy 等“趣味语音”，
///   按音质排序后很容易被选中，听起来像角色配音而不是正常朗读；
/// - Siri 语音虽然出现在列表里，但系统不允许第三方 App 通过 `AVSpeechSynthesizer` 使用，
///   请求时会被替换成别的语音；
/// - 普通话真正开放给第三方 App 的常规语音只有婷婷（Tingting）系列，因此系统回退时统一选婷婷女声。
///
/// 系统语音列表枚举较慢，这里整个进程只算一次并缓存。
enum VoiceCatalog {
    private struct Resolved {
        /// 可展示、可用的中文语音（排除趣味语音、Siri 语音与个人声音）。
        let available: [AVSpeechSynthesisVoice]
        let female: AVSpeechSynthesisVoice?
    }

    private static let resolved: Resolved = makeResolved()

    private static func makeResolved() -> Resolved {
        let chinese = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh") }
        let eligible = chinese
            .filter(isThirdPartyUsable)
            .sorted(by: sortPriority)

        let mainland = eligible.filter { $0.language == "zh-CN" }
        let pool = mainland.isEmpty ? eligible : mainland

        // 只保留女声：优先婷婷（Tingting）系列，没有时退回任意普通女声。
        let femaleCandidates = pool.filter { $0.gender != .male }
        let female = femaleCandidates.first(where: isTingting) ?? femaleCandidates.first

        return Resolved(available: eligible, female: female)
    }

    /// 过滤掉彩蛋 / 趣味语音、个人声音以及第三方 App 无法使用的 Siri 语音。
    private static func isThirdPartyUsable(_ voice: AVSpeechSynthesisVoice) -> Bool {
        let traits = voice.voiceTraits
        if traits.contains(.isNoveltyVoice) || traits.contains(.isPersonalVoice) {
            return false
        }
        let id = voice.identifier.lowercased()
        let blockedIdentifiers = [
            "siri", "eddy", "flo", "grandma", "grandpa", "reed", "rocky", "sandy", "shelley"
        ]
        return !blockedIdentifiers.contains { id.contains($0) }
    }

    private static func isTingting(_ voice: AVSpeechSynthesisVoice) -> Bool {
        let id = voice.identifier.lowercased()
        let name = voice.name.lowercased()
        return id.contains("tingting") || id.contains("ting-ting") || name.contains("tingting") || name.contains("婷婷")
    }

    /// 音质（高级 > 增强 > 标准）优先，其次普通话（zh-CN），最后按名称稳定排序。
    private static func sortPriority(_ lhs: AVSpeechSynthesisVoice, _ rhs: AVSpeechSynthesisVoice) -> Bool {
        if lhs.quality.rawValue != rhs.quality.rawValue {
            return lhs.quality.rawValue > rhs.quality.rawValue
        }
        let lhsMainland = lhs.language == "zh-CN"
        let rhsMainland = rhs.language == "zh-CN"
        if lhsMainland != rhsMainland { return lhsMainland }
        let lhsPreferred = isTingting(lhs)
        let rhsPreferred = isTingting(rhs)
        if lhsPreferred != rhsPreferred { return lhsPreferred }
        return lhs.name < rhs.name
    }

    /// 本机可用的中文语音（已排除趣味语音与 Siri 语音）：高质量优先，普通话在前。
    static func chineseVoices() -> [AVSpeechSynthesisVoice] {
        resolved.available
    }

    /// 英文播报语音缓存：按「口音 + 性别」挑选，避免每次播报都枚举系统语音。
    private static let englishCache: [String: AVSpeechSynthesisVoice] = makeEnglishCache()

    private static func makeEnglishCache() -> [String: AVSpeechSynthesisVoice] {
        let english = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("en-") && !$0.voiceTraits.contains(.isNoveltyVoice)
        }
        var map: [String: AVSpeechSynthesisVoice] = [:]
        for accent in EnglishAccent.allCases {
            let candidates = english.filter { $0.language == accent.languageIdentifier }
            // 英文播报只保留女声（与中文音色一致，不再提供男声）。
            let picked = candidates.first { $0.gender == .female }
                ?? AVSpeechSynthesisVoice(language: accent.languageIdentifier)
                ?? candidates.first
            if let picked {
                map[accent.rawValue] = picked
            }
        }
        return map
    }

    /// 英文播报语音（美式 / 英式，女声）；找不到时回退系统英文默认语音。
    static func englishVoice(for accent: EnglishAccent, style: SpeechVoiceStyle) -> AVSpeechSynthesisVoice? {
        englishCache[accent.rawValue] ?? AVSpeechSynthesisVoice(language: accent.languageIdentifier)
    }

    /// 粤语系统播报语音：不同系统版本可能把粤语标成 `zh-HK` / `yue-HK` / `yue-Hant-HK`，
    /// 先按语言代码在已装语音里找，找不到再回退 `AVSpeechSynthesisVoice(language:)`。
    private static let cantoneseVoiceCache: AVSpeechSynthesisVoice? = makeCantoneseVoice()

    private static func makeCantoneseVoice() -> AVSpeechSynthesisVoice? {
        let cantonese = AVSpeechSynthesisVoice.speechVoices().filter { voice in
            let language = voice.language.lowercased()
            return language.hasPrefix("yue") || language == "zh-hk" || language == "zh-hant-hk"
        }
        let preferred = cantonese.first { $0.quality == .premium }
            ?? cantonese.first { $0.quality == .enhanced }
            ?? cantonese.first
        if let preferred { return preferred }
        return AVSpeechSynthesisVoice(language: "zh-HK")
            ?? AVSpeechSynthesisVoice(language: "yue-HK")
            ?? AVSpeechSynthesisVoice(language: "yue-Hant-HK")
    }

    static func cantoneseVoice() -> AVSpeechSynthesisVoice? {
        cantoneseVoiceCache
    }

    static func voice(for style: SpeechVoiceStyle) -> AVSpeechSynthesisVoice? {
        resolved.female ?? AVSpeechSynthesisVoice(language: "zh-CN")
    }

    /// 实际生效的音高：只有女声，保持原声。
    static func pitch(for style: SpeechVoiceStyle) -> Float {
        1.0
    }

    /// 当前音色实际使用的发音人名称，供界面展示。
    static func voiceName(for style: SpeechVoiceStyle) -> String? {
        resolved.female?.name
    }

    /// 在后台提前触发语音列表缓存，避免首次打开音色页或首次播报时卡一下。
    static func warmUp() {
        _ = resolved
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
/// 中文示例句优先用端侧神经网络音色离线合成（与正式播报同一套模型），模型缺失或失败时回退系统语音。
/// 试听时主动激活 `.playback` 音频会话：即使手机处于静音档，也走扬声器出声。
@MainActor
final class VoicePreviewPlayer: NSObject, ObservableObject {
    @Published private(set) var speakingStyle: SpeechVoiceStyle?

    private let synthesizer = AVSpeechSynthesizer()
    private var currentUtteranceID: ObjectIdentifier?
    private var neuralPlayer: AVAudioPlayer?
    private var neuralToken = 0
    private var ownsAudioSession = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func play(sample: String, style: SpeechVoiceStyle, rate: SpeechRatePreset) {
        activateSessionIfNeeded()

        // 先停掉上一条；回调按 token / utterance 身份过滤，不会误清掉新的试听状态。
        synthesizer.stopSpeaking(at: .immediate)
        currentUtteranceID = nil
        neuralPlayer?.delegate = nil
        neuralPlayer?.stop()
        neuralPlayer = nil
        neuralToken &+= 1

        speakingStyle = style

        guard NeuralVoiceEngine.hasModel(for: style) else {
            playSystem(sample: sample, style: style, rate: rate)
            return
        }

        let token = neuralToken
        let speed = max(0.5, min(2.0, rate.neuralSpeed * style.rate))
        NeuralVoiceEngine.shared.synthesize(text: sample, style: style, speed: speed) { [weak self] result in
            guard let self, self.neuralToken == token, self.speakingStyle == style else { return }
            switch result {
            case .success(let wav):
                if let player = try? AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue) {
                    player.delegate = self
                    player.prepareToPlay()
                    self.neuralPlayer = player
                    if player.play() { return }
                }
                self.finishPreview()
            case .failure:
                self.playSystem(sample: sample, style: style, rate: rate)
            }
        }
    }

    private func playSystem(sample: String, style: SpeechVoiceStyle, rate: SpeechRatePreset) {
        let utterance = AVSpeechUtterance(string: sample)
        utterance.voice = VoiceCatalog.voice(for: style) ?? AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * rate.rate
        utterance.pitchMultiplier = VoiceCatalog.pitch(for: style)
        utterance.postUtteranceDelay = 0.05
        utterance.volume = 1.0

        currentUtteranceID = ObjectIdentifier(utterance)
        speakingStyle = style
        synthesizer.speak(utterance)
    }

    func stop() {
        neuralToken &+= 1
        neuralPlayer?.delegate = nil
        neuralPlayer?.stop()
        neuralPlayer = nil
        synthesizer.stopSpeaking(at: .immediate)
        currentUtteranceID = nil
        speakingStyle = nil
        deactivateSession()
    }

    private func finishPreview() {
        currentUtteranceID = nil
        neuralPlayer?.delegate = nil
        neuralPlayer = nil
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
            self.finishPreview()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.currentUtteranceID == id else { return }
            self.finishPreview()
        }
    }
}

extension VoicePreviewPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.neuralPlayer === player else { return }
            self.finishPreview()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.neuralPlayer === player else { return }
            self.finishPreview()
        }
    }
}
