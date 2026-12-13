
// Appended to DockEventTapService.swift in an isolated build. Only local Mach ports are installed.
final class Gate {
    let entered = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)

    func block() {
        entered.signal()
        precondition(resume.wait(timeout: .now() + 5) == .success)
    }
}

enum Workers {
    private static let lock = NSLock()
    private static var live = 0
    private static var nextGate: Gate?
    static var count: Int { lock.withLock { live } }

    static func delayNext() -> Gate {
        let gate = Gate()
        lock.withLock { nextGate = gate }
        return gate
    }

    static func enter() {
        let gate = lock.withLock {
            live += 1
            defer { nextGate = nil }
            return nextGate
        }
        gate?.block()
    }

    static func leave() { lock.withLock { live -= 1 } }
}

extension DockEventTapService {
    var hasHealthTimer: Bool { healthQueue.sync { healthTimer != nil } }

    func holdHealthQueue(_ gate: Gate) { healthQueue.async { gate.block() } }

    func holdTapQueue(_ gate: Gate) {
        let loop = currentTapRunLoop()!
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            self.setDragTracking(true)
            gate.block()
        }
        CFRunLoopWakeUp(loop)
        precondition(gate.entered.wait(timeout: .now() + 2) == .success)
    }

    var activating: Bool { tapLifecycleLock.withLock { pendingStart != nil } }

    func onTapThread(_ task: @escaping () -> Void) {
        guard let loop = currentTapRunLoop() else { fatalError("missing loop") }
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            task()
            done.signal()
        }
        CFRunLoopWakeUp(loop)
        precondition(done.wait(timeout: .now() + 2) == .success)
    }

    func checkAfterRestore() {
        onTapThread { [self] in
            MockTap.acceptsEnable = false
            stateLock.withLock {
                pendingClick = PendingDockClick(
                    downLocation: .zero, downTime: 0, pid: 1, intent: .restoreFrontMinimized)
                swallowedMouseDown = CGEvent(source: nil)
            }
            setDragTracking(true)
            compare(!trackingDrag && pendingClick == nil && swallowedMouseDown == nil,
                    "rejected drag activation hands this press back to the Dock")
            MockTap.acceptsEnable = true
            stateLock.lock()
            pendingClick = PendingDockClick(
                downLocation: .zero, downTime: 0, pid: 1, intent: .restoreFrontMinimized)
            stateLock.unlock()
            setDragTracking(true)
        }
        let baseline = MockTap.activationCount
        verifyTapsAfterRestore()
        onTapThread { [self] in
            compare(pendingClick != nil && trackingDrag && MockTap.activeCount == 2
                    && MockTap.activationCount == baseline, "restore preserves a healthy press and drag tap")
        }
        disableMainWithoutNotification()
        verifyTapsAfterRestore()
        onTapThread { [self] in
            compare(pendingClick == nil && !trackingDrag && MockTap.activeCount == 1
                    && MockTap.activationCount == baseline + 1, "restore recovers silent interruption and drops stale press")
        }
    }

    func checkInterruptions() {
        onTapThread { [self] in
            let main = eventTap!
            let drag = dragTrackTap!
            let event = CGEvent(source: nil)!
            func interruptPrimary() {
                _ = handlePrimaryMouseEvent(type: .tapDisabledByTimeout, event: event)
            }
            func interruptDrag() {
                _ = handleDragTrackEvent(type: .tapDisabledByUserInput, event: event)
            }
            stateLock.lock()
            pendingClick = PendingDockClick(
                downLocation: .zero, downTime: 0, pid: 1, intent: .restoreFrontMinimized)
            stateLock.unlock()
            setDragTracking(true)
            let baseline = MockTap.activationCount
            for _ in 0..<100 {
                interruptPrimary()
                interruptDrag()
            }
            compare(MockTap.activationCount == baseline && MockTap.activeCount == 2,
                    "stale notifications do not cancel a new press or re-enable live taps")
            MockTap.tapEnable(tap: drag, enable: false)
            interruptDrag()
            interruptDrag()
            compare(MockTap.activationCount == baseline + 1 && MockTap.activeCount == 2,
                    "real drag interruption recovers once")
            MockTap.tapEnable(tap: main, enable: false)
            interruptPrimary()
            interruptPrimary()
            interruptDrag()
            compare(MockTap.activationCount == baseline + 2 && MockTap.activeCount == 1 && pendingClick == nil,
                    "primary interruption resets the press and leaves drag off")
            MockTap.acceptsEnable = false
            MockTap.tapEnable(tap: main, enable: false)
            for _ in 0..<100 { interruptPrimary() }
            compare(MockTap.activationCount == baseline + 3 && !isRunning && MockTap.activeCount == 0,
                    "rejected recovery cannot enter a retry loop")
            MockTap.acceptsEnable = true
        }
    }

    func disableMainWithoutNotification() {
        onTapThread { [self] in MockTap.tapEnable(tap: eventTap!, enable: false) }
    }
}
