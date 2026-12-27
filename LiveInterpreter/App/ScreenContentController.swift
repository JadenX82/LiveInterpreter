import AVFoundation
import Foundation
import ReplayKit
import Translation
import UIKit

/// 屏幕内容翻译控制器：编排「广播扩展采集屏幕 → OCR → 翻译 → 画中画浮窗」全链路。
///
/// 时序（与同传一致，先画中画再弹系统面板，避免面板把 App 切到 inactive 打断画中画启动）：
/// 1. `begin` 同步拉起画中画浮窗并启动回环 OCR 服务器；
/// 2. 画中画成功启动后，弹出系统广播选择器（ReplayKit）；
/// 3. 用户选择「即听同传」扩展后屏幕录制开始，扩展 OCR 出的文字经回环地址推回主 App；
/// 4. 主 App 用 Translation framework 翻译后刷新浮窗。
@MainActor
final class ScreenContentController: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle
        case preparing
        case running
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var liveSource = ""
    @Published var errorMessage: String?

    /// 画中画浮窗（渲染「原文 + 译文」）。
    let pip = SubtitlePipController()

    private let server = ScreenOCRServer()
    private var translator: TranslationEngine?
    private var currentTranslation = ""
    private var lastTranslatedText = ""
    private var translationTask: Task<Void, Never>?
    private var pipStartTimeoutTask: Task<Void, Never>?
    private var sourceLanguage: SourceLanguage = .english

    override init() {
        super.init()
        server.sourceLanguageProvider = { "en" }
        server.onText = { [weak self] text in
            Task { @MainActor [weak self] in
                self?.handleOCRText(text)
            }
        }
        pip.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorMessage = "浮窗启动失败：\(message)"
            }
        }
    }

    var isBusy: Bool {
        switch status {
        case .preparing, .running: return true
        case .idle, .failed: return false
        }
    }

    // MARK: - 启动

    /// 开启屏幕内容翻译（同步入口，必须在用户手势链里调用）。
    func begin(sourceLanguage: SourceLanguage) {
        guard !isBusy else { return }
        self.sourceLanguage = sourceLanguage
        status = .preparing
        errorMessage = nil
        liveSource = ""
        currentTranslation = ""
        lastTranslatedText = ""
        translator = TranslationEngine(source: sourceLanguage)

        // 回环服务器先起好，扩展广播一开始就能读到源语言（值捕获，避免跨线程访问）。
        server.sourceLanguageProvider = { sourceLanguage.rawValue }
        server.start()

        pip.onDidStart = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipStartTimeoutTask?.cancel()
                self.pipStartTimeoutTask = nil
                guard self.status == .preparing else { return }
                self.presentBroadcastPicker()
            }
        }

        pip.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipStartTimeoutTask?.cancel()
                self.pipStartTimeoutTask = nil
                self.server.stop()
                self.status = .failed(message)
                self.errorMessage = "浮窗启动失败：\(message)"
            }
        }

        // 超时诊断：画中画若被静默拒绝，提示用户查看诊断日志。
        pipStartTimeoutTask?.cancel()
        pipStartTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            if self.status == .preparing, !self.pip.isActive, self.pip.lastErrorMessage == nil {
                self.errorMessage = "浮窗启动无响应，请点「画中画诊断」查看并反馈日志。"
            }
        }

        if pip.isActive {
            presentBroadcastPicker()
        } else {
            pip.start()
        }
    }

    private func presentBroadcastPicker() {
        RPBroadcastActivityViewController.load(
            withPreferredExtension: ScreenOCRRelay.extensionBundleID
        ) { [weak self] picker, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error {
                    self.server.stop()
                    self.status = .failed(error.localizedDescription)
                    self.errorMessage = error.localizedDescription
                    return
                }
                guard let picker else {
                    self.server.stop()
                    self.status = .failed("无法弹出屏幕共享选择器")
                    return
                }
                picker.delegate = self
                guard let top = Self.topViewController() else {
                    self.server.stop()
                    self.status = .failed("无法弹出屏幕共享选择器")
                    return
                }
                top.present(picker, animated: true)
            }
        }
    }

    // MARK: - OCR → 翻译 → 浮窗

    private func handleOCRText(_ text: String) {
        guard status == .running else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != liveSource else { return }

        liveSource = trimmed
        // 原文立即进浮窗，译文保持上一句，体现“跟手”。
        pip.update(source: trimmed, translation: currentTranslation)

        // 屏幕没变化时扩展已去重；这里再取消旧的翻译任务，只保留最新一屏。
        translationTask?.cancel()
        translationTask = Task { [weak self] in
            await self?.translate(trimmed)
        }
    }

    private func translate(_ text: String) async {
        guard status == .running, let translator else { return }
        do {
            let translation = try await translator.translate(text)
            guard !translation.isEmpty, status == .running else { return }
            currentTranslation = translation
            lastTranslatedText = text
            pip.update(source: liveSource, translation: translation)
        } catch {
            errorMessage = "翻译失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 停止

    func stop() async {
        pipStartTimeoutTask?.cancel()
        pipStartTimeoutTask = nil
        translationTask?.cancel()
        translationTask = nil
        server.stop()
        translator = nil
        liveSource = ""
        currentTranslation = ""
        lastTranslatedText = ""
        pip.stop()
        status = .idle
    }

    // MARK: - 工具

    private static func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }),
            let window = scene.windows.first(where: { $0.isKeyWindow }),
            let root = window.rootViewController
        else { return nil }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }
}

// MARK: - RPBroadcastActivityViewControllerDelegate

extension ScreenContentController: RPBroadcastActivityViewControllerDelegate {
    func broadcastActivityViewController(
        _ broadcastActivityViewController: RPBroadcastActivityViewController,
        didFinishWith broadcastController: RPBroadcastController?,
        error: Error?
    ) {
        if let error {
            server.stop()
            status = .failed(error.localizedDescription)
            errorMessage = error.localizedDescription
            return
        }
        guard let broadcastController else {
            // 用户取消选择：回到空闲。
            server.stop()
            Task { await self.pip.stop() }
            status = .idle
            return
        }
        broadcastController.start { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error {
                    self.server.stop()
                    self.status = .failed(error.localizedDescription)
                    self.errorMessage = error.localizedDescription
                } else {
                    self.status = .running
                }
            }
        }
    }
}
