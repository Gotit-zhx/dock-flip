import CoreGraphics
import Darwin
import DockFlipCore
import Foundation
import os

private typealias MallocLoggerFn = @convention(c) (
    UInt32, UInt, UInt, UInt, UInt, UInt32
) -> Void

private struct ThreadAllocState {
    var active: Int32 = 0
    var count: Int64 = 0
    var targetThread: pthread_t? = nil
    var prev: MallocLoggerFn? = nil
}

private let threadAllocStatePtr: UnsafeMutablePointer<ThreadAllocState> = {
    let p = UnsafeMutablePointer<ThreadAllocState>.allocate(capacity: 1)
    p.initialize(to: ThreadAllocState())
    return p
}()

private var threadAllocLock = os_unfair_lock_s()

private let countingMallocLogger: MallocLoggerFn = { typeFlags, a1, a2, a3, res, frames in
    let st = threadAllocStatePtr
    if let prev = st.pointee.prev { prev(typeFlags, a1, a2, a3, res, frames) }
    if st.pointee.active != 0 && (typeFlags & 2) != 0,
       let target = st.pointee.targetThread,
       pthread_equal(pthread_self(), target) != 0 {
        st.pointee.count &+= 1
    }
}

private func countThreadHeapAllocations(_ body: () -> Void) -> UInt64? {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    let loggerPtr = sym.assumingMemoryBound(to: MallocLoggerFn?.self)
    os_unfair_lock_lock(&threadAllocLock)
    defer { os_unfair_lock_unlock(&threadAllocLock) }
    let st = threadAllocStatePtr
    st.pointee.targetThread = pthread_self()
    st.pointee.count = 0
    st.pointee.prev = loggerPtr.pointee
    OSMemoryBarrier()
    st.pointee.active = 1
    OSMemoryBarrier()
    loggerPtr.pointee = countingMallocLogger
    body()
    st.pointee.active = 0
    OSMemoryBarrier()
    loggerPtr.pointee = st.pointee.prev
    OSMemoryBarrier()
    let total = UInt64(max(0, st.pointee.count))
    st.pointee.prev = nil
    st.pointee.targetThread = nil
    return total
}

private var passedCount = 0
private var failedCount = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if condition() {
        passedCount += 1
    } else {
        failedCount += 1
        fputs("❌ FAIL [\(file):\(line)] \(message)\n", stderr)
    }
}

private func runTest(_ name: String, _ body: () -> Void) {
    print("▶ \(name)")
    body()
}

// MARK: - 1. Dock Geometry & Pre-Filter Tests

runTest("DockHitZoneTester - Bottom / Left / Right & Multi-Monitor") {
    let primary = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let external = CGRect(x: 1728, y: 0, width: 2560, height: 1440)

    let bottomZones = DockHitZoneTester.computeDockZones(
        screenQuartzRects: [primary, external],
        orientation: .bottom,
        bandThickness: 200
    )
    expect(bottomZones.count == 2, "Should compute one Dock zone per screen")
    expect(DockHitZoneTester.contains(point: CGPoint(x: 864, y: 1100), in: bottomZones), "Bottom of primary screen should hit Dock zone")
    expect(DockHitZoneTester.contains(point: CGPoint(x: 2400, y: 1420), in: bottomZones), "Bottom of external screen should hit Dock zone")
    expect(!DockHitZoneTester.contains(point: CGPoint(x: 864, y: 500), in: bottomZones), "Center of primary screen must fast-reject")
    expect(!DockHitZoneTester.contains(point: CGPoint(x: 2400, y: 600), in: bottomZones), "Center of external screen must fast-reject")

    let leftZones = DockHitZoneTester.computeDockZones(
        screenQuartzRects: [primary],
        orientation: .left,
        bandThickness: 200
    )
    expect(DockHitZoneTester.contains(point: CGPoint(x: 32, y: 550), in: leftZones), "Left edge should hit left Dock zone")
    expect(!DockHitZoneTester.contains(point: CGPoint(x: 400, y: 550), in: leftZones), "Middle area must not hit left Dock zone")

    let rightZones = DockHitZoneTester.computeDockZones(
        screenQuartzRects: [primary],
        orientation: .right,
        bandThickness: 200
    )
    expect(DockHitZoneTester.contains(point: CGPoint(x: 1700, y: 550), in: rightZones), "Right edge should hit right Dock zone")
    expect(!DockHitZoneTester.contains(point: CGPoint(x: 1200, y: 550), in: rightZones), "Middle area must not hit right Dock zone")
}

// MARK: - 2. Click Decision Engine Tests

runTest("DockClickDecisionEngine - Hide & Minimize Decisions") {
    let engine = DockClickDecisionEngine(debounceInterval: 0.18)
    let activeVisibleApp = DockClickedAppSnapshot(
        pid: 4242,
        isRunning: true,
        isFrontmost: true,
        isHidden: false,
        hasVisibleWindowOnCurrentSpace: true
    )

    let hideConfig = DockFlipConfig(isEnabled: true, flipAction: .hide, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true)
    let d1 = engine.evaluate(
        event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.0),
        clickedApp: activeVisibleApp,
        config: hideConfig
    )
    expect(d1 == .flip(pid: 4242, action: .hide, minimizeScope: .allWindows, fallbackToHide: true), "Active visible app should trigger .hide")

    // Debounce within 180ms for same PID
    let dDebounce = engine.evaluate(
        event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.10),
        clickedApp: activeVisibleApp,
        config: hideConfig
    )
    expect(dDebounce == .passThrough, "Rapid click within debounce interval should pass through")

    // After debounce interval with minimize mode
    let minConfig = DockFlipConfig(isEnabled: true, flipAction: .minimize, minimizeScope: .frontWindowOnly, fallbackToHideOnNonMinimizable: false)
    let d2 = engine.evaluate(
        event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.25),
        clickedApp: activeVisibleApp,
        config: minConfig
    )
    expect(d2 == .flip(pid: 4242, action: .minimize, minimizeScope: .frontWindowOnly, fallbackToHide: false), "After debounce, minimize config should trigger .minimize")
}

