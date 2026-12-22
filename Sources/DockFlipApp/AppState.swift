import Combine
import DockFlipCore
import Foundation

/// Transient UI context created on demand when the Settings window is open.
/// Shares the permanent `RuntimeStatusStore` SSOT with `AppDelegate` (zero duplicated flags).
@MainActor
final class AppState: ObservableObject {
    let settings: DockFlipSettings
    let runtimeStatus: RuntimeStatusStore
    let launchAtLogin: LaunchAtLoginManager
    let navigation: SettingsNavigationState
    let shortcutRecorder = ShortcutRecorderController()

    var onSuspendGlobalHotKey: ((Bool) -> Void)?
    var onQuit: (() -> Void)?
    var onRetry: (() -> Void)?

    init(
        settings: DockFlipSettings,
        runtimeStatus: RuntimeStatusStore = RuntimeStatusStore(),
        launchAtLogin: LaunchAtLoginManager,
        navigationDefaults: UserDefaults? = nil
    ) {
        self.settings = settings
        self.runtimeStatus = runtimeStatus
        self.launchAtLogin = launchAtLogin
        self.navigation = SettingsNavigationState(defaults: navigationDefaults)
    }

    func quitApp() {
        onQuit?()
    }
}
