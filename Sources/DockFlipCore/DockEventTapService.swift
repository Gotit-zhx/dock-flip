import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// 轻量级非公平自旋互斥锁封装（较 NSLock 少一次 ObjC 分发，适合 EventTap 纳秒级热路径）
private final class UnfairLock {
    private var raw = os_unfair_lock_s()

    @inline(__always)
    func lock() {
        os_unfair_lock_lock(&raw)
    }

    @inline(__always)
    func unlock() {
        os_unfair_lock_unlock(&raw)
    }

    @inline(__always)
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}

/// EventTap 自动重拉起熔断器（参考 Mos Interceptor 防自锁设计：窗口期内连续超时重启超限即冷却）
public struct TapAutoRestartThrottle: Equatable, Sendable {
    public let windowSeconds: TimeInterval
    public let maxRestarts: Int
    private var timestamps: [TimeInterval] = []

    public init(windowSeconds: TimeInterval = 60.0, maxRestarts: Int = 3) {
        self.windowSeconds = windowSeconds
        self.maxRestarts = maxRestarts
    }

    public mutating func shouldAllowRestart(at now: TimeInterval) -> Bool {
        let cutoff = now - windowSeconds
        timestamps.removeAll { $0 <= cutoff }
        guard timestamps.count < maxRestarts else { return false }
        timestamps.append(now)
        return true
    }

    public mutating func reset() {
        timestamps.removeAll(keepingCapacity: true)
    }
}

/// 纳秒级单调运行时间（直接读取用户态时钟，零 ObjC/Foundation 分配开销）
@inline(__always)
private func monotonicUptimeSeconds() -> TimeInterval {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0
}

// 同一监听器可能收到以纳秒或 Mach 时钟刻度表示的时间戳。
// 逐个事件与系统运行时间对齐，不能按上一次输入设备推断，也不能丢失排队前的按压时长。
enum DockEventClock {
    private static let nanosecondsPerTick: Double = {
        var scale = mach_timebase_info_data_t()
        guard mach_timebase_info(&scale) == KERN_SUCCESS, scale.denom != 0 else { return 1 }
        return Double(scale.numer) / Double(scale.denom)
    }()

    static func seconds(_ timestamp: UInt64, now: TimeInterval, scale: Double = nanosecondsPerTick) -> TimeInterval {
        guard timestamp != 0 else { return now }
        let nanos = Double(timestamp) / 1_000_000_000
        let ticks = nanos * scale
        let closest = abs(ticks - now) < abs(nanos - now) ? ticks : nanos
        // 两种解释都远离本机时钟时，避免异常输入污染后续的冷却和长按计时。
        return abs(closest - now) <= 30 ? closest : now
    }
}

// 一个 HID 按下或松开只能匹配一次下游副本。记录仅在同一监听线程、同一轮监听中有效。
private struct DockClickHistory {
    private struct Entry {
        let type: CGEventType
        let number: Int64
        let timestamp: CGEventTimestamp
        let received: TimeInterval
        let location: CGPoint
        let flags: CGEventFlags
        let sourcePID: Int64
        let swallowed: Bool
    }
    private var entries = [Entry?](repeating: nil, count: 8)
    private var next = 0

    mutating func record(_ type: CGEventType, event: CGEvent, swallowed: Bool) {
        entries[next] = Entry(type: type, number: event.getIntegerValueField(.mouseEventNumber),
                              timestamp: event.timestamp, received: monotonicUptimeSeconds(),
                              location: event.location, flags: event.flags,
                              sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID), swallowed: swallowed)
        next = (next + 1) % entries.count
    }

    mutating func takeCopy(_ type: CGEventType, event: CGEvent) -> Bool? {
        let timestamp = event.timestamp
        let number = event.getIntegerValueField(.mouseEventNumber)
        let now = monotonicUptimeSeconds()
        var index = next
        for _ in entries.indices {
            index = index == 0 ? entries.count - 1 : index - 1
            guard let entry = entries[index] else { continue }
            let age = now - entry.received
            if age > 0.5 { break }
            guard entry.type == type else { continue }
            if timestamp != 0 && timestamp == entry.timestamp {
                // 有的辅助工具复制了原始时间和坐标，却没有保留按键编号。
                if entry.number != number {
                    guard number == 0 || entry.number == 0, entry.location == event.location else { continue }
                }
            } else {
                // 重新打时戳必须有配对编号。两层均无时戳时也核对来源和修饰键。
                guard age <= 0.012, entry.number == number, entry.location == event.location, entry.flags == event.flags,
                      number != 0 || (timestamp == entry.timestamp
                        && entry.sourcePID == event.getIntegerValueField(.eventSourceUnixProcessID)) else { continue }
            }
            entries[index] = nil
            return entry.swallowed
        }
        return nil
    }
}

/// 全局鼠标左键 CGEventTap 服务（独立高优先级 HID 线程 + 抬起触发 + 拖拽/长按保护 + 极低唤醒）
///
/// 交互与稳定性设计：
/// - 仅在同一图标抬起（移动 ≤ 14pt 且按住 ≤ 0.45s）后执行隐藏或最小化。
///   当前桌面模式下成对接管点击，检测到拖动或长按时向 Dock 重放按下。
/// - **零竞态事件成对捕获**：常驻主 Tap 同时订阅 `leftMouseDown` 与 `leftMouseUp`，彻底消除动态启用第二个 Tap
///   在触控板轻点/快速点击时丢失 `leftMouseUp` 的竞态；无待确认状态时 `leftMouseUp` 仅需纳秒级直接放行
/// - **按需零冗余拖动追踪**：`leftMouseDragged` 辅助 Tap 平时完全禁用（0 唤醒），仅在手指按在当前前台应用 Dock 图标上的短暂瞬间启用
/// - **Dock reopen 回弹防护**：放行 `leftMouseUp` 后 55ms 执行收起，并在 120ms 后对无新增点击的延迟回弹执行一次精确补救
/// - **零分配纳秒级预过滤**：99%+ 非 Dock 边缘区域点击在纯内存 O(1) 坐标检查阶段直接放行
public final class DockEventTapService {
    private static let relevantModifiersMask: CGEventFlags = [
        .maskCommand,
        .maskAlternate,
        .maskControl,
        .maskShift
    ]

    /// 抬起事件放行给 Dock 后等待 55ms 再执行收起，确保 Dock 先完成原生按压态释放与常规 reopen
    private static let postMouseUpActionDelay: TimeInterval = 0.055
    /// 收起后 120ms 的轻量回弹校验：若慢速应用（如 Electron/浏览器）延迟处理 Dock reopen 导致刚收起的窗口弹回，则补救一次
    private static let reopenBounceCheckDelay: TimeInterval = 0.12
    /// 多窗批量还原动画落定后（380ms）的轻量顶窗防漂移校验：仅当期间无任何新点击且顶窗被遮挡时置顶
    private static let restoreFrontConfirmDelay: TimeInterval = 0.38
    /// 操作本应用自身 Dock 图标时，抑制紧随其后的 applicationShouldHandleReopen 回弹的时间窗
    private static let selfReopenSuppressionWindow: TimeInterval = 0.45
    /// 重放合成鼠标事件的魔数标记（供本服务 EventTap 零开销直通，绝不递归拦截）
    private static let syntheticEventMagicTag: Int64 = 0x444F_434B_464C_4950
    // 长按从监听链头异步返回，低 32 位标识是哪一次按下。
    private static let longPressPrefix: Int64 = 0x4446_4C50

    private let settings: DockFlipSettings
    private let inspector: DockItemInspecting
    private let flipper: AppFlipping
    private let decisionEngine: DockClickDecisionEngine
    private let exposeInspector: ExposeWindowInspecting

    private let stateLock = UnfairLock()
    private let tapLifecycleLock = NSLock()
    private var dockZones: [ScreenDockZone] = []

    /// 按下时捕获的待抬起确认点击（一旦发生拖动或抬起即清空）
    private var pendingClick: PendingDockClick?
    /// 切换桌面会撤销 pendingClick，但仍须按原编号和归一化时间配对已拦截的按下。
    private var pressEvent: (number: Int64, time: TimeInterval, location: CGEventTapLocation) = (0, 0, .cghidEventTap)
    /// 只在接管按下期间计时。由 stateLock 保护，取消点击时一起撤销。
    private var longPressTimer: DispatchSourceTimer?
    /// 单次点击独立的线程安全预取容器：抬起确认后所有权直接转移给执行闭包，
    /// 避免后续快速连点误取消或覆盖已提交任务的预取结果。
    private final class PrefetchBox<Value> {
        private let lock = UnfairLock()
        private var cancelled = false
        private var storedValue: Value?

        var isCancelled: Bool {
            lock.lock()
            let flag = cancelled
            lock.unlock()
            return flag
        }

        func cancel() {
            lock.lock()
            cancelled = true
            storedValue = nil
            lock.unlock()
        }

        func complete(with value: Value) {
            lock.lock()
            if !cancelled {
                storedValue = value
            }
            lock.unlock()
        }

        func takeValue() -> Value? {
            lock.lock()
            let value = cancelled ? nil : storedValue
            storedValue = nil
            lock.unlock()
            return value
        }

        func peekValue() -> Value? {
            lock.lock()
            let value = cancelled ? nil : storedValue
            lock.unlock()
            return value
        }
    }

    /// 调度中心 / 应用程序窗口右键预取容器：支持零阻塞异步衔接（普通点击 0ms 命中，极速轻点零重复 IPC）
    private final class ExposePrefetchBox {
        private let lock = UnfairLock()
        private var cancelled = false
        private var completed = false
        private var storedValue: PrefetchedCloseWindow?
        private var continuation: ((PrefetchedCloseWindow?) -> Void)?

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            storedValue = nil
            continuation = nil
            lock.unlock()
        }

        func complete(with value: PrefetchedCloseWindow?) {
            let pendingContinuation: ((PrefetchedCloseWindow?) -> Void)?
            lock.lock()
            if cancelled {
                pendingContinuation = nil
            } else {
                completed = true
                storedValue = value
                pendingContinuation = continuation
                continuation = nil
            }
            lock.unlock()
            pendingContinuation?(value)
        }

