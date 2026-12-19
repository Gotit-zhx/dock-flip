import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// 调度中心（Mission Control）与应用程序窗口（App Exposé）窗口预览命中检测器。
///
/// 性能与兼容性设计：
/// - **Stage 1（约 25µs 零 AX IPC 快剪枝）**：先经 SkyLight `SLSFindWindowAndOwner` 查询光标最顶层窗口，
///   非 `WindowManager` / `Dock` 且层级低于 14 的常规桌面右键点击直接返回 `nil`，对日常右键菜单零感知影响。
/// - **Stage 2（约 200µs 定向 AX 命中）**：优先向覆盖层宿主进程（macOS 26/27+ 为 `com.apple.WindowManager`，
///   macOS 13–25 为 `com.apple.dock`）发起一次 `AXUIElementCopyElementAtPosition` + 批量属性读取；
///   直接读取 `"wid"` 属性精确映射到目标窗口 `CGWindowID` 与预览 `CGRect`，旧版系统则回退到层 0 窗口几何匹配。
/// - **严格边界保护**：显式排除 `AXDockItem`、空间栏 `mc.spaces*`、桌面壁纸以及宿主进程自身窗口。
public final class SystemExposeWindowInspector: ExposeWindowInspecting {
    private static let windowManagerBundleID = "com.apple.WindowManager"
    private static let dockBundleID = "com.apple.dock"
    private static let overlayMinimumLayer: Int32 = 14
    private static let axMessagingTimeout: Float = 0.075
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

        // Stage 1: 约 25µs SkyLight 顶层命中快速过滤，99.9% 日常右键直接零 AX 返回
        let orderedHosts: [HostKind]
        if let hit = spaceResolver.hitTestWindow(at: point) {
            guard hit.level >= Self.overlayMinimumLayer else { return nil }
            if wmPID > 0, hit.ownerPID == wmPID {
                orderedHosts = [.windowManager, .dock]
            } else if dockPID > 0, hit.ownerPID == dockPID {
                orderedHosts = [.dock, .windowManager]
            } else {
                return nil
            }
        } else {
            // SkyLight 点命中不可用时回退检查屏幕是否存在覆盖层窗口
            guard let fallbackHost = detectOverlayHostViaWindowList(wmPID: wmPID, dockPID: dockPID) else {
                return nil
            }
            orderedHosts = fallbackHost == .windowManager ? [.windowManager, .dock] : [.dock, .windowManager]
        }

