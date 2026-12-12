private var capturePosted: ((CGEvent) -> Void)?

// 固定时基，确保 Intel 和 Apple Silicon 构建都能覆盖实机复现的 24 MHz 输入。
func verifyDockEventClock() {
    let base = 365_300.0
    let scale = 125.0 / 3
    let ticks: UInt64 = 365_300 * 24_000_000
    let nanos: UInt64 = 365_300 * 1_000_000_000
    let arrival = base + 0.65
    let down = DockEventClock.seconds(ticks, now: arrival, scale: scale)
    let up = DockEventClock.seconds(ticks + 288_000, now: arrival, scale: scale)
    compare(abs(down - base) < 1e-8 && abs(up - down - 0.012) < 1e-8,
            "C06 queued 12ms trackpad tap retains hardware duration")
    for (label, value, factor) in [("ticks", ticks + 7_224_000, scale),
                                   ("nanoseconds", nanos + 301_000_000, scale),
                                   ("Intel", nanos + 301_000_000, 1.0)] {
        let next = DockEventClock.seconds(value, now: arrival, scale: factor)
        compare(abs(next - down - 0.301) < 1e-8, "C06 301ms in " + label)
    }
    let later = DockEventClock.seconds(ticks + 302_640_000, now: base + 12.63, scale: scale)
    compare(abs(later - down - 12.61) < 1e-8, "C06 12.61 seconds must not collapse to 303ms")
    for value in [UInt64(0), UInt64.max, ticks] {
        let fallback = DockEventClock.seconds(value, now: arrival, scale: 1)
        compare(fallback == arrival, "C06 unusable timestamp falls back to arrival", String(value))
    }
}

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
