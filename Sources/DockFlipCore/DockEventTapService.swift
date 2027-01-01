import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

/// 全局鼠标左键/右键 CGEventTap 服务（独立高优先级 HID 线程 + 抬起触发 + 拖拽/长按保护 + 极低唤醒）
public final class DockEventTapService: @unchecked Sendable {
    internal static let relevantModifiersMask: CGEventFlags = [
        .maskCommand,
        .maskAlternate,
        .maskControl,
        .maskShift
    ]
    internal static let postMouseUpActionDelay: TimeInterval = 0.055
    internal static let reopenBounceCheckDelay: TimeInterval = 0.12
    internal static let restoreFrontConfirmDelay: TimeInterval = 0.38
    internal static let selfReopenSuppressionWindow: TimeInterval = 0.45
    internal static let syntheticEventMagicTag: Int64 = 0x444F_434B_464C_4950
    internal static let longPressPrefix: Int64 = 0x4446_4C50
    internal static let postSpaceSwitchCloseRetryDelays: [TimeInterval] = [0.05, 0.10, 0.18, 0.25]

    // MARK: - Injected Dependencies (Explicit Ports, Zero Runtime Downcasts)

    internal let settings: DockFlipSettings
    internal let inspector: DockItemInspecting
    internal let flipper: AppFlipping
    internal let bounceFlipper: BounceRecoverableAppFlipping?
    internal let restorer: MinimizedWindowRestoring?
    internal let exposeCloser: ExposeWindowClosing?
    internal let decisionEngine: DockClickDecisionEngine
    internal let exposeInspector: ExposeWindowInspecting
    internal let spaceResolver: SpaceWindowResolving
    internal let eventTapPort: EventTapPort
    internal let workspacePort: WorkspacePort

    // MARK: - Internal State Models

    internal struct SwallowedExposeRightDown {
        let pressTimeBound: TimeInterval
        let eventNumber: Int64
        let tapLocation: CGEventTapLocation
    }

    internal final class RestoreBatch: @unchecked Sendable {
        let pid: pid_t
        let config: DockFlipConfig
        var deadline: TimeInterval
        var visibleBy: TimeInterval = .infinity
        var windowIDs: Set<CGWindowID>?
        var minimizeGeneration: UInt64?

        init(pid: pid_t, config: DockFlipConfig, now: TimeInterval) {
            self.pid = pid
            self.config = config
            self.deadline = now + 8
        }
    }

    internal final class MinimizeBatch: @unchecked Sendable {
        let pid: pid_t
        let count: Int
        let config: DockFlipConfig
        let deadline: TimeInterval
        var minimized: [AXUIElement] = []

        init(pid: pid_t, count: Int, started: TimeInterval, config: DockFlipConfig) {
            self.config = config
            self.pid = pid
            self.count = count
            self.deadline = started + min(8, max(1.2, Double(count) * 0.5))
        }
    }

    internal struct PendingPrefetches: Sendable {
        var restore: PrefetchBox<[AXUIElement]?>?
        var otherSpaceRestore: PrefetchBox<PrefetchedOtherSpaceMinimizedSnapshot?>?
        var minimize: PrefetchBox<PrefetchedMinimizeSnapshot>?

        mutating func takeAll() -> PendingPrefetches {
            let taken = self
            self = PendingPrefetches()
            return taken
        }

        func cancelAll() {
            restore?.cancel()
            otherSpaceRestore?.cancel()
            minimize?.cancel()
        }
    }

    internal struct ServiceState: @unchecked Sendable {
        var dockZones: [ScreenDockZone] = []
        var pendingClick: PendingDockClick?
        var pressEvent: (number: Int64, time: TimeInterval, location: CGEventTapLocation) = (0, 0, .cghidEventTap)
        var longPressTimer: DispatchSourceTimer?

        var swallowedExposeRightDown: SwallowedExposeRightDown?
        var inFlightExposeCloseWindowIDs: Set<CGWindowID> = []
        var lastExposeCloseTimeByWindowID: [CGWindowID: TimeInterval] = [:]
        var inFlightExposeSpaceKeys: Set<String> = []
        var lastExposeSpaceCloseTimeByKey: [String: TimeInterval] = [:]
        var exposeWarmUpGeneration: UInt64 = 0

