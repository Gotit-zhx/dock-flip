import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Testing
import os

@testable import DockFlipCore

// MARK: - Injectable EventTap & Worker Lifecycle Doubles

private final class Gate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)

    func block() {
        entered.signal()
        _ = resume.wait(timeout: .now() + 5)
    }
}

private final class MockEventTapPort: EventTapPort, @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var trusted = true
        var acceptsEnable = true
        var acceptsDrag = true
        var refusedLayer: CGEventTapLocation?
        var refusedDragLayer: CGEventTapLocation?
        var enabledPorts: [ObjectIdentifier: Bool] = [:]
        var activationCount = 0
        var workerCount = 0
        var nextWorkerGate: Gate?
        var hidButtonDown = false
        var sessionButtonDown = false
        var postedEvents: [(type: CGEventType, number: Int64, location: CGEventTapLocation)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var trusted: Bool {
        get { lock.withLock(\.trusted) }
        set { lock.withLock { $0.trusted = newValue } }
    }
    var acceptsEnable: Bool {
        get { lock.withLock(\.acceptsEnable) }
        set { lock.withLock { $0.acceptsEnable = newValue } }
    }
    var acceptsDrag: Bool {
        get { lock.withLock(\.acceptsDrag) }
        set { lock.withLock { $0.acceptsDrag = newValue } }
    }
    var refusedLayer: CGEventTapLocation? {
        get { lock.withLock(\.refusedLayer) }
        set { lock.withLock { $0.refusedLayer = newValue } }
    }
    var refusedDragLayer: CGEventTapLocation? {
        get { lock.withLock(\.refusedDragLayer) }
        set { lock.withLock { $0.refusedDragLayer = newValue } }
    }
    var hidButtonDown: Bool {
        get { lock.withLock(\.hidButtonDown) }
        set { lock.withLock { $0.hidButtonDown = newValue } }
    }
    var sessionButtonDown: Bool {
        get { lock.withLock(\.sessionButtonDown) }
        set { lock.withLock { $0.sessionButtonDown = newValue } }
    }

    var activeCount: Int {
        lock.withLock { $0.enabledPorts.values.filter { $0 }.count }
    }
    var activationCount: Int { lock.withLock(\.activationCount) }
    var workerCount: Int { lock.withLock(\.workerCount) }
    var postedEvents: [(type: CGEventType, number: Int64, location: CGEventTapLocation)] {
        lock.withLock(\.postedEvents)
    }

    func clearPostedEvents() {
        lock.withLock { $0.postedEvents.removeAll() }
    }

    func delayNextWorker() -> Gate {
        let gate = Gate()
        lock.withLock { $0.nextWorkerGate = gate }
        return gate
    }

    func isAccessibilityTrusted() -> Bool { trusted }
    func requestAccessibilityPrompt() -> Bool { trusted }

    func createTap(
        tap: CGEventTapLocation,
        place: CGEventTapPlacement,
        options: CGEventTapOptions,
        eventsOfInterest: CGEventMask,
        callback: CGEventTapCallBack,
        userInfo: UnsafeMutableRawPointer?
    ) -> CFMachPort? {
        let isDrag = eventsOfInterest == (CGEventMask(1) << CGEventType.leftMouseDragged.rawValue)
        let allowed = lock.withLock { state -> Bool in
            guard state.trusted else { return false }
            if state.refusedLayer == tap { return false }
            if isDrag && (!state.acceptsDrag || state.refusedDragLayer == tap) { return false }
            return true
        }
        guard allowed else { return nil }
        var shouldFree = DarwinBoolean(false)
        guard let port = CFMachPortCreate(nil, { _, _, _, _ in }, nil, &shouldFree) else { return nil }
        let key = ObjectIdentifier(port)
        lock.withLock { state in
            state.enabledPorts[key] = false
        }
        return port
    }

    func enableTap(_ tap: CFMachPort, enable: Bool) {
        let key = ObjectIdentifier(tap)
        lock.withLock { state in
            guard state.enabledPorts[key] != nil else { return }
            if enable {
                state.activationCount += 1
                if state.acceptsEnable && state.trusted {
                    state.enabledPorts[key] = true
                } else {
                    state.enabledPorts[key] = false
                }
            } else {
                state.enabledPorts[key] = false
            }
        }
    }

    func isTapEnabled(_ tap: CFMachPort) -> Bool {
        let key = ObjectIdentifier(tap)
        return lock.withLock { $0.enabledPorts[key] == true }
    }

    func postEvent(_ event: CGEvent, to tapLocation: CGEventTapLocation) {
        let type = event.type
        let num = event.getIntegerValueField(.mouseEventNumber)
        lock.withLock { $0.postedEvents.append((type, num, tapLocation)) }
    }

    func tapPostEvent(_ event: CGEvent, proxy: CGEventTapProxy) {
        let type = event.type
        let num = event.getIntegerValueField(.mouseEventNumber)
        lock.withLock { $0.postedEvents.append((type, num, .cghidEventTap)) }
    }

    func isLeftButtonDown(stateID: CGEventSourceStateID) -> Bool {
        lock.withLock { stateID == .combinedSessionState ? $0.sessionButtonDown : $0.hidButtonDown }
    }

    func workerThreadWillEnter() {
        let gate = lock.withLock { state -> Gate? in
            state.workerCount += 1
            let g = state.nextWorkerGate
            state.nextWorkerGate = nil
            return g
        }
        gate?.block()
    }

    func workerThreadDidExit() {
        lock.withLock { $0.workerCount -= 1 }
    }
}

