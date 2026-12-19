import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// 抬起或重放阶段对目标 Dock 图标的轻量复核结果
public enum DockTargetVerification: Equatable, Sendable {
    /// 命中同一目标应用图标
    case sameApp
    /// 已移出原图标（命中其他应用、非应用图标或空白区域）
    case leftTarget
    /// Dock 辅助功能查询暂时超时或不可用，无法确认是否离开原图标
    case unavailable
}

/// 查询指定屏幕坐标是否命中 Dock 应用图标及目标应用当前状态（可注入 Mock 进行单元测试）
public protocol DockItemInspecting: AnyObject {
    func inspectDockApp(at point: CGPoint, configuration: DockFlipConfig) -> DockClickedAppSnapshot?
    func inspectDockApp(at point: CGPoint) -> DockClickedAppSnapshot?
    func inspectDockApp(at point: CGPoint, resolveNonFrontmost: Bool) -> DockClickedAppSnapshot?
    func inspectDockApp(
        at point: CGPoint,
        resolveNonFrontmost: Bool,
        checkMinimizedOnCurrentSpace: Bool
    ) -> DockClickedAppSnapshot?
    func verifyDockApp(at point: CGPoint, expectedPID: pid_t) -> DockTargetVerification
}

public extension DockItemInspecting {
    func inspectDockApp(at point: CGPoint, configuration: DockFlipConfig) -> DockClickedAppSnapshot? {
        inspectDockApp(
            at: point, resolveNonFrontmost: configuration.needsBackgroundInspection,
            checkMinimizedOnCurrentSpace: configuration.hasMinimizeOverrides
                || (configuration.flipAction == .minimize && configuration.currentSpaceOnly)
        )
    }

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

    func verifyDockApp(at point: CGPoint, expectedPID: pid_t) -> DockTargetVerification {
        inspectDockApp(at: point, resolveNonFrontmost: true, checkMinimizedOnCurrentSpace: false)?.pid == expectedPID
            ? .sameApp : .leftTarget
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
    public let shouldReplayClick: Bool
    // 只保留已成功写入的窗口编号，供紧接着的收起核对动画进度。
    internal var restoredWindowIDs: Set<CGWindowID> = []

    public init(restoredAny: Bool, expectedFrontWindow: AXUIElement?, shouldReplayClick: Bool = true) {
        self.restoredAny = restoredAny
        self.expectedFrontWindow = expectedFrontWindow
        self.shouldReplayClick = !restoredAny && shouldReplayClick
    }

    static let cancelled = MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil, shouldReplayClick: false)
}

/// 按下阶段只读预取的「其他桌面 MRU 最小化窗口组」快照（优先级 4：当前桌面无窗口，且其他桌面全部为最小化窗口）
public struct PrefetchedOtherSpaceMinimizedSnapshot {
    public let pid: pid_t
    public let targetSpaceID: UInt64
    internal let sourceSpaceIDs: Set<UInt64>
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

    /// nil 表示读不到可靠结果，不能重放点击。空数组表示查询成功但没有可还原的窗口。
    func prefetchMinimizedWindowsForRestore(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]?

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

    /// 只还原当前桌面上由专用收起操作记录的窗口，不允许回放点击。
    func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult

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
    func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult {
        .cancelled
    }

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

    func prefetchMinimizedWindowsForRestore(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        prefetchMinimizedWindows(pid: pid, currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue)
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
    internal let activeSpaceIDs: Set<UInt64>
    internal let isUncertain: Bool

    internal var isActionable: Bool {
        !eligibleWindows.isEmpty || hasFullScreenWindow || hasAlreadyMinimizedWindow || isUncertain
    }
}

/// 支持延迟 reopen 回弹检测与精确补救的执行器协议
public protocol BounceRecoverableAppFlipping: AppFlipping {
    func minimizeManagedWindows(
        pid: pid_t,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt?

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
    func minimizeManagedWindows(
        pid: pid_t,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? { nil }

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

/// 调度中心（Mission Control）或应用程序窗口（App Exposé）中命中的可关闭窗口预览
public struct ExposeWindowTarget: Equatable, Sendable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let frame: CGRect?

    public init(windowID: CGWindowID, ownerPID: pid_t, frame: CGRect? = nil) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.frame = frame
    }
}

/// 按下阶段只读预取的窗口关闭目标（保留公开兼容契约）
public struct PrefetchedCloseWindow {
    public let pid: pid_t
    public let windowID: CGWindowID
    internal let window: AXUIElement?
    internal let closeButton: AXUIElement?

    public init(pid: pid_t, windowID: CGWindowID) {
        self.pid = pid
        self.windowID = windowID
        self.window = nil
        self.closeButton = nil
    }

