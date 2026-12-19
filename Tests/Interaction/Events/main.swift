import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Darwin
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
private var sessionHeld = false
func probeButtonIsDown() -> Bool { lock.withLock { held } }
func probeSessionButtonIsDown() -> Bool { lock.withLock { sessionHeld } }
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
    var visibilityGap = false
    var otherSpace = false
    var delay: Double = 0
    var replaceAfterPress = false
    var verifyResultOverride: DockTargetVerification?
    var verifyCalls = 0
    var duringInspection: (() -> Void)?
    private var hits = 0

    func verifyDockApp(at point: CGPoint, expectedPID: pid_t) -> DockTargetVerification {
        verifyCalls += 1
        if let override = verifyResultOverride { return override }
        return inspectDockApp(at: point, resolveNonFrontmost: true, checkMinimizedOnCurrentSpace: false)?.pid == expectedPID
            ? .sameApp : .leftTarget
    }

    func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot? {
        if point.x < 90 || point.x > 105 { return nil }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        duringInspection?()
        hits += 1
        return .init(
            pid: replaceAfterPress && hits > 1 ? 321 : 9123,
            isRunning: true, isFrontmost: !minimized || frontWhileMinimized, isHidden: false,
            hasVisibleWindowOnCurrentSpace: !minimized, hasMinimizedWindowOnCurrentSpace: minimized && !visibilityGap,
            hasWindowOnOtherSpace: otherSpace,
            applicationPath: path)
    }
}

class FakeFlipper: AppFlipping, MinimizedWindowRestoring {
    var result = true
    var needsFocusCheck = false
    var focusChecks = 0
    var queryFailed = false
    var noWindows = false
    var otherSpaceMinimized = false

