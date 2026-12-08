import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// 查询指定屏幕坐标是否命中 Dock 应用图标及目标应用当前状态（可注入 Mock 进行单元测试）
public protocol DockItemInspecting: AnyObject {
    func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot?
}

/// 对目标应用执行隐藏或最小化操作（可注入 Mock 进行单元测试）
public protocol AppFlipping: AnyObject {
    @discardableResult
    func flip(pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool) -> Bool
}

/// 一次收起操作的回执，用于在放行 mouseUp 后精确检测并修正 Dock 延迟 reopen 引发的回弹
public struct FlipReceipt {
    public let pid: pid_t
    public let appliedAction: FlipAction
    internal let minimizedAXWindows: [AXUIElement]

    public init(pid: pid_t, appliedAction: FlipAction) {
        self.pid = pid
        self.appliedAction = appliedAction
        self.minimizedAXWindows = []
    }

    internal init(pid: pid_t, appliedAction: FlipAction, minimizedAXWindows: [AXUIElement]) {
        self.pid = pid
        self.appliedAction = appliedAction
        self.minimizedAXWindows = minimizedAXWindows
    }
}

/// 支持延迟 reopen 回弹检测与精确补救的执行器协议
public protocol BounceRecoverableAppFlipping: AppFlipping {
    func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool
    ) -> FlipReceipt?

    /// 若在无新增鼠标点击的情况下目标窗口/应用因 Dock 延迟 reopen 被弹回，则补救收起一次
    @discardableResult
    func recoverIfBounced(receipt: FlipReceipt) -> Bool
}

/// 基于 macOS Accessibility API 与 WindowServer 的极致性能 Dock 图标探测器
///
/// 关键性能优化：
/// - 前置检查 `frontmostApplication`：无前台或已隐藏直接零 IPC 返回
/// - 仅向 `com.apple.dock` 发起 80ms 短超时坐标命中查询，绝不触碰第三方可能卡死的进程
/// - 使用 `AXUIElementCopyMultipleAttributeValues` 单次批处理拉取 4 个属性（减少 75% Mach IPC 往返）
/// - 仅与唯一的 `frontmostApplication` 直接比对（彻底消除遍历 150+ 运行中进程及 `realpath` 磁盘 stat）
/// - 利用 `CGWindowListCopyWindowInfo` 前后 Z 序特性提前 `break` 终止扫描
public final class SystemDockItemInspector: DockItemInspecting {
    private static let dockBundleIdentifier = "com.apple.dock"
    private static let dockWindowLayer = 20
    private static let minimumVisibleWindowDimension: CGFloat = 40.0
    /// Dock AX 单次查询超时（150ms：兼顾 Dock 弹出/放大动画期间的短时抖动与 EventTap 安全上限）
    private static let dockMessagingTimeout: Float = 0.15

    // 预分配静态 CFArray，热路径零内存分配
    private static let dockItemAttributeNames: CFArray = [
        kAXSubroleAttribute as CFString,
        "AXIsApplicationRunning" as CFString,
        kAXURLAttribute as CFString,
        kAXTitleAttribute as CFString
    ] as CFArray

    private var lock = os_unfair_lock_s()
    private var cachedDockPID: pid_t = 0
    private var cachedDockElement: AXUIElement?
    /// 小容量有界缓存：Dock 图标路径 -> Bundle ID（避免重复读取磁盘 Info.plist）
    private var bundleIDCache: [String: String] = [:]

    public init() {}

