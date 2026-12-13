import AppKit
import CoreGraphics
import Foundation

/// macOS Dock 停靠方向
public enum DockOrientation: String, Equatable, Sendable {
    case bottom
    case left
    case right

    public static func current() -> DockOrientation {
        if let raw = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String,
           let parsed = DockOrientation(rawValue: raw.lowercased()) {
            return parsed
        }
        return .bottom
    }
}

/// 单个显示器上的 Dock 边缘命中预过滤区域（Quartz 坐标系：主屏左上角为原点，Y 向下递增）
public struct ScreenDockZone: Equatable, Sendable {
    public let screenRect: CGRect
    public let edgeBandRect: CGRect

    public init(screenRect: CGRect, edgeBandRect: CGRect) {
        self.screenRect = screenRect
        self.edgeBandRect = edgeBandRect
    }

    public func contains(_ point: CGPoint) -> Bool {
        edgeBandRect.contains(point)
    }
}

/// 高速纯内存 Dock 边缘预过滤判定器（99%+ 非 Dock 点击在纳秒级直接放行，零 AX/WindowServer IPC）
public enum DockHitZoneTester {
    /// 默认边缘预过滤厚度（覆盖常规、自动隐藏及最大放大 128pt + 边距/阴影）
    public static let minimumBandThickness: CGFloat = 200.0

    /// 纯坐标计算：给定屏幕列表（Quartz 坐标）与 Dock 停靠方向、边缘厚度，生成各屏预过滤区域
    public static func computeDockZones(
        screenQuartzRects: [CGRect],
        orientation: DockOrientation,
        bandThickness: CGFloat = minimumBandThickness
    ) -> [ScreenDockZone] {
        guard !screenQuartzRects.isEmpty else { return [] }
        let clampedThickness = max(80.0, bandThickness)

        return screenQuartzRects.map { rect in
            let band: CGRect
            switch orientation {
            case .bottom:
                let h = min(clampedThickness, rect.height)
                band = CGRect(x: rect.minX, y: rect.maxY - h, width: rect.width, height: h + 2.0)
            case .left:
                let w = min(clampedThickness, rect.width)
                band = CGRect(x: rect.minX - 2.0, y: rect.minY, width: w + 2.0, height: rect.height)
            case .right:
                let w = min(clampedThickness, rect.width)
                band = CGRect(x: rect.maxX - w, y: rect.minY, width: w + 2.0, height: rect.height)
            }
            return ScreenDockZone(screenRect: rect, edgeBandRect: band)
        }
    }

    /// 检测给定 Quartz 点位是否落入任一屏幕的 Dock 边缘预过滤带（纯索引循环，零堆分配）
    @inline(__always)
    public static func contains(point: CGPoint, in zones: [ScreenDockZone]) -> Bool {
        var index = 0
        let count = zones.count
        while index < count {
            if zones[index].contains(point) {
                return true
            }
            index &+= 1
        }
        return false
    }

    /// 读取当前系统多屏布局与 Dock 偏好设置并计算预过滤区域（需在主线程调用）
    public static func currentDockZones() -> [ScreenDockZone] {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else {
            return []
        }

        let orientation = DockOrientation.current()
        let bandThickness = currentEstimatedBandThickness()

        let quartzRects: [CGRect] = screens.map { screen in
            let f = screen.frame
            let quartzY = primaryHeight - (f.origin.y + f.size.height)
            return CGRect(x: f.origin.x, y: quartzY, width: f.size.width, height: f.size.height)
        }

        return computeDockZones(
            screenQuartzRects: quartzRects,
            orientation: orientation,
            bandThickness: bandThickness
        )
    }

    private static func currentEstimatedBandThickness() -> CGFloat {
        let tileSize = (CFPreferencesCopyAppValue("tilesize" as CFString, "com.apple.dock" as CFString) as? NSNumber)?.doubleValue ?? 64.0
        let magnification = (CFPreferencesCopyAppValue("magnification" as CFString, "com.apple.dock" as CFString) as? NSNumber)?.boolValue ?? false
        let largeSize = (CFPreferencesCopyAppValue("largesize" as CFString, "com.apple.dock" as CFString) as? NSNumber)?.doubleValue ?? 128.0

        let maxIconExtent = magnification ? max(tileSize, largeSize) : tileSize
        return max(minimumBandThickness, CGFloat(maxIconExtent) + 84.0)
    }
}
