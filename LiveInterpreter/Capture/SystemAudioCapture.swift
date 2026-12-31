import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import QuartzCore
import ScreenCaptureKit

/// iOS 27：用系统共享面板拿到 SCContentFilter，再以 SCStream 采集其他 App 的音频 / 屏幕画面。
/// 采集跑在 App 自己的进程里，不需要 Broadcast Extension，也没有 50 MB 内存上限。
final class SystemAudioCapture: NSObject {
    enum Mode {
        /// 采集其他 App 的音频（音视频翻译 / 同传）。
        case audio
        /// 只采集屏幕画面帧（屏幕内容翻译，不采集声音）。
        case screen
    }

    let mode: Mode

    init(mode: Mode = .audio) {
        self.mode = mode
        super.init()
    }

    /// 每个音频块回调一次，回调发生在内部串行队列上。
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// 每个屏幕画面帧回调一次（已节流），回调发生在内部串行队列上。
    var onFrame: ((CGImage) -> Void)?
    /// 即将调用 startCapture（用户已在系统面板确认选择）；用于记录此刻其他音频状态。
    var onCaptureStarting: (() -> Void)?
    /// 系统性采集真正开始（用户已在系统面板确认）。
    var onStarted: (() -> Void)?
    /// 采集停止或失败；用户取消面板时为 nil。
    var onStopped: ((Error?) -> Void)?
    /// 采集启动 / 重试日志（供上层写入画中画诊断日志）。
    var onLog: ((String) -> Void)?
    /// 每次尝试启动采集前调用（参数为第几次尝试，从 0 开始）；上层可在此调整音频会话配置。
    var prepareAttempt: ((Int) -> Void)?

