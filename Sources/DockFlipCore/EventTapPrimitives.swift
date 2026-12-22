import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// EventTap 自动重拉起熔断器（窗口期内连续超时重启超限即冷却）
public struct TapAutoRestartThrottle: Equatable, Sendable {
    /// Rolling window duration (in seconds) within which restarts are counted.
    public let windowSeconds: TimeInterval
    /// Maximum number of allowed tap restarts per rolling window.
    public let maxRestarts: Int
    private var timestamps: [TimeInterval] = []

    /// Creates a restart circuit breaker with the given rolling window and restart cap.
    public init(windowSeconds: TimeInterval = 60.0, maxRestarts: Int = 3) {
        self.windowSeconds = windowSeconds
        self.maxRestarts = maxRestarts
    }

    /// Records a restart attempt at `now` and returns `true` if within the allowed quota.
    public mutating func shouldAllowRestart(at now: TimeInterval) -> Bool {
        let cutoff = now - windowSeconds
        timestamps.removeAll { $0 <= cutoff }
        guard timestamps.count < maxRestarts else { return false }
        timestamps.append(now)
        return true
    }

    /// Clears all recorded restart timestamps.
    public mutating func reset() {
        timestamps.removeAll(keepingCapacity: true)
    }
}

/// 同一监听器可能收到以纳秒或 Mach 时钟刻度表示的时间戳。
/// 逐个事件与系统运行时间对齐，不能按上一次输入设备推断，也不能丢失排队前的按压时长。
package enum DockEventClock {
    private static let nanosecondsPerTick: Double = {
        var scale = mach_timebase_info_data_t()
        guard mach_timebase_info(&scale) == KERN_SUCCESS, scale.denom != 0 else { return 1 }
        return Double(scale.numer) / Double(scale.denom)
    }()

    package static func seconds(_ timestamp: UInt64, now: TimeInterval, scale: Double = nanosecondsPerTick)
        -> TimeInterval
    {
        guard timestamp != 0 else { return now }
        let nanos = Double(timestamp) / 1_000_000_000
        let ticks = nanos * scale
        let closest = abs(ticks - now) < abs(nanos - now) ? ticks : nanos
        // 两种解释都远离本机时钟时，避免异常输入污染后续的冷却和长按计时。
        return abs(closest - now) <= 30 ? closest : now
    }
}

/// 一个 HID 按下或松开只能匹配一次下游副本。记录仅在同一监听线程、同一轮监听中有效。
internal struct DockClickHistory {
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
        entries[next] = Entry(
            type: type,
            number: event.getIntegerValueField(.mouseEventNumber),
            timestamp: event.timestamp,
            received: MonotonicClock.uptimeSeconds(),
            location: event.location,
            flags: event.flags,
            sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID),
            swallowed: swallowed
        )
        next = (next + 1) % entries.count
    }

    mutating func takeCopy(_ type: CGEventType, event: CGEvent) -> Bool? {
        let timestamp = event.timestamp
        let number = event.getIntegerValueField(.mouseEventNumber)
        let now = MonotonicClock.uptimeSeconds()
        var index = next
        for _ in entries.indices {
            index = index == 0 ? entries.count - 1 : index - 1
            guard let entry = entries[index] else { continue }
            let age = now - entry.received
            if age > 0.5 { break }
            guard entry.type == type else { continue }
            if timestamp != 0 && timestamp == entry.timestamp {
                if entry.number != number {
                    guard number == 0 || entry.number == 0, entry.location == event.location else { continue }
                }
            } else {
                guard age <= 0.012, entry.number == number, entry.location == event.location,
                    entry.flags == event.flags,
                    number != 0
                        || (timestamp == entry.timestamp
                            && entry.sourcePID == event.getIntegerValueField(.eventSourceUnixProcessID))
                else { continue }
            }
            entries[index] = nil
            return entry.swallowed
        }
        return nil
    }
}

/// 单次点击独立的线程安全预取容器：抬起确认后所有权直接转移给执行闭包。
internal final class PrefetchBox<Value>: @unchecked Sendable {
    private struct Storage: @unchecked Sendable {
        var cancelled = false
        var storedValue: Value?
    }

    private struct Box: @unchecked Sendable {
        let value: Value?
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    var isCancelled: Bool {
        lock.withLock(\.cancelled)
    }

