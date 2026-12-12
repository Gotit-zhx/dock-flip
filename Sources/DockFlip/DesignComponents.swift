import AppKit
import DockFlipCore
import SwiftUI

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
        let name: String
        switch status {
        case .running: name = "dock.arrow.down.rectangle"
        case .paused: name = "pause.rectangle"
        case .permissionNeeded: name = "lock.rectangle"
        case .stopped: name = "exclamationmark.triangle"
        }
        let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "arrow.down.square", accessibilityDescription: nil)
        let image = icon?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        image?.isTemplate = true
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