        let lastStart = DispatchTime.now() + Double(Self.axMessagingTimeout)
        for host in orderedHosts {
            guard .now() < lastStart else { return nil }
            if let target = inspectHost(host, at: point, before: lastStart, wmPID: wmPID, dockPID: dockPID) {
                return target
            }
        }
        return nil
    }

    // MARK: - Host AX Hit-Testing

    private func inspectHost(
        _ host: HostKind,
        at point: CGPoint,
        before lastStart: DispatchTime,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> ExposeWindowTarget? {
        guard let resolved = resolvedAXElement(for: host), .now() < lastStart else {
            return nil
        }

        var hitElement: AXUIElement?
        var err = AXUIElementCopyElementAtPosition(resolved.element, Float(point.x), Float(point.y), &hitElement)

        if err == .invalidUIElement && resolved.fromCache {
            invalidateCache(for: host)
            guard .now() < lastStart, let fresh = resolvedAXElement(for: host), .now() < lastStart else {
                return nil
            }
            hitElement = nil
            err = AXUIElementCopyElementAtPosition(fresh.element, Float(point.x), Float(point.y), &hitElement)
        }

        if err == .invalidUIElement || err == .cannotComplete || err == .apiDisabled {
            invalidateCache(for: host)
            return nil
        }
        guard err == .success, let element = hitElement else {
            return nil
        }

        // 向上最多回溯 2 层以兼容预览缩略图内的子标签/徽标元素
        var current = element
        var inExposeContainer = false
        var candidateThumbnailFrame: CGRect?

        for depth in 0...2 {
            guard .now() < lastStart,
                  AXUIElementSetMessagingTimeout(current, Self.axMessagingTimeout) == .success else {
                return nil
            }
            let snap = fetchElementSnapshot(current)
            if snap.role == "AXDockItem" {
                return nil
            }
            if let id = snap.identifier {
                if id.hasPrefix("mc.spaces") {
                    return nil
                }
                if id == "mc.display" || id == "mc.windows" || id == "appexpose.display" || id.hasPrefix("appexpose.") {
                    inExposeContainer = true
                }
            }

            if let wid = snap.windowID, wid != 0 {
                guard !hasExcludedAncestor(current, before: lastStart) else { return nil }
                guard let ownerPID = spaceResolver.ownerPID(forWindowID: wid),
                      ownerPID > 0, ownerPID != dockPID, ownerPID != wmPID else {
                    return nil
                }
                return ExposeWindowTarget(windowID: wid, ownerPID: ownerPID, frame: snap.frame)
            }

            if depth == 0,
               (snap.role == kAXButtonRole || snap.role == kAXWindowRole || snap.role == kAXGroupRole),
               let frame = snap.frame,
               frame.width >= Self.minimumThumbnailDimension,
               frame.height >= Self.minimumThumbnailDimension {
                candidateThumbnailFrame = frame
            }

            guard depth < 2, .now() < lastStart else { break }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            current = parent as! AXUIElement
        }

        // 旧版 macOS（13–25）中 Dock Exposé 缩略图若未直接提供 "wid" 属性，
        // 在确认已位于非空间栏的 Exposé 容器内后，用层 0 窗口实测缩略图 bounds 匹配目标窗口。
        if inExposeContainer || hasExposeContainerAncestor(element, before: lastStart),
           !hasExcludedAncestor(element, before: lastStart),
           let matched = matchLayerZeroWindow(at: point, preferredFrame: candidateThumbnailFrame, wmPID: wmPID, dockPID: dockPID) {
            return matched
        }

        return nil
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

    private func hasExcludedAncestor(_ element: AXUIElement, before lastStart: DispatchTime) -> Bool {
        var current = element
        for _ in 0..<4 {
            guard .now() < lastStart else { return false }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                return false
            }
            let parentAX = parent as! AXUIElement
            AXUIElementSetMessagingTimeout(parentAX, Self.axMessagingTimeout)
            var idRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(parentAX, kAXIdentifierAttribute as CFString, &idRef) == .success,
               let id = idRef as? String,
               id.hasPrefix("mc.spaces") {
                return true
            }
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(parentAX, kAXRoleAttribute as CFString, &roleRef) == .success,
               let role = roleRef as? String,
               role == "AXDockItem" {
                return true
            }
            current = parentAX
        }
        return false
    }

    private func hasExposeContainerAncestor(_ element: AXUIElement, before lastStart: DispatchTime) -> Bool {
        var current = element
        for _ in 0..<4 {
            guard .now() < lastStart else { return false }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                return false
            }
            let parentAX = parent as! AXUIElement
            AXUIElementSetMessagingTimeout(parentAX, Self.axMessagingTimeout)
            var idRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(parentAX, kAXIdentifierAttribute as CFString, &idRef) == .success,
               let id = idRef as? String {
                if id.hasPrefix("mc.spaces") { return false }
                if id == "mc.display" || id == "mc.windows" || id == "appexpose.display" || id.hasPrefix("appexpose.") {
                    return true
                }
            }
            current = parentAX
        }
        return false
    }

    private func matchLayerZeroWindow(
        at point: CGPoint,
        preferredFrame: CGRect?,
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

    private func currentPID(for host: HostKind) -> pid_t {
        os_unfair_lock_lock(&lock)
        let cachedPID = (host == .windowManager ? wmCache.pid : dockCache.pid)
        os_unfair_lock_unlock(&lock)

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
        os_unfair_lock_lock(&lock)
        if host == .windowManager {
            wmCache = CachedHost(pid: pid, element: element)
        } else {
            dockCache = CachedHost(pid: pid, element: element)
        }
        os_unfair_lock_unlock(&lock)
        return pid
    }

    private func resolvedAXElement(for host: HostKind) -> (element: AXUIElement, fromCache: Bool)? {
        os_unfair_lock_lock(&lock)
        let cached = (host == .windowManager ? wmCache : dockCache)
        os_unfair_lock_unlock(&lock)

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

        os_unfair_lock_lock(&lock)
        if host == .windowManager {
            wmCache = CachedHost(pid: newPID, element: newElement)
        } else {
            dockCache = CachedHost(pid: newPID, element: newElement)
        }
        os_unfair_lock_unlock(&lock)
        return (newElement, false)
    }

    private func invalidateCache(for host: HostKind) {
        os_unfair_lock_lock(&lock)
        if host == .windowManager {
            wmCache = CachedHost()
        } else {
            dockCache = CachedHost()
        }
        os_unfair_lock_unlock(&lock)
    }
}
