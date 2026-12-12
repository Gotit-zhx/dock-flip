import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation

extension Bundle { static var module: Bundle { Bundle.main } }

struct FakeFront {
    let processIdentifier: pid_t
    var isHidden: Bool = false
}
var fakeFront: FakeFront? = .init(processIdentifier: 9123)
var timeline: [String] = []
let lock = NSLock()
var started = DispatchTime.now().uptimeNanoseconds

func record(_ message: String) {
    lock.lock()
    timeline.append(
        "\(Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000))ms \(message)")
    lock.unlock()
}

// 只模拟物理按钮状态，不读取本机输入或向系统发送鼠标事件。
private var held = false
func probeButtonIsDown() -> Bool { lock.withLock { held } }
func holdButton() { lock.withLock { held = true } }

func recordReplay(_ event: CGEvent, ordered: Bool) {
    let number = event.getIntegerValueField(.mouseEventNumber)
    let clicks = event.getIntegerValueField(.mouseEventClickState)
    record("number=\(number),clicks=\(clicks),ordered=\(ordered) replay-\(event.type.rawValue)")
}

final class FakeInspector: DockItemInspecting {
    var path: String?
    var minimized = false
    var frontWhileMinimized = false
    var delay: Double = 0
    var replaceAfterPress = false
    var duringInspection: (() -> Void)?
    private var hits = 0

    func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot? {
        if point.x < 90 || point.x > 105 { return nil }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        duringInspection?()
        hits += 1
        return .init(
            pid: replaceAfterPress && hits > 1 ? 321 : 9123,
            isRunning: true, isFrontmost: !minimized || frontWhileMinimized, isHidden: false,
            hasVisibleWindowOnCurrentSpace: !minimized, hasMinimizedWindowOnCurrentSpace: minimized,
            applicationPath: path)
    }
}

class FakeFlipper: AppFlipping, MinimizedWindowRestoring {
    var result = true
    var needsFocusCheck = false
    var focusChecks = 0
    var queryFailed = false
    var noWindows = false

    func flip(pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool)
        -> Bool
    {
        record("flip-\(pid)-\(action)-\(result)")
        return result
    }

    func prefetchMinimizedWindows(pid: pid_t, shouldContinue: () -> Bool) -> [AXUIElement] {
        // Return a local placeholder, never post an event or perform AX.
        return [AXUIElementCreateApplication(getpid())]
    }

    func prefetchMinimizedWindowsForRestore(
        pid: pid_t, currentSpaceOnly: Bool, shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        if queryFailed { return nil }
        if noWindows { return [] }
        return prefetchMinimizedWindows(pid: pid, shouldContinue: shouldContinue)
    }

    func restoreMinimizedWindows(
        pid: pid_t, prefetchedWindows: [AXUIElement]?, shouldContinue: () -> Bool
    ) -> Bool { false }

    func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult {
        record("restore-managed-\(shouldContinue())")
        return .init(restoredAny: !noWindows, expectedFrontWindow: nil)
    }

    func restoreMinimizedWindowsDetailed(
        pid: pid_t, prefetchedWindows: [AXUIElement]?, restoreAll: Bool, currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        record("restore-\(pid)-\(shouldContinue())")
        return .init(restoredAny: !noWindows, expectedFrontWindow: needsFocusCheck ? prefetchedWindows?.first : nil)
    }

    func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t, expectedFrontWindow: AXUIElement, currentSpaceOnly: Bool, shouldContinue: () -> Bool
    ) {
        focusChecks += 1
    }
}

let name = "dockflip-test-\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: name)!

let settings = DockFlipSettings(userDefaults: defaults)
settings.isEnabled = false
// Reproduce the synchronous publisher read in AppDelegate without starting a tap.
let observer = settings.$isEnabled.dropFirst().sink { value in
    print(
        "enabled-publisher \(value), property-in-sink \(settings.isEnabled), snapshot-in-sink \(settings.configSnapshot().isEnabled)"
    )
}
settings.isEnabled.toggle()
print("snapshot-after-assignment \(settings.configSnapshot().isEnabled)")
observer.cancel()

