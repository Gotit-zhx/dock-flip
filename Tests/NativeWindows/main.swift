import AppKit
import ApplicationServices
import Foundation

extension Bundle { static let module = Bundle.main }
let now = { ProcessInfo.processInfo.systemUptime }
func screenLocked() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool == true
}

struct Event {
    let time: Double
    let name: String
    let id: Int
    init?(_ line: Substring) {
        let parts = line.split(separator: " ")
        guard parts.count >= 2, let value = Double(parts[0]) else { return nil }
        time = value
        name = String(parts[1])
        id = parts.count < 3 ? -1 : Int(parts[2]) ?? -1
    }
}

enum Fixture {
    static let child = Process()
    static let uuid = UUID().uuidString
    static let log = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(uuid)
    // A private rule key, independent of any installed application.
    static let appURL = log.appendingPathExtension("app").resolvingSymlinksInPath()
    static var app: NSRunningApplication? {
        guard child.isRunning else { return nil }
        return NSRunningApplication(processIdentifier: child.processIdentifier)
    }
    static var windows: [AXUIElement] = []
    static var registeredIDs: [Int] = []
    private static let lock = NSLock()
    private static var blocked = false
    static var refused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return blocked
    }
    static func block() {
        lock.lock()
        blocked = true
        lock.unlock()
    }
    static var focus: [Int] = []
    static var requests: [String] = []
    static var baseTime = now()
    // 只在 slow-reply 用例中延迟交回首个成功的还原回执，不阻塞子进程的原生动画。
    static var holdFirstRestore = false
    static let didRestore = DispatchSemaphore(value: 0)
    static let releaseRestore = DispatchSemaphore(value: 0)
    private static var issuedRestore = false
    static var restoreStarted: Bool { lock.withLock { issuedRestore } }
    static var events: [Event] {
        let lines = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return lines.split(separator: "\n").compactMap(Event.init)
    }
    // The original handles, UUIDs and IDs are verified before the first operation.
    // Check the live child and handle again before every access that mutates state.
    static func validate(_ element: AXUIElement) -> Int? {
        var pid: pid_t = 0
        guard let current = app, current.activationPolicy == .prohibited, !current.isActive,
              AXUIElementGetPid(element, &pid) == .success, pid == child.processIdentifier,
              let index = windows.firstIndex(where: { CFEqual($0, element) }) else {
            block()
            return nil
        }
        return registeredIDs[index]
    }
    static func setAttribute(_ element: AXUIElement, _ key: CFString, _ value: CFTypeRef) -> AXError {
        guard key == kAXMinimizedAttribute as CFString, let id = validate(element) else {
            block()
            return .notImplemented
        }
        let action = CFEqual(value, kCFBooleanTrue) ? "min" : "restore"
        let start = now()
        if action == "restore" { lock.withLock { issuedRestore = true } }
        let result = AXUIElementSetAttributeValue(element, key, value)
        requests.append("+\(Int((start-baseTime)*1000))ms:\(action)[\(id)]=\(result.rawValue)/\(Int((now()-start)*1000))ms")
        if holdFirstRestore, action == "restore", result == .success {
            holdFirstRestore = false
            didRestore.signal()
            if releaseRestore.wait(timeout: .now() + 2) == .timedOut { block() }
        }
        return result
    }
    static func recordReadback(id: CGWindowID?, start: UInt64) {
        let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        requests.append("readback[\(id ?? 0)]/\(elapsed)ms")
    }
    static func refuseAction(_ element: AXUIElement, _ key: CFString) -> AXError {
        block()
        return .notImplemented
    }
    static func recordFocus(pid: pid_t, window: AXUIElement) {
        guard pid == child.processIdentifier, let id = validate(window) else { block(); return }
        focus.append(id)
    }
    static func minimizedIDs() -> [Int]? {
        var result = [Int]()
        for (win, id) in zip(windows, registeredIDs) {
            var value: CFTypeRef?
            let rc = AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &value)
            guard rc == .success, let state = value as? NSNumber else {
                print("AXMinimized error=\(rc.rawValue) id=\(id) trusted=\(AXIsProcessTrusted()) running=\(child.isRunning)")
                return nil
            }
            if state.boolValue { result.append(id) }
        }
        return result
    }
    static var lastFailure = ""
    static func loadWindows(_ count: Int) -> Bool {
        guard let proc = app, proc.activationPolicy == .prohibited, !proc.isActive else { return false }
        let target = AXUIElementCreateApplication(proc.processIdentifier)
        AXUIElementSetMessagingTimeout(target, 0.5)
        var raw: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &raw)
        guard result == .success, let list = raw as? [AXUIElement], list.count == count else {
            lastFailure = "AXWindows error=\(result.rawValue) count=\((raw as? [AXUIElement])?.count ?? -1)"
            return false
        }
        let ids = events.filter { $0.name == "window" }.map(\.id)
        guard ids.count == count else { return false }
        var verified = [Int]()
        for win in list {
            var name: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &name)
            let id = Int(SpaceWindowResolver.shared.windowID(for: win) ?? 0)
            guard error == .success, !CFEqual(win, target), id > 0,
                  let index = ids.firstIndex(of: id), name as? String == "\(uuid)-\(index + 1)" else {
                lastFailure = "AXApplication=\(CFEqual(win, target)) AXTitle=\(error.rawValue) windowID=\(id)"
                return false
            }
            verified.append(id)
        }
        guard Set(verified).count == count else { return false }
        registeredIDs = verified
        windows = list
        return true
    }
}

