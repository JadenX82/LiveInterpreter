import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

/// iOS 27：用系统共享面板拿到 SCContentFilter，再以 SCStream 采集整个屏幕的视频帧，
/// 交给 Vision 做 OCR。采集跑在主 App 进程内，不需要 Broadcast Extension（iOS 27 已不再支持），
/// 也没有独立进程的内存上限。
final class ScreenVideoCapture: NSObject {
    /// 每收到一帧屏幕画面回调一次（CVPixelBuffer），回调发生在内部串行队列上。
    var onFrame: ((CVPixelBuffer) -> Void)?
    /// 开始采集后收到第一帧画面时回调一次（用于诊断「采集开始了但没出帧」）。
    var onFirstFrame: (() -> Void)?
    /// 系统性采集真正开始（用户已在系统面板确认）。
    var onStarted: (() -> Void)?
    /// 采集停止或失败；用户取消面板时为 nil。
    var onStopped: ((Error?) -> Void)?

    private var stream: SCStream?
    private var pickerObserver: PickerObserver?
    private let videoQueue = DispatchQueue(label: "com.example.liveinterpreter.screenvideo", qos: .userInitiated)
    /// 每次 stop / 重新选择都会自增，用来识别“启动途中被取消”的采集流。
    private var startGeneration = 0
    private var lastFilter: SCContentFilter?
    private var recoveryTask: Task<Void, Never>?
    private var recoveryAttempts = 0
    private var didReceiveFrame = false
    private let recoveryLimit = 3

    // MARK: - 生命周期

    /// 弹出系统共享面板（整个屏幕 / 某个 App）。用户确认后才会真正开始采集视频帧。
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
        recoveryTask?.cancel()
        recoveryTask = nil
        lastFilter = nil
        recoveryAttempts = 0
        didReceiveFrame = false
        guard let stream else { return }
        self.stream = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stream.stopCapture { _ in
                continuation.resume()
            }
        }
    }

    // MARK: - 私有

    fileprivate func pickerDidUpdate(_ filter: SCContentFilter) {
        recoveryTask?.cancel()
        recoveryTask = nil
        Task { [weak self] in
            await self?.begin(with: filter, isRecovery: false)
        }
    }

    fileprivate func pickerDidCancel() {
        if stream == nil && recoveryTask == nil {
            onStopped?(nil)
        }
    }

    fileprivate func pickerDidFail(_ error: any Error) {
        onStopped?(error)
    }

    private func begin(with filter: SCContentFilter, isRecovery: Bool) async {
        if !isRecovery {
            await stop()
            lastFilter = filter
            recoveryAttempts = 0
            didReceiveFrame = false
        }
        let generation = startGeneration

        let configuration = SCStreamConfiguration()
        // 只要视频帧（屏幕画面），不要音频；帧率由系统控制，OCR 侧已做 0.8s 节流。
        configuration.capturesAudio = false

        let newStream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
            try await startCapture(newStream)

            guard generation == startGeneration else {
                await stopStream(newStream)
                return
            }
            self.stream = newStream
            if !isRecovery {
                onStarted?()
            }
        } catch {
            guard generation == startGeneration else { return }
            if shouldRecover(from: error) {
                handleRecoverableFailure(error)
            } else {
                onStopped?(error)
            }
        }
    }

    /// 系统停流 / 源 App 窗口切换等可恢复错误时自动重建采集流。
    private func shouldRecover(from error: any Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SCStreamError.errorDomain,
              let code = SCStreamError.Code(rawValue: nsError.code)
        else { return false }
        switch code {
        case .systemStoppedStream,
             .failedApplicationConnectionInvalid,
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
}

// MARK: - SCStreamOutput

extension ScreenVideoCapture: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else { return }
        if !didReceiveFrame {
            didReceiveFrame = true
            recoveryAttempts = 0
            onFirstFrame?()
        }
        onFrame?(pixelBuffer)
    }
}

// MARK: - SCStreamDelegate

extension ScreenVideoCapture: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        guard self.stream === stream else { return }
        self.stream = nil

        let nsError = error as NSError
        if nsError.domain == SCStreamError.errorDomain,
           nsError.code == SCStreamError.Code.userStopped.rawValue {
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
    weak var owner: ScreenVideoCapture?

    init(owner: ScreenVideoCapture) {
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
