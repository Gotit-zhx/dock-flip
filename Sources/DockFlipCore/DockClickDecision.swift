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
    /// 拦截本次点击，并对目标已显示应用执行隐藏或最小化
    case flip(pid: pid_t, action: FlipAction, minimizeScope: MinimizeScope, fallbackToHide: Bool)
}

/// 纯逻辑 Dock 点击决策引擎（含单 PID 防抖，无系统副作用，100% 可单元测试）
public final class DockClickDecisionEngine {
    private let debounceInterval: TimeInterval
    private var lastFlipTimestamps: [pid_t: TimeInterval] = [:]

    public init(debounceInterval: TimeInterval = 0.18) {
        self.debounceInterval = debounceInterval
    }

    /// 在发起任何 AX 检查之前进行零成本事件前置筛选
    public static func shouldInspectClick(event: DockClickEventSnapshot, config: DockFlipConfig) -> Bool {
        guard config.isEnabled else { return false }
        // 保留所有修饰键点击（⌘ 显示位置、⌥ 隐藏其他、⌃ 右键菜单、⇧ 辅助操作）
        guard event.modifiers.isEmpty else { return false }
        // 保留双击等复合点击行为
        guard event.clickCount <= 1 else { return false }
        return true
    }

    /// 根据点击事件、被点应用状态与当前配置做出最终决策
    public func evaluate(
        event: DockClickEventSnapshot,
        clickedApp: DockClickedAppSnapshot?,
        config: DockFlipConfig
    ) -> DockClickDecision {
        guard Self.shouldInspectClick(event: event, config: config) else {
            return .passThrough
        }

        guard let app = clickedApp else {
            return .passThrough
        }

        // 仅当目标应用正在运行、当前处于前台激活态、未被隐藏且在当前桌面存在可见窗口时才触发收起
        guard app.isRunning,
              app.isFrontmost,
              !app.isHidden,
              app.hasVisibleWindowOnCurrentSpace else {
            return .passThrough
        }

        if let lastTime = lastFlipTimestamps[app.pid],
           (event.timestamp - lastTime) >= 0,
           (event.timestamp - lastTime) < debounceInterval {
            return .passThrough
        }

        lastFlipTimestamps[app.pid] = event.timestamp
        if lastFlipTimestamps.count > 32 {
            let cutoff = event.timestamp - max(debounceInterval * 4.0, 2.0)
            lastFlipTimestamps = lastFlipTimestamps.filter { $0.value >= cutoff }
        }

        return .flip(
            pid: app.pid,
            action: config.flipAction,
            minimizeScope: config.minimizeScope,
            fallbackToHide: config.fallbackToHideOnNonMinimizable
        )
    }

    public func reset() {
        lastFlipTimestamps.removeAll()
    }
}
