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

    public init(
        pid: pid_t,
        isRunning: Bool,
        isFrontmost: Bool,
        isHidden: Bool,
        hasVisibleWindowOnCurrentSpace: Bool
    ) {
        self.pid = pid
        self.isRunning = isRunning
        self.isFrontmost = isFrontmost
        self.isHidden = isHidden
        self.hasVisibleWindowOnCurrentSpace = hasVisibleWindowOnCurrentSpace
    }
}

/// 点击决策结果
public enum DockClickDecision: Equatable, Sendable {
    /// 不拦截，交由 macOS Dock 按原生逻辑处理（启动、激活、取消隐藏、还原最小化或新建窗口）
    case passThrough
    /// 对目标已显示应用执行隐藏或最小化
    case flip(pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool)
}

/// 按下阶段记录的待确认 Dock 点击（等待鼠标抬起且确认未拖动/未长按后才执行收起）
public struct PendingDockClick: Equatable, Sendable {
    public let downLocation: CGPoint
    public let downTime: TimeInterval
    public let pid: pid_t
    public let action: FlipAction
    public let minimizeScope: MinimizeScope
    public let fallbackToHide: Bool

    public init(
        downLocation: CGPoint,
        downTime: TimeInterval,
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool
    ) {
        self.downLocation = downLocation
        self.downTime = downTime
        self.pid = pid
        self.action = action
        self.minimizeScope = minimizeScope
        self.fallbackToHide = fallbackToHide
    }
}

/// 纯逻辑 Dock 点击决策引擎（支持按下记录 + 抬起触发 + 拖动/长按取消 + 单 PID 防抖）
public final class DockClickDecisionEngine {
    /// 超过该移动距离即判定为拖动 Dock 图标，立即取消本次收起（14pt 可吸收正常点击微滑，同时可靠识别图标拖拽）
    public static let defaultMaxDragDistancePt: CGFloat = 14.0
    /// 超过该按住时长即判定为长按打开 Dock 菜单，取消本次收起
    public static let defaultMaxClickDurationSeconds: TimeInterval = 0.45

    private let debounceInterval: TimeInterval
    private let maxDragDistancePt: CGFloat
    private let maxClickDurationSeconds: TimeInterval
    private var lastFlipTimestamps: [pid_t: TimeInterval] = [:]

    public init(
        debounceInterval: TimeInterval = 0.18,
        maxDragDistancePt: CGFloat = DockClickDecisionEngine.defaultMaxDragDistancePt,
        maxClickDurationSeconds: TimeInterval = DockClickDecisionEngine.defaultMaxClickDurationSeconds
    ) {
        self.debounceInterval = debounceInterval
        self.maxDragDistancePt = maxDragDistancePt
        self.maxClickDurationSeconds = maxClickDurationSeconds
    }

    /// 在发起任何 AX 检查之前进行零成本事件前置筛选
    public static func shouldInspectClick(event: DockClickEventSnapshot, config: DockFlipConfig) -> Bool {
        guard config.isEnabled else { return false }
        guard event.modifiers.isEmpty else { return false }
        guard event.clickCount <= 1 else { return false }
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

        guard let app = clickedApp,
              app.isRunning,
              app.isFrontmost,
              !app.isHidden,
              app.hasVisibleWindowOnCurrentSpace else {
            return nil
        }

        if let lastTime = lastFlipTimestamps[app.pid],
           (event.timestamp - lastTime) >= 0,
           (event.timestamp - lastTime) < debounceInterval {
            return nil
        }

        return PendingDockClick(
            downLocation: downLocation,
            downTime: event.timestamp,
            pid: app.pid,
            action: config.flipAction,
            minimizeScope: config.minimizeScope,
            fallbackToHide: config.fallbackToHideOnNonMinimizable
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
            action: pending.action,
            minimizeScope: pending.minimizeScope,
            fallbackToHide: pending.fallbackToHide
        )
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
    }
}