    private var stream: SCStream?
    /// 全局唯一的面板观察者与「当前等待/接收共享选择的采集实例」。
    /// 不能用每个实例各自注册观察者：SCContentSharingPicker 会把选择回调发给所有观察者，
    /// 同传和沉浸式两个采集器都会注册，用户确认一次就会同时启动两条 SCStream，
    /// 系统只允许一条，另一条直接失败（-3802）且残留占用共享会话。
    fileprivate static var sharedObserver: PickerObserver?
    fileprivate static var activePresenter: SystemAudioCapture?
    private let audioQueue = DispatchQueue(label: "com.example.liveinterpreter.audio", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.example.liveinterpreter.video", qos: .userInitiated)
    private let ciContext = CIContext()
    /// 屏幕帧节流间隔：OCR 不需要逐帧处理，间隔内的帧直接丢弃。
    private let frameMinInterval: CFTimeInterval = 0.8
    private var lastFrameTime: CFTimeInterval = 0
    /// 每次 stop / 重新选择都会自增，用来识别“启动途中被取消”的采集流。
    private var startGeneration = 0
    /// 最近一次选定的采集过滤器：系统在视频切画中画等场景停流时用它自动恢复采集。
    private var lastFilter: SCContentFilter?
    private var recoveryTask: Task<Void, Never>?
    private var recoveryAttempts = 0
    private var didReceiveAudio = false
    private let recoveryLimit = 3

    // MARK: - 生命周期

    /// 弹出系统共享面板（屏幕 + 音频）。用户确认后才会真正开始采集。
    func presentPicker() {
        let picker = SCContentSharingPicker.shared
        if Self.sharedObserver == nil {
            let observer = PickerObserver()
            Self.sharedObserver = observer
            picker.add(observer)
        }
        let previous = Self.activePresenter
        Self.activePresenter = self
        if let previous, previous !== self {
            // 上一次会话的面板还悬着（例如用户没确认也没取消就切去另一个功能）：先收掉它。
            Task { await previous.stop() }
        }
        picker.isActive = true
        picker.present()
    }

    func stop() async {
        startGeneration &+= 1
        if Self.activePresenter === self { Self.activePresenter = nil }
        recoveryTask?.cancel()
        recoveryTask = nil
        lastFilter = nil
        recoveryAttempts = 0
        didReceiveAudio = false
        lastFrameTime = 0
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
        if Self.activePresenter === self { Self.activePresenter = nil }
        recoveryTask?.cancel()
        recoveryTask = nil
        Task { [weak self] in
            await self?.begin(with: filter, isRecovery: false)
        }
    }

    fileprivate func pickerDidCancel() {
        if Self.activePresenter === self { Self.activePresenter = nil }
        // 已经有流在跑（或正在自动恢复）时，用户取消再次选择不影响当前采集。
        if stream == nil && recoveryTask == nil {
            onStopped?(nil)
        }
    }

    fileprivate func pickerDidFail(_ error: any Error) {
        if Self.activePresenter === self { Self.activePresenter = nil }
        onStopped?(error)
    }

    private func begin(with filter: SCContentFilter, isRecovery: Bool) async {
        if !isRecovery {
            await stop()
            lastFilter = filter
            recoveryAttempts = 0
            didReceiveAudio = false
        }
        let generation = startGeneration
        // 刚确认共享 / 画中画刚启动时，系统偶尔会瞬时拒绝启动（流启动失败、音频流启动失败等），
        // 对这类可重试错误原地重试；每次重试前通知上层切换音频会话模式（画中画 .moviePlayback
        // 与系统音频采集不一定兼容，换 default / spokenAudio 再试）。
        let maxAttempts = isRecovery ? 1 : 3
        for attempt in 0..<maxAttempts {
            guard generation == startGeneration else { return }
            if attempt > 0 {
                let delay = attempt == 1 ? 350 : 800
                log("采集启动重试（第 \(attempt + 1) 次，等待 \(delay)ms）")
                try? await Task.sleep(for: .milliseconds(delay))
                guard generation == startGeneration else { return }
            }
            prepareAttempt?(attempt)

            let newStream = SCStream(filter: filter, configuration: makeConfiguration(for: filter), delegate: self)
            do {
                let outputType: SCStreamOutputType = mode == .audio ? .audio : .screen
                let outputQueue = mode == .audio ? audioQueue : videoQueue
                try newStream.addStreamOutput(self, type: outputType, sampleHandlerQueue: outputQueue)
                if attempt == 0 {
                    onCaptureStarting?()
                }
                try await startCapture(newStream)

                // 启动过程中用户已经点了结束 / 重新选择：这条流已经过期，立刻收掉，避免“幽灵采集”。
                guard generation == startGeneration else {
                    await stopStream(newStream)
                    return
                }
                self.stream = newStream
                if !isRecovery {
                    onStarted?()
                }
                return
            } catch {
                guard generation == startGeneration else {
                    await stopStream(newStream)
                    return
                }
                // 启动失败的流也要 stop，释放系统侧这次共享会话；否则残留的会话会让之后的采集一直无法启动。
                await stopStream(newStream)
                log("采集启动失败（第 \(attempt + 1) 次）：\(describe(error))")
                if attempt + 1 < maxAttempts, isRetryableStartError(error) {
                    continue
                }
                if isTargetGone(error) {
                    // 启动 / 恢复途中目标 App 已关闭：按正常结束处理，结束同传。
                    onStopped?(nil)
                } else if shouldRecover(from: error) {
                    handleRecoverableFailure(error)
                } else {
                    onStopped?(error)
                }
                return
            }
        }
    }

    private func makeConfiguration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        switch mode {
        case .audio:
            configuration.capturesAudio = true
            // 关键：排除本 App 的声音，否则自己播的译文 TTS 会被再次采回来形成回环。
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 1
        case .screen:
            // 只采画面、不采声音；输出尺寸取共享内容的逻辑尺寸 × 像素倍率。
            configuration.capturesAudio = false
            let scale = CGFloat(filter.pointPixelScale)
            let rect = filter.contentRect
            configuration.width = max(1, Int((rect.width * scale).rounded()))
            configuration.height = max(1, Int((rect.height * scale).rounded()))
        }
        return configuration
    }