    func prefetchOtherSpaceMRUMinimizedWindows(
        pid: pid_t, shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot? {
        guard otherSpaceMinimized, shouldContinue() else { return nil }
        return .init(pid: pid, targetSpaceID: 2, sourceSpaceIDs: [1],
                     targetSpaceMinimizedWindows: [AXUIElementCreateApplication(getpid())])
    }

    func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t, prefetched: PrefetchedOtherSpaceMinimizedSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        let ok = prefetched?.targetSpaceID == 2 && shouldContinue()
        record("restore-mru-\(ok)")
        return .init(restoredAny: ok, expectedFrontWindow: nil)
    }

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
    lock.withLock { held = false; sessionHeld = false }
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
// Construct local Quartz events with different source states. They are not device
// recordings; posting, hardware button reads and Dock hit testing are all stubbed.
let hidSource = CGEventSource(stateID: .hidSystemState)!
let sessionSource = CGEventSource(stateID: .combinedSessionState)!
let privateSource = CGEventSource(stateID: .privateState)!
for (label, time, number) in [("numbered", DispatchTime.now().uptimeNanoseconds, Int64(54)),
                              ("unnumbered", UInt64(0), Int64(0))] {
    run("C09 \(label) HID and Session copies share one decision", .hide, expected: "flip-9123-hide-true",
        delivery: ["pass-1", "pass-1", "pass-2", "pass-2"]) { tap, inspector, _ in
        var inspections = 0
        inspector.duringInspection = { inspections += 1 }
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            tap.probe(type, at: time, number: number)
            tap.probe(type, at: time, number: number, session: true)
        }
        compare(inspections == 1, "C09 \(label) no duplicate Dock lookup")
    }
    run("C09 \(label) intercepted pair cannot leak a copy", expected: "flip-9123-minimize-true",
        delivery: []) { tap, _, _ in
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            tap.probe(type, at: time, number: number)
            tap.probe(type, at: time, number: number, session: true)
        }
    }
}
run("C09 Session-only click", expected: "flip-9123-minimize-true", delivery: []) { tap, _, _ in
    tap.probe(.leftMouseDown, number: 55, session: true)
    tap.probe(.leftMouseUp, number: 55, session: true)
}
run("C09 helper removes event number only in Session", expected: "flip-9123-minimize-true", delivery: []) {
    tap, inspector, _ in
    let now = DispatchTime.now().uptimeNanoseconds
    var inspections = 0
    inspector.duringInspection = { inspections += 1 }
    tap.probe(.leftMouseDown, at: now, number: 56)
    tap.probe(.leftMouseDown, at: now, session: true)
    tap.probe(.leftMouseUp, at: now + 12_000_000, number: 56)
    tap.probe(.leftMouseUp, at: now + 12_000_000, session: true)
    compare(inspections == 1, "C09 missing downstream number preserves original press")
}
run("C09 an input helper posts only the release to Session", expected: "flip-9123-minimize-true",
    delivery: []) { tap, _, _ in
    tap.probe(.leftMouseDown, number: 56)
    tap.probe(.leftMouseUp, session: true)
}
run("C09 identical timestamp with a different number is an independent press",
    expected: "flip-9123-minimize-true", delivery: ["pass-1", "pass-2"]) { tap, _, _ in
    let time = DispatchTime.now().uptimeNanoseconds
    tap.probe(.leftMouseDown, 300, at: time, number: 57)
    tap.probe(.leftMouseUp, 300, at: time, number: 57)
    tap.probe(.leftMouseDown, at: time, number: 58, session: true)
    tap.probe(.leftMouseUp, at: time, number: 58, session: true)
}
run("C09 duplicate with regenerated time cannot cancel a queued hide", .hide, expected: "flip-9123-hide-true",
    delivery: ["pass-1", "pass-2", "pass-1", "pass-2"]) { tap, _, _ in
    tap.probe(.leftMouseDown, number: 60)
    tap.probe(.leftMouseUp, number: 60)
    tap.probe(.leftMouseDown, number: 60, session: true)
    tap.probe(.leftMouseUp, number: 60, session: true)
}
for session in [true, false] {
    run("C09 session=\(session) drag arriving only in Session",
        delivery: ["replay-1", "pass-6", "pass-2"]) { tap, _, _ in
        tap.probe(.leftMouseDown, number: 61, session: session)
        tap.probe(.leftMouseDragged, 121, number: 61, session: true)
        tap.probe(.leftMouseUp, number: 61, session: true)
    }
    run("C09 session=\(session) long press goes back through original layer once",
        delivery: ["replay-1", "pass-2"]) { tap, _, _ in
        if session { lock.withLock { sessionHeld = true } } else { holdButton() }
        tap.probe(.leftMouseDown, number: 62, session: session, userData: 0x555555)
        Thread.sleep(forTimeInterval: 0.55)
        tap.probe(.leftMouseUp, number: 62, session: session, userData: 0x555555)
        let layer = session ? CGEventTapLocation.cgSessionEventTap : .cghidEventTap
        compare(timeline.contains { $0.hasSuffix("post-layer-\(layer.rawValue)") }, "C09 correct replay layer")
    }
}
run("C09 delayed drag and up cannot finish a newer press with a reused number",
    expected: "flip-9123-minimize-true", delivery: ["pass-6", "pass-2"]) { tap, _, _ in
    let now = DispatchTime.now().uptimeNanoseconds
    tap.probe(.leftMouseDown, at: now, number: 63)
    tap.probe(.leftMouseDragged, 121, at: now - 10_000_000, number: 63, session: true)
    tap.probe(.leftMouseUp, at: now - 5_000_000, number: 63, session: true)
    tap.probe(.leftMouseUp, at: now + 10_000_000, number: 63)
}
for (label, source) in [("HID", hidSource), ("session", sessionSource), ("private", privateSource)] {
    run("C08 \(label) unnumbered tap", expected: "flip-9123-minimize-true", delivery: []) { tap, _, _ in
        tap.probe(.leftMouseDown, source: source)
        tap.probe(.leftMouseUp, source: source)
    }
    run("C08 \(label) diagonal drag hands back the original down", delivery: ["replay-1", "pass-6", "pass-2"]) { tap, _, _ in
        tap.probe(.leftMouseDown, number: 91, source: source)
        tap.probe(.leftMouseDragged, 110, number: 91, y: 110, source: source)
        tap.probe(.leftMouseUp, number: 91, source: source)
    }
    run("C08 \(label) long press stays native", delivery: ["replay-1", "pass-2"]) { tap, _, _ in
        let now = DispatchTime.now().uptimeNanoseconds
        tap.probe(.leftMouseDown, at: now - 480_000_000, number: 98, source: source)
        tap.probe(.leftMouseUp, at: now, number: 98, source: source)
    }
}
run("C08 release from an unnumbered input helper remains compatible",
    expected: "flip-9123-minimize-true", delivery: []) { tap, _, _ in
    tap.probe(.leftMouseDown, number: 104, source: hidSource)
    tap.probe(.leftMouseUp, source: sessionSource)
}
for number: Int64 in [0, 104] {
    run("C08 late unnumbered up preceding down #\(number) leaves the new click intact",
        expected: "flip-9123-minimize-true", delivery: ["pass-2"]) { tap, _, _ in
        let start = DispatchTime.now().uptimeNanoseconds - 30_000_000
        tap.probe(.leftMouseDown, at: start, number: number, source: hidSource)
        tap.probe(.leftMouseUp, at: start - 10_000_000, source: sessionSource)
        tap.probe(.leftMouseUp, at: start + 20_000_000, number: number, source: hidSource)
    }
}
run("C08 right and middle buttons leave the left gesture intact", expected: "flip-9123-minimize-true",
    delivery: ["pass-3", "pass-4", "pass-25", "pass-26"]) { tap, _, _ in
    tap.probe(.leftMouseDown, number: 100)
    tap.probe(.rightMouseDown, number: 101)
    tap.probe(.rightMouseUp, number: 101)
    tap.probe(.otherMouseDown, number: 102)
    tap.probe(.otherMouseUp, number: 102)
    tap.probe(.leftMouseUp, number: 100)
}
run("C08 stale release cannot turn a drag into a click",
    delivery: ["pass-2", "replay-1", "pass-6", "pass-2"]) { tap, _, _ in
    tap.probe(.leftMouseDown, number: 102, source: hidSource)
    tap.probe(.leftMouseUp, number: 101, source: sessionSource)
    compare(tap.hasLongPressTimer, "C08 stale release keeps the real press armed")
    tap.probe(.leftMouseDragged, y: 120, source: hidSource)
    tap.probe(.leftMouseUp, number: 102, y: 120, source: hidSource)
}
run("C08 stale release cannot trigger hide before a modifier", .hide,
    delivery: ["pass-1", "pass-2", "pass-2"]) { tap, _, _ in
    tap.probe(.leftMouseDown, number: 202, source: hidSource)
    tap.probe(.leftMouseUp, number: 201, source: hidSource)
    tap.probe(.leftMouseUp, flags: .maskCommand, number: 202, source: hidSource)
}
run("C08 stale release after a Space change leaves the captured pair intact", delivery: ["pass-2"]) { tap, _, _ in
    tap.probe(.leftMouseDown, number: 302)
    tap.recordActiveSpaceChanged()
    tap.probe(.leftMouseUp, number: 301)
    compare(timeline.last?.hasSuffix("pass-2") == true, "C08 unrelated release remains native")
    tap.probe(.leftMouseUp, number: 302)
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
run("C02 Dock AX unavailable on moved release replays instead of swallowing", delivery: ["replay-1", "pass-2"]) { t, i, _ in
    i.verifyResultOverride = .unavailable
    t.probe(.leftMouseDown)
    t.probe(.leftMouseUp, 102)
}
run("C02 cross-space visible switch skips sync AX verify on moved mouseUp", nativePair: true) { t, i, f in
    i.minimized = true
    i.visibilityGap = true
    i.otherSpace = true
    f.otherSpaceMinimized = false
    t.probe(.leftMouseDown)
    t.drain()
    i.verifyCalls = 0
    t.probe(.leftMouseUp, 102)
    compare(i.verifyCalls == 0, "C02 cross-space visible switch avoids mouseUp AX blocking")
}
run("C02 cross-space minimized switch moved off icon cancels deferred restore", nativePair: true) { t, i, f in
    i.minimized = true
    i.visibilityGap = true
    i.otherSpace = true
    f.otherSpaceMinimized = true
    t.probe(.leftMouseDown)
    t.drain()
    i.verifyCalls = 0
    t.probe(.leftMouseUp, 110)
    t.drain()
    compare(i.verifyCalls == 1, "C02 cross-space minimized switch verifies target asynchronously on actionQueue")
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
// 按第二击抬起后的实际时间判断，不能从队列开始执行时重新算 300ms。
for elapsed in [UInt64(299), 301, 375] {
    timeline = []
    lock.withLock { held = false }
    fakeFront = .init(processIdentifier: 9123)
    settings.flipAction = .minimize
    let inspector = FakeInspector()
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: FakeFlipper())
    let gate = DispatchSemaphore(value: 0)
    tap.blockPrefetch(gate)
    inspector.minimized = true
    let release = DispatchTime.now().uptimeNanoseconds - 180_000_000
    tap.probe(.leftMouseDown, at: release - 12_000_000)
    tap.probe(.leftMouseUp, at: release)
    gate.signal()
    tap.drain()
    inspector.minimized = false
    let third = release + elapsed * 1_000_000
    tap.probe(.leftMouseDown, at: third)
    tap.probe(.leftMouseUp, at: third + 12_000_000)
    tap.drain()
    let sequence = timeline.compactMap { $0.split(separator: " ").last.map(String.init) }
    let actions = sequence.filter { $0.hasPrefix("restore-") || $0.hasPrefix("flip-") }
    let input = sequence.filter { !actions.contains($0) }
    compare(actions == ["restore-9123-true"] + (elapsed < 300 ? [] : ["flip-9123-minimize-true"])
            && input == ["swallow-1", "swallow-2"] + (elapsed < 300 ? ["pass-1", "pass-2"] : ["swallow-1", "swallow-2"]),
            "C06 delayed AX, third tap after \(elapsed)ms", timeline.joined(separator: ", "))
    tap.stop()
}

// 从首次收起开始完整回放三击。还原已完成，前台通知可能到得比窗口更晚。
// 通知使用真实单调时钟，按压时长和点击次数由事件时间戳给出。
enum RestoreActivation {
    case late, duringInspection, switchedBack, expired, protected
}

func checkRestoreActivation(_ phase: RestoreActivation, holdMS: UInt64 = 12, jitter: CGFloat = 0) {
    timeline = []
    lock.withLock { held = false }
    started = DispatchTime.now().uptimeNanoseconds
    fakeFront = .init(processIdentifier: 9123)
    settings.flipAction = .minimize
    let inspector = FakeInspector()
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: FakeFlipper())
    defer { tap.stop() }
    func click(_ number: Int64, down: UInt64, duration: UInt64, dx: CGFloat = 0) {
        tap.probe(.leftMouseDown, at: down, number: number, clicks: number)
        tap.probe(.leftMouseUp, 100 + dx, at: down + duration * 1_000_000, number: number, clicks: number)
        tap.drain()
    }
    click(1, down: started - 375_000_000, duration: 12)
    inspector.minimized = true
    click(2, down: DispatchTime.now().uptimeNanoseconds - 12_000_000, duration: 12)
    inspector.minimized = false

    switch phase {
    case .protected:
        tap.recordApplicationActivated(pid: 9123)
    case .duringInspection, .switchedBack:
        inspector.duringInspection = { [weak tap] in
            if phase == .switchedBack { tap?.recordApplicationActivated(pid: 321) }
            tap?.recordApplicationActivated(pid: 9123)
        }
    case .expired, .late:
        // 单窗还原记录在 1.2 秒后过期。对照组仅等到原始 300ms 保护结束。
        Thread.sleep(forTimeInterval: phase == .expired ? 1.35 : 0.34)
        tap.recordApplicationActivated(pid: 9123)
    }
    let offset: UInt64
    switch phase {
    case .protected: offset = 200
    case .duringInspection, .switchedBack: offset = 375
    case .expired, .late: offset = 35
    }
    click(3, down: DispatchTime.now().uptimeNanoseconds + offset * 1_000_000, duration: holdMS, dx: jitter)
    let events = timeline.compactMap { $0.split(separator: " ").last.map(String.init) }
    let actions = events.filter { $0.hasPrefix("flip-") || $0.hasPrefix("restore-") }
    let delivery = events.filter { $0.hasPrefix("pass-") || $0.hasPrefix("replay-") }
    let minimize = "flip-9123-minimize-true"
    let accepted = phase == .late || phase == .duringInspection
    compare(actions == [minimize, "restore-9123-true"] + (accepted ? [minimize] : [])
            && delivery == (accepted ? [] : ["pass-1", "pass-2"]),
            "C06 restore activation \(phase), third press \(holdMS)ms", timeline.joined(separator: ", "))
}

