import Combine
import DockFlipCore
import Foundation
import ServiceManagement

/// macOS 13+ 开机自启管理器（基于 SMAppService.mainApp）
@MainActor
final class LaunchAtLoginManager: ObservableObject {
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published var lastErrorMessage: String?
    var needsApproval: Bool { status == .requiresApproval }
    var isRequested: Bool { status == .enabled || needsApproval }

    init() {
        refreshStatus()
    }

    func refreshStatus() {
        let current = SMAppService.mainApp.status
        if status != current {
            status = current
            lastErrorMessage = nil
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func setEnabled(_ enable: Bool) {
        lastErrorMessage = nil
        refreshStatus()
        guard enable != isRequested else { return }
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshStatus()
        } catch {
            refreshStatus()
            lastErrorMessage = L10n.format("general.launch_at_login.error", error.localizedDescription)
        }
    }
}
