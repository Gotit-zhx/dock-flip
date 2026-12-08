import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// 查询指定屏幕坐标是否命中 Dock 应用图标及目标应用当前状态（可注入 Mock 进行单元测试）
public protocol DockItemInspecting: AnyObject {
    func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot?
}

/// 对目标应用执行隐藏或最小化操作（可注入 Mock 进行单元测试）
public protocol AppFlipping: AnyObject {
    @discardableResult
    func flip(pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool) -> Bool
}

/// 基于 macOS Accessibility API 与 WindowServer 的原生 Dock 图标探测器
///
/// 性能与稳定性保证：
/// - 仅向 `com.apple.dock` 发起 AX 坐标命中查询（绝不对任意第三方卡死进程发起 systemWide AX 查询）
/// - 为 Dock AX 元素设置 80ms 硬超时，彻底杜绝 EventTap 被系统禁用
/// - 仅在目标应用已处于前台时才执行单次 `CGWindowListCopyWindowInfo` 检查，兼顾覆盖层防护与可见窗口校验
public final class SystemDockItemInspector: DockItemInspecting {
    private static let dockBundleIdentifier = "com.apple.dock"
    private static let dockWindowLayer = 20
    private static let minimumVisibleWindowDimension: CGFloat = 40.0

    private let lock = NSLock()
    private var cachedDockPID: pid_t = 0
    private var cachedDockElement: AXUIElement?

    public init() {}

    public func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot? {
        guard let dockElement = resolvedDockAXElement() else {
            return nil
        }

        var hitElement: AXUIElement?
        let copyErr = AXUIElementCopyElementAtPosition(
            dockElement,
            Float(point.x),
            Float(point.y),
            &hitElement
        )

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

        // 仅处理应用程序图标（排除文件夹、废纸篓、已最小化窗口、分隔线、文件等）
        guard let subrole = stringAttribute(dockItem, attribute: kAXSubroleAttribute as CFString),
              subrole == "AXApplicationDockItem" else {
            return nil
        }

        // 若该应用未在运行，直接放行给 Dock 启动
        if let isRunningNum = boolAttribute(dockItem, attribute: "AXIsApplicationRunning" as CFString),
           !isRunningNum {
            return DockClickedAppSnapshot(
                pid: 0,
                isRunning: false,
                isFrontmost: false,
                isHidden: false,
                hasVisibleWindowOnCurrentSpace: false
            )
        }

        let itemURL = urlAttribute(dockItem, attribute: kAXURLAttribute as CFString)
        let itemTitle = stringAttribute(dockItem, attribute: kAXTitleAttribute as CFString)

        guard let targetApp = matchRunningApplication(url: itemURL, title: itemTitle) else {
            return nil
        }

        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let isFrontmost = (targetApp.processIdentifier == frontmostPID)
        let isHidden = targetApp.isHidden

        // 若应用未在前台或已隐藏，无需进一步查询 WindowServer，立即交还给 Dock 激活/取消隐藏
        guard isFrontmost && !isHidden else {
            return DockClickedAppSnapshot(
                pid: targetApp.processIdentifier,
                isRunning: !targetApp.isTerminated,
                isFrontmost: isFrontmost,
                isHidden: isHidden,
                hasVisibleWindowOnCurrentSpace: false
            )
        }

        // 单次 WindowServer 查询同时验证：1) 点击位置未被上层浮窗/右键菜单遮挡；2) 目标应用在当前桌面存在可见窗口
        let windowScan = scanOnScreenWindows(at: point, targetPID: targetApp.processIdentifier)
        if windowScan.isPointObscuredAboveDock {
            return nil
        }

        return DockClickedAppSnapshot(
            pid: targetApp.processIdentifier,
            isRunning: !targetApp.isTerminated,
            isFrontmost: true,
            isHidden: false,
            hasVisibleWindowOnCurrentSpace: windowScan.hasVisibleWindowForTarget
        )
    }

    // MARK: - Dock Process Resolution

    private func resolvedDockAXElement() -> AXUIElement? {
        lock.lock()
        let pid = cachedDockPID
        let element = cachedDockElement
        lock.unlock()

        if pid > 0, let element = element, kill(pid, 0) == 0 {
            return element
        }

        guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: Self.dockBundleIdentifier)
            .first(where: { !$0.isTerminated }) else {
            invalidateDockCache()
            return nil
        }

        let newPID = dockApp.processIdentifier
        let newElement = AXUIElementCreateApplication(newPID)
        // 80ms 超时保护，确保 EventTap 回调绝不阻塞
        AXUIElementSetMessagingTimeout(newElement, 0.08)

        lock.lock()
        cachedDockPID = newPID
        cachedDockElement = newElement
        lock.unlock()