    public func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot? {
        // 第 0 层极速剪枝：DockFlip 仅针对“当前已在前台且未隐藏”的应用触发，否则无需任何 Dock AX IPC
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              !frontmost.isTerminated,
              !frontmost.isHidden else {
            return nil
        }

        guard let resolved = resolvedDockAXElement() else {
            return nil
        }

        var hitElement: AXUIElement?
        var copyErr = AXUIElementCopyElementAtPosition(
            resolved.element,
            Float(point.x),
            Float(point.y),
            &hitElement
        )

        // 若缓存的 Dock 句柄因 Dock 重启或休眠唤醒失效，立刻刷新缓存并重试一次，避免首击失效
        if (copyErr == .invalidUIElement || copyErr == .cannotComplete) && resolved.fromCache {
            invalidateDockCache()
            if let fresh = resolvedDockAXElement() {
                hitElement = nil
                copyErr = AXUIElementCopyElementAtPosition(
                    fresh.element,
                    Float(point.x),
                    Float(point.y),
                    &hitElement
                )
            }
        }

        if copyErr == .invalidUIElement || copyErr == .cannotComplete {
            invalidateDockCache()
            return nil
        }
        guard copyErr == .success, let element = hitElement else {
            return nil
        }

        guard let dockItem = resolveDockItemElement(from: element) else {
            return nil
        }

        AXUIElementSetMessagingTimeout(dockItem, Self.dockMessagingTimeout)

        // 优先单次 Mach IPC 批量获取 4 个属性；若批量接口异常则自动回退到逐项查询
        let itemAttrs = fetchDockItemAttributes(dockItem)

        // 1. 仅处理应用程序图标（排除文件夹、废纸篓、最小化窗口、分隔线、文件等）
        guard let subrole = itemAttrs.subrole, subrole == "AXApplicationDockItem" else {
            return nil
        }

        // 2. 未运行的应用直接放行给 Dock 启动
        if let isRunning = itemAttrs.isRunning, !isRunning {
            return DockClickedAppSnapshot(
                pid: 0,
                isRunning: false,
                isFrontmost: false,
                isHidden: false,
                hasVisibleWindowOnCurrentSpace: false
            )
        }

        let itemURL = itemAttrs.url
        let itemTitle = itemAttrs.title

        // 3. 仅与唯一的 frontmostApplication 比对（零全量进程遍历、零无谓磁盘 stat）
        guard matchesApplication(frontmost, dockURL: itemURL, dockTitle: itemTitle) else {
            return DockClickedAppSnapshot(
                pid: 0,
                isRunning: true,
                isFrontmost: false,
                isHidden: false,
                hasVisibleWindowOnCurrentSpace: false
            )
        }

        // 4. 单次 WindowServer Z 序扫描：验证未被上层浮窗/菜单遮挡，且前台应用在当前桌面存在可见窗口
        let windowScan = scanOnScreenWindows(at: point, targetPID: frontmost.processIdentifier)
        if windowScan.isPointObscuredAboveDock {
            return nil
        }

        return DockClickedAppSnapshot(
            pid: frontmost.processIdentifier,
            isRunning: true,
            isFrontmost: true,
            isHidden: false,
            hasVisibleWindowOnCurrentSpace: windowScan.hasVisibleWindowForTarget
        )
    }

    // MARK: - Dock Process Resolution

    private func resolvedDockAXElement() -> (element: AXUIElement, fromCache: Bool)? {
        os_unfair_lock_lock(&lock)
        let pid = cachedDockPID
        let element = cachedDockElement
        os_unfair_lock_unlock(&lock)

        if pid > 0, let element = element, kill(pid, 0) == 0 {
            return (element, true)
        }

        guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: Self.dockBundleIdentifier)
            .first(where: { !$0.isTerminated }) else {
            invalidateDockCache()
            return nil
        }

        let newPID = dockApp.processIdentifier
        let newElement = AXUIElementCreateApplication(newPID)
        AXUIElementSetMessagingTimeout(newElement, Self.dockMessagingTimeout)

        os_unfair_lock_lock(&lock)
        cachedDockPID = newPID
        cachedDockElement = newElement
        os_unfair_lock_unlock(&lock)

