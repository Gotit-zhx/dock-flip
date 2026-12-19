import ApplicationServices
import Foundation

private final class ObservationStub {
    let key = UUID()
    init(handler: @escaping (AXUIElement) -> Void) { s.observers[key] = handler }
    deinit { s.observers.removeValue(forKey: key) }
}

extension SpaceWindowResolver {
    func ownerPID(of window: AXUIElement) -> pid_t? { s.owners[id(window)] ?? pid }
    func observeManagedWindows(
        pid: pid_t, windows: [AXUIElement], shouldContinue: () -> Bool,
        handler: @escaping (AXUIElement) -> Void
    ) -> AnyObject? {
        guard shouldContinue(), s.notificationsAvailable else { return nil }
        return ObservationStub { window in
            if windows.contains(where: { CFEqual(window, $0) }) { handler(window) }
        }
    }
    public func activeSpaceIDs() -> Set<UInt64> { s.active }
    public func primaryActiveSpaceID() -> UInt64? { s.active.sorted().first }
    public func windowID(for window: AXUIElement) -> CGWindowID? {
        let wid = id(window)
        if let remaining = s.unavailableIDReads[wid], remaining > 0 {
            s.unavailableIDReads[wid] = remaining - 1
            return nil
        }
        return s.missing.contains(wid) ? nil : (s.windowIDs[wid] ?? wid)
    }
    public func spaces(for windowID: CGWindowID) -> Set<UInt64> { s.spaces[windowID] ?? [] }
    public func onScreenWindowIDs(for pid: pid_t) -> Set<CGWindowID> {
        if s.calls.count >= 2, !s.animationFrames.isEmpty {
            let index = min(s.animationPolls, s.animationFrames.count - 1)
            s.animationPolls += 1
            return s.animationFrames[index]
        }
        return Set(s.windows.compactMap { token in
            let number = s.windowIDs[token] ?? token
            return (!s.minimized.contains(token) || s.stillAnimating.contains(token))
                && !(s.spaces[number] ?? []).isDisjoint(with: s.active) ? number : nil
        })
    }
    func allLayerZeroWindowIDs(for pid: pid_t, fallback: Set<CGWindowID>) -> Set<CGWindowID> {
        s.windowLists += 1
        return Set(s.windows.map { s.windowIDs[$0] ?? $0 })
    }
    public func scanWindowServerSpaces(for pid: pid_t) -> WindowServerSpaceScan {
        s.spaceScans += 1
        let onScreen = onScreenWindowIDs(for: pid)
        let all = allLayerZeroWindowIDs(for: pid, fallback: onScreen)
        let offscreen = all.subtracting(onScreen)
        let spaces = offscreen.compactMap { s.spaces[$0] }.filter { !$0.isEmpty && !s.active.isEmpty }
        return WindowServerSpaceScan(
            activeSpaceIDs: s.active, onScreenWindowIDs: onScreen, allLayerZeroWindowIDs: all,
            hasOffScreenWindowOnActiveSpace: spaces.contains { !$0.isDisjoint(with: s.active) },
            hasWindowOnOtherSpace: spaces.contains { $0.isDisjoint(with: s.active) })
    }
    public func focusWindowOnCurrentSpace(pid: pid_t, window: AXUIElement, windowID: CGWindowID?, raiseWindow: Bool)
        -> Bool
    {
        s.focus.append(id(window))
        return true
    }
    public func findWindowViaRemoteToken(
        pid: pid_t, windowID: CGWindowID, shouldContinue: () -> Bool
    ) -> AXUIElement? {
        nil
    }
}
