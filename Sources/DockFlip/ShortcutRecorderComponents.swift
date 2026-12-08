import AppKit
import Combine
import DockFlipCore
import SwiftUI

/// 全局快捷键录制与冲突校验控制器（零 @State 宏，兼容 Command Line Tools）
@MainActor
final class ShortcutRecorderController: ObservableObject {
    @Published var isRecordingGlobalHotKey: Bool = false
    @Published var liveModifierPreview: ModifierKeyMask = []
    @Published var feedbackResult: ShortcutConflictResult = .ok

    private var eventMonitor: Any?
    private weak var settings: DockFlipSettings?
    private var onSuspendGlobalHotKey: ((Bool) -> Void)?

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func attach(settings: DockFlipSettings, onSuspendGlobalHotKey: ((Bool) -> Void)?) {
        self.settings = settings
        self.onSuspendGlobalHotKey = onSuspendGlobalHotKey
    }

    func toggleRecording() {
        if isRecordingGlobalHotKey {
            stopRecording()
        } else {
            startRecording()
        }
    }

    func startRecording() {
        stopRecording()
        isRecordingGlobalHotKey = true
        liveModifierPreview = []
        feedbackResult = .ok
        onSuspendGlobalHotKey?(true)

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self = self else { return event }
            return self.handleLocalEvent(event)
        }
    }

    func stopRecording() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        if isRecordingGlobalHotKey {
            isRecordingGlobalHotKey = false
            liveModifierPreview = []
            onSuspendGlobalHotKey?(false)
        }
    }

    func clearFeedback() {
        feedbackResult = .ok
    }

    func clearGlobalSettingsHotKey() {
        stopRecording()
        settings?.settingsHotKey = nil
        clearFeedback()
    }

    func resetGlobalSettingsHotKey() {
        stopRecording()
        clearFeedback()
        settings?.settingsHotKey = .defaultSettingsHotKey
        settings?.enableSettingsHotKey = true
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard isRecordingGlobalHotKey, let settings = settings else {
            return event
        }

        let currentModifiers = modifierMask(from: event.modifierFlags)

        if event.type == .flagsChanged {
            liveModifierPreview = currentModifiers
            return nil
        }

        if event.type == .keyDown {
            let code = UInt32(event.keyCode)
            if code == 53 && currentModifiers.isEmpty { // Esc 取消录制
                stopRecording()
                return nil
            }
            if KeyCodeFormatter.isModifierKey(code) {
                return nil
            }
            let combo = KeyCombo(keyCode: code, modifiers: currentModifiers)
            let check = ShortcutConflictDetector.validateGlobalSettingsHotKey(combo)
            stopRecording()
            feedbackResult = check
            if check.severity != .blocking {
                settings.settingsHotKey = combo
            }
            return nil
        }

        return nil
    }

    private func modifierMask(from flags: NSEvent.ModifierFlags) -> ModifierKeyMask {
        var mask: ModifierKeyMask = []
        if flags.contains(.control) { mask.insert(.control) }
        if flags.contains(.option) { mask.insert(.option) }
        if flags.contains(.shift) { mask.insert(.shift) }
        if flags.contains(.command) { mask.insert(.command) }
        return mask
    }
}

/// 可点击录制的快捷键胶囊控件
struct ShortcutRecorderButton: View {
    let keys: [String]
    let placeholder: String
    let isRecording: Bool
    let recordingHint: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                if isRecording {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                    Text(recordingHint)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                } else if keys.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    KeycapComboBadge(keys: keys)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(minWidth: 88, minHeight: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isRecording ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color.primary.opacity(0.14),
                                lineWidth: isRecording ? 1.2 : 0.75
                            )
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 冲突/提示反馈横幅
struct ShortcutFeedbackBanner: View {
    let result: ShortcutConflictResult

    var body: some View {
        if let message = result.message, result.severity != .none {
            let tint: Color = result.severity == .blocking ? .red : .orange
            let symbol = result.severity == .blocking ? "exclamationmark.triangle.fill" : "info.circle.fill"
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(0.09))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(tint.opacity(0.22), lineWidth: 0.6)
                    )
            )
        }
    }
}
