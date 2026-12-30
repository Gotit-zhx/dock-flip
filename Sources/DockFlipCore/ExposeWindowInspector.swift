import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// 调度中心（Mission Control）与应用程序窗口（App Exposé）窗口预览命中检测器。
public final class SystemExposeWindowInspector: ExposeWindowInspecting, @unchecked Sendable {
    private static let overlayMinimumLayer: Int32 = 14
    /// 紧凑热路径超时（35ms），避免系统动画期拖慢 CGEventTap 事件流
    private static let axMessagingTimeout: Float = 0.035
    private static let maxHitWalkSteps = 16
    /// Sub-pixel tolerance for reconciling WindowServer integer bounds with floating-point AX preview frames.
    private static let hitFrameEdgeTolerance: CGFloat = 1.5

    private static let hitAttributeNames = StaticAXAttributeList([
        kAXRoleAttribute,
        kAXIdentifierAttribute,
        "wid",
        kAXPositionAttribute,
        kAXSizeAttribute
    ])

    private enum HostKind {
        case windowManager
        case dock
    }

    private struct ElementSnapshot {
        let role: String?
        let identifier: String?
        let windowID: CGWindowID?
        let frame: CGRect?
    }

    private let wmHostCache: AXHostProcessCache
    private let dockHostCache: AXHostProcessCache
    private let spaceResolver: SpaceWindowResolving
    private let axPort: AXSystemPort

    /// Creates a Mission Control / App Exposé preview inspector using `spaceResolver`.
    public init(spaceResolver: SpaceWindowResolver = .shared) {
        self.spaceResolver = spaceResolver
        self.axPort = SystemAXPort.shared
        self.wmHostCache = AXHostProcessCache(
            bundleIdentifier: DockFlipConstants.windowManagerBundleIdentifier,
            timeout: Self.axMessagingTimeout
        )
        self.dockHostCache = AXHostProcessCache(
            bundleIdentifier: DockFlipConstants.dockBundleIdentifier,
            timeout: Self.axMessagingTimeout
        )
    }

    package init(
        spaceResolver: SpaceWindowResolving = SpaceWindowResolver.shared,
        axPort: AXSystemPort = SystemAXPort.shared,
        workspacePort: WorkspacePort = SystemWorkspacePort.shared
    ) {
        self.spaceResolver = spaceResolver
        self.axPort = axPort
        self.wmHostCache = AXHostProcessCache(
            bundleIdentifier: DockFlipConstants.windowManagerBundleIdentifier,
            timeout: Self.axMessagingTimeout,
            workspacePort: workspacePort,
            axPort: axPort
        )
        self.dockHostCache = AXHostProcessCache(
            bundleIdentifier: DockFlipConstants.dockBundleIdentifier,
            timeout: Self.axMessagingTimeout,
            workspacePort: workspacePort,
            axPort: axPort
        )
    }

    /// Hit-tests `point` against Mission Control and App Exposé window previews.
    public func inspectExposeWindow(at point: CGPoint) -> ExposeWindowTarget? {
        let wmPID = wmHostCache.currentPID()
        let dockPID = dockHostCache.currentPID()

        // Stage 1: 约 23µs SkyLight 顶层命中快速过滤，99.9% 日常右键直接零 AX 返回
        let primaryHost: HostKind
        let overlayWindowID: CGWindowID?
        if let hit = spaceResolver.hitTestWindow(at: point) {
            guard hit.level >= Self.overlayMinimumLayer else { return nil }
            if wmPID > 0, hit.ownerPID == wmPID {
                primaryHost = .windowManager
            } else if dockPID > 0, hit.ownerPID == dockPID {
                primaryHost = .dock
            } else {
                return nil
            }
            overlayWindowID = hit.windowID
        } else {
            guard let fallbackHost = detectOverlayHostViaWindowList(wmPID: wmPID, dockPID: dockPID) else {
                return nil
            }
            primaryHost = fallbackHost
            overlayWindowID = nil
        }

        let lastStart = DispatchTime.now() + Double(Self.axMessagingTimeout)
        return inspectHost(
            primaryHost,
            at: point,
            overlayWindowID: overlayWindowID,
            before: lastStart,
            wmPID: wmPID,
            dockPID: dockPID
        )
    }

    /// Pre-resolves WindowManager and Dock AX host handles off the hot path.
    public func warmUpHostCache() {
        _ = wmHostCache.resolveAXElement()
        _ = dockHostCache.resolveAXElement()
    }

