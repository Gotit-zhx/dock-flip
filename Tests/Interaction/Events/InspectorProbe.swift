import AppKit

// Stub only the inspector's reads of the Dock, app list and window server.
struct ProbeApplication {
    let processIdentifier: pid_t
    let bundleURL: URL?
    var isHidden = false
    var isTerminated = false
    var activationPolicy = NSApplication.ActivationPolicy.regular

    static func runningApplications(withBundleIdentifier id: String) -> [Self] {
        id == "com.apple.dock" ? [Self(processIdentifier: getpid(), bundleURL: nil)] : []
    }
}

final class ProbeWorkspace {
    static let shared = ProbeWorkspace()
    var frontmostApplication: ProbeApplication?
    var runningApplications: [ProbeApplication] = []
    var iconURL: Any = NSNull()
    var canReadWindows = true
    var hitErrors: [AXError] = []
    var batchError: AXError = .success
    var timeoutKey: String?
    var hitDelay: TimeInterval = 0
    var onHit: (() -> Void)?
    var childHit = false
    var hitCount = 0
    var batchCount = 0
    var singleReads: [String] = []

    static func hit(_ app: AXUIElement, _ x: Float, _ y: Float, _ out: inout AXUIElement?) -> AXError {
        shared.hitCount += 1
        shared.onHit?()
        if shared.hitDelay > 0 { Thread.sleep(forTimeInterval: shared.hitDelay) }
        if !shared.hitErrors.isEmpty { return shared.hitErrors.removeFirst() }
        out = app
        return .success
    }

    static func attribute(_ item: AXUIElement, _ key: CFString, _ value: inout CFTypeRef?) -> AXError {
        let name = key as String
        shared.singleReads.append(name)
        if shared.timeoutKey == name { return .cannotComplete }
        switch name {
        case "AXRole": value = "AXDockItem" as CFString
        case "AXSubrole": value = "AXApplicationDockItem" as CFString
        case "AXIsApplicationRunning": value = kCFBooleanTrue
        case "AXURL": value = shared.iconURL as AnyObject
        case "AXParent": value = item
        default: return .attributeUnsupported
        }
        return .success
    }

    static func attributes(
        _ item: AXUIElement, _ keys: CFArray, _ options: AXCopyMultipleAttributeOptions, _ out: inout CFArray?
    ) -> AXError {
        shared.batchCount += 1
        guard shared.batchError == .success else { return shared.batchError }
        let attributes: [String: Any] = [
            "AXRole": shared.childHit ? "AXImage" : "AXDockItem",
            "AXSubrole": "AXApplicationDockItem", "AXTitle": "Twins",
            "AXIsApplicationRunning": true, "AXURL": shared.iconURL,
        ]
        shared.childHit = false
        out = (keys as! [String]).map { attributes[$0] ?? NSNull() } as CFArray
        return .success
    }

    static func windows(_ options: CGWindowListOption, _ id: CGWindowID) -> CFArray? {
        guard shared.canReadWindows else { return nil }
        return shared.runningApplications.map { app -> [String: Any] in
            [
                kCGWindowOwnerPID as String: app.processIdentifier, kCGWindowLayer as String: 0,
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 500, height: 400).dictionaryRepresentation,
            ]
        } as CFArray
    }
}

