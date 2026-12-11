import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// 查询指定屏幕坐标是否命中 Dock 应用图标及目标应用当前状态（可注入 Mock 进行单元测试）
public protocol DockItemInspecting: AnyObject {
    func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot?
    func inspectDockApp(at point: CGPoint, resolveNonFrontmost: Bool) -> DockClickedAppSnapshot?
    func inspectDockApp(
        at point: CGPoint,
        resolveNonFrontmost: Bool,
        checkMinimizedOnCurrentSpace: Bool
    ) -> DockClickedAppSnapshot?
}

public extension DockItemInspecting {
    func inspectDockApp(at point: CGPoint, resolveNonFrontmost: Bool) -> DockClickedAppSnapshot? {
        inspectDockApp(at: point)
    }

    func inspectDockApp(
        at point: CGPoint,
        resolveNonFrontmost: Bool,
        checkMinimizedOnCurrentSpace: Bool
    ) -> DockClickedAppSnapshot? {
        inspectDockApp(at: point, resolveNonFrontmost: resolveNonFrontmost)
    }
}

/// 对目标应用执行隐藏或最小化操作（可注入 Mock 进行单元测试）
public protocol AppFlipping: AnyObject {
    @discardableResult
    func flip(pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool) -> Bool

    @discardableResult
    func flip(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool
    ) -> Bool
}

public extension AppFlipping {
    @discardableResult
    func flip(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool
    ) -> Bool {
        flip(pid: pid, action: action, minimizeScope: minimizeScope, fallbackToHide: fallbackToHide)
    }
}

/// 一次还原最小化窗口操作的结果
public struct MinimizedRestoreResult {
    public let restoredAny: Bool
    public let expectedFrontWindow: AXUIElement?

    public init(restoredAny: Bool, expectedFrontWindow: AXUIElement?) {
        self.restoredAny = restoredAny
        self.expectedFrontWindow = expectedFrontWindow
    }
}

/// 按下阶段只读预取的「其他桌面 MRU 最小化窗口组」快照（优先级 4：当前桌面无窗口，且其他桌面全部为最小化窗口）
public struct PrefetchedOtherSpaceMinimizedSnapshot {
    public let pid: pid_t
    public let targetSpaceID: UInt64
    internal let targetSpaceMinimizedWindows: [AXUIElement]
}

/// 支持一键批量还原指定应用所有最小化窗口的执行器协议
public protocol MinimizedWindowRestoring: AnyObject {
    /// 按下阶段只读预取目标应用当前已最小化的窗口句柄（无副作用），供抬起瞬间 0ms 同步展开
    func prefetchMinimizedWindows(pid: pid_t, shouldContinue: () -> Bool) -> [AXUIElement]
    func prefetchMinimizedWindows(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]

    /// 按下阶段只读预取优先级 4 目标：仅当其他桌面没有任何可见窗口、全部为最小化窗口时，返回 MRU 目标桌面的最小化窗口组
    func prefetchOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot?

    /// 立即批量还原目标应用的最小化窗口；若提供预取句柄则零发现延迟直发
    @discardableResult
    func restoreMinimizedWindows(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        shouldContinue: () -> Bool
    ) -> Bool

    /// 批量还原并返回应置于最顶层的原最前窗口（仅在多窗还原时返回，供动画结束后兜底校验）
    func restoreMinimizedWindowsReturningFront(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        shouldContinue: () -> Bool
    ) -> AXUIElement?

    /// 按桌面范围与单窗/全部策略还原最小化窗口，返回完整结果
    func restoreMinimizedWindowsDetailed(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult

    /// 优先级 4：只还原其他桌面中 MRU 目标桌面的全部最小化窗口（绝不触碰其余桌面的最小化窗口）
    func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        prefetched: PrefetchedOtherSpaceMinimizedSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult

    /// 动画结束后轻量校验：仅当无新点击、目标应用仍在前台且原最前窗口被其他窗口遮挡时，补发一次置顶
    func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        shouldContinue: () -> Bool
    )

    func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    )
}

public extension MinimizedWindowRestoring {
    func prefetchMinimizedWindows(pid: pid_t, shouldContinue: () -> Bool) -> [AXUIElement] {
        []
    }

    func prefetchMinimizedWindows(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement] {
        prefetchMinimizedWindows(pid: pid, shouldContinue: shouldContinue)
    }

    func prefetchOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot? {
        nil
    }

    @discardableResult
    func restoreMinimizedWindows(pid: pid_t, shouldContinue: () -> Bool) -> Bool {
        restoreMinimizedWindows(pid: pid, prefetchedWindows: nil, shouldContinue: shouldContinue)
    }

    @discardableResult
    func restoreMinimizedWindows(pid: pid_t) -> Bool {
        restoreMinimizedWindows(pid: pid, prefetchedWindows: nil, shouldContinue: { true })
    }

    func restoreMinimizedWindowsReturningFront(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        shouldContinue: () -> Bool
    ) -> AXUIElement? {
        _ = restoreMinimizedWindows(pid: pid, prefetchedWindows: prefetchedWindows, shouldContinue: shouldContinue)
        return nil
    }

    func restoreMinimizedWindowsDetailed(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        let front = restoreMinimizedWindowsReturningFront(
            pid: pid,
            prefetchedWindows: prefetchedWindows,
            shouldContinue: shouldContinue
        )
        return MinimizedRestoreResult(restoredAny: front != nil, expectedFrontWindow: front)
    }

    func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        prefetched: PrefetchedOtherSpaceMinimizedSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
    }

    func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        shouldContinue: () -> Bool
    ) {}

    func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) {
        confirmRestoredFrontWindowIfDrifted(
            pid: pid,
            expectedFrontWindow: expectedFrontWindow,
            shouldContinue: shouldContinue
        )
    }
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

/// 按下阶段只读预取的可最小化窗口快照（供抬起后跳过重复 AX 发现 IPC，降低最小化收起延迟）
public struct PrefetchedMinimizeSnapshot {
    public let pid: pid_t
    public let scope: MinimizeScope
    public let currentSpaceOnly: Bool
    internal let eligibleWindows: [AXUIElement]
    internal let hasFullScreenWindow: Bool
    internal let hasAlreadyMinimizedWindow: Bool
    internal let hasWindowOnOtherSpace: Bool
    internal let windowSpacesByID: [CGWindowID: UInt64]

    internal var isActionable: Bool {
        !eligibleWindows.isEmpty || hasFullScreenWindow || hasAlreadyMinimizedWindow
    }
}

/// 支持延迟 reopen 回弹检测与精确补救的执行器协议
public protocol BounceRecoverableAppFlipping: AppFlipping {
    func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot?

    func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot?

    func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt?

    func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt?

    /// 若在无新增鼠标点击的情况下目标窗口/应用因 Dock 延迟 reopen 被弹回，则补救收起一次
    @discardableResult
    func recoverIfBounced(receipt: FlipReceipt, shouldContinue: () -> Bool) -> Bool
}

