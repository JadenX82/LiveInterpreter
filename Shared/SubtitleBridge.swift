import Foundation

/// 主 App 与桌面小组件之间的本机回环桥接常量。
///
/// 背景：Widget 扩展里访问不到 `Activity<...>.activities`（ActivityKit 不向小组件扩展开放），
/// 免费证书重签时 App Group 又不可用，所以桌面小组件改从本机回环地址读取主 App 提供的最新快照。
enum SubtitleBridge {
    /// 只绑定 / 访问本机回环地址，不对外网或局域网暴露。
    static let host = "127.0.0.1"
    static let port: UInt16 = 53147
    static let path = "/snapshot"

    static var url: URL {
        URL(string: "http://\(host):\(port)\(path)")!
    }
}
