import os

/// Structured `os.Logger` categories for off-hot-path diagnostics.
package enum Log {
    private static let subsystem = DockFlipConstants.bundleIdentifier

    package static let tap = Logger(subsystem: subsystem, category: "tap")
    package static let ax = Logger(subsystem: subsystem, category: "ax")
    package static let skylight = Logger(subsystem: subsystem, category: "skylight")
    package static let lifecycle = Logger(subsystem: subsystem, category: "lifecycle")
    package static let settings = Logger(subsystem: subsystem, category: "settings")
    package static let l10n = Logger(subsystem: subsystem, category: "l10n")
    package static let ui = Logger(subsystem: subsystem, category: "ui")
}