    /// Enumerates all currently visible Mission Control / App Exposé window preview targets.
    public func enumerateVisibleExposeTargets() -> [ExposeWindowTarget] {
        let wmPID = wmHostCache.currentPID()
        let dockPID = dockHostCache.currentPID()
        guard wmPID > 0, let resolved = wmHostCache.resolveAXElement() else { return [] }

        let (dispErr, displaysRef) = axPort.copyAttributeValue(
            resolved.element, attribute: kAXChildrenAttribute as CFString)
        guard dispErr == .success, let displays = displaysRef as? [AXUIElement], !displays.isEmpty else {
            return []
        }

        var targets: [ExposeWindowTarget] = []
        targets.reserveCapacity(16)
        for display in displays {
            let (idErr, idRef) = axPort.copyAttributeValue(display, attribute: kAXIdentifierAttribute as CFString)
            guard idErr == .success,
                let displayID = idRef as? String,
                displayID == "mc.display" || displayID == "appexpose.display"
            else {
                continue
            }
            let (kidsErr, kidsRef) = axPort.copyAttributeValue(display, attribute: kAXChildrenAttribute as CFString)
            guard kidsErr == .success, let kids = kidsRef as? [AXUIElement] else {
                continue
            }
            let spaces = displayID == "mc.display" ? spaceResolver.activeSpaceIDs() : nil
            for kid in kids {
                guard let target = previewTarget(fetchElementSnapshot(kid), on: spaces, wmPID: wmPID, dockPID: dockPID)
                else {
                    continue
                }
                targets.append(target)
                if targets.count >= 24 { return targets }
            }
        }
        return targets
    }

    // MARK: - Host AX Hit-Testing

    private func cache(for host: HostKind) -> AXHostProcessCache {
        host == .windowManager ? wmHostCache : dockHostCache
    }

    private func inspectHost(
        _ host: HostKind,
        at point: CGPoint,
        overlayWindowID: CGWindowID?,
        before lastStart: DispatchTime,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        let hostCache = cache(for: host)
        guard
            case .hit(let element) = AXHitTest.element(
                at: point,
                before: lastStart,
                resolve: { hostCache.resolveAXElement() },
                invalidate: { hostCache.invalidate() },
                copyAtPosition: { axPort.copyElementAtPosition($0, x: $1, y: $2) }
            )
        else {
            return nil
        }

        var current = element
        var directHit: ElementSnapshot?
        var candidateThumbnailFrame: CGRect?
        let maxDepth = host == .windowManager ? 2 : 4

        for depth in 0...maxDepth {
            guard .now() < lastStart,
                AXElementBridge.setTimeout(current, seconds: Self.axMessagingTimeout, port: axPort)
            else {
                return nil
            }
            let snap = fetchElementSnapshot(current)
            if snap.role == "AXDockItem" || snap.identifier?.hasPrefix("mc.spaces") == true {
                return nil
            }
            if snap.windowID != nil { directHit = snap }

            if let id = snap.identifier, isExposeContainer(id, host: host) {
                return resolveTargetInContainer(
                    current,
                    containerID: id,
                    host: host,
                    point: point,
                    overlayWindowID: overlayWindowID,
                    directHit: directHit,
                    candidateThumbnailFrame: candidateThumbnailFrame,
                    before: lastStart,
                    wmPID: wmPID,
                    dockPID: dockPID
                )
            }

            if host == .dock, depth == 0,
                snap.role == kAXButtonRole || snap.role == kAXWindowRole || snap.role == kAXGroupRole,
                let frame = snap.frame,
                frame.width >= DockFlipConstants.minimumWindowDimension,
                frame.height >= DockFlipConstants.minimumWindowDimension
            {
                candidateThumbnailFrame = frame
            }

            guard depth < maxDepth, .now() < lastStart else { break }
            let (parentErr, parentRef) = axPort.copyAttributeValue(current, attribute: kAXParentAttribute as CFString)
            guard parentErr == .success, let parent = AXElementBridge.asElement(parentRef) else {
                break
            }
            current = parent
        }

        return nil
    }

    private func isExposeContainer(_ id: String, host: HostKind) -> Bool {
        id == "mc.display" || id == "appexpose.display"
            || (host == .dock && (id == "mc.windows" || id.hasPrefix("appexpose.")))
    }

