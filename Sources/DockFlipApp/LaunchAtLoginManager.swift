import Combine
import DockFlipCore
import Foundation
import ServiceManagement

/// macOS 13+ 开机自启管理器（基于 SMAppService.mainApp，支持测试注入）
@MainActor
final class LaunchAtLoginManager: ObservableObject {
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var lastFailureDescription: String?

    private let service: LoginServiceProviding

    var requiresApproval: Bool { status == .requiresApproval }
    var isRequested: Bool { status == .enabled || requiresApproval }
    var lastErrorMessage: String? {
        lastFailureDescription.map { L10n.format("general.launch_at_login.error", $0) }
    }

    convenience init() {
        self.init(service: SystemLoginServiceProvider())
    }

    package init(service: LoginServiceProviding) {
        self.service = service
        refreshStatus()
    }

    func refreshStatus() {
        let current = service.status
        if status != current {
            status = current
            lastFailureDescription = nil
        }
    }

    func openLoginItems() {
        service.openLoginItems()
    }

    func setEnabled(_ enable: Bool) {
        lastFailureDescription = nil
        refreshStatus()
        guard enable != isRequested else { return }
        do {
            if enable {
                try service.register()
            } else {
                try service.unregister()
            }
            refreshStatus()
        } catch {
            refreshStatus()
            lastFailureDescription = error.localizedDescription
            Log.lifecycle.warning("Launch at login update failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