runTest("DockClickDecisionEngine - PassThrough Edge Cases") {
    let engine = DockClickDecisionEngine(debounceInterval: 0.18)
    let config = DockFlipConfig(isEnabled: true, flipAction: .hide)
    let activeVisibleApp = DockClickedAppSnapshot(
        pid: 1001,
        isRunning: true,
        isFrontmost: true,
        isHidden: false,
        hasVisibleWindowOnCurrentSpace: true
    )

    // Disabled config
    let disabledConfig = DockFlipConfig(isEnabled: false, flipAction: .hide)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 1.0), clickedApp: activeVisibleApp, config: disabledConfig) == .passThrough,
        "Disabled config must pass through"
    )

    // Modifier keys preserved
    for mod in [ModifierKeyMask.command, .option, .control, .shift] {
        expect(
            engine.evaluate(event: DockClickEventSnapshot(modifiers: mod, clickCount: 1, timestamp: 2.0), clickedApp: activeVisibleApp, config: config) == .passThrough,
            "Modifier \(mod.displayName) click must pass through"
        )
    }

    // Cumulative clickCount (e.g. 2/3 during rapid toggle) is NOT blindly blocked — accidental double-click is guarded by activation grace instead
    expect(
        engine.evaluate(event: DockClickEventSnapshot(modifiers: [], clickCount: 3, timestamp: 3.0), clickedApp: activeVisibleApp, config: config) == .flip(pid: 1001, action: .hide, minimizeScope: .allWindows, fallbackToHide: true),
        "Intentional toggle with cumulative clickCount > 1 outside cooldown/grace should flip"
    )

    // Background (non-frontmost) app must pass through to activate
    let backgroundApp = DockClickedAppSnapshot(pid: 1002, isRunning: true, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: true)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 4.0), clickedApp: backgroundApp, config: config) == .passThrough,
        "Non-frontmost app must pass through so Dock activates it"
    )

    // Hidden app must pass through to unhide
    let hiddenApp = DockClickedAppSnapshot(pid: 1003, isRunning: true, isFrontmost: true, isHidden: true, hasVisibleWindowOnCurrentSpace: false)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 5.0), clickedApp: hiddenApp, config: config) == .passThrough,
        "Hidden app must pass through so Dock unhides it"
    )

    // Frontmost app with all windows minimized/closed/other space must pass through to restore/open
    let noVisibleWinApp = DockClickedAppSnapshot(pid: 1004, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: false)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 6.0), clickedApp: noVisibleWinApp, config: config) == .passThrough,
        "Frontmost app with no visible window on current Space must pass through"
    )

    // Not running app must pass through to launch
    let notRunningApp = DockClickedAppSnapshot(pid: 0, isRunning: false, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: false)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 7.0), clickedApp: notRunningApp, config: config) == .passThrough,
        "Non-running app must pass through to launch"
    )
}

runTest("DockClickDecisionEngine - Release Trigger, Drag & Long-Press Protection") {
    let engine = DockClickDecisionEngine(debounceInterval: 0.18, maxDragDistancePt: DockClickDecisionEngine.defaultMaxDragDistancePt, maxClickDurationSeconds: 0.45)
    let config = DockFlipConfig(isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true)
    let app = DockClickedAppSnapshot(pid: 5555, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: true)

    // 1. Dragging > 14pt cancels flip and does NOT consume debounce; minor <= 14pt click jitter is tolerated
    let pDrag = engine.evaluatePress(
        event: DockClickEventSnapshot(timestamp: 20.0),
        downLocation: CGPoint(x: 500, y: 1080),
        clickedApp: app,
        config: config
    )
    expect(pDrag != nil, "Valid press should create PendingDockClick")
    expect(DockClickDecisionEngine.defaultMaxDragDistancePt == 14.0, "Default drag tolerance should be 14pt")
    expect(engine.isDragExceeded(from: CGPoint(x: 500, y: 1080), to: CGPoint(x: 520, y: 1080)), "20pt move should be detected as drag")
    expect(!engine.isDragExceeded(from: CGPoint(x: 500, y: 1080), to: CGPoint(x: 508, y: 1085)), "9.4pt click jitter should NOT be treated as drag")
    if let pDrag = pDrag {
        let dragResult = engine.evaluateRelease(pending: pDrag, upLocation: CGPoint(x: 525, y: 1080), upTime: 20.12)
        expect(dragResult == .passThrough, "Release after drag must passThrough")
    }

    // 2. Long press > 0.45s cancels flip (preserves Dock hold context menu)
    let pHold = engine.evaluatePress(
        event: DockClickEventSnapshot(timestamp: 21.0),
        downLocation: CGPoint(x: 500, y: 1080),
        clickedApp: app,
        config: config
    )
    expect(pHold != nil, "Press after cancelled drag must still be accepted")
    if let pHold = pHold {
        let holdResult = engine.evaluateRelease(pending: pHold, upLocation: CGPoint(x: 501, y: 1080), upTime: 21.60)
        expect(holdResult == .passThrough, "Release after long press (>0.45s) must passThrough")
    }

    // 3. Clean click and release (small jitter <= 14pt, duration <= 0.45s) triggers flip
    let pClick = engine.evaluatePress(
        event: DockClickEventSnapshot(timestamp: 22.0),
        downLocation: CGPoint(x: 500, y: 1080),
        clickedApp: app,
        config: config
    )
    expect(pClick != nil, "Clean click press should be accepted")
    if let pClick = pClick {
        let clickResult = engine.evaluateRelease(pending: pClick, upLocation: CGPoint(x: 507, y: 1084), upTime: 22.09)
        expect(clickResult == .flip(pid: 5555, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true), "Clean release must trigger .minimize")
    }
}

