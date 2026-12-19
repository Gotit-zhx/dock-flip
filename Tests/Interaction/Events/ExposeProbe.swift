import AppKit

// WindowManager 在 mc.display 下同时列出两个桌面，同一坐标优先命中桌面 1 的 B。
enum ExposeProbe {
    static let display = AXUIElementCreateApplication(7100)
    static let a = AXUIElementCreateApplication(7101)
    static let b = AXUIElementCreateApplication(7102)
    static var hit = b
    static var container = "mc.display"
    static var active: Set<UInt64> = [2]
    static var bSpaces: Set<UInt64> = [1]
    static var bIdentifier = "app.space.1"

    static func runningApplications(withBundleIdentifier id: String) -> [ProbeApplication] {
        id == "com.apple.WindowManager" ? [ProbeApplication(processIdentifier: getpid(), bundleURL: nil)] : []
    }

    static func hitTestWindow(at point: CGPoint) -> WindowHitInfo? {
        WindowHitInfo(windowID: 7000, ownerPID: getpid(), level: 19)
    }

    static func activeSpaceIDs() -> Set<UInt64> { active }
    static func spaces(for wid: CGWindowID) -> Set<UInt64> { wid == 501 ? [2] : bSpaces }
    static func ownerPID(forWindowID wid: CGWindowID) -> pid_t? { 777 }

    static func element(_ app: AXUIElement, _ x: Float, _ y: Float, _ out: inout AXUIElement?) -> AXError {
        out = hit
        return .success
    }

    static func attribute(_ item: AXUIElement, _ key: CFString, _ value: inout CFTypeRef?) -> AXError {
        switch key as String {
        case "AXParent": value = display
        case "AXChildren": value = (item == display ? [b, a] : [display]) as CFArray
        case "AXIdentifier": value = container as CFString
        default: return .attributeUnsupported
        }
        return .success
    }

    static func attributes(
        _ item: AXUIElement, _ keys: CFArray, _ options: AXCopyMultipleAttributeOptions, _ out: inout CFArray?
    ) -> AXError {
        var origin = CGPoint(x: item == a ? 100 : 0, y: 0)
        var size = CGSize(width: 300, height: 200)
        var values: [String: Any] = [
            "AXRole": "AXButton", "AXIdentifier": item == a ? "app.space.2" : bIdentifier,
            "wid": item == a ? 501 : 502, "AXPosition": AXValueCreate(.cgPoint, &origin)!,
            "AXSize": AXValueCreate(.cgSize, &size)!
        ]
        if item == display { values = ["AXRole": "AXGroup", "AXIdentifier": container] }
        out = (keys as! [String]).map { values[$0] ?? NSNull() } as CFArray
        return .success
    }
}

func verifyExposeSpaces(settings: DockFlipSettings) {
    let inspector = SystemExposeWindowInspector()
    func window(_ x: CGFloat = 150) -> CGWindowID? {
        inspector.inspectExposeWindow(at: CGPoint(x: x, y: 100))?.windowID
    }

    let flipper = FakeExposeFlipper()
    let tap = DockEventTapService(settings: settings, inspector: FakeInspector(), flipper: flipper, exposeInspector: inspector)
    tap.probe(.rightMouseDown, 150, number: 51)
    tap.probe(.rightMouseUp, 150, number: 51)
    tap.drain()
    compare(flipper.closedWindows.map { $0.1 } == [501], "E08 moving B to Space 1 then right-clicking A closes only A on Space 2")
    tap.stop()
    compare(inspector.enumerateVisibleExposeTargets().map(\.windowID) == [501], "E08 only prewarm A")
    compare(window(50) == nil, "E08 blank area above B on another Space does not close B")
    ExposeProbe.hit = ExposeProbe.display
    compare(window() == 501, "E09 display fallback skips B even when listed first")
    ExposeProbe.bSpaces = [1, 2]
    compare(window() == 501, "E09 skip another Space's preview of a pinned window")
    ExposeProbe.bIdentifier = "app.space.2"
    compare(window() == nil, "E09 ambiguous fallback must not guess between A and B")
    ExposeProbe.hit = ExposeProbe.b
    compare(window() == 502, "E10 keep a valid direct hit on the active Space")
    ExposeProbe.bSpaces = [1]
    compare(window() == 501, "E10 live membership rejects a stale AX identifier")
    ExposeProbe.bSpaces = []
    compare(window(50) == nil, "E10 missing window membership must not authorize a close")
    ExposeProbe.bSpaces = [1]
    ExposeProbe.active = [1, 2]
    ExposeProbe.bIdentifier = "app.space.1"
    compare(window() == 502, "E10 allow an active Space on a second display")
    ExposeProbe.active = []
    compare(window() == nil, "E10 missing active Space must not authorize a close")
    ExposeProbe.container = "appexpose.display"
    compare(window() == 502, "E11 App Exposé can show windows from other Spaces")
}
