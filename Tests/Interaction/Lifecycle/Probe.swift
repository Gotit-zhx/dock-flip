// Compiled in the same temporary source file as AppDelegate to exercise its private callbacks.
extension AppDelegate {
    func verifyMenus() {
        let application = NSApplication.shared
        isAccessibilityTrusted = true
        defer { isAccessibilityTrusted = false }
        setupMainMenu()
        let items = application.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        func has(_ key: String, _ action: Selector, _ modifiers: NSEvent.ModifierFlags = .command) -> Bool {
            items.contains { $0.keyEquivalent == key && $0.action == action && $0.keyEquivalentModifierMask == modifiers }
        }
        compare(has(",", #selector(menuOpenSettingsWindow)) && has("q", #selector(NSApplication.terminate(_:))),
                "M01 settings and quit")
        let file = application.mainMenu?.items.compactMap(\.submenu).first { $0.title == L10n.string("menu.file") }
        let windowActions = application.windowsMenu?.items.compactMap(\.action) ?? []
        compare(file?.items.first?.action == #selector(NSWindow.performClose(_:))
                && has("w", #selector(NSWindow.performClose(_:))) && has("m", #selector(NSWindow.performMiniaturize(_:)))
                && windowActions.contains(#selector(NSWindow.performZoom(_:)))
                && windowActions.contains(#selector(NSApplication.arrangeInFront(_:))), "M02 native File and Window commands")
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
        func makeContextMenu(_ mode: StatusMenuMode = .context) -> NSMenu {
            let menu = NSMenu()
            populateStatusMenu(menu, mode: mode)
            return menu
        }
        func matches(_ item: NSMenuItem?, _ title: String, _ symbol: String, _ action: Selector, _ key: String = "") -> Bool {
            guard let item, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.tiffRepresentation
            else { return false }
            return item.target === self && item.action == action && item.title == title && item.image?.tiffRepresentation == image
                && item.keyEquivalent == key && (key.isEmpty || item.keyEquivalentModifierMask == .command)
        }
        compare(makeContextMenu().items.isEmpty, "M07 no menu commands before authorization")
        isAccessibilityTrusted = true
        compare(matches(makeContextMenu().items.first, L10n.string("menu.retry"), "arrow.clockwise", #selector(menuRetry)),
                "M08 retry is first when monitoring has stopped")
        let retry = makeContextMenu(.standard)
        isEventTapRunning = true
        let compact = makeContextMenu(.standard)
        let entries = compact.items
        let native = entries.count == 4 && entries.allSatisfy { $0.view == nil && $0.submenu == nil }
            && matches(entries[0], L10n.string("menu.pause"), "pause.circle", #selector(menuToggleEnabled))
            && entries[1].isSeparatorItem
            && matches(entries[2], L10n.string("menu.settings"), "gearshape", #selector(menuOpenSettingsWindow), ",")
            && matches(entries[3], L10n.string("action.quit_app"), "power", #selector(menuQuit), "q")
        populateStatusMenu(compact, mode: .standard)
        let diagnostics = makeContextMenu(.diagnostics).items
        let repair = retry.items.first?.action == #selector(menuRetry) && retry.items.count == 5
        let variants = diagnostics.contains { $0.action == #selector(menuCopyDiagnostics) }
            && !entries.contains { $0.action == #selector(menuCopyDiagnostics) }
        func mode(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> StatusMenuMode {
            StatusMenuMode(event: NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let routing = mode(.leftMouseDown) == .standard && mode(.rightMouseDown) == .context
            && mode(.leftMouseDown, .control) == .context && mode(.leftMouseDown, .option) == .diagnostics
            && StatusMenuMode(event: nil) == .standard
        compare(native && compact.items.count == 4, "M12 Standard menu contains only three native commands")
        compare(repair && variants, "M13 Recovery is contextual and diagnostics stay in the Option menu")
        compare(routing, "M14 Native menu handles keyboard, mouse and modifiers")
        let items = makeContextMenu().items
        let modes: [ApplicationBehavior] = [.hide, .minimizeAll, .minimizeFront]
        compare(items.count == 12 && matches(items[0], L10n.string("menu.pause"), "pause.circle", #selector(menuToggleEnabled))
                && items[1].isSeparatorItem && items[2...4].map(\.title) == modes.map(\.title)
                && matches(items[5], L10n.string("rules.manage"), SettingsTab.rules.symbol, #selector(menuOpenRules))
                && items[6].isSeparatorItem
                && matches(items[7], L10n.string("menu.expose_right_click_close"), "xmark.rectangle", #selector(menuToggleExposeRightClickClose))
                && items[7].state == .on
                && items[8].isSeparatorItem
                && matches(items[9], L10n.string("menu.settings"), "gearshape", #selector(menuOpenSettingsWindow), ",")
                && matches(items[10], L10n.string("menu.about"), SettingsTab.about.symbol, #selector(menuOpenAbout))
                && matches(items[11], L10n.string("action.quit_app"), "power", #selector(menuQuit), "q"),
                "M09 context command order, labels, targets and shortcuts")
        for behavior in modes.reversed() {
            let context = makeContextMenu()
            let index = context.items.firstIndex { ($0.representedObject as? ApplicationBehavior) == behavior }
            if let index { context.performActionForItem(at: index) }
            let marked = makeContextMenu().items.filter { ($0.representedObject as? ApplicationBehavior) != nil && $0.state == .on }
            compare(index != nil && settings.defaultBehavior == behavior && marked.count == 1
                    && marked.first?.title == behavior.title, "M10 one active checkmark for \(behavior)")
        }
        let toggleContext = makeContextMenu()
        if let exposeIdx = toggleContext.items.firstIndex(where: { $0.action == #selector(menuToggleExposeRightClickClose) }) {
            toggleContext.performActionForItem(at: exposeIdx)
            compare(!settings.rightClickCloseInExpose && makeContextMenu().items[exposeIdx].state == .off,
                    "M10b context menu toggles Expose right-click close")
            toggleContext.performActionForItem(at: exposeIdx)
            compare(settings.rightClickCloseInExpose && makeContextMenu().items[exposeIdx].state == .on,
                    "M10b context menu re-enables Expose right-click close")
        } else {
            compare(false, "M10b context menu missing Expose right-click close item")
        }
        menuToggleEnabled()
        isEventTapRunning = false
        compare(matches(makeContextMenu(.standard).items.first, L10n.string("menu.resume"), "play.circle", #selector(menuToggleEnabled)),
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
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 2 }, "L02 first resume actually enables")
        settings.isEnabled = false
        compare(wait { !self.isEventTapRunning && MockTap.activeCount == 0 }, "L03 pause disables")
        settings.isEnabled = true
        settings.isEnabled = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        compare(!isEventTapRunning && MockTap.activeCount == 0, "L04 latest switch wins")
        settings.isEnabled = true
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 2 }, "L05 resume reuses tap")
        MockTap.acceptsEnable = false
        eventTapService.ensureHealthy(forceReinstall: true)
        compare(
            wait { !self.isEventTapRunning && self.recoveryTimer != nil && MockTap.activeCount == 0 },
            "L06 failed wake updates status and schedules retry")
        MockTap.acceptsEnable = true
        compare(
            wait { self.isEventTapRunning && MockTap.activeCount == 2 && self.recoveryTimer == nil },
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
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 2 }, "L12 manual recovery")
        MockTap.acceptsEnable = false
        eventTapService.ensureHealthy(forceReinstall: true)
        compare(wait { !self.isEventTapRunning && self.recoveryTimer != nil }, "L13 retry pending")
        for _ in 0..<7 { recoveryTimer?.fire() }
        compare(retryReason == .listener && (recoveryTimer?.fireDate.timeIntervalSinceNow ?? 0) > 299,
                "L26 startup failure backs off without losing manual retry")
        MockTap.acceptsEnable = true
        retryMonitoring()
        compare(
            isEventTapRunning && recoveryTimer == nil && MockTap.activeCount == 2,
            "L14 manual retry replaces automatic retry")
        handleSuspension(.locked, entering: true)
        handleSuspension(.sleep, entering: true)
        handleSuspension(.locked, entering: false)
        pollAccessibilityStatus()
        compare(wait { MockTap.activeCount == 0 } && !isEventTapRunning && recoveryTimer == nil,
                "L23 overlapping suspensions stay paused through partial wake")
        handleSuspension(.sleep, entering: false)
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 2 }, "L24 immediate resume")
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
        compare(wait { self.isEventTapRunning && MockTap.activeCount == 2 }, "L18 resume after unlock")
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
