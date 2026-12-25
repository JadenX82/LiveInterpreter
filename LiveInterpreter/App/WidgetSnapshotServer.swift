import Foundation
import Network

/// 主 App 的本机字幕桥：在本机回环地址 127.0.0.1 提供一个极简 HTTP 接口，供桌面小组件读取最新快照。
///
/// 为什么需要它：
/// - Widget 扩展里拿不到 `Activity<...>.activities`，实时活动状态无法直接给桌面小组件用；
/// - 免费 Apple ID 重签时 App Group 不可用，主 App 与扩展无法通过共享 UserDefaults 通信；
/// - 回环地址通信不需要 App Group、不触发本地网络权限；同传期间主 App 处于后台音频 + 屏幕采集活跃状态，
///   服务可持续响应，App 被系统挂起或杀掉后小组件按超时回退到本地缓存并显示「已结束」。
final class WidgetSnapshotServer {
    private let queue = DispatchQueue(label: "com.example.liveinterpreter.widget-bridge")
    private var listener: NWListener?
    private var latestData = Data()

    func start() {
        queue.async { [weak self] in
            guard let self, self.listener == nil else { return }
            guard let port = NWEndpoint.Port(rawValue: SubtitleBridge.port) else { return }
            do {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                let listener = try NWListener(using: parameters, on: port)
                listener.newConnectionHandler = { [weak self] connection in
                    self?.handle(connection)
                }
                listener.stateUpdateHandler = { state in
                    if case .failed(let error) = state {
                        print("[WidgetBridge] listener failed: \(error)")
                    }
                }
                listener.start(queue: self.queue)
                self.listener = listener
            } catch {
                print("[WidgetBridge] start failed: \(error)")
            }
        }
    }

    func update(_ snapshot: SubtitleSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        queue.async { [weak self] in
            self?.latestData = data
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        // 小组件只发一个很短的 HTTP GET；读到请求头后直接回最新快照即可。
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            let body = self.latestData.isEmpty ? Data("{}".utf8) : self.latestData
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
}
