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
/// 交互与极致性能设计：
/// - **完整保留图标拖拽与长按**：按下 `leftMouseDown` 时不吞并事件，让 macOS Dock 正常响应图标拖动排序或长按菜单；
///   仅在鼠标原地抬起（移动 ≤ 6pt 且按住 ≤ 0.45s）后才执行隐藏或最小化
/// - **全系统零冗余唤醒**：常驻主 Tap 仅订阅 `leftMouseDown`；用于追踪抬起与拖动的辅助 Tap 默认完全禁用（0 唤醒），
///   仅在手指按在当前前台应用的 Dock 图标上的短暂瞬间开启，抬起或开始拖动后立即关闭
/// - **零分配纳秒级预过滤**：99%+ 非 Dock 边缘区域点击在纯内存 O(1) 坐标检查阶段直接放行
public final class DockEventTapService {
    private static let relevantModifiersMask: CGEventFlags = [
        .maskCommand,
        .maskAlternate,
        .maskControl,
        .maskShift
    ]

    /// 抬起事件放行给 Dock 后等待 35ms 再执行收起，确保 Dock 先干净完成原生按压态释放与无操作 reopen，避免竞态还原
    private static let postMouseUpActionDelay: TimeInterval = 0.035

    private let settings: DockFlipSettings
    private let inspector: DockItemInspecting
    private let flipper: AppFlipping
    private let decisionEngine: DockClickDecisionEngine

    private let stateLock = UnfairLock()
    private let tapLifecycleLock = UnfairLock()
    private var dockZones: [ScreenDockZone] = []

    /// 按下时捕获的待抬起确认点击（一旦发生拖动或抬起即清空）
    private var pendingClick: PendingDockClick?

    // 独立高优先级 EventTap 专用线程及其 CFRunLoop
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var tapActive: Bool = false
    private var isPausedState: Bool = false

    // 以下句柄仅在 tapRunLoop 线程内读写：
    // - eventTap：常驻主 Tap，仅监听 leftMouseDown
    // - releaseTrackTap：按需启用的 leftMouseUp + leftMouseDragged 追踪 Tap，平时完全关闭（0 唤醒）
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var releaseTrackTap: CFMachPort?
    private var releaseTrackRunLoopSource: CFRunLoopSource?

    // 低频合并健康检查（5 分钟周期 + 60 秒弹性）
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

