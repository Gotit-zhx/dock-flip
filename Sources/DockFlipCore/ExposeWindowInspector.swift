import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// 调度中心（Mission Control）与应用程序窗口（App Exposé）窗口预览命中检测器。
///
/// 性能与防卡顿设计：
/// - **Stage 1（约 23µs 零 AX IPC 快剪枝）**：先经 SkyLight `SLSFindWindowAndOwner` 查询光标最顶层窗口，
///   非 `WindowManager` / `Dock` 且层级低于 14 的常规桌面右键直接返回 `nil`，零感知影响。
/// - 只查询命中的宿主，在 35ms 预算内读取预览和容器。仅旧版 Dock 无 wid 时扫描 CGWindowList。
/// - **后台预热枚举**：提供 `enumerateVisibleExposeTargets()` 供切桌面后后台异步预热 `AXCloseButton`，
///   消除切换桌面后首次右键关闭的冷启动 AX 握手延迟。
public final class SystemExposeWindowInspector: ExposeWindowInspecting {
    private static let windowManagerBundleID = "com.apple.WindowManager"
    private static let dockBundleID = "com.apple.dock"
    private static let overlayMinimumLayer: Int32 = 14
    /// 紧凑热路径超时（35ms），避免系统动画期拖慢 CGEventTap 事件流
    private static let axMessagingTimeout: Float = 0.035
    private static let minimumThumbnailDimension: CGFloat = 40.0

    private static let hitAttributeNames: CFArray = [
        kAXRoleAttribute as CFString,
        kAXIdentifierAttribute as CFString,
        "wid" as CFString,
        kAXPositionAttribute as CFString,
        kAXSizeAttribute as CFString
    ] as CFArray

    private enum HostKind {
        case windowManager
        case dock

        var bundleID: String {
            switch self {
            case .windowManager: return SystemExposeWindowInspector.windowManagerBundleID
            case .dock: return SystemExposeWindowInspector.dockBundleID
            }
        }
    }

    private struct CachedHost {
        var pid: pid_t = 0
        var element: AXUIElement?
    }

    private struct ElementSnapshot {
        let role: String?
        let identifier: String?
        let windowID: CGWindowID?
        let frame: CGRect?
    }

    private var lock = os_unfair_lock_s()
    private var wmCache = CachedHost()
    private var dockCache = CachedHost()
    private let spaceResolver: SpaceWindowResolver

    public init(spaceResolver: SpaceWindowResolver = .shared) {
        self.spaceResolver = spaceResolver
    }

    public func inspectExposeWindow(at point: CGPoint) -> ExposeWindowTarget? {
        let wmPID = currentPID(for: .windowManager)
        let dockPID = currentPID(for: .dock)

        // Stage 1: 约 23µs SkyLight 顶层命中快速过滤，99.9% 日常右键直接零 AX 返回
        let primaryHost: HostKind
        if let hit = spaceResolver.hitTestWindow(at: point) {
            guard hit.level >= Self.overlayMinimumLayer else { return nil }
            if wmPID > 0, hit.ownerPID == wmPID {
                primaryHost = .windowManager
            } else if dockPID > 0, hit.ownerPID == dockPID {
                primaryHost = .dock
            } else {
                return nil
            }
        } else {
            // SkyLight 点命中不可用时回退检查屏幕是否存在覆盖层窗口
            guard let fallbackHost = detectOverlayHostViaWindowList(wmPID: wmPID, dockPID: dockPID) else {
                return nil
            }
            primaryHost = fallbackHost
        }

        // 只查实际承载覆盖层的宿主进程，绝不在点击空白或动画帧时二次串行探测另一宿主
        let lastStart = DispatchTime.now() + Double(Self.axMessagingTimeout)
        return inspectHost(primaryHost, at: point, before: lastStart, wmPID: wmPID, dockPID: dockPID)
    }

    /// 启动监听后在后台预热 WindowManager / Dock 进程句柄，避免首次进入调度中心时的冷握手开销
    public func warmUpHostCache() {
        _ = resolvedAXElement(for: .windowManager)
        _ = resolvedAXElement(for: .dock)
    }

    /// 供后台线程在切换桌面后调用：若当前正处于调度中心或应用程序窗口，返回当前屏上可见预览窗列表以预热 AX 连接
    public func enumerateVisibleExposeTargets() -> [ExposeWindowTarget] {
        let wmPID = currentPID(for: .windowManager)
        let dockPID = currentPID(for: .dock)
        guard wmPID > 0, let resolved = resolvedAXElement(for: .windowManager) else { return [] }

        var displaysRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(resolved.element, kAXChildrenAttribute as CFString, &displaysRef) == .success,
              let displays = displaysRef as? [AXUIElement], !displays.isEmpty else {
            return []
        }

        var targets: [ExposeWindowTarget] = []
        targets.reserveCapacity(16)
        for display in displays {
            var idRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(display, kAXIdentifierAttribute as CFString, &idRef) == .success,
                  let displayID = idRef as? String,
                  displayID == "mc.display" || displayID == "appexpose.display" else {
                continue
            }
            var kidsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(display, kAXChildrenAttribute as CFString, &kidsRef) == .success,
                  let kids = kidsRef as? [AXUIElement] else {
                continue
            }
            let spaces = displayID == "mc.display" ? spaceResolver.activeSpaceIDs() : nil
            for kid in kids {
                guard let target = previewTarget(fetchElementSnapshot(kid), on: spaces, wmPID: wmPID, dockPID: dockPID) else {
                    continue
                }
                targets.append(target)
                if targets.count >= 24 { return targets }
            }
        }
        return targets
    }