        return (newElement, false)
    }

    private func invalidateDockCache() {
        os_unfair_lock_lock(&lock)
        cachedDockPID = 0
        cachedDockElement = nil
        os_unfair_lock_unlock(&lock)
    }

    private func resolveDockItemElement(from element: AXUIElement) -> AXUIElement? {
        var current: AXUIElement = element
        for _ in 0..<3 {
            AXUIElementSetMessagingTimeout(current, Self.dockMessagingTimeout)
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleRef) == .success,
               let role = roleRef as? String,
               role == "AXDockItem" {
                return current
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                return nil
            }
            current = parent as! AXUIElement
        }
        return nil
    }

    private struct DockItemAttributes {
        let subrole: String?
        let isRunning: Bool?
        let url: URL?
        let title: String?
    }

    private func fetchDockItemAttributes(_ dockItem: AXUIElement) -> DockItemAttributes {
        var valuesRef: CFArray?
        let batchErr = AXUIElementCopyMultipleAttributeValues(
            dockItem,
            Self.dockItemAttributeNames,
            [],
            &valuesRef
        )
        if batchErr == .success,
           let values = valuesRef as? [Any],
           values.count == 4 {
            return DockItemAttributes(
                subrole: values[0] as? String,
                isRunning: (values[1] as? NSNumber)?.boolValue,
                url: extractURL(from: values[2]),
                title: values[3] as? String
            )
        }

        // 批量查询失败时安全回退为逐项查询
        var subroleRef: CFTypeRef?
        let subrole = (AXUIElementCopyAttributeValue(dockItem, kAXSubroleAttribute as CFString, &subroleRef) == .success)
            ? (subroleRef as? String)
            : nil
        guard subrole == "AXApplicationDockItem" else {
            return DockItemAttributes(subrole: subrole, isRunning: nil, url: nil, title: nil)
        }

        var runningRef: CFTypeRef?
        let isRunning = (AXUIElementCopyAttributeValue(dockItem, "AXIsApplicationRunning" as CFString, &runningRef) == .success)
            ? (runningRef as? NSNumber)?.boolValue
            : nil

        var urlRef: CFTypeRef?
        let url = (AXUIElementCopyAttributeValue(dockItem, kAXURLAttribute as CFString, &urlRef) == .success)
            ? urlRef.flatMap(extractURL(from:))
            : nil

        var titleRef: CFTypeRef?
        let title = (AXUIElementCopyAttributeValue(dockItem, kAXTitleAttribute as CFString, &titleRef) == .success)
            ? (titleRef as? String)
            : nil

        return DockItemAttributes(subrole: subrole, isRunning: isRunning, url: url, title: title)
    }

    // MARK: - Frontmost Direct Matching (O(1))

    private func matchesApplication(_ app: NSRunningApplication, dockURL: URL?, dockTitle: String?) -> Bool {
        if let itemURL = dockURL {
            // 快速路径 1：纯内存 URL 路径直比（零磁盘 IO，覆盖 95%+ 常规应用）
            if let appURL = app.bundleURL {
                if appURL == itemURL || appURL.path == itemURL.path {
                    return true
                }
                if appURL.standardizedFileURL == itemURL.standardizedFileURL {
                    return true
                }
            }

            // 快速路径 2：带内存缓存的 Bundle Identifier 比对（兼容 Cryptex / Preboot / 软链接）
            if let appBundleID = app.bundleIdentifier, !appBundleID.isEmpty,
               let itemBundleID = cachedBundleIdentifier(for: itemURL),
               itemBundleID == appBundleID {
                return true
            }
        }

        // 兜底路径：本地化名称匹配
        if let title = dockTitle, !title.isEmpty, app.localizedName == title {
            return true
        }

        return false
    }

    private func cachedBundleIdentifier(for url: URL) -> String? {
        let key = url.path
        os_unfair_lock_lock(&lock)
        if let cached = bundleIDCache[key] {
            os_unfair_lock_unlock(&lock)
            return cached.isEmpty ? nil : cached
        }
        os_unfair_lock_unlock(&lock)

        let resolved = Bundle(url: url)?.bundleIdentifier
            ?? Bundle(url: url.resolvingSymlinksInPath())?.bundleIdentifier
            ?? ""

        os_unfair_lock_lock(&lock)
        if bundleIDCache.count >= 64 {
            bundleIDCache.removeAll(keepingCapacity: true)
        }
        bundleIDCache[key] = resolved
        os_unfair_lock_unlock(&lock)

        return resolved.isEmpty ? nil : resolved
    }

    private func extractURL(from raw: Any) -> URL? {
        if let url = raw as? URL {
            return url
        }
        if let str = raw as? String {
            return URL(string: str)
        }
        return nil
    }

    // MARK: - Z-Order Early-Exit WindowServer Scan

    private struct WindowScanResult {
        let isPointObscuredAboveDock: Bool
        let hasVisibleWindowForTarget: Bool
    }

    private func scanOnScreenWindows(at point: CGPoint, targetPID: pid_t) -> WindowScanResult {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return WindowScanResult(isPointObscuredAboveDock: false, hasVisibleWindowForTarget: false)
        }

        os_unfair_lock_lock(&lock)
        let dockPID = cachedDockPID
        os_unfair_lock_unlock(&lock)

        // CGWindowListCopyWindowInfo 严格按从前到后 Z 序排列：
        // 先遍历所有 layer > 20 浮层，进入 layer == 0 后一旦命中目标应用可见窗口即可立刻提前结束循环
        for info in infoList {
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true
            guard isOnscreen else { continue }

            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            if layer > Self.dockWindowLayer {
                let ownerPID = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
                if ownerPID == dockPID { continue }

                let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }

                if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                   let bounds = CGRect(dictionaryRepresentation: boundsDict),
                   bounds.contains(point) {
                    return WindowScanResult(isPointObscuredAboveDock: true, hasVisibleWindowForTarget: false)
                }
                continue
            }

            if layer == 0 {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                      ownerPID == targetPID else {
                    continue
                }
                let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }

                if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                   let bounds = CGRect(dictionaryRepresentation: boundsDict),
                   bounds.width >= Self.minimumVisibleWindowDimension,
                   bounds.height >= Self.minimumVisibleWindowDimension {
                    return WindowScanResult(isPointObscuredAboveDock: false, hasVisibleWindowForTarget: true)
                }
            }
        }

        return WindowScanResult(isPointObscuredAboveDock: false, hasVisibleWindowForTarget: false)
    }
}

