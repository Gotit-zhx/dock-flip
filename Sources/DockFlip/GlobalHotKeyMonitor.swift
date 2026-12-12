import Carbon.HIToolbox
import DockFlipCore
import Foundation

/// 全局快捷键监听器（用于随时唤起独立设置窗口，兼容隐藏状态栏图标模式）
final class GlobalHotKeyMonitor {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var registeredCombo: KeyCombo?
    private let onTrigger: () -> Void

    private static let signature: OSType = 0x444B_4650 // 'DKFP'
    private var registeredID: UInt32 = 0

    init(onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
    }

    deinit {
        stop()
    }

    @discardableResult
    func start(hotKey: KeyCombo) -> Bool {
        if hotKeyRef != nil, registeredCombo == hotKey {
            return true
        }
        guard ensureEventHandler() else { return false }

        // 先注册候选组合。失败时保留原有句柄，避免用户失去打开设置的入口。
        var candidate: EventHotKeyRef?
        let nextID = registeredID &+ 1
        let status = RegisterEventHotKey(
            hotKey.keyCode,
            hotKey.modifiers.carbonModifiers,
            EventHotKeyID(signature: Self.signature, id: nextID),
            GetApplicationEventTarget(),
            0,
            &candidate
        )
        guard status == noErr, let candidate else {
            if hotKeyRef == nil { stop() }
            return false
        }
        if let old = hotKeyRef { UnregisterEventHotKey(old) }
        hotKeyRef = candidate
        registeredID = nextID
        registeredCombo = hotKey
        return true
    }

    private func ensureEventHandler() -> Bool {
        if eventHandlerRef != nil { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(self).toOpaque()
        let handler: EventHandlerUPP = { _, event, userData in
            guard let event = event, let userData = userData else {
                return noErr
            }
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
                let monitor = Unmanaged<GlobalHotKeyMonitor>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                DispatchQueue.main.async { [weak monitor] in
                    guard let monitor, monitor.hotKeyRef != nil, id == monitor.registeredID else { return }
                    monitor.onTrigger()
                }
            }
            return noErr
        }

        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            handler,
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
        guard installStatus == noErr else {
            eventHandlerRef = nil
            return false
        }
        return true
    }

    func stop() {
        if let hotKeyRef = hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef = eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        registeredCombo = nil
    }
}
