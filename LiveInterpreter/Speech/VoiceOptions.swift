import AVFoundation
import Combine
import Foundation

/// 译文播报音色：只保留「标准女声」与「标准男声」两档。
/// 旧版本保存过「温柔女声 / 清亮女声 / 沉稳男声」的取值，读取时统一迁移到这两档。
enum SpeechVoiceStyle: String, CaseIterable, Identifiable, Sendable {
    case standardFemale = "standardFemale"
    case standardMale = "standardMale"

    var id: String { rawValue }

    /// 把本地保存的音色（含旧版四档取值）解析为当前可选音色。
    static func resolveSaved(_ raw: String?) -> SpeechVoiceStyle {
        guard let raw else { return .standardFemale }
        switch raw {
        case SpeechVoiceStyle.standardMale.rawValue, "calmMale":
            return .standardMale
        default:
            return .standardFemale
        }
    }

    var title: String {
        switch self {
        case .standardFemale: return "标准女声"
        case .standardMale: return "标准男声"
        }
    }

    /// 音色页分段控件上的选项名（女声 / 男声）。
    var pickerTitle: String {
        switch self {
        case .standardFemale: return "女声"
        case .standardMale: return "男声"
        }
    }

    var subtitle: String {
        switch self {
        case .standardFemale: return "离线神经网络女声，自然亲切"
        case .standardMale: return "离线神经网络男声，低沉清晰"
        }
    }

    var symbol: String {
        switch self {
        case .standardFemale: return "waveform"
        case .standardMale: return "person.wave.2"
        }
    }

    /// 音高倍率（系统允许范围 0.5–2.0）。
    /// 标准女声保持原声；系统没有可用普通话男声时，标准男声由婷婷降调合成。
    /// 按成年男女基频比（约 120 Hz : 210 Hz ≈ 0.57）取 0.58；
    /// 0.78 仍明显偏女声，再往下接近 0.5 的系统下限会开始失真，0.58 是较低又不至于发闷的位置。
    var pitch: Float {
        switch self {
        case .standardFemale: return 1.0
        case .standardMale: return 0.58
        }
    }

    /// 相对 AVSpeechUtteranceDefaultSpeechRate 的倍率。两档都使用系统标准语速，不再人为加快。
    var rate: Float {
        switch self {
        case .standardFemale: return 1.0
        case .standardMale: return 1.0
        }
    }
}

/// 播报语速：对应音色页的 X0.8 / X1.0 / X1.2 三档，倍率作用于系统默认语速。
enum SpeechRatePreset: String, CaseIterable, Identifiable, Sendable {
    case slow = "0.8"
    case normal = "1.0"
    case fast = "1.2"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slow: return "X0.8"
        case .normal: return "X1.0"
        case .fast: return "X1.2"
        }
    }

    /// 相对 AVSpeechUtteranceDefaultSpeechRate 的倍率。
    var rate: Float {
        switch self {
        case .slow: return 0.8
        case .normal: return 1.0
        case .fast: return 1.2
        }
    }

    static func resolveSaved(_ raw: String?) -> SpeechRatePreset {
        guard let raw else { return .normal }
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

/// 为本机挑选用中文播报语音。
///
/// 关键点（也是旧版「温柔女声 / 清亮女声 / 沉稳男声」听起来不对的原因）：
/// - iOS 17 起 `speechVoices()` 会混入 Eddy、Grandma、Grandpa、Reed、Rocky、Sandy 等“趣味语音”，
///   按音质排序后很容易被选中，听起来像角色配音而不是正常朗读；
/// - Siri 语音虽然出现在列表里，但系统不允许第三方 App 通过 `AVSpeechSynthesizer` 使用，
///   请求时会被替换成别的语音（男声因此失效）；
/// - 普通话真正开放给第三方 App 的常规语音只有婷婷（Tingting）系列，没有独立男声，
///   所以「标准男声」在找不到可用男声时，用婷婷下沉音高合成。
///
/// 系统语音列表枚举较慢，这里整个进程只算一次并缓存。
enum VoiceCatalog {
    private struct Resolved {
        /// 可展示、可用的中文语音（排除趣味语音、Siri 语音与个人声音）。
        let available: [AVSpeechSynthesisVoice]
        let female: AVSpeechSynthesisVoice?
        let nativeMale: AVSpeechSynthesisVoice?
        let presets: [SpeechVoiceStyle: AVSpeechSynthesisVoice]
    }

    private static let resolved: Resolved = makeResolved()

    private static func makeResolved() -> Resolved {
        let chinese = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh") }
        let eligible = chinese
            .filter(isThirdPartyUsable)
            .sorted(by: sortPriority)

        let mainland = eligible.filter { $0.language == "zh-CN" }
        let pool = mainland.isEmpty ? eligible : mainland

        // 优先婷婷（Tingting）系列；没有时退回任意普通女声。
        let femaleCandidates = pool.filter { $0.gender != .male }
        let female = femaleCandidates.first(where: isTingting) ?? femaleCandidates.first
        let nativeMale = pool.first { $0.gender == .male }

        var presets: [SpeechVoiceStyle: AVSpeechSynthesisVoice] = [:]
        let femaleBase = female ?? AVSpeechSynthesisVoice(language: "zh-CN") ?? pool.first
        if let femaleBase {
            presets[.standardFemale] = femaleBase
            // 没有可用男声时，男声复用女声底座，再通过 pitch 下沉得到低沉音色。
            presets[.standardMale] = nativeMale ?? femaleBase
        }

        return Resolved(available: eligible, female: femaleBase, nativeMale: nativeMale, presets: presets)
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
            for style in SpeechVoiceStyle.allCases {
                let desired: AVSpeechSynthesisVoiceGender = style == .standardMale ? .male : .female
                let picked = candidates.first { $0.gender == desired }
                    ?? AVSpeechSynthesisVoice(language: accent.languageIdentifier)
                    ?? candidates.first
                if let picked {
                    map["\(accent.rawValue)|\(style.rawValue)"] = picked
                }
            }
        }
        return map
    }

    /// 英文播报语音（美式 / 英式 × 女声 / 男声）；找不到时回退系统英文默认语音。
    static func englishVoice(for accent: EnglishAccent, style: SpeechVoiceStyle) -> AVSpeechSynthesisVoice? {
        englishCache["\(accent.rawValue)|\(style.rawValue)"]
            ?? AVSpeechSynthesisVoice(language: accent.languageIdentifier)
    }

    static func voice(for style: SpeechVoiceStyle) -> AVSpeechSynthesisVoice? {
        resolved.presets[style]
    }

    /// 标准男声是否用到了系统原生的普通话男声；没有时靠下沉音高合成。
    static var hasNativeMaleVoice: Bool {
        resolved.nativeMale != nil
    }

    /// 实际生效的音高：原生男声不再额外压低，合成男声使用 0.58 倍音高（接近男声基频）。
    static func pitch(for style: SpeechVoiceStyle) -> Float {
        switch style {
        case .standardFemale:
            return 1.0
        case .standardMale:
            return hasNativeMaleVoice ? 1.0 : style.pitch
        }
    }

    /// 当前音色实际使用的发音人名称，供界面展示。
    static func voiceName(for style: SpeechVoiceStyle) -> String? {
        resolved.presets[style]?.name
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
        let speed = max(0.5, min(2.0, rate.rate * style.rate))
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
