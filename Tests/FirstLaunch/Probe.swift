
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
    static var acceptsLink = false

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
        return acceptsLink || url.isFileURL // exercise the fallback when macOS declines the deep link
    }

    static func wait(_ condition: () -> Bool, timeout: TimeInterval = 1.8) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return condition()
    }
}

private extension PermissionOnboardingController {
    var trialWindow: NSWindow? { permissionWindow }
    func verifyCard() {
        Trial.acceptsLink = true
        let original = permissionWindow
        viewModel.onOpenSystemSettings?()
        viewModel.onOpenSystemSettings?()
        guard let card = panel, let content = card.contentView else {
            compare(false, "Opening panel missing")
            return
        }
        compare(Trial.opened.count == 1 && viewModel.guide == .opening && card.styleMask.contains(.nonactivatingPanel)
                && permissionWindow === original, "One nonactivating panel, original window preserved")
        // Use known offscreen geometry, without inspecting any real desktop windows.
        tracking?.cancel()
        for size in [NSSize(width: 400, height: 138), NSSize(width: 252, height: 182)] {
            let frame = NSRect(origin: .init(x: 80, y: 80), size: size)
            place(card, at: .init(frame: frame, side: size.width == 400 ? .below : .right))
            RunLoop.main.run(until: Date().addingTimeInterval(0.32))
            content.layoutSubtreeIfNeeded()
            let hits = [CGFloat(34), size.width * 0.37, size.width * 0.61, size.width - 29].map {
                content.hitTest(NSPoint(x: $0, y: size.height / 2)) is NSDraggingSource
            }
            compare(content.bounds.size == size && hits.allSatisfy { $0 }, "Whole row is draggable at \(size)",
                    "bounds \(content.bounds.size) hits \(hits)")
        }
        frontmostChanged("com.apple.finder")
        compare(viewModel.settingsBehind && tracking == nil, "Background settings pauses window tracking")
        viewModel.dropped = true
        compare(!viewModel.isAuthorized, "Dropping a file does not imply permission")
        viewModel.onCloseGuide?()
        compare(panel == nil && tracking == nil && viewModel.guide == nil && permissionWindow === original,
                "Closing the card restores the welcome action and releases tracking")
    }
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
        let menu = NSMenu()
        populateStatusMenu(menu, mode: .standard)
        let keys = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).map(\.keyEquivalent)
        compare(!Trial.statusVisible && Trial.policy == .accessory && StubHotKeys.active.isEmpty
                && keys == ["w", "q"] && menu.items.isEmpty,
                "Before authorization only Close and Quit are available")
        switch scenario {
        case "first":
            verifyPositioning()
            compare(L10n.string("onboarding.open_settings") == "Allow in System Settings"
                    && !Trial.statusVisible && Trial.policy == .accessory, "Clean English defaults")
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
            compare(guide.trialModel.result?.action == .finish && recoveryTimer == nil
                    && settingsWindow == nil && isEventTapRunning && Trial.announcements.count == 1,
                    "Timer recovers missed notification without forcing settings")
            RunLoop.main.run(until: Date().addingTimeInterval(1.15))
            compare(permissionOnboarding === guide && guide.trialModel.isAuthorized, "Success waits for confirmation")
            guide.trialModel.onConfirm?()
            compare(permissionOnboarding == nil && settingsWindow == nil, "Get Started closes only the welcome window")
        case "grant":
            compare(L10n.string("onboarding.open_settings") == "前往系统设置授权" && pendingOpenSettingsAfterAuth,
                    "Chinese --open-settings waits for consent")
            permission(true)
            compare(Trial.statusVisible && StubHotKeys.active.count == 1, "Grant restores the menu and hotkey")
            compare(guide.trialModel.isAuthorized && Trial.announcements.count == 1 && Trial.announcements.first?.hasPrefix("权限已开启") == true,
                    "Successful grant announces once")
            permission(false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.95))
            compare(permissionOnboarding === guide && !guide.trialModel.isAuthorized
                    && settingsWindow == nil && MockTap.activeCount == 0,
                    "Revoking during success cancels confirmation")
            permission(true)
            guide.trialModel.onConfirm?()
            compare(Trial.wait { self.settingsWindow != nil } && settingsWindow?.title == "点击行为"
                    && permissionOnboarding == nil && !pendingOpenSettingsAfterAuth,
                    "Regrant opens the requested settings exactly once")
            permission(false)
            compare(Trial.wait { MockTap.activeCount == 0 } && settingsWindow == nil && appState == nil
                    && !isEventTapRunning && !Trial.statusVisible && StubHotKeys.active.isEmpty
                    && permissionOnboarding?.trialWindow != nil && retryReason == .guide,
                    "Revocation closes settings, stops taps, withdraws shortcuts and returns to the welcome window")
            let restored = permissionOnboarding
            showSettingsWindow(selecting: .general)
            compare(settingsWindow == nil && restored === permissionOnboarding, "A revoked session cannot reopen settings")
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
            guide.trialModel.onConfirm?()
            compare(Trial.wait { self.settingsWindow != nil } && permissionOnboarding == nil
                    && !pendingOpenSettingsAfterAuth && Trial.windows == 2,
                    "Retry after silent revocation opens the requested settings once")
        case "card":
            guide.verifyCard()
        case "paused":
            settings.isEnabled = false
            permission(true)
            compare(guide.trialModel.result?.action == .resume && !isEventTapRunning,
                    "Access granted while paused does not report running")
            guide.trialModel.onConfirm?()
            compare(Trial.wait { guide.trialModel.result?.action == .finish } && isEventTapRunning,
                    "Explicit resume refreshes the result")
        case "reopen":
            _ = applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
            showSettingsWindow(selecting: .behavior)
            menuOpenRules()
            menuOpenSettingsWindow()
            compare(settingsWindow == nil && appState == nil && permissionOnboarding === guide
                    && guide.trialWindow === window && pendingOpenSettingsAfterAuth && Trial.opened.isEmpty,
                    "Reopen, shortcut, rules and settings commands cannot bypass the guide")
        case "dismiss", "close":
            let oldTimer = recoveryTimer
            if scenario == "close" { window.performClose(nil) }
            else if let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                compare(window.performKeyEquivalent(with: escape), "Welcome window consumes Escape")
            }
            compare(Trial.terminated && oldTimer?.isValid == false && recoveryTimer == nil,
                    "Closing the only window while denied quits and stops polling")
            compare(permissionOnboarding == nil && !pendingOpenSettingsAfterAuth && Trial.opened.isEmpty
                    && settingsWindow == nil && !Trial.statusVisible, "No pending navigation after quitting")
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
        case "about":
            menuOpenAbout()
            compare(settingsWindow == nil && appState == nil && permissionOnboarding === guide && Trial.opened.isEmpty,
                    "About is locked until permission is granted")
            permission(true)
            guide.trialModel.onConfirm?()
            let existingWindow = settingsWindow
            let about = NSApp.mainMenu?.items.first?.submenu?.items.first
            compare(about?.action == #selector(menuOpenAbout) && about?.target === self
                    && NSApp.sendAction(#selector(menuOpenAbout), to: self, from: about)
                    && Trial.wait { self.settingsWindow?.toolbar?.selectedItemIdentifier == SettingsTab.about.identifier }
                    && existingWindow === settingsWindow && settingsWindow?.title == "关于",
                    "After granting access About reuses the settings window")
            MockTap.trusted = false
            menuOpenSettingsWindow()
            compare(!isAccessibilityTrusted && settingsWindow == nil && permissionOnboarding != nil,
                    "A new settings request detects silent revocation before opening")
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

@MainActor private func verifyPositioning() {
    func checkLayout(_ title: String, _ passed: Bool) { compare(passed, title) }
    let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let second = CGRect(x: -1280, y: 100, width: 1280, height: 800)
    for (r, expected): (CGRect, GuidePlacement.Side) in [
        (CGRect(x: 200, y: 160, width: 800, height: 660), .below),
        (CGRect(x: 200, y: 30, width: 780, height: 820), .right),
        (CGRect(x: 450, y: 30, width: 780, height: 820), .left),
        (CGRect(x: 100, y: 30, width: 1200, height: 680), .above),
        (CGRect(x: -1020, y: 120, width: 740, height: 730), .right)
    ] {
        let result = GuidePlacement.beside(r, screens: [primary, second])
        let valid = result.map { $0.side == expected && !$0.frame.intersects(r)
            && (r.minX < 0 ? second : primary).contains($0.frame) } ?? false
        checkLayout("Non-overlapping guide \(expected) for \(r)", valid)
    }
    let noRoom = GuidePlacement.beside(primary, screens: [primary, second]) == nil
    checkLayout("No room leaves the manual path", noRoom)
}
