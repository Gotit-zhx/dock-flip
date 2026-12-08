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

/// 全局鼠标左键 CGEventTap 服务（独立高优先级 HID 线程 + 按需 leftMouseUp 吞并 + 零分配热路径 + 极低唤醒）
///
/// 极致性能设计：
/// - 常驻主 Tap 仅订阅 `leftMouseDown`（较同时订阅 Down/Up 减少 50% 全系统 Mach IPC 唤醒）
/// - 辅助 `leftMouseUp` 吞并 Tap 默认处于禁用态（0 唤醒），仅在实际拦截 Dock 点击的 ~60ms 窗口内瞬时开启并立即关闭
/// - 非 Dock 边缘区域点击在无 ObjC 调用、零堆分配、单次 `os_unfair_lock` 预过滤阶段于纳秒级放行
/// - 后台健康定时器采用 5 分钟周期 + 60 秒合并弹性，且仅在异常时才唤醒 EventTap RunLoop，空闲功耗趋近于 0
public final class DockEventTapService {
    private static let relevantModifiersMask: CGEventFlags = [
        .maskCommand,
        .maskAlternate,
        .maskControl,
        .maskShift
    ]

    private let settings: DockFlipSettings
    private let inspector: DockItemInspecting
    private let flipper: AppFlipping
    private let decisionEngine: DockClickDecisionEngine

    private let stateLock = UnfairLock()
    private let tapLifecycleLock = UnfairLock()
    private var dockZones: [ScreenDockZone] = []

    /// 成对吞并守卫：仅当吞掉某次 Dock `leftMouseDown` 后短暂开启 `mouseUpSuppressTap`
    private var suppressNextLeftMouseUpUntil: TimeInterval = 0

    // 独立高优先级 EventTap 专用线程及其 CFRunLoop
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var tapActive: Bool = false
    private var isPausedState: Bool = false

    // 以下句柄仅在 tapRunLoop 线程内读写：
    // - eventTap：常驻主 Tap，仅监听 leftMouseDown（全系统鼠标抬起/移动/滚轮/键盘/右键 0 唤醒）
    // - mouseUpSuppressTap：按需启用的 leftMouseUp 吞并 Tap，平时完全关闭（0 唤醒）
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var mouseUpSuppressTap: CFMachPort?
    private var mouseUpSuppressRunLoopSource: CFRunLoopSource?

    // 低频合并健康检查（主要依赖系统事件通知与唤醒回调，定时器仅作 5 分钟兜底）
    private let healthQueue = DispatchQueue(label: "com.dockflip.tap-health", qos: .background)
    private var healthTimer: DispatchSourceTimer?
    private var lastHealthCheckTimestamp: TimeInterval = -.infinity
    private let minHealthCheckInterval: TimeInterval = 15.0
    private let healthTimerIntervalSeconds: TimeInterval = 300.0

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

    /// 线程安全更新多屏 Dock 边缘预过滤区域（应在主线程获取后传入）
    public func updateDockZones(_ zones: [ScreenDockZone]) {
        stateLock.lock()
        dockZones = zones
        stateLock.unlock()
    }

    /// 启动全局 CGEventTap，返回是否成功激活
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