// Deliberately report observed behavior, including suspected regressions.
func run(
    _ title: String, _ action: FlipAction = .minimize,
    expected: String? = nil, nativePair: Bool = false, delivery: [String]? = nil, focusChecks: Int = 0,
    _ test: (DockEventTapService, FakeInspector, FakeFlipper) -> Void
) {
    timeline = []
    lock.withLock { held = false }
    fakeFront = FakeFront(processIdentifier: 9123)
    settings.flipAction = action
    let inspector = FakeInspector()
    let flipper = FakeFlipper()
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: flipper)
    started = DispatchTime.now().uptimeNanoseconds
    record("start")
    test(tap, inspector, flipper)
    if action == .hide { Thread.sleep(forTimeInterval: 0.09) }
    tap.drain()
    let events = timeline.compactMap { $0.split(separator: " ").last.map(String.init) }
    let actions = events.filter { $0.hasPrefix("flip-") || $0.hasPrefix("restore-") }
    let delivered = events.filter { $0.hasPrefix("pass-") || $0.hasPrefix("replay-") }
    let expectedEvents = nativePair ? ["pass-1", "pass-2"] : delivery
    let pairOK = expectedEvents == nil || delivered == expectedEvents
    compare(
        pairOK && actions == (expected.map { [$0] } ?? []) && flipper.focusChecks == focusChecks,
        title, timeline.joined(separator: ", ") + (flipper.needsFocusCheck ? " focus checks=\(flipper.focusChecks)" : ""))
    tap.stop()
}

for (device, ms, jitter) in [("trackpad tap", 12, 0.0), ("mouse", 80, 1.0), ("trackpad press", 170, 2.0)] {
    run("C04 queued \(device) up uses hardware time", expected: "flip-9123-minimize-true", delivery: []) { t, _, _ in
        let start = DispatchTime.now().uptimeNanoseconds - 600_000_000
        t.probe(.leftMouseDown, at: start)
        Thread.sleep(forTimeInterval: 0.08)
        compare(!t.hasLongPressTimer, "C04 \(device) expired timer has run")
        t.probe(.leftMouseUp, 100 + jitter, at: start + UInt64(ms) * 1_000_000)
    }
}
for cause in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
    run("C04 interrupted press cancels timer and permits next click", expected: "flip-9123-minimize-true",
        delivery: ["pass-2"]) { t, _, _ in
        t.probe(.leftMouseDown)
        t.interrupt(cause)
        compare(!t.hasLongPressTimer, "C04 no stale timer after interruption")
        t.probe(.leftMouseUp)
        t.probe(.leftMouseDown)
        t.probe(.leftMouseUp)
    }
}
run("C04 timeout and missed up never synthesize a lone down", delivery: []) { t, _, _ in
    holdButton()
    t.probe(.leftMouseDown)
    t.interrupt(.tapDisabledByTimeout)
    Thread.sleep(forTimeInterval: 0.53)
}
run("C04 original press precedes drag", delivery: ["replay-1","pass-6","pass-2"]) { t, _, _ in
    t.probe(.leftMouseDown, number: 321, clicks: 2)
    t.probe(.leftMouseDragged, 125, number: 321)
    t.probe(.leftMouseUp, 125, number: 321)
    compare(timeline.contains { $0.contains("number=321,clicks=2,ordered=true replay-1") },
            "C04 drag preserves device event number and click count")
}
run("C04 release overtakes queued long press", delivery: ["replay-1", "pass-2"]) { t, _, _ in
    holdButton()
    let start = DispatchTime.now().uptimeNanoseconds
    t.probe(.leftMouseDown, at: start)
    let deliver = t.delayedLongPress()
    t.probe(.leftMouseUp, at: start + 501_000_000)
    deliver()
}
run("C04 drag overtakes queued long press", delivery: ["replay-1", "pass-6", "pass-2"]) { t, _, _ in
    holdButton()
    t.probe(.leftMouseDown)
    let deliver = t.delayedLongPress()
    t.probe(.leftMouseDragged, 125)
    deliver()
    t.probe(.leftMouseUp, 125)
}
run("C04 expired long press cannot replace a new tap", expected: "flip-9123-minimize-true",
    delivery: []) { t, _, _ in
    holdButton()
    t.probe(.leftMouseDown)
    let deliver = t.delayedLongPress()
    t.interrupt(.tapDisabledByTimeout)
    t.probe(.leftMouseDown)
    deliver()
    t.probe(.leftMouseUp)
}
run("C04 late release keeps the original pair", delivery: ["replay-1","pass-2"]) { t, _, _ in
    t.probe(.leftMouseDown, number: 453)
    t.probe(.leftMouseUp, flags: .maskShift, number: 453)
    compare(timeline.contains { $0.contains("number=453,clicks=1,ordered=true replay-1") },
            "C04 original down before real up")
}