checkRestoreActivation(.late)
checkRestoreActivation(.late, holdMS: 80, jitter: 1)
checkRestoreActivation(.late, holdMS: 170, jitter: 2)
checkRestoreActivation(.duringInspection)
checkRestoreActivation(.switchedBack)
checkRestoreActivation(.expired)
checkRestoreActivation(.protected)

// 放行给原生 Dock 的还原仍须从松手起算。预取被同一串行队列的旧任务阻塞，
// 松手后约 270ms 才轮到还原。两种模式都不能吞掉转交给系统的一对事件。
func checkNativeRestore(mru: Bool, after ms: UInt64, activation: String = "none") {
    timeline = []
    fakeFront = .init(processIdentifier: 9123)
    settings.currentSpaceOnly = mru
    defer { settings.currentSpaceOnly = true }
    let inspector = FakeInspector()
    inspector.minimized = true
    inspector.otherSpace = mru
    inspector.visibilityGap = mru
    let flipper = FakeFlipper()
    flipper.otherSpaceMinimized = mru && activation != "ordinary"
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: flipper)
    defer { tap.stop() }
    let gate = DispatchSemaphore(value: 0)
    tap.blockPrefetch(gate)
    let release = DispatchTime.now().uptimeNanoseconds - 270_000_000
    tap.probe(.leftMouseDown, at: release - 12_000_000)
    tap.probe(.leftMouseUp, at: release)
    if mru { tap.recordActiveSpaceChanged() }
    gate.signal()
    tap.drain()
    inspector.minimized = false
    inspector.otherSpace = false
    if activation == "return" { tap.recordApplicationActivated(pid: 321) }
    if activation == "during" {
        inspector.duringInspection = { [weak tap] in tap?.recordApplicationActivated(pid: 9123) }
    } else if activation != "none" {
        tap.recordApplicationActivated(pid: 9123)
    }
    let third = release + ms * 1_000_000
    tap.probe(.leftMouseDown, at: third)
    tap.probe(.leftMouseUp, at: third + 12_000_000)
    if !mru { Thread.sleep(forTimeInterval: 0.12) }
    tap.drain()
    let events = timeline.compactMap { $0.split(separator: " ").last.map(String.init) }
    let native = ["pass-1", "pass-2"]
    let accepted = ms >= 300 && activation != "return" && activation != "ordinary"
    let actions = events.filter { $0.hasPrefix("restore-") || $0.hasPrefix("flip-") }
    let input = events.filter { !actions.contains($0) }
    let restores = activation == "ordinary" ? [] : [mru ? "restore-mru-true" : "restore-9123-true"]
    compare(actions == restores + (accepted ? ["flip-9123-minimize-true"] : [])
            && input == native + (accepted && mru ? ["swallow-1", "swallow-2"] : native),
            "C06 native restore MRU=\(mru) third=\(ms)ms activation=\(activation)", timeline.joined(separator: ", "))
}
for mru in [false, true] {
    for gap: UInt64 in [299, 300, 301, 380, 600] { checkNativeRestore(mru: mru, after: gap) }
    for phase in ["late", "during", "return"] { checkNativeRestore(mru: mru, after: 380, activation: phase) }
}
checkNativeRestore(mru: true, after: 380, activation: "ordinary")

