import AppKit
import Foundation

// This executable is launched only by the probe. Its windows cannot become key,
// take mouse input or be constrained back onto any visible display.
private final class FixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private func write(_ line: String) {
    FileHandle.standardOutput.write(Data("\(ProcessInfo.processInfo.systemUptime) \(line)\n".utf8))
}

let parent = getppid()
let args = CommandLine.arguments
guard args.count == 3, let n = Int(args[1]), (1...20).contains(n), UUID(uuidString: args[2]) != nil
else { exit(2) }
let app = NSApplication.shared
_ = app.setActivationPolicy(.prohibited)
guard app.activationPolicy() == .prohibited, !app.isActive else { exit(3) }
NSWindow.allowsAutomaticWindowTabbing = false
let screenRight = (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 800
private var windows = [FixtureWindow]()
private var delayFirstMinimize = ProcessInfo.processInfo.environment["DOCKFLIP_TEST_BUSY"] == "1"
var observers: [NSObjectProtocol] = []
let center = NotificationCenter.default
observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: app, queue: nil) { _ in
    write("unexpected-activation")
    exit(4)
})

@MainActor func shutdown() {
    for window in windows { window.close() }
    exit(0)
}
let startTime = ProcessInfo.processInfo.systemUptime
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
    if getppid() != parent || ProcessInfo.processInfo.systemUptime - startTime > 45 { DispatchQueue.main.async { shutdown() } }
}

DispatchQueue.main.async {
    for i in 1...n {
        let frame = NSRect(x: screenRight + CGFloat(i) * 10, y: 100, width: 150, height: 100)
        let window = FixtureWindow(
            contentRect: frame, styleMask: [.titled, .miniaturizable],
            backing: .buffered, defer: false)
        window.title = "\(args[2])-\(i)"
        window.setAccessibilityElement(true)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.level = .normal
        window.setFrame(frame, display: false)
        guard NSScreen.screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else { exit(5) }
        windows.append(window)
        for (name, action) in [
            (NSWindow.didMiniaturizeNotification, "min"),
            (NSWindow.didDeminiaturizeNotification, "restore"),
            (NSWindow.didBecomeKeyNotification, "unexpected-key")
        ] {
            observers.append(center.addObserver(forName: name, object: window, queue: nil) { _ in
                write("\(action) \(window.windowNumber)")
                if action == "min", delayFirstMinimize {
                    // 模拟目标应用刚收起后主线程繁忙，第二击发起的跨进程读取会稍晚返回。
                    delayFirstMinimize = false
                    Thread.sleep(forTimeInterval: 0.62)
                    write("responsive")
                }
            })
        }
        window.orderBack(nil)
        write("window \(window.windowNumber) \(window.isVisible) \(window.isOnActiveSpace)")
    }
    write("ready \(app.activationPolicy().rawValue)")
    DispatchQueue.global().async {
        _ = FileHandle.standardInput.readDataToEndOfFile()
        DispatchQueue.main.async { shutdown() }
    }
}
app.run()
