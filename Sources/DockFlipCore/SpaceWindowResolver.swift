import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// 按进程保留从前到后的顺序，筛选活跃桌面时也保留跨显示器的焦点顺序。
/// 每个窗口记录自己的时间，部分还原后只用剩余窗口计算最近最小化的桌面。
public final class MinimizedWindowSpaceRegistry {
    public static let shared = MinimizedWindowSpaceRegistry()

    /// 一批窗口共享一份按需订阅。最后一条记录移除时一起释放。
    final class ManagedBatch {
        var observation: AnyObject?
    }

    struct ManagedWindow {
        let id: CGWindowID
        let element: AXUIElement
        let space: UInt64
        let batch: ManagedBatch
    }

    /// 未收到写入回执，只能在下一次独立发现该窗口后用于排序。
    struct OrderHint {
        let id: CGWindowID
        let element: AXUIElement
        let space: UInt64
    }

    private struct Entry {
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

    private var lock = os_unfair_lock_s()
    private var entriesByPID: [pid_t: [Entry]] = [:]
    private var managedSpaces: [pid_t: Set<UInt64>] = [:]
    private var pendingManaged: [pid_t: ManagedBatch] = [:]

    public init() {}

    public func hasManagedWindows(pid: pid_t) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return managedSpaces[pid] != nil
    }