    internal init(pid: pid_t, windowID: CGWindowID, window: AXUIElement?, closeButton: AXUIElement?) {
        self.pid = pid
        self.windowID = windowID
        self.window = window
        self.closeButton = closeButton
    }
}

/// 查询当前坐标是否命中调度中心或应用程序窗口中的某个窗口预览（可注入 Mock 进行单元测试）
public protocol ExposeWindowInspecting: AnyObject {
    func inspectExposeWindow(at point: CGPoint) -> ExposeWindowTarget?
    func enumerateVisibleExposeTargets() -> [ExposeWindowTarget]
    func warmUpHostCache()
}

public extension ExposeWindowInspecting {
    func enumerateVisibleExposeTargets() -> [ExposeWindowTarget] { [] }
    func warmUpHostCache() {}
}

/// 支持按 CGWindowID 预热并直接关闭指定窗口的执行器协议
public protocol ExposeWindowClosing: AnyObject {
    /// 兼容旧调用方保留；当前右键按下即异步关闭路径已直接调用 `closeWindow(pid:windowID:shouldContinue:)`
    func prefetchCloseTarget(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> PrefetchedCloseWindow?

    func warmUpCloseTargets(
        _ targets: [ExposeWindowTarget],
        shouldContinue: () -> Bool
    )

    @discardableResult
    func closeWindow(
        pid: pid_t,
        windowID: CGWindowID,
        prefetched: PrefetchedCloseWindow?,
        shouldContinue: () -> Bool
    ) -> Bool
}

public extension ExposeWindowClosing {
    func prefetchCloseTarget(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> PrefetchedCloseWindow? {
        nil
    }

    func warmUpCloseTargets(
        _ targets: [ExposeWindowTarget],
        shouldContinue: () -> Bool
    ) {}

    /// 简化关闭入口：单向转发至唯一协议实现，避免双向默认实现递归
    @discardableResult
    func closeWindow(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> Bool {
        closeWindow(pid: pid, windowID: windowID, prefetched: nil, shouldContinue: shouldContinue)
    }
}

/// 调度中心 / 应用程序窗口右键关闭防重入与兼容规则（纯逻辑，零 IPC）
public enum ExposeCloseGesture {
    /// 与 Dock 左键一致的基础抖动容差（旧松开判定兼容常量）
    @available(*, deprecated, message: "Right-click in Exposé now closes on mouse-down; use sameWindowCooldownSeconds / shouldAllowClose(now:lastCloseTime:).")
    public static let maxJitterDistancePt: CGFloat = 14.0
    /// 超过该按住时长视为取消（旧松开判定兼容常量）
    @available(*, deprecated, message: "Right-click in Exposé now closes on mouse-down; use sameWindowCooldownSeconds / shouldAllowClose(now:lastCloseTime:).")
    public static let maxPressDurationSeconds: TimeInterval = 0.65
    /// 同一窗口防重入冷却时间（不同窗口零延迟并行关闭）
    public static let sameWindowCooldownSeconds: TimeInterval = 0.25

    /// 判定当前时刻是否允许对同一窗口再次发起关闭（首次或已超过冷却时间返回 true）
    public static func shouldAllowClose(now: TimeInterval, lastCloseTime: TimeInterval?) -> Bool {
        guard let lastCloseTime else { return true }
        return now - lastCloseTime >= sameWindowCooldownSeconds
    }

    /// 兼容旧公开 API 的抬起判定逻辑（仅供旧调用方兼容，不接入当前事件主路径）
    @available(*, deprecated, message: "Right-click in Exposé now closes on mouse-down; use shouldAllowClose(now:lastCloseTime:).")
    public static func shouldCloseOnRelease(
        downLocation: CGPoint,
        upLocation: CGPoint,
        thumbnailFrame: CGRect?,
        pressDuration: TimeInterval,
        hasModifiers: Bool
    ) -> Bool {
        guard !hasModifiers else { return false }
        guard pressDuration >= -0.05 && pressDuration <= maxPressDurationSeconds else { return false }
        let dx = upLocation.x - downLocation.x
        let dy = upLocation.y - downLocation.y
        if (dx * dx + dy * dy) <= (maxJitterDistancePt * maxJitterDistancePt) {
            return true
        }
        if let frame = thumbnailFrame, frame.width > 0, frame.height > 0 {
            return frame.contains(upLocation)
        }
        return false
    }
}

internal extension AXError {
    @inline(__always)
    var isTransient: Bool {
        self == .cannotComplete || self == .invalidUIElement || self == .apiDisabled
    }
}

internal enum AXHitTestResult {
    case hit(AXUIElement)
    case miss
    case unavailable
}

/// 统一 AX 位置命中检测、过期缓存单次重试与瞬态错误失效（非逃逸闭包，零堆分配、零额外 IPC）
internal enum AXHitTest {
    @inline(__always)
    static func element(
        at point: CGPoint,
        before lastStart: DispatchTime,
        resolve: () -> (element: AXUIElement, fromCache: Bool)?,
        invalidate: () -> Void,
        copyAtPosition: (AXUIElement, Float, Float, inout AXUIElement?) -> AXError
    ) -> AXHitTestResult {
        guard let resolved = resolve(), .now() < lastStart else {
            return .unavailable
        }

        let x = Float(point.x)
        let y = Float(point.y)
        var hitElement: AXUIElement?
        var err = copyAtPosition(resolved.element, x, y, &hitElement)

        // 仅缓存句柄明确失效时重试一次；系统无响应时立即返回，不阻塞鼠标回调。
        if err == .invalidUIElement && resolved.fromCache {
            invalidate()
            guard .now() < lastStart, let fresh = resolve(), .now() < lastStart else {
                return .unavailable
            }
            hitElement = nil
            err = copyAtPosition(fresh.element, x, y, &hitElement)
        }

        if err.isTransient {
            invalidate()
            return .unavailable
        }
        guard err == .success, let element = hitElement else {
            return .miss
        }
        return .hit(element)
    }
}

/// 从 Dock 读取应用位置，再用 WindowServer 判断当前可见性。无法确认应用身份时保留原生点击。
public final class SystemDockItemInspector: DockItemInspecting {
    private static let dockBundleIdentifier = "com.apple.dock"
    private static let dockWindowLayer = 20
    private static let minimumVisibleWindowDimension: CGFloat = 40.0
    // 图标识别在鼠标回调线程上执行。前 75 ms 内可发起请求，最后一次调用最多再等 75 ms。
    // 缓存的 Dock 句柄由多个线程读取，只在创建时设置固定超时。
    private static let dockMessagingTimeout: Float = 0.075

    // 预分配静态 CFArray，热路径零内存分配；将 Role 合并进同一批 IPC，命中 AXDockItem 时少 1 次 Mach IPC 往返
    private static let dockItemAttributeNames: CFArray = [
        kAXRoleAttribute as CFString,
        kAXSubroleAttribute as CFString,
        "AXIsApplicationRunning" as CFString,
        kAXURLAttribute as CFString
    ] as CFArray

    private var lock = os_unfair_lock_s()
    private var cachedDockPID: pid_t = 0
    private var cachedDockElement: AXUIElement?
    private var rulePaths: [pid_t: (source: String, resolved: String)] = [:]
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
        inspectDockApp(
            at: point, resolveNonFrontmost: resolveNonFrontmost,
            checkMinimizedOnCurrentSpace: checkMinimizedOnCurrentSpace, configuration: nil
        )
    }

    public func inspectDockApp(at point: CGPoint, configuration: DockFlipConfig) -> DockClickedAppSnapshot? {
        inspectDockApp(
            at: point, resolveNonFrontmost: configuration.needsBackgroundInspection,
            checkMinimizedOnCurrentSpace: false, configuration: configuration
        )
    }

    private func inspectDockApp(
        at point: CGPoint, resolveNonFrontmost: Bool, checkMinimizedOnCurrentSpace: Bool,
        configuration: DockFlipConfig?
    ) -> DockClickedAppSnapshot? {
        // 第 0 层极速剪枝：仅收起前台应用模式（不需要识别后台最小化应用）时，无前台或已隐藏直接零 IPC 返回
        func activeApplication() -> NSRunningApplication? {
            guard let app = NSWorkspace.shared.frontmostApplication,
                  !app.isTerminated, !app.isHidden else { return nil }
            return app
        }
        let initialFront = resolveNonFrontmost ? nil : activeApplication()
        if !resolveNonFrontmost, initialFront == nil {
            return nil
        }

        let lastStart = DispatchTime.now() + Double(Self.dockMessagingTimeout)
        guard case let .hit(element) = hitDockElement(at: point, before: lastStart) else {
            return nil
        }

        // 1. 仅处理应用程序图标（排除文件夹、废纸篓、最小化窗口、分隔线、文件等）
        guard let itemAttrs = dockItemAttributes(from: element, before: lastStart),
              itemAttrs.subrole == "AXApplicationDockItem" else {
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

        // 同名应用、不同版本和开发副本可共用名称或标识。只认 Dock 指向的实际应用包。
        guard let itemURL = itemAttrs.url, ApplicationRule.isLocal(itemURL) else { return nil }
        // 还原窗口可能在读取 Dock 图标的过程中成为前台。需要判断后台目标时延后取值。
        let activeFrontmost = initialFront ?? activeApplication()
        let app: NSRunningApplication
        if let front = activeFrontmost, Self.matchesApplication(bundleURL: front.bundleURL, dockURL: itemURL) {
            app = front
        } else if resolveNonFrontmost, let background = findRunningApplication(dockURL: itemURL) {
            app = background
        } else {
            return nil
        }

        let pid = app.processIdentifier
        let isFrontmost = activeFrontmost?.processIdentifier == pid
        let path = configuration?.hasRules == true ? rulePath(for: app) : app.bundleURL?.path
        let effective = configuration?.resolved(for: path)
        // 原生规则在判断图标身份后立即放行，避免多余的 WindowServer 与桌面查询。
        if let effective, !effective.isEnabled || (!isFrontmost && !effective.needsBackgroundInspection) {
            return nil
        }
        if app.isHidden {
            return DockClickedAppSnapshot(
                pid: pid, isRunning: true, isFrontmost: false, isHidden: true,
                hasVisibleWindowOnCurrentSpace: false, applicationPath: path
            )
        }
        guard let scan = scanOnScreenWindows(at: point, targetPID: pid),
              !scan.isPointObscuredAboveDock else { return nil }
        // 在当前桌面没有专属记录时仍允许原生点击，也避免查询其他桌面所有窗口。
        if effective?.managedOnly == true, !scan.hasVisibleWindowForTarget {
            guard minimizedRegistry.hasManagedWindows(pid: pid, in: spaceResolver.activeSpaceIDs()) else { return nil }
            return DockClickedAppSnapshot(
                pid: pid, isRunning: true, isFrontmost: isFrontmost, isHidden: false,
                hasVisibleWindowOnCurrentSpace: false, hasMinimizedWindowOnCurrentSpace: true,
                applicationPath: path
            )
        }
        let checkMinimized = effective.map { $0.flipAction == .minimize && $0.currentSpaceOnly }
            ?? checkMinimizedOnCurrentSpace
        let state = (!scan.hasVisibleWindowForTarget && checkMinimized)
            ? inspectMinimizedAndOtherSpaceState(pid: pid, onScreenWindowIDs: scan.onScreenWindowIDsForTarget)
            : (hasMinimizedOnCurrentSpace: false, hasWindowOnOtherSpace: false)

        return DockClickedAppSnapshot(
            pid: pid, isRunning: true, isFrontmost: isFrontmost, isHidden: false,
            hasVisibleWindowOnCurrentSpace: scan.hasVisibleWindowForTarget,
            hasMinimizedWindowOnCurrentSpace: state.hasMinimizedOnCurrentSpace,
            hasWindowOnOtherSpace: state.hasWindowOnOtherSpace,
            applicationPath: path
        )
    }

    // 规则由用户选中的应用包标识。某些系统应用（例如 Safari）经符号链接启动。
    // 每个进程首次命中时解析一次，按进程和原始路径同时核对缓存。
    private func rulePath(for app: NSRunningApplication) -> String? {
        guard let url = app.bundleURL else { return nil }
        let pid = app.processIdentifier
        let source = url.path
        os_unfair_lock_lock(&lock)
        let cached = rulePaths[pid]
        os_unfair_lock_unlock(&lock)
        if let cached, cached.source == source { return cached.resolved }
        guard let resolved = ApplicationRule.selectedPath(url) else { return nil }
        os_unfair_lock_lock(&lock)
        if rulePaths.count >= 128 { rulePaths.removeAll(keepingCapacity: true) }
        rulePaths[pid] = (source, resolved)
        os_unfair_lock_unlock(&lock)
        return resolved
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
        guard AXUIElementSetMessagingTimeout(newElement, Self.dockMessagingTimeout) == .success else { return nil }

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

    private func hitDockElement(at point: CGPoint, before lastStart: DispatchTime) -> AXHitTestResult {
        AXHitTest.element(
            at: point,
            before: lastStart,
            resolve: { resolvedDockAXElement() },
            invalidate: { invalidateDockCache() },
            copyAtPosition: { AXUIElementCopyElementAtPosition($0, $1, $2, &$3) }
        )
    }

    public func verifyDockApp(at point: CGPoint, expectedPID: pid_t) -> DockTargetVerification {
        guard expectedPID > 0 else { return .leftTarget }
        let lastStart = DispatchTime.now() + Double(Self.dockMessagingTimeout)
        let element: AXUIElement
        switch hitDockElement(at: point, before: lastStart) {
        case .unavailable:
            return .unavailable
        case .miss:
            return .leftTarget
        case let .hit(hit):
            element = hit
        }

        switch dockItemAttributesResult(from: element, before: lastStart) {
        case .unavailable:
            return .unavailable
        case .notDockItem:
            return .leftTarget
        case let .found(itemAttrs):
            guard itemAttrs.subrole == "AXApplicationDockItem" else { return .leftTarget }
            if let isRunning = itemAttrs.isRunning, !isRunning { return .leftTarget }
            guard let itemURL = itemAttrs.url, ApplicationRule.isLocal(itemURL) else { return .leftTarget }
            if let front = NSWorkspace.shared.frontmostApplication,
               !front.isTerminated,
               front.processIdentifier == expectedPID,
               Self.matchesApplication(bundleURL: front.bundleURL, dockURL: itemURL) {
                return .sameApp
            }
            if let expectedApp = NSWorkspace.shared.runningApplications.first(where: {
                $0.processIdentifier == expectedPID && !$0.isTerminated && $0.activationPolicy != .prohibited
            }), Self.matchesApplication(bundleURL: expectedApp.bundleURL, dockURL: itemURL) {
                return .sameApp
            }
            return .leftTarget
        }
    }

    private func dockItemAttributes(from element: AXUIElement, before lastStart: DispatchTime) -> DockItemAttributes? {
        if case let .found(attributes) = dockItemAttributesResult(from: element, before: lastStart) {
            return attributes
        }
        return nil
    }

    private enum DockItemAttributeLookupResult {
        case found(DockItemAttributes)
        case notDockItem
        case unavailable
    }

    private func dockItemAttributesResult(
        from element: AXUIElement,
        before lastStart: DispatchTime
    ) -> DockItemAttributeLookupResult {
        var current = element
        // 部分系统版本命中图标内的子元素，向上最多查两层。各层共用同一截止时间。
        for depth in 0...2 {
            guard .now() < lastStart,
                  AXUIElementSetMessagingTimeout(current, Self.dockMessagingTimeout) == .success else {
                return .unavailable
            }
            switch fetchDockItemAttributesResult(current, before: lastStart) {
            case .unavailable:
                return .unavailable
            case let .found(attributes):
                if attributes.role == "AXDockItem" { return .found(attributes) }
            }
            guard depth < 2 else { return .notDockItem }
            guard .now() < lastStart else { return .unavailable }
            var parentRef: CFTypeRef?
            let parentErr = AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef)
            if parentErr.isTransient {
                return .unavailable
            }
            guard parentErr == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                return .notDockItem
            }
            current = parent as! AXUIElement
        }
        return .notDockItem
    }

    private struct DockItemAttributes {
        let role: String?
        let subrole: String?
        let isRunning: Bool?
        let url: URL?
    }

    private enum DockItemAttributeFetchResult {
        case found(DockItemAttributes)
        case unavailable
    }

    private func fetchDockItemAttributesResult(
        _ dockItem: AXUIElement,
        before lastStart: DispatchTime
    ) -> DockItemAttributeFetchResult {
        var valuesRef: CFArray?
        let batchErr = AXUIElementCopyMultipleAttributeValues(
            dockItem,
            Self.dockItemAttributeNames,
            [],
            &valuesRef
        )
        if batchErr == .success,
           let values = valuesRef as? [Any],
           values.count == CFArrayGetCount(Self.dockItemAttributeNames) {
            return .found(DockItemAttributes(
                role: values[0] as? String,
                subrole: values[1] as? String,
                isRunning: (values[2] as? NSNumber)?.boolValue,
                url: extractURL(from: values[3])
            ))
        }

        // 不支持批量读取时保留逐项兼容路径。通信失败时不再发起下一次 IPC。
        guard !batchErr.isTransient else {
            return .unavailable
        }
        func read(_ key: CFString, _ value: inout CFTypeRef?) -> Bool {
            guard .now() < lastStart else { return false }
            let result = AXUIElementCopyAttributeValue(dockItem, key, &value)
            if result != .success { value = nil }
            return !result.isTransient
        }
        var roleRef: CFTypeRef?
        guard read(kAXRoleAttribute as CFString, &roleRef) else { return .unavailable }
        let role = roleRef as? String
        guard role == "AXDockItem" else {
            return .found(DockItemAttributes(role: role, subrole: nil, isRunning: nil, url: nil))
        }

        var subroleRef: CFTypeRef?
        guard read(kAXSubroleAttribute as CFString, &subroleRef) else { return .unavailable }
        let subrole = subroleRef as? String
        guard subrole == "AXApplicationDockItem" else {
            return .found(DockItemAttributes(role: role, subrole: subrole, isRunning: nil, url: nil))
        }

        var runningRef: CFTypeRef?
        var urlRef: CFTypeRef?
        guard read("AXIsApplicationRunning" as CFString, &runningRef),
              read(kAXURLAttribute as CFString, &urlRef) else { return .unavailable }
        let isRunning = (runningRef as? NSNumber)?.boolValue
        let url = urlRef.flatMap(extractURL(from:))

        return .found(DockItemAttributes(role: role, subrole: subrole, isRunning: isRunning, url: url))
    }

    // 常规点击仅比较路径。路径不同时允许软链接，不以显示名或 Bundle ID 猜测。
    static func matchesApplication(bundleURL: URL?, dockURL: URL?) -> Bool {
        guard let app = bundleURL, let item = dockURL,
              ApplicationRule.isLocal(app), ApplicationRule.isLocal(item) else { return false }
        if ApplicationRule.lookupPath(app.path) == ApplicationRule.lookupPath(item.path) { return true }
        return ApplicationRule.lookupPath(app.resolvingSymlinksInPath().path)
            == ApplicationRule.lookupPath(item.resolvingSymlinksInPath().path)
    }

    private func findRunningApplication(dockURL: URL) -> NSRunningApplication? {
        let path = ApplicationRule.lookupPath(dockURL.path)
        let resolvedPath = ApplicationRule.lookupPath(dockURL.resolvingSymlinksInPath().path)
        var match: NSRunningApplication?
        for app in NSWorkspace.shared.runningApplications {
            guard !app.isTerminated, app.activationPolicy != .prohibited,
                  let url = app.bundleURL, ApplicationRule.isLocal(url) else { continue }
            let candidate = ApplicationRule.lookupPath(url.path)
            guard candidate == path || candidate == resolvedPath else { continue }
            // 不同进程可以从同一应用包启动，后台还原无法确定应选哪个进程。
            guard match == nil else { return nil }
            match = app
        }
        return match
    }

    private func extractURL(from raw: Any) -> URL? {
        if let url = raw as? URL {
            return url
        }
        if let str = raw as? String {
            return str.hasPrefix("/") ? URL(fileURLWithPath: str, isDirectory: true) : URL(string: str)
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

    private func scanOnScreenWindows(at point: CGPoint, targetPID: pid_t) -> WindowScanResult? {
        // 保留系统字典，避免在命中前窗前把整屏窗口及其嵌套属性桥接成 Swift 字典。
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [NSDictionary] else {
            // 系统查询失败时无法判断遮挡和前窗，不把未知状态当成“所有窗口都已最小化”。
            return nil
        }

        os_unfair_lock_lock(&lock)
        let dockPID = cachedDockPID
        os_unfair_lock_unlock(&lock)

        var onScreenTargetIDs = Set<CGWindowID>()

        // CGWindowListCopyWindowInfo 严格按从前到后 Z 序排列：
        // 先遍历所有 layer > 20 浮层，进入 layer == 0 后一旦命中目标应用可见窗口即可立刻提前结束循环
        for info in infoList {
            let isOnscreen = (info.object(forKey: kCGWindowIsOnscreen) as? Bool) ?? true
            guard isOnscreen else { continue }

            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            if layer < 0 {
                break
            }
            if layer > Self.dockWindowLayer {
                let ownerPID = (info.object(forKey: kCGWindowOwnerPID) as? pid_t) ?? 0
                if ownerPID == dockPID { continue }

                let alpha = (info.object(forKey: kCGWindowAlpha) as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }

                if let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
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
                guard let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                      ownerPID == targetPID else {
                    continue
                }
                if let wid = info.object(forKey: kCGWindowNumber) as? UInt32, wid != 0 {
                    onScreenTargetIDs.insert(wid)
                }
                let alpha = (info.object(forKey: kCGWindowAlpha) as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }

                if let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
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
public final class SystemAppFlipper: BounceRecoverableAppFlipping, MinimizedWindowRestoring, ExposeWindowClosing {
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
        "AXFullScreen" as CFString,
        kAXModalAttribute as CFString
    ] as CFArray

    private static let appActionTimeout: Float = 0.45
    private static let windowActionTimeout: Float = 0.40
    /// 多窗批量收起/展开时的单窗 AX 超时（400ms：兼容 8+ 窗首窗唤醒的 ~320ms 抖动，同时配合动态总预算与连续 2 次超时熔断防止卡死阻塞）
    private static let batchWindowActionTimeout: Float = 0.40
    private static let maxConsecutiveBatchTimeouts: Int = 2
    private static let timeoutReadbackBudgetNs: UInt64 = 80_000_000
    private static let animationBatchLimitNs: UInt64 = 6_500_000_000
    private static let menuBarActionTimeout: Float = 0.25

    private static func batchBudgetNanoseconds(for windowCount: Int) -> UInt64 {
        let seconds = min(3.5, max(1.2, Double(windowCount) * 0.25))
        return UInt64(seconds * 1_000_000_000.0)
    }

    /// AppKit 有时在一串动画全部结束前不处理 AX 消息。只有已确认的窗口正在
    /// 逐个改变可见性时，才在后台动作队列等候。屏幕快照不能代替 AX 写入回执。
    private func waitForAnimations(
        pid: pid_t, confirmed: Set<CGWindowID>, pendingWrite: CGWindowID?, minimizing: Bool, spaces: Set<UInt64>,
        deadline: inout UInt64, hardDeadline: UInt64, shouldContinue: () -> Bool
    ) -> Bool {
        guard confirmed.count >= 2, !spaces.isEmpty, !Thread.isMainThread else { return false }
        // 最后一个请求可能也正在播放动画。等它落定后仍须单独读取 AX 状态。
        var tracked = confirmed
        if let pendingWrite { tracked.insert(pendingWrite) }
        let start = DispatchTime.now().uptimeNanoseconds
        guard start < deadline else { return false }
        let stallLimit: UInt64 = 450_000_000
        var limit = min(hardDeadline, start + stallLimit)
        var previous: Set<CGWindowID>?
        while shouldContinue() {
            guard DispatchTime.now().uptimeNanoseconds < limit,
                  !minimizing || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  spaceResolver.activeSpaceIDs() == spaces else { return false }
            let onScreen = spaceResolver.onScreenWindowIDs(for: pid)
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < limit, shouldContinue() else { return false }
            let pending = minimizing ? tracked.intersection(onScreen) : tracked.subtracting(onScreen)
            guard !confirmed.isSubset(of: pending) else { return false }
            if let previous {
                guard pending.isSubset(of: previous) else { return false }
                if pending.isEmpty {
                    deadline = min(hardDeadline, deadline + (now - start))
                    return true
                }
                if pending.count < previous.count { limit = min(hardDeadline, now + stallLimit) }
            } else if pending.isEmpty {
                // 读取下一扇窗口的 AX 状态可能耗时 400ms。首帧中已确认还原的窗口
                // 若已全部可见，允许复读一次。不能据此确认未应答的写入或延长其预算。
                return !minimizing && pendingWrite == nil
            }
            previous = pending
            // 多窗串行动画期间减少全屏窗口列表查询。只剩一扇时恢复原精度，等待不超出剩余预算。
            let interval: UInt64 = pending.count > 1 ? 100_000_000 : 50_000_000
            Thread.sleep(forTimeInterval: Double(min(interval, limit - now)) / 1_000_000_000)
        }
        return false
    }

    private let spaceResolver: SpaceWindowResolver
    private let minimizedRegistry: MinimizedWindowSpaceRegistry
    private var closeCacheLock = os_unfair_lock_s()
    private var cachedCloseButtons: [CGWindowID: (pid: pid_t, button: AXUIElement, expiresAt: TimeInterval)] = [:]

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

        return discovery.isActionable ? discovery : nil
    }

    public func minimizeManagedWindows(
        pid: pid_t,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        guard shouldContinue(), pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, !app.isHidden else { return nil }
        if let prefetchedMinimize {
            guard prefetchedMinimize.pid == pid, prefetchedMinimize.currentSpaceOnly,
                  prefetchedMinimize.scope == .allWindows else { return nil }
        }
        let batch = minimizedRegistry.beginManagedBatch(pid: pid)
        defer { minimizedRegistry.endManagedBatch(pid: pid, batch: batch) }
        let result = minimizeWindows(
            pid: pid, scope: .allWindows, currentSpaceOnly: true, prefetched: prefetchedMinimize,
            managedBatch: batch, shouldContinue: {
                shouldContinue() && self.minimizedRegistry.isCurrent(pid: pid, batch: batch)
                    && !app.isTerminated && !app.isHidden
            }
        )
        guard result.succeeded else { return nil }
        return FlipReceipt(pid: pid, appliedAction: .minimize, minimizedAXWindows: result.minimizedWindows)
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
                    if minimizeWindowWithStatus(
                        window, timeout: Self.windowActionTimeout, pid: receipt.pid, shouldContinue: shouldContinue
                    ) == .succeeded {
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
        prefetchMinimizedWindowsForRestore(
            pid: pid, currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue
        ) ?? []
    }

    public func prefetchMinimizedWindowsForRestore(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        guard shouldContinue(), pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, !app.isHidden else { return nil }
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

        let targetSpaces: Set<UInt64> = [resolved.targetSpaceID]
        // 原生 Dock 可以在预取后切到目标桌面。无论是否已经切换，都不能波及其他组。
        let active = spaceResolver.activeSpaceIDs()
        guard active == resolved.sourceSpaceIDs || active.contains(resolved.targetSpaceID) else { return .cancelled }
        let verified = resolved.targetSpaceMinimizedWindows
        guard verified.allSatisfy({ belongsToSpaces($0, pid: pid, spaces: targetSpaces) }) else { return .cancelled }
        return restoreWindows(
            pid: pid, windows: verified, restoreAll: true, spaces: targetSpaces,
            focusOnCurrentSpace: false, shouldContinue: shouldContinue
        )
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
            guard shouldContinue() else { return nil }
            usleep(35_000)
            guard shouldContinue() else { return nil }
            windowsRef = nil
            listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
            candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []
        }

        guard shouldContinue(), !candidates.isEmpty else { return nil }

        let activeSpaces = spaceResolver.activeSpaceIDs()
        guard !activeSpaces.isEmpty else { return nil }
        var minimizedEntries: [(window: AXUIElement, spaceID: UInt64?)] = []
        minimizedEntries.reserveCapacity(candidates.count)

        for window in candidates {
            guard shouldContinue() else { return nil }
            let status = inspectWindowEligibility(window, shouldContinue: shouldContinue)
            // 只要存在未最小化的正常窗口或不能确认状态，交给原生 Dock。
            if status == .ignored { continue }
            guard status == .minimized, shouldContinue() else { return nil }

            let wid = spaceResolver.windowID(for: window)
            let liveSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
            guard liveSpaces.isDisjoint(with: activeSpaces) else { return nil }
            let resolvedSpace = liveSpaces.min()
                ?? minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window)
            if let sid = resolvedSpace, activeSpaces.contains(sid) { return nil }
            minimizedEntries.append((window: window, spaceID: resolvedSpace))
        }

        guard shouldContinue(), !minimizedEntries.isEmpty else { return nil }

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
            sourceSpaceIDs: activeSpaces,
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
        guard shouldContinue() else { return .cancelled }

        if pid == ProcessInfo.processInfo.processIdentifier {
            let restored = restoreSelfMinimizedWindows(
                restoreAll: restoreAll, currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue
            )
            return MinimizedRestoreResult(restoredAny: restored, expectedFrontWindow: nil, shouldReplayClick: shouldContinue())
        }
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, !app.isHidden else { return .cancelled }

        let spaces = currentSpaceOnly ? spaceResolver.activeSpaceIDs() : nil
        guard spaces?.isEmpty != true else { return .cancelled }
        guard let windows = prefetchedWindows ?? discoverMinimizedWindows(
            pid: pid, currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue
        ), shouldContinue() else { return .cancelled }
        guard !windows.isEmpty else {
            // AX 已明确确认当前桌面无最小化窗口（WindowServer 中的离屏窗口可能是关闭后缓存的隐藏窗，如微信/Electron）。
            // 只要当前仍停留在原桌面且目标在本桌面无可见窗口，就允许交回原生 Dock 处理（重开窗口或切去其他桌面）。
            guard let spaces else { return .cancelled }
            guard spaceResolver.activeSpaceIDs() == spaces,
                  spaceResolver.onScreenWindowIDs(for: pid).isEmpty,
                  shouldContinue() else { return .cancelled }
            return MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
        }
        // 按下到抬起之间可能已切换桌面或移动窗口。仅复核窗口归属，避免重复读取 AX 属性。
        if let spaces, prefetchedWindows != nil {
            guard windows.allSatisfy({ belongsToSpaces($0, pid: pid, spaces: spaces, allowManual: true) }) else {
                return .cancelled
            }
        }
        return restoreWindows(
            pid: pid, windows: windows, restoreAll: restoreAll, spaces: spaces,
            focusOnCurrentSpace: currentSpaceOnly, shouldContinue: shouldContinue
        )
    }

    private func belongsToSpaces(
        _ window: AXUIElement, pid: pid_t, spaces: Set<UInt64>, allowManual: Bool = false,
        knownID: CGWindowID? = nil
    ) -> Bool {
        let wid = knownID ?? spaceResolver.windowID(for: window)
        let live = wid.map { spaceResolver.spaces(for: $0) } ?? []
        if !live.isEmpty { return !live.isDisjoint(with: spaces) }
        if let recorded = minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window) {
            return spaces.contains(recorded)
        }
        // 手动最小化可能丢失 Space 标签。仅在仍能识别该窗且没有其他桌面窗口时兼容。
        guard allowManual, let wid else { return false }
        let scan = spaceResolver.scanWindowServerSpaces(for: pid)
        return scan.activeSpaceIDs == spaces && !scan.hasWindowOnOtherSpace && scan.allLayerZeroWindowIDs.contains(wid)
    }

    /// 对照当前进程的 AX 列表与 WindowServer 快照。不能仅凭旧的窗口编号认领用户的窗口。
    private func managedCandidates(
        pid: pid_t, activeSpaces: Set<UInt64>, restoring: Bool, shouldContinue: () -> Bool
    ) -> (windows: [CGWindowID: AXUIElement], unverified: Set<CGWindowID>)? {
        guard shouldContinue(), !activeSpaces.isEmpty else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.appActionTimeout)
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
              let windows = list as? [AXUIElement],
              !windows.contains(where: { CFEqual($0, app) }) else { return nil }
        // 下方逐窗复核实时桌面归属，这里只需核对窗口编号，不重复查所有离屏窗口的桌面。
        guard shouldContinue(), spaceResolver.activeSpaceIDs() == activeSpaces else { return nil }
        let onScreen = spaceResolver.onScreenWindowIDs(for: pid)
        let allIDs = spaceResolver.allLayerZeroWindowIDs(for: pid, fallback: onScreen)
        // 部分应用的保存表单只作为焦点对象出现，不在普通窗口列表中。
        func blocksAction(_ value: CFTypeRef?) -> Bool {
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID(),
                  !windows.contains(where: { CFEqual($0, value) }) else { return false }
            let status = inspectWindowEligibility(value as! AXUIElement, shouldContinue: shouldContinue)
            return status == .modal || status == .uncertain
        }
        guard shouldContinue() else { return nil }
        var focused: CFTypeRef?
        let focusResult = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused)
        if !shouldContinue() || Self.isTransientError(focusResult) || blocksAction(focused) { return nil }
        // AXFocusedWindow 可能仍是文档本身。保存框内控件的 AXTopLevelUIElement 才是附着的 AXSheet。
        guard shouldContinue() else { return nil }
        var control: CFTypeRef?
        let controlResult = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &control)
        if !shouldContinue() || Self.isTransientError(controlResult) { return nil }
        if let control, CFGetTypeID(control) == AXUIElementGetTypeID() {
            let element = control as! AXUIElement
            AXUIElementSetMessagingTimeout(element, Self.windowActionTimeout)
            var top: CFTypeRef?
            let topResult = AXUIElementCopyAttributeValue(element, kAXTopLevelUIElementAttribute as CFString, &top)
            if !shouldContinue() || Self.isTransientError(topResult) || blocksAction(top) { return nil }
        }
        var seen = Set<CGWindowID>()
        var candidates: [CGWindowID: AXUIElement] = [:]
        // 一方仍报告该窗、另一方暂时没有编号时，既不展开也不当成关闭，留待下次点击重新确认。
        var unverified = restoring ? allIDs : []
        for window in windows {
            guard shouldContinue() else { return nil }
            let wid = spaceResolver.windowID(for: window)
            if let wid { unverified.remove(wid) }
            let spaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
            if !spaces.isEmpty && spaces.isDisjoint(with: activeSpaces) { continue }
            guard shouldContinue() else { return nil }
            let status = inspectWindowEligibility(window, shouldContinue: shouldContinue)
            if status == .modal || status == .uncertain { return nil }
            if let wid, !seen.insert(wid).inserted {
                candidates.removeValue(forKey: wid)
                continue
            }
            guard let wid, spaceResolver.ownerPID(of: window) == pid,
                  status == (restoring ? .minimized : .eligible) else { continue }
            guard !spaces.isEmpty, allIDs.contains(wid) else {
                if restoring { unverified.insert(wid) }
                continue
            }
            guard restoring || onScreen.contains(wid) else { continue }
            candidates[wid] = window
        }
        return (candidates, unverified)
    }

