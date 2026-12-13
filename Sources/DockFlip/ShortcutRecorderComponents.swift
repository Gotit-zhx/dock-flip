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
    private var tryRegister: ((KeyCombo) -> Bool)?
    private var enabledSubscription: AnyCancellable?

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func attach(
        settings: DockFlipSettings,
        onSuspendGlobalHotKey: ((Bool) -> Void)?,
        tryRegister: ((KeyCombo) -> Bool)? = nil
    ) {
        self.settings = settings
        self.onSuspendGlobalHotKey = onSuspendGlobalHotKey
        self.tryRegister = tryRegister
        enabledSubscription = settings.$enableSettingsHotKey.dropFirst().sink { [weak self] enabled in
            guard !enabled else { return }
            // 此时 @Published 尚未写回新值，不能按旧值重新注册。
            self?.stopRecording(resumeHotKey: false)
            self?.clearFeedback()
        }
    }

    func toggleRecording() {
        if isRecordingGlobalHotKey {
            stopRecording()
        } else {
            startRecording()
        }
    }

    func startRecording() {
        // Recording a new shortcut can start while the previous one is disabled.
        // Only a successfully registered candidate enables it again.
        guard settings != nil else { return }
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

    func stopRecording(resumeHotKey: Bool = true) {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        if isRecordingGlobalHotKey {
            isRecordingGlobalHotKey = false
            liveModifierPreview = []
            if resumeHotKey { onSuspendGlobalHotKey?(false) }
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

    @discardableResult
    func resetGlobalSettingsHotKey() -> Bool {
        stopRecording()
        return applyCandidate(.defaultSettingsHotKey)
    }

    private func applyCandidate(_ combo: KeyCombo) -> Bool {
        guard let settings else { return false }
        let check = ShortcutConflictDetector.validateGlobalSettingsHotKey(combo)
        feedbackResult = check
        guard check.severity != .blocking else { return false }
        guard tryRegister?(combo) ?? true else {
            feedbackResult = ShortcutConflictResult(
                severity: .blocking,
                message: L10n.format("conflict.global_unchanged", combo.displayString)
            )
            return false
        }
        settings.settingsHotKey = combo
        if !settings.enableSettingsHotKey { settings.enableSettingsHotKey = true }
        return true
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard isRecordingGlobalHotKey, settings != nil else {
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
            if code == 48 && currentModifiers.subtracting(.shift).isEmpty { // Tab 保留焦点导航
                stopRecording()
                return event
            }
            if (code == 51 || code == 117) && currentModifiers.isEmpty {
                clearGlobalSettingsHotKey()
                return nil
            }
            if KeyCodeFormatter.isModifierKey(code) {
                return nil
            }
            let combo = KeyCombo(keyCode: code, modifiers: currentModifiers)
            stopRecording()
            _ = applyCandidate(combo)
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

/// 使用原生按钮保持焦点环、键盘操作和禁用状态与设置表单一致。
struct ShortcutRecorderButton: View {
    let keys: [String]
    let placeholder: String
    let isRecording: Bool
    let enabled: Bool
    let recordingHint: String
    let onTap: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    private var hint: String {
        if isRecording { return L10n.string("shortcuts.recording.cancel") }
        return L10n.string(enabled ? "shortcuts.recording.label" : "shortcuts.recording.enable")
    }

    private var spokenValue: Text {
        if isRecording { return Text(recordingHint).speechAlwaysIncludesPunctuation() }
        if keys.isEmpty { return Text(placeholder) }
        return Text(verbatim: keys.joined(separator: " ")).speechAlwaysIncludesPunctuation()
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                if isRecording {
                    Text(recordingHint)
                    Image(systemName: "escape")
                        .accessibilityHidden(true)
                } else if keys.isEmpty {
                    Text(placeholder)
                } else {
                    KeycapComboBadge(keys: keys)
                        .foregroundStyle(enabled ? .primary : .secondary)
                }
            }
            // 给两种语言的录制提示都留出空间，按下修饰键时不挪动旁边的控件。
            .frame(minWidth: 120)
            .fixedSize()
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .tint(isRecording && contrast != .increased ? Color.accentColor : nil)
        .help(hint)
        .accessibilityLabel(L10n.string("shortcuts.recording.label"))
        .accessibilityValue(spokenValue)
        .accessibilityHint(hint)
    }
}

/// 图标区分提示类型，正文保持系统文字对比度。
struct ShortcutFeedbackBanner: View {
    let result: ShortcutConflictResult
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let message = result.message, result.severity != .none {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: result.severity == .blocking ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(contrast == .increased ? Color.primary : (result.severity == .blocking ? .red : .orange))
                    .accessibilityHidden(true)
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}