final class Inspector: DockItemInspecting {
    var useLiveVisibility = false

    func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot? {
        guard let app = Fixture.app else { return nil }
        let events = Fixture.events
        let count = events.filter { $0.name == "min" }.count - events.filter { $0.name == "restore" }.count
        // 动画开始后，实际有可见窗口的时间可能早于 AppKit 完成通知。
        let visible = useLiveVisibility
            ? !SpaceWindowResolver.shared.onScreenWindowIDs(for: app.processIdentifier).isEmpty
            : count < Fixture.windows.count
        return .init(
            pid: app.processIdentifier, isRunning: true, isFrontmost: true, isHidden: false,
            hasVisibleWindowOnCurrentSpace: visible,
            hasMinimizedWindowOnCurrentSpace: count > 0, applicationPath: Fixture.appURL.path)
    }
}

@discardableResult
func wait(_ timeout: Double, until condition: () -> Bool) -> Bool {
    let end = now() + timeout
    while !condition() {
        if now() >= end { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.015))
    }
    return true
}

enum Mode: String {
    case normal
    case managed
    case managedAll = "managed-all"
    case managedRetake = "managed-retake"
    case idle, cycling, burst, busy
    case slowReply = "slow-reply"

    var repeated: Bool { self == .idle || self == .cycling || self == .slowReply || self == .burst || self == .busy }
}