        func consume(_ body: @escaping (PrefetchedCloseWindow?) -> Void) {
            let immediate: (ready: Bool, value: PrefetchedCloseWindow?)
            lock.lock()
            if cancelled {
                immediate = (false, nil)
            } else if completed {
                let value = storedValue
                storedValue = nil
                immediate = (true, value)
            } else {
                continuation = body
                immediate = (false, nil)
            }
            lock.unlock()
            if immediate.ready {
                body(immediate.value)
            }
        }
    }

    private struct PendingExposeClose {
        let generation: UInt64
        let downLocation: CGPoint
        let downTime: TimeInterval
        let pressTimeBound: TimeInterval
        let eventNumber: Int64
        let tapLocation: CGEventTapLocation
        let target: ExposeWindowTarget
        let prefetchBox: ExposePrefetchBox?
    }

    /// 调度中心 / 应用程序窗口右键关闭独立状态（与左键 Dock 状态完全隔离）
    private var exposeCloseGeneration: UInt64 = 0
    private var pendingExposeClose: PendingExposeClose?
    private var inFlightExposeCloseWindowIDs: Set<CGWindowID> = []
    private var lastExposeCloseTimeByWindowID: [CGWindowID: TimeInterval] = [:]

    /// 每次新的 leftMouseDown 递增，用于在新点击到来时立刻取消尚未执行的延迟收起或回弹校验
    private var flipGeneration: UInt64 = 0
    /// 从识别图标到收起任务开始前，曾经切走又切回也应取消。已提交的同目标激活不算切走。
    private var foregroundGeneration: UInt64 = 0
    private var queuedFlipPID: pid_t?
    /// 连点同一图标不打断已提交的还原，转向其他目标、切桌面或暂停则作废。
    private var restoreLifecycleGeneration: UInt64 = 0
    private var restoreTargetPID: pid_t?
    private var restorePressGeneration: UInt64 = 0
    private var restoreFollowsDock = false
    // 放行给 Dock 的还原不接管按下/松开，也不按当前桌面过滤窗口。
    // 只关联这次松手和随之而来的同一应用激活通知。
    private var nativeRestoreRelease: TimeInterval?

    private func isNativeRestoreLocked(_ pid: pid_t, at time: TimeInterval) -> Bool {
        guard restoreTargetPID == pid, let nativeRestoreRelease else { return false }
        return time < nativeRestoreRelease + 1.2
    }

    // AX 接受还原请求时，窗口可能仍在逐个展开。只为同一前台应用保留一次后续收起。
    // 状态由 stateLock 保护，不持有窗口对象，也不在无点击时启动轮询。
    private final class RestoreBatch {
        let pid: pid_t
        let config: DockFlipConfig
        var deadline: TimeInterval
        var visibleBy: TimeInterval = .infinity
        var windowIDs: Set<CGWindowID>?
        // 只接纳已确认的同图标单击。下一次按下尚在识别或等待松开时不能认领它的编号。
        var minimizeGeneration: UInt64?

        init(pid: pid_t, config: DockFlipConfig, now: TimeInterval) {
            self.pid = pid
            self.config = config
            deadline = now + 8
        }
    }
    private var recentRestore: RestoreBatch?

    /// 仅跟踪由本服务发起的当前桌面多窗收起。窗口回执只在串行 actionQueue 读写。
    private final class MinimizeBatch {
        let pid: pid_t
        let count: Int
        let config: DockFlipConfig
        let deadline: TimeInterval
        var minimized: [AXUIElement] = []

        init(pid: pid_t, count: Int, started: TimeInterval, config: DockFlipConfig) {
            self.config = config
            self.pid = pid
            self.count = count
            // 用时间限制陈旧请求的寿命，是否还原仍取决于每个窗口的实际状态。
            self.deadline = started + min(8, max(1.2, Double(count) * 0.5))
        }
    }
    // 同一应用的下一击可等待这一批写完。切走、暂停或换桌面会立即取消后续写入。
    private var activeBatch: MinimizeBatch?
    private var lastMinimizeBatch: MinimizeBatch?
    private var pendingReverse: MinimizeBatch?
    /// 当前尚未抬起确认的预取容器（一旦抬起确认便移交所有权并置空，后续连点互不干扰）
    private var pendingRestorePrefetch: PrefetchBox<[AXUIElement]?>?
    private var pendingOtherSpaceRestorePrefetch: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
    private var pendingMinimizePrefetch: PrefetchBox<PrefetchedMinimizeSnapshot>?
    /// 正在执行中的单 PID 互斥集合，防止连点时对同一应用叠加重复 AX 收起操作
    private var inFlightFlipPIDs: Set<pid_t> = []
    /// 抑制对本应用自身触发收起后紧随而来的 Dock reopen 回弹
    private var suppressSelfReopenUntil: TimeInterval = 0
    private var selfFlipCompleted: Bool = false
    private var pendingSelfFlipGeneration: UInt64?
    /// 若按下阶段已吞并 leftMouseDown（仅限当前桌面模式用于阻断 Dock 跨桌面跳转），保留副本，交还时沿用同一设备的事件编号、点击次数和位置
    private var swallowedMouseDown: CGEvent?

    // 独立高优先级 EventTap 专用线程及其 CFRunLoop
    // 同一轮启动的调用方共享一次等待。暂停、停止或超时后，旧任务不能提交到下一轮。
    private var tapGeneration: UInt64 = 0
    private var pendingStart: DispatchGroup?
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var tapActive: Bool = false
    private var isPausedState: Bool = false

    // 每一层只有在左键和拖动监听都就绪时才能接管按下。端口仅由监听线程操作。
    private final class MouseTaps {
        let location: CGEventTapLocation
        let click: CFMachPort
        let drag: CFMachPort
        let clickSource: CFRunLoopSource
        let dragSource: CFRunLoopSource
        var trackingDrag = false
        var throttle = TapAutoRestartThrottle()
        var recoveryFailed = false

        init(location: CGEventTapLocation, click: CFMachPort, drag: CFMachPort,
             clickSource: CFRunLoopSource, dragSource: CFRunLoopSource) {
            self.location = location
            self.click = click
            self.drag = drag
            self.clickSource = clickSource
            self.dragSource = dragSource
        }

        var valid: Bool { CFMachPortIsValid(click) && CFMachPortIsValid(drag) }

        func setDrag(_ enabled: Bool) {
            guard trackingDrag != enabled else { return }
            CGEvent.tapEnable(tap: drag, enable: enabled)
            trackingDrag = enabled && CGEvent.tapIsEnabled(tap: drag)
        }

        func pause() {
            setDrag(false)
            if CGEvent.tapIsEnabled(tap: click) { CGEvent.tapEnable(tap: click, enable: false) }
        }

        func remove(from loop: CFRunLoop) {
            pause()
            CFRunLoopRemoveSource(loop, clickSource, .commonModes)
            CFRunLoopRemoveSource(loop, dragSource, .commonModes)
            CFMachPortInvalidate(click)
            CFMachPortInvalidate(drag)
        }
    }

    private var primaryTaps: MouseTaps?
    private var sessionTaps: MouseTaps?
    private var hidClicks = DockClickHistory()

    /// 单槽位分应用配置解析缓存：同一配置版本下连点同一应用免去字典拷贝与路径归一化
    private var resolvedConfigCache: (version: UInt64, path: String?, config: DockFlipConfig)?

    // 低频合并健康检查（2 分钟周期 + 30 秒弹性，含 Tap 失活自动拉起）
    private let healthQueue = DispatchQueue(label: "com.dockflip.tap-health", qos: .background)
    private var healthTimer: DispatchSourceTimer?
    private var lastHealthCheckTimestamp: TimeInterval = -.infinity
    private let minHealthCheckInterval: TimeInterval = 15.0
    private let healthTimerIntervalSeconds: TimeInterval = 120.0

    // 异步执行隐藏/最小化动作的专用队列
    private let actionQueue = DispatchQueue(label: "com.dockflip.action", qos: .userInteractive)
    // 调度中心 / 应用程序窗口右键关闭专用并发队列（多窗连续右键并行关闭，不阻塞彼此也不影响左键队列）
    private let exposeCloseQueue = DispatchQueue(
        label: "com.dockflip.expose-close",
        qos: .userInteractive,
        attributes: .concurrent
    )

    public var onAccessibilityRevoked: (() -> Void)?
    /// 系统禁用监听器或健康检查改变其可用状态时，在主线程通知界面。
    public var onHealthChanged: ((Bool) -> Void)?
    public var onAppFlipped: ((pid_t, FlipAction) -> Void)?
    public var onExposeWindowClosed: ((pid_t, CGWindowID) -> Void)?

    public var isRunning: Bool {
        tapLifecycleLock.lock()
        let active = tapActive
        tapLifecycleLock.unlock()
        return active
    }

    public init(
        settings: DockFlipSettings,
        inspector: DockItemInspecting = SystemDockItemInspector(),
        flipper: AppFlipping = SystemAppFlipper(),
        decisionEngine: DockClickDecisionEngine = DockClickDecisionEngine(),
        exposeInspector: ExposeWindowInspecting = SystemExposeWindowInspector()
    ) {
        self.settings = settings
        self.inspector = inspector
        self.flipper = flipper
        self.decisionEngine = decisionEngine
        self.exposeInspector = exposeInspector
    }

    deinit {
        stop()
    }

    public static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAccessibilityPrompt() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func updateDockZones(_ zones: [ScreenDockZone]) {
        stateLock.lock()
        dockZones = zones
        stateLock.unlock()
    }

    /// 记录目标应用刚被激活到前台（供 AppDelegate 监听 NSWorkspace.didActivateApplicationNotification 调用）
    public func recordApplicationActivated(pid: pid_t) {
        guard pid > 0 else { return }
        let now = monotonicUptimeSeconds()
        stateLock.lock()
        // 还原发出的激活通知可以比窗口晚到，甚至正好在下一次图标识别期间到达。
        // 同一次还原已经在松手时计时。真正切走会在下方取消它，切回时仍走正常保护。
        let restoring = recentRestore.map { $0.pid == pid && now < $0.deadline } ?? false
        if !restoring && !isNativeRestoreLocked(pid, at: now) {
            if queuedFlipPID != pid { foregroundGeneration &+= 1 }
            decisionEngine.recordApplicationActivated(pid: pid, at: now)
        }
        cancelUnrelatedActionsLocked(target: pid)
        stateLock.unlock()
    }

    /// 明确由系统处理的跨桌面点击可继续。其余旧手势不能在新桌面重放或夺回焦点。
    public func recordActiveSpaceChanged() {
        var cancelledExposeBox: ExposePrefetchBox?
        stateLock.lock()
        if pendingClick?.intent != .restoreOtherSpaceMRUMinimized {
            flipGeneration &+= 1
            queuedFlipPID = nil
            clearPendingClickLocked()
            pendingReverse = nil
            pendingRestorePrefetch?.cancel()
            pendingMinimizePrefetch?.cancel()
        }
        cancelledExposeBox = pendingExposeClose?.prefetchBox
        pendingExposeClose = nil
        activeBatch = nil
        lastMinimizeBatch = nil
        recentRestore = nil
        if !restoreFollowsDock {
            restoreLifecycleGeneration &+= 1
            restoreTargetPID = nil
        }
        stateLock.unlock()
        cancelledExposeBox?.cancel()
    }

    /// 供 AppDelegate.applicationShouldHandleReopen 调用：当刚刚触发本应用自身收起时抑制紧随其后的 Dock reopen 回弹
    public func shouldSuppressSelfReopen() -> Bool {
        let now = monotonicUptimeSeconds()
        stateLock.lock()
        let shouldSuppress = now < suppressSelfReopenUntil
        stateLock.unlock()
        return shouldSuppress
    }

    @discardableResult
    public func start() -> Bool {
        let initialGeneration = tapLifecycleLock.withLock { tapGeneration }
        guard settings.configSnapshot().isEnabled, Self.isAccessibilityTrusted() else {
            pause(ifCurrent: initialGeneration)
            return false
        }
        tapLifecycleLock.lock()
        // 权限查询期间若收到暂停或停止请求，不能用旧结果恢复监听。
        if isPausedState && initialGeneration != tapGeneration {
            tapLifecycleLock.unlock()
            return false
        }
        if tapActive {
            tapLifecycleLock.unlock()
            ensureHealthy()
            return true
        }

        let ready: DispatchGroup
        if let pendingStart {
            ready = pendingStart
        } else {
            // 上一个线程已经收到停止请求，但尚未清理完它的监听句柄。
            guard tapThread == nil || tapRunLoop != nil else {
                tapLifecycleLock.unlock()
                return false
            }
            isPausedState = false
            tapGeneration &+= 1
            ready = DispatchGroup()
            ready.enter()
            pendingStart = ready
            if let loop = tapRunLoop {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    self?.completeStart(on: loop, request: ready)
                }
                CFRunLoopWakeUp(loop)
            } else {
                startTapThreadLocked(request: ready)
            }
        }
        let generation = tapGeneration
        tapLifecycleLock.unlock()

        let timedOut = ready.wait(timeout: .now() + 1.5) == .timedOut
        return tapLifecycleLock.withLock {
            if timedOut, pendingStart === ready {
                invalidateSessionLocked()
                _ = stopTapThreadLocked()
            }
            return tapGeneration == generation && tapActive
        }
    }

    public func setPaused(_ paused: Bool) {
        if paused {
            pause()
        } else {
            _ = start()
        }
    }

    @discardableResult
    private func pause(ifCurrent generation: UInt64? = nil) -> UInt64? {
        tapLifecycleLock.lock()
        guard !isPausedState, generation == nil || generation == tapGeneration else {
            tapLifecycleLock.unlock()
            return nil
        }
        isPausedState = true
        invalidateSessionLocked()
        let pausedGeneration = tapGeneration
        if let runLoop = tapRunLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                guard let self, self.currentTapRunLoop() === runLoop, self.isPaused() else { return }
                self.primaryTaps?.pause()
                self.sessionTaps?.pause()
                self.hidClicks = DockClickHistory()
            }
            CFRunLoopWakeUp(runLoop)
        }
        tapLifecycleLock.unlock()
        cancelPendingActions()
        return pausedGeneration
    }

    public func ensureHealthy(forceReinstall: Bool = false) {
        guard let generation = activeGeneration() else { return }
        healthQueue.async { [weak self] in
            autoreleasepool {
                self?.performHealthCheckOnHealthQueue(generation: generation, forceReinstall: forceReinstall)
            }
        }
    }

    public func stop() {
        let stopped = tapLifecycleLock.withLock {
            isPausedState = true
            invalidateSessionLocked()
            return stopTapThreadLocked()
        }
        cancelPendingActions()
        _ = stopped?.wait(timeout: .now() + 1.0)
    }

    /// 暂停、休眠或切换登录会话后，不应执行旧手势排队的窗口操作。
    public func cancelPendingActions() {
        stateLock.lock()
        flipGeneration &+= 1
        queuedFlipPID = nil
        restoreLifecycleGeneration &+= 1
        restoreTargetPID = nil
        restoreFollowsDock = false
        activeBatch = nil
        lastMinimizeBatch = nil
        recentRestore = nil
        pendingReverse = nil
        let staleRestoreBox = pendingRestorePrefetch
        let staleOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
        let staleMinimizeBox = pendingMinimizePrefetch
        let staleExposeBox = pendingExposeClose?.prefetchBox
        pendingRestorePrefetch = nil
        pendingOtherSpaceRestorePrefetch = nil
        pendingMinimizePrefetch = nil
        pendingExposeClose = nil
        exposeCloseGeneration &+= 1
        lastExposeCloseTimeByWindowID.removeAll(keepingCapacity: true)
        clearPendingClickLocked()
        // 已吞掉的按下仍需配对丢弃在途的抬起。若系统直接停掉监听，新按下会清除该标记。
        inFlightFlipPIDs.removeAll()
        suppressSelfReopenUntil = 0
        selfFlipCompleted = false
        pendingSelfFlipGeneration = nil
        decisionEngine.reset()
        stateLock.unlock()
        staleRestoreBox?.cancel()
        staleOtherSpaceRestoreBox?.cancel()
        staleMinimizeBox?.cancel()
        staleExposeBox?.cancel()
    }

    // MARK: - 独立高优先级 EventTap 线程

    private func startTapThreadLocked(request: DispatchGroup) {
        let thread = Thread { [weak self] in
            autoreleasepool {
                guard let loop = CFRunLoopGetCurrent() else { return }
                // 必须先取得所有权。迟到的线程在这里退出，不能留下无人管理的 RunLoop。
                guard self?.publishTapLoop(loop, request: request) == true else { return }
                let timer = CFRunLoopTimerCreateWithHandler(
                    kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 60 * 60 * 24 * 365 * 10, 0, 0, 0
                ) { _ in }
                if let timer { CFRunLoopAddTimer(loop, timer, .commonModes) }
                self?.completeStart(on: loop, request: request)
                CFRunLoopRun()
                if let timer { CFRunLoopTimerInvalidate(timer) }
            }
        }
        thread.name = "com.dockflip.event-tap"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 256 * 1024
        tapThread = thread
        thread.start()
    }

    private func publishTapLoop(_ loop: CFRunLoop, request: DispatchGroup) -> Bool {
        tapLifecycleLock.withLock {
            guard pendingStart === request, tapThread === Thread.current else { return false }
            tapRunLoop = loop
            return true
        }
    }

    private func completeStart(on loop: CFRunLoop, request: DispatchGroup) {
        guard tapLifecycleLock.withLock({ pendingStart === request }) else { return }
        // 快速暂停、恢复时，暂停回调可能已经失效。新会话不能沿用旧手势的拖动监听。
        setDragTracking(false)
        hidClicks = DockClickHistory()
        let active = activateTaps(on: loop)
        tapLifecycleLock.withLock {
            guard pendingStart === request else { return }
            if active {
                tapActive = true
                pendingStart = nil
                startHealthTimer(generation: tapGeneration)
                request.leave()
            } else {
                invalidateSessionLocked()
                _ = stopTapThreadLocked()
            }
        }
    }

    private func invalidateSessionLocked() {
        tapGeneration &+= 1
        tapActive = false
        if pendingStart != nil, tapRunLoop == nil { tapThread = nil }
        pendingStart?.leave()
        pendingStart = nil
        stopHealthTimer()
    }

    private func stopTapThreadLocked() -> DispatchSemaphore? {
        guard let loop = tapRunLoop else { return nil }
        tapRunLoop = nil
        let stopped = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.teardownTaps(on: loop)
            CFRunLoopStop(loop)
            if let self { self.tapLifecycleLock.withLock { self.tapThread = nil } }
            stopped.signal()
        }
        CFRunLoopWakeUp(loop)
        return Thread.current === tapThread ? nil : stopped
    }

    private func currentTapRunLoop() -> CFRunLoop? {
        tapLifecycleLock.lock()
        let rl = tapRunLoop
        tapLifecycleLock.unlock()
        return rl
    }

    private func activeGeneration() -> UInt64? {
        tapLifecycleLock.withLock { tapActive ? tapGeneration : nil }
    }

    private func isPaused() -> Bool {
        tapLifecycleLock.lock()
        let paused = isPausedState
        tapLifecycleLock.unlock()
        return paused
    }

    private func activateTaps(on runLoop: CFRunLoop, forceReinstall: Bool = false) -> Bool {
        guard settings.configSnapshot().isEnabled, !isPaused() else { return false }
        guard !forceReinstall, let primaryTaps, primaryTaps.valid, sessionTaps?.valid != false else {
            return installTaps(on: runLoop)
        }
        func restore(_ taps: MouseTaps) -> Bool {
            if !CGEvent.tapIsEnabled(tap: taps.click) {
                interruptPress(on: taps)
                CGEvent.tapEnable(tap: taps.click, enable: true)
                guard CGEvent.tapIsEnabled(tap: taps.click) else { return false }
            }
            taps.recoveryFailed = false
            return true
        }
        let primaryActive = restore(primaryTaps)
        let sessionActive = sessionTaps.map(restore) ?? false
        return primaryActive || sessionActive || installTaps(on: runLoop)
    }

    private func installTaps(on runLoop: CFRunLoop) -> Bool {
        teardownTaps(on: runLoop)

        let clickMask = (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.leftMouseUp.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseUp.rawValue)
        let dragMask = CGEventMask(1) << CGEventType.leftMouseDragged.rawValue
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let primaryClick: CGEventTapCallBack = { proxy, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<DockEventTapService>.fromOpaque(info).takeUnretainedValue()
                .handlePrimaryMouseEvent(type: type, event: event, proxy: proxy)
        }
        let primaryDrag: CGEventTapCallBack = { proxy, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<DockEventTapService>.fromOpaque(info).takeUnretainedValue()
                .handleDragTrackEvent(type: type, event: event, proxy: proxy)
        }
        let sessionClick: CGEventTapCallBack = { proxy, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<DockEventTapService>.fromOpaque(info).takeUnretainedValue()
                .handlePrimaryMouseEvent(type: type, event: event, proxy: proxy, fallback: true)
        }
        let sessionDrag: CGEventTapCallBack = { proxy, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<DockEventTapService>.fromOpaque(info).takeUnretainedValue()
                .handleDragTrackEvent(type: type, event: event, proxy: proxy, fallback: true)
        }

        func install(_ location: CGEventTapLocation, fallback: Bool = false) -> MouseTaps? {
            func create(_ mask: CGEventMask, _ callback: CGEventTapCallBack) -> CFMachPort? {
                CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                  eventsOfInterest: mask, callback: callback, userInfo: refcon)
            }
            guard let click = create(clickMask, fallback ? sessionClick : primaryClick) else { return nil }
            guard let drag = create(dragMask, fallback ? sessionDrag : primaryDrag) else {
                CFMachPortInvalidate(click)
                return nil
            }
            guard let clickSource = CFMachPortCreateRunLoopSource(nil, click, 0),
                  let dragSource = CFMachPortCreateRunLoopSource(nil, drag, 0) else {
                CFMachPortInvalidate(click)
                CFMachPortInvalidate(drag)
                return nil
            }
            let taps = MouseTaps(location: location, click: click, drag: drag,
                                 clickSource: clickSource, dragSource: dragSource)
            CGEvent.tapEnable(tap: drag, enable: false)
            CFRunLoopAddSource(runLoop, dragSource, .commonModes)
            CFRunLoopAddSource(runLoop, clickSource, .commonModes)
            let enabled = settings.configSnapshot().isEnabled && !isPaused() && currentTapRunLoop() === runLoop
            CGEvent.tapEnable(tap: click, enable: enabled)
            guard enabled, CGEvent.tapIsEnabled(tap: click) else {
                taps.remove(from: runLoop)
                return nil
            }
            return taps
        }

        // HID 优先；部分驱动吞掉原始事件后只向 Session 重发。任一层不可用时另一层仍独立工作。
        if let hid = install(.cghidEventTap) {
            primaryTaps = hid
            sessionTaps = install(.cgSessionEventTap, fallback: true)
        } else {
            primaryTaps = install(.cgSessionEventTap)
        }
        return primaryTaps != nil
    }

    private func teardownTaps(on runLoop: CFRunLoop) {
        interruptPress()
        primaryTaps?.remove(from: runLoop)
        sessionTaps?.remove(from: runLoop)
        primaryTaps = nil
        sessionTaps = nil
        hidClicks = DockClickHistory()
    }

    // MARK: - 极低频合并健康检查与自愈

    private func startHealthTimer(generation: UInt64) {
        healthQueue.async { [weak self] in
            guard let self, self.activeGeneration() == generation else { return }
            self.lastHealthCheckTimestamp = -.infinity
            self.healthTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.healthQueue)
            timer.schedule(
                deadline: .now() + self.healthTimerIntervalSeconds,
                repeating: self.healthTimerIntervalSeconds,
                leeway: .seconds(30)
            )
            timer.setEventHandler { [weak self] in
                autoreleasepool {
                    self?.performHealthCheckOnHealthQueue(generation: generation, forceReinstall: false)
                }
            }
            self.healthTimer = timer
            timer.resume()
        }
    }

    private func stopHealthTimer() {
        healthQueue.async { [weak self] in
            self?.healthTimer?.cancel()
            self?.healthTimer = nil
        }
    }

    private func updateTapHealth(_ active: Bool, generation: UInt64) {
        tapLifecycleLock.lock()
        guard generation == tapGeneration, tapActive != active else {
            tapLifecycleLock.unlock()
            return
        }
        tapActive = active
        if !active { stopHealthTimer() }
        tapLifecycleLock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tapLifecycleLock.withLock({ self.tapGeneration == generation }) else { return }
            self.onHealthChanged?(self.isRunning)
        }
    }

    private func performHealthCheckOnHealthQueue(generation: UInt64, forceReinstall: Bool) {
        guard settings.configSnapshot().isEnabled, activeGeneration() == generation,
              let runLoop = currentTapRunLoop() else { return }
        let now = monotonicUptimeSeconds()
        if !forceReinstall && now - lastHealthCheckTimestamp < minHealthCheckInterval { return }
        lastHealthCheckTimestamp = now

        guard Self.isAccessibilityTrusted() else {
            guard let pausedGeneration = pause(ifCurrent: generation) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tapLifecycleLock.withLock({ self.tapGeneration == pausedGeneration }) else { return }
                self.onAccessibilityRevoked?()
            }
            return
        }
        verifyTaps(on: runLoop, generation: generation, forceReinstall: forceReinstall)
    }

    // 还原后只核对一次监听状态。无需等待下一轮巡检，也不增加周期唤醒。
    private func verifyTapsAfterRestore() {
        guard let generation = activeGeneration(), let runLoop = currentTapRunLoop() else { return }
        verifyTaps(on: runLoop, generation: generation, forceReinstall: false)
    }

    private func verifyTaps(on runLoop: CFRunLoop, generation: UInt64, forceReinstall: Bool) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self, self.activeGeneration() == generation else { return }
            let active = self.activateTaps(on: runLoop, forceReinstall: forceReinstall)
            self.updateTapHealth(active, generation: generation)
            self.stateLock.lock()
            let hasPending = (self.pendingClick != nil)
            self.stateLock.unlock()
            if !hasPending { self.setDragTracking(false) }
        }
        CFRunLoopWakeUp(runLoop)
    }

    private func currentFlipGeneration() -> UInt64 {
        stateLock.lock()
        let gen = flipGeneration
        stateLock.unlock()
        return gen
    }

    private func currentRestoreLifecycleGeneration() -> UInt64 {
        stateLock.lock()
        let gen = restoreLifecycleGeneration
        stateLock.unlock()
        return gen
    }

    private func cancelUnrelatedActionsLocked(target: pid_t?) {
        if restoreTargetPID != nil && restoreTargetPID != target {
            restoreLifecycleGeneration &+= 1
            restoreTargetPID = nil
            recentRestore = nil
        }
        if activeBatch?.pid != target {
            activeBatch = nil
        }
        if lastMinimizeBatch?.pid != target {
            lastMinimizeBatch = nil
        }
        if let pending = pendingClick, pending.pid != target {
            clearPendingClickLocked()
            pendingReverse = nil
            pendingRestorePrefetch?.cancel()
            pendingOtherSpaceRestorePrefetch?.cancel()
            pendingMinimizePrefetch?.cancel()
        }
    }

    // 某些驱动事件已有 userData，直接再写该字段可能保留旧值。只给重放副本换源，
    // 保留原事件的按键、编号和位置，并避免合成事件压制紧跟的物理输入。
    private func markReplay(_ event: CGEvent, tag: Int64) -> Bool {
        if let source = CGEventSource(stateID: .privateState) {
            source.localEventsSuppressionInterval = 0
            source.userData = tag
            event.setSource(source)
        } else {
            event.setIntegerValueField(.eventSourceUserData, value: tag)
        }
        return event.getIntegerValueField(.eventSourceUserData) == tag
    }

    // 回调内从当前监听位置插入按下，保证先于当前拖动或抬起到达 Dock。
    // 定时器和异步还原没有有效的代理，只能从监听链头投递；代理绝不跨回调保存。
    private func replay(_ event: CGEvent, before proxy: CGEventTapProxy? = nil,
                        at tapLoc: CGEventTapLocation, tag: Int64 = syntheticEventMagicTag) {
        guard markReplay(event, tag: tag) else { return }
        if let proxy {
            event.tapPostEvent(proxy)
        } else {
            event.timestamp = DispatchTime.now().uptimeNanoseconds
            event.post(tap: tapLoc)
        }
    }

    // 发生超时时系统可能已放行原始按下。不能再补按，或者吞掉后续真实松开。
    private func interruptPress() {
        var cancelledExposeBox: ExposePrefetchBox?
        stateLock.lock()
        swallowedMouseDown = nil
        if pendingClick != nil {
            if recentRestore?.minimizeGeneration != nil { recentRestore = nil }
            clearPendingClickLocked()
            pendingReverse = nil
            pendingRestorePrefetch?.cancel()
            pendingOtherSpaceRestorePrefetch?.cancel()
            pendingMinimizePrefetch?.cancel()
        }
        cancelledExposeBox = pendingExposeClose?.prefetchBox
        pendingExposeClose = nil
        stateLock.unlock()
        cancelledExposeBox?.cancel()
    }

    private func clearPendingClickLocked() {
        pendingClick = nil
        longPressTimer?.cancel()
        longPressTimer = nil
    }

    private func scheduleLongPressLocked(generation: UInt64, downTime: TimeInterval) {
        // 窗口查询可以阻塞 actionQueue；长按判定只依赖鼠标时间，须能独立交还 Dock。
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            if let runLoop = self.currentTapRunLoop() {
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    self?.releaseLongPress(generation: generation)
                }
                CFRunLoopWakeUp(runLoop)
            } else {
                self.releaseLongPress(generation: generation)
            }
        }
        let delay = downTime + DockClickDecisionEngine.defaultMaxClickDurationSeconds - monotonicUptimeSeconds()
        timer.schedule(deadline: .now() + max(0, delay))
        longPressTimer = timer
        timer.resume()
    }

    private func releaseLongPress(generation: UInt64) {
        stateLock.lock()
        guard flipGeneration == generation, pendingClick != nil else {
            stateLock.unlock()
            return
        }
        longPressTimer = nil
        let down = swallowedMouseDown?.copy()
        let origin = pressEvent.location
        stateLock.unlock()
        // 已排队的轻点按原始时间交给抬起判断。虚拟按键可能只在会话状态中保持按下。
        guard let down, CGEventSource.buttonState(.hidSystemState, button: .left)
            || (origin == .cgSessionEventTap && CGEventSource.buttonState(.combinedSessionState, button: .left)) else { return }
        let tag = (Self.longPressPrefix << 32) | Int64(UInt32(truncatingIfNeeded: generation))
        replay(down, at: origin, tag: tag)
    }

    // 投递期间若松开或拖动先到，它们已处理原始按下，迟到的副本必须丢弃。
    private func acceptLongPress(_ event: CGEvent, tag: Int64) -> Unmanaged<CGEvent>? {
        // HID 接受后，Session 只能直通该副本，不能再次校验已结清的长按。
        guard markReplay(event, tag: Self.syntheticEventMagicTag) else { return nil }
        stateLock.lock()
        guard pendingClick != nil, swallowedMouseDown != nil,
              UInt32(truncatingIfNeeded: tag) == UInt32(truncatingIfNeeded: flipGeneration) else {
            stateLock.unlock()
            return nil
        }
        swallowedMouseDown = nil
        cancelUnrelatedActionsLocked(target: nil)
        stateLock.unlock()
        setDragTracking(false)
        return Unmanaged.passUnretained(event)
    }

    // MARK: - 按下记录 + 抬起触发（保序零竞态 + 完整支持拖动与长按）

    // 中断只撤销从该层接管的点击，另一层交给 Dock 的长按和拖动不受影响。
    private func interruptPress(on taps: MouseTaps) {
        if stateLock.withLock({ pressEvent.location == taps.location }) {
            interruptPress()
            setDragTracking(false)
        } else {
            var cancelledExposeBox: ExposePrefetchBox?
            stateLock.lock()
            if pendingExposeClose?.tapLocation == taps.location {
                cancelledExposeBox = pendingExposeClose?.prefetchBox
                pendingExposeClose = nil
            }
            stateLock.unlock()
            cancelledExposeBox?.cancel()
        }
    }

    private func recoverClickTap(fallback: Bool) {
        guard let taps = fallback ? sessionTaps : primaryTaps else {
            interruptPress()
            return
        }
        guard !CGEvent.tapIsEnabled(tap: taps.click), !taps.recoveryFailed,
              let generation = activeGeneration(), settings.configSnapshot().isEnabled else { return }
        interruptPress(on: taps)
        if taps.throttle.shouldAllowRestart(at: monotonicUptimeSeconds()) {
            CGEvent.tapEnable(tap: taps.click, enable: true)
            if CGEvent.tapIsEnabled(tap: taps.click) { return }
        }
        taps.recoveryFailed = true
        if let other = fallback ? primaryTaps : sessionTaps, CGEvent.tapIsEnabled(tap: other.click) { return }
        updateTapHealth(false, generation: generation)
    }

    private func handlePrimaryMouseEvent(
        type: CGEventType, event: CGEvent, proxy: CGEventTapProxy? = nil, fallback: Bool = false
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recoverClickTap(fallback: fallback)
            return Unmanaged.passUnretained(event)
        }
        let isLeft = (type == .leftMouseDown || type == .leftMouseUp)
        let isRight = (type == .rightMouseDown || type == .rightMouseUp)
        guard isLeft || isRight else { return Unmanaged.passUnretained(event) }

        let tag = event.getIntegerValueField(.eventSourceUserData)
        if tag == Self.syntheticEventMagicTag { return Unmanaged.passUnretained(event) }
        if type == .leftMouseDown, tag >> 32 == Self.longPressPrefix {
            return acceptLongPress(event, tag: tag)
        }

        if fallback, let swallowed = hidClicks.takeCopy(type, event: event) {
            return swallowed ? nil : Unmanaged.passUnretained(event)
        }
        let location = fallback ? CGEventTapLocation.cgSessionEventTap : primaryTaps?.location ?? .cghidEventTap
        let result: Unmanaged<CGEvent>?
        if isLeft {
            result = type == .leftMouseDown
                ? handleLeftMouseDownEvent(event, from: location)
                : handleLeftMouseUpEvent(event, proxy: proxy)
        } else {
            result = type == .rightMouseDown
                ? handleRightMouseDownEvent(event, from: location)
                : handleRightMouseUpEvent(event)
        }
        if location == .cghidEventTap {
            hidClicks.record(type, event: event, swallowed: result == nil)
        }
        return result
    }

    // MARK: - 调度中心 / 应用程序窗口右键直接关闭窗口

    private func handleRightMouseDownEvent(_ event: CGEvent, from origin: CGEventTapLocation) -> Unmanaged<CGEvent>? {
        let modified = !event.flags.intersection(Self.relevantModifiersMask).isEmpty

        stateLock.lock()
        let abandonedBox = pendingExposeClose?.prefetchBox
        pendingExposeClose = nil
        stateLock.unlock()
        abandonedBox?.cancel()

        guard !modified else { return Unmanaged.passUnretained(event) }
        let config = settings.configSnapshot()
        guard config.isEnabled, config.rightClickCloseInExpose, !isPaused(),
              let closer = flipper as? ExposeWindowClosing else {
            return Unmanaged.passUnretained(event)
        }

        let location = event.location
        let received = monotonicUptimeSeconds()
        let now = DockEventClock.seconds(event.timestamp, now: received)

        var target: ExposeWindowTarget?
        autoreleasepool {
            target = exposeInspector.inspectExposeWindow(at: location)
        }
        guard let hit = target, hit.windowID != 0, hit.ownerPID > 0 else {
            return Unmanaged.passUnretained(event)
        }

        let box = ExposePrefetchBox()
        stateLock.lock()
        guard !isPaused() else {
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }
        exposeCloseGeneration &+= 1
        let generation = exposeCloseGeneration
        pendingExposeClose = PendingExposeClose(
            generation: generation,
            downLocation: location,
            downTime: now,
            pressTimeBound: min(now, received),
            eventNumber: event.getIntegerValueField(.mouseEventNumber),
            tapLocation: origin,
            target: hit,
            prefetchBox: box
        )
        stateLock.unlock()

        // 按下阶段在独立并发队列只读预取目标窗口与 AXCloseButton，抬起瞬间 0ms 直发关闭
        exposeCloseQueue.async {
            autoreleasepool {
                guard !box.isCancelled else { return }
                let prefetched = closer.prefetchCloseTarget(
                    pid: hit.ownerPID,
                    windowID: hit.windowID
                ) { !box.isCancelled }
                box.complete(with: prefetched)
            }
        }

        return nil
    }

    private func handleRightMouseUpEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        // 极速快路径：非调度中心/应用程序窗口待关闭右键直接放行，零分配
        stateLock.lock()
        guard let pending = pendingExposeClose else {
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }
        let releaseNumber = event.getIntegerValueField(.mouseEventNumber)
        let numbered = pending.eventNumber != 0 && releaseNumber != 0
        let now = eventTime(event)
        let unrelated = (numbered && releaseNumber != pending.eventNumber)
            || pending.pressTimeBound - now > DockClickDecisionEngine.clockTolerance(pending.pressTimeBound, now)
        if unrelated {
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }
        pendingExposeClose = nil

        let upLocation = event.location
        let modified = !event.flags.intersection(Self.relevantModifiersMask).isEmpty
        let shouldClose = ExposeCloseGesture.shouldCloseOnRelease(
            downLocation: pending.downLocation,
            upLocation: upLocation,
            thumbnailFrame: pending.target.frame,
            pressDuration: now - pending.downTime,
            hasModifiers: modified
        )

        let wid = pending.target.windowID
        let pid = pending.target.ownerPID
        var allowed = false
        if shouldClose, !isPaused() {
            let config = settings.configSnapshot()
            if config.isEnabled, config.rightClickCloseInExpose {
                let lastClose = lastExposeCloseTimeByWindowID[wid] ?? -.infinity
                if !inFlightExposeCloseWindowIDs.contains(wid),
                   now - lastClose >= ExposeCloseGesture.sameWindowCooldownSeconds {
                    inFlightExposeCloseWindowIDs.insert(wid)
                    if lastExposeCloseTimeByWindowID.count >= 32 {
                        lastExposeCloseTimeByWindowID.removeAll(keepingCapacity: true)
                    }
                    lastExposeCloseTimeByWindowID[wid] = now
                    allowed = true
                }
            }
        }
        stateLock.unlock()

        guard allowed, let closer = flipper as? ExposeWindowClosing else {
            pending.prefetchBox?.cancel()
            return nil
        }

        let performClose: (PrefetchedCloseWindow?) -> Void = { [weak self] prefetched in
            autoreleasepool {
                guard let self else { return }
                defer {
                    self.stateLock.lock()
                    self.inFlightExposeCloseWindowIDs.remove(wid)
                    self.stateLock.unlock()
                }
                let current = self.settings.configSnapshot()
                guard current.isEnabled, current.rightClickCloseInExpose, !self.isPaused() else {
                    return
                }
                let closed = closer.closeWindow(
                    pid: pid,
                    windowID: wid,
                    prefetched: prefetched
                ) { [weak self] in
                    guard let self else { return false }
                    let cfg = self.settings.configSnapshot()
                    return cfg.isEnabled && cfg.rightClickCloseInExpose && !self.isPaused()
                }
                if closed, let callback = self.onExposeWindowClosed {
                    DispatchQueue.main.async {
                        callback(pid, wid)
                    }
                }
            }
        }

        if let box = pending.prefetchBox {
            box.consume { [weak self] prefetched in
                self?.exposeCloseQueue.async {
                    performClose(prefetched)
                }
            }
        } else {
            exposeCloseQueue.async {
                performClose(nil)
            }
        }

        return nil
    }

    // 在任何 AX 查询前取时。长按定时器、激活通知和点击必须使用同一个时间基准。
    private func eventTime(_ event: CGEvent) -> TimeInterval {
        DockEventClock.seconds(event.timestamp, now: monotonicUptimeSeconds())
    }

    private func handleLeftMouseDownEvent(_ event: CGEvent, from origin: CGEventTapLocation) -> Unmanaged<CGEvent>? {
        let location = event.location
        let modified = !event.flags.intersection(Self.relevantModifiersMask).isEmpty

        // 单次加锁同时推进代际号（取消未执行的延迟操作/回弹校验）、清理残留态、完成 O(1) Dock 边缘预过滤
        stateLock.lock()
        flipGeneration &+= 1
        let downGeneration = flipGeneration
        queuedFlipPID = nil
        let foregroundAtPress = foregroundGeneration
        let abandonedRestoreBox = pendingRestorePrefetch
        let abandonedOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
        let abandonedMinimizeBox = pendingMinimizePrefetch
        pendingRestorePrefetch = nil
        pendingOtherSpaceRestorePrefetch = nil
        pendingMinimizePrefetch = nil
        swallowedMouseDown = nil
        // 若上一击对本应用自身的收起已完成，或尚未执行便已被本次连点取消，立刻解除 reopen 抑制避免吞掉本击还原
        if selfFlipCompleted || pendingSelfFlipGeneration != nil {
            suppressSelfReopenUntil = 0
            selfFlipCompleted = false
            pendingSelfFlipGeneration = nil
        }
        let hadPending = (pendingClick != nil)
        if hadPending { clearPendingClickLocked() }
        pendingReverse = nil
        let inDockZone = dockZones.isEmpty || DockHitZoneTester.contains(point: location, in: dockZones)
        if modified || !inDockZone { cancelUnrelatedActionsLocked(target: nil) }
        stateLock.unlock()

        abandonedRestoreBox?.cancel()
        abandonedOtherSpaceRestoreBox?.cancel()
        abandonedMinimizeBox?.cancel()

        if hadPending { setDragTracking(false) }

        guard !modified, inDockZone else { return Unmanaged.passUnretained(event) }
        let (global, configVersion) = settings.configSnapshotWithVersion()
        guard global.isEnabled, !isPaused() else { return Unmanaged.passUnretained(event) }
        let received = monotonicUptimeSeconds()
        let now = DockEventClock.seconds(event.timestamp, now: received)
        let clickCount = event.getIntegerValueField(.mouseEventClickState)

        // 按下阶段评估目标状态。
        // - 当开启「仅操作当前桌面窗口」且处于「最小化」模式并确认由 DockFlip 接管本次点击时，
        //   成对拦截 leftMouseDown/leftMouseUp 以彻底阻断系统 Dock 触发跨桌面 auto-swoosh 或延迟 reopen；
        //   若随后检测到拖动（> 14pt）或长按（> 0.45s），立即重放带标记的 leftMouseDown，完整保留拖拽排序与长按菜单。
        var shouldSwallowDown = false
        autoreleasepool {
            guard let clickedApp = inspector.inspectDockApp(at: location, configuration: global) else {
                stateLock.lock()
                cancelUnrelatedActionsLocked(target: nil)
                stateLock.unlock()
                return
            }

            let config: DockFlipConfig
            if !global.hasRules {
                config = global
            } else if let cached = resolvedConfigCache,
                      cached.version == configVersion,
                      cached.path == clickedApp.applicationPath {
                config = cached.config
            } else {
                let resolved = global.resolved(for: clickedApp.applicationPath)
                resolvedConfigCache = (configVersion, clickedApp.applicationPath, resolved)
                config = resolved
            }
            let clickSnapshot = DockClickEventSnapshot(
                modifiers: [],
                clickCount: clickCount,
                timestamp: now
            )

            stateLock.lock()
            guard flipGeneration == downGeneration, foregroundGeneration == foregroundAtPress else {
                stateLock.unlock()
                return
            }
            cancelUnrelatedActionsLocked(target: config.isEnabled ? clickedApp.pid : nil)
            if let batch = recentRestore, batch.config != config || now >= batch.deadline {
                recentRestore = nil
            }
            let candidatePending = decisionEngine.evaluatePress(
                event: clickSnapshot,
                downLocation: location,
                clickedApp: clickedApp,
                config: config,
                restoringCurrentSpace: recentRestore.map { $0.pid == clickedApp.pid && now < $0.visibleBy } ?? false
            )
            // 多窗分批动画时 WindowServer 仍报告部分可见。只接受通过冷却检查、
            // 命中同一前台应用的第二击；松手后再根据原批次的真实回执确认。
            var pending = candidatePending
            if let candidate = candidatePending, case .flip = candidate.intent {
                if let batch = lastMinimizeBatch,
                   batch.pid == clickedApp.pid, batch.config == config, now < batch.deadline,
                   config.currentSpaceOnly, config.flipAction == .minimize, config.minimizeScope == .allWindows {
                    pendingReverse = batch
                    pending = PendingDockClick(
                        downLocation: location, downTime: now, pid: clickedApp.pid,
                        intent: config.restoreAllMinimizedOnClick ? .restoreAllMinimized : .restoreFrontMinimized,
                        currentSpaceOnly: true
                    )
                } else if inFlightFlipPIDs.contains(clickedApp.pid), recentRestore?.pid != clickedApp.pid {
                    // 跨桌面还原在成功后才补记动作。在回执到达前也要保留原始保护期。
                    if !isNativeRestoreLocked(clickedApp.pid, at: now)
                        || decisionEngine.isWithinActionGuard(at: now, since: nativeRestoreRelease) {
                        pending = nil
                    }
                }
            }
            pending?.applicationPath = clickedApp.applicationPath
            pending?.effectiveConfig = config
            pendingClick = pending
            if pending != nil {
                // 配对下界不能晚于实际收到按下的时刻，否则快钟驱动会让后续真实拖动和松开失效。
                pressEvent = (event.getIntegerValueField(.mouseEventNumber), min(now, received), origin)
            }
            if pending == nil, let batch = recentRestore, batch.pid == clickedApp.pid,
               batch.minimizeGeneration != nil, clickedApp.isFrontmost, !clickedApp.isHidden {
                // 保护期内的补点不改变上一击已确认的意图。
                batch.minimizeGeneration = downGeneration
            }

            // 仅对留在当前桌面的操作（.flip / 当前桌面最小化还原）成对拦截点击；
            // .restoreOtherSpaceMRUMinimized（优先级 3/4 候选）始终放行给系统 Dock 完成跨桌面跳转。
            if let pending = pending,
               pending.currentSpaceOnly,
               config.flipAction == .minimize {
                switch pending.intent {
                case .flip, .restoreAllMinimized, .restoreFrontMinimized:
                    guard let down = event.copy() else {
                        clearPendingClickLocked()
                        pendingReverse = nil
                        stateLock.unlock()
                        return
                    }
                    swallowedMouseDown = down
                    shouldSwallowDown = true
                    scheduleLongPressLocked(generation: downGeneration, downTime: now)
                case .restoreOtherSpaceMRUMinimized:
                    break
                }
            }

            var newRestoreBox: PrefetchBox<[AXUIElement]?>?
            var newOtherSpaceRestoreBox: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
            var newMinimizeBox: PrefetchBox<PrefetchedMinimizeSnapshot>?
            if let pending = pending, pendingReverse == nil,
               pending.pid != ProcessInfo.processInfo.processIdentifier {
                switch pending.intent {
                case .restoreAllMinimized, .restoreFrontMinimized:
                    if !config.managedOnly, self.flipper is MinimizedWindowRestoring {
                        let box = PrefetchBox<[AXUIElement]?>()
                        pendingRestorePrefetch = box
                        newRestoreBox = box
                    }
                case .restoreOtherSpaceMRUMinimized:
                    if self.flipper is MinimizedWindowRestoring {
                        let box = PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>()
                        pendingOtherSpaceRestorePrefetch = box
                        newOtherSpaceRestoreBox = box
                    }
                case let .flip(action, _, _) where action == .minimize:
                    // 还原动画中的快照只含部分窗口。等用户松手确认后再取完整快照。
                    if recentRestore == nil, self.flipper is BounceRecoverableAppFlipping {
                        let box = PrefetchBox<PrefetchedMinimizeSnapshot>()
                        pendingMinimizePrefetch = box
                        newMinimizeBox = box
                    }
                case .flip:
                    break
                }
            }
            stateLock.unlock()

            if pending != nil && !setDragTracking(true) {
                shouldSwallowDown = false
                return
            }

            // 按下瞬间在后台串行队列只读预取目标窗口句柄（零副作用），消除抬起后的 AX 发现延迟：
            // - 批量/单窗还原：目标应用尚处于空闲态、零动画竞争，抬起时 0ms 同帧展开；
            // - 跨桌面 MRU 最小化还原（优先级 4）：预判其他桌面是否全最小化并只锁定 MRU 目标桌面；
            // - 最小化收起：预先完成 kAXWindows 与桌面过滤判定，抬起后免去 35~100ms 的二次发现耗时。
            if let pending = pending {
                let targetPID = pending.pid
                let currentSpaceOnly = pending.currentSpaceOnly
                // 松手后预取容器已交给队列。仅保留原按下或由它提交的还原，切走后停止后续 AX 查询。
                func restoreIsCurrent() -> Bool {
                    self.stateLock.withLock {
                        (self.flipGeneration == downGeneration && self.pendingClick == pending)
                            || (self.restoreTargetPID == targetPID && self.restorePressGeneration == downGeneration)
                    } && self.ruleIsCurrent(pending)
                }
                if let box = newRestoreBox,
                   let restorer = self.flipper as? MinimizedWindowRestoring {
                    actionQueue.async {
                        autoreleasepool {
                            guard !box.isCancelled, restoreIsCurrent() else { return }
                            let windows = restorer.prefetchMinimizedWindowsForRestore(
                                pid: targetPID,
                                currentSpaceOnly: currentSpaceOnly
                            ) {
                                !box.isCancelled && restoreIsCurrent()
                            }
                            box.complete(with: windows)
                        }
                    }
                } else if let box = newOtherSpaceRestoreBox,
                          let restorer = self.flipper as? MinimizedWindowRestoring {
                    actionQueue.async {
                        autoreleasepool {
                            guard !box.isCancelled, restoreIsCurrent() else { return }
                            let snapshot = restorer.prefetchOtherSpaceMRUMinimizedWindows(pid: targetPID) {
                                !box.isCancelled && restoreIsCurrent()
                            }
                            box.complete(with: snapshot)
                        }
                    }
                } else if let box = newMinimizeBox,
                          case let .flip(_, minimizeScope, _) = pending.intent,
                          let recoverable = self.flipper as? BounceRecoverableAppFlipping {
                    actionQueue.async {
                        autoreleasepool {
                            let current = {
                                !box.isCancelled && self.currentFlipGeneration() == downGeneration && self.ruleIsCurrent(pending)
                            }
                            guard current() else { return }
                            if let snapshot = recoverable.prefetchMinimizableWindows(
                                pid: targetPID,
                                scope: minimizeScope,
                                currentSpaceOnly: currentSpaceOnly,
                                shouldContinue: current
                            ) {
                                box.complete(with: snapshot)
                            }
                        }
                    }
                }
            }
        }

        return shouldSwallowDown ? nil : Unmanaged.passUnretained(event)
    }

    private func ruleIsCurrent(_ pending: PendingDockClick) -> Bool {
        settings.configSnapshot().resolved(for: pending.applicationPath) == pending.effectiveConfig
    }

    /// 收起回执可能先于 AppKit 动画完成。只在用户明确再次点击时复查，
    /// 且所有原窗口都已在当前桌面最小化才允许执行一次还原。
    private func whenBatchMinimized(
        _ batch: MinimizeBatch, pending: PendingDockClick,
        restorer: MinimizedWindowRestoring, restoreGeneration: UInt64,
        perform: @escaping ([AXUIElement]?) -> Void
    ) {
        let stillWanted = { [weak self] in
            guard let self = self,
                  self.currentRestoreLifecycleGeneration() == restoreGeneration else { return false }
            return self.ruleIsCurrent(pending)
        }
        guard batch.minimized.count == batch.count, stillWanted(),
              monotonicUptimeSeconds() < batch.deadline,
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == batch.pid, !app.isHidden else { discardRestore(restoreGeneration); return }

        let windows = restorer.prefetchMinimizedWindows(
            pid: batch.pid, currentSpaceOnly: true, shouldContinue: stillWanted
        )
        guard stillWanted(), monotonicUptimeSeconds() < batch.deadline,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == batch.pid else { discardRestore(restoreGeneration); return }
        if batch.minimized.allSatisfy({ target in windows.contains { CFEqual($0, target) } }) {
            perform(windows)
        } else {
            // 不阻塞串行队列，用户切走时下一轮直接失效。
            actionQueue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.whenBatchMinimized(
                    batch, pending: pending, restorer: restorer, restoreGeneration: restoreGeneration, perform: perform
                )
            }
        }
    }

    private func discardRestore(_ generation: UInt64) {
        stateLock.withLock {
            if restoreLifecycleGeneration == generation {
                recentRestore = nil
                nativeRestoreRelease = nil
            }
        }
    }

    // 只在明确收到第三击后等待。串行队列可随时处理其他应用，不阻塞监听或主线程。
    private func minimizeAfterRestore(
        _ batch: RestoreBatch, pending: PendingDockClick,
        remaining: Int? = nil, stalledAt: TimeInterval = 0, retriedSnapshot: Bool = false,
        perform: @escaping (UInt64, PrefetchedMinimizeSnapshot?) -> Void
    ) {
        let current = { [weak self] in
            guard let self, self.stateLock.withLock({ self.recentRestore === batch }),
                  self.ruleIsCurrent(pending),
                  let app = NSWorkspace.shared.frontmostApplication else { return false }
            return app.processIdentifier == batch.pid && !app.isHidden
        }
        var waiting = false
        func retry(_ missing: Int?, _ limit: TimeInterval, refresh: Bool = false) {
            waiting = true
            actionQueue.asyncAfter(deadline: .now() + 0.10) { [weak self] in
                self?.minimizeAfterRestore(
                    batch, pending: pending, remaining: missing, stalledAt: limit,
                    retriedSnapshot: retriedSnapshot || refresh, perform: perform
                )
            }
        }
        defer {
            if !waiting {
                stateLock.withLock {
                    if recentRestore === batch {
                        recentRestore = nil
                        queuedFlipPID = nil
                    }
                }
            }
        }
        let now = monotonicUptimeSeconds()
        guard current(), now < batch.deadline else { return }
        guard stateLock.withLock({ batch.minimizeGeneration == flipGeneration }) else {
            retry(remaining, stalledAt)
            return
        }
        let missing = batch.windowIDs.map { ids in
            ids.isEmpty ? 0 : ids.subtracting(SpaceWindowResolver.shared.onScreenWindowIDs(for: batch.pid)).count
        }
        // 窗口可能已关闭或被移走。停止进展时重新读 AX，不让一扇消失的窗口挡住整组。
        guard let missing else {
            retry(nil, 0)
            return
        }
        let limit = missing < (remaining ?? Int.max) ? now + 0.6 : stalledAt
        if missing > 0 && now < limit {
            retry(missing, limit)
            return
        }
        if missing > 0, missing == batch.windowIDs?.count { return }
        var snapshot: PrefetchedMinimizeSnapshot?
        if let flipper = flipper as? BounceRecoverableAppFlipping {
            snapshot = flipper.prefetchMinimizableWindows(
                pid: batch.pid, scope: batch.config.minimizeScope, currentSpaceOnly: true, shouldContinue: current
            )
            // WindowServer 已显示窗口，AX 仍可能短暂返回已最小化或读取超时。
            // 只重读一次，不重发写入，也不把无法确认的窗口降级为隐藏整个应用。
            let stale = snapshot.map {
                $0.eligibleWindows.isEmpty && !$0.hasFullScreenWindow && ($0.hasAlreadyMinimizedWindow || $0.isUncertain)
            } ?? true
            if missing == 0 && stale {
                if !retriedSnapshot, current() { retry(missing, limit, refresh: true) }
                return
            }
        }
        guard current() else { return }
        let generation: UInt64? = stateLock.withLock {
            guard recentRestore === batch, batch.minimizeGeneration == flipGeneration else { return nil }
            recentRestore = nil
            restoreLifecycleGeneration &+= 1
            restoreTargetPID = nil
            return flipGeneration
        }
        if let generation {
            perform(generation, snapshot)
        } else if current() {
            // AX 查询期间又有一次按下，等它确认目标和手势后重新读取窗口。
            retry(missing, limit)
        }
    }

    private func confirmRestoredFront(
        _ result: MinimizedRestoreResult, restorer: MinimizedWindowRestoring,
        pending: PendingDockClick, generation: UInt64, restoreGeneration: UInt64
    ) {
        guard result.restoredAny, let window = result.expectedFrontWindow else { return }
        actionQueue.asyncAfter(deadline: .now() + Self.restoreFrontConfirmDelay) { [weak self] in
            autoreleasepool {
                let stillWanted = { [weak self] in
                    guard let self else { return false }
                    return self.currentFlipGeneration() == generation
                        && self.currentRestoreLifecycleGeneration() == restoreGeneration
                        && self.ruleIsCurrent(pending)
                }
                guard stillWanted() else { return }
                restorer.confirmRestoredFrontWindowIfDrifted(
                    pid: pending.pid, expectedFrontWindow: window,
                    currentSpaceOnly: pending.currentSpaceOnly, shouldContinue: stillWanted
                )
            }
        }
    }

    private func handleLeftMouseUpEvent(_ event: CGEvent, proxy: CGEventTapProxy?) -> Unmanaged<CGEvent>? {
        // 极速快路径：99.9% 非待确认点击直接放行，零坐标读取与零分配
        stateLock.lock()
        let capturedDown = swallowedMouseDown
        let origin = pressEvent.location
        guard pendingClick != nil || capturedDown != nil else {
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }
        // 迟到的其他松开不能提交本次手势，也不能取消它的长按或拖动。
        // 部分输入工具不填配对编号，此时只排除明确早于按下的松开。
        let releaseNumber = event.getIntegerValueField(.mouseEventNumber)
        let numbered = pressEvent.number != 0 && releaseNumber != 0
        let now = eventTime(event)
        let unrelated = (numbered && releaseNumber != pressEvent.number)
            || pressEvent.time - now > DockClickDecisionEngine.clockTolerance(pressEvent.time, now)
        if unrelated {
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }
        swallowedMouseDown = nil
        guard let pending = pendingClick else {
            stateLock.unlock()
            // 按住期间切走或换桌面，不能在新目标上重放旧坐标。
            setDragTracking(false)
            return nil
        }
        let generation = flipGeneration
        stateLock.unlock()

        setDragTracking(false)

        let upLocation = event.location
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let currentSpaceOnly = pending.currentSpaceOnly
        let modified = !event.flags.intersection(Self.relevantModifiersMask).isEmpty
        let moved = upLocation != pending.downLocation
        let dragged = decisionEngine.isDragExceeded(from: pending.downLocation, to: upLocation)
        // 跨桌面放行点击始终交由系统 Dock 完成：绝不在 HID leftMouseUp 热路径同步发 AX IPC，
        // 避免阻塞 leftMouseUp 与后续 mouseMoved 产生乱序竞态（导致 Dock 自动隐藏卡住）。
        let deferCrossSpaceVerify = (pending.intent == .restoreOtherSpaceMRUMinimized)
        // 中途加修饰键也只能在原图标重放。按下已由 Dock 接收时，带键抬起直接放行。
        let verifyTarget = !deferCrossSpaceVerify && moved && !dragged && (!modified || capturedDown != nil)
        let ruleChanged = !ruleIsCurrent(pending)
        let targetState: DockTargetVerification = ruleChanged
            ? .leftTarget
            : (verifyTarget ? inspector.verifyDockApp(at: upLocation, expectedPID: pending.pid) : .sameApp)
        let leftTarget = (targetState == .leftTarget)
        let targetUnavailable = (targetState == .unavailable)

        stateLock.lock()
        // 复核图标期间用户可能已切换桌面或应用，过期操作不能重新提交。
        guard flipGeneration == generation, pendingClick == pending else {
            stateLock.unlock()
            return capturedDown != nil ? nil : Unmanaged.passUnretained(event)
        }
        let decision: DockClickDecision = (modified || leftTarget || targetUnavailable) ? .passThrough : decisionEngine.evaluateRelease(
            pending: pending,
            upLocation: upLocation,
            upTime: now
        )
        // 每次按下至多创建一个预取容器，统一移交给这次松手，避免旧任务影响下一击。
        let committedRestoreBox = pendingRestorePrefetch
        let committedOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
        let committedMinimizeBox = pendingMinimizePrefetch
        let reverse = pendingReverse
        clearPendingClickLocked()
        pendingReverse = nil
        lastMinimizeBatch = nil
        pendingRestorePrefetch = nil
        pendingOtherSpaceRestorePrefetch = nil
        pendingMinimizePrefetch = nil
        let afterRestore: RestoreBatch?
        if case .flip = decision, let batch = recentRestore, batch.pid == pending.pid,
           batch.config == pending.effectiveConfig {
            // 收起意图不能取消同一批仍在执行的还原，否则后面的窗口会停在中间状态。
            let alreadyQueued = batch.minimizeGeneration != nil
            batch.minimizeGeneration = generation
            if alreadyQueued {
                stateLock.unlock()
                return nil
            }
            // 按下时已确认有效，不能在用户正常按压的过程中因记录过期而漏掉松开。
            batch.deadline = max(batch.deadline, now + 0.6)
            afterRestore = batch
        } else if case .flip = decision, inFlightFlipPIDs.contains(pending.pid),
                  isNativeRestoreLocked(pending.pid, at: pending.downTime) {
            // 原生还原也在同一串行队列。让它收尾，后续收起仍按原配置和前台状态执行。
            nativeRestoreRelease = nil
            afterRestore = nil
        } else {
            afterRestore = nil
            restoreLifecycleGeneration &+= 1
            restoreTargetPID = nil
            restoreFollowsDock = false
            recentRestore = nil
        }

        switch decision {
        case .passThrough:
            break
        case .restoreAllMinimized, .restoreFrontMinimized, .restoreOtherSpaceMRUMinimized:
            restoreTargetPID = pending.pid
            restorePressGeneration = generation
            restoreFollowsDock = pending.intent == .restoreOtherSpaceMRUMinimized
            nativeRestoreRelease = capturedDown == nil ? now : nil
            if !restoreFollowsDock, capturedDown != nil, pending.pid != selfPID, let config = pending.effectiveConfig {
                recentRestore = RestoreBatch(pid: pending.pid, config: config, now: now)
            }
        case let .flip(pid, _, _, _):
            queuedFlipPID = pid
            if pid == selfPID {
                suppressSelfReopenUntil = now + Self.selfReopenSuppressionWindow
                selfFlipCompleted = false
                pendingSelfFlipGeneration = generation
            }
        }
        let restoreGeneration = restoreLifecycleGeneration
        let foregroundAtRelease = foregroundGeneration
        stateLock.unlock()

        switch decision {
        case .passThrough:
            committedRestoreBox?.cancel()
            committedOtherSpaceRestoreBox?.cancel()
            committedMinimizeBox?.cancel()
            if let down = capturedDown {
                // 仅确认已移出原图标（或规则变更）时丢弃；若只是 Dock AX 暂时超时/不可用，交还原生 Dock 避免吞点击。
                guard !leftTarget else { return nil }
                down.flags = event.flags
                replay(down, before: proxy, at: origin)
            }
            return Unmanaged.passUnretained(event)

        case let .restoreAllMinimized(pid), let .restoreFrontMinimized(pid):
            let restoreAll = pending.intent == .restoreAllMinimized

            if let restorer = self.flipper as? MinimizedWindowRestoring {
                // 只有还原结果明确要求回退时才会用到这对事件。
                let capturedUp = capturedDown == nil ? nil : event.copy()
                let performRestore: ([AXUIElement]?) -> Void = { [weak self] cachedWindows in
                    autoreleasepool {
                        guard let self = self else { return }

                        guard self.currentRestoreLifecycleGeneration() == restoreGeneration else {
                            return
                        }
                        guard self.ruleIsCurrent(pending) else {
                            self.discardRestore(restoreGeneration)
                            return
                        }

                        self.stateLock.lock()
                        // 第二击在等首批收完时，第三击已经确认。刚刚逐窗核实了收起状态，无须再展开一遍。
                        if reverse != nil, self.restoreLifecycleGeneration == restoreGeneration,
                           self.recentRestore?.minimizeGeneration != nil {
                            self.recentRestore = nil
                            self.queuedFlipPID = nil
                            self.restoreTargetPID = nil
                            self.stateLock.unlock()
                            return
                        }
                        let inserted = self.restoreLifecycleGeneration == restoreGeneration
                            && self.inFlightFlipPIDs.insert(pid).inserted
                        self.stateLock.unlock()
                        guard inserted else {
                            return
                        }
                        defer {
                            self.stateLock.lock()
                            self.inFlightFlipPIDs.remove(pid)
                            self.stateLock.unlock()
                        }

                        let shouldContinue: () -> Bool = { [weak self] in
                            guard let self = self else { return false }
                            return self.currentRestoreLifecycleGeneration() == restoreGeneration && self.ruleIsCurrent(pending)
                        }

                        let restoreResult: MinimizedRestoreResult
                        if pending.effectiveConfig?.managedOnly == true {
                            restoreResult = restorer.restoreManagedWindows(pid: pid, shouldContinue: shouldContinue)
                        } else {
                            restoreResult = restorer.restoreMinimizedWindowsDetailed(
                                pid: pid, prefetchedWindows: cachedWindows, restoreAll: restoreAll,
                                currentSpaceOnly: currentSpaceOnly, shouldContinue: shouldContinue
                            )
                        }

                        if restoreResult.restoredAny { self.verifyTapsAfterRestore() }
                        self.stateLock.withLock {
                            guard self.restoreLifecycleGeneration == restoreGeneration, let batch = self.recentRestore else { return }
                            guard restoreResult.restoredAny else { self.recentRestore = nil; return }
                            batch.windowIDs = restoreResult.restoredWindowIDs
                            let animation = Double(restoreResult.restoredWindowIDs.count) * 0.5
                            let completed = monotonicUptimeSeconds()
                            batch.visibleBy = completed + DockClickDecisionEngine.defaultDebounceIntervalSeconds
                            batch.deadline = completed + min(8, max(1.2, animation))
                        }

                        // 若极速轻点时抬起瞬间预取尚未结束，事后确认当前桌面实际已无任何最小化窗口，
                        // 且期间无新点击，则把本次点击重放给系统 Dock（Choice A：自然切去有窗口的其他桌面）。
                        if !restoreResult.restoredAny, restoreResult.shouldReplayClick, reverse == nil,
                           pending.effectiveConfig?.managedOnly != true,
                           let down = capturedDown, let up = capturedUp, shouldContinue(),
                           self.currentFlipGeneration() == generation,
                           self.inspector.verifyDockApp(at: down.location, expectedPID: pid) == .sameApp,
                           shouldContinue(), self.currentFlipGeneration() == generation {
                            self.replay(down, at: origin)
                            self.replay(up, at: origin)
                            return
                        }

                        // 多窗还原动画落定后（380ms）兜底校验：仅当期间未发生任何新点击时才修正偶发的跨窗完成态漂移
                        self.confirmRestoredFront(
                            restoreResult, restorer: restorer, pending: pending,
                            generation: generation, restoreGeneration: restoreGeneration
                        )
                    }
                }
                actionQueue.async { [weak self] in
                    if let reverse {
                        self?.whenBatchMinimized(
                            reverse, pending: pending, restorer: restorer, restoreGeneration: restoreGeneration, perform: performRestore
                        )
                    } else {
                        let result = committedRestoreBox?.takeValue()
                        // 查询失败不能等同于“已确认没有窗口”，否则会误触发跨桌面点击。
                        if case .some(nil) = result {
                            self?.discardRestore(restoreGeneration)
                            return
                        }
                        performRestore(result ?? nil)
                    }
                }
            }

            return (capturedDown != nil) ? nil : Unmanaged.passUnretained(event)

        case let .restoreOtherSpaceMRUMinimized(pid):
            // 优先级 3/4：始终放行给系统 Dock（由系统自然跳去 MRU 桌面）；
            // 若后台预取已明确返回 .some(nil)（优先级 3：其他桌面存在可见窗口），直接零开销退出，绝不干预；
            // 否则在 actionQueue 确认是否属于优先级 4（其他桌面全为最小化窗口）并仅展开 MRU 目标桌面的全部最小化窗口。
            if let peeked = committedOtherSpaceRestoreBox?.peekValue(), peeked == nil {
                discardRestore(restoreGeneration)
                return Unmanaged.passUnretained(event)
            }

            if let restorer = self.flipper as? MinimizedWindowRestoring {
                actionQueue.async { [weak self] in
                    autoreleasepool {
                        guard let self = self else { return }

                        let prefetchedResult = committedOtherSpaceRestoreBox?.takeValue()
                        if case .some(nil) = prefetchedResult {
                            self.discardRestore(restoreGeneration)
                            return
                        }

                        guard self.currentRestoreLifecycleGeneration() == restoreGeneration else {
                            return
                        }
                        guard self.ruleIsCurrent(pending) else { return }
                        if moved && !dragged,
                           self.inspector.verifyDockApp(at: upLocation, expectedPID: pid) == .leftTarget {
                            self.discardRestore(restoreGeneration)
                            return
                        }

                        self.stateLock.lock()
                        let inserted = self.inFlightFlipPIDs.insert(pid).inserted
                        self.stateLock.unlock()
                        guard inserted else {
                            return
                        }
                        defer {
                            self.stateLock.lock()
                            self.inFlightFlipPIDs.remove(pid)
                            self.stateLock.unlock()
                        }

                        let shouldContinue: () -> Bool = { [weak self] in
                            guard let self = self else { return false }
                            return self.currentRestoreLifecycleGeneration() == restoreGeneration && self.ruleIsCurrent(pending)
                        }

                        let restoreResult = restorer.restoreOtherSpaceMRUMinimizedWindows(
                            pid: pid,
                            prefetched: prefetchedResult ?? nil,
                            shouldContinue: shouldContinue
                        )

                        if restoreResult.restoredAny {
                            self.stateLock.lock()
                            // 系统切桌面会推进 flipGeneration，但同一次还原仍然有效。
                            // 已接受后续收起时标记已清空，不能再覆盖那次点击。
                            if self.restoreLifecycleGeneration == restoreGeneration, self.nativeRestoreRelease != nil {
                                self.decisionEngine.recordWindowAction(pid: pid, at: now)
                            }
                            self.stateLock.unlock()
                        } else {
                            self.discardRestore(restoreGeneration)
                        }
                        self.confirmRestoredFront(
                            restoreResult, restorer: restorer, pending: pending,
                            generation: generation, restoreGeneration: restoreGeneration
                        )
                    }
                }
            }

            return Unmanaged.passUnretained(event)

        case let .flip(pid, action, minimizeScope, fallbackToHide):
            let swallowedClick = (capturedDown != nil)
            let releaseGeneration = generation
            let executeFlip: (UInt64, PrefetchedMinimizeSnapshot?) -> Void = { [weak self] generation, refreshed in
                autoreleasepool {
                    guard let self = self else { return }
                    let cancelQueuedFlip: () -> Void = {
                        self.stateLock.lock()
                        if self.flipGeneration == generation { self.queuedFlipPID = nil }
                        if pid == selfPID, self.pendingSelfFlipGeneration == generation {
                            self.suppressSelfReopenUntil = 0
                            self.selfFlipCompleted = false
                            self.pendingSelfFlipGeneration = nil
                        }
                        self.stateLock.unlock()
                    }

                    guard self.currentFlipGeneration() == generation, let config = pending.effectiveConfig,
                          self.ruleIsCurrent(pending) else {
                        cancelQueuedFlip()
                        return
                    }
                    guard let frontmost = NSWorkspace.shared.frontmostApplication,
                          frontmost.processIdentifier == pid,
                          !frontmost.isHidden else {
                        cancelQueuedFlip()
                        return
                    }

                    // 单 PID 在途互斥守卫：避免同一应用连点叠加执行
                    self.stateLock.lock()
                    let inserted = self.flipGeneration == generation
                        && self.foregroundGeneration == foregroundAtRelease
                        && self.inFlightFlipPIDs.insert(pid).inserted
                    if self.flipGeneration == generation { self.queuedFlipPID = nil }
                    self.stateLock.unlock()
                    guard inserted else {
                        cancelQueuedFlip()
                        return
                    }
                    defer {
                        self.stateLock.lock()
                        self.inFlightFlipPIDs.remove(pid)
                        self.stateLock.unlock()
                    }

                    let shouldContinue: () -> Bool = { [weak self] in
                        guard let self = self else { return false }
                        return self.currentFlipGeneration() == generation && self.ruleIsCurrent(pending)
                    }

                    let performed: Bool
                    let receipt: FlipReceipt?
                    if let recoverable = self.flipper as? BounceRecoverableAppFlipping {
                        let cachedMinimize: PrefetchedMinimizeSnapshot? = {
                            guard let snapshot = refreshed ?? committedMinimizeBox?.takeValue(),
                                  snapshot.pid == pid,
                                  snapshot.scope == minimizeScope,
                                  snapshot.currentSpaceOnly == currentSpaceOnly else {
                                return nil
                            }
                            return snapshot
                        }()

                        let batch: MinimizeBatch?
                        if let snapshot = cachedMinimize, minimizeScope == .allWindows,
                           snapshot.eligibleWindows.count > 1 {
                            batch = MinimizeBatch(pid: pid, count: snapshot.eligibleWindows.count, started: monotonicUptimeSeconds(), config: config)
                            self.stateLock.lock()
                            if self.flipGeneration == generation {
                                self.activeBatch = batch
                                if currentSpaceOnly, !snapshot.isUncertain, !snapshot.hasFullScreenWindow {
                                    self.lastMinimizeBatch = batch
                                }
                            }
                            self.stateLock.unlock()
                        } else {
                            batch = nil
                        }
                        defer {
                            if let batch {
                                self.stateLock.lock()
                                if self.activeBatch === batch { self.activeBatch = nil }
                                self.stateLock.unlock()
                            }
                        }

                        let mayMinimize = {
                            guard let batch else { return shouldContinue() }
                            self.stateLock.lock()
                            let active = self.activeBatch === batch
                            self.stateLock.unlock()
                            return active && self.ruleIsCurrent(pending)
                        }
                        if config.managedOnly {
                            receipt = recoverable.minimizeManagedWindows(
                                pid: pid, prefetchedMinimize: cachedMinimize, shouldContinue: mayMinimize
                            )
                        } else {
                            receipt = recoverable.flipWithReceipt(
                                pid: pid, action: action, minimizeScope: minimizeScope, fallbackToHide: fallbackToHide,
                                currentSpaceOnly: currentSpaceOnly, prefetchedMinimize: cachedMinimize,
                                shouldContinue: mayMinimize
                            )
                        }
                        if let batch {
                            if let receipt, receipt.appliedAction == .minimize,
                               receipt.minimizedAXWindows.count == batch.count {
                                batch.minimized = receipt.minimizedAXWindows
                            } else {
                                self.stateLock.lock()
                                if self.lastMinimizeBatch === batch { self.lastMinimizeBatch = nil }
                                self.stateLock.unlock()
                            }
                        }
                        performed = (receipt != nil)
                    } else {
                        receipt = nil
                        performed = !config.managedOnly && shouldContinue() && self.flipper.flip(
                            pid: pid,
                            action: action,
                            minimizeScope: minimizeScope,
                            fallbackToHide: fallbackToHide,
                            currentSpaceOnly: currentSpaceOnly
                        )
                    }

                    if pid == selfPID {
                        self.stateLock.lock()
                        if self.pendingSelfFlipGeneration == generation {
                            self.pendingSelfFlipGeneration = nil
                            if performed {
                                self.selfFlipCompleted = true
                            } else {
                                self.suppressSelfReopenUntil = 0
                                self.selfFlipCompleted = false
                            }
                        }
                        self.stateLock.unlock()
                    }

                    guard performed else { return }

                    if let callback = self.onAppFlipped {
                        DispatchQueue.main.async {
                            callback(pid, action)
                        }
                    }

                    // 仅当点击放行给系统 Dock 时才需要 120ms 后的 reopen 回弹校验；
                    // 若本次点击已成对拦截，Dock 不会发送延迟 reopen，无需额外唤醒。
                    if !swallowedClick,
                       pid != selfPID,
                       let receipt = receipt,
                       let recoverable = self.flipper as? BounceRecoverableAppFlipping {
                        self.actionQueue.asyncAfter(deadline: .now() + Self.reopenBounceCheckDelay) { [weak self] in
                            autoreleasepool {
                                guard let self = self else { return }
                                guard self.currentFlipGeneration() == generation else {
                                    return
                                }
                                _ = recoverable.recoverIfBounced(
                                    receipt: receipt,
                                    shouldContinue: shouldContinue
                                )
                            }
                        }
                    }
                }
            }

            if swallowedClick {
                // 已成对拦截点击，Dock 未进入按压态也不会发送 reopen，0ms 立即执行收起
                actionQueue.async { [weak self] in
                    if let afterRestore {
                        self?.minimizeAfterRestore(afterRestore, pending: pending, perform: executeFlip)
                    } else {
                        executeFlip(releaseGeneration, nil)
                    }
                }
                return nil
            } else {
                // 放行 leftMouseUp 让 Dock 干净结束按压高亮态，55ms 后执行收起并附带回弹补救
                actionQueue.asyncAfter(deadline: .now() + Self.postMouseUpActionDelay) {
                    executeFlip(releaseGeneration, nil)
                }
                return Unmanaged.passUnretained(event)
            }
        }
    }

    @discardableResult
    private func setDragTracking(_ enabled: Bool) -> Bool {
        guard enabled else {
            primaryTaps?.setDrag(false)
            sessionTaps?.setDrag(false)
            return true
        }
        guard let primaryTaps else { return true }
        // 驱动可能只改写拖动，在任一层越过阈值都必须交还原生拖拽。
        let origin = stateLock.withLock { pressEvent.location }
        primaryTaps.setDrag(true)
        sessionTaps?.setDrag(true)
        let owner = primaryTaps.location == origin ? primaryTaps : sessionTaps
        if owner?.trackingDrag != true {
            setDragTracking(false)
            interruptPress()
            return false
        }
        return true
    }

    private func handleDragTrackEvent(
        type: CGEventType, event: CGEvent, proxy: CGEventTapProxy? = nil, fallback: Bool = false
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard let taps = fallback ? sessionTaps : primaryTaps,
                  taps.trackingDrag, !CGEvent.tapIsEnabled(tap: taps.drag) else {
                return Unmanaged.passUnretained(event)
            }
            taps.trackingDrag = false
            if isRunning && stateLock.withLock({ pendingClick != nil }) { setDragTracking(true) }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMagicTag {
            return Unmanaged.passUnretained(event)
        }

        guard type == .leftMouseDragged else {
            return Unmanaged.passUnretained(event)
        }

        // 拖动监测：一旦拖动超过 14pt，立即取消本次待收起操作并关闭拖动 Tap（恢复 0 唤醒，完全不干扰 Dock 图标拖拽）；
        // 若按下事件曾被拦截，则在超过 14pt 瞬间立刻重放 leftMouseDown 让系统 Dock 无缝接管图标拖拽排序。
        let loc = event.location
        stateLock.lock()
        guard let pending = pendingClick else {
            stateLock.unlock()
            setDragTracking(false)
            return Unmanaged.passUnretained(event)
        }
        let origin = pressEvent.location
        // 拖动没有可靠的按下编号，只排除明确早于本次按下的旧拖动。
        let dragTime = eventTime(event)
        guard pressEvent.time - dragTime <= DockClickDecisionEngine.clockTolerance(pressEvent.time, dragTime) else {
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }
        let dragged = decisionEngine.isDragExceeded(from: pending.downLocation, to: loc)
        var cancelledRestoreBox: PrefetchBox<[AXUIElement]?>?
        var cancelledOtherSpaceRestoreBox: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
        var cancelledMinimizeBox: PrefetchBox<PrefetchedMinimizeSnapshot>?
        var replayDown: CGEvent?
        let hasSwallowedDown = (swallowedMouseDown != nil)
        if dragged {
            clearPendingClickLocked()
            pendingReverse = nil
            cancelUnrelatedActionsLocked(target: nil)
            replayDown = swallowedMouseDown
            swallowedMouseDown = nil
            cancelledRestoreBox = pendingRestorePrefetch
            cancelledOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
            cancelledMinimizeBox = pendingMinimizePrefetch
            pendingRestorePrefetch = nil
            pendingOtherSpaceRestorePrefetch = nil
            pendingMinimizePrefetch = nil
        }
        stateLock.unlock()

        cancelledRestoreBox?.cancel()
        cancelledOtherSpaceRestoreBox?.cancel()
        cancelledMinimizeBox?.cancel()

        if dragged {
            setDragTracking(false)
            if let down = replayDown {
                replay(down, before: proxy, at: origin)
            }
            return Unmanaged.passUnretained(event)
        }

        return hasSwallowedDown ? nil : Unmanaged.passUnretained(event)
    }
}