run("same click", expected: "flip-9123-minimize-true") { t, _, _ in
    t.probe(.leftMouseDown)
    compare(t.hasLongPressTimer, "C04 intercepted press arms long-press timer")
    t.probe(.leftMouseUp)
    compare(!t.hasLongPressTimer, "C04 released click cancels timer immediately")
}
run("C04 replayed events do not consume a newer press", expected: "flip-9123-minimize-true",
    delivery: ["pass-1", "pass-2"]) { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseDown, 300, replayed: true)
    t.probe(.leftMouseUp, 300, replayed: true)
    compare(t.hasLongPressTimer, "C04 replay leaves current long-press timer armed")
    t.probe(.leftMouseUp)
}
run("same click hide", .hide, expected: "flip-9123-hide-true") { t, _, _ in
    t.probe(.leftMouseDown)
    compare(!t.hasLongPressTimer, "C04 native press has no long-press timer")
    t.probe(.leftMouseUp)
}

run("C01 outside the Dock band", nativePair: true) { t, _, _ in
    let screen = CGRect(x: 0, y: 0, width: 1500, height: 900)
    t.updateDockZones(DockHitZoneTester.computeDockZones(screenQuartzRects: [screen], orientation: .bottom))
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
}
run("C01 inspector returned no application", nativePair: true) { t, _, _ in
    t.probe(.leftMouseDown, 200)
    t.probe(.leftMouseUp, 200)
}
run("A04 paused, no restore", nativePair: true) { t, i, _ in
    settings.isEnabled = false
    i.minimized = true
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
    settings.isEnabled = true
}
run("command on down", nativePair: true) { t, _, _ in
    t.probe(.leftMouseDown, flags: .maskCommand)
    t.probe(.leftMouseUp)
}
run("command on up", delivery: ["replay-1", "pass-2"]) { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp, flags: .maskCommand)
}
run("command on up hide", .hide) { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp, flags: .maskCommand)
}
run("command on up restore", delivery: ["replay-1", "pass-2"]) { t, i, _ in
    i.minimized = true
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp, flags: .maskCommand)
}
for restore in [false, true] {
    for replaced in [false, true] {
        run("C02 Command on moved release, restore=\(restore) replacement=\(replaced)",
            delivery: replaced ? [] : ["replay-1", "pass-2"]) { tap, inspector, _ in
            inspector.minimized = restore
            inspector.replaceAfterPress = replaced
            tap.probe(.leftMouseDown)
            tap.probe(.leftMouseUp, 102, flags: .maskCommand)
        }
    }
}
run("C02 modified press remains native across icons", nativePair: true) { tap, inspector, _ in
    inspector.replaceAfterPress = true
    tap.probe(.leftMouseDown, flags: .maskCommand)
    tap.probe(.leftMouseUp, 102, flags: .maskCommand)
}
run("C02 non-intercepted hide passes modified release outside", .hide, nativePair: true) { tap, _, _ in
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp, 110, flags: .maskCommand)
}

run("release outside 110", delivery: []) { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp, 110)
}
run("jitter 14", expected: "flip-9123-minimize-true") { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseDragged, 114)
    t.probe(.leftMouseUp)
}
run("out and back 14.1", delivery: ["replay-1", "pass-6", "pass-2"]) { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseDragged, 114.1)
    compare(!t.hasLongPressTimer, "C04 drag cancels timer immediately")
    t.probe(.leftMouseUp)
}
run("up 14.1", delivery: ["replay-1", "pass-2"]) { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp, 114.1)
}

run("hold 550ms", delivery: ["replay-1", "pass-2"]) { t, _, _ in
    holdButton()
    t.probe(.leftMouseDown)
    Thread.sleep(forTimeInterval: 0.55)
    t.probe(.leftMouseUp)
}
run("hold 500ms with inspector delay 110ms", delivery: ["replay-1", "pass-2"]) { t, i, _ in
    holdButton()
    i.delay = 0.11
    t.probe(.leftMouseDown)
    Thread.sleep(forTimeInterval: 0.39)
    t.probe(.leftMouseUp)
}