    private func resolveTargetInContainer(
        _ container: AXUIElement,
        containerID: String,
        host: HostKind,
        point: CGPoint,
        overlayWindowID: CGWindowID?,
        directHit: ElementSnapshot?,
        candidateThumbnailFrame: CGRect?,
        before lastStart: DispatchTime,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        let spaces = containerID.hasPrefix("mc.") ? spaceResolver.activeSpaceIDs() : nil
        let directTarget: ExposeWindowTarget?
        if let directHit, directHit.frame?.contains(point) == true {
            directTarget = previewTarget(directHit, on: spaces, wmPID: wmPID, dockPID: dockPID)
        } else {
            directTarget = nil
        }

        if host == .dock && directHit == nil {
            return matchLayerZeroWindow(
                at: point,
                preferredFrame: candidateThumbnailFrame,
                on: spaces,
                wmPID: wmPID,
                dockPID: dockPID
            )
        }

        // WindowManager lists mc.display AXChildren back-to-front while AXUIElementCopyElementAtPosition scans
        // forward, returning a buried window when grouped thumbnails overlap. Confirm via WindowServer z-order.
        let frontVisibleWID = visibleLayerZeroWindowIDs(
            at: point,
            below: overlayWindowID,
            wmPID: wmPID,
            dockPID: dockPID,
            limit: 1
        ).first

        if let directTarget, let frontVisibleWID, directTarget.windowID == frontVisibleWID {
            return directTarget
        }

        return matchPreview(
            in: container,
            at: point,
            on: spaces,
            frontVisibleWID: frontVisibleWID,
            directFallback: directTarget,
            before: lastStart,
            wmPID: wmPID,
            dockPID: dockPID
        )
    }

    private func previewTarget(
        _ snap: ElementSnapshot,
        on activeSpaces: Set<UInt64>?,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        guard let wid = snap.windowID, snap.identifier?.hasPrefix("mc.spaces") != true else { return nil }
        if let activeSpaces {
            let liveSpaces = spaceResolver.spaces(for: wid)
            guard !activeSpaces.isDisjoint(with: liveSpaces) else { return nil }
            if let id = snap.identifier, let suffix = id.range(of: ".space.", options: .backwards) {
                guard let space = UInt64(id[suffix.upperBound...]),
                    activeSpaces.contains(space), liveSpaces.contains(space)
                else { return nil }
            }
        }
        guard let pid = spaceResolver.ownerPID(forWindowID: wid), pid > 0, pid != wmPID, pid != dockPID else {
            return nil
        }
        return ExposeWindowTarget(windowID: wid, ownerPID: pid, frame: snap.frame)
    }

    private func matchPreview(
        in displayContainer: AXUIElement,
        at point: CGPoint,
        on spaces: Set<UInt64>?,
        frontVisibleWID: CGWindowID?,
        directFallback: ExposeWindowTarget?,
        before lastStart: DispatchTime,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        guard .now() < lastStart else {
            return frontVisibleWID == nil ? directFallback : nil
        }
        let (err, kidsRef) = axPort.copyAttributeValue(displayContainer, attribute: kAXChildrenAttribute as CFString)
        guard err == .success, let kids = kidsRef as? [AXUIElement] else {
            return frontVisibleWID == nil ? directFallback : nil
        }

        var candidates: [ExposeWindowTarget] = []
        for kid in kids {
            guard .now() < lastStart else {
                return frontVisibleWID == nil ? directFallback : nil
            }
            AXElementBridge.setTimeout(kid, seconds: Self.axMessagingTimeout, port: axPort)
            let snap = fetchElementSnapshot(kid)
            guard let frame = snap.frame else { continue }
            let isFrontHit = frontVisibleWID != nil && snap.windowID == frontVisibleWID
            let containsPoint =
                frame.contains(point)
                || (isFrontHit
                    && frame.insetBy(dx: -Self.hitFrameEdgeTolerance, dy: -Self.hitFrameEdgeTolerance).contains(point))
            guard containsPoint,
                let target = previewTarget(snap, on: spaces, wmPID: wmPID, dockPID: dockPID)
            else {
                continue
            }
            if isFrontHit { return target }
            if !candidates.contains(where: { $0.windowID == target.windowID }) {
                candidates.append(target)
            }
        }

        if candidates.isEmpty { return nil }
        if candidates.count == 1 { return candidates[0] }

        if let frontVisibleWID {
            let deeperWIDs = visibleLayerZeroWindowIDs(
                at: point,
                below: frontVisibleWID,
                wmPID: wmPID,
                dockPID: dockPID,
                limit: 8
            )
            for wid in deeperWIDs {
                if let matched = candidates.first(where: { $0.windowID == wid }) {
                    return matched
                }
            }
        }
        if let matched = frontmostCandidateViaWindowList(candidates) {
            return matched
        }
        return frontVisibleWID == nil ? directFallback : nil
    }