    public func hasManagedWindows(pid: pid_t, in activeSpaces: Set<UInt64>) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return managedSpaces[pid]?.isDisjoint(with: activeSpaces) == false
    }

    public func hasManagedActivity(pid: pid_t) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return managedSpaces[pid] != nil || pendingManaged[pid] != nil
    }

    func beginManagedBatch(pid: pid_t) -> ManagedBatch {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let batch = ManagedBatch()
        pendingManaged[pid] = batch
        return batch
    }

    func endManagedBatch(pid: pid_t, batch: ManagedBatch) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        if pendingManaged[pid] === batch { pendingManaged.removeValue(forKey: pid) }
    }

    func isCurrent(pid: pid_t, batch: ManagedBatch) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return pendingManaged[pid] === batch
    }

    private func updateIndexLocked(_ pid: pid_t) {
        let spaces = Set(entriesByPID[pid]?.compactMap { $0.managedBatch != nil ? $0.spaceID : nil } ?? [])
        managedSpaces[pid] = spaces.isEmpty ? nil : spaces
        if entriesByPID[pid]?.isEmpty == true { entriesByPID.removeValue(forKey: pid) }
    }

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
        let now = timestamp ?? (Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0)
        let incoming = frontToBack.map { window in
            Entry(windowID: window.windowID, element: window.element, spaceID: window.spaceID,
                  timestamp: now, managedBatch: managedBatch,
                  unconfirmedInFront: window.windowID.flatMap { unconfirmedInFront[$0] } ?? [])
        }

        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        // 在最后一次写入返回前，用户可能已撤销权限、移除规则，或目标应用已经退出。
        if let managedBatch, pendingManaged[pid] !== managedBatch { return }
        if entriesByPID.count >= 32, entriesByPID[pid] == nil,
           let oldest = entriesByPID.min(by: { ($0.value.first?.timestamp ?? 0) < ($1.value.first?.timestamp ?? 0) }) {
            entriesByPID.removeValue(forKey: oldest.key)
            managedSpaces.removeValue(forKey: oldest.key)
        }
        let touchedSpaces = Set(incoming.compactMap(\.spaceID))
        // 同一桌面新的一组操作取代旧组，不能在新组已经还原后又捞出更早的旧窗口。
        let previous = (entriesByPID[pid] ?? []).filter {
            $0.managedBatch == nil || !$0.belongs(to: touchedSpaces)
        }
        entriesByPID[pid] = SystemAppFlipper.mergedMinimizedOrder(
            newlyMinimizedFrontToBack: incoming,
            existingFrontToBack: previous,
            equals: { $0.matches(windowID: $1.windowID, element: $1.element) }
        )
        updateIndexLocked(pid)
    }

    func managedWindows(for pid: pid_t, in activeSpaces: Set<UInt64>) -> [ManagedWindow] {
        let active = snapshot(for: pid).filter { $0.belongs(to: activeSpaces) }
        guard let latest = active.first(where: { $0.managedBatch != nil })?.managedBatch else { return [] }
        return active.compactMap { entry in
            guard entry.managedBatch === latest, let id = entry.windowID,
                  let element = entry.element, let space = entry.spaceID else { return nil }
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
        removeEntries(for: pid) { entry in
            entry.managedBatch === batch && entry.element.map { CFEqual($0, element) } == true
        }
    }

    /// 撤权、停用某条规则或退出时，仅清除对应专用记录，不影响普通还原的层级。
    public func clearManagedWindows(pid: pid_t? = nil) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        if let pid { pendingManaged.removeValue(forKey: pid) } else { pendingManaged.removeAll() }
        for target in pid.map({ [$0] }) ?? Array(managedSpaces.keys) {
            entriesByPID[target]?.removeAll { $0.managedBatch != nil }
            updateIndexLocked(target)
        }
    }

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
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return entriesByPID[pid] ?? []
    }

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

    public func recordedWindowIDs(for pid: pid_t, in activeSpaceIDs: Set<UInt64>) -> [CGWindowID] {
        snapshot(for: pid).compactMap { $0.belongs(to: activeSpaceIDs) ? $0.windowID : nil }
    }

    public func hasLiveMinimizedWindow(
        pid: pid_t,
        in activeSpaceIDs: Set<UInt64>,
        onScreenWindowIDs: Set<CGWindowID>,
        allWindowIDsForPID: Set<CGWindowID>?
    ) -> Bool {
        guard !activeSpaceIDs.isEmpty else { return false }
        return pruneAndFind(
            pid: pid, onScreen: onScreenWindowIDs, allIDs: allWindowIDsForPID,
            matches: activeSpaceIDs.contains
        )
    }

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

    private func pruneAndFind(
        pid: pid_t, onScreen: Set<CGWindowID>, allIDs: Set<CGWindowID>?,
        matches: (UInt64) -> Bool
    ) -> Bool {
        var found = false
        removeEntries(for: pid) { entry in
            guard let spaceID = entry.spaceID, matches(spaceID) else { return false }
            if let id = entry.windowID, onScreen.contains(id) || allIDs?.contains(id) == false {
                return true
            }
            found = true
            return false
        }
        return found
    }

    public func removeRestored(
        pid: pid_t,
        windowIDs: Set<CGWindowID>,
        elements: [AXUIElement] = [],
        in spaceIDs: Set<UInt64>? = nil
    ) {
        guard !windowIDs.isEmpty || !elements.isEmpty else { return }
        removeEntries(for: pid) { entry in
            guard entry.belongs(to: spaceIDs) else { return false }
            if let id = entry.windowID, windowIDs.contains(id) { return true }
            guard let element = entry.element else { return false }
            return elements.contains { CFEqual($0, element) }
        }
    }

    private func removeEntries(for pid: pid_t, where shouldRemove: (Entry) -> Bool) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        entriesByPID[pid]?.removeAll(where: shouldRemove)
        updateIndexLocked(pid)
    }

    public func clear(pid: pid_t, in spaceIDs: Set<UInt64>? = nil) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        pendingManaged.removeValue(forKey: pid)
        entriesByPID[pid]?.removeAll { $0.belongs(to: spaceIDs) }
        updateIndexLocked(pid)
    }

    public func clearAll() {
        os_unfair_lock_lock(&lock)
        entriesByPID.removeAll()
        managedSpaces.removeAll()
        pendingManaged.removeAll()
        os_unfair_lock_unlock(&lock)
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

/// WindowServer 单点命中窗口信息（用于 25µs 级快速判定是否处于调度中心/应用程序窗口覆盖层）
public struct WindowHitInfo: Equatable, Sendable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let level: Int32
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
    private typealias AXUIElementCreateWithRemoteTokenFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private typealias MainConnectionIDFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias GetActiveSpaceFn = @convention(c) (Int32) -> UInt64
    private typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFrontProcessWithOptionsFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostEventRecordToFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias FindWindowAndOwnerFn = @convention(c) (
        Int32, Int32, Int32, Int32,
        UnsafeMutablePointer<CGPoint>, UnsafeMutablePointer<CGPoint>,
        UnsafeMutablePointer<CGWindowID>, UnsafeMutablePointer<Int32>
    ) -> CGError
    private typealias GetWindowOwnerFn = @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<Int32>) -> CGError
    private typealias ConnectionGetPIDFn = @convention(c) (Int32, UnsafeMutablePointer<pid_t>) -> CGError
    private typealias GetWindowLevelFn = @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<Int32>) -> CGError

    private struct DynamicSymbols {
        let axGetWindow: AXUIElementGetWindowFn?
        let axCreateWithRemoteToken: AXUIElementCreateWithRemoteTokenFn?
        let mainConnectionID: MainConnectionIDFn?
        let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn?
        let copySpacesForWindows: CopySpacesForWindowsFn?
        let getActiveSpace: GetActiveSpaceFn?
        let getProcessForPID: GetProcessForPIDFn?
        let setFrontProcessWithOptions: SetFrontProcessWithOptionsFn?
        let postEventRecordTo: PostEventRecordToFn?
        let findWindowAndOwner: FindWindowAndOwnerFn?
        let getWindowOwner: GetWindowOwnerFn?
        let connectionGetPID: ConnectionGetPIDFn?
        let getWindowLevel: GetWindowLevelFn?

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
                axCreateWithRemoteToken: resolve(appServices, ["_AXUIElementCreateWithRemoteToken"], as: AXUIElementCreateWithRemoteTokenFn.self),
                mainConnectionID: resolve(skyLight, ["SLSMainConnectionID", "CGSMainConnectionID"], as: MainConnectionIDFn.self),
                copyManagedDisplaySpaces: resolve(skyLight, ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"], as: CopyManagedDisplaySpacesFn.self),
                copySpacesForWindows: resolve(skyLight, ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"], as: CopySpacesForWindowsFn.self),
                getActiveSpace: resolve(skyLight, ["SLSGetActiveSpace", "CGSGetActiveSpace"], as: GetActiveSpaceFn.self),
                getProcessForPID: resolve(appServices, ["GetProcessForPID"], as: GetProcessForPIDFn.self),
                setFrontProcessWithOptions: resolve(skyLight, ["_SLPSSetFrontProcessWithOptions"], as: SetFrontProcessWithOptionsFn.self),
                postEventRecordTo: resolve(skyLight, ["SLPSPostEventRecordTo"], as: PostEventRecordToFn.self),
                findWindowAndOwner: resolve(skyLight, ["SLSFindWindowAndOwner", "CGSFindWindowAndOwner"], as: FindWindowAndOwnerFn.self),
                getWindowOwner: resolve(skyLight, ["SLSGetWindowOwner", "CGSGetWindowOwner"], as: GetWindowOwnerFn.self),
                connectionGetPID: resolve(skyLight, ["SLSConnectionGetPID", "CGSConnectionGetPID"], as: ConnectionGetPIDFn.self),
                getWindowLevel: resolve(skyLight, ["SLSGetWindowLevel", "CGSGetWindowLevel"], as: GetWindowLevelFn.self)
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
        // 不能把无法识别的窗口当作当前桌面的可操作目标。
        guard let wid = windowID else { return false }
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
    /// 1. 优先实时 Space 归属，用户可能已手动移动并重新最小化窗口；
    /// 2. 第三方应用丢失 Space 标签时，才回退到本地记录；
    /// 3. 两者均缺失时：若目标应用在其他桌面存在窗口则保守排除（绝不跨桌面乱跳），否则允许还原（单桌面手动最小化兜底）。
    public static func isMinimizedWindowOnActiveSpaces(
        windowSpaces: Set<UInt64>,
        activeSpaces: Set<UInt64>,
        recordedSpace: UInt64?,
        hasWindowOnOtherSpace: Bool
    ) -> Bool {
        guard !activeSpaces.isEmpty else { return false }
        if !windowSpaces.isEmpty {
            return !windowSpaces.isDisjoint(with: activeSpaces)
        }
        if let recorded = recordedSpace {
            return activeSpaces.contains(recorded)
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

    func ownerPID(of window: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(window, &pid) == .success && pid > 0 ? pid : nil
    }

    /// 只订阅本批目标窗的还原和销毁。按观察者查找回调，避免在窗口关闭后解引用过期的 refcon。
    private final class ManagedObservation {
        private static let lock = NSLock()
        private static var callbacks: [ObjectIdentifier: (AXUIElement) -> Void] = [:]
        let observer: AXObserver

        init(observer: AXObserver, handler: @escaping (AXUIElement) -> Void) {
            self.observer = observer
            Self.lock.lock()
            Self.callbacks[ObjectIdentifier(observer)] = handler
            Self.lock.unlock()
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }

        static func deliver(_ observer: AXObserver, window: AXUIElement) {
            lock.lock()
            let handler = callbacks[ObjectIdentifier(observer)]
            lock.unlock()
            handler?(window)
        }

        deinit {
            Self.lock.lock()
            Self.callbacks.removeValue(forKey: ObjectIdentifier(observer))
            Self.lock.unlock()
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    func observeManagedWindows(
        pid: pid_t, windows: [AXUIElement], shouldContinue: () -> Bool,
        handler: @escaping (AXUIElement) -> Void
    ) -> AnyObject? {
        var token: AXObserver?
        guard AXObserverCreate(pid, { observer, window, _, _ in
            ManagedObservation.deliver(observer, window: window)
        }, &token) == .success, let observer = token else { return nil }

        var installed = false
        for window in windows {
            guard shouldContinue() else { break }
            for name in [kAXWindowDeminiaturizedNotification, kAXUIElementDestroyedNotification] {
                let result = AXObserverAddNotification(observer, window, name as CFString, nil)
                if result == .success { installed = true }
                if result == .cannotComplete || result == .apiDisabled { return nil }
            }
        }
        return installed ? ManagedObservation(observer: observer, handler: handler) : nil
    }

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
        return activeSpaceIDs().min()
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
              ) as? [NSDictionary] else {
            return []
        }

        var ids = Set<CGWindowID>()
        for info in infoList {
            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            if layer < 0 { break }
            guard layer == 0,
                  let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                  ownerPID == pid else {
                continue
            }
            let isOnscreen = (info.object(forKey: kCGWindowIsOnscreen) as? Bool) ?? true
            guard isOnscreen else { continue }
            if let wid = info.object(forKey: kCGWindowNumber) as? UInt32, wid != 0 {
                ids.insert(wid)
            }
        }
        return ids
    }

    /// 一次枚举收集目标进程的全部普通窗口。保留系统字典，只按需读取属性。
    func allLayerZeroWindowIDs(
        for pid: pid_t, fallback: Set<CGWindowID>,
        inspect: (CGWindowID, NSDictionary) -> Void = { _, _ in }
    ) -> Set<CGWindowID> {
        guard pid > 0,
              let allList = CGWindowListCopyWindowInfo(
                  [.optionAll, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [NSDictionary] else { return fallback }

        var ids = Set<CGWindowID>()
        for info in allList {
            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            guard layer == 0,
                  let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                  ownerPID == pid,
                  let wid = info.object(forKey: kCGWindowNumber) as? UInt32,
                  wid != 0 else { continue }
            ids.insert(wid)
            inspect(wid, info)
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
        var hasOffScreenOnActive = false
        var hasOnOther = false
        let allLayerZero = allLayerZeroWindowIDs(for: pid, fallback: onScreenIDs) { wid, info in
            // 两类窗口都已命中时仍要收集后续编号，避免误清理最小化记录。
            guard !activeSpaces.isEmpty, !(hasOffScreenOnActive && hasOnOther),
                  !onScreenIDs.contains(wid),
                  let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= Self.minimumWindowDimension,
                  bounds.height >= Self.minimumWindowDimension else { return }
            let winSpaces = spaces(for: wid)
            guard !winSpaces.isEmpty else { return }
            if winSpaces.isDisjoint(with: activeSpaces) {
                hasOnOther = true
            } else {
                hasOffScreenOnActive = true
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

    // MARK: - WindowServer 极速点命中与窗口归属查询（调度中心 / 应用程序窗口）

    /// 查询屏幕坐标下最顶层窗口的编号、归属进程与层级（约 25µs，零 AX IPC）
    public func hitTestWindow(at point: CGPoint) -> WindowHitInfo? {
        guard let mainConn = symbols.mainConnectionID,
              let findWin = symbols.findWindowAndOwner,
              let connGetPID = symbols.connectionGetPID else {
            return nil
        }
        let cid = mainConn()
        var screenPt = point
        var windowPt = CGPoint.zero
        var wid: CGWindowID = 0
        var ownerCID: Int32 = 0
        guard findWin(cid, 0, 1, 0, &screenPt, &windowPt, &wid, &ownerCID) == .success, wid != 0 else {
            return nil
        }
        var pid: pid_t = 0
        guard connGetPID(ownerCID, &pid) == .success, pid > 0 else {
            return nil
        }
        var level: Int32 = 0
        if let getLevel = symbols.getWindowLevel {
            _ = getLevel(cid, wid, &level)
        }
        return WindowHitInfo(windowID: wid, ownerPID: pid, level: level)
    }

    /// 根据 CGWindowID 解析所属进程 PID（优先 20µs SkyLight 直查，不可用时回退 CGWindowList）
    public func ownerPID(forWindowID windowID: CGWindowID) -> pid_t? {
        guard windowID != 0 else { return nil }
        if let mainConn = symbols.mainConnectionID,
           let getOwner = symbols.getWindowOwner,
           let connGetPID = symbols.connectionGetPID {
            let cid = mainConn()
            var ownerCID: Int32 = 0
            if getOwner(cid, windowID, &ownerCID) == .success {
                var pid: pid_t = 0
                if connGetPID(ownerCID, &pid) == .success, pid > 0 {
                    return pid
                }
            }
        }
        if let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [NSDictionary],
           let first = list.first,
           let pid = first.object(forKey: kCGWindowOwnerPID) as? pid_t,
           pid > 0 {
            return pid
        }
        return nil
    }

    /// 跨桌面 / 桌面切换过渡期窗口解析：
    /// 当 macOS `kAXWindowsAttribute` 尚未把刚切换桌面的窗口暴露出来（返回空数组）时，
    /// 直接通过 `_AXUIElementCreateWithRemoteToken` 按 `(pid, windowID)` 定位目标窗口的 `AXUIElement`（约 1–25ms）。
    public func findWindowViaRemoteToken(
        pid: pid_t,
        windowID targetWID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> AXUIElement? {
        guard pid > 0, targetWID != 0,
              let createWithToken = symbols.axCreateWithRemoteToken,
              let getWindow = symbols.axGetWindow else {
            return nil
        }

        // 20 字节 Cocoa AX Remote Token: [pid: Int32, 0: Int32, "coco" (0x636f636f): Int32, elementID: UInt64]
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { buf in
            buf.storeBytes(of: pid, toByteOffset: 0, as: Int32.self)
            buf.storeBytes(of: Int32(0), toByteOffset: 4, as: Int32.self)
            buf.storeBytes(of: Int32(0x636f636f), toByteOffset: 8, as: Int32.self)
        }

        let deadline = DispatchTime.now() + 0.12
        for elementID in UInt64(0)..<UInt64(2500) {
            if (elementID & 31) == 0 {
                guard shouldContinue(), .now() < deadline else { return nil }
            }
            token.withUnsafeMutableBytes { buf in
                buf.storeBytes(of: elementID, toByteOffset: 12, as: UInt64.self)
            }
            guard let el = createWithToken(token as CFData)?.takeRetainedValue() else { continue }
            var wid: CGWindowID = 0
            guard getWindow(el, &wid) == .success, wid == targetWID else { continue }

            AXUIElementSetMessagingTimeout(el, 0.15)
            // 命中的可能是 AXWindow 本身，也可能是窗口内的子元素（如 AXGroup）；若为子元素则取其 AXWindow
            var closeBtnRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
               closeBtnRef != nil {
                return el
            }
            var winRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &winRef) == .success,
               let candidateRef = winRef,
               CFGetTypeID(candidateRef) == AXUIElementGetTypeID() {
                let candidate = candidateRef as! AXUIElement
                var candidateWID: CGWindowID = 0
                if getWindow(candidate, &candidateWID) == .success, candidateWID == targetWID {
                    return candidate
                }
            }
        }
        return nil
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