func verifyInspector(first: URL, second: URL) {
    let inspector = SystemDockItemInspector()
    let workspace = ProbeWorkspace.shared
    let a = ProbeApplication(processIdentifier: 301, bundleURL: first)
    let b = ProbeApplication(processIdentifier: 302, bundleURL: second)
    workspace.frontmostApplication = a
    workspace.runningApplications = [a, b]
    workspace.iconURL = second
    func inspect(_ resolveBackground: Bool) -> DockClickedAppSnapshot? {
        inspector.inspectDockApp(at: .zero, resolveNonFrontmost: resolveBackground)
    }
    compare(inspect(false) == nil, "B02 click B never hides same-name A")
    let target = inspect(true)
    compare(target?.pid == 302 && target?.isFrontmost == false, "B02 B resolves to background B")
    workspace.onHit = { workspace.frontmostApplication = b }
    compare(inspect(true)?.isFrontmost == true, "B02 use the foreground app after resolving the restored icon")
    workspace.onHit = nil
    workspace.frontmostApplication = a
    let decision = DockClickDecisionEngine().evaluate(
        event: .init(modifiers: [], clickCount: 1, timestamp: 1),
        clickedApp: target, config: DockFlipConfig(flipAction: .minimize))
    compare(decision == .passThrough, "B02 native activation for visible B")
    let native = ApplicationRule(path: second.path, behavior: .system)
    let minimize = ApplicationRule(path: second.path, behavior: .minimizeFront)
    let nativeConfig = DockFlipConfig(flipAction: .minimize, applicationRules: [native])
    compare(inspector.inspectDockApp(at: .zero, configuration: nativeConfig) == nil, "R08 native override bypasses controller")
    let config = DockFlipConfig(flipAction: .hide, applicationRules: [minimize])
    compare(inspector.inspectDockApp(at: .zero, configuration: config)?.applicationPath == second.resolvingSymlinksInPath().path,
            "R09 local override resolves background app despite global hide")
    workspace.runningApplications.append(ProbeApplication(processIdentifier: 303, bundleURL: second))
    compare(inspect(true) == nil, "B02 ambiguous background processes")
    let alias = ProbeApplication(processIdentifier: 304, bundleURL: URL(fileURLWithPath: "/private/var/tmp/Example.app", isDirectory: true))
    workspace.runningApplications = [a, alias]
    workspace.iconURL = URL(fileURLWithPath: "/var/tmp/Example.app", isDirectory: true)
    compare(inspect(true)?.pid == 304, "R10 aliases resolve to the same background process")
    workspace.iconURL = URL(string: "file://other.invalid/var/tmp/Example.app")!
    compare(inspect(true) == nil, "R11 a remote URL never targets a local app")
    workspace.iconURL = NSNull()
    compare(inspect(true) == nil, "B02 missing identity passes through")
    workspace.iconURL = first.path
    compare(inspect(false)?.isFrontmost == true, "B02 raw path identifies front application")
    workspace.canReadWindows = false
    compare(inspect(true) == nil, "B02 unavailable window list cannot imply minimized")
    workspace.canReadWindows = true
    workspace.hitCount = 0
    workspace.hitErrors = [.invalidUIElement]
    compare(inspect(false)?.pid == 301 && workspace.hitCount == 2, "B03 stale cached Dock handle is retried once")
    workspace.hitCount = 0
    workspace.hitErrors = [.cannotComplete]
    compare(inspect(false) == nil && workspace.hitCount == 1, "B04 timed-out hit stops without another Dock request")
    workspace.batchError = .cannotComplete
    compare(inspect(false) == nil && workspace.singleReads.isEmpty, "B05 batch timeout never starts individual reads")
    workspace.batchError = .notImplemented
    workspace.timeoutKey = "AXIsApplicationRunning"
    compare(inspect(false) == nil && workspace.singleReads == ["AXRole", "AXSubrole", "AXIsApplicationRunning"],
            "B06 individual timeout stops before URL lookup")
    workspace.timeoutKey = nil
    compare(inspect(false)?.pid == 301, "B07 unsupported batch still resolves using individual reads")
    workspace.batchError = .success
    workspace.childHit = true
    workspace.singleReads.removeAll()
    compare(inspect(false)?.pid == 301 && workspace.singleReads == ["AXParent"], "B08 resolve icon through child")
    workspace.hitDelay = 0.10
    workspace.batchCount = 0
    compare(inspect(false) == nil && workspace.batchCount == 0, "B09 slow hit exhausts budget for follow-up reads")
    workspace.hitDelay = 0
    compare(inspect(false)?.pid == 301, "B10 next click gets a fresh budget")
    workspace.canReadWindows = false
    compare(inspector.verifyDockApp(at: .zero, expectedPID: 301) == .sameApp,
            "B11 verifyDockApp matches front app without scanning WindowServer")
    workspace.iconURL = second
    workspace.runningApplications = [a, b]
    compare(inspector.verifyDockApp(at: .zero, expectedPID: 302) == .sameApp,
            "B12 verifyDockApp matches background app")
    compare(inspector.verifyDockApp(at: .zero, expectedPID: 301) == .leftTarget,
            "B13 verifyDockApp reports leftTarget on a different app")
    workspace.hitErrors = [.cannotComplete]
    compare(inspector.verifyDockApp(at: .zero, expectedPID: 302) == .unavailable,
            "B14 verifyDockApp reports unavailable on Dock AX hit timeout")
    workspace.batchError = .cannotComplete
    compare(inspector.verifyDockApp(at: .zero, expectedPID: 302) == .unavailable,
            "B15 verifyDockApp reports unavailable on Dock AX attribute timeout")
    workspace.batchError = .success
    workspace.canReadWindows = true
}