    // MARK: - Host AX Hit-Testing

    private func inspectHost(
        _ host: HostKind,
        at point: CGPoint,
        before lastStart: DispatchTime,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        guard case let .hit(element) = AXHitTest.element(
            at: point,
            before: lastStart,
            resolve: { resolvedAXElement(for: host) },
            invalidate: { invalidateCache(for: host) },
            copyAtPosition: { AXUIElementCopyElementAtPosition($0, $1, $2, &$3) }
        ) else {
            return nil
        }

        // AX 可能先命中另一桌面的同位置预览。保留候选，直到确认它属于哪种容器。
        var current = element
        var directHit: ElementSnapshot?
        var candidateThumbnailFrame: CGRect?
        let maxDepth = host == .windowManager ? 2 : 4

        for depth in 0...maxDepth {
            guard .now() < lastStart,
                  AXUIElementSetMessagingTimeout(current, Self.axMessagingTimeout) == .success else {
                return nil
            }
            let snap = fetchElementSnapshot(current)
            if snap.role == "AXDockItem" {
                return nil
            }
            if snap.identifier?.hasPrefix("mc.spaces") == true { return nil }
            if snap.windowID != nil { directHit = snap }
            if let id = snap.identifier,
               id == "mc.display" || id == "appexpose.display" ||
               (host == .dock && (id == "mc.windows" || id.hasPrefix("appexpose."))) {
                // App Exposé 可以同时展示多个桌面的窗口。
                let spaces = id.hasPrefix("mc.") ? spaceResolver.activeSpaceIDs() : nil
                if let directHit, directHit.frame?.contains(point) == true,
                   let target = previewTarget(directHit, on: spaces, wmPID: wmPID, dockPID: dockPID) {
                    return target
                }
                if host == .dock && directHit == nil {
                    return matchLayerZeroWindow(
                        at: point, preferredFrame: candidateThumbnailFrame, on: spaces, wmPID: wmPID, dockPID: dockPID
                    )
                }
                return matchPreview(in: current, at: point, on: spaces, before: lastStart, wmPID: wmPID, dockPID: dockPID)
            }

            if host == .dock, depth == 0,
               (snap.role == kAXButtonRole || snap.role == kAXWindowRole || snap.role == kAXGroupRole),
               let frame = snap.frame,
               frame.width >= Self.minimumThumbnailDimension,
               frame.height >= Self.minimumThumbnailDimension {
                candidateThumbnailFrame = frame
            }

            guard depth < maxDepth, .now() < lastStart else { break }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            current = parent as! AXUIElement
        }

        return nil
    }

    /// mc.display 的 AXChildren 包含其他桌面。拖动时 AX 标识与实际归属可能短暂不同步。
    private func previewTarget(
        _ snap: ElementSnapshot, on activeSpaces: Set<UInt64>?, wmPID: pid_t, dockPID: pid_t
    ) -> ExposeWindowTarget? {
        guard let wid = snap.windowID, snap.identifier?.hasPrefix("mc.spaces") != true else { return nil }
        if let activeSpaces {
            let liveSpaces = spaceResolver.spaces(for: wid)
            guard !activeSpaces.isDisjoint(with: liveSpaces) else { return nil }
            // 固定在多个桌面的窗口也可能有多个预览，按标识末尾的 .space.<id> 区分。
            if let id = snap.identifier, let suffix = id.range(of: ".space.", options: .backwards) {
                guard let space = UInt64(id[suffix.upperBound...]),
                      activeSpaces.contains(space), liveSpaces.contains(space) else { return nil }
            }
        }
        guard let pid = spaceResolver.ownerPID(forWindowID: wid), pid > 0, pid != wmPID, pid != dockPID else { return nil }
        return ExposeWindowTarget(windowID: wid, ownerPID: pid, frame: snap.frame)
    }

    private func matchPreview(
        in displayContainer: AXUIElement,
        at point: CGPoint,
        on spaces: Set<UInt64>?,
        before lastStart: DispatchTime,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        guard .now() < lastStart else { return nil }
        var kidsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(displayContainer, kAXChildrenAttribute as CFString, &kidsRef) == .success,
              let kids = kidsRef as? [AXUIElement] else {
            return nil
        }
        var match: ExposeWindowTarget?
        for kid in kids {
            guard .now() < lastStart else { return nil }
            AXUIElementSetMessagingTimeout(kid, Self.axMessagingTimeout)
            let snap = fetchElementSnapshot(kid)
            guard snap.frame?.contains(point) == true,
                  let target = previewTarget(snap, on: spaces, wmPID: wmPID, dockPID: dockPID) else { continue }
            // 重排时多个预览重叠，不能根据 AXChildren 顺序猜测目标。
            if let match, match.windowID != target.windowID { return nil }
            match = target
        }
        return match
    }

