import AVFoundation
import Foundation

/// 后台静音保活：同传期间循环播放一段全零 PCM 的静音 WAV。
///
/// 背景：App 切到后台后，`audio` 后台模式要求「持续播放音频」才不会被系统回收音频会话、
/// 甚至挂起进程。同传是「有译文才播一句」的间歇性发声，说话人一停顿，系统就可能判定
/// App 已停止播放音频，于是下一句译文的播报会无声（字幕还在走，采集也没断）。
///
/// 对策：用一段静音音频无限循环播放，让系统始终认为 App 在出声，从而——
///   1. 音频会话在后台持续活跃，译文播报随时能插入；
///   2. App 主进程不被挂起，采集（ScreenCaptureKit）与转写、翻译链路稳定运行。
/// 静音数据音量为零、且会话使用 `.mixWithOthers`，不会盖过正在播放的原声。
final class AudioKeepAlive {
    private var player: AVAudioPlayer?
    /// 会话选项：同传默认 duckOthers（播报时压低原声）；屏幕翻译只混音、不压低其他 App 的声音。
    private let categoryOptions: AVAudioSession.CategoryOptions
    /// 会话模式：同传使用 spokenAudio；屏幕翻译与画中画保持一致（moviePlayback），
    /// 避免切成 spokenAudio 时让其他正在播放语音的 App 误判而暂停。
    private let sessionMode: AVAudioSession.Mode

    init(
        categoryOptions: AVAudioSession.CategoryOptions = [.mixWithOthers, .duckOthers],
        sessionMode: AVAudioSession.Mode = .spokenAudio
    ) {
        self.categoryOptions = categoryOptions
        self.sessionMode = sessionMode
    }

    var isRunning: Bool { player != nil }

    /// 启动保活。幂等：已在运行时直接返回。
    func start() {
        guard player == nil else { return }

        // 与播报共用同一套会话配置，避免 category 来回切换导致路由抖动；
        // 若当前会话配置已经一致则跳过 setCategory，减少对正在播放的其他音频的打扰。
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback
            || session.mode != sessionMode
            || session.categoryOptions != categoryOptions {
            try? session.setCategory(.playback, mode: sessionMode, options: categoryOptions)
        }
        try? session.setActive(true)

        guard let p = try? AVAudioPlayer(
            data: Self.silentWAV(seconds: 1.0, sampleRate: 44_100),
            fileTypeHint: AVFileType.wav.rawValue
        ) else { return }

        p.numberOfLoops = -1
        p.volume = 1.0          // 数据本身全零（静音），音量用 1.0 让播放器状态最“真实”。
        _ = p.prepareToPlay()
        if p.play() {
            player = p
        }
    }

    func stop() {
        player?.stop()
        player = nil
    }

    /// 外部重置过音频会话（如恢复同传时归还会话再重新激活）后，重新起播静音保活。
    func restartAfterSessionReset() {
        stop()
        start()
    }

    /// 生成一段 16-bit、单声道、全零采样的 PCM WAV（纯静音，无底噪）。
    private static func silentWAV(seconds: Double, sampleRate: Int) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = Int(bitsPerSample / 8)
        let sampleCount = Int(Double(sampleRate) * seconds)
        let dataSize = sampleCount * Int(numChannels) * bytesPerSample
        let byteRate = sampleRate * Int(numChannels) * bytesPerSample
        let blockAlign = Int(numChannels) * bytesPerSample

        var data = Data()
        func appendASCII(_ s: String) { data.append(s.data(using: .ascii)!) }
        func appendLE16(_ v: UInt16) {
            data.append(UInt8(v & 0xFF)); data.append(UInt8((v >> 8) & 0xFF))
        }
        func appendLE32(_ v: UInt32) {
            data.append(UInt8(v & 0xFF)); data.append(UInt8((v >> 8) & 0xFF))
            data.append(UInt8((v >> 16) & 0xFF)); data.append(UInt8((v >> 24) & 0xFF))
        }

        appendASCII("RIFF")
        appendLE32(UInt32(36 + dataSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE32(16)                       // fmt chunk size
        appendLE16(1)                        // PCM
        appendLE16(numChannels)
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(byteRate))
        appendLE16(UInt16(blockAlign))
        appendLE16(bitsPerSample)
        appendASCII("data")
        appendLE32(UInt32(dataSize))
        data.append(Data(count: dataSize))   // 全零采样 = 静音
        return data
    }
}
