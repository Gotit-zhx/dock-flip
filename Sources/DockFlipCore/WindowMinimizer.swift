import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Handles hiding, window minimization, managed-batch minimization, menu-bar fallback, and bounce recovery.
package final class WindowMinimizer: Sendable {
    private enum MinimizeWindowResult {
        case succeeded
        case writeTimedOut
        case timedOut
        case cancelled
        case failed
    }

    private struct MinimizeOutcome {
        let succeeded: Bool
        let minimizedWindows: [AXUIElement]
        let allowFallbackToHide: Bool

        static var cancelled: MinimizeOutcome {
            MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }
    }

    private struct WindowTargetInfo {
        let window: AXUIElement
        let wid: CGWindowID?
        let spaceID: UInt64?
    }

    private struct BatchExecutionResult {
        var minimizedBackToFront: [WindowTargetInfo] = []
        var unconfirmedInFront: [CGWindowID: [MinimizedWindowSpaceRegistry.OrderHint]] = [:]
        var interrupted = false
    }

    private static let menuBarActionTimeout: Float = 0.25

    private let eligibility: WindowEligibilityInspector
    private var spaceResolver: SpaceWindowResolving { eligibility.spaceResolver }
    private var minimizedRegistry: MinimizedWindowSpaceRegistry { eligibility.minimizedRegistry }
    private var axPort: AXSystemPort { eligibility.axPort }
    private var workspacePort: WorkspacePort { eligibility.workspacePort }
    private var waitScheduler: ActionWaitScheduling { eligibility.waitScheduler }

    package init(eligibility: WindowEligibilityInspector) {
        self.eligibility = eligibility
    }

    package static func classifyMinimizeMenuShortcut(
        cmdChar: String?,
        cmdModifiers: Int?
    ) -> MenuMinimizeShortcutKind? {
        guard let char = cmdChar?.trimmingCharacters(in: .whitespacesAndNewlines),
            char.caseInsensitiveCompare("M") == .orderedSame
        else {
            return nil
        }
        switch cmdModifiers ?? 0 {
        case 0: return .single
        case 2: return .all
        default: return nil
        }
    }

    // MARK: - Public Operations

    package func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        guard shouldContinue(), pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        guard let app = workspacePort.runningApplication(pid: pid),
            !app.isTerminated, !app.isHidden
        else { return nil }

        let axApp = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(axApp, seconds: WindowEligibilityInspector.appActionTimeout, port: axPort)

        let discovery = discoverMinimizableWindows(
            for: axApp,
            pid: pid,
            scope: scope,
            currentSpaceOnly: currentSpaceOnly,
            shouldContinue: shouldContinue
        )
        guard shouldContinue() else { return nil }
        return discovery.isActionable ? discovery : nil
    }

    package func minimizeManagedWindows(
        pid: pid_t,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        guard shouldContinue(), pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
            let app = workspacePort.runningApplication(pid: pid),
            !app.isTerminated, !app.isHidden
        else { return nil }
        if let prefetchedMinimize {
            guard prefetchedMinimize.pid == pid,
                prefetchedMinimize.currentSpaceOnly,
                prefetchedMinimize.scope == .allWindows
            else { return nil }
        }
        let batch = minimizedRegistry.beginManagedBatch(pid: pid)
        defer { minimizedRegistry.endManagedBatch(pid: pid, batch: batch) }

        let result = minimizeWindows(
            pid: pid,
            scope: .allWindows,
            currentSpaceOnly: true,
            prefetched: prefetchedMinimize,
            managedBatch: batch,
            shouldContinue: { [weak self] in
                guard let self, shouldContinue(),
                    self.minimizedRegistry.isCurrent(pid: pid, batch: batch),
                    let current = self.workspacePort.runningApplication(pid: pid),
                    !current.isTerminated, !current.isHidden
                else { return false }
                return true
            }
        )
        guard result.succeeded else { return nil }
        return FlipReceipt(pid: pid, appliedAction: .minimize, minimizedAXWindows: result.minimizedWindows)
    }

    package func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        guard shouldContinue() else { return nil }

        if pid == ProcessInfo.processInfo.processIdentifier {
            return flipSelf(
                action: action,
                minimizeScope: minimizeScope,
                fallbackToHide: fallbackToHide,
                currentSpaceOnly: currentSpaceOnly,
                shouldContinue: shouldContinue
            )
        }

        guard let app = workspacePort.runningApplication(pid: pid), !app.isTerminated else { return nil }

        switch action {
        case .hide:
            guard shouldContinue(), hideApplication(pid: pid) else { return nil }
            return FlipReceipt(pid: pid, appliedAction: .hide)
        case .cycle:
            guard !app.isHidden else { return nil }
            return cycleVisibleWindows(pid: pid, shouldContinue: shouldContinue)
        case .minimize:
            let reusablePrefetch = prefetchedMinimize.flatMap { pref -> PrefetchedMinimizeSnapshot? in
                guard pref.pid == pid, pref.scope == minimizeScope,
                    pref.currentSpaceOnly == currentSpaceOnly, pref.isActionable
                else { return nil }
                return pref
            }
            let outcome = minimizeWindows(
                pid: pid,
                scope: minimizeScope,
                currentSpaceOnly: currentSpaceOnly,
                prefetched: reusablePrefetch,
                shouldContinue: shouldContinue
            )
            if outcome.succeeded {
                return FlipReceipt(pid: pid, appliedAction: .minimize, minimizedAXWindows: outcome.minimizedWindows)
            }
            if outcome.allowFallbackToHide, fallbackToHide, shouldContinue(), hideApplication(pid: pid) {
                return FlipReceipt(pid: pid, appliedAction: .hide)
            }
            return nil
        }
    }

    package func recoverIfBounced(receipt: FlipReceipt, shouldContinue: () -> Bool) -> Bool {
        guard shouldContinue(), receipt.pid != ProcessInfo.processInfo.processIdentifier else { return false }

        guard let frontmost = workspacePort.frontmostApplication(),
            frontmost.processIdentifier == receipt.pid,
            !frontmost.isTerminated, !frontmost.isHidden
        else {
            return false
        }

        switch receipt.appliedAction {
        case .cycle:
            return false
        case .hide:
            guard shouldContinue() else { return false }
            return hideApplication(pid: receipt.pid)
        case .minimize:
            guard !receipt.minimizedAXWindows.isEmpty else { return false }
            var recovered = false
            for window in receipt.minimizedAXWindows.reversed() {
                guard shouldContinue() else { return recovered }
                AXElementBridge.setTimeout(window, seconds: 0.25, port: axPort)
                let (err, minimizedRef) = axPort.copyAttributeValue(
                    window, attribute: kAXMinimizedAttribute as CFString)
                if err == .success, let isMinimized = (minimizedRef as? NSNumber)?.boolValue, !isMinimized {
                    guard shouldContinue() else { return recovered }
                    if minimizeWindowWithStatus(
                        window,
                        timeout: WindowEligibilityInspector.windowActionTimeout,
                        pid: receipt.pid,
                        shouldContinue: shouldContinue
                    ) == .succeeded {
                        recovered = true
                    }
                }
            }
            return recovered
        }
    }

    private func cycleVisibleWindows(pid: pid_t, shouldContinue: () -> Bool) -> FlipReceipt? {
        let spaces = spaceResolver.activeSpaceIDs()
        guard
            let candidates = eligibility.managedCandidates(
                pid: pid, activeSpaces: spaces, action: .cycle, shouldContinue: shouldContinue
            ), candidates.unverified.isEmpty,
            let focused = candidates.focused,
            let currentID = spaceResolver.windowID(for: focused),
            let current = candidates.windows[currentID], CFEqual(current, focused),
            let nextID = WindowOrdering.nextWindowID(after: currentID, in: candidates.windows.keys),
            let target = candidates.windows[nextID],
            shouldContinue()
        else { return nil }

        if nextID != currentID {
            let status = eligibility.inspectWindowEligibility(
                target, requireMinimizedState: true, shouldContinue: shouldContinue)
            guard status == .eligible, shouldContinue(),
                spaceResolver.ownerPID(of: target) == pid, spaceResolver.windowID(for: target) == nextID,
                spaceResolver.activeSpaceIDs() == spaces,
                !spaceResolver.spaces(for: nextID).isDisjoint(with: spaces),
                spaceResolver.onScreenWindowIDs(for: pid).contains(nextID),
                let front = workspacePort.frontmostApplication(), front.processIdentifier == pid,
                !front.isHidden, !front.isTerminated, shouldContinue(),
                spaceResolver.focusWindowOnCurrentSpace(pid: pid, window: target, windowID: nextID, raiseWindow: true)
            else { return nil }
            return FlipReceipt(pid: pid, appliedAction: .cycle)
        }

        // 只认领本次收起的唯一窗口，避免下一次点击展开用户手动最小化的窗口。
        guard let space = spaceResolver.spaces(for: nextID).intersection(spaces).min(),
            spaceResolver.onScreenWindowIDs(for: pid).contains(nextID)
        else { return nil }
        let batch = minimizedRegistry.beginManagedBatch(pid: pid)
        defer { minimizedRegistry.endManagedBatch(pid: pid, batch: batch) }
        func currentBatch() -> Bool { shouldContinue() && minimizedRegistry.isCurrent(pid: pid, batch: batch) }
        let result = executeMinimizeBatch(
            targets: [WindowTargetInfo(window: target, wid: nextID, spaceID: space)],
            pid: pid, currentSpaceOnly: true, isUncertain: false, activeSpaces: spaces,
            managedBatch: batch, shouldContinue: currentBatch
        )
        guard !result.minimizedBackToFront.isEmpty else { return nil }
        let outcome = recordMinimizeOutcome(
            execution: result, pid: pid, managedBatch: batch, shouldContinue: currentBatch)
        return FlipReceipt(pid: pid, appliedAction: .minimize, minimizedAXWindows: outcome.minimizedWindows)
    }

    // MARK: - Self-Process Handling (Zero DispatchQueue.main.sync)

    private func flipSelf(
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let primarySpaceID = currentSpaceOnly ? spaceResolver.primaryActiveSpaceID() : nil
        if Thread.isMainThread {
            guard shouldContinue() else { return nil }
            return MainActor.assumeIsolated {
                Self.performSelfFlipOnMainStandalone(
                    selfPID: selfPID,
                    action: action,
                    minimizeScope: minimizeScope,
                    fallbackToHide: fallbackToHide,
                    currentSpaceOnly: currentSpaceOnly,
                    primarySpaceID: primarySpaceID,
                    minimizedRegistry: minimizedRegistry
                )
            }
        }
        let registry = minimizedRegistry
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                _ = Self.performSelfFlipOnMainStandalone(
                    selfPID: selfPID,
                    action: action,
                    minimizeScope: minimizeScope,
                    fallbackToHide: fallbackToHide,
                    currentSpaceOnly: currentSpaceOnly,
                    primarySpaceID: primarySpaceID,
                    minimizedRegistry: registry
                )
            }
        }
        return action == .hide ? FlipReceipt(pid: selfPID, appliedAction: .hide) : nil
    }

    @MainActor
    private static func performSelfFlipOnMainStandalone(
        selfPID: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        primarySpaceID: UInt64?,
        minimizedRegistry: MinimizedWindowSpaceRegistry,
        shouldContinue: () -> Bool = { true }
    ) -> FlipReceipt? {
        guard let nsApp = NSApp else { return nil }
        switch action {
        case .hide:
            nsApp.hide(nil)
            return FlipReceipt(pid: selfPID, appliedAction: .hide)
        case .minimize, .cycle:
            return minimizeSelfWindowsOnMain(
                nsApp: nsApp,
                selfPID: selfPID,
                cycle: action == .cycle,
                minimizeScope: minimizeScope,
                fallbackToHide: action == .minimize && fallbackToHide,
                currentSpaceOnly: action == .cycle || currentSpaceOnly,
                primarySpaceID: primarySpaceID,
                minimizedRegistry: minimizedRegistry,
                shouldContinue: shouldContinue
            )
        }
    }

    @MainActor
    private static func minimizeSelfWindowsOnMain(
        nsApp: NSApplication,
        selfPID: pid_t,
        cycle: Bool,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        primarySpaceID: UInt64?,
        minimizedRegistry: MinimizedWindowSpaceRegistry,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        let minDim = DockFlipConstants.minimumWindowDimension
        let eligible = nsApp.orderedWindows.filter { window in
            window.isVisible
                && !window.isMiniaturized
                && !window.styleMask.contains(.fullScreen)
                && (cycle ? window.canBecomeKey : window.styleMask.contains(.miniaturizable))
                && window.level == .normal
                && window.frame.width >= minDim
                && window.frame.height >= minDim
                && (!currentSpaceOnly || window.isOnActiveSpace)
        }
        if cycle {
            guard nsApp.modalWindow == nil, let front = nsApp.keyWindow, front.attachedSheet == nil,
                let next = WindowOrdering.nextWindowID(after: front.windowNumber, in: eligible.map(\.windowNumber)),
                let target = eligible.first(where: { $0.windowNumber == next }), shouldContinue()
            else { return nil }
            if target !== front {
                target.makeKeyAndOrderFront(nil)
                return FlipReceipt(pid: selfPID, appliedAction: .cycle)
            }
            guard front.styleMask.contains(.miniaturizable) else { return nil }
        }
        let targets = minimizeScope == .frontWindowOnly ? (eligible.first.map { [$0] } ?? []) : eligible
        if !targets.isEmpty {
            var minimizedIDs: [CGWindowID] = []
            for window in targets.reversed() {
                guard shouldContinue() else { break }
                let wid = CGWindowID(window.windowNumber)
                window.miniaturize(nil)
                if wid != 0 { minimizedIDs.append(wid) }
            }
            guard !minimizedIDs.isEmpty else { return nil }
            if let spaceID = primarySpaceID {
                minimizedRegistry.recordMinimizedWindowIDs(
                    pid: selfPID,
                    spaceID: spaceID,
                    frontToBackWindowIDs: Array(minimizedIDs.reversed())
                )
            }
            return FlipReceipt(pid: selfPID, appliedAction: .minimize)
        }

        let hasAlreadyMinimized = nsApp.windows.contains {
            $0.isMiniaturized && $0.level == .normal && (!currentSpaceOnly || $0.isOnActiveSpace)
        }
        let hasWindowOnOtherSpace =
            currentSpaceOnly
            && nsApp.windows.contains {
                $0.isVisible && !$0.isMiniaturized && $0.level == .normal && !$0.isOnActiveSpace
            }
        if !hasAlreadyMinimized, !hasWindowOnOtherSpace, fallbackToHide {
            nsApp.hide(nil)
            return FlipReceipt(pid: selfPID, appliedAction: .hide)
        }
        return nil
    }

    @discardableResult
    private func hideApplication(pid: pid_t) -> Bool {
        guard workspacePort.frontmostApplication()?.processIdentifier == pid else { return false }
        if workspacePort.hideApplication(pid: pid) {
            return true
        }
        let axApp = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(axApp, seconds: 0.35, port: axPort)
        guard workspacePort.frontmostApplication()?.processIdentifier == pid else { return false }
        return axPort.setAttributeValue(axApp, attribute: kAXHiddenAttribute as CFString, value: kCFBooleanTrue)
            == .success
    }

    // MARK: - Minimize Batch Pipeline

    private func minimizeWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        prefetched: PrefetchedMinimizeSnapshot?,
        managedBatch: MinimizedWindowSpaceRegistry.ManagedBatch? = nil,
        shouldContinue: () -> Bool
    ) -> MinimizeOutcome {
        guard shouldContinue() else { return .cancelled }

        let axApp = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(axApp, seconds: WindowEligibilityInspector.appActionTimeout, port: axPort)

        let discovery =
            prefetched
            ?? discoverMinimizableWindows(
                for: axApp,
                pid: pid,
                scope: scope,
                currentSpaceOnly: currentSpaceOnly,
                shouldContinue: shouldContinue
            )
        let activeSpaces = spaceResolver.activeSpaceIDs()
        guard shouldContinue(),
            !currentSpaceOnly || (!activeSpaces.isEmpty && activeSpaces == discovery.activeSpaceIDs)
        else {
            return .cancelled
        }

        guard
            let targets = prepareMinimizeTargets(
                axApp: axApp,
                pid: pid,
                scope: scope,
                currentSpaceOnly: currentSpaceOnly,
                prefetched: prefetched,
                discovery: discovery,
                activeSpaces: activeSpaces,
                managedBatch: managedBatch,
                shouldContinue: shouldContinue
            )
        else {
            return .cancelled
        }

        let execution = executeMinimizeBatch(
            targets: targets,
            pid: pid,
            currentSpaceOnly: currentSpaceOnly,
            isUncertain: discovery.isUncertain,
            activeSpaces: activeSpaces,
            managedBatch: managedBatch,
            shouldContinue: shouldContinue
        )

        if !execution.minimizedBackToFront.isEmpty {
            return recordMinimizeOutcome(
                execution: execution,
                pid: pid,
                managedBatch: managedBatch,
                shouldContinue: shouldContinue
            )
        }

        return handleEmptyMinimizeOutcome(
            axApp: axApp,
            pid: pid,
            scope: scope,
            currentSpaceOnly: currentSpaceOnly,
            discovery: discovery,
            targetWindows: targets.map(\.window),
            managedBatch: managedBatch,
            interrupted: execution.interrupted,
            shouldContinue: shouldContinue
        )
    }

    private func prepareMinimizeTargets(
        axApp: AXUIElement,
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        prefetched: PrefetchedMinimizeSnapshot?,
        discovery: PrefetchedMinimizeSnapshot,
        activeSpaces: Set<UInt64>,
        managedBatch: MinimizedWindowSpaceRegistry.ManagedBatch?,
        shouldContinue: () -> Bool
    ) -> [WindowTargetInfo]? {
        var targetWindows = discovery.eligibleWindows
        if managedBatch != nil {
            guard !targetWindows.isEmpty,
                let candidates = eligibility.managedCandidates(
                    pid: pid, activeSpaces: activeSpaces, action: .minimize, shouldContinue: shouldContinue
                )
            else { return nil }
            var selected = Set<CGWindowID>()
            targetWindows = targetWindows.filter { window in
                guard let wid = spaceResolver.windowID(for: window),
                    let live = candidates.windows[wid],
                    CFEqual(live, window),
                    selected.insert(wid).inserted
                else { return false }
                return true
            }
            guard !targetWindows.isEmpty else { return nil }
        }

        if prefetched != nil, scope == .frontWindowOnly, let target = targetWindows.first {
            let (result, focused) = axPort.copyAttributeValue(axApp, attribute: kAXFocusedWindowAttribute as CFString)
            if result.isTransient { return nil }
            if result == .success, let focused, !CFEqual(target, focused) { return nil }
        }

        let fallbackSpaceID = spaceResolver.primaryActiveSpaceID()
        var infos: [WindowTargetInfo] = []
        infos.reserveCapacity(targetWindows.count)
        for window in targetWindows {
            let wid = spaceResolver.windowID(for: window)
            let cached = wid.flatMap { discovery.windowSpacesByID[$0] }
            let live = wid.map { spaceResolver.spaces(for: $0) } ?? []
            if currentSpaceOnly {
                guard let wid, cached != nil else { return nil }
                if live.isEmpty {
                    guard spaceResolver.onScreenWindowIDs(for: pid).contains(wid) else { return nil }
                } else if live.isDisjoint(with: activeSpaces) {
                    return nil
                }
            }
            let knownSpace = live.intersection(activeSpaces).min() ?? live.min() ?? cached ?? fallbackSpaceID
            infos.append(WindowTargetInfo(window: window, wid: wid, spaceID: knownSpace))
        }
        return shouldContinue() ? infos : nil
    }

    private func executeMinimizeBatch(
        targets: [WindowTargetInfo],
        pid: pid_t,
        currentSpaceOnly: Bool,
        isUncertain: Bool,
        activeSpaces: Set<UInt64>,
        managedBatch: MinimizedWindowSpaceRegistry.ManagedBatch?,
        shouldContinue: () -> Bool
    ) -> BatchExecutionResult {
        let perWindowTimeout =
            (targets.count > 1)
            ? WindowEligibilityInspector.batchWindowActionTimeout
            : WindowEligibilityInspector.windowActionTimeout
        let batchStartNs = waitScheduler.uptimeNanoseconds()
        var deadline = batchStartNs + WindowEligibilityInspector.batchBudgetNanoseconds(for: targets.count)
        let hardDeadline = batchStartNs + WindowEligibilityInspector.animationBatchLimitNs
        var result = BatchExecutionResult()
        result.minimizedBackToFront.reserveCapacity(targets.count)
        var consecutiveTimeouts = 0
        var nextVerification = 1

        writeBatch: for info in targets.reversed() {
            if targets.count > 1, waitScheduler.uptimeNanoseconds() >= deadline {
                result.interrupted = true
                break
            }
            func awaitProgress(_ pendingWrite: CGWindowID?) -> Bool {
                eligibility.waitForAnimations(
                    pid: pid,
                    confirmed: Set(result.minimizedBackToFront.compactMap(\.wid)),
                    pendingWrite: pendingWrite,
                    minimizing: true,
                    spaces: activeSpaces,
                    deadline: &deadline,
                    hardDeadline: hardDeadline,
                    shouldContinue: shouldContinue
                )
            }
            let preflight = validateBeforeMinimizeWrite(
                info: info,
                pid: pid,
                currentSpaceOnly: currentSpaceOnly,
                activeSpaces: activeSpaces,
                isManaged: managedBatch != nil,
                awaitProgress: { awaitProgress(nil) },
                shouldContinue: shouldContinue
            )
            switch preflight {
            case .proceed: break
            case .skip(let markInterrupted):
                if markInterrupted { result.interrupted = true }
                continue
            case .abort(let markInterrupted):
                if markInterrupted { result.interrupted = true }
                break writeBatch
            }

            var outcome = minimizeWindowWithStatus(
                info.window, timeout: perWindowTimeout, pid: pid, shouldContinue: shouldContinue
            )
            if outcome == .writeTimedOut, result.minimizedBackToFront.count >= nextVerification,
                consecutiveTimeouts == 0, currentSpaceOnly, !isUncertain
            {
                let waited = awaitProgress(info.wid)
                guard shouldContinue(), spaceResolver.activeSpaceIDs() == activeSpaces else {
                    result.interrupted = true
                    break
                }
                if eligibility.confirmTimedOutWrite(
                    info.window, id: info.wid, pid: pid, activeSpaces: activeSpaces,
                    expectedSpace: info.spaceID, minimized: true, waitedForAnimation: waited,
                    deadline: deadline, shouldContinue: shouldContinue
                ) {
                    outcome = .succeeded
                    nextVerification = result.minimizedBackToFront.count + 3
                } else {
                    nextVerification = .max
                }
            }

            switch outcome {
            case .succeeded:
                result.minimizedBackToFront.append(info)
                consecutiveTimeouts = 0
            case .timedOut, .writeTimedOut:
                if outcome == .writeTimedOut, currentSpaceOnly, managedBatch == nil,
                    let behind = result.minimizedBackToFront.last?.wid, let id = info.wid, let space = info.spaceID
                {
                    result.unconfirmedInFront[behind, default: []].append(
                        .init(id: id, element: info.window, space: space)
                    )
                }
                consecutiveTimeouts += 1
                result.interrupted = true
            case .cancelled:
                result.interrupted = true
                break writeBatch
            case .failed:
                consecutiveTimeouts = 0
            }

            if consecutiveTimeouts >= WindowEligibilityInspector.maxConsecutiveBatchTimeouts {
                break
            }
        }
        return result
    }

    private enum PreflightDecision {
        case proceed
        case skip(interrupted: Bool)
        case abort(interrupted: Bool)
    }

    private func validateBeforeMinimizeWrite(
        info: WindowTargetInfo,
        pid: pid_t,
        currentSpaceOnly: Bool,
        activeSpaces: Set<UInt64>,
        isManaged: Bool,
        awaitProgress: () -> Bool,
        shouldContinue: () -> Bool
    ) -> PreflightDecision {
        if isManaged {
            guard shouldContinue(), spaceResolver.activeSpaceIDs() == activeSpaces else {
                return .abort(interrupted: false)
            }
            var currentID = spaceResolver.windowID(for: info.window)
            var status =
                currentID == nil
                ? .uncertain : eligibility.inspectWindowEligibility(info.window, requireMinimizedState: true)
            if status == .uncertain, awaitProgress() {
                currentID = spaceResolver.windowID(for: info.window)
                status = eligibility.inspectWindowEligibility(info.window, requireMinimizedState: true)
            }
            guard let id = info.wid, let space = info.spaceID,
                spaceResolver.ownerPID(of: info.window) == pid,
                currentID == id, spaceResolver.activeSpaceIDs() == activeSpaces,
                spaceResolver.spaces(for: id).contains(space)
            else {
                return .skip(interrupted: false)
            }
            if status == .modal || status == .uncertain { return .abort(interrupted: false) }
            return status == .eligible ? .proceed : .skip(interrupted: false)
        }

        if currentSpaceOnly {
            guard let id = info.wid, spaceResolver.ownerPID(of: info.window) == pid else {
                return .skip(interrupted: true)
            }
            let live = spaceResolver.spaces(for: id)
            let stillLocal =
                live.isEmpty
                ? spaceResolver.onScreenWindowIDs(for: pid).contains(id)
                : !live.isDisjoint(with: activeSpaces)
            guard stillLocal else { return .skip(interrupted: true) }
            if spaceResolver.activeSpaceIDs() != activeSpaces { return .abort(interrupted: true) }
        }
        return .proceed
    }

    private func recordMinimizeOutcome(
        execution: BatchExecutionResult,
        pid: pid_t,
        managedBatch: MinimizedWindowSpaceRegistry.ManagedBatch?,
        shouldContinue: () -> Bool
    ) -> MinimizeOutcome {
        let frontToBackInfo = Array(execution.minimizedBackToFront.reversed())
        let frontToBack = frontToBackInfo.map(\.window)
        minimizedRegistry.recordMinimizedBatch(
            pid: pid,
            frontToBack: frontToBackInfo.map { ($0.wid, $0.window, $0.spaceID) },
            managedBatch: managedBatch,
            unconfirmedInFront: execution.unconfirmedInFront
        )
        if let batch = managedBatch, shouldContinue() {
            let registry = minimizedRegistry
            batch.observation = spaceResolver.observeManagedWindows(
                pid: pid, windows: frontToBack, shouldContinue: shouldContinue
            ) { [weak registry, weak batch] window in
                guard let batch else { return }
                registry?.relinquish(pid: pid, batch: batch, element: window)
            }
        }
        return MinimizeOutcome(succeeded: true, minimizedWindows: frontToBack, allowFallbackToHide: false)
    }

    private func handleEmptyMinimizeOutcome(
        axApp: AXUIElement,
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        discovery: PrefetchedMinimizeSnapshot,
        targetWindows: [AXUIElement],
        managedBatch: MinimizedWindowSpaceRegistry.ManagedBatch?,
        interrupted: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizeOutcome {
        if managedBatch != nil || discovery.isUncertain || interrupted {
            return .cancelled
        }
        if discovery.eligibleWindows.isEmpty && discovery.hasAlreadyMinimizedWindow && !discovery.hasFullScreenWindow {
            return .cancelled
        }

        let allowAllMenuShortcut = !(currentSpaceOnly && discovery.hasWindowOnOtherSpace)
        if !discovery.hasFullScreenWindow, shouldContinue() {
            switch minimizeViaMenuBar(
                for: axApp, pid: pid, scope: scope, allowAllShortcut: allowAllMenuShortcut,
                shouldContinue: shouldContinue
            ) {
            case .succeeded:
                return MinimizeOutcome(succeeded: true, minimizedWindows: targetWindows, allowFallbackToHide: false)
            case .timedOut, .writeTimedOut, .cancelled:
                return .cancelled
            case .failed:
                break
            }
        }

        let canFallbackToHide =
            shouldContinue() && allowAllMenuShortcut
            && workspacePort.frontmostApplication()?.processIdentifier == pid
            && (scope != .frontWindowOnly || spaceResolver.onScreenWindowIDs(for: pid).count == 1)
        return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: canFallbackToHide)
    }

    // MARK: - Window Discovery

    private struct DiscoveryContext {
        let pid: pid_t
        let scope: MinimizeScope
        let currentSpaceOnly: Bool
        let activeSpaces: Set<UInt64>
        let onScreenIDs: Set<CGWindowID>
        let primarySpaceID: UInt64?
        var hasFullScreenWindow = false
        var hasAlreadyMinimizedWindow = false
        var hasWindowOnOtherSpace: Bool
        var windowSpacesByID: [CGWindowID: UInt64] = [:]
        var isUncertain = false

        func snapshot(_ windows: [AXUIElement]) -> PrefetchedMinimizeSnapshot {
            PrefetchedMinimizeSnapshot(
                pid: pid,
                scope: scope,
                currentSpaceOnly: currentSpaceOnly,
                eligibleWindows: windows,
                hasFullScreenWindow: hasFullScreenWindow,
                hasAlreadyMinimizedWindow: hasAlreadyMinimizedWindow,
                hasWindowOnOtherSpace: hasWindowOnOtherSpace,
                windowSpacesByID: windowSpacesByID,
                activeSpaceIDs: activeSpaces,
                isUncertain: isUncertain
            )
        }
    }

    private func discoverMinimizableWindows(
        for axApp: AXUIElement,
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot {
        let spaceScan: WindowServerSpaceScan? = currentSpaceOnly ? spaceResolver.scanWindowServerSpaces(for: pid) : nil
        var ctx = DiscoveryContext(
            pid: pid,
            scope: scope,
            currentSpaceOnly: currentSpaceOnly,
            activeSpaces: spaceScan?.activeSpaceIDs ?? [],
            onScreenIDs: spaceScan?.onScreenWindowIDs ?? [],
            primarySpaceID: currentSpaceOnly ? spaceResolver.primaryActiveSpaceID() : nil,
            hasWindowOnOtherSpace: spaceScan?.hasWindowOnOtherSpace ?? false
        )

        if scope == .frontWindowOnly,
            let fastResult = discoverFrontWindowFastPath(axApp: axApp, ctx: &ctx, shouldContinue: shouldContinue)
        {
            return fastResult
        }

        guard shouldContinue() else { return ctx.snapshot([]) }
        let (candidates, listErr) = fetchCandidateWindowList(axApp: axApp, scope: scope, shouldContinue: shouldContinue)
        ctx.isUncertain = listErr.isTransient

        var eligible = filterCandidateWindows(candidates, ctx: &ctx, shouldContinue: shouldContinue)
        if ctx.isUncertain && eligible.isEmpty && !candidates.isEmpty {
            return ctx.snapshot([])
        }

        if eligible.count > 1 {
            guard promoteFocusedWindowToFront(axApp: axApp, eligible: &eligible, shouldContinue: shouldContinue) else {
                return ctx.snapshot([])
            }
        }
        return ctx.snapshot(eligible)
    }

    private func evaluateSpaceForVisibleWindow(_ window: AXUIElement, ctx: inout DiscoveryContext) -> Bool {
        guard ctx.currentSpaceOnly else { return true }
        let wid = spaceResolver.windowID(for: window)
        let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
        let onCurrent = SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
            windowID: wid,
            onScreenWindowIDs: ctx.onScreenIDs,
            windowSpaces: winSpaces,
            activeSpaces: ctx.activeSpaces
        )
        if onCurrent {
            if let wid {
                let resolvedSpace = winSpaces.lazy.filter(ctx.activeSpaces.contains).min() ?? ctx.primarySpaceID
                if let sid = resolvedSpace, sid > 0 { ctx.windowSpacesByID[wid] = sid }
            }
        } else if !winSpaces.isEmpty {
            ctx.hasWindowOnOtherSpace = true
        } else {
            ctx.isUncertain = true
        }
        return onCurrent
    }

    private func evaluateSpaceForMinimizedWindow(_ window: AXUIElement, ctx: DiscoveryContext) -> Bool {
        guard ctx.currentSpaceOnly, !ctx.activeSpaces.isEmpty else { return true }
        let wid = spaceResolver.windowID(for: window)
        let recordedSpace = minimizedRegistry.recordedSpaceID(for: ctx.pid, windowID: wid, element: window)
        let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
        return SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
            windowSpaces: winSpaces,
            activeSpaces: ctx.activeSpaces,
            recordedSpace: recordedSpace,
            hasWindowOnOtherSpace: ctx.hasWindowOnOtherSpace
        )
    }

    private func discoverFrontWindowFastPath(
        axApp: AXUIElement,
        ctx: inout DiscoveryContext,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
            guard shouldContinue() else { return ctx.snapshot([]) }
            let (result, value) = axPort.copyAttributeValue(axApp, attribute: attr)
            if result.isTransient {
                ctx.isUncertain = true
                return ctx.snapshot([])
            }
            guard result == .success, let win = AXElementBridge.asElement(value) else { continue }
            guard shouldContinue() else { return ctx.snapshot([]) }
            let status = eligibility.inspectWindowEligibility(win, shouldContinue: shouldContinue)
            if status == .minimized {
                ctx.hasAlreadyMinimizedWindow = evaluateSpaceForMinimizedWindow(win, ctx: ctx)
                continue
            }
            guard evaluateSpaceForVisibleWindow(win, ctx: &ctx),
                status == .eligible || status == .fullScreen
            else {
                ctx.isUncertain = true
                return ctx.snapshot([])
            }
            ctx.hasFullScreenWindow = status == .fullScreen
            return ctx.snapshot(ctx.hasFullScreenWindow ? [] : [win])
        }
        return nil
    }

    private func fetchCandidateWindowList(
        axApp: AXUIElement,
        scope: MinimizeScope,
        shouldContinue: () -> Bool
    ) -> (candidates: [AXUIElement], listErr: AXError) {
        var (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
        var candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []

        func appendFocusedAndMainIfNeeded() {
            for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
                guard shouldContinue() else { return }
                let (err, value) = axPort.copyAttributeValue(axApp, attribute: attr)
                if err == .success, let win = AXElementBridge.asElement(value),
                    !candidates.contains(where: { CFEqual($0, win) })
                {
                    candidates.append(win)
                }
            }
        }

        if candidates.isEmpty {
            if scope == .allWindows { appendFocusedAndMainIfNeeded() }
            if candidates.isEmpty && (listErr == .cannotComplete || listErr == .success) {
                guard
                    waitScheduler.wait(
                        nanoseconds: WindowEligibilityInspector.coldStartRetryDelayNs,
                        shouldContinue: shouldContinue
                    )
                else {
                    return ([], listErr)
                }
                (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
                candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []
                if candidates.isEmpty { appendFocusedAndMainIfNeeded() }
            }
        }
        return (candidates, listErr)
    }

    private func filterCandidateWindows(
        _ candidates: [AXUIElement],
        ctx: inout DiscoveryContext,
        shouldContinue: () -> Bool
    ) -> [AXUIElement] {
        var eligible: [AXUIElement] = []
        eligible.reserveCapacity(candidates.count)
        for window in candidates {
            guard shouldContinue() else { break }
            let status = eligibility.inspectWindowEligibility(window, shouldContinue: shouldContinue)
            switch status {
            case .modal:
                if ctx.currentSpaceOnly, let id = spaceResolver.windowID(for: window) {
                    let spaces = spaceResolver.spaces(for: id)
                    if !spaces.isEmpty && spaces.isDisjoint(with: ctx.activeSpaces) {
                        ctx.hasWindowOnOtherSpace = true
                        continue
                    }
                }
                ctx.isUncertain = true
                return []
            case .ignored:
                ctx.isUncertain = true
            case .uncertain:
                ctx.isUncertain = true
                return eligible
            case .minimized:
                if evaluateSpaceForMinimizedWindow(window, ctx: ctx) { ctx.hasAlreadyMinimizedWindow = true }
            case .fullScreen:
                guard evaluateSpaceForVisibleWindow(window, ctx: &ctx) else { continue }
                ctx.hasFullScreenWindow = true
                if ctx.scope == .frontWindowOnly { return eligible }
            case .eligible:
                guard evaluateSpaceForVisibleWindow(window, ctx: &ctx) else { continue }
                eligible.append(window)
                if ctx.scope == .frontWindowOnly { return eligible }
            }
        }
        return eligible
    }

    private func promoteFocusedWindowToFront(
        axApp: AXUIElement,
        eligible: inout [AXUIElement],
        shouldContinue: () -> Bool
    ) -> Bool {
        for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
            guard shouldContinue() else { return false }
            let (err, value) = axPort.copyAttributeValue(axApp, attribute: attr)
            if err == .success, let frontWin = AXElementBridge.asElement(value),
                let idx = eligible.firstIndex(where: { CFEqual($0, frontWin) })
            {
                if idx > 0 {
                    eligible.remove(at: idx)
                    eligible.insert(frontWin, at: 0)
                }
                break
            }
        }
        return true
    }

    // MARK: - Single Window Minimize & Menu-Bar Fallback

    private func minimizeWindowWithStatus(
        _ window: AXUIElement,
        timeout: Float,
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> MinimizeWindowResult {
        func canWrite() -> Bool {
            shouldContinue() && workspacePort.frontmostApplication()?.processIdentifier == pid
        }
        AXElementBridge.setTimeout(window, seconds: timeout, port: axPort)

        guard canWrite() else { return .cancelled }
        let setErr = axPort.setAttributeValue(
            window, attribute: kAXMinimizedAttribute as CFString, value: kCFBooleanTrue)
        if setErr == .success { return .succeeded }
        if setErr == .cannotComplete { return .writeTimedOut }
        if setErr.isTransient { return .timedOut }

        let (btnErr, buttonRef) = axPort.copyAttributeValue(window, attribute: kAXMinimizeButtonAttribute as CFString)
        if btnErr.isTransient { return .timedOut }
        if btnErr == .success, let minButton = AXElementBridge.asElement(buttonRef) {
            AXElementBridge.setTimeout(minButton, seconds: timeout, port: axPort)
            let (enabledResult, enabledRef) = axPort.copyAttributeValue(
                minButton, attribute: kAXEnabledAttribute as CFString)
            if enabledResult.isTransient { return .timedOut }
            if (enabledRef as? NSNumber)?.boolValue != false {
                guard canWrite() else { return .cancelled }
                let pressErr = axPort.performAction(minButton, action: kAXPressAction as CFString)
                if pressErr == .success { return .succeeded }
                if pressErr.isTransient { return .timedOut }
            }
        }
        return .failed
    }

    private func minimizeViaMenuBar(
        for axApp: AXUIElement,
        pid: pid_t,
        scope: MinimizeScope,
        allowAllShortcut: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizeWindowResult {
        enum MenuReadError: Error { case unavailable }
        func read(_ element: AXUIElement, _ attribute: CFString) throws -> CFTypeRef? {
            let (result, value) = axPort.copyAttributeValue(element, attribute: attribute)
            if result.isTransient { throw MenuReadError.unavailable }
            return result == .success ? value : nil
        }
        func children(_ element: AXUIElement) throws -> [AXUIElement] {
            AXElementBridge.setTimeout(element, seconds: Self.menuBarActionTimeout, port: axPort)
            return try read(element, kAXChildrenAttribute as CFString) as? [AXUIElement] ?? []
        }

        guard shouldContinue() else { return .failed }
        do {
            guard let menuBar = AXElementBridge.asElement(try read(axApp, kAXMenuBarAttribute as CFString)) else {
                return .failed
            }
            let topItems = try children(menuBar)
            var single: AXUIElement?
            var all: AXUIElement?
            let preferAll = scope == .allWindows && allowAllShortcut

            for topItem in topItems.dropFirst(topItems.count > 1 ? 1 : 0).reversed() {
                guard shouldContinue() else { return .failed }
                guard let submenu = try children(topItem).first else { continue }
                for item in try children(submenu) {
                    guard shouldContinue() else { return .failed }
                    AXElementBridge.setTimeout(item, seconds: Self.menuBarActionTimeout, port: axPort)
                    guard let key = try read(item, kAXMenuItemCmdCharAttribute as CFString) as? String,
                        key.caseInsensitiveCompare("M") == .orderedSame,
                        let modifiers = try read(item, kAXMenuItemCmdModifiersAttribute as CFString) as? NSNumber,
                        let kind = Self.classifyMinimizeMenuShortcut(cmdChar: key, cmdModifiers: modifiers.intValue),
                        (try read(item, kAXEnabledAttribute as CFString) as? NSNumber)?.boolValue == true
                    else {
                        continue
                    }
                    if kind == .all, preferAll { all = item }
                    if kind == .single { single = item }
                    if preferAll ? all != nil : single != nil { break }
                }
                if single != nil || all != nil { break }
            }

            for target in [all, single].compactMap({ $0 }) {
                guard shouldContinue(), workspacePort.frontmostApplication()?.processIdentifier == pid else {
                    return .cancelled
                }
                let result = axPort.performAction(target, action: kAXPressAction as CFString)
                if result == .success { return .succeeded }
                if result.isTransient { return .timedOut }
            }
            return .failed
        } catch {
            return .timedOut
        }
    }
}
