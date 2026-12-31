import CoreGraphics
import Foundation

/// 屏幕内容翻译的选区（归一化坐标 0...1，相对共享画面），持久化到本机。
enum ScreenSelectionStore {
    private static let storageKey = "screen.selection.rect"

    /// 默认选区：画面中部偏上的横向矩形（对应「选区」页示意框）。
    static let defaultRect = CGRect(x: 0.14, y: 0.28, width: 0.72, height: 0.28)

    /// 选区最小边长（归一化）。
    static let minimumSide: CGFloat = 0.12

    static func load() -> CGRect {
        guard let raw = UserDefaults.standard.string(forKey: storageKey) else { return defaultRect }
        let values = raw.split(separator: ",").compactMap { Double($0) }
        guard values.count == 4 else { return defaultRect }
        return clamped(CGRect(x: values[0], y: values[1], width: values[2], height: values[3]))
    }

    static func save(_ rect: CGRect) {
        let normalized = clamped(rect)
        let raw = "\(normalized.minX),\(normalized.minY),\(normalized.width),\(normalized.height)"
        UserDefaults.standard.set(raw, forKey: storageKey)
    }

    /// 把矩形限制在 0...1 内，并保证宽高不小于最小边长。
    static func clamped(_ rect: CGRect) -> CGRect {
        let width = min(max(minimumSide, rect.width), 1)
        let height = min(max(minimumSide, rect.height), 1)
        let x = min(max(0, rect.minX), 1 - width)
        let y = min(max(0, rect.minY), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
