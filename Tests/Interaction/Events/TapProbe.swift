private var capturePosted: ((CGEvent) -> Void)?
extension DockEventTapService {
    // 模拟从监听链头返回。测试可暂存回调，让真实松开或拖动先执行。
    func probePosted(_ event: CGEvent) {
        if let capturePosted { capturePosted(event); return }
        if handlePrimaryMouseEvent(type: event.type, event: event) != nil {
            recordReplay(event, ordered: false)
        }
    }
    func delayedLongPress() -> () -> Void {
        stateLock.lock()
        let generation = flipGeneration
        longPressTimer?.cancel()
        stateLock.unlock()
        var queued: CGEvent?
        capturePosted = { queued = $0 }
        releaseLongPress(generation: generation)
        capturePosted = nil
        return {
            guard let queued else { fatalError("missing long-press event") }
            self.probePosted(queued)
        }
    }
    func probe(
        _ type: CGEventType, _ x: CGFloat = 100, flags: CGEventFlags = [],
        at time: UInt64? = nil, replayed: Bool = false, number: Int64 = 0, clicks: Int64 = 1
    ) {
        let ev = CGEvent(
            mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: 100),
            mouseButton: .left)!
        ev.flags = flags
        ev.setIntegerValueField(.mouseEventNumber, value: number)
        ev.setIntegerValueField(.mouseEventClickState, value: clicks)
        if let time { ev.timestamp = time }
        if replayed { ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagicTag) }
        // 两个投递 API 都已被 run.sh 替换为日志。用非空代理验证是否选中有序投递。
        let proxy = CGEventTapProxy(bitPattern: 1)
        let out =
            type == .leftMouseDragged
            ? handleDragTrackEvent(type: type, event: ev, proxy: proxy) : handlePrimaryMouseEvent(type: type, event: ev, proxy: proxy)
        record("\(out == nil ? "swallow" : "pass")-\(type.rawValue)")
    }
    func interrupt(_ type: CGEventType) {
        _ = handlePrimaryMouseEvent(type: type, event: CGEvent(source: nil)!)
    }
    var hasLongPressTimer: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return longPressTimer != nil
    }
    func drain() { actionQueue.sync {} }
    func blockPrefetch(_ sem: DispatchSemaphore) { actionQueue.async { sem.wait() } }
}