    private func fetchElementSnapshot(_ element: AXUIElement) -> ElementSnapshot {
        var valuesRef: CFArray?
        if AXUIElementCopyMultipleAttributeValues(
            element,
            Self.hitAttributeNames,
            [],
            &valuesRef
        ) == .success,
           let values = valuesRef as? [Any],
           values.count == 5 {
            let role = values[0] as? String
            let identifier = values[1] as? String
            let wid: CGWindowID? = {
                guard let num = values[2] as? NSNumber else { return nil }
                let raw = num.uint32Value
                return raw != 0 ? raw : nil
            }()
            let frame = decodeFrame(posRef: values[3] as AnyObject, sizeRef: values[4] as AnyObject)
            return ElementSnapshot(role: role, identifier: identifier, windowID: wid, frame: frame)
        }

        var roleRef: CFTypeRef?
        var idRef: CFTypeRef?
        var widRef: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        _ = AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &idRef)
        _ = AXUIElementCopyAttributeValue(element, "wid" as CFString, &widRef)
        let wid = (widRef as? NSNumber).flatMap { $0.uint32Value != 0 ? $0.uint32Value : nil }
        return ElementSnapshot(role: roleRef as? String, identifier: idRef as? String, windowID: wid, frame: nil)
    }

    private func decodeFrame(posRef: AnyObject, sizeRef: AnyObject) -> CGRect? {
        guard CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    private func matchLayerZeroWindow(
        at point: CGPoint,
        preferredFrame: CGRect?,
        on activeSpaces: Set<UInt64>?,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [NSDictionary] else {
            return nil
        }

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
                  bounds.width >= Self.minimumThumbnailDimension,
                  bounds.height >= Self.minimumThumbnailDimension,
                  bounds.contains(point) else {
                continue
            }
            if let activeSpaces, activeSpaces.isDisjoint(with: spaceResolver.spaces(for: wid)) { continue }
            let frame = preferredFrame.flatMap { $0.contains(point) ? $0 : nil } ?? bounds
            return ExposeWindowTarget(windowID: wid, ownerPID: ownerPID, frame: frame)
        }
        return nil
    }

    private func detectOverlayHostViaWindowList(wmPID: pid_t, dockPID: pid_t) -> HostKind? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [NSDictionary] else {
            return nil
        }
        for info in list {
            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            guard layer >= Int(Self.overlayMinimumLayer),
                  let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                  let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 400, bounds.height >= 400 else {
                continue
            }
            if wmPID > 0 && ownerPID == wmPID { return .windowManager }
            if dockPID > 0 && ownerPID == dockPID { return .dock }
        }
        return nil
    }

    // MARK: - Process & AX Handle Caching

    private func cachedHost(for host: HostKind) -> CachedHost {
        os_unfair_lock_lock(&lock)
        let cached = (host == .windowManager ? wmCache : dockCache)
        os_unfair_lock_unlock(&lock)
        return cached
    }

    private func storeCachedHost(_ entry: CachedHost, for host: HostKind) {
        os_unfair_lock_lock(&lock)
        if host == .windowManager {
            wmCache = entry
        } else {
            dockCache = entry
        }
        os_unfair_lock_unlock(&lock)
    }

    private func currentPID(for host: HostKind) -> pid_t {
        let cachedPID = cachedHost(for: host).pid
        if cachedPID > 0, kill(cachedPID, 0) == 0 {
            return cachedPID
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: host.bundleID)
            .first(where: { !$0.isTerminated }) else {
            invalidateCache(for: host)
            return 0
        }
        let pid = app.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(element, Self.axMessagingTimeout)
        storeCachedHost(CachedHost(pid: pid, element: element), for: host)
        return pid
    }

    private func resolvedAXElement(for host: HostKind) -> (element: AXUIElement, fromCache: Bool)? {
        let cached = cachedHost(for: host)
        if cached.pid > 0, let element = cached.element, kill(cached.pid, 0) == 0 {
            return (element, true)
        }

        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: host.bundleID)
            .first(where: { !$0.isTerminated }) else {
            invalidateCache(for: host)
            return nil
        }

        let newPID = app.processIdentifier
        let newElement = AXUIElementCreateApplication(newPID)
        guard AXUIElementSetMessagingTimeout(newElement, Self.axMessagingTimeout) == .success else {
            return nil
        }

        storeCachedHost(CachedHost(pid: newPID, element: newElement), for: host)
        return (newElement, false)
    }

    private func invalidateCache(for host: HostKind) {
        storeCachedHost(CachedHost(), for: host)
    }
}