runTest("SystemAppFlipper - Self-Process Safety, Bounce Recovery, Batch Restore & Menu Minimize Shortcut") {
    let flipper = SystemAppFlipper()
    expect((flipper as Any) is BounceRecoverableAppFlipping, "SystemAppFlipper must conform to BounceRecoverableAppFlipping")
    expect((flipper as Any) is MinimizedWindowRestoring, "SystemAppFlipper must conform to MinimizedWindowRestoring")
    let receipt = FlipReceipt(pid: ProcessInfo.processInfo.processIdentifier, appliedAction: .minimize)
    expect(flipper.recoverIfBounced(receipt: receipt) == false, "Self-process bounce recovery must be a safe no-op")
    expect(
        flipper.prefetchMinimizableWindows(pid: ProcessInfo.processInfo.processIdentifier, scope: .allWindows, shouldContinue: { true }) == nil,
        "Self-process minimize prefetch must return nil without touching AX"
    )
    expect(
        flipper.prefetchMinimizableWindows(pid: 99999, scope: .allWindows, shouldContinue: { false }) == nil,
        "Cancelled minimize prefetch must abort immediately"
    )
    expect(
        flipper.prefetchMinimizedWindows(pid: ProcessInfo.processInfo.processIdentifier, shouldContinue: { true }).isEmpty,
        "Self-process prefetch must return empty without touching AX"
    )
    expect(
        flipper.prefetchMinimizedWindows(pid: 99999, shouldContinue: { false }).isEmpty,
        "Cancelled prefetch must abort immediately"
    )
    expect(
        flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: ProcessInfo.processInfo.processIdentifier, shouldContinue: { true }) == nil,
        "Self-process other-space MRU prefetch must return nil without touching AX"
    )
    expect(
        flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: 99999, shouldContinue: { false }) == nil,
        "Cancelled other-space MRU prefetch must abort immediately"
    )
    expect(
        flipper.restoreOtherSpaceMRUMinimizedWindows(pid: 99999, prefetched: nil, shouldContinue: { false }).restoredAny == false,
        "Cancelled other-space MRU restore must abort immediately"
    )
    expect(
        flipper.restoreMinimizedWindows(pid: ProcessInfo.processInfo.processIdentifier, shouldContinue: { false }) == false,
        "Cancelled self-process batch restore must abort immediately"
    )
    expect(
        flipper.restoreMinimizedWindows(pid: 99999, prefetchedWindows: [], shouldContinue: { true }) == false,
        "Empty prefetched window list must short-circuit cleanly"
    )
    expect(
        flipper.restoreMinimizedWindows(pid: 99999, shouldContinue: { false }) == false,
        "Cancelled batch restore must abort immediately"
    )
    expect(
        flipper.flipWithReceipt(
            pid: ProcessInfo.processInfo.processIdentifier,
            action: .minimize,
            minimizeScope: .allWindows,
            fallbackToHide: true,
            shouldContinue: { false }
        ) == nil,
        "Cancelled flip (shouldContinue == false) must abort immediately without side effects"
    )
    expect(
        flipper.recoverIfBounced(receipt: FlipReceipt(pid: 99999, appliedAction: .hide), shouldContinue: { false }) == false,
        "Cancelled bounce recovery must abort immediately"
    )

    // Restore window Z-order preservation: recorded front-to-back order takes priority, extra minimized windows follow
    let ordered1 = SystemAppFlipper.orderedWindowsForRestore(
        currentMinimized: ["Win0", "Win2", "Win1"],
        recordedFrontToBack: ["Win1", "Win2", "Win0"],
        equals: ==
    )
    expect(ordered1 == ["Win1", "Win2", "Win0"], "Recorded front-to-back order must override scrambled minimized order")

    let ordered2 = SystemAppFlipper.orderedWindowsForRestore(
        currentMinimized: ["Manual", "Win0", "Win1"],
        recordedFrontToBack: ["Win1", "ClosedWin", "Win0"],
        equals: ==
    )
    expect(ordered2 == ["Win1", "Win0", "Manual"], "Closed recorded windows must be skipped and extra manually minimized windows appended")

    let ordered3 = SystemAppFlipper.orderedWindowsForRestore(
        currentMinimized: ["WinA", "WinB"],
        recordedFrontToBack: [],
        equals: ==
    )
    expect(ordered3 == ["WinA", "WinB"], "Empty recorded order must preserve current minimized order")

    let merged1 = SystemAppFlipper.mergedMinimizedOrder(
        newlyMinimizedFrontToBack: ["Win1"],
        existingFrontToBack: ["Win2", "Win1", "Win0"],
        equals: ==
    )
    expect(merged1 == ["Win1", "Win2", "Win0"], "Re-minimizing a subset must prepend new windows while preserving relative order of remaining minimized windows")

    let merged2 = SystemAppFlipper.mergedMinimizedOrder(
        newlyMinimizedFrontToBack: ["WinA", "WinB"],
        existingFrontToBack: [],
        equals: ==
    )
    expect(merged2 == ["WinA", "WinB"], "Merging into empty existing order should return newly minimized order")

    // AXMenuItemCmdChar / AXMenuItemCmdModifiers matching for ⌘M and ⌥⌘M
    expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 0) == .single, "⌘M should classify as .single")
    expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "m", cmdModifiers: nil) == .single, "Lowercase m with default modifiers should classify as .single")
    expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 2) == .all, "⌥⌘M should classify as .all")
    expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 1) == nil, "⇧⌘M must not match minimize")
    expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 4) == nil, "⌃⌘M must not match minimize")
    expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 8) == nil, "Plain M without Command must not match minimize")
    expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "W", cmdModifiers: 0) == nil, "⌘W must not match minimize")
}

runTest("DockClickDecisionEngine - Windows-Style Rapid Toggle & Post-Activation Grace") {
    let engine = DockClickDecisionEngine()
    expect(DockClickDecisionEngine.defaultDebounceIntervalSeconds == 0.30, "Default rapid-click cooldown should be 300ms")
    expect(DockClickDecisionEngine.defaultActivationGraceIntervalSeconds == 0.25, "Default activation grace should be 250ms")
    let config = DockFlipConfig(isEnabled: true, flipAction: .minimize)
    let appAVisible = DockClickedAppSnapshot(pid: 7001, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: true)
    let appAMinimized = DockClickedAppSnapshot(pid: 7001, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: false, hasMinimizedWindowOnCurrentSpace: true)
    let appBVisible = DockClickedAppSnapshot(pid: 7002, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: true)

    // 1. Click 1 (t=100.00): minimizes App A
    let d1 = engine.evaluate(event: DockClickEventSnapshot(clickCount: 1, timestamp: 100.00), clickedApp: appAVisible, config: config)
    expect(d1 == .flip(pid: 7001, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true), "First click on App A should flip")

    // 2. Rapid click within 300ms animation cooldown on same PID must pass through (both flip AND premature restoreAllMinimized)
    let d2 = engine.evaluate(event: DockClickEventSnapshot(clickCount: 2, timestamp: 100.20), clickedApp: appAVisible, config: config)
    expect(d2 == .passThrough, "Click within 300ms animation cooldown on same PID must pass through")
    let d2EarlyRestore = engine.evaluate(event: DockClickEventSnapshot(clickCount: 2, timestamp: 100.22), clickedApp: appAMinimized, config: config)
    expect(d2EarlyRestore == .passThrough, "Premature click within 300ms after minimize must NOT collide mid-animation with restoreAllMinimized")

    // 3. Clicking a different app B immediately is NOT blocked by App A's cooldown
    let dB = engine.evaluate(event: DockClickEventSnapshot(clickCount: 1, timestamp: 100.21), clickedApp: appBVisible, config: config)
    expect(dB == .flip(pid: 7002, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true), "Per-PID cooldown must not block other apps")

    // 4. Click at t=100.38 (clickCount=2) restores minimized App A -> triggers .restoreAllMinimized (default ON) and starts 250ms grace window
    let dRestore = engine.evaluate(event: DockClickEventSnapshot(clickCount: 2, timestamp: 100.38), clickedApp: appAMinimized, config: config)
    expect(dRestore == .restoreAllMinimized(pid: 7001), "Click on minimized App A with restoreAllMinimizedOnClick enabled should restore all minimized windows")

    // 5. Accidental rapid double-click 120ms after restore (t=100.50) must NOT immediately re-minimize App A
    let dAccidental = engine.evaluate(event: DockClickEventSnapshot(clickCount: 3, timestamp: 100.50), clickedApp: appAVisible, config: config)
    expect(dAccidental == .passThrough, "Accidental rapid click within 250ms of restore must pass through")

    // 6. Windows-style brisk toggle: Click at t=100.70 (320ms after restore, macOS clickCount=3!) MUST flip cleanly
    let dToggleAgain = engine.evaluate(event: DockClickEventSnapshot(clickCount: 3, timestamp: 100.70), clickedApp: appAVisible, config: config)
    expect(dToggleAgain == .flip(pid: 7001, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true), "Click 3 after 250ms grace window must flip cleanly like Windows Taskbar")

    // 7. Accidental double-click on a freshly activated background app (via NSWorkspace.didActivate) must pass through within 250ms
    engine.recordApplicationActivated(pid: 7003, at: 200.00)
    let appCVisible = DockClickedAppSnapshot(pid: 7003, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: true)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(clickCount: 2, timestamp: 200.12), clickedApp: appCVisible, config: config) == .passThrough,
        "Second click within 250ms of background app activation must not immediately re-minimize it"
    )
    expect(
        engine.evaluate(event: DockClickEventSnapshot(clickCount: 3, timestamp: 200.30), clickedApp: appCVisible, config: config) == .flip(pid: 7003, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true),
        "Click after 250ms post-activation grace must flip normally"
    )
}