    /// CVPixelBuffer（屏幕帧，BGRA）→ CGImage。
    private func makeCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        return ciContext.createCGImage(image, from: image.extent)
    }

    private func log(_ message: String) {
        onLog?(message)
    }

    private func describe(_ error: any Error) -> String {
        let nsError = error as NSError
        return "\(error.localizedDescription) [\(nsError.domain) \(nsError.code)]"
    }

    /// 采集启动阶段的瞬时错误（流 / 音频流启动失败、系统内部错误、状态竞争）允许原地重试；
    /// 权限不足、参数无效、用户主动停止等直接按失败处理。
    private func isRetryableStartError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SCStreamError.errorDomain,
              let code = SCStreamError.Code(rawValue: nsError.code)
        else { return true }
        switch code {
        case .failedToStart,
             .failedToStartAudioCapture,
             .internalError,
             .attemptToStartStreamState,
             .systemStoppedStream:
            return true
        default:
            return false
        }
    }

    /// 视频切到画中画、源 App 窗口切换等系统行为可能让采集流被系统停掉。
    /// 只对系统级可恢复错误自动重建采集流，用户主动停止 / 拒绝权限时立即结束，避免误重启。
    /// 采集目标 App 已关闭 / 连接失效的判定见 `isTargetGone(_:)`，不在这里恢复。
    private func shouldRecover(from error: any Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SCStreamError.errorDomain,
              let code = SCStreamError.Code(rawValue: nsError.code)
        else { return false }
        switch code {
        case .systemStoppedStream:
            return true
        default:
            return false
        }
    }

    /// 采集目标 App 已退出 / 连接失效：此时 `lastFilter` 指向的 App 已不存在，
    /// 重建采集流没有意义，应直接按正常结束通知上层结束同传（不显示错误、不再自动重试）。
    private func isTargetGone(_ error: any Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SCStreamError.errorDomain,
              let code = SCStreamError.Code(rawValue: nsError.code)
        else { return false }
        switch code {
        case .failedApplicationConnectionInvalid,
             .failedApplicationConnectionInterrupted,
             .failedNoMatchingApplicationContext:
            return true
        default:
            return false
        }
    }

    private func handleRecoverableFailure(_ error: any Error) {
        guard let filter = lastFilter, recoveryAttempts < recoveryLimit else {
            onStopped?(error)
            return
        }
        recoveryAttempts += 1
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            await self?.begin(with: filter, isRecovery: true)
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
        switch mode {
        case .audio:
            guard type == .audio,
                  let buffer = Self.makePCMBuffer(from: sampleBuffer)
            else { return }
            if !didReceiveAudio {
                didReceiveAudio = true
                recoveryAttempts = 0
            }
            onBuffer?(buffer)
        case .screen:
            guard type == .screen,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
            else { return }
            let now = CACurrentMediaTime()
            guard now - lastFrameTime >= frameMinInterval else { return }
            lastFrameTime = now
            guard let frame = makeCGImage(from: pixelBuffer) else { return }
            onFrame?(frame)
        }
    }
}

// MARK: - SCStreamDelegate

extension SystemAudioCapture: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        guard self.stream === stream else { return }
        self.stream = nil

        let nsError = error as NSError
        if nsError.domain == SCStreamError.errorDomain,
           nsError.code == SCStreamError.Code.userStopped.rawValue {
            // 用户从系统共享指示条主动停止：按正常结束处理，不显示为失败。
            onStopped?(nil)
            return
        }
        if isTargetGone(error) {
            // 采集目标 App 被关闭 / 连接失效：直接结束同传，不自动重建采集流。
            onStopped?(nil)
            return
        }
        if shouldRecover(from: error) {
            handleRecoverableFailure(error)
        } else {
            onStopped?(error)
        }
    }
}

// MARK: - 共享选择面板回调

private final class PickerObserver: NSObject, SCContentSharingPickerObserver {
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        SystemAudioCapture.activePresenter?.pickerDidUpdate(filter)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        SystemAudioCapture.activePresenter?.pickerDidCancel()
    }

    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        SystemAudioCapture.activePresenter?.pickerDidFail(error)
    }
}
