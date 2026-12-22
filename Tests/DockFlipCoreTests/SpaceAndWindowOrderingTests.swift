import CoreGraphics
import Foundation
import Testing

@testable import DockFlipCore

@Suite("Space Resolution, Registry & Window Ordering")
struct SpaceAndWindowOrderingTests {
    @Test("SpaceWindowResolver visible, minimized, and MRU Space selection")
    func spaceFilteringAndMRU() {
        // Visible window filtering
        #expect(
            SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
                windowID: 101, onScreenWindowIDs: [101], windowSpaces: [], activeSpaces: [5]))
        #expect(
            !SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
                windowID: 102, onScreenWindowIDs: [101], windowSpaces: [8], activeSpaces: [5]))
        #expect(
            SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
                windowID: 103, onScreenWindowIDs: [], windowSpaces: [9], activeSpaces: [5, 9]))
        #expect(
            !SpaceWindowResolver.isVisibleWindowOnActiveSpaces(
                windowID: nil, onScreenWindowIDs: [], windowSpaces: [], activeSpaces: [5]))

        // Minimized window filtering
        #expect(
            !SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: [8], activeSpaces: [5], recordedSpace: 5, hasWindowOnOtherSpace: true))
        #expect(
            !SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: [8], activeSpaces: [], recordedSpace: 8, hasWindowOnOtherSpace: false))
        #expect(
            SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: [], activeSpaces: [5], recordedSpace: 5, hasWindowOnOtherSpace: true))
        #expect(
            !SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: [], activeSpaces: [5], recordedSpace: 8, hasWindowOnOtherSpace: false))
        #expect(
            SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: [5], activeSpaces: [5], recordedSpace: nil, hasWindowOnOtherSpace: true))
        #expect(
            !SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: [8], activeSpaces: [5], recordedSpace: nil, hasWindowOnOtherSpace: true))
        #expect(
            !SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: [], activeSpaces: [5], recordedSpace: nil, hasWindowOnOtherSpace: true))
        #expect(
            SpaceWindowResolver.isMinimizedWindowOnActiveSpaces(
                windowSpaces: [], activeSpaces: [5], recordedSpace: nil, hasWindowOnOtherSpace: false))

        // Priority 4 MRU Space selection
        #expect(
            SpaceWindowResolver.selectMRUMinimizedSpace(
                minimizedWindowSpacesInOrder: [8, 8], lastMinimizedTimestampBySpace: [:]) == 8)
        #expect(
            SpaceWindowResolver.selectMRUMinimizedSpace(
                minimizedWindowSpacesInOrder: [8, 11, 11], lastMinimizedTimestampBySpace: [8: 100.0, 11: 200.0]) == 11)
        #expect(
            SpaceWindowResolver.selectMRUMinimizedSpace(
                minimizedWindowSpacesInOrder: [12, 8, 11], lastMinimizedTimestampBySpace: [8: 100.0, 11: 200.0]) == 12)
        #expect(
            SpaceWindowResolver.selectMRUMinimizedSpace(
                minimizedWindowSpacesInOrder: [8, 11], lastMinimizedTimestampBySpace: [:]) == 8)
        #expect(
            SpaceWindowResolver.selectMRUMinimizedSpace(
                minimizedWindowSpacesInOrder: [nil, nil], lastMinimizedTimestampBySpace: [8: 100.0]) == nil)
    }

    @Test("MinimizedWindowSpaceRegistry per-Space isolation, pruning, and lock-free observation deinit")
    func registryIsolationPruningAndDeinit() {
        let registry = MinimizedWindowSpaceRegistry()
        registry.recordMinimizedWindowIDs(pid: 9001, spaceID: 5, frontToBackWindowIDs: [10, 11], timestamp: 100.0)
        registry.recordMinimizedWindowIDs(pid: 9001, spaceID: 8, frontToBackWindowIDs: [20, 21], timestamp: 250.0)

        #expect(registry.recordedWindowIDs(for: 9001, in: [5]) == [10, 11])
        #expect(registry.recordedWindowIDs(for: 9001, in: [8]) == [20, 21])
        #expect(registry.recordedSpaceID(for: 9001, windowID: 10) == 5)
        #expect(registry.recordedSpaceID(for: 9001, windowID: 20) == 8)
        let timestamps = registry.lastMinimizedTimestamps(for: 9001)
        #expect(timestamps[5] == 100.0 && timestamps[8] == 250.0)

        #expect(
            registry.hasLiveMinimizedWindow(
                pid: 9001, in: [5], onScreenWindowIDs: [], allWindowIDsForPID: [10, 11, 20, 21]))
        #expect(
            !registry.hasLiveMinimizedWindow(
                pid: 9001, in: [9], onScreenWindowIDs: [], allWindowIDsForPID: [10, 11, 20, 21]))
        #expect(
            registry.hasLiveMinimizedWindow(
                pid: 9001, excluding: [9], onScreenWindowIDs: [], allWindowIDsForPID: [10, 11, 20, 21]))

        registry.removeRestored(pid: 9001, windowIDs: [10, 11], in: [5])
        #expect(registry.recordedWindowIDs(for: 9001, in: [5]).isEmpty)
        #expect(registry.lastMinimizedTimestamps(for: 9001)[5] == nil)
        #expect(registry.recordedWindowIDs(for: 9001, in: [8]) == [20, 21])
        #expect(registry.lastMinimizedTimestamps(for: 9001)[8] == 250.0)

        #expect(!registry.hasLiveMinimizedWindow(pid: 9001, in: [8], onScreenWindowIDs: [20], allWindowIDsForPID: [20]))
        #expect(registry.recordedWindowIDs(for: 9001, in: [8]).isEmpty)
        #expect(
            !registry.hasLiveMinimizedWindow(
                pid: 9001, excluding: [9], onScreenWindowIDs: [20], allWindowIDsForPID: [20]))

        // D07: moving a window to another Space removes it from the previous group
        let pid: pid_t = 4242
        registry.recordMinimizedWindowIDs(pid: pid, spaceID: 5, frontToBackWindowIDs: [11, 12, 13])
        registry.recordMinimizedWindowIDs(pid: pid + 1, spaceID: 5, frontToBackWindowIDs: [21])
        registry.recordMinimizedWindowIDs(pid: pid, spaceID: 8, frontToBackWindowIDs: [12])
        #expect(registry.recordedWindowIDs(for: pid, in: [5]) == [11, 13])
        #expect(registry.recordedWindowIDs(for: pid, in: [8]) == [12])
        registry.removeRestored(pid: pid, windowIDs: [11, 12], in: [5])
        #expect(registry.recordedWindowIDs(for: pid, in: [8]) == [12])
        #expect(registry.recordedWindowIDs(for: pid + 1, in: [5]) == [21])

        // Lock-inversion regression guard: observation deinit calling back into registry MUST NOT deadlock!
        final class ReentrantObservation {
            let onDeinit: () -> Void
            init(_ onDeinit: @escaping () -> Void) { self.onDeinit = onDeinit }
            deinit { onDeinit() }
        }
        var reentrantQueried = false
        do {
            let batch = registry.beginManagedBatch(pid: 7777)
            batch.observation = ReentrantObservation {
                // If released while holding OSAllocatedUnfairLock, this call would deadlock immediately.
                reentrantQueried = !registry.hasManagedWindows(pid: 7777)
            }
        }
        registry.clearManagedWindows(pid: 7777)
        #expect(reentrantQueried)
    }

    @Test("WindowOrdering & menu minimize shortcut classification")
    func orderingAndMenuShortcuts() {
        #expect(
            SystemAppFlipper.orderedWindowsForRestore(
                currentMinimized: ["Win0", "Win2", "Win1"],
                recordedFrontToBack: ["Win1", "Win2", "Win0"],
                equals: ==
            ) == ["Win1", "Win2", "Win0"]
        )
        #expect(
            SystemAppFlipper.orderedWindowsForRestore(
                currentMinimized: ["Manual", "Win0", "Win1"],
                recordedFrontToBack: ["Win1", "ClosedWin", "Win0"],
                equals: ==
            ) == ["Win1", "Win0", "Manual"]
        )
        #expect(
            SystemAppFlipper.orderedWindowsForRestore(
                currentMinimized: ["WinA", "WinB"],
                recordedFrontToBack: [],
                equals: ==
            ) == ["WinA", "WinB"]
        )
        #expect(
            SystemAppFlipper.mergedMinimizedOrder(
                newlyMinimizedFrontToBack: ["Win1"],
                existingFrontToBack: ["Win2", "Win1", "Win0"],
                equals: ==
            ) == ["Win1", "Win2", "Win0"]
        )
        #expect(
            SystemAppFlipper.mergedMinimizedOrder(
                newlyMinimizedFrontToBack: ["WinA", "WinB"],
                existingFrontToBack: [],
                equals: ==
            ) == ["WinA", "WinB"]
        )

        #expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 0) == .single)
        #expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "m", cmdModifiers: nil) == .single)
        #expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 2) == .all)
        #expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 1) == nil)
        #expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 4) == nil)
        #expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "M", cmdModifiers: 8) == nil)
        #expect(SystemAppFlipper.classifyMinimizeMenuShortcut(cmdChar: "W", cmdModifiers: 0) == nil)
    }
}
