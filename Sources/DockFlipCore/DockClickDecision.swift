import CoreGraphics
import Foundation

/// 点击事件快照（纯值类型，便于单元测试）
public struct DockClickEventSnapshot: Equatable, Sendable {
    /// Active keyboard modifier keys at the time of the click.
    public let modifiers: ModifierKeyMask
    /// macOS event click count (`mouseEventClickState`).
    public let clickCount: Int64
    /// Monotonic event timestamp in seconds.
    public let timestamp: TimeInterval

    /// Creates a click event snapshot.
    public init(modifiers: ModifierKeyMask = [], clickCount: Int64 = 1, timestamp: TimeInterval = 0) {
        self.modifiers = modifiers
        self.clickCount = clickCount
        self.timestamp = timestamp
    }
}

/// 被点击的 Dock 应用图标对应的目标应用状态快照（纯值类型，便于单元测试）
public struct DockClickedAppSnapshot: Equatable, Sendable {
    /// Process identifier of the clicked application.
    public let pid: pid_t
    /// Whether the application process is currently running.
    public let isRunning: Bool
    /// Whether the application is currently frontmost.
    public let isFrontmost: Bool
    /// Whether the application is currently hidden (`⌘H`).
    public let isHidden: Bool
    /// Whether the application has at least one visible window on an active Space.
    public let hasVisibleWindowOnCurrentSpace: Bool
    /// Whether the application has at least one minimized window on an active Space.
    public let hasMinimizedWindowOnCurrentSpace: Bool
    /// Whether the application has windows on a non-active Space.
    public let hasWindowOnOtherSpace: Bool
    /// Normalized application bundle path used to resolve per-app rules.
    public let applicationPath: String?

    /// Creates a clicked-application state snapshot.
    public init(
        pid: pid_t,
        isRunning: Bool,
        isFrontmost: Bool,
        isHidden: Bool,
        hasVisibleWindowOnCurrentSpace: Bool,
        hasMinimizedWindowOnCurrentSpace: Bool = false,
        hasWindowOnOtherSpace: Bool = false,
        applicationPath: String? = nil
    ) {
        self.pid = pid
        self.isRunning = isRunning
        self.isFrontmost = isFrontmost
        self.isHidden = isHidden
        self.hasVisibleWindowOnCurrentSpace = hasVisibleWindowOnCurrentSpace
        self.hasMinimizedWindowOnCurrentSpace = hasMinimizedWindowOnCurrentSpace
        self.hasWindowOnOtherSpace = hasWindowOnOtherSpace
        self.applicationPath = applicationPath
    }
}

/// 点击决策结果
public enum DockClickDecision: Equatable, Sendable {
    /// 不拦截，交由 macOS Dock 按原生逻辑处理（启动、激活、取消隐藏、还原最小化或新建窗口）
    case passThrough
    /// 对前台应用执行隐藏、最小化或循环切换
    case flip(pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool)
    /// 点击无可见窗口的最小化应用时，一键还原该应用所有最小化窗口
    case restoreAllMinimized(pid: pid_t)
    /// 仅限当前桌面且未开启「一键还原全部」时，只还原当前桌面最前一个最小化窗口（阻止系统 Dock 跳去其他桌面）
    case restoreFrontMinimized(pid: pid_t)
    /// 仅限当前桌面 + 一键还原全部：当前桌面无任何窗口但其他桌面有窗口时，放行给系统跳去 MRU 桌面；
    /// 若经预取确认其他桌面全部为最小化窗口（无可见窗口），则同步只展开该 MRU 桌面的全部最小化窗口（不动其余桌面）
    case restoreOtherSpaceMRUMinimized(pid: pid_t)
}

/// 按下阶段捕获的待执行点击意图
public enum PendingDockClickIntent: Equatable, Sendable {
    case flip(action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool)
    case restoreAllMinimized
    case restoreFrontMinimized
    case restoreOtherSpaceMRUMinimized
}

/// 按下阶段记录的待确认 Dock 点击（等待鼠标抬起且确认未拖动/未长按后才执行收起或批量还原）
public struct PendingDockClick: Equatable, Sendable {
    /// Mouse-down screen location in Quartz coordinates.
    public let downLocation: CGPoint
    /// Monotonic mouse-down timestamp in seconds.
    public let downTime: TimeInterval
    /// Target application process identifier.
    public let pid: pid_t
    /// Planned action intent evaluated at mouse-down.
    public let intent: PendingDockClickIntent
    /// Whether the action is restricted to active Spaces.
    public let currentSpaceOnly: Bool
    /// Resolved application bundle path captured at mouse-down.
    public let applicationPath: String?
    /// Resolved per-app configuration captured at mouse-down.
    public let effectiveConfig: DockFlipConfig?

