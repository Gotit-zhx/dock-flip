import AppKit
import CoreGraphics
import DockFlipCore
import Foundation
import ServiceManagement

/// Injectable login-item service boundary (`SMAppService.mainApp` in production).
@MainActor
package protocol LoginServiceProviding: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openLoginItems()
}

@MainActor
package final class SystemLoginServiceProvider: LoginServiceProviding {
    package init() {}

    package var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    package func register() throws {
        try SMAppService.mainApp.register()
    }

    package func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    package func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Injectable global shortcut registration boundary (Carbon `RegisterEventHotKey` in production).
@MainActor
package protocol HotKeyRegistering: AnyObject {
    @discardableResult
    func start(hotKey: KeyCombo) -> Bool
    func stop()
}

/// Injectable event-tap lifecycle boundary (`DockEventTapService` in production).
package protocol EventTapControlling: AnyObject, Sendable {
    var onAccessibilityRevoked: (@Sendable () -> Void)? { get set }
    var onHealthChanged: (@Sendable (Bool) -> Void)? { get set }

    @discardableResult
    func start() -> Bool
    func stop()
    func setPaused(_ paused: Bool)
    func ensureHealthy(forceReinstall: Bool)
    func updateDockZones(_ zones: [ScreenDockZone])
    func recordApplicationActivated(pid: pid_t)
    func recordActiveSpaceChanged()
    func shouldSuppressSelfReopen() -> Bool
}

package extension EventTapControlling {
    func ensureHealthy() {
        ensureHealthy(forceReinstall: false)
    }
}

extension DockEventTapService: EventTapControlling {}

/// Injectable OS application/workspace/session boundary so lifecycle & first-launch tests inject mocks directly.
@MainActor
package protocol AppLifecyclePort: AnyObject {
    var bundleIdentifier: String { get }
    var currentPID: pid_t { get }
    var commandLineArguments: [String] { get }
    var isApplicationActive: Bool { get }
    var currentEvent: NSEvent? { get }
    var reduceMotionEnabled: Bool { get }
    var workspaceNotificationCenter: NotificationCenter { get }
    var distributedNotificationCenter: NotificationCenter { get }
    var applicationNotificationCenter: NotificationCenter { get }

    func isAccessibilityTrusted() -> Bool
    func hasOtherRunningInstance(bundleIdentifier: String, currentPID: pid_t) -> Bool
    func runningApplications() -> [RunningAppDescriptor]
    func frontmostApplication() -> (bundleIdentifier: String?, pid: pid_t)?
    func sessionDictionary() -> [String: Any]?
    func activationPolicy() -> NSApplication.ActivationPolicy
    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy)
    func activateIgnoringOtherApps()
    func terminate()
    func postReopenNotification(_ name: Notification.Name)
    func postAccessibilityAnnouncement(_ text: String)
    func copyToPasteboard(_ text: String)
    @discardableResult
    func openURL(_ url: URL) -> Bool
    func makeStatusItem() -> NSStatusItem
    func removeStatusItem(_ item: NSStatusItem)
    func setMainMenu(_ menu: NSMenu, windowsMenu: NSMenu?, servicesMenu: NSMenu?)
    func currentDockZones() -> [ScreenDockZone]
    func screenCount() -> Int
    func screenVisibleFrames() -> [CGRect]
    func primaryScreenHeight() -> CGFloat?
    func settingsWindowInfo(pid: pid_t, id: CGWindowID?) async -> (id: CGWindowID, rect: CGRect)?
}

@MainActor
package final class SystemAppLifecyclePort: AppLifecyclePort {
    package static let shared = SystemAppLifecyclePort()

    package init() {}

    package var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? DockFlipConstants.bundleIdentifier
    }

    package var currentPID: pid_t {
        ProcessInfo.processInfo.processIdentifier
    }

    package var commandLineArguments: [String] {
        CommandLine.arguments
    }

    package var isApplicationActive: Bool {
        NSApp?.isActive ?? false
    }

    package var currentEvent: NSEvent? {
        NSApp?.currentEvent
    }

    package var reduceMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    package var workspaceNotificationCenter: NotificationCenter {
        NSWorkspace.shared.notificationCenter
    }

    package var distributedNotificationCenter: NotificationCenter {
        DistributedNotificationCenter.default()
    }

    package var applicationNotificationCenter: NotificationCenter {
        NotificationCenter.default
    }

    package func isAccessibilityTrusted() -> Bool {
        DockEventTapService.isAccessibilityTrusted()
    }

    package func hasOtherRunningInstance(bundleIdentifier: String, currentPID: pid_t) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .contains { $0.processIdentifier != currentPID && !$0.isTerminated }
    }

    package func runningApplications() -> [RunningAppDescriptor] {
        NSWorkspace.shared.runningApplications.map(RunningAppDescriptor.init)
    }

    package func frontmostApplication() -> (bundleIdentifier: String?, pid: pid_t)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return (app.bundleIdentifier, app.processIdentifier)
    }

    package func sessionDictionary() -> [String: Any]? {
        CGSessionCopyCurrentDictionary() as? [String: Any]
    }

    package func activationPolicy() -> NSApplication.ActivationPolicy {
        NSApp.activationPolicy()
    }

    package func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        NSApp.setActivationPolicy(policy)
    }

    package func activateIgnoringOtherApps() {
        NSApp.activate(ignoringOtherApps: true)
    }

    package func terminate() {
        NSApp.terminate(nil)
    }

    package func postReopenNotification(_ name: Notification.Name) {
        DistributedNotificationCenter.default().postNotificationName(
            name,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    package func postAccessibilityAnnouncement(_ text: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }

    package func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @discardableResult
    package func openURL(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    package func makeStatusItem() -> NSStatusItem {
        NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    }

    package func removeStatusItem(_ item: NSStatusItem) {
        NSStatusBar.system.removeStatusItem(item)
    }

    package func setMainMenu(_ menu: NSMenu, windowsMenu: NSMenu?, servicesMenu: NSMenu?) {
        NSApp.windowsMenu = windowsMenu
        NSApp.servicesMenu = servicesMenu
        NSApp.mainMenu = menu
    }

    package func currentDockZones() -> [ScreenDockZone] {
        DockHitZoneTester.currentDockZones()
    }

    package func screenCount() -> Int {
        NSScreen.screens.count
    }

    package func screenVisibleFrames() -> [CGRect] {
        NSScreen.screens.map(\.visibleFrame)
    }

    package func primaryScreenHeight() -> CGFloat? {
        NSScreen.screens.first?.frame.height
    }

    /// Queries WindowServer off the main actor via explicit `Task.detached(priority: .utility)`.
    package func settingsWindowInfo(pid: pid_t, id: CGWindowID?) async -> (id: CGWindowID, rect: CGRect)? {
        await Task.detached(priority: .utility) {
            let options: CGWindowListOption =
                id == nil
                ? [.optionOnScreenOnly, .excludeDesktopElements]
                : [.optionIncludingWindow]
            guard let list = CGWindowListCopyWindowInfo(options, id ?? kCGNullWindowID) as? [[String: Any]] else {
                return nil
            }
            for item in list {
                guard item[kCGWindowOwnerPID as String] as? pid_t == pid,
                    item[kCGWindowLayer as String] as? Int == 0,
                    item[kCGWindowIsOnscreen as String] as? Bool != false,
                    let number = item[kCGWindowNumber as String] as? CGWindowID,
                    let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                    let rect = CGRect(dictionaryRepresentation: bounds),
                    rect.width >= 480, rect.height >= 320
                else { continue }
                return (number, rect)
            }
            return nil
        }.value
    }
}
