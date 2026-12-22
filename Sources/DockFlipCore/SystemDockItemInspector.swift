import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

/// 从 Dock 读取应用位置，再用 WindowServer 判断当前可见性。无法确认应用身份时保留原生点击。
public final class SystemDockItemInspector: DockItemInspecting, @unchecked Sendable {
    private static let dockWindowLayer = 20
    // 图标识别在鼠标回调线程上执行。前 75 ms 内可发起请求，最后一次调用最多再等 75 ms。
    private static let dockMessagingTimeout: Float = 0.075

    // 预分配静态 CFArray，热路径零内存分配；将 Role 合并进同一批 IPC，命中 AXDockItem 时少 1 次 Mach IPC 往返
    private static let dockItemAttributeNames = StaticAXAttributeList([
        kAXRoleAttribute,
        kAXSubroleAttribute,
        "AXIsApplicationRunning",
        kAXURLAttribute
    ])

    private struct DockItemAttributes {
        let role: String?
        let subrole: String?
        let isRunning: Bool?
        let url: URL?
    }

    private enum DockItemAttributeLookupResult {
        case found(DockItemAttributes)
        case notDockItem
        case unavailable
    }

    private enum DockItemAttributeFetchResult {
        case found(DockItemAttributes)
        case unavailable
    }

    private struct WindowScanResult {
        let isPointObscuredAboveDock: Bool
        let hasVisibleWindowForTarget: Bool
        let onScreenWindowIDsForTarget: Set<CGWindowID>
    }

    private let dockHostCache: AXHostProcessCache
    private let rulePathCache = OSAllocatedUnfairLock(initialState: [pid_t: (source: String, resolved: String)]())
    private let spaceResolver: SpaceWindowResolving
    private let minimizedRegistry: MinimizedWindowSpaceRegistry
    private let axPort: AXSystemPort
    private let workspacePort: WorkspacePort

    /// Creates a Dock item inspector backed by `spaceResolver` and `minimizedRegistry`.
    public init(
        spaceResolver: SpaceWindowResolver = .shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared
    ) {
        self.spaceResolver = spaceResolver
        self.minimizedRegistry = minimizedRegistry
        self.axPort = SystemAXPort.shared
        self.workspacePort = SystemWorkspacePort.shared
        self.dockHostCache = AXHostProcessCache(
            bundleIdentifier: DockFlipConstants.dockBundleIdentifier,
            timeout: Self.dockMessagingTimeout,
            workspacePort: SystemWorkspacePort.shared,
            axPort: SystemAXPort.shared
        )
    }

    package init(
        spaceResolver: SpaceWindowResolving = SpaceWindowResolver.shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared,
        axPort: AXSystemPort = SystemAXPort.shared,
        workspacePort: WorkspacePort = SystemWorkspacePort.shared
    ) {
        self.spaceResolver = spaceResolver
        self.minimizedRegistry = minimizedRegistry
        self.axPort = axPort
        self.workspacePort = workspacePort
        self.dockHostCache = AXHostProcessCache(
            bundleIdentifier: DockFlipConstants.dockBundleIdentifier,
            timeout: Self.dockMessagingTimeout,
            workspacePort: workspacePort,
            axPort: axPort
        )
    }

    /// Inspects the Dock icon at `point` and resolves the target application's visibility snapshot.
    public func inspectDockApp(at point: CGPoint, configuration: DockFlipConfig) -> DockClickedAppSnapshot? {
        inspectDockApp(
            at: point,
            resolveNonFrontmost: configuration.needsBackgroundInspection,
            checkMinimizedOnCurrentSpace: false,
            configuration: configuration
        )
    }

    package func inspectDockApp(
        at point: CGPoint,
        resolveNonFrontmost: Bool = false,
        checkMinimizedOnCurrentSpace: Bool = false
    ) -> DockClickedAppSnapshot? {
        inspectDockApp(
            at: point,
            resolveNonFrontmost: resolveNonFrontmost,
            checkMinimizedOnCurrentSpace: checkMinimizedOnCurrentSpace,
            configuration: nil
        )
    }