    public func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult {
        guard shouldContinue(), pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              minimizedRegistry.hasManagedWindows(pid: pid),
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, !app.isHidden
        else { return .cancelled }
        let spaces = spaceResolver.activeSpaceIDs()
        let records = minimizedRegistry.managedWindows(for: pid, in: spaces)
        guard !records.isEmpty,
              let candidates = managedCandidates(pid: pid, activeSpaces: spaces, restoring: true, shouldContinue: shouldContinue),
              shouldContinue(), spaces == spaceResolver.activeSpaceIDs() else { return .cancelled }

        var targets: [CGWindowID: MinimizedWindowSpaceRegistry.ManagedWindow] = [:]
        for record in records {
            guard !candidates.unverified.contains(record.id) else { continue }
            guard let live = candidates.windows[record.id], CFEqual(live, record.element) else {
                minimizedRegistry.relinquish(pid: pid, batch: record.batch, element: record.element)
                continue
            }
            let liveSpaces = spaceResolver.spaces(for: record.id)
            if liveSpaces.isEmpty { continue }
            guard liveSpaces.contains(record.space) else {
                minimizedRegistry.relinquish(pid: pid, batch: record.batch, element: record.element)
                continue
            }
            targets[record.id] = record
        }
        guard !targets.isEmpty else { return .cancelled }
        return restoreWindows(
            pid: pid, windows: targets.values.map(\.element), restoreAll: true, spaces: spaces,
            focusOnCurrentSpace: true,
            managedTarget: { window, id in
                guard let id, let record = targets[id],
                      CFEqual(window, record.element), self.spaceResolver.activeSpaceIDs() == spaces,
                      self.spaceResolver.ownerPID(of: window) == pid, !app.isTerminated, !app.isHidden,
                      self.spaceResolver.spaces(for: id).contains(record.space) else { return false }
                return self.minimizedRegistry.stillManaged(record, pid: pid)
            },
            shouldContinue: shouldContinue
        )
    }

