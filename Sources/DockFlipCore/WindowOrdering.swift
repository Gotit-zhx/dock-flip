import Foundation

/// Pure window ordering helpers shared between `MinimizedWindowSpaceRegistry` and window actions.
public enum WindowOrdering {
    /// 置前会改变窗口层级。按稳定的窗口编号轮转，避免三个以上窗口时只在最近两个之间切换。
    static func nextWindowID<IDs: Collection>(after focused: IDs.Element, in ids: IDs) -> IDs.Element?
    where IDs.Element: Comparable {
        guard ids.contains(focused) else { return nil }
        return ids.lazy.filter { $0 > focused }.min() ?? ids.min()
    }

    /// Merges newly minimized windows (front-to-back) ahead of existing entries, deduplicating while preserving relative Z-order.
    public static func mergedMinimizedOrder<Window>(
        newlyMinimizedFrontToBack: [Window],
        existingFrontToBack: [Window],
        equals: (Window, Window) -> Bool
    ) -> [Window] {
        guard !newlyMinimizedFrontToBack.isEmpty else { return existingFrontToBack }
        guard !existingFrontToBack.isEmpty else { return newlyMinimizedFrontToBack }

        var merged = newlyMinimizedFrontToBack
        merged.reserveCapacity(newlyMinimizedFrontToBack.count + existingFrontToBack.count)
        for existing in existingFrontToBack {
            if !merged.contains(where: { equals($0, existing) }) {
                merged.append(existing)
            }
        }
        return merged
    }

    /// Orders currently minimized windows according to recorded front-to-back order, appending any unrecorded windows afterward.
    public static func orderedWindowsForRestore<Window>(
        currentMinimized: [Window],
        recordedFrontToBack: [Window],
        equals: (Window, Window) -> Bool
    ) -> [Window] {
        guard currentMinimized.count > 1, !recordedFrontToBack.isEmpty else {
            return currentMinimized
        }

        var ordered: [Window] = []
        ordered.reserveCapacity(currentMinimized.count)
        var consumedIndices = Set<Int>()

        for recorded in recordedFrontToBack {
            if let idx = currentMinimized.indices.first(where: {
                !consumedIndices.contains($0) && equals(currentMinimized[$0], recorded)
            }) {
                ordered.append(currentMinimized[idx])
                consumedIndices.insert(idx)
            }
        }

        for idx in currentMinimized.indices where !consumedIndices.contains(idx) {
            ordered.append(currentMinimized[idx])
        }

        return ordered
    }
}