verifyDockEventClock()

// 事件间隔从上一击抬起算到下一击按下。仅改变时间戳，不等待真实动画。
func checkHardwareClicks(
    _ title: String, gaps: [UInt64] = [400, 400], holdMS: UInt64 = 12, jitter: CGFloat = 0,
    nanosecondClicks: Set<Int> = [], lastHoldMS: UInt64? = nil, drag: Bool = false,
    native: [String] = []
) {
    timeline = []
    lock.withLock { held = false }
    started = DispatchTime.now().uptimeNanoseconds
    fakeFront = .init(processIdentifier: 9123)
    settings.flipAction = .minimize
    let inspector = FakeInspector()
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: FakeFlipper())
    defer { tap.stop() }
    var info = mach_timebase_info_data_t()
    precondition(mach_timebase_info(&info) == KERN_SUCCESS)
    let numer = UInt64(info.numer), denom = UInt64(info.denom)
    let count = gaps.count + 1
    let span = (gaps.reduce(0, +) + UInt64(gaps.count) * holdMS + (lastHoldMS ?? holdMS)) * 1_000_000
    var up = started > span ? started - span : started
    for n in 1...count {
        func stamp(_ ns: UInt64) -> UInt64 {
            if nanosecondClicks.contains(n) { return ns }
            return (ns / numer) * denom + (ns % numer) * denom / numer
        }
        inspector.minimized = n.isMultiple(of: 2)
        let down = up + (n == 1 ? 0 : gaps[n - 2] * 1_000_000)
        up = down + (n == count ? lastHoldMS ?? holdMS : holdMS) * 1_000_000
        let number = Int64(n)
        tap.probe(.leftMouseDown, at: stamp(down), number: number, clicks: number)
        let dragging = drag && n == count
        if dragging {
            tap.probe(.leftMouseDragged, 125, at: stamp(down + (up - down) / 2), number: number)
        }
        tap.probe(.leftMouseUp, dragging ? 125 : 100 + jitter, at: stamp(up), number: number, clicks: number)
        tap.drain()
    }
    let events = timeline.compactMap { $0.split(separator: " ").last.map(String.init) }
    let actions = events.filter { $0.hasPrefix("flip-") || $0.hasPrefix("restore-") }
    let delivery = events.filter { $0.hasPrefix("pass-") || $0.hasPrefix("replay-") }
    let expected = (1...(native.isEmpty ? count : count - 1)).map {
        $0.isMultiple(of: 2) ? "restore-9123-true" : "flip-9123-minimize-true"
    }
    compare(actions == expected && delivery == native, "C06 \(title)", timeline.joined(separator: ", "))
}

