import Carbon.HIToolbox
import DockFlipCore

/// In-process substitutes. Never register a global shortcut or a login item.
enum StubHotKeys {
    static var rejectedCode: UInt32?
    static var active: [EventHotKeyRef: UInt32] = [:]

    static func register(
        _ code: UInt32, _ modifiers: UInt32, _ id: EventHotKeyID,
        _ target: EventTargetRef?, _ options: UInt32, _ ref: inout EventHotKeyRef?
    ) -> OSStatus {
        guard code != rejectedCode else { return -1 }
        let handle = OpaquePointer(bitPattern: Int(id.id))!
        ref = handle
        active[handle] = code
        return noErr
    }

    static func unregister(_ ref: EventHotKeyRef) {
        active[ref] = nil
    }
}

final class StubLoginService {
    enum Status { case notRegistered, requiresApproval, enabled }
    enum Failure: Error { case denied }
    static let mainApp = StubLoginService()
    var status = Status.notRegistered
    var rejectRegistration = false

    func register() throws {
        if rejectRegistration { throw Failure.denied }
        status = .requiresApproval
    }
    func unregister() throws { status = .notRegistered }
    static func openSystemSettingsLoginItems() {}
}