runTest("DockClickDecisionEngine - Restore All Minimized Toggle & Edge Cases") {
    let engine = DockClickDecisionEngine()
    let restoreOnAllSpaces = DockFlipConfig(isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true, restoreAllMinimizedOnClick: true, currentSpaceOnly: false)
    let restoreOffAllSpaces = DockFlipConfig(isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true, restoreAllMinimizedOnClick: false, currentSpaceOnly: false)
    let restoreOnCurrentSpace = DockFlipConfig(isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true, restoreAllMinimizedOnClick: true, currentSpaceOnly: true)
    let restoreOffCurrentSpace = DockFlipConfig(isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true, restoreAllMinimizedOnClick: false, currentSpaceOnly: true)
    let hideConfig = DockFlipConfig(isEnabled: true, flipAction: .hide, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true, restoreAllMinimizedOnClick: true)

    let frontMinimized = DockClickedAppSnapshot(pid: 8001, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: false, hasMinimizedWindowOnCurrentSpace: true)
    let backgroundMinimized = DockClickedAppSnapshot(pid: 8002, isRunning: true, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: false, hasMinimizedWindowOnCurrentSpace: true)
    let noWindowAnywhereApp = DockClickedAppSnapshot(pid: 8005, isRunning: true, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: false, hasMinimizedWindowOnCurrentSpace: false, hasWindowOnOtherSpace: false)
    let otherSpaceOnlyApp = DockClickedAppSnapshot(pid: 8006, isRunning: true, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: false, hasMinimizedWindowOnCurrentSpace: false, hasWindowOnOtherSpace: true)
    let backgroundVisible = DockClickedAppSnapshot(pid: 8003, isRunning: true, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: true)
    let hiddenApp = DockClickedAppSnapshot(pid: 8004, isRunning: true, isFrontmost: false, isHidden: true, hasVisibleWindowOnCurrentSpace: false)

    // 1. All-spaces mode + restoreAll OFF: passes through to macOS native single-window restore
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 10.0), clickedApp: frontMinimized, config: restoreOffAllSpaces) == .passThrough,
        "Frontmost minimized app must pass through when both restoreAllMinimizedOnClick and currentSpaceOnly are false"
    )
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 10.5), clickedApp: backgroundMinimized, config: restoreOffAllSpaces) == .passThrough,
        "Background minimized app must pass through when both restoreAllMinimizedOnClick and currentSpaceOnly are false"
    )

    // 2. Hide mode: restoreAllMinimizedOnClick must not trigger in hide mode
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 11.0), clickedApp: frontMinimized, config: hideConfig) == .passThrough,
        "Hide mode must pass through rather than triggering restoreAllMinimized"
    )

    // 3. Toggle ON (currentSpaceOnly ON): both frontmost and background apps with minimized windows on current Space restore all
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 12.0), clickedApp: frontMinimized, config: restoreOnCurrentSpace) == .restoreAllMinimized(pid: 8001),
        "Frontmost minimized app on current Space should trigger .restoreAllMinimized when toggle is ON"
    )
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 12.0), clickedApp: backgroundMinimized, config: restoreOnCurrentSpace) == .restoreAllMinimized(pid: 8002),
        "Background minimized app on current Space should trigger .restoreAllMinimized when toggle is ON"
    )

    // 4. CurrentSpaceOnly ON + restoreAll OFF + minimized window on current Space -> .restoreFrontMinimized (prevents Dock auto-swoosh!)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 12.5), clickedApp: frontMinimized, config: restoreOffCurrentSpace) == .restoreFrontMinimized(pid: 8001),
        "CurrentSpaceOnly with restoreAll OFF must trigger .restoreFrontMinimized instead of letting Dock swoosh to another Space"
    )

    // 5. Priority 5 (no windows anywhere) -> passThrough (opens new window natively);
    //    Priority 3/4 (no window on current Space, has windows on other Space):
    //    - restoreAll ON -> .restoreOtherSpaceMRUMinimized (passes through to Dock + restores only MRU Space if all minimized)
    //    - restoreAll OFF -> .passThrough (native Dock jumps to MRU Space & restores 1 window)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 12.6), clickedApp: noWindowAnywhereApp, config: restoreOnCurrentSpace) == .passThrough,
        "App with no windows on any Space (Priority 5) must pass through to open a new window natively"
    )
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 12.65), clickedApp: otherSpaceOnlyApp, config: restoreOnCurrentSpace) == .restoreOtherSpaceMRUMinimized(pid: 8006),
        "App with windows only on other Spaces and restoreAll ON (Priority 3/4 candidate) should emit .restoreOtherSpaceMRUMinimized"
    )
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 12.7), clickedApp: otherSpaceOnlyApp, config: restoreOffCurrentSpace) == .passThrough,
        "App with windows only on other Spaces and restoreAll OFF must pass through to native Dock"
    )

    // 6. Legacy all-spaces mode + restoreAll ON still triggers .restoreAllMinimized regardless of current-space minimized flag
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 13.0), clickedApp: noWindowAnywhereApp, config: restoreOnAllSpaces) == .restoreAllMinimized(pid: 8005),
        "When currentSpaceOnly is false and restoreAll is true, legacy all-spaces batch restore remains active"
    )

    // 7. Rapid double-click within 250ms grace window must NOT re-trigger duplicate restore
    expect(
        engine.evaluate(event: DockClickEventSnapshot(clickCount: 2, timestamp: 12.10), clickedApp: backgroundMinimized, config: restoreOnCurrentSpace) == .passThrough,
        "Duplicate click within 250ms grace window must pass through"
    )

    // 8. Background app that still has visible windows, or hidden app, must pass through
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 14.0), clickedApp: backgroundVisible, config: restoreOnCurrentSpace) == .passThrough,
        "Background app with visible windows must pass through to activate normally"
    )
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 14.5), clickedApp: hiddenApp, config: restoreOnCurrentSpace) == .passThrough,
        "Hidden app must pass through so macOS unhides it natively"
    )

    // 9. Drag (>14pt) and long press (>0.45s) on minimized app Dock icon must cancel restore
    let pDrag = engine.evaluatePress(
        event: DockClickEventSnapshot(timestamp: 20.0),
        downLocation: CGPoint(x: 300, y: 1080),
        clickedApp: backgroundMinimized,
        config: restoreOnCurrentSpace
    )
    expect(pDrag != nil, "Press on minimized app should create PendingDockClick")
    expect(pDrag?.currentSpaceOnly == true, "PendingDockClick should capture currentSpaceOnly flag")
    if let pDrag = pDrag {
        expect(
            engine.evaluateRelease(pending: pDrag, upLocation: CGPoint(x: 330, y: 1080), upTime: 20.10) == .passThrough,
            "Dragging minimized app Dock icon must cancel restore"
        )
    }

    let pHold = engine.evaluatePress(
        event: DockClickEventSnapshot(timestamp: 21.0),
        downLocation: CGPoint(x: 300, y: 1080),
        clickedApp: backgroundMinimized,
        config: restoreOnCurrentSpace
    )
    expect(pHold != nil, "Press after cancelled drag should be accepted")
    if let pHold = pHold {
        expect(
            engine.evaluateRelease(pending: pHold, upLocation: CGPoint(x: 301, y: 1080), upTime: 21.60) == .passThrough,
            "Long pressing minimized app Dock icon must cancel restore"
        )
    }
}