checkHardwareClicks("Mach trackpad 299ms", gaps: [400, 299], native: ["pass-1", "pass-2"])
checkHardwareClicks("Mach trackpad 301ms", gaps: [400, 301])
checkHardwareClicks("Mach trackpad 400ms")
checkHardwareClicks("Mach mouse 400ms", holdMS: 80, jitter: 1)
checkHardwareClicks("Mach trackpad press 400ms", holdMS: 170, jitter: 2)
checkHardwareClicks("Mach taps over 12.6s", gaps: Array(repeating: 408, count: 30))
checkHardwareClicks("Mach → ns → Mach", nanosecondClicks: [2])
checkHardwareClicks("ns → Mach → ns", nanosecondClicks: [1, 3])
checkHardwareClicks("Mach long press", lastHoldMS: 520, native: ["replay-1", "pass-2"])
checkHardwareClicks("Mach drag", drag: true, native: ["replay-1", "pass-6", "pass-2"])

// WindowServer 已显示窗口，但 AX 在动画尾声才更新可操作状态。
final class LateWindowState: FakeFlipper, BounceRecoverableAppFlipping {
    var reads = 0
    var writes = 0
    var unavailable = 1
    var timeout = false

    func prefetchMinimizableWindows(
        pid: pid_t, scope: MinimizeScope, currentSpaceOnly: Bool, shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        reads += 1
        let stale = reads <= unavailable
        return PrefetchedMinimizeSnapshot(
            pid: pid, scope: scope, currentSpaceOnly: currentSpaceOnly,
            eligibleWindows: stale ? [] : [AXUIElementCreateApplication(getpid())],
            hasFullScreenWindow: false, hasAlreadyMinimizedWindow: stale && !timeout, hasWindowOnOtherSpace: false,
            windowSpacesByID: [:], activeSpaceIDs: [5], isUncertain: stale && timeout)
    }

