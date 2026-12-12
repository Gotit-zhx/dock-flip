
// Compiled in the temporary source file with the actual delegate and permission controller.
private extension NotificationCenter {
    func postNotificationName(_ name: Notification.Name, object: Any?, userInfo: [AnyHashable: Any]?,
                              deliverImmediately: Bool) {
        post(name: name, object: object, userInfo: userInfo)
    }
}

@MainActor private enum Trial {
    static let workspace = NotificationCenter()
    static let notifications = NotificationCenter()
    static var policy = NSApplication.ActivationPolicy.prohibited
    static var statusVisible = false
    static var duplicate = false
    static var terminated = false
    static var hidden = false
    static var locked = false
    static func sessionInfo() -> [String: Any]? {
        ["CGSSessionScreenIsLocked": locked, kCGSessionOnConsoleKey as String: true]
    }
    static var windows = 0
    static var readyBeforePresentation = true
    static var announcements: [String] = []
    static var opened: [URL] = []

    struct Instance { let processIdentifier: pid_t = -1; let isTerminated = false }
    static func instances(_ id: String) -> [Instance] { duplicate ? [Instance()] : [] }

    static func present(_ window: NSWindow) {
        window.layoutIfNeeded()
        guard !window.isVisible, let view = window.contentView?.superview else {
            compare(false, "Expected an offscreen content view")
            return
        }
        window.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        if view.bounds.isEmpty { readyBeforePresentation = false }
        _ = wait({ view.bounds.width > 0 && view.bounds.height > 0 }, timeout: 0.3)
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            compare(false, "Cannot render window", "\(view.bounds)")
            return
        }
        view.cacheDisplay(in: view.bounds, to: image)
        windows += 1
    }

    static func announce(element: Any, notification: NSAccessibility.Notification,
                         userInfo: [NSAccessibility.NotificationUserInfoKey: Any]) {
        announcements.append(userInfo[.announcement] as? String ?? "")
    }

    @discardableResult static func open(_ url: URL) -> Bool {
        opened.append(url)
        return url.isFileURL // exercise the fallback when macOS declines the deep link
    }

    static func wait(_ condition: () -> Bool, timeout: TimeInterval = 1.8) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return condition()
    }
}

private extension PermissionOnboardingController {
    var trialWindow: NSWindow? { permissionWindow }
    var trialModel: PermissionOnboardingViewModel { viewModel }
}

private extension AppDelegate {
    func launch() {
        applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    }

    func permission(_ granted: Bool) {
        MockTap.trusted = granted
        Trial.notifications.post(name: Self.accessibilityChangedNotification, object: nil)
        compare(Trial.wait { self.isAccessibilityTrusted == granted }, "Permission notification \(granted)")
    }

    func verifyLockedLaunch() {
        compare(deferredLaunch && systemSuspended && recoveryTimer == nil && Trial.windows == 0
                && !isEventTapRunning && MockTap.activationCount == 0, "Locked launch does not poll or present")
        applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        compare(systemSuspended && Trial.windows == 0, "Still locked on activation")
        Trial.locked = false
        applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        compare(!systemSuspended && !deferredLaunch && Trial.windows == 1 && retryReason == .guide,
                "Real activation recovers a missed unlock and presents once")
    }

