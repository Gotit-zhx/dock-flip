import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

internal extension AXError {
    @inline(__always)
    var isTransient: Bool {
        self == .cannotComplete || self == .invalidUIElement || self == .apiDisabled
    }
}

/// Immutable Sendable box for opaque thread-safe `AXUIElement` references across lock/concurrency boundaries.
package struct SendableAXElement: @unchecked Sendable {
    package let element: AXUIElement

    package init(_ element: AXUIElement) {
        self.element = element
    }
}

/// Immutable pre-allocated `CFArray` wrapper for zero-allocation AX batch attribute queries.
package struct StaticAXAttributeList: @unchecked Sendable {
    package let rawValue: CFArray
    package let count: Int

    package init(_ attributes: [String]) {
        self.rawValue = attributes.map { $0 as CFString } as CFArray
        self.count = attributes.count
    }
}

/// Typed safe conversions and batch-read helpers for Accessibility CoreFoundation types (zero `as!` casts).
package enum AXElementBridge {
    @inline(__always)
    package static func asElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return Unmanaged<AXUIElement>.fromOpaque(Unmanaged.passUnretained(value).toOpaque()).takeUnretainedValue()
    }

    @inline(__always)
    package static func asValue(_ value: AnyObject?) -> AXValue? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return Unmanaged<AXValue>.fromOpaque(Unmanaged.passUnretained(value).toOpaque()).takeUnretainedValue()
    }

    package static func decodeFrame(posRef: AnyObject?, sizeRef: AnyObject?) -> CGRect? {
        guard let posValue = asValue(posRef),
            let sizeValue = asValue(sizeRef)
        else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue, .cgPoint, &origin),
            AXValueGetValue(sizeValue, .cgSize, &size),
            size.width > 0, size.height > 0
        else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    package static func extractURL(from raw: Any) -> URL? {
        if let url = raw as? URL {
            return url
        }
        if let str = raw as? String {
            return str.hasPrefix("/") ? URL(fileURLWithPath: str, isDirectory: true) : URL(string: str)
        }
        return nil
    }

    /// Unified batch-attribute query with single-attribute fallback when batch copy is unsupported.
    package enum BatchReadOutcome {
        case batch([Any])
        case fallbackRequired
        case transientError
    }

    package static func copyMultipleAttributes(
        _ element: AXUIElement,
        attributes: CFArray,
        expectedCount: Int,
        port: AXSystemPort
    ) -> BatchReadOutcome {
        let (err, valuesRef) = port.copyMultipleAttributeValues(element, attributes: attributes)
        if err == .success,
            let values = valuesRef as? [Any],
            values.count == expectedCount
        {
            return .batch(values)
        }
        if err.isTransient {
            return .transientError
        }
        return .fallbackRequired
    }

    /// Sets AX messaging timeout and returns whether the call succeeded.
    @discardableResult
    package static func setTimeout(_ element: AXUIElement, seconds: Float, port: AXSystemPort) -> Bool {
        port.setMessagingTimeout(element, seconds: seconds) == .success
    }
}

/// Injectable Accessibility and WindowServer boundary for unit testing without source patching.
package protocol AXSystemPort: AnyObject, Sendable {
    func copyElementAtPosition(_ application: AXUIElement, x: Float, y: Float) -> (AXError, AXUIElement?)
    func copyAttributeValue(_ element: AXUIElement, attribute: CFString) -> (AXError, CFTypeRef?)
    func copyMultipleAttributeValues(_ element: AXUIElement, attributes: CFArray) -> (AXError, CFArray?)
    func copyActionNames(_ element: AXUIElement) -> (AXError, [String]?)
    func setAttributeValue(_ element: AXUIElement, attribute: CFString, value: CFTypeRef) -> AXError
    func performAction(_ element: AXUIElement, action: CFString) -> AXError
    @discardableResult
    func setMessagingTimeout(_ element: AXUIElement, seconds: Float) -> AXError
    func copyWindowList(options: CGWindowListOption, relativeToWindow: CGWindowID) -> [NSDictionary]?
}