/// 原生应用隐藏与最小化执行器（批量 AX 属性拉取 + 安全回退 + 本进程主线程直调 + 回弹修正）
public final class SystemAppFlipper: BounceRecoverableAppFlipping {
    private static let windowEligibilityAttributeNames: CFArray = [
        kAXMinimizedAttribute as CFString,
        kAXRoleAttribute as CFString,
        "AXFullScreen" as CFString
    ] as CFArray

    public init() {}

    @discardableResult
    public func flip(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool
    ) -> Bool {
        flipWithReceipt(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide
        ) != nil
    }

    public func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool
    ) -> FlipReceipt? {
        // 操作本应用自身时禁止在后台线程调用进程内 AXUIElement（会触发 AppKit 主线程断言崩溃），
        // 统一切换至主线程使用原生 NSApplication / NSWindow 接口安全执行
        if pid == ProcessInfo.processInfo.processIdentifier {
            return flipSelf(action: action, minimizeScope: minimizeScope, fallbackToHide: fallbackToHide)
        }

        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return nil
        }

        switch action {
        case .hide:
            guard hideApplication(app) else { return nil }
            return FlipReceipt(pid: pid, appliedAction: .hide)
        case .minimize:
            let minimizedWindows = minimizeWindows(pid: pid, scope: minimizeScope)
            if !minimizedWindows.isEmpty {
                return FlipReceipt(pid: pid, appliedAction: .minimize, minimizedAXWindows: minimizedWindows)
            }
            if fallbackToHide, hideApplication(app) {
                return FlipReceipt(pid: pid, appliedAction: .hide)
            }
            return nil
        }
    }

    @discardableResult
    public func recoverIfBounced(receipt: FlipReceipt) -> Bool {
        // 本应用自身已通过 AppDelegate 的 reopen 抑制精确防回弹，无需二次操作
        if receipt.pid == ProcessInfo.processInfo.processIdentifier {
            return false
        }

        switch receipt.appliedAction {
        case .hide:
            guard let frontmost = NSWorkspace.shared.frontmostApplication,
                  frontmost.processIdentifier == receipt.pid,
                  !frontmost.isTerminated,
                  !frontmost.isHidden else {
                return false
            }
            return hideApplication(frontmost)

        case .minimize:
            guard !receipt.minimizedAXWindows.isEmpty,
                  let frontmost = NSWorkspace.shared.frontmostApplication,
                  frontmost.processIdentifier == receipt.pid,
                  !frontmost.isTerminated,
                  !frontmost.isHidden else {
                return false
            }
            var recovered = false
            for window in receipt.minimizedAXWindows {
                AXUIElementSetMessagingTimeout(window, 0.25)
                var minimizedRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
                   let isMinimized = (minimizedRef as? NSNumber)?.boolValue,
                   !isMinimized {
                    if minimizeWindow(window) {
                        recovered = true
                    }
                }
            }
            return recovered
        }
    }

    private func flipSelf(
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool
    ) -> FlipReceipt? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let performOnMain: () -> FlipReceipt? = {
            guard let nsApp = NSApp else { return nil }
            switch action {
            case .hide:
                nsApp.hide(nil)
                return FlipReceipt(pid: selfPID, appliedAction: .hide)
            case .minimize:
                let eligible = nsApp.orderedWindows.filter { window in
                    window.isVisible
                        && !window.isMiniaturized
                        && !window.styleMask.contains(.fullScreen)
                        && window.styleMask.contains(.miniaturizable)
                        && window.level == .normal
                        && window.frame.width >= 40.0
                        && window.frame.height >= 40.0
                }
                let targets: [NSWindow]
                switch minimizeScope {
                case .frontWindowOnly:
                    targets = eligible.first.map { [$0] } ?? []
                case .allWindows:
                    targets = eligible
                }
                if !targets.isEmpty {
                    for window in targets {
                        window.miniaturize(nil)
                    }
                    return FlipReceipt(pid: selfPID, appliedAction: .minimize)
                }
                if fallbackToHide {
                    nsApp.hide(nil)
                    return FlipReceipt(pid: selfPID, appliedAction: .hide)
                }
                return nil
            }
        }

        if Thread.isMainThread {
            return performOnMain()
        } else {
            return DispatchQueue.main.sync(execute: performOnMain)
        }
    }

    @discardableResult
    private func hideApplication(_ app: NSRunningApplication) -> Bool {
        if app.hide() {
            return true
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        return AXUIElementSetAttributeValue(axApp, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success
    }

    private func minimizeWindows(pid: pid_t, scope: MinimizeScope) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)

        let targetWindows: [AXUIElement]
        switch scope {
        case .frontWindowOnly:
            if let front = frontmostMinimizableWindow(for: axApp) {
                targetWindows = [front]
            } else {
                targetWindows = []
            }
        case .allWindows:
            targetWindows = allMinimizableWindows(for: axApp)
        }

        var minimizedWindows: [AXUIElement] = []
        minimizedWindows.reserveCapacity(targetWindows.count)
        for window in targetWindows {
            if minimizeWindow(window) {
                minimizedWindows.append(window)
            }
        }
        return minimizedWindows
    }

    private func frontmostMinimizableWindow(for axApp: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, attr, &value) == .success,
               let raw = value,
               CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let win = raw as! AXUIElement
                if isEligibleToMinimize(win) {
                    return win
                }
            }
        }
        return allMinimizableWindows(for: axApp).first
    }

    private func allMinimizableWindows(for axApp: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else {
            return []
        }
        return windows.filter { isEligibleToMinimize($0) }
    }

    /// 优先单次批量 AX IPC 获取 Minimized / Role / FullScreen；批量接口不被第三方应用支持时回退逐项查询
    private func isEligibleToMinimize(_ window: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(window, 0.35)

        var valuesRef: CFArray?
        if AXUIElementCopyMultipleAttributeValues(
            window,
            Self.windowEligibilityAttributeNames,
            [],
            &valuesRef
        ) == .success,
        let values = valuesRef as? [Any],
        values.count == 3 {
            if let isMinimized = (values[0] as? NSNumber)?.boolValue, isMinimized {
                return false
            }
            if let role = values[1] as? String, role != (kAXWindowRole as String) {
                return false
            }
            if let isFullScreen = (values[2] as? NSNumber)?.boolValue, isFullScreen {
                return false
            }
            return true
        }

        // 回退路径：兼容不支持 AXUIElementCopyMultipleAttributeValues 的 Electron / Qt / Java 窗口
        var minimizedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
           let isMinimized = (minimizedRef as? NSNumber)?.boolValue,
           isMinimized {
            return false
        }

        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role != (kAXWindowRole as String) {
            return false
        }

        var fullScreenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &fullScreenRef) == .success,
           let isFullScreen = (fullScreenRef as? NSNumber)?.boolValue,
           isFullScreen {
            return false
        }

        return true
    }

    private func minimizeWindow(_ window: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(window, 0.35)

        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(window, kAXMinimizedAttribute as CFString, &settable) == .success,
           settable.boolValue {
            if AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                return true
            }
        }

        // 兼容 Electron / Qt 等非原生窗口：触发最小化按钮动作
        var buttonRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXMinimizeButtonAttribute as CFString, &buttonRef) == .success,
           let raw = buttonRef,
           CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let minButton = raw as! AXUIElement
            var enabledRef: CFTypeRef?
            let isEnabled = (AXUIElementCopyAttributeValue(minButton, kAXEnabledAttribute as CFString, &enabledRef) == .success)
                ? ((enabledRef as? NSNumber)?.boolValue ?? true)
                : true
            if isEnabled, AXUIElementPerformAction(minButton, kAXPressAction as CFString) == .success {
                return true
            }
        }

        return false
    }
}