    /// Performs a lightweight check verifying whether `point` still targets `expectedPID` on the Dock.
    public func verifyDockApp(at point: CGPoint, expectedPID: pid_t) -> DockTargetVerification {
        guard expectedPID > 0 else { return .leftTarget }
        let lastStart = DispatchTime.now() + Double(Self.dockMessagingTimeout)
        let element: AXUIElement
        switch hitDockElement(at: point, before: lastStart) {
        case .unavailable: return .unavailable
        case .miss: return .leftTarget
        case .hit(let hit): element = hit
        }

        switch dockItemAttributesResult(from: element, before: lastStart) {
        case .unavailable: return .unavailable
        case .notDockItem: return .leftTarget
        case .found(let itemAttrs):
            guard itemAttrs.subrole == "AXApplicationDockItem" else { return .leftTarget }
            if let isRunning = itemAttrs.isRunning, !isRunning { return .leftTarget }
            guard let itemURL = itemAttrs.url, ApplicationRule.isLocal(itemURL) else { return .leftTarget }
            return matchesExpectedProcess(expectedPID: expectedPID, dockURL: itemURL) ? .sameApp : .leftTarget
        }
    }

    // 常规点击仅比较路径。路径不同时允许软链接，不以显示名或 Bundle ID 猜测。
    package static func matchesApplication(bundleURL: URL?, dockURL: URL?) -> Bool {
        guard let app = bundleURL, let item = dockURL,
            ApplicationRule.isLocal(app), ApplicationRule.isLocal(item)
        else { return false }
        if ApplicationRule.lookupPath(app.path) == ApplicationRule.lookupPath(item.path) { return true }
        return ApplicationRule.lookupPath(app.resolvingSymlinksInPath().path)
            == ApplicationRule.lookupPath(item.resolvingSymlinksInPath().path)
    }

    // MARK: - Inspection Pipeline

    private func inspectDockApp(
        at point: CGPoint,
        resolveNonFrontmost: Bool,
        checkMinimizedOnCurrentSpace: Bool,
        configuration: DockFlipConfig?
    ) -> DockClickedAppSnapshot? {
        let initialFront = resolveNonFrontmost ? nil : activeApplication()
        if !resolveNonFrontmost, initialFront == nil {
            return nil
        }

        let lastStart = DispatchTime.now() + Double(Self.dockMessagingTimeout)
        guard case .hit(let element) = hitDockElement(at: point, before: lastStart),
            let itemAttrs = dockItemAttributes(from: element, before: lastStart),
            itemAttrs.subrole == "AXApplicationDockItem"
        else {
            return nil
        }

        if let isRunning = itemAttrs.isRunning, !isRunning {
            return DockClickedAppSnapshot(
                pid: 0,
                isRunning: false,
                isFrontmost: false,
                isHidden: false,
                hasVisibleWindowOnCurrentSpace: false
            )
        }

        guard let itemURL = itemAttrs.url, ApplicationRule.isLocal(itemURL),
            let resolved = resolveDockApplication(
                dockURL: itemURL,
                initialFront: initialFront,
                resolveNonFrontmost: resolveNonFrontmost
            )
        else {
            return nil
        }

        return buildAppSnapshot(
            app: resolved.app,
            isFrontmost: resolved.isFrontmost,
            at: point,
            checkMinimizedOnCurrentSpace: checkMinimizedOnCurrentSpace,
            configuration: configuration
        )
    }

    private func resolveDockApplication(
        dockURL: URL,
        initialFront: RunningAppDescriptor?,
        resolveNonFrontmost: Bool
    ) -> (app: RunningAppDescriptor, isFrontmost: Bool)? {
        // 还原窗口可能在读取 Dock 图标的过程中成为前台。需要判断后台目标时延后取值。
        let activeFrontmost = initialFront ?? activeApplication()
        if let front = activeFrontmost, Self.matchesApplication(bundleURL: front.bundleURL, dockURL: dockURL) {
            return (front, true)
        }
        if resolveNonFrontmost, let background = findRunningApplication(dockURL: dockURL) {
            return (background, activeFrontmost?.processIdentifier == background.processIdentifier)
        }
        return nil
    }