    func flipWithReceipt(
        pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?, shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        guard shouldContinue(), prefetchedMinimize?.eligibleWindows.count == 1 else { writes = -1; return nil }
        writes += 1
        return FlipReceipt(pid: pid, appliedAction: action)
    }

    func recoverIfBounced(receipt: FlipReceipt, shouldContinue: () -> Bool) -> Bool { false }
}
for scenario in ["live", "stale", "timeout", "unavailable", "switch"] {
    fakeFront = .init(processIdentifier: 9123)
    let inspector = FakeInspector()
    let flipper = LateWindowState()
    flipper.unavailable = scenario == "live" ? 0 : (scenario == "unavailable" ? 10 : 1)
    flipper.timeout = scenario == "timeout"
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: flipper)
    inspector.minimized = true
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
    tap.drain()
    inspector.minimized = false
    let third = DispatchTime.now().uptimeNanoseconds + 375_000_000
    tap.probe(.leftMouseDown, at: third)
    tap.probe(.leftMouseUp, at: third + 12_000_000)
    tap.drain()
    if scenario == "switch" { tap.recordApplicationActivated(pid: 321) }
    Thread.sleep(forTimeInterval: 0.25)
    tap.drain()
    let reads = scenario == "live" || scenario == "switch" ? 1 : 2
    let writes = scenario == "unavailable" || scenario == "switch" ? 0 : 1
    compare(flipper.reads == reads && flipper.writes == writes,
            "C06 AX state after restore \(scenario)", "reads=\(flipper.reads) writes=\(flipper.writes)")
    tap.stop()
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

    override func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t, prefetched: PrefetchedOtherSpaceMinimizedSnapshot?, shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        restoreMinimizedWindowsDetailed(pid: pid, prefetchedWindows: prefetched?.targetSpaceMinimizedWindows,
                                        restoreAll: true, currentSpaceOnly: false, shouldContinue: shouldContinue)
    }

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
    settle: Bool = false, visible: Bool = true, visibilityGap: Bool = false, mru: Bool = false,
    interrupt: (DockEventTapService, FakeInspector, SlowRestore) -> Void = { _, _, _ in }
) {
    timeline = []
    fakeFront = .init(processIdentifier: 9123)
    settings.flipAction = .minimize
    let inspector = FakeInspector()
    let flipper = SlowRestore()
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: flipper)
    inspector.minimized = true
    inspector.otherSpace = mru
    inspector.visibilityGap = mru
    flipper.otherSpaceMinimized = mru
    tap.probe(.leftMouseDown)
    tap.probe(.leftMouseUp)
    let restoring = flipper.started.wait(timeout: .now() + 1) == .success
    if mru { tap.recordActiveSpaceChanged() }
    inspector.otherSpace = false
    inspector.minimized = !visible
    inspector.visibilityGap = visibilityGap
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
duringRestore("MRU still restoring, protected", offsets: [275], expected: [], mru: true)
duringRestore("MRU still restoring, after protection", offsets: [380], mru: true)
settings.currentSpaceOnly = false
duringRestore("native global restore is still finishing", settle: true)
duringRestore("native global restore cancelled on space change", expected: [], completed: false, settle: true) {
    tap, _, _ in tap.recordActiveSpaceChanged()
}
settings.currentSpaceOnly = true
duringRestore("no window visible yet during restore", visible: false)
duringRestore("no visible or minimized window during restore", visible: false, visibilityGap: true)
duringRestore("no window yet, keep real double-click protection", offsets: [225], expected: [],
              visible: false, visibilityGap: true)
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