private final class StubWorkspacePort: WorkspacePort, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: pid_t(9123))
    var frontPID: pid_t {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
    func frontmostApplication() -> RunningAppDescriptor? {
        RunningAppDescriptor(processIdentifier: frontPID, bundleURL: nil)
    }
    func runningApplications() -> [RunningAppDescriptor] {
        [RunningAppDescriptor(processIdentifier: frontPID, bundleURL: nil)]
    }
    func runningApplications(withBundleIdentifier bundleID: String) -> [RunningAppDescriptor] { [] }
    func runningApplication(pid: pid_t) -> RunningAppDescriptor? {
        RunningAppDescriptor(processIdentifier: pid, bundleURL: nil)
    }
    func hideApplication(pid: pid_t) -> Bool { true }
}

private final class FakeEventInspector: DockItemInspecting, @unchecked Sendable {
    var path: String?
    var minimized = false
    var frontWhileMinimized = false
    var visibilityGap = false
    var otherSpace = false
    var replaceAfterPress = false
    var verifyResultOverride: DockTargetVerification?
    var verifyCalls = 0
    var inspectCalls = 0
    var duringInspection: (() -> Void)?

    func verifyDockApp(at point: CGPoint, expectedPID: pid_t) -> DockTargetVerification {
        verifyCalls += 1
        if let override = verifyResultOverride { return override }
        return inspectDockApp(at: point, configuration: DockFlipConfig())?.pid == expectedPID ? .sameApp : .leftTarget
    }

    func inspectDockApp(at point: CGPoint, configuration: DockFlipConfig) -> DockClickedAppSnapshot? {
        if point.x < 90 || point.x > 105 { return nil }
        duringInspection?()
        inspectCalls += 1
        return DockClickedAppSnapshot(
            pid: replaceAfterPress && inspectCalls > 1 ? 321 : 9123,
            isRunning: true,
            isFrontmost: !minimized || frontWhileMinimized,
            isHidden: false,
            hasVisibleWindowOnCurrentSpace: !minimized,
            hasMinimizedWindowOnCurrentSpace: minimized && !visibilityGap,
            hasWindowOnOtherSpace: otherSpace,
            applicationPath: path
        )
    }
}

