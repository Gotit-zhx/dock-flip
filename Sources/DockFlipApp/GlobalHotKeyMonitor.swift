import Carbon.HIToolbox
import DockFlipCore
import Foundation
import os

/// 全局快捷键监听器（用于随时唤起独立设置窗口，兼容隐藏状态栏图标模式）
@MainActor
final class GlobalHotKeyMonitor: HotKeyRegistering {
    private static let signature: OSType = 0x444B_4650  // 'DKFP'

    private final class CallbackBox: @unchecked Sendable {
        private struct State {
            weak var monitor: GlobalHotKeyMonitor?
        }

        private let lock: OSAllocatedUnfairLock<State>

        init(monitor: GlobalHotKeyMonitor) {
            self.lock = OSAllocatedUnfairLock(initialState: State(monitor: monitor))
        }

        func resolve() -> GlobalHotKeyMonitor? {
            lock.withLock(\.monitor)
        }

        func invalidate() {
            lock.withLock { $0.monitor = nil }
        }
    }

    private struct CarbonHandles: @unchecked Sendable {
        var hotKeyRef: EventHotKeyRef?
        var eventHandlerRef: EventHandlerRef?
        var callbackBox: CallbackBox?
        var callbackPointer: UnsafeMutableRawPointer?
        var registeredID: UInt32 = 0
    }

    private let handles = OSAllocatedUnfairLock(initialState: CarbonHandles())
    private var registeredCombo: KeyCombo?
    private let onTrigger: @MainActor () -> Void

    init(onTrigger: @escaping @MainActor () -> Void) {
        self.onTrigger = onTrigger
    }

    deinit {
        Self.cleanupHandles(handles)
    }

    @discardableResult
    func start(hotKey: KeyCombo) -> Bool {
        let hasActiveRef = handles.withLock { $0.hotKeyRef != nil }
        if hasActiveRef, registeredCombo == hotKey {
            return true
        }
        guard ensureEventHandler() else { return false }

        // 先注册候选组合。失败时保留原有句柄，避免用户失去打开设置的入口。
        let nextID = handles.withLock { $0.registeredID &+ 1 }
        var candidate: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotKey.keyCode,
            hotKey.modifiers.carbonModifiers,
            EventHotKeyID(signature: Self.signature, id: nextID),
            GetApplicationEventTarget(),
            0,
            &candidate
        )
        guard status == noErr, let candidate else {
            Log.lifecycle.warning("RegisterEventHotKey failed with OSStatus \(status)")
            if !hasActiveRef { stop() }
            return false
        }

        struct CandidateBox: @unchecked Sendable {
            let ref: EventHotKeyRef
        }
        let boxedCandidate = CandidateBox(ref: candidate)
        let oldBox: CandidateBox? = handles.withLock { state in
            let previous = state.hotKeyRef.map(CandidateBox.init)
            state.hotKeyRef = boxedCandidate.ref
            state.registeredID = nextID
            return previous
        }
        if let oldRef = oldBox?.ref {
            UnregisterEventHotKey(oldRef)
        }
        registeredCombo = hotKey
        return true
    }

    func stop() {
        Self.cleanupHandles(handles)
        registeredCombo = nil
    }

    private func ensureEventHandler() -> Bool {
        if handles.withLock({ $0.eventHandlerRef != nil }) {
            return true
        }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let box = CallbackBox(monitor: self)
        let userData = Unmanaged.passRetained(box).toOpaque()
        let handler: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            if status == noErr, hotKeyID.signature == GlobalHotKeyMonitor.signature {
                let callbackBox = Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let monitor = callbackBox.resolve() else { return }
                        monitor.handleTriggered(id: id)
                    }
                }
            }
            return noErr
        }

        var installedRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            handler,
            1,
            &eventType,
            userData,
            &installedRef
        )
        guard installStatus == noErr, let installedRef else {
            Log.lifecycle.warning("InstallEventHandler failed with OSStatus \(installStatus)")
            box.invalidate()
            Unmanaged<CallbackBox>.fromOpaque(userData).release()
            return false
        }

        struct InstalledBox: @unchecked Sendable {
            let ref: EventHandlerRef
            let pointer: UnsafeMutableRawPointer
        }
        let installed = InstalledBox(ref: installedRef, pointer: userData)
        handles.withLock { state in
            state.eventHandlerRef = installed.ref
            state.callbackBox = box
            state.callbackPointer = installed.pointer
        }
        return true
    }

    private func handleTriggered(id: UInt32) {
        let matches = handles.withLock { $0.hotKeyRef != nil && $0.registeredID == id }
        guard matches else { return }
        onTrigger()
    }

    private nonisolated static func cleanupHandles(_ handles: OSAllocatedUnfairLock<CarbonHandles>) {
        let taken = handles.withLock { state -> CarbonHandles in
            let copy = state
            state.hotKeyRef = nil
            state.eventHandlerRef = nil
            state.callbackBox = nil
            state.callbackPointer = nil
            return copy
        }
        taken.callbackBox?.invalidate()
        if let hotKeyRef = taken.hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef = taken.eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
        if let pointer = taken.callbackPointer {
            Unmanaged<CallbackBox>.fromOpaque(pointer).release()
        }
    }
}
