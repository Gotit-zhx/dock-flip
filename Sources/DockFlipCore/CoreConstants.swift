import CoreGraphics
import Darwin
import Foundation
import os

/// Shared bundle, host process, and geometry constants (Single Source of Truth).
public enum DockFlipConstants {
    /// DockFlip application bundle identifier.
    public static let bundleIdentifier = "com.dockflip.app"
    /// macOS Dock process bundle identifier.
    public static let dockBundleIdentifier = "com.apple.dock"
    /// macOS WindowManager (Mission Control / Exposé) process bundle identifier.
    public static let windowManagerBundleIdentifier = "com.apple.WindowManager"
    /// macOS System Settings bundle identifier.
    public static let systemSettingsBundleIdentifier = "com.apple.systempreferences"
    /// Minimum width/height (in points) for a normal window eligible for DockFlip actions.
    public static let minimumWindowDimension: CGFloat = 40.0
}

/// Monotonic uptime clock shared across DockFlipCore (zero Foundation allocation).
package enum MonotonicClock {
    @inline(__always)
    package static func uptimeNanoseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    @inline(__always)
    package static func uptimeSeconds() -> TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0
    }
}

/// Cancellation-aware non-blocking wait scheduler for background AX/animation loops.
package protocol ActionWaitScheduling: Sendable {
    func uptimeNanoseconds() -> UInt64
    /// Waits up to `nanoseconds` without busy-spinning, returning `false` early if cancelled.
    @discardableResult
    func wait(nanoseconds: UInt64, shouldContinue: () -> Bool) -> Bool
}

/// Production cancellation-aware wait scheduler backed by `DispatchSemaphore` + wake broadcast.
package final class SystemActionWaitScheduler: ActionWaitScheduling {
    package static let shared = SystemActionWaitScheduler()

    private let activeWaiters = OSAllocatedUnfairLock(initialState: [UUID: DispatchSemaphore]())
    private let pollSliceNs: UInt64 = 15_000_000

    package init() {}

    package func uptimeNanoseconds() -> UInt64 {
        MonotonicClock.uptimeNanoseconds()
    }

    package func wakeAllWaiters() {
        let waiters = activeWaiters.withLock { state -> [DispatchSemaphore] in
            let current = Array(state.values)
            state.removeAll(keepingCapacity: true)
            return current
        }
        for sem in waiters {
            sem.signal()
        }
    }

    @discardableResult
    package func wait(nanoseconds: UInt64, shouldContinue: () -> Bool) -> Bool {
        guard shouldContinue() else { return false }
        guard nanoseconds > 0 else { return true }
        let deadline = uptimeNanoseconds() &+ nanoseconds
        let id = UUID()
        let sem = DispatchSemaphore(value: 0)
        activeWaiters.withLock { $0[id] = sem }
        defer { _ = activeWaiters.withLock { $0.removeValue(forKey: id) } }

        while shouldContinue() {
            let now = uptimeNanoseconds()
            guard now < deadline else { return shouldContinue() }
            let remaining = deadline - now
            let slice = min(remaining, pollSliceNs)
            let clamped = Int(min(slice, UInt64(Int.max)))
            let outcome = sem.wait(timeout: .now() + .nanoseconds(clamped))
            if outcome == .success {
                return shouldContinue()
            }
        }
        return false
    }
}
