import AppKit
import Combine
import DockFlipCore
import SwiftUI
import os

/// 全局快捷键录制与冲突校验控制器（零 @State 宏，兼容 Command Line Tools）
@MainActor
final class ShortcutRecorderController: ObservableObject {
    private struct MonitorStorage: @unchecked Sendable {
        var monitor: Any?
    }

    @Published var isRecordingGlobalHotKey: Bool = false
    @Published var liveModifierPreview: ModifierKeyMask = []
    @Published var feedbackResult: ShortcutConflictResult = .ok

    private let monitorStorage = OSAllocatedUnfairLock(initialState: MonitorStorage())
    private weak var settings: DockFlipSettings?
    private var onSuspendGlobalHotKey: ((Bool) -> Void)?
    private var tryRegister: ((KeyCombo) -> Bool)?
    private var settingsSubscription: AnyCancellable?

    init() {}

    deinit {
        Self.removeMonitor(from: monitorStorage)
    }

    func attach(
        settings: DockFlipSettings,
        onSuspendGlobalHotKey: ((Bool) -> Void)?,
        tryRegister: ((KeyCombo) -> Bool)? = nil
    ) {
        self.settings = settings
        self.onSuspendGlobalHotKey = onSuspendGlobalHotKey
        self.tryRegister = tryRegister
        settingsSubscription = settings.didChange.sink { [weak self, weak settings] change in
            guard let self, let settings, case .enableSettingsHotKey = change else { return }
            guard !settings.enableSettingsHotKey else { return }
            self.stopRecording(resumeHotKey: false)
            self.clearFeedback()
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

        let token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalEvent(event)
        }
        let boxed = MonitorStorage(monitor: token)
        monitorStorage.withLock { $0.monitor = boxed.monitor }
    }

    func stopRecording(resumeHotKey: Bool = true) {
        Self.removeMonitor(from: monitorStorage)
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

    package func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard isRecordingGlobalHotKey, settings != nil else {
            return event
        }

        let currentModifiers = ModifierKeyMask.from(
            cgEventFlags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)))

        if event.type == .flagsChanged {
            liveModifierPreview = currentModifiers
            return nil
        }

        if event.type == .keyDown {
            let code = UInt32(event.keyCode)
            if code == KeyCodeConstants.escape && currentModifiers.isEmpty {
                stopRecording()
                return nil
            }
            if code == KeyCodeConstants.tab && currentModifiers.subtracting(.shift).isEmpty {
                stopRecording()
                return event
            }
            if (code == KeyCodeConstants.delete || code == KeyCodeConstants.forwardDelete) && currentModifiers.isEmpty {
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

    private nonisolated static func removeMonitor(from storage: OSAllocatedUnfairLock<MonitorStorage>) {
        let removed = storage.withLock { state -> MonitorStorage in
            let old = state
            state.monitor = nil
            return old
        }
        if let monitor = removed.monitor {
            NSEvent.removeMonitor(monitor)
        }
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
    @Environment(\.interfaceDisplay) private var display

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
            HStack(spacing: DesignTokens.Spacing.sm) {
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
        .tint(isRecording && !display.highContrast ? Color.accentColor : nil)
        .help(hint)
        .accessibilityLabel(L10n.string("shortcuts.recording.label"))
        .accessibilityValue(spokenValue)
        .accessibilityHint(hint)
        .accessibilityIdentifier("settings.general.shortcut.recorder")
    }
}

/// 图标区分提示类型，正文保持系统文字对比度。
struct ShortcutFeedbackBanner: View {
    let result: ShortcutConflictResult
    @Environment(\.interfaceDisplay) private var display

    var body: some View {
        if let message = result.message, result.severity != .none {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.sm) {
                Image(systemName: result.severity == .blocking ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(
                        display.highContrast ? Color.primary : (result.severity == .blocking ? .red : .orange)
                    )
                    .accessibilityHidden(true)
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.general.shortcut.feedback")
        }
    }
}
