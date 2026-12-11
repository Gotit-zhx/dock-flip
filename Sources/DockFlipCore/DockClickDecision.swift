import CoreGraphics
import Foundation

/// 点击事件快照（纯值类型，便于单元测试）
public struct DockClickEventSnapshot: Equatable, Sendable {
    public let modifiers: ModifierKeyMask
    public let clickCount: Int64
    public let timestamp: TimeInterval

    public init(modifiers: ModifierKeyMask = [], clickCount: Int64 = 1, timestamp: TimeInterval = 0) {
        self.modifiers = modifiers
        self.clickCount = clickCount
        self.timestamp = timestamp
    }
}

/// 被点击的 Dock 应用图标对应的目标应用状态快照（纯值类型，便于单元测试）
public struct DockClickedAppSnapshot: Equatable, Sendable {
    public let pid: pid_t
    public let isRunning: Bool
    public let isFrontmost: Bool
    public let isHidden: Bool
    public let hasVisibleWindowOnCurrentSpace: Bool
    public let hasMinimizedWindowOnCurrentSpace: Bool
    public let hasWindowOnOtherSpace: Bool

    public init(
        pid: pid_t,
        isRunning: Bool,
        isFrontmost: Bool,
        isHidden: Bool,
        hasVisibleWindowOnCurrentSpace: Bool,
        hasMinimizedWindowOnCurrentSpace: Bool = false,
        hasWindowOnOtherSpace: Bool = false
    ) {
        self.pid = pid
        self.isRunning = isRunning
        self.isFrontmost = isFrontmost
        self.isHidden = isHidden
        self.hasVisibleWindowOnCurrentSpace = hasVisibleWindowOnCurrentSpace
        self.hasMinimizedWindowOnCurrentSpace = hasMinimizedWindowOnCurrentSpace
        self.hasWindowOnOtherSpace = hasWindowOnOtherSpace
    }
}

/// 点击决策结果
public enum DockClickDecision: Equatable, Sendable {
    /// 不拦截，交由 macOS Dock 按原生逻辑处理（启动、激活、取消隐藏、还原最小化或新建窗口）
    case passThrough
    /// 对目标已显示应用执行隐藏或最小化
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
    public let downLocation: CGPoint
    public let downTime: TimeInterval
    public let pid: pid_t
    public let intent: PendingDockClickIntent
    public let currentSpaceOnly: Bool

    public init(
        downLocation: CGPoint,
        downTime: TimeInterval,
        pid: pid_t,
        intent: PendingDockClickIntent,
        currentSpaceOnly: Bool = false
    ) {
        self.downLocation = downLocation
        self.downTime = downTime
        self.pid = pid
        self.intent = intent
        self.currentSpaceOnly = currentSpaceOnly
    }

    public init(
        downLocation: CGPoint,
        downTime: TimeInterval,
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool = false
    ) {
        self.downLocation = downLocation
        self.downTime = downTime
        self.pid = pid
        self.intent = .flip(action: action, minimizeScope: minimizeScope, fallbackToHide: fallbackToHide)
        self.currentSpaceOnly = currentSpaceOnly
    }
}

/// 纯逻辑 Dock 点击决策引擎（支持 Windows 式连续翻转 + 刚激活防误触保护 + 拖动/长按取消 + 单 PID 动画冷却）
public final class DockClickDecisionEngine {
    /// 超过该移动距离即判定为拖动 Dock 图标，立即取消本次收起（14pt 可吸收正常点击微滑，同时可靠识别图标拖拽）
    public static let defaultMaxDragDistancePt: CGFloat = 14.0
    /// 超过该按住时长即判定为长按打开 Dock 菜单，取消本次收起
    public static let defaultMaxClickDurationSeconds: TimeInterval = 0.45

    /// 默认单 PID 收起冷却时间（300ms，适配 macOS 最小化动画阶段，防止连点时误触发二次收起或降级隐藏；不影响再次点击还原）
    public static let defaultDebounceIntervalSeconds: TimeInterval = 0.30
    /// 刚激活/还原保护窗（250ms）：精准防止习惯性双击打开后台或最小化应用时第 2 击立刻把刚打开的应用收回去，
    /// 同时不再一刀切封杀 macOS 累加的 clickCount 2/3/4/5，让来回快速切换像 Windows 任务栏一样顺畅
    public static let defaultActivationGraceIntervalSeconds: TimeInterval = 0.25