    private func restoreWindows(
        pid: pid_t, windows: [AXUIElement], restoreAll: Bool, spaces: Set<UInt64>?,
        focusOnCurrentSpace: Bool, managedTarget: ((AXUIElement, CGWindowID?) -> Bool)? = nil,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        let order = minimizedRegistry.restoreOrder(for: pid, in: spaces) { hint in
            guard managedTarget == nil, focusOnCurrentSpace, spaces?.contains(hint.space) == true,
                  shouldContinue(), let window = windows.first(where: { CFEqual($0, hint.element) }),
                  spaceResolver.ownerPID(of: window) == pid, spaceResolver.windowID(for: window) == hint.id,
                  spaceResolver.spaces(for: hint.id).contains(hint.space) else { return false }
            return inspectWindowEligibility(window, requireMinimizedState: true) == .minimized
        }
        let ordered = Self.orderedWindowsForRestore(
            currentMinimized: windows,
            recordedFrontToBack: order,
            equals: { CFEqual($0, $1) }
        )
        let targetFrontToBack = restoreAll ? ordered : Array(ordered.prefix(1))
        guard !targetFrontToBack.isEmpty,
              !focusOnCurrentSpace || spaceResolver.activeSpaceIDs() == spaces else { return .cancelled }

        // 从后向前发送还原请求。多窗展开时延后校验顶窗，避免与动画完成顺序竞争。
        let perWindowTimeout = (targetFrontToBack.count > 1) ? Self.batchWindowActionTimeout : Self.windowActionTimeout
        let batchStartNs = DispatchTime.now().uptimeNanoseconds
        var deadline = batchStartNs + Self.batchBudgetNanoseconds(for: targetFrontToBack.count)
        var restoredElements: [AXUIElement] = []
        restoredElements.reserveCapacity(targetFrontToBack.count)
        var restoredWindowIDs = Set<CGWindowID>()
        var consecutiveTimeouts = 0
        var nextVerification = 1
        var abortedOrTimedOut = false

        for window in targetFrontToBack.reversed() {
            guard shouldContinue() else {
                abortedOrTimedOut = true
                break
            }
            if targetFrontToBack.count > 1, DispatchTime.now().uptimeNanoseconds >= deadline {
                abortedOrTimedOut = true
                break
            }
            AXUIElementSetMessagingTimeout(window, perWindowTimeout)
            var id = spaceResolver.windowID(for: window)
            func awaitProgress(pendingWrite: CGWindowID? = nil) -> Bool {
                guard focusOnCurrentSpace, let spaces else { return false }
                return waitForAnimations(
                    pid: pid, confirmed: restoredWindowIDs, pendingWrite: pendingWrite, minimizing: false, spaces: spaces,
                    deadline: &deadline, hardDeadline: batchStartNs + Self.animationBatchLimitNs, shouldContinue: shouldContinue
                )
            }
            if let managedTarget {
                var status = id == nil ? .uncertain : inspectWindowEligibility(window)
                if status == .uncertain, awaitProgress() {
                    guard shouldContinue(), DispatchTime.now().uptimeNanoseconds < deadline,
                          spaceResolver.activeSpaceIDs() == spaces else {
                        abortedOrTimedOut = true
                        break
                    }
                    id = spaceResolver.windowID(for: window)
                    status = inspectWindowEligibility(window)
                }
                if status == .modal { abortedOrTimedOut = true; break }
                guard status == .minimized, managedTarget(window, id) else { continue }
            } else if let spaces {
                // 首窗或后续窗口的编号都可能短暂丢失。只凭旧记录不能确认窗口仍在原桌面。
                if id == nil {
                    _ = awaitProgress()
                    guard shouldContinue(), let liveID = spaceResolver.windowID(for: window),
                          inspectWindowEligibility(window) == .minimized else {
                        abortedOrTimedOut = true
                        continue
                    }
                    id = liveID
                }
                // 批量动画中，单个窗口可能已移走，但当前活跃桌面本身没变。
                guard spaceResolver.ownerPID(of: window) == pid,
                      belongsToSpaces(window, pid: pid, spaces: spaces, allowManual: focusOnCurrentSpace, knownID: id)
                else {
                    abortedOrTimedOut = true
                    continue
                }
            }
            guard shouldContinue(), !focusOnCurrentSpace || spaceResolver.activeSpaceIDs() == spaces else {
                abortedOrTimedOut = true
                break
            }
            let err = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            var confirmed = err == .success
            if err == .cannotComplete, restoredElements.count >= nextVerification,
               consecutiveTimeouts == 0, focusOnCurrentSpace, let spaces {
                // 同一批可能分段播放动画。上次核验成功后，还需另两次正常应答才允许新的核验。
                let waited = awaitProgress(pendingWrite: id)
                guard shouldContinue(), spaceResolver.activeSpaceIDs() == spaces else {
                    abortedOrTimedOut = true
                    break
                }
                confirmed = confirmTimedOutWrite(
                    window, id: id, pid: pid, activeSpaces: spaces, minimized: false,
                    waitedForAnimation: waited, deadline: deadline, shouldContinue: shouldContinue
                )
                nextVerification = confirmed ? restoredElements.count + 3 : .max
            }
            if confirmed {
                restoredElements.append(window)
                if let id { restoredWindowIDs.insert(id) }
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

        // 逆序写入时，最后成功的窗口是已展开窗口中原先最前的一个。
        guard let front = restoredElements.last else { return .cancelled }
        minimizedRegistry.removeRestored(pid: pid, windowIDs: restoredWindowIDs, elements: restoredElements)
        let mayFocus = shouldContinue() && (!focusOnCurrentSpace || spaceResolver.activeSpaceIDs() == spaces)
        if mayFocus && focusOnCurrentSpace {
            _ = spaceResolver.focusWindowOnCurrentSpace(
                pid: pid, window: front, windowID: spaceResolver.windowID(for: front),
                raiseWindow: restoredElements.count == 1
            )
        }
        let expectedFront = (mayFocus && !abortedOrTimedOut && restoredElements.count > 1) ? front : nil
        var result = MinimizedRestoreResult(restoredAny: true, expectedFrontWindow: expectedFront)
        result.restoredWindowIDs = restoredWindowIDs
        return result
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
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let currentWindows = windowsRef as? [AXUIElement],
              currentWindows.contains(where: { CFEqual($0, expectedFrontWindow) }) else { return }
        let currentTop = currentWindows.first { win in
            guard currentSpaceOnly else { return true }
            guard let wid = spaceResolver.windowID(for: win) else { return false }
            return onScreenIDs.contains(wid)
        }
        guard let currentTop, !CFEqual(currentTop, expectedFrontWindow) else { return }

        guard shouldContinue() else { return }
        AXUIElementSetMessagingTimeout(expectedFrontWindow, 0.25)
        var minimizedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(expectedFrontWindow, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
              (minimizedRef as? NSNumber)?.boolValue == false,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }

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

    private func discoverMinimizedWindows(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, Self.appActionTimeout)

        var windowsRef: CFTypeRef?
        var listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        if listErr == .cannotComplete {
            guard shouldContinue() else { return nil }
            usleep(35_000)
            guard shouldContinue() else { return nil }
            windowsRef = nil
            listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        }

        guard shouldContinue(), listErr == .success, let candidates = windowsRef as? [AXUIElement],
              !candidates.contains(where: { CFEqual($0, axApp) }) else { return nil }
        guard !candidates.isEmpty else { return [] }

        let spaceScan: WindowServerSpaceScan? = currentSpaceOnly
            ? spaceResolver.scanWindowServerSpaces(for: pid)
            : nil
        guard spaceScan?.activeSpaceIDs.isEmpty != true else { return nil }

        var minimizedWindows: [AXUIElement] = []
        var uncertain = false
        minimizedWindows.reserveCapacity(candidates.count)
        for window in candidates {
            guard shouldContinue() else { return nil }
            guard let minimized = isWindowMinimized(window, shouldContinue: shouldContinue) else {
                uncertain = true
                break
            }
            guard minimized else { continue }
            if let scan = spaceScan {
                let wid = spaceResolver.windowID(for: window)
                let recordedSpace = minimizedRegistry.recordedSpaceID(for: pid, windowID: wid, element: window)
                guard wid != nil || recordedSpace != nil else {
                    uncertain = true
                    continue
                }
                let winSpaces = wid.map { spaceResolver.spaces(for: $0) } ?? []
                guard SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                    windowSpaces: winSpaces,
                    activeSpaces: scan.activeSpaceIDs,
                    recordedSpace: recordedSpace,
                    hasWindowOnOtherSpace: scan.hasWindowOnOtherSpace
                ) else {
                    if winSpaces.isEmpty && recordedSpace == nil { uncertain = true }
                    continue
                }
            }
            minimizedWindows.append(window)
        }
        guard shouldContinue() else { return nil }
        return uncertain && minimizedWindows.isEmpty ? nil : minimizedWindows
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
            var restoredAny = false
            for window in targets {
                guard shouldContinue() else { break }
                window.deminiaturize(nil)
                restoredAny = true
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
            if restoredAny && shouldContinue() {
                nsApp.activate(ignoringOtherApps: true)
            }
            return restoredAny
        }

        if Thread.isMainThread {
            return performOnMain()
        } else {
            return DispatchQueue.main.sync { performOnMain() }
        }
    }

    private func isWindowMinimized(_ window: AXUIElement, shouldContinue: () -> Bool) -> Bool? {
        AXUIElementSetMessagingTimeout(window, Self.windowActionTimeout)

        // 单属性极速判定：先仅查 kAXMinimizedAttribute（跳过无关的 AXFullScreen），仅命中最小化时校验 Role
        var minimizedRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedRef)
        if result == .attributeUnsupported { return false }
        guard result == .success, let isMinimized = (minimizedRef as? NSNumber)?.boolValue else { return nil }
        guard isMinimized else { return false }

        var roleRef: CFTypeRef?
        guard shouldContinue(), AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String else { return nil }
        return role == kAXWindowRole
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
                    var minimizedIDs: [CGWindowID] = []
                    // 从后向前最小化，保证原最前窗口最后收起并留在 macOS 最小化栈顶
                    for window in targets.reversed() {
                        guard shouldContinue() else { break }
                        let wid = CGWindowID(window.windowNumber)
                        window.miniaturize(nil)
                        if wid != 0 { minimizedIDs.append(wid) }
                    }
                    guard !minimizedIDs.isEmpty else { return nil }
                    if let spaceID = primarySpaceID {
                        minimizedRegistry.recordMinimizedWindowIDs(
                            pid: selfPID,
                            spaceID: spaceID,
                            frontToBackWindowIDs: Array(minimizedIDs.reversed())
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
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
        if app.hide() {
            return true
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
        return AXUIElementSetAttributeValue(axApp, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success
    }

    private struct MinimizeOutcome {
        let succeeded: Bool
        let minimizedWindows: [AXUIElement]
        let allowFallbackToHide: Bool
    }

    private func minimizeWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        prefetched: PrefetchedMinimizeSnapshot?,
        managedBatch: MinimizedWindowSpaceRegistry.ManagedBatch? = nil,
        shouldContinue: () -> Bool
    ) -> MinimizeOutcome {
        guard shouldContinue() else {
            return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, Self.appActionTimeout)

        let discovery = prefetched ?? discoverMinimizableWindows(
            for: axApp, pid: pid, scope: scope,
            currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue
        )
        let cancelled = MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        let activeSpaces = spaceResolver.activeSpaceIDs()
        guard shouldContinue(),
              !currentSpaceOnly || (!activeSpaces.isEmpty && activeSpaces == discovery.activeSpaceIDs)
        else { return cancelled }

        var targetWindows = discovery.eligibleWindows
        if managedBatch != nil {
            guard !targetWindows.isEmpty,
                  let candidates = managedCandidates(
                    pid: pid, activeSpaces: activeSpaces, restoring: false, shouldContinue: shouldContinue
                  ) else { return cancelled }
            var selected = Set<CGWindowID>()
            targetWindows = targetWindows.filter { window in
                guard let wid = spaceResolver.windowID(for: window), let live = candidates.windows[wid],
                      CFEqual(live, window), selected.insert(wid).inserted else { return false }
                return true
            }
            guard !targetWindows.isEmpty else { return cancelled }
        }
        if prefetched != nil, scope == .frontWindowOnly, let target = targetWindows.first {
            var focused: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focused)
            if Self.isTransientError(result) { return cancelled }
            if result == .success, let focused, !CFEqual(target, focused) { return cancelled }
        }
        let fallbackSpaceID = spaceResolver.primaryActiveSpaceID()
        var preMinimizeWindowInfo: [(window: AXUIElement, wid: CGWindowID?, spaceID: UInt64?)] = []
        preMinimizeWindowInfo.reserveCapacity(targetWindows.count)
        for window in targetWindows {
            let wid = spaceResolver.windowID(for: window)
            let cached = wid.flatMap { discovery.windowSpacesByID[$0] }
            // 已预取的窗口在抬起前可能移走。重新核对归属，不沿用旧的桌面编号。
            let live = wid.map { spaceResolver.spaces(for: $0) } ?? []
            if currentSpaceOnly {
                guard let wid, cached != nil else { return cancelled }
                if live.isEmpty {
                    guard spaceResolver.onScreenWindowIDs(for: pid).contains(wid) else { return cancelled }
                } else if live.isDisjoint(with: activeSpaces) {
                    return cancelled
                }
            }
            let knownSpace = live.intersection(activeSpaces).min() ?? live.min() ?? cached ?? fallbackSpaceID
            preMinimizeWindowInfo.append((window, wid, knownSpace))
        }
        guard shouldContinue() else { return cancelled }

        // 从后向前逐窗检查取消信号。中途切走或暂停时，仅记录已成功收起的窗口。
        let perWindowTimeout = (targetWindows.count > 1) ? Self.batchWindowActionTimeout : Self.windowActionTimeout
        let batchStartNs = DispatchTime.now().uptimeNanoseconds
        var deadline = batchStartNs + Self.batchBudgetNanoseconds(for: targetWindows.count)
        var minimizedBackToFront: [(window: AXUIElement, wid: CGWindowID?, spaceID: UInt64?)] = []
        minimizedBackToFront.reserveCapacity(targetWindows.count)
        var unconfirmedInFront: [CGWindowID: [MinimizedWindowSpaceRegistry.OrderHint]] = [:]
        var consecutiveTimeouts = 0
        var nextVerification = 1
        var interrupted = false

        writeBatch: for info in preMinimizeWindowInfo.reversed() {
            if targetWindows.count > 1, DispatchTime.now().uptimeNanoseconds >= deadline {
                interrupted = true
                break
            }
            func awaitProgress(pendingWrite: CGWindowID? = nil) -> Bool {
                waitForAnimations(
                    pid: pid, confirmed: Set(minimizedBackToFront.compactMap(\.wid)),
                    pendingWrite: pendingWrite, minimizing: true, spaces: activeSpaces, deadline: &deadline,
                    hardDeadline: batchStartNs + Self.animationBatchLimitNs, shouldContinue: shouldContinue
                )
            }
            if managedBatch != nil {
                guard shouldContinue(), spaceResolver.activeSpaceIDs() == activeSpaces else { break }
                var currentID = spaceResolver.windowID(for: info.window)
                var status = currentID == nil ? .uncertain : inspectWindowEligibility(info.window, requireMinimizedState: true)
                if status == .uncertain, awaitProgress() {
                    currentID = spaceResolver.windowID(for: info.window)
                    status = inspectWindowEligibility(info.window, requireMinimizedState: true)
                }
                guard let id = info.wid, let space = info.spaceID,
                      spaceResolver.ownerPID(of: info.window) == pid,
                      currentID == id, spaceResolver.activeSpaceIDs() == activeSpaces,
                      spaceResolver.spaces(for: id).contains(space) else { continue }
                if status == .modal || status == .uncertain { break }
                guard status == .eligible else { continue }
            } else if currentSpaceOnly {
                guard let id = info.wid, spaceResolver.ownerPID(of: info.window) == pid else {
                    interrupted = true
                    continue
                }
                // 仅重查已知编号的实时归属，不在每扇窗上重复整批 AX 查询。
                let live = spaceResolver.spaces(for: id)
                guard live.isEmpty ? spaceResolver.onScreenWindowIDs(for: pid).contains(id)
                                   : !live.isDisjoint(with: activeSpaces) else {
                    interrupted = true
                    continue
                }
            }
            if currentSpaceOnly && spaceResolver.activeSpaceIDs() != activeSpaces {
                interrupted = true
                break
            }
            var result = minimizeWindowWithStatus(
                info.window, timeout: perWindowTimeout, pid: pid, shouldContinue: shouldContinue
            )
            if result == .writeTimedOut, minimizedBackToFront.count >= nextVerification,
               consecutiveTimeouts == 0, currentSpaceOnly, !discovery.isUncertain {
                let waited = awaitProgress(pendingWrite: info.wid)
                guard shouldContinue(), spaceResolver.activeSpaceIDs() == activeSpaces else {
                    interrupted = true
                    break
                }
                if confirmTimedOutWrite(
                    info.window, id: info.wid, pid: pid, activeSpaces: activeSpaces,
                    expectedSpace: info.spaceID, minimized: true, waitedForAnimation: waited, deadline: deadline,
                    shouldContinue: shouldContinue
                ) {
                    result = .succeeded
                    nextVerification = minimizedBackToFront.count + 3
                } else {
                    nextVerification = .max
                }
            }
            switch result {
            case .succeeded:
                minimizedBackToFront.append(info)
                consecutiveTimeouts = 0
            case .timedOut, .writeTimedOut:
                // 写入与短读回都可能错过动画。只保留相对于已确认邻窗的位置，
                // 不将超时窗口计入成功回执、桌面归属或智能模式的可还原窗口。
                if result == .writeTimedOut, currentSpaceOnly, managedBatch == nil,
                   let behind = minimizedBackToFront.last?.wid, let id = info.wid, let space = info.spaceID {
                    unconfirmedInFront[behind, default: []].append(.init(id: id, element: info.window, space: space))
                }
                consecutiveTimeouts += 1
                interrupted = true
            case .cancelled:
                interrupted = true
                break writeBatch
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
            minimizedRegistry.recordMinimizedBatch(
                pid: pid, frontToBack: minimizedFrontToBackInfo.map { ($0.wid, $0.window, $0.spaceID) },
                managedBatch: managedBatch, unconfirmedInFront: unconfirmedInFront
            )
            if let batch = managedBatch, shouldContinue() {
                batch.observation = spaceResolver.observeManagedWindows(
                    pid: pid, windows: minimizedFrontToBack, shouldContinue: shouldContinue
                ) { [weak minimizedRegistry, weak batch] window in
                    guard let batch else { return }
                    minimizedRegistry?.relinquish(pid: pid, batch: batch, element: window)
                }
            }
            return MinimizeOutcome(succeeded: true, minimizedWindows: minimizedFrontToBack, allowFallbackToHide: false)
        }

        // 若目标应用正在忙于多窗动画（AX 超时）或窗口已处于最小化状态，绝不误降级为隐藏（⌘H）
        if managedBatch != nil || discovery.isUncertain || interrupted {
            return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }
        if discovery.eligibleWindows.isEmpty && discovery.hasAlreadyMinimizedWindow && !discovery.hasFullScreenWindow {
            return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: false)
        }

        // 若窗口级 AX 最小化未命中（如自定义标题栏的 Electron / 微信 / Qt 应用，或冷启动尚未返回窗口列表），
        // 且当前并非原生全屏窗口，则通过应用原生菜单栏「窗口 → 最小化 (⌘M / ⌥⌘M)」触发真正的 Dock 最小化；
        // 当开启「仅操作当前桌面窗口」且其他桌面存在窗口时，禁止触发跨桌面的 ⌥⌘M（全部最小化），仅允许单窗 ⌘M。
        let allowAllMenuShortcut = !(currentSpaceOnly && discovery.hasWindowOnOtherSpace)
        if !discovery.hasFullScreenWindow, shouldContinue() {
            switch minimizeViaMenuBar(
                for: axApp, pid: pid, scope: scope, allowAllShortcut: allowAllMenuShortcut, shouldContinue: shouldContinue
            ) {
            case .succeeded:
                return MinimizeOutcome(succeeded: true, minimizedWindows: targetWindows, allowFallbackToHide: false)
            case .timedOut, .writeTimedOut, .cancelled:
                return cancelled
            case .failed:
                break
            }
        }

        // “仅最前窗”不能因一个窗口无法最小化而连带隐藏同屏或另一块屏幕上的其他窗口。
        let canFallbackToHide = shouldContinue() && allowAllMenuShortcut
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            && (scope != .frontWindowOnly || spaceResolver.onScreenWindowIDs(for: pid).count == 1)
        return MinimizeOutcome(succeeded: false, minimizedWindows: [], allowFallbackToHide: canFallbackToHide)
    }

    /// 按范围走最少 IPC 的窗口发现策略（单次 IPC 覆盖 98% 场景，仅异常/冷启动时按需回退补查）
    private func discoverMinimizableWindows(
        for axApp: AXUIElement,
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot {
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
        var isUncertain = false

        func snapshot(_ windows: [AXUIElement]) -> PrefetchedMinimizeSnapshot {
            PrefetchedMinimizeSnapshot(
                pid: pid, scope: scope, currentSpaceOnly: currentSpaceOnly, eligibleWindows: windows,
                hasFullScreenWindow: hasFullScreenWindow, hasAlreadyMinimizedWindow: hasAlreadyMinimizedWindow,
                hasWindowOnOtherSpace: hasWindowOnOtherSpace, windowSpacesByID: windowSpacesByID,
                activeSpaceIDs: activeSpaces, isUncertain: isUncertain
            )
        }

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
                    let resolvedSpace = winSpaces.lazy.filter(activeSpaces.contains).min() ?? primarySpaceID
                    if let sid = resolvedSpace, sid > 0 {
                        windowSpacesByID[wid] = sid
                    }
                }
            } else if !winSpaces.isEmpty {
                hasWindowOnOtherSpace = true
            } else {
                isUncertain = true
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
                guard shouldContinue() else { return snapshot([]) }
                var value: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(axApp, attr, &value)
                if Self.isTransientError(result) {
                    isUncertain = true
                    return snapshot([])
                }
                guard result == .success, let raw = value,
                      CFGetTypeID(raw) == AXUIElementGetTypeID() else { continue }
                let win = raw as! AXUIElement
                guard shouldContinue() else { return snapshot([]) }
                let status = inspectWindowEligibility(win, shouldContinue: shouldContinue)
                if status == .minimized {
                    hasAlreadyMinimizedWindow = evaluateSpaceForMinimizedWindow(win)
                    continue
                }
                // 已找到焦点窗时，不得改为收起其后方或另一块显示器上的窗口。
                guard evaluateSpaceForVisibleWindow(win), status == .eligible || status == .fullScreen else {
                    isUncertain = true
                    return snapshot([])
                }
                hasFullScreenWindow = status == .fullScreen
                return snapshot(hasFullScreenWindow ? [] : [win])
            }
        }

        // 2. allWindows 极速路径（或 frontWindowOnly 回退）：先 1 次 IPC 拉取 kAXWindowsAttribute
        guard shouldContinue() else { return snapshot([]) }
        var windowsRef: CFTypeRef?
        var listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        var candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []

        // 每次 AX 读取都可能等到超时。用户已发起新操作时，不再串行追加兼容查询。
        func appendFocusedAndMainIfNeeded() {
            for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
                guard shouldContinue() else { return }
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
                guard shouldContinue() else { return snapshot([]) }
                usleep(35_000)
                guard shouldContinue() else { return snapshot([]) }
                windowsRef = nil
                listErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
                candidates = (listErr == .success) ? (windowsRef as? [AXUIElement] ?? []) : []
                if candidates.isEmpty {
                    appendFocusedAndMainIfNeeded()
                }
            }
        }

