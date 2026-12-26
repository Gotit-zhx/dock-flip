import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Handles minimized window discovery, batch/single restore, managed restore, other-space MRU restore,
/// and post-animation front-window drift confirmation.
package final class WindowRestorer: Sendable {
    private let eligibility: WindowEligibilityInspector
    private var spaceResolver: SpaceWindowResolving { eligibility.spaceResolver }
    private var minimizedRegistry: MinimizedWindowSpaceRegistry { eligibility.minimizedRegistry }
    private var axPort: AXSystemPort { eligibility.axPort }
    private var workspacePort: WorkspacePort { eligibility.workspacePort }
    private var waitScheduler: ActionWaitScheduling { eligibility.waitScheduler }

    package init(eligibility: WindowEligibilityInspector) {
        self.eligibility = eligibility
    }

    // MARK: - Prefetch

    package func prefetchMinimizedWindowsForRestore(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        guard shouldContinue(), pid != ProcessInfo.processInfo.processIdentifier,
            let app = workspacePort.runningApplication(pid: pid),
            !app.isTerminated, !app.isHidden
        else { return nil }
        return discoverMinimizedWindows(pid: pid, currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue)
    }

    package func prefetchOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot? {
        guard shouldContinue(), pid != ProcessInfo.processInfo.processIdentifier,
            let app = workspacePort.runningApplication(pid: pid),
            !app.isTerminated, !app.isHidden
        else { return nil }
        return discoverOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: shouldContinue)
    }

    // MARK: - Restore Entry Points

    package func restoreMinimizedWindowsDetailed(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        guard shouldContinue() else { return .cancelled }

        if pid == ProcessInfo.processInfo.processIdentifier {
            let restored = restoreSelfMinimizedWindows(
                restoreAll: restoreAll,
                currentSpaceOnly: currentSpaceOnly,
                shouldContinue: shouldContinue
            )
            return MinimizedRestoreResult(
                restoredAny: restored,
                expectedFrontWindow: nil,
                shouldReplayClick: shouldContinue()
            )
        }

        guard let app = workspacePort.runningApplication(pid: pid),
            !app.isTerminated, !app.isHidden
        else { return .cancelled }

        let spaces = currentSpaceOnly ? spaceResolver.activeSpaceIDs() : nil
        guard spaces?.isEmpty != true else { return .cancelled }
        guard
            let windows = prefetchedWindows
                ?? discoverMinimizedWindows(
                    pid: pid, currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue
                ), shouldContinue()
        else { return .cancelled }

        guard !windows.isEmpty else {
            guard let spaces,
                spaceResolver.activeSpaceIDs() == spaces,
                spaceResolver.onScreenWindowIDs(for: pid).isEmpty,
                shouldContinue()
            else { return .cancelled }
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        if let spaces, prefetchedWindows != nil {
            guard windows.allSatisfy({ eligibility.belongsToSpaces($0, pid: pid, spaces: spaces, allowManual: true) })
            else {
                return .cancelled
            }
        }
        return restoreWindows(
            pid: pid,
            windows: windows,
            restoreAll: restoreAll,
            spaces: spaces,
            focusOnCurrentSpace: currentSpaceOnly,
            shouldContinue: shouldContinue
        )
    }

    package func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult {
        guard shouldContinue(), pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
            minimizedRegistry.hasManagedWindows(pid: pid),
            let app = workspacePort.runningApplication(pid: pid),
            !app.isTerminated, !app.isHidden
        else { return .cancelled }

        let spaces = spaceResolver.activeSpaceIDs()
        let records = minimizedRegistry.managedWindows(for: pid, in: spaces)
        guard !records.isEmpty,
            let candidates = eligibility.managedCandidates(
                pid: pid, activeSpaces: spaces, action: .restore, shouldContinue: shouldContinue
            ),
            shouldContinue(), spaces == spaceResolver.activeSpaceIDs()
        else { return .cancelled }

        var targets: [CGWindowID: MinimizedWindowSpaceRegistry.ManagedWindow] = [:]
        for record in records {
            guard !candidates.unverified.contains(record.id) else { continue }
            guard let live = candidates.windows[record.id], CFEqual(live, record.element) else {
                minimizedRegistry.relinquish(pid: pid, batch: record.batch, element: record.element)
                continue
            }
            let liveSpaces = spaceResolver.spaces(for: record.id)
            if liveSpaces.isEmpty { continue }
            guard liveSpaces.contains(record.space) else {
                minimizedRegistry.relinquish(pid: pid, batch: record.batch, element: record.element)
                continue
            }
            targets[record.id] = record
        }
        guard !targets.isEmpty else { return .cancelled }

        return restoreWindows(
            pid: pid,
            windows: targets.values.map(\.element),
            restoreAll: true,
            spaces: spaces,
            focusOnCurrentSpace: true,
            managedTarget: { [weak self] window, id in
                guard let self, let id, let record = targets[id],
                    CFEqual(window, record.element),
                    self.spaceResolver.activeSpaceIDs() == spaces,
                    self.spaceResolver.ownerPID(of: window) == pid,
                    let current = self.workspacePort.runningApplication(pid: pid),
                    !current.isTerminated, !current.isHidden,
                    self.spaceResolver.spaces(for: id).contains(record.space)
                else { return false }
                return self.minimizedRegistry.stillManaged(record, pid: pid)
            },
            shouldContinue: shouldContinue
        )
    }

    package func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        prefetched: PrefetchedOtherSpaceMinimizedSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        guard shouldContinue(), pid != ProcessInfo.processInfo.processIdentifier,
            let app = workspacePort.runningApplication(pid: pid),
            !app.isTerminated, !app.isHidden
        else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        let snapshot: PrefetchedOtherSpaceMinimizedSnapshot?
        if let pref = prefetched, pref.pid == pid {
            snapshot = pref
        } else {
            snapshot = discoverOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: shouldContinue)
        }
        guard let resolved = snapshot, !resolved.targetSpaceMinimizedWindows.isEmpty else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        let targetSpaces: Set<UInt64> = [resolved.targetSpaceID]
        let active = spaceResolver.activeSpaceIDs()
        guard active == resolved.sourceSpaceIDs || active.contains(resolved.targetSpaceID) else { return .cancelled }
        let verified = resolved.targetSpaceMinimizedWindows
        guard verified.allSatisfy({ eligibility.belongsToSpaces($0, pid: pid, spaces: targetSpaces) }) else {
            return .cancelled
        }
        return restoreWindows(
            pid: pid,
            windows: verified,
            restoreAll: true,
            spaces: targetSpaces,
            focusOnCurrentSpace: false,
            shouldContinue: shouldContinue
        )
    }

    package func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) {
        guard shouldContinue(), pid != ProcessInfo.processInfo.processIdentifier else { return }
        guard let frontmost = workspacePort.frontmostApplication(),
            frontmost.processIdentifier == pid,
            !frontmost.isTerminated, !frontmost.isHidden
        else { return }

        let axApp = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(axApp, seconds: 0.25, port: axPort)

        let activeSpaces = currentSpaceOnly ? spaceResolver.activeSpaceIDs() : Set<UInt64>()
        let onScreenIDs = currentSpaceOnly ? spaceResolver.onScreenWindowIDs(for: pid) : Set<CGWindowID>()

        let (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
        guard listErr == .success,
            let currentWindows = windowsRef as? [AXUIElement],
            currentWindows.contains(where: { CFEqual($0, expectedFrontWindow) })
        else { return }

        let currentTop = currentWindows.first { win in
            guard currentSpaceOnly else { return true }
            guard let wid = spaceResolver.windowID(for: win) else { return false }
            return onScreenIDs.contains(wid)
        }
        guard let currentTop, !CFEqual(currentTop, expectedFrontWindow), shouldContinue() else { return }

        AXElementBridge.setTimeout(expectedFrontWindow, seconds: 0.25, port: axPort)
        let (minErr, minimizedRef) = axPort.copyAttributeValue(
            expectedFrontWindow, attribute: kAXMinimizedAttribute as CFString
        )
        guard minErr == .success,
            (minimizedRef as? NSNumber)?.boolValue == false,
            workspacePort.frontmostApplication()?.processIdentifier == pid
        else { return }

        if currentSpaceOnly {
            let wid = spaceResolver.windowID(for: expectedFrontWindow)
            let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
            guard
                SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
                    windowID: wid,
                    onScreenWindowIDs: onScreenIDs,
                    windowSpaces: winSpaces,
                    activeSpaces: activeSpaces
                ), shouldContinue()
            else { return }
            _ = spaceResolver.focusWindowOnCurrentSpace(
                pid: pid, window: expectedFrontWindow, windowID: wid, raiseWindow: true
            )
            return
        }

        guard shouldContinue() else { return }
        _ = axPort.setAttributeValue(
            expectedFrontWindow, attribute: kAXMainAttribute as CFString, value: kCFBooleanTrue)
        _ = axPort.performAction(expectedFrontWindow, action: kAXRaiseAction as CFString)
    }

    // MARK: - Restore Batch Pipeline

    private struct RestoreBatchOutcome {
        var restoredElements: [AXUIElement] = []
        var restoredWindowIDs: Set<CGWindowID> = []
        var abortedOrTimedOut = false
    }

    private func restoreWindows(
        pid: pid_t,
        windows: [AXUIElement],
        restoreAll: Bool,
        spaces: Set<UInt64>?,
        focusOnCurrentSpace: Bool,
        managedTarget: ((AXUIElement, CGWindowID?) -> Bool)? = nil,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        let targets = orderTargetsForRestore(
            pid: pid,
            windows: windows,
            restoreAll: restoreAll,
            spaces: spaces,
            focusOnCurrentSpace: focusOnCurrentSpace,
            isManaged: managedTarget != nil,
            shouldContinue: shouldContinue
        )
        guard !targets.isEmpty,
            !focusOnCurrentSpace || spaceResolver.activeSpaceIDs() == spaces
        else { return .cancelled }

        let outcome = executeRestoreBatch(
            targets: targets,
            pid: pid,
            spaces: spaces,
            focusOnCurrentSpace: focusOnCurrentSpace,
            managedTarget: managedTarget,
            shouldContinue: shouldContinue
        )
        return finalizeRestoreOutcome(
            outcome,
            pid: pid,
            spaces: spaces,
            focusOnCurrentSpace: focusOnCurrentSpace,
            shouldContinue: shouldContinue
        )
    }

    private func orderTargetsForRestore(
        pid: pid_t,
        windows: [AXUIElement],
        restoreAll: Bool,
        spaces: Set<UInt64>?,
        focusOnCurrentSpace: Bool,
        isManaged: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement] {
        let order = minimizedRegistry.restoreOrder(for: pid, in: spaces) { hint in
            guard !isManaged, focusOnCurrentSpace, spaces?.contains(hint.space) == true,
                shouldContinue(), let window = windows.first(where: { CFEqual($0, hint.element) }),
                spaceResolver.ownerPID(of: window) == pid,
                spaceResolver.windowID(for: window) == hint.id,
                spaceResolver.spaces(for: hint.id).contains(hint.space)
            else { return false }
            return eligibility.inspectWindowEligibility(window, requireMinimizedState: true) == .minimized
        }
        let ordered = WindowOrdering.orderedWindowsForRestore(
            currentMinimized: windows,
            recordedFrontToBack: order,
            equals: { CFEqual($0, $1) }
        )
        return restoreAll ? ordered : Array(ordered.prefix(1))
    }

    private func executeRestoreBatch(
        targets: [AXUIElement],
        pid: pid_t,
        spaces: Set<UInt64>?,
        focusOnCurrentSpace: Bool,
        managedTarget: ((AXUIElement, CGWindowID?) -> Bool)?,
        shouldContinue: () -> Bool
    ) -> RestoreBatchOutcome {
        let perWindowTimeout =
            (targets.count > 1)
            ? WindowEligibilityInspector.batchWindowActionTimeout
            : WindowEligibilityInspector.windowActionTimeout
        let batchStartNs = waitScheduler.uptimeNanoseconds()
        var deadline = batchStartNs + WindowEligibilityInspector.batchBudgetNanoseconds(for: targets.count)
        let hardDeadline = batchStartNs + WindowEligibilityInspector.animationBatchLimitNs
        var outcome = RestoreBatchOutcome()
        outcome.restoredElements.reserveCapacity(targets.count)
        var consecutiveTimeouts = 0
        var nextVerification = 1

        restoreLoop: for window in targets.reversed() {
            guard shouldContinue() else {
                outcome.abortedOrTimedOut = true
                break
            }
            if targets.count > 1, waitScheduler.uptimeNanoseconds() >= deadline {
                outcome.abortedOrTimedOut = true
                break
            }
            AXElementBridge.setTimeout(window, seconds: perWindowTimeout, port: axPort)
            func awaitProgress(_ pendingWrite: CGWindowID?) -> Bool {
                guard focusOnCurrentSpace, let spaces else { return false }
                return eligibility.waitForAnimations(
                    pid: pid,
                    confirmed: outcome.restoredWindowIDs,
                    pendingWrite: pendingWrite,
                    minimizing: false,
                    spaces: spaces,
                    deadline: &deadline,
                    hardDeadline: hardDeadline,
                    shouldContinue: shouldContinue
                )
            }

            let resolvedID: CGWindowID?
            switch preflightRestoreWindow(
                window,
                pid: pid,
                spaces: spaces,
                focusOnCurrentSpace: focusOnCurrentSpace,
                managedTarget: managedTarget,
                deadline: deadline,
                awaitProgress: { awaitProgress(nil) },
                shouldContinue: shouldContinue
            ) {
            case .proceed(let id):
                resolvedID = id
            case .skip(let aborted):
                if aborted { outcome.abortedOrTimedOut = true }
                continue restoreLoop
            case .abort:
                outcome.abortedOrTimedOut = true
                break restoreLoop
            }

            guard shouldContinue(), !focusOnCurrentSpace || spaceResolver.activeSpaceIDs() == spaces else {
                outcome.abortedOrTimedOut = true
                break
            }
            let err = axPort.setAttributeValue(
                window, attribute: kAXMinimizedAttribute as CFString, value: kCFBooleanFalse)
            var confirmed = err == .success
            if err == .cannotComplete, outcome.restoredElements.count >= nextVerification,
                consecutiveTimeouts == 0, focusOnCurrentSpace, let spaces
            {
                let waited = awaitProgress(resolvedID)
                guard shouldContinue(), spaceResolver.activeSpaceIDs() == spaces else {
                    outcome.abortedOrTimedOut = true
                    break
                }
                confirmed = eligibility.confirmTimedOutWrite(
                    window, id: resolvedID, pid: pid, activeSpaces: spaces,
                    minimized: false, waitedForAnimation: waited, deadline: deadline,
                    shouldContinue: shouldContinue
                )
                nextVerification = confirmed ? outcome.restoredElements.count + 3 : .max
            }

            if confirmed {
                outcome.restoredElements.append(window)
                if let id = resolvedID { outcome.restoredWindowIDs.insert(id) }
                consecutiveTimeouts = 0
            } else if err == .cannotComplete {
                consecutiveTimeouts += 1
                outcome.abortedOrTimedOut = true
                if consecutiveTimeouts >= WindowEligibilityInspector.maxConsecutiveBatchTimeouts { break }
            } else {
                consecutiveTimeouts = 0
            }
        }
        return outcome
    }

    private enum RestorePreflight {
        case proceed(CGWindowID?)
        case skip(aborted: Bool)
        case abort
    }

    private func preflightRestoreWindow(
        _ window: AXUIElement,
        pid: pid_t,
        spaces: Set<UInt64>?,
        focusOnCurrentSpace: Bool,
        managedTarget: ((AXUIElement, CGWindowID?) -> Bool)?,
        deadline: UInt64,
        awaitProgress: () -> Bool,
        shouldContinue: () -> Bool
    ) -> RestorePreflight {
        var id = spaceResolver.windowID(for: window)
        if let managedTarget {
            var status = id == nil ? .uncertain : eligibility.inspectWindowEligibility(window)
            if status == .uncertain, awaitProgress() {
                guard shouldContinue(), waitScheduler.uptimeNanoseconds() < deadline,
                    spaceResolver.activeSpaceIDs() == spaces
                else { return .abort }
                id = spaceResolver.windowID(for: window)
                status = eligibility.inspectWindowEligibility(window)
            }
            if status == .modal { return .abort }
            guard status == .minimized, managedTarget(window, id) else { return .skip(aborted: false) }
            return .proceed(id)
        }

        if let spaces {
            if id == nil {
                _ = awaitProgress()
                guard shouldContinue(),
                    let liveID = spaceResolver.windowID(for: window),
                    eligibility.inspectWindowEligibility(window) == .minimized
                else {
                    return .skip(aborted: true)
                }
                id = liveID
            }
            guard spaceResolver.ownerPID(of: window) == pid,
                eligibility.belongsToSpaces(
                    window, pid: pid, spaces: spaces, allowManual: focusOnCurrentSpace, knownID: id
                )
            else {
                return .skip(aborted: true)
            }
        }
        return .proceed(id)
    }

    private func finalizeRestoreOutcome(
        _ outcome: RestoreBatchOutcome,
        pid: pid_t,
        spaces: Set<UInt64>?,
        focusOnCurrentSpace: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        guard let front = outcome.restoredElements.last else { return .cancelled }
        minimizedRegistry.removeRestored(
            pid: pid, windowIDs: outcome.restoredWindowIDs, elements: outcome.restoredElements)
        let mayFocus = shouldContinue() && (!focusOnCurrentSpace || spaceResolver.activeSpaceIDs() == spaces)
        if mayFocus && focusOnCurrentSpace {
            _ = spaceResolver.focusWindowOnCurrentSpace(
                pid: pid,
                window: front,
                windowID: spaceResolver.windowID(for: front),
                raiseWindow: outcome.restoredElements.count == 1
            )
        }
        let expectedFront = (mayFocus && !outcome.abortedOrTimedOut && outcome.restoredElements.count > 1) ? front : nil
        var result = MinimizedRestoreResult(restoredAny: true, expectedFrontWindow: expectedFront)
        result.restoredWindowIDs = outcome.restoredWindowIDs
        return result
    }

    // MARK: - Discovery

    private func discoverMinimizedWindows(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        let axApp = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(axApp, seconds: WindowEligibilityInspector.appActionTimeout, port: axPort)

        var (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
        if listErr == .cannotComplete {
            guard
                waitScheduler.wait(
                    nanoseconds: WindowEligibilityInspector.coldStartRetryDelayNs,
                    shouldContinue: shouldContinue
                )
            else { return nil }
            (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
        }

        guard shouldContinue(), listErr == .success, let candidates = windowsRef as? [AXUIElement],
            !candidates.contains(where: { CFEqual($0, axApp) })
        else { return nil }
        guard !candidates.isEmpty else { return [] }

        let spaceScan: WindowServerSpaceScan? = currentSpaceOnly ? spaceResolver.scanWindowServerSpaces(for: pid) : nil
        guard spaceScan?.activeSpaceIDs.isEmpty != true else { return nil }

        var minimizedWindows: [AXUIElement] = []
        var uncertain = false
        minimizedWindows.reserveCapacity(candidates.count)
        for window in candidates {
            guard shouldContinue() else { return nil }
            guard let minimized = eligibility.isWindowMinimized(window, shouldContinue: shouldContinue) else {
                uncertain = true
                break
            }
            guard minimized else { continue }
            if let scan = spaceScan {
                let wid = spaceResolver.windowID(for: window)
                let recordedSpace = minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window)
                guard wid != nil || recordedSpace != nil else {
                    uncertain = true
                    continue
                }
                let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
                guard
                    SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                        windowSpaces: winSpaces,
                        activeSpaces: scan.activeSpaceIDs,
                        recordedSpace: recordedSpace,
                        hasWindowOnOtherSpace: scan.hasWindowOnOtherSpace
                    )
                else {
                    if winSpaces.isEmpty && recordedSpace == nil { uncertain = true }
                    continue
                }
            }
            minimizedWindows.append(window)
        }
        guard shouldContinue() else { return nil }
        return uncertain && minimizedWindows.isEmpty ? nil : minimizedWindows
    }

    private func discoverOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot? {
        let axApp = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(axApp, seconds: WindowEligibilityInspector.appActionTimeout, port: axPort)

        var (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
        var candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []

        if candidates.isEmpty && listErr == .cannotComplete {
            guard
                waitScheduler.wait(
                    nanoseconds: WindowEligibilityInspector.coldStartRetryDelayNs,
                    shouldContinue: shouldContinue
                )
            else { return nil }
            (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
            candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []
        }

        guard shouldContinue(), !candidates.isEmpty else { return nil }
        let activeSpaces = spaceResolver.activeSpaceIDs()
        guard !activeSpaces.isEmpty else { return nil }

        var minimizedEntries: [(window: AXUIElement, spaceID: UInt64?)] = []
        minimizedEntries.reserveCapacity(candidates.count)
        for window in candidates {
            guard shouldContinue() else { return nil }
            let status = eligibility.inspectWindowEligibility(window, shouldContinue: shouldContinue)
            if status == .ignored { continue }
            guard status == .minimized, shouldContinue() else { return nil }

            let wid = spaceResolver.windowID(for: window)
            let liveSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
            guard liveSpaces.isDisjoint(with: activeSpaces) else { return nil }
            let resolvedSpace =
                liveSpaces.min()
                ?? minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window)
            if let sid = resolvedSpace, activeSpaces.contains(sid) { return nil }
            minimizedEntries.append((window: window, spaceID: resolvedSpace))
        }

        guard shouldContinue(), !minimizedEntries.isEmpty else { return nil }
        let timestamps = minimizedRegistry.lastMinimizedTimestamps(for: pid)
        guard
            let targetSpaceID = SpaceWindowResolver.selectMRUMinimizedSpace(
                minimizedWindowSpacesInOrder: minimizedEntries.map(\.spaceID),
                lastMinimizedTimestampBySpace: timestamps
            )
        else { return nil }

        let targetWindows = minimizedEntries.filter { $0.spaceID == targetSpaceID }.map(\.window)
        guard !targetWindows.isEmpty else { return nil }

        return PrefetchedOtherSpaceMinimizedSnapshot(
            pid: pid,
            targetSpaceID: targetSpaceID,
            sourceSpaceIDs: activeSpaces,
            targetSpaceMinimizedWindows: targetWindows
        )
    }

    // MARK: - Self-Process Restore (Zero DispatchQueue.main.sync)

    private func restoreSelfMinimizedWindows(
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> Bool {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let activeSpaces = currentSpaceOnly ? spaceResolver.activeSpaceIDs() : Set<UInt64>()
        if Thread.isMainThread {
            guard shouldContinue() else { return false }
            return MainActor.assumeIsolated {
                Self.restoreSelfOnMain(
                    selfPID: selfPID,
                    restoreAll: restoreAll,
                    currentSpaceOnly: currentSpaceOnly,
                    activeSpaces: activeSpaces,
                    minimizedRegistry: minimizedRegistry
                )
            }
        }
        let registry = minimizedRegistry
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                _ = Self.restoreSelfOnMain(
                    selfPID: selfPID,
                    restoreAll: restoreAll,
                    currentSpaceOnly: currentSpaceOnly,
                    activeSpaces: activeSpaces,
                    minimizedRegistry: registry
                )
            }
        }
        return false
    }

    @MainActor
    private static func restoreSelfOnMain(
        selfPID: pid_t,
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        activeSpaces: Set<UInt64>,
        minimizedRegistry: MinimizedWindowSpaceRegistry
    ) -> Bool {
        guard let nsApp = NSApp else { return false }
        let minimized = nsApp.windows.filter { window in
            guard window.isMiniaturized && window.level == .normal else { return false }
            if currentSpaceOnly {
                if window.isOnActiveSpace { return true }
                let wid = CGWindowID(window.windowNumber)
                if wid != 0,
                    let recorded = minimizedRegistry.recordedSpaceID(for: selfPID, windowID: wid),
                    activeSpaces.contains(recorded)
                {
                    return true
                }
                return false
            }
            return true
        }
        guard let first = minimized.first else { return false }
        let targets: [NSWindow]
        if restoreAll {
            targets = minimized
        } else {
            // NSApp.windows 的顺序与收起顺序无关，优先还原刚由 DockFlip 收起的窗口。
            let latest = minimizedRegistry.recordedWindowIDs(for: selfPID, in: activeSpaces).first
            targets = [minimized.first { CGWindowID($0.windowNumber) == latest } ?? first]
        }
        var restoredIDs = Set<CGWindowID>()
        var restoredAny = false
        for window in targets {
            window.deminiaturize(nil)
            restoredAny = true
            let wid = CGWindowID(window.windowNumber)
            if wid != 0 { restoredIDs.insert(wid) }
        }
        if !restoredIDs.isEmpty {
            minimizedRegistry.removeRestored(
                pid: selfPID,
                windowIDs: restoredIDs,
                in: currentSpaceOnly && !activeSpaces.isEmpty ? activeSpaces : nil
            )
        }
        if restoredAny {
            nsApp.activate(ignoringOtherApps: true)
        }
        return restoredAny
    }
}
