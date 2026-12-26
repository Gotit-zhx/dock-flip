import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Shared Accessibility window eligibility, animation-progress, and space membership helpers
/// used by both `WindowMinimizer` and `WindowRestorer`.
package final class WindowEligibilityInspector: Sendable {
    package enum WindowEligibility: Equatable {
        case eligible, fullScreen, minimized, modal, ignored, uncertain
    }

    package static let windowEligibilityAttributeNames = StaticAXAttributeList([
        kAXMinimizedAttribute,
        kAXRoleAttribute,
        "AXFullScreen",
        kAXModalAttribute
    ])

    package static let appActionTimeout: Float = 0.45
    package static let windowActionTimeout: Float = 0.40
    package static let batchWindowActionTimeout: Float = 0.40
    package static let maxConsecutiveBatchTimeouts: Int = 2
    package static let timeoutReadbackBudgetNs: UInt64 = 80_000_000
    package static let animationReadbackBudgetNs: UInt64 = 350_000_000
    package static let animationBatchLimitNs: UInt64 = 6_500_000_000
    package static let coldStartRetryDelayNs: UInt64 = 35_000_000

    package let spaceResolver: SpaceWindowResolving
    package let minimizedRegistry: MinimizedWindowSpaceRegistry
    package let axPort: AXSystemPort
    package let workspacePort: WorkspacePort
    package let waitScheduler: ActionWaitScheduling

    package init(
        spaceResolver: SpaceWindowResolving = SpaceWindowResolver.shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared,
        axPort: AXSystemPort = SystemAXPort.shared,
        workspacePort: WorkspacePort = SystemWorkspacePort.shared,
        waitScheduler: ActionWaitScheduling = SystemActionWaitScheduler.shared
    ) {
        self.spaceResolver = spaceResolver
        self.minimizedRegistry = minimizedRegistry
        self.axPort = axPort
        self.workspacePort = workspacePort
        self.waitScheduler = waitScheduler
    }

    package static func batchBudgetNanoseconds(for windowCount: Int) -> UInt64 {
        let seconds = min(3.5, max(1.2, Double(windowCount) * 0.25))
        return UInt64(seconds * 1_000_000_000.0)
    }

    /// 不支持批量查询时才逐项读取。超时或窗口已关闭时，不能将未知状态当成可写窗口。
    package func inspectWindowEligibility(
        _ window: AXUIElement,
        requireMinimizedState: Bool = false,
        shouldContinue: () -> Bool = { true }
    ) -> WindowEligibility {
        AXElementBridge.setTimeout(window, seconds: Self.windowActionTimeout, port: axPort)
        switch AXElementBridge.copyMultipleAttributes(
            window,
            attributes: Self.windowEligibilityAttributeNames.rawValue,
            expectedCount: 4,
            port: axPort
        ) {
        case .transientError:
            return .uncertain
        case .batch(let values):
            if let role = values[1] as? String {
                return classifyBatchValues(values, role: role, requireMinimizedState: requireMinimizedState)
            }
            return inspectEligibilityIndividually(
                window,
                requireMinimizedState: requireMinimizedState,
                shouldContinue: shouldContinue
            )
        case .fallbackRequired:
            return inspectEligibilityIndividually(
                window,
                requireMinimizedState: requireMinimizedState,
                shouldContinue: shouldContinue
            )
        }
    }

    private func classifyBatchValues(
        _ values: [Any],
        role: String,
        requireMinimizedState: Bool
    ) -> WindowEligibility {
        if role == kAXApplicationRole { return .uncertain }
        if role == kAXSheetRole || (values[3] as? NSNumber)?.boolValue == true { return .modal }
        guard role == (kAXWindowRole as String) else { return .ignored }
        if requireMinimizedState && !(values[0] is NSNumber) { return .uncertain }
        if (values[0] as? NSNumber)?.boolValue == true { return .minimized }
        return (values[2] as? NSNumber)?.boolValue == true ? .fullScreen : .eligible
    }

    private func inspectEligibilityIndividually(
        _ window: AXUIElement,
        requireMinimizedState: Bool,
        shouldContinue: () -> Bool
    ) -> WindowEligibility {
        func read(_ attribute: CFString) -> (ok: Bool, value: CFTypeRef?) {
            guard shouldContinue() else { return (false, nil) }
            let (err, value) = axPort.copyAttributeValue(window, attribute: attribute)
            guard !err.isTransient else { return (false, nil) }
            return (true, err == .success ? value : nil)
        }

        let fullScreen = read("AXFullScreen" as CFString)
        guard fullScreen.ok else { return .uncertain }
        let minimized = read(kAXMinimizedAttribute as CFString)
        guard minimized.ok else { return .uncertain }
        let modal = read(kAXModalAttribute as CFString)
        guard modal.ok else { return .uncertain }
        let roleRes = read(kAXRoleAttribute as CFString)
        guard roleRes.ok else { return .uncertain }

        let role = roleRes.value as? String
        if role == kAXApplicationRole { return .uncertain }
        if role == kAXSheetRole || (modal.value as? NSNumber)?.boolValue == true { return .modal }
        if let role, role != (kAXWindowRole as String) { return .ignored }
        if requireMinimizedState && (!(minimized.value is NSNumber) || role != kAXWindowRole) {
            return .uncertain
        }
        if (minimized.value as? NSNumber)?.boolValue == true { return .minimized }
        return (fullScreen.value as? NSNumber)?.boolValue == true ? .fullScreen : .eligible
    }

    package func isWindowMinimized(_ window: AXUIElement, shouldContinue: () -> Bool) -> Bool? {
        AXElementBridge.setTimeout(window, seconds: Self.windowActionTimeout, port: axPort)
        let (result, minimizedRef) = axPort.copyAttributeValue(window, attribute: kAXMinimizedAttribute as CFString)
        if result == .attributeUnsupported { return false }
        guard result == .success, let isMinimized = (minimizedRef as? NSNumber)?.boolValue else { return nil }
        guard isMinimized else { return false }

        guard shouldContinue() else { return nil }
        let (roleErr, roleRef) = axPort.copyAttributeValue(window, attribute: kAXRoleAttribute as CFString)
        guard roleErr == .success, let role = roleRef as? String else { return nil }
        return role == kAXWindowRole
    }

    package func belongsToSpaces(
        _ window: AXUIElement,
        pid: pid_t,
        spaces: Set<UInt64>,
        allowManual: Bool = false,
        knownID: CGWindowID? = nil
    ) -> Bool {
        let wid = knownID ?? spaceResolver.windowID(for: window)
        let live = wid.map { spaceResolver.spaces(for: $0) } ?? []
        if !live.isEmpty { return !live.isDisjoint(with: spaces) }
        if let recorded = minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window) {
            return spaces.contains(recorded)
        }
        guard allowManual, let wid else { return false }
        let scan = spaceResolver.scanWindowServerSpaces(for: pid)
        return scan.activeSpaceIDs == spaces && !scan.hasWindowOnOtherSpace && scan.allLayerZeroWindowIDs.contains(wid)
    }

    package enum ManagedAction {
        case minimize, restore, cycle
    }

    /// 对照当前进程的 AX 列表与 WindowServer 快照。不能仅凭旧的窗口编号认领用户的窗口。
    package func managedCandidates(
        pid: pid_t,
        activeSpaces: Set<UInt64>,
        action: ManagedAction,
        shouldContinue: () -> Bool
    ) -> (windows: [CGWindowID: AXUIElement], unverified: Set<CGWindowID>, focused: AXUIElement?)? {
        guard shouldContinue(), !activeSpaces.isEmpty else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(app, seconds: Self.appActionTimeout, port: axPort)
        let (listErr, list) = axPort.copyAttributeValue(app, attribute: kAXWindowsAttribute as CFString)
        guard listErr == .success,
            let windows = list as? [AXUIElement],
            !windows.contains(where: { CFEqual($0, app) })
        else { return nil }

        guard shouldContinue(), spaceResolver.activeSpaceIDs() == activeSpaces else { return nil }
        var onScreen = spaceResolver.onScreenWindowIDs(for: pid)
        let allIDs = spaceResolver.allLayerZeroWindowIDs(for: pid, fallback: onScreen) { id, info in
            if action == .cycle, onScreen.contains(id), !SpaceWindowResolver.hasVisibleWindowBounds(info) {
                onScreen.remove(id)
            }
        }

        guard shouldContinue() else { return nil }
        let (focusResult, focused) = axPort.copyAttributeValue(app, attribute: kAXFocusedWindowAttribute as CFString)
        guard !focusResult.isTransient,
            !hasBlockingFocusedSheet(in: app, focused: focused, excluding: windows, shouldContinue: shouldContinue)
        else { return nil }

        let restoring = action == .restore
        var seen = Set<CGWindowID>()
        var candidates: [CGWindowID: AXUIElement] = [:]
        var unverified = restoring ? allIDs : (action == .cycle ? onScreen : [])
        for window in windows {
            guard shouldContinue() else { return nil }
            let wid = spaceResolver.windowID(for: window)
            if action == .cycle {
                guard let wid, onScreen.contains(wid) else { continue }
            }
            if let wid { unverified.remove(wid) }
            let spaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
            if !spaces.isEmpty && spaces.isDisjoint(with: activeSpaces) { continue }
            guard shouldContinue() else { return nil }
            let status = inspectWindowEligibility(
                window, requireMinimizedState: action == .cycle, shouldContinue: shouldContinue)
            if status == .modal || status == .uncertain { return nil }
            if let wid, !seen.insert(wid).inserted {
                if action == .cycle { return nil }
                candidates.removeValue(forKey: wid)
                continue
            }
            guard status == (restoring ? .minimized : .eligible) else { continue }
            guard let wid, spaceResolver.ownerPID(of: window) == pid else {
                if action == .cycle { return nil }
                continue
            }
            guard !spaces.isEmpty, allIDs.contains(wid) else {
                if action != .minimize { unverified.insert(wid) }
                continue
            }
            guard restoring || onScreen.contains(wid) else { continue }
            candidates[wid] = window
        }
        return (candidates, unverified, AXElementBridge.asElement(focused))
    }

    private func hasBlockingFocusedSheet(
        in app: AXUIElement,
        focused: CFTypeRef?,
        excluding windows: [AXUIElement],
        shouldContinue: () -> Bool
    ) -> Bool {
        func blocksAction(_ value: CFTypeRef?) -> Bool {
            guard let element = AXElementBridge.asElement(value),
                !windows.contains(where: { CFEqual($0, element) })
            else { return false }
            let status = inspectWindowEligibility(element, shouldContinue: shouldContinue)
            return status == .modal || status == .uncertain
        }

        if !shouldContinue() || blocksAction(focused) { return true }

        guard shouldContinue() else { return true }
        let (controlResult, control) = axPort.copyAttributeValue(
            app, attribute: kAXFocusedUIElementAttribute as CFString)
        if !shouldContinue() || controlResult.isTransient { return true }

        if let element = AXElementBridge.asElement(control) {
            AXElementBridge.setTimeout(element, seconds: Self.windowActionTimeout, port: axPort)
            let (topResult, top) = axPort.copyAttributeValue(
                element, attribute: kAXTopLevelUIElementAttribute as CFString)
            if !shouldContinue() || topResult.isTransient || blocksAction(top) { return true }
        }
        return false
    }

    /// AppKit 有时在一串动画全部结束前不处理 AX 消息。只有已确认的窗口正在逐个改变可见性时，才在后台动作队列等候。
    package func waitForAnimations(
        pid: pid_t,
        confirmed: Set<CGWindowID>,
        pendingWrite: CGWindowID?,
        minimizing: Bool,
        spaces: Set<UInt64>,
        deadline: inout UInt64,
        hardDeadline: UInt64,
        shouldContinue: () -> Bool
    ) -> Bool {
        guard confirmed.count >= 2, !spaces.isEmpty, !Thread.isMainThread else { return false }
        var tracked = confirmed
        if let pendingWrite { tracked.insert(pendingWrite) }
        let start = waitScheduler.uptimeNanoseconds()
        guard start < deadline else { return false }
        let stallLimit: UInt64 = 450_000_000
        var limit = min(hardDeadline, start + stallLimit)
        var previous: Set<CGWindowID>?

        while shouldContinue() {
            guard waitScheduler.uptimeNanoseconds() < limit,
                !minimizing || workspacePort.frontmostApplication()?.processIdentifier == pid,
                spaceResolver.activeSpaceIDs() == spaces
            else { return false }
            let onScreen = spaceResolver.onScreenWindowIDs(for: pid)
            let now = waitScheduler.uptimeNanoseconds()
            guard now < limit, shouldContinue() else { return false }
            let pending = minimizing ? tracked.intersection(onScreen) : tracked.subtracting(onScreen)
            guard !confirmed.isSubset(of: pending) else { return false }
            if let previous {
                guard pending.isSubset(of: previous) else { return false }
                if pending.isEmpty {
                    deadline = min(hardDeadline, deadline + (now - start))
                    return true
                }
                if pending.count < previous.count { limit = min(hardDeadline, now + stallLimit) }
            } else if pending.isEmpty {
                return !minimizing && pendingWrite == nil
            }
            previous = pending
            let interval: UInt64 = pending.count > 1 ? 100_000_000 : 50_000_000
            guard waitScheduler.wait(nanoseconds: min(interval, limit - now), shouldContinue: shouldContinue) else {
                return false
            }
        }
        return false
    }

    /// 大批窗口动画中，AX 写入可能已成功，只有应答超时。每次核验只读一次，不重复写入。
    package func confirmTimedOutWrite(
        _ window: AXUIElement,
        id: CGWindowID?,
        pid: pid_t,
        activeSpaces: Set<UInt64>,
        expectedSpace: UInt64? = nil,
        minimized: Bool,
        waitedForAnimation: Bool,
        deadline: UInt64,
        shouldContinue: () -> Bool
    ) -> Bool {
        let start = waitScheduler.uptimeNanoseconds()
        let readBudget =
            waitedForAnimation && !minimized ? Self.animationReadbackBudgetNs : Self.timeoutReadbackBudgetNs
        let limit = min(deadline, start + readBudget)
        guard shouldContinue(), limit > start + 1_000_000, let id, !activeSpaces.isEmpty,
            spaceResolver.ownerPID(of: window) == pid,
            !minimized || workspacePort.frontmostApplication()?.processIdentifier == pid
        else { return false }
        AXElementBridge.setTimeout(window, seconds: Float(limit - start) / 1_000_000_000, port: axPort)
        defer { AXElementBridge.setTimeout(window, seconds: Self.batchWindowActionTimeout, port: axPort) }

        guard spaceResolver.windowID(for: window) == id else { return false }
        let spaces = spaceResolver.spaces(for: id)
        guard !spaces.isDisjoint(with: activeSpaces), expectedSpace.map(spaces.contains) != false,
            spaceResolver.activeSpaceIDs() == activeSpaces, shouldContinue()
        else { return false }
        let now = waitScheduler.uptimeNanoseconds()
        guard now + 1_000_000 < limit else { return false }
        AXElementBridge.setTimeout(window, seconds: Float(limit - now) / 1_000_000_000, port: axPort)

        let (err, raw) = axPort.copyMultipleAttributeValues(
            window, attributes: Self.windowEligibilityAttributeNames.rawValue)
        guard err == .success,
            let values = raw as? [Any], values.count == 4,
            (values[0] as? NSNumber)?.boolValue == minimized,
            values[1] as? String == kAXWindowRole,
            (values[2] as? NSNumber)?.boolValue != true,
            (values[3] as? NSNumber)?.boolValue != true
        else { return false }
        return waitScheduler.uptimeNanoseconds() < limit && shouldContinue()
    }
}
