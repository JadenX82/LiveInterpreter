import Foundation
import Network

/// 主 App 侧的屏幕 OCR 桥：在本机回环地址 127.0.0.1 提供一个极简 HTTP 接口，供广播扩展使用。
/// - GET  /config：返回当前源语言，扩展据此设置 Vision 识别语言；
/// - POST /ocr   ：接收扩展识别出的一屏文字，转发给宿主（翻译 + 浮窗）。
/// 复用桌面小组件已验证的回环通信方案，不依赖 App Group。
final class ScreenOCRServer {
    private let queue = DispatchQueue(label: "com.example.liveinterpreter.screen-ocr", qos: .userInitiated)
    private var listener: NWListener?
    private var isStopped = true
    private var retryWorkItem: DispatchWorkItem?

    /// 供 GET /config 返回的源语言（扩展识别语言据此决定）。
    var sourceLanguageProvider: () -> String = { "en" }
    /// 收到扩展 POST 的一屏文字时回调（在主线程）。
    var onText: ((String) -> Void)?

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isStopped = false
            self.startLocked()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isStopped = true
            self.retryWorkItem?.cancel()
            self.retryWorkItem = nil
            self.cancelListenerLocked()
        }
    }

    // MARK: - 以下均在 queue 上执行

    private func startLocked() {
        guard !isStopped, listener == nil else { return }
        guard let port = NWEndpoint.Port(rawValue: ScreenOCRRelay.port) else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: parameters, on: port)
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .failed(let error):
                    print("[ScreenOCR] listener failed: \(error)")
                    self.cancelListenerLocked()
                    self.scheduleRetryLocked()
                case .cancelled:
                    if self.listener === newListener {
                        self.listener = nil
                    }
                default:
                    break
                }
            }
            self.listener = newListener
            newListener.start(queue: queue)
        } catch {
            print("[ScreenOCR] start failed: \(error)")
            scheduleRetryLocked()
        }
    }

    private func cancelListenerLocked() {
        listener?.cancel()
        listener = nil
    }

    private func scheduleRetryLocked() {
        guard !isStopped, retryWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retryWorkItem = nil
            self.startLocked()
        }
        retryWorkItem = item
        queue.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            guard let data, !data.isEmpty else {
                connection.cancel()
                return
            }
            self.processRequest(data, connection: connection)
        }
    }

    private func processRequest(_ data: Data, connection: NWConnection) {
        guard let raw = String(data: data, encoding: .utf8) else {
            respond(connection, body: Data("{}".utf8))
            return
        }
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            respond(connection, body: Data("{}".utf8))
            return
        }
        let parts = requestLine.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : ""
        let path = parts.count > 1 ? String(parts[1]) : ""

        if method == "GET", path == ScreenOCRRelay.configPath {
            let config = ScreenOCRRelay.ConfigResponse(sourceLanguage: sourceLanguageProvider())
            let body = (try? JSONEncoder().encode(config)) ?? Data("{}".utf8)
            respond(connection, body: body)
        } else if method == "POST", path == ScreenOCRRelay.ocrPath {
            let bodyString = raw.components(separatedBy: "\r\n\r\n").dropFirst().first ?? ""
            if let bodyData = bodyString.data(using: .utf8),
               let payload = try? JSONDecoder().decode(ScreenOCRRelay.OCRLPayload.self, from: bodyData) {
                let text = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    DispatchQueue.main.async { [weak self] in
                        self?.onText?(text)
                    }
                }
            }
            respond(connection, body: Data("{}".utf8))
        } else {
            respond(connection, body: Data("{}".utf8))
        }
    }

    private func respond(_ connection: NWConnection, body: Data) {
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