        var flipGeneration: UInt64 = 0
        var foregroundGeneration: UInt64 = 0
        var queuedFlipPID: pid_t?
        var restoreLifecycleGeneration: UInt64 = 0
        var restoreTargetPID: pid_t?
        var restorePressGeneration: UInt64 = 0
        var restoreFollowsDock = false
        var nativeRestoreRelease: TimeInterval?

        var recentRestore: RestoreBatch?
        var activeBatch: MinimizeBatch?
        var lastMinimizeBatch: MinimizeBatch?
        var pendingReverse: MinimizeBatch?
        var pendingPrefetches = PendingPrefetches()
        var inFlightFlipPIDs: Set<pid_t> = []
        var suppressSelfReopenUntil: TimeInterval = 0
        var selfFlipCompleted: Bool = false
        var pendingSelfFlipGeneration: UInt64?
        var swallowedMouseDown: CGEvent?
        var resolvedConfigCache: (version: UInt64, path: String?, config: DockFlipConfig)?

        func isNativeRestore(_ pid: pid_t, at time: TimeInterval) -> Bool {
            guard restoreTargetPID == pid, let nativeRestoreRelease else { return false }
            return time < nativeRestoreRelease + 1.2
        }

        mutating func clearPendingClick() {
            pendingClick = nil
            longPressTimer?.cancel()
            longPressTimer = nil
        }

        mutating func clearPendingGesture() -> PendingPrefetches {
            clearPendingClick()
            pendingReverse = nil
            return pendingPrefetches.takeAll()
        }

        mutating func cancelUnrelatedActions(target: pid_t?) -> PendingPrefetches {
            if restoreTargetPID != nil && restoreTargetPID != target {
                restoreLifecycleGeneration &+= 1
                restoreTargetPID = nil
                recentRestore = nil
            }
            if activeBatch?.pid != target { activeBatch = nil }
            if lastMinimizeBatch?.pid != target { lastMinimizeBatch = nil }
            if let pending = pendingClick, pending.pid != target {
                return clearPendingGesture()
            }
            return PendingPrefetches()
        }
    }

    internal struct SendableRunLoop: @unchecked Sendable {
        let rawValue: CFRunLoop
    }

    internal struct SendableCGEvent: @unchecked Sendable {
        let rawValue: CGEvent
    }

    internal struct LifecycleState: @unchecked Sendable {
        var tapGeneration: UInt64 = 0
        var pendingStart: DispatchGroup?
        var tapThread: Thread?
        var tapRunLoop: CFRunLoop?
        var tapActive: Bool = false
        var isPausedState: Bool = false
    }

    private struct CallbacksState: @unchecked Sendable {
        var onAccessibilityRevoked: (@Sendable () -> Void)?
        var onHealthChanged: (@Sendable (Bool) -> Void)?
        var onAppFlipped: (@Sendable (pid_t, FlipAction) -> Void)?
        var onExposeWindowClosed: (@Sendable (pid_t, CGWindowID) -> Void)?
        var onExposeSpaceClosed: (@Sendable (String) -> Void)?
    }

    internal final class MouseTaps {
        let location: CGEventTapLocation
        let click: CFMachPort
        let drag: CFMachPort
        let clickSource: CFRunLoopSource
        let dragSource: CFRunLoopSource
        let clickContext: TapCallbackContext
        let dragContext: TapCallbackContext
        let clickContextPointer: UnsafeMutableRawPointer
        let dragContextPointer: UnsafeMutableRawPointer
        var trackingDrag = false
        var throttle = TapAutoRestartThrottle()
        var recoveryFailed = false
        private let port: EventTapPort
        private var removed = false

        init(
            location: CGEventTapLocation,
            click: CFMachPort,
            drag: CFMachPort,
            clickSource: CFRunLoopSource,
            dragSource: CFRunLoopSource,
            clickContext: TapCallbackContext,
            dragContext: TapCallbackContext,
            clickContextPointer: UnsafeMutableRawPointer,
            dragContextPointer: UnsafeMutableRawPointer,
            port: EventTapPort
        ) {
            self.location = location
            self.click = click
            self.drag = drag
            self.clickSource = clickSource
            self.dragSource = dragSource
            self.clickContext = clickContext
            self.dragContext = dragContext
            self.clickContextPointer = clickContextPointer
            self.dragContextPointer = dragContextPointer
            self.port = port
        }

