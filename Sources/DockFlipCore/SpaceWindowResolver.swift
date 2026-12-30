import ApplicationServices
import CoreGraphics
import Foundation
import os

/// 进程窗口在 WindowServer 层的当前桌面与跨桌面快照（纯 WindowServer 查询，零第三方 AX IPC）
public struct WindowServerSpaceScan: Equatable, Sendable {
    /// Active Space IDs across all connected displays.
    public let activeSpaceIDs: Set<UInt64>
    /// Layer-0 window IDs for the target PID currently visible on screen.
    public let onScreenWindowIDs: Set<CGWindowID>
    /// All layer-0 window IDs belonging to the target PID across Spaces.
    public let allLayerZeroWindowIDs: Set<CGWindowID>
    /// Whether an off-screen (typically minimized) window exists on an active Space.
    public let hasOffScreenWindowOnActiveSpace: Bool
    /// Whether any window exists on a non-active Space.
    public let hasWindowOnOtherSpace: Bool

    /// Creates a WindowServer Space snapshot.
    public init(
        activeSpaceIDs: Set<UInt64>,
        onScreenWindowIDs: Set<CGWindowID>,
        allLayerZeroWindowIDs: Set<CGWindowID>,
        hasOffScreenWindowOnActiveSpace: Bool,
        hasWindowOnOtherSpace: Bool
    ) {
        self.activeSpaceIDs = activeSpaceIDs
        self.onScreenWindowIDs = onScreenWindowIDs
        self.allLayerZeroWindowIDs = allLayerZeroWindowIDs
        self.hasOffScreenWindowOnActiveSpace = hasOffScreenWindowOnActiveSpace
        self.hasWindowOnOtherSpace = hasWindowOnOtherSpace
    }
}

/// WindowServer 单点命中窗口信息（用于 25µs 级快速判定是否处于调度中心/应用程序窗口覆盖层）
public struct WindowHitInfo: Equatable, Sendable {
    /// Hit WindowServer window ID.
    public let windowID: CGWindowID
    /// Process identifier owning the hit window.
    public let ownerPID: pid_t
    /// WindowServer layer level of the hit window.
    public let level: Int32

    /// Creates a single-point WindowServer hit descriptor.
    public init(windowID: CGWindowID, ownerPID: pid_t, level: Int32) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.level = level
    }
}

