import AppKit
import Testing

@Suite("DockFlipApp", .serialized)
enum DockFlipAppSuite {}

@MainActor
enum DockFlipAppTestHarness {
    private static var initialized = false

    static func ensureApplication() {
        guard !initialized else { return }
        initialized = true
        NSApplication.shared.setActivationPolicy(.prohibited)
    }
}