        deinit {
            if !removed {
                clickContext.invalidate()
                dragContext.invalidate()
                Unmanaged<TapCallbackContext>.fromOpaque(clickContextPointer).release()
                Unmanaged<TapCallbackContext>.fromOpaque(dragContextPointer).release()
            }
        }

        var valid: Bool { CFMachPortIsValid(click) && CFMachPortIsValid(drag) }

        func setDrag(_ enabled: Bool) {
            guard trackingDrag != enabled else { return }
            port.enableTap(drag, enable: enabled)
            trackingDrag = enabled && port.isTapEnabled(drag)
        }

        func pause() {
            setDrag(false)
            if port.isTapEnabled(click) { port.enableTap(click, enable: false) }
        }

        func remove(from loop: CFRunLoop) {
            guard !removed else { return }
            removed = true
            pause()
            clickContext.invalidate()
            dragContext.invalidate()
            CFRunLoopRemoveSource(loop, clickSource, .commonModes)
            CFRunLoopRemoveSource(loop, dragSource, .commonModes)
            CFMachPortInvalidate(click)
            CFMachPortInvalidate(drag)
            Unmanaged<TapCallbackContext>.fromOpaque(clickContextPointer).release()
            Unmanaged<TapCallbackContext>.fromOpaque(dragContextPointer).release()
        }
    }

    // MARK: - Locks, Queues, and Tap-Thread Storage

    internal let stateLock = OSAllocatedUnfairLock(initialState: ServiceState())
    internal let lifecycleLock = OSAllocatedUnfairLock(initialState: LifecycleState())
    private let callbacksLock = OSAllocatedUnfairLock(initialState: CallbacksState())

    // Owned exclusively by the tap RunLoop thread.
    internal var primaryTaps: MouseTaps?
    internal var sessionTaps: MouseTaps?
    internal var hidClicks = DockClickHistory()

    // Owned exclusively by healthQueue.
    internal let healthQueue = DispatchQueue(label: "com.dockflip.tap-health", qos: .background)
    internal var healthTimer: DispatchSourceTimer?
    internal var lastHealthCheckTimestamp: TimeInterval = -.infinity
    internal let minHealthCheckInterval: TimeInterval = 15.0
    internal let healthTimerIntervalSeconds: TimeInterval = 120.0

    internal let actionQueue = DispatchQueue(label: "com.dockflip.action", qos: .userInteractive)
    internal let exposeCloseQueue = DispatchQueue(
        label: "com.dockflip.expose-close",
        qos: .userInteractive,
        attributes: .concurrent
    )

    // MARK: - Thread-Safe Callback Accessors

    /// Invoked on the main queue when health checks discover that Accessibility trust was revoked.
    public var onAccessibilityRevoked: (@Sendable () -> Void)? {
        get { callbacksLock.withLock(\.onAccessibilityRevoked) }
        set { callbacksLock.withLock { $0.onAccessibilityRevoked = newValue } }
    }

    /// Invoked on the main queue whenever the event tap running state transitions.
    public var onHealthChanged: (@Sendable (Bool) -> Void)? {
        get { callbacksLock.withLock(\.onHealthChanged) }
        set { callbacksLock.withLock { $0.onHealthChanged = newValue } }
    }

    /// Invoked after a Dock click flip action completes for a target application.
    public var onAppFlipped: (@Sendable (pid_t, FlipAction) -> Void)? {
        get { callbacksLock.withLock(\.onAppFlipped) }
        set { callbacksLock.withLock { $0.onAppFlipped = newValue } }
    }

    /// Invoked after an Exposé right-click close action closes a window.
    public var onExposeWindowClosed: (@Sendable (pid_t, CGWindowID) -> Void)? {
        get { callbacksLock.withLock(\.onExposeWindowClosed) }
        set { callbacksLock.withLock { $0.onExposeWindowClosed = newValue } }
    }

