import ApplicationServices
import CoreGraphics
import Foundation
import os

/// 按进程保留从前到后的顺序，筛选活跃桌面时也保留跨显示器的焦点顺序。
/// 每个窗口记录自己的时间，部分还原后只用剩余窗口计算最近最小化的桌面。
public final class MinimizedWindowSpaceRegistry: @unchecked Sendable {
    /// Shared singleton registry tracking minimized window Space ownership and restore order.
    public static let shared = MinimizedWindowSpaceRegistry()

    /// 一批窗口共享一份按需订阅。最后一条记录移除时在锁外释放。
    final class ManagedBatch: @unchecked Sendable {
        var observation: AnyObject?
    }

    struct ManagedWindow: @unchecked Sendable {
        let id: CGWindowID
        let element: AXUIElement
        let space: UInt64
        let batch: ManagedBatch
    }

    /// 未收到写入回执，只能在下一次独立发现该窗口后用于排序。
    struct OrderHint: @unchecked Sendable {
        let id: CGWindowID
        let element: AXUIElement
        let space: UInt64
    }

    private struct Entry: @unchecked Sendable {
        let windowID: CGWindowID?
        let element: AXUIElement?
        let spaceID: UInt64?
        let timestamp: TimeInterval
        let managedBatch: ManagedBatch?
        let unconfirmedInFront: [OrderHint]

        func matches(windowID: CGWindowID?, element: AXUIElement?) -> Bool {
            if let id = self.windowID, let windowID { return id == windowID }
            if let el = self.element, let element { return CFEqual(el, element) }
            return false
        }

        func belongs(to spaces: Set<UInt64>?) -> Bool {
            guard let spaces else { return true }
            return spaceID.map(spaces.contains) ?? false
        }
    }

    private struct Storage: @unchecked Sendable {
        var entriesByPID: [pid_t: [Entry]] = [:]
        var managedSpaces: [pid_t: Set<UInt64>] = [:]
        var pendingManaged: [pid_t: ManagedBatch] = [:]

        mutating func updateIndex(for pid: pid_t) {
            let spaces = Set(entriesByPID[pid]?.compactMap { $0.managedBatch != nil ? $0.spaceID : nil } ?? [])
            managedSpaces[pid] = spaces.isEmpty ? nil : spaces
            if entriesByPID[pid]?.isEmpty == true {
                entriesByPID.removeValue(forKey: pid)
            }
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: Storage())

    /// Creates an isolated minimized-window registry instance.
    public init() {}

    /// Returns whether `pid` currently has any Smart Minimize managed windows on any Space.
    public func hasManagedWindows(pid: pid_t) -> Bool {
        state.withLock { $0.managedSpaces[pid] != nil }
    }

    /// Returns whether `pid` currently has Smart Minimize managed windows on `activeSpaces`.
    public func hasManagedWindows(pid: pid_t, in activeSpaces: Set<UInt64>) -> Bool {
        state.withLock { $0.managedSpaces[pid]?.isDisjoint(with: activeSpaces) == false }
    }

    /// Returns whether `pid` has either committed managed windows or an in-flight managed batch.
    public func hasManagedActivity(pid: pid_t) -> Bool {
        state.withLock { $0.managedSpaces[pid] != nil || $0.pendingManaged[pid] != nil }
    }

    func beginManagedBatch(pid: pid_t) -> ManagedBatch {
        let batch = ManagedBatch()
        let replaced = state.withLock { storage -> ManagedBatch? in
            let previous = storage.pendingManaged[pid]
            storage.pendingManaged[pid] = batch
            return previous
        }
        // Release outside the unfair lock so ManagedObservation.deinit never runs under lock.
        withExtendedLifetime(replaced) {}
        return batch
    }

    func endManagedBatch(pid: pid_t, batch: ManagedBatch) {
        let removed = state.withLock { storage -> ManagedBatch? in
            guard storage.pendingManaged[pid] === batch else { return nil }
            return storage.pendingManaged.removeValue(forKey: pid)
        }
        withExtendedLifetime(removed) {}
    }

    func isCurrent(pid: pid_t, batch: ManagedBatch) -> Bool {
        state.withLock { $0.pendingManaged[pid] === batch }
    }

