import CoreGraphics
import Foundation

// MARK: - Tap Lifecycle, Threading, Health Check, and Event Dispatch

extension DockEventTapService {
    /// Starts or resumes the dedicated event-tap thread and installs HID/Session taps.
    @discardableResult
    public func start() -> Bool {
        let initialGeneration = lifecycleLock.withLock(\.tapGeneration)
        guard settings.configSnapshot().isEnabled, eventTapPort.isAccessibilityTrusted() else {
            pause(ifCurrent: initialGeneration)
            return false
        }

        enum StartAction {
            case alreadyActive
            case aborted
            case wait(DispatchGroup, UInt64)
        }

        let action: StartAction = lifecycleLock.withLock { state in
            if state.isPausedState && initialGeneration != state.tapGeneration {
                return .aborted
            }
            if state.tapActive {
                return .alreadyActive
            }
            if let existing = state.pendingStart {
                return .wait(existing, state.tapGeneration)
            }
            guard state.tapThread == nil || state.tapRunLoop != nil else {
                return .aborted
            }
            state.isPausedState = false
            state.tapGeneration &+= 1
            let ready = DispatchGroup()
            ready.enter()
            state.pendingStart = ready
            if let loop = state.tapRunLoop {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    self?.completeStart(on: loop, request: ready)
                }
                CFRunLoopWakeUp(loop)
            } else {
                startTapThreadLocked(&state, request: ready)
            }
            return .wait(ready, state.tapGeneration)
        }

