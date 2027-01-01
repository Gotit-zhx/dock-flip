import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Testing
import os

@testable import DockFlipCore

// MARK: - Deterministic Test Doubles (Zero Source Patching)

private final class InstantWaitScheduler: ActionWaitScheduling, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: UInt64(1_000_000_000))

    func uptimeNanoseconds() -> UInt64 {
        state.withLock { $0 }
    }

    @discardableResult
    func wait(nanoseconds: UInt64, shouldContinue: () -> Bool) -> Bool {
        guard shouldContinue() else { return false }
        state.withLock { $0 &+= nanoseconds }
        return shouldContinue()
    }
}

private func fakeAXHandle(_ id: UInt32) -> AXUIElement {
    AXUIElementCreateApplication(Int32(id))
}

private func fakeAXID(_ element: AXUIElement) -> UInt32 {
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    return UInt32(pid)
}

@Suite("System Inspectors & Window Actions (DI)")
struct SystemInspectorsAndWindowsTests {
    // MARK: - SystemDockItemInspector (B02–B15, R08–R11)

    private final class DockInspectorHarness: AXSystemPort, WorkspacePort, SpaceWindowResolving, @unchecked Sendable {
        var frontmost: RunningAppDescriptor?
        var apps: [RunningAppDescriptor] = []
        var iconURL: Any = NSNull()
        var canReadWindows = true
        var hasVisibleWindows = true
        var hitErrors: [AXError] = []
        var batchError: AXError = .success
        var timeoutKey: String?
        var hitDelay: TimeInterval = 0
        var onHit: (() -> Void)?
        var childHit = false
        var hitCount = 0
        var batchCount = 0
        var singleReads: [String] = []

        func setMessagingTimeout(_ element: AXUIElement, seconds: Float) -> AXError { .success }

        func copyElementAtPosition(_ application: AXUIElement, x: Float, y: Float) -> (AXError, AXUIElement?) {
            hitCount += 1
            onHit?()
            if hitDelay > 0 {
                let end = MonotonicClock.uptimeSeconds() + hitDelay
                while MonotonicClock.uptimeSeconds() < end {}
            }
            if !hitErrors.isEmpty { return (hitErrors.removeFirst(), nil) }
            return (.success, application)
        }

        func copyAttributeValue(_ element: AXUIElement, attribute: CFString) -> (AXError, CFTypeRef?) {
            let name = attribute as String
            singleReads.append(name)
            if timeoutKey == name { return (.cannotComplete, nil) }
            switch name {
            case "AXRole": return (.success, "AXDockItem" as CFString)
            case "AXSubrole": return (.success, "AXApplicationDockItem" as CFString)
            case "AXIsApplicationRunning": return (.success, kCFBooleanTrue)
            case "AXURL": return (.success, iconURL as AnyObject)
            case "AXParent": return (.success, element)
            default: return (.attributeUnsupported, nil)
            }
        }

        func copyMultipleAttributeValues(_ element: AXUIElement, attributes: CFArray) -> (AXError, CFArray?) {
            batchCount += 1
            guard batchError == .success else { return (batchError, nil) }
            let attrs: [String: Any] = [
                "AXRole": childHit ? "AXImage" : "AXDockItem",
                "AXSubrole": "AXApplicationDockItem",
                "AXTitle": "Twins",
                "AXIsApplicationRunning": true,
                "AXURL": iconURL
            ]
            childHit = false
            let keys = (attributes as? [String]) ?? []
            return (.success, keys.map { attrs[$0] ?? NSNull() } as CFArray)
        }

        func setAttributeValue(_ element: AXUIElement, attribute: CFString, value: CFTypeRef) -> AXError {
            .attributeUnsupported
        }
        func performAction(_ element: AXUIElement, action: CFString) -> AXError { .actionUnsupported }
        func copyWindowList(options: CGWindowListOption, relativeToWindow: CGWindowID) -> [NSDictionary]? {
            guard canReadWindows else { return nil }
            guard hasVisibleWindows else { return [] }
            return apps.map { app in
                [
                    kCGWindowOwnerPID as String: app.processIdentifier,
                    kCGWindowLayer as String: 0,
                    kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 500, height: 400).dictionaryRepresentation
                ] as NSDictionary
            }
        }

        func frontmostApplication() -> RunningAppDescriptor? { frontmost }
        func runningApplications() -> [RunningAppDescriptor] { apps }
        func runningApplications(withBundleIdentifier bundleID: String) -> [RunningAppDescriptor] {
            bundleID == DockFlipConstants.dockBundleIdentifier
                ? [RunningAppDescriptor(processIdentifier: getpid(), bundleURL: nil, bundleIdentifier: bundleID)]
                : []
        }
        func runningApplication(pid: pid_t) -> RunningAppDescriptor? {
            apps.first { $0.processIdentifier == pid }
        }
        func hideApplication(pid: pid_t) -> Bool { true }

