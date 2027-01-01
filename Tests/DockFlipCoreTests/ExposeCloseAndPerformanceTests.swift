import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import Testing
import os

@testable import DockFlipCore

private typealias MallocLoggerFn =
    @convention(c) (
        UInt32, UInt, UInt, UInt, UInt, UInt32
    ) -> Void

private struct ThreadAllocState {
    var active: Int32 = 0
    var count: Int64 = 0
    var targetThreadBits: UInt = 0
    var prev: MallocLoggerFn?
}

private struct AllocStateStorage: @unchecked Sendable {
    let ptr: UnsafeMutablePointer<ThreadAllocState>
}

private let allocStateLock = OSAllocatedUnfairLock(initialState: ())
// Immutable raw-pointer storage avoids Swift debug exclusivity checks (`swift_beginAccess`)
// inside the process-wide `malloc_logger` hook when other test threads allocate concurrently.
private let globalAllocStorage: AllocStateStorage = {
    let ptr = UnsafeMutablePointer<ThreadAllocState>.allocate(capacity: 1)
    ptr.initialize(to: ThreadAllocState())
    return AllocStateStorage(ptr: ptr)
}()

private let countingMallocLogger: MallocLoggerFn = { typeFlags, a1, a2, a3, res, frames in
    let state = globalAllocStorage.ptr
    if let prev = state.pointee.prev { prev(typeFlags, a1, a2, a3, res, frames) }
    if state.pointee.active != 0 && (typeFlags & 2) != 0,
        UInt(bitPattern: pthread_self()) == state.pointee.targetThreadBits
    {
        state.pointee.count &+= 1
    }
}

private func countThreadHeapAllocations(_ body: () -> Void) -> UInt64? {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    let loggerPtr = sym.assumingMemoryBound(to: MallocLoggerFn?.self)
    let state = globalAllocStorage.ptr
    allocStateLock.lock()
    defer { allocStateLock.unlock() }
    state.pointee.targetThreadBits = UInt(bitPattern: pthread_self())
    state.pointee.count = 0
    let previous = loggerPtr.pointee
    state.pointee.prev = previous
    OSMemoryBarrier()
    state.pointee.active = 1
    OSMemoryBarrier()
    loggerPtr.pointee = countingMallocLogger
    body()
    state.pointee.active = 0
    OSMemoryBarrier()
    loggerPtr.pointee = previous
    OSMemoryBarrier()
    return UInt64(max(0, state.pointee.count))
}

private final class RecordingExposeCloser: ExposeWindowClosing, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [(pid: pid_t, windowID: CGWindowID)]())

    var calls: [(pid: pid_t, windowID: CGWindowID)] {
        lock.withLock { $0 }
    }

    func closeWindow(pid: pid_t, windowID: CGWindowID, shouldContinue: () -> Bool) -> Bool {
        guard shouldContinue() else { return false }
        lock.withLock { $0.append((pid: pid, windowID: windowID)) }
        return true
    }
}

private final class SpaceActionStubAXPort: AXSystemPort, @unchecked Sendable {
    var result: AXError = .success
    private let recorded = OSAllocatedUnfairLock(initialState: [(action: String, timeout: Float)]())
    private let lastTimeout = OSAllocatedUnfairLock(initialState: Float(0))

    var actions: [(action: String, timeout: Float)] { recorded.withLock { $0 } }

    func copyElementAtPosition(_ application: AXUIElement, x: Float, y: Float) -> (AXError, AXUIElement?) {
        (.cannotComplete, nil)
    }
    func copyAttributeValue(_ element: AXUIElement, attribute: CFString) -> (AXError, CFTypeRef?) {
        (.attributeUnsupported, nil)
    }
    func copyMultipleAttributeValues(_ element: AXUIElement, attributes: CFArray) -> (AXError, CFArray?) {
        (.attributeUnsupported, nil)
    }
    func setAttributeValue(_ element: AXUIElement, attribute: CFString, value: CFTypeRef) -> AXError {
        .attributeUnsupported
    }
    func performAction(_ element: AXUIElement, action: CFString) -> AXError {
        let name = action as String
        let timeout = lastTimeout.withLock { $0 }
        recorded.withLock { $0.append((name, timeout)) }
        return result
    }
    func setMessagingTimeout(_ element: AXUIElement, seconds: Float) -> AXError {
        lastTimeout.withLock { $0 = seconds }
        return .success
    }
    func copyWindowList(options: CGWindowListOption, relativeToWindow: CGWindowID) -> [NSDictionary]? { nil }
}

