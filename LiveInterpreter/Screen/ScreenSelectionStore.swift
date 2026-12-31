import CoreGraphics
import Foundation

/// 屏幕内容翻译的选区参考方向：竖屏 / 横屏。
enum ScreenOrientation: String, CaseIterable, Identifiable {
    case portrait
    case landscape

    var id: String { rawValue }

    var title: String { self == .portrait ? "竖屏" : "横屏" }

    var symbolName: String { self == .portrait ? "rectangle.portrait" : "rectangle.landscape" }
}

/// 屏幕内容翻译的选区（归一化坐标 0...1，相对共享画面），按横屏 / 竖屏分别持久化到本机。
enum ScreenSelectionStore {
    private static let orientationKey = "screen.selection.orientation"
    private static let portraitKey = "screen.selection.rect"
    private static let landscapeKey = "screen.selection.rect.landscape"

    /// 竖屏默认选区：画面中部偏上的横向矩形（对应「选区」页示意框）。
    static let defaultRect = CGRect(x: 0.14, y: 0.28, width: 0.72, height: 0.28)
    /// 横屏默认选区：画面中部横向矩形。
    static let defaultLandscapeRect = CGRect(x: 0.12, y: 0.32, width: 0.76, height: 0.36)

    /// 选区最小边长（归一化）。
    static let minimumSide: CGFloat = 0.12

    static func loadOrientation() -> ScreenOrientation {
        guard let raw = UserDefaults.standard.string(forKey: orientationKey),
              let value = ScreenOrientation(rawValue: raw)
        else { return .portrait }
        return value
    }

    static func saveOrientation(_ orientation: ScreenOrientation) {
        UserDefaults.standard.set(orientation.rawValue, forKey: orientationKey)
    }

    private static func storageKey(for orientation: ScreenOrientation) -> String {
        orientation == .portrait ? portraitKey : landscapeKey
    }

    private static func defaultSelection(for orientation: ScreenOrientation) -> CGRect {
        orientation == .portrait ? defaultRect : defaultLandscapeRect
    }

    static func load(_ orientation: ScreenOrientation = .portrait) -> CGRect {
        guard let raw = UserDefaults.standard.string(forKey: storageKey(for: orientation)) else {
            return clamped(defaultSelection(for: orientation))
        }
        let values = raw.split(separator: ",").compactMap { Double($0) }
        guard values.count == 4 else { return clamped(defaultSelection(for: orientation)) }
        return clamped(CGRect(x: values[0], y: values[1], width: values[2], height: values[3]))
    }

    static func save(_ rect: CGRect, for orientation: ScreenOrientation = .portrait) {
        let normalized = clamped(rect)
        let raw = "\(normalized.minX),\(normalized.minY),\(normalized.width),\(normalized.height)"
        UserDefaults.standard.set(raw, forKey: storageKey(for: orientation))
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