    /// Creates a pending Dock click with an explicit `PendingDockClickIntent`.
    public init(
        downLocation: CGPoint,
        downTime: TimeInterval,
        pid: pid_t,
        intent: PendingDockClickIntent,
        currentSpaceOnly: Bool = false,
        applicationPath: String? = nil,
        effectiveConfig: DockFlipConfig? = nil
    ) {
        self.downLocation = downLocation
        self.downTime = downTime
        self.pid = pid
        self.intent = intent
        self.currentSpaceOnly = currentSpaceOnly
        self.applicationPath = applicationPath
        self.effectiveConfig = effectiveConfig
    }

    /// Creates a pending Dock click configured with a `.flip` intent.
    public init(
        downLocation: CGPoint,
        downTime: TimeInterval,
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool = false,
        applicationPath: String? = nil,
        effectiveConfig: DockFlipConfig? = nil
    ) {
        self.downLocation = downLocation
        self.downTime = downTime
        self.pid = pid
        self.intent = .flip(action: action, minimizeScope: minimizeScope, fallbackToHide: fallbackToHide)
        self.currentSpaceOnly = currentSpaceOnly
        self.applicationPath = applicationPath
        self.effectiveConfig = effectiveConfig
    }

    func withResolvedContext(applicationPath: String?, effectiveConfig: DockFlipConfig?) -> Self {
        Self(
            downLocation: downLocation,
            downTime: downTime,
            pid: pid,
            intent: intent,
            currentSpaceOnly: currentSpaceOnly,
            applicationPath: applicationPath,
            effectiveConfig: effectiveConfig
        )
    }

    /// Value equality comparing geometry, intent, Space scope, and resolved rule context.
    public static func == (lhs: PendingDockClick, rhs: PendingDockClick) -> Bool {
        lhs.downLocation == rhs.downLocation
            && lhs.downTime == rhs.downTime
            && lhs.pid == rhs.pid
            && lhs.intent == rhs.intent
            && lhs.currentSpaceOnly == rhs.currentSpaceOnly
            && lhs.applicationPath == rhs.applicationPath
            && lhs.effectiveConfig == rhs.effectiveConfig
    }
}

/// 纯逻辑 Dock 点击决策引擎（支持 Windows 式连续翻转 + 刚激活防误触保护 + 拖动/长按取消 + 单 PID 动画冷却）
public final class DockClickDecisionEngine {
    /// 超过该移动距离即判定为拖动 Dock 图标，立即取消本次收起（14pt 可吸收正常点击微滑，同时可靠识别图标拖拽）
    public static let defaultMaxDragDistancePt: CGFloat = 14.0
    /// 超过该按住时长即判定为长按打开 Dock 菜单，取消本次收起
    public static let defaultMaxClickDurationSeconds: TimeInterval = 0.45

    /// 收起和还原共享单 PID 的 300ms 动画保护期。单纯激活仍只保护 250ms。
    public static let defaultDebounceIntervalSeconds: TimeInterval = 0.30
    /// 刚激活/还原保护窗（250ms）：精准防止习惯性双击打开后台或最小化应用时第 2 击立刻把刚打开的应用收回去，
    /// 同时不再一刀切封杀 macOS 累加的 clickCount 2/3/4/5，让来回快速切换像 Windows 任务栏一样顺畅
    public static let defaultActivationGraceIntervalSeconds: TimeInterval = 0.25

    private let debounceInterval: TimeInterval
    private let activationGraceInterval: TimeInterval
    private let maxDragDistancePt: CGFloat
    private let maxClickDurationSeconds: TimeInterval
    private var lastActionTimestamps: [pid_t: TimeInterval] = [:]
    private var lastActivationOrRestoreTimestamps: [pid_t: TimeInterval] = [:]

    /// Creates a decision engine with configurable debounce, activation grace, drag, and hold thresholds.
    public init(
        debounceInterval: TimeInterval = DockClickDecisionEngine.defaultDebounceIntervalSeconds,
        activationGraceInterval: TimeInterval = DockClickDecisionEngine.defaultActivationGraceIntervalSeconds,
        maxDragDistancePt: CGFloat = DockClickDecisionEngine.defaultMaxDragDistancePt,
        maxClickDurationSeconds: TimeInterval = DockClickDecisionEngine.defaultMaxClickDurationSeconds
    ) {
        self.debounceInterval = debounceInterval
        self.activationGraceInterval = activationGraceInterval
        self.maxDragDistancePt = maxDragDistancePt
        self.maxClickDurationSeconds = maxClickDurationSeconds
    }