    func verifyDeniedLaunch(_ scenario: String) {
        guard let guide = permissionOnboarding, let window = guide.trialWindow else {
            compare(false, "Missing guidance on denied launch")
            return
        }
        compare(!isAccessibilityTrusted && !isEventTapRunning && MockTap.activationCount == 0
                && recoveryTimer != nil && settingsWindow == nil, "Untrusted launch does not listen")
        compare(Trial.windows == 1 && !window.isVisible && Trial.opened.isEmpty,
                "One offscreen guide, no automatic trip to System Settings")
        switch scenario {
        case "first":
            compare(L10n.string("onboarding.open_settings") == "Open System Settings"
                    && Trial.statusVisible && Trial.policy == .accessory, "Clean English defaults")
            showPermissionOnboarding()
            compare(permissionOnboarding?.trialWindow === window, "Repeated permission requests reuse the guide")
            compare(retryReason == .guide && (recoveryTimer?.fireDate.timeIntervalSinceNow ?? 1) <= 0.5,
                    "Guide responds within half a second")
            for _ in 0..<145 { recoveryTimer?.fire() }
            compare((recoveryTimer?.fireDate.timeIntervalSinceNow ?? 0) > 29,
                    "An unattended guide slows down without losing recovery")
            checkPermissionOnActivation()
            compare(retryAttempt == 0 && retryReason == .guide, "Opening System Settings restores the quick check")
            guide.trialModel.onOpenSystemSettings?()
            compare(Trial.opened.first?.absoluteString.hasSuffix("Privacy_Accessibility") == true
                    && Trial.opened.last?.lastPathComponent == "System Settings.app",
                    "Rejected deep link falls back to System Settings")
            MockTap.trusted = true
            recoveryTimer?.fire()
            compare(Trial.wait { self.permissionOnboarding == nil } && recoveryTimer == nil
                    && settingsWindow == nil && isEventTapRunning && Trial.announcements == ["Accessibility Enabled"],
                    "Timer recovers missed notification without forcing settings")
        case "grant":
            compare(L10n.string("onboarding.open_settings") == "打开系统设置" && pendingOpenSettingsAfterAuth,
                    "Chinese --open-settings waits for consent")
            permission(true)
            compare(guide.trialModel.isAuthorized && Trial.announcements == ["辅助功能已授权"],
                    "Successful grant announces once")
            permission(false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.95))
            compare(permissionOnboarding === guide && !guide.trialModel.isAuthorized
                    && settingsWindow == nil && MockTap.activeCount == 0,
                    "Revoking during success cancels delayed close")
            permission(true)
            compare(Trial.wait { self.settingsWindow != nil } && settingsWindow?.title == "点击行为"
                    && permissionOnboarding == nil && !pendingOpenSettingsAfterAuth,
                    "Regrant opens the requested settings exactly once")
            permission(false)
            compare(Trial.wait { MockTap.activeCount == 0 } && appState?.isAccessibilityTrusted == false
                    && !isEventTapRunning, "Revocation updates the open settings and disables taps")
        case "silent-revoke":
            permission(true)
            compare(guide.trialModel.isAuthorized && recoveryTimer == nil, "Success before silent revocation")
            MockTap.trusted = false // No system notification during the success delay.
            compare(Trial.wait { !self.isAccessibilityTrusted && MockTap.activeCount == 0 }
                    && recoveryTimer != nil && permissionOnboarding === guide && guide.trialWindow === window
                    && !guide.trialModel.isAuthorized && pendingOpenSettingsAfterAuth && settingsWindow == nil,
                    "Silent revocation keeps the guide open and restores polling")
            MockTap.trusted = true
            recoveryTimer?.fire()
            compare(Trial.wait { self.settingsWindow != nil } && permissionOnboarding == nil
                    && !pendingOpenSettingsAfterAuth && Trial.windows == 2,
                    "Retry after silent revocation opens the requested settings once")
        case "dismiss":
            let oldTimer = recoveryTimer
            guide.trialModel.onDismiss?()
            compare(oldTimer?.isValid == false && retryReason == .permission,
                    "Closing guide cancels fast checking")
            compare(permissionOnboarding == nil && !pendingOpenSettingsAfterAuth && Trial.opened.isEmpty,
                    "Dismissing the guide cancels deferred settings")
            _ = applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
            compare(settingsWindow != nil && permissionOnboarding == nil && !isEventTapRunning,
                    "Reopening after Not Now allows configuration before authorization")
            settingsWindow?.close()
            permission(true)
            compare(Trial.wait { self.permissionOnboarding == nil } && settingsWindow == nil,
                    "A later authorization does not resurrect a dismissed request")
        case "hidden":
            Trial.hidden = true
            permission(true)
            compare(Trial.wait { self.permissionOnboarding == nil } && guide.trialWindow == nil
                    && Trial.announcements.isEmpty && Trial.windows == 1 && isEventTapRunning,
                    "Grant while hidden releases obsolete guidance without activating UI")
        case "hide-success":
            permission(true)
            Trial.hidden = true
            compare(Trial.wait { self.permissionOnboarding == nil } && settingsWindow == nil
                    && !pendingOpenSettingsAfterAuth, "Hiding during success does not reactivate settings")
        case "configure":
            guide.trialModel.onOpenSettings?()
            compare(settingsWindow != nil && appState?.navigation.selectedTab == .behavior
                    && permissionOnboarding == nil && !pendingOpenSettingsAfterAuth && Trial.opened.isEmpty
                    && MockTap.activationCount == 0, "Open Behavior without prompting or listening")
            let existingWindow = settingsWindow
            let about = NSApp.mainMenu?.items.first?.submenu?.items.first
            compare(about?.action == #selector(menuOpenAbout) && about?.target === self
                    && NSApp.sendAction(#selector(menuOpenAbout), to: self, from: about)
                    && Trial.wait { self.settingsWindow?.toolbar?.selectedItemIdentifier == SettingsTab.about.identifier }
                    && existingWindow === settingsWindow && settingsWindow?.title == "关于"
                    && Trial.opened.isEmpty && MockTap.activationCount == 0,
                    "About reuses the settings window without requiring authorization")
        case "manual":
            showSettingsWindow()
            compare(permissionOnboarding == nil && !pendingOpenSettingsAfterAuth,
                    "Opening settings retires the guide")
            settingsWindow?.close()
            permission(true)
            compare(Trial.wait { self.permissionOnboarding == nil } && settingsWindow == nil,
                    "Opening settings manually satisfies a pending request")
        case "quit":
            permission(true)
            compare(guide.trialModel.isAuthorized && pendingOpenSettingsAfterAuth,
                    "Quit while the success message is pending")
        default: fatalError("Unknown launch trial")
        }
    }

