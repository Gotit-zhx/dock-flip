import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// 线程安全的「按进程 + 桌面（Space）」最小化窗口注册表
///
/// 职责：
/// 1. 按 `(pid, spaceID)` 分别维护 DockFlip 最小化前的窗口从前到后（front-to-back）层级，避免多桌面互相覆盖；
/// 2. 在 `leftMouseDown` 热路径为 `SystemDockItemInspector` 提供 O(1) 零第三方 AX IPC 的“当前桌面是否存在最小化窗口”判定；
/// 3. 作为 SkyLight `SLSCopySpacesForWindows` 的兜底数据源，兼容最小化后丢失 Space 归属标签的第三方/Electron 窗口。
public final class MinimizedWindowSpaceRegistry {
    public static let shared = MinimizedWindowSpaceRegistry()

    private struct Entry {
        let windowID: CGWindowID?
        let element: AXUIElement?
    }

    private var lock = os_unfair_lock_s()
    /// pid -> (spaceID -> front-to-back entries)
    private var entriesByPIDAndSpace: [pid_t: [UInt64: [Entry]]] = [:]
    /// pid -> (spaceID -> 最近一次最小化时间戳，用于跨桌面 MRU 归属判定)
    private var lastMinimizedTimestampByPIDAndSpace: [pid_t: [UInt64: TimeInterval]] = [:]

    public init() {}

    /// 记录一批在指定桌面刚被最小化的窗口（front-to-back 顺序），合并既有记录并去重，同时从其他桌面记录中移除同窗口
    public func recordMinimized(
        pid: pid_t,
        spaceID: UInt64,
        frontToBack: [(windowID: CGWindowID?, element: AXUIElement?)],
        timestamp: TimeInterval? = nil
    ) {
        guard pid > 0, spaceID > 0, !frontToBack.isEmpty else { return }
        let incoming = frontToBack.map { Entry(windowID: $0.windowID, element: $0.element) }
        let now = timestamp ?? (Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0)

        os_unfair_lock_lock(&lock)
        if entriesByPIDAndSpace.count >= 32, entriesByPIDAndSpace[pid] == nil {
            entriesByPIDAndSpace.removeAll(keepingCapacity: true)
            lastMinimizedTimestampByPIDAndSpace.removeAll(keepingCapacity: true)
        }
        var bySpace = entriesByPIDAndSpace[pid] ?? [:]
        var timestampsBySpace = lastMinimizedTimestampByPIDAndSpace[pid] ?? [:]

        // 若窗口曾被移动到新桌面再最小化，先清理其在旧桌面的过期记录
        for (otherSpace, otherEntries) in bySpace where otherSpace != spaceID {
            let filtered = otherEntries.filter { existing in
                !incoming.contains { Self.entriesMatch($0, existing) }
            }
            if filtered.isEmpty {
                bySpace.removeValue(forKey: otherSpace)
                timestampsBySpace.removeValue(forKey: otherSpace)
            } else {
                bySpace[otherSpace] = filtered
            }
        }

        let existing = bySpace[spaceID] ?? []
        var merged = incoming
        merged.reserveCapacity(incoming.count + existing.count)
        for item in existing {
            if !merged.contains(where: { Self.entriesMatch($0, item) }) {
                merged.append(item)
            }
        }
        bySpace[spaceID] = merged
        timestampsBySpace[spaceID] = now
        entriesByPIDAndSpace[pid] = bySpace
        lastMinimizedTimestampByPIDAndSpace[pid] = timestampsBySpace
        os_unfair_lock_unlock(&lock)
    }

    /// 简化重载（便于纯逻辑单元测试，无需构造 AXUIElement）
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

    /// 获取目标进程在各桌面的最近最小化时间戳映射（供跨桌面 MRU 判定）
    public func lastMinimizedTimestamps(for pid: pid_t) -> [UInt64: TimeInterval] {
        guard pid > 0 else { return [:] }
        os_unfair_lock_lock(&lock)
        let copy = lastMinimizedTimestampByPIDAndSpace[pid] ?? [:]
        os_unfair_lock_unlock(&lock)
        return copy
    }