// MARK: - Expose Right-Click Close Scenarios

final class FakeExposeInspector: ExposeWindowInspecting {
    var targets: [ExposeWindowTarget] = []
    var calls = 0
    func inspectExposeWindow(at point: CGPoint) -> ExposeWindowTarget? {
        calls += 1
        return targets.first { $0.frame?.contains(point) ?? false }
    }
}

final class FakeExposeFlipper: FakeFlipper, ExposeWindowClosing {
    var prefetchedIDs: [CGWindowID] = []
    var closedWindows: [(pid_t, CGWindowID, Bool)] = []
    var closeDelay: TimeInterval = 0
    private let exposeLock = NSLock()

    func prefetchCloseTarget(pid: pid_t, windowID: CGWindowID, shouldContinue: () -> Bool) -> PrefetchedCloseWindow? {
        guard shouldContinue() else { return nil }
        exposeLock.lock()
        prefetchedIDs.append(windowID)
        exposeLock.unlock()
        return PrefetchedCloseWindow(pid: pid, windowID: windowID)
    }

    func closeWindow(pid: pid_t, windowID: CGWindowID, prefetched: PrefetchedCloseWindow?, shouldContinue: () -> Bool) -> Bool {
        if closeDelay > 0 { Thread.sleep(forTimeInterval: closeDelay) }
        guard shouldContinue() else { return false }
        exposeLock.lock()
        closedWindows.append((pid, windowID, prefetched?.windowID == windowID))
        exposeLock.unlock()
        record("close-\(pid)-\(windowID)")
        return true
    }
}

func runExpose(
    _ title: String,
    targets: [ExposeWindowTarget] = [ExposeWindowTarget(windowID: 501, ownerPID: 777, frame: CGRect(x: 100, y: 100, width: 320, height: 220))],
    enabled: Bool = true,
    expectedCloses: [(pid_t, CGWindowID)] = [],
    expectedDelivery: [String]? = nil,
    _ body: (DockEventTapService, FakeExposeInspector, FakeExposeFlipper) -> Void
) {
    timeline = []
    settings.rightClickCloseInExpose = enabled
    defer { settings.rightClickCloseInExpose = true }
    let exposeInspector = FakeExposeInspector()
    exposeInspector.targets = targets
    let flipper = FakeExposeFlipper()
    let tap = DockEventTapService(
        settings: settings,
        inspector: FakeInspector(),
        flipper: flipper,
        exposeInspector: exposeInspector
    )
    started = DispatchTime.now().uptimeNanoseconds
    body(tap, exposeInspector, flipper)
    tap.drain()
    // Ensure async continuation completion has also drained
    tap.drain()
    let events = timeline.compactMap { $0.split(separator: " ").last.map(String.init) }
    let delivered = events.filter { $0.hasPrefix("pass-") || $0.hasPrefix("replay-") }
    let gotCloses = flipper.closedWindows.map { ($0.0, $0.1) }
    let closeMatch = gotCloses.count == expectedCloses.count && zip(gotCloses, expectedCloses).allSatisfy { $0 == $1 }
    let deliveryMatch = expectedDelivery == nil || delivered == expectedDelivery
    compare(closeMatch && deliveryMatch, title, "closes=\(gotCloses) timeline=\(timeline.joined(separator: ", "))")
    tap.stop()
}

runExpose("E01 right-click on Expose thumbnail swallows pair and closes window",
          expectedCloses: [(777, 501)], expectedDelivery: []) { tap, _, flipper in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 200, at: t, number: 11, y: 180)
    tap.probe(.rightMouseUp, 204, at: t + 50_000_000, number: 11, y: 182)
    tap.drain()
    compare(flipper.prefetchedIDs == [501], "E01 prefetch ran on rightMouseDown")
}