runTest("SpaceWindowResolver & MinimizedWindowSpaceRegistry - Multi-Space Isolation") {
    // 1. Visible window filtering
    expect(
        SpaceWindowResolver.isVisibleWindowOnActiveSpaces(windowID: 101, onScreenWindowIDs: [101], windowSpaces: [], activeSpaces: [5]) == true,
        "On-screen CGWindowID must always be treated as belonging to active Space"
    )
    expect(
        SpaceWindowResolver.isVisibleWindowOnActiveSpaces(windowID: 102, onScreenWindowIDs: [101], windowSpaces: [8], activeSpaces: [5]) == false,
        "Window on another Space (8 vs active 5) must be excluded"
    )
    expect(
        SpaceWindowResolver.isVisibleWindowOnActiveSpaces(windowID: 103, onScreenWindowIDs: [], windowSpaces: [9], activeSpaces: [5, 9]) == true,
        "Window on secondary display active Space (9 in {5, 9}) must be included"
    )
    expect(
        SpaceWindowResolver.isVisibleWindowOnActiveSpaces(windowID: nil, onScreenWindowIDs: [], windowSpaces: [], activeSpaces: [5]) == false,
        "An unidentified window must not be treated as a safe current-Space target"
    )

    // 2. Minimized window filtering
    expect(
        !SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(windowSpaces: [8], activeSpaces: [5], recordedSpace: 5, hasWindowOnOtherSpace: true),
        "A window manually moved away must not follow the stale cached Space"
    )
    expect(
        !SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(windowSpaces: [8], activeSpaces: [], recordedSpace: 8, hasWindowOnOtherSpace: false),
        "Unavailable active Space information must not expand the operation to all Spaces"
    )
    expect(
        SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(windowSpaces: [], activeSpaces: [5], recordedSpace: 5, hasWindowOnOtherSpace: true) == true,
        "Minimized window recorded in active Space 5 must be included even if SkyLight returns empty spaces"
    )
    expect(
        SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(windowSpaces: [], activeSpaces: [5], recordedSpace: 8, hasWindowOnOtherSpace: false) == false,
        "Minimized window recorded in other Space 8 must be excluded on Space 5"
    )
    expect(
        SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(windowSpaces: [5], activeSpaces: [5], recordedSpace: nil, hasWindowOnOtherSpace: true) == true,
        "Manually minimized window whose SkyLight Space matches active Space 5 must be included"
    )
    expect(
        SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(windowSpaces: [8], activeSpaces: [5], recordedSpace: nil, hasWindowOnOtherSpace: true) == false,
        "Manually minimized window whose SkyLight Space is 8 must be excluded on Space 5"
    )
    expect(
        SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(windowSpaces: [], activeSpaces: [5], recordedSpace: nil, hasWindowOnOtherSpace: true) == false,
        "Unrecorded minimized window with unknown Space must be excluded when app has windows on other Spaces"
    )
    expect(
        SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(windowSpaces: [], activeSpaces: [5], recordedSpace: nil, hasWindowOnOtherSpace: false) == true,
        "Unrecorded minimized window with unknown Space should be allowed on single-Space app"
    )

    // 3. Priority 4 MRU minimized Space selection
    expect(
        SpaceWindowResolver.selectMRUMinimizedSpace(minimizedWindowSpacesInOrder: [8, 8], lastMinimizedTimestampBySpace: [:]) == 8,
        "Single known minimized Space must be selected directly"
    )
    expect(
        SpaceWindowResolver.selectMRUMinimizedSpace(minimizedWindowSpacesInOrder: [8, 11, 11], lastMinimizedTimestampBySpace: [8: 100.0, 11: 200.0]) == 11,
        "Among multiple recorded Spaces, the most recently minimized (MRU timestamp) Space must win"
    )
    expect(
        SpaceWindowResolver.selectMRUMinimizedSpace(minimizedWindowSpacesInOrder: [12, 8, 11], lastMinimizedTimestampBySpace: [8: 100.0, 11: 200.0]) == 12,
        "Unrecorded frontmost manually-minimized window Space must win to stay aligned with macOS Dock LIFO"
    )
    expect(
        SpaceWindowResolver.selectMRUMinimizedSpace(minimizedWindowSpacesInOrder: [8, 11], lastMinimizedTimestampBySpace: [:]) == 8,
        "When all windows were manually minimized without timestamps, first known Space in AX order must win"
    )
    expect(
        SpaceWindowResolver.selectMRUMinimizedSpace(minimizedWindowSpacesInOrder: [nil, nil], lastMinimizedTimestampBySpace: [8: 100.0]) == nil,
        "Unknown Spaces must return nil rather than blindly expanding across unknown Spaces"
    )

    // 4. Per-Space MinimizedWindowSpaceRegistry isolation, MRU timestamps & live pruning
    let registry = MinimizedWindowSpaceRegistry()
    registry.recordMinimizedWindowIDs(pid: 9001, spaceID: 5, frontToBackWindowIDs: [10, 11], timestamp: 100.0)
    registry.recordMinimizedWindowIDs(pid: 9001, spaceID: 8, frontToBackWindowIDs: [20, 21], timestamp: 250.0)

    expect(registry.recordedWindowIDs(for: 9001, in: [5]) == [10, 11], "Space 5 should retain its exact front-to-back window order")
    expect(registry.recordedWindowIDs(for: 9001, in: [8]) == [20, 21], "Space 8 should retain its exact front-to-back window order independently")
    expect(registry.recordedSpaceID(for: 9001, windowID: 10) == 5, "Window 10 must map to Space 5")
    expect(registry.recordedSpaceID(for: 9001, windowID: 20) == 8, "Window 20 must map to Space 8")
    let timestamps = registry.lastMinimizedTimestamps(for: 9001)
    expect(timestamps[5] == 100.0 && timestamps[8] == 250.0, "Registry should preserve per-Space MRU minimization timestamps")

    // Live check on Space 5 vs Space 9 (empty Space) & excluding active Spaces
    expect(
        registry.hasLiveMinimizedWindow(pid: 9001, in: [5], onScreenWindowIDs: [], allWindowIDsForPID: [10, 11, 20, 21]) == true,
        "Space 5 should report live minimized windows"
    )
    expect(
        registry.hasLiveMinimizedWindow(pid: 9001, in: [9], onScreenWindowIDs: [], allWindowIDsForPID: [10, 11, 20, 21]) == false,
        "Empty Space 9 must NOT report minimized windows from Space 5 or 8"
    )
    expect(
        registry.hasLiveMinimizedWindow(pid: 9001, excluding: [9], onScreenWindowIDs: [], allWindowIDsForPID: [10, 11, 20, 21]) == true,
        "From empty Space 9, excluding [9] must detect live minimized windows on other Spaces (5 & 8)"
    )

    // Removing restored windows in Space 5 must NOT touch Space 8 or Space 8's timestamp
    registry.removeRestored(pid: 9001, windowIDs: [10, 11], in: [5])
    expect(registry.recordedWindowIDs(for: 9001, in: [5]).isEmpty, "Space 5 records should be cleared after restore")
    expect(registry.lastMinimizedTimestamps(for: 9001)[5] == nil, "Cleared Space 5 timestamp should be removed")
    expect(registry.recordedWindowIDs(for: 9001, in: [8]) == [20, 21], "Space 8 records must remain intact after restoring Space 5")
    expect(registry.lastMinimizedTimestamps(for: 9001)[8] == 250.0, "Space 8 timestamp must remain intact")

    // If window 20 becomes on-screen manually and window 21 is closed, hasLiveMinimizedWindow must prune both and return false
    expect(
        registry.hasLiveMinimizedWindow(pid: 9001, in: [8], onScreenWindowIDs: [20], allWindowIDsForPID: [20]) == false,
        "On-screen and closed windows must be pruned from registry and return false"
    )
    expect(registry.recordedWindowIDs(for: 9001, in: [8]).isEmpty, "Pruned Space 8 entries must be removed")
    expect(registry.hasLiveMinimizedWindow(pid: 9001, excluding: [9], onScreenWindowIDs: [20], allWindowIDsForPID: [20]) == false, "After pruning all entries, excluding [9] must return false")
}

