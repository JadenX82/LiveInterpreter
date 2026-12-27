import CoreMedia
import Foundation
import ReplayKit
import Vision

/// 屏幕内容翻译的广播上传扩展：接收系统推来的屏幕视频帧，节流后用 Vision OCR 识别屏幕文字，
/// 再通过 127.0.0.1 回环地址 POST 给主 App（主 App 负责翻译 + 画中画浮窗展示）。
/// 扩展是独立进程，App Group 在免费重签下不可用，故复用回环 HTTP 通信。
final class SampleHandler: RPBroadcastSampleHandler {

    /// OCR 节流间隔：屏幕录制帧率很高，没必要每帧都识别。
    private let ocrInterval: TimeInterval = 0.8
    private var lastOCRAt = Date.distantPast

    /// Vision 识别语言，从主 App 的 /config 读取后填充。
    private var recognitionLanguages: [String] = ["en-US"]

    /// 上一次上报的文本，用于去重（屏幕没变化就不重复翻译）。
    private var lastSentText = ""

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // MARK: - 生命周期

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        // 广播一开始就读主 App 的源语言配置（主 App 在弹广播选择器前就已起好回环服务器）。
        loadConfig()
    }

    override func broadcastPaused() {
        // 屏幕共享被暂停：不额外处理，恢复后继续 OCR。
    }

    override func broadcastResumed() {
        loadConfig()
    }

    override func broadcastFinished() {
        // 结束共享：无需特殊清理。
    }

    // MARK: - 帧处理

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }

        let now = Date()
        guard now.timeIntervalSince(lastOCRAt) >= ocrInterval else { return }
        lastOCRAt = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        recognizeText(in: pixelBuffer)
    }

    // MARK: - OCR

    private func recognizeText(in pixelBuffer: CVPixelBuffer) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = recognitionLanguages
        request.usesLanguageCorrection = true
        request.completionHandler = { [weak self] request, error in
            guard error == nil, let self else { return }
            self.handleResults(request)
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            // 单帧识别失败（如尺寸异常）直接跳过，等下一帧。
        }
    }

    private func handleResults(_ request: VNRequest) {
        guard let observations = request.results as? [VNRecognizedTextObservation], !observations.isEmpty else { return }

        // Vision 坐标系原点在左下，按 midY 降序即“从上到下”排列屏幕文字。
        let lines = observations
            .compactMap { obs -> (String, CGFloat)? in
                guard let candidate = obs.topCandidates(1).first,
                      !candidate.string.isEmpty
                else { return nil }
                return (candidate.string, obs.boundingBox.midY)
            }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }

        guard !lines.isEmpty else { return }
        let text = lines.joined(separator: "\n")
        guard text != lastSentText else { return }
        lastSentText = text
        send(text: text)
    }

    // MARK: - 回环上报

    private func send(text: String) {
        var request = URLRequest(url: ScreenOCRRelay.ocrURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(ScreenOCRRelay.OCRPayload(text: text))
        session.dataTask(with: request).resume()
    }

    private func loadConfig() {
        var request = URLRequest(url: ScreenOCRRelay.configURL)
        request.httpMethod = "GET"
        session.dataTask(with: request) { [weak self] data, _, _ in
            guard let self,
                  let data,
                  let config = try? JSONDecoder().decode(ScreenOCRRelay.ConfigResponse.self, from: data)
            else { return }
            self.apply(config: config)
        }.resume()
    }

    private func apply(config: ScreenOCRRelay.ConfigResponse) {
        switch config.sourceLanguage {
        case "ja":
            recognitionLanguages = ["ja-JP"]
        case "ko":
            recognitionLanguages = ["ko-KR"]
        default:
            recognitionLanguages = ["en-US"]
        }
    }
}
