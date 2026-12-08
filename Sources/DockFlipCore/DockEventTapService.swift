import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// 全局鼠标左键 CGEventTap 服务（独立高优先级 HID 线程 + 极速边缘预过滤 + 成对事件吞并 + 权限吊销自动卸载）
///
/// 资源占用设计：
/// - 仅订阅 `leftMouseDown` 与 `leftMouseUp`，键盘输入、鼠标移动、滚轮滑动、右键点击全程 0 Mach IPC 唤醒
/// - 99%+ 非 Dock 边缘区域点击在纯内存 O(1) 坐标检测阶段直接放行，零 AX/WindowServer 调用
/// - 暂停时彻底禁用 EventTap 并停止健康定时器，达成 0% CPU 与 0 后台唤醒
public final class DockEventTapService {
    private let settings: DockFlipSettings
    private let inspector: DockItemInspecting
    private let flipper: AppFlipping
    private let decisionEngine: DockClickDecisionEngine

    private let stateLock = NSLock()
    private let tapLifecycleLock = NSLock()
    private var dockZones: [ScreenDockZone] = []

    /// 成对吞并守卫：当吞掉某次 Dock `leftMouseDown` 后，同时吞掉紧随其后的 `leftMouseUp`（带超时防误吞）
    private var suppressNextLeftMouseUpUntil: TimeInterval = 0

    // 独立高优先级 EventTap 专用线程及其 CFRunLoop（与主 UI 线程彻底隔离）
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var tapActive: Bool = false
    private var isPausedState: Bool = false

    // 以下句柄仅在 tapRunLoop 线程内读写
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    // 后台健康检查队列与 30s 合并定时器（Timer Coalescing 省电）
    private let healthQueue = DispatchQueue(label: "com.dockflip.tap-health", qos: .utility)
    private var healthTimer: DispatchSourceTimer?
    private var lastHealthCheckTimestamp: TimeInterval = -.infinity
    private let minHealthCheckInterval: TimeInterval = 10.0
    private let healthTimerIntervalSeconds: TimeInterval = 30.0

    // 异步执行隐藏/最小化动作的专用队列，确保 EventTap 回调毫秒级返回
    private let actionQueue = DispatchQueue(label: "com.dockflip.action", qos: .userInteractive)

    /// 当运行中检测到辅助功能权限被吊销并自动卸载 EventTap 后在主线程回调
    public var onAccessibilityRevoked: (() -> Void)?
    /// 当执行一次隐藏或最小化操作后回调（便于调试/统计）
    public var onAppFlipped: ((pid_t, FlipAction) -> Void)?

