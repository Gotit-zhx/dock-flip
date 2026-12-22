import DockFlipCore

/// Domain monitoring status derived from enabled setting and live event-tap health.
enum MonitoringStatus: String, Equatable, Sendable {
    case paused = "status.paused"
    case running = "status.active"
    case stopped = "status.stopped"

    init(isEnabled: Bool, isRunning: Bool) {
        if !isEnabled {
            self = .paused
        } else {
            self = isRunning ? .running : .stopped
        }
    }

    var title: String { L10n.string(rawValue) }
}
