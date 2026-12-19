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
/// - **Stage 2（约 0.1–0.2ms 极速定向 AX 命中）**：
///   - macOS 26/27+ 仅查 `WindowManager`（绝不回退查 Dock，也不做多余父链遍历或 67ms 的 `CGWindowList` 扫描），
///     直接批量读取 `role` / `identifier` / `"wid"` / `AXPosition` / `AXSize`；
///   - 紧凑 35ms AX 超时，即使在切换桌面或退出动画期间也绝不阻塞 `CGEventTap` 鼠标事件流；
///   - macOS 13–25 仅在 `Dock` 宿主模式下启用旧版 Exposé 容器几何回退。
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
            for kid in kids {
                var widRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(kid, "wid" as CFString, &widRef) == .success,
                      let widNum = widRef as? NSNumber else {
                    continue
                }
                let wid = widNum.uint32Value
                guard wid != 0,
                      let ownerPID = spaceResolver.ownerPID(forWindowID: wid),
                      ownerPID > 0, ownerPID != wmPID, ownerPID != dockPID else {
                    continue
                }
                targets.append(ExposeWindowTarget(windowID: wid, ownerPID: ownerPID, frame: nil))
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

        // 向上最多回溯 1 层以兼容缩略图内子元素；单次批量 IPC 取齐 role/identifier/wid/frame
        var current = element
        var inLegacyDockExpose = false
        var candidateThumbnailFrame: CGRect?
        let maxDepth = (host == .windowManager) ? 1 : 2

        for depth in 0...maxDepth {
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
                // WindowManager 上命中根容器本身（如切桌面动画帧或底部应用图标徽标处）时，
                // 直接在根容器子元素中按几何区域做 ~0.25ms 兜底匹配（零 CGWindowList 扫描；真正空白背景仍返回 nil）。
                if host == .windowManager,
                   (id == "mc.display" || id == "appexpose.display") {
                    return matchWindowManagerChild(
                        in: current,
                        at: point,
                        before: lastStart,
                        wmPID: wmPID,
                        dockPID: dockPID
                    )
                }
                if host == .dock,
                   (id == "mc.display" || id == "mc.windows" || id == "appexpose.display" || id.hasPrefix("appexpose.")) {
                    inLegacyDockExpose = true
                }
            }

            if let wid = snap.windowID, wid != 0 {
                // WindowManager 上带 "wid" 的元素直接就是窗口预览（空间栏与程序坞均不含 "wid"），零额外父链 IPC
                guard let ownerPID = spaceResolver.ownerPID(forWindowID: wid),
                      ownerPID > 0, ownerPID != dockPID, ownerPID != wmPID else {
                    return nil
                }
                return ExposeWindowTarget(windowID: wid, ownerPID: ownerPID, frame: snap.frame)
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

        // 仅在旧版 macOS（13–25，由 Dock 宿主承载 Exposé 且未提供 "wid" 属性）走层 0 几何回退
        if host == .dock,
           (inLegacyDockExpose || hasLegacyDockExposeAncestor(element, before: lastStart)),
           let matched = matchLayerZeroWindow(at: point, preferredFrame: candidateThumbnailFrame, wmPID: wmPID, dockPID: dockPID) {
            return matched
        }

        return nil
    }

    /// 当 `AXUIElementCopyElementAtPosition` 在动画过渡帧或应用图标徽标上落到 `mc.display` / `appexpose.display` 时，
    /// 仅遍历带 `"wid"` 的直接缩略图子元素做精确矩形命中（自动跳过空间栏 `mc.spaces`，绝不调用 67ms `CGWindowList`）。
    private func matchWindowManagerChild(
        in displayContainer: AXUIElement,
        at point: CGPoint,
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
        for kid in kids {
            guard .now() < lastStart else { return nil }
            AXUIElementSetMessagingTimeout(kid, Self.axMessagingTimeout)
            let snap = fetchElementSnapshot(kid)
            guard let wid = snap.windowID, wid != 0,
                  let frame = snap.frame,
                  frame.contains(point),
                  let ownerPID = spaceResolver.ownerPID(forWindowID: wid),
                  ownerPID > 0, ownerPID != wmPID, ownerPID != dockPID else {
                continue
            }
            return ExposeWindowTarget(windowID: wid, ownerPID: ownerPID, frame: frame)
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

    private func hasLegacyDockExposeAncestor(_ element: AXUIElement, before lastStart: DispatchTime) -> Bool {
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