// MARK: - 3. Settings Persistence & Defaults Tests

runTest("DockFlipSettings - Persistence, Snapshot & Reset") {
    let suiteName = "com.dockflip.tests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        expect(false, "Failed to create isolated UserDefaults suite")
        return
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let s1 = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
    expect(s1.isEnabled == true, "Default isEnabled should be true")
    expect(s1.flipAction == .hide, "Default flipAction should be .hide")
    expect(s1.minimizeScope == .allWindows, "Default minimizeScope should be .allWindows")
    expect(s1.restoreAllMinimizedOnClick == true, "Default restoreAllMinimizedOnClick should be true")
    expect(s1.currentSpaceOnly == true, "Default currentSpaceOnly should be true")
    expect(s1.rightClickCloseInExpose == true, "Default rightClickCloseInExpose should be true")
    expect(s1.settingsHotKey == .defaultSettingsHotKey, "Default hotkey should be ⌃⌥⌘.")

    s1.flipAction = .minimize
    s1.minimizeScope = .frontWindowOnly
    s1.fallbackToHideOnNonMinimizable = false
    s1.restoreAllMinimizedOnClick = false
    s1.currentSpaceOnly = false
    s1.rightClickCloseInExpose = false
    s1.hideStatusBarIcon = true
    s1.showInDock = true

    let snapshot = s1.configSnapshot()
    expect(snapshot.flipAction == .minimize, "Snapshot should reflect updated flipAction")
    expect(snapshot.minimizeScope == .frontWindowOnly, "Snapshot should reflect updated minimizeScope")
    expect(snapshot.fallbackToHideOnNonMinimizable == false, "Snapshot should reflect fallback setting")
    expect(snapshot.restoreAllMinimizedOnClick == false, "Snapshot should reflect restoreAllMinimizedOnClick setting")
    expect(snapshot.currentSpaceOnly == false, "Snapshot should reflect currentSpaceOnly setting")
    expect(snapshot.rightClickCloseInExpose == false, "Snapshot should reflect rightClickCloseInExpose setting")

    let s2 = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
    expect(s2.flipAction == .minimize, "Persisted flipAction should reload")
    expect(s2.minimizeScope == .frontWindowOnly, "Persisted minimizeScope should reload")
    expect(s2.fallbackToHideOnNonMinimizable == false, "Persisted fallback setting should reload")
    expect(s2.restoreAllMinimizedOnClick == false, "Persisted restoreAllMinimizedOnClick should reload")
    expect(s2.currentSpaceOnly == false, "Persisted currentSpaceOnly should reload")
    expect(s2.rightClickCloseInExpose == false, "Persisted rightClickCloseInExpose should reload")
    expect(s2.hideStatusBarIcon == true, "Persisted hideStatusBarIcon should reload")
    expect(s2.showInDock == true, "Persisted showInDock should reload")

    s2.resetToDefaults()
    expect(s2.flipAction == .hide, "Reset should restore .hide")
    expect(s2.minimizeScope == .allWindows, "Reset should restore .allWindows")
    expect(s2.fallbackToHideOnNonMinimizable == true, "Reset should restore fallback true")
    expect(s2.restoreAllMinimizedOnClick == true, "Reset should restore restoreAllMinimizedOnClick true")
    expect(s2.currentSpaceOnly == true, "Reset should restore currentSpaceOnly true")
    expect(s2.rightClickCloseInExpose == true, "Reset should restore rightClickCloseInExpose true")
    expect(s2.hideStatusBarIcon == false, "Reset should restore hideStatusBarIcon false")
    expect(s2.showInDock == false, "Reset should restore showInDock false")
}

// 独立旧版协议实现者：仅实现带 prefetched 的 closeWindow，其余沿用协议默认实现
private final class LegacyExposeCloser: ExposeWindowClosing {
    var calls: [(pid: pid_t, windowID: CGWindowID, hasPrefetched: Bool)] = []
    var resultToReturn = true

    func closeWindow(
        pid: pid_t,
        windowID: CGWindowID,
        prefetched: PrefetchedCloseWindow?,
        shouldContinue: () -> Bool
    ) -> Bool {
        guard shouldContinue() else { return false }
        calls.append((pid: pid, windowID: windowID, hasPrefetched: prefetched != nil))
        return resultToReturn
    }
}

