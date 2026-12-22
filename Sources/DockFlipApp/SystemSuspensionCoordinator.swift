import CoreGraphics
import Foundation

/// Tracks overlapping system suspension states (sleep, display sleep, fast user switch, screen lock)
/// and schedules post-wake listener verification.
@MainActor
package final class SystemSuspensionCoordinator {
    package enum Reason: CaseIterable {
        case sleep
        case display
        case inactiveUser
        case locked
    }

    private var activeReasons = Set<Reason>()
    private var wakeRecoveryWorkItem: DispatchWorkItem?

    var isSuspended: Bool { !activeReasons.isEmpty }

    func detectAtLaunch(_ sessionInfo: [String: Any]?) {
        if sessionInfo?["CGSSessionScreenIsLocked"] as? Bool == true {
            activeReasons.insert(.locked)
        }
        if sessionInfo?[kCGSessionOnConsoleKey as String] as? Bool == false {
            activeReasons.insert(.inactiveUser)
        }
    }

    /// 休眠时分布式通知可能丢失。用户实际回到应用时，核实登录会话后再解除挂起。
    func reconcileActiveSession(
        _ sessionInfo: [String: Any]?,
        onStateChange: (_ entering: Bool) -> Void
    ) {
        guard isSuspended,
            let info = sessionInfo,
            info[kCGSessionOnConsoleKey as String] as? Bool == true,
            info["CGSSessionScreenIsLocked"] as? Bool != true
        else {
            return
        }
        for reason in Reason.allCases {
            transition(reason, entering: false, onStateChange: onStateChange)
        }
    }

    func transition(
        _ reason: Reason,
        entering: Bool,
        onStateChange: (_ entering: Bool) -> Void
    ) {
        let wasSuspended = isSuspended
        if entering {
            activeReasons.insert(reason)
        } else {
            activeReasons.remove(reason)
        }
        guard wasSuspended != isSuspended else { return }
        cancelWakeRecovery()
        onStateChange(entering)
    }

    func scheduleWakeRecovery(delay: TimeInterval = 2, action: @escaping @MainActor () -> Void) {
        cancelWakeRecovery()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wakeRecoveryWorkItem = nil
                action()
            }
        }
        wakeRecoveryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancelWakeRecovery() {
        wakeRecoveryWorkItem?.cancel()
        wakeRecoveryWorkItem = nil
    }
}
