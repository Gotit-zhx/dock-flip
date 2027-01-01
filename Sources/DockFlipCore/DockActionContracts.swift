import ApplicationServices
import CoreGraphics
import Foundation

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
public protocol DockItemInspecting: AnyObject, Sendable {
    /// Inspects the Dock icon at `point` and returns the corresponding running-app snapshot if actionable.
    func inspectDockApp(at point: CGPoint, configuration: DockFlipConfig) -> DockClickedAppSnapshot?
    /// Lightweight verification checking whether `point` still hits `expectedPID` on the Dock.
    func verifyDockApp(at point: CGPoint, expectedPID: pid_t) -> DockTargetVerification
}

public extension DockItemInspecting {
    /// Default fallback verification delegating to `inspectDockApp(at:configuration:)`.
    func verifyDockApp(at point: CGPoint, expectedPID: pid_t) -> DockTargetVerification {
        let probeConfig = DockFlipConfig(
            isEnabled: true,
            flipAction: .minimize,
            restoreAllMinimizedOnClick: true,
            currentSpaceOnly: false
        )
        return inspectDockApp(at: point, configuration: probeConfig)?.pid == expectedPID
            ? .sameApp : .leftTarget
    }
}

/// 对目标应用执行隐藏或最小化操作（可注入 Mock 进行单元测试）
public protocol AppFlipping: AnyObject, Sendable {
    /// Hides or minimizes the target application's windows according to the given options.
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
    /// Convenience overload defaulting `currentSpaceOnly` to `false`.
    @discardableResult
    func flip(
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
}

/// 一次还原最小化窗口操作的结果
public struct MinimizedRestoreResult: @unchecked Sendable {
    /// Whether at least one minimized window was restored.
    public let restoredAny: Bool
    /// Frontmost window expected to remain focused after restore animation settles.
    public let expectedFrontWindow: AXUIElement?
    /// Whether the event tap should replay the original Dock click natively when nothing was restored.
    public let shouldReplayClick: Bool
    // 只保留已成功写入的窗口编号，供紧接着的收起核对动画进度。
    internal var restoredWindowIDs: Set<CGWindowID> = []

    /// Creates a restore outcome summary.
    public init(restoredAny: Bool, expectedFrontWindow: AXUIElement?, shouldReplayClick: Bool = true) {
        self.restoredAny = restoredAny
        self.expectedFrontWindow = expectedFrontWindow
        self.shouldReplayClick = !restoredAny && shouldReplayClick
    }

    static let cancelled = MinimizedRestoreResult(
        restoredAny: false, expectedFrontWindow: nil, shouldReplayClick: false)
}

/// 按下阶段只读预取的「其他桌面 MRU 最小化窗口组」快照（优先级 4：当前桌面无窗口，且其他桌面全部为最小化窗口）
public struct PrefetchedOtherSpaceMinimizedSnapshot: @unchecked Sendable {
    /// Target application process identifier.
    public let pid: pid_t
    /// Most-recently-minimized non-active Space ID selected for restoration.
    public let targetSpaceID: UInt64
    internal let sourceSpaceIDs: Set<UInt64>
    internal let targetSpaceMinimizedWindows: [AXUIElement]

    package init(
        pid: pid_t,
        targetSpaceID: UInt64,
        sourceSpaceIDs: Set<UInt64>,
        targetSpaceMinimizedWindows: [AXUIElement]
    ) {
        self.pid = pid
        self.targetSpaceID = targetSpaceID
        self.sourceSpaceIDs = sourceSpaceIDs
        self.targetSpaceMinimizedWindows = targetSpaceMinimizedWindows
    }
}

/// 支持一键批量还原指定应用所有最小化窗口的执行器协议
public protocol MinimizedWindowRestoring: AnyObject, Sendable {
    /// `nil` 表示读不到可靠结果，不能重放点击。空数组表示查询成功但没有可还原的窗口。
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
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    )
}

public extension MinimizedWindowRestoring {
    /// Default empty prefetch implementation.
    func prefetchMinimizedWindowsForRestore(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        []
    }

    /// Default no-op MRU other-Space prefetch implementation.
    func prefetchOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot? {
        nil
    }

    /// Default cancelled implementation for Smart Minimize restoration.
    func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult {
        .cancelled
    }

    /// Default empty implementation for MRU other-Space restoration.
    func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        prefetched: PrefetchedOtherSpaceMinimizedSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        MinimizedRestoreResult(restoredAny: false, expectedFrontWindow: nil)
    }

    /// Default no-op post-animation focus drift confirmation.
    func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) {}
}

