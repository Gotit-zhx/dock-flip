import Combine
import Foundation

/// Permanent `@MainActor` Single Source of Truth for runtime monitoring status.
/// Eliminates shadow copies between `AppDelegate` and transiently created `AppState`.
@MainActor
final class RuntimeStatusStore: ObservableObject {
    @Published var isAccessibilityTrusted: Bool
    @Published var isEventTapRunning: Bool
    @Published var hotKeyRegistrationError: String?

    init(
        isAccessibilityTrusted: Bool = false,
        isEventTapRunning: Bool = false,
        hotKeyRegistrationError: String? = nil
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isEventTapRunning = isEventTapRunning
        self.hotKeyRegistrationError = hotKeyRegistrationError
    }

    func monitoringStatus(isEnabled: Bool) -> MonitoringStatus {
        MonitoringStatus(isEnabled: isEnabled, isRunning: isEventTapRunning)
    }
}