        isUncertain = Self.isTransientError(listErr)

        var eligible: [AXUIElement] = []
        eligible.reserveCapacity(candidates.count)
        for window in candidates {
            guard shouldContinue() else { break }
            let status = inspectWindowEligibility(window, shouldContinue: shouldContinue)
            if status == .modal {
                // 已明确在其他桌面的对话框不影响本桌面。当前确认任务或无法判断的附属表单需要保留。
                if currentSpaceOnly, let id = spaceResolver.windowID(for: window) {
                    let spaces = spaceResolver.spaces(for: id)
                    if !spaces.isEmpty && spaces.isDisjoint(with: activeSpaces) {
                        hasWindowOnOtherSpace = true
                        continue
                    }
                }
                isUncertain = true
                return snapshot([])
            }
            if status == .ignored {
                // 仍可收起同一应用的正常窗口，但不能仅凭工具面板触发隐藏。
                isUncertain = true
                continue
            }
            if status == .uncertain {
                isUncertain = true
                break
            }
            if status == .minimized {
                if evaluateSpaceForMinimizedWindow(window) { hasAlreadyMinimizedWindow = true }
                continue
            }
            guard evaluateSpaceForVisibleWindow(window) else { continue }
            if status == .fullScreen {
                hasFullScreenWindow = true
                if scope == .frontWindowOnly { break }
            }
            if status == .eligible {
                eligible.append(window)
                if scope == .frontWindowOnly { break }
            }
        }

