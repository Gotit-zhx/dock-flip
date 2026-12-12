import AppKit
import DockFlipCore
import SwiftUI

/// Resolve system preferences at render time, including when a visible window changes appearance.
/// A preview can supply the same values locally without writing the user's accessibility settings.
struct InterfaceDisplay: Equatable {
    let highContrast: Bool
    let reduceTransparency: Bool
    let reduceMotion: Bool
}

private enum DisplayOverride: EnvironmentKey {
    static let defaultValue: InterfaceDisplay? = nil
}

extension EnvironmentValues {
    var interfaceDisplay: InterfaceDisplay {
        get {
            self[DisplayOverride.self] ?? InterfaceDisplay(highContrast: colorSchemeContrast == .increased,
                                                           reduceTransparency: accessibilityReduceTransparency,
                                                           reduceMotion: accessibilityReduceMotion)
        }
        set { self[DisplayOverride.self] = newValue }
    }
}

/// Form rows use the same weight and alignment as system labels.
struct SettingsRowIcon: View {
    let symbol: String
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// 交给 AppKit 选择合适的图标表示，保留不同屏幕缩放比例所需的图像。
enum AppIconLoader {
    static func loadSmallIcon(pointSize: CGFloat) -> NSImage? {
        let appIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") != nil
            ? NSImage(named: NSImage.applicationIconName) : nil
        guard let image = appIcon?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: pointSize, height: pointSize)
        return image
    }

    static func menuBarIcon(for status: MonitoringStatus = .running) -> NSImage? {
        switch status {
        case .running: return runningIcon
        case .paused: return pausedIcon
        case .permissionNeeded: return permissionIcon
        case .stopped: return stoppedIcon
        }
    }

    private static let runningIcon = makeMenuBarIcon(.running)
    private static let pausedIcon = makeMenuBarIcon(.paused)
    private static let permissionIcon = makeMenuBarIcon(.permissionNeeded)
    private static let stoppedIcon = makeMenuBarIcon(.stopped)

    /// 各状态保留窗口和程序坞轮廓。只绘制模板蒙版，由 AppKit 处理菜单栏底色和按下状态。
    private static func makeMenuBarIcon(_ status: MonitoringStatus) -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(1.5)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.move(to: CGPoint(x: 3.5, y: 4.5))
            context.addArc(tangent1End: CGPoint(x: 2, y: 4.5), tangent2End: CGPoint(x: 2, y: 6), radius: 1.5)
            context.addArc(tangent1End: CGPoint(x: 2, y: 16), tangent2End: CGPoint(x: 5, y: 16), radius: 2.6)
            context.addArc(tangent1End: CGPoint(x: 20, y: 16), tangent2End: CGPoint(x: 20, y: 13), radius: 2.6)
            context.addArc(tangent1End: CGPoint(x: 20, y: 4.5), tangent2End: CGPoint(x: 18.5, y: 4.5), radius: 1.5)
            context.strokePath()

            func capsule(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
                let radius = min(width, height) / 2
                context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                                       cornerWidth: radius, cornerHeight: radius, transform: nil))
            }
            capsule(5.5, 1.5, 11, 2.25)
            context.fillPath()
            switch status {
            case .running:
                context.setLineWidth(2)
                context.move(to: CGPoint(x: 11, y: 13))
                context.addLine(to: CGPoint(x: 11, y: 7))
                context.move(to: CGPoint(x: 7.75, y: 10.25))
                context.addLine(to: CGPoint(x: 11, y: 7))
                context.addLine(to: CGPoint(x: 14.25, y: 10.25))
                context.strokePath()
            case .paused:
                capsule(8, 5.5, 2, 8.5)
                capsule(12, 5.5, 2, 8.5)
            case .permissionNeeded:
                capsule(9, 8, 4, 5.5)
                context.strokePath()
                context.addPath(CGPath(roundedRect: CGRect(x: 7.5, y: 5.5, width: 7, height: 4.75),
                                       cornerWidth: 1, cornerHeight: 1, transform: nil))
            case .stopped:
                capsule(9.9, 9, 2.2, 5.25)
                capsule(9.9, 5.5, 2.2, 2.2)
            }
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct AppBrandIconView: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = AppIconLoader.loadSmallIcon(pointSize: size) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "dock.rectangle").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum MonitoringStatus: String {
    case permissionNeeded = "status.permission_needed"
    case paused = "status.paused"
    case running = "status.active"
    case stopped = "status.stopped"

    init(isTrusted: Bool, isEnabled: Bool, isRunning: Bool) {
        if !isTrusted { self = .permissionNeeded }
        else if !isEnabled { self = .paused }
        else { self = isRunning ? .running : .stopped }
    }

    var title: String { L10n.string(rawValue) }

    var symbol: String {
        switch self {
        case .running: return "checkmark.circle.fill"
        case .paused: return "pause.circle.fill"
        case .permissionNeeded: return "lock.fill"
        case .stopped: return "exclamationmark.triangle.fill"
        }
    }

    var color: NSColor {
        switch self {
        case .running: return .systemGreen
        case .paused: return .secondaryLabelColor
        case .permissionNeeded, .stopped: return .systemOrange
        }
    }
}

struct KeycapComboBadge: View {
    let keys: [String]

    var body: some View {
        Text(verbatim: keys.joined())
            .font(.body.monospacedDigit())
            .lineLimit(1)
            .fixedSize()
    }
}