    /// 查询某窗口是否已登记在某个桌面，返回其登记的 Space ID（未登记返回 nil）
    public func recordedSpaceID(
        for pid: pid_t,
        windowID: CGWindowID?,
        element: AXUIElement? = nil
    ) -> UInt64? {
        guard pid > 0, (windowID != nil || element != nil) else { return nil }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard let bySpace = entriesByPIDAndSpace[pid] else { return nil }
        let probe = Entry(windowID: windowID, element: element)
        for (spaceID, entries) in bySpace {
            if entries.contains(where: { Self.entriesMatch($0, probe) }) {
                return spaceID
            }
        }
        return nil
    }

    /// 获取指定桌面集合中登记的 front-to-back 最小化窗口记录（用于恢复原 Z 序）
    internal func recordedElements(for pid: pid_t, in activeSpaceIDs: Set<UInt64>) -> [AXUIElement] {
        guard pid > 0 else { return [] }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard let bySpace = entriesByPIDAndSpace[pid] else { return [] }

        var result: [AXUIElement] = []
        for spaceID in activeSpaceIDs.sorted() {
            if let entries = bySpace[spaceID] {
                for entry in entries {
                    if let el = entry.element, !result.contains(where: { CFEqual($0, el) }) {
                        result.append(el)
                    }
                }
            }
        }
        return result
    }

    /// 获取指定桌面集合中登记的 front-to-back WindowID 列表（便于单元测试与无 AX 句柄匹配）
    public func recordedWindowIDs(for pid: pid_t, in activeSpaceIDs: Set<UInt64>) -> [CGWindowID] {
        guard pid > 0 else { return [] }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard let bySpace = entriesByPIDAndSpace[pid] else { return [] }

        var result: [CGWindowID] = []
        for spaceID in activeSpaceIDs.sorted() {
            if let entries = bySpace[spaceID] {
                for entry in entries {
                    if let wid = entry.windowID, !result.contains(wid) {
                        result.append(wid)
                    }
                }
            }
        }
        return result
    }

    /// 检查目标进程在指定活跃桌面集合中是否存在仍然存活且未在屏幕上显示的已登记最小化窗口，
    /// 同时顺手清理已重新显示或已关闭的过期记录（O(1) 内存查找，零第三方 AX IPC）。
    public func hasLiveMinimizedWindow(
        pid: pid_t,
        in activeSpaceIDs: Set<UInt64>,
        onScreenWindowIDs: Set<CGWindowID>,
        allWindowIDsForPID: Set<CGWindowID>?
    ) -> Bool {
        guard pid > 0, !activeSpaceIDs.isEmpty else { return false }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard var bySpace = entriesByPIDAndSpace[pid] else { return false }

        var found = false
        var mutated = false

        for spaceID in activeSpaceIDs {
            guard let entries = bySpace[spaceID] else { continue }
            var kept: [Entry] = []
            kept.reserveCapacity(entries.count)
            for entry in entries {
                if let wid = entry.windowID {
                    if onScreenWindowIDs.contains(wid) {
                        mutated = true
                        continue
                    }
                    if let allIDs = allWindowIDsForPID, !allIDs.contains(wid) {
                        mutated = true
                        continue
                    }
                    kept.append(entry)
                    found = true
                } else {
                    // 无 CGWindowID 的兜底条目保留（由 AX 还原流程清理）
                    kept.append(entry)
                    found = true
                }
            }
            if kept.count != entries.count {
                mutated = true
                if kept.isEmpty {
                    bySpace.removeValue(forKey: spaceID)
                } else {
                    bySpace[spaceID] = kept
                }
            }
        }

        if mutated {
            var timestampsBySpace = lastMinimizedTimestampByPIDAndSpace[pid] ?? [:]
            for spaceID in activeSpaceIDs where bySpace[spaceID] == nil {
                timestampsBySpace.removeValue(forKey: spaceID)
            }
            if bySpace.isEmpty {
                entriesByPIDAndSpace.removeValue(forKey: pid)
                lastMinimizedTimestampByPIDAndSpace.removeValue(forKey: pid)
            } else {
                entriesByPIDAndSpace[pid] = bySpace
                lastMinimizedTimestampByPIDAndSpace[pid] = timestampsBySpace
            }
        }
        return found
    }

