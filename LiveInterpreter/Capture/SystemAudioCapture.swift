import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

/// iOS 27：用系统共享面板拿到 SCContentFilter，再以 SCStream 采集其他 App 的音频。
/// 采集跑在 App 自己的进程里，不需要 Broadcast Extension，也没有 50 MB 内存上限。
final class SystemAudioCapture: NSObject {
    /// 每个音频块回调一次，回调发生在内部串行队列上。
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// 系统性采集真正开始（用户已在系统面板确认）。
    var onStarted: (() -> Void)?
    /// 采集停止或失败；用户取消面板时为 nil。
    var onStopped: ((Error?) -> Void)?

    private var stream: SCStream?
    private var pickerObserver: PickerObserver?
    private let audioQueue = DispatchQueue(label: "com.example.liveinterpreter.audio", qos: .userInitiated)
    /// 每次 stop / 重新选择都会自增，用来识别“启动途中被取消”的采集流。
    private var startGeneration = 0

    // MARK: - 生命周期

    /// 弹出系统共享面板（屏幕 + 音频）。用户确认后才会真正开始采集。
    func presentPicker() {
        let picker = SCContentSharingPicker.shared
        if pickerObserver == nil {
            let observer = PickerObserver(owner: self)
            pickerObserver = observer
            picker.add(observer)
        }
        picker.isActive = true
        picker.present()
    }

    func stop() async {
        startGeneration &+= 1
        guard let stream else { return }
        self.stream = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stream.stopCapture { _ in
                continuation.resume()
            }
        }
    }

    /// 等音频回调队列排空，保证后续释放转写引擎时没有 in-flight 的 append。
    func flushPendingAudio() {
        audioQueue.sync {}
    }

    // MARK: - 私有

    fileprivate func pickerDidUpdate(_ filter: SCContentFilter) {
        Task { [weak self] in
            await self?.start(with: filter)
        }
    }

    fileprivate func pickerDidCancel() {
        // 已经有流在跑时，用户取消再次选择不影响当前采集。
        if stream == nil {
            onStopped?(nil)
        }
    }

    fileprivate func pickerDidFail(_ error: any Error) {
        onStopped?(error)
    }

    private func start(with filter: SCContentFilter) async {
        await stop()
        let generation = startGeneration

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        // 关键：排除本 App 的声音，否则自己播的译文 TTS 会被再次采回来形成回环。
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 1

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            try await startCapture(stream)

            // 启动过程中用户已经点了结束 / 重新选择：这条流已经过期，立刻收掉，避免“幽灵采集”。
            guard generation == startGeneration else {
                await stopStream(stream)
                return
            }
            self.stream = stream
            onStarted?()
        } catch {
            if generation == startGeneration {
                onStopped?(error)
            }
        }
    }

    private func stopStream(_ stream: SCStream) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stream.stopCapture { _ in
                continuation.resume()
            }
        }
    }

    private func startCapture(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stream.startCapture { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    /// CMSampleBuffer → AVAudioPCMBuffer（SCK 音频流为 48 kHz LPCM）。
    private static func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard sampleBuffer.isValid,
              let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription),
              let format = AVAudioFormat(streamDescription: streamDescription)
        else { return nil }

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        else { return nil }

        pcmBuffer.frameLength = frameCount
        do {
            try sampleBuffer.copyPCMData(
                fromRange: 0..<Int(frameCount),
                into: pcmBuffer.mutableAudioBufferList
            )
        } catch {
            return nil
        }
        return pcmBuffer
    }
}

// MARK: - SCStreamOutput

extension SystemAudioCapture: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio,
              let buffer = Self.makePCMBuffer(from: sampleBuffer)
        else { return }
        onBuffer?(buffer)
    }
}

// MARK: - SCStreamDelegate

extension SystemAudioCapture: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        if self.stream === stream {
            self.stream = nil
        }
        onStopped?(error)
    }
}

// MARK: - 共享选择面板回调

private final class PickerObserver: NSObject, SCContentSharingPickerObserver {
    weak var owner: SystemAudioCapture?

    init(owner: SystemAudioCapture) {
        self.owner = owner
        super.init()
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        owner?.pickerDidUpdate(filter)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        owner?.pickerDidCancel()
    }

    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        owner?.pickerDidFail(error)
    }
}
