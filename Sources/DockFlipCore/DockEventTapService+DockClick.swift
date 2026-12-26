import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Dock Left-Click State Machine, Replay, Restore & Flip Coordination

extension DockEventTapService {
    // MARK: - Replay & Long-Press Helpers

    internal func markReplay(_ event: CGEvent, tag: Int64) -> Bool {
        if let source = CGEventSource(stateID: .privateState) {
            source.localEventsSuppressionInterval = 0
            source.userData = tag
            event.setSource(source)
        } else {
            event.setIntegerValueField(.eventSourceUserData, value: tag)
        }
        return event.getIntegerValueField(.eventSourceUserData) == tag
    }

    internal func replay(
        _ event: CGEvent,
        before proxy: CGEventTapProxy? = nil,
        at tapLoc: CGEventTapLocation,
        tag: Int64 = syntheticEventMagicTag
    ) {
        guard markReplay(event, tag: tag) else { return }
        if let proxy {
            eventTapPort.tapPostEvent(event, proxy: proxy)
        } else {
            event.timestamp = MonotonicClock.uptimeNanoseconds()
            eventTapPort.postEvent(event, to: tapLoc)
        }
    }

    internal func scheduleLongPressLocked(_ state: inout ServiceState, generation: UInt64, downTime: TimeInterval) {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if let runLoop = self.currentTapRunLoop() {
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    self?.releaseLongPress(generation: generation)
                }
                CFRunLoopWakeUp(runLoop)
            } else {
                self.releaseLongPress(generation: generation)
            }
        }
        let delay = downTime + DockClickDecisionEngine.defaultMaxClickDurationSeconds - MonotonicClock.uptimeSeconds()
        timer.schedule(deadline: .now() + max(0, delay))
        state.longPressTimer = timer
        timer.resume()
    }

    internal func releaseLongPress(generation: UInt64) {
        let snapshot: (down: SendableCGEvent?, origin: CGEventTapLocation)? = stateLock.withLock { state in
            guard state.flipGeneration == generation, state.pendingClick != nil else { return nil }
            state.longPressTimer = nil
            return (state.swallowedMouseDown?.copy().map(SendableCGEvent.init), state.pressEvent.location)
        }
        guard let snapshot, let down = snapshot.down?.rawValue else { return }
        let hidHeld = eventTapPort.isLeftButtonDown(stateID: .hidSystemState)
        let sessionHeld =
            snapshot.origin == .cgSessionEventTap
            && eventTapPort.isLeftButtonDown(stateID: .combinedSessionState)
        guard hidHeld || sessionHeld else { return }
        let tag = (Self.longPressPrefix << 32) | Int64(UInt32(truncatingIfNeeded: generation))
        replay(down, at: snapshot.origin, tag: tag)
    }

    internal func acceptLongPress(_ event: CGEvent, tag: Int64) -> Unmanaged<CGEvent>? {
        guard markReplay(event, tag: Self.syntheticEventMagicTag) else { return nil }
        let stalePrefetches: PendingPrefetches? = stateLock.withLock { state in
            guard state.pendingClick != nil, state.swallowedMouseDown != nil,
                UInt32(truncatingIfNeeded: tag) == UInt32(truncatingIfNeeded: state.flipGeneration)
            else {
                return nil
            }
            state.swallowedMouseDown = nil
            return state.cancelUnrelatedActions(target: nil)
        }
        guard let stalePrefetches else { return nil }
        stalePrefetches.cancelAll()
        setDragTracking(false)
        return Unmanaged.passUnretained(event)
    }

    internal func processDragEvent(_ event: CGEvent, proxy: CGEventTapProxy?) -> Unmanaged<CGEvent>? {
        let loc = event.location
        let dragTime = eventTime(event)

        enum DragOutcome: @unchecked Sendable {
            case noPending
            case ignoreStale
            case dragged(PendingPrefetches, CGEvent?, CGEventTapLocation)
            case continueHolding(swallow: Bool)
        }

        let outcome: DragOutcome = stateLock.withLock { state in
            guard let pending = state.pendingClick else { return .noPending }
            let origin = state.pressEvent.location
            guard
                state.pressEvent.time - dragTime
                    <= DockClickDecisionEngine.clockTolerance(state.pressEvent.time, dragTime)
            else {
                return .ignoreStale
            }
            if decisionEngine.isDragExceeded(from: pending.downLocation, to: loc) {
                let cancelled = state.clearPendingGesture()
                _ = state.cancelUnrelatedActions(target: nil)
                let replayDown = state.swallowedMouseDown
                state.swallowedMouseDown = nil
                return .dragged(cancelled, replayDown, origin)
            }
            return .continueHolding(swallow: state.swallowedMouseDown != nil)
        }

        switch outcome {
        case .noPending:
            setDragTracking(false)
            return Unmanaged.passUnretained(event)
        case .ignoreStale:
            return Unmanaged.passUnretained(event)
        case .dragged(let cancelledPrefetches, let replayDown, let origin):
            cancelledPrefetches.cancelAll()
            setDragTracking(false)
            if let down = replayDown {
                replay(down, before: proxy, at: origin)
            }
            return Unmanaged.passUnretained(event)
        case .continueHolding(let swallow):
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
    }

    // MARK: - Left Mouse Down

    internal func handleLeftMouseDownEvent(_ event: CGEvent, from origin: CGEventTapLocation) -> Unmanaged<CGEvent>? {
        let location = event.location
        let modified = !event.flags.intersection(Self.relevantModifiersMask).isEmpty
        let prep = prepareLeftMouseDownState(at: location, modified: modified)
        prep.abandonedPrefetches.cancelAll()
        if prep.hadPending { setDragTracking(false) }

        guard !modified, prep.inDockZone else { return Unmanaged.passUnretained(event) }
        let (global, configVersion) = settings.configSnapshotWithVersion()
        guard global.isEnabled, !isPaused() else { return Unmanaged.passUnretained(event) }

        let received = MonotonicClock.uptimeSeconds()
        let now = DockEventClock.seconds(event.timestamp, now: received)
        let clickCount = event.getIntegerValueField(.mouseEventClickState)

        var shouldSwallowDown = false
        autoreleasepool {
            guard let clickedApp = inspector.inspectDockApp(at: location, configuration: global) else {
                let stale = stateLock.withLock { $0.cancelUnrelatedActions(target: nil) }
                stale.cancelAll()
                return
            }

            let config = resolveEffectiveConfig(
                global: global, version: configVersion, path: clickedApp.applicationPath)
            let clickSnapshot = DockClickEventSnapshot(modifiers: [], clickCount: clickCount, timestamp: now)
            let committed = commitLeftMouseDownEvaluation(
                event: event,
                origin: origin,
                location: location,
                clickedApp: clickedApp,
                config: config,
                clickSnapshot: clickSnapshot,
                downGeneration: prep.downGeneration,
                foregroundAtPress: prep.foregroundAtPress,
                received: received,
                now: now
            )
            shouldSwallowDown = committed.swallowDown

            if committed.pending != nil && !setDragTracking(true) {
                shouldSwallowDown = false
                return
            }
            if let pending = committed.pending {
                startPrefetchTasks(
                    for: pending,
                    prefetches: committed.prefetches,
                    downGeneration: prep.downGeneration
                )
            }
        }
        return shouldSwallowDown ? nil : Unmanaged.passUnretained(event)
    }

    private struct DownPrepResult {
        let downGeneration: UInt64
        let foregroundAtPress: UInt64
        let hadPending: Bool
        let abandonedPrefetches: PendingPrefetches
        let inDockZone: Bool
    }

    private func prepareLeftMouseDownState(at location: CGPoint, modified: Bool) -> DownPrepResult {
        stateLock.withLock { state in
            state.flipGeneration &+= 1
            let downGeneration = state.flipGeneration
            state.queuedFlipPID = nil
            let foregroundAtPress = state.foregroundGeneration
            state.swallowedMouseDown = nil
            if state.selfFlipCompleted || state.pendingSelfFlipGeneration != nil {
                state.suppressSelfReopenUntil = 0
                state.selfFlipCompleted = false
                state.pendingSelfFlipGeneration = nil
            }
            let hadPending = (state.pendingClick != nil)
            let abandoned = state.clearPendingGesture()
            let inDockZone = state.dockZones.isEmpty || DockHitZoneTester.contains(point: location, in: state.dockZones)
            if modified || !inDockZone { _ = state.cancelUnrelatedActions(target: nil) }
            return DownPrepResult(
                downGeneration: downGeneration,
                foregroundAtPress: foregroundAtPress,
                hadPending: hadPending,
                abandonedPrefetches: abandoned,
                inDockZone: inDockZone
            )
        }
    }

    private func resolveEffectiveConfig(
        global: DockFlipConfig,
        version: UInt64,
        path: String?
    ) -> DockFlipConfig {
        guard global.hasRules else { return global.resolved(for: nil) }
        return stateLock.withLock { state in
            if let cached = state.resolvedConfigCache, cached.version == version, cached.path == path {
                return cached.config
            }
            let resolved = global.resolved(for: path)
            state.resolvedConfigCache = (version, path, resolved)
            return resolved
        }
    }

    private func commitLeftMouseDownEvaluation(
        event: CGEvent,
        origin: CGEventTapLocation,
        location: CGPoint,
        clickedApp: DockClickedAppSnapshot,
        config: DockFlipConfig,
        clickSnapshot: DockClickEventSnapshot,
        downGeneration: UInt64,
        foregroundAtPress: UInt64,
        received: TimeInterval,
        now: TimeInterval
    ) -> (pending: PendingDockClick?, swallowDown: Bool, prefetches: PendingPrefetches) {
        let mouseEventNumber = event.getIntegerValueField(.mouseEventNumber)
        let eventBox = SendableCGEvent(rawValue: event)
        return stateLock.withLock { state in
            guard state.flipGeneration == downGeneration, state.foregroundGeneration == foregroundAtPress else {
                return (nil, false, PendingPrefetches())
            }
            _ = state.cancelUnrelatedActions(target: config.isEnabled ? clickedApp.pid : nil)
            if let batch = state.recentRestore, batch.config != config || now >= batch.deadline {
                state.recentRestore = nil
            }
            let restoringNow = state.recentRestore.map { $0.pid == clickedApp.pid && now < $0.visibleBy } ?? false
            let candidatePending = decisionEngine.evaluatePress(
                event: clickSnapshot,
                downLocation: location,
                clickedApp: clickedApp,
                config: config,
                restoringCurrentSpace: restoringNow
            )
            var pending = adjustPendingForInFlightBatches(
                candidatePending,
                state: &state,
                clickedApp: clickedApp,
                config: config,
                location: location,
                now: now
            )
            pending = pending?.withResolvedContext(applicationPath: clickedApp.applicationPath, effectiveConfig: config)
            state.pendingClick = pending
            if pending != nil {
                state.pressEvent = (mouseEventNumber, min(now, received), origin)
            }
            if pending == nil, let batch = state.recentRestore, batch.pid == clickedApp.pid,
                batch.minimizeGeneration != nil, clickedApp.isFrontmost, !clickedApp.isHidden
            {
                batch.minimizeGeneration = downGeneration
            }

            var swallowDown = false
            if let pending, pending.currentSpaceOnly, config.flipAction != .hide {
                switch pending.intent {
                case .flip, .restoreAllMinimized, .restoreFrontMinimized:
                    guard let down = eventBox.rawValue.copy() else {
                        state.clearPendingClick()
                        state.pendingReverse = nil
                        return (nil, false, PendingPrefetches())
                    }
                    state.swallowedMouseDown = down
                    swallowDown = true
                    scheduleLongPressLocked(&state, generation: downGeneration, downTime: now)
                case .restoreOtherSpaceMRUMinimized:
                    break
                }
            }

            let newPrefetches = createPrefetchBoxesLocked(pending: pending, config: config, state: &state)
            return (pending, swallowDown, newPrefetches)
        }
    }

    private func adjustPendingForInFlightBatches(
        _ candidate: PendingDockClick?,
        state: inout ServiceState,
        clickedApp: DockClickedAppSnapshot,
        config: DockFlipConfig,
        location: CGPoint,
        now: TimeInterval
    ) -> PendingDockClick? {
        guard let candidate, case .flip = candidate.intent else { return candidate }
        if let batch = state.lastMinimizeBatch,
            batch.pid == clickedApp.pid, batch.config == config, now < batch.deadline,
            config.currentSpaceOnly, config.flipAction == .minimize, config.minimizeScope == .allWindows
        {
            state.pendingReverse = batch
            return PendingDockClick(
                downLocation: location,
                downTime: now,
                pid: clickedApp.pid,
                intent: config.restoreAllMinimizedOnClick ? .restoreAllMinimized : .restoreFrontMinimized,
                currentSpaceOnly: true
            )
        }
        if state.inFlightFlipPIDs.contains(clickedApp.pid), state.recentRestore?.pid != clickedApp.pid {
            if !state.isNativeRestore(clickedApp.pid, at: now)
                || decisionEngine.isWithinActionGuard(at: now, since: state.nativeRestoreRelease)
            {
                return nil
            }
        }
        return candidate
    }

    private func createPrefetchBoxesLocked(
        pending: PendingDockClick?,
        config: DockFlipConfig,
        state: inout ServiceState
    ) -> PendingPrefetches {
        var newPrefetches = PendingPrefetches()
        guard let pending, state.pendingReverse == nil,
            pending.pid != ProcessInfo.processInfo.processIdentifier
        else {
            return newPrefetches
        }
        switch pending.intent {
        case .restoreAllMinimized, .restoreFrontMinimized:
            if !config.usesManagedRestore(pid: pending.pid), restorer != nil {
                let box = PrefetchBox<[AXUIElement]?>()
                state.pendingPrefetches.restore = box
                newPrefetches.restore = box
            }
        case .restoreOtherSpaceMRUMinimized:
            if restorer != nil {
                let box = PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>()
                state.pendingPrefetches.otherSpaceRestore = box
                newPrefetches.otherSpaceRestore = box
            }
        case .flip(let action, _, _) where action == .minimize:
            if state.recentRestore == nil, bounceFlipper != nil {
                let box = PrefetchBox<PrefetchedMinimizeSnapshot>()
                state.pendingPrefetches.minimize = box
                newPrefetches.minimize = box
            }
        case .flip:
            break
        }
        return newPrefetches
    }

    private func startPrefetchTasks(
        for pending: PendingDockClick,
        prefetches: PendingPrefetches,
        downGeneration: UInt64
    ) {
        let targetPID = pending.pid
        let currentSpaceOnly = pending.currentSpaceOnly
        let restoreIsCurrent: @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            let matches = self.stateLock.withLock { state in
                (state.flipGeneration == downGeneration && state.pendingClick == pending)
                    || (state.restoreTargetPID == targetPID && state.restorePressGeneration == downGeneration)
            }
            return matches && self.ruleIsCurrent(pending)
        }

        if let box = prefetches.restore, let restorer {
            actionQueue.async {
                autoreleasepool {
                    guard !box.isCancelled, restoreIsCurrent() else { return }
                    let windows = restorer.prefetchMinimizedWindowsForRestore(
                        pid: targetPID,
                        currentSpaceOnly: currentSpaceOnly
                    ) { !box.isCancelled && restoreIsCurrent() }
                    box.complete(with: windows)
                }
            }
        } else if let box = prefetches.otherSpaceRestore, let restorer {
            actionQueue.async {
                autoreleasepool {
                    guard !box.isCancelled, restoreIsCurrent() else { return }
                    let snapshot = restorer.prefetchOtherSpaceMRUMinimizedWindows(pid: targetPID) {
                        !box.isCancelled && restoreIsCurrent()
                    }
                    box.complete(with: snapshot)
                }
            }
        } else if let box = prefetches.minimize,
            case .flip(_, let minimizeScope, _) = pending.intent,
            let recoverable = bounceFlipper
        {
            actionQueue.async { [weak self] in
                autoreleasepool {
                    guard let self else { return }
                    let current = {
                        !box.isCancelled && self.currentFlipGeneration() == downGeneration
                            && self.ruleIsCurrent(pending)
                    }
                    guard current() else { return }
                    if let snapshot = recoverable.prefetchMinimizableWindows(
                        pid: targetPID,
                        scope: minimizeScope,
                        currentSpaceOnly: currentSpaceOnly,
                        shouldContinue: current
                    ) {
                        box.complete(with: snapshot)
                    }
                }
            }
        }
    }

    // MARK: - Left Mouse Up

    private enum ClaimedRelease: @unchecked Sendable {
        case passThrough
        case swallowOrphaned
        case pending(PendingDockClick, CGEvent?, CGEventTapLocation, UInt64, TimeInterval)
    }

    private struct CommittedRelease: @unchecked Sendable {
        let decision: DockClickDecision
        let reverse: MinimizeBatch?
        let prefetches: PendingPrefetches
        let afterRestore: RestoreBatch?
        let restoreGeneration: UInt64
        let foregroundAtRelease: UInt64
        let alreadyQueuedFlip: Bool
    }

    internal func handleLeftMouseUpEvent(_ event: CGEvent, proxy: CGEventTapProxy?) -> Unmanaged<CGEvent>? {
        let claimed = claimPendingLeftRelease(event)
        switch claimed {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .swallowOrphaned:
            setDragTracking(false)
            return nil
        case .pending(let pending, let capturedDown, let origin, let generation, let now):
            setDragTracking(false)
            let upLocation = event.location
            let modified = !event.flags.intersection(Self.relevantModifiersMask).isEmpty
            let moved = upLocation != pending.downLocation
            let dragged = decisionEngine.isDragExceeded(from: pending.downLocation, to: upLocation)
            let deferCrossSpaceVerify = (pending.intent == .restoreOtherSpaceMRUMinimized)
            let verifyTarget = !deferCrossSpaceVerify && moved && !dragged && (!modified || capturedDown != nil)
            let ruleChanged = !ruleIsCurrent(pending)
            let targetState: DockTargetVerification =
                ruleChanged
                ? .leftTarget
                : (verifyTarget ? inspector.verifyDockApp(at: upLocation, expectedPID: pending.pid) : .sameApp)
            let leftTarget = (targetState == .leftTarget)
            let targetUnavailable = (targetState == .unavailable)

            guard
                let committed = commitLeftReleaseDecision(
                    pending: pending,
                    generation: generation,
                    capturedDown: capturedDown,
                    upLocation: upLocation,
                    now: now,
                    blocked: modified || leftTarget || targetUnavailable
                )
            else {
                return capturedDown != nil ? nil : Unmanaged.passUnretained(event)
            }
            if committed.alreadyQueuedFlip { return nil }

            switch committed.decision {
            case .passThrough:
                committed.prefetches.cancelAll()
                if let down = capturedDown {
                    guard !leftTarget else { return nil }
                    down.flags = event.flags
                    replay(down, before: proxy, at: origin)
                }
                return Unmanaged.passUnretained(event)

            case .restoreAllMinimized(let pid), .restoreFrontMinimized(let pid):
                return handleMinimizedRestoreRelease(
                    event: event,
                    pid: pid,
                    pending: pending,
                    committed: committed,
                    capturedDown: capturedDown,
                    origin: origin,
                    generation: generation
                )

            case .restoreOtherSpaceMRUMinimized(let pid):
                return handleOtherSpaceMRURestoreRelease(
                    event: event,
                    pid: pid,
                    pending: pending,
                    committed: committed,
                    moved: moved,
                    dragged: dragged,
                    upLocation: upLocation,
                    generation: generation,
                    now: now
                )

            case .flip(let pid, let action, let minimizeScope, let fallbackToHide):
                return handleFlipRelease(
                    event: event,
                    pid: pid,
                    action: action,
                    minimizeScope: minimizeScope,
                    fallbackToHide: fallbackToHide,
                    pending: pending,
                    committed: committed,
                    swallowedClick: capturedDown != nil,
                    generation: generation
                )
            }
        }
    }

    private func claimPendingLeftRelease(_ event: CGEvent) -> ClaimedRelease {
        let now = eventTime(event)
        let releaseNumber = event.getIntegerValueField(.mouseEventNumber)
        return stateLock.withLock { state in
            let capturedDown = state.swallowedMouseDown
            let origin = state.pressEvent.location
            guard state.pendingClick != nil || capturedDown != nil else { return .passThrough }
            if isReleaseUnrelated(
                releaseNumber: releaseNumber,
                pressNumber: state.pressEvent.number,
                pressTime: state.pressEvent.time,
                releaseTime: now
            ) {
                return .passThrough
            }
            state.swallowedMouseDown = nil
            guard let pending = state.pendingClick else { return .swallowOrphaned }
            return .pending(pending, capturedDown, origin, state.flipGeneration, now)
        }
    }

    private func commitLeftReleaseDecision(
        pending: PendingDockClick,
        generation: UInt64,
        capturedDown: CGEvent?,
        upLocation: CGPoint,
        now: TimeInterval,
        blocked: Bool
    ) -> CommittedRelease? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let hasCapturedDown = (capturedDown != nil)
        return stateLock.withLock { state in
            guard state.flipGeneration == generation, state.pendingClick == pending else { return nil }
            let decision: DockClickDecision =
                blocked
                ? .passThrough
                : decisionEngine.evaluateRelease(pending: pending, upLocation: upLocation, upTime: now)
            let reverse = state.pendingReverse
            let committedPrefetches = state.clearPendingGesture()
            state.lastMinimizeBatch = nil

            let afterRestore: RestoreBatch?
            if case .flip = decision, let batch = state.recentRestore,
                batch.pid == pending.pid, batch.config == pending.effectiveConfig
            {
                let alreadyQueued = batch.minimizeGeneration != nil
                batch.minimizeGeneration = generation
                if alreadyQueued {
                    return CommittedRelease(
                        decision: decision, reverse: reverse, prefetches: committedPrefetches,
                        afterRestore: nil, restoreGeneration: state.restoreLifecycleGeneration,
                        foregroundAtRelease: state.foregroundGeneration, alreadyQueuedFlip: true
                    )
                }
                batch.deadline = max(batch.deadline, now + 0.6)
                afterRestore = batch
            } else if case .flip = decision, state.inFlightFlipPIDs.contains(pending.pid),
                state.isNativeRestore(pending.pid, at: pending.downTime)
            {
                state.nativeRestoreRelease = nil
                afterRestore = nil
            } else {
                afterRestore = nil
                state.restoreLifecycleGeneration &+= 1
                state.restoreTargetPID = nil
                state.restoreFollowsDock = false
                state.recentRestore = nil
            }

            switch decision {
            case .passThrough:
                break
            case .restoreAllMinimized, .restoreFrontMinimized, .restoreOtherSpaceMRUMinimized:
                state.restoreTargetPID = pending.pid
                state.restorePressGeneration = generation
                state.restoreFollowsDock = pending.intent == .restoreOtherSpaceMRUMinimized
                state.nativeRestoreRelease = hasCapturedDown ? nil : now
                if !state.restoreFollowsDock, hasCapturedDown, pending.pid != selfPID,
                    let config = pending.effectiveConfig, config.flipAction == .minimize
                {
                    state.recentRestore = RestoreBatch(pid: pending.pid, config: config, now: now)
                }
            case .flip(let pid, _, _, _):
                state.queuedFlipPID = pid
                if pid == selfPID {
                    state.suppressSelfReopenUntil = now + Self.selfReopenSuppressionWindow
                    state.selfFlipCompleted = false
                    state.pendingSelfFlipGeneration = generation
                }
            }

            return CommittedRelease(
                decision: decision,
                reverse: reverse,
                prefetches: committedPrefetches,
                afterRestore: afterRestore,
                restoreGeneration: state.restoreLifecycleGeneration,
                foregroundAtRelease: state.foregroundGeneration,
                alreadyQueuedFlip: false
            )
        }
    }

    // MARK: - Restore & Flip Execution Handlers

    private func handleMinimizedRestoreRelease(
        event: CGEvent,
        pid: pid_t,
        pending: PendingDockClick,
        committed: CommittedRelease,
        capturedDown: CGEvent?,
        origin: CGEventTapLocation,
        generation: UInt64
    ) -> Unmanaged<CGEvent>? {
        let restoreAll = pending.intent == .restoreAllMinimized
        let restoreGeneration = committed.restoreGeneration
        let reverse = committed.reverse
        let prefetches = committed.prefetches
        let capturedUp = capturedDown == nil ? nil : event.copy()
        let selfPID = ProcessInfo.processInfo.processIdentifier

        if let restorer {
            let boxedDown = capturedDown.map(SendableCGEvent.init)
            let boxedUp = capturedUp.map(SendableCGEvent.init)
            let performRestore: @Sendable ([AXUIElement]?) -> Void = { [weak self] cachedWindows in
                autoreleasepool {
                    self?.executeMinimizedRestore(
                        pid: pid,
                        cachedWindows: cachedWindows,
                        restoreAll: restoreAll,
                        pending: pending,
                        restorer: restorer,
                        reverse: reverse,
                        capturedDown: boxedDown?.rawValue,
                        capturedUp: boxedUp?.rawValue,
                        origin: origin,
                        generation: generation,
                        restoreGeneration: restoreGeneration
                    )
                }
            }
            if pid == selfPID {
                DispatchQueue.main.async { performRestore(nil) }
            } else {
                actionQueue.async { [weak self] in
                    if let reverse {
                        self?.whenBatchMinimized(
                            reverse, pending: pending, restorer: restorer,
                            restoreGeneration: restoreGeneration, perform: performRestore
                        )
                    } else {
                        let result = prefetches.restore?.takeValue()
                        if case .some(nil) = result {
                            self?.discardRestore(restoreGeneration)
                            return
                        }
                        performRestore(result ?? nil)
                    }
                }
            }
        }
        return (capturedDown != nil) ? nil : Unmanaged.passUnretained(event)
    }

    private func executeMinimizedRestore(
        pid: pid_t,
        cachedWindows: [AXUIElement]?,
        restoreAll: Bool,
        pending: PendingDockClick,
        restorer: MinimizedWindowRestoring,
        reverse: MinimizeBatch?,
        capturedDown: CGEvent?,
        capturedUp: CGEvent?,
        origin: CGEventTapLocation,
        generation: UInt64,
        restoreGeneration: UInt64
    ) {
        guard currentRestoreLifecycleGeneration() == restoreGeneration else { return }
        guard ruleIsCurrent(pending) else {
            discardRestore(restoreGeneration)
            return
        }

        let claimed: Bool = stateLock.withLock { state in
            if reverse != nil, state.restoreLifecycleGeneration == restoreGeneration,
                state.recentRestore?.minimizeGeneration != nil
            {
                state.recentRestore = nil
                state.queuedFlipPID = nil
                state.restoreTargetPID = nil
                return false
            }
            return state.restoreLifecycleGeneration == restoreGeneration && state.inFlightFlipPIDs.insert(pid).inserted
        }
        guard claimed else { return }
        defer { _ = stateLock.withLock { $0.inFlightFlipPIDs.remove(pid) } }

        let shouldContinue: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.currentRestoreLifecycleGeneration() == restoreGeneration && self.ruleIsCurrent(pending)
        }

        let restoreResult: MinimizedRestoreResult
        let managedRestore = pending.effectiveConfig?.usesManagedRestore(pid: pid) == true
        if managedRestore {
            restoreResult = restorer.restoreManagedWindows(pid: pid, shouldContinue: shouldContinue)
        } else {
            restoreResult = restorer.restoreMinimizedWindowsDetailed(
                pid: pid, prefetchedWindows: cachedWindows, restoreAll: restoreAll,
                currentSpaceOnly: pending.currentSpaceOnly, shouldContinue: shouldContinue
            )
        }

        if restoreResult.restoredAny { verifyTapsAfterRestore() }
        stateLock.withLock { state in
            guard state.restoreLifecycleGeneration == restoreGeneration, let batch = state.recentRestore else { return }
            guard restoreResult.restoredAny else {
                state.recentRestore = nil
                return
            }
            batch.windowIDs = restoreResult.restoredWindowIDs
            let animation = Double(restoreResult.restoredWindowIDs.count) * 0.5
            let completed = MonotonicClock.uptimeSeconds()
            batch.visibleBy = completed + DockClickDecisionEngine.defaultDebounceIntervalSeconds
            batch.deadline = completed + min(8, max(1.2, animation))
        }

        if !restoreResult.restoredAny, restoreResult.shouldReplayClick, reverse == nil,
            !managedRestore,
            let down = capturedDown, let up = capturedUp, shouldContinue(),
            currentFlipGeneration() == generation,
            inspector.verifyDockApp(at: down.location, expectedPID: pid) == .sameApp,
            shouldContinue(), currentFlipGeneration() == generation
        {
            replay(down, at: origin)
            replay(up, at: origin)
            return
        }

        confirmRestoredFront(
            restoreResult, restorer: restorer, pending: pending,
            generation: generation, restoreGeneration: restoreGeneration
        )
    }

    private func handleOtherSpaceMRURestoreRelease(
        event: CGEvent,
        pid: pid_t,
        pending: PendingDockClick,
        committed: CommittedRelease,
        moved: Bool,
        dragged: Bool,
        upLocation: CGPoint,
        generation: UInt64,
        now: TimeInterval
    ) -> Unmanaged<CGEvent>? {
        let restoreGeneration = committed.restoreGeneration
        let prefetches = committed.prefetches
        if let peeked = prefetches.otherSpaceRestore?.peekValue(), peeked == nil {
            discardRestore(restoreGeneration)
            return Unmanaged.passUnretained(event)
        }

        if let restorer {
            actionQueue.async { [weak self] in
                autoreleasepool {
                    guard let self else { return }
                    let prefetchedResult = prefetches.otherSpaceRestore?.takeValue()
                    if case .some(nil) = prefetchedResult {
                        self.discardRestore(restoreGeneration)
                        return
                    }
                    guard self.currentRestoreLifecycleGeneration() == restoreGeneration,
                        self.ruleIsCurrent(pending)
                    else { return }
                    if moved && !dragged,
                        self.inspector.verifyDockApp(at: upLocation, expectedPID: pid) == .leftTarget
                    {
                        self.discardRestore(restoreGeneration)
                        return
                    }
                    guard self.stateLock.withLock({ $0.inFlightFlipPIDs.insert(pid).inserted }) else { return }
                    defer { _ = self.stateLock.withLock { $0.inFlightFlipPIDs.remove(pid) } }

                    let shouldContinue: () -> Bool = { [weak self] in
                        guard let self else { return false }
                        return self.currentRestoreLifecycleGeneration() == restoreGeneration
                            && self.ruleIsCurrent(pending)
                    }
                    let restoreResult = restorer.restoreOtherSpaceMRUMinimizedWindows(
                        pid: pid, prefetched: prefetchedResult ?? nil, shouldContinue: shouldContinue
                    )
                    if restoreResult.restoredAny {
                        self.stateLock.withLock { state in
                            if state.restoreLifecycleGeneration == restoreGeneration, state.nativeRestoreRelease != nil
                            {
                                self.decisionEngine.recordWindowAction(pid: pid, at: now)
                            }
                        }
                    } else {
                        self.discardRestore(restoreGeneration)
                    }
                    self.confirmRestoredFront(
                        restoreResult, restorer: restorer, pending: pending,
                        generation: generation, restoreGeneration: restoreGeneration
                    )
                }
            }
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleFlipRelease(
        event: CGEvent,
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        pending: PendingDockClick,
        committed: CommittedRelease,
        swallowedClick: Bool,
        generation: UInt64
    ) -> Unmanaged<CGEvent>? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let prefetches = committed.prefetches
        let foregroundAtRelease = committed.foregroundAtRelease
        let afterRestore = committed.afterRestore

        let executeFlip: @Sendable (UInt64, PrefetchedMinimizeSnapshot?) -> Void = { [weak self] gen, refreshed in
            autoreleasepool {
                self?.executeFlipAction(
                    pid: pid,
                    action: action,
                    minimizeScope: minimizeScope,
                    fallbackToHide: fallbackToHide,
                    pending: pending,
                    prefetches: prefetches,
                    refreshed: refreshed,
                    swallowedClick: swallowedClick,
                    generation: gen,
                    foregroundAtRelease: foregroundAtRelease
                )
            }
        }

        if pid == selfPID {
            if swallowedClick {
                DispatchQueue.main.async { executeFlip(generation, nil) }
                return nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.postMouseUpActionDelay) {
                executeFlip(generation, nil)
            }
            return Unmanaged.passUnretained(event)
        }

        if swallowedClick {
            actionQueue.async { [weak self] in
                if let afterRestore {
                    self?.minimizeAfterRestore(afterRestore, pending: pending, perform: executeFlip)
                } else {
                    executeFlip(generation, nil)
                }
            }
            return nil
        }

        actionQueue.asyncAfter(deadline: .now() + Self.postMouseUpActionDelay) {
            executeFlip(generation, nil)
        }
        return Unmanaged.passUnretained(event)
    }

    private func executeFlipAction(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        pending: PendingDockClick,
        prefetches: PendingPrefetches,
        refreshed: PrefetchedMinimizeSnapshot?,
        swallowedClick: Bool,
        generation: UInt64,
        foregroundAtRelease: UInt64
    ) {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let cancelQueuedFlip: () -> Void = {
            self.stateLock.withLock { state in
                if state.flipGeneration == generation { state.queuedFlipPID = nil }
                if pid == selfPID, state.pendingSelfFlipGeneration == generation {
                    state.suppressSelfReopenUntil = 0
                    state.selfFlipCompleted = false
                    state.pendingSelfFlipGeneration = nil
                }
            }
        }

        guard currentFlipGeneration() == generation, let config = pending.effectiveConfig, ruleIsCurrent(pending) else {
            cancelQueuedFlip()
            return
        }
        guard let frontmost = workspacePort.frontmostApplication(),
            frontmost.processIdentifier == pid, !frontmost.isHidden
        else {
            cancelQueuedFlip()
            return
        }

        let inserted: Bool = stateLock.withLock { state in
            let ok =
                state.flipGeneration == generation
                && state.foregroundGeneration == foregroundAtRelease
                && state.inFlightFlipPIDs.insert(pid).inserted
            if state.flipGeneration == generation { state.queuedFlipPID = nil }
            return ok
        }
        guard inserted else {
            cancelQueuedFlip()
            return
        }
        defer { _ = stateLock.withLock { $0.inFlightFlipPIDs.remove(pid) } }

        let shouldContinue: @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.currentFlipGeneration() == generation && self.ruleIsCurrent(pending)
        }

        let (performed, receipt) = performFlipOrManagedMinimize(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            currentSpaceOnly: pending.currentSpaceOnly,
            config: config,
            pending: pending,
            prefetches: prefetches,
            refreshed: refreshed,
            generation: generation,
            shouldContinue: shouldContinue
        )

        if pid == selfPID {
            stateLock.withLock { state in
                if state.pendingSelfFlipGeneration == generation {
                    state.pendingSelfFlipGeneration = nil
                    if performed {
                        state.selfFlipCompleted = true
                    } else {
                        state.suppressSelfReopenUntil = 0
                        state.selfFlipCompleted = false
                    }
                }
            }
        }

        guard performed else { return }
        if receipt?.appliedAction == .cycle {
            stateLock.withLock { state in
                if state.flipGeneration == generation { decisionEngine.recordWindowFocused(pid: pid) }
            }
        }
        if let callback = onAppFlipped {
            DispatchQueue.main.async { callback(pid, action) }
        }

        if !swallowedClick, pid != selfPID, let receipt, let recoverable = bounceFlipper {
            actionQueue.asyncAfter(deadline: .now() + Self.reopenBounceCheckDelay) { [weak self] in
                autoreleasepool {
                    guard let self, self.currentFlipGeneration() == generation else { return }
                    _ = recoverable.recoverIfBounced(receipt: receipt, shouldContinue: shouldContinue)
                }
            }
        }
    }

    private func performFlipOrManagedMinimize(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        config: DockFlipConfig,
        pending: PendingDockClick,
        prefetches: PendingPrefetches,
        refreshed: PrefetchedMinimizeSnapshot?,
        generation: UInt64,
        shouldContinue: () -> Bool
    ) -> (performed: Bool, receipt: FlipReceipt?) {
        guard let recoverable = bounceFlipper else {
            let ok =
                !config.managedOnly && shouldContinue()
                && flipper.flip(
                    pid: pid, action: action, minimizeScope: minimizeScope,
                    fallbackToHide: fallbackToHide, currentSpaceOnly: currentSpaceOnly
                )
            return (ok, nil)
        }

        let cachedMinimize: PrefetchedMinimizeSnapshot? = {
            guard let snapshot = refreshed ?? prefetches.minimize?.takeValue(),
                snapshot.pid == pid,
                snapshot.scope == minimizeScope,
                snapshot.currentSpaceOnly == currentSpaceOnly
            else { return nil }
            return snapshot
        }()

        let batch: MinimizeBatch?
        if let snapshot = cachedMinimize, minimizeScope == .allWindows, snapshot.eligibleWindows.count > 1 {
            let newBatch = MinimizeBatch(
                pid: pid, count: snapshot.eligibleWindows.count, started: MonotonicClock.uptimeSeconds(), config: config
            )
            stateLock.withLock { state in
                if state.flipGeneration == generation {
                    state.activeBatch = newBatch
                    if currentSpaceOnly, !snapshot.isUncertain, !snapshot.hasFullScreenWindow {
                        state.lastMinimizeBatch = newBatch
                    }
                }
            }
            batch = newBatch
        } else {
            batch = nil
        }
        defer {
            if let batch {
                stateLock.withLock { state in
                    if state.activeBatch === batch { state.activeBatch = nil }
                }
            }
        }

        let mayMinimize = { [weak self] () -> Bool in
            guard let self else { return false }
            guard let batch else { return shouldContinue() }
            return self.stateLock.withLock { $0.activeBatch === batch } && self.ruleIsCurrent(pending)
        }

        let receipt: FlipReceipt?
        if config.managedOnly {
            receipt = recoverable.minimizeManagedWindows(
                pid: pid, prefetchedMinimize: cachedMinimize, shouldContinue: mayMinimize
            )
        } else {
            receipt = recoverable.flipWithReceipt(
                pid: pid, action: action, minimizeScope: minimizeScope, fallbackToHide: fallbackToHide,
                currentSpaceOnly: currentSpaceOnly, prefetchedMinimize: cachedMinimize, shouldContinue: mayMinimize
            )
        }

        if let batch {
            if let receipt, receipt.appliedAction == .minimize, receipt.minimizedAXWindows.count == batch.count {
                batch.minimized = receipt.minimizedAXWindows
            } else {
                stateLock.withLock { state in
                    if state.lastMinimizeBatch === batch { state.lastMinimizeBatch = nil }
                }
            }
        }
        return (receipt != nil, receipt)
    }

    // MARK: - Follow-Up Animation Coordination

    private func whenBatchMinimized(
        _ batch: MinimizeBatch,
        pending: PendingDockClick,
        restorer: MinimizedWindowRestoring,
        restoreGeneration: UInt64,
        perform: @escaping @Sendable ([AXUIElement]?) -> Void
    ) {
        let stillWanted = { [weak self] in
            guard let self, self.currentRestoreLifecycleGeneration() == restoreGeneration else { return false }
            return self.ruleIsCurrent(pending)
        }
        guard batch.minimized.count == batch.count, stillWanted(),
            MonotonicClock.uptimeSeconds() < batch.deadline,
            let app = workspacePort.frontmostApplication(),
            app.processIdentifier == batch.pid, !app.isHidden
        else {
            discardRestore(restoreGeneration)
            return
        }

        let windows =
            restorer.prefetchMinimizedWindowsForRestore(
                pid: batch.pid, currentSpaceOnly: true, shouldContinue: stillWanted
            ) ?? []
        guard stillWanted(), MonotonicClock.uptimeSeconds() < batch.deadline,
            workspacePort.frontmostApplication()?.processIdentifier == batch.pid
        else {
            discardRestore(restoreGeneration)
            return
        }
        if batch.minimized.allSatisfy({ target in windows.contains { CFEqual($0, target) } }) {
            perform(windows)
        } else {
            actionQueue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.whenBatchMinimized(
                    batch, pending: pending, restorer: restorer, restoreGeneration: restoreGeneration, perform: perform
                )
            }
        }
    }

    private func discardRestore(_ generation: UInt64) {
        stateLock.withLock { state in
            if state.restoreLifecycleGeneration == generation {
                state.recentRestore = nil
                state.nativeRestoreRelease = nil
            }
        }
    }

    private func minimizeAfterRestore(
        _ batch: RestoreBatch,
        pending: PendingDockClick,
        remaining: Int? = nil,
        stalledAt: TimeInterval = 0,
        retriedSnapshot: Bool = false,
        perform: @escaping @Sendable (UInt64, PrefetchedMinimizeSnapshot?) -> Void
    ) {
        let current = { [weak self] () -> Bool in
            guard let self, self.stateLock.withLock({ $0.recentRestore === batch }),
                self.ruleIsCurrent(pending),
                let app = self.workspacePort.frontmostApplication()
            else { return false }
            return app.processIdentifier == batch.pid && !app.isHidden
        }
        var waiting = false
        func retry(_ missing: Int?, _ limit: TimeInterval, refresh: Bool = false) {
            waiting = true
            actionQueue.asyncAfter(deadline: .now() + 0.10) { [weak self] in
                self?.minimizeAfterRestore(
                    batch, pending: pending, remaining: missing, stalledAt: limit,
                    retriedSnapshot: retriedSnapshot || refresh, perform: perform
                )
            }
        }
        defer {
            if !waiting {
                stateLock.withLock { state in
                    if state.recentRestore === batch {
                        state.recentRestore = nil
                        state.queuedFlipPID = nil
                    }
                }
            }
        }

        let now = MonotonicClock.uptimeSeconds()
        let batchState: (deadline: TimeInterval, windowIDs: Set<CGWindowID>?, matchesFlip: Bool) = stateLock.withLock {
            state in
            (batch.deadline, batch.windowIDs, batch.minimizeGeneration == state.flipGeneration)
        }
        guard current(), now < batchState.deadline else { return }
        guard batchState.matchesFlip else {
            retry(remaining, stalledAt)
            return
        }

        guard let ids = batchState.windowIDs else {
            retry(nil, 0)
            return
        }
        let missing = ids.isEmpty ? 0 : ids.subtracting(spaceResolver.onScreenWindowIDs(for: batch.pid)).count
        let limit = missing < (remaining ?? Int.max) ? now + 0.6 : stalledAt
        if missing > 0 && now < limit {
            retry(missing, limit)
            return
        }
        if missing > 0, missing == ids.count { return }

        var snapshot: PrefetchedMinimizeSnapshot?
        if let recoverable = bounceFlipper {
            snapshot = recoverable.prefetchMinimizableWindows(
                pid: batch.pid, scope: batch.config.minimizeScope, currentSpaceOnly: true, shouldContinue: current
            )
            let stale =
                snapshot.map {
                    $0.eligibleWindows.isEmpty && !$0.hasFullScreenWindow
                        && ($0.hasAlreadyMinimizedWindow || $0.isUncertain)
                } ?? true
            if missing == 0 && stale {
                if !retriedSnapshot, current() { retry(missing, limit, refresh: true) }
                return
            }
        }
        guard current() else { return }
        let generation: UInt64? = stateLock.withLock { state in
            guard state.recentRestore === batch, batch.minimizeGeneration == state.flipGeneration else { return nil }
            state.recentRestore = nil
            state.restoreLifecycleGeneration &+= 1
            state.restoreTargetPID = nil
            return state.flipGeneration
        }
        if let generation {
            perform(generation, snapshot)
        } else if current() {
            retry(missing, limit)
        }
    }

    private func confirmRestoredFront(
        _ result: MinimizedRestoreResult,
        restorer: MinimizedWindowRestoring,
        pending: PendingDockClick,
        generation: UInt64,
        restoreGeneration: UInt64
    ) {
        guard result.restoredAny, let window = result.expectedFrontWindow else { return }
        let expectedWindow = SendableAXElement(window)
        actionQueue.asyncAfter(deadline: .now() + Self.restoreFrontConfirmDelay) { [weak self] in
            autoreleasepool {
                let stillWanted = { [weak self] () -> Bool in
                    guard let self else { return false }
                    return self.currentFlipGeneration() == generation
                        && self.currentRestoreLifecycleGeneration() == restoreGeneration
                        && self.ruleIsCurrent(pending)
                }
                guard stillWanted() else { return }
                restorer.confirmRestoredFrontWindowIfDrifted(
                    pid: pending.pid,
                    expectedFrontWindow: expectedWindow.element,
                    currentSpaceOnly: pending.currentSpaceOnly,
                    shouldContinue: stillWanted
                )
            }
        }
    }
}
