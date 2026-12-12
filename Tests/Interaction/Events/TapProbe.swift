extension DockEventTapService {
    func probe(
        _ type: CGEventType, _ x: CGFloat = 100, flags: CGEventFlags = [],
        at time: UInt64? = nil, replayed: Bool = false
    ) {
        let ev = CGEvent(
            mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: 100),
            mouseButton: .left)!
        ev.flags = flags
        if let time { ev.timestamp = time }
        if replayed { ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagicTag) }
        let out =
            type == .leftMouseDragged
            ? handleDragTrackEvent(type: type, event: ev) : handlePrimaryMouseEvent(type: type, event: ev)
        record("\(out == nil ? "swallow" : "pass")-\(type.rawValue)")
    }
    var hasLongPressTimer: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return longPressTimer != nil
    }
    func drain() { actionQueue.sync {} }
    func blockPrefetch(_ sem: DispatchSemaphore) { actionQueue.async { sem.wait() } }
}
