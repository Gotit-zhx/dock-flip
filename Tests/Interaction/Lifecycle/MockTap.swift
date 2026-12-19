import AppKit

// Local ports exercise real run-loop installation, pause and teardown without listening to input.
public enum MockTap {
    private static let lock = NSLock()
    private static var active: Set<mach_port_t> = []
    private static var authorized = true
    private static var enableAllowed = true
    private static var dragAllowed = true
    private static var attempts = 0
    static var refusedLayer: CGEventTapLocation?
    static var refusedDragLayer: CGEventTapLocation?


    public static var trusted: Bool {
        get { lock.withLock { authorized } }
        set { lock.withLock { authorized = newValue } }
    }
    public static var acceptsEnable: Bool {
        get { lock.withLock { enableAllowed } }
        set { lock.withLock { enableAllowed = newValue } }
    }
    public static var activationCount: Int { lock.withLock { attempts } }
    public static var acceptsDrag: Bool {
        get { lock.withLock { dragAllowed } }
        set { lock.withLock { dragAllowed = newValue } }
    }
    public static var activeCount: Int { lock.withLock { active.count } }

    static func tapCreate(
        tap: CGEventTapLocation, place: CGEventTapPlacement, options: CGEventTapOptions,
        eventsOfInterest: CGEventMask, callback: CGEventTapCallBack, userInfo: UnsafeMutableRawPointer?
    ) -> CFMachPort? {
        precondition(place == .headInsertEventTap && options == .defaultTap)
        let dragMask = CGEventMask(1) << CGEventType.leftMouseDragged.rawValue
        let clickMask = (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.leftMouseUp.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseUp.rawValue)
        precondition(eventsOfInterest == dragMask || eventsOfInterest == clickMask)
        if tap == refusedLayer { return nil }
        if eventsOfInterest == dragMask && (!acceptsDrag || tap == refusedDragLayer) { return nil }
        return CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)
    }

    static func tapEnable(tap: CFMachPort, enable: Bool) {
        lock.withLock {
            let port = CFMachPortGetPort(tap)
            if enable { attempts += 1 }
            if enable && enableAllowed && authorized {
                active.insert(port)
            } else {
                active.remove(port)
            }
        }
    }

    static func tapIsEnabled(tap: CFMachPort) -> Bool {
        lock.withLock { active.contains(CFMachPortGetPort(tap)) }
    }
}