run("pause during press", delivery: []) { t, _, _ in
    t.probe(.leftMouseDown)
    t.setPaused(true)
    compare(!t.hasLongPressTimer, "C04 pause cancels timer immediately")
    t.probe(.leftMouseUp)
}
run("stop during press", delivery: []) { t, _, _ in
    t.probe(.leftMouseDown)
    t.stop()
    t.probe(.leftMouseUp)
}
run("app switched") { t, _, _ in
    t.probe(.leftMouseDown)
    fakeFront = .init(processIdentifier: 321)
    t.probe(.leftMouseUp)
}
// The final frontmost PID cannot distinguish a continuous visit from A → B → A.
// Inject the notifications before the queue runs, without switching real apps.
for action in FlipAction.allCases {
    for switched in [false, true] {
        run("C07 queued \(action), switched away and back=\(switched)", action,
            expected: switched ? nil : "flip-9123-\(action)-true",
            delivery: action == .hide ? ["pass-1", "pass-2"] : []) { tap, _, _ in
            let gate = DispatchSemaphore(value: 0)
            tap.blockPrefetch(gate)
            tap.probe(.leftMouseDown)
            tap.probe(.leftMouseUp)
            if switched { tap.recordApplicationActivated(pid: 321) }
            tap.recordApplicationActivated(pid: 9123)
            gate.signal()
        }
    }
}
run("C07 switch while resolving the icon leaves both events to Dock", nativePair: true) { tap, inspector, _ in
    inspector.duringInspection = { [weak tap] in
        tap?.recordApplicationActivated(pid: 321)
        tap?.recordApplicationActivated(pid: 9123)
    }
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
}
for switched in [false, true] {
    run("C07 queued restore, switched away and back=\(switched)",
        expected: switched ? nil : "restore-9123-true", delivery: []) { tap, inspector, _ in
        let gate = DispatchSemaphore(value: 0)
        tap.blockPrefetch(gate)
        inspector.minimized = true
        tap.probe(.leftMouseDown)
        tap.probe(.leftMouseUp)
        if switched { tap.recordApplicationActivated(pid: 321) }
        tap.recordApplicationActivated(pid: 9123)
        gate.signal()
    }
}
run("failed minimize calls executor once", expected: "flip-9123-minimize-false") { t, _, f in
    f.result = false
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
}

run("F01 failed query never replays a Dock click", delivery: []) { t, i, f in
    i.minimized = true
    f.queryFailed = true
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
}
for changed in [false, true] {
    run("C07 confirmed empty, target changed=\(changed)", expected: "restore-9123-true",
        delivery: changed ? [] : ["replay-1", "replay-2"]) { t, i, f in
        i.minimized = true
        i.replaceAfterPress = changed
        f.noWindows = true
        t.probe(.leftMouseDown)
        t.probe(.leftMouseUp)
    }
}

run("pending restore then click outside") { t, i, _ in
    let sem = DispatchSemaphore(value: 0)
    t.blockPrefetch(sem)
    i.minimized = true
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
    fakeFront = .init(processIdentifier: 321)
    t.probe(.leftMouseDown, 300)
    t.probe(.leftMouseUp, 300)
    sem.signal()
}
run("C07 two quick taps on same minimized icon", expected: "restore-9123-true") { t, i, _ in
    let sem = DispatchSemaphore(value: 0)
    t.blockPrefetch(sem)
    i.minimized = true
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
    sem.signal()
}
run("C06 queued restore keeps animation protection", expected: "restore-9123-true") { t, i, _ in
    let sem = DispatchSemaphore(value: 0)
    t.blockPrefetch(sem)
    i.minimized = true
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
    Thread.sleep(forTimeInterval: 0.34)
    sem.signal()
    t.drain()
    i.minimized = false
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
}

final class SlowDiscovery: FakeFlipper {
    let started = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    var continued = false

    override func prefetchMinimizedWindowsForRestore(
        pid: pid_t, currentSpaceOnly: Bool, shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        started.signal()
        continued = resume.wait(timeout: .now() + 2) == .success && shouldContinue()
        return continued ? prefetchMinimizedWindows(pid: pid, shouldContinue: shouldContinue) : nil
    }
}
for change in ["same", "switch", "pause", "space"] {
    fakeFront = .init(processIdentifier: 9123)
    let inspector = FakeInspector()
    let flipper = SlowDiscovery()
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: flipper)
    inspector.minimized = true
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
    let started = flipper.started.wait(timeout: .now() + 1) == .success
    switch change {
    case "switch":
        tap.recordApplicationActivated(pid: 321)
        tap.recordApplicationActivated(pid: 9123)
    case "pause": tap.setPaused(true)
    case "space": tap.recordActiveSpaceChanged()
    default:
        tap.probe(.leftMouseDown)
        tap.probe(.leftMouseUp)
    }
    flipper.resume.signal()
    tap.drain()
    compare(started && flipper.continued == (change == "same"), "C06 stale restore discovery: \(change)")
    tap.stop()
}