        return newElement
    }

    private func invalidateDockCache() {
        lock.lock()
        cachedDockPID = 0
        cachedDockElement = nil
        lock.unlock()
    }

    private func resolveDockItemElement(from element: AXUIElement) -> AXUIElement? {
        var current: AXUIElement = element
        for _ in 0..<3 {
            if let role = stringAttribute(current, attribute: kAXRoleAttribute as CFString),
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

    // MARK: - Target App Matching

    private func matchRunningApplication(url: URL?, title: String?) -> NSRunningApplication? {
        let runningApps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }

        if let itemURL = url {
            let normalizedItemURL = itemURL.resolvingSymlinksInPath().standardizedFileURL

            // 1. 精确匹配 Bundle URL
            if let exact = runningApps.first(where: { app in
                guard let appURL = app.bundleURL else { return false }
                return appURL.resolvingSymlinksInPath().standardizedFileURL == normalizedItemURL
            }) {
                return exact
            }

            // 2. 通过 Bundle Identifier 匹配（兼容 Preboot / Cryptex / 替身路径差异）
            if let itemBundleID = Bundle(url: normalizedItemURL)?.bundleIdentifier,
               !itemBundleID.isEmpty,
               let byBundleID = runningApps.first(where: { $0.bundleIdentifier == itemBundleID }) {
                return byBundleID
            }
        }

        // 3. 兜底通过本地化名称唯一匹配
        if let title = title, !title.isEmpty {
            let matches = runningApps.filter { $0.localizedName == title }
            if matches.count == 1 {
                return matches[0]
            }
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               matches.contains(where: { $0.processIdentifier == frontmost.processIdentifier }) {
                return frontmost
            }
        }

        return nil
    }

    // MARK: - WindowServer Scan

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

        var isObscuredAboveDock = false
        var hasVisibleTargetWindow = false

        for info in infoList {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true

            guard isOnscreen, alpha > 0.01 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }

            // 检查是否有高于 Dock 层级（20）的弹窗、菜单或浮层遮挡点击点
            if layer > Self.dockWindowLayer, bounds.contains(point) {
                let ownerPID = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
                if ownerPID != cachedDockPID {
                    isObscuredAboveDock = true
                    break
                }
            }

            // 检查目标应用在当前桌面是否有有效的正常层级窗口（过滤 1x1 隐藏锚点与辅助浮窗）
            if !hasVisibleTargetWindow,
               layer == 0,
               let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
               ownerPID == targetPID,
               bounds.width >= Self.minimumVisibleWindowDimension,
               bounds.height >= Self.minimumVisibleWindowDimension {
                hasVisibleTargetWindow = true
            }
        }

        return WindowScanResult(
            isPointObscuredAboveDock: isObscuredAboveDock,
            hasVisibleWindowForTarget: hasVisibleTargetWindow
        )
    }

    // MARK: - AX Attribute Helpers

    private func stringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func boolAttribute(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return nil
    }

    private func urlAttribute(_ element: AXUIElement, attribute: CFString) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let raw = value else {
            return nil
        }
        if let url = raw as? URL {
            return url
        }
        if let str = raw as? String {
            return URL(string: str)
        }
        return nil
    }
}

/// 原生应用隐藏与最小化执行器
public final class SystemAppFlipper: AppFlipping {
    public init() {}

    @discardableResult
    public func flip(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool
    ) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return false
        }

        switch action {
        case .hide:
            return hideApplication(app)
        case .minimize:
            let minimizedCount = minimizeWindows(pid: pid, scope: minimizeScope)
            if minimizedCount > 0 {
                return true
            }
            if fallbackToHide {
                return hideApplication(app)
            }
            return false
        }
    }

    @discardableResult
    private func hideApplication(_ app: NSRunningApplication) -> Bool {
        if app.hide() {
            return true
        }
        // 极少数场景下通过 AXHidden 兜底
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        return AXUIElementSetAttributeValue(axApp, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success
    }

    private func minimizeWindows(pid: pid_t, scope: MinimizeScope) -> Int {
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

        var minimizedCount = 0
        for window in targetWindows {
            if minimizeWindow(window) {
                minimizedCount += 1
            }
        }
        return minimizedCount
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

    private func isEligibleToMinimize(_ window: AXUIElement) -> Bool {
        // 跳过已最小化的窗口
        var minimizedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
           let isMinimized = (minimizedRef as? NSNumber)?.boolValue,
           isMinimized {
            return false
        }

        // 跳过非窗口（如 sheet/popover/drawer）
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role != (kAXWindowRole as String) {
            return false
        }

        // 跳过原生全屏窗口（AXMinimized 不可直接最小化全屏 Space）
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

        // 兼容部分非原生应用（如 Electron / Qt）：尝试触发窗口自身的最小化按钮动作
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
