import AppKit
import CoreGraphics
import Foundation
import ServiceManagement
import Testing
import os

@testable import DockFlipApp
@testable import DockFlipCore

// MARK: - Injectable Lifecycle & First-Launch Doubles (Zero Source Patching)

@MainActor
private final class MockLifecyclePort: AppLifecyclePort {
    var bundleIdentifier: String = "com.dockflip.tests"
    var currentPID: pid_t = 12345
    var commandLineArguments: [String] = ["DockFlip"]
    var isApplicationActive: Bool = true
    var currentEvent: NSEvent?
    var reduceMotionEnabled: Bool = true
    let workspaceNotificationCenter = NotificationCenter()
    let distributedNotificationCenter = NotificationCenter()
    let applicationNotificationCenter = NotificationCenter()

    var trusted = false
    var duplicateInstance = false
    var sessionLocked = false
    var sessionOnConsole = true
    var policy: NSApplication.ActivationPolicy = .prohibited
    var activatedCount = 0
    var terminatedCount = 0
    var reopenedNotifications: [Notification.Name] = []
    var announcements: [String] = []
    var copiedText: String?
    var openedURLs: [URL] = []
    var acceptsDeepLink = false
    var statusItemVisible = false
    var lastMainMenu: NSMenu?
    var lastWindowsMenu: NSMenu?
    var lastServicesMenu: NSMenu?
    var runningApps: [RunningAppDescriptor] = []
    var frontmost: (bundleIdentifier: String?, pid: pid_t)?

    func isAccessibilityTrusted() -> Bool { trusted }
    func hasOtherRunningInstance(bundleIdentifier: String, currentPID: pid_t) -> Bool { duplicateInstance }
    func runningApplications() -> [RunningAppDescriptor] { runningApps }
    func frontmostApplication() -> (bundleIdentifier: String?, pid: pid_t)? { frontmost }
    func sessionDictionary() -> [String: Any]? {
        ["CGSSessionScreenIsLocked": sessionLocked, kCGSessionOnConsoleKey as String: sessionOnConsole]
    }
    func activationPolicy() -> NSApplication.ActivationPolicy { policy }
    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) { self.policy = policy }
    func activateIgnoringOtherApps() { activatedCount += 1 }
    func terminate() { terminatedCount += 1 }
    func postReopenNotification(_ name: Notification.Name) {
        reopenedNotifications.append(name)
        distributedNotificationCenter.post(name: name, object: nil)
    }
    func postAccessibilityAnnouncement(_ text: String) { announcements.append(text) }
    func copyToPasteboard(_ text: String) { copiedText = text }
    func openURL(_ url: URL) -> Bool {
        openedURLs.append(url)
        return acceptsDeepLink || url.isFileURL
    }
    func makeStatusItem() -> NSStatusItem {
        statusItemVisible = true
        return NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    }
    func removeStatusItem(_ item: NSStatusItem) {
        statusItemVisible = false
        NSStatusBar.system.removeStatusItem(item)
    }
    func setMainMenu(_ menu: NSMenu, windowsMenu: NSMenu?, servicesMenu: NSMenu?) {
        lastMainMenu = menu
        lastWindowsMenu = windowsMenu
        lastServicesMenu = servicesMenu
    }
    func currentDockZones() -> [ScreenDockZone] { [] }
    func screenCount() -> Int { 1 }
    func screenVisibleFrames() -> [CGRect] { [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
    func primaryScreenHeight() -> CGFloat? { 900 }
    func settingsWindowInfo(pid: pid_t, id: CGWindowID?) async -> (id: CGWindowID, rect: CGRect)? { nil }
}

private final class MockEventTapController: EventTapControlling, @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var onAccessibilityRevoked: (@Sendable () -> Void)?
        var onHealthChanged: (@Sendable (Bool) -> Void)?
        var running = false
        var acceptsStart = true
        var startCount = 0
        var stopCount = 0
        var pausedCount = 0
        var ensureHealthyCount = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var onAccessibilityRevoked: (@Sendable () -> Void)? {
        get { lock.withLock(\.onAccessibilityRevoked) }
        set { lock.withLock { $0.onAccessibilityRevoked = newValue } }
    }
    var onHealthChanged: (@Sendable (Bool) -> Void)? {
        get { lock.withLock(\.onHealthChanged) }
        set { lock.withLock { $0.onHealthChanged = newValue } }
    }

    var isRunning: Bool { lock.withLock(\.running) }
    var acceptsStart: Bool {
        get { lock.withLock(\.acceptsStart) }
        set { lock.withLock { $0.acceptsStart = newValue } }
    }
    var startCount: Int { lock.withLock(\.startCount) }
    var ensureHealthyCount: Int { lock.withLock(\.ensureHealthyCount) }

    func start() -> Bool {
        lock.withLock { state in
            state.startCount += 1
            guard state.acceptsStart else {
                state.running = false
                return false
            }
            state.running = true
            return true
        }
    }

    func stop() {
        lock.withLock { state in
            state.stopCount += 1
            state.running = false
        }
    }

    func setPaused(_ paused: Bool) {
        lock.withLock { state in
            state.pausedCount += 1
            if paused { state.running = false }
        }
    }

    func ensureHealthy(forceReinstall: Bool) {
        let callback = lock.withLock { state -> (@Sendable (Bool) -> Void)? in
            state.ensureHealthyCount += 1
            if !state.acceptsStart {
                state.running = false
                return state.onHealthChanged
            }
            return nil
        }
        callback?(false)
    }

    func updateDockZones(_ zones: [ScreenDockZone]) {}
    func recordApplicationActivated(pid: pid_t) {}
    func recordActiveSpaceChanged() {}
    func shouldSuppressSelfReopen() -> Bool { false }
}