private final class FakeEventFlipper: BounceRecoverableAppFlipping, MinimizedWindowRestoring, ExposeWindowClosing,
    @unchecked Sendable
{
    private let lock = OSAllocatedUnfairLock(initialState: [String]())
    var result = true
    var cycleMinimizes = false
    var noWindows = false
    var queryFailed = false
    var otherSpaceMinimized = false
    var warmedUpIDs: [CGWindowID] = []
    var closedWindows: [(pid_t, CGWindowID)] = []
    var closedSpaces: [String] = []

    var actions: [String] { lock.withLock { $0 } }
    func clear() {
        lock.withLock { $0.removeAll() }
        warmedUpIDs.removeAll()
        closedWindows.removeAll()
        closedSpaces.removeAll()
    }

    func flip(
        pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool, currentSpaceOnly: Bool
    ) -> Bool {
        lock.withLock { $0.append("flip-\(pid)-\(action.rawValue)-\(result)") }
        return result
    }

    func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        guard shouldContinue() else { return nil }
        let ok = flip(pid: pid, action: action, minimizeScope: minimizeScope, fallbackToHide: fallbackToHide)
        let applied: FlipAction = action == .cycle && cycleMinimizes ? .minimize : action
        return ok ? FlipReceipt(pid: pid, appliedAction: applied) : nil
    }

    func minimizeManagedWindows(
        pid: pid_t,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        guard shouldContinue() else { return nil }
        lock.withLock { $0.append("flip-managed-\(pid)") }
        return FlipReceipt(pid: pid, appliedAction: .minimize)
    }

    func recoverIfBounced(receipt: FlipReceipt, shouldContinue: () -> Bool) -> Bool { false }

    func prefetchMinimizedWindows(pid: pid_t, currentSpaceOnly: Bool, shouldContinue: () -> Bool) -> [AXUIElement] {
        [AXUIElementCreateApplication(getpid())]
    }

    func prefetchMinimizedWindowsForRestore(pid: pid_t, currentSpaceOnly: Bool, shouldContinue: () -> Bool)
        -> [AXUIElement]?
    {
        if queryFailed { return nil }
        if noWindows { return [] }
        return prefetchMinimizedWindows(pid: pid, currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue)
    }

    func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult {
        let ok = shouldContinue()
        lock.withLock { $0.append("restore-managed-\(ok)") }
        return MinimizedRestoreResult(restoredAny: !noWindows, expectedFrontWindow: nil)
    }

    func restoreMinimizedWindowsDetailed(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        let ok = shouldContinue()
        lock.withLock { $0.append("restore-\(pid)-\(ok)") }
        return MinimizedRestoreResult(restoredAny: !noWindows, expectedFrontWindow: nil, shouldReplayClick: noWindows)
    }

    func prefetchOtherSpaceMRUMinimizedWindows(pid: pid_t, shouldContinue: () -> Bool)
        -> PrefetchedOtherSpaceMinimizedSnapshot?
    {
        guard otherSpaceMinimized, shouldContinue() else { return nil }
        return PrefetchedOtherSpaceMinimizedSnapshot(
            pid: pid, targetSpaceID: 2, sourceSpaceIDs: [1],
            targetSpaceMinimizedWindows: [AXUIElementCreateApplication(getpid())]
        )
    }

    func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        prefetched: PrefetchedOtherSpaceMinimizedSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        let ok = prefetched?.targetSpaceID == 2 && shouldContinue()
        lock.withLock { $0.append("restore-mru-\(ok)") }
        return MinimizedRestoreResult(restoredAny: ok, expectedFrontWindow: nil)
    }

    func warmUpCloseTargets(_ targets: [ExposeWindowTarget], shouldContinue: @Sendable () -> Bool) {
        guard shouldContinue() else { return }
        lock.withLock { _ in warmedUpIDs.append(contentsOf: targets.map(\.windowID)) }
    }

    func closeWindow(pid: pid_t, windowID: CGWindowID, shouldContinue: () -> Bool) -> Bool {
        guard shouldContinue() else { return false }
        lock.withLock { _ in closedWindows.append((pid, windowID)) }
        return true
    }

    func closeSpace(_ target: ExposeSpaceTarget, shouldContinue: () -> Bool) -> Bool {
        guard shouldContinue() else { return false }
        lock.withLock { _ in closedSpaces.append(target.spaceKey) }
        return true
    }
}

private final class FakeExposeTargetInspector: ExposeWindowInspecting, @unchecked Sendable {
    var targets: [ExposeWindowTarget] = []
    var spaceTargets: [ExposeSpaceTarget] = []
    var calls = 0
    func inspectExposeWindow(at point: CGPoint) -> ExposeWindowTarget? {
        calls += 1
        return targets.first { $0.frame?.contains(point) ?? false }
    }
    func inspectExposeTarget(
        at point: CGPoint,
        includeWindows: Bool,
        includeSpaces: Bool
    ) -> ExposeCloseTarget? {
        calls += 1
        if includeSpaces, let space = spaceTargets.first(where: { $0.frame?.contains(point) ?? false }) {
            return .space(space)
        }
        if includeWindows, let window = targets.first(where: { $0.frame?.contains(point) ?? false }) {
            return .window(window)
        }
        return nil
    }
    func enumerateVisibleExposeTargets() -> [ExposeWindowTarget] { targets }
}