    /// 检查目标进程在「非当前活跃桌面」中是否存在仍然存活的已登记最小化窗口（O(1) 内存查找，自动清理过期项）
    public func hasLiveMinimizedWindow(
        pid: pid_t,
        excluding activeSpaceIDs: Set<UInt64>,
        onScreenWindowIDs: Set<CGWindowID>,
        allWindowIDsForPID: Set<CGWindowID>?
    ) -> Bool {
        guard pid > 0 else { return false }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard var bySpace = entriesByPIDAndSpace[pid] else { return false }

        var found = false
        var mutated = false
        var timestampsBySpace = lastMinimizedTimestampByPIDAndSpace[pid] ?? [:]

        for spaceID in Array(bySpace.keys) where !activeSpaceIDs.contains(spaceID) {
            guard let entries = bySpace[spaceID] else { continue }
            var kept: [Entry] = []
            kept.reserveCapacity(entries.count)
            for entry in entries {
                if let wid = entry.windowID {
                    if onScreenWindowIDs.contains(wid) {
                        mutated = true
                        continue
                    }
                    if let allIDs = allWindowIDsForPID, !allIDs.contains(wid) {
                        mutated = true
                        continue
                    }
                    kept.append(entry)
                    found = true
                } else {
                    kept.append(entry)
                    found = true
                }
            }
            if kept.count != entries.count {
                mutated = true
                if kept.isEmpty {
                    bySpace.removeValue(forKey: spaceID)
                    timestampsBySpace.removeValue(forKey: spaceID)
                } else {
                    bySpace[spaceID] = kept
                }
            }
        }

        if mutated {
            if bySpace.isEmpty {
                entriesByPIDAndSpace.removeValue(forKey: pid)
                lastMinimizedTimestampByPIDAndSpace.removeValue(forKey: pid)
            } else {
                entriesByPIDAndSpace[pid] = bySpace
                lastMinimizedTimestampByPIDAndSpace[pid] = timestampsBySpace
            }
        }
        return found
    }

    /// 移除指定进程在特定桌面集合下已还原的窗口记录
    public func removeRestored(
        pid: pid_t,
        windowIDs: Set<CGWindowID>,
        elements: [AXUIElement] = [],
        in spaceIDs: Set<UInt64>? = nil
    ) {
        guard pid > 0, (!windowIDs.isEmpty || !elements.isEmpty) else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard var bySpace = entriesByPIDAndSpace[pid] else { return }
        var timestampsBySpace = lastMinimizedTimestampByPIDAndSpace[pid] ?? [:]

        let targetSpaces = spaceIDs ?? Set(bySpace.keys)
        for spaceID in targetSpaces {
            guard let entries = bySpace[spaceID] else { continue }
            let remaining = entries.filter { entry in
                if let wid = entry.windowID, windowIDs.contains(wid) {
                    return false
                }
                if let el = entry.element, elements.contains(where: { CFEqual($0, el) }) {
                    return false
                }
                return true
            }
            if remaining.isEmpty {
                bySpace.removeValue(forKey: spaceID)
                timestampsBySpace.removeValue(forKey: spaceID)
            } else {
                bySpace[spaceID] = remaining
            }
        }

        if bySpace.isEmpty {
            entriesByPIDAndSpace.removeValue(forKey: pid)
            lastMinimizedTimestampByPIDAndSpace.removeValue(forKey: pid)
        } else {
            entriesByPIDAndSpace[pid] = bySpace
            lastMinimizedTimestampByPIDAndSpace[pid] = timestampsBySpace
        }
    }