/// Injectable Space / WindowServer query boundary for tests and modular window controllers.
package protocol SpaceWindowResolving: AnyObject, Sendable {
    func ownerPID(of window: AXUIElement) -> pid_t?
    func observeManagedWindows(
        pid: pid_t,
        windows: [AXUIElement],
        shouldContinue: () -> Bool,
        handler: @escaping @Sendable (AXUIElement) -> Void
    ) -> AnyObject?
    func activeSpaceIDs() -> Set<UInt64>
    func primaryActiveSpaceID() -> UInt64?
    func windowID(for axWindow: AXUIElement) -> CGWindowID?
    func spaces(for windowID: CGWindowID) -> Set<UInt64>
    func onScreenWindowIDs(for pid: pid_t) -> Set<CGWindowID>
    func allLayerZeroWindowIDs(
        for pid: pid_t,
        fallback: Set<CGWindowID>,
        inspect: (CGWindowID, NSDictionary) -> Void
    ) -> Set<CGWindowID>
    func scanWindowServerSpaces(for pid: pid_t, precomputedOnScreenIDs: Set<CGWindowID>?) -> WindowServerSpaceScan
    func hitTestWindow(at point: CGPoint) -> WindowHitInfo?
    func hitTestWindow(at point: CGPoint, below belowWindowID: CGWindowID) -> WindowHitInfo?
    func ownerPID(forWindowID windowID: CGWindowID) -> pid_t?
    func findWindowViaRemoteToken(
        pid: pid_t,
        windowID targetWID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> AXUIElement?
    @discardableResult
    func focusWindowOnCurrentSpace(
        pid: pid_t,
        window: AXUIElement,
        windowID: CGWindowID?,
        raiseWindow: Bool
    ) -> Bool
}

package extension SpaceWindowResolving {
    func allLayerZeroWindowIDs(for pid: pid_t, fallback: Set<CGWindowID>) -> Set<CGWindowID> {
        allLayerZeroWindowIDs(for: pid, fallback: fallback) { _, _ in }
    }

    func scanWindowServerSpaces(for pid: pid_t) -> WindowServerSpaceScan {
        scanWindowServerSpaces(for: pid, precomputedOnScreenIDs: nil)
    }

    func hitTestWindow(at point: CGPoint, below belowWindowID: CGWindowID) -> WindowHitInfo? {
        belowWindowID == kCGNullWindowID ? hitTestWindow(at: point) : nil
    }
}

/// macOS 桌面（Space）与窗口归属解析器（动态解析 SkyLight / ApplicationServices 符号，零强链接、零泄漏）
public final class SpaceWindowResolver: SpaceWindowResolving, @unchecked Sendable {
    /// Shared singleton Space/WindowServer resolver.
    public static let shared = SpaceWindowResolver()

    /// kCGSAllSpacesMask (current | other | all = 0x7)，同时覆盖正常窗口与最小化窗口所属 Space
    private static let allSpacesMask: Int32 = 0x7
    /// kCPSUserGenerated：仅聚焦指定窗口对应进程，避免触发 macOS 全局跨桌面 auto-swoosh
    private static let cpsUserGeneratedMode: UInt32 = 0x200

    private let symbols: SkyLightBridge
    private let axPort: AXSystemPort

    /// Creates a production Space resolver backed by the shared SkyLight bridge.
    public init() {
        self.symbols = SkyLightBridge.shared
        self.axPort = SystemAXPort.shared
    }

    package init(symbols: SkyLightBridge = .shared, axPort: AXSystemPort = SystemAXPort.shared) {
        self.symbols = symbols
        self.axPort = axPort
    }

    // MARK: - 纯逻辑判定（供单元测试直接覆盖）

    static func hasVisibleWindowBounds(_ info: NSDictionary) -> Bool {
        let alpha = (info.object(forKey: kCGWindowAlpha) as? Double) ?? 1.0
        guard alpha > 0.01,
            let raw = info.object(forKey: kCGWindowBounds) as? NSDictionary,
            let bounds = CGRect(dictionaryRepresentation: raw)
        else { return false }
        let minimum = DockFlipConstants.minimumWindowDimension
        return bounds.width >= minimum && bounds.height >= minimum
    }

    /// 纯逻辑判定：一个可见（未最小化）窗口是否属于当前活跃桌面集合
    public static func isVisibleWindowOnActiveSpaces(
        windowID: CGWindowID?,
        onScreenWindowIDs: Set<CGWindowID>,
        windowSpaces: Set<UInt64>,
        activeSpaces: Set<UInt64>
    ) -> Bool {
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

    /// 纯逻辑判定（优先级 4）：选择应跳去并整组还原的「最近最小化（MRU）」目标桌面 ID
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
            lastMinimizedTimestampBySpace[firstKnown] == nil
        {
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

    package func ownerPID(of window: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(window, &pid) == .success && pid > 0 ? pid : nil
    }

    /// 只订阅本批目标窗的还原和销毁。按观察者查找回调，避免在窗口关闭后解引用过期的 refcon。
    private final class ManagedObservation: @unchecked Sendable {
        private static let callbacks = OSAllocatedUnfairLock(
            initialState: [ObjectIdentifier: @Sendable (AXUIElement) -> Void]()
        )
        let observer: AXObserver

        init(observer: AXObserver, handler: @escaping @Sendable (AXUIElement) -> Void) {
            self.observer = observer
            let key = ObjectIdentifier(observer)
            Self.callbacks.withLock { $0[key] = handler }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }

        static func deliver(_ observer: AXObserver, window: AXUIElement) {
            let key = ObjectIdentifier(observer)
            let handler = callbacks.withLock { $0[key] }
            handler?(window)
        }

        deinit {
            let key = ObjectIdentifier(observer)
            let removed = Self.callbacks.withLock { $0.removeValue(forKey: key) }
            withExtendedLifetime(removed) {}
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    package func observeManagedWindows(
        pid: pid_t,
        windows: [AXUIElement],
        shouldContinue: () -> Bool,
        handler: @escaping @Sendable (AXUIElement) -> Void
    ) -> AnyObject? {
        var token: AXObserver?
        guard
            AXObserverCreate(
                pid,
                { observer, window, _, _ in
                    ManagedObservation.deliver(observer, window: window)
                }, &token) == .success, let observer = token
        else { return nil }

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

    /// 获取所有显示器当前活跃的 Space ID 集合
    public func activeSpaceIDs() -> Set<UInt64> {
        guard let mainConn = symbols.mainConnectionID else { return [] }
        let cid = mainConn()
        var result = Set<UInt64>()

        if let copyDisplaySpaces = symbols.copyManagedDisplaySpaces,
            let unmanagedArray = copyDisplaySpaces(cid),
            let displays = unmanagedArray.takeRetainedValue() as? [[String: Any]]
        {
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

    /// 获取当前主活跃 Space ID
    public func primaryActiveSpaceID() -> UInt64? {
        if let mainConn = symbols.mainConnectionID,
            let getActive = symbols.getActiveSpace
        {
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

    /// 查询单个 CGWindowID 所属的全部 Space ID
    public func spaces(for windowID: CGWindowID) -> Set<UInt64> {
        guard windowID != 0,
            let mainConn = symbols.mainConnectionID,
            let copySpaces = symbols.copySpacesForWindows
        else {
            return []
        }
        let cid = mainConn()
        let windowArray = [NSNumber(value: windowID)] as CFArray
        guard let unmanaged = copySpaces(cid, Self.allSpacesMask, windowArray),
            let rawSpaces = unmanaged.takeRetainedValue() as? [NSNumber]
        else {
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

    /// 获取目标进程在当前活跃桌面上的所有屏幕可见 layer==0 窗口 CGWindowID 集合
    public func onScreenWindowIDs(for pid: pid_t) -> Set<CGWindowID> {
        guard pid > 0,
            let infoList = axPort.copyWindowList(
                options: [.optionOnScreenOnly, .excludeDesktopElements],
                relativeToWindow: kCGNullWindowID
            )
        else {
            return []
        }

        var ids = Set<CGWindowID>()
        for info in infoList {
            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            if layer < 0 { break }
            guard layer == 0,
                let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                ownerPID == pid
            else {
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
    package func allLayerZeroWindowIDs(
        for pid: pid_t,
        fallback: Set<CGWindowID>,
        inspect: (CGWindowID, NSDictionary) -> Void = { _, _ in }
    ) -> Set<CGWindowID> {
        guard pid > 0,
            let allList = axPort.copyWindowList(
                options: [.optionAll, .excludeDesktopElements],
                relativeToWindow: kCGNullWindowID
            )
        else { return fallback }

        var ids = Set<CGWindowID>()
        for info in allList {
            let layer = (info.object(forKey: kCGWindowLayer) as? Int) ?? 0
            guard layer == 0,
                let ownerPID = info.object(forKey: kCGWindowOwnerPID) as? pid_t,
                ownerPID == pid,
                let wid = info.object(forKey: kCGWindowNumber) as? UInt32,
                wid != 0
            else { continue }
            ids.insert(wid)
            inspect(wid, info)
        }
        return ids
    }

    /// 针对目标进程执行一次纯 WindowServer 跨桌面快照扫描
    public func scanWindowServerSpaces(
        for pid: pid_t,
        precomputedOnScreenIDs: Set<CGWindowID>? = nil
    ) -> WindowServerSpaceScan {
        let activeSpaces = activeSpaceIDs()
        let onScreenIDs = precomputedOnScreenIDs ?? onScreenWindowIDs(for: pid)
        var hasOffScreenOnActive = false
        var hasOnOther = false
        let minDim = DockFlipConstants.minimumWindowDimension
        let allLayerZero = allLayerZeroWindowIDs(for: pid, fallback: onScreenIDs) { wid, info in
            guard !activeSpaces.isEmpty, !(hasOffScreenOnActive && hasOnOther),
                !onScreenIDs.contains(wid),
                let boundsDict = info.object(forKey: kCGWindowBounds) as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDict),
                bounds.width >= minDim,
                bounds.height >= minDim
            else { return }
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

    // MARK: - WindowServer 极速点命中与窗口归属查询

    /// 查询屏幕坐标下最顶层窗口的编号、归属进程与层级
    public func hitTestWindow(at point: CGPoint) -> WindowHitInfo? {
        hitTestWindow(at: point, below: kCGNullWindowID)
    }

    /// 查询屏幕坐标下位于 `belowWindowID` 之下最顶层窗口的编号、归属进程与层级（0 表示从最顶层开始）
    package func hitTestWindow(at point: CGPoint, below belowWindowID: CGWindowID) -> WindowHitInfo? {
        guard let mainConn = symbols.mainConnectionID,
            let findWin = symbols.findWindowAndOwner,
            let connGetPID = symbols.connectionGetPID,
            let getLevel = symbols.getWindowLevel
        else {
            return nil
        }
        let cid = mainConn()
        var screenPt = point
        var windowPt = CGPoint.zero
        var wid: CGWindowID = 0
        var ownerCID: Int32 = 0
        let filterWindow: Int32 = belowWindowID == kCGNullWindowID ? 0 : Int32(bitPattern: belowWindowID)
        let listOption: Int32 = belowWindowID == kCGNullWindowID ? 1 : -1
        guard findWin(cid, filterWindow, listOption, 0, &screenPt, &windowPt, &wid, &ownerCID) == .success,
            wid != 0,
            wid != belowWindowID
        else {
            return nil
        }
        var pid: pid_t = 0
        guard connGetPID(ownerCID, &pid) == .success, pid > 0 else {
            return nil
        }
        var level: Int32 = 0
        guard getLevel(cid, wid, &level) == .success else {
            return nil
        }
        return WindowHitInfo(windowID: wid, ownerPID: pid, level: level)
    }

    /// 根据 CGWindowID 解析所属进程 PID
    public func ownerPID(forWindowID windowID: CGWindowID) -> pid_t? {
        guard windowID != 0 else { return nil }
        if let mainConn = symbols.mainConnectionID,
            let getOwner = symbols.getWindowOwner,
            let connGetPID = symbols.connectionGetPID
        {
            let cid = mainConn()
            var ownerCID: Int32 = 0
            if getOwner(cid, windowID, &ownerCID) == .success {
                var pid: pid_t = 0
                if connGetPID(ownerCID, &pid) == .success, pid > 0 {
                    return pid
                }
            }
        }
        if let list = axPort.copyWindowList(options: [.optionIncludingWindow], relativeToWindow: windowID),
            let first = list.first,
            let pid = first.object(forKey: kCGWindowOwnerPID) as? pid_t,
            pid > 0
        {
            return pid
        }
        return nil
    }

    /// 跨桌面 / 桌面切换过渡期窗口解析
    public func findWindowViaRemoteToken(
        pid: pid_t,
        windowID targetWID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> AXUIElement? {
        guard pid > 0, targetWID != 0,
            let createWithToken = symbols.axCreateWithRemoteToken,
            let getWindow = symbols.axGetWindow
        else {
            return nil
        }

        // 20 字节 Cocoa AX Remote Token (little-endian): [pid: Int32, 0: Int32, "coco" (0x636f636f): Int32, elementID: UInt64]
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { buf in
            buf.storeBytes(of: pid.littleEndian, toByteOffset: 0, as: Int32.self)
            buf.storeBytes(of: Int32(0).littleEndian, toByteOffset: 4, as: Int32.self)
            buf.storeBytes(of: Int32(0x636f636f).littleEndian, toByteOffset: 8, as: Int32.self)
        }

        let deadline = DispatchTime.now() + 0.12
        for elementID in UInt64(0)..<UInt64(2500) {
            if (elementID & 31) == 0 {
                guard shouldContinue(), .now() < deadline else { return nil }
            }
            token.withUnsafeMutableBytes { buf in
                buf.storeBytes(of: elementID.littleEndian, toByteOffset: 12, as: UInt64.self)
            }
            guard let el = createWithToken(token as CFData)?.takeRetainedValue() else { continue }
            var wid: CGWindowID = 0
            guard getWindow(el, &wid) == .success, wid == targetWID else { continue }

            AXElementBridge.setTimeout(el, seconds: 0.15, port: axPort)
            let (closeErr, closeBtnRef) = axPort.copyAttributeValue(el, attribute: kAXCloseButtonAttribute as CFString)
            if closeErr == .success, closeBtnRef != nil {
                return el
            }
            let (winErr, winRef) = axPort.copyAttributeValue(el, attribute: kAXWindowAttribute as CFString)
            if winErr == .success,
                let candidate = AXElementBridge.asElement(winRef)
            {
                var candidateWID: CGWindowID = 0
                if getWindow(candidate, &candidateWID) == .success, candidateWID == targetWID {
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: - 仅聚焦当前桌面指定窗口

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
        let focusedViaSkyLight = focusViaSkyLight(pid: pid, windowID: resolvedWID)

        var raisedOK = false
        if raiseWindow {
            AXElementBridge.setTimeout(window, seconds: 0.25, port: axPort)
            let mainErr = axPort.setAttributeValue(
                window, attribute: kAXMainAttribute as CFString, value: kCFBooleanTrue)
            let raiseErr = axPort.performAction(window, action: kAXRaiseAction as CFString)
            raisedOK = (mainErr == .success || raiseErr == .success)
        }

        if focusedViaSkyLight {
            return true
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(axApp, seconds: 0.25, port: axPort)
        let frontErr = axPort.setAttributeValue(
            axApp, attribute: kAXFrontmostAttribute as CFString, value: kCFBooleanTrue)
        return frontErr == .success || raisedOK
    }

    private func focusViaSkyLight(pid: pid_t, windowID: CGWindowID?) -> Bool {
        guard let wid = windowID,
            wid != 0,
            let getPSN = symbols.getProcessForPID,
            let setFront = symbols.setFrontProcessWithOptions
        else {
            return false
        }
        var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: 0)
        guard getPSN(pid, &psn) == noErr,
            setFront(&psn, wid, Self.cpsUserGeneratedMode) == .success
        else {
            return false
        }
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
        return true
    }
}