private func makeMouseEvent(
    _ type: CGEventType,
    x: CGFloat = 100,
    y: CGFloat = 100,
    flags: CGEventFlags = [],
    timestamp: UInt64 = MonotonicClock.uptimeNanoseconds(),
    number: Int64 = 0,
    clicks: Int64 = 1
) -> CGEvent {
    let button: CGMouseButton = (type == .rightMouseDown || type == .rightMouseUp) ? .right : .left
    guard
        let event = CGEvent(
            mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: button
        )
    else {
        preconditionFailure("Unable to create synthetic mouse CGEvent")
    }
    event.flags = flags
    event.timestamp = timestamp
    event.setIntegerValueField(.mouseEventNumber, value: number)
    event.setIntegerValueField(.mouseEventClickState, value: clicks)
    return event
}

private func eventually(_ condition: () -> Bool, timeout: TimeInterval = 2.0) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    return condition()
}

@Suite("DockEventTapService Events, Exposé & Tap Lifecycle (DI)", .serialized)
struct EventTapServiceInteractionTests {
    @MainActor
    private func makeSettings() -> (DockFlipSettings, UserDefaults, String) {
        let suite = "com.dockflip.taptests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            preconditionFailure("Unable to create isolated UserDefaults suite \(suite)")
        }
        let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
        settings.isEnabled = true
        settings.flipAction = .minimize
        return (settings, defaults, suite)
    }

    @Test("Dock click interception, HID+Session deduplication, modifiers, drag, long-press, and rules")
    @MainActor
    func dockClickInterceptionAndDeduplication() {
        let (settings, defaults, suite) = makeSettings()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tapPort = MockEventTapPort()
        let workspace = StubWorkspacePort()
        let inspector = FakeEventInspector()
        let flipper = FakeEventFlipper()
        let service = DockEventTapService(
            settings: settings,
            inspector: inspector,
            flipper: flipper,
            bounceFlipper: flipper,
            restorer: flipper,
            exposeCloser: flipper,
            exposeInspector: FakeExposeTargetInspector(),
            eventTapPort: tapPort,
            workspacePort: workspace
        )
        defer { service.stop() }

        // 1. Clean minimize click swallows both down and up and triggers flip
        let t0 = MonotonicClock.uptimeNanoseconds()
        let passDown = service.dispatchPrimaryEventForTesting(
            type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: t0, number: 10))
        #expect(!passDown && service.hasLongPressTimerForTesting)
        let passUp = service.dispatchPrimaryEventForTesting(
            type: .leftMouseUp, event: makeMouseEvent(.leftMouseUp, timestamp: t0 + 20_000_000, number: 10))
        #expect(!passUp && !service.hasLongPressTimerForTesting)
        service.drainQueuesForTesting()
        #expect(flipper.actions == ["flip-9123-minimize-true"])

        // 2. HID + Session duplicate copies share one decision and never re-inspect
        flipper.clear()
        inspector.inspectCalls = 0
        let t1 = t0 + 500_000_000
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: t1, number: 20), fallback: false)
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: t1, number: 20), fallback: true)
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseUp, event: makeMouseEvent(.leftMouseUp, timestamp: t1 + 15_000_000, number: 20),
            fallback: false)
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseUp, event: makeMouseEvent(.leftMouseUp, timestamp: t1 + 15_000_000, number: 20),
            fallback: true)
        service.drainQueuesForTesting()
        #expect(inspector.inspectCalls == 1 && flipper.actions == ["flip-9123-minimize-true"])

        // 3. Drag > 14pt cancels flip and replays original down
        flipper.clear()
        tapPort.clearPostedEvents()
        let t2 = t1 + 500_000_000
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: t2, number: 30))
        let passDrag = service.dispatchDragEventForTesting(
            type: .leftMouseDragged,
            event: makeMouseEvent(.leftMouseDragged, x: 125, timestamp: t2 + 10_000_000, number: 30))
        let passDragUp = service.dispatchPrimaryEventForTesting(
            type: .leftMouseUp, event: makeMouseEvent(.leftMouseUp, x: 125, timestamp: t2 + 20_000_000, number: 30))
        service.drainQueuesForTesting()
        #expect(passDrag && passDragUp && flipper.actions.isEmpty)
        #expect(tapPort.postedEvents.contains { $0.type == .leftMouseDown && $0.number == 30 })

        // 4. Modifier on down passes through natively; modifier added before up replays down
        flipper.clear()
        tapPort.clearPostedEvents()
        let t3 = t2 + 500_000_000
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .leftMouseDown,
                event: makeMouseEvent(.leftMouseDown, flags: .maskCommand, timestamp: t3, number: 40)))
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .leftMouseUp,
                event: makeMouseEvent(.leftMouseUp, flags: .maskCommand, timestamp: t3 + 10_000_000, number: 40)))
        service.drainQueuesForTesting()
        #expect(flipper.actions.isEmpty)

        let t4 = t3 + 500_000_000
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: t4, number: 41)))
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .leftMouseUp,
                event: makeMouseEvent(.leftMouseUp, flags: .maskCommand, timestamp: t4 + 10_000_000, number: 41)))
        service.drainQueuesForTesting()
        #expect(
            flipper.actions.isEmpty && tapPort.postedEvents.contains { $0.type == .leftMouseDown && $0.number == 41 })

        // 5. Long press > 450ms replays original down via port
        flipper.clear()
        tapPort.clearPostedEvents()
        tapPort.hidButtonDown = true
        let t5 = t4 + 500_000_000
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: t5, number: 50))
        service.triggerLongPressNowForTesting()
        #expect(tapPort.postedEvents.contains { $0.type == .leftMouseDown && $0.number == 50 })
        tapPort.hidButtonDown = false

        // 6. Per-app managed rule under global hide triggers managed restore
        flipper.clear()
        let appURL = URL(fileURLWithPath: "/Applications/TestEditor.app", isDirectory: true)
        settings.flipAction = .hide
        settings.setApplicationRule(for: appURL, behavior: .managed)
        inspector.path = appURL.path
        inspector.minimized = true
        let t6 = t5 + 500_000_000
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: t6, number: 60))
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseUp, event: makeMouseEvent(.leftMouseUp, timestamp: t6 + 15_000_000, number: 60))
        service.drainQueuesForTesting()
        #expect(flipper.actions == ["restore-managed-true"])

        // 7. Changing rule mid-press cancels pending operation
        flipper.clear()
        inspector.minimized = false
        let t7 = t6 + 500_000_000
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: t7, number: 70))
        settings.setApplicationRule(for: appURL, behavior: .system)
        _ = service.dispatchPrimaryEventForTesting(
            type: .leftMouseUp, event: makeMouseEvent(.leftMouseUp, timestamp: t7 + 15_000_000, number: 70))
        service.drainQueuesForTesting()
        #expect(flipper.actions.isEmpty)
    }

    @Test("Cycle consumes rapid clicks, protects minimize animations and restores only its own window")
    @MainActor
    func cycleWindowClicks() {
        let (settings, defaults, suite) = makeSettings()
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.currentSpaceOnly = false
        settings.defaultBehavior = .cycle
        let inspector = FakeEventInspector()
        let flipper = FakeEventFlipper()
        let tapPort = MockEventTapPort()
        let service = DockEventTapService(
            settings: settings, inspector: inspector, flipper: flipper, bounceFlipper: flipper,
            restorer: flipper, exposeCloser: flipper, exposeInspector: FakeExposeTargetInspector(),
            eventTapPort: tapPort, workspacePort: StubWorkspacePort()
        )
        defer { service.stop() }
        let start = MonotonicClock.uptimeNanoseconds()
        func click(at milliseconds: UInt64, intercepted: Bool) {
            let time = start + milliseconds * 1_000_000
            let down = service.dispatchPrimaryEventForTesting(
                type: .leftMouseDown, event: makeMouseEvent(.leftMouseDown, timestamp: time))
            let up = service.dispatchPrimaryEventForTesting(
                type: .leftMouseUp, event: makeMouseEvent(.leftMouseUp, timestamp: time + 10_000_000))
            service.drainQueuesForTesting()
            #expect(down == !intercepted && up == !intercepted)
        }

        click(at: 0, intercepted: true)
        click(at: 120, intercepted: true)
        flipper.cycleMinimizes = true
        click(at: 240, intercepted: true)
        #expect(flipper.actions == Array(repeating: "flip-9123-cycle-true", count: 3))
        flipper.clear()
        inspector.minimized = true
        click(at: 360, intercepted: false)
        #expect(flipper.actions.isEmpty)
        click(at: 600, intercepted: true)
        #expect(flipper.actions == ["restore-managed-true"])
        #expect(tapPort.postedEvents.isEmpty)
    }

    @Test("Exposé right-click window close, deduplication, modifiers, and Space-change warm-up (E01–E07)")
    @MainActor
    func exposeRightClickCloseScenarios() {
        let (settings, defaults, suite) = makeSettings()
        defer { defaults.removePersistentDomain(forName: suite) }

        let exposeInspector = FakeExposeTargetInspector()
        exposeInspector.targets = [
            ExposeWindowTarget(windowID: 501, ownerPID: 777, frame: CGRect(x: 100, y: 100, width: 300, height: 200)),
            ExposeWindowTarget(windowID: 502, ownerPID: 888, frame: CGRect(x: 450, y: 100, width: 300, height: 200))
        ]
        let flipper = FakeEventFlipper()
        let service = DockEventTapService(
            settings: settings,
            inspector: FakeEventInspector(),
            flipper: flipper,
            bounceFlipper: flipper,
            restorer: flipper,
            exposeCloser: flipper,
            exposeInspector: exposeInspector,
            eventTapPort: MockEventTapPort(),
            workspacePort: StubWorkspacePort()
        )
        defer { service.stop() }

        let t = MonotonicClock.uptimeNanoseconds()
        // E01: right-click down closes immediately and swallows matching up
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown, event: makeMouseEvent(.rightMouseDown, x: 200, y: 180, timestamp: t, number: 11))
        )
        service.drainQueuesForTesting()
        #expect(flipper.closedWindows.map(\.1) == [501])
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 204, y: 182, timestamp: t + 40_000_000, number: 11)))

        // E05: same window within 250ms dedupes; different window 502 closes immediately
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 200, y: 180, timestamp: t + 60_000_000, number: 12)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 200, y: 180, timestamp: t + 80_000_000, number: 12)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 550, y: 180, timestamp: t + 100_000_000, number: 13)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 550, y: 180, timestamp: t + 120_000_000, number: 13)))
        service.drainQueuesForTesting()
        #expect(flipper.closedWindows.map(\.1) == [501, 502])

        // E02: outside thumbnail passes through
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 900, y: 900, timestamp: t + 200_000_000, number: 14)))
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 900, y: 900, timestamp: t + 220_000_000, number: 14)))

        // E04: modifier skips inspection
        let beforeCalls = exposeInspector.calls
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(
                    .rightMouseDown, x: 200, y: 180, flags: .maskCommand, timestamp: t + 300_000_000, number: 15)))
        #expect(exposeInspector.calls == beforeCalls)

        // E03: disabled setting skips inspection (when both window and space close are off)
        settings.rightClickCloseInExpose = false
        settings.rightClickCloseSpaceInExpose = false
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 200, y: 180, timestamp: t + 400_000_000, number: 16)))
        #expect(exposeInspector.calls == beforeCalls)
        settings.rightClickCloseInExpose = true
        settings.rightClickCloseSpaceInExpose = true

        // E07: Space change warms up targets
        service.recordActiveSpaceChanged()
        #expect(eventually { !flipper.warmedUpIDs.isEmpty })
        #expect(flipper.warmedUpIDs == [501, 502])
    }

    @Test("Mission Control right-click desktop close, deduplication, modifiers, and independent toggle isolation")
    @MainActor
    func exposeRightClickSpaceCloseScenarios() async {
        let (settings, defaults, suite) = makeSettings()
        defer { defaults.removePersistentDomain(forName: suite) }

        let exposeInspector = FakeExposeTargetInspector()
        exposeInspector.targets = [
            ExposeWindowTarget(windowID: 501, ownerPID: 777, frame: CGRect(x: 100, y: 250, width: 300, height: 200))
        ]
        exposeInspector.spaceTargets = [
            ExposeSpaceTarget(spaceKey: "0,0:Desktop 1", frame: CGRect(x: 580, y: 30, width: 170, height: 130)),
            ExposeSpaceTarget(spaceKey: "0,0:Desktop 2", frame: CGRect(x: 755, y: 30, width: 170, height: 130))
        ]
        let flipper = FakeEventFlipper()
        let service = DockEventTapService(
            settings: settings,
            inspector: FakeEventInspector(),
            flipper: flipper,
            bounceFlipper: flipper,
            restorer: flipper,
            exposeCloser: flipper,
            exposeInspector: exposeInspector,
            eventTapPort: MockEventTapPort(),
            workspacePort: StubWorkspacePort()
        )
        defer { service.stop() }

        let closedCallbacks = OSAllocatedUnfairLock(initialState: [String]())
        service.onExposeSpaceClosed = { key in
            closedCallbacks.withLock { $0.append(key) }
        }

        let t = MonotonicClock.uptimeNanoseconds()
        // 1. Right-click Desktop 2 closes immediately and swallows matching up
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 820, y: 80, timestamp: t, number: 31)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 820, y: 80, timestamp: t + 20_000_000, number: 31)))
        service.drainQueuesForTesting()
        #expect(flipper.closedSpaces == ["0,0:Desktop 2"])
        for _ in 0..<20 where closedCallbacks.withLock({ $0 }) != ["0,0:Desktop 2"] {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(closedCallbacks.withLock { $0 } == ["0,0:Desktop 2"])

        // 2. Rapid duplicate right-click on same space within 250ms is deduped; different space closes immediately
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 820, y: 80, timestamp: t + 60_000_000, number: 32)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 820, y: 80, timestamp: t + 80_000_000, number: 32)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 640, y: 80, timestamp: t + 100_000_000, number: 33)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 640, y: 80, timestamp: t + 120_000_000, number: 33)))
        service.drainQueuesForTesting()
        #expect(flipper.closedSpaces == ["0,0:Desktop 2", "0,0:Desktop 1"])

        // 3. Window close disabled + space close enabled: space still closes, window passes through
        flipper.clear()
        settings.rightClickCloseInExpose = false
        settings.rightClickCloseSpaceInExpose = true
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 200, y: 320, timestamp: t + 500_000_000, number: 34)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 820, y: 80, timestamp: t + 520_000_000, number: 35)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 820, y: 80, timestamp: t + 540_000_000, number: 35)))
        service.drainQueuesForTesting()
        #expect(flipper.closedWindows.isEmpty && flipper.closedSpaces == ["0,0:Desktop 2"])

        // 4. Space close disabled + window close enabled: space passes through, window closes
        flipper.clear()
        settings.rightClickCloseInExpose = true
        settings.rightClickCloseSpaceInExpose = false
        #expect(
            service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 820, y: 80, timestamp: t + 900_000_000, number: 36)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseDown,
                event: makeMouseEvent(.rightMouseDown, x: 200, y: 320, timestamp: t + 920_000_000, number: 37)))
        #expect(
            !service.dispatchPrimaryEventForTesting(
                type: .rightMouseUp,
                event: makeMouseEvent(.rightMouseUp, x: 200, y: 320, timestamp: t + 940_000_000, number: 37)))
        service.drainQueuesForTesting()
        #expect(flipper.closedSpaces.isEmpty && flipper.closedWindows.map(\.1) == [501])
    }

    @Test("Tap worker thread lifecycle, concurrent starts, single-layer fallback, and interruption recovery")
    @MainActor
    func tapWorkerThreadLifecycle() {
        let (settings, defaults, suite) = makeSettings()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tapPort = MockEventTapPort()
        let service = DockEventTapService(
            settings: settings,
            inspector: FakeEventInspector(),
            flipper: FakeEventFlipper(),
            eventTapPort: tapPort,
            workspacePort: StubWorkspacePort()
        )
        defer { service.stop() }

        func stopped() -> Bool {
            eventually { tapPort.workerCount == 0 } && !service.isRunning && !service.hasHealthTimerForTesting
                && tapPort.activeCount == 0
        }

        // 1. Missing drag tap leaves no click interceptor
        tapPort.acceptsDrag = false
        #expect(!service.start() && !service.isRunning && tapPort.activeCount == 0)
        tapPort.acceptsDrag = true
        service.stop()
        #expect(stopped())

        // 2. Single-layer fallback when either HID or Session is rejected
        for layer in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            for rejectOnlyDrag in [false, true] {
                tapPort.refusedLayer = rejectOnlyDrag ? nil : layer
                tapPort.refusedDragLayer = rejectOnlyDrag ? layer : nil
                let started = service.start()
                #expect(started && tapPort.activeCount == 1)
                if started {
                    service.performOnTapThreadForTesting {
                        let info = service.primaryTapInfoForTesting()
                        #expect(info?.location != layer && info?.valid == true && info?.hasSession == false)
                    }
                }
                service.stop()
                #expect(stopped())
            }
        }
        tapPort.refusedLayer = nil
        tapPort.refusedDragLayer = nil

        // 3. 16 concurrent starts share one worker thread and one activation pair
        let before = tapPort.activationCount
        let group = DispatchGroup()
        let successCount = OSAllocatedUnfairLock(initialState: 0)
        for _ in 0..<16 {
            DispatchQueue.global().async(group: group) {
                if service.start() {
                    successCount.withLock { $0 += 1 }
                }
            }
        }
        #expect(group.wait(timeout: .now() + 3) == .success)
        #expect(successCount.withLock { $0 } == 16)
        #expect(tapPort.activationCount == before + 2 && tapPort.workerCount == 1 && service.hasHealthTimerForTesting)

        // 4. Pause & resume reuses the single worker thread
        for _ in 0..<10 {
            service.setPaused(true)
            service.performOnTapThreadForTesting {}
            #expect(!service.hasHealthTimerForTesting && tapPort.activeCount == 0)
            #expect(service.start())
            service.performOnTapThreadForTesting {
                if let ports = service.tapPortsForTesting() {
                    tapPort.enableTap(ports.primaryClick, enable: false)
                }
            }
            service.ensureHealthy()
            #expect(service.hasHealthTimerForTesting)
            service.performOnTapThreadForTesting {}
            #expect(tapPort.activeCount == 2)
        }
        #expect(tapPort.workerCount == 1 && service.isRunning)

        // 5. Tap interruption recovery & dual-layer failure stops service cleanly
        service.performOnTapThreadForTesting {
            guard let ports = service.tapPortsForTesting(), let session = ports.sessionClick else {
                Issue.record("Expected both primary and session taps")
                return
            }
            guard let ev = CGEvent(source: nil) else {
                Issue.record("Unable to create CGEvent")
                return
            }
            service.seedPendingClickForTesting(
                PendingDockClick(downLocation: .zero, downTime: 0, pid: 1, intent: .restoreFrontMinimized))
            service.setDragTrackingForTesting(true)
            tapPort.enableTap(session, enable: false)
            _ = service.dispatchPrimaryEventForTesting(type: .tapDisabledByUserInput, event: ev, fallback: true)
            #expect(service.hasPendingClickForTesting().hasPending && tapPort.activeCount == 4)

            tapPort.acceptsEnable = false
            tapPort.enableTap(ports.primaryClick, enable: false)
            for _ in 0..<10 {
                _ = service.dispatchPrimaryEventForTesting(type: .tapDisabledByTimeout, event: ev)
            }
            #expect(service.isRunning && tapPort.activeCount == 1)

            tapPort.enableTap(session, enable: false)
            for _ in 0..<10 {
                _ = service.dispatchPrimaryEventForTesting(type: .tapDisabledByTimeout, event: ev, fallback: true)
            }
            #expect(!service.isRunning && tapPort.activeCount == 0)
            tapPort.acceptsEnable = true
        }

        // 6. Cancellation of pending start via pause/stop exits cleanly
        service.stop()
        #expect(stopped())
        for pause in [true, false] {
            let gate = tapPort.delayNextWorker()
            let cancelled = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                if !service.start() { cancelled.signal() }
            }
            #expect(gate.entered.wait(timeout: .now() + 2) == .success)
            if pause { service.setPaused(true) } else { service.stop() }
            #expect(cancelled.wait(timeout: .now() + 1) == .success)
            gate.resume.signal()
            #expect(stopped())
        }
    }
}