    /// Records a batch of minimized windows belonging to `spaceID` in front-to-back order.
    public func recordMinimized(
        pid: pid_t,
        spaceID: UInt64,
        frontToBack: [(windowID: CGWindowID?, element: AXUIElement?)],
        timestamp: TimeInterval? = nil
    ) {
        guard spaceID > 0 else { return }
        recordMinimizedBatch(
            pid: pid,
            frontToBack: frontToBack.map { ($0.windowID, $0.element, spaceID) },
            timestamp: timestamp
        )
    }

    internal func recordMinimizedBatch(
        pid: pid_t,
        frontToBack: [(windowID: CGWindowID?, element: AXUIElement?, spaceID: UInt64?)],
        timestamp: TimeInterval? = nil,
        managedBatch: ManagedBatch? = nil,
        unconfirmedInFront: [CGWindowID: [OrderHint]] = [:]
    ) {
        guard pid > 0, !frontToBack.isEmpty else { return }
        let now = timestamp ?? MonotonicClock.uptimeSeconds()
        let incoming = frontToBack.map { window in
            Entry(
                windowID: window.windowID,
                element: window.element,
                spaceID: window.spaceID,
                timestamp: now,
                managedBatch: managedBatch,
                unconfirmedInFront: window.windowID.flatMap { unconfirmedInFront[$0] } ?? []
            )
        }

        let evicted = state.withLock { storage -> [Entry] in
            // 在最后一次写入返回前，用户可能已撤销权限、移除规则，或目标应用已经退出。
            if let managedBatch, storage.pendingManaged[pid] !== managedBatch { return [] }
            var discarded: [Entry] = []
            if storage.entriesByPID.count >= 32, storage.entriesByPID[pid] == nil,
                let oldest = storage.entriesByPID.min(by: {
                    ($0.value.first?.timestamp ?? 0) < ($1.value.first?.timestamp ?? 0)
                })
            {
                if let removed = storage.entriesByPID.removeValue(forKey: oldest.key) {
                    discarded.append(contentsOf: removed)
                }
                storage.managedSpaces.removeValue(forKey: oldest.key)
            }
            let touchedSpaces = Set(incoming.compactMap(\.spaceID))
            let currentEntries = storage.entriesByPID[pid] ?? []
            var previous: [Entry] = []
            previous.reserveCapacity(currentEntries.count)
            for entry in currentEntries {
                // 同一桌面新的一组操作取代旧组，不能在新组已经还原后又捞出更早的旧窗口。
                if entry.managedBatch != nil && entry.belongs(to: touchedSpaces) {
                    discarded.append(entry)
                } else {
                    previous.append(entry)
                }
            }
            storage.entriesByPID[pid] = WindowOrdering.mergedMinimizedOrder(
                newlyMinimizedFrontToBack: incoming,
                existingFrontToBack: previous,
                equals: { $0.matches(windowID: $1.windowID, element: $1.element) }
            )
            storage.updateIndex(for: pid)
            return discarded
        }
        withExtendedLifetime(evicted) {}
    }

    func managedWindows(for pid: pid_t, in activeSpaces: Set<UInt64>) -> [ManagedWindow] {
        let active = snapshot(for: pid).filter { $0.belongs(to: activeSpaces) }
        guard let latest = active.first(where: { $0.managedBatch != nil })?.managedBatch else { return [] }
        return active.compactMap { entry in
            guard entry.managedBatch === latest, let id = entry.windowID,
                let element = entry.element, let space = entry.spaceID
            else { return nil }
            return ManagedWindow(id: id, element: element, space: space, batch: latest)
        }
    }

    func stillManaged(_ window: ManagedWindow, pid: pid_t) -> Bool {
        snapshot(for: pid).contains {
            $0.managedBatch === window.batch && $0.windowID == window.id
                && $0.element.map { CFEqual($0, window.element) } == true
        }
    }

    func relinquish(pid: pid_t, batch: ManagedBatch, element: AXUIElement) {
        let elementBox = ElementListBox(elements: [element])
        let removed = state.withLock { storage -> [Entry] in
            guard let entries = storage.entriesByPID[pid] else { return [] }
            var kept: [Entry] = []
            var dropped: [Entry] = []
            kept.reserveCapacity(entries.count)
            for entry in entries {
                let matches =
                    entry.managedBatch === batch
                    && entry.element.map { CFEqual($0, elementBox.elements[0]) } == true
                if matches {
                    dropped.append(entry)
                } else {
                    kept.append(entry)
                }
            }
            storage.entriesByPID[pid] = kept
            storage.updateIndex(for: pid)
            return dropped
        }
        withExtendedLifetime(removed) {}
    }