        // 多窗场景下将当前焦点/主窗口置顶到索引 0，兼容部分 Electron/Chromium/Qt 应用 kAXWindows 未严格按 Z 序返回的情况
        if eligible.count > 1 {
            for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
                guard shouldContinue() else { return snapshot([]) }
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

        return snapshot(eligible)
    }

    private enum WindowEligibility {
        case eligible, fullScreen, minimized, modal, ignored, uncertain
    }

    private static func isTransientError(_ error: AXError) -> Bool {
        error.isTransient
    }

    /// 不支持批量查询时才逐项读取。超时或窗口已关闭时，不能将未知状态当成可写窗口。
    private func inspectWindowEligibility(
        _ window: AXUIElement, requireMinimizedState: Bool = false, shouldContinue: () -> Bool = { true }
    ) -> WindowEligibility {
        AXUIElementSetMessagingTimeout(window, Self.windowActionTimeout)
        var valuesRef: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(window, Self.windowEligibilityAttributeNames, [], &valuesRef)
        if Self.isTransientError(result) { return .uncertain }
        if result == .success, let values = valuesRef as? [Any], values.count == 4,
           let role = values[1] as? String {
            // 部分应用在动画中可能暂时返回 AXApplication 句柄；这不代表原窗口已关闭。
            if role == kAXApplicationRole { return .uncertain }
            if role == kAXSheetRole || (values[3] as? NSNumber)?.boolValue == true { return .modal }
            guard role == (kAXWindowRole as String) else { return .ignored }
            if requireMinimizedState && !(values[0] is NSNumber) { return .uncertain }
            if (values[0] as? NSNumber)?.boolValue == true { return .minimized }
            return (values[2] as? NSNumber)?.boolValue == true ? .fullScreen : .eligible
        }

        var fullScreen: CFTypeRef?
        var minimized: CFTypeRef?
        var role: CFTypeRef?
        var modal: CFTypeRef?
        func read(_ attribute: CFString, _ value: inout CFTypeRef?) -> Bool {
            shouldContinue() && !Self.isTransientError(AXUIElementCopyAttributeValue(window, attribute, &value))
        }
        guard read("AXFullScreen" as CFString, &fullScreen),
              read(kAXMinimizedAttribute as CFString, &minimized),
              read(kAXModalAttribute as CFString, &modal),
              read(kAXRoleAttribute as CFString, &role) else { return .uncertain }
        if (role as? String) == kAXApplicationRole { return .uncertain }
        if (role as? String) == kAXSheetRole || (modal as? NSNumber)?.boolValue == true { return .modal }
        if let role = role as? String, role != (kAXWindowRole as String) { return .ignored }
        if requireMinimizedState && (!(minimized is NSNumber) || (role as? String) != kAXWindowRole) {
            return .uncertain
        }
        if (minimized as? NSNumber)?.boolValue == true { return .minimized }
        return (fullScreen as? NSNumber)?.boolValue == true ? .fullScreen : .eligible
    }