runTest("ExposeCloseGesture & SystemAppFlipper - Right-Click Window Close Rules") {
    // 1. 新版右键按下即关闭防重入规则
    expect(
        ExposeCloseGesture.sameWindowCooldownSeconds == 0.25,
        "Same-window close cooldown must remain 0.25s for right-click-on-down deduplication"
    )
    expect(
        ExposeCloseGesture.shouldAllowClose(now: 10.0, lastCloseTime: nil),
        "First right-click close on a window must be allowed immediately"
    )
    expect(
        !ExposeCloseGesture.shouldAllowClose(now: 10.10, lastCloseTime: 10.0),
        "Duplicate right-click on same window within 0.25s cooldown must be deduplicated"
    )
    expect(
        !ExposeCloseGesture.shouldAllowClose(now: 10.249, lastCloseTime: 10.0),
        "Right-click just before cooldown expiry must remain deduplicated"
    )
    expect(
        ExposeCloseGesture.shouldAllowClose(now: 10.25, lastCloseTime: 10.0),
        "Right-click at exact cooldown boundary must be allowed"
    )
    expect(
        ExposeCloseGesture.shouldAllowClose(now: 11.0, lastCloseTime: 10.0),
        "Right-click after cooldown must be allowed"
    )
    expect(
        !ExposeCloseGesture.shouldAllowClose(now: 9.95, lastCloseTime: 10.0),
        "Backward timestamp jitter inside cooldown must not trigger duplicate close"
    )

    // 2. 旧版公开手势 API 兼容边界（不接入主路径，仅保障旧调用方源码与语义兼容）
    let thumb = CGRect(x: 100, y: 100, width: 350, height: 220)
    expect(ExposeCloseGesture.maxJitterDistancePt == 14.0, "Legacy maxJitterDistancePt must remain 14pt")
    expect(ExposeCloseGesture.maxPressDurationSeconds == 0.65, "Legacy maxPressDurationSeconds must remain 0.65s")
    expect(
        ExposeCloseGesture.shouldCloseOnRelease(
            downLocation: CGPoint(x: 200, y: 200),
            upLocation: CGPoint(x: 208, y: 205),
            thumbnailFrame: thumb,
            pressDuration: 0.08,
            hasModifiers: false
        ),
        "Legacy clean right-click within jitter tolerance must confirm close"
    )
    expect(
        ExposeCloseGesture.shouldCloseOnRelease(
            downLocation: CGPoint(x: 150, y: 180),
            upLocation: CGPoint(x: 260, y: 210),
            thumbnailFrame: thumb,
            pressDuration: 0.09,
            hasModifiers: false
        ),
        "Legacy sweeping right-click inside thumbnail frame must confirm close"
    )
    expect(
        !ExposeCloseGesture.shouldCloseOnRelease(
            downLocation: CGPoint(x: 200, y: 200),
            upLocation: CGPoint(x: 520, y: 200),
            thumbnailFrame: thumb,
            pressDuration: 0.12,
            hasModifiers: false
        ),
        "Legacy dragging outside thumbnail frame must cancel close"
    )
    expect(
        !ExposeCloseGesture.shouldCloseOnRelease(
            downLocation: CGPoint(x: 200, y: 200),
            upLocation: CGPoint(x: 201, y: 200),
            thumbnailFrame: thumb,
            pressDuration: 0.70,
            hasModifiers: false
        ),
        "Legacy holding longer than 0.65s must cancel close"
    )
    expect(
        !ExposeCloseGesture.shouldCloseOnRelease(
            downLocation: CGPoint(x: 200, y: 200),
            upLocation: CGPoint(x: 200, y: 200),
            thumbnailFrame: thumb,
            pressDuration: 0.05,
            hasModifiers: true
        ),
        "Legacy right-click with modifiers must cancel close"
    )
    expect(
        !ExposeCloseGesture.shouldCloseOnRelease(
            downLocation: CGPoint(x: 200, y: 200),
            upLocation: CGPoint(x: 230, y: 200),
            thumbnailFrame: nil,
            pressDuration: 0.05,
            hasModifiers: false
        ),
        "Legacy moving past 14pt without thumbnail frame must cancel close"
    )

    // 3. 独立旧协议实现者与协议类型转发（验证只执行一次、无递归、取消生效）
    let legacyCloser = LegacyExposeCloser()
    let asProtocol: any ExposeWindowClosing = legacyCloser
    expect(
        asProtocol.prefetchCloseTarget(pid: 42, windowID: 99, shouldContinue: { true }) == nil,
        "Default prefetchCloseTarget must return nil for legacy conformer"
    )
    let prefetched = PrefetchedCloseWindow(pid: 42, windowID: 99)
    expect(prefetched.pid == 42 && prefetched.windowID == 99, "PrefetchedCloseWindow public init must preserve pid and windowID")
    expect(
        asProtocol.closeWindow(pid: 42, windowID: 99, shouldContinue: { true }) == true,
        "Simplified closeWindow on protocol existential must forward to legacy conformer"
    )
    expect(
        legacyCloser.calls.count == 1 && legacyCloser.calls[0] == (42, 99, false),
        "Simplified closeWindow must invoke legacy implementation exactly once with prefetched == nil"
    )
    expect(
        asProtocol.closeWindow(pid: 42, windowID: 100, prefetched: prefetched, shouldContinue: { true }) == true,
        "Legacy closeWindow on protocol existential must invoke legacy conformer directly"
    )
    expect(
        legacyCloser.calls.count == 2 && legacyCloser.calls[1] == (42, 100, true),
        "Legacy closeWindow must execute once with provided PrefetchedCloseWindow"
    )
    expect(
        asProtocol.closeWindow(pid: 42, windowID: 101, shouldContinue: { false }) == false,
        "Cancelled simplified closeWindow must abort without invoking close"
    )
    expect(
        legacyCloser.calls.count == 2,
        "Cancelled simplified closeWindow must not record a close call"
    )

    // 4. 具体执行器 SystemAppFlipper 边界校验（含新旧两种入口）
    let flipper = SystemAppFlipper()
    expect((flipper as Any) is ExposeWindowClosing, "SystemAppFlipper must conform to ExposeWindowClosing")
    expect(
        flipper.prefetchCloseTarget(pid: 99999, windowID: 1234, shouldContinue: { false }) == nil,
        "Cancelled close prefetch must abort immediately"
    )
    expect(
        flipper.closeWindow(pid: 99999, windowID: 1234, shouldContinue: { false }) == false,
        "Cancelled simplified closeWindow must abort immediately"
    )
    expect(
        flipper.closeWindow(pid: 99999, windowID: 1234, prefetched: nil, shouldContinue: { false }) == false,
        "Cancelled legacy closeWindow must abort immediately"
    )
    expect(
        flipper.closeWindow(pid: 0, windowID: 0, shouldContinue: { true }) == false,
        "Invalid pid/windowID must return false safely"
    )
    expect(
        flipper.closeWindow(pid: 99999, windowID: 0, shouldContinue: { true }) == false,
        "Zero windowID must return false safely"
    )
    expect(
        flipper.closeWindow(pid: 0, windowID: 1234, prefetched: prefetched, shouldContinue: { true }) == false,
        "Zero pid must return false safely on legacy overload"
    )
    var warmUpChecks = 0
    flipper.warmUpCloseTargets([], shouldContinue: { warmUpChecks += 1; return true })
    expect(warmUpChecks == 0, "Empty warmUpCloseTargets must return immediately without work")
    flipper.warmUpCloseTargets([ExposeWindowTarget(windowID: 1234, ownerPID: 99999)], shouldContinue: { warmUpChecks += 1; return false })
    expect(warmUpChecks == 1, "Cancelled warmUpCloseTargets must abort before resolving target windows")
}

// MARK: - 4. Shortcuts & Conflict Detection Tests