@Suite("Exposé Close, Flipper Boundaries & Hot-Path Performance")
struct ExposeCloseAndPerformanceTests {
    @Test("ExposeCloseGesture cooldown rules and ExposeWindowClosing contract")
    func exposeCloseRulesAndContract() {
        #expect(ExposeCloseGesture.sameWindowCooldownSeconds == 0.25)
        #expect(ExposeCloseGesture.shouldAllowClose(now: 10.0, lastCloseTime: nil))
        #expect(!ExposeCloseGesture.shouldAllowClose(now: 10.10, lastCloseTime: 10.0))
        #expect(!ExposeCloseGesture.shouldAllowClose(now: 10.249, lastCloseTime: 10.0))
        #expect(ExposeCloseGesture.shouldAllowClose(now: 10.25, lastCloseTime: 10.0))
        #expect(ExposeCloseGesture.shouldAllowClose(now: 11.0, lastCloseTime: 10.0))
        #expect(!ExposeCloseGesture.shouldAllowClose(now: 9.95, lastCloseTime: 10.0))

        let closer = RecordingExposeCloser()
        let asProtocol: any ExposeWindowClosing = closer
        #expect(asProtocol.closeWindow(pid: 42, windowID: 99, shouldContinue: { true }))
        #expect(closer.calls.count == 1 && closer.calls[0].pid == 42 && closer.calls[0].windowID == 99)
        #expect(!asProtocol.closeWindow(pid: 42, windowID: 101, shouldContinue: { false }))
        #expect(closer.calls.count == 1)

        let flipper = SystemAppFlipper()
        #expect((flipper as Any) is ExposeWindowClosing)
        #expect(!flipper.closeWindow(pid: 99999, windowID: 1234, shouldContinue: { false }))
        #expect(!flipper.closeWindow(pid: 0, windowID: 0, shouldContinue: { true }))
        #expect(!flipper.closeWindow(pid: 99999, windowID: 0, shouldContinue: { true }))
        #expect(!flipper.closeWindow(pid: 0, windowID: 1234, shouldContinue: { true }))
        #expect(!flipper.closeSpace(ExposeSpaceTarget(spaceKey: "0,0:Desktop 2"), shouldContinue: { true }))
        #expect(!flipper.closeSpace(ExposeSpaceTarget(spaceKey: "0,0:Desktop 2"), shouldContinue: { false }))

        let axStub = SpaceActionStubAXPort()
        let closerWithStub = ExposeWindowCloser(axPort: axStub)
        let spaceHandle = AXUIElementCreateApplication(getpid())
        let spaceTarget = ExposeSpaceTarget(spaceKey: "0,0:Desktop 2", element: spaceHandle)
        #expect(!closerWithStub.closeSpace(spaceTarget, shouldContinue: { false }))
        #expect(axStub.actions.isEmpty)
        #expect(closerWithStub.closeSpace(spaceTarget, shouldContinue: { true }))
        #expect(axStub.actions.count == 1)
        #expect(axStub.actions[0].action == ExposeWindowCloser.removeDesktopAction)
        #expect(axStub.actions[0].timeout == 0.25)
        axStub.result = .actionUnsupported
        #expect(!closerWithStub.closeSpace(spaceTarget, shouldContinue: { true }))

        let warmUpChecks = OSAllocatedUnfairLock(initialState: 0)
        flipper.warmUpCloseTargets(
            [],
            shouldContinue: {
                warmUpChecks.withLock { $0 += 1 }
                return true
            })
        #expect(warmUpChecks.withLock { $0 } == 0)
        flipper.warmUpCloseTargets(
            [ExposeWindowTarget(windowID: 1234, ownerPID: 99999)],
            shouldContinue: {
                warmUpChecks.withLock { $0 += 1 }
                return false
            })
        #expect(warmUpChecks.withLock { $0 } == 1)
    }