    public func updateDockZones(_ zones: [ScreenDockZone]) {
        stateLock.lock()
        dockZones = zones
        stateLock.unlock()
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
                    if let trackTap = self.releaseTrackTap { CGEvent.tapEnable(tap: trackTap, enable: false) }
                }
                CFRunLoopWakeUp(rl)
            }
            stateLock.lock()
            pendingClick = nil
            decisionEngine.reset()
            stateLock.unlock()
        } else {
            if active, let rl = runLoop {
                CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    guard let self = self else { return }
                    if let tap = self.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    if let trackTap = self.releaseTrackTap { CGEvent.tapEnable(tap: trackTap, enable: false) }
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
        pendingClick = nil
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
        if eventTap != nil || releaseTrackTap != nil {
            teardownTaps(on: runLoop)
        }

        // 1. 常驻主 Tap：仅订阅 leftMouseDown（其余所有事件 0 唤醒）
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

        // 2. 按需抬起/拖动追踪 Tap：平时完全禁用（0 唤醒），仅在按下当前前台应用 Dock 图标期间短暂启用
        let trackMaskBits: UInt64 =
            (1 << UInt64(CGEventType.leftMouseUp.rawValue))
            | (1 << UInt64(CGEventType.leftMouseDragged.rawValue))
        let trackMask = CGEventMask(trackMaskBits)
        let trackCallback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let service = Unmanaged<DockEventTapService>.fromOpaque(userInfo).takeUnretainedValue()
            return service.handleReleaseTrackEvent(type: type, event: event)
        }
        if let trackTap = CGEvent.tapCreate(
            tap: tapLocation,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: trackMask,
            callback: trackCallback,
            userInfo: refcon
        ),
        let trackSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, trackTap, 0) {
            self.releaseTrackTap = trackTap
            self.releaseTrackRunLoopSource = trackSource
            CFRunLoopAddSource(runLoop, trackSource, .commonModes)
            CGEvent.tapEnable(tap: trackTap, enable: false)
        }

        setTapActive(true)
        return true
    }

    private func teardownTaps(on runLoop: CFRunLoop) {
        if let trackTap = releaseTrackTap {
            CGEvent.tapEnable(tap: trackTap, enable: false)
            CFMachPortInvalidate(trackTap)
        }
        if let trackSource = releaseTrackRunLoopSource {
            CFRunLoopRemoveSource(runLoop, trackSource, .commonModes)
        }
        releaseTrackTap = nil
        releaseTrackRunLoopSource = nil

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

    // MARK: - 按下记录 + 抬起触发（完整支持拖动与长按）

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

        // 若上次存在未释放的残留待确认状态，先清理并关闭追踪 Tap
        stateLock.lock()
        let hadPending = (pendingClick != nil)
        if hadPending {
            pendingClick = nil
        }
        stateLock.unlock()
        if hadPending, let trackTap = releaseTrackTap {
            CGEvent.tapEnable(tap: trackTap, enable: false)
        }

        // 第 1 层（纯寄存器，零锁零分配）：修饰键点击或双击直接放行
        if !event.flags.intersection(Self.relevantModifiersMask).isEmpty {
            return Unmanaged.passUnretained(event)
        }
        let clickCount = event.getIntegerValueField(.mouseEventClickState)
        if clickCount > 1 {
            return Unmanaged.passUnretained(event)
        }

        // 第 2 层（纯内存 O(1) 坐标预过滤）：99%+ 非 Dock 区域点击纳秒级放行
        let location = event.location
        stateLock.lock()
        let inDockZone = dockZones.isEmpty || DockHitZoneTester.contains(point: location, in: dockZones)
        stateLock.unlock()
        if !inDockZone {
            return Unmanaged.passUnretained(event)
        }

        // 第 3 层：检查总开关
        let config = settings.configSnapshot()
        guard config.isEnabled else {
            return Unmanaged.passUnretained(event)
        }

        // 第 4 层：按下阶段仅记录目标状态，绝不吞并 leftMouseDown（确保用户可自由拖动该应用图标或长按呼出菜单）
        autoreleasepool {
            guard let clickedApp = inspector.inspectDockApp(at: location) else {
                return
            }

            let now = monotonicUptimeSeconds()
            let clickSnapshot = DockClickEventSnapshot(
                modifiers: [],
                clickCount: clickCount,
                timestamp: now
            )

            stateLock.lock()
            let pending = decisionEngine.evaluatePress(
                event: clickSnapshot,
                downLocation: location,
                clickedApp: clickedApp,
                config: config
            )
            pendingClick = pending
            stateLock.unlock()

            if pending != nil, let trackTap = releaseTrackTap {
                CGEvent.tapEnable(tap: trackTap, enable: true)
            }
        }

        // 始终放行 leftMouseDown 给系统 Dock
        return Unmanaged.passUnretained(event)
    }

    private func handleReleaseTrackEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let active = (pendingClick != nil)
            stateLock.unlock()
            if active, let trackTap = releaseTrackTap {
                CGEvent.tapEnable(tap: trackTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // 拖动监测：一旦拖动超过 6pt，立即取消本次待收起操作并关闭追踪 Tap（恢复 0 唤醒，完全不干扰 Dock 图标拖拽）
        if type == .leftMouseDragged {
            let loc = event.location
            stateLock.lock()
            guard let pending = pendingClick else {
                stateLock.unlock()
                if let trackTap = releaseTrackTap { CGEvent.tapEnable(tap: trackTap, enable: false) }
                return Unmanaged.passUnretained(event)
            }
            let dragged = decisionEngine.isDragExceeded(from: pending.downLocation, to: loc)
            if dragged {
                pendingClick = nil
            }
            stateLock.unlock()

            if dragged, let trackTap = releaseTrackTap {
                CGEvent.tapEnable(tap: trackTap, enable: false)
            }
            return Unmanaged.passUnretained(event)
        }

        // 抬起确认：立即关闭追踪 Tap，并在确认未拖动且未长按后触发隐藏或最小化
        if type == .leftMouseUp {
            if let trackTap = releaseTrackTap {
                CGEvent.tapEnable(tap: trackTap, enable: false)
            }

            let upLocation = event.location
            let now = monotonicUptimeSeconds()

            stateLock.lock()
            guard let pending = pendingClick else {
                stateLock.unlock()
                return Unmanaged.passUnretained(event)
            }
            pendingClick = nil
            let decision = decisionEngine.evaluateRelease(
                pending: pending,
                upLocation: upLocation,
                upTime: now
            )
            stateLock.unlock()

            if case let .flip(pid, action, minimizeScope, fallbackToHide) = decision {
                // 放行 leftMouseUp 让 Dock 干净结束按压高亮态，35ms 后再收起应用（避免与 Dock 竞态）
                actionQueue.asyncAfter(deadline: .now() + Self.postMouseUpActionDelay) { [weak self] in
                    autoreleasepool {
                        guard let self = self else { return }
                        // 再次确认目标应用仍处于前台且未隐藏，防止极端竞态误操作
                        guard let frontmost = NSWorkspace.shared.frontmostApplication,
                              frontmost.processIdentifier == pid,
                              !frontmost.isHidden else {
                            return
                        }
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
            }
        }

        // 始终放行 leftMouseUp 与 leftMouseDragged，保证 Dock 状态机严格成对闭合
        return Unmanaged.passUnretained(event)
    }
}