    /// 清空指定进程在特定桌面集合下的所有记录（spaceIDs 为 nil 时清空该进程所有桌面）
    public func clear(pid: pid_t, in spaceIDs: Set<UInt64>? = nil) {
        guard pid > 0 else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard var bySpace = entriesByPIDAndSpace[pid] else { return }
        var timestampsBySpace = lastMinimizedTimestampByPIDAndSpace[pid] ?? [:]
        if let spaceIDs = spaceIDs {
            for spaceID in spaceIDs {
                bySpace.removeValue(forKey: spaceID)
                timestampsBySpace.removeValue(forKey: spaceID)
            }
            if bySpace.isEmpty {
                entriesByPIDAndSpace.removeValue(forKey: pid)
                lastMinimizedTimestampByPIDAndSpace.removeValue(forKey: pid)
            } else {
                entriesByPIDAndSpace[pid] = bySpace
                lastMinimizedTimestampByPIDAndSpace[pid] = timestampsBySpace
            }
        } else {
            entriesByPIDAndSpace.removeValue(forKey: pid)
            lastMinimizedTimestampByPIDAndSpace.removeValue(forKey: pid)
        }
    }

    public func clearAll() {
        os_unfair_lock_lock(&lock)
        entriesByPIDAndSpace.removeAll()
        lastMinimizedTimestampByPIDAndSpace.removeAll()
        os_unfair_lock_unlock(&lock)
    }

    private static func entriesMatch(_ a: Entry, _ b: Entry) -> Bool {
        if let idA = a.windowID, let idB = b.windowID {
            return idA == idB
        }
        if let elA = a.element, let elB = b.element {
            return CFEqual(elA, elB)
        }
        return false
    }
}

/// 进程窗口在 WindowServer 层的当前桌面与跨桌面快照（纯 WindowServer 查询，零第三方 AX IPC）
public struct WindowServerSpaceScan: Equatable, Sendable {
    public let activeSpaceIDs: Set<UInt64>
    public let onScreenWindowIDs: Set<CGWindowID>
    public let allLayerZeroWindowIDs: Set<CGWindowID>
    public let hasOffScreenWindowOnActiveSpace: Bool
    public let hasWindowOnOtherSpace: Bool
}

/// macOS 桌面（Space）与窗口归属解析器（动态解析 SkyLight / ApplicationServices 符号，零强链接、零泄漏）
public final class SpaceWindowResolver {
    public static let shared = SpaceWindowResolver()

    /// kCGSAllSpacesMask (current | other | all = 0x7)，同时覆盖正常窗口与最小化窗口所属 Space
    private static let allSpacesMask: Int32 = 0x7
    /// kCPSUserGenerated：仅聚焦指定窗口对应进程，避免触发 macOS 全局跨桌面 auto-swoosh
    private static let cpsUserGeneratedMode: UInt32 = 0x200
    private static let minimumWindowDimension: CGFloat = 40.0

    private typealias AXUIElementGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias MainConnectionIDFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias GetActiveSpaceFn = @convention(c) (Int32) -> UInt64
    private typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFrontProcessWithOptionsFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostEventRecordToFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError

    private struct DynamicSymbols {
        let axGetWindow: AXUIElementGetWindowFn?
        let mainConnectionID: MainConnectionIDFn?
        let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn?
        let copySpacesForWindows: CopySpacesForWindowsFn?
        let getActiveSpace: GetActiveSpaceFn?
        let getProcessForPID: GetProcessForPIDFn?
        let setFrontProcessWithOptions: SetFrontProcessWithOptionsFn?
        let postEventRecordTo: PostEventRecordToFn?