// 在 AX 还原或聚焦尚未返回时，窗口可能已经可见。强制打乱先后次序，不依赖系统动画速度。
final class SlowRestore: FakeFlipper {
    let started = DispatchSemaphore(value: 0)
    let finish = DispatchSemaphore(value: 0)
    var completed = false
    var minimized: [pid_t] = []

    override func restoreMinimizedWindowsDetailed(
        pid: pid_t, prefetchedWindows: [AXUIElement]?, restoreAll: Bool, currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        started.signal()
        let released = finish.wait(timeout: .now() + 3) == .success
        completed = released && shouldContinue()
        return .init(restoredAny: completed && !noWindows, expectedFrontWindow: nil, shouldReplayClick: false)
    }

    override func flip(pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool) -> Bool {
        minimized.append(pid)
        return true
    }
}

func duringRestore(
    _ label: String, offsets: [UInt64] = [375], expected: [pid_t] = [9123], completed: Bool = true,
    settle: Bool = false, visible: Bool = true,
    interrupt: (DockEventTapService, FakeInspector, SlowRestore) -> Void = { _, _, _ in }
) {
    timeline = []
    fakeFront = .init(processIdentifier: 9123)
    settings.flipAction = .minimize
    let inspector = FakeInspector()
    let flipper = SlowRestore()
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: flipper)
    inspector.minimized = true
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
    let restoring = flipper.started.wait(timeout: .now() + 1) == .success
    inspector.minimized = !visible
    inspector.frontWhileMinimized = true
    let start = DispatchTime.now().uptimeNanoseconds
    for offset in offsets {
        let time = start + offset * 1_000_000
        tap.probe(.leftMouseDown, at: time)
        tap.probe(.leftMouseUp, at: time + 12_000_000)
    }
    interrupt(tap, inspector, flipper)
    flipper.finish.signal()
    if settle { Thread.sleep(forTimeInterval: 0.25) }
    tap.drain()
    compare(restoring && flipper.completed == completed && flipper.minimized == expected, "C06 \(label)",
            "restored=\(flipper.completed) minimized=\(flipper.minimized) " + timeline.joined(separator: ", "))
    tap.stop()
}
duringRestore("single tap while restore is finishing")
duringRestore("no window visible yet during restore", visible: false)
duringRestore("no window visible yet during protected click", offsets: [225], expected: [], visible: false)
duringRestore("click during initial protection", offsets: [225], expected: [])
duringRestore("repeated attempts merge", offsets: [375, 905, 1524])
duringRestore("fast fourth tap does not discard third", offsets: [375, 485])
duringRestore("later tap still works", offsets: [4000])
duringRestore("same-app activation after repeated click", offsets: [375, 905]) { tap, _, _ in
    tap.recordApplicationActivated(pid: 9123)
}
duringRestore("switch away and back", expected: [], completed: false) { tap, _, _ in
    tap.recordApplicationActivated(pid: 321)
    tap.recordApplicationActivated(pid: 9123)
}
duringRestore("click different Dock application", expected: [321], completed: false) { tap, inspector, _ in
    fakeFront = .init(processIdentifier: 321)
    inspector.replaceAfterPress = true
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
}
for changed in [false, true] {
    duringRestore("restore completes while resolving new click, different app=\(changed)",
                  expected: changed ? [321] : [9123], settle: true) { tap, inspector, flipper in
        inspector.replaceAfterPress = changed
        inspector.duringInspection = {
            flipper.finish.signal()
            tap.drain()
        }
        let start = DispatchTime.now().uptimeNanoseconds + 905_000_000
        tap.probe(.leftMouseDown, at: start)
        if changed { fakeFront = .init(processIdentifier: 321) }
        tap.probe(.leftMouseUp, at: start + 80_000_000)
        inspector.duringInspection = nil
    }
}
duringRestore("drag next press cancels queued minimize", expected: [], completed: false) { tap, _, _ in
    tap.probe(.leftMouseDown, at: DispatchTime.now().uptimeNanoseconds + 905_000_000)
    tap.probe(.leftMouseDragged, 120)
    tap.probe(.leftMouseUp, 120)
}
duringRestore("new desktop cancels deferred minimize", expected: [], completed: false) { tap, _, _ in
    tap.recordActiveSpaceChanged()
}
duringRestore("pause cancels deferred minimize", expected: [], completed: false) { tap, _, _ in
    tap.setPaused(true)
}
duringRestore("failed restore must not minimize other windows", expected: []) { _, _, flipper in
    flipper.noWindows = true
}
duringRestore("changed rule cancels follow-up", expected: [], completed: false) { _, _, _ in
    settings.flipAction = .hide
}
settings.flipAction = .minimize