    private func buildAppSnapshot(
        app: RunningAppDescriptor,
        isFrontmost: Bool,
        at point: CGPoint,
        checkMinimizedOnCurrentSpace: Bool,
        configuration: DockFlipConfig?
    ) -> DockClickedAppSnapshot? {
        let pid = app.processIdentifier
        let path = configuration?.hasRules == true ? rulePath(for: app) : app.bundleURL?.path
        let effective = configuration?.resolved(for: path)

        if let effective, !effective.isEnabled || (!isFrontmost && !effective.needsBackgroundInspection) {
            return nil
        }
        if app.isHidden {
            return DockClickedAppSnapshot(
                pid: pid,
                isRunning: true,
                isFrontmost: false,
                isHidden: true,
                hasVisibleWindowOnCurrentSpace: false,
                applicationPath: path
            )
        }

        guard let scan = scanOnScreenWindows(at: point, targetPID: pid),
            !scan.isPointObscuredAboveDock
        else { return nil }

        if effective?.managedOnly == true, !scan.hasVisibleWindowForTarget {
            guard minimizedRegistry.hasManagedWindows(pid: pid, in: spaceResolver.activeSpaceIDs()) else { return nil }
            return DockClickedAppSnapshot(
                pid: pid,
                isRunning: true,
                isFrontmost: isFrontmost,
                isHidden: false,
                hasVisibleWindowOnCurrentSpace: false,
                hasMinimizedWindowOnCurrentSpace: true,
                applicationPath: path
            )
        }

        let shouldCheckMinimized =
            effective.map { $0.flipAction == .minimize && $0.currentSpaceOnly }
            ?? checkMinimizedOnCurrentSpace
        let state =
            (!scan.hasVisibleWindowForTarget && shouldCheckMinimized)
            ? inspectMinimizedAndOtherSpaceState(pid: pid, onScreenWindowIDs: scan.onScreenWindowIDsForTarget)
            : (hasMinimizedOnCurrentSpace: false, hasWindowOnOtherSpace: false)

        return DockClickedAppSnapshot(
            pid: pid,
            isRunning: true,
            isFrontmost: isFrontmost,
            isHidden: false,
            hasVisibleWindowOnCurrentSpace: scan.hasVisibleWindowForTarget,
            hasMinimizedWindowOnCurrentSpace: state.hasMinimizedOnCurrentSpace,
            hasWindowOnOtherSpace: state.hasWindowOnOtherSpace,
            applicationPath: path
        )
    }

    private func activeApplication() -> RunningAppDescriptor? {
        guard let app = workspacePort.frontmostApplication(),
            !app.isTerminated, !app.isHidden
        else { return nil }
        return app
    }

    private func matchesExpectedProcess(expectedPID: pid_t, dockURL: URL) -> Bool {
        if let front = workspacePort.frontmostApplication(),
            !front.isTerminated,
            front.processIdentifier == expectedPID,
            Self.matchesApplication(bundleURL: front.bundleURL, dockURL: dockURL)
        {
            return true
        }
        if let expectedApp = workspacePort.runningApplications().first(where: {
            $0.processIdentifier == expectedPID && !$0.isTerminated && !$0.isProhibited
        }), Self.matchesApplication(bundleURL: expectedApp.bundleURL, dockURL: dockURL) {
            return true
        }
        return false
    }

    private func rulePath(for app: RunningAppDescriptor) -> String? {
        guard let url = app.bundleURL else { return nil }
        let pid = app.processIdentifier
        let source = url.path
        if let cached = rulePathCache.withLock({ $0[pid] }), cached.source == source {
            return cached.resolved
        }
        guard let resolved = ApplicationRule.selectedPath(url) else { return nil }
        rulePathCache.withLock { cache in
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[pid] = (source, resolved)
        }
        return resolved
    }

    // MARK: - Dock AX Hit-Testing & Attribute Fetching

    private func hitDockElement(at point: CGPoint, before lastStart: DispatchTime) -> AXHitTestResult {
        AXHitTest.element(
            at: point,
            before: lastStart,
            resolve: { dockHostCache.resolveAXElement() },
            invalidate: { dockHostCache.invalidate() },
            copyAtPosition: { axPort.copyElementAtPosition($0, x: $1, y: $2) }
        )
    }

