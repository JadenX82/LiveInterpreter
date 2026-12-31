import Foundation
import UIKit

/// App 元信息：版本来自工程配置写入的 `CFBundleShortVersionString` / `CFBundleVersion`。
enum AppInfo {
    static let repoURL = URL(string: "https://github.com/JadenX82/LiveInterpreter")!
    static let releasesURL = URL(string: "https://github.com/JadenX82/LiveInterpreter/releases")!
    static let issuesURL = URL(string: "https://github.com/JadenX82/LiveInterpreter/issues")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/JadenX82/LiveInterpreter/releases/latest")!

    /// 发布版本号（如 0.3.2），由工程 MARKETING_VERSION 写入 Info.plist。
    static var releaseVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// 构建号（CFBundleVersion）。
    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    /// 对外展示的版本，例如 `V0.3.2 (Build 37)`。
    static var versionDisplay: String {
        "V\(releaseVersion) (Build \(buildNumber))"
    }

    /// 当前设备与系统，例如 `iPhone · iOS 27.0`。
    static var currentDeviceDescription: String {
        let device = UIDevice.current
        return "\(device.model) · \(device.systemName) \(device.systemVersion)"
    }

    static let supportedDevicesShort = "iPhone（灵动岛需 14 Pro 及以上）"
    static let minimumSystem = "iOS 27.0"

    static let tagline = "把正在播放的声音，实时译成中文送进耳朵里。"
}
