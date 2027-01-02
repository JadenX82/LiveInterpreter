import AVFoundation
import UIKit

/// 拍照翻译的相机控制：权限 → 配置后置摄像头预览会话 → 拍照输出 UIImage。
/// 会话操作全部放在内部串行队列，`state` / `isCapturing` 统一回到主线程更新。
final class CameraController: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case preparing
        case ready
        case denied
        case unavailable
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var isCapturing = false

    /// 预览与采集共用的会话；CameraPreviewView 直接挂载该会话。
    let session = AVCaptureSession()

    /// 当前摄像头设备，供预览层建立旋转协调器（横竖屏自动适配）。
    private(set) var device: AVCaptureDevice?

    private let sessionQueue = DispatchQueue(label: "com.example.liveinterpreter.camera", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private var isConfigured = false
    private var photoCompletion: ((UIImage?) -> Void)?
    /// 拍照旋转角度：由预览层的 RotationCoordinator 跟随设备朝向更新，默认竖屏 90°。
    private var captureRotationAngle: CGFloat = 90

    /// 检查相机权限并启动相机（可重复调用：已授权时幂等重启会话）。
    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            // 先回到「准备中」：重拍 / 从后台回来尚未真正 startRunning 前，避免快门在停流会话上被按下。
            setState(.preparing)
            configureIfNeededAndStart()
        case .notDetermined:
            setState(.preparing)
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.configureIfNeededAndStart()
                } else {
                    self.setState(.denied)
                }
            }
        case .denied, .restricted:
            setState(.denied)
        @unknown default:
            setState(.denied)
        }
    }

    /// 停止取景（拍照完成或页面退出时调用，省电并释放摄像头；再次 `start()` 可恢复）。
    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    /// 预览层根据设备朝向算出的拍照角度，主线程调用。
    func updateCaptureRotationAngle(_ angle: CGFloat) {
        captureRotationAngle = angle
    }

    /// 拍照；回调在主线程，失败时 `image` 为 nil。
    func capturePhoto(completion: @escaping (UIImage?) -> Void) {
        guard state == .ready, !isCapturing else { return }
        isCapturing = true
        let angle = captureRotationAngle
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.isConfigured, self.session.isRunning else {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    completion(nil)
                }
                return
            }
            // 拍照前同步当前朝向：横屏拍出的照片才是正向的。
            if let connection = self.photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .quality
            self.photoCompletion = completion
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    // MARK: - 会话配置

    private func configureIfNeededAndStart() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured, !self.configureSession() { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.setState(.ready)
        }
    }

    private func configureSession() -> Bool {
        // 优先用后置双宽虚拟设备（广角 + 超广角）：靠近文字时系统会自动切到超广角完成微距对焦。
        let camera = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        guard let device = camera else {
            setState(.unavailable)
            return false
        }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            setState(.unavailable)
            return false
        }
        session.beginConfiguration()
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(photoOutput) else {
            session.commitConfiguration()
            setState(.unavailable)
            return false
        }
        session.addInput(input)
        session.addOutput(photoOutput)
        // AVCapturePhotoOutput 默认最高质量为 .balanced；不先提升就请求 .quality 会抛 NSInvalidArgumentException 闪退。
        photoOutput.maxPhotoQualityPrioritization = .quality
        configureAutoMacro(for: device)
        // 默认竖屏 90°；横屏时由预览层的 RotationCoordinator 在拍照前更新。
        if let connection = photoOutput.connection(with: .video),
           connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        session.commitConfiguration()
        DispatchQueue.main.async { [weak self] in
            self?.device = device
        }
        isConfigured = true
        return true
    }

    /// 自动微距：虚拟多摄设备设为 auto 后，主摄近距离无法合焦时系统会自动切到超广角。
    /// 同时把倍率设为第一档切换倍率（1x 广角视野），避免默认 zoom=1 落在超广角全视野。
    private func configureAutoMacro(for device: AVCaptureDevice) {
        guard let wideZoom = device.virtualDeviceSwitchOverVideoZoomFactors.first else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.primaryConstituentDeviceSwitchingBehavior != .unsupported {
                device.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
            }
            device.videoZoomFactor = min(
                max(CGFloat(truncating: wideZoom), device.minAvailableVideoZoomFactor),
                device.maxAvailableVideoZoomFactor
            )
        } catch {
            // 配置失败时保持默认镜头与倍率，不影响拍照。
        }
    }

    private func setState(_ newState: State) {
        DispatchQueue.main.async { [weak self] in
            self?.state = newState
        }
    }
}

extension CameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let image: UIImage? = {
            guard error == nil, let data = photo.fileDataRepresentation() else { return nil }
            return UIImage(data: data)
        }()
        let completion = photoCompletion
        photoCompletion = nil
        DispatchQueue.main.async { [weak self] in
            self?.isCapturing = false
            completion?(image)
        }
    }
}