    /// 记录应用刚刚被激活或还原的时间戳，用于防止习惯性双击打开后台/最小化应用时第 2 击误收起
    public func recordApplicationActivated(pid: pid_t, at timestamp: TimeInterval) {
        guard pid > 0 else { return }
        lastActivationOrRestoreTimestamps[pid] = timestamp
        if lastActivationOrRestoreTimestamps.count > 32 {
            let cutoff = timestamp - max(activationGraceInterval * 4.0, 2.0)
            lastActivationOrRestoreTimestamps = lastActivationOrRestoreTimestamps.filter { $0.value >= cutoff }
        }
    }

    /// 在发起任何 AX 检查之前进行零成本事件前置筛选（保留修饰键原生行为，不因 clickCount 累加封杀连续切换）
    public static func shouldInspectClick(event: DockClickEventSnapshot, config: DockFlipConfig) -> Bool {
        guard config.isEnabled else { return false }
        guard event.modifiers.isEmpty else { return false }
        return true
    }

    // 24 MHz Mach 刻度和纳秒混用时，两端最多相差一个刻度。另计两端转换为
    // Double 秒的舍入误差。仅在判断边界时容差，保留原始时间戳和负时长检查。
    static func clockTolerance(_ start: TimeInterval, _ end: TimeInterval) -> TimeInterval {
        1.0 / 24_000_000 + 2 * max(start.ulp, end.ulp)
    }

    private static func isProtected(at time: TimeInterval, since start: TimeInterval?, for interval: TimeInterval)
        -> Bool
    {
        guard let start, time >= start else { return false }
        return interval - (time - start) > clockTolerance(start, time)
    }

    private func pressIsProtected(pid: pid_t, at time: TimeInterval) -> Bool {
        isWithinActionGuard(at: time, since: lastActionTimestamps[pid])
            || Self.isProtected(at: time, since: lastActivationOrRestoreTimestamps[pid], for: activationGraceInterval)
    }

    func isWithinActionGuard(at time: TimeInterval, since release: TimeInterval?) -> Bool {
        Self.isProtected(at: time, since: release, for: debounceInterval)
    }

    /// 按下阶段评估：判断当前是否具备触发资格并生成待抬起确认状态（不写入防抖，避免拖动取消后影响后续正常点击）
    public func evaluatePress(
        event: DockClickEventSnapshot,
        downLocation: CGPoint,
        clickedApp: DockClickedAppSnapshot?,
        config: DockFlipConfig,
        restoringCurrentSpace: Bool = false
    ) -> PendingDockClick? {
        let config = config.resolved(for: clickedApp?.applicationPath)
        guard Self.shouldInspectClick(event: event, config: config) else {
            return nil
        }

        guard let app = clickedApp, app.isRunning else {
            return nil
        }

        let appearing =
            restoringCurrentSpace && config.currentSpaceOnly && config.flipAction == .minimize
            && (app.hasMinimizedWindowOnCurrentSpace || !app.hasWindowOnOtherSpace)
        guard app.isFrontmost,
            !app.isHidden,
            app.hasVisibleWindowOnCurrentSpace || appearing
        else {
            if let intent = resolveMinimizedRestoreIntent(for: app, config: config) {
                guard !pressIsProtected(pid: app.pid, at: event.timestamp) else { return nil }
                return PendingDockClick(
                    downLocation: downLocation,
                    downTime: event.timestamp,
                    pid: app.pid,
                    intent: intent,
                    currentSpaceOnly: config.currentSpaceOnly
                )
            }
            if app.pid > 0 {
                recordApplicationActivated(pid: app.pid, at: event.timestamp)
            }
            return nil
        }

        guard !pressIsProtected(pid: app.pid, at: event.timestamp) else { return nil }

        return PendingDockClick(
            downLocation: downLocation,
            downTime: event.timestamp,
            pid: app.pid,
            intent: .flip(
                action: config.flipAction,
                minimizeScope: config.minimizeScope,
                fallbackToHide: config.fallbackToHideOnNonMinimizable
            ),
            currentSpaceOnly: config.currentSpaceOnly
        )
    }

