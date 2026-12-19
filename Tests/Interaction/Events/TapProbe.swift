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

    // 24 MHz 时钟每 125 ns 恰好走 3 个刻度。遍历全部相位，模拟两端分别来自不同设备。
    let config = DockFlipConfig(flipAction: .minimize)
    let visible = DockClickedAppSnapshot(pid: 21, isRunning: true, isFrontmost: true, isHidden: false,
                                        hasVisibleWindowOnCurrentSpace: true)
    let minimized = DockClickedAppSnapshot(pid: 21, isRunning: true, isFrontmost: true, isHidden: false,
                                          hasVisibleWindowOnCurrentSpace: false, hasMinimizedWindowOnCurrentSpace: true)
    func verify(_ start: TimeInterval, _ end: TimeInterval, boundary: Int, allowed: Bool) -> Bool {
        for target in [visible, minimized] {
            let engine = DockClickDecisionEngine()
            guard let pending = engine.evaluatePress(event: .init(timestamp: start), downLocation: .zero,
                                                     clickedApp: target, config: config) else { return false }
            if boundary == 250 { engine.recordApplicationActivated(pid: target.pid, at: start) }
            if boundary == 300 { engine.recordWindowAction(pid: target.pid, at: start) }
            if boundary != 450 {
                let next = engine.evaluatePress(event: .init(timestamp: end), downLocation: .zero,
                                                clickedApp: target, config: config)
                guard (next != nil) == allowed else { return false }
            }
            // 已接管的收起不会被按住期间到来的激活通知取消，展开仍须在抬起时复核。
            if boundary == 250 && target == visible { continue }
            let outcome = engine.evaluateRelease(pending: pending, upLocation: .zero, upTime: end)
            guard (outcome != .passThrough) == allowed else { return false }
        }
        return true
    }
    for uptime in [365_300, 8_640_000, 31_536_000] {
        func stamp(_ ns: Int, ticks: Bool) -> TimeInterval {
            let raw = UInt64(uptime * 1_000_000_000 + ns)
            return DockEventClock.seconds(ticks ? raw * 3 / 125 : raw, now: Double(uptime) + 1, scale: scale)
        }
        for boundary in [250, 300, 450] {
            for offset in [-1_000_000, -125, 0, 125, 1_000_000] {
                let allowed = boundary == 450 ? offset <= 0 : offset >= 0
                var failure: String?
                combinations: for phase in 0..<125 {
                    for (a, b) in [(false, false), (true, true), (false, true), (true, false)] {
                        let start = stamp(phase, ticks: a)
                        let end = stamp(phase + boundary * 1_000_000 + offset, ticks: b)
                        if !verify(start, end, boundary: boundary, allowed: allowed) {
                            failure = "phase=\(phase) ticks=\(a)/\(b) elapsed=\(end - start)"
                            break combinations
                        }
                    }
                }
                compare(failure == nil, "C06 uptime=\(uptime)s boundary=\(boundary)ms offset=\(offset)ns", failure ?? "")
            }
        }
    }
}

extension DockEventTapService {
    // 模拟从监听链头返回。测试可暂存回调，让真实松开或拖动先执行。
    func probePosted(_ event: CGEvent, at location: CGEventTapLocation = .cghidEventTap) {
        if let capturePosted { capturePosted(event); return }
        record("post-layer-\(location.rawValue)")
        if location == .cghidEventTap && handlePrimaryMouseEvent(type: event.type, event: event) == nil { return }
        if handlePrimaryMouseEvent(type: event.type, event: event, fallback: true) != nil {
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
        at time: UInt64? = nil, replayed: Bool = false, number: Int64 = 0, clicks: Int64 = 1,
        y: CGFloat = 100, source: CGEventSource? = nil, session: Bool = false, userData: Int64? = nil
    ) {
        let button: CGMouseButton
        switch type {
        case .rightMouseDown, .rightMouseDragged, .rightMouseUp: button = .right
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp: button = .center
        default: button = .left
        }
        let ev = CGEvent(
            mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y),
            mouseButton: button)!
        ev.flags = flags
        ev.setIntegerValueField(.mouseEventNumber, value: number)
        ev.setIntegerValueField(.mouseEventClickState, value: clicks)
        if let time { ev.timestamp = time }
        if let userData { ev.setIntegerValueField(.eventSourceUserData, value: userData) }
        if replayed { ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagicTag) }
        // 两个投递 API 都已被 run.sh 替换为日志。用非空代理验证是否选中有序投递。
        let proxy = CGEventTapProxy(bitPattern: 1)
        let out =
            type == .leftMouseDragged
            ? handleDragTrackEvent(type: type, event: ev, proxy: proxy, fallback: session)
            : handlePrimaryMouseEvent(type: type, event: ev, proxy: proxy, fallback: session)
        if let userData {
            compare(ev.getIntegerValueField(.eventSourceUserData) == userData, "C09 preserves original driver tag")
        }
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
    func drain() {
        actionQueue.sync {}
        exposeCloseQueue.sync(flags: .barrier) {}
    }
    func blockPrefetch(_ sem: DispatchSemaphore) { actionQueue.async { sem.wait() } }
}
