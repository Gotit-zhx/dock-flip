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
}

/// 纳秒级单调运行时间（直接读取用户态时钟，零 ObjC/Foundation 分配开销）
@inline(__always)
private func monotonicUptimeSeconds() -> TimeInterval {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0
}

/// 全局鼠标左键 CGEventTap 服务（独立高优先级 HID 线程 + 抬起触发 + 拖拽/长按保护 + 极低唤醒）
///
/// 交互与稳定性设计：
/// - **完整保留图标拖拽与长按**：按下 `leftMouseDown` 时不吞并事件，让 macOS Dock 正常响应图标拖动排序或长按菜单；
///   仅在鼠标原地抬起（移动 ≤ 14pt 且按住 ≤ 0.45s）后才执行隐藏或最小化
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

    private let settings: DockFlipSettings
    private let inspector: DockItemInspecting
    private let flipper: AppFlipping
    private let decisionEngine: DockClickDecisionEngine

    private let stateLock = UnfairLock()
    private let tapLifecycleLock = UnfairLock()
    private var dockZones: [ScreenDockZone] = []

    /// 按下时捕获的待抬起确认点击（一旦发生拖动或抬起即清空）
    private var pendingClick: PendingDockClick?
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

    /// 每次新的 leftMouseDown 递增，用于在新点击到来时立刻取消尚未执行的延迟收起或回弹校验
    private var flipGeneration: UInt64 = 0
    /// 批量还原生命周期代际号（仅在暂停、停止或发起新的收起动作时递增，避免用户双击打开最小化应用时误取消还原）
    private var restoreLifecycleGeneration: UInt64 = 0
    /// 当前尚未抬起确认的预取容器（一旦抬起确认便移交所有权并置空，后续连点互不干扰）
    private var pendingRestorePrefetch: PrefetchBox<[AXUIElement]>?
    private var pendingOtherSpaceRestorePrefetch: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
    private var pendingMinimizePrefetch: PrefetchBox<PrefetchedMinimizeSnapshot>?
    /// 正在执行中的单 PID 互斥集合，防止连点时对同一应用叠加重复 AX 收起操作
    private var inFlightFlipPIDs: Set<pid_t> = []
    /// 抑制对本应用自身触发收起后紧随而来的 Dock reopen 回弹
    private var suppressSelfReopenUntil: TimeInterval = 0
    private var selfFlipCompleted: Bool = false
    private var pendingSelfFlipGeneration: UInt64?
    /// 若按下阶段已吞并 leftMouseDown（仅限当前桌面模式用于阻断 Dock 跨桌面跳转），记录其坐标以便在拖拽/长按/取消时成对重放
    private var swallowedMouseDownLocation: CGPoint?
    /// 当前安装的主 EventTap 位置，供重放合成事件时严格对齐投递层级
    private var activeTapLocation: CGEventTapLocation = .cghidEventTap

    // 独立高优先级 EventTap 专用线程及其 CFRunLoop
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var tapActive: Bool = false
    private var isPausedState: Bool = false

    // 以下句柄仅在 tapRunLoop 线程内读写：
    // - eventTap：常驻主 Tap，同时监听 leftMouseDown + leftMouseUp（保证按下/抬起严格保序、零竞态）
    // - dragTrackTap：按需启用的 leftMouseDragged 追踪 Tap，平时完全关闭（0 唤醒）
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var dragTrackTap: CFMachPort?
    private var dragTrackRunLoopSource: CFRunLoopSource?

    // 低频合并健康检查（2 分钟周期 + 30 秒弹性，含 Tap 失活自动拉起）
    private let healthQueue = DispatchQueue(label: "com.dockflip.tap-health", qos: .background)
    private var healthTimer: DispatchSourceTimer?
    private var lastHealthCheckTimestamp: TimeInterval = -.infinity
    private let minHealthCheckInterval: TimeInterval = 15.0
    private let healthTimerIntervalSeconds: TimeInterval = 120.0

    // 异步执行隐藏/最小化动作的专用队列
    private let actionQueue = DispatchQueue(label: "com.dockflip.action", qos: .userInteractive)

    public var onAccessibilityRevoked: (() -> Void)?
    public var onAppFlipped: ((pid_t, FlipAction) -> Void)?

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
        decisionEngine: DockClickDecisionEngine = DockClickDecisionEngine()
    ) {
        self.settings = settings
        self.inspector = inspector
        self.flipper = flipper
        self.decisionEngine = decisionEngine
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
        decisionEngine.recordApplicationActivated(pid: pid, at: now)
        stateLock.unlock()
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
        guard Self.isAccessibilityTrusted() else {
            return false
        }

        if isRunning {
            ensureHealthy()
            return true
        }

        guard let runLoop = ensureTapRunLoop() else {
            return false
        }

        let semaphore = DispatchSemaphore(value: 0)
        var started = false
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            if let self = self {
                started = self.installTaps(on: runLoop)
            }
            semaphore.signal()
        }
        CFRunLoopWakeUp(runLoop)
        _ = semaphore.wait(timeout: .now() + 1.5)

        if started {
            startHealthTimer()
        } else {
            stopTapRunLoopIfIdle()
        }
        return started
    }

    public func setPaused(_ paused: Bool) {
        tapLifecycleLock.lock()
        isPausedState = paused
        let runLoop = tapRunLoop
        let active = tapActive
        tapLifecycleLock.unlock()

        if paused {
            stopHealthTimer()
            if let rl = runLoop {
                CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    guard let self = self else { return }
                    if let tap = self.eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
                    if let dragTap = self.dragTrackTap { CGEvent.tapEnable(tap: dragTap, enable: false) }
                }
                CFRunLoopWakeUp(rl)
            }
            stateLock.lock()
            flipGeneration &+= 1
            restoreLifecycleGeneration &+= 1
            let staleRestoreBox = pendingRestorePrefetch
            let staleOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
            let staleMinimizeBox = pendingMinimizePrefetch
            pendingRestorePrefetch = nil
            pendingOtherSpaceRestorePrefetch = nil
            pendingMinimizePrefetch = nil
            pendingClick = nil
            swallowedMouseDownLocation = nil
            inFlightFlipPIDs.removeAll()
            suppressSelfReopenUntil = 0
            selfFlipCompleted = false
            pendingSelfFlipGeneration = nil
            decisionEngine.reset()
            stateLock.unlock()
            staleRestoreBox?.cancel()
            staleOtherSpaceRestoreBox?.cancel()
            staleMinimizeBox?.cancel()
        } else {
            if active, let rl = runLoop {
                CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    guard let self = self else { return }
                    if let tap = self.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    if let dragTap = self.dragTrackTap { CGEvent.tapEnable(tap: dragTap, enable: false) }
                }
                CFRunLoopWakeUp(rl)
                startHealthTimer()
            } else {
                _ = start()
            }
        }
    }

    public func ensureHealthy(forceReinstall: Bool = false) {
        healthQueue.async { [weak self] in
            autoreleasepool {
                self?.performHealthCheckOnHealthQueue(forceReinstall: forceReinstall)
            }
        }
    }

    public func stop() {
        stopHealthTimer()

        let existingRunLoop: CFRunLoop?
        tapLifecycleLock.lock()
        existingRunLoop = tapRunLoop
        tapRunLoop = nil
        tapThread = nil
        tapActive = false
        tapLifecycleLock.unlock()

        if let runLoop = existingRunLoop {
            let semaphore = DispatchSemaphore(value: 0)
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                self?.teardownTaps(on: runLoop)
                CFRunLoopStop(runLoop)
                semaphore.signal()
            }
            CFRunLoopWakeUp(runLoop)
            _ = semaphore.wait(timeout: .now() + 1.0)
        }

        stateLock.lock()
        flipGeneration &+= 1
        restoreLifecycleGeneration &+= 1
        let staleRestoreBox = pendingRestorePrefetch
        let staleOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
        let staleMinimizeBox = pendingMinimizePrefetch
        pendingRestorePrefetch = nil
        pendingOtherSpaceRestorePrefetch = nil
        pendingMinimizePrefetch = nil
        pendingClick = nil
        swallowedMouseDownLocation = nil
        inFlightFlipPIDs.removeAll()
        suppressSelfReopenUntil = 0
        selfFlipCompleted = false
        pendingSelfFlipGeneration = nil
        decisionEngine.reset()
        stateLock.unlock()
        staleRestoreBox?.cancel()
        staleOtherSpaceRestoreBox?.cancel()
        staleMinimizeBox?.cancel()
    }

    // MARK: - 独立高优先级 EventTap 线程

    private func ensureTapRunLoop() -> CFRunLoop? {
        tapLifecycleLock.lock()
        if let existing = tapRunLoop {
            tapLifecycleLock.unlock()
            return existing
        }
        tapLifecycleLock.unlock()

        let readySemaphore = DispatchSemaphore(value: 0)
        var createdRunLoop: CFRunLoop?

        let thread = Thread {
            autoreleasepool {
                let currentRL = CFRunLoopGetCurrent()
                let keepAliveTimer = CFRunLoopTimerCreateWithHandler(
                    kCFAllocatorDefault,
                    CFAbsoluteTimeGetCurrent() + 60 * 60 * 24 * 365 * 10,
                    60 * 60 * 24 * 365,
                    0,
                    0
                ) { _ in }
                if let timer = keepAliveTimer {
                    CFRunLoopAddTimer(currentRL, timer, .commonModes)
                }

                createdRunLoop = currentRL
                readySemaphore.signal()
                CFRunLoopRun()

                if let timer = keepAliveTimer {
                    CFRunLoopTimerInvalidate(timer)
                }
            }
        }
        thread.name = "com.dockflip.event-tap"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 256 * 1024
        thread.start()

        guard readySemaphore.wait(timeout: .now() + 1.5) == .success, let rl = createdRunLoop else {
            return nil
        }

        tapLifecycleLock.lock()
        tapThread = thread
        tapRunLoop = rl
        tapLifecycleLock.unlock()
        return rl
    }

    private func currentTapRunLoop() -> CFRunLoop? {
        tapLifecycleLock.lock()
        let rl = tapRunLoop
        tapLifecycleLock.unlock()
        return rl
    }

    private func stopTapRunLoopIfIdle() {
        tapLifecycleLock.lock()
        guard !tapActive, let rl = tapRunLoop else {
            tapLifecycleLock.unlock()
            return
        }
        tapRunLoop = nil
        tapThread = nil
        tapLifecycleLock.unlock()

        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) {
            CFRunLoopStop(rl)
        }
        CFRunLoopWakeUp(rl)
    }

    private func setTapActive(_ active: Bool) {
        tapLifecycleLock.lock()
        tapActive = active
        tapLifecycleLock.unlock()
    }

    private func isPaused() -> Bool {
        tapLifecycleLock.lock()
        let paused = isPausedState
        tapLifecycleLock.unlock()
        return paused
    }

    private func installTaps(on runLoop: CFRunLoop) -> Bool {
        if eventTap != nil || dragTrackTap != nil {
            teardownTaps(on: runLoop)
        }

        // 1. 常驻主 Tap：同时订阅 leftMouseDown 与 leftMouseUp，保证抬起事件严格保序且永不因动态启用而丢失
        let primaryMaskBits: UInt64 =
            (1 << UInt64(CGEventType.leftMouseDown.rawValue))
            | (1 << UInt64(CGEventType.leftMouseUp.rawValue))
        let primaryMask = CGEventMask(primaryMaskBits)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let primaryCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let service = Unmanaged<DockEventTapService>.fromOpaque(userInfo).takeUnretainedValue()
            return service.handlePrimaryMouseEvent(type: type, event: event)
        }

        var tapLocation: CGEventTapLocation = .cghidEventTap
        let createdTap: CFMachPort?
        if let hidTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: primaryMask,
            callback: primaryCallback,
            userInfo: refcon
        ) {
            createdTap = hidTap
        } else {
            tapLocation = .cgSessionEventTap
            createdTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: primaryMask,
                callback: primaryCallback,
                userInfo: refcon
            )
        }

        guard let tap = createdTap else {
            setTapActive(false)
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            setTapActive(false)
            return false
        }

        self.eventTap = tap
        self.runLoopSource = source
        stateLock.lock()
        self.activeTapLocation = tapLocation
        stateLock.unlock()

        let shouldEnableNow = settings.configSnapshot().isEnabled && !isPaused()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: shouldEnableNow)

        // 2. 按需拖动追踪 Tap：仅监听 leftMouseDragged，平时完全禁用（0 唤醒），仅在按下当前前台应用 Dock 图标期间短暂启用
        let dragMask = CGEventMask(1 << UInt64(CGEventType.leftMouseDragged.rawValue))
        let dragCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let service = Unmanaged<DockEventTapService>.fromOpaque(userInfo).takeUnretainedValue()
            return service.handleDragTrackEvent(type: type, event: event)
        }
        if let dragTap = CGEvent.tapCreate(
            tap: tapLocation,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: dragMask,
            callback: dragCallback,
            userInfo: refcon
        ),
        let dragSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, dragTap, 0) {
            self.dragTrackTap = dragTap
            self.dragTrackRunLoopSource = dragSource
            CFRunLoopAddSource(runLoop, dragSource, .commonModes)
            CGEvent.tapEnable(tap: dragTap, enable: false)
        }

        setTapActive(true)
        return true
    }

    private func teardownTaps(on runLoop: CFRunLoop) {
        if let dragTap = dragTrackTap {
            CGEvent.tapEnable(tap: dragTap, enable: false)
            CFMachPortInvalidate(dragTap)
        }
        if let dragSource = dragTrackRunLoopSource {
            CFRunLoopRemoveSource(runLoop, dragSource, .commonModes)
        }
        dragTrackTap = nil
        dragTrackRunLoopSource = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        setTapActive(false)
    }

    // MARK: - 极低频合并健康检查与自愈

    private func startHealthTimer() {
        healthQueue.async { [weak self] in
            guard let self = self else { return }
            self.healthTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.healthQueue)
            timer.schedule(
                deadline: .now() + self.healthTimerIntervalSeconds,
                repeating: self.healthTimerIntervalSeconds,
                leeway: .seconds(30)
            )
            timer.setEventHandler { [weak self] in
                autoreleasepool {
                    self?.performHealthCheckOnHealthQueue(forceReinstall: false)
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

    private func performHealthCheckOnHealthQueue(forceReinstall: Bool) {
        let now = monotonicUptimeSeconds()
        if !forceReinstall && (now - lastHealthCheckTimestamp) < minHealthCheckInterval {
            return
        }
        lastHealthCheckTimestamp = now

        guard settings.configSnapshot().isEnabled && !isPaused() else { return }

        if !Self.isAccessibilityTrusted() {
            if isRunning {
                healthTimer?.cancel()
                healthTimer = nil
                if let runLoop = currentTapRunLoop() {
                    CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                        self?.teardownTaps(on: runLoop)
                    }
                    CFRunLoopWakeUp(runLoop)
                } else {
                    setTapActive(false)
                }
                DispatchQueue.main.async { [weak self] in
                    self?.onAccessibilityRevoked?()
                }
            }
            return
        }

        guard let runLoop = currentTapRunLoop(), isRunning else {
            return
        }

        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self = self else { return }
            if forceReinstall || self.eventTap == nil {
                self.teardownTaps(on: runLoop)
                guard Self.isAccessibilityTrusted() else { return }
                _ = self.installTaps(on: runLoop)
                return
            }

            if let tap = self.eventTap, !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }

            self.stateLock.lock()
            let hasPending = (self.pendingClick != nil)
            self.stateLock.unlock()
            if !hasPending, let dragTap = self.dragTrackTap, CGEvent.tapIsEnabled(tap: dragTap) {
                CGEvent.tapEnable(tap: dragTap, enable: false)
            }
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

    private func postSyntheticMouseEvent(type: CGEventType, at location: CGPoint) {
        stateLock.lock()
        let tapLoc = activeTapLocation
        stateLock.unlock()
        guard let synthetic = CGEvent(
            mouseEventSource: nil,
            mouseType: type,
            mouseCursorPosition: location,
            mouseButton: .left
        ) else {
            return
        }
        synthetic.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagicTag)
        synthetic.post(tap: tapLoc)
    }

    private func disableDragTrackTapAsync() {
        guard let rl = currentTapRunLoop() else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            if let dragTap = self?.dragTrackTap {
                CGEvent.tapEnable(tap: dragTap, enable: false)
            }
        }
        CFRunLoopWakeUp(rl)
    }

    // MARK: - 按下记录 + 抬起触发（保序零竞态 + 完整支持拖动与长按）

    private func handlePrimaryMouseEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap, settings.configSnapshot().isEnabled && !isPaused() {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMagicTag {
            return Unmanaged.passUnretained(event)
        }

        if type == .leftMouseUp {
            return handleLeftMouseUpEvent(event)
        }

        if type == .leftMouseDown {
            return handleLeftMouseDownEvent(event)
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleLeftMouseDownEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let location = event.location

        // 单次加锁同时推进代际号（取消未执行的延迟操作/回弹校验）、清理残留态、完成 O(1) Dock 边缘预过滤
        stateLock.lock()
        flipGeneration &+= 1
        let downGeneration = flipGeneration
        let abandonedRestoreBox = pendingRestorePrefetch
        let abandonedOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
        let abandonedMinimizeBox = pendingMinimizePrefetch
        pendingRestorePrefetch = nil
        pendingOtherSpaceRestorePrefetch = nil
        pendingMinimizePrefetch = nil
        swallowedMouseDownLocation = nil
        // 若上一击对本应用自身的收起已完成，或尚未执行便已被本次连点取消，立刻解除 reopen 抑制避免吞掉本击还原
        if selfFlipCompleted || pendingSelfFlipGeneration != nil {
            suppressSelfReopenUntil = 0
            selfFlipCompleted = false
            pendingSelfFlipGeneration = nil
        }
        let hadPending = (pendingClick != nil)
        if hadPending {
            pendingClick = nil
        }
        let inDockZone = dockZones.isEmpty || DockHitZoneTester.contains(point: location, in: dockZones)
        stateLock.unlock()

        abandonedRestoreBox?.cancel()
        abandonedOtherSpaceRestoreBox?.cancel()
        abandonedMinimizeBox?.cancel()

        if hadPending, let dragTap = dragTrackTap {
            CGEvent.tapEnable(tap: dragTap, enable: false)
        }

        // 第 1 层（纯寄存器，零锁零分配）：修饰键点击直接放行（不再因 clickCount > 1 封杀连续翻转切换）
        if !event.flags.intersection(Self.relevantModifiersMask).isEmpty {
            return Unmanaged.passUnretained(event)
        }
        let clickCount = event.getIntegerValueField(.mouseEventClickState)

        // 第 2 层：99%+ 非 Dock 区域点击直接放行
        if !inDockZone {
            return Unmanaged.passUnretained(event)
        }

        // 第 3 层：检查总开关
        let config = settings.configSnapshot()
        guard config.isEnabled else {
            return Unmanaged.passUnretained(event)
        }

        // 第 4 层：按下阶段评估目标状态。
        // - 当开启「仅操作当前桌面窗口」且处于「最小化」模式并确认由 DockFlip 接管本次点击时，
        //   成对拦截 leftMouseDown/leftMouseUp 以彻底阻断系统 Dock 触发跨桌面 auto-swoosh 或延迟 reopen；
        //   若随后检测到拖动（> 14pt）或长按（> 0.45s），立即重放带标记的 leftMouseDown，完整保留拖拽排序与长按菜单。
        let shouldResolveNonFrontmost = (config.flipAction == .minimize && (config.restoreAllMinimizedOnClick || config.currentSpaceOnly))
        let checkMinimizedOnCurrentSpace = (config.flipAction == .minimize && config.currentSpaceOnly)
        var shouldSwallowDown = false

        autoreleasepool {
            guard let clickedApp = inspector.inspectDockApp(
                at: location,
                resolveNonFrontmost: shouldResolveNonFrontmost,
                checkMinimizedOnCurrentSpace: checkMinimizedOnCurrentSpace
            ) else {
                return
            }

            let now = monotonicUptimeSeconds()
            let clickSnapshot = DockClickEventSnapshot(
                modifiers: [],
                clickCount: clickCount,
                timestamp: now
            )

            stateLock.lock()
            let candidatePending = decisionEngine.evaluatePress(
                event: clickSnapshot,
                downLocation: location,
                clickedApp: clickedApp,
                config: config
            )
            // 仅对重复收起（.flip）做按下态在途互斥；不阻断还原意图，
            // 避免第 2 击撞上第 1 击最小化收尾的 1ms 瞬间而被吞掉导致回落到系统原生行为
            let pending: PendingDockClick?
            if let candidate = candidatePending,
               case .flip = candidate.intent,
               inFlightFlipPIDs.contains(clickedApp.pid) {
                pending = nil
            } else {
                pending = candidatePending
            }
            pendingClick = pending

            // 仅对留在当前桌面的操作（.flip / 当前桌面最小化还原）成对拦截点击；
            // .restoreOtherSpaceMRUMinimized（优先级 3/4 候选）始终放行给系统 Dock 完成跨桌面跳转。
            if let pending = pending,
               pending.currentSpaceOnly,
               config.flipAction == .minimize {
                switch pending.intent {
                case .flip, .restoreAllMinimized, .restoreFrontMinimized:
                    swallowedMouseDownLocation = location
                    shouldSwallowDown = true
                case .restoreOtherSpaceMRUMinimized:
                    break
                }
            }

            var newRestoreBox: PrefetchBox<[AXUIElement]>?
            var newOtherSpaceRestoreBox: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
            var newMinimizeBox: PrefetchBox<PrefetchedMinimizeSnapshot>?
            if let pending = pending,
               pending.pid != ProcessInfo.processInfo.processIdentifier {
                switch pending.intent {
                case .restoreAllMinimized, .restoreFrontMinimized:
                    if self.flipper is MinimizedWindowRestoring {
                        let box = PrefetchBox<[AXUIElement]>()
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
                    if self.flipper is BounceRecoverableAppFlipping {
                        let box = PrefetchBox<PrefetchedMinimizeSnapshot>()
                        pendingMinimizePrefetch = box
                        newMinimizeBox = box
                    }
                case .flip:
                    break
                }
            }
            stateLock.unlock()

            if pending != nil, let dragTap = dragTrackTap {
                CGEvent.tapEnable(tap: dragTap, enable: true)
            }

            // 长按超过 0.45s 自动重放被拦截的 leftMouseDown，确保长按呼出 Dock 图标菜单完全不受影响
            if shouldSwallowDown {
                actionQueue.asyncAfter(deadline: .now() + DockClickDecisionEngine.defaultMaxClickDurationSeconds) { [weak self] in
                    guard let self = self else { return }
                    self.stateLock.lock()
                    guard self.flipGeneration == downGeneration,
                          let downLoc = self.swallowedMouseDownLocation else {
                        self.stateLock.unlock()
                        return
                    }
                    self.swallowedMouseDownLocation = nil
                    self.pendingClick = nil
                    let cancelledRestore = self.pendingRestorePrefetch
                    let cancelledOtherSpace = self.pendingOtherSpaceRestorePrefetch
                    let cancelledMinimize = self.pendingMinimizePrefetch
                    self.pendingRestorePrefetch = nil
                    self.pendingOtherSpaceRestorePrefetch = nil
                    self.pendingMinimizePrefetch = nil
                    self.stateLock.unlock()

                    cancelledRestore?.cancel()
                    cancelledOtherSpace?.cancel()
                    cancelledMinimize?.cancel()
                    self.disableDragTrackTapAsync()
                    self.postSyntheticMouseEvent(type: .leftMouseDown, at: downLoc)
                }
            }

            // 按下瞬间在后台串行队列只读预取目标窗口句柄（零副作用），消除抬起后的 AX 发现延迟：
            // - 批量/单窗还原：目标应用尚处于空闲态、零动画竞争，抬起时 0ms 同帧展开；
            // - 跨桌面 MRU 最小化还原（优先级 4）：预判其他桌面是否全最小化并只锁定 MRU 目标桌面；
            // - 最小化收起：预先完成 kAXWindows 与桌面过滤判定，抬起后免去 35~100ms 的二次发现耗时。
            if let pending = pending {
                let targetPID = pending.pid
                let currentSpaceOnly = pending.currentSpaceOnly
                if let box = newRestoreBox,
                   let restorer = self.flipper as? MinimizedWindowRestoring {
                    actionQueue.async {
                        autoreleasepool {
                            guard !box.isCancelled else { return }
                            let windows = restorer.prefetchMinimizedWindows(
                                pid: targetPID,
                                currentSpaceOnly: currentSpaceOnly
                            ) {
                                !box.isCancelled
                            }
                            box.complete(with: windows)
                        }
                    }
                } else if let box = newOtherSpaceRestoreBox,
                          let restorer = self.flipper as? MinimizedWindowRestoring {
                    actionQueue.async {
                        autoreleasepool {
                            guard !box.isCancelled else { return }
                            let snapshot = restorer.prefetchOtherSpaceMRUMinimizedWindows(pid: targetPID) {
                                !box.isCancelled
                            }
                            box.complete(with: snapshot)
                        }
                    }
                } else if let box = newMinimizeBox,
                          case let .flip(_, minimizeScope, _) = pending.intent,
                          let recoverable = self.flipper as? BounceRecoverableAppFlipping {
                    actionQueue.async {
                        autoreleasepool {
                            guard !box.isCancelled else { return }
                            if let snapshot = recoverable.prefetchMinimizableWindows(
                                pid: targetPID,
                                scope: minimizeScope,
                                currentSpaceOnly: currentSpaceOnly,
                                shouldContinue: { !box.isCancelled }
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

    private func handleLeftMouseUpEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        // 极速快路径：99.9% 非待确认点击直接放行，零坐标读取与零分配
        stateLock.lock()
        let swallowedDownLoc = swallowedMouseDownLocation
        swallowedMouseDownLocation = nil
        guard let pending = pendingClick else {
            stateLock.unlock()
            if let downLoc = swallowedDownLoc {
                let upLoc = event.location
                postSyntheticMouseEvent(type: .leftMouseDown, at: downLoc)
                postSyntheticMouseEvent(type: .leftMouseUp, at: upLoc)
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        pendingClick = nil
        stateLock.unlock()

        if let dragTap = dragTrackTap {
            CGEvent.tapEnable(tap: dragTap, enable: false)
        }

        let upLocation = event.location
        let now = monotonicUptimeSeconds()
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let currentSpaceOnly = pending.currentSpaceOnly

        stateLock.lock()
        let decision = decisionEngine.evaluateRelease(
            pending: pending,
            upLocation: upLocation,
            upTime: now
        )
        let generation = flipGeneration
        let committedRestoreBox: PrefetchBox<[AXUIElement]>?
        let committedOtherSpaceRestoreBox: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
        let committedMinimizeBox: PrefetchBox<PrefetchedMinimizeSnapshot>?
        let unusedRestoreBox: PrefetchBox<[AXUIElement]>?
        let unusedOtherSpaceRestoreBox: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
        let unusedMinimizeBox: PrefetchBox<PrefetchedMinimizeSnapshot>?

        switch decision {
        case .passThrough:
            committedRestoreBox = nil
            committedOtherSpaceRestoreBox = nil
            committedMinimizeBox = nil
            unusedRestoreBox = pendingRestorePrefetch
            unusedOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
            unusedMinimizeBox = pendingMinimizePrefetch
            pendingRestorePrefetch = nil
            pendingOtherSpaceRestorePrefetch = nil
            pendingMinimizePrefetch = nil

        case .restoreAllMinimized, .restoreFrontMinimized:
            committedRestoreBox = pendingRestorePrefetch
            committedOtherSpaceRestoreBox = nil
            committedMinimizeBox = nil
            unusedRestoreBox = nil
            unusedOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
            unusedMinimizeBox = pendingMinimizePrefetch
            pendingRestorePrefetch = nil
            pendingOtherSpaceRestorePrefetch = nil
            pendingMinimizePrefetch = nil

        case .restoreOtherSpaceMRUMinimized:
            committedRestoreBox = nil
            committedOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
            committedMinimizeBox = nil
            unusedRestoreBox = pendingRestorePrefetch
            unusedOtherSpaceRestoreBox = nil
            unusedMinimizeBox = pendingMinimizePrefetch
            pendingRestorePrefetch = nil
            pendingOtherSpaceRestorePrefetch = nil
            pendingMinimizePrefetch = nil

        case let .flip(pid, action, _, _):
            restoreLifecycleGeneration &+= 1
            committedRestoreBox = nil
            committedOtherSpaceRestoreBox = nil
            committedMinimizeBox = (action == .minimize) ? pendingMinimizePrefetch : nil
            unusedRestoreBox = pendingRestorePrefetch
            unusedOtherSpaceRestoreBox = pendingOtherSpaceRestorePrefetch
            unusedMinimizeBox = (action == .minimize) ? nil : pendingMinimizePrefetch
            pendingRestorePrefetch = nil
            pendingOtherSpaceRestorePrefetch = nil
            pendingMinimizePrefetch = nil
            if pid == selfPID {
                suppressSelfReopenUntil = now + Self.selfReopenSuppressionWindow
                selfFlipCompleted = false
                pendingSelfFlipGeneration = generation
            }
        }
        let restoreGeneration = restoreLifecycleGeneration
        stateLock.unlock()

        unusedRestoreBox?.cancel()
        unusedOtherSpaceRestoreBox?.cancel()
        unusedMinimizeBox?.cancel()

        switch decision {
        case .passThrough:
            if let downLoc = swallowedDownLoc {
                postSyntheticMouseEvent(type: .leftMouseDown, at: downLoc)
                postSyntheticMouseEvent(type: .leftMouseUp, at: upLocation)
                return nil
            }
            return Unmanaged.passUnretained(event)

        case let .restoreAllMinimized(pid), let .restoreFrontMinimized(pid):
            let restoreAll: Bool
            if case .restoreAllMinimized = decision {
                restoreAll = true
            } else {
                restoreAll = false
            }

            // 若在按住期间后台预取已完成且确认当前桌面实际已无任何最小化窗口（如刚关闭），
            // 则立即重放点击交给系统 Dock（Choice A：自然切去有窗口的其他桌面）。
            if let downLoc = swallowedDownLoc,
               let completedWindows = committedRestoreBox?.peekValue(),
               completedWindows.isEmpty {
                postSyntheticMouseEvent(type: .leftMouseDown, at: downLoc)
                postSyntheticMouseEvent(type: .leftMouseUp, at: upLocation)
                return nil
            }

            if let restorer = self.flipper as? MinimizedWindowRestoring {
                // 零延迟立即在串行 actionQueue 执行：所有权已移交给 committedRestoreBox，
                // 即使紧接着发生快速连点也不会清空或打断本次预取结果，目标最小化窗口同帧同步展开
                actionQueue.async { [weak self] in
                    autoreleasepool {
                        guard let self = self else { return }

                        let cachedWindows = committedRestoreBox?.takeValue()

                        guard self.currentRestoreLifecycleGeneration() == restoreGeneration else {
                            return
                        }
                        let currentConfig = self.settings.configSnapshot()
                        guard currentConfig.isEnabled,
                              currentConfig.flipAction == .minimize,
                              (currentConfig.restoreAllMinimizedOnClick || currentConfig.currentSpaceOnly) else {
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
                            return self.currentRestoreLifecycleGeneration() == restoreGeneration
                        }

                        let restoreResult = restorer.restoreMinimizedWindowsDetailed(
                            pid: pid,
                            prefetchedWindows: cachedWindows,
                            restoreAll: restoreAll,
                            currentSpaceOnly: currentSpaceOnly,
                            shouldContinue: shouldContinue
                        )

                        // 若极速轻点时抬起瞬间预取尚未结束，事后确认当前桌面实际已无任何最小化窗口，
                        // 且期间无新点击，则把本次点击重放给系统 Dock（Choice A：自然切去有窗口的其他桌面）。
                        if !restoreResult.restoredAny,
                           let downLoc = swallowedDownLoc,
                           self.currentFlipGeneration() == generation {
                            self.postSyntheticMouseEvent(type: .leftMouseDown, at: downLoc)
                            self.postSyntheticMouseEvent(type: .leftMouseUp, at: upLocation)
                            return
                        }

                        // 多窗还原动画落定后（380ms）兜底校验：仅当期间未发生任何新点击时才修正偶发的跨窗完成态漂移
                        if let frontWindow = restoreResult.expectedFrontWindow {
                            self.actionQueue.asyncAfter(deadline: .now() + Self.restoreFrontConfirmDelay) { [weak self] in
                                autoreleasepool {
                                    guard let self = self else { return }
                                    guard self.currentFlipGeneration() == generation else { return }
                                    restorer.confirmRestoredFrontWindowIfDrifted(
                                        pid: pid,
                                        expectedFrontWindow: frontWindow,
                                        currentSpaceOnly: currentSpaceOnly
                                    ) { [weak self] in
                                        guard let self = self else { return false }
                                        return self.currentFlipGeneration() == generation
                                    }
                                }
                            }
                        }
                    }
                }
            }

            return (swallowedDownLoc != nil) ? nil : Unmanaged.passUnretained(event)

        case let .restoreOtherSpaceMRUMinimized(pid):
            // 优先级 3/4：始终放行给系统 Dock（由系统自然跳去 MRU 桌面）；
            // 若后台预取已明确返回 .some(nil)（优先级 3：其他桌面存在可见窗口），直接零开销退出，绝不干预；
            // 否则在 actionQueue 确认是否属于优先级 4（其他桌面全为最小化窗口）并仅展开 MRU 目标桌面的全部最小化窗口。
            if let peeked = committedOtherSpaceRestoreBox?.peekValue(), peeked == nil {
                return Unmanaged.passUnretained(event)
            }

            if let restorer = self.flipper as? MinimizedWindowRestoring {
                actionQueue.async { [weak self] in
                    autoreleasepool {
                        guard let self = self else { return }

                        let prefetchedResult = committedOtherSpaceRestoreBox?.takeValue()
                        if case .some(nil) = prefetchedResult {
                            return
                        }

                        guard self.currentRestoreLifecycleGeneration() == restoreGeneration else {
                            return
                        }
                        let currentConfig = self.settings.configSnapshot()
                        guard currentConfig.isEnabled,
                              currentConfig.flipAction == .minimize,
                              currentConfig.currentSpaceOnly,
                              currentConfig.restoreAllMinimizedOnClick else {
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
                            return self.currentRestoreLifecycleGeneration() == restoreGeneration
                        }

                        let restoreResult = restorer.restoreOtherSpaceMRUMinimizedWindows(
                            pid: pid,
                            prefetched: prefetchedResult ?? nil,
                            shouldContinue: shouldContinue
                        )

                        if let frontWindow = restoreResult.expectedFrontWindow {
                            self.actionQueue.asyncAfter(deadline: .now() + Self.restoreFrontConfirmDelay) { [weak self] in
                                autoreleasepool {
                                    guard let self = self else { return }
                                    guard self.currentFlipGeneration() == generation else { return }
                                    restorer.confirmRestoredFrontWindowIfDrifted(
                                        pid: pid,
                                        expectedFrontWindow: frontWindow,
                                        currentSpaceOnly: true
                                    ) { [weak self] in
                                        guard let self = self else { return false }
                                        return self.currentFlipGeneration() == generation
                                    }
                                }
                            }
                        }
                    }
                }
            }

            return Unmanaged.passUnretained(event)

        case let .flip(pid, action, minimizeScope, fallbackToHide):
            let swallowedClick = (swallowedDownLoc != nil)
            let executeFlip: () -> Void = { [weak self] in
                autoreleasepool {
                    guard let self = self else { return }
                    let clearSelfSuppressionIfMatching: () -> Void = {
                        guard pid == selfPID else { return }
                        self.stateLock.lock()
                        if self.pendingSelfFlipGeneration == generation {
                            self.suppressSelfReopenUntil = 0
                            self.selfFlipCompleted = false
                            self.pendingSelfFlipGeneration = nil
                        }
                        self.stateLock.unlock()
                    }

                    guard self.currentFlipGeneration() == generation else {
                        clearSelfSuppressionIfMatching()
                        return
                    }
                    guard let frontmost = NSWorkspace.shared.frontmostApplication,
                          frontmost.processIdentifier == pid,
                          !frontmost.isHidden else {
                        clearSelfSuppressionIfMatching()
                        return
                    }

                    // 单 PID 在途互斥守卫：避免同一应用连点叠加执行
                    self.stateLock.lock()
                    let inserted = self.inFlightFlipPIDs.insert(pid).inserted
                    self.stateLock.unlock()
                    guard inserted else {
                        clearSelfSuppressionIfMatching()
                        return
                    }
                    defer {
                        self.stateLock.lock()
                        self.inFlightFlipPIDs.remove(pid)
                        self.stateLock.unlock()
                    }

                    let shouldContinue: () -> Bool = { [weak self] in
                        guard let self = self else { return false }
                        return self.currentFlipGeneration() == generation
                    }

                    let performed: Bool
                    let receipt: FlipReceipt?
                    if let recoverable = self.flipper as? BounceRecoverableAppFlipping {
                        let cachedMinimize: PrefetchedMinimizeSnapshot? = {
                            guard let snapshot = committedMinimizeBox?.takeValue(),
                                  snapshot.pid == pid,
                                  snapshot.scope == minimizeScope,
                                  snapshot.currentSpaceOnly == currentSpaceOnly else {
                                return nil
                            }
                            return snapshot
                        }()

                        receipt = recoverable.flipWithReceipt(
                            pid: pid,
                            action: action,
                            minimizeScope: minimizeScope,
                            fallbackToHide: fallbackToHide,
                            currentSpaceOnly: currentSpaceOnly,
                            prefetchedMinimize: cachedMinimize,
                            shouldContinue: shouldContinue
                        )
                        performed = (receipt != nil)
                    } else {
                        receipt = nil
                        performed = shouldContinue() && self.flipper.flip(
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
                actionQueue.async(execute: executeFlip)
                return nil
            } else {
                // 放行 leftMouseUp 让 Dock 干净结束按压高亮态，55ms 后执行收起并附带回弹补救
                actionQueue.asyncAfter(deadline: .now() + Self.postMouseUpActionDelay, execute: executeFlip)
                return Unmanaged.passUnretained(event)
            }
        }
    }

    private func handleDragTrackEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let active = (pendingClick != nil)
            stateLock.unlock()
            if active, let dragTap = dragTrackTap {
                CGEvent.tapEnable(tap: dragTap, enable: true)
            }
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
            if let dragTap = dragTrackTap { CGEvent.tapEnable(tap: dragTap, enable: false) }
            return Unmanaged.passUnretained(event)
        }
        let dragged = decisionEngine.isDragExceeded(from: pending.downLocation, to: loc)
        var cancelledRestoreBox: PrefetchBox<[AXUIElement]>?
        var cancelledOtherSpaceRestoreBox: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
        var cancelledMinimizeBox: PrefetchBox<PrefetchedMinimizeSnapshot>?
        var replayDownLoc: CGPoint?
        let hasSwallowedDown = (swallowedMouseDownLocation != nil)
        if dragged {
            pendingClick = nil
            replayDownLoc = swallowedMouseDownLocation
            swallowedMouseDownLocation = nil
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
            if let dragTap = dragTrackTap {
                CGEvent.tapEnable(tap: dragTap, enable: false)
            }
            if let downLoc = replayDownLoc {
                postSyntheticMouseEvent(type: .leftMouseDown, at: downLoc)
            }
            return Unmanaged.passUnretained(event)
        }

        return hasSwallowedDown ? nil : Unmanaged.passUnretained(event)
    }
}