        static let loaded: DynamicSymbols = {
            let appServices = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
            let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

            func resolve<T>(_ handle: UnsafeMutableRawPointer?, _ names: [String], as type: T.Type) -> T? {
                guard let handle = handle else { return nil }
                for name in names {
                    if let sym = dlsym(handle, name) {
                        return unsafeBitCast(sym, to: type)
                    }
                }
                return nil
            }

            return DynamicSymbols(
                axGetWindow: resolve(appServices, ["_AXUIElementGetWindow"], as: AXUIElementGetWindowFn.self),
                mainConnectionID: resolve(skyLight, ["SLSMainConnectionID", "CGSMainConnectionID"], as: MainConnectionIDFn.self),
                copyManagedDisplaySpaces: resolve(skyLight, ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"], as: CopyManagedDisplaySpacesFn.self),
                copySpacesForWindows: resolve(skyLight, ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"], as: CopySpacesForWindowsFn.self),
                getActiveSpace: resolve(skyLight, ["SLSGetActiveSpace", "CGSGetActiveSpace"], as: GetActiveSpaceFn.self),
                getProcessForPID: resolve(appServices, ["GetProcessForPID"], as: GetProcessForPIDFn.self),
                setFrontProcessWithOptions: resolve(skyLight, ["_SLPSSetFrontProcessWithOptions"], as: SetFrontProcessWithOptionsFn.self),
                postEventRecordTo: resolve(skyLight, ["SLPSPostEventRecordTo"], as: PostEventRecordToFn.self)
            )
        }()
    }

    private let symbols: DynamicSymbols

    public init() {
        self.symbols = DynamicSymbols.loaded
    }

    // MARK: - 纯逻辑判定（供单元测试直接覆盖）

    /// 纯逻辑判定：一个可见（未最小化）窗口是否属于当前活跃桌面集合
    public static func isVisibleWindowOnActiveSpaces(
        windowID: CGWindowID?,
        onScreenWindowIDs: Set<CGWindowID>,
        windowSpaces: Set<UInt64>,
        activeSpaces: Set<UInt64>
    ) -> Bool {
        guard let wid = windowID else {
            // 无法解析 CGWindowID 时保守放行，避免误伤无法获取 ID 的特殊窗口
            return true
        }
        if onScreenWindowIDs.contains(wid) {
            return true
        }
        if !windowSpaces.isEmpty && !activeSpaces.isEmpty {
            return !windowSpaces.isDisjoint(with: activeSpaces)
        }
        return false
    }

    /// 纯逻辑判定：一个最小化窗口是否属于当前活跃桌面集合
    ///
    /// 优先级：
    /// 1. DockFlip 本地按桌面登记的记录（最准确，覆盖最小化后丢失 Space 标签的第三方窗口）；
    /// 2. SkyLight `SLSCopySpacesForWindows` 返回的非空 Space 集合；
    /// 3. 两者均缺失时：若目标应用在其他桌面存在窗口则保守排除（绝不跨桌面乱跳），否则允许还原（单桌面手动最小化兜底）。
    public static func isMinimizedWindowOnActiveSpaces(
        windowSpaces: Set<UInt64>,
        activeSpaces: Set<UInt64>,
        recordedSpace: UInt64?,
        hasWindowOnOtherSpace: Bool
    ) -> Bool {
        guard !activeSpaces.isEmpty else { return true }

        if let recorded = recordedSpace {
            return activeSpaces.contains(recorded)
        }
        if !windowSpaces.isEmpty {
            return !windowSpaces.isDisjoint(with: activeSpaces)
        }
        return !hasWindowOnOtherSpace
    }

    /// 纯逻辑判定（优先级 4）：当当前桌面无任何窗口且其他所有桌面均只有最小化窗口时，
    /// 选择应跳去并整组还原的「最近最小化（MRU）」目标桌面 ID：
    /// 1. 若所有最小化窗口仅分布于 1 个已知桌面，直接选中该桌面；
    /// 2. 若分布于多个桌面：
    ///    - 若 `kAXWindows` 队首窗口（通常是用户最近手动最小化的窗口）位于某个未登记时间戳的桌面，优先跟随队首桌面与系统 Dock LIFO 保持一致；
    ///    - 否则选取 `lastMinimizedTimestampBySpace` 中最近最小化时间戳最大的桌面；
    ///    - 若均无时间戳（全部手动最小化），按 `kAXWindows` 队首顺序选第一个已知桌面；
    /// 3. 若所有窗口均无法识别所属桌面，返回 `nil`（保守交由系统原生单窗还原，绝不盲目跨桌面全展）。
    public static func selectMRUMinimizedSpace(
        minimizedWindowSpacesInOrder: [UInt64?],
        lastMinimizedTimestampBySpace: [UInt64: TimeInterval]
    ) -> UInt64? {
        var distinctSpaces: [UInt64] = []
        for spaceID in minimizedWindowSpacesInOrder {
            if let sid = spaceID, sid > 0, !distinctSpaces.contains(sid) {
                distinctSpaces.append(sid)
            }
        }
        guard !distinctSpaces.isEmpty else { return nil }
        if distinctSpaces.count == 1 {
            return distinctSpaces[0]
        }

        if let firstKnown = minimizedWindowSpacesInOrder.first.flatMap({ $0 }),
           firstKnown > 0,
           lastMinimizedTimestampBySpace[firstKnown] == nil {
            return firstKnown
        }

        var bestSpace: UInt64?
        var bestTimestamp: TimeInterval = -.infinity
        for sid in distinctSpaces {
            if let ts = lastMinimizedTimestampBySpace[sid], ts > bestTimestamp {
                bestTimestamp = ts
                bestSpace = sid
            }
        }
        if let best = bestSpace {
            return best
        }

        return distinctSpaces[0]
    }

    // MARK: - SkyLight / CoreGraphics 实时查询

    /// 获取所有显示器当前活跃的 Space ID 集合（多显示器各自当前可见的桌面都在集合中，避免误伤外接屏可见窗口）
    public func activeSpaceIDs() -> Set<UInt64> {
        guard let mainConn = symbols.mainConnectionID else { return [] }
        let cid = mainConn()
        var result = Set<UInt64>()

        if let copyDisplaySpaces = symbols.copyManagedDisplaySpaces,
           let unmanagedArray = copyDisplaySpaces(cid),
           let displays = unmanagedArray.takeRetainedValue() as? [[String: Any]] {
            for display in displays {
                if let current = display["Current Space"] as? [String: Any] {
                    if let id64 = (current["id64"] as? NSNumber)?.uint64Value, id64 > 0 {
                        result.insert(id64)
                    } else if let managedID = (current["ManagedSpaceID"] as? NSNumber)?.uint64Value, managedID > 0 {
                        result.insert(managedID)
                    }
                }
            }
        }

        if result.isEmpty, let getActive = symbols.getActiveSpace {
            let active = getActive(cid)
            if active > 0 {
                result.insert(active)
            }
        }

        return result
    }

    /// 获取当前主活跃 Space ID（用于无明确单窗口 Space 时的记账归属）
    public func primaryActiveSpaceID() -> UInt64? {
        if let mainConn = symbols.mainConnectionID,
           let getActive = symbols.getActiveSpace {
            let active = getActive(mainConn())
            if active > 0 {
                return active
            }
        }
        return activeSpaceIDs().sorted().first
    }

    /// 将 AXUIElement 窗口句柄映射到 CGWindowID
    public func windowID(for axWindow: AXUIElement) -> CGWindowID? {
        guard let fn = symbols.axGetWindow else { return nil }
        var wid: CGWindowID = 0
        guard fn(axWindow, &wid) == .success, wid != 0 else { return nil }
        return wid
    }

    /// 查询单个 CGWindowID 所属的全部 Space ID（使用 kCGSAllSpacesMask = 0x7，覆盖普通及最小化窗口）
    public func spaces(for windowID: CGWindowID) -> Set<UInt64> {
        guard windowID != 0,
              let mainConn = symbols.mainConnectionID,
              let copySpaces = symbols.copySpacesForWindows else {
            return []
        }
        let cid = mainConn()
        let windowArray = [NSNumber(value: windowID)] as CFArray
        guard let unmanaged = copySpaces(cid, Self.allSpacesMask, windowArray),
              let rawSpaces = unmanaged.takeRetainedValue() as? [NSNumber] else {
            return []
        }
        var result = Set<UInt64>()
        result.reserveCapacity(rawSpaces.count)
        for num in rawSpaces {
            let val = num.uint64Value
            if val > 0 {
                result.insert(val)
            }
        }
        return result
    }

    /// 获取目标进程在当前活跃桌面上的所有屏幕可见 layer==0 窗口 CGWindowID 集合（纯公开 CGWindowList API）
    public func onScreenWindowIDs(for pid: pid_t) -> Set<CGWindowID> {
        guard pid > 0,
              let infoList = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]] else {
            return []
        }

