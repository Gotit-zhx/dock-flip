import CoreGraphics
import Foundation

// MARK: - Mission Control & App Exposé Right-Click Window Close Coordinator

extension DockEventTapService {
    internal func scheduleExposeWarmUpIfActive(generation warmUpGen: UInt64) {
        guard isExposeCloseActive(), let closer = exposeCloser else { return }
        scheduleExposeWarmUpPass(generation: warmUpGen, closer: closer, after: 0.04, allowRetry: true)
    }

    private func scheduleExposeWarmUpPass(
        generation warmUpGen: UInt64,
        closer: ExposeWindowClosing,
        after delay: TimeInterval,
        allowRetry: Bool
    ) {
        exposeCloseQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            autoreleasepool {
                guard let self else { return }
                let stillValid: @Sendable () -> Bool = { [weak self] in
                    guard let self, self.isExposeCloseActive() else { return false }
                    return self.stateLock.withLock { $0.exposeWarmUpGeneration == warmUpGen }
                }
                guard stillValid() else { return }
                let targets = self.exposeInspector.enumerateVisibleExposeTargets()
                if targets.isEmpty {
                    if allowRetry {
                        self.scheduleExposeWarmUpPass(
                            generation: warmUpGen,
                            closer: closer,
                            after: 0.14,
                            allowRetry: false
                        )
                    }
                    return
                }
                guard stillValid() else { return }
                closer.warmUpCloseTargets(targets, shouldContinue: stillValid)
            }
        }
    }

    internal func handleRightMouseDownEvent(_ event: CGEvent, from origin: CGEventTapLocation) -> Unmanaged<CGEvent>? {
        let modified = !event.flags.intersection(Self.relevantModifiersMask).isEmpty
        stateLock.withLock { $0.swallowedExposeRightDown = nil }

        let capabilities = exposeCloseCapabilities()
        guard !modified, capabilities.windows || capabilities.spaces, let closer = exposeCloser else {
            return Unmanaged.passUnretained(event)
        }

        let location = event.location
        let received = MonotonicClock.uptimeSeconds()
        let now = DockEventClock.seconds(event.timestamp, now: received)

        var target: ExposeCloseTarget?
        autoreleasepool {
            target = exposeInspector.inspectExposeTarget(
                at: location,
                includeWindows: capabilities.windows,
                includeSpaces: capabilities.spaces
            )
        }
        guard let target else {
            return Unmanaged.passUnretained(event)
        }

        let eventNumber = event.getIntegerValueField(.mouseEventNumber)

        enum RightDownClaim {
            case paused
            case swallowed(dispatchClose: Bool)
        }

        switch target {
        case .window(let hit):
            guard hit.windowID != 0, hit.ownerPID > 0 else {
                return Unmanaged.passUnretained(event)
            }
            let wid = hit.windowID
            let pid = hit.ownerPID

            let claim: RightDownClaim = stateLock.withLock { state in
                guard !isPaused() else { return .paused }
                state.swallowedExposeRightDown = SwallowedExposeRightDown(
                    pressTimeBound: min(now, received),
                    eventNumber: eventNumber,
                    tapLocation: origin
                )
                if !state.inFlightExposeCloseWindowIDs.contains(wid),
                    ExposeCloseGesture.shouldAllowClose(
                        now: now, lastCloseTime: state.lastExposeCloseTimeByWindowID[wid])
                {
                    state.inFlightExposeCloseWindowIDs.insert(wid)
                    return .swallowed(dispatchClose: true)
                }
                return .swallowed(dispatchClose: false)
            }

            switch claim {
            case .paused:
                return Unmanaged.passUnretained(event)
            case .swallowed(let dispatchClose):
                if dispatchClose {
                    dispatchExposeWindowClose(closer: closer, pid: pid, windowID: wid, retryIndex: 0)
                }
                return nil
            }

        case .space(let space):
            guard !space.spaceKey.isEmpty else {
                return Unmanaged.passUnretained(event)
            }
            let key = space.spaceKey

            let claim: RightDownClaim = stateLock.withLock { state in
                guard !isPaused() else { return .paused }
                state.swallowedExposeRightDown = SwallowedExposeRightDown(
                    pressTimeBound: min(now, received),
                    eventNumber: eventNumber,
                    tapLocation: origin
                )
                if !state.inFlightExposeSpaceKeys.contains(key),
                    ExposeCloseGesture.shouldAllowClose(
                        now: now, lastCloseTime: state.lastExposeSpaceCloseTimeByKey[key])
                {
                    state.inFlightExposeSpaceKeys.insert(key)
                    return .swallowed(dispatchClose: true)
                }
                return .swallowed(dispatchClose: false)
            }

            switch claim {
            case .paused:
                return Unmanaged.passUnretained(event)
            case .swallowed(let dispatchClose):
                if dispatchClose {
                    dispatchExposeSpaceClose(closer: closer, target: space)
                }
                return nil
            }
        }
    }

    internal func handleRightMouseUpEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let now = eventTime(event)
        let releaseNumber = event.getIntegerValueField(.mouseEventNumber)
        let swallowed: Bool = stateLock.withLock { state in
            guard let down = state.swallowedExposeRightDown else { return false }
            if isReleaseUnrelated(
                releaseNumber: releaseNumber,
                pressNumber: down.eventNumber,
                pressTime: down.pressTimeBound,
                releaseTime: now
            ) {
                return false
            }
            state.swallowedExposeRightDown = nil
            return true
        }
        return swallowed ? nil : Unmanaged.passUnretained(event)
    }

    private func dispatchExposeWindowClose(
        closer: ExposeWindowClosing,
        pid: pid_t,
        windowID: CGWindowID,
        retryIndex: Int
    ) {
        let execute: @Sendable () -> Void = { [weak self] in
            autoreleasepool {
                guard let self else { return }
                let releaseInFlight = {
                    _ = self.stateLock.withLock { $0.inFlightExposeCloseWindowIDs.remove(windowID) }
                }
                let stillActive = { [weak self] () -> Bool in
                    self?.isExposeCloseActive() ?? false
                }
                guard stillActive() else {
                    releaseInFlight()
                    return
                }
                if closer.closeWindow(pid: pid, windowID: windowID, shouldContinue: stillActive) {
                    self.stateLock.withLock { state in
                        state.inFlightExposeCloseWindowIDs.remove(windowID)
                        if state.lastExposeCloseTimeByWindowID.count >= 32 {
                            state.lastExposeCloseTimeByWindowID.removeAll(keepingCapacity: true)
                        }
                        state.lastExposeCloseTimeByWindowID[windowID] = MonotonicClock.uptimeSeconds()
                    }
                    if let callback = self.onExposeWindowClosed {
                        DispatchQueue.main.async { callback(pid, windowID) }
                    }
                    return
                }
                if retryIndex < Self.postSpaceSwitchCloseRetryDelays.count,
                    stillActive(),
                    self.spaceResolver.ownerPID(forWindowID: windowID) == pid
                {
                    let delay = Self.postSpaceSwitchCloseRetryDelays[retryIndex]
                    self.exposeCloseQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.dispatchExposeWindowClose(
                            closer: closer,
                            pid: pid,
                            windowID: windowID,
                            retryIndex: retryIndex + 1
                        )
                    }
                    return
                }
                releaseInFlight()
            }
        }
        if retryIndex == 0 {
            exposeCloseQueue.async(execute: execute)
        } else {
            execute()
        }
    }

    private func dispatchExposeSpaceClose(
        closer: ExposeWindowClosing,
        target: ExposeSpaceTarget
    ) {
        let spaceKey = target.spaceKey
        exposeCloseQueue.async { [weak self] in
            autoreleasepool {
                guard let self else { return }
                let releaseInFlight = {
                    _ = self.stateLock.withLock { $0.inFlightExposeSpaceKeys.remove(spaceKey) }
                }
                let stillActive = { [weak self] () -> Bool in
                    self?.isExposeSpaceCloseActive() ?? false
                }
                guard stillActive() else {
                    releaseInFlight()
                    return
                }
                if closer.closeSpace(target, shouldContinue: stillActive) {
                    self.stateLock.withLock { state in
                        state.inFlightExposeSpaceKeys.remove(spaceKey)
                        if state.lastExposeSpaceCloseTimeByKey.count >= 32 {
                            state.lastExposeSpaceCloseTimeByKey.removeAll(keepingCapacity: true)
                        }
                        state.lastExposeSpaceCloseTimeByKey[spaceKey] = MonotonicClock.uptimeSeconds()
                    }
                    if let callback = self.onExposeSpaceClosed {
                        DispatchQueue.main.async { callback(spaceKey) }
                    }
                    return
                }
                releaseInFlight()
            }
        }
    }
}