runExpose("E02 right-click outside thumbnail passes through natively",
          expectedCloses: [], expectedDelivery: ["pass-3", "pass-4"]) { tap, _, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 600, at: t, number: 12, y: 600)
    tap.probe(.rightMouseUp, 600, at: t + 40_000_000, number: 12, y: 600)
}

runExpose("E03 disabled setting passes through with zero Expose lookups",
          enabled: false, expectedCloses: [], expectedDelivery: ["pass-3", "pass-4"]) { tap, inspector, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 200, at: t, number: 13, y: 180)
    tap.probe(.rightMouseUp, 200, at: t + 40_000_000, number: 13, y: 180)
    compare(inspector.calls == 0, "E03 disabled must not query Expose inspector")
}

runExpose("E04 modifier on rightMouseDown passes through natively",
          expectedCloses: [], expectedDelivery: ["pass-3", "pass-4"]) { tap, inspector, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 200, flags: .maskCommand, at: t, number: 14, y: 180)
    tap.probe(.rightMouseUp, 200, flags: .maskCommand, at: t + 40_000_000, number: 14, y: 180)
    compare(inspector.calls == 0, "E04 modified right-click must skip Expose inspector")
}

runExpose("E05 dragging outside thumbnail cancels close cleanly",
          expectedCloses: [], expectedDelivery: []) { tap, _, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 200, at: t, number: 15, y: 180)
    tap.probe(.rightMouseUp, 520, at: t + 80_000_000, number: 15, y: 180)
}

runExpose("E05 sweeping inside large thumbnail still closes smoothly",
          expectedCloses: [(777, 501)], expectedDelivery: []) { tap, _, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 140, at: t, number: 16, y: 160)
    tap.probe(.rightMouseUp, 260, at: t + 70_000_000, number: 16, y: 200)
}

runExpose("E06 long right-press > 0.65s cancels close cleanly",
          expectedCloses: [], expectedDelivery: []) { tap, _, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 200, at: t - 700_000_000, number: 17, y: 180)
    tap.probe(.rightMouseUp, 200, at: t, number: 17, y: 180)
}

runExpose("E07 rapid right-clicks on two different thumbnails close both without delay; same window dedupes",
          targets: [
              ExposeWindowTarget(windowID: 501, ownerPID: 777, frame: CGRect(x: 100, y: 100, width: 300, height: 200)),
              ExposeWindowTarget(windowID: 502, ownerPID: 888, frame: CGRect(x: 450, y: 100, width: 300, height: 200))
          ],
          expectedCloses: [(777, 501), (888, 502)], expectedDelivery: []) { tap, _, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 200, at: t, number: 21, y: 180)
    tap.probe(.rightMouseUp, 200, at: t + 30_000_000, number: 21, y: 180)
    // Duplicate right-click on same window 501 within 250ms must dedupe
    tap.probe(.rightMouseDown, 200, at: t + 60_000_000, number: 22, y: 180)
    tap.probe(.rightMouseUp, 200, at: t + 90_000_000, number: 22, y: 180)
    // Immediate right-click on different window 502 must succeed immediately
    tap.probe(.rightMouseDown, 550, at: t + 110_000_000, number: 23, y: 180)
    tap.probe(.rightMouseUp, 550, at: t + 140_000_000, number: 23, y: 180)
}

runExpose("E08 HID and Session duplicate right-click copies share one close",
          expectedCloses: [(777, 501)], expectedDelivery: []) { tap, inspector, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 200, at: t, number: 31, y: 180)
    tap.probe(.rightMouseDown, 200, at: t, number: 31, y: 180, session: true)
    tap.probe(.rightMouseUp, 200, at: t + 40_000_000, number: 31, y: 180)
    tap.probe(.rightMouseUp, 200, at: t + 40_000_000, number: 31, y: 180, session: true)
    compare(inspector.calls == 1, "E08 Session copy must not re-inspect")
}

runExpose("E09 Space change during right-press cancels pending close",
          expectedCloses: [], expectedDelivery: ["pass-4"]) { tap, _, _ in
    let t = DispatchTime.now().uptimeNanoseconds
    tap.probe(.rightMouseDown, 200, at: t, number: 41, y: 180)
    tap.recordActiveSpaceChanged()
    tap.probe(.rightMouseUp, 200, at: t + 40_000_000, number: 41, y: 180)
}

defaults.removePersistentDomain(forName: name)
finish()