    /// Walks WindowServer windows beneath `startWindowID` at `point` in visual front-to-back order.
    private func visibleLayerZeroWindowIDs(
        at point: CGPoint,
        below startWindowID: CGWindowID?,
        wmPID: pid_t,
        dockPID: pid_t,
        limit: Int
    ) -> [CGWindowID] {
        guard let startWID = startWindowID, startWID != kCGNullWindowID, limit > 0 else { return [] }
        var result: [CGWindowID] = []
        result.reserveCapacity(min(limit, 4))
        var cursor = startWID
        var seen: Set<CGWindowID> = [startWID]

        for _ in 0..<Self.maxHitWalkSteps {
            guard let hit = spaceResolver.hitTestWindow(at: point, below: cursor),
                seen.insert(hit.windowID).inserted
            else {
                break
            }
            if hit.level < 0 { break }
            cursor = hit.windowID
            if hit.level == 0, hit.ownerPID > 0, hit.ownerPID != wmPID, hit.ownerPID != dockPID {
                result.append(hit.windowID)
                if result.count >= limit { break }
            }
        }
        return result
    }

    private func frontmostCandidateViaWindowList(_ candidates: [ExposeWindowTarget]) -> ExposeWindowTarget? {
        guard
            let list = axPort.copyWindowList(
                options: [.optionOnScreenOnly, .excludeDesktopElements],
                relativeToWindow: kCGNullWindowID
            )
        else {
            return nil
        }
        var byWID: [CGWindowID: ExposeWindowTarget] = [:]
        byWID.reserveCapacity(candidates.count)
        for target in candidates {
            byWID[target.windowID] = target
        }
        for info in list {
            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            if layer < 0 { break }
            guard layer == 0,
                let wid = info.object(forKey: kCGWindowNumber) as? UInt32,
                let matched = byWID[wid]
            else {
                continue
            }
            return matched
        }
        return nil
    }

    private func fetchElementSnapshot(_ element: AXUIElement) -> ElementSnapshot {
        switch AXElementBridge.copyMultipleAttributes(
            element,
            attributes: Self.hitAttributeNames.rawValue,
            expectedCount: 5,
            port: axPort
        ) {
        case .batch(let values):
            let role = values[0] as? String
            let identifier = values[1] as? String
            let wid: CGWindowID? = (values[2] as? NSNumber).flatMap { $0.uint32Value != 0 ? $0.uint32Value : nil }
            let frame = AXElementBridge.decodeFrame(posRef: values[3] as AnyObject, sizeRef: values[4] as AnyObject)
            return ElementSnapshot(role: role, identifier: identifier, windowID: wid, frame: frame)
        case .transientError, .fallbackRequired:
            let (_, roleRef) = axPort.copyAttributeValue(element, attribute: kAXRoleAttribute as CFString)
            let (_, idRef) = axPort.copyAttributeValue(element, attribute: kAXIdentifierAttribute as CFString)
            let (_, widRef) = axPort.copyAttributeValue(element, attribute: "wid" as CFString)
            let wid = (widRef as? NSNumber).flatMap { $0.uint32Value != 0 ? $0.uint32Value : nil }
            return ElementSnapshot(role: roleRef as? String, identifier: idRef as? String, windowID: wid, frame: nil)
        }
    }

    private func matchLayerZeroWindow(
        at point: CGPoint,
        preferredFrame: CGRect?,
        on activeSpaces: Set<UInt64>?,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        guard
            let list = axPort.copyWindowList(
                options: [.optionOnScreenOnly, .excludeDesktopElements],
                relativeToWindow: kCGNullWindowID
            )
        else {
            return nil
        }

        let minDim = DockFlipConstants.minimumWindowDimension
        for info in list {
            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            if layer < 0 { break }
            guard layer == 0,
                let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                ownerPID > 0, ownerPID != wmPID, ownerPID != dockPID,
                let wid = info.object(forKey: kCGWindowNumber) as? UInt32,
                wid != 0,
                let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDict),
                bounds.width >= minDim, bounds.height >= minDim,
                bounds.contains(point)
            else {
                continue
            }
            if let activeSpaces, activeSpaces.isDisjoint(with: spaceResolver.spaces(for: wid)) { continue }
            let frame = preferredFrame.flatMap { $0.contains(point) ? $0 : nil } ?? bounds
            return ExposeWindowTarget(windowID: wid, ownerPID: ownerPID, frame: frame)
        }
        return nil
    }

    private func detectOverlayHostViaWindowList(wmPID: pid_t, dockPID: pid_t) -> HostKind? {
        guard let list = axPort.copyWindowList(options: [.optionOnScreenOnly], relativeToWindow: kCGNullWindowID) else {
            return nil
        }
        for info in list {
            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            guard layer >= Int(Self.overlayMinimumLayer),
                let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDict),
                bounds.width >= 400, bounds.height >= 400
            else {
                continue
            }
            if wmPID > 0 && ownerPID == wmPID { return .windowManager }
            if dockPID > 0 && ownerPID == dockPID { return .dock }
        }
        return nil
    }
}
