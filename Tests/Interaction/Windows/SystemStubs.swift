import ApplicationServices
import Foundation

let pid: pid_t = 999999
func handle(_ n: UInt32) -> AXUIElement { AXUIElementCreateApplication(Int32(n)) }
func id(_ el: AXUIElement) -> UInt32 {
    var n: pid_t = 0
    AXUIElementGetPid(el, &n)
    return UInt32(n)
}
struct State {
    var active: Set<UInt64> = [5]
    var windows: [UInt32] = [501, 502, 503, 801, 802]
    var axWindows: [UInt32]?
    var spaces: [UInt32: Set<UInt64>] = [501: [5], 502: [5], 503: [5], 801: [8], 802: [8]]
    var focused: UInt32 = 503
    var focusedSheet: UInt32?
    var owners: [UInt32: pid_t] = [:]
    var windowIDs: [UInt32: UInt32] = [:]
    var stillAnimating = Set<UInt32>()
    var animationFrames = [Set<UInt32>]()
    var animationPolls = 0
    var windowLists = 0
    var spaceScans = 0
    var interruptedEligibility: UInt32?
    var interruptedReads = 0
    var notificationsAvailable = true
    var observers: [UUID: (AXUIElement) -> Void] = [:]
    var terminated = false
    var missing = Set<UInt32>()
    var unavailableIDReads = [UInt32: Int]()
    var full = Set<UInt32>()
    var roles = [UInt32: String]()
    var modal = Set<UInt32>()
    var minimized = Set<UInt32>()
    var failures = [UInt32: AXError]()
    var appliedBeforeTimeout = Set<UInt32>()
    var messageTimeouts = [UInt32: Float]()
    var shortReads = [UInt32]()
    var animationReadbacks = [UInt32]()
    var failShortReads = false
    var calls: [String] = []
    var focus: [UInt32] = []
    var hidden = false
    var menuTimeout = false
    var eligibilityTimeout = Set<UInt32>()
    var minimizedReadTimeout = Set<UInt32>()
    var menuPressResult: AXError?
    var frontPID = pid
    var loseFocusWhenReading: String?
    var windowListTimeout = false
    var reads: [String] = []
    var batchUnsupported = false
}
var s = State()
class StubApp {
    let processIdentifier: pid_t
    var isTerminated: Bool { s.terminated }
    var isHidden: Bool { s.hidden }
    init?(processIdentifier: pid_t) { self.processIdentifier = processIdentifier }
    func hide() -> Bool {
        s.hidden = true
        return true
    }
}
class StubWorkspace {
    static let shared = StubWorkspace()
    var frontmostApplication: StubApp? { StubApp(processIdentifier: s.frontPID) }
}
func MockSetMessagingTimeout(_ element: AXUIElement, _ secs: Float) {
    s.messageTimeouts[id(element)] = secs
}
func MockPerformAction(_ element: AXUIElement, _ action: CFString) -> AXError {
    if id(element) == 904, let result = s.menuPressResult {
        s.calls.append("menu_press")
        return result
    }
    return .actionUnsupported
}
func MockCopyMultipleAttributeValues(
    _ element: AXUIElement, _ attrs: CFArray, _ options: AXCopyMultipleAttributeOptions, _ result: inout CFArray?
) -> AXError {
    let w = id(element)
    s.reads.append("batch")
    if s.batchUnsupported { return .attributeUnsupported }
    if w == s.interruptedEligibility, s.calls.count >= 2 {
        s.interruptedReads += 1
        if s.interruptedReads == 1 { return .cannotComplete }
    }
    if let timeout = s.messageTimeouts[w], timeout > 0, timeout <= 0.08 {
        s.shortReads.append(w)
        if s.failShortReads { return .cannotComplete }
    } else if let timeout = s.messageTimeouts[w], timeout > 0.08, timeout <= 0.35 {
        s.animationReadbacks.append(w)
    }
    if s.eligibilityTimeout.contains(w) { return .cannotComplete }
    result = [
        NSNumber(value: s.minimized.contains(w)), s.roles[w] ?? kAXWindowRole,
        NSNumber(value: s.full.contains(w)), NSNumber(value: s.modal.contains(w)),
    ] as CFArray
    return .success
}
func MockCopyAttributeValue(_ element: AXUIElement, _ name: CFString, _ result: inout CFTypeRef?) -> AXError {
    let w = id(element)
    s.reads.append(name as String)
    if name as String == s.loseFocusWhenReading { s.frontPID = pid - 1 }
    switch name as String {
    case kAXWindowsAttribute where s.windowListTimeout: return .cannotComplete
    case kAXMinimizedAttribute where s.minimizedReadTimeout.contains(w): return .cannotComplete
    case kAXWindowsAttribute: result = (s.axWindows ?? s.windows).map(handle) as CFArray
    case kAXMainWindowAttribute, kAXFocusedWindowAttribute: result = handle(s.focused)
    case kAXFocusedUIElementAttribute where s.focusedSheet != nil: result = handle(919)
    case kAXTopLevelUIElementAttribute where w == 919: result = s.focusedSheet.map(handle)
    case kAXMinimizedAttribute: result = NSNumber(value: s.minimized.contains(w))
    case kAXRoleAttribute: result = (s.roles[w] ?? kAXWindowRole) as CFString
    case kAXModalAttribute: result = NSNumber(value: s.modal.contains(w))
    case kAXMenuBarAttribute where s.menuTimeout:
        s.calls.append("menu_timeout")
        return .cannotComplete
    case kAXMenuBarAttribute where s.menuPressResult != nil: result = handle(901)
    case kAXChildrenAttribute where (901...903).contains(w): result = [handle(w + 1)] as CFArray
    case kAXMenuItemCmdCharAttribute where w == 904: result = "M" as CFString
    case kAXMenuItemCmdModifiersAttribute where w == 904: result = NSNumber(value: 0)
    case kAXEnabledAttribute where w == 904: result = NSNumber(value: true)
    default: return .attributeUnsupported
    }
    return .success
}
func MockSetAttributeValue(_ element: AXUIElement, _ name: CFString, _ value: CFTypeRef?) -> AXError {
    let w = id(element)
    guard name as String == kAXMinimizedAttribute else { return .attributeUnsupported }
    let minimize = (value as? NSNumber)?.boolValue ?? false
    if let error = s.failures[w] {
        if error == .cannotComplete, s.appliedBeforeTimeout.contains(w) {
            if minimize { s.minimized.insert(w) } else { s.minimized.remove(w) }
            s.calls.append("timeout(\(w))")
            return error
        }
        s.calls.append("failed(\(w))")
        return error
    }
    if minimize {
        s.minimized.insert(w)
        s.calls.append("min(\(w))")
    } else {
        s.minimized.remove(w)
        s.calls.append("res(\(w))")
    }
    return .success
}