package extension AXSystemPort {
    func copyActionNames(_ element: AXUIElement) -> (AXError, [String]?) {
        (.actionUnsupported, nil)
    }
}

package final class SystemAXPort: AXSystemPort {
    package static let shared = SystemAXPort()

    package init() {}

    package func copyElementAtPosition(_ application: AXUIElement, x: Float, y: Float) -> (AXError, AXUIElement?) {
        var element: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(application, x, y, &element)
        return (err, element)
    }

    package func copyAttributeValue(_ element: AXUIElement, attribute: CFString) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        return (err, value)
    }

    package func copyMultipleAttributeValues(_ element: AXUIElement, attributes: CFArray) -> (AXError, CFArray?) {
        var values: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values)
        return (err, values)
    }

    package func copyActionNames(_ element: AXUIElement) -> (AXError, [String]?) {
        var names: CFArray?
        let err = AXUIElementCopyActionNames(element, &names)
        return (err, names as? [String])
    }

    package func setAttributeValue(_ element: AXUIElement, attribute: CFString, value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(element, attribute, value)
    }

    package func performAction(_ element: AXUIElement, action: CFString) -> AXError {
        AXUIElementPerformAction(element, action)
    }

    @discardableResult
    package func setMessagingTimeout(_ element: AXUIElement, seconds: Float) -> AXError {
        AXUIElementSetMessagingTimeout(element, seconds)
    }

    package func copyWindowList(options: CGWindowListOption, relativeToWindow: CGWindowID) -> [NSDictionary]? {
        CGWindowListCopyWindowInfo(options, relativeToWindow) as? [NSDictionary]
    }
}

/// Snapshot of a running application from `NSWorkspace` / `NSRunningApplication`.
package struct RunningAppDescriptor: Sendable, Equatable {
    package let processIdentifier: pid_t
    package let bundleURL: URL?
    package let bundleIdentifier: String?
    package let isHidden: Bool
    package let isTerminated: Bool
    package let isProhibited: Bool

    package init(
        processIdentifier: pid_t,
        bundleURL: URL?,
        bundleIdentifier: String? = nil,
        isHidden: Bool = false,
        isTerminated: Bool = false,
        isProhibited: Bool = false
    ) {
        self.processIdentifier = processIdentifier
        self.bundleURL = bundleURL
        self.bundleIdentifier = bundleIdentifier
        self.isHidden = isHidden
        self.isTerminated = isTerminated
        self.isProhibited = isProhibited
    }

    package init(_ app: NSRunningApplication) {
        self.processIdentifier = app.processIdentifier
        self.bundleURL = app.bundleURL
        self.bundleIdentifier = app.bundleIdentifier
        self.isHidden = app.isHidden
        self.isTerminated = app.isTerminated
        self.isProhibited = app.activationPolicy == .prohibited
    }
}

/// Injectable running-application and workspace query boundary.
package protocol WorkspacePort: AnyObject, Sendable {
    func frontmostApplication() -> RunningAppDescriptor?
    func runningApplication(pid: pid_t) -> RunningAppDescriptor?
    func runningApplications() -> [RunningAppDescriptor]
    func runningApplications(withBundleIdentifier bundleID: String) -> [RunningAppDescriptor]
    @discardableResult
    func hideApplication(pid: pid_t) -> Bool
}

package final class SystemWorkspacePort: WorkspacePort {
    package static let shared = SystemWorkspacePort()

    package init() {}

    package func frontmostApplication() -> RunningAppDescriptor? {
        NSWorkspace.shared.frontmostApplication.map(RunningAppDescriptor.init)
    }

    package func runningApplication(pid: pid_t) -> RunningAppDescriptor? {
        NSRunningApplication(processIdentifier: pid).map(RunningAppDescriptor.init)
    }

    package func runningApplications() -> [RunningAppDescriptor] {
        NSWorkspace.shared.runningApplications.map(RunningAppDescriptor.init)
    }

    package func runningApplications(withBundleIdentifier bundleID: String) -> [RunningAppDescriptor] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(RunningAppDescriptor.init)
    }

    @discardableResult
    package func hideApplication(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.hide() ?? false
    }
}