        var ids = Set<CGWindowID>()
        for info in infoList {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            if layer < 0 { break }
            guard layer == 0,
                  let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid else {
                continue
            }
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true
            guard isOnscreen else { continue }
            if let wid = info[kCGWindowNumber as String] as? UInt32, wid != 0 {
                ids.insert(wid)
            }
        }
        return ids
    }

    /// 针对目标进程执行一次纯 WindowServer 跨桌面快照扫描（零第三方 AX IPC，适合 EventTap 与兜底守卫）
    public func scanWindowServerSpaces(
        for pid: pid_t,
        precomputedOnScreenIDs: Set<CGWindowID>? = nil
    ) -> WindowServerSpaceScan {
        let activeSpaces = activeSpaceIDs()
        let onScreenIDs = precomputedOnScreenIDs ?? onScreenWindowIDs(for: pid)

        guard pid > 0,
              let allList = CGWindowListCopyWindowInfo(
                  [.optionAll, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]] else {
            return WindowServerSpaceScan(
                activeSpaceIDs: activeSpaces,
                onScreenWindowIDs: onScreenIDs,
                allLayerZeroWindowIDs: onScreenIDs,
                hasOffScreenWindowOnActiveSpace: false,
                hasWindowOnOtherSpace: false
            )
        }

        var allLayerZero = Set<CGWindowID>()
        var hasOffScreenOnActive = false
        var hasOnOther = false

        for info in allList {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0,
                  let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let wid = info[kCGWindowNumber as String] as? UInt32,
                  wid != 0 else {
                continue
            }
            allLayerZero.insert(wid)

            if onScreenIDs.contains(wid) {
                continue
            }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= Self.minimumWindowDimension,
                  bounds.height >= Self.minimumWindowDimension else {
                continue
            }

            if !activeSpaces.isEmpty {
                let winSpaces = spaces(for: wid)
                if !winSpaces.isEmpty {
                    if !winSpaces.isDisjoint(with: activeSpaces) {
                        hasOffScreenOnActive = true
                    } else {
                        hasOnOther = true
                    }
                }
            }
        }

        return WindowServerSpaceScan(
            activeSpaceIDs: activeSpaces,
            onScreenWindowIDs: onScreenIDs,
            allLayerZeroWindowIDs: allLayerZero,
            hasOffScreenWindowOnActiveSpace: hasOffScreenOnActive,
            hasWindowOnOtherSpace: hasOnOther
        )
    }