@MainActor
private final class FakeHotKey: HotKeyRegistering {
    var active: KeyCombo?
    var rejectedCode: UInt32?
    func start(hotKey: KeyCombo) -> Bool {
        if rejectedCode == hotKey.keyCode { return false }
        active = hotKey
        return true
    }
    func stop() { active = nil }
}

@MainActor
private final class FakeLoginService: LoginServiceProviding {
    var status: SMAppService.Status = .notRegistered
    func register() throws { status = .enabled }
    func unregister() throws { status = .notRegistered }
    func openLoginItems() {}
}

extension DockFlipAppSuite {
    @Suite("AppDelegate Menus, Lifecycle, Recovery & First-Launch (DI)", .serialized)
    @MainActor
    struct AppLifecycleAndFirstLaunchTests {
        private func makeDelegate(
            trusted: Bool = false,
            args: [String] = ["DockFlip"],
            locked: Bool = false,
            registry: MinimizedWindowSpaceRegistry = MinimizedWindowSpaceRegistry(),
            defaults: UserDefaults
        ) -> (AppDelegate, DockFlipSettings, MockLifecyclePort, MockEventTapController, FakeHotKey) {
            DockFlipAppTestHarness.ensureApplication()
            let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
            let ports = MockLifecyclePort()
            ports.trusted = trusted
            ports.commandLineArguments = args
            ports.sessionLocked = locked
            let tap = MockEventTapController()
            let hotKey = FakeHotKey()
            let delegate = AppDelegate(
                settings: settings,
                eventTapService: tap,
                ports: ports,
                minimizedRegistry: registry,
                loginServiceFactory: { FakeLoginService() },
                hotKeyMonitorFactory: { _ in hotKey },
                navigationDefaults: defaults
            )
            return (delegate, settings, ports, tap, hotKey)
        }

        @Test("Main menu and dynamic status bar context/diagnostics menus (M01–M14)")
        func menusAndStatusMenuModes() throws {
            let suite = "com.dockflip.menus.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let (delegate, settings, ports, _, _) = makeDelegate(trusted: false, defaults: defaults)
            defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }

            // Untrusted: only Close and Quit in main menu, empty status menu
            delegate.setupMainMenuForTesting()
            let untrustedKeys = ports.lastMainMenu?.items.compactMap(\.submenu).flatMap(\.items).map(\.keyEquivalent)
            #expect(untrustedKeys == ["w", "q"])
            #expect(delegate.populateStatusMenuForTesting(mode: .standard).items.isEmpty)