public extension BounceRecoverableAppFlipping {
    func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        nil
    }

    func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        prefetchMinimizableWindows(pid: pid, scope: scope, shouldContinue: shouldContinue)
    }

    func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        flipWithReceipt(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            prefetchedMinimize: prefetchedMinimize,
            shouldContinue: shouldContinue
        )
    }

    func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        flipWithReceipt(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            currentSpaceOnly: false,
            prefetchedMinimize: nil,
            shouldContinue: shouldContinue
        )
    }

    func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool
    ) -> FlipReceipt? {
        flipWithReceipt(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            currentSpaceOnly: false,
            prefetchedMinimize: nil,
            shouldContinue: { true }
        )
    }

    @discardableResult
    func recoverIfBounced(receipt: FlipReceipt) -> Bool {
        recoverIfBounced(receipt: receipt, shouldContinue: { true })
    }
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

    // 预分配静态 CFArray，热路径零内存分配；将 Role 合并进同一批 IPC，命中 AXDockItem 时少 1 次 Mach IPC 往返
    private static let dockItemAttributeNames: CFArray = [
        kAXRoleAttribute as CFString,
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
    private let spaceResolver: SpaceWindowResolver
    private let minimizedRegistry: MinimizedWindowSpaceRegistry

    public init(
        spaceResolver: SpaceWindowResolver = .shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared
    ) {
        self.spaceResolver = spaceResolver
        self.minimizedRegistry = minimizedRegistry
    }

    public func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot? {
        inspectDockApp(at: point, resolveNonFrontmost: false, checkMinimizedOnCurrentSpace: false)
    }

    public func inspectDockApp(at point: CGPoint, resolveNonFrontmost: Bool) -> DockClickedAppSnapshot? {
        inspectDockApp(at: point, resolveNonFrontmost: resolveNonFrontmost, checkMinimizedOnCurrentSpace: false)
    }

    public func inspectDockApp(
        at point: CGPoint,
        resolveNonFrontmost: Bool,
        checkMinimizedOnCurrentSpace: Bool
    ) -> DockClickedAppSnapshot? {
        // 第 0 层极速剪枝：仅收起前台应用模式（不需要识别后台最小化应用）时，无前台或已隐藏直接零 IPC 返回
        let frontmost = NSWorkspace.shared.frontmostApplication
        let activeFrontmost: NSRunningApplication? = {
            guard let app = frontmost, !app.isTerminated, !app.isHidden else { return nil }
            return app
        }()
        if !resolveNonFrontmost, activeFrontmost == nil {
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

        AXUIElementSetMessagingTimeout(element, Self.dockMessagingTimeout)

        // 极速路径：绝大多数坐标命中直接就是 AXDockItem，单次批量 IPC 同时取得 Role/Subrole/Running/URL/Title（减少 1 次 Mach IPC）
        var itemAttrs = fetchDockItemAttributes(element)
        if itemAttrs.role != "AXDockItem" {
            guard let dockItem = resolveDockItemElement(from: element) else {
                return nil
            }
            AXUIElementSetMessagingTimeout(dockItem, Self.dockMessagingTimeout)
            itemAttrs = fetchDockItemAttributes(dockItem)
        }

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

        // 3. 优先 O(1) 与唯一的 frontmostApplication 比对（零进程遍历、零无谓磁盘 stat）
        if let frontApp = activeFrontmost,
           matchesApplication(frontApp, dockURL: itemURL, dockTitle: itemTitle) {
            // 4. 单次 WindowServer Z 序扫描：验证未被上层浮窗/菜单遮挡，且前台应用在当前桌面存在可见窗口
            let windowScan = scanOnScreenWindows(at: point, targetPID: frontApp.processIdentifier)
            if windowScan.isPointObscuredAboveDock {
                return nil
            }

            let spaceState = (!windowScan.hasVisibleWindowForTarget && checkMinimizedOnCurrentSpace)
                ? inspectMinimizedAndOtherSpaceState(
                    pid: frontApp.processIdentifier,
                    onScreenWindowIDs: windowScan.onScreenWindowIDsForTarget
                )
                : (hasMinimizedOnCurrentSpace: false, hasWindowOnOtherSpace: false)

            return DockClickedAppSnapshot(
                pid: frontApp.processIdentifier,
                isRunning: true,
                isFrontmost: true,
                isHidden: false,
                hasVisibleWindowOnCurrentSpace: windowScan.hasVisibleWindowForTarget,
                hasMinimizedWindowOnCurrentSpace: spaceState.hasMinimizedOnCurrentSpace,
                hasWindowOnOtherSpace: spaceState.hasWindowOnOtherSpace
            )
        }

        // 3b. 当开启「一键还原全部最小化窗口」或「仅操作当前桌面窗口」且点击了非前台运行中应用图标时，按需解析目标应用
        if resolveNonFrontmost,
           let matchedApp = findRunningApplication(dockURL: itemURL, dockTitle: itemTitle) {
            if matchedApp.isHidden {
                return DockClickedAppSnapshot(
                    pid: matchedApp.processIdentifier,
                    isRunning: true,
                    isFrontmost: false,
                    isHidden: true,
                    hasVisibleWindowOnCurrentSpace: false,
                    hasMinimizedWindowOnCurrentSpace: false,
                    hasWindowOnOtherSpace: false
                )
            }
            let windowScan = scanOnScreenWindows(at: point, targetPID: matchedApp.processIdentifier)
            if windowScan.isPointObscuredAboveDock {
                return nil
            }
            let spaceState = (!windowScan.hasVisibleWindowForTarget && checkMinimizedOnCurrentSpace)
                ? inspectMinimizedAndOtherSpaceState(
                    pid: matchedApp.processIdentifier,
                    onScreenWindowIDs: windowScan.onScreenWindowIDsForTarget
                )
                : (hasMinimizedOnCurrentSpace: false, hasWindowOnOtherSpace: false)
            return DockClickedAppSnapshot(
                pid: matchedApp.processIdentifier,
                isRunning: true,
                isFrontmost: false,
                isHidden: false,
                hasVisibleWindowOnCurrentSpace: windowScan.hasVisibleWindowForTarget,
                hasMinimizedWindowOnCurrentSpace: spaceState.hasMinimizedOnCurrentSpace,
                hasWindowOnOtherSpace: spaceState.hasWindowOnOtherSpace
            )
        }

        return DockClickedAppSnapshot(
            pid: 0,
            isRunning: true,
            isFrontmost: false,
            isHidden: false,
            hasVisibleWindowOnCurrentSpace: false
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
        for _ in 0..<2 {
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                return nil
            }
            current = parent as! AXUIElement
            AXUIElementSetMessagingTimeout(current, Self.dockMessagingTimeout)
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleRef) == .success,
               let role = roleRef as? String,
               role == "AXDockItem" {
                return current
            }
        }
        return nil
    }

    private struct DockItemAttributes {
        let role: String?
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
           values.count == 5 {
            return DockItemAttributes(
                role: values[0] as? String,
                subrole: values[1] as? String,
                isRunning: (values[2] as? NSNumber)?.boolValue,
                url: extractURL(from: values[3]),
                title: values[4] as? String
            )
        }

        // 批量查询失败时安全回退为逐项查询
        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(dockItem, kAXRoleAttribute as CFString, &roleRef) == .success)
            ? (roleRef as? String)
            : nil
        guard role == "AXDockItem" else {
            return DockItemAttributes(role: role, subrole: nil, isRunning: nil, url: nil, title: nil)
        }

        var subroleRef: CFTypeRef?
        let subrole = (AXUIElementCopyAttributeValue(dockItem, kAXSubroleAttribute as CFString, &subroleRef) == .success)
            ? (subroleRef as? String)
            : nil
        guard subrole == "AXApplicationDockItem" else {
            return DockItemAttributes(role: role, subrole: subrole, isRunning: nil, url: nil, title: nil)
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

        return DockItemAttributes(role: role, subrole: subrole, isRunning: isRunning, url: url, title: title)
    }

    // MARK: - Frontmost Direct Matching (O(1))

    private func findRunningApplication(dockURL: URL?, dockTitle: String?) -> NSRunningApplication? {
        let candidates = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy != .prohibited
        }

        // 极速路径 1：纯内存 bundleURL 比对（零磁盘 IO）
        if let itemURL = dockURL {
            let itemPath = itemURL.path
            let standardizedItemURL = itemURL.standardizedFileURL
            for app in candidates {
                if let appURL = app.bundleURL,
                   (appURL == itemURL || appURL.path == itemPath || appURL.standardizedFileURL == standardizedItemURL) {
                    return app
                }
            }

            // 极速路径 2：带内存缓存的 Bundle Identifier 比对
            if let itemBundleID = cachedBundleIdentifier(for: itemURL) {
                for app in candidates {
                    if let appBundleID = app.bundleIdentifier, appBundleID == itemBundleID {
                        return app
                    }
                }
            }
        }

        // 兜底路径：本地化名称匹配
        if let title = dockTitle, !title.isEmpty {
            for app in candidates {
                if app.localizedName == title {
                    return app
                }
            }
        }

        return nil
    }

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
        let onScreenWindowIDsForTarget: Set<CGWindowID>
    }

    private func inspectMinimizedAndOtherSpaceState(
        pid: pid_t,
        onScreenWindowIDs: Set<CGWindowID>
    ) -> (hasMinimizedOnCurrentSpace: Bool, hasWindowOnOtherSpace: Bool) {
        let scan = spaceResolver.scanWindowServerSpaces(
            for: pid,
            precomputedOnScreenIDs: onScreenWindowIDs
        )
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

    private func scanOnScreenWindows(at point: CGPoint, targetPID: pid_t) -> WindowScanResult {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return WindowScanResult(
                isPointObscuredAboveDock: false,
                hasVisibleWindowForTarget: false,
                onScreenWindowIDsForTarget: []
            )
        }

        os_unfair_lock_lock(&lock)
        let dockPID = cachedDockPID
        os_unfair_lock_unlock(&lock)

        var onScreenTargetIDs = Set<CGWindowID>()

        // CGWindowListCopyWindowInfo 严格按从前到后 Z 序排列：
        // 先遍历所有 layer > 20 浮层，进入 layer == 0 后一旦命中目标应用可见窗口即可立刻提前结束循环
        for info in infoList {
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true
            guard isOnscreen else { continue }

            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            if layer < 0 {
                break
            }
            if layer > Self.dockWindowLayer {
                let ownerPID = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
                if ownerPID == dockPID { continue }

                let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }

                if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                   let bounds = CGRect(dictionaryRepresentation: boundsDict),
                   bounds.contains(point) {
                    return WindowScanResult(
                        isPointObscuredAboveDock: true,
                        hasVisibleWindowForTarget: false,
                        onScreenWindowIDsForTarget: []
                    )
                }
                continue
            }

            if layer == 0 {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                      ownerPID == targetPID else {
                    continue
                }
                if let wid = info[kCGWindowNumber as String] as? UInt32, wid != 0 {
                    onScreenTargetIDs.insert(wid)
                }
                let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }

                if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                   let bounds = CGRect(dictionaryRepresentation: boundsDict),
                   bounds.width >= Self.minimumVisibleWindowDimension,
                   bounds.height >= Self.minimumVisibleWindowDimension {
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

/// 原生应用隐藏与最小化执行器（批量 AX 属性拉取 + 安全回退 + 菜单栏 ⌘M/⌥⌘M 兜底 + 批量还原最小化 + 本进程主线程直调 + 回弹修正）
public final class SystemAppFlipper: BounceRecoverableAppFlipping, MinimizedWindowRestoring {
    /// 识别菜单项快捷键对应的最小化动作（用于自定义标题栏等非原生窗口的 AXMenuBar 兜底）
    public enum MenuMinimizeShortcutKind: Equatable, Sendable {
        /// ⌘M（最小化当前窗口）
        case single
        /// ⌥⌘M（最小化全部窗口）
        case all
    }

    private static let windowEligibilityAttributeNames: CFArray = [
        kAXMinimizedAttribute as CFString,
        kAXRoleAttribute as CFString,
        "AXFullScreen" as CFString
    ] as CFArray

    private static let appActionTimeout: Float = 0.45
    private static let windowActionTimeout: Float = 0.40
    /// 多窗批量收起/展开时的单窗 AX 超时（400ms：兼容 8+ 窗首窗唤醒的 ~320ms 抖动，同时配合动态总预算与连续 2 次超时熔断防止卡死阻塞）
    private static let batchWindowActionTimeout: Float = 0.40
    private static let maxConsecutiveBatchTimeouts: Int = 2
    private static let menuBarActionTimeout: Float = 0.25

    private static func batchBudgetNanoseconds(for windowCount: Int) -> UInt64 {
        let seconds = min(3.5, max(1.2, Double(windowCount) * 0.25))
        return UInt64(seconds * 1_000_000_000.0)
    }

    private var orderLock = os_unfair_lock_s()
    /// 按 PID 记录最近一次由 DockFlip 最小化前的窗口从前到后（front-to-back）顺序，供一键还原时精确恢复层级
    private var lastMinimizedFrontToBackByPID: [pid_t: [AXUIElement]] = [:]
    private let spaceResolver: SpaceWindowResolver
    private let minimizedRegistry: MinimizedWindowSpaceRegistry

    public init(
        spaceResolver: SpaceWindowResolver = .shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared
    ) {
        self.spaceResolver = spaceResolver
        self.minimizedRegistry = minimizedRegistry
    }

    /// 纯逻辑合并新最小化窗口与既有记录：将新最小化的窗口置于最前并去重，保留其余仍最小化窗口的相对层级
    public static func mergedMinimizedOrder<Window>(
        newlyMinimizedFrontToBack: [Window],
        existingFrontToBack: [Window],
        equals: (Window, Window) -> Bool
    ) -> [Window] {
        guard !newlyMinimizedFrontToBack.isEmpty else { return existingFrontToBack }
        guard !existingFrontToBack.isEmpty else { return newlyMinimizedFrontToBack }

        var merged = newlyMinimizedFrontToBack
        merged.reserveCapacity(newlyMinimizedFrontToBack.count + existingFrontToBack.count)
        for existing in existingFrontToBack {
            if !merged.contains(where: { equals($0, existing) }) {
                merged.append(existing)
            }
        }
        return merged
    }

    /// 纯逻辑窗口层级排序：优先遵循最小化前记录的 front-to-back 顺序，未命中记录的其余最小化窗口按当前顺序附后
    public static func orderedWindowsForRestore<Window>(
        currentMinimized: [Window],
        recordedFrontToBack: [Window],
        equals: (Window, Window) -> Bool
    ) -> [Window] {
        guard currentMinimized.count > 1, !recordedFrontToBack.isEmpty else {
            return currentMinimized
        }

        var ordered: [Window] = []
        ordered.reserveCapacity(currentMinimized.count)
        var consumedIndices = Set<Int>()

        for recorded in recordedFrontToBack {
            if let idx = currentMinimized.indices.first(where: { !consumedIndices.contains($0) && equals(currentMinimized[$0], recorded) }) {
                ordered.append(currentMinimized[idx])
                consumedIndices.insert(idx)
            }
        }

        for idx in currentMinimized.indices where !consumedIndices.contains(idx) {
            ordered.append(currentMinimized[idx])
        }

        return ordered
    }

    /// 纯逻辑判定 AXMenuItem 的 CmdChar + CmdModifiers 是否匹配标准最小化菜单项（语言无关）
    ///
    /// macOS Accessibility 规范中 `AXMenuItemCmdModifiers` 位定义：
    /// - 0：仅 Command（⌘）
    /// - 1：Shift（⇧）
    /// - 2：Option（⌥）
    /// - 4：Control（⌃）
    /// - 8：无 Command
    public static func classifyMinimizeMenuShortcut(
        cmdChar: String?,
        cmdModifiers: Int?
    ) -> MenuMinimizeShortcutKind? {
        guard let char = cmdChar?.trimmingCharacters(in: .whitespacesAndNewlines),
              char.caseInsensitiveCompare("M") == .orderedSame else {
            return nil
        }
        let mods = cmdModifiers ?? 0
        switch mods {
        case 0:
            return .single
        case 2:
            return .all
        default:
            return nil
        }
    }

    @discardableResult
    public func flip(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool
    ) -> Bool {
        flip(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            currentSpaceOnly: false
        )
    }

    @discardableResult
    public func flip(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool
    ) -> Bool {
        flipWithReceipt(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            currentSpaceOnly: currentSpaceOnly,
            prefetchedMinimize: nil,
            shouldContinue: { true }
        ) != nil
    }

    public func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        prefetchMinimizableWindows(pid: pid, scope: scope, currentSpaceOnly: false, shouldContinue: shouldContinue)
    }

    public func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        guard shouldContinue() else { return nil }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return nil
        }
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              !app.isHidden else {
            return nil
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, Self.appActionTimeout)

        let discovery = discoverMinimizableWindows(
            for: axApp,
            pid: pid,
            scope: scope,
            currentSpaceOnly: currentSpaceOnly,
            shouldContinue: shouldContinue
        )
        guard shouldContinue() else { return nil }

        let snapshot = PrefetchedMinimizeSnapshot(
            pid: pid,
            scope: scope,
            currentSpaceOnly: currentSpaceOnly,
            eligibleWindows: discovery.eligibleWindows,
            hasFullScreenWindow: discovery.hasFullScreenWindow,
            hasAlreadyMinimizedWindow: discovery.hasAlreadyMinimizedWindow,
            hasWindowOnOtherSpace: discovery.hasWindowOnOtherSpace,
            windowSpacesByID: discovery.windowSpacesByID
        )
        return snapshot.isActionable ? snapshot : nil
    }

    public func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        flipWithReceipt(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            currentSpaceOnly: false,
            prefetchedMinimize: prefetchedMinimize,
            shouldContinue: shouldContinue
        )
    }

    public func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        guard shouldContinue() else { return nil }

        // 操作本应用自身时禁止在后台线程调用进程内 AXUIElement（会触发 AppKit 主线程断言崩溃），
        // 统一切换至主线程使用原生 NSApplication / NSWindow 接口安全执行
        if pid == ProcessInfo.processInfo.processIdentifier {
            return flipSelf(
                action: action,
                minimizeScope: minimizeScope,
                fallbackToHide: fallbackToHide,
                currentSpaceOnly: currentSpaceOnly,
                shouldContinue: shouldContinue
            )
        }

        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return nil
        }

        switch action {
        case .hide:
            guard shouldContinue(), hideApplication(app) else { return nil }
            return FlipReceipt(pid: pid, appliedAction: .hide)
        case .minimize:
            let reusablePrefetch: PrefetchedMinimizeSnapshot? = {
                guard let pref = prefetchedMinimize,
                      pref.pid == pid,
                      pref.scope == minimizeScope,
                      pref.currentSpaceOnly == currentSpaceOnly,
                      pref.isActionable else {
                    return nil
                }
                return pref
            }()
            let outcome = minimizeWindows(
                pid: pid,
                scope: minimizeScope,
                currentSpaceOnly: currentSpaceOnly,
                prefetched: reusablePrefetch,
                shouldContinue: shouldContinue
            )
            if outcome.succeeded {
                return FlipReceipt(pid: pid, appliedAction: .minimize, minimizedAXWindows: outcome.minimizedWindows)
            }
            // 若目标窗口其实已在最小化状态（例如快速连点命中动画过渡期）或当前仅限本桌面且其他桌面存在窗口，绝不降级成跨桌面隐藏
            if outcome.allowFallbackToHide, fallbackToHide, shouldContinue(), hideApplication(app) {
                return FlipReceipt(pid: pid, appliedAction: .hide)
            }
            return nil
        }
    }

    @discardableResult
    public func recoverIfBounced(receipt: FlipReceipt, shouldContinue: () -> Bool) -> Bool {
        guard shouldContinue() else { return false }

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
            guard shouldContinue() else { return false }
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
            for window in receipt.minimizedAXWindows.reversed() {
                guard shouldContinue() else { return recovered }
                AXUIElementSetMessagingTimeout(window, 0.25)
                var minimizedRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
                   let isMinimized = (minimizedRef as? NSNumber)?.boolValue,
                   !isMinimized {
                    guard shouldContinue() else { return recovered }
                    if minimizeWindow(window) {
                        recovered = true
                    }
                }
            }
            return recovered
        }
    }

    public func prefetchMinimizedWindows(pid: pid_t, shouldContinue: () -> Bool) -> [AXUIElement] {
        prefetchMinimizedWindows(pid: pid, currentSpaceOnly: false, shouldContinue: shouldContinue)
    }

    public func prefetchMinimizedWindows(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement] {
        guard shouldContinue() else { return [] }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return []
        }
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              !app.isHidden else {
            return []
        }
        return discoverMinimizedWindows(
            pid: pid,
            currentSpaceOnly: currentSpaceOnly,
            shouldContinue: shouldContinue
        )
    }

    public func prefetchOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot? {
        guard shouldContinue() else { return nil }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return nil
        }
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              !app.isHidden else {
            return nil
        }
        return discoverOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: shouldContinue)
    }

    public func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        prefetched: PrefetchedOtherSpaceMinimizedSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        guard shouldContinue() else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              !app.isHidden else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        let snapshot: PrefetchedOtherSpaceMinimizedSnapshot?
        if let pref = prefetched, pref.pid == pid {
            snapshot = pref
        } else {
            snapshot = discoverOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: shouldContinue)
        }
        guard let resolved = snapshot, !resolved.targetSpaceMinimizedWindows.isEmpty else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        let targetSpaceSet: Set<UInt64> = [resolved.targetSpaceID]
        let recordedFrontToBack = minimizedRegistry.recordedElements(for: pid, in: targetSpaceSet)
        let orderedFrontToBack = Self.orderedWindowsForRestore(
            currentMinimized: resolved.targetSpaceMinimizedWindows,
            recordedFrontToBack: recordedFrontToBack,
            equals: { CFEqual($0, $1) }
        )

        let perWindowTimeout = (orderedFrontToBack.count > 1) ? Self.batchWindowActionTimeout : Self.windowActionTimeout
        let batchStartNs = DispatchTime.now().uptimeNanoseconds
        let maxBudgetNs = Self.batchBudgetNanoseconds(for: orderedFrontToBack.count)
        var restoredElements: [AXUIElement] = []
        restoredElements.reserveCapacity(orderedFrontToBack.count)
        var restoredWindowIDs = Set<CGWindowID>()
        var consecutiveTimeouts = 0
        var abortedOrTimedOut = false

        for window in orderedFrontToBack.reversed() {
            guard shouldContinue() else {
                abortedOrTimedOut = true
                break
            }
            if orderedFrontToBack.count > 1,
               (DispatchTime.now().uptimeNanoseconds - batchStartNs) >= maxBudgetNs {
                abortedOrTimedOut = true
                break
            }
            AXUIElementSetMessagingTimeout(window, perWindowTimeout)
            let err = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            if err == .success {
                restoredElements.append(window)
                if let wid = spaceResolver.windowID(for: window) {
                    restoredWindowIDs.insert(wid)
                }
                consecutiveTimeouts = 0
            } else if err == .cannotComplete {
                consecutiveTimeouts += 1
                abortedOrTimedOut = true
                if consecutiveTimeouts >= Self.maxConsecutiveBatchTimeouts {
                    break
                }
            } else {
                consecutiveTimeouts = 0
            }
        }

        if !restoredElements.isEmpty {
            minimizedRegistry.removeRestored(
                pid: pid,
                windowIDs: restoredWindowIDs,
                elements: restoredElements,
                in: targetSpaceSet
            )
        }

        let expectedFront = (!abortedOrTimedOut && orderedFrontToBack.count > 1) ? orderedFrontToBack.first : nil
        return MinimizedRestoreResult(restoredAny: !restoredElements.isEmpty, expectedFrontWindow: expectedFront)
    }

    private func discoverOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, Self.appActionTimeout)

        var windowsRef: CFTypeRef?
        var listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        var candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []

        if candidates.isEmpty && listErr == .cannotComplete {
            usleep(35_000)
            guard shouldContinue() else { return nil }
            windowsRef = nil
            listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
            candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []
        }

        guard !candidates.isEmpty else { return nil }

        let activeSpaces = spaceResolver.activeSpaceIDs()
        var minimizedEntries: [(window: AXUIElement, spaceID: UInt64?)] = []
        minimizedEntries.reserveCapacity(candidates.count)

        for window in candidates {
            guard shouldContinue() else { return nil }
            let status = inspectWindowEligibility(window)
            if !status.isMinimized {
                // 优先级 3 守卫：只要其他桌面存在任意一个真实可见/全屏窗口，立刻放弃并返回 nil，
                // 完全交由 macOS 原生 Dock 跳去 MRU 可见窗口所在桌面，绝不连带展开最小化窗口。
                if status.isEligible || status.isFullScreen {
                    let wid = spaceResolver.windowID(for: window)
                    let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
                    if !winSpaces.isEmpty {
                        return nil
                    }
                }
                continue
            }

            let wid = spaceResolver.windowID(for: window)
            let recordedSpace = minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window)
            let skyLightSpace = wid.flatMap { spaceResolver.spaces(for: $0).sorted().first }
            let resolvedSpace = recordedSpace ?? skyLightSpace

            // 防御性过滤：优先级 4 只处理非当前活跃桌面上的最小化窗口
            if let sid = resolvedSpace, activeSpaces.contains(sid) {
                continue
            }
            minimizedEntries.append((window: window, spaceID: resolvedSpace))
        }

        guard !minimizedEntries.isEmpty else { return nil }

        let timestamps = minimizedRegistry.lastMinimizedTimestamps(for: pid)
        guard let targetSpaceID = SpaceWindowResolver.selectMRUMinimizedSpace(
            minimizedWindowSpacesInOrder: minimizedEntries.map(\.spaceID),
            lastMinimizedTimestampBySpace: timestamps
        ) else {
            return nil
        }

        let targetWindows = minimizedEntries
            .filter { $0.spaceID == targetSpaceID }
            .map(\.window)
        guard !targetWindows.isEmpty else { return nil }

        return PrefetchedOtherSpaceMinimizedSnapshot(
            pid: pid,
            targetSpaceID: targetSpaceID,
            targetSpaceMinimizedWindows: targetWindows
        )
    }

    @discardableResult
    public func restoreMinimizedWindows(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        shouldContinue: () -> Bool
    ) -> Bool {
        restoreMinimizedWindowsDetailed(
            pid: pid,
            prefetchedWindows: prefetchedWindows,
            restoreAll: true,
            currentSpaceOnly: false,
            shouldContinue: shouldContinue
        ).restoredAny
    }

    public func restoreMinimizedWindowsReturningFront(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        shouldContinue: () -> Bool
    ) -> AXUIElement? {
        let result = restoreMinimizedWindowsDetailed(
            pid: pid,
            prefetchedWindows: prefetchedWindows,
            restoreAll: true,
            currentSpaceOnly: false,
            shouldContinue: shouldContinue
        )
        return result.restoredAny ? result.expectedFrontWindow : nil
    }

    public func restoreMinimizedWindowsDetailed(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        guard shouldContinue() else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        if pid == ProcessInfo.processInfo.processIdentifier {
            let restored = restoreSelfMinimizedWindows(
                restoreAll: restoreAll,
                currentSpaceOnly: currentSpaceOnly,
                shouldContinue: shouldContinue
            )
            return MinimizedRestoreResult(restoredAny: restored, expectedFrontWindow: nil)
        }

        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              !app.isHidden else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        let activeSpaces = currentSpaceOnly ? spaceResolver.activeSpaceIDs() : Set<UInt64>()
        let rawMinimizedWindows: [AXUIElement]
        if let prefetched = prefetchedWindows {
            rawMinimizedWindows = prefetched
        } else {
            rawMinimizedWindows = discoverMinimizedWindows(
                pid: pid,
                currentSpaceOnly: currentSpaceOnly,
                shouldContinue: shouldContinue
            )
        }

        guard !rawMinimizedWindows.isEmpty else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        let recordedFrontToBack: [AXUIElement]
        if currentSpaceOnly, !activeSpaces.isEmpty {
            let spaceRecorded = minimizedRegistry.recordedElements(for: pid, in: activeSpaces)
            recordedFrontToBack = spaceRecorded.isEmpty ? peekRecordedMinimizedOrder(for: pid) : spaceRecorded
        } else {
            recordedFrontToBack = peekRecordedMinimizedOrder(for: pid)
        }

        let orderedFrontToBack = Self.orderedWindowsForRestore(
            currentMinimized: rawMinimizedWindows,
            recordedFrontToBack: recordedFrontToBack,
            equals: { CFEqual($0, $1) }
        )

        let targetFrontToBack: [AXUIElement] = restoreAll
            ? orderedFrontToBack
            : (orderedFrontToBack.first.map { [$0] } ?? [])
        guard !targetFrontToBack.isEmpty else {
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }

        // 按从后向前的顺序无延迟直发取消最小化（每窗 < 0.2ms），使所有窗口在同一帧按原层级同步展开；
        // 注意：绝不在多窗动画刚启动的 0ms 抢先调用 AXRaise/AXMain（否则会与其余窗口的展开完成态竞态导致层级错乱），
        // 仅在动画全部落定后按需做一次轻量防漂移校验。
        let perWindowTimeout = (targetFrontToBack.count > 1) ? Self.batchWindowActionTimeout : Self.windowActionTimeout
        let batchStartNs = DispatchTime.now().uptimeNanoseconds
        let maxBudgetNs = Self.batchBudgetNanoseconds(for: targetFrontToBack.count)
        var restoredElements: [AXUIElement] = []
        restoredElements.reserveCapacity(targetFrontToBack.count)
        var restoredWindowIDs = Set<CGWindowID>()
        var consecutiveTimeouts = 0
        var abortedOrTimedOut = false

        for window in targetFrontToBack.reversed() {
            guard shouldContinue() else {
                abortedOrTimedOut = true
                break
            }
            if targetFrontToBack.count > 1,
               (DispatchTime.now().uptimeNanoseconds - batchStartNs) >= maxBudgetNs {
                abortedOrTimedOut = true
                break
            }
            AXUIElementSetMessagingTimeout(window, perWindowTimeout)
            let err = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            if err == .success {
                restoredElements.append(window)
                if let wid = spaceResolver.windowID(for: window) {
                    restoredWindowIDs.insert(wid)
                }
                consecutiveTimeouts = 0
            } else if err == .cannotComplete {
                consecutiveTimeouts += 1
                abortedOrTimedOut = true
                if consecutiveTimeouts >= Self.maxConsecutiveBatchTimeouts {
                    break
                }
            } else {
                consecutiveTimeouts = 0
            }
        }

        // 仅当在当前桌面模式下阻断了系统 Dock 原生点击时，由 DockFlip 负责把当前桌面目标顶窗温和聚焦到前台，
        // 绝不触发跨桌面 auto-swoosh。
        if !restoredElements.isEmpty, currentSpaceOnly, let frontWindow = targetFrontToBack.first {
            let frontWID = spaceResolver.windowID(for: frontWindow)
            _ = spaceResolver.focusWindowOnCurrentSpace(
                pid: pid,
                window: frontWindow,
                windowID: frontWID,
                raiseWindow: targetFrontToBack.count == 1
            )
        }

        // 清理已还原窗口的按桌面登记记录（绝不影响其他桌面的最小化窗口层级记录）
        if !restoredElements.isEmpty {
            minimizedRegistry.removeRestored(
                pid: pid,
                windowIDs: restoredWindowIDs,
                elements: restoredElements,
                in: currentSpaceOnly && !activeSpaces.isEmpty ? activeSpaces : nil
            )
        }

        // 仅当全部目标窗口顺利下发且未触发超时/中断时才清理旧 PID 级缓存
        if !abortedOrTimedOut && restoredElements.count == orderedFrontToBack.count && !currentSpaceOnly {
            clearRecordedMinimizedOrder(for: pid)
        }

        let expectedFront = (!abortedOrTimedOut && targetFrontToBack.count > 1) ? targetFrontToBack.first : nil
        return MinimizedRestoreResult(restoredAny: !restoredElements.isEmpty, expectedFrontWindow: expectedFront)
    }

    public func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        shouldContinue: () -> Bool
    ) {
        confirmRestoredFrontWindowIfDrifted(
            pid: pid,
            expectedFrontWindow: expectedFrontWindow,
            currentSpaceOnly: false,
            shouldContinue: shouldContinue
        )
    }

    public func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) {
        guard shouldContinue() else { return }
        guard pid != ProcessInfo.processInfo.processIdentifier else { return }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier == pid,
              !frontmost.isTerminated,
              !frontmost.isHidden else {
            return
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)

        let activeSpaces = currentSpaceOnly ? spaceResolver.activeSpaceIDs() : Set<UInt64>()
        let onScreenIDs = currentSpaceOnly ? spaceResolver.onScreenWindowIDs(for: pid) : Set<CGWindowID>()

        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let currentWindows = windowsRef as? [AXUIElement] {
            let currentTop: AXUIElement?
            if currentSpaceOnly {
                currentTop = currentWindows.first { win in
                    let wid = spaceResolver.windowID(for: win)
                    let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
                    return SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
                        windowID: wid,
                        onScreenWindowIDs: onScreenIDs,
                        windowSpaces: winSpaces,
                        activeSpaces: activeSpaces
                    )
                }
            } else {
                currentTop = currentWindows.first
            }

            if let top = currentTop, CFEqual(top, expectedFrontWindow) {
                return
            }
        }

        guard shouldContinue() else { return }
        AXUIElementSetMessagingTimeout(expectedFrontWindow, 0.25)
        var minimizedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(expectedFrontWindow, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
           let isMinimized = (minimizedRef as? NSNumber)?.boolValue,
           isMinimized {
            return
        }

        if currentSpaceOnly {
            let wid = spaceResolver.windowID(for: expectedFrontWindow)
            let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
            guard SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
                windowID: wid,
                onScreenWindowIDs: onScreenIDs,
                windowSpaces: winSpaces,
                activeSpaces: activeSpaces
            ) else {
                return
            }
            guard shouldContinue() else { return }
            _ = spaceResolver.focusWindowOnCurrentSpace(
                pid: pid,
                window: expectedFrontWindow,
                windowID: wid,
                raiseWindow: true
            )
            return
        }

        guard shouldContinue() else { return }
        _ = AXUIElementSetAttributeValue(expectedFrontWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(expectedFrontWindow, kAXRaiseAction as CFString)
    }

    private func recordMinimizedOrder(_ frontToBackWindows: [AXUIElement], for pid: pid_t) {
        guard pid > 0, !frontToBackWindows.isEmpty else { return }
        os_unfair_lock_lock(&orderLock)
        if lastMinimizedFrontToBackByPID.count >= 32, lastMinimizedFrontToBackByPID[pid] == nil {
            lastMinimizedFrontToBackByPID.removeAll(keepingCapacity: true)
        }
        let existing = lastMinimizedFrontToBackByPID[pid] ?? []
        lastMinimizedFrontToBackByPID[pid] = Self.mergedMinimizedOrder(
            newlyMinimizedFrontToBack: frontToBackWindows,
            existingFrontToBack: existing,
            equals: { CFEqual($0, $1) }
        )
        os_unfair_lock_unlock(&orderLock)
    }

    private func peekRecordedMinimizedOrder(for pid: pid_t) -> [AXUIElement] {
        guard pid > 0 else { return [] }
        os_unfair_lock_lock(&orderLock)
        let recorded = lastMinimizedFrontToBackByPID[pid] ?? []
        os_unfair_lock_unlock(&orderLock)
        return recorded
    }

    private func clearRecordedMinimizedOrder(for pid: pid_t) {
        guard pid > 0 else { return }
        os_unfair_lock_lock(&orderLock)
        lastMinimizedFrontToBackByPID.removeValue(forKey: pid)
        os_unfair_lock_unlock(&orderLock)
    }

    private func discoverMinimizedWindows(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, Self.appActionTimeout)

        var windowsRef: CFTypeRef?
        var listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        var candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []

        if candidates.isEmpty && listErr == .cannotComplete {
            usleep(35_000)
            guard shouldContinue() else { return [] }
            windowsRef = nil
            listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
            candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []
        }

        guard !candidates.isEmpty else { return [] }

        let spaceScan: WindowServerSpaceScan? = currentSpaceOnly
            ? spaceResolver.scanWindowServerSpaces(for: pid)
            : nil

        var minimizedWindows: [AXUIElement] = []
        minimizedWindows.reserveCapacity(candidates.count)
        for window in candidates {
            guard shouldContinue() else { return [] }
            guard isWindowMinimized(window) else { continue }
            if let scan = spaceScan, !scan.activeSpaceIDs.isEmpty {
                let wid = spaceResolver.windowID(for: window)
                let recordedSpace = minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window)
                let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
                guard SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                    windowSpaces: winSpaces,
                    activeSpaces: scan.activeSpaceIDs,
                    recordedSpace: recordedSpace,
                    hasWindowOnOtherSpace: scan.hasWindowOnOtherSpace
                ) else {
                    continue
                }
            }
            minimizedWindows.append(window)
        }
        return minimizedWindows
    }

    private func restoreSelfMinimizedWindows(
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> Bool {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let activeSpaces = currentSpaceOnly ? spaceResolver.activeSpaceIDs() : Set<UInt64>()
        func performOnMain() -> Bool {
            guard shouldContinue(), let nsApp = NSApp else { return false }
            let minimized = nsApp.windows.filter { window in
                guard window.isMiniaturized && window.level == .normal else { return false }
                if currentSpaceOnly {
                    if window.isOnActiveSpace { return true }
                    let wid = CGWindowID(window.windowNumber)
                    if wid != 0,
                       let recorded = minimizedRegistry.recordedSpaceID(for: selfPID, windowID: wid),
                       activeSpaces.contains(recorded) {
                        return true
                    }
                    return false
                }
                return true
            }
            guard !minimized.isEmpty else { return false }
            let targets = restoreAll ? minimized : [minimized[0]]
            var restoredIDs = Set<CGWindowID>()
            for window in targets {
                window.deminiaturize(nil)
                let wid = CGWindowID(window.windowNumber)
                if wid != 0 {
                    restoredIDs.insert(wid)
                }
            }
            if !restoredIDs.isEmpty {
                minimizedRegistry.removeRestored(
                    pid: selfPID,
                    windowIDs: restoredIDs,
                    in: currentSpaceOnly && !activeSpaces.isEmpty ? activeSpaces : nil
                )
            }
            nsApp.activate(ignoringOtherApps: true)
            return true
        }

        if Thread.isMainThread {
            return performOnMain()
        } else {
            return DispatchQueue.main.sync { performOnMain() }
        }
    }

    private func isWindowMinimized(_ window: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(window, Self.windowActionTimeout)

        // 单属性极速判定：先仅查 kAXMinimizedAttribute（跳过无关的 AXFullScreen），仅命中最小化时校验 Role
        var minimizedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
              let isMinimized = (minimizedRef as? NSNumber)?.boolValue,
              isMinimized else {
            return false
        }

        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role != (kAXWindowRole as String) {
            return false
        }
        return true
    }

    private func flipSelf(
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let primarySpaceID = currentSpaceOnly ? spaceResolver.primaryActiveSpaceID() : nil
        func performOnMain() -> FlipReceipt? {
            guard shouldContinue(), let nsApp = NSApp else { return nil }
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
                        && (!currentSpaceOnly || window.isOnActiveSpace)
                }
                let targets: [NSWindow]
                switch minimizeScope {
                case .frontWindowOnly:
                    targets = eligible.first.map { [$0] } ?? []
                case .allWindows:
                    targets = eligible
                }
                if !targets.isEmpty {
                    let frontToBackIDs = targets.compactMap { window -> CGWindowID? in
                        let wid = CGWindowID(window.windowNumber)
                        return wid != 0 ? wid : nil
                    }
                    // 从后向前最小化，保证原最前窗口最后收起并留在 macOS 最小化栈顶
                    for window in targets.reversed() {
                        window.miniaturize(nil)
                    }
                    if let spaceID = primarySpaceID, !frontToBackIDs.isEmpty {
                        minimizedRegistry.recordMinimizedWindowIDs(
                            pid: selfPID,
                            spaceID: spaceID,
                            frontToBackWindowIDs: frontToBackIDs
                        )
                    }
                    return FlipReceipt(pid: selfPID, appliedAction: .minimize)
                }
                let hasAlreadyMinimized = nsApp.windows.contains {
                    $0.isMiniaturized && $0.level == .normal && (!currentSpaceOnly || $0.isOnActiveSpace)
                }
                let hasWindowOnOtherSpace = currentSpaceOnly && nsApp.windows.contains {
                    $0.isVisible && !$0.isMiniaturized && $0.level == .normal && !$0.isOnActiveSpace
                }
                if !hasAlreadyMinimized, !hasWindowOnOtherSpace, fallbackToHide {
                    nsApp.hide(nil)
                    return FlipReceipt(pid: selfPID, appliedAction: .hide)
                }
                return nil
            }
        }

        if Thread.isMainThread {
            return performOnMain()
        } else {
            return DispatchQueue.main.sync { performOnMain() }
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

    private struct MinimizeOutcome {
        let succeeded: Bool
        let minimizedWindows: [AXUIElement]
        let allowFallbackToHide: Bool
    }

    private struct WindowDiscoveryResult {
        let eligibleWindows: [AXUIElement]
        let hasFullScreenWindow: Bool
        let hasAlreadyMinimizedWindow: Bool
        let hasWindowOnOtherSpace: Bool
        let windowSpacesByID: [CGWindowID: UInt64]
        let axTimedOut: Bool
    }

    private func minimizeWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        prefetched: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizeOutcome {
        guard shouldContinue() else {
            return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, Self.appActionTimeout)

        let discovery: WindowDiscoveryResult
        if let pref = prefetched {
            discovery = WindowDiscoveryResult(
                eligibleWindows: pref.eligibleWindows,
                hasFullScreenWindow: pref.hasFullScreenWindow,
                hasAlreadyMinimizedWindow: pref.hasAlreadyMinimizedWindow,
                hasWindowOnOtherSpace: pref.hasWindowOnOtherSpace,
                windowSpacesByID: pref.windowSpacesByID,
                axTimedOut: false
            )
        } else {
            discovery = discoverMinimizableWindows(
                for: axApp,
                pid: pid,
                scope: scope,
                currentSpaceOnly: currentSpaceOnly,
                shouldContinue: shouldContinue
            )
        }
        guard shouldContinue() else {
            return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }

        let targetWindows: [AXUIElement]
        switch scope {
        case .frontWindowOnly:
            targetWindows = discovery.eligibleWindows.first.map { [$0] } ?? []
        case .allWindows:
            targetWindows = discovery.eligibleWindows
        }

        guard shouldContinue() else {
            return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }

        // 在最小化之前先缓存每个目标窗口的 CGWindowID 与 Space ID（防止部分应用最小化后丢失 Space 归属）
        let fallbackSpaceID = spaceResolver.primaryActiveSpaceID()
        let activeSpaces = spaceResolver.activeSpaceIDs()
        var preMinimizeWindowInfo: [(window: AXUIElement, wid: CGWindowID?, spaceID: UInt64?)] = []
        preMinimizeWindowInfo.reserveCapacity(targetWindows.count)
        for window in targetWindows {
            let wid = spaceResolver.windowID(for: window)
            let knownSpace: UInt64?
            if let wid = wid, let cached = discovery.windowSpacesByID[wid] {
                knownSpace = cached
            } else if let wid = wid {
                let winSpaces = spaceResolver.spaces(for: wid)
                knownSpace = winSpaces.intersection(activeSpaces).sorted().first
                    ?? winSpaces.sorted().first
                    ?? fallbackSpaceID
            } else {
                knownSpace = fallbackSpaceID
            }
            preMinimizeWindowInfo.append((window, wid, knownSpace))
        }

        // 一旦进入最终批量写入（每窗 < 0.2ms），按从后向前顺序（targetWindows.reversed()）原子收起本批全部目标窗口：
        // 1. 避免中途打断造成“部分最小化、部分残留”的割裂态；
        // 2. 让原最前窗口最后最小化，从而既不触发后台窗口焦点闪跳，又能保持 kAXWindows 与 Dock LIFO 栈顶为原最前窗口；
        // 3. 多窗场景配合动态总预算与连续 2 次 .cannotComplete 熔断，避免繁忙应用卡死队列。
        let perWindowTimeout = (targetWindows.count > 1) ? Self.batchWindowActionTimeout : Self.windowActionTimeout
        let batchStartNs = DispatchTime.now().uptimeNanoseconds
        let maxBudgetNs = Self.batchBudgetNanoseconds(for: targetWindows.count)
        var minimizedBackToFront: [(window: AXUIElement, wid: CGWindowID?, spaceID: UInt64?)] = []
        minimizedBackToFront.reserveCapacity(targetWindows.count)
        var consecutiveTimeouts = 0
        var writeTimedOut = false

        for info in preMinimizeWindowInfo.reversed() {
            if targetWindows.count > 1,
               (DispatchTime.now().uptimeNanoseconds - batchStartNs) >= maxBudgetNs {
                writeTimedOut = true
                break
            }
            let result = minimizeWindowWithStatus(info.window, timeout: perWindowTimeout)
            switch result {
            case .succeeded:
                minimizedBackToFront.append(info)
                consecutiveTimeouts = 0
            case .timedOut:
                consecutiveTimeouts += 1
                writeTimedOut = true
                if consecutiveTimeouts >= Self.maxConsecutiveBatchTimeouts {
                    break
                }
            case .failed:
                consecutiveTimeouts = 0
            }
            if consecutiveTimeouts >= Self.maxConsecutiveBatchTimeouts {
                break
            }
        }

        if !minimizedBackToFront.isEmpty {
            let minimizedFrontToBackInfo = Array(minimizedBackToFront.reversed())
            let minimizedFrontToBack = minimizedFrontToBackInfo.map(\.window)
            recordMinimizedOrder(minimizedFrontToBack, for: pid)

            // 按桌面分组写入跨桌面隔离注册表，供各桌面独立恢复各自 Z 序与 O(1) 判定当前桌面是否存在最小化窗口
            var groupedBySpace: [UInt64: [(windowID: CGWindowID?, element: AXUIElement?)]] = [:]
            for item in minimizedFrontToBackInfo {
                if let sid = item.spaceID ?? fallbackSpaceID, sid > 0 {
                    groupedBySpace[sid, default: []].append((windowID: item.wid, element: item.window))
                }
            }
            for (sid, entries) in groupedBySpace {
                minimizedRegistry.recordMinimized(pid: pid, spaceID: sid, frontToBack: entries)
            }

            return MinimizeOutcome(succeeded: true, minimizedWindows: minimizedFrontToBack, allowFallbackToHide: false)
        }

        // 若目标应用正在忙于多窗动画（AX 超时）或窗口已处于最小化状态，绝不误降级为隐藏（⌘H）
        if discovery.axTimedOut || writeTimedOut {
            return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }
        if discovery.eligibleWindows.isEmpty && discovery.hasAlreadyMinimizedWindow && !discovery.hasFullScreenWindow {
            return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }

        // 若窗口级 AX 最小化未命中（如自定义标题栏的 Electron / 微信 / Qt 应用，或冷启动尚未返回窗口列表），
        // 且当前并非原生全屏窗口，则通过应用原生菜单栏「窗口 → 最小化 (⌘M / ⌥⌘M)」触发真正的 Dock 最小化；
        // 当开启「仅操作当前桌面窗口」且其他桌面存在窗口时，禁止触发跨桌面的 ⌥⌘M（全部最小化），仅允许单窗 ⌘M。
        let allowAllMenuShortcut = !(currentSpaceOnly && discovery.hasWindowOnOtherSpace)
        if !discovery.hasFullScreenWindow,
           shouldContinue(),
           minimizeViaMenuBar(
               for: axApp,
               scope: scope,
               allowAllShortcut: allowAllMenuShortcut,
               shouldContinue: shouldContinue
           ) {
            return MinimizeOutcome(succeeded: true, minimizedWindows: targetWindows, allowFallbackToHide: false)
        }

        let canFallbackToHide = shouldContinue() && !(currentSpaceOnly && discovery.hasWindowOnOtherSpace)
        return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: canFallbackToHide)
    }

    /// 按范围走最少 IPC 的窗口发现策略（单次 IPC 覆盖 98% 场景，仅异常/冷启动时按需回退补查）
    private func discoverMinimizableWindows(
        for axApp: AXUIElement,
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> WindowDiscoveryResult {
        var hasFullScreenWindow = false
        var hasAlreadyMinimizedWindow = false

        let spaceScan: WindowServerSpaceScan? = currentSpaceOnly
            ? spaceResolver.scanWindowServerSpaces(for: pid)
            : nil
        var hasWindowOnOtherSpace = spaceScan?.hasWindowOnOtherSpace ?? false
        var windowSpacesByID: [CGWindowID: UInt64] = [:]
        let activeSpaces = spaceScan?.activeSpaceIDs ?? []
        let onScreenIDs = spaceScan?.onScreenWindowIDs ?? []
        let primarySpaceID = currentSpaceOnly ? spaceResolver.primaryActiveSpaceID() : nil

        func evaluateSpaceForVisibleWindow(_ window: AXUIElement) -> Bool {
            guard currentSpaceOnly else { return true }
            let wid = spaceResolver.windowID(for: window)
            let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
            let onCurrent = SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
                windowID: wid,
                onScreenWindowIDs: onScreenIDs,
                windowSpaces: winSpaces,
                activeSpaces: activeSpaces
            )
            if onCurrent {
                if let wid = wid {
                    let resolvedSpace = winSpaces.intersection(activeSpaces).sorted().first ?? primarySpaceID
                    if let sid = resolvedSpace, sid > 0 {
                        windowSpacesByID[wid] = sid
                    }
                }
            } else if !winSpaces.isEmpty {
                hasWindowOnOtherSpace = true
            }
            return onCurrent
        }

        func evaluateSpaceForMinimizedWindow(_ window: AXUIElement) -> Bool {
            guard currentSpaceOnly, !activeSpaces.isEmpty else { return true }
            let wid = spaceResolver.windowID(for: window)
            let recordedSpace = minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window)
            let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
            return SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: winSpaces,
                activeSpaces: activeSpaces,
                recordedSpace: recordedSpace,
                hasWindowOnOtherSpace: hasWindowOnOtherSpace
            )
        }

        // 1. frontWindowOnly 极速路径：优先 1 次 IPC 查焦点/主窗口，命中当前桌面可最小化窗口即刻返回，避免拉取全量列表
        if scope == .frontWindowOnly {
            for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
                guard shouldContinue() else {
                    return WindowDiscoveryResult(
                        eligibleWindows: [],
                        hasFullScreenWindow: false,
                        hasAlreadyMinimizedWindow: false,
                        hasWindowOnOtherSpace: hasWindowOnOtherSpace,
                        windowSpacesByID: windowSpacesByID,
                        axTimedOut: false
                    )
                }
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, attr, &value) == .success,
                   let raw = value,
                   CFGetTypeID(raw) == AXUIElementGetTypeID() {
                    let win = raw as! AXUIElement
                    let status = inspectWindowEligibility(win)
                    if status.isMinimized {
                        if evaluateSpaceForMinimizedWindow(win) {
                            hasAlreadyMinimizedWindow = true
                        }
                        continue
                    }
                    guard evaluateSpaceForVisibleWindow(win) else {
                        continue
                    }
                    if status.isFullScreen { hasFullScreenWindow = true }
                    if status.isEligible {
                        return WindowDiscoveryResult(
                            eligibleWindows: [win],
                            hasFullScreenWindow: hasFullScreenWindow,
                            hasAlreadyMinimizedWindow: hasAlreadyMinimizedWindow,
                            hasWindowOnOtherSpace: hasWindowOnOtherSpace,
                            windowSpacesByID: windowSpacesByID,
                            axTimedOut: false
                        )
                    }
                }
            }
        }

        // 2. allWindows 极速路径（或 frontWindowOnly 回退）：先 1 次 IPC 拉取 kAXWindowsAttribute
        var windowsRef: CFTypeRef?
        var listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        var candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []

        func appendFocusedAndMainIfNeeded() {
            for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, attr, &value) == .success,
                   let raw = value,
                   CFGetTypeID(raw) == AXUIElementGetTypeID() {
                    let win = raw as! AXUIElement
                    if !candidates.contains(where: { CFEqual($0, win) }) {
                        candidates.append(win)
                    }
                }
            }
        }

        // 仅当 kAXWindows 为空或失败时才补查焦点/主窗口，并在 Chromium/Electron 冷启动超时场景下短等 35ms 重试一次
        if candidates.isEmpty {
            if scope == .allWindows {
                appendFocusedAndMainIfNeeded()
            }
            if candidates.isEmpty && (listErr == .cannotComplete || listErr == .success) {
                usleep(35_000)
                guard shouldContinue() else {
                    return WindowDiscoveryResult(
                        eligibleWindows: [],
                        hasFullScreenWindow: false,
                        hasAlreadyMinimizedWindow: false,
                        hasWindowOnOtherSpace: hasWindowOnOtherSpace,
                        windowSpacesByID: windowSpacesByID,
                        axTimedOut: false
                    )
                }
                windowsRef = nil
                listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
                candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []
                if candidates.isEmpty {
                    appendFocusedAndMainIfNeeded()
                }
            }
        }

        let axTimedOut = candidates.isEmpty && listErr == .cannotComplete

        var eligible: [AXUIElement] = []
        eligible.reserveCapacity(candidates.count)
        for window in candidates {
            guard shouldContinue() else { break }
            let status = inspectWindowEligibility(window)
            if status.isMinimized {
                if evaluateSpaceForMinimizedWindow(window) {
                    hasAlreadyMinimizedWindow = true
                }
                continue
            }
            guard evaluateSpaceForVisibleWindow(window) else {
                continue
            }
            if status.isFullScreen {
                hasFullScreenWindow = true
            }
            if status.isEligible {
                eligible.append(window)
                if scope == .frontWindowOnly {
                    break
                }
            }
        }

        // 多窗场景下将当前焦点/主窗口置顶到索引 0，兼容部分 Electron/Chromium/Qt 应用 kAXWindows 未严格按 Z 序返回的情况
        if eligible.count > 1, shouldContinue() {
            for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, attr, &value) == .success,
                   let raw = value,
                   CFGetTypeID(raw) == AXUIElementGetTypeID() {
                    let frontWin = raw as! AXUIElement
                    if let idx = eligible.firstIndex(where: { CFEqual($0, frontWin) }) {
                        if idx > 0 {
                            eligible.remove(at: idx)
                            eligible.insert(frontWin, at: 0)
                        }
                        break
                    }
                }
            }
        }

        return WindowDiscoveryResult(
            eligibleWindows: eligible,
            hasFullScreenWindow: hasFullScreenWindow,
            hasAlreadyMinimizedWindow: hasAlreadyMinimizedWindow,
            hasWindowOnOtherSpace: hasWindowOnOtherSpace,
            windowSpacesByID: windowSpacesByID,
            axTimedOut: axTimedOut
        )
    }

    private struct WindowEligibility {
        let isEligible: Bool
        let isFullScreen: Bool
        let isMinimized: Bool
    }

    /// 优先单次批量 AX IPC 获取 Minimized / Role / FullScreen；批量接口不被第三方应用支持时回退逐项查询
    private func inspectWindowEligibility(_ window: AXUIElement) -> WindowEligibility {
        AXUIElementSetMessagingTimeout(window, Self.windowActionTimeout)

        var valuesRef: CFArray?
        if AXUIElementCopyMultipleAttributeValues(
            window,
            Self.windowEligibilityAttributeNames,
            [],
            &valuesRef
        ) == .success,
        let values = valuesRef as? [Any],
        values.count == 3 {
            let isMinimized = (values[0] as? NSNumber)?.boolValue ?? false
            let isFullScreen = (values[2] as? NSNumber)?.boolValue ?? false
            if isMinimized {
                return WindowEligibility(isEligible: false, isFullScreen: isFullScreen, isMinimized: true)
            }
            if let role = values[1] as? String, role != (kAXWindowRole as String) {
                return WindowEligibility(isEligible: false, isFullScreen: isFullScreen, isMinimized: false)
            }
            if isFullScreen {
                return WindowEligibility(isEligible: false, isFullScreen: true, isMinimized: false)
            }
            return WindowEligibility(isEligible: true, isFullScreen: false, isMinimized: false)
        }

        // 回退路径：兼容不支持 AXUIElementCopyMultipleAttributeValues 的 Electron / Qt / Java 窗口
        var fullScreenRef: CFTypeRef?
        let isFullScreen = (AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &fullScreenRef) == .success)
            ? ((fullScreenRef as? NSNumber)?.boolValue ?? false)
            : false
        if isFullScreen {
            return WindowEligibility(isEligible: false, isFullScreen: true, isMinimized: false)
        }

        var minimizedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
           let isMinimized = (minimizedRef as? NSNumber)?.boolValue,
           isMinimized {
            return WindowEligibility(isEligible: false, isFullScreen: false, isMinimized: true)
        }

        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role != (kAXWindowRole as String) {
            return WindowEligibility(isEligible: false, isFullScreen: false, isMinimized: false)
        }

        return WindowEligibility(isEligible: true, isFullScreen: false, isMinimized: false)
    }

    private enum MinimizeWindowResult {
        case succeeded
        case timedOut
        case failed
    }

    private func minimizeWindow(_ window: AXUIElement) -> Bool {
        minimizeWindowWithStatus(window, timeout: Self.windowActionTimeout) == .succeeded
    }

    private func minimizeWindowWithStatus(_ window: AXUIElement, timeout: Float) -> MinimizeWindowResult {
        AXUIElementSetMessagingTimeout(window, timeout)

        // 1. 直接尝试设置 AXMinimized = true（减少一次 IPC，同时避免部分第三方应用误报 isAttributeSettable = false）
        let setErr = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        if setErr == .success {
            return .succeeded
        }
        // 目标应用主线程正忙于多窗动画/卡顿时直接上抛超时，避免再补发 3 次最小化按钮 IPC 把耗时放大 4 倍
        if setErr == .cannotComplete {
            return .timedOut
        }

        // 2. 兼容 Electron / Qt 等非原生窗口：触发窗口自身的最小化按钮动作
        var buttonRef: CFTypeRef?
        let btnErr = AXUIElementCopyAttributeValue(window, kAXMinimizeButtonAttribute as CFString, &buttonRef)
        if btnErr == .cannotComplete {
            return .timedOut
        }
        if btnErr == .success,
           let raw = buttonRef,
           CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let minButton = raw as! AXUIElement
            AXUIElementSetMessagingTimeout(minButton, timeout)
            var enabledRef: CFTypeRef?
            let isEnabled = (AXUIElementCopyAttributeValue(minButton, kAXEnabledAttribute as CFString, &enabledRef) == .success)
                ? ((enabledRef as? NSNumber)?.boolValue ?? true)
                : true
            if isEnabled {
                let pressErr = AXUIElementPerformAction(minButton, kAXPressAction as CFString)
                if pressErr == .success { return .succeeded }
                if pressErr == .cannotComplete { return .timedOut }
            }
        }

        return .failed
    }

    /// 菜单栏兜底：通过 AXMenuBar 查找并触发应用自身的「窗口 → 最小化 (⌘M)」或「全部最小化 (⌥⌘M)」菜单项
    private func minimizeViaMenuBar(
        for axApp: AXUIElement,
        scope: MinimizeScope,
        allowAllShortcut: Bool = true,
        shouldContinue: () -> Bool
    ) -> Bool {
        guard shouldContinue() else { return false }

        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let rawMenuBar = menuBarRef,
              CFGetTypeID(rawMenuBar) == AXUIElementGetTypeID() else {
            return false
        }

        let menuBar = rawMenuBar as! AXUIElement
        AXUIElementSetMessagingTimeout(menuBar, Self.menuBarActionTimeout)

        var topItemsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &topItemsRef) == .success,
              let topItems = topItemsRef as? [AXUIElement],
              !topItems.isEmpty else {
            return false
        }

        var singleMinimizeItem: AXUIElement?
        var allMinimizeItem: AXUIElement?

        // 从右向左遍历并跳过最左侧的苹果菜单（macOS「窗口 / Window」菜单位于最右侧「帮助」之前，通常 2 步命中）
        let searchableTopItems = topItems.count > 1 ? Array(topItems.dropFirst()) : topItems
        for topItem in searchableTopItems.reversed() {
            guard shouldContinue() else { return false }
            AXUIElementSetMessagingTimeout(topItem, Self.menuBarActionTimeout)
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(topItem, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let submenus = childrenRef as? [AXUIElement],
                  let submenu = submenus.first else {
                continue
            }

            AXUIElementSetMessagingTimeout(submenu, Self.menuBarActionTimeout)
            var menuItemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(submenu, kAXChildrenAttribute as CFString, &menuItemsRef) == .success,
                  let menuItems = menuItemsRef as? [AXUIElement] else {
                continue
            }

            for item in menuItems {
                guard shouldContinue() else { return false }
                AXUIElementSetMessagingTimeout(item, Self.menuBarActionTimeout)
                var cmdCharRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, kAXMenuItemCmdCharAttribute as CFString, &cmdCharRef) == .success,
                      let cmdChar = cmdCharRef as? String else {
                    continue
                }

                var cmdModRef: CFTypeRef?
                let cmdMods = (AXUIElementCopyAttributeValue(item, kAXMenuItemCmdModifiersAttribute as CFString, &cmdModRef) == .success)
                    ? (cmdModRef as? NSNumber)?.intValue
                    : 0

                guard let kind = Self.classifyMinimizeMenuShortcut(cmdChar: cmdChar, cmdModifiers: cmdMods) else {
                    continue
                }

                var enabledRef: CFTypeRef?
                let isEnabled = (AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledRef) == .success)
                    ? ((enabledRef as? NSNumber)?.boolValue ?? false)
                    : false
                guard isEnabled else { continue }

                switch kind {
                case .all:
                    if allMinimizeItem == nil { allMinimizeItem = item }
                case .single:
                    if singleMinimizeItem == nil { singleMinimizeItem = item }
                }
            }

            // 只要已在当前子菜单（通常是「窗口」菜单）命中最小化项即可立刻停止，避免继续白扫其余菜单的上百个条目
            if singleMinimizeItem != nil || allMinimizeItem != nil {
                break
            }
        }

        guard shouldContinue() else { return false }
        if scope == .allWindows, allowAllShortcut, let allItem = allMinimizeItem {
            if AXUIElementPerformAction(allItem, kAXPressAction as CFString) == .success {
                return true
            }
        }
        guard shouldContinue() else { return false }
        if let singleItem = singleMinimizeItem {
            if AXUIElementPerformAction(singleItem, kAXPressAction as CFString) == .success {
                return true
            }
        }
        return false
    }
}
