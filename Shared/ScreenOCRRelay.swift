import Foundation

/// 主 App 与「屏幕内容翻译」广播扩展之间的本机回环桥接常量。
///
/// 背景：广播扩展（Broadcast Upload Extension）是独立进程，免费证书重签时 App Group 不可用，
/// 所以沿用桌面小组件已验证的方案——扩展通过 127.0.0.1 回环地址与主 App 通信：
/// - 扩展启动时 GET /config 读取源语言；
/// - 扩展每次 OCR 出屏幕文字后 POST /ocr 把文本推给主 App；
/// - 主 App 翻译后刷新画中画浮窗。
enum ScreenOCRRelay {
    /// 广播上传扩展的 Bundle ID，用于广播选择器优先选中。
    static let extensionBundleID = "com.example.liveinterpreter.screenocr"

    /// 只绑定本机回环地址，不对外网或局域网暴露。与小组件桥（53147）错开端口。
    static let host = "127.0.0.1"
    static let port: UInt16 = 53148

    static let configPath = "/config"
    static let ocrPath = "/ocr"

    static var baseURL: URL {
        URL(string: "http://\(host):\(port)")!
    }

    static var configURL: URL {
        URL(string: "http://\(host):\(port)\(configPath)")!
    }

    static var ocrURL: URL {
        URL(string: "http://\(host):\(port)\(ocrPath)")!
    }

    /// GET /config 的响应：主 App 告诉扩展当前源语言。
    struct ConfigResponse: Codable, Sendable {
        let sourceLanguage: String
    }

    /// POST /ocr 的请求体：扩展把一屏识别出的文字推给主 App。
    struct OCRPayload: Codable, Sendable {
        let text: String
    }
}