runTest("ShortcutConflictDetector - Validation & Series Compatibility") {
    let defaultKey = KeyCombo.defaultSettingsHotKey
    expect(defaultKey.displayString == "⌃⌥⌘.", "Default settings hotkey should be ⌃⌥⌘. (distinct from TopSwitch's ⌃⌥⌘,)")
    expect(
        ShortcutConflictDetector.validateGlobalSettingsHotKey(defaultKey, systemHotKeys: []).severity == .none,
        "Default hotkey must have no conflicts"
    )

    let cmdQ = KeyCombo(keyCode: 12, modifiers: [.command])
    expect(
        ShortcutConflictDetector.validateGlobalSettingsHotKey(cmdQ, systemHotKeys: []).severity == .blocking,
        "⌘Q must be blocked as reserved"
    )

    let plainA = KeyCombo(keyCode: 0, modifiers: [])
    expect(
        ShortcutConflictDetector.validateGlobalSettingsHotKey(plainA, systemHotKeys: []).severity == .blocking,
        "Unmodified letter key must be blocked"
    )

    let customSystem = [SystemHotKeyEntry(name: "Test Spotlight", combo: KeyCombo(keyCode: 49, modifiers: [.option]))]
    expect(
        ShortcutConflictDetector.validateGlobalSettingsHotKey(KeyCombo(keyCode: 49, modifiers: [.option]), systemHotKeys: customSystem).severity == .blocking,
        "Active system hotkey must be blocked"
    )
}

// MARK: - 5. Localization Completeness Tests

runTest("L10n - Bilingual Key Parity & Resolution") {
    let available = L10n.availableLocalizations
    expect(available.contains("en"), "en localization must be bundled")
    expect(available.contains("zh-Hans"), "zh-Hans localization must be bundled")

    expect(
        L10n.resolveLocalizationCode(preferredLanguages: ["zh-Hans-CN", "en-US"], availableLocalizations: available) == "zh-Hans",
        "zh-Hans-CN should resolve to zh-Hans"
    )
    expect(
        L10n.resolveLocalizationCode(preferredLanguages: ["en-GB"], availableLocalizations: available) == "en",
        "en-GB should resolve to en"
    )
    expect(
        L10n.resolveLocalizationCode(preferredLanguages: ["ja-JP"], availableLocalizations: available) == "en",
        "Unsupported language should fallback to en"
    )

    guard let enDict = L10n.stringsDictionary(forLocalization: "en"),
          let zhDict = L10n.stringsDictionary(forLocalization: "zh-Hans") else {
        expect(false, "Both en and zh-Hans Localizable.strings must load")
        return
    }

    let enKeys = Set(enDict.keys)
    let zhKeys = Set(zhDict.keys)
    expect(enKeys == zhKeys, "en and zh-Hans must have identical key sets (missing in zh: \(enKeys.subtracting(zhKeys)), extra in zh: \(zhKeys.subtracting(enKeys)))")
    expect(enDict.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "No empty en strings")
    expect(zhDict.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "No empty zh-Hans strings")

    let savedOverride = L10n.overrideLanguageCodeForTesting
    let savedPreferred = L10n.preferredLanguageOverride
    defer {
        L10n.overrideLanguageCodeForTesting = savedOverride
        L10n.preferredLanguageOverride = savedPreferred
    }

    L10n.overrideLanguageCodeForTesting = nil
    L10n.preferredLanguageOverride = "zh_hans"
    expect(L10n.currentLanguageCode == "zh-Hans", "Manual override must canonicalize and match installed zh-Hans")
    expect(L10n.string("tab.about") == zhDict["tab.about"], "Manual zh-Hans string lookup must return Chinese text")
    expect(L10n.format("rules.list", "3").contains("3"), "format() must format with active manual language")

    L10n.preferredLanguageOverride = "en"
    expect(L10n.currentLanguageCode == "en", "Switching manual override to en must take effect immediately")
    expect(L10n.string("tab.about") == enDict["tab.about"], "Manual en string lookup must return English text")

    L10n.overrideLanguageCodeForTesting = "zh-Hans"
    expect(L10n.currentLanguageCode == "zh-Hans", "Testing override must take precedence over manual override")
    expect(L10n.string("tab.about") == zhDict["tab.about"], "Testing override must switch active strings")

    L10n.overrideLanguageCodeForTesting = "fr-FR"
    expect(L10n.string("tab.about") == enDict["tab.about"], "Unsupported language override must fall back to English")

    L10n.overrideLanguageCodeForTesting = nil
    L10n.preferredLanguageOverride = L10n.systemLanguageOption
    expect(L10n.preferredLanguageOverride == nil, "Setting system option must clear manual override")
    expect(L10n.currentLanguageCode == L10n.systemResolvedLanguageCode, "System mode must match systemResolvedLanguageCode")
    expect(L10n.bundledLanguageOptions.map(\.code) == available, "Bundled language options must align with availableLocalizations")
}

runTest("Per-app rules - precedence, isolation, persistence and recovery") {
    checkApplicationRules { passed, message in expect(passed, message) }
}

runTest("Interaction scenarios - state matrix, gesture boundaries, displays and preferences") {
    runInteractionScenarios { passed, message in
        expect(passed, message)
    }
}

runTest("Hot-path performance guardrails - TapAutoRestartThrottle & 0-heap-allocation core") {
    var throttle = TapAutoRestartThrottle(windowSeconds: 60, maxRestarts: 3)
    expect(throttle.shouldAllowRestart(at: 10), "1st auto-restart allowed")
    expect(throttle.shouldAllowRestart(at: 20), "2nd auto-restart allowed")
    expect(throttle.shouldAllowRestart(at: 30), "3rd auto-restart allowed")
    expect(!throttle.shouldAllowRestart(at: 40), "4th auto-restart within 60s window must cool down")
    expect(throttle.shouldAllowRestart(at: 71), "Restart allowed once oldest timestamp ages out")
    throttle.reset()
    expect(throttle.shouldAllowRestart(at: 72), "Reset clears cooldown history")

    let zones = DockHitZoneTester.computeDockZones(
        screenQuartzRects: [CGRect(x: 0, y: 0, width: 1728, height: 1117)],
        orientation: .bottom,
        bandThickness: 180
    )
    let engine = DockClickDecisionEngine(debounceInterval: 0.18)
    let config = DockFlipConfig(isEnabled: true, flipAction: .hide)
    let clicked = DockClickedAppSnapshot(
        pid: 9001, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: true
    )
    // 预热消除首次元数据初始化
    var t = 100.0
    for _ in 0..<10 {
        _ = DockHitZoneTester.contains(point: CGPoint(x: 500, y: 400), in: zones)
        t += 0.25
        _ = engine.evaluate(event: DockClickEventSnapshot(timestamp: t), clickedApp: clicked, config: config)
    }
    if let allocs = countThreadHeapAllocations({
        var i = 0
        while i < 2_000 {
            _ = DockHitZoneTester.contains(point: CGPoint(x: Double(i % 1500), y: 400), in: zones)
            t += 0.25
            _ = engine.evaluate(event: DockClickEventSnapshot(modifiers: ModifierKeyMask(rawValue: 0), clickCount: 1, timestamp: t), clickedApp: clicked, config: config)
            i &+= 1
        }
    }) {
        expect(allocs == 0, "Pure Dock hot-path (hit-zone + decision) must perform 0 heap allocations, got \(allocs)")
    }
}

print("\n===============================")
print("DockFlipTests: \(passedCount) passed, \(failedCount) failed")
print("===============================")
exit(failedCount == 0 ? 0 : 1)