/// 一次收起操作的回执，用于在放行 mouseUp 后精确检测并修正 Dock 延迟 reopen 引发的回弹
public struct FlipReceipt: @unchecked Sendable {
    /// Process identifier of the flipped application.
    public let pid: pid_t
    /// Actual action applied (hide or minimize).
    public let appliedAction: FlipAction
    internal let minimizedAXWindows: [AXUIElement]

    /// Creates a flip receipt without explicit minimized window handles.
    public init(pid: pid_t, appliedAction: FlipAction) {
        self.pid = pid
        self.appliedAction = appliedAction
        self.minimizedAXWindows = []
    }

    package init(pid: pid_t, appliedAction: FlipAction, minimizedAXWindows: [AXUIElement]) {
        self.pid = pid
        self.appliedAction = appliedAction
        self.minimizedAXWindows = minimizedAXWindows
    }
}

/// 按下阶段只读预取的可最小化窗口快照（供抬起后跳过重复 AX 发现 IPC，降低最小化收起延迟）
public struct PrefetchedMinimizeSnapshot: @unchecked Sendable {
    /// Target application process identifier.
    public let pid: pid_t
    /// Minimize scope captured at press time.
    public let scope: MinimizeScope
    /// Whether discovery was restricted to active Spaces.
    public let currentSpaceOnly: Bool
    internal let eligibleWindows: [AXUIElement]
    internal let hasFullScreenWindow: Bool
    internal let hasAlreadyMinimizedWindow: Bool
    internal let hasWindowOnOtherSpace: Bool
    internal let windowSpacesByID: [CGWindowID: UInt64]
    internal let activeSpaceIDs: Set<UInt64>
    internal let isUncertain: Bool

    package init(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        eligibleWindows: [AXUIElement],
        hasFullScreenWindow: Bool,
        hasAlreadyMinimizedWindow: Bool,
        hasWindowOnOtherSpace: Bool,
        windowSpacesByID: [CGWindowID: UInt64],
        activeSpaceIDs: Set<UInt64>,
        isUncertain: Bool
    ) {
        self.pid = pid
        self.scope = scope
        self.currentSpaceOnly = currentSpaceOnly
        self.eligibleWindows = eligibleWindows
        self.hasFullScreenWindow = hasFullScreenWindow
        self.hasAlreadyMinimizedWindow = hasAlreadyMinimizedWindow
        self.hasWindowOnOtherSpace = hasWindowOnOtherSpace
        self.windowSpacesByID = windowSpacesByID
        self.activeSpaceIDs = activeSpaceIDs
        self.isUncertain = isUncertain
    }

    internal var isActionable: Bool {
        !eligibleWindows.isEmpty || hasFullScreenWindow || hasAlreadyMinimizedWindow || isUncertain
    }
}

/// 支持延迟 reopen 回弹检测与精确补救的执行器协议
public protocol BounceRecoverableAppFlipping: AppFlipping {
    /// Minimizes eligible current-Space windows under Smart Minimize ownership tracking.
    func minimizeManagedWindows(
        pid: pid_t,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt?

    /// Prefetches minimizable windows during mouse-down to reduce release-phase latency.
    func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot?

    /// Performs a hide/minimize action and returns a `FlipReceipt` for bounce recovery.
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
    /// Default no-op Smart Minimize implementation.
    func minimizeManagedWindows(
        pid: pid_t,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        nil
    }

    /// Default no-op press-phase minimize prefetch implementation.
    func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        nil
    }

    /// Convenience overload running bounce recovery unconditionally.
    @discardableResult
    func recoverIfBounced(receipt: FlipReceipt) -> Bool {
        recoverIfBounced(receipt: receipt, shouldContinue: { true })
    }
}

/// 调度中心（Mission Control）或应用程序窗口（App Exposé）中命中的可关闭窗口预览
public struct ExposeWindowTarget: Equatable, Sendable {
    /// WindowServer window ID of the previewed window.
    public let windowID: CGWindowID
    /// Process identifier owning the previewed window.
    public let ownerPID: pid_t
    /// Optional screen-space preview frame in Quartz coordinates.
    public let frame: CGRect?

    /// Creates an Exposé window preview descriptor.
    public init(windowID: CGWindowID, ownerPID: pid_t, frame: CGRect? = nil) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.frame = frame
    }
}

/// 调度中心（Mission Control）空间栏中命中的可关闭普通桌面缩略图
public struct ExposeSpaceTarget: @unchecked Sendable {
    /// Display-scoped deduplication key for same-slot cooldown (e.g. `"0,0:Desktop 2"`).
    public let spaceKey: String
    /// Optional visual screen-space thumbnail frame in Quartz coordinates.
    public let frame: CGRect?
    /// Accessibility element representing the removable desktop tile (`AXRemoveDesktop`).
    package let element: AXUIElement?