    /// 撤权、停用某条规则或退出时，仅清除对应专用记录，不影响普通还原的层级。
    public func clearManagedWindows(pid: pid_t? = nil) {
        let released: ([ManagedBatch], [Entry]) = state.withLock { storage in
            var removedBatches: [ManagedBatch] = []
            var removedEntries: [Entry] = []
            if let pid {
                if let batch = storage.pendingManaged.removeValue(forKey: pid) {
                    removedBatches.append(batch)
                }
            } else {
                removedBatches.append(contentsOf: storage.pendingManaged.values)
                storage.pendingManaged.removeAll()
            }
            for target in pid.map({ [$0] }) ?? Array(storage.managedSpaces.keys) {
                if let entries = storage.entriesByPID[target] {
                    var kept: [Entry] = []
                    kept.reserveCapacity(entries.count)
                    for entry in entries {
                        if entry.managedBatch != nil {
                            removedEntries.append(entry)
                        } else {
                            kept.append(entry)
                        }
                    }
                    storage.entriesByPID[target] = kept
                }
                storage.updateIndex(for: target)
            }
            return (removedBatches, removedEntries)
        }
        withExtendedLifetime(released) {}
    }

    /// Records a batch of minimized window IDs belonging to `spaceID` in front-to-back order.
    public func recordMinimizedWindowIDs(
        pid: pid_t,
        spaceID: UInt64,
        frontToBackWindowIDs: [CGWindowID],
        timestamp: TimeInterval? = nil
    ) {
        recordMinimized(
            pid: pid,
            spaceID: spaceID,
            frontToBack: frontToBackWindowIDs.map { (windowID: $0, element: nil) },
            timestamp: timestamp
        )
    }

    /// Returns the most recent minimize timestamp per Space for `pid`.
    public func lastMinimizedTimestamps(for pid: pid_t) -> [UInt64: TimeInterval] {
        var timestamps: [UInt64: TimeInterval] = [:]
        for entry in snapshot(for: pid) {
            if let spaceID = entry.spaceID {
                timestamps[spaceID] = max(timestamps[spaceID] ?? -.infinity, entry.timestamp)
            }
        }
        return timestamps
    }

    private func snapshot(for pid: pid_t) -> [Entry] {
        state.withLock { $0.entriesByPID[pid] ?? [] }
    }

    /// Looks up the recorded Space ID for a minimized window by ID or `AXUIElement`.
    public func recordedSpaceID(
        for pid: pid_t,
        windowID: CGWindowID?,
        element: AXUIElement? = nil
    ) -> UInt64? {
        snapshot(for: pid).first { $0.matches(windowID: windowID, element: element) }?.spaceID
    }

    func restoreOrder(
        for pid: pid_t, in spaces: Set<UInt64>?, validate: (OrderHint) -> Bool
    ) -> [AXUIElement] {
        let entries = snapshot(for: pid)
        var order: [AXUIElement] = []
        order.reserveCapacity(entries.count)
        for entry in entries where entry.belongs(to: spaces) {
            // 提示按写入顺序（从后往前）保存，随同批已确认的邻窗一起清除。
            for hint in entry.unconfirmedInFront.reversed() where validate(hint) {
                order.append(hint.element)
            }
            if let element = entry.element { order.append(element) }
        }
        return order
    }

    /// Returns recorded minimized window IDs for `pid` on `activeSpaceIDs` in front-to-back order.
    public func recordedWindowIDs(for pid: pid_t, in activeSpaceIDs: Set<UInt64>) -> [CGWindowID] {
        snapshot(for: pid).compactMap { $0.belongs(to: activeSpaceIDs) ? $0.windowID : nil }
    }

    /// Prunes stale entries and returns whether `pid` still has a live minimized window on `activeSpaceIDs`.
    public func hasLiveMinimizedWindow(
        pid: pid_t,
        in activeSpaceIDs: Set<UInt64>,
        onScreenWindowIDs: Set<CGWindowID>,
        allWindowIDsForPID: Set<CGWindowID>?
    ) -> Bool {
        guard !activeSpaceIDs.isEmpty else { return false }
        return pruneAndFind(
            pid: pid, onScreen: onScreenWindowIDs, allIDs: allWindowIDsForPID,
            matches: { activeSpaceIDs.contains($0) }
        )
    }