for switched in [false, true] {
    run("C07 delayed focus after keyboard switch=\(switched)", expected: "restore-9123-true",
        focusChecks: switched ? 0 : 1) { t, i, f in
        i.minimized = true
        f.needsFocusCheck = true
        t.probe(.leftMouseDown)
        t.probe(.leftMouseUp)
        t.drain()
        if switched { t.recordApplicationActivated(pid: 321) }
        Thread.sleep(forTimeInterval: 0.50)
    }
}
run("C07 Space changes before mouse up", delivery: []) { t, _, _ in
    t.probe(.leftMouseDown)
    t.recordActiveSpaceChanged()
    compare(!t.hasLongPressTimer, "C04 Space change cancels timer immediately")
    t.probe(.leftMouseUp)
}
run("C04 physical event time precedes a delayed down callback", delivery: ["replay-1", "pass-2"]) { t, _, _ in
    let up = DispatchTime.now().uptimeNanoseconds
    t.probe(.leftMouseDown, at: up - 501_000_000)
    t.probe(.leftMouseUp, at: up)
}
run("delayed hide then click outside", .hide) { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
    t.probe(.leftMouseDown, 300)
    t.probe(.leftMouseUp, 300)
}
run("delayed hide then pause", .hide) { t, _, _ in
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp)
    t.setPaused(true)
}
run("busy queue long press does not flip", delivery: ["replay-1", "pass-2"]) { t, _, _ in
    let sem = DispatchSemaphore(value: 0)
    holdButton()
    t.blockPrefetch(sem)
    t.probe(.leftMouseDown)
    Thread.sleep(forTimeInterval: 0.6)
    t.probe(.leftMouseUp)
    sem.signal()
}

for i in 1...15 {
    let bits: [CGEventFlags] = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
    var f: CGEventFlags = []
    for bit in bits.indices where i & (1 << bit) != 0 { f.insert(bits[bit]) }
    run("mask \(i) before", nativePair: true) { t, _, _ in
        t.probe(.leftMouseDown, flags: f)
        t.probe(.leftMouseUp, flags: f)
    }
    run("mask \(i) during", delivery: ["replay-1", "pass-2"]) { t, _, _ in
        t.probe(.leftMouseDown)
        t.probe(.leftMouseUp, flags: f)
    }
}
let engine = DockClickDecisionEngine()
let cfg = DockFlipConfig(flipAction: .minimize)
let minimized = DockClickedAppSnapshot(
    pid: 9123, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: false,
    hasMinimizedWindowOnCurrentSpace: true)
let visible = DockClickedAppSnapshot(
    pid: 9123, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: true)
for n in [0.249, 0.250, 0.251, 0.299, 0.300, 0.301] {
    engine.reset()
    _ = engine.evaluate(event: .init(timestamp: 0), clickedApp: minimized, config: cfg)
    let decision = engine.evaluate(event: .init(timestamp: n), clickedApp: visible, config: cfg)
    compare((decision == .passThrough) == (n < 0.300), "C06 restore cooldown at \(n)", String(describing: decision))
}

// Replay the event timestamps from the 3-window trials independently of CPU load.
// These handles stand in for distinct windows. No AX request goes to another process.
final class BatchFlipper: FakeFlipper, BounceRecoverableAppFlipping {
    let windows = (1...3).map { AXUIElementCreateApplication(pid_t(100_000_000 + $0)) }
    let startedWriting = DispatchSemaphore(value: 0)
    let finishWriting = DispatchSemaphore(value: 0)
    let didRestore = DispatchSemaphore(value: 0)
    var partialReceipt = false
    var checks = 0
    var usedManagedAction = false
    var writes = 0
    var writtenWindows = 0
    var restored: [Int] = []

    func prefetchMinimizableWindows(
        pid: pid_t, scope: MinimizeScope, currentSpaceOnly: Bool, shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        PrefetchedMinimizeSnapshot(
            pid: pid, scope: scope, currentSpaceOnly: currentSpaceOnly, eligibleWindows: windows,
            hasFullScreenWindow: false, hasAlreadyMinimizedWindow: false, hasWindowOnOtherSpace: false,
            windowSpacesByID: [:], activeSpaceIDs: [5], isUncertain: false)
    }