    /// Creates a Mission Control desktop space preview descriptor.
    public init(spaceKey: String, frame: CGRect? = nil) {
        self.spaceKey = spaceKey
        self.frame = frame
        self.element = nil
    }

    package init(spaceKey: String, element: AXUIElement?, frame: CGRect? = nil) {
        self.spaceKey = spaceKey
        self.frame = frame
        self.element = element
    }
}

/// 调度中心 / 应用程序窗口中右键命中的可关闭目标（应用窗口预览或桌面缩略图）
public enum ExposeCloseTarget: @unchecked Sendable {
    /// Previewed application window in Mission Control or App Exposé.
    case window(ExposeWindowTarget)
    /// Removable normal Desktop tile in the Mission Control Spaces bar.
    case space(ExposeSpaceTarget)
}

/// 查询当前坐标是否命中调度中心或应用程序窗口中的某个窗口预览或桌面缩略图（可注入 Mock 进行单元测试）
public protocol ExposeWindowInspecting: AnyObject, Sendable {
    /// Returns the previewed window under `point` in Mission Control or App Exposé, if any.
    func inspectExposeWindow(at point: CGPoint) -> ExposeWindowTarget?
    /// Returns the closable window preview and/or removable desktop space under `point`, if any.
    func inspectExposeTarget(
        at point: CGPoint,
        includeWindows: Bool,
        includeSpaces: Bool
    ) -> ExposeCloseTarget?
    /// Enumerates all currently visible Mission Control / App Exposé preview targets.
    func enumerateVisibleExposeTargets() -> [ExposeWindowTarget]
    /// Pre-resolves WindowManager and Dock host handles off the hot path.
    func warmUpHostCache()
}

public extension ExposeWindowInspecting {
    /// Default single-target inspection falling back to `inspectExposeWindow(at:)`.
    func inspectExposeTarget(
        at point: CGPoint,
        includeWindows: Bool,
        includeSpaces: Bool
    ) -> ExposeCloseTarget? {
        guard includeWindows, let window = inspectExposeWindow(at: point) else { return nil }
        return .window(window)
    }

    /// Default empty enumeration for lightweight mocks.
    func enumerateVisibleExposeTargets() -> [ExposeWindowTarget] { [] }
    /// Default no-op host cache warm-up.
    func warmUpHostCache() {}
}

/// 支持按 CGWindowID 预热并直接关闭指定窗口或移除调度中心桌面的执行器协议
public protocol ExposeWindowClosing: AnyObject, Sendable {
    /// Pre-resolves AX close buttons for visible Exposé window previews.
    func warmUpCloseTargets(
        _ targets: [ExposeWindowTarget],
        shouldContinue: @Sendable () -> Bool
    )

    /// Closes the specified window via Accessibility close action.
    @discardableResult
    func closeWindow(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> Bool

    /// Removes the specified Mission Control desktop space via Accessibility (`AXRemoveDesktop`).
    @discardableResult
    func closeSpace(
        _ target: ExposeSpaceTarget,
        shouldContinue: () -> Bool
    ) -> Bool
}

public extension ExposeWindowClosing {
    /// Default no-op target warm-up.
    func warmUpCloseTargets(
        _ targets: [ExposeWindowTarget],
        shouldContinue: @Sendable () -> Bool
    ) {}

    /// Default no-op Mission Control desktop removal for lightweight mocks.
    @discardableResult
    func closeSpace(
        _ target: ExposeSpaceTarget,
        shouldContinue: () -> Bool
    ) -> Bool {
        false
    }
}

/// 调度中心 / 应用程序窗口右键关闭防重入规则（纯逻辑，零 IPC）
public enum ExposeCloseGesture {
    /// 同一窗口防重入冷却时间（不同窗口零延迟并行关闭）
    public static let sameWindowCooldownSeconds: TimeInterval = 0.25

    /// 判定当前时刻是否允许对同一窗口再次发起关闭（首次或已超过冷却时间返回 true）
    public static func shouldAllowClose(now: TimeInterval, lastCloseTime: TimeInterval?) -> Bool {
        guard let lastCloseTime else { return true }
        return now - lastCloseTime >= sameWindowCooldownSeconds
    }
}

/// Menu-bar minimize shortcut kind resolved from the application's Window menu.
public enum MenuMinimizeShortcutKind: Equatable, Sendable {
    /// ⌘M（最小化当前窗口）
    case single
    /// ⌥⌘M（最小化全部窗口）
    case all
}