    public var isRunning: Bool {
        tapLifecycleLock.lock()
        defer { tapLifecycleLock.unlock() }
        return tapActive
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

    /// 检查是否已授予「辅助功能」权限
    public static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    /// 检查辅助功能权限并在未授权时弹出系统提示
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
                started = self.installTap(on: runLoop)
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

    /// 暂停或恢复监听：暂停时彻底禁用 EventTap 并停掉健康定时器（0% CPU、0 唤醒）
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
                    if let tap = self?.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: false)
                    }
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
                    if let tap = self?.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                }
                CFRunLoopWakeUp(rl)
                startHealthTimer()
            } else {
                _ = start()
            }
        }
    }

    /// 异步检查 Tap 健康与权限有效性（绝不阻塞主线程或 EventTap 回调线程）
    public func ensureHealthy(forceReinstall: Bool = false) {
        healthQueue.async { [weak self] in
            self?.performHealthCheckOnHealthQueue(forceReinstall: forceReinstall)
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
                self?.teardownTap(on: runLoop)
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
        thread.name = "com.dockflip.event-tap"
        thread.qualityOfService = .userInteractive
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
        defer { tapLifecycleLock.unlock() }
        return tapRunLoop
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
        defer { tapLifecycleLock.unlock() }
        return isPausedState
    }

    private func installTap(on runLoop: CFRunLoop) -> Bool {
        if eventTap != nil {
            teardownTap(on: runLoop)
        }

        // 仅监听左键按下与抬起：移动、滚轮、打字、右键均零唤醒
        let maskBits: UInt64 =
            (1 << UInt64(CGEventType.leftMouseDown.rawValue))
            | (1 << UInt64(CGEventType.leftMouseUp.rawValue))
        let mask = CGEventMask(maskBits)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let service = Unmanaged<DockEventTapService>.fromOpaque(userInfo).takeUnretainedValue()
            return service.handleEvent(type: type, event: event)
        }

        let createdTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        )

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

        setTapActive(true)
        return true
    }

    private func teardownTap(on runLoop: CFRunLoop) {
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

    // MARK: - 健康自愈定时检查

    private func startHealthTimer() {
        healthQueue.async { [weak self] in
            guard let self = self else { return }
            self.healthTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.healthQueue)
            timer.schedule(
                deadline: .now() + self.healthTimerIntervalSeconds,
                repeating: self.healthTimerIntervalSeconds,
                leeway: .seconds(5)
            )
            timer.setEventHandler { [weak self] in
                self?.performHealthCheckOnHealthQueue(forceReinstall: false)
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
        let now = ProcessInfo.processInfo.systemUptime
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
                        self?.teardownTap(on: runLoop)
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
                self.teardownTap(on: runLoop)
                guard Self.isAccessibilityTrusted() else { return }
                _ = self.installTap(on: runLoop)
            } else if let tap = self.eventTap, !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: - Event Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap, settings.configSnapshot().isEnabled && !isPaused() {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime

        // 成对吞并被拦截点击对应的 leftMouseUp，避免 Dock 残留按压态或泄漏孤立抬起事件
        if type == .leftMouseUp {
            stateLock.lock()
            let shouldSuppress = now <= suppressNextLeftMouseUpUntil
            if shouldSuppress || suppressNextLeftMouseUpUntil > 0 {
                suppressNextLeftMouseUpUntil = 0
            }
            stateLock.unlock()
            return shouldSuppress ? nil : Unmanaged.passUnretained(event)
        }

        guard type == .leftMouseDown else {
            return Unmanaged.passUnretained(event)
        }

        let config = settings.configSnapshot()
        let modifiers = ModifierKeyMask.from(cgEventFlags: event.flags)
        let clickCount = event.getIntegerValueField(.mouseEventClickState)
        let clickSnapshot = DockClickEventSnapshot(
            modifiers: modifiers,
            clickCount: clickCount,
            timestamp: now
        )

        // 第一层 O(1) 零成本筛选：总开关 / 修饰键 / 双击
        guard DockClickDecisionEngine.shouldInspectClick(event: clickSnapshot, config: config) else {
            return Unmanaged.passUnretained(event)
        }

        // 第二层 O(1) 零成本空间预过滤：99%+ 非 Dock 区域点击直接放行，零 IPC
        let location = event.location
        stateLock.lock()
        let zones = dockZones
        stateLock.unlock()

        if !zones.isEmpty && !DockHitZoneTester.contains(point: location, in: zones) {
            return Unmanaged.passUnretained(event)
        }

        // 第三层：仅对 Dock 边缘区域查询 Dock AX 图标与目标应用状态
        guard let clickedApp = inspector.inspectDockApp(at: location) else {
            return Unmanaged.passUnretained(event)
        }

        stateLock.lock()
        let decision = decisionEngine.evaluate(
            event: clickSnapshot,
            clickedApp: clickedApp,
            config: config
        )
        if case .flip = decision {
            suppressNextLeftMouseUpUntil = now + 2.0
        }
        stateLock.unlock()

        switch decision {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case let .flip(pid, action, minimizeScope, fallbackToHide):
            actionQueue.async { [weak self] in
                guard let self = self else { return }
                let performed = self.flipper.flip(
                    pid: pid,
                    action: action,
                    minimizeScope: minimizeScope,
                    fallbackToHide: fallbackToHide
                )
                if performed {
                    DispatchQueue.main.async { [weak self] in
                        self?.onAppFlipped?(pid, action)
                    }
                }
            }
            // 吞并本次 leftMouseDown，彻底杜绝与 Dock 原生激活/重开逻辑竞态
            return nil
        }
    }
}