    // MARK: - 仅聚焦当前桌面指定窗口（不触发 macOS 全局跨桌面 auto-swoosh）

    /// 将指定进程及当前桌面上的目标窗口带到前台聚焦，且不触发全局应用激活导致的跨桌面跳转
    @discardableResult
    public func focusWindowOnCurrentSpace(
        pid: pid_t,
        window: AXUIElement,
        windowID: CGWindowID?,
        raiseWindow: Bool
    ) -> Bool {
        guard pid > 0 else { return false }
        let resolvedWID = windowID ?? self.windowID(for: window)

        var focusedViaSkyLight = false
        if let wid = resolvedWID,
           wid != 0,
           let getPSN = symbols.getProcessForPID,
           let setFront = symbols.setFrontProcessWithOptions {
            var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: 0)
            if getPSN(pid, &psn) == noErr {
                let err = setFront(&psn, wid, Self.cpsUserGeneratedMode)
                if err == .success {
                    focusedViaSkyLight = true
                    if let postEvent = symbols.postEventRecordTo {
                        var bytes = [UInt8](repeating: 0, count: 0xf8)
                        bytes[0x04] = 0xf8
                        bytes[0x3a] = 0x10
                        var widLE = wid.littleEndian
                        withUnsafeBytes(of: &widLE) { rawBuf in
                            for i in 0..<min(4, rawBuf.count) {
                                bytes[0x3c + i] = rawBuf[i]
                            }
                        }
                        bytes[0x08] = 0x01
                        _ = postEvent(&psn, &bytes)
                        bytes[0x08] = 0x02
                        _ = postEvent(&psn, &bytes)
                    }
                }
            }
        }

        if raiseWindow {
            AXUIElementSetMessagingTimeout(window, 0.25)
            _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }

        if !focusedViaSkyLight {
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            _ = AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }

        return true
    }
}
