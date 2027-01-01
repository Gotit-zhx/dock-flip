import ApplicationServices
import CoreGraphics
import Foundation

/// Thin facade composing `WindowMinimizer`, `WindowRestorer`, and `ExposeWindowCloser`.
public final class SystemAppFlipper: BounceRecoverableAppFlipping, MinimizedWindowRestoring, ExposeWindowClosing,
    @unchecked Sendable
{
    /// Menu-bar minimize shortcut kind resolved from the application's Window menu.
    public typealias MenuMinimizeShortcutKind = DockFlipCore.MenuMinimizeShortcutKind

    private let minimizer: WindowMinimizer
    private let restorer: WindowRestorer
    private let closer: ExposeWindowCloser

    /// Creates a production flipper backed by `spaceResolver` and `minimizedRegistry`.
    public init(
        spaceResolver: SpaceWindowResolver = .shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared
    ) {
        let eligibility = WindowEligibilityInspector(
            spaceResolver: spaceResolver,
            minimizedRegistry: minimizedRegistry
        )
        self.minimizer = WindowMinimizer(eligibility: eligibility)
        self.restorer = WindowRestorer(eligibility: eligibility)
        self.closer = ExposeWindowCloser(
            spaceResolver: spaceResolver,
            minimizedRegistry: minimizedRegistry
        )
    }

    package init(
        spaceResolver: SpaceWindowResolving = SpaceWindowResolver.shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared,
        axPort: AXSystemPort = SystemAXPort.shared,
        workspacePort: WorkspacePort = SystemWorkspacePort.shared,
        waitScheduler: ActionWaitScheduling = SystemActionWaitScheduler.shared
    ) {
        let eligibility = WindowEligibilityInspector(
            spaceResolver: spaceResolver,
            minimizedRegistry: minimizedRegistry,
            axPort: axPort,
            workspacePort: workspacePort,
            waitScheduler: waitScheduler
        )
        self.minimizer = WindowMinimizer(eligibility: eligibility)
        self.restorer = WindowRestorer(eligibility: eligibility)
        self.closer = ExposeWindowCloser(
            spaceResolver: spaceResolver,
            minimizedRegistry: minimizedRegistry,
            axPort: axPort,
            workspacePort: workspacePort
        )
    }

    // MARK: - Pure Static Helpers

    /// Merges newly minimized windows ahead of previously recorded front-to-back windows without duplicates.
    public static func mergedMinimizedOrder<Window>(
        newlyMinimizedFrontToBack: [Window],
        existingFrontToBack: [Window],
        equals: (Window, Window) -> Bool
    ) -> [Window] {
        WindowOrdering.mergedMinimizedOrder(
            newlyMinimizedFrontToBack: newlyMinimizedFrontToBack,
            existingFrontToBack: existingFrontToBack,
            equals: equals
        )
    }

    /// Orders currently minimized windows according to their previously recorded front-to-back order.
    public static func orderedWindowsForRestore<Window>(
        currentMinimized: [Window],
        recordedFrontToBack: [Window],
        equals: (Window, Window) -> Bool
    ) -> [Window] {
        WindowOrdering.orderedWindowsForRestore(
            currentMinimized: currentMinimized,
            recordedFrontToBack: recordedFrontToBack,
            equals: equals
        )
    }

    /// Classifies a Window-menu item's command key/modifiers as single-window (`⌘M`) or all-window (`⌥⌘M`) minimize.
    public static func classifyMinimizeMenuShortcut(
        cmdChar: String?,
        cmdModifiers: Int?
    ) -> MenuMinimizeShortcutKind? {
        WindowMinimizer.classifyMinimizeMenuShortcut(cmdChar: cmdChar, cmdModifiers: cmdModifiers)
    }

    // MARK: - AppFlipping & BounceRecoverableAppFlipping

    /// Hides or minimizes the target application's windows according to the supplied options.
    @discardableResult
    public func flip(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool
    ) -> Bool {
        flipWithReceipt(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            currentSpaceOnly: currentSpaceOnly,
            prefetchedMinimize: nil,
            shouldContinue: { true }
        ) != nil
    }

    /// Read-only press-phase prefetch of minimizable windows for `pid`.
    public func prefetchMinimizableWindows(
        pid: pid_t,
        scope: MinimizeScope,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> PrefetchedMinimizeSnapshot? {
        minimizer.prefetchMinimizableWindows(
            pid: pid,
            scope: scope,
            currentSpaceOnly: currentSpaceOnly,
            shouldContinue: shouldContinue
        )
    }

    /// Minimizes eligible current-Space windows under Smart Minimize ownership tracking.
    public func minimizeManagedWindows(
        pid: pid_t,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        minimizer.minimizeManagedWindows(
            pid: pid,
            prefetchedMinimize: prefetchedMinimize,
            shouldContinue: shouldContinue
        )
    }

    /// Executes a hide/minimize flip and returns a `FlipReceipt` for delayed-reopen bounce recovery.
    public func flipWithReceipt(
        pid: pid_t,
        action: FlipAction,
        minimizeScope: MinimizeScope,
        fallbackToHide: Bool,
        currentSpaceOnly: Bool,
        prefetchedMinimize: PrefetchedMinimizeSnapshot?,
        shouldContinue: () -> Bool
    ) -> FlipReceipt? {
        minimizer.flipWithReceipt(
            pid: pid,
            action: action,
            minimizeScope: minimizeScope,
            fallbackToHide: fallbackToHide,
            currentSpaceOnly: currentSpaceOnly,
            prefetchedMinimize: prefetchedMinimize,
            shouldContinue: shouldContinue
        )
    }

    /// Re-applies the flip action if macOS Dock bounced the application or minimized windows back open.
    @discardableResult
    public func recoverIfBounced(receipt: FlipReceipt, shouldContinue: () -> Bool) -> Bool {
        minimizer.recoverIfBounced(receipt: receipt, shouldContinue: shouldContinue)
    }

    // MARK: - MinimizedWindowRestoring

    /// Read-only prefetch of minimized windows eligible for restoration for `pid`.
    public func prefetchMinimizedWindowsForRestore(
        pid: pid_t,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> [AXUIElement]? {
        restorer.prefetchMinimizedWindowsForRestore(
            pid: pid,
            currentSpaceOnly: currentSpaceOnly,
            shouldContinue: shouldContinue
        )
    }

    /// Read-only prefetch of the MRU non-active Space's minimized windows when no other Space has visible windows.
    public func prefetchOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        shouldContinue: () -> Bool
    ) -> PrefetchedOtherSpaceMinimizedSnapshot? {
        restorer.prefetchOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: shouldContinue)
    }

    /// Restores minimized windows in front-to-back order according to `restoreAll` and `currentSpaceOnly`.
    public func restoreMinimizedWindowsDetailed(
        pid: pid_t,
        prefetchedWindows: [AXUIElement]?,
        restoreAll: Bool,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        restorer.restoreMinimizedWindowsDetailed(
            pid: pid,
            prefetchedWindows: prefetchedWindows,
            restoreAll: restoreAll,
            currentSpaceOnly: currentSpaceOnly,
            shouldContinue: shouldContinue
        )
    }

    /// Restores only the current-Space windows tracked under Smart Minimize ownership.
    public func restoreManagedWindows(pid: pid_t, shouldContinue: () -> Bool) -> MinimizedRestoreResult {
        restorer.restoreManagedWindows(pid: pid, shouldContinue: shouldContinue)
    }

    /// Restores all minimized windows belonging to the MRU non-active Space without touching other Spaces.
    public func restoreOtherSpaceMRUMinimizedWindows(
        pid: pid_t,
        prefetched: PrefetchedOtherSpaceMinimizedSnapshot?,
        shouldContinue: () -> Bool
    ) -> MinimizedRestoreResult {
        restorer.restoreOtherSpaceMRUMinimizedWindows(
            pid: pid,
            prefetched: prefetched,
            shouldContinue: shouldContinue
        )
    }

    /// Re-raises `expectedFrontWindow` after restore animation completes if another window drifted in front.
    public func confirmRestoredFrontWindowIfDrifted(
        pid: pid_t,
        expectedFrontWindow: AXUIElement,
        currentSpaceOnly: Bool,
        shouldContinue: () -> Bool
    ) {
        restorer.confirmRestoredFrontWindowIfDrifted(
            pid: pid,
            expectedFrontWindow: expectedFrontWindow,
            currentSpaceOnly: currentSpaceOnly,
            shouldContinue: shouldContinue
        )
    }

    // MARK: - ExposeWindowClosing

    /// Pre-warms AX close buttons for visible Mission Control / App Exposé window previews.
    public func warmUpCloseTargets(
        _ targets: [ExposeWindowTarget],
        shouldContinue: @Sendable () -> Bool
    ) {
        closer.warmUpCloseTargets(targets, shouldContinue: shouldContinue)
    }

    /// Closes the specified window via Accessibility close button press.
    @discardableResult
    public func closeWindow(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> Bool {
        closer.closeWindow(pid: pid, windowID: windowID, shouldContinue: shouldContinue)
    }

    /// Removes the specified Mission Control desktop space via Accessibility (`AXRemoveDesktop`).
    @discardableResult
    public func closeSpace(
        _ target: ExposeSpaceTarget,
        shouldContinue: () -> Bool
    ) -> Bool {
        closer.closeSpace(target, shouldContinue: shouldContinue)
    }
}