    func verifyUpgrade(_ scenario: String) {
        compare(settings.appLanguage == "zh-Hans" && settings.flipAction == .minimize
                && settings.minimizeScope == .frontWindowOnly && !settings.isEnabled,
                "Paused preferences and language survive upgrade or restart")
        compare(Trial.policy == .regular && !Trial.statusVisible && StubHotKeys.active.isEmpty
                && MockTap.activationCount == 0, "Saved visibility and disabled shortcut respected")
        let app = URL(fileURLWithPath: "/System/Applications/Preview.app", isDirectory: true)
        if scenario == "upgrade" {
            compare(settingsWindow != nil && settings.applicationRules.isEmpty, "Pre-rules install opens settings")
            settings.setApplicationRule(for: app, behavior: .managed)
        } else {
            compare(settingsWindow == nil && settings.applicationRule(for: app)?.behavior == .managed,
                    "Cold restart preserves rules and does not force settings")
            _ = applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
            compare(settingsWindow != nil, "Reopening with hidden menu and no hotkey still works")
            settingsWindow?.close()
            compare(settingsWindow == nil && appState == nil, "Closing releases settings UI state")
            Trial.duplicate = true
            let duplicate = AppDelegate()
            duplicate.launch()
            compare(Trial.wait { self.settingsWindow != nil } && Trial.terminated && duplicate.terminatedAsDuplicate
                    && duplicate.settingsWindow == nil && MockTap.activationCount == 0,
                    "Duplicate requests settings from the original and starts no listeners")
        }
    }