            // Trusted: full native File/Edit/Window/Services/About menus
            delegate.runtimeStatus.isAccessibilityTrusted = true
            delegate.setupMainMenuForTesting()
            let items = ports.lastMainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
            func has(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> Bool {
                items.contains { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers }
            }
            #expect(
                has(",") && has("q") && has("w") && has("m") && has("a") && has("c") && has("x") && has("v") && has("z")
            )
            #expect(has("z", [.command, .shift]) && has("h") && has("h", [.command, .option]))
            #expect(ports.lastServicesMenu != nil && ports.lastWindowsMenu != nil)

            // Status menu stopped -> retry first; running -> 3 standard items + separator
            delegate.runtimeStatus.isEventTapRunning = false
            let retryMenu = delegate.populateStatusMenuForTesting(mode: .standard)
            #expect(retryMenu.items.count == 5 && retryMenu.items.first?.title == L10n.string("menu.retry"))

            delegate.runtimeStatus.isEventTapRunning = true
            let standard = delegate.populateStatusMenuForTesting(mode: .standard)
            #expect(standard.items.count == 4 && standard.items[0].title == L10n.string("menu.pause"))

            // Context menu shares the default behaviors with Settings.
            let context = delegate.populateStatusMenuForTesting(mode: .context)
            #expect(
                context.items.compactMap { $0.representedObject as? ApplicationBehavior }
                    == ApplicationBehavior.defaultChoices)
            let cycle = try #require(
                context.items.firstIndex { $0.representedObject as? ApplicationBehavior == .cycle })
            context.performActionForItem(at: cycle)
            #expect(settings.defaultBehavior == .cycle)
            #expect(delegate.populateStatusMenuForTesting(mode: .context).items[cycle].state == .on)
            if let exposeIndex = context.items.firstIndex(where: {
                $0.title == L10n.string("menu.expose_right_click_close")
            }) {
                #expect(context.items[exposeIndex].state == .on)
                context.performActionForItem(at: exposeIndex)
                #expect(!settings.rightClickCloseInExpose)
                #expect(delegate.populateStatusMenuForTesting(mode: .context).items[exposeIndex].state == .off)
            } else {
                Issue.record("Missing Exposé right-click close context menu item")
            }
            if let spaceIndex = context.items.firstIndex(where: {
                $0.title == L10n.string("menu.expose_right_click_close_space")
            }) {
                #expect(context.items[spaceIndex].state == .on)
                context.performActionForItem(at: spaceIndex)
                #expect(!settings.rightClickCloseSpaceInExpose)
                #expect(delegate.populateStatusMenuForTesting(mode: .context).items[spaceIndex].state == .off)
            } else {
                Issue.record("Missing Exposé right-click space close context menu item")
            }

            // Diagnostics mode has Copy Diagnostics and copies snapshot to pasteboard
            let diag = delegate.populateStatusMenuForTesting(mode: .diagnostics)
            #expect(diag.items.contains { $0.title == L10n.string("menu.copy_diagnostics") })
            if let copyIdx = diag.items.firstIndex(where: { $0.title == L10n.string("menu.copy_diagnostics") }) {
                diag.performActionForItem(at: copyIdx)
                #expect(ports.copiedText?.contains("DockFlip") == true)
                #expect(ports.copiedText?.contains("ExposeRightClickCloseSpace: false") == true)
            }

            // Mode routing from NSEvent
            func modeFor(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> StatusMenuController.Mode {
                let ev = NSEvent.mouseEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )
                return StatusMenuController.Mode(event: ev)
            }
            #expect(modeFor(.leftMouseDown) == .standard)
            #expect(modeFor(.rightMouseDown) == .context)
            #expect(modeFor(.leftMouseDown, .control) == .context)
            #expect(modeFor(.leftMouseDown, .option) == .diagnostics)
            #expect(StatusMenuController.Mode(event: nil) == .standard)
        }

        @Test("Changing the effective cycle behavior releases only the affected window records")
        func cycleWindowOwnership() throws {
            let suite = "com.dockflip.cycle.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let registry = MinimizedWindowSpaceRegistry()
            let (delegate, settings, ports, _, _) = makeDelegate(trusted: true, registry: registry, defaults: defaults)
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }

            let editor = URL(fileURLWithPath: "/Applications/Editor.app")
            ports.runningApps = [
                RunningAppDescriptor(processIdentifier: 101, bundleURL: editor),
                RunningAppDescriptor(
                    processIdentifier: 102, bundleURL: URL(fileURLWithPath: "/Applications/Browser.app"))
            ]
            settings.defaultBehavior = .cycle
            settings.setApplicationRule(for: editor, behavior: .managed)
            let group = registry.beginManagedBatch(pid: 101)
            let single = registry.beginManagedBatch(pid: 102)
            defer {
                registry.endManagedBatch(pid: 101, batch: group)
                registry.endManagedBatch(pid: 102, batch: single)
            }
            settings.removeApplicationRule(for: editor)
            #expect(!registry.hasManagedActivity(pid: 101) && registry.hasManagedActivity(pid: 102))
            settings.defaultBehavior = .hide
            #expect(!registry.hasManagedActivity(pid: 102))
        }

        @Test("Lifecycle pause/resume, backoff recovery, overlapping suspensions, and clean shutdown (L01–L26)")
        func lifecycleRecoveryAndSuspensions() throws {
            let suite = "com.dockflip.lifecycle.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let (delegate, settings, ports, tap, _) = makeDelegate(trusted: true, defaults: defaults)
            settings.isEnabled = false
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }

            #expect(!delegate.runtimeStatus.isEventTapRunning && tap.startCount == 0)

            // Resume enables tap; pause disables tap
            settings.isEnabled = true
            #expect(delegate.runtimeStatus.isEventTapRunning && tap.isRunning)
            settings.isEnabled = false
            #expect(!delegate.runtimeStatus.isEventTapRunning && !tap.isRunning)

            // Rejected start schedules listener recovery backoff; manual retry recovers immediately
            tap.acceptsStart = false
            settings.isEnabled = true
            #expect(!delegate.runtimeStatus.isEventTapRunning && delegate.recoveryReasonForTesting == .listener)
            for _ in 0..<7 { delegate.fireRecoveryTimerForTesting() }
            #expect((delegate.recoveryTimerForTesting?.fireDate.timeIntervalSinceNow ?? 0) > 299)
            tap.acceptsStart = true
            delegate.retryMonitoringForTesting()
            #expect(delegate.runtimeStatus.isEventTapRunning && delegate.recoveryTimerForTesting == nil)

            // Permission revocation stops tap & enters permission/guide backoff; locking cancels timer
            ports.trusted = false
            _ = delegate.pollAccessibilityStatusForTesting()
            #expect(!delegate.runtimeStatus.isAccessibilityTrusted && !delegate.runtimeStatus.isEventTapRunning)
            delegate.handleSuspensionForTesting(.locked, entering: true)
            #expect(delegate.isSystemSuspendedForTesting && delegate.recoveryTimerForTesting == nil)
            delegate.handleSuspensionForTesting(.locked, entering: false)

            // Regrant respects pause
            settings.isEnabled = false
            ports.trusted = true
            _ = delegate.pollAccessibilityStatusForTesting()
            #expect(
                delegate.runtimeStatus.isAccessibilityTrusted && !delegate.runtimeStatus.isEventTapRunning
                    && !tap.isRunning
            )

            // Overlapping suspensions stay paused through partial wake, resume on final wake
            settings.isEnabled = true
            #expect(delegate.runtimeStatus.isEventTapRunning)
            delegate.handleSuspensionForTesting(.locked, entering: true)
            delegate.handleSuspensionForTesting(.sleep, entering: true)
            delegate.handleSuspensionForTesting(.locked, entering: false)
            _ = delegate.pollAccessibilityStatusForTesting()
            #expect(delegate.isSystemSuspendedForTesting && !delegate.runtimeStatus.isEventTapRunning)
            delegate.handleSuspensionForTesting(.sleep, entering: false)
            #expect(!delegate.isSystemSuspendedForTesting && delegate.runtimeStatus.isEventTapRunning)
        }

        @Test("First-launch onboarding, grant/revoke, locked launch, duplicate instance, conflict & GuidePlacement")
        func firstLaunchAndGuidePlacement() throws {
            // 1. GuidePlacement.beside geometry across displays
            let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let second = CGRect(x: -1280, y: 100, width: 1280, height: 800)
            for (rect, expected): (CGRect, GuidePlacement.Side) in [
                (CGRect(x: 200, y: 160, width: 800, height: 660), .below),
                (CGRect(x: 200, y: 30, width: 780, height: 820), .right),
                (CGRect(x: 450, y: 30, width: 780, height: 820), .left),
                (CGRect(x: 100, y: 30, width: 1200, height: 680), .above),
                (CGRect(x: -1020, y: 120, width: 740, height: 730), .right)
            ] {
                let result = GuidePlacement.beside(rect, screens: [primary, second])
                #expect(result?.side == expected)
                if let result {
                    #expect(!result.frame.intersects(rect))
                    #expect((rect.minX < 0 ? second : primary).contains(result.frame))
                }
            }
            #expect(GuidePlacement.beside(primary, screens: [primary, second]) == nil)

            // 2. Denied launch with --open-settings waits for consent, handles revoke & confirm
            let suite = "com.dockflip.firstlaunch.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let (delegate, settings, ports, _, hotKey) = makeDelegate(
                trusted: false,
                args: ["DockFlip", "--open-settings"],
                defaults: defaults
            )
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            #expect(!delegate.runtimeStatus.isAccessibilityTrusted && delegate.permissionOnboarding != nil)
            #expect(delegate.settingsWindowController == nil && delegate.pendingOpenSettingsForTesting)
            #expect(!ports.statusItemVisible && ports.policy == .accessory && hotKey.active == nil)
            #expect(delegate.recoveryReasonForTesting == .guide)

            // Deep-link fallback when System Settings declines scheme
            delegate.permissionOnboarding?.openSystemSettingsForTesting()
            #expect(ports.openedURLs.first?.absoluteString.hasSuffix("Privacy_Accessibility") == true)
            #expect(ports.openedURLs.last?.lastPathComponent == "System Settings.app")

            // Grant permission via notification -> announces once, waits for user confirm
            ports.trusted = true
            ports.distributedNotificationCenter.post(name: AppDelegate.accessibilityChangedNotification, object: nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            #expect(delegate.runtimeStatus.isAccessibilityTrusted && ports.statusItemVisible && hotKey.active != nil)
            #expect(delegate.permissionOnboarding?.viewModel.isAuthorized == true && ports.announcements.count == 1)

            // Confirming authorization opens the requested settings window and closes onboarding
            delegate.permissionOnboarding?.confirmForTesting()
            #expect(
                delegate.settingsWindowController != nil && delegate.permissionOnboarding == nil
                    && !delegate.pendingOpenSettingsForTesting)

            // Revocation closes settings, withdraws hotkey & status item, returns to onboarding
            ports.trusted = false
            ports.distributedNotificationCenter.post(name: AppDelegate.accessibilityChangedNotification, object: nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            #expect(delegate.settingsWindowController == nil && !delegate.hasTransientUIContextForTesting)
            #expect(!ports.statusItemVisible && hotKey.active == nil && delegate.permissionOnboarding != nil)

            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            #expect(
                !delegate.hasObserversForTesting && delegate.recoveryTimerForTesting == nil
                    && delegate.permissionOnboarding == nil)

            // 3. Locked launch defers presentation until active session reconciles
            let lockedSuite = "com.dockflip.locked.\(UUID().uuidString)"
            let lockedDefaults = try #require(UserDefaults(suiteName: lockedSuite))
            defer { lockedDefaults.removePersistentDomain(forName: lockedSuite) }
            let (lockedDelegate, _, lockedPorts, _, _) = makeDelegate(
                trusted: false, locked: true, defaults: lockedDefaults)
            lockedDelegate.applicationDidFinishLaunching(
                Notification(name: NSApplication.didFinishLaunchingNotification))
            #expect(
                lockedDelegate.deferredLaunchForTesting && lockedDelegate.isSystemSuspendedForTesting
                    && lockedDelegate.permissionOnboarding == nil)
            lockedPorts.sessionLocked = false
            lockedDelegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
            #expect(
                !lockedDelegate.isSystemSuspendedForTesting && !lockedDelegate.deferredLaunchForTesting
                    && lockedDelegate.permissionOnboarding != nil)
            lockedDelegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

            // 4. Duplicate instance terminates immediately and posts reopen notification
            let dupSuite = "com.dockflip.dup.\(UUID().uuidString)"
            let dupDefaults = try #require(UserDefaults(suiteName: dupSuite))
            defer { dupDefaults.removePersistentDomain(forName: dupSuite) }
            let (dupDelegate, _, dupPorts, dupTap, _) = makeDelegate(trusted: true, defaults: dupDefaults)
            dupPorts.duplicateInstance = true
            dupDelegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            #expect(
                dupDelegate.isDuplicateTerminatedForTesting && dupPorts.terminatedCount == 1 && dupTap.startCount == 0)
            #expect(dupPorts.reopenedNotifications == [AppDelegate.reopenExistingInstanceNotification])

            // 5. Occupied shortcut conflict surfaces error on RuntimeStatusStore & recovers on re-enable
            let conflictSuite = "com.dockflip.conflict.\(UUID().uuidString)"
            let conflictDefaults = try #require(UserDefaults(suiteName: conflictSuite))
            defer { conflictDefaults.removePersistentDomain(forName: conflictSuite) }
            let (cDelegate, cSettings, _, _, cHotKey) = makeDelegate(trusted: true, defaults: conflictDefaults)
            cHotKey.rejectedCode = KeyCombo.defaultSettingsHotKey.keyCode
            cDelegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            #expect(cDelegate.runtimeStatus.hotKeyRegistrationError != nil && cHotKey.active == nil)
            cHotKey.rejectedCode = nil
            cSettings.enableSettingsHotKey = false
            cSettings.enableSettingsHotKey = true
            #expect(cDelegate.runtimeStatus.hotKeyRegistrationError == nil && cHotKey.active == .defaultSettingsHotKey)
            cDelegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

            // 6. Floating guide card placement, background pause & paused-grant resume flow
            let cardSuite = "com.dockflip.card.\(UUID().uuidString)"
            let cardDefaults = try #require(UserDefaults(suiteName: cardSuite))
            defer { cardDefaults.removePersistentDomain(forName: cardSuite) }
            let (cardDelegate, cardSettings, cardPorts, _, _) = makeDelegate(trusted: false, defaults: cardDefaults)
            cardPorts.acceptsDeepLink = true
            cardSettings.isEnabled = false
            cardDelegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            defer { cardDelegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }

            if let onboarding = cardDelegate.permissionOnboarding {
                onboarding.openSystemSettingsForTesting()
                #expect(onboarding.guidePanelForTesting != nil && onboarding.viewModel.guide == .opening)
                onboarding.cancelTrackingForTesting()
                onboarding.placeGuideForTesting(
                    at: GuidePlacement(frame: CGRect(x: 80, y: 80, width: 400, height: 138), side: .below))
                #expect(onboarding.viewModel.guide == .positioned(.below))
                onboarding.frontmostChanged("com.apple.finder")
                #expect(onboarding.viewModel.settingsBehind && !onboarding.hasTrackingTaskForTesting)
                onboarding.viewModel.onCloseGuide?()
                #expect(onboarding.guidePanelForTesting == nil && onboarding.viewModel.guide == nil)

                // Grant while paused offers `.resume`, confirming resumes monitoring and switches to `.finish`
                cardPorts.trusted = true
                cardPorts.distributedNotificationCenter.post(
                    name: AppDelegate.accessibilityChangedNotification, object: nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                #expect(onboarding.viewModel.result?.action == .resume && !cardDelegate.runtimeStatus.isEventTapRunning)
                onboarding.confirmForTesting()
                #expect(cardSettings.isEnabled && cardDelegate.runtimeStatus.isEventTapRunning)
                #expect(onboarding.viewModel.result?.action == .finish)
            } else {
                Issue.record("Expected permission onboarding controller")
            }
            _ = settings
        }
    }
}
