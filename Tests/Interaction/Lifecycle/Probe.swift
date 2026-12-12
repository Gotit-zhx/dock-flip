// Compiled in the same temporary source file as AppDelegate to exercise its private callbacks.
extension AppDelegate {
    func verifyMenus() {
        let application = NSApplication.shared
        setupMainMenu()
        let items = application.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        func has(_ key: String, _ action: Selector, _ modifiers: NSEvent.ModifierFlags = .command) -> Bool {
            items.contains { $0.keyEquivalent == key && $0.action == action && $0.keyEquivalentModifierMask == modifiers }
        }
        compare(has(",", #selector(menuOpenSettingsWindow)) && has("q", #selector(NSApplication.terminate(_:))),
                "M01 settings and quit")
        compare(has("w", #selector(NSWindow.performClose(_:))) && application.windowsMenu != nil, "M02 window menu")
        compare(has("a", #selector(NSText.selectAll(_:))) && has("c", #selector(NSText.copy(_:)))
                && has("x", #selector(NSText.cut(_:))) && has("v", #selector(NSText.paste(_:))), "M03 field editing")
        compare(has("z", Selector(("undo:"))) && has("z", Selector(("redo:")), [.command, .shift]), "M04 undo and redo")
        compare(has("h", #selector(NSApplication.hide(_:)))
                && has("h", #selector(NSApplication.hideOtherApplications(_:)), [.command, .option]), "M05 hide commands")
        let about = application.mainMenu?.items.first?.submenu?.items.first
        compare(application.servicesMenu != nil && about?.title == L10n.string("menu.about")
                && about?.target === self && about?.action == #selector(menuOpenAbout),
                "M06 services and application About command")
    }

    func verifyContextMenu() {
        func matches(_ item: NSMenuItem?, _ title: String, _ symbol: String, _ action: Selector, _ key: String = "") -> Bool {
            guard let item, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.tiffRepresentation
            else { return false }
            return item.target === self && item.action == action && item.title == title && item.image?.tiffRepresentation == image
                && item.keyEquivalent == key && (key.isEmpty || item.keyEquivalentModifierMask == .command)
        }
        let grant = makeContextMenu().items
        compare(matches(grant.first, L10n.string("menu.grant_accessibility"), "lock.open", #selector(menuOpenAccessibility))
                && !grant.contains { $0.action == #selector(menuRetry) }, "M07 missing permission takes priority over retry")
        isAccessibilityTrusted = true
        compare(matches(makeContextMenu().items.first, L10n.string("action.retry"), "arrow.clockwise", #selector(menuRetry)),
                "M08 retry is first when monitoring has stopped")
        isEventTapRunning = true
        let items = makeContextMenu().items
        compare(items.count == 9 && matches(items[0], L10n.string("menu.pause"), "pause.circle", #selector(menuToggleEnabled))
                && items[1].isSeparatorItem && matches(items[2], FlipAction.hide.title, "eye.slash", #selector(menuSelectHideMode))
                && matches(items[3], FlipAction.minimize.title, "macwindow", #selector(menuSelectMinimizeMode))
                && matches(items[4], L10n.string("rules.manage"), SettingsTab.rules.symbol, #selector(menuOpenRules))
                && items[5].isSeparatorItem
                && matches(items[6], L10n.string("menu.settings"), "gearshape", #selector(menuOpenSettingsWindow), ",")
                && matches(items[7], L10n.string("menu.about"), SettingsTab.about.symbol, #selector(menuOpenAbout))
                && matches(items[8], L10n.string("action.quit_app"), "power", #selector(menuQuit), "q"),
                "M09 context command order, symbols, labels, targets and shortcuts")
        menuSelectMinimizeMode()
        let changed = makeContextMenu().items
        compare(items.count == 9 && changed.count == items.count && items[2].state == .on && items[3].state == .off
                && changed[2].state == .off && changed[3].state == .on, "M10 mode checkmarks follow the default action")
        menuSelectHideMode()
        menuToggleEnabled()
        isEventTapRunning = false
        compare(matches(makeContextMenu().items.first, L10n.string("menu.resume"), "play.circle", #selector(menuToggleEnabled)),
                "M11 intentional pause offers resume without retry")
        menuToggleEnabled()
        isAccessibilityTrusted = false
    }

    func verifyLifecycle() {
        func wait(_ condition: () -> Bool, timeout: TimeInterval = 1.5) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            while !condition() && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return condition()
        }
        settings.isEnabled = false
        configureCallbacks()
        pollAccessibilityStatus()
        compare(!isEventTapRunning && MockTap.activationCount == 0, "L01 paused launch")
        settings.isEnabled = true
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 1 }, "L02 first resume actually enables")
        settings.isEnabled = false
        compare(wait { !self.isEventTapRunning && MockTap.activeCount == 0 }, "L03 pause disables")
        settings.isEnabled = true
        settings.isEnabled = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        compare(!isEventTapRunning && MockTap.activeCount == 0, "L04 latest switch wins")
        settings.isEnabled = true
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 1 }, "L05 resume reuses tap")
        MockTap.acceptsEnable = false
        eventTapService.ensureHealthy(forceReinstall: true)
        compare(
            wait { !self.isEventTapRunning && self.recoveryTimer != nil && MockTap.activeCount == 0 },
            "L06 failed wake updates status and schedules retry")
        MockTap.acceptsEnable = true
        compare(
            wait { self.isEventTapRunning && MockTap.activeCount == 1 && self.recoveryTimer == nil },
            "L07 recovers without another wake", "attempts=\(MockTap.activationCount)")
        MockTap.trusted = false
        eventTapService.ensureHealthy(forceReinstall: true)
        compare(
            wait { !self.isEventTapRunning && !self.isAccessibilityTrusted && MockTap.activeCount == 0 },
            "L08 revoke stops listening")
        let previousTimer = recoveryTimer
        for _ in 0..<7 { recoveryTimer?.fire() }
        compare(retryReason == .permission && (recoveryTimer?.fireDate.timeIntervalSinceNow ?? 0) > 299
                && previousTimer?.isValid == false, "L19 denied background caps at five minutes")
        let slow = recoveryTimer
        scheduleRecovery()
        compare(recoveryTimer === slow, "L20 repeat update preserves deadline")
        handleSuspension(.locked, entering: true)
        compare(recoveryTimer == nil && slow?.isValid == false, "L21 locked session cancels denied fallback")
        settings.isEnabled = false
        handleSuspension(.locked, entering: false)
        compare(recoveryTimer == nil, "L22 disabled and denied has no polling")
        MockTap.trusted = true
        pollAccessibilityStatus()
        compare(isAccessibilityTrusted && !isEventTapRunning && MockTap.activeCount == 0, "L09 regrant respects pause")
        MockTap.acceptsEnable = false
        settings.isEnabled = true
        compare(wait { self.recoveryTimer != nil && !self.isEventTapRunning }, "L10 rejected enable stays stopped")
        settings.isEnabled = false
        compare(recoveryTimer == nil && !eventTapService.isRunning, "L11 pause cancels retry")
        MockTap.acceptsEnable = true
        settings.isEnabled = true
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 1 }, "L12 manual recovery")
        MockTap.acceptsEnable = false
        eventTapService.ensureHealthy(forceReinstall: true)
        compare(wait { !self.isEventTapRunning && self.recoveryTimer != nil }, "L13 retry pending")
        for _ in 0..<7 { recoveryTimer?.fire() }
        compare(retryReason == .listener && (recoveryTimer?.fireDate.timeIntervalSinceNow ?? 0) > 299,
                "L26 startup failure backs off without losing manual retry")
        MockTap.acceptsEnable = true
        retryMonitoring()
        compare(
            isEventTapRunning && recoveryTimer == nil && MockTap.activeCount == 1,
            "L14 manual retry replaces automatic retry")
        handleSuspension(.locked, entering: true)
        handleSuspension(.sleep, entering: true)
        handleSuspension(.locked, entering: false)
        pollAccessibilityStatus()
        compare(wait { MockTap.activeCount == 0 } && !isEventTapRunning && recoveryTimer == nil,
                "L23 overlapping suspensions stay paused through partial wake")
        handleSuspension(.sleep, entering: false)
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 1 }, "L24 immediate resume")
        let count = MockTap.activationCount
        let firstWake = wakeRecoveryWorkItem
        handleSuspension(.sleep, entering: false)
        compare(firstWake != nil && wakeRecoveryWorkItem === firstWake
                && wait({ self.wakeRecoveryWorkItem == nil }, timeout: 3) && count == MockTap.activationCount,
                "L25 coalesced wake verifies healthy tap without reinstallation")
        handleSuspension(.display, entering: true)
        handleSuspension(.display, entering: false)
        let recovery = wakeRecoveryWorkItem
        handleSuspension(.locked, entering: true)
        compare(recovery?.isCancelled == true && wakeRecoveryWorkItem == nil && recoveryTimer == nil,
                "L16 screen lock cancels queued wake work and retries")
        settings.isEnabled = false
        handleSuspension(.locked, entering: false)
        compare(wait({ self.wakeRecoveryWorkItem == nil }, timeout: 3) && !settings.isEnabled
                && !isEventTapRunning && MockTap.activeCount == 0, "L17 unlock preserves pause")
        settings.isEnabled = true
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 1 }, "L18 resume after unlock")
        eventTapService.stop()
        compare(!eventTapService.isRunning && MockTap.activeCount == 0, "L15 stop removes taps")
    }
}

@main
struct LifecycleProbe {
    @MainActor static func main() {
        let delegate = AppDelegate()
        delegate.verifyMenus()
        delegate.verifyContextMenu()
        delegate.verifyLifecycle()
        UserDefaults.standard.removePersistentDomain(forName: testSuite)
        finish()
    }
}