        switch action {
        case .aborted:
            return false
        case .alreadyActive:
            ensureHealthy()
            return true
        case .wait(let ready, let generation):
            let timedOut = ready.wait(timeout: .now() + 1.5) == .timedOut
            return lifecycleLock.withLock { state in
                if timedOut, state.pendingStart === ready {
                    invalidateSessionLocked(&state)
                    _ = stopTapThreadLocked(&state)
                }
                return state.tapGeneration == generation && state.tapActive
            }
        }
    }

    /// Pauses or resumes event tap interception while keeping the worker thread ready.
    public func setPaused(_ paused: Bool) {
        if paused {
            pause()
        } else {
            _ = start()
        }
    }

    @discardableResult
    internal func pause(ifCurrent generation: UInt64? = nil) -> UInt64? {
        let pausedGeneration: UInt64? = lifecycleLock.withLock { state in
            guard !state.isPausedState, generation == nil || generation == state.tapGeneration else {
                return nil
            }
            state.isPausedState = true
            invalidateSessionLocked(&state)
            let gen = state.tapGeneration
            if let runLoop = state.tapRunLoop {
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    guard let self, self.currentTapRunLoop() === runLoop, self.isPaused() else { return }
                    self.primaryTaps?.pause()
                    self.sessionTaps?.pause()
                    self.hidClicks = DockClickHistory()
                }
                CFRunLoopWakeUp(runLoop)
            }
            return gen
        }
        guard let pausedGeneration else { return nil }
        cancelPendingActions()
        return pausedGeneration
    }

    /// Schedules an asynchronous health check, optionally forcing a full tap reinstall.
    public func ensureHealthy(forceReinstall: Bool = false) {
        guard let generation = activeGeneration() else { return }
        healthQueue.async { [weak self] in
            autoreleasepool {
                self?.performHealthCheckOnHealthQueue(generation: generation, forceReinstall: forceReinstall)
            }
        }
    }

    /// Stops all event taps, cancels pending actions, and tears down the worker thread.
    public func stop() {
        let stopped: DispatchSemaphore? = lifecycleLock.withLock { state in
            state.isPausedState = true
            invalidateSessionLocked(&state)
            return stopTapThreadLocked(&state)
        }
        cancelPendingActions()
        _ = stopped?.wait(timeout: .now() + 1.0)
    }

    // MARK: - Dedicated Tap Thread

    private func startTapThreadLocked(_ state: inout LifecycleState, request: DispatchGroup) {
        let port = eventTapPort
        let thread = Thread { [weak self] in
            autoreleasepool {
                port.workerThreadWillEnter()
                defer { port.workerThreadDidExit() }
                guard let loop = CFRunLoopGetCurrent() else { return }
                guard self?.publishTapLoop(loop, request: request) == true else { return }
                let timer = CFRunLoopTimerCreateWithHandler(
                    kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 60 * 60 * 24 * 365 * 10, 0, 0, 0
                ) { _ in }
                if let timer { CFRunLoopAddTimer(loop, timer, .commonModes) }
                self?.completeStart(on: loop, request: request)
                CFRunLoopRun()
                if let timer { CFRunLoopTimerInvalidate(timer) }
            }
        }
        thread.name = "com.dockflip.event-tap"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 256 * 1024
        state.tapThread = thread
        thread.start()
    }

    private func publishTapLoop(_ loop: CFRunLoop, request: DispatchGroup) -> Bool {
        let boxed = SendableRunLoop(rawValue: loop)
        return lifecycleLock.withLock { state in
            guard state.pendingStart === request, state.tapThread === Thread.current else { return false }
            state.tapRunLoop = boxed.rawValue
            return true
        }
    }

    private func completeStart(on loop: CFRunLoop, request: DispatchGroup) {
        guard lifecycleLock.withLock({ $0.pendingStart === request }) else { return }
        setDragTracking(false)
        hidClicks = DockClickHistory()
        let active = activateTaps(on: loop)
        lifecycleLock.withLock { state in
            guard state.pendingStart === request else { return }
            if active {
                state.tapActive = true
                state.pendingStart = nil
                startHealthTimer(generation: state.tapGeneration)
                request.leave()
            } else {
                invalidateSessionLocked(&state)
                _ = stopTapThreadLocked(&state)
            }
        }
        let config = settings.configSnapshot()
        if active, config.rightClickCloseInExpose || config.rightClickCloseSpaceInExpose {
            exposeCloseQueue.async { [weak self] in
                autoreleasepool {
                    self?.exposeInspector.warmUpHostCache()
                }
            }
        }
    }

    private func invalidateSessionLocked(_ state: inout LifecycleState) {
        state.tapGeneration &+= 1
        state.tapActive = false
        if state.pendingStart != nil, state.tapRunLoop == nil { state.tapThread = nil }
        state.pendingStart?.leave()
        state.pendingStart = nil
        stopHealthTimer()
    }

    private func stopTapThreadLocked(_ state: inout LifecycleState) -> DispatchSemaphore? {
        guard let loop = state.tapRunLoop else { return nil }
        state.tapRunLoop = nil
        let isSameThread = Thread.current === state.tapThread
        let stopped = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.teardownTaps(on: loop)
            CFRunLoopStop(loop)
            if let self {
                self.lifecycleLock.withLock { $0.tapThread = nil }
            }
            stopped.signal()
        }
        CFRunLoopWakeUp(loop)
        return isSameThread ? nil : stopped
    }

    internal func currentTapRunLoop() -> CFRunLoop? {
        lifecycleLock.withLock { $0.tapRunLoop.map(SendableRunLoop.init) }?.rawValue
    }

    internal func activeGeneration() -> UInt64? {
        lifecycleLock.withLock { $0.tapActive ? $0.tapGeneration : nil }
    }

    internal func isPaused() -> Bool {
        lifecycleLock.withLock(\.isPausedState)
    }

    // MARK: - Tap Installation & Teardown

    private func activateTaps(on runLoop: CFRunLoop, forceReinstall: Bool = false) -> Bool {
        guard settings.configSnapshot().isEnabled, !isPaused() else { return false }
        guard !forceReinstall, let primaryTaps, primaryTaps.valid, sessionTaps?.valid != false else {
            return installTaps(on: runLoop)
        }
        func restore(_ taps: MouseTaps) -> Bool {
            if !eventTapPort.isTapEnabled(taps.click) {
                interruptPress(on: taps)
                eventTapPort.enableTap(taps.click, enable: true)
                guard eventTapPort.isTapEnabled(taps.click) else { return false }
            }
            taps.recoveryFailed = false
            return true
        }
        let primaryActive = restore(primaryTaps)
        let sessionActive = sessionTaps.map(restore) ?? false
        return primaryActive || sessionActive || installTaps(on: runLoop)
    }

    private func installTaps(on runLoop: CFRunLoop) -> Bool {
        teardownTaps(on: runLoop)

        let clickMask =
            (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.leftMouseUp.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseUp.rawValue)
        let dragMask = CGEventMask(1) << CGEventType.leftMouseDragged.rawValue

        let callback: CGEventTapCallBack = { proxy, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let ctx = Unmanaged<TapCallbackContext>.fromOpaque(info).takeUnretainedValue()
            guard let service = ctx.resolve() else { return Unmanaged.passUnretained(event) }
            if ctx.isDrag {
                return service.handleDragTrackEvent(type: type, event: event, proxy: proxy, fallback: ctx.isFallback)
            }
            return service.handlePrimaryMouseEvent(type: type, event: event, proxy: proxy, fallback: ctx.isFallback)
        }

        func install(_ location: CGEventTapLocation, fallback: Bool = false) -> MouseTaps? {
            let clickContext = TapCallbackContext(service: self, isFallback: fallback, isDrag: false)
            let clickPtr = Unmanaged.passRetained(clickContext).toOpaque()
            guard
                let click = eventTapPort.createTap(
                    tap: location, place: .headInsertEventTap, options: .defaultTap,
                    eventsOfInterest: clickMask, callback: callback, userInfo: clickPtr
                )
            else {
                clickContext.invalidate()
                Unmanaged<TapCallbackContext>.fromOpaque(clickPtr).release()
                return nil
            }

            let dragContext = TapCallbackContext(service: self, isFallback: fallback, isDrag: true)
            let dragPtr = Unmanaged.passRetained(dragContext).toOpaque()
            guard
                let drag = eventTapPort.createTap(
                    tap: location, place: .headInsertEventTap, options: .defaultTap,
                    eventsOfInterest: dragMask, callback: callback, userInfo: dragPtr
                )
            else {
                eventTapPort.enableTap(click, enable: false)
                clickContext.invalidate()
                dragContext.invalidate()
                CFMachPortInvalidate(click)
                Unmanaged<TapCallbackContext>.fromOpaque(clickPtr).release()
                Unmanaged<TapCallbackContext>.fromOpaque(dragPtr).release()
                return nil
            }

            guard let clickSource = CFMachPortCreateRunLoopSource(nil, click, 0),
                let dragSource = CFMachPortCreateRunLoopSource(nil, drag, 0)
            else {
                eventTapPort.enableTap(click, enable: false)
                eventTapPort.enableTap(drag, enable: false)
                clickContext.invalidate()
                dragContext.invalidate()
                CFMachPortInvalidate(click)
                CFMachPortInvalidate(drag)
                Unmanaged<TapCallbackContext>.fromOpaque(clickPtr).release()
                Unmanaged<TapCallbackContext>.fromOpaque(dragPtr).release()
                return nil
            }

            let taps = MouseTaps(
                location: location, click: click, drag: drag,
                clickSource: clickSource, dragSource: dragSource,
                clickContext: clickContext, dragContext: dragContext,
                clickContextPointer: clickPtr, dragContextPointer: dragPtr,
                port: eventTapPort
            )
            eventTapPort.enableTap(drag, enable: false)
            CFRunLoopAddSource(runLoop, dragSource, .commonModes)
            CFRunLoopAddSource(runLoop, clickSource, .commonModes)

            let enabled = settings.configSnapshot().isEnabled && !isPaused() && currentTapRunLoop() === runLoop
            eventTapPort.enableTap(click, enable: enabled)
            guard enabled, eventTapPort.isTapEnabled(click) else {
                taps.remove(from: runLoop)
                return nil
            }
            return taps
        }

        if let hid = install(.cghidEventTap) {
            primaryTaps = hid
            sessionTaps = install(.cgSessionEventTap, fallback: true)
        } else {
            primaryTaps = install(.cgSessionEventTap)
        }
        if primaryTaps == nil {
            Log.tap.warning("Failed to install CGEventTap on both HID and Session layers")
        }
        return primaryTaps != nil
    }

    private func teardownTaps(on runLoop: CFRunLoop) {
        interruptPress()
        primaryTaps?.remove(from: runLoop)
        sessionTaps?.remove(from: runLoop)
        primaryTaps = nil
        sessionTaps = nil
        hidClicks = DockClickHistory()
    }

    // MARK: - Low-Frequency Health Check & Self-Healing

    private func startHealthTimer(generation: UInt64) {
        healthQueue.async { [weak self] in
            guard let self, self.activeGeneration() == generation else { return }
            self.lastHealthCheckTimestamp = -.infinity
            self.healthTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.healthQueue)
            timer.schedule(
                deadline: .now() + self.healthTimerIntervalSeconds,
                repeating: self.healthTimerIntervalSeconds,
                leeway: .seconds(30)
            )
            timer.setEventHandler { [weak self] in
                autoreleasepool {
                    self?.performHealthCheckOnHealthQueue(generation: generation, forceReinstall: false)
                }
            }
            self.healthTimer = timer
            timer.resume()
        }
    }

    private func stopHealthTimer() {
        healthQueue.async { [weak self] in
            self?.healthTimer?.cancel()
            self?.healthTimer = nil
        }
    }

    private func updateTapHealth(_ active: Bool, generation: UInt64) {
        let changed: Bool = lifecycleLock.withLock { state in
            guard generation == state.tapGeneration, state.tapActive != active else { return false }
            state.tapActive = active
            if !active { stopHealthTimer() }
            return true
        }
        guard changed else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lifecycleLock.withLock({ $0.tapGeneration == generation }) else { return }
            self.onHealthChanged?(self.isRunning)
        }
    }

    private func performHealthCheckOnHealthQueue(generation: UInt64, forceReinstall: Bool) {
        guard settings.configSnapshot().isEnabled, activeGeneration() == generation,
            let runLoop = currentTapRunLoop()
        else { return }
        let now = MonotonicClock.uptimeSeconds()
        if !forceReinstall && now - lastHealthCheckTimestamp < minHealthCheckInterval { return }
        lastHealthCheckTimestamp = now

        guard eventTapPort.isAccessibilityTrusted() else {
            guard let pausedGeneration = pause(ifCurrent: generation) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lifecycleLock.withLock({ $0.tapGeneration == pausedGeneration }) else { return }
                self.onAccessibilityRevoked?()
            }
            return
        }
        verifyTaps(on: runLoop, generation: generation, forceReinstall: forceReinstall)
    }

    internal func verifyTapsAfterRestore() {
        guard let generation = activeGeneration(), let runLoop = currentTapRunLoop() else { return }
        verifyTaps(on: runLoop, generation: generation, forceReinstall: false)
    }

    private func verifyTaps(on runLoop: CFRunLoop, generation: UInt64, forceReinstall: Bool) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self, self.activeGeneration() == generation else { return }
            let active = self.activateTaps(on: runLoop, forceReinstall: forceReinstall)
            self.updateTapHealth(active, generation: generation)
            let hasPending = self.stateLock.withLock { $0.pendingClick != nil }
            if !hasPending { self.setDragTracking(false) }
        }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: - Event Tap Callbacks & Drag Tracking

    internal func interruptPress() {
        let stalePrefetches: PendingPrefetches = stateLock.withLock { state in
            state.swallowedMouseDown = nil
            var stale = PendingPrefetches()
            if state.pendingClick != nil {
                if state.recentRestore?.minimizeGeneration != nil { state.recentRestore = nil }
                stale = state.clearPendingGesture()
            }
            state.swallowedExposeRightDown = nil
            return stale
        }
        stalePrefetches.cancelAll()
    }

    private func interruptPress(on taps: MouseTaps) {
        let tapLocation = taps.location
        if stateLock.withLock({ $0.pressEvent.location == tapLocation }) {
            interruptPress()
            setDragTracking(false)
        } else {
            stateLock.withLock { state in
                if state.swallowedExposeRightDown?.tapLocation == tapLocation {
                    state.swallowedExposeRightDown = nil
                }
            }
        }
    }

    private func recoverClickTap(fallback: Bool) {
        guard let taps = fallback ? sessionTaps : primaryTaps else {
            interruptPress()
            return
        }
        guard !eventTapPort.isTapEnabled(taps.click), !taps.recoveryFailed,
            let generation = activeGeneration(), settings.configSnapshot().isEnabled
        else { return }
        interruptPress(on: taps)
        if taps.throttle.shouldAllowRestart(at: MonotonicClock.uptimeSeconds()) {
            eventTapPort.enableTap(taps.click, enable: true)
            if eventTapPort.isTapEnabled(taps.click) { return }
        }
        taps.recoveryFailed = true
        if let other = fallback ? primaryTaps : sessionTaps, eventTapPort.isTapEnabled(other.click) { return }
        updateTapHealth(false, generation: generation)
    }

    @discardableResult
    internal func setDragTracking(_ enabled: Bool) -> Bool {
        guard enabled else {
            primaryTaps?.setDrag(false)
            sessionTaps?.setDrag(false)
            return true
        }
        guard let primaryTaps else { return true }
        let origin = stateLock.withLock { $0.pressEvent.location }
        primaryTaps.setDrag(true)
        sessionTaps?.setDrag(true)
        let owner = primaryTaps.location == origin ? primaryTaps : sessionTaps
        if owner?.trackingDrag != true {
            setDragTracking(false)
            interruptPress()
            return false
        }
        return true
    }

    package func handlePrimaryMouseEvent(
        type: CGEventType,
        event: CGEvent,
        proxy: CGEventTapProxy? = nil,
        fallback: Bool = false
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recoverClickTap(fallback: fallback)
            return Unmanaged.passUnretained(event)
        }
        let isLeft = (type == .leftMouseDown || type == .leftMouseUp)
        let isRight = (type == .rightMouseDown || type == .rightMouseUp)
        guard isLeft || isRight else { return Unmanaged.passUnretained(event) }

        let tag = event.getIntegerValueField(.eventSourceUserData)
        if tag == Self.syntheticEventMagicTag { return Unmanaged.passUnretained(event) }
        if type == .leftMouseDown, tag >> 32 == Self.longPressPrefix {
            return acceptLongPress(event, tag: tag)
        }

        if fallback, let swallowed = hidClicks.takeCopy(type, event: event) {
            return swallowed ? nil : Unmanaged.passUnretained(event)
        }
        let location = fallback ? CGEventTapLocation.cgSessionEventTap : (primaryTaps?.location ?? .cghidEventTap)
        let result: Unmanaged<CGEvent>?
        if isLeft {
            result =
                type == .leftMouseDown
                ? handleLeftMouseDownEvent(event, from: location)
                : handleLeftMouseUpEvent(event, proxy: proxy)
        } else {
            result =
                type == .rightMouseDown
                ? handleRightMouseDownEvent(event, from: location)
                : handleRightMouseUpEvent(event)
        }
        if location == .cghidEventTap {
            hidClicks.record(type, event: event, swallowed: result == nil)
        }
        return result
    }

    package func handleDragTrackEvent(
        type: CGEventType,
        event: CGEvent,
        proxy: CGEventTapProxy? = nil,
        fallback: Bool = false
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard let taps = fallback ? sessionTaps : primaryTaps,
                taps.trackingDrag, !eventTapPort.isTapEnabled(taps.drag)
            else {
                return Unmanaged.passUnretained(event)
            }
            taps.trackingDrag = false
            if isRunning && stateLock.withLock({ $0.pendingClick != nil }) { setDragTracking(true) }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMagicTag {
            return Unmanaged.passUnretained(event)
        }
        guard type == .leftMouseDragged else { return Unmanaged.passUnretained(event) }

        return processDragEvent(event, proxy: proxy)
    }

    // MARK: - Package Test Hooks (Zero Source Patching)

    package var hasHealthTimerForTesting: Bool {
        healthQueue.sync { healthTimer != nil }
    }

    package var isActivatingForTesting: Bool {
        lifecycleLock.withLock { $0.pendingStart != nil }
    }

    package var hasLongPressTimerForTesting: Bool {
        stateLock.withLock { $0.longPressTimer != nil }
    }

    package func drainQueuesForTesting() {
        actionQueue.sync {}
        exposeCloseQueue.sync(flags: .barrier) {}
    }

    package func enqueueActionBarrierForTesting(_ body: @escaping @Sendable () -> Void) {
        actionQueue.async(execute: body)
    }

    package func enqueueHealthBarrierForTesting(_ body: @escaping @Sendable () -> Void) {
        healthQueue.async(execute: body)
    }

    package func performOnTapThreadForTesting(_ task: @escaping @Sendable () -> Void) {
        guard let loop = currentTapRunLoop() else { return }
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            task()
            done.signal()
        }
        CFRunLoopWakeUp(loop)
        _ = done.wait(timeout: .now() + 2)
    }

    package func primaryTapInfoForTesting() -> (
        location: CGEventTapLocation, valid: Bool, hasSession: Bool, primaryDrag: Bool, sessionDrag: Bool
    )? {
        guard let primaryTaps else { return nil }
        return (
            primaryTaps.location,
            primaryTaps.valid,
            sessionTaps != nil,
            primaryTaps.trackingDrag,
            sessionTaps?.trackingDrag ?? false
        )
    }

    package func tapPortsForTesting() -> (primaryClick: CFMachPort, primaryDrag: CFMachPort, sessionClick: CFMachPort?)?
    {
        guard let primaryTaps else { return nil }
        return (primaryTaps.click, primaryTaps.drag, sessionTaps?.click)
    }

    package func seedPendingClickForTesting(_ pending: PendingDockClick?, swallowedDown: CGEvent? = nil) {
        let boxedDown = swallowedDown.map(SendableCGEvent.init)
        stateLock.withLock { state in
            state.pendingClick = pending
            state.swallowedMouseDown = boxedDown?.rawValue
        }
    }

    package func hasPendingClickForTesting() -> (hasPending: Bool, hasSwallowed: Bool) {
        stateLock.withLock { ($0.pendingClick != nil, $0.swallowedMouseDown != nil) }
    }

    package func triggerLongPressNowForTesting() {
        let generation: UInt64 = stateLock.withLock { state in
            state.longPressTimer?.cancel()
            return state.flipGeneration
        }
        releaseLongPress(generation: generation)
    }

    package func dispatchPrimaryEventForTesting(
        type: CGEventType,
        event: CGEvent,
        fallback: Bool = false
    ) -> Bool {
        handlePrimaryMouseEvent(type: type, event: event, proxy: nil, fallback: fallback) != nil
    }

    package func dispatchDragEventForTesting(
        type: CGEventType,
        event: CGEvent,
        fallback: Bool = false
    ) -> Bool {
        handleDragTrackEvent(type: type, event: event, proxy: nil, fallback: fallback) != nil
    }

    package func setDragTrackingForTesting(_ enabled: Bool) {
        setDragTracking(enabled)
    }

    package func verifyTapsAfterRestoreForTesting() {
        verifyTapsAfterRestore()
    }
}
