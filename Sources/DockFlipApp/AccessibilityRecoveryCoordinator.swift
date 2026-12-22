import DockFlipCore
import Foundation

/// Coalesced backoff recovery scheduler for Accessibility permission grants and event-tap restarts.
@MainActor
package final class AccessibilityRecoveryCoordinator {
    package enum RetryReason: Equatable, Sendable {
        case guide
        case permission
        case listener

        func delay(after attempts: Int) -> TimeInterval {
            switch self {
            case .guide:
                // 进入引导的前半分钟保持快速响应，长时间未操作时逐步放缓。
                if attempts < 60 { return 0.5 }
                if attempts < 120 { return 1 }
                if attempts < 144 { return 5 }
                return 30
            case .permission, .listener:
                let delays: [TimeInterval] =
                    self == .listener
                    ? [1, 3, 10, 30, 60, 120, 300]
                    : [5, 15, 30, 60, 120, 300]
                return delays[min(attempts, delays.count - 1)]
            }
        }
    }

    private var timer: Timer?
    private(set) var reason: RetryReason?
    private(set) var attempts: Int = 0
    private(set) var authorizingInSettings: Bool = false

    func clearAuthorizingInSettings() {
        authorizingInSettings = false
    }

    /// Updates System Settings foreground state and returns true if permission should be checked immediately.
    @discardableResult
    func handleFrontmostBundleChanged(_ bundleIdentifier: String?, isTrusted: Bool) -> Bool {
        let wasAuthorizing = authorizingInSettings
        authorizingInSettings = !isTrusted && bundleIdentifier == DockFlipConstants.systemSettingsBundleIdentifier
        return wasAuthorizing || authorizingInSettings
    }

    package var timerForTesting: Timer? { timer }
    package var attemptsForTesting: Int { attempts }

    package func fireTimerForTesting() {
        timer?.fire()
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        reason = nil
        attempts = 0
    }

    func schedule(
        isTerminating: Bool,
        isSuspended: Bool,
        isTrusted: Bool,
        isEnabled: Bool,
        isSnapshotEnabled: Bool,
        isEventTapRunning: Bool,
        isShowingOnboardingUI: Bool,
        checkTrusted: @escaping @MainActor @Sendable () -> Bool,
        onPoll: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        guard !isTerminating, !isSuspended else {
            cancel()
            return
        }

        let nextReason: RetryReason
        if !isTrusted && (isShowingOnboardingUI || (authorizingInSettings && isSnapshotEnabled)) {
            nextReason = .guide
        } else if isEnabled && !isEventTapRunning {
            nextReason = isTrusted ? .listener : .permission
        } else {
            cancel()
            return
        }

        if reason != nextReason {
            cancel()
            reason = nextReason
        }
        guard timer == nil else { return }

        let interval = nextReason.delay(after: attempts)
        let scheduledTimer = Timer(timeInterval: interval, repeats: false) { [weak self] firingTimer in
            let firingID = ObjectIdentifier(firingTimer)
            MainActor.assumeIsolated {
                guard let self, self.timer.map(ObjectIdentifier.init) == firingID else { return }
                self.timer = nil
                self.attempts += 1
                let trustedNow = checkTrusted()
                if !trustedNow && !isTrusted {
                    self.schedule(
                        isTerminating: isTerminating,
                        isSuspended: isSuspended,
                        isTrusted: false,
                        isEnabled: isEnabled,
                        isSnapshotEnabled: isSnapshotEnabled,
                        isEventTapRunning: isEventTapRunning,
                        isShowingOnboardingUI: isShowingOnboardingUI,
                        checkTrusted: checkTrusted,
                        onPoll: onPoll
                    )
                } else {
                    onPoll(trustedNow)
                }
            }
        }
        scheduledTimer.tolerance = interval / 10
        timer = scheduledTimer
        RunLoop.main.add(scheduledTimer, forMode: .common)
    }
}
