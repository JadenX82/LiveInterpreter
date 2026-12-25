import AVFoundation
import Foundation

/// 用 AVAudioEngine 采集手机麦克风（面对面人声），输出 PCM buffer 交给转写引擎。
/// 对话模式与同传（ScreenCaptureKit 采系统音频）是两套独立的采集链路。
final class MicrophoneCapture {
    /// 每个音频块回调一次，回调发生在内部串行队列上。
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onError: ((Error) -> Void)?

    private let audioEngine = AVAudioEngine()
    private let audioQueue = DispatchQueue(label: "com.example.liveinterpreter.conversation-mic", qos: .userInitiated)
    private var isRunning = false

    // MARK: - 生命周期

    func start() throws {
        guard !isRunning else { return }
        let inputNode = audioEngine.inputNode
        let format = inputNode.inputFormat(forBus: 0)

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.audioQueue.async {
                self.onBuffer?(buffer)
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isRunning = true
        } catch {
            inputNode.removeTap(onBus: 0)
            throw error
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
    }

    /// 等音频回调队列排空，避免释放转写引擎时仍有 in-flight 的 append。
    func flush() {
        audioQueue.sync {}
    }
}