    private enum MinimizeWindowResult {
        case succeeded
        case writeTimedOut
        case timedOut
        case cancelled
        case failed
    }

    /// 大批窗口动画中，AX 写入可能已成功，只有应答超时。每次核验只读一次，不重复写入。
    private func confirmTimedOutWrite(
        _ window: AXUIElement, id: CGWindowID?, pid: pid_t, activeSpaces: Set<UInt64>,
        expectedSpace: UInt64? = nil, minimized: Bool, waitedForAnimation: Bool,
        deadline: UInt64, shouldContinue: () -> Bool
    ) -> Bool {
        let start = DispatchTime.now().uptimeNanoseconds
        // 展开时窗口会在动画刚开始就出现在屏幕上，应用此时可能还无法应答。
        let readBudget = waitedForAnimation && !minimized ? 350_000_000 : Self.timeoutReadbackBudgetNs
        let limit = min(deadline, start + readBudget)
        guard shouldContinue(), limit > start + 1_000_000, let id, !activeSpaces.isEmpty,
              spaceResolver.ownerPID(of: window) == pid,
              !minimized || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        AXUIElementSetMessagingTimeout(window, Float(limit - start) / 1_000_000_000)
        defer { AXUIElementSetMessagingTimeout(window, Self.batchWindowActionTimeout) }
        guard spaceResolver.windowID(for: window) == id else { return false }
        let spaces = spaceResolver.spaces(for: id)
        guard !spaces.isDisjoint(with: activeSpaces), expectedSpace.map(spaces.contains) != false,
              spaceResolver.activeSpaceIDs() == activeSpaces, shouldContinue() else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now + 1_000_000 < limit else { return false }
        AXUIElementSetMessagingTimeout(window, Float(limit - now) / 1_000_000_000)
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, Self.windowEligibilityAttributeNames, [], &raw) == .success,
              let values = raw as? [Any], values.count == 4, (values[0] as? NSNumber)?.boolValue == minimized,
              values[1] as? String == kAXWindowRole, (values[2] as? NSNumber)?.boolValue != true,
              (values[3] as? NSNumber)?.boolValue != true else { return false }
        return DispatchTime.now().uptimeNanoseconds < limit && shouldContinue()
    }

    private func minimizeWindowWithStatus(
        _ window: AXUIElement, timeout: Float, pid: pid_t, shouldContinue: () -> Bool
    ) -> MinimizeWindowResult {
        func canWrite() -> Bool {
            shouldContinue() && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        AXUIElementSetMessagingTimeout(window, timeout)

        // 1. 直接尝试设置 AXMinimized = true（减少一次 IPC，同时避免部分第三方应用误报 isAttributeSettable = false）
        guard canWrite() else { return .cancelled }
        let setErr = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        if setErr == .success {
            return .succeeded
        }
        if setErr == .cannotComplete { return .writeTimedOut }
        // 目标应用主线程正忙于多窗动画/卡顿时直接上抛超时，避免再补发 3 次最小化按钮 IPC 把耗时放大 4 倍
        if Self.isTransientError(setErr) {
            return .timedOut
        }

        // 2. 兼容 Electron / Qt 等非原生窗口：触发窗口自身的最小化按钮动作
        var buttonRef: CFTypeRef?
        let btnErr = AXUIElementCopyAttributeValue(window, kAXMinimizeButtonAttribute as CFString, &buttonRef)
        if Self.isTransientError(btnErr) {
            return .timedOut
        }
        if btnErr == .success,
           let raw = buttonRef,
           CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let minButton = raw as! AXUIElement
            AXUIElementSetMessagingTimeout(minButton, timeout)
            var enabledRef: CFTypeRef?
            let enabledResult = AXUIElementCopyAttributeValue(minButton, kAXEnabledAttribute as CFString, &enabledRef)
            if Self.isTransientError(enabledResult) { return .timedOut }
            if (enabledRef as? NSNumber)?.boolValue != false {
                guard canWrite() else { return .cancelled }
                let pressErr = AXUIElementPerformAction(minButton, kAXPressAction as CFString)
                if pressErr == .success { return .succeeded }
                if Self.isTransientError(pressErr) { return .timedOut }
            }
        }

        return .failed
    }