    /// Invoked after a Mission Control right-click close action removes a desktop space.
    public var onExposeSpaceClosed: (@Sendable (String) -> Void)? {
        get { callbacksLock.withLock(\.onExposeSpaceClosed) }
        set { callbacksLock.withLock { $0.onExposeSpaceClosed = newValue } }
    }

    /// Whether the event tap is currently installed and actively intercepting events.
    public var isRunning: Bool {
        lifecycleLock.withLock(\.tapActive)
    }

    // MARK: - Initialization & Teardown

    /// Creates an event tap service wired to `settings` and the specified inspector/flipper implementations.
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
        self.bounceFlipper = flipper as? BounceRecoverableAppFlipping
        self.restorer = flipper as? MinimizedWindowRestoring
        self.exposeCloser = flipper as? ExposeWindowClosing
        self.decisionEngine = decisionEngine
        self.exposeInspector = exposeInspector
        self.spaceResolver = SpaceWindowResolver.shared
        self.eventTapPort = SystemEventTapPort.shared
        self.workspacePort = SystemWorkspacePort.shared
    }

    package init(
        settings: DockFlipSettings,
        inspector: DockItemInspecting = SystemDockItemInspector(),
        flipper: AppFlipping = SystemAppFlipper(),
        bounceFlipper: BounceRecoverableAppFlipping? = nil,
        restorer: MinimizedWindowRestoring? = nil,
        exposeCloser: ExposeWindowClosing? = nil,
        decisionEngine: DockClickDecisionEngine = DockClickDecisionEngine(),
        exposeInspector: ExposeWindowInspecting = SystemExposeWindowInspector(),
        spaceResolver: SpaceWindowResolving = SpaceWindowResolver.shared,
        eventTapPort: EventTapPort = SystemEventTapPort.shared,
        workspacePort: WorkspacePort = SystemWorkspacePort.shared
    ) {
        self.settings = settings
        self.inspector = inspector
        self.flipper = flipper
        self.bounceFlipper = bounceFlipper ?? (flipper as? BounceRecoverableAppFlipping)
        self.restorer = restorer ?? (flipper as? MinimizedWindowRestoring)
        self.exposeCloser = exposeCloser ?? (flipper as? ExposeWindowClosing)
        self.decisionEngine = decisionEngine
        self.exposeInspector = exposeInspector
        self.spaceResolver = spaceResolver
        self.eventTapPort = eventTapPort
        self.workspacePort = workspacePort
    }

    deinit {
        stop()
    }

    // MARK: - Accessibility Trust Helpers

    /// Returns whether the current process currently holds macOS Accessibility trust.
    public static func isAccessibilityTrusted() -> Bool {
        SystemEventTapPort.shared.isAccessibilityTrusted()
    }

    /// Triggers the macOS Accessibility permission prompt and returns current trust status.
    @discardableResult
    public static func requestAccessibilityPrompt() -> Bool {
        SystemEventTapPort.shared.requestAccessibilityPrompt()
    }

    // MARK: - External State Notifications

    /// Replaces the cached per-display Dock edge hit-test zones.
    public func updateDockZones(_ zones: [ScreenDockZone]) {
        stateLock.withLock { $0.dockZones = zones }
    }

    /// Records external application activation to guard against accidental second-click collapse.
    public func recordApplicationActivated(pid: pid_t) {
        guard pid > 0 else { return }
        let now = MonotonicClock.uptimeSeconds()
        let stalePrefetches: PendingPrefetches = stateLock.withLock { state in
            let restoring = state.recentRestore.map { $0.pid == pid && now < $0.deadline } ?? false
            if !restoring && !state.isNativeRestore(pid, at: now) {
                if state.queuedFlipPID != pid { state.foregroundGeneration &+= 1 }
                decisionEngine.recordApplicationActivated(pid: pid, at: now)
            }
            return state.cancelUnrelatedActions(target: pid)
        }
        stalePrefetches.cancelAll()
    }

    /// Invalidates stale Space-bound gestures and warms up Exposé close targets on Space switches.
    public func recordActiveSpaceChanged() {
        let (warmUpGen, stalePrefetches): (UInt64, PendingPrefetches) = stateLock.withLock { state in
            var stale = PendingPrefetches()
            if state.pendingClick?.intent != .restoreOtherSpaceMRUMinimized {
                state.flipGeneration &+= 1
                state.queuedFlipPID = nil
                stale = state.clearPendingGesture()
            }
            state.exposeWarmUpGeneration &+= 1
            state.activeBatch = nil
            state.lastMinimizeBatch = nil
            state.recentRestore = nil
            if !state.restoreFollowsDock {
                state.restoreLifecycleGeneration &+= 1
                state.restoreTargetPID = nil
            }
            return (state.exposeWarmUpGeneration, stale)
        }
        stalePrefetches.cancelAll()
        SystemActionWaitScheduler.shared.wakeAllWaiters()
        scheduleExposeWarmUpIfActive(generation: warmUpGen)
    }

    /// Returns whether a Dock reopen event for DockFlip itself should be suppressed right after self-flip.
    public func shouldSuppressSelfReopen() -> Bool {
        let now = MonotonicClock.uptimeSeconds()
        return stateLock.withLock { now < $0.suppressSelfReopenUntil }
    }

    /// 暂停、休眠或切换登录会话后，不应执行旧手势排队的窗口操作。
    public func cancelPendingActions() {
        let stalePrefetches: PendingPrefetches = stateLock.withLock { state in
            state.flipGeneration &+= 1
            state.queuedFlipPID = nil
            state.restoreLifecycleGeneration &+= 1
            state.restoreTargetPID = nil
            state.restoreFollowsDock = false
            state.activeBatch = nil
            state.lastMinimizeBatch = nil
            state.recentRestore = nil
            let stale = state.clearPendingGesture()
            state.swallowedExposeRightDown = nil
            state.exposeWarmUpGeneration &+= 1
            state.lastExposeCloseTimeByWindowID.removeAll(keepingCapacity: true)
            state.lastExposeSpaceCloseTimeByKey.removeAll(keepingCapacity: true)
            state.inFlightFlipPIDs.removeAll()
            state.suppressSelfReopenUntil = 0
            state.selfFlipCompleted = false
            state.pendingSelfFlipGeneration = nil
            decisionEngine.reset()
            return stale
        }
        stalePrefetches.cancelAll()
        SystemActionWaitScheduler.shared.wakeAllWaiters()
    }

    // MARK: - Internal Shared Helpers

    internal func currentFlipGeneration() -> UInt64 {
        stateLock.withLock(\.flipGeneration)
    }

    internal func currentRestoreLifecycleGeneration() -> UInt64 {
        stateLock.withLock(\.restoreLifecycleGeneration)
    }

    internal func isExposeCloseActive() -> Bool {
        let config = settings.configSnapshot()
        return config.isEnabled && config.rightClickCloseInExpose && !isPaused()
    }

    internal func isExposeSpaceCloseActive() -> Bool {
        let config = settings.configSnapshot()
        return config.isEnabled && config.rightClickCloseSpaceInExpose && !isPaused()
    }

    internal func exposeCloseCapabilities() -> (windows: Bool, spaces: Bool) {
        let config = settings.configSnapshot()
        guard config.isEnabled && !isPaused() else { return (false, false) }
        return (config.rightClickCloseInExpose, config.rightClickCloseSpaceInExpose)
    }

    internal func eventTime(_ event: CGEvent) -> TimeInterval {
        DockEventClock.seconds(event.timestamp, now: MonotonicClock.uptimeSeconds())
    }

    internal func isReleaseUnrelated(
        releaseNumber: Int64,
        pressNumber: Int64,
        pressTime: TimeInterval,
        releaseTime: TimeInterval
    ) -> Bool {
        let numbered = pressNumber != 0 && releaseNumber != 0
        return (numbered && releaseNumber != pressNumber)
            || pressTime - releaseTime > DockClickDecisionEngine.clockTolerance(pressTime, releaseTime)
    }

    internal func ruleIsCurrent(_ pending: PendingDockClick) -> Bool {
        settings.configSnapshot().resolved(for: pending.applicationPath) == pending.effectiveConfig
    }
}