    func cancel() {
        let old = lock.withLock { state -> Box in
            state.cancelled = true
            let value = state.storedValue
            state.storedValue = nil
            return Box(value: value)
        }
        withExtendedLifetime(old) {}
    }

    func complete(with value: Value) {
        let incoming = Box(value: value)
        let dropped = lock.withLock { state -> Box in
            guard !state.cancelled else { return incoming }
            let old = state.storedValue
            state.storedValue = incoming.value
            return Box(value: old)
        }
        withExtendedLifetime(dropped) {}
    }

    func takeValue() -> Value? {
        lock.withLock { state -> Box in
            let value = state.cancelled ? nil : state.storedValue
            state.storedValue = nil
            return Box(value: value)
        }.value
    }

    func peekValue() -> Value? {
        lock.withLock { state -> Box in
            Box(value: state.cancelled ? nil : state.storedValue)
        }.value
    }
}

/// Safe ref-counted trampoline context for C `CGEventTapCallBack` userInfo (prevents UAF during `deinit`/`stop()`).
internal final class TapCallbackContext: @unchecked Sendable {
    private struct Target {
        weak var service: DockEventTapService?
    }

    private let lock: OSAllocatedUnfairLock<Target>
    let isFallback: Bool
    let isDrag: Bool

    init(service: DockEventTapService, isFallback: Bool, isDrag: Bool) {
        self.lock = OSAllocatedUnfairLock(initialState: Target(service: service))
        self.isFallback = isFallback
        self.isDrag = isDrag
    }

    func resolve() -> DockEventTapService? {
        lock.withLock(\.service)
    }

    func invalidate() {
        lock.withLock { $0.service = nil }
    }
}

/// Injectable OS event-tap and accessibility boundary so tests never patch production source files.
package protocol EventTapPort: AnyObject, Sendable {
    func isAccessibilityTrusted() -> Bool
    @discardableResult
    func requestAccessibilityPrompt() -> Bool
    func createTap(
        tap: CGEventTapLocation,
        place: CGEventTapPlacement,
        options: CGEventTapOptions,
        eventsOfInterest: CGEventMask,
        callback: CGEventTapCallBack,
        userInfo: UnsafeMutableRawPointer?
    ) -> CFMachPort?
    func enableTap(_ tap: CFMachPort, enable: Bool)
    func isTapEnabled(_ tap: CFMachPort) -> Bool
    func postEvent(_ event: CGEvent, to tapLocation: CGEventTapLocation)
    func tapPostEvent(_ event: CGEvent, proxy: CGEventTapProxy)
    func isLeftButtonDown(stateID: CGEventSourceStateID) -> Bool
    /// Optional lifecycle hook for worker thread entry/exit tracking in deterministic lifecycle tests.
    func workerThreadWillEnter()
    func workerThreadDidExit()
}

package extension EventTapPort {
    func workerThreadWillEnter() {}
    func workerThreadDidExit() {}
}

package final class SystemEventTapPort: EventTapPort {
    package static let shared = SystemEventTapPort()

    package init() {}

    package func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    package func requestAccessibilityPrompt() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    package func createTap(
        tap: CGEventTapLocation,
        place: CGEventTapPlacement,
        options: CGEventTapOptions,
        eventsOfInterest: CGEventMask,
        callback: CGEventTapCallBack,
        userInfo: UnsafeMutableRawPointer?
    ) -> CFMachPort? {
        CGEvent.tapCreate(
            tap: tap,
            place: place,
            options: options,
            eventsOfInterest: eventsOfInterest,
            callback: callback,
            userInfo: userInfo
        )
    }

    package func enableTap(_ tap: CFMachPort, enable: Bool) {
        CGEvent.tapEnable(tap: tap, enable: enable)
    }

    package func isTapEnabled(_ tap: CFMachPort) -> Bool {
        CGEvent.tapIsEnabled(tap: tap)
    }

    package func postEvent(_ event: CGEvent, to tapLocation: CGEventTapLocation) {
        event.post(tap: tapLocation)
    }

    package func tapPostEvent(_ event: CGEvent, proxy: CGEventTapProxy) {
        event.tapPostEvent(proxy)
    }

    package func isLeftButtonDown(stateID: CGEventSourceStateID) -> Bool {
        CGEventSource.buttonState(stateID, button: .left)
    }
}
