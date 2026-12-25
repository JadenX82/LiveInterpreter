import Foundation

/// GitHub Release 的简化模型，只保留检测更新需要的字段。
struct ReleaseInfo: Decodable, Identifiable, Sendable {
    let tagName: String
    let name: String?
    let htmlURL: String
    let body: String?
    let publishedAt: String?
    let prerelease: Bool

    var id: String { tagName }

    /// 去掉前缀 v / V 的版本号，例如 `V0.0.3` → `0.0.3`。
    var displayVersion: String { UpdateChecker.normalized(tagName) }

    var pageURL: URL? { URL(string: htmlURL) }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlURL = "html_url"
        case body
        case publishedAt = "published_at"
        case prerelease
    }
}

enum UpdateCheckerError: LocalizedError {
    case networkUnavailable
    case badResponse(Int)
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .networkUnavailable:
            return "无法连接网络，请检查网络后重试。"
        case .badResponse(let code):
            return "版本服务返回异常（\(code)），请稍后再试。"
        case .invalidPayload:
            return "无法读取版本信息，请稍后再试。"
        }
    }
}

/// 检测更新：读取 GitHub 最新 Release，与当前发布版本比较。
enum UpdateChecker {
    static func latestRelease() async throws -> ReleaseInfo {
        var request = URLRequest(url: AppInfo.latestReleaseAPI)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LiveInterpreter/\(AppInfo.releaseVersion)", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw UpdateCheckerError.networkUnavailable
        }

        guard let http = response as? HTTPURLResponse else {
            throw UpdateCheckerError.invalidPayload
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateCheckerError.badResponse(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(ReleaseInfo.self, from: data)
        } catch {
            throw UpdateCheckerError.invalidPayload
        }
    }

    /// `V0.0.3` → `0.0.3`
    static func normalized(_ tag: String) -> String {
        var value = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") {
            value.removeFirst()
        }
        return value
    }

    /// 按数字段比较版本号（忽略后缀，如 `0.0.3-beta` 视为 `0.0.3`）。
    static func isVersion(_ latest: String, newerThan current: String) -> Bool {
        compare(normalized(latest), normalized(current)) == .orderedDescending
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.split(separator: ".").map { component -> Int in
            Int(component.prefix { $0.isNumber }) ?? 0
        }
        let right = rhs.split(separator: ".").map { component -> Int in
            Int(component.prefix { $0.isNumber }) ?? 0
        }
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r {
                return l < r ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}