    func minimizeManagedWindows(
        pid: pid_t, prefetchedMinimize: PrefetchedMinimizeSnapshot?, shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        usedManagedAction = true
        return flipWithReceipt(
            pid: pid, action: .minimize, minimizeScope: .allWindows, fallbackToHide: false,
            prefetchedMinimize: prefetchedMinimize, shouldContinue: shouldContinue)
    }

    override func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult {
        let valid = usedManagedAction && shouldContinue() && checks >= 2
        restored.append(valid ? 3 : -1)
        didRestore.signal()
        return .init(restoredAny: valid, expectedFrontWindow: nil)
    }

    func flipWithReceipt(
        pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?, shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        writes += 1
        for _ in windows.reversed() {
            guard shouldContinue() else { break }
            writtenWindows += 1
            if writtenWindows == 1 {
                startedWriting.signal()
                guard finishWriting.wait(timeout: .now() + 2) == .success else { return nil }
            }
            if partialReceipt && writtenWindows == 2 { break }
        }
        return FlipReceipt(
            pid: pid, appliedAction: .minimize, minimizedAXWindows: Array(windows.suffix(writtenWindows)))
    }

    func recoverIfBounced(receipt: FlipReceipt, shouldContinue: () -> Bool) -> Bool { false }

    override func prefetchMinimizedWindows(pid: pid_t, shouldContinue: () -> Bool) -> [AXUIElement] {
        checks += 1
        // Three minimized windows, but initially the wrong third one. Counting alone isn't enough.
        return checks == 1 ? [windows[0], windows[1], AXUIElementCreateApplication(getpid())] : windows
    }

    override func restoreMinimizedWindowsDetailed(
        pid: pid_t, prefetchedWindows: [AXUIElement]?, restoreAll: Bool, currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        let valid = currentSpaceOnly && shouldContinue() && prefetchedWindows == windows && checks >= 2
        restored.append(valid ? (restoreAll ? 3 : 1) : -1)
        didRestore.signal()
        return .init(restoredAny: valid, expectedFrontWindow: nil)
    }
}

func retap(
    _ label: String, after milliseconds: UInt64, expected: [Int],
    inFlight: Bool = true, partialReceipt: Bool = false, all: Bool = true,
    expectedWindows: Int = 3, secondClick: Bool = true, managed: Bool = false, thirdBeforeRestore: Bool = false,
    interrupt: (DockEventTapService) -> Void = { _ in }
) {
    timeline = []
    fakeFront = .init(processIdentifier: 9123)
    settings.flipAction = .minimize
    settings.restoreAllMinimizedOnClick = all
    defer { settings.restoreAllMinimizedOnClick = true }
    let flipper = BatchFlipper()
    flipper.partialReceipt = partialReceipt
    let inspector = FakeInspector()
    let url = URL(fileURLWithPath: "/Applications/ProEditor.app", isDirectory: true)
    if managed {
        settings.flipAction = .hide
        settings.setApplicationRule(for: url, behavior: .managed)
        inspector.path = url.path
    }
    defer { if managed { settings.removeApplicationRule(for: url) } }
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: flipper)
    let first = DispatchTime.now().uptimeNanoseconds
    let second = first + milliseconds * 1_000_000
    tap.probe(.leftMouseDown, at: first - 50_000_000)
    tap.probe(.leftMouseUp, at: first)
    let issued = flipper.startedWriting.wait(timeout: .now() + 1) == .success
    if !inFlight {
        flipper.finishWriting.signal()
        tap.drain()
    }
    if secondClick {
        tap.probe(.leftMouseDown, at: second)
        tap.probe(.leftMouseUp, at: second + 60_000_000)
    }
    if thirdBeforeRestore {
        inspector.minimized = true
        inspector.frontWhileMinimized = true
        tap.probe(.leftMouseDown, at: second + 400_000_000)
        tap.probe(.leftMouseUp, at: second + 460_000_000)
    }
    interrupt(tap)
    flipper.finishWriting.signal()
    _ = flipper.didRestore.wait(timeout: .now() + (expected.isEmpty ? 0.20 : 1))
    tap.drain()
    compare(
        issued && flipper.usedManagedAction == managed && flipper.writes == 1 && flipper.writtenWindows == expectedWindows && flipper.restored == expected
            && flipper.checks == (expected.isEmpty && !thirdBeforeRestore ? 0 : 2) && !timeline.contains { $0.contains("replay-") },
        "C05 \(label) \(milliseconds)ms",
        "batches=\(flipper.writes) windows=\(flipper.writtenWindows) checks=\(flipper.checks) restored=\(flipper.restored)")
    tap.stop()
}