internal enum AXHitTestResult {
    case hit(AXUIElement)
    case miss
    case unavailable
}

/// 统一 AX 位置命中检测、过期缓存单次重试与瞬态错误失效（非逃逸闭包，零堆分配、零额外 IPC）
internal enum AXHitTest {
    @inline(__always)
    static func element(
        at point: CGPoint,
        before lastStart: DispatchTime,
        resolve: () -> (element: AXUIElement, fromCache: Bool)?,
        invalidate: () -> Void,
        copyAtPosition: (AXUIElement, Float, Float) -> (AXError, AXUIElement?)
    ) -> AXHitTestResult {
        guard let resolved = resolve(), .now() < lastStart else {
            return .unavailable
        }

        let x = Float(point.x)
        let y = Float(point.y)
        var (err, hitElement) = copyAtPosition(resolved.element, x, y)

        // 仅缓存句柄明确失效时重试一次；系统无响应时立即返回，不阻塞鼠标回调。
        if err == .invalidUIElement && resolved.fromCache {
            invalidate()
            guard .now() < lastStart, let fresh = resolve(), .now() < lastStart else {
                return .unavailable
            }
            (err, hitElement) = copyAtPosition(fresh.element, x, y)
        }

        if err.isTransient {
            invalidate()
            return .unavailable
        }
        guard err == .success, let element = hitElement else {
            return .miss
        }
        return .hit(element)
    }
}

/// Shared PID-to-`AXUIElement` host cache (eliminating duplication between Dock and Exposé inspectors).
package final class AXHostProcessCache: Sendable {
    private struct Entry: @unchecked Sendable {
        var pid: pid_t = 0
        var element: AXUIElement?
    }

    private let bundleIdentifier: String
    private let timeout: Float
    private let workspacePort: WorkspacePort
    private let axPort: AXSystemPort
    private let storage = OSAllocatedUnfairLock(initialState: Entry())

    package init(
        bundleIdentifier: String,
        timeout: Float,
        workspacePort: WorkspacePort = SystemWorkspacePort.shared,
        axPort: AXSystemPort = SystemAXPort.shared
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.timeout = timeout
        self.workspacePort = workspacePort
        self.axPort = axPort
    }

    package var cachedPID: pid_t {
        storage.withLock(\.pid)
    }

    package func currentPID() -> pid_t {
        let cached = storage.withLock { $0 }
        if cached.pid > 0, kill(cached.pid, 0) == 0 {
            return cached.pid
        }
        guard
            let app = workspacePort.runningApplications(withBundleIdentifier: bundleIdentifier)
                .first(where: { !$0.isTerminated })
        else {
            invalidate()
            return 0
        }
        let pid = app.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        _ = axPort.setMessagingTimeout(element, seconds: timeout)
        let entry = Entry(pid: pid, element: element)
        let previous = storage.withLock { state -> Entry in
            let old = state
            state = entry
            return old
        }
        _ = previous
        return pid
    }

    package func resolveAXElement() -> (element: AXUIElement, fromCache: Bool)? {
        let cached = storage.withLock { $0 }
        if cached.pid > 0, let element = cached.element, kill(cached.pid, 0) == 0 {
            return (element, true)
        }

        guard
            let app = workspacePort.runningApplications(withBundleIdentifier: bundleIdentifier)
                .first(where: { !$0.isTerminated })
        else {
            invalidate()
            return nil
        }

        let newPID = app.processIdentifier
        let newElement = AXUIElementCreateApplication(newPID)
        guard AXElementBridge.setTimeout(newElement, seconds: timeout, port: axPort) else {
            return nil
        }

        let entry = Entry(pid: newPID, element: newElement)
        let previous = storage.withLock { state -> Entry in
            let old = state
            state = entry
            return old
        }
        _ = previous
        return (newElement, false)
    }

    package func invalidate() {
        let removed = storage.withLock { state -> Entry in
            let old = state
            state = Entry()
            return old
        }
        _ = removed
    }
}
