import Foundation
import CoreGraphics

func eventually(_ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(2)
    while !condition(), Date() < end { Thread.sleep(forTimeInterval: 0.005) }
    return condition()
}

let suite = "DockFlip-TapLifecycle-" + UUID().uuidString
let settings = DockFlipSettings(userDefaults: UserDefaults(suiteName: suite)!, syncsGlobalLanguage: false)
settings.isEnabled = true
let service = DockEventTapService(settings: settings)
func stopped() -> Bool {
    eventually { Workers.count == 0 } && !service.isRunning && !service.hasHealthTimer && MockTap.activeCount == 0
}

let late = Workers.delayNext()
compare(!service.start() && !service.isRunning && !service.hasHealthTimer, "timed-out worker never activates")
compare(service.start(), "retry succeeds before late worker arrives")
late.resume.signal()
compare(eventually { Workers.count == 1 } && MockTap.activeCount == 2, "late worker exits without replacing retry")
service.stop()
compare(stopped(), "timeout and retry leave no workers or timers")

for pause in [true, false] {
    let gate = Workers.delayNext()
    let cancelled = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        if !service.start() { cancelled.signal() }
    }
    precondition(gate.entered.wait(timeout: .now() + 2) == .success)
    if pause { service.setPaused(true) } else { service.stop() }
    compare(cancelled.wait(timeout: .now() + 0.5) == .success, "pause=\(pause) cancels pending start immediately")
    gate.resume.signal()
    compare(stopped(), "pause=\(pause) cancelled thread exits before entering loop")
}

MockTap.acceptsDrag = false
compare(!service.start() && !service.isRunning && MockTap.activeCount == 0,
        "a missing drag tap never leaves an active click interceptor")
MockTap.acceptsDrag = true
service.stop()
compare(stopped(), "failed drag tap leaves no worker or timer")
for layer in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
    for rejectOnlyDrag in [false, true] {
        MockTap.refusedLayer = rejectOnlyDrag ? nil : layer
        MockTap.refusedDragLayer = rejectOnlyDrag ? layer : nil
        let started = service.start()
        compare(started && MockTap.activeCount == 1, "one complete listener survives rejection of layer \(layer.rawValue), drag only=\(rejectOnlyDrag)")
        if started { service.checkSingleLayer(excluding: layer) }
        service.stop()
        compare(stopped(), "single-layer stop releases both ports")
    }
}
MockTap.refusedLayer = nil
MockTap.refusedDragLayer = nil
let before = MockTap.activationCount
let starts = DispatchGroup()
let success = DispatchSemaphore(value: 0)
for _ in 0..<16 {
    DispatchQueue.global().async(group: starts) {
        if service.start() { success.signal() }
    }
}
precondition(starts.wait(timeout: .now() + 3) == .success)
compare((0..<16).allSatisfy { _ in success.wait(timeout: .now()) == .success }
        && MockTap.activationCount == before + 2 && Workers.count == 1 && service.hasHealthTimer,
        "16 concurrent starts share a single thread and activation")

let held = Gate()
service.holdHealthQueue(held)
precondition(held.entered.wait(timeout: .now() + 2) == .success)
service.ensureHealthy(forceReinstall: true)
service.setPaused(true)
service.onTapThread {}
let resumed = service.start()
held.resume.signal()
compare(resumed && service.hasHealthTimer, "resume restores the health timer")
service.onTapThread {}
compare(MockTap.activationCount == before + 4, "old queued health check cannot reinstall resumed tap")

for _ in 0..<30 {
    service.setPaused(true)
    service.onTapThread {}
    precondition(!service.hasHealthTimer && MockTap.activeCount == 0)
    precondition(service.start())
    service.disableMainWithoutNotification()
    service.ensureHealthy()
    precondition(service.hasHealthTimer)
    service.onTapThread {}
    precondition(MockTap.activeCount == 2)
}
compare(Workers.count == 1 && service.isRunning, "30 pause cycles reuse one worker and recheck health immediately")
let busy = Gate()
service.holdTapQueue(busy)
service.setPaused(true)
let successAfterPause = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    if service.start() { successAfterPause.signal() }
}
precondition(eventually { service.activating })
busy.resume.signal()
compare(successAfterPause.wait(timeout: .now() + 2) == .success && MockTap.activeCount == 2,
        "resume overtaking pause removes stale drag listener")
service.checkAfterRestore()
service.checkInterruptions()
compare(!service.hasHealthTimer, "failed tap stops periodic health checks during retry backoff")
compare(service.start() && MockTap.activeCount == 2, "normal start recovers a rejected tap")

let stalled = Gate()
service.holdTapQueue(stalled)
service.setPaused(true)
compare(!service.start() && !service.hasHealthTimer, "timeout while reactivating an existing loop")
compare(!service.start(), "retry cannot race the old loop's teardown")
stalled.resume.signal()
compare(stopped(), "timed-out activation never revives")
compare(service.start(), "retry after completed teardown")
service.stop()
compare(stopped(), "stop removes all taps, threads and health timers")
UserDefaults.standard.removePersistentDomain(forName: suite)
finish()