func probe(count: Int, retap: Int, mode: Mode) throws -> Bool {
    print("CASE bash Tests/NativeWindows/run.sh \(count) \(retap) \(mode.rawValue)")
    guard !screenLocked() else {
        print("SKIP session locked before setup, no test windows created")
        return false
    }
    guard AXIsProcessTrusted() else {
        print("SKIP Accessibility access unavailable. No request made.")
        return false
    }
    let child = Fixture.child
    let pipe = Pipe()
    child.executableURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Fixture")
    child.arguments = [String(count), Fixture.uuid]
    child.environment = ProcessInfo.processInfo.environment.merging(
        ["DOCKFLIP_TEST_BUSY": mode == .busy ? "1" : "0"], uniquingKeysWith: { _, testValue in testValue })
    child.standardInput = pipe
    FileManager.default.createFile(atPath: Fixture.log.path, contents: nil)
    child.standardOutput = try FileHandle(forWritingTo: Fixture.log)
    try child.run()
    defer {
        pipe.fileHandleForWriting.closeFile()
        if !wait(2, until: { !child.isRunning }) { child.terminate() }
        child.waitUntilExit()
    }

    guard wait(4, until: { Fixture.events.contains { $0.name == "ready" } }),
          wait(2, until: { Fixture.loadWindows(count) }), !Fixture.events.contains(where: { $0.name.hasPrefix("unexpected") }) else {
        print("SKIP fixture unavailable or not isolated", Fixture.lastFailure)
        return false
    }
    Thread.sleep(forTimeInterval: 0.1)
    let initial = Fixture.events.filter { $0.name == "window" }.map(\.id)
    print("Initial: orderedBack=\(initial) AX=\(Fixture.registeredIDs)")
    if ProcessInfo.processInfo.environment["VERIFY_ONLY"] == "1" {
        print("read-only", Fixture.events)
        return true
    }
    let defaults = UserDefaults(suiteName: Fixture.uuid)!
    defer { defaults.removePersistentDomain(forName: Fixture.uuid) }
    defaults.register(defaults: [
        "dockflip.flipAction": "minimize",
        "dockflip.fallbackToHideOnNonMinimizable": false,
    ])
    let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
    var manual = [Int]()
    if mode != .normal && !mode.repeated {
        settings.setApplicationRule(for: Fixture.appURL, behavior: .managed)
        guard settings.configSnapshot().resolved(for: Fixture.appURL.path).managedOnly else {
            print("DIFF application rule is not active")
            return false
        }
    }
    if mode == .managed {
        guard let id = initial.last, let index = Fixture.registeredIDs.firstIndex(of: id),
              Fixture.setAttribute(Fixture.windows[index], kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success,
              wait(2, until: { Fixture.events.contains { $0.name == "min" && $0.id == id } })
        else {
            print("SKIP could not prepare the manually minimized window")
            return false
        }
        manual = [id]
        Fixture.requests.removeAll()
    }
    Fixture.holdFirstRestore = mode == .slowReply
    let inspector = Inspector()
    inspector.useLiveVisibility = mode.repeated
    let tap = DockEventTapService(settings: settings, inspector: inspector, flipper: SystemAppFlipper())
    defer { tap.stop() }
    let notifications = DistributedNotificationCenter.default()
    let lock = notifications.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
        tap.cancelPendingActions()
    }
    defer { notifications.removeObserver(lock) }
    let budget = max(2.5, Double(count) * 0.5 + 1)
    var intercepted = true
    func click() -> Double {
        guard !screenLocked() else { tap.cancelPendingActions(); intercepted = false; return now() }
        let interceptedDown = tap.inject(.leftMouseDown)
        Thread.sleep(forTimeInterval: mode == .busy ? 0.012 : 0.060)
        let start = now()
        let interceptedUp = tap.inject(.leftMouseUp)
        if !interceptedDown || !interceptedUp { intercepted = false }
        if mode.repeated {
            print("Click +\(Int((start-Fixture.baseTime)*1000))ms down=\(interceptedDown) up=\(interceptedUp)")
        }
        return start
    }
    Fixture.baseTime = now()
    let start = click()
    let expectedMinimize = initial.filter { !manual.contains($0) }
    var handoff = Double.infinity
    if retap == 0 {
        guard wait(budget, until: { Fixture.events.filter { $0.name == "min" }.count == count }) else {
            tap.drain()
            let completed = Fixture.events.filter { $0.name == "min" }.map(\.id)
            print("DIFF first minimize incomplete, notifications=\(completed) AX", Fixture.requests.joined(separator: " "))
            return false
        }
        if mode == .managedRetake {
            tap.drain()
            handoff = now()
            guard let id = initial.first, let index = Fixture.registeredIDs.firstIndex(of: id),
                  Fixture.setAttribute(Fixture.windows[index], kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success,
                  wait(2, until: { Fixture.events.contains { $0.name == "restore" && $0.id == id } }),
                  Fixture.setAttribute(Fixture.windows[index], kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success,
                  wait(2, until: { Fixture.events.contains { $0.name == "min" && $0.id == id && $0.time >= handoff } })
            else {
                print("DIFF manual window retake failed")
                return false
            }
            manual = [id]
            print("Retook window=\(id)")
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
    } else {
        // Reserve a short interval for the read-only WindowServer scan.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: max(0, start + Double(retap) / 1000 - 0.035 - now())))
    }
    let sampled = now()
    let resolver = SpaceWindowResolver.shared
    let scan = resolver.scanWindowServerSpaces(for: child.processIdentifier)
    let noSpaces = Fixture.registeredIDs.filter { resolver.spaces(for: CGWindowID($0)).isEmpty }
    print("Before retap at \(Int((sampled - start) * 1000))ms: noSpaces=\(noSpaces) " +
        "onScreen=\(scan.onScreenWindowIDs.sorted()) layer0=\(scan.allLayerZeroWindowIDs.sorted())")
    let remaining = start + Double(retap) / 1000 - now()
    if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
    let pressed = now()
    let interval = Int((pressed - start) * 1000)
    let second = click()
    if mode.repeated {
        // 首批收起尚未结束时，两个相反请求可以合并。逐窗核对通知与最终 AX 状态，
        // 既不要求播放无意义的中间动画，也不允许只完成一部分或先收起后弹回。
        var coalesced = false
        var extraClicks = 0
        func settled(_ clickNumber: Int, minimized: Bool) -> Bool {
            let expected = minimized ? Set(initial) : []
            var firstBatchDone: Double?
            let changed = wait(intercepted ? budget * 2 : budget) {
                let events = Fixture.events
                let restores = events.filter { $0.name == "restore" }.count
                let balance = events.filter { $0.name == "min" }.count - restores
                guard balance == expected.count else { return false }
                if clickNumber != 3 || restores >= count { return true }
                // 刚收完的瞬间，排队的第二击可能尚未开始。先留出一段稳定时间。
                guard retap != 0, !Fixture.restoreStarted else { return false }
                guard let since = firstBatchDone else { firstBatchDone = now(); return false }
                return now() - since >= 0.65
            }
            tap.drain()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
            tap.drain()
            var reported = Set<Int>()
            let events = Fixture.events
            var restores = [Int: Int]()
            for event in events {
                if event.name == "min", !reported.insert(event.id).inserted { return false }
                if event.name == "restore" {
                    guard reported.remove(event.id) != nil else { return false }
                    restores[event.id, default: 0] += 1
                }
            }
            if clickNumber == 3 { coalesced = retap != 0 && !Fixture.restoreStarted }
            let cycles = clickNumber / 2 - (coalesced ? 1 : 0)
            let actual = Fixture.minimizedIDs().map(Set.init)
            print("After click \(clickNumber + extraClicks) minimized=\(reported.sorted()) AX=\(actual?.sorted() ?? [-1]) coalesced=\(coalesced)")
            return changed && reported == expected && actual == expected && intercepted && !Fixture.refused
                && initial.allSatisfy { restores[$0, default: 0] == cycles }
                && (minimized || !Fixture.focus.isEmpty) && Fixture.focus.allSatisfy { $0 == initial.first }
                && child.isRunning && !screenLocked() && !events.contains { $0.name.hasPrefix("unexpected") }
        }
        defer {
            tap.drain()
            print("AX", Fixture.requests.joined(separator: " "))
        }
        if mode == .idle {
            guard settled(2, minimized: false) else { return false }
        } else {
            if mode == .slowReply, Fixture.didRestore.wait(timeout: .now() + 1) != .success { return false }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: max(0, second + 0.340 - now())))
        }
        let restored = Fixture.events.filter { $0.name == "restore" }.count
        if mode == .busy {
            guard let resumed = Fixture.events.first(where: { $0.name == "responsive" }),
                  resumed.time - second > 0.08, Fixture.restoreStarted else {
                print("SKIP busy fixture did not delay the restore as expected")
                return false
            }
            print("AX busy for \(Int((resumed.time - second) * 1000))ms after second release")
        }
        print("Before third +\(Int((now()-second)*1000))ms after second, restoreStarted=\(Fixture.restoreStarted) restored=\(restored)/\(count)")
        _ = click()
        if mode == .slowReply { Fixture.releaseRestore.signal() }
        if mode == .burst {
            for _ in 0..<2 {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.340))
                let completed = Fixture.events.filter { $0.name == "restore" }.count
                guard completed > 0, completed < count else {
                    print("SKIP expected a partially completed restore, saw \(completed)/\(count)")
                    return false
                }
                print("Repeat while restoring \(completed)/\(count)")
                _ = click()
                extraClicks += 1
            }
        }
        guard settled(3, minimized: true) else {
            print("DIFF did not return to fully minimized state after restore")
            return false
        }
        _ = click()
        guard settled(4, minimized: false) else { print("DIFF subsequent click did not restore all"); return false }
        _ = click()
        guard settled(5, minimized: true) else { print("DIFF subsequent click did not minimize all"); return false }
        print("PASS count=\(count) mode=\(mode.rawValue) retap=\(retap) clicks=\(5 + extraClicks)")
        return true
    }
    wait(budget * 2) { Fixture.events.filter { $0.name == "restore" && $0.time >= second }.count >= count - manual.count }
    tap.drain()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
    tap.drain()

    let all = Fixture.events
    let minimized = all.filter { $0.name == "min" && $0.time >= start && $0.time < handoff }
    let before = minimized.filter { $0.time <= pressed }.count
    let restored = all.filter { $0.name == "restore" && $0.time >= second }
    let targets = initial.filter { !manual.contains($0) }
    let final = Fixture.minimizedIDs()
    let complete = minimized.map(\.id) == expectedMinimize.reversed() && restored.map(\.id) == targets.reversed()
        && all.filter { $0.name == "restore" && $0.time < second }.count == (mode == .managedRetake ? 1 : 0)
        && all.filter { $0.name == "min" }.count == count + (mode == .managedRetake ? 1 : 0)
    let ok = complete && !Fixture.focus.isEmpty && Fixture.focus.allSatisfy { $0 == targets.first } && final == manual
        && intercepted && !Fixture.refused && child.isRunning && !all.contains(where: { $0.name.hasPrefix("unexpected") })
    func duration(_ end: Double?, _ origin: Double) -> String {
        end.map { "\(Int(($0 - origin) * 1000))ms" } ?? "-"
    }
    print("\(ok ? "PASS" : "DIFF") count=\(count) mode=\(mode.rawValue) retap=\(retap) second=\(interval)ms minimizedAtPress=\(before) " +
        "min=\(minimized.map(\.id)) in \(duration(minimized.last?.time, start)) " +
        "restore=\(restored.map(\.id)) in \(duration(restored.last?.time, second)) " +
        "focusRequests=\(Fixture.focus) manual=\(manual) finalMinimized=\(final ?? [-1])")
    print("AX", Fixture.requests.joined(separator: " "))
    if !ok {
        tap.stop()
        tap.drain()
        let readable = Fixture.loadWindows(count)
        print("After: AX readable=\(readable) \(readable ? "" : Fixture.lastFailure) refused=\(Fixture.refused) intercepted=\(intercepted)")
    }
    return ok
}

let args = CommandLine.arguments
guard (3...4).contains(args.count), let mode = Mode(rawValue: args.count == 4 ? args[3] : "normal"),
      let count = Int(args[1]), (([Mode.managed, .managedRetake].contains(mode) ? 2 : 1)...20).contains(count),
      let retap = Int(args[2]), [0, 340, 595].contains(retap), mode != .managedRetake || retap == 0,
      (mode != .slowReply && mode != .busy) || (count == 1 && retap == 0),
      mode != .burst || (count >= 10 && retap == 0) else {
    print("usage: bash Tests/NativeWindows/run.sh [1..20 0|340|595 [normal|managed-all|managed|managed-retake|idle|cycling|slow-reply|busy|burst]]")
    exit(2)
}
let passed = try probe(count: count, retap: retap, mode: mode)
if screenLocked() {
    print("STOP session locked, remaining tests cannot verify AX window identity")
    exit(77)
}
exit(passed ? 0 : 1)