    /// 暂停或恢复监听：暂停时彻底禁用全部 EventTap 并停掉健康定时器（0% CPU、0 唤醒）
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
                    if let upTap = self.mouseUpSuppressTap { CGEvent.tapEnable(tap: upTap, enable: false) }
                }
                CFRunLoopWakeUp(rl)
            }
            stateLock.lock()
            suppressNextLeftMouseUpUntil = 0
            decisionEngine.reset()
            stateLock.unlock()
        } else {
            if active, let rl = runLoop {
                CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    guard let self = self else { return }
                    if let tap = self.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    if let upTap = self.mouseUpSuppressTap { CGEvent.tapEnable(tap: upTap, enable: false) }
                }
                CFRunLoopWakeUp(rl)
                startHealthTimer()
            } else {
                _ = start()
            }
        }
    }

    /// 异步检查 Tap 健康与权限有效性
    public func ensureHealthy(forceReinstall: Bool = false) {
        healthQueue.async { [weak self] in
            autoreleasepool {
                self?.performHealthCheckOnHealthQueue(forceReinstall: forceReinstall)
            }
        }
    }

    /// 停止并释放全局 CGEventTap 及专用线程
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
        suppressNextLeftMouseUpUntil = 0
        decisionEngine.reset()
        stateLock.unlock()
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
        // 最小化专用线程栈内存（256 KB 足够处理纯轻量 C/Swift 回调，低于默认 512 KB）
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
        if eventTap != nil || mouseUpSuppressTap != nil {
            teardownTaps(on: runLoop)
        }

        // 1. 常驻主 Tap：仅订阅 leftMouseDown（比 Down+Up 减少 50% Mach IPC 唤醒）
        let downOnlyMask = CGEventMask(1 << UInt64(CGEventType.leftMouseDown.rawValue))
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let downCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let service = Unmanaged<DockEventTapService>.fromOpaque(userInfo).takeUnretainedValue()
            return service.handleLeftMouseDownEvent(type: type, event: event)
        }

        var tapLocation: CGEventTapLocation = .cghidEventTap
        let createdTap: CFMachPort?
        if let hidTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: downOnlyMask,
            callback: downCallback,
            userInfo: refcon
        ) {
            createdTap = hidTap
        } else {
            tapLocation = .cgSessionEventTap
            createdTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: downOnlyMask,
                callback: downCallback,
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

        let shouldEnableNow = settings.configSnapshot().isEnabled && !isPaused()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: shouldEnableNow)

        // 2. 按需 leftMouseUp 吞并 Tap：默认禁用（0 唤醒），仅在拦截一次 Dock 点击后短暂开启并在收到对应抬起后立即关闭
        let upOnlyMask = CGEventMask(1 << UInt64(CGEventType.leftMouseUp.rawValue))
        let upCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let service = Unmanaged<DockEventTapService>.fromOpaque(userInfo).takeUnretainedValue()
            return service.handleLeftMouseUpSuppressEvent(type: type, event: event)
        }
        if let upTap = CGEvent.tapCreate(
            tap: tapLocation,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: upOnlyMask,
            callback: upCallback,
            userInfo: refcon
        ),
        let upSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, upTap, 0) {
            self.mouseUpSuppressTap = upTap
            self.mouseUpSuppressRunLoopSource = upSource
            CFRunLoopAddSource(runLoop, upSource, .commonModes)
            CGEvent.tapEnable(tap: upTap, enable: false)
        }

        setTapActive(true)
        return true
    }

    private func teardownTaps(on runLoop: CFRunLoop) {
        if let upTap = mouseUpSuppressTap {
            CGEvent.tapEnable(tap: upTap, enable: false)
            CFMachPortInvalidate(upTap)
        }
        if let upSource = mouseUpSuppressRunLoopSource {
            CFRunLoopRemoveSource(runLoop, upSource, .commonModes)
        }
        mouseUpSuppressTap = nil
        mouseUpSuppressRunLoopSource = nil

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

    // MARK: - 极低频合并健康检查

    private func startHealthTimer() {
        healthQueue.async { [weak self] in
            guard let self = self else { return }
            self.healthTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.healthQueue)
            // 5 分钟周期 + 60 秒 Timer Coalescing 弹性，空闲几乎零唤醒
            timer.schedule(
                deadline: .now() + self.healthTimerIntervalSeconds,
                repeating: self.healthTimerIntervalSeconds,
                leeway: .seconds(60)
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

        // 若非强制重装，不无故唤醒 EventTap 线程（系统若禁用了 Tap 会通过 tapDisabledByTimeout 自动通知）
        guard forceReinstall, let runLoop = currentTapRunLoop(), isRunning else {
            return
        }

        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self = self else { return }
            self.teardownTaps(on: runLoop)
            guard Self.isAccessibilityTrusted() else { return }
            _ = self.installTaps(on: runLoop)
        }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: - 零分配极致热路径事件处理

    private func handleLeftMouseDownEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap, settings.configSnapshot().isEnabled && !isPaused() {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .leftMouseDown else {
            return Unmanaged.passUnretained(event)
        }

        // 第 1 层（纯寄存器，零锁零分配）：修饰键点击或双击直接放行
        if !event.flags.intersection(Self.relevantModifiersMask).isEmpty {
            return Unmanaged.passUnretained(event)
        }
        let clickCount = event.getIntegerValueField(.mouseEventClickState)
        if clickCount > 1 {
            return Unmanaged.passUnretained(event)
        }

        // 第 2 层（纯内存 O(1) 坐标预过滤，无数组拷贝、无系统调用）：99%+ 非 Dock 区域点击纳秒级放行
        let location = event.location
        stateLock.lock()
        let inDockZone = dockZones.isEmpty || DockHitZoneTester.contains(point: location, in: dockZones)
        stateLock.unlock()
        if !inDockZone {
            return Unmanaged.passUnretained(event)
        }

        // 第 3 层：读取配置快照（仅落入 Dock 边缘带才触发）
        let config = settings.configSnapshot()
        guard config.isEnabled else {
            return Unmanaged.passUnretained(event)
        }

        // 第 4 层（置于 autoreleasepool 内，杜绝 EventTap 线程长期运行产生 ObjC 临时对象累积）
        return autoreleasepool {
            guard let clickedApp = inspector.inspectDockApp(at: location) else {
                return Unmanaged.passUnretained(event)
            }

            let now = monotonicUptimeSeconds()
            let clickSnapshot = DockClickEventSnapshot(
                modifiers: [],
                clickCount: clickCount,
                timestamp: now
            )

            stateLock.lock()
            let decision = decisionEngine.evaluate(
                event: clickSnapshot,
                clickedApp: clickedApp,
                config: config
            )
            if case .flip = decision {
                suppressNextLeftMouseUpUntil = now + 1.5
            }
            stateLock.unlock()

            switch decision {
            case .passThrough:
                return Unmanaged.passUnretained(event)
            case let .flip(pid, action, minimizeScope, fallbackToHide):
                // 瞬时开启 leftMouseUp 吞并 Tap 以成对吞掉本次抬起，随后立即关闭回 0 唤醒态
                if let upTap = mouseUpSuppressTap {
                    CGEvent.tapEnable(tap: upTap, enable: true)
                }

                actionQueue.async { [weak self] in
                    autoreleasepool {
                        guard let self = self else { return }
                        let performed = self.flipper.flip(
                            pid: pid,
                            action: action,
                            minimizeScope: minimizeScope,
                            fallbackToHide: fallbackToHide
                        )
                        if performed, let callback = self.onAppFlipped {
                            DispatchQueue.main.async {
                                callback(pid, action)
                            }
                        }
                    }
                }
                return nil
            }
        }
    }

    private func handleLeftMouseUpSuppressEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if let upTap = mouseUpSuppressTap {
            CGEvent.tapEnable(tap: upTap, enable: false)
        }
        guard type == .leftMouseUp else {
            return Unmanaged.passUnretained(event)
        }

        let now = monotonicUptimeSeconds()
        stateLock.lock()
        let shouldSuppress = now <= suppressNextLeftMouseUpUntil
        suppressNextLeftMouseUpUntil = 0
        stateLock.unlock()

        return shouldSuppress ? nil : Unmanaged.passUnretained(event)
    }
}
