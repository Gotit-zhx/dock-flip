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
    /// Outer border tolerance reconciling WindowServer layer-15 space thumbnails with centered AX frames.
    private static let spaceHitEdgeTolerance: CGFloat = 2.5
    /// Minimum thumbnail dimension so collapsed text pills are never treated as expanded desktop thumbnails.
    private static let minimumSpaceThumbnailDimension: CGFloat = 36.0
    private static let spacesContainerIdentifier = "mc.spaces"
    private static let spacesListIdentifier = "mc.spaces.list"
    private static let spacesAddIdentifier = "mc.spaces.add"

    private static let hitAttributeNames = StaticAXAttributeList([
        kAXRoleAttribute,
        kAXIdentifierAttribute,
        "wid",
        kAXPositionAttribute,
        kAXSizeAttribute
    ])

    private static let spaceChildAttributeNames = StaticAXAttributeList([
        kAXRoleAttribute,
        kAXIdentifierAttribute,
        kAXTitleAttribute,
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

    private struct SpaceChildSnapshot {
        let role: String?
        let identifier: String?
        let title: String?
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
        guard case .window(let target) = inspectExposeTarget(at: point, includeWindows: true, includeSpaces: false)
        else {
            return nil
        }
        return target
    }

    /// Hit-tests `point` against Mission Control / App Exposé window previews and/or Spaces bar desktops.
    public func inspectExposeTarget(
        at point: CGPoint,
        includeWindows: Bool,
        includeSpaces: Bool
    ) -> ExposeCloseTarget? {
        guard includeWindows || includeSpaces else { return nil }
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
            includeWindows: includeWindows,
            includeSpaces: includeSpaces,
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
        includeWindows: Bool,
        includeSpaces: Bool,
        before lastStart: DispatchTime,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeCloseTarget? {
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
        let maxDepth = host == .windowManager ? 3 : 4

        for depth in 0...maxDepth {
            guard .now() < lastStart,
                AXElementBridge.setTimeout(current, seconds: Self.axMessagingTimeout, port: axPort)
            else {
                return nil
            }
            let snap = fetchElementSnapshot(current)
            if snap.role == "AXDockItem" || snap.identifier == Self.spacesAddIdentifier {
                return nil
            }
            if let id = snap.identifier, id.hasPrefix(Self.spacesContainerIdentifier) {
                let containerFrame = snap.frame ?? fetchFrameFallback(current)
                // WindowManager reports space button AXPosition as its center, shifting AX hitboxes
                // down by half a thumbnail height. Ignore clicks outside the actual Spaces bar bounds
                // and continue up to mc.display so window previews underneath still resolve cleanly.
                if let containerFrame, !containerFrame.contains(point) {
                    guard includeWindows else { return nil }
                    directHit = nil
                } else {
                    guard includeSpaces else { return nil }
                    return resolveSpaceTarget(
                        from: current,
                        identifier: id,
                        containerFrame: containerFrame,
                        at: point,
                        before: lastStart
                    ).map(ExposeCloseTarget.space)
                }
            }
            if snap.windowID != nil { directHit = snap }

            if let id = snap.identifier, isExposeContainer(id, host: host) {
                guard includeWindows else { return nil }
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
                ).map(ExposeCloseTarget.window)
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

    // MARK: - Mission Control Spaces Bar Hit-Testing

    /// Pure geometry resolver mapping raw `mc.spaces.list` child frames to the thumbnail under `point`.
    /// Automatically detects and corrects macOS WindowManager's center-as-origin `AXPosition` offset
    /// while remaining a no-op on top-left AX frames (macOS 13–15 Dock or future fixed releases).
    package static func resolveSpaceThumbnailMatch(
        at point: CGPoint,
        rawFrames: [CGRect?],
        in listFrame: CGRect
    ) -> (index: Int, frame: CGRect)? {
        guard listFrame.width > 0, listFrame.height > 0, listFrame.contains(point) else { return nil }

        let validFrames: [(index: Int, raw: CGRect)] = rawFrames.enumerated().compactMap { index, frame in
            guard let frame,
                frame.width >= Self.minimumSpaceThumbnailDimension,
                frame.height >= Self.minimumSpaceThumbnailDimension,
                frame.height <= listFrame.height + 4.0
            else {
                return nil
            }
            return (index, frame)
        }
        guard !validFrames.isEmpty else { return nil }

        func centered(_ rect: CGRect) -> CGRect {
            CGRect(
                x: rect.origin.x - rect.width * 0.5,
                y: rect.origin.y - rect.height * 0.5,
                width: rect.width,
                height: rect.height
            )
        }

        func verticalOverflow(_ rect: CGRect) -> CGFloat {
            max(0, listFrame.minY - rect.minY) + max(0, rect.maxY - listFrame.maxY)
        }

        var maxRawVOverflow: CGFloat = 0
        var maxCenteredVOverflow: CGFloat = 0
        var rawMinX = CGFloat.infinity
        var rawMaxX = -CGFloat.infinity
        var centeredMinX = CGFloat.infinity
        var centeredMaxX = -CGFloat.infinity

        for entry in validFrames {
            let raw = entry.raw
            let cen = centered(raw)
            maxRawVOverflow = max(maxRawVOverflow, verticalOverflow(raw))
            maxCenteredVOverflow = max(maxCenteredVOverflow, verticalOverflow(cen))
            rawMinX = min(rawMinX, raw.minX)
            rawMaxX = max(rawMaxX, raw.maxX)
            centeredMinX = min(centeredMinX, cen.minX)
            centeredMaxX = max(centeredMaxX, cen.maxX)
        }

        let useCenterOrigin: Bool
        if maxRawVOverflow > 6.0 && maxCenteredVOverflow <= 4.0 {
            useCenterOrigin = true
        } else if maxCenteredVOverflow > 6.0 && maxRawVOverflow <= 4.0 {
            useCenterOrigin = false
        } else {
            let rawMidX = (rawMinX + rawMaxX) * 0.5
            let centeredMidX = (centeredMinX + centeredMaxX) * 0.5
            useCenterOrigin =
                maxCenteredVOverflow <= maxRawVOverflow + 2.0
                && abs(centeredMidX - listFrame.midX) + 6.0 < abs(rawMidX - listFrame.midX)
        }

        let visualFrames: [(index: Int, frame: CGRect)] = validFrames.compactMap { entry in
            let visual = useCenterOrigin ? centered(entry.raw) : entry.raw
            guard verticalOverflow(visual) <= 6.0 else { return nil }
            return (entry.index, visual)
        }

        var exactMatch: (index: Int, frame: CGRect)?
        for candidate in visualFrames where candidate.frame.contains(point) {
            // Ambiguous overlap (e.g., mid-reorder drag): never guess which desktop to remove.
            if exactMatch != nil { return nil }
            exactMatch = candidate
        }
        if let exactMatch { return exactMatch }

        var tolerantMatch: (index: Int, frame: CGRect)?
        let tol = Self.spaceHitEdgeTolerance
        for candidate in visualFrames where candidate.frame.insetBy(dx: -tol, dy: -tol).contains(point) {
            if tolerantMatch != nil { return nil }
            tolerantMatch = candidate
        }
        return tolerantMatch
    }

    private func resolveSpaceTarget(
        from element: AXUIElement,
        identifier: String,
        containerFrame: CGRect?,
        at point: CGPoint,
        before lastStart: DispatchTime
    ) -> ExposeSpaceTarget? {
        guard .now() < lastStart else { return nil }

        let spacesList: AXUIElement
        let listFrame: CGRect
        if identifier == Self.spacesListIdentifier {
            guard let frame = containerFrame else { return nil }
            spacesList = element
            listFrame = frame
        } else if identifier == Self.spacesContainerIdentifier {
            guard let resolved = findSpacesList(in: element, before: lastStart) else { return nil }
            spacesList = resolved.list
            listFrame = resolved.frame
        } else {
            return nil
        }

        guard listFrame.contains(point), .now() < lastStart else { return nil }
        let (kidsErr, kidsRef) = axPort.copyAttributeValue(spacesList, attribute: kAXChildrenAttribute as CFString)
        guard kidsErr == .success, let kids = kidsRef as? [AXUIElement], !kids.isEmpty else {
            return nil
        }

        var snapshots: [SpaceChildSnapshot?] = []
        snapshots.reserveCapacity(kids.count)
        var rawFrames: [CGRect?] = []
        rawFrames.reserveCapacity(kids.count)

        for kid in kids {
            guard .now() < lastStart else { return nil }
            AXElementBridge.setTimeout(kid, seconds: Self.axMessagingTimeout, port: axPort)
            let snap = fetchSpaceChildSnapshot(kid)
            snapshots.append(snap)
            if snap?.role == kAXButtonRole, snap?.identifier != Self.spacesAddIdentifier {
                rawFrames.append(snap?.frame)
            } else {
                rawFrames.append(nil)
            }
        }

        guard let match = Self.resolveSpaceThumbnailMatch(at: point, rawFrames: rawFrames, in: listFrame),
            .now() < lastStart
        else {
            return nil
        }

        let matchedElement = kids[match.index]
        let (actionsErr, actions) = axPort.copyActionNames(matchedElement)
        guard actionsErr == .success,
            let actions,
            actions.contains(ExposeWindowCloser.removeDesktopAction)
        else {
            return nil
        }

        let title = snapshots[match.index]?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (title?.isEmpty == false) ? (title ?? "#\(match.index)") : "#\(match.index)"
        let key = "\(Int(listFrame.origin.x.rounded())),\(Int(listFrame.origin.y.rounded())):\(label)"
        return ExposeSpaceTarget(spaceKey: key, element: matchedElement, frame: match.frame)
    }

    private func findSpacesList(
        in spacesContainer: AXUIElement,
        before lastStart: DispatchTime
    ) -> (list: AXUIElement, frame: CGRect)? {
        let (err, kidsRef) = axPort.copyAttributeValue(spacesContainer, attribute: kAXChildrenAttribute as CFString)
        guard err == .success, let kids = kidsRef as? [AXUIElement] else { return nil }
        var fallbackList: (list: AXUIElement, frame: CGRect)?
        for kid in kids {
            guard .now() < lastStart else { return nil }
            AXElementBridge.setTimeout(kid, seconds: Self.axMessagingTimeout, port: axPort)
            let snap = fetchElementSnapshot(kid)
            if snap.identifier == Self.spacesListIdentifier,
                let frame = snap.frame ?? fetchFrameFallback(kid)
            {
                return (kid, frame)
            }
            if fallbackList == nil, snap.role == kAXListRole,
                let frame = snap.frame ?? fetchFrameFallback(kid)
            {
                fallbackList = (kid, frame)
            }
        }
        return fallbackList
    }

    private func fetchFrameFallback(_ element: AXUIElement) -> CGRect? {
        let (posErr, posRef) = axPort.copyAttributeValue(element, attribute: kAXPositionAttribute as CFString)
        let (sizeErr, sizeRef) = axPort.copyAttributeValue(element, attribute: kAXSizeAttribute as CFString)
        guard posErr == .success, sizeErr == .success else { return nil }
        return AXElementBridge.decodeFrame(posRef: posRef as AnyObject?, sizeRef: sizeRef as AnyObject?)
    }

    private func fetchSpaceChildSnapshot(_ element: AXUIElement) -> SpaceChildSnapshot? {
        switch AXElementBridge.copyMultipleAttributes(
            element,
            attributes: Self.spaceChildAttributeNames.rawValue,
            expectedCount: 5,
            port: axPort
        ) {
        case .batch(let values):
            let role = values[0] as? String
            let identifier = values[1] as? String
            let title = values[2] as? String
            let frame = AXElementBridge.decodeFrame(posRef: values[3] as AnyObject, sizeRef: values[4] as AnyObject)
            return SpaceChildSnapshot(role: role, identifier: identifier, title: title, frame: frame)
        case .transientError:
            return nil
        case .fallbackRequired:
            let (_, roleRef) = axPort.copyAttributeValue(element, attribute: kAXRoleAttribute as CFString)
            let (_, idRef) = axPort.copyAttributeValue(element, attribute: kAXIdentifierAttribute as CFString)
            let (_, titleRef) = axPort.copyAttributeValue(element, attribute: kAXTitleAttribute as CFString)
            let frame = fetchFrameFallback(element)
            return SpaceChildSnapshot(
                role: roleRef as? String,
                identifier: idRef as? String,
                title: titleRef as? String,
                frame: frame
            )
        }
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