    private func dockItemAttributes(from element: AXUIElement, before lastStart: DispatchTime) -> DockItemAttributes? {
        if case .found(let attributes) = dockItemAttributesResult(from: element, before: lastStart) {
            return attributes
        }
        return nil
    }

    private func dockItemAttributesResult(
        from element: AXUIElement,
        before lastStart: DispatchTime
    ) -> DockItemAttributeLookupResult {
        var current = element
        for depth in 0...2 {
            guard .now() < lastStart,
                AXElementBridge.setTimeout(current, seconds: Self.dockMessagingTimeout, port: axPort)
            else {
                return .unavailable
            }
            switch fetchDockItemAttributesResult(current, before: lastStart) {
            case .unavailable: return .unavailable
            case .found(let attributes):
                if attributes.role == "AXDockItem" { return .found(attributes) }
            }
            guard depth < 2 else { return .notDockItem }
            guard .now() < lastStart else { return .unavailable }
            let (parentErr, parentRef) = axPort.copyAttributeValue(current, attribute: kAXParentAttribute as CFString)
            if parentErr.isTransient { return .unavailable }
            guard parentErr == .success,
                let parent = AXElementBridge.asElement(parentRef)
            else {
                return .notDockItem
            }
            current = parent
        }
        return .notDockItem
    }

    private func fetchDockItemAttributesResult(
        _ dockItem: AXUIElement,
        before lastStart: DispatchTime
    ) -> DockItemAttributeFetchResult {
        let expectedCount = Self.dockItemAttributeNames.count
        switch AXElementBridge.copyMultipleAttributes(
            dockItem,
            attributes: Self.dockItemAttributeNames.rawValue,
            expectedCount: expectedCount,
            port: axPort
        ) {
        case .batch(let values):
            return .found(
                DockItemAttributes(
                    role: values[0] as? String,
                    subrole: values[1] as? String,
                    isRunning: (values[2] as? NSNumber)?.boolValue,
                    url: AXElementBridge.extractURL(from: values[3])
                ))
        case .transientError:
            return .unavailable
        case .fallbackRequired:
            return fetchDockItemAttributesIndividually(dockItem, before: lastStart)
        }
    }

    private func fetchDockItemAttributesIndividually(
        _ dockItem: AXUIElement,
        before lastStart: DispatchTime
    ) -> DockItemAttributeFetchResult {
        func read(_ key: CFString) -> (ok: Bool, value: CFTypeRef?) {
            guard .now() < lastStart else { return (false, nil) }
            let (result, value) = axPort.copyAttributeValue(dockItem, attribute: key)
            if result.isTransient { return (false, nil) }
            return (true, result == .success ? value : nil)
        }

        let roleRes = read(kAXRoleAttribute as CFString)
        guard roleRes.ok else { return .unavailable }
        let role = roleRes.value as? String
        guard role == "AXDockItem" else {
            return .found(DockItemAttributes(role: role, subrole: nil, isRunning: nil, url: nil))
        }

        let subroleRes = read(kAXSubroleAttribute as CFString)
        guard subroleRes.ok else { return .unavailable }
        let subrole = subroleRes.value as? String
        guard subrole == "AXApplicationDockItem" else {
            return .found(DockItemAttributes(role: role, subrole: subrole, isRunning: nil, url: nil))
        }

        let runningRes = read("AXIsApplicationRunning" as CFString)
        guard runningRes.ok else { return .unavailable }
        let urlRes = read(kAXURLAttribute as CFString)
        guard urlRes.ok else { return .unavailable }

        return .found(
            DockItemAttributes(
                role: role,
                subrole: subrole,
                isRunning: (runningRes.value as? NSNumber)?.boolValue,
                url: urlRes.value.flatMap(AXElementBridge.extractURL(from:))
            ))
    }