    /// 菜单栏兜底：通过 AXMenuBar 查找并触发应用自身的「窗口 → 最小化 (⌘M)」或「全部最小化 (⌥⌘M)」菜单项
    private func minimizeViaMenuBar(
        for axApp: AXUIElement,
        pid: pid_t,
        scope: MinimizeScope,
        allowAllShortcut: Bool = true,
        shouldContinue: () -> Bool
    ) -> MinimizeWindowResult {
        // 无法读取菜单项时不要猜测快捷键，也不要把应用繁忙误判成不支持最小化。
        enum MenuReadError: Error { case unavailable }
        func read(_ element: AXUIElement, _ attribute: CFString) throws -> CFTypeRef? {
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, attribute, &value)
            if Self.isTransientError(result) { throw MenuReadError.unavailable }
            return result == .success ? value : nil
        }
        func children(_ element: AXUIElement) throws -> [AXUIElement] {
            AXUIElementSetMessagingTimeout(element, Self.menuBarActionTimeout)
            return try read(element, kAXChildrenAttribute as CFString) as? [AXUIElement] ?? []
        }

        guard shouldContinue() else { return .failed }
        do {
            guard let menuBar = try read(axApp, kAXMenuBarAttribute as CFString),
                  CFGetTypeID(menuBar) == AXUIElementGetTypeID() else { return .failed }
            let topItems = try children(menuBar as! AXUIElement)
            var single: AXUIElement?
            var all: AXUIElement?
            let preferAll = scope == .allWindows && allowAllShortcut
            // 从「帮助」向左找「窗口」，跳过苹果菜单。
            for topItem in topItems.dropFirst(topItems.count > 1 ? 1 : 0).reversed() {
                guard shouldContinue() else { return .failed }
                guard let submenu = try children(topItem).first else { continue }
                for item in try children(submenu) {
                    guard shouldContinue() else { return .failed }
                    AXUIElementSetMessagingTimeout(item, Self.menuBarActionTimeout)
                    guard let key = try read(item, kAXMenuItemCmdCharAttribute as CFString) as? String,
                          key.caseInsensitiveCompare("M") == .orderedSame,
                          let modifiers = try read(item, kAXMenuItemCmdModifiersAttribute as CFString) as? NSNumber,
                          let kind = Self.classifyMinimizeMenuShortcut(cmdChar: key, cmdModifiers: modifiers.intValue),
                          (try read(item, kAXEnabledAttribute as CFString) as? NSNumber)?.boolValue == true
                    else { continue }
                    switch kind {
                    case .all:
                        if preferAll { all = item }
                    case .single:
                        single = item
                    }
                    if preferAll ? all != nil : single != nil { break }
                }
                if single != nil || all != nil { break }
            }
            for target in [all, single].compactMap({ $0 }) {
                guard shouldContinue(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    return .cancelled
                }
                let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
                if result == .success { return .succeeded }
                if Self.isTransientError(result) { return .timedOut }
            }
            return .failed
        } catch {
            return .timedOut
        }
    }

    // MARK: - 调度中心 / 应用程序窗口右键直接关闭指定窗口

    private static let closeButtonCacheTTL: TimeInterval = 8.0

    private static func uptimeSeconds() -> TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0
    }

    private func cachedCloseButton(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        let now = Self.uptimeSeconds()
        os_unfair_lock_lock(&closeCacheLock)
        defer { os_unfair_lock_unlock(&closeCacheLock) }
        guard let entry = cachedCloseButtons[windowID] else { return nil }
        if entry.pid == pid && now < entry.expiresAt {
            return entry.button
        }
        cachedCloseButtons.removeValue(forKey: windowID)
        return nil
    }

    private func storeCachedCloseButton(_ button: AXUIElement, for windowID: CGWindowID, pid: pid_t) {
        let now = Self.uptimeSeconds()
        os_unfair_lock_lock(&closeCacheLock)
        if cachedCloseButtons.count >= 48 {
            cachedCloseButtons = cachedCloseButtons.filter { $0.value.expiresAt > now }
            if cachedCloseButtons.count >= 48 { cachedCloseButtons.removeAll(keepingCapacity: true) }
        }
        cachedCloseButtons[windowID] = (pid: pid, button: button, expiresAt: now + Self.closeButtonCacheTTL)
        os_unfair_lock_unlock(&closeCacheLock)
    }

    private func removeCachedCloseButton(for windowID: CGWindowID) {
        os_unfair_lock_lock(&closeCacheLock)
        cachedCloseButtons.removeValue(forKey: windowID)
        os_unfair_lock_unlock(&closeCacheLock)
    }

    /// 切换桌面后在后台并行预热新桌面各可见预览窗的 AX 连接与关闭按钮，消除首次右键关闭的冷握手卡顿
    public func warmUpCloseTargets(
        _ targets: [ExposeWindowTarget],
        shouldContinue: () -> Bool
    ) {
        guard !targets.isEmpty, shouldContinue() else { return }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var widsByPID: [pid_t: Set<CGWindowID>] = [:]
        for target in targets where target.ownerPID > 0 && target.ownerPID != selfPID && target.windowID != 0 {
            if cachedCloseButton(for: target.windowID, pid: target.ownerPID) != nil { continue }
            widsByPID[target.ownerPID, default: []].insert(target.windowID)
        }
        guard !widsByPID.isEmpty else { return }

        let entries = Array(widsByPID)
        DispatchQueue.concurrentPerform(iterations: entries.count) { index in
            let (pid, wantedWIDs) = entries[index]
            guard shouldContinue() else { return }
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.18)
            var remaining = wantedWIDs
            var windowsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
               let windows = windowsRef as? [AXUIElement] {
                for window in windows {
                    guard shouldContinue() else { return }
                    guard let wid = spaceResolver.windowID(for: window), remaining.remove(wid) != nil else { continue }
                    if let btn = extractEnabledCloseButton(from: window, timeout: 0.15) {
                        storeCachedCloseButton(btn, for: wid, pid: pid)
                    }
                }
            }
            // 切桌面瞬间 kAXWindows 可能仍未返回新桌面窗口，直接经跨桌面 remote token 预热
            for wid in remaining {
                guard shouldContinue() else { return }
                if let window = spaceResolver.findWindowViaRemoteToken(pid: pid, windowID: wid, shouldContinue: shouldContinue),
                   let btn = extractEnabledCloseButton(from: window, timeout: 0.15) {
                    storeCachedCloseButton(btn, for: wid, pid: pid)
                }
            }
        }
    }

    private func extractEnabledCloseButton(from window: AXUIElement, timeout: Float) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(window, timeout)
        var closeBtnRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
              let btnRef = closeBtnRef,
              CFGetTypeID(btnRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let closeButton = btnRef as! AXUIElement
        AXUIElementSetMessagingTimeout(closeButton, timeout)
        var enabledRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(closeButton, kAXEnabledAttribute as CFString, &enabledRef) == .success,
           (enabledRef as? NSNumber)?.boolValue == false {
            return nil
        }
        return closeButton
    }

    private func resolveCloseTarget(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> (window: AXUIElement, closeButton: AXUIElement)? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return nil
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)

        guard let targetWindow = findAXWindow(in: axApp, pid: pid, matching: windowID, shouldContinue: shouldContinue) else {
            return nil
        }
        guard shouldContinue(), let closeButton = extractEnabledCloseButton(from: targetWindow, timeout: 0.20) else {
            return nil
        }
        return (targetWindow, closeButton)
    }

    public func prefetchCloseTarget(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> PrefetchedCloseWindow? {
        guard pid > 0, windowID != 0, shouldContinue() else { return nil }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return PrefetchedCloseWindow(pid: pid, windowID: windowID, window: nil, closeButton: nil)
        }
        if let cached = cachedCloseButton(for: windowID, pid: pid) {
            return PrefetchedCloseWindow(pid: pid, windowID: windowID, window: nil, closeButton: cached)
        }
        guard let resolved = resolveCloseTarget(pid: pid, windowID: windowID, shouldContinue: shouldContinue) else {
            return nil
        }

        storeCachedCloseButton(resolved.closeButton, for: windowID, pid: pid)
        return PrefetchedCloseWindow(pid: pid, windowID: windowID, window: resolved.window, closeButton: resolved.closeButton)
    }

    @discardableResult
    public func closeWindow(
        pid: pid_t,
        windowID: CGWindowID,
        prefetched: PrefetchedCloseWindow?,
        shouldContinue: () -> Bool
    ) -> Bool {
        guard pid > 0, windowID != 0, shouldContinue() else { return false }

        if pid == ProcessInfo.processInfo.processIdentifier {
            DispatchQueue.main.async {
                guard let nsApp = NSApp else { return }
                if let win = nsApp.windows.first(where: { CGWindowID($0.windowNumber) == windowID }) {
                    win.performClose(nil)
                }
            }
            return true
        }

        // 优先走预热/缓存的 AXCloseButton（0ms 发现延迟）；若句柄已过期则自动回退实时重查一次
        if let fastButton = (prefetched?.pid == pid && prefetched?.windowID == windowID ? prefetched?.closeButton : nil)
            ?? cachedCloseButton(for: windowID, pid: pid) {
            AXUIElementSetMessagingTimeout(fastButton, 0.25)
            let err = AXUIElementPerformAction(fastButton, kAXPressAction as CFString)
            removeCachedCloseButton(for: windowID)
            if err == .success {
                minimizedRegistry.removeRestored(pid: pid, windowIDs: [windowID])
                return true
            }
            guard err == .invalidUIElement, shouldContinue() else {
                return false
            }
        }

        guard let resolved = resolveCloseTarget(pid: pid, windowID: windowID, shouldContinue: shouldContinue),
              shouldContinue() else {
            return false
        }

        AXUIElementSetMessagingTimeout(resolved.closeButton, 0.25)
        guard AXUIElementPerformAction(resolved.closeButton, kAXPressAction as CFString) == .success else { return false }

        minimizedRegistry.removeRestored(pid: pid, windowIDs: [windowID])
        return true
    }

    private func findAXWindow(
        in axApp: AXUIElement,
        pid: pid_t,
        matching targetWID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> AXUIElement? {
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let windows = windowsRef as? [AXUIElement] {
            for window in windows {
                guard shouldContinue() else { return nil }
                if spaceResolver.windowID(for: window) == targetWID {
                    return window
                }
            }
        }
        guard shouldContinue() else { return nil }
        for fallbackAttr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, fallbackAttr as CFString, &ref) == .success,
               let winRef = ref,
               CFGetTypeID(winRef) == AXUIElementGetTypeID() {
                let win = winRef as! AXUIElement
                if spaceResolver.windowID(for: win) == targetWID {
                    return win
                }
            }
        }
        guard shouldContinue() else { return nil }
        // 调度中心切换桌面后，macOS kAXWindowsAttribute 在桌面彻底提交前会持续返回空数组；
        // 直接使用 _AXUIElementCreateWithRemoteToken 跨桌面定位该窗口，实现首次点击即刻关闭。
        return spaceResolver.findWindowViaRemoteToken(
            pid: pid,
            windowID: targetWID,
            shouldContinue: shouldContinue
        )
    }
}