retap("AX batch still writing", after: 340, expected: [3])
retap("third click before first window reappears", after: 340, expected: [], thirdBeforeRestore: true)
retap("managed third click before first window reappears", after: 340, expected: [], managed: true, thirdBeforeRestore: true)
retap("AX delivered, animation not finished", after: 595, expected: [3], inFlight: false)
retap("only restore front", after: 340, expected: [1], all: false)
retap("inside cooldown", after: 299, expected: [])
retap("partial batch receipt", after: 340, expected: [], partialReceipt: true, expectedWindows: 2)
retap("switch Space", after: 340, expected: [], expectedWindows: 1) { $0.recordActiveSpaceChanged() }
retap("keyboard switch", after: 595, expected: [], expectedWindows: 1) { $0.recordApplicationActivated(pid: 321) }
retap("pause", after: 595, expected: [], expectedWindows: 1) { $0.setPaused(true) }
retap("different target", after: 340, expected: [], expectedWindows: 1) {
    $0.probe(.leftMouseDown, 300)
    $0.probe(.leftMouseUp, 300)
}

retap("keyboard switch without a retap", after: 0, expected: [], expectedWindows: 1, secondClick: false) {
    $0.recordApplicationActivated(pid: 321)
}
retap("sleep without a retap", after: 0, expected: [], expectedWindows: 1, secondClick: false) {
    $0.cancelPendingActions()
}

retap("managed retap under global hide", after: 340, expected: [3], managed: true)
retap("switch rule during batch", after: 595, expected: [], expectedWindows: 1, managed: true) { _ in
    settings.setApplicationRule(for: URL(fileURLWithPath: "/Applications/ProEditor.app", isDirectory: true), behavior: .system)
}

// Same display name, separate app packages. The real inspector should match
// only the actual package, even if another copy has the same bundle identifier.
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let first = root.appendingPathComponent("A/Twins.app", isDirectory: true)
let second = root.appendingPathComponent("B/Twins.app", isDirectory: true)
let link = root.appendingPathComponent("Alias.app")
for url in [first, second] {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}
try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
verifyInspector(first: first, second: second)
let matches = SystemDockItemInspector.matchesApplication
compare(matches(first, first), "B02 exact path matches")
compare(!matches(first, second), "B02 distinct identity, same title")
compare(matches(first, link), "B02 alias of the same application")
compare(!matches(first, nil), "B02 missing Dock URL must not match a title")
compare(!matches(nil, second), "B02 missing application location")
settings.setApplicationRule(for: link, behavior: .system)
compare(settings.applicationRule(for: first)?.behavior == .system, "R01 alias resolves to original bundle")
run("R02 system rule passes both phases", nativePair: true) { tap, inspector, _ in
    inspector.path = first.path
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
}
run("R03 same-name copy follows global mode", expected: "flip-9123-minimize-true") { tap, inspector, _ in
    inspector.path = second.path
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
}
settings.setApplicationRule(for: first, behavior: .minimizeFront)
run("R04 override global hide", .hide, expected: "flip-9123-minimize-true") { tap, inspector, _ in
    inspector.path = first.path
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
}
run("R05 changing same target rule before release cancels operation", delivery: []) { tap, inspector, _ in
    inspector.path = first.path
    tap.probe(.leftMouseDown)
    settings.setApplicationRule(for: first, behavior: .system)
    tap.probe(.leftMouseUp)
}
settings.setApplicationRule(for: first, behavior: .managed)
run("R06 managed restore dispatch under global hide", .hide, expected: "restore-managed-true", delivery: []) { tap, inspector, flipper in
    inspector.path = first.path
    inspector.minimized = true
    flipper.noWindows = true
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
}
run("R07 unrelated rule change keeps pending operation", expected: "restore-managed-true") { tap, inspector, _ in
    inspector.path = first.path
    inspector.minimized = true
    tap.probe(.leftMouseDown)
    settings.setApplicationRule(for: second, behavior: .hide)
    tap.probe(.leftMouseUp)
}
defaults.removePersistentDomain(forName: name)
finish()