    func verifyDamaged() {
        compare(settingsWindow != nil && isEventTapRunning && settings.flipAction == .hide
                && settings.appLanguage == L10n.systemLanguageOption, "Unknown stored language and action recover")
        compare(settings.settingsHotKey == .defaultSettingsHotKey && StubHotKeys.active.count == 1,
                "Out-of-range key code cannot crash startup")
        compare(settings.applicationRules.count == 1 && settings.applicationRules.first?.behavior == .managed,
                "Malformed and duplicate rules do not drop other valid entries")
    }

    func verifyConflict() {
        compare(settings.settingsHotKey == .defaultSettingsHotKey && appState?.hotKeyRegistrationError != nil
                && StubHotKeys.active.isEmpty, "Occupied shortcut is preserved with visible feedback")
        StubHotKeys.rejectedCode = nil
        settings.enableSettingsHotKey = false
        settings.enableSettingsHotKey = true
        compare(appState?.hotKeyRegistrationError == nil && StubHotKeys.active.count == 1,
                "Re-enabling the shortcut recovers after the conflict clears")
    }

    func shutdown(checkPending: Bool) {
        applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        if checkPending {
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            compare(Trial.windows == 1 && !eventTapService.isRunning, "No delayed action after termination")
        }
        compare(Trial.readyBeforePresentation && Trial.windows > 0, "Windows have frames before presentation")
        compare(Trial.wait { MockTap.activeCount == 0 } && StubHotKeys.active.isEmpty
                && recoveryTimer == nil && retryReason == nil && permissionOnboarding == nil
                && settingsWindow == nil && workspaceObservers.isEmpty && distributedObservers.isEmpty,
                "Termination releases windows, timers, listeners and observers")
    }
}

@main private struct FirstLaunchProbe {
    @MainActor static func main() {
        guard let name = Bundle.main.bundleIdentifier, name.hasPrefix("local.firstlaunch.") else {
            fatalError("Requires a disposable bundle")
        }
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let scenario = CommandLine.arguments[1]
        print("FirstLaunch \(scenario)")
        if scenario != "relaunch" { defaults.removePersistentDomain(forName: name) }
        MockTap.trusted = ["upgrade", "relaunch", "damaged", "conflict"].contains(scenario)
        switch scenario {
        case "first": L10n.overrideLanguageCodeForTesting = "en"
        case "conflict": StubHotKeys.rejectedCode = KeyCombo.defaultSettingsHotKey.keyCode
        case "upgrade":
            defaults.setPersistentDomain([
                "dockflip.isEnabled": false, "dockflip.appLanguage": "zh-Hans",
                "dockflip.flipAction": "minimize", "dockflip.minimizeScope": "frontWindowOnly",
                "dockflip.hideStatusBarIcon": true, "dockflip.showInDock": true,
                "dockflip.enableSettingsHotKey": false
            ], forName: name)
        case "damaged":
            let good = ["path": "/System/Applications/Preview.app", "behavior": "managed"]
            defaults.setPersistentDomain([
                "dockflip.appLanguage": "not-real", "dockflip.flipAction": "old-value",
                "dockflip.settingsHotKeyKeyCode": Int.max, "dockflip.settingsHotKeyModifiersRaw": 1,
                "dockflip.applicationRules": [good, good, ["path": "../App.app", "behavior": "hide"], ["bad": "data"]]
            ], forName: name)
        case "relaunch": break
        default: defaults.set("zh-Hans", forKey: "dockflip.appLanguage")
        }
        Trial.locked = scenario == "locked"
        let delegate = AppDelegate()
        delegate.launch()
        switch scenario {
        case "upgrade", "relaunch": delegate.verifyUpgrade(scenario)
        case "locked": delegate.verifyLockedLaunch()
        case "damaged": delegate.verifyDamaged()
        case "conflict": delegate.verifyConflict()
        default: delegate.verifyDeniedLaunch(scenario)
        }
        delegate.shutdown(checkPending: scenario == "quit")
        if scenario != "upgrade" { defaults.removePersistentDomain(forName: name) }
        defaults.synchronize()
        finish()
    }
}