    @Test("SystemAppFlipper self-process and cancellation safety")
    func systemAppFlipperBoundaries() {
        let flipper = SystemAppFlipper()
        let selfPID = ProcessInfo.processInfo.processIdentifier
        #expect((flipper as Any) is BounceRecoverableAppFlipping)
        #expect((flipper as Any) is MinimizedWindowRestoring)
        #expect(!flipper.recoverIfBounced(receipt: FlipReceipt(pid: selfPID, appliedAction: .minimize)))
        #expect(
            flipper.prefetchMinimizableWindows(
                pid: selfPID, scope: .allWindows, currentSpaceOnly: true, shouldContinue: { true }) == nil)
        #expect(
            flipper.prefetchMinimizableWindows(
                pid: 99999, scope: .allWindows, currentSpaceOnly: true, shouldContinue: { false }) == nil)
        #expect(
            flipper.prefetchMinimizedWindowsForRestore(pid: selfPID, currentSpaceOnly: true, shouldContinue: { true })?
                .isEmpty ?? true)
        #expect(
            flipper.prefetchMinimizedWindowsForRestore(pid: 99999, currentSpaceOnly: true, shouldContinue: { false })
                == nil)
        #expect(flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: selfPID, shouldContinue: { true }) == nil)
        #expect(flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: 99999, shouldContinue: { false }) == nil)
        #expect(
            !flipper.restoreOtherSpaceMRUMinimizedWindows(pid: 99999, prefetched: nil, shouldContinue: { false })
                .restoredAny)
        #expect(
            !flipper.restoreMinimizedWindowsDetailed(
                pid: selfPID, prefetchedWindows: nil, restoreAll: true, currentSpaceOnly: true,
                shouldContinue: { false }
            ).restoredAny)
        #expect(
            !flipper.restoreMinimizedWindowsDetailed(
                pid: 99999, prefetchedWindows: [], restoreAll: true, currentSpaceOnly: true, shouldContinue: { true }
            ).restoredAny)
        #expect(
            !flipper.restoreMinimizedWindowsDetailed(
                pid: 99999, prefetchedWindows: nil, restoreAll: true, currentSpaceOnly: true, shouldContinue: { false }
            ).restoredAny)
        #expect(
            flipper.flipWithReceipt(
                pid: selfPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { false }) == nil)
        #expect(
            !flipper.recoverIfBounced(receipt: FlipReceipt(pid: 99999, appliedAction: .hide), shouldContinue: { false })
        )
    }

    @Test("TapAutoRestartThrottle, DockEventClock, and 0-heap-allocation hot-path guardrail")
    func throttleClockAndZeroHeapAllocations() {
        var throttle = TapAutoRestartThrottle(windowSeconds: 60, maxRestarts: 3)
        let r1 = throttle.shouldAllowRestart(at: 10)
        let r2 = throttle.shouldAllowRestart(at: 20)
        let r3 = throttle.shouldAllowRestart(at: 30)
        let r4 = throttle.shouldAllowRestart(at: 40)
        let r5 = throttle.shouldAllowRestart(at: 71)
        throttle.reset()
        let r6 = throttle.shouldAllowRestart(at: 72)
        #expect(r1 && r2 && r3 && !r4 && r5 && r6)

        // DockEventClock handles nanosecond and Mach-tick timestamps and zero fallback
        let now = MonotonicClock.uptimeSeconds()
        let nowNs = UInt64(now * 1_000_000_000)
        #expect(abs(DockEventClock.seconds(0, now: now) - now) < 0.001)
        #expect(abs(DockEventClock.seconds(nowNs, now: now) - now) < 0.05)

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

        var t = 100.0
        for _ in 0..<10 {
            _ = DockHitZoneTester.contains(point: CGPoint(x: 500, y: 400), in: zones)
            t += 0.25
            _ = engine.evaluate(event: DockClickEventSnapshot(timestamp: t), clickedApp: clicked, config: config)
        }

        let allocs = countThreadHeapAllocations {
            var i = 0
            while i < 2_000 {
                _ = DockHitZoneTester.contains(point: CGPoint(x: Double(i % 1500), y: 400), in: zones)
                t += 0.25
                _ = engine.evaluate(
                    event: DockClickEventSnapshot(modifiers: ModifierKeyMask(rawValue: 0), clickCount: 1, timestamp: t),
                    clickedApp: clicked,
                    config: config
                )
                i &+= 1
            }
        }
        #expect(allocs != nil, "malloc_logger symbol must be available on macOS to verify 0-heap-allocation guardrail")
        if let allocs {
            #expect(
                allocs == 0, "Pure Dock hot-path (hit-zone + decision) must perform 0 heap allocations, got \(allocs)")
        }
    }
}