    private func resolveMinimizedRestoreIntent(
        for app: DockClickedAppSnapshot,
        config: DockFlipConfig
    ) -> PendingDockClickIntent? {
        guard config.flipAction != .hide,
            app.pid > 0,
            !app.isHidden,
            !app.hasVisibleWindowOnCurrentSpace
        else {
            return nil
        }
        if config.currentSpaceOnly {
            if app.hasMinimizedWindowOnCurrentSpace {
                return config.restoreAllMinimizedOnClick ? .restoreAllMinimized : .restoreFrontMinimized
            }
            if !config.managedOnly && config.restoreAllMinimizedOnClick && app.hasWindowOnOtherSpace {
                return .restoreOtherSpaceMRUMinimized
            }
            return nil
        }
        return config.restoreAllMinimizedOnClick ? .restoreAllMinimized : nil
    }

    /// 拖动检测：若鼠标移动距离超过阈值则判定为拖拽图标
    public func isDragExceeded(from downLocation: CGPoint, to currentLocation: CGPoint) -> Bool {
        let dx = currentLocation.x - downLocation.x
        let dy = currentLocation.y - downLocation.y
        return (dx * dx + dy * dy) > (maxDragDistancePt * maxDragDistancePt)
    }

    /// 抬起阶段评估：仅当未拖动、未长按且未命中防抖时才确认执行
    public func evaluateRelease(
        pending: PendingDockClick,
        upLocation: CGPoint,
        upTime: TimeInterval
    ) -> DockClickDecision {
        guard !isDragExceeded(from: pending.downLocation, to: upLocation) else {
            return .passThrough
        }

        let duration = upTime - pending.downTime
        guard duration >= 0, duration <= maxClickDurationSeconds + Self.clockTolerance(pending.downTime, upTime) else {
            return .passThrough
        }

        if isWithinActionGuard(at: upTime, since: lastActionTimestamps[pending.pid]) {
            return .passThrough
        }

        let decision: DockClickDecision
        switch pending.intent {
        case .flip(let action, let minimizeScope, let fallbackToHide):
            decision = .flip(
                pid: pending.pid,
                action: action,
                minimizeScope: minimizeScope,
                fallbackToHide: fallbackToHide
            )
        case .restoreAllMinimized, .restoreFrontMinimized, .restoreOtherSpaceMRUMinimized:
            if Self.isProtected(
                at: upTime,
                since: lastActivationOrRestoreTimestamps[pending.pid],
                for: activationGraceInterval
            ) {
                return .passThrough
            }
            recordApplicationActivated(pid: pending.pid, at: upTime)
            if pending.intent == .restoreOtherSpaceMRUMinimized {
                return .restoreOtherSpaceMRUMinimized(pid: pending.pid)
            }
            decision =
                pending.intent == .restoreAllMinimized
                ? .restoreAllMinimized(pid: pending.pid) : .restoreFrontMinimized(pid: pending.pid)
        }

        recordWindowAction(pid: pending.pid, at: upTime)
        return decision
    }

    /// 记录确认动作的原始松手时间。跨桌面还原可能稍后才收到成功回执。
    func recordWindowAction(pid: pid_t, at timestamp: TimeInterval) {
        lastActionTimestamps[pid] = timestamp
        if lastActionTimestamps.count > 32 {
            let cutoff = timestamp - max(debounceInterval * 4.0, 2.0)
            lastActionTimestamps = lastActionTimestamps.filter { $0.value >= cutoff }
        }
    }

    /// 单纯置前没有收放动画，下一次点按可立即继续轮转。
    func recordWindowFocused(pid: pid_t) {
        lastActionTimestamps.removeValue(forKey: pid)
    }

    /// 兼容直接单步评估（等同于原地立即按下并抬起）
    public func evaluate(
        event: DockClickEventSnapshot,
        clickedApp: DockClickedAppSnapshot?,
        config: DockFlipConfig
    ) -> DockClickDecision {
        guard
            let pending = evaluatePress(
                event: event,
                downLocation: .zero,
                clickedApp: clickedApp,
                config: config
            )
        else {
            return .passThrough
        }
        return evaluateRelease(pending: pending, upLocation: .zero, upTime: event.timestamp)
    }

    /// Resets per-PID debounce and activation-grace timestamp caches.
    public func reset() {
        lastActionTimestamps.removeAll()
        lastActivationOrRestoreTimestamps.removeAll()
    }
}