    private let debounceInterval: TimeInterval
    private let activationGraceInterval: TimeInterval
    private let maxDragDistancePt: CGFloat
    private let maxClickDurationSeconds: TimeInterval
    private var lastFlipTimestamps: [pid_t: TimeInterval] = [:]
    private var lastActivationOrRestoreTimestamps: [pid_t: TimeInterval] = [:]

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

    /// 按下阶段评估：判断当前是否具备触发资格并生成待抬起确认状态（不写入防抖，避免拖动取消后影响后续正常点击）
    public func evaluatePress(
        event: DockClickEventSnapshot,
        downLocation: CGPoint,
        clickedApp: DockClickedAppSnapshot?,
        config: DockFlipConfig
    ) -> PendingDockClick? {
        guard Self.shouldInspectClick(event: event, config: config) else {
            return nil
        }

        guard let app = clickedApp, app.isRunning else {
            return nil
        }

        // 若目标应用当前未在前台、已隐藏或无可见窗口（如窗口已最小化）：
        // - 在「最小化」模式下，若应用未隐藏且当前桌面无可见窗口：
        //   1. 开启「仅操作当前桌面窗口」时：仅当当前桌面确实存在最小化窗口才接管还原（按开关决定还原全部或仅顶窗，
        //      阻止系统 Dock 跳去其他桌面）；若当前桌面既无可见窗口也无最小化窗口，则放行给系统 Dock 正常切去其他桌面；
        //   2. 关闭「仅操作当前桌面窗口」且开启「一键还原全部最小化窗口」时：维持原有全桌面一键还原；
        // - 其余场景放行给 Dock 激活/还原并记录保护时间窗。
        guard app.isFrontmost,
              !app.isHidden,
              app.hasVisibleWindowOnCurrentSpace else {
            if config.flipAction == .minimize,
               app.pid > 0,
               !app.isHidden,
               !app.hasVisibleWindowOnCurrentSpace {
                let restoreIntent: PendingDockClickIntent?
                if config.currentSpaceOnly {
                    if app.hasMinimizedWindowOnCurrentSpace {
                        restoreIntent = config.restoreAllMinimizedOnClick
                            ? .restoreAllMinimized
                            : .restoreFrontMinimized
                    } else if config.restoreAllMinimizedOnClick && app.hasWindowOnOtherSpace {
                        // 优先级 3/4 候选：当前桌面无窗口但其他桌面有窗口 -> 不拦截系统点击，由后台预取区分：
                        // - 优先级 3（其他桌面有可见窗口）：预取返回空，100% 交由系统跳去 MRU 可见桌面；
                        // - 优先级 4（其他桌面全是最小化窗口）：仅展开 MRU 最小化桌面的全部窗口，不动其余桌面。
                        restoreIntent = .restoreOtherSpaceMRUMinimized
                    } else {
                        restoreIntent = nil
                    }
                } else if config.restoreAllMinimizedOnClick {
                    restoreIntent = .restoreAllMinimized
                } else {
                    restoreIntent = nil
                }

                if let intent = restoreIntent {
                    if let lastFlip = lastFlipTimestamps[app.pid],
                       (event.timestamp - lastFlip) >= 0,
                       (event.timestamp - lastFlip) < debounceInterval {
                        return nil
                    }
                    if let lastActivated = lastActivationOrRestoreTimestamps[app.pid],
                       (event.timestamp - lastActivated) >= 0,
                       (event.timestamp - lastActivated) < activationGraceInterval {
                        return nil
                    }
                    return PendingDockClick(
                        downLocation: downLocation,
                        downTime: event.timestamp,
                        pid: app.pid,
                        intent: intent,
                        currentSpaceOnly: config.currentSpaceOnly
                    )
                }
            }
            if app.pid > 0 {
                recordApplicationActivated(pid: app.pid, at: event.timestamp)
            }
            return nil
        }

        if let lastTime = lastFlipTimestamps[app.pid],
           (event.timestamp - lastTime) >= 0,
           (event.timestamp - lastTime) < debounceInterval {
            return nil
        }

        if let lastActivated = lastActivationOrRestoreTimestamps[app.pid],
           (event.timestamp - lastActivated) >= 0,
           (event.timestamp - lastActivated) < activationGraceInterval {
            return nil
        }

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

    /// 拖动检测：若鼠标移动距离超过阈值则判定为拖拽图标
    public func isDragExceeded(from downLocation: CGPoint, to currentLocation: CGPoint) -> Bool {
        let dx = currentLocation.x - downLocation.x
        let dy = currentLocation.y - downLocation.y
        return (dx * dx + dy * dy) > (maxDragDistancePt * maxDragDistancePt)
    }

    /// 抬起阶段评估：仅当未拖动、未长按且未命中防抖时才确认触发隐藏/最小化
    public func evaluateRelease(
        pending: PendingDockClick,
        upLocation: CGPoint,
        upTime: TimeInterval
    ) -> DockClickDecision {
        guard !isDragExceeded(from: pending.downLocation, to: upLocation) else {
            return .passThrough
        }

        let duration = upTime - pending.downTime
        guard duration >= 0 && duration <= maxClickDurationSeconds else {
            return .passThrough
        }

        switch pending.intent {
        case let .flip(action, minimizeScope, fallbackToHide):
            if let lastTime = lastFlipTimestamps[pending.pid],
               (upTime - lastTime) >= 0,
               (upTime - lastTime) < debounceInterval {
                return .passThrough
            }

            lastFlipTimestamps[pending.pid] = upTime
            if lastFlipTimestamps.count > 32 {
                let cutoff = upTime - max(debounceInterval * 4.0, 2.0)
                lastFlipTimestamps = lastFlipTimestamps.filter { $0.value >= cutoff }
            }

            return .flip(
                pid: pending.pid,
                action: action,
                minimizeScope: minimizeScope,
                fallbackToHide: fallbackToHide
            )

        case .restoreAllMinimized:
            if let lastFlip = lastFlipTimestamps[pending.pid],
               (upTime - lastFlip) >= 0,
               (upTime - lastFlip) < debounceInterval {
                return .passThrough
            }
            if let lastActivated = lastActivationOrRestoreTimestamps[pending.pid],
               (upTime - lastActivated) >= 0,
               (upTime - lastActivated) < activationGraceInterval {
                return .passThrough
            }

            recordApplicationActivated(pid: pending.pid, at: upTime)
            return .restoreAllMinimized(pid: pending.pid)

        case .restoreFrontMinimized:
            if let lastFlip = lastFlipTimestamps[pending.pid],
               (upTime - lastFlip) >= 0,
               (upTime - lastFlip) < debounceInterval {
                return .passThrough
            }
            if let lastActivated = lastActivationOrRestoreTimestamps[pending.pid],
               (upTime - lastActivated) >= 0,
               (upTime - lastActivated) < activationGraceInterval {
                return .passThrough
            }

            recordApplicationActivated(pid: pending.pid, at: upTime)
            return .restoreFrontMinimized(pid: pending.pid)

        case .restoreOtherSpaceMRUMinimized:
            if let lastFlip = lastFlipTimestamps[pending.pid],
               (upTime - lastFlip) >= 0,
               (upTime - lastFlip) < debounceInterval {
                return .passThrough
            }
            if let lastActivated = lastActivationOrRestoreTimestamps[pending.pid],
               (upTime - lastActivated) >= 0,
               (upTime - lastActivated) < activationGraceInterval {
                return .passThrough
            }

            recordApplicationActivated(pid: pending.pid, at: upTime)
            return .restoreOtherSpaceMRUMinimized(pid: pending.pid)
        }
    }

    /// 兼容直接单步评估（等同于原地立即按下并抬起）
    public func evaluate(
        event: DockClickEventSnapshot,
        clickedApp: DockClickedAppSnapshot?,
        config: DockFlipConfig
    ) -> DockClickDecision {
        guard let pending = evaluatePress(
            event: event,
            downLocation: .zero,
            clickedApp: clickedApp,
            config: config
        ) else {
            return .passThrough
        }
        return evaluateRelease(pending: pending, upLocation: .zero, upTime: event.timestamp)
    }

    public func reset() {
        lastFlipTimestamps.removeAll()
        lastActivationOrRestoreTimestamps.removeAll()
    }
}