    private func findRunningApplication(dockURL: URL) -> RunningAppDescriptor? {
        let path = ApplicationRule.lookupPath(dockURL.path)
        let resolvedPath = ApplicationRule.lookupPath(dockURL.resolvingSymlinksInPath().path)
        var match: RunningAppDescriptor?
        for app in workspacePort.runningApplications() {
            guard !app.isTerminated, !app.isProhibited,
                let url = app.bundleURL, ApplicationRule.isLocal(url)
            else { continue }
            let candidate = ApplicationRule.lookupPath(url.path)
            guard candidate == path || candidate == resolvedPath else { continue }
            guard match == nil else { return nil }
            match = app
        }
        return match
    }

    // MARK: - WindowServer Visibility & Space Inspection

    private func inspectMinimizedAndOtherSpaceState(
        pid: pid_t,
        onScreenWindowIDs: Set<CGWindowID>
    ) -> (hasMinimizedOnCurrentSpace: Bool, hasWindowOnOtherSpace: Bool) {
        let scan = spaceResolver.scanWindowServerSpaces(for: pid, precomputedOnScreenIDs: onScreenWindowIDs)
        let hasRecordedCurrent = minimizedRegistry.hasLiveMinimizedWindow(
            pid: pid,
            in: scan.activeSpaceIDs,
            onScreenWindowIDs: scan.onScreenWindowIDs,
            allWindowIDsForPID: scan.allLayerZeroWindowIDs
        )
        let hasMinimizedOnCurrent = hasRecordedCurrent || scan.hasOffScreenWindowOnActiveSpace

        let hasRecordedOther = minimizedRegistry.hasLiveMinimizedWindow(
            pid: pid,
            excluding: scan.activeSpaceIDs,
            onScreenWindowIDs: scan.onScreenWindowIDs,
            allWindowIDsForPID: scan.allLayerZeroWindowIDs
        )
        let hasOnOther = scan.hasWindowOnOtherSpace || hasRecordedOther

        return (hasMinimizedOnCurrent, hasOnOther)
    }

    private func scanOnScreenWindows(at point: CGPoint, targetPID: pid_t) -> WindowScanResult? {
        guard
            let infoList = axPort.copyWindowList(
                options: [.optionOnScreenOnly, .excludeDesktopElements],
                relativeToWindow: kCGNullWindowID
            )
        else {
            return nil
        }

        let dockPID = dockHostCache.cachedPID
        let minDim = DockFlipConstants.minimumWindowDimension
        var onScreenTargetIDs = Set<CGWindowID>()

        for info in infoList {
            let isOnscreen = (info.object(forKey: kCGWindowIsOnscreen) as? Bool) ?? true
            guard isOnscreen else { continue }

            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            if layer < 0 { break }

            if layer > Self.dockWindowLayer {
                let ownerPID = (info.object(forKey: kCGWindowOwnerPID) as? pid_t) ?? 0
                if ownerPID == dockPID { continue }
                let alpha = (info.object(forKey: kCGWindowAlpha) as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }
                if let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
                    let bounds = CGRect(dictionaryRepresentation: boundsDict),
                    bounds.contains(point)
                {
                    return WindowScanResult(
                        isPointObscuredAboveDock: true,
                        hasVisibleWindowForTarget: false,
                        onScreenWindowIDsForTarget: []
                    )
                }
                continue
            }

            if layer == 0,
                let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                ownerPID == targetPID
            {
                if let wid = info.object(forKey: kCGWindowNumber) as? UInt32, wid != 0 {
                    onScreenTargetIDs.insert(wid)
                }
                let alpha = (info.object(forKey: kCGWindowAlpha) as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }
                if let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
                    let bounds = CGRect(dictionaryRepresentation: boundsDict),
                    bounds.width >= minDim, bounds.height >= minDim
                {
                    return WindowScanResult(
                        isPointObscuredAboveDock: false,
                        hasVisibleWindowForTarget: true,
                        onScreenWindowIDsForTarget: onScreenTargetIDs
                    )
                }
            }
        }

        return WindowScanResult(
            isPointObscuredAboveDock: false,
            hasVisibleWindowForTarget: false,
            onScreenWindowIDsForTarget: onScreenTargetIDs
        )
    }
}