    /// Prunes stale entries and returns whether `pid` has a live minimized window outside `activeSpaceIDs`.
    public func hasLiveMinimizedWindow(
        pid: pid_t,
        excluding activeSpaceIDs: Set<UInt64>,
        onScreenWindowIDs: Set<CGWindowID>,
        allWindowIDsForPID: Set<CGWindowID>?
    ) -> Bool {
        pruneAndFind(pid: pid, onScreen: onScreenWindowIDs, allIDs: allWindowIDsForPID) {
            !activeSpaceIDs.contains($0)
        }
    }

    private struct ElementListBox: @unchecked Sendable {
        let elements: [AXUIElement]
    }

    private func pruneAndFind(
        pid: pid_t, onScreen: Set<CGWindowID>, allIDs: Set<CGWindowID>?,
        matches: @Sendable (UInt64) -> Bool
    ) -> Bool {
        let result: (found: Bool, dropped: [Entry]) = state.withLock { storage in
            guard let entries = storage.entriesByPID[pid] else { return (false, []) }
            var found = false
            var kept: [Entry] = []
            var dropped: [Entry] = []
            kept.reserveCapacity(entries.count)
            for entry in entries {
                if let spaceID = entry.spaceID, matches(spaceID) {
                    if let id = entry.windowID, onScreen.contains(id) || allIDs?.contains(id) == false {
                        dropped.append(entry)
                        continue
                    }
                    found = true
                }
                kept.append(entry)
            }
            storage.entriesByPID[pid] = kept
            storage.updateIndex(for: pid)
            return (found, dropped)
        }
        withExtendedLifetime(result.dropped) {}
        return result.found
    }

    /// Removes restored window entries matching `windowIDs` or `elements` within `spaceIDs`.
    public func removeRestored(
        pid: pid_t,
        windowIDs: Set<CGWindowID>,
        elements: [AXUIElement] = [],
        in spaceIDs: Set<UInt64>? = nil
    ) {
        guard !windowIDs.isEmpty || !elements.isEmpty else { return }
        let elementBox = ElementListBox(elements: elements)
        let removed = state.withLock { storage -> [Entry] in
            guard let entries = storage.entriesByPID[pid] else { return [] }
            var kept: [Entry] = []
            var dropped: [Entry] = []
            kept.reserveCapacity(entries.count)
            for entry in entries {
                let shouldDrop: Bool = {
                    guard entry.belongs(to: spaceIDs) else { return false }
                    if let id = entry.windowID, windowIDs.contains(id) { return true }
                    guard let element = entry.element else { return false }
                    return elementBox.elements.contains { CFEqual($0, element) }
                }()
                if shouldDrop {
                    dropped.append(entry)
                } else {
                    kept.append(entry)
                }
            }
            storage.entriesByPID[pid] = kept
            storage.updateIndex(for: pid)
            return dropped
        }
        withExtendedLifetime(removed) {}
    }

    /// Clears recorded entries for `pid`, optionally scoped to `spaceIDs`.
    public func clear(pid: pid_t, in spaceIDs: Set<UInt64>? = nil) {
        let released: (ManagedBatch?, [Entry]) = state.withLock { storage in
            let batch = storage.pendingManaged.removeValue(forKey: pid)
            var dropped: [Entry] = []
            if let entries = storage.entriesByPID[pid] {
                var kept: [Entry] = []
                kept.reserveCapacity(entries.count)
                for entry in entries {
                    if entry.belongs(to: spaceIDs) {
                        dropped.append(entry)
                    } else {
                        kept.append(entry)
                    }
                }
                storage.entriesByPID[pid] = kept
            }
            storage.updateIndex(for: pid)
            return (batch, dropped)
        }
        withExtendedLifetime(released) {}
    }

    /// Clears all tracked entries and managed batches across all processes.
    public func clearAll() {
        let previous = state.withLock { storage -> Storage in
            let old = storage
            storage = Storage()
            return old
        }
        withExtendedLifetime(previous) {}
    }
}