        func ownerPID(of window: AXUIElement) -> pid_t? { nil }
        func activeSpaceIDs() -> Set<UInt64> { [5] }
        func primaryActiveSpaceID() -> UInt64? { 5 }
        func windowID(for axWindow: AXUIElement) -> CGWindowID? { nil }
        func spaces(for windowID: CGWindowID) -> Set<UInt64> { [] }
        func onScreenWindowIDs(for pid: pid_t) -> Set<CGWindowID> { [] }
        func allLayerZeroWindowIDs(
            for pid: pid_t, fallback: Set<CGWindowID>, inspect: (CGWindowID, NSDictionary) -> Void
        ) -> Set<CGWindowID> { fallback }
        func scanWindowServerSpaces(for pid: pid_t, precomputedOnScreenIDs: Set<CGWindowID>?) -> WindowServerSpaceScan {
            WindowServerSpaceScan(
                activeSpaceIDs: [5], onScreenWindowIDs: precomputedOnScreenIDs ?? [],
                allLayerZeroWindowIDs: [], hasOffScreenWindowOnActiveSpace: false, hasWindowOnOtherSpace: false
            )
        }
        func ownerPID(forWindowID windowID: CGWindowID) -> pid_t? { nil }
        func hitTestWindow(at point: CGPoint) -> WindowHitInfo? { nil }
        func findWindowViaRemoteToken(pid: pid_t, windowID: CGWindowID, shouldContinue: () -> Bool) -> AXUIElement? {
            nil
        }
        func focusWindowOnCurrentSpace(pid: pid_t, window: AXUIElement, windowID: CGWindowID?, raiseWindow: Bool)
            -> Bool
        { true }
        func observeManagedWindows(
            pid: pid_t, windows: [AXUIElement], shouldContinue: () -> Bool,
            handler: @escaping @Sendable (AXUIElement) -> Void
        ) -> AnyObject? { nil }
    }

    @Test("SystemDockItemInspector identity, aliases, timeouts, and verifyDockApp (B02–B15, R08–R11)")
    func dockItemInspectorScenarios() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "DockFlipInspect-\(UUID().uuidString)", isDirectory: true)
        let first = dir.appendingPathComponent("A/Twins.app", isDirectory: true)
        let second = dir.appendingPathComponent("B/Twins.app", isDirectory: true)
        let link = dir.appendingPathComponent("Alias.app")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        defer { try? FileManager.default.removeItem(at: dir) }

        let h = DockInspectorHarness()
        let inspector = SystemDockItemInspector(spaceResolver: h, axPort: h, workspacePort: h)
        let a = RunningAppDescriptor(processIdentifier: 301, bundleURL: first)
        let b = RunningAppDescriptor(processIdentifier: 302, bundleURL: second)
        h.frontmost = a
        h.apps = [a, b]
        h.iconURL = second

        let hideConfig = DockFlipConfig(flipAction: .hide)
        let minConfig = DockFlipConfig(flipAction: .minimize)

        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig) == nil)
        let target = inspector.inspectDockApp(at: .zero, configuration: minConfig)
        #expect(target?.pid == 302 && target?.isFrontmost == false)

        h.onHit = { h.frontmost = b }
        #expect(inspector.inspectDockApp(at: .zero, configuration: minConfig)?.isFrontmost == true)
        h.onHit = nil
        h.frontmost = a

        let nativeConfig = DockFlipConfig(
            flipAction: .minimize, applicationRules: [ApplicationRule(path: second.path, behavior: .system)])
        #expect(inspector.inspectDockApp(at: .zero, configuration: nativeConfig) == nil)

        let overrideConfig = DockFlipConfig(
            flipAction: .hide, applicationRules: [ApplicationRule(path: second.path, behavior: .minimizeFront)])
        #expect(
            inspector.inspectDockApp(at: .zero, configuration: overrideConfig)?.applicationPath
                == second.resolvingSymlinksInPath().path)

        h.apps.append(RunningAppDescriptor(processIdentifier: 303, bundleURL: second))
        #expect(inspector.inspectDockApp(at: .zero, configuration: minConfig) == nil)

        let aliasApp = RunningAppDescriptor(
            processIdentifier: 304, bundleURL: URL(fileURLWithPath: "/private/var/tmp/Example.app", isDirectory: true))
        h.apps = [a, aliasApp]
        h.iconURL = URL(fileURLWithPath: "/var/tmp/Example.app", isDirectory: true)
        #expect(inspector.inspectDockApp(at: .zero, configuration: minConfig)?.pid == 304)

        h.iconURL = URL(string: "file://other.invalid/var/tmp/Example.app")!
        #expect(inspector.inspectDockApp(at: .zero, configuration: minConfig) == nil)

        h.iconURL = NSNull()
        #expect(inspector.inspectDockApp(at: .zero, configuration: minConfig) == nil)

        h.iconURL = first.path
        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig)?.isFrontmost == true)

        h.canReadWindows = false
        #expect(inspector.inspectDockApp(at: .zero, configuration: minConfig) == nil)
        h.canReadWindows = true

        h.hitCount = 0
        h.hitErrors = [.invalidUIElement]
        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig)?.pid == 301 && h.hitCount == 2)

        h.hitCount = 0
        h.hitErrors = [.cannotComplete]
        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig) == nil && h.hitCount == 1)

        h.batchError = .cannotComplete
        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig) == nil && h.singleReads.isEmpty)

        h.batchError = .notImplemented
        h.timeoutKey = "AXIsApplicationRunning"
        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig) == nil)
        #expect(h.singleReads == ["AXRole", "AXSubrole", "AXIsApplicationRunning"])

        h.timeoutKey = nil
        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig)?.pid == 301)

        h.batchError = .success
        h.childHit = true
        h.singleReads.removeAll()
        #expect(
            inspector.inspectDockApp(at: .zero, configuration: hideConfig)?.pid == 301 && h.singleReads == ["AXParent"])

        h.hitDelay = 0.09
        h.batchCount = 0
        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig) == nil && h.batchCount == 0)
        h.hitDelay = 0
        #expect(inspector.inspectDockApp(at: .zero, configuration: hideConfig)?.pid == 301)

        h.canReadWindows = false
        #expect(inspector.verifyDockApp(at: .zero, expectedPID: 301) == .sameApp)
        h.iconURL = second
        h.apps = [a, b]
        #expect(inspector.verifyDockApp(at: .zero, expectedPID: 302) == .sameApp)
        #expect(inspector.verifyDockApp(at: .zero, expectedPID: 301) == .leftTarget)
        h.hitErrors = [.cannotComplete]
        #expect(inspector.verifyDockApp(at: .zero, expectedPID: 302) == .unavailable)
        h.batchError = .cannotComplete
        #expect(inspector.verifyDockApp(at: .zero, expectedPID: 302) == .unavailable)

        #expect(SystemDockItemInspector.matchesApplication(bundleURL: first, dockURL: first))
        #expect(!SystemDockItemInspector.matchesApplication(bundleURL: first, dockURL: second))
        #expect(SystemDockItemInspector.matchesApplication(bundleURL: first, dockURL: link))
        #expect(!SystemDockItemInspector.matchesApplication(bundleURL: first, dockURL: nil))
        #expect(!SystemDockItemInspector.matchesApplication(bundleURL: nil, dockURL: second))
    }

    @Test("Cycle leaves native activation alone unless it owns a minimized window on the active desktop")
    func cycleDockInspection() {
        let h = DockInspectorHarness()
        let registry = MinimizedWindowSpaceRegistry()
        let inspector = SystemDockItemInspector(
            spaceResolver: h, minimizedRegistry: registry, axPort: h, workspacePort: h)
        let url = URL(fileURLWithPath: "/Applications/Editor.app")
        h.iconURL = url
        h.apps = [RunningAppDescriptor(processIdentifier: 301, bundleURL: url)]
        h.hasVisibleWindows = false
        let config = DockFlipConfig(flipAction: .cycle, restoreAllMinimizedOnClick: false, currentSpaceOnly: false)
        #expect(inspector.inspectDockApp(at: .zero, configuration: config) == nil)

        let batch = registry.beginManagedBatch(pid: 301)
        defer { registry.endManagedBatch(pid: 301, batch: batch) }
        registry.recordMinimizedBatch(pid: 301, frontToBack: [(501, fakeAXHandle(501), 8)], managedBatch: batch)
        #expect(inspector.inspectDockApp(at: .zero, configuration: config) == nil)
        registry.recordMinimizedBatch(pid: 301, frontToBack: [(502, fakeAXHandle(502), 5)], managedBatch: batch)
        let target = inspector.inspectDockApp(at: .zero, configuration: config)
        #expect(target?.hasMinimizedWindowOnCurrentSpace == true && target?.isFrontmost == false)
        h.apps = [RunningAppDescriptor(processIdentifier: 301, bundleURL: url, isHidden: true)]
        let hidden = inspector.inspectDockApp(at: .zero, configuration: config)
        #expect(hidden?.isHidden == true && hidden?.hasMinimizedWindowOnCurrentSpace == false)
    }

    // MARK: - SystemExposeWindowInspector (E08–E11)

    private final class ExposeInspectorHarness: AXSystemPort, WorkspacePort, SpaceWindowResolving, @unchecked Sendable {
        let display = fakeAXHandle(7100)
        let a = fakeAXHandle(7101)
        let b = fakeAXHandle(7102)
        let c = fakeAXHandle(7103)
        lazy var hit: AXUIElement = b
        var container = "mc.display"
        var active: Set<UInt64> = [2]
        var bSpaces: Set<UInt64> = [1]
        var bIdentifier = "app.space.1"
        var includeThird = false
        var childrenError: AXError = .success
        var childrenReads = 0
        var windowStack: [WindowHitInfo]?
        var cycleNext: [CGWindowID: WindowHitInfo] = [:]
        var windowListOrder: [CGWindowID]?

        func setMessagingTimeout(_ element: AXUIElement, seconds: Float) -> AXError { .success }
        func copyElementAtPosition(_ application: AXUIElement, x: Float, y: Float) -> (AXError, AXUIElement?) {
            (.success, hit)
        }
        func copyAttributeValue(_ element: AXUIElement, attribute: CFString) -> (AXError, CFTypeRef?) {
            switch attribute as String {
            case "AXParent": return (.success, display)
            case "AXChildren":
                if CFEqual(element, display) {
                    childrenReads += 1
                    guard childrenError == .success else { return (childrenError, nil) }
                    let kids = includeThird ? [b, c, a] : [b, a]
                    return (.success, kids as CFArray)
                }
                return (.success, [display] as CFArray)
            case "AXIdentifier": return (.success, container as CFString)
            default: return (.attributeUnsupported, nil)
            }
        }
        func copyMultipleAttributeValues(_ element: AXUIElement, attributes: CFArray) -> (AXError, CFArray?) {
            var origin = CGPoint(x: CFEqual(element, a) ? 100 : (CFEqual(element, c) ? 50 : 0), y: 0)
            var size = CGSize(width: 300, height: 200)
            let identifier: String
            let wid: Int
            if CFEqual(element, a) {
                identifier = "app.space.2"
                wid = 501
            } else if CFEqual(element, c) {
                identifier = "app.space.2"
                wid = 503
            } else {
                identifier = bIdentifier
                wid = 502
            }
            var values: [String: Any] = [
                "AXRole": "AXButton",
                "AXIdentifier": identifier,
                "wid": wid
            ]
            if let positionValue = AXValueCreate(.cgPoint, &origin) {
                values["AXPosition"] = positionValue
            }
            if let sizeValue = AXValueCreate(.cgSize, &size) {
                values["AXSize"] = sizeValue
            }
            if CFEqual(element, display) {
                values = ["AXRole": "AXGroup", "AXIdentifier": container]
            }
            let keys = (attributes as? [String]) ?? []
            return (.success, keys.map { values[$0] ?? NSNull() } as CFArray)
        }
        func setAttributeValue(_ element: AXUIElement, attribute: CFString, value: CFTypeRef) -> AXError {
            .attributeUnsupported
        }
        func performAction(_ element: AXUIElement, action: CFString) -> AXError { .actionUnsupported }
        func copyWindowList(options: CGWindowListOption, relativeToWindow: CGWindowID) -> [NSDictionary]? {
            guard let order = windowListOrder else { return nil }
            return order.map { wid in
                [
                    kCGWindowLayer as String: 0,
                    kCGWindowOwnerPID as String: pid_t(777),
                    kCGWindowNumber as String: wid
                ] as NSDictionary
            }
        }

        func frontmostApplication() -> RunningAppDescriptor? { nil }
        func runningApplications() -> [RunningAppDescriptor] { [] }
        func runningApplications(withBundleIdentifier bundleID: String) -> [RunningAppDescriptor] {
            bundleID == DockFlipConstants.windowManagerBundleIdentifier
                ? [RunningAppDescriptor(processIdentifier: getpid(), bundleURL: nil, bundleIdentifier: bundleID)]
                : []
        }
        func runningApplication(pid: pid_t) -> RunningAppDescriptor? { nil }
        func hideApplication(pid: pid_t) -> Bool { false }

        func ownerPID(of window: AXUIElement) -> pid_t? { nil }
        func activeSpaceIDs() -> Set<UInt64> { active }
        func primaryActiveSpaceID() -> UInt64? { active.first }
        func windowID(for axWindow: AXUIElement) -> CGWindowID? { nil }
        func spaces(for windowID: CGWindowID) -> Set<UInt64> {
            (windowID == 501 || windowID == 503) ? [2] : bSpaces
        }
        func onScreenWindowIDs(for pid: pid_t) -> Set<CGWindowID> { [] }
        func allLayerZeroWindowIDs(
            for pid: pid_t, fallback: Set<CGWindowID>, inspect: (CGWindowID, NSDictionary) -> Void
        ) -> Set<CGWindowID> { fallback }
        func scanWindowServerSpaces(for pid: pid_t, precomputedOnScreenIDs: Set<CGWindowID>?) -> WindowServerSpaceScan {
            WindowServerSpaceScan(
                activeSpaceIDs: active, onScreenWindowIDs: [], allLayerZeroWindowIDs: [],
                hasOffScreenWindowOnActiveSpace: false, hasWindowOnOtherSpace: false
            )
        }
        func ownerPID(forWindowID windowID: CGWindowID) -> pid_t? { 777 }
        func hitTestWindow(at point: CGPoint) -> WindowHitInfo? {
            windowStack?.first ?? WindowHitInfo(windowID: 7000, ownerPID: getpid(), level: 19)
        }
        func hitTestWindow(at point: CGPoint, below belowWindowID: CGWindowID) -> WindowHitInfo? {
            if belowWindowID == kCGNullWindowID { return hitTestWindow(at: point) }
            if let cycled = cycleNext[belowWindowID] { return cycled }
            guard let stack = windowStack,
                let idx = stack.firstIndex(where: { $0.windowID == belowWindowID }),
                idx + 1 < stack.count
            else {
                return nil
            }
            return stack[idx + 1]
        }
        func findWindowViaRemoteToken(pid: pid_t, windowID: CGWindowID, shouldContinue: () -> Bool) -> AXUIElement? {
            nil
        }
        func focusWindowOnCurrentSpace(pid: pid_t, window: AXUIElement, windowID: CGWindowID?, raiseWindow: Bool)
            -> Bool
        { true }
        func observeManagedWindows(
            pid: pid_t, windows: [AXUIElement], shouldContinue: () -> Bool,
            handler: @escaping @Sendable (AXUIElement) -> Void
        ) -> AnyObject? { nil }
    }

    @Test("SystemExposeWindowInspector active-Space filtering and App Exposé fallback (E08–E11)")
    func exposeInspectorActiveSpaceScenarios() {
        let h = ExposeInspectorHarness()
        let inspector = SystemExposeWindowInspector(spaceResolver: h, axPort: h, workspacePort: h)
        func window(_ x: CGFloat = 150) -> CGWindowID? {
            inspector.inspectExposeWindow(at: CGPoint(x: x, y: 100))?.windowID
        }

        #expect(window() == 501)
        #expect(inspector.enumerateVisibleExposeTargets().map(\.windowID) == [501])
        #expect(window(50) == nil)
        h.hit = h.display
        #expect(window() == 501)
        h.bSpaces = [1, 2]
        #expect(window() == 501)
        h.bIdentifier = "app.space.2"
        #expect(window() == nil)
        h.hit = h.b
        #expect(window() == 502)
        h.bSpaces = [1]
        #expect(window() == 501)
        h.bSpaces = []
        #expect(window(50) == nil)
        h.bSpaces = [1]
        h.active = [1, 2]
        h.bIdentifier = "app.space.1"
        #expect(window() == 502)
        h.active = []
        #expect(window() == nil)
        h.container = "appexpose.display"
        #expect(window() == 502)
    }

    @Test("SystemExposeWindowInspector resolves visually frontmost overlapping preview (E12–E17)")
    func exposeInspectorOverlappingZOrderScenarios() {
        let h = ExposeInspectorHarness()
        let wmPID = getpid()
        let inspector = SystemExposeWindowInspector(spaceResolver: h, axPort: h, workspacePort: h)
        h.includeThird = true
        h.bSpaces = [2]
        h.bIdentifier = "app.space.2"
        h.hit = h.b  // Mirrors WindowManager AX bug: forward scan hits backmost overlapping child b(502).

        func window(_ x: CGFloat = 150) -> CGWindowID? {
            inspector.inspectExposeWindow(at: CGPoint(x: x, y: 100))?.windowID
        }

        // E12: Skips WM overlay (19), app-icon badge (17), and hover highlight (0) to pick frontmost window 501.
        h.windowStack = [
            WindowHitInfo(windowID: 7000, ownerPID: wmPID, level: 19),
            WindowHitInfo(windowID: 7001, ownerPID: wmPID, level: 17),
            WindowHitInfo(windowID: 7002, ownerPID: wmPID, level: 0),
            WindowHitInfo(windowID: 501, ownerPID: 777, level: 0),
            WindowHitInfo(windowID: 503, ownerPID: 777, level: 0),
            WindowHitInfo(windowID: 502, ownerPID: 777, level: 0),
            WindowHitInfo(windowID: 15, ownerPID: wmPID, level: -2_147_483_625)
        ]
        #expect(window() == 501)

        // Clicking where mid(503) sits above back(502) while AX still hits buried b(502) resolves 503.
        h.windowStack = [
            WindowHitInfo(windowID: 7000, ownerPID: wmPID, level: 19),
            WindowHitInfo(windowID: 503, ownerPID: 777, level: 0),
            WindowHitInfo(windowID: 502, ownerPID: 777, level: 0)
        ]
        #expect(window(75) == 503)

        // E13: Fast path when AX direct hit and WindowServer agree performs zero AXChildren reads.
        h.windowStack = [
            WindowHitInfo(windowID: 7000, ownerPID: wmPID, level: 19),
            WindowHitInfo(windowID: 502, ownerPID: 777, level: 0)
        ]
        h.childrenReads = 0
        #expect(window(25) == 502 && h.childrenReads == 0)

        // E14: Sub-pixel tolerance (<= 1.5pt) reconciles WindowServer integer bounds with float AXFrame.
        h.includeThird = false
        h.windowStack = [
            WindowHitInfo(windowID: 7000, ownerPID: wmPID, level: 19),
            WindowHitInfo(windowID: 501, ownerPID: 777, level: 0),
            WindowHitInfo(windowID: 502, ownerPID: 777, level: 0)
        ]
        #expect(window(99.5) == 501)
        #expect(window(95.0) == 502)

        // E15: Skips higher-level floating palettes and non-preview sheets (999) to pick frontmost preview 501.
        h.windowStack = [
            WindowHitInfo(windowID: 7000, ownerPID: wmPID, level: 19),
            WindowHitInfo(windowID: 7003, ownerPID: 888, level: 3),
            WindowHitInfo(windowID: 999, ownerPID: 777, level: 0),
            WindowHitInfo(windowID: 501, ownerPID: 777, level: 0),
            WindowHitInfo(windowID: 502, ownerPID: 777, level: 0)
        ]
        #expect(window() == 501)

        // E16: CGWindowList front-to-back fallback resolves overlap when hitTestWindow(below:) is unavailable.
        h.windowStack = nil
        h.windowListOrder = [501, 502]
        #expect(window() == 501)

        // E17: Contradicted directHit + AXChildren failure returns nil instead of closing buried window 502,
        // and a cyclic hit-test walk terminates cleanly.
        h.windowListOrder = nil
        h.windowStack = [
            WindowHitInfo(windowID: 7000, ownerPID: wmPID, level: 19),
            WindowHitInfo(windowID: 501, ownerPID: 777, level: 0)
        ]
        h.childrenError = .cannotComplete
        #expect(window() == nil)

        h.childrenError = .success
        h.windowStack = nil
        h.windowListOrder = [501, 502]
        h.cycleNext = [
            7000: WindowHitInfo(windowID: 7001, ownerPID: wmPID, level: 17),
            7001: WindowHitInfo(windowID: 7000, ownerPID: wmPID, level: 19)
        ]
        #expect(window() == 501)
    }

    // MARK: - SystemExposeWindowInspector Spaces Bar (S01–S10)

    private final class ExposeSpacesHarness: AXSystemPort, WorkspacePort, SpaceWindowResolving, @unchecked Sendable {
        let display = fakeAXHandle(8100)
        let spacesGroup = fakeAXHandle(8101)
        let spacesList = fakeAXHandle(8102)
        let spacesAdd = fakeAXHandle(8103)
        let desktop1 = fakeAXHandle(8111)
        let desktop2 = fakeAXHandle(8112)
        let fullScreen = fakeAXHandle(8113)
        let appWindow = fakeAXHandle(8120)

        lazy var hit: AXUIElement = spacesList
        var listFrame = CGRect(x: 0, y: 0, width: 1512, height: 164)
        var centerOrigin = true
        var includeFullScreen = false
        var listChildrenOverride: [AXUIElement]?
        var listIdentifier: String? = "mc.spaces.list"
        var actionsByID: [UInt32: [String]] = [
            8111: ["AXPress", "AXRemoveDesktop"],
            8112: ["AXPress", "AXRemoveDesktop"],
            8113: ["AXPress"]
        ]

        func setMessagingTimeout(_ element: AXUIElement, seconds: Float) -> AXError { .success }
        func copyElementAtPosition(_ application: AXUIElement, x: Float, y: Float) -> (AXError, AXUIElement?) {
            (.success, hit)
        }

        private func rawFrame(for element: AXUIElement) -> CGRect? {
            if CFEqual(element, display) { return CGRect(x: 0, y: 0, width: 1512, height: 982) }
            if CFEqual(element, spacesGroup) || CFEqual(element, spacesList) { return listFrame }
            if CFEqual(element, spacesAdd) { return CGRect(x: 1581.3, y: 95.5, width: 138.6, height: 90) }
            if CFEqual(element, appWindow) { return CGRect(x: 500, y: 170, width: 400, height: 260) }

            let visual: CGRect
            if CFEqual(element, desktop1) {
                visual = CGRect(x: 586.2, y: 31.0, width: 168.6, height: 129.0)
            } else if CFEqual(element, desktop2) {
                visual = CGRect(x: 756.7, y: 31.0, width: 168.6, height: 129.0)
            } else if CFEqual(element, fullScreen) {
                visual = CGRect(x: 927.2, y: 31.0, width: 168.6, height: 129.0)
            } else {
                return nil
            }
            guard centerOrigin else { return visual }
            return CGRect(x: visual.midX, y: visual.midY, width: visual.width, height: visual.height)
        }

        func copyAttributeValue(_ element: AXUIElement, attribute: CFString) -> (AXError, CFTypeRef?) {
            switch attribute as String {
            case kAXParentAttribute:
                if CFEqual(element, desktop1) || CFEqual(element, desktop2) || CFEqual(element, fullScreen) {
                    return (.success, spacesList)
                }
                if CFEqual(element, spacesList) || CFEqual(element, spacesAdd) { return (.success, spacesGroup) }
                if CFEqual(element, spacesGroup) || CFEqual(element, appWindow) { return (.success, display) }
                return (.attributeUnsupported, nil)
            case kAXChildrenAttribute:
                if CFEqual(element, spacesList) {
                    let kids =
                        listChildrenOverride
                        ?? (includeFullScreen ? [desktop1, desktop2, fullScreen] : [desktop1, desktop2])
                    return (.success, kids as CFArray)
                }
                if CFEqual(element, spacesGroup) {
                    return (.success, [spacesList, spacesAdd] as CFArray)
                }
                if CFEqual(element, display) {
                    return (.success, [appWindow, spacesGroup] as CFArray)
                }
                return (.success, [display] as CFArray)
            case kAXIdentifierAttribute:
                if CFEqual(element, display) { return (.success, "mc.display" as CFString) }
                if CFEqual(element, spacesGroup) { return (.success, "mc.spaces" as CFString) }
                if CFEqual(element, spacesList), let listIdentifier { return (.success, listIdentifier as CFString) }
                if CFEqual(element, spacesAdd) { return (.success, "mc.spaces.add" as CFString) }
                if CFEqual(element, appWindow) { return (.success, "app.space.2" as CFString) }
                return (.attributeUnsupported, nil)
            default:
                return (.attributeUnsupported, nil)
            }
        }

        func copyMultipleAttributeValues(_ element: AXUIElement, attributes: CFArray) -> (AXError, CFArray?) {
            var values: [String: Any] = [:]
            if CFEqual(element, display) {
                values = [kAXRoleAttribute: kAXGroupRole, kAXIdentifierAttribute: "mc.display"]
            } else if CFEqual(element, spacesGroup) {
                values = [kAXRoleAttribute: kAXGroupRole, kAXIdentifierAttribute: "mc.spaces"]
            } else if CFEqual(element, spacesList) {
                values = [kAXRoleAttribute: kAXListRole]
                if let listIdentifier { values[kAXIdentifierAttribute] = listIdentifier }
            } else if CFEqual(element, spacesAdd) {
                values = [kAXRoleAttribute: kAXButtonRole, kAXIdentifierAttribute: "mc.spaces.add"]
            } else if CFEqual(element, desktop1) {
                values = [kAXRoleAttribute: kAXButtonRole, kAXTitleAttribute: "Desktop 1"]
            } else if CFEqual(element, desktop2) {
                values = [kAXRoleAttribute: kAXButtonRole, kAXTitleAttribute: "Desktop 2"]
            } else if CFEqual(element, fullScreen) {
                values = [kAXRoleAttribute: kAXButtonRole, kAXTitleAttribute: "Safari"]
            } else if CFEqual(element, appWindow) {
                values = [
                    kAXRoleAttribute: kAXButtonRole,
                    kAXIdentifierAttribute: "app.space.2",
                    "wid": 601
                ]
            }
            if let frame = rawFrame(for: element) {
                var origin = frame.origin
                var size = frame.size
                if let posVal = AXValueCreate(.cgPoint, &origin) { values[kAXPositionAttribute] = posVal }
                if let sizeVal = AXValueCreate(.cgSize, &size) { values[kAXSizeAttribute] = sizeVal }
            }
            let keys = (attributes as? [String]) ?? []
            return (.success, keys.map { values[$0] ?? NSNull() } as CFArray)
        }

        func copyActionNames(_ element: AXUIElement) -> (AXError, [String]?) {
            (.success, actionsByID[fakeAXID(element)] ?? ["AXPress"])
        }

        func setAttributeValue(_ element: AXUIElement, attribute: CFString, value: CFTypeRef) -> AXError {
            .attributeUnsupported
        }
        func performAction(_ element: AXUIElement, action: CFString) -> AXError { .actionUnsupported }
        func copyWindowList(options: CGWindowListOption, relativeToWindow: CGWindowID) -> [NSDictionary]? { nil }

        func frontmostApplication() -> RunningAppDescriptor? { nil }
        func runningApplications() -> [RunningAppDescriptor] { [] }
        func runningApplications(withBundleIdentifier bundleID: String) -> [RunningAppDescriptor] {
            bundleID == DockFlipConstants.windowManagerBundleIdentifier
                ? [RunningAppDescriptor(processIdentifier: getpid(), bundleURL: nil, bundleIdentifier: bundleID)]
                : []
        }
        func runningApplication(pid: pid_t) -> RunningAppDescriptor? { nil }
        func hideApplication(pid: pid_t) -> Bool { false }

        func ownerPID(of window: AXUIElement) -> pid_t? { nil }
        func activeSpaceIDs() -> Set<UInt64> { [2] }
        func primaryActiveSpaceID() -> UInt64? { 2 }
        func windowID(for axWindow: AXUIElement) -> CGWindowID? { nil }
        func spaces(for windowID: CGWindowID) -> Set<UInt64> { windowID == 601 ? [2] : [] }
        func onScreenWindowIDs(for pid: pid_t) -> Set<CGWindowID> { [] }
        func allLayerZeroWindowIDs(
            for pid: pid_t, fallback: Set<CGWindowID>, inspect: (CGWindowID, NSDictionary) -> Void
        ) -> Set<CGWindowID> { fallback }
        func scanWindowServerSpaces(for pid: pid_t, precomputedOnScreenIDs: Set<CGWindowID>?) -> WindowServerSpaceScan {
            WindowServerSpaceScan(
                activeSpaceIDs: [2], onScreenWindowIDs: [], allLayerZeroWindowIDs: [],
                hasOffScreenWindowOnActiveSpace: false, hasWindowOnOtherSpace: false
            )
        }
        func ownerPID(forWindowID windowID: CGWindowID) -> pid_t? { windowID == 601 ? 777 : nil }
        func hitTestWindow(at point: CGPoint) -> WindowHitInfo? {
            WindowHitInfo(windowID: 8000, ownerPID: getpid(), level: 19)
        }
        func hitTestWindow(at point: CGPoint, below belowWindowID: CGWindowID) -> WindowHitInfo? {
            belowWindowID == 8000 && point.y >= 170
                ? WindowHitInfo(windowID: 601, ownerPID: 777, level: 0)
                : nil
        }
        func findWindowViaRemoteToken(pid: pid_t, windowID: CGWindowID, shouldContinue: () -> Bool) -> AXUIElement? {
            nil
        }
        func focusWindowOnCurrentSpace(pid: pid_t, window: AXUIElement, windowID: CGWindowID?, raiseWindow: Bool)
            -> Bool
        { true }
        func observeManagedWindows(
            pid: pid_t, windows: [AXUIElement], shouldContinue: () -> Bool,
            handler: @escaping @Sendable (AXUIElement) -> Void
        ) -> AnyObject? { nil }
    }

    @Test("Spaces bar geometry normalization across center-origin, top-left, shrunken, and collapsed bars")
    func exposeSpaceGeometryNormalization() {
        let list = CGRect(x: 0, y: 0, width: 1512, height: 164)
        func hit(_ x: CGFloat, _ y: CGFloat, _ raw: [CGRect?], in container: CGRect = list) -> Int? {
            SystemExposeWindowInspector.resolveSpaceThumbnailMatch(
                at: CGPoint(x: x, y: y), rawFrames: raw, in: container
            )?.index
        }

        // Empirical macOS 26/27 WindowManager center-origin frames for 2 expanded desktops
        let wmTwoRaw: [CGRect?] = [
            CGRect(x: 670.5, y: 95.5, width: 168.57, height: 129.0),
            CGRect(x: 841.0, y: 95.5, width: 168.57, height: 129.0)
        ]
        #expect(hit(620, 50, wmTwoRaw) == 0)
        #expect(hit(770, 140, wmTwoRaw) == 1)
        // Outer 2pt border reconciles WindowServer layer-15 window margin; gap between tiles stays nil
        #expect(hit(584.5, 80, wmTwoRaw) == 0)
        #expect(hit(755.5, 80, wmTwoRaw) == nil)
        #expect(hit(200, 80, wmTwoRaw) == nil)
        #expect(hit(700, 185, wmTwoRaw) == nil)

        // Standard top-left AX frames (macOS 13–15 Dock / future fixed WindowManager) stay unshifted
        let dockTwoRaw: [CGRect?] = [
            CGRect(x: 586.2, y: 31.0, width: 168.6, height: 129.0),
            CGRect(x: 756.7, y: 31.0, width: 168.6, height: 129.0)
        ]
        #expect(hit(620, 50, dockTwoRaw) == 0)
        #expect(hit(770, 140, dockTwoRaw) == 1)

        // Shrunken thumbnails (both raw & centered fit vertically): horizontal symmetry detects center-origin
        let shrunkenCentered: [CGRect?] = (0..<12).map { idx in
            let left = 240.0 + CGFloat(idx) * 86.0
            return CGRect(x: left + 42.0, y: 82.0, width: 84.0, height: 56.0)
        }
        #expect(hit(250, 70, shrunkenCentered) == 0)

        let shrunkenTopLeft: [CGRect?] = (0..<12).map { idx in
            CGRect(x: 240.0 + CGFloat(idx) * 86.0, y: 54.0, width: 84.0, height: 56.0)
        }
        #expect(hit(250, 70, shrunkenTopLeft) == 0)

        // Secondary display with non-zero negative/positive origin
        let secondList = CGRect(x: 1512, y: -200, width: 1920, height: 164)
        let secondRaw: [CGRect?] = [
            CGRect(x: 1512 + 875.0, y: -200 + 95.5, width: 168.6, height: 129.0),
            CGRect(x: 1512 + 1045.5, y: -200 + 95.5, width: 168.6, height: 129.0)
        ]
        #expect(hit(1512 + 830, -200 + 60, secondRaw, in: secondList) == 0)

        // Collapsed Spaces bar (raw height > list height) and collapsed small text pills (< 36pt) are rejected
        let collapsedList = CGRect(x: 0, y: 0, width: 1512, height: 72)
        let collapsedRaw: [CGRect?] = [
            CGRect(x: 725.5, y: -0.5, width: 168.6, height: 129.0),
            CGRect(x: 785.5, y: -0.5, width: 168.6, height: 129.0)
        ]
        #expect(hit(740, 36, collapsedRaw, in: collapsedList) == nil)
        let textPills: [CGRect?] = [
            CGRect(x: 690, y: 24, width: 60, height: 24),
            CGRect(x: 760, y: 24, width: 60, height: 24)
        ]
        #expect(hit(720, 36, textPills, in: collapsedList) == nil)

        // Ambiguous overlapping frames during drag reorder return nil
        let overlapping: [CGRect?] = [
            CGRect(x: 600, y: 31, width: 168, height: 129),
            CGRect(x: 680, y: 31, width: 168, height: 129)
        ]
        #expect(hit(720, 80, overlapping) == nil)
    }

    @Test("SystemExposeWindowInspector Mission Control desktop space hit-testing and boundary isolation (S01–S10)")
    func exposeInspectorSpacesScenarios() {
        let h = ExposeSpacesHarness()
        let inspector = SystemExposeWindowInspector(spaceResolver: h, axPort: h, workspacePort: h)

        // S01: Top half of Desktop 1 (AX hits mc.spaces.list) resolves Desktop 1
        h.hit = h.spacesList
        if case .space(let target) = inspector.inspectExposeTarget(
            at: CGPoint(x: 620, y: 50), includeWindows: true, includeSpaces: true)
        {
            #expect(target.spaceKey == "0,0:Desktop 1")
            #expect(target.element.map { CFEqual($0, h.desktop1) } == true)
        } else {
            Issue.record("Expected Desktop 1 space hit")
        }

        // S02: Bottom-left of Desktop 2 where buggy WM AX returns desktop1 still resolves Desktop 2
        h.hit = h.desktop1
        if case .space(let target) = inspector.inspectExposeTarget(
            at: CGPoint(x: 770, y: 140), includeWindows: true, includeSpaces: true)
        {
            #expect(target.spaceKey == "0,0:Desktop 2")
            #expect(target.element.map { CFEqual($0, h.desktop2) } == true)
        } else {
            Issue.record("Expected Desktop 2 space hit")
        }

        // S03: Single remaining desktop without AXRemoveDesktop returns nil
        h.listChildrenOverride = [h.desktop1]
        h.actionsByID[8111] = ["AXPress"]
        #expect(
            inspector.inspectExposeTarget(at: CGPoint(x: 620, y: 50), includeWindows: true, includeSpaces: true) == nil)
        h.listChildrenOverride = nil
        h.actionsByID[8111] = ["AXPress", "AXRemoveDesktop"]

        // S04: Full-screen space without AXRemoveDesktop returns nil while normal desktops still resolve
        h.includeFullScreen = true
        h.hit = h.spacesList
        #expect(
            inspector.inspectExposeTarget(at: CGPoint(x: 980, y: 80), includeWindows: true, includeSpaces: true) == nil)
        h.includeFullScreen = false

        // S05: Add desktop (+) button returns nil
        h.hit = h.spacesAdd
        #expect(
            inspector.inspectExposeTarget(at: CGPoint(x: 1500, y: 80), includeWindows: true, includeSpaces: true) == nil
        )

        // S06: Below Spaces bar (y=185) where buggy WM AX hits desktop1 falls through to mc.display window preview
        h.hit = h.desktop1
        if case .window(let win) = inspector.inspectExposeTarget(
            at: CGPoint(x: 650, y: 185), includeWindows: true, includeSpaces: true)
        {
            #expect(win.windowID == 601)
        } else {
            Issue.record("Expected app window preview below Spaces bar")
        }
        // With includeWindows=false, below Spaces bar returns nil (never removes a desktop)
        #expect(
            inspector.inspectExposeTarget(at: CGPoint(x: 650, y: 185), includeWindows: false, includeSpaces: true)
                == nil)

        // S07: includeSpaces=false ignores Spaces bar clicks
        h.hit = h.spacesList
        #expect(
            inspector.inspectExposeTarget(at: CGPoint(x: 620, y: 50), includeWindows: true, includeSpaces: false) == nil
        )

        // S08: Hitting mc.spaces container resolves child AXList even without list AXIdentifier
        h.hit = h.spacesGroup
        h.listIdentifier = nil
        if case .space(let target) = inspector.inspectExposeTarget(
            at: CGPoint(x: 800, y: 80), includeWindows: false, includeSpaces: true)
        {
            #expect(target.spaceKey == "0,0:Desktop 2")
        } else {
            Issue.record("Expected fallback AXList lookup inside mc.spaces")
        }
    }

    // MARK: - SystemAppFlipper Window Actions & Managed Batches (W-A through W-U)

    private final class WindowActionHarness: AXSystemPort, WorkspacePort, SpaceWindowResolving, @unchecked Sendable {
        let targetPID: pid_t = 999_999
        var active: Set<UInt64> = [5]
        var windows: [UInt32] = [501, 502, 503, 801, 802]
        var axWindows: [UInt32]?
        var spaces: [UInt32: Set<UInt64>] = [501: [5], 502: [5], 503: [5], 801: [8], 802: [8]]
        var focused: UInt32 = 503
        var focusedSheet: UInt32?
        var owners: [UInt32: pid_t] = [:]
        var windowIDs: [UInt32: UInt32] = [:]
        var stillAnimating = Set<UInt32>()
        var offscreen = Set<UInt32>()
        var transparent = Set<UInt32>()
        var animationFrames = [Set<UInt32>]()
        var animationPolls = 0
        var windowLists = 0
        var spaceScans = 0
        var interruptedEligibility: UInt32?
        var interruptedReads = 0
        var notificationsAvailable = true
        var observers: [UUID: @Sendable (AXUIElement) -> Void] = [:]
        var terminated = false
        var missing = Set<UInt32>()
        var unavailableIDReads = [UInt32: Int]()
        var full = Set<UInt32>()
        var roles = [UInt32: String]()
        var modal = Set<UInt32>()
        var minimized = Set<UInt32>()
        var failures = [UInt32: AXError]()
        var appliedBeforeTimeout = Set<UInt32>()
        var messageTimeouts = [UInt32: Float]()
        var shortReads = [UInt32]()
        var animationReadbacks = [UInt32]()
        var failShortReads = false
        var calls: [String] = []
        var focus: [UInt32] = []
        var hidden = false
        var menuTimeout = false
        var eligibilityTimeout = Set<UInt32>()
        var minimizedReadTimeout = Set<UInt32>()
        var menuPressResult: AXError?
        var frontPID: pid_t = 999_999
        var loseFocusWhenReading: String?
        var windowListTimeout = false
        var reads: [String] = []
        var batchUnsupported = false

        private final class ObserverToken: @unchecked Sendable {
            let id = UUID()
            weak var harness: WindowActionHarness?
            init(_ harness: WindowActionHarness) { self.harness = harness }
            deinit { harness?.observers.removeValue(forKey: id) }
        }

        func signalRestoredOrClosed(_ window: UInt32) {
            for handler in Array(observers.values) {
                handler(fakeAXHandle(window))
            }
        }

        func setMessagingTimeout(_ element: AXUIElement, seconds: Float) -> AXError {
            messageTimeouts[fakeAXID(element)] = seconds
            return .success
        }
        func copyElementAtPosition(_ application: AXUIElement, x: Float, y: Float) -> (AXError, AXUIElement?) {
            (.cannotComplete, nil)
        }
        func performAction(_ element: AXUIElement, action: CFString) -> AXError {
            if fakeAXID(element) == 904, let result = menuPressResult {
                calls.append("menu_press")
                return result
            }
            return .actionUnsupported
        }
        func copyMultipleAttributeValues(_ element: AXUIElement, attributes: CFArray) -> (AXError, CFArray?) {
            let w = fakeAXID(element)
            reads.append("batch")
            if batchUnsupported { return (.attributeUnsupported, nil) }
            if w == interruptedEligibility, calls.count >= 2 {
                interruptedReads += 1
                if interruptedReads == 1 { return (.cannotComplete, nil) }
            }
            if let timeout = messageTimeouts[w], timeout > 0, timeout <= 0.08 {
                shortReads.append(w)
                if failShortReads { return (.cannotComplete, nil) }
            } else if let timeout = messageTimeouts[w], timeout > 0.08, timeout <= 0.35 {
                animationReadbacks.append(w)
            }
            if eligibilityTimeout.contains(w) { return (.cannotComplete, nil) }
            let vals: [Any] = [
                NSNumber(value: minimized.contains(w)),
                roles[w] ?? kAXWindowRole,
                NSNumber(value: full.contains(w)),
                NSNumber(value: modal.contains(w))
            ]
            return (.success, vals as CFArray)
        }
        func copyAttributeValue(_ element: AXUIElement, attribute: CFString) -> (AXError, CFTypeRef?) {
            let w = fakeAXID(element)
            let name = attribute as String
            reads.append(name)
            if name == loseFocusWhenReading { frontPID = targetPID - 1 }
            switch name {
            case kAXWindowsAttribute where windowListTimeout: return (.cannotComplete, nil)
            case kAXMinimizedAttribute where minimizedReadTimeout.contains(w): return (.cannotComplete, nil)
            case kAXWindowsAttribute:
                return (.success, (axWindows ?? windows).map(fakeAXHandle) as CFArray)
            case kAXMainWindowAttribute, kAXFocusedWindowAttribute:
                return (.success, fakeAXHandle(focused))
            case kAXFocusedUIElementAttribute where focusedSheet != nil:
                return (.success, fakeAXHandle(919))
            case kAXTopLevelUIElementAttribute where w == 919:
                return focusedSheet.map { (.success, fakeAXHandle($0)) } ?? (.attributeUnsupported, nil)
            case kAXMinimizedAttribute: return (.success, NSNumber(value: minimized.contains(w)))
            case kAXRoleAttribute: return (.success, (roles[w] ?? kAXWindowRole) as CFString)
            case kAXModalAttribute: return (.success, NSNumber(value: modal.contains(w)))
            case kAXMenuBarAttribute where menuTimeout:
                calls.append("menu_timeout")
                return (.cannotComplete, nil)
            case kAXMenuBarAttribute where menuPressResult != nil:
                return (.success, fakeAXHandle(901))
            case kAXChildrenAttribute where (901...903).contains(w):
                return (.success, [fakeAXHandle(w + 1)] as CFArray)
            case kAXMenuItemCmdCharAttribute where w == 904:
                return (.success, "M" as CFString)
            case kAXMenuItemCmdModifiersAttribute where w == 904:
                return (.success, NSNumber(value: 0))
            case kAXEnabledAttribute where w == 904:
                return (.success, NSNumber(value: true))
            default:
                return (.attributeUnsupported, nil)
            }
        }
        func setAttributeValue(_ element: AXUIElement, attribute: CFString, value: CFTypeRef) -> AXError {
            let w = fakeAXID(element)
            guard attribute as String == kAXMinimizedAttribute else { return .attributeUnsupported }
            let minimize = (value as? NSNumber)?.boolValue ?? false
            if let error = failures[w] {
                if error == .cannotComplete, appliedBeforeTimeout.contains(w) {
                    if minimize { minimized.insert(w) } else { minimized.remove(w) }
                    calls.append("timeout(\(w))")
                    return error
                }
                calls.append("failed(\(w))")
                return error
            }
            if minimize {
                minimized.insert(w)
                calls.append("min(\(w))")
            } else {
                minimized.remove(w)
                calls.append("res(\(w))")
            }
            return .success
        }
        func copyWindowList(options: CGWindowListOption, relativeToWindow: CGWindowID) -> [NSDictionary]? { nil }

        func frontmostApplication() -> RunningAppDescriptor? {
            RunningAppDescriptor(
                processIdentifier: frontPID, bundleURL: nil, isHidden: hidden, isTerminated: terminated)
        }
        func runningApplications() -> [RunningAppDescriptor] { [] }
        func runningApplications(withBundleIdentifier bundleID: String) -> [RunningAppDescriptor] { [] }
        func runningApplication(pid: pid_t) -> RunningAppDescriptor? {
            RunningAppDescriptor(processIdentifier: pid, bundleURL: nil, isHidden: hidden, isTerminated: terminated)
        }
        func hideApplication(pid: pid_t) -> Bool {
            hidden = true
            return true
        }

        func ownerPID(of window: AXUIElement) -> pid_t? {
            owners[fakeAXID(window)] ?? targetPID
        }
        func activeSpaceIDs() -> Set<UInt64> { active }
        func primaryActiveSpaceID() -> UInt64? { active.first }
        func windowID(for axWindow: AXUIElement) -> CGWindowID? {
            let w = fakeAXID(axWindow)
            if let left = unavailableIDReads[w], left > 0 {
                unavailableIDReads[w] = left - 1
                return nil
            }
            guard !missing.contains(w) else { return nil }
            return windowIDs[w] ?? w
        }
        func spaces(for windowID: CGWindowID) -> Set<UInt64> {
            spaces[windowID] ?? []
        }
        func onScreenWindowIDs(for pid: pid_t) -> Set<CGWindowID> {
            if calls.count >= 2, !animationFrames.isEmpty {
                let index = min(animationPolls, animationFrames.count - 1)
                animationPolls += 1
                return animationFrames[index]
            }
            return Set(
                windows.compactMap { token in
                    let number = windowIDs[token] ?? token
                    return !offscreen.contains(token) && (!minimized.contains(token) || stillAnimating.contains(token))
                        && !(spaces[number] ?? []).isDisjoint(with: active) ? number : nil
                })
        }
        func allLayerZeroWindowIDs(
            for pid: pid_t, fallback: Set<CGWindowID>, inspect: (CGWindowID, NSDictionary) -> Void
        ) -> Set<CGWindowID> {
            windowLists += 1
            let ids = Set(windows.map { windowIDs[$0] ?? $0 })
            for id in ids {
                inspect(
                    id,
                    [
                        kCGWindowAlpha as String: transparent.contains(id) ? 0.0 : 1.0,
                        kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 500, height: 400).dictionaryRepresentation
                    ] as NSDictionary)
            }
            return ids
        }
        func scanWindowServerSpaces(for pid: pid_t, precomputedOnScreenIDs: Set<CGWindowID>?) -> WindowServerSpaceScan {
            spaceScans += 1
            let onScreen = precomputedOnScreenIDs ?? onScreenWindowIDs(for: pid)
            let ids = allLayerZeroWindowIDs(for: pid, fallback: onScreen)
            let offscreen = ids.subtracting(onScreen)
            let offscreenSpaces = offscreen.compactMap { spaces[$0] }.filter { !$0.isEmpty && !active.isEmpty }
            return WindowServerSpaceScan(
                activeSpaceIDs: active,
                onScreenWindowIDs: onScreen,
                allLayerZeroWindowIDs: ids,
                hasOffScreenWindowOnActiveSpace: offscreenSpaces.contains { !$0.isDisjoint(with: active) },
                hasWindowOnOtherSpace: offscreenSpaces.contains { $0.isDisjoint(with: active) }
            )
        }
        func ownerPID(forWindowID windowID: CGWindowID) -> pid_t? {
            owners[windowID] ?? targetPID
        }
        func hitTestWindow(at point: CGPoint) -> WindowHitInfo? { nil }
        func findWindowViaRemoteToken(pid: pid_t, windowID: CGWindowID, shouldContinue: () -> Bool) -> AXUIElement? {
            nil
        }
        func focusWindowOnCurrentSpace(pid: pid_t, window: AXUIElement, windowID: CGWindowID?, raiseWindow: Bool)
            -> Bool
        {
            focus.append(fakeAXID(window))
            return true
        }
        func observeManagedWindows(
            pid: pid_t,
            windows: [AXUIElement],
            shouldContinue: () -> Bool,
            handler: @escaping @Sendable (AXUIElement) -> Void
        ) -> AnyObject? {
            guard notificationsAvailable, shouldContinue() else { return nil }
            let token = ObserverToken(self)
            observers[token.id] = handler
            return token
        }
    }

    private func makeFlipper() -> (WindowActionHarness, MinimizedWindowSpaceRegistry, SystemAppFlipper) {
        let h = WindowActionHarness()
        let registry = MinimizedWindowSpaceRegistry()
        let flipper = SystemAppFlipper(
            spaceResolver: h,
            minimizedRegistry: registry,
            axPort: h,
            workspacePort: h,
            waitScheduler: InstantWaitScheduler()
        )
        return (h, registry, flipper)
    }

    @Test("Cycle visits every visible window despite focus reordering and skips minimized or off-screen windows")
    func cycleVisibleWindows() {
        let (h, registry, flipper) = makeFlipper()
        func click() -> FlipAction? {
            flipper.flipWithReceipt(
                pid: h.targetPID, action: .cycle, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: false, prefetchedMinimize: nil, shouldContinue: { true }
            )?.appliedAction
        }

        h.focused = 501
        for expected: UInt32 in [502, 503, 501] {
            #expect(click() == .cycle)
            #expect(h.focus.last == expected)
            h.focused = expected
            h.windows.removeAll { $0 == expected }
            h.windows.insert(expected, at: 0)
        }
        #expect(h.focus == [502, 503, 501])
        #expect(h.calls.isEmpty && !registry.hasManagedWindows(pid: h.targetPID))

        h.minimized = [502]
        h.stillAnimating = [502]
        #expect(click() == .cycle)
        #expect(h.focus.last == 503 && h.calls.isEmpty)
        h.focused = 503
        h.stillAnimating = []
        #expect(click() == .cycle)
        #expect(h.focus.last == 501 && h.minimized == [502])

        h.focused = 501
        h.offscreen = [503]
        h.spaces[801] = [5]
        h.transparent = [801]
        #expect(click() == .minimize)
        #expect(h.calls == ["min(501)"] && !h.hidden)
        #expect(registry.hasManagedWindows(pid: h.targetPID, in: [5]))
        let result = flipper.restoreManagedWindows(pid: h.targetPID, shouldContinue: { true })
        #expect(result.restoredAny && h.calls == ["min(501)", "res(501)"])
        #expect(h.minimized == [502] && !registry.hasManagedWindows(pid: h.targetPID))
    }

    @Test("Cycle cancels on incomplete visibility, sheets, focus changes and failed minimization")
    func cycleSafety() {
        let (h, registry, flipper) = makeFlipper()
        func click() -> Bool {
            flipper.flip(pid: h.targetPID, action: .cycle, minimizeScope: .allWindows, fallbackToHide: true)
        }

        h.axWindows = [503]
        #expect(!click())
        h.axWindows = nil
        h.eligibilityTimeout = [501]
        #expect(!click())
        h.eligibilityTimeout = []
        h.focusedSheet = 550
        h.roles[550] = kAXSheetRole
        #expect(!click())
        h.focusedSheet = nil
        h.loseFocusWhenReading = kAXFocusedWindowAttribute
        #expect(!click())
        h.loseFocusWhenReading = nil
        h.frontPID = h.targetPID
        h.minimized = [501, 502]
        h.full = [503]
        #expect(!click())
        #expect(h.calls.isEmpty && h.focus.isEmpty)
        h.full = []
        h.failures[503] = .attributeUnsupported
        #expect(!click())
        #expect(h.calls == ["failed(503)"] && !h.hidden)
        #expect(!registry.hasManagedActivity(pid: h.targetPID))
    }

    @Test("Ordinary minimize/restore, cross-Space MRU, multi-display, fullscreen & cancellation (W-A..W-J)")
    func ordinaryWindowActions() {
        do {
            let (h, _, f) = makeFlipper()
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.calls == ["min(502)", "min(501)", "min(503)"])
            h.calls.removeAll()
            _ = f.restoreMinimizedWindowsDetailed(
                pid: h.targetPID, prefetchedWindows: nil, restoreAll: true, currentSpaceOnly: true,
                shouldContinue: { true })
            #expect(h.calls == ["res(502)", "res(501)", "res(503)"] && h.focus == [503])
        }
        do {
            let (h, _, f) = makeFlipper()
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .frontWindowOnly, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.minimized == [503])
        }
        do {
            let (h, _, f) = makeFlipper()
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: false, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.minimized == Set(h.windows))
        }
        do {
            let (h, _, f) = makeFlipper()
            h.minimized = Set(h.windows)
            _ = f.restoreMinimizedWindowsDetailed(
                pid: h.targetPID, prefetchedWindows: nil, restoreAll: false, currentSpaceOnly: true,
                shouldContinue: { true })
            #expect(h.minimized == [502, 503, 801, 802] && h.focus == [501])
        }

        // W-C01..W-C04
        do {
            let (h, _, f) = makeFlipper()
            h.windows = [801, 802]
            h.minimized = [801, 802]
            let selected = f.prefetchOtherSpaceMRUMinimizedWindows(pid: h.targetPID, shouldContinue: { true })
            _ = f.restoreOtherSpaceMRUMinimizedWindows(pid: h.targetPID, prefetched: selected, shouldContinue: { true })
            #expect(selected?.targetSpaceID == 8 && h.calls == ["res(802)", "res(801)"])
        }
        do {
            let (h, _, f) = makeFlipper()
            h.windows = [801, 802]
            h.minimized = [802]
            #expect(f.prefetchOtherSpaceMRUMinimizedWindows(pid: h.targetPID, shouldContinue: { true }) == nil)
            h.missing = [801]
            #expect(f.prefetchOtherSpaceMRUMinimizedWindows(pid: h.targetPID, shouldContinue: { true }) == nil)
        }
        do {
            let (h, registry, f) = makeFlipper()
            h.active = [9]
            h.minimized = Set(h.windows)
            registry.recordMinimizedWindowIDs(
                pid: h.targetPID, spaceID: 5, frontToBackWindowIDs: [501, 502, 503], timestamp: 1)
            registry.recordMinimizedWindowIDs(
                pid: h.targetPID, spaceID: 8, frontToBackWindowIDs: [801, 802], timestamp: 2)
            _ = f.restoreOtherSpaceMRUMinimizedWindows(pid: h.targetPID, prefetched: nil, shouldContinue: { true })
            #expect(h.minimized == [501, 502, 503])
        }

        // W-D01..W-D03
        do {
            let (h, _, f) = makeFlipper()
            h.active = [5, 8]
            h.focused = 802
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.minimized == Set(h.windows) && h.calls.last == "min(802)")
            h.calls.removeAll()
            _ = f.restoreMinimizedWindowsDetailed(
                pid: h.targetPID, prefetchedWindows: nil, restoreAll: false, currentSpaceOnly: true,
                shouldContinue: { true })
            #expect(h.calls == ["res(802)"] && h.focus == [802])
        }

        // W-E01..W-J03
        do {
            let (h, _, f) = makeFlipper()
            h.windows = [501, 801]
            h.full = [501]
            h.focused = 501
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.minimized.isEmpty && !h.hidden)
        }
        do {
            let (h, _, f) = makeFlipper()
            h.windows = [501]
            h.full = [501]
            h.focused = 501
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.hidden)
        }
        do {
            let (h, _, f) = makeFlipper()
            h.windows = [501]
            h.focused = 501
            h.failures = [501: .attributeUnsupported]
            h.menuPressResult = .success
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.calls == ["failed(501)", "menu_press"] && !h.hidden)
        }
        do {
            let (h, _, f) = makeFlipper()
            h.windows = [501, 502, 503]
            h.modal = [503]
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.calls.isEmpty && !h.hidden)
        }
        do {
            let (h, _, f) = makeFlipper()
            h.windows = []
            let empty = f.prefetchMinimizedWindowsForRestore(
                pid: h.targetPID, currentSpaceOnly: true, shouldContinue: { true })
            let confirmed = f.restoreMinimizedWindowsDetailed(
                pid: h.targetPID, prefetchedWindows: empty, restoreAll: true, currentSpaceOnly: true,
                shouldContinue: { true })
            #expect(empty?.isEmpty == true && confirmed.shouldReplayClick)
        }
    }

    @Test("Managed batch minimize/restore, ownership, timeouts, animations & cancellation (W-K..W-U)")
    func managedBatchesTimeoutsAndAnimations() {
        do {
            let (h, registry, f) = makeFlipper()
            h.minimized = [501, 801]
            let receipt = f.minimizeManagedWindows(pid: h.targetPID, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(receipt?.minimizedAXWindows.map(fakeAXID) == [503, 502])
            #expect(h.calls == ["min(502)", "min(503)"])
            #expect(registry.hasManagedWindows(pid: h.targetPID) && h.observers.count == 1)
            h.calls.removeAll()
            let res = f.restoreManagedWindows(pid: h.targetPID, shouldContinue: { true })
            #expect(res.restoredAny && !res.shouldReplayClick && res.expectedFrontWindow.map(fakeAXID) == 503)
            #expect(h.calls == ["res(502)", "res(503)"] && h.focus == [503] && h.minimized == [501, 801])
            #expect(!registry.hasManagedWindows(pid: h.targetPID) && h.observers.isEmpty)
        }

        do {
            let (h, _, f) = makeFlipper()
            h.minimized = [501, 801]
            _ = f.minimizeManagedWindows(pid: h.targetPID, prefetchedMinimize: nil, shouldContinue: { true })
            h.calls.removeAll()
            h.minimized.remove(502)
            h.signalRestoredOrClosed(502)
            h.minimized.insert(502)
            _ = f.restoreManagedWindows(pid: h.targetPID, shouldContinue: { true })
            #expect(h.calls == ["res(503)"] && h.minimized == [501, 502, 801])
        }

        do {
            let (h, _, f) = makeFlipper()
            h.minimized = [501, 801]
            _ = f.minimizeManagedWindows(pid: h.targetPID, prefetchedMinimize: nil, shouldContinue: { true })
            h.calls.removeAll()
            h.windows.removeAll { $0 == 502 }
            h.windows.append(902)
            h.windowIDs[902] = 502
            h.minimized.insert(902)
            _ = f.restoreManagedWindows(pid: h.targetPID, shouldContinue: { true })
            #expect(h.calls == ["res(503)"] && h.minimized.contains(902))
        }

        do {
            let (h, registry, f) = makeFlipper()
            h.minimized = [501, 801]
            _ = f.minimizeManagedWindows(pid: h.targetPID, prefetchedMinimize: nil, shouldContinue: { true })
            h.calls.removeAll()
            h.focusedSheet = 906
            h.roles[906] = kAXSheetRole
            let blocked = f.restoreManagedWindows(pid: h.targetPID, shouldContinue: { true })
            #expect(h.calls.isEmpty && !blocked.shouldReplayClick && registry.hasManagedWindows(pid: h.targetPID))
            h.focusedSheet = nil
            _ = f.restoreManagedWindows(pid: h.targetPID, shouldContinue: { true })
            #expect(h.calls == ["res(502)", "res(503)"])
        }

        do {
            let (h, registry, f) = makeFlipper()
            h.failures[501] = .cannotComplete
            h.appliedBeforeTimeout = [501]
            let recMin = f.minimizeManagedWindows(pid: h.targetPID, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.calls == ["min(502)", "timeout(501)", "min(503)"])
            #expect(h.shortReads == [501] && recMin?.minimizedAXWindows.map(fakeAXID) == [503, 501, 502])
            h.calls.removeAll()
            h.shortReads.removeAll()
            let recRes = f.restoreManagedWindows(pid: h.targetPID, shouldContinue: { true })
            #expect(h.calls == ["res(502)", "timeout(501)", "res(503)"] && h.shortReads == [501])
            #expect(recRes.expectedFrontWindow.map(fakeAXID) == 503 && !registry.hasManagedWindows(pid: h.targetPID))
        }

        do {
            let (h, _, f) = makeFlipper()
            h.minimized = [801]
            h.interruptedEligibility = 503
            h.animationFrames = [[501, 503], [503]]
            let completed = f.minimizeManagedWindows(
                pid: h.targetPID, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(
                h.calls == ["min(502)", "min(501)", "min(503)"]
                    && h.interruptedReads == 2 && h.animationPolls == 2
            )
            #expect(completed?.minimizedAXWindows.map(fakeAXID) == [503, 501, 502])
        }

        do {
            let (h, registry, f) = makeFlipper()
            h.windows = Array(501...520)
            h.focused = 501
            for w in h.windows { h.spaces[w] = [5] }
            h.failures[501] = .cannotComplete
            h.appliedBeforeTimeout = [501]
            h.failShortReads = true
            _ = f.flipWithReceipt(
                pid: h.targetPID, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
                currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: { true })
            #expect(h.shortReads == [501] && h.calls.count == 20 && h.calls.last == "timeout(501)")
            #expect(registry.recordedWindowIDs(for: h.targetPID, in: [5]) == Array(h.windows.dropFirst()))

            h.failures = [:]
            h.failShortReads = false
            h.calls.removeAll()
            let expectedOrder = h.windows.reversed().map { "res(\($0))" }
            h.windows.reverse()
            let recovered = f.restoreMinimizedWindowsDetailed(
                pid: h.targetPID, prefetchedWindows: nil, restoreAll: true, currentSpaceOnly: true,
                shouldContinue: { true })
            #expect(h.calls == expectedOrder && h.focus == [501] && recovered.expectedFrontWindow.map(fakeAXID) == 501)
        }
    }
}
