import DockFlipCore
import SwiftUI

/// General settings pane: master enable, launch at login, menu bar/Dock visibility, language, global shortcut, and reset.
struct GeneralSettingsPane: View {
    @ObservedObject var settings: DockFlipSettings
    @ObservedObject var runtimeStatus: RuntimeStatusStore
    @ObservedObject var launchAtLogin: LaunchAtLoginManager
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var recorder: ShortcutRecorderController
    let onRetry: () -> Void
    let onQuit: () -> Void
    var onContentHeightChanged: ((CGFloat) -> Void)?

    private var listenerStopped: Bool {
        settings.isEnabled && !runtimeStatus.isEventTapRunning
    }

    private var loginItemsLink: SettingsToggleRow.ActionLink? {
        guard launchAtLogin.requiresApproval || launchAtLogin.lastErrorMessage != nil else { return nil }
        return SettingsToggleRow.ActionLink(
            title: L10n.string("general.launch_at_login.open"),
            identifier: "settings.general.launchAtLogin.openSystemSettings"
        ) {
            launchAtLogin.openLoginItems()
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding<Bool>(
            get: { launchAtLogin.isRequested },
            set: { launchAtLogin.setEnabled($0) }
        )
    }

    private var settingsHotKeyFeedback: ShortcutConflictResult? {
        // 重置默认组合失败时，即便之前已关闭快捷键，也需要说明原因。
        if recorder.feedbackResult.severity != .none { return recorder.feedbackResult }
        guard settings.enableSettingsHotKey, settings.settingsHotKey != nil else { return nil }
        return runtimeStatus.hotKeyRegistrationError.map {
            ShortcutConflictResult(severity: .blocking, message: $0)
        }
    }

    private var menuBarHint: String {
        if settings.enableSettingsHotKey, runtimeStatus.hotKeyRegistrationError == nil,
            let key = settings.settingsHotKey
        {
            return L10n.format("general.hide_menubar.subtitle.hotkey", key.displayString)
        }
        return L10n.string(
            settings.showInDock
                ? "general.hide_menubar.subtitle.dock"
                : "general.hide_menubar.subtitle.no_hotkey"
        )
    }

    // macOS 26 起，菜单箭头的可见边缘比同一表单内的开关内缩 3.5 pt。
    private var languageMenuTrailingInset: CGFloat {
        if #available(macOS 26, *) { return -3.5 }
        return 0
    }

    private static let formSpace = "DockFlip.GeneralFormSpace"

    var body: some View {
        Form {
            sections
        }
        .formStyle(.grouped)
        .observeGroupedFormContentHeight(
            in: Self.formSpace,
            verticalPadding: 50,
            onChange: onContentHeightChanged
        )
    }

    @ViewBuilder
    var sections: some View {
        Section {
            SettingsToggleRow(
                symbol: "power",
                title: L10n.string("behavior.enable.title"),
                subtitle: listenerStopped ? L10n.string("status.stopped") : nil,
                subtitleIsError: listenerStopped,
                link: listenerStopped
                    ? SettingsToggleRow.ActionLink(
                        title: L10n.string("action.retry"),
                        identifier: "settings.general.retryMonitoring",
                        action: onRetry
                    )
                    : nil,
                accessibilityID: "settings.general.enabled",
                isOn: $settings.isEnabled
            )
            .trackFormContentBounds(in: Self.formSpace)

            SettingsToggleRow(
                symbol: "person.crop.circle",
                title: L10n.string("general.launch_at_login.title"),
                subtitle: launchAtLogin.lastErrorMessage
                    ?? (launchAtLogin.requiresApproval
                        ? L10n.string("general.launch_at_login.pending") : nil),
                subtitleIsError: launchAtLogin.lastErrorMessage != nil,
                link: loginItemsLink,
                accessibilityID: "settings.general.launchAtLogin",
                isOn: launchAtLoginBinding
            )
            .trackFormContentBounds(in: Self.formSpace)

            SettingsToggleRow(
                symbol: "menubar.rectangle",
                title: L10n.string("settings.show_menubar"),
                hint: menuBarHint,
                accessibilityID: "settings.general.showMenuBar",
                isOn: Binding(get: { !settings.hideStatusBarIcon }, set: { settings.hideStatusBarIcon = !$0 })
            )
            .trackFormContentBounds(in: Self.formSpace)

            SettingsToggleRow(
                symbol: "dock.rectangle",
                title: L10n.string("general.show_dock.title"),
                hint: L10n.string("general.show_dock.subtitle"),
                accessibilityID: "settings.general.showInDock",
                isOn: $settings.showInDock
            )
            .trackFormContentBounds(in: Self.formSpace)
        }
        Section {
            languageSelectorRow
                .trackFormContentBounds(in: Self.formSpace)
            shortcutRow
                .trackFormContentBounds(in: Self.formSpace)
        } footer: {
            HStack {
                if settings.hideStatusBarIcon {
                    Button(L10n.string("action.quit_app"), action: onQuit)
                        .help(L10n.string("general.quit.subtitle"))
                        .accessibilityIdentifier("settings.general.quit")
                }
                Spacer()
                Button(L10n.string("action.reset_all_defaults_ellipsis")) {
                    recorder.stopRecording()
                    navigation.showingReset = true
                }
                .help(L10n.string("action.reset_app_help"))
                .accessibilityIdentifier("settings.general.resetAll")
            }
            .controlSize(.small)
            .padding(.top, DesignTokens.Spacing.md)
            .trackFormContentBounds(in: Self.formSpace)
        }
    }

    private var languageSelectorRow: some View {
        HStack(spacing: DesignTokens.Row.iconSpacing) {
            SettingsRowIcon(symbol: "globe")
            Text(L10n.string("general.language.title")).accessibilityHidden(true)
            Spacer(minLength: DesignTokens.Spacing.standard)
            Picker(L10n.string("general.language.title"), selection: $settings.appLanguage) {
                Text(L10n.string("general.language.system"))
                    .tag(L10n.systemLanguageOption)
                Divider()
                ForEach(L10n.bundledLanguageOptions) { option in
                    Text(option.displayName)
                        .tag(option.code)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .padding(.trailing, languageMenuTrailingInset)
            .help(
                settings.appLanguage == L10n.systemLanguageOption
                    ? L10n.format(
                        "general.language.subtitle.system",
                        L10n.nativeDisplayName(forLocalization: L10n.systemResolvedLanguageCode)
                    )
                    : L10n.string("general.language.subtitle.manual")
            )
            .accessibilityIdentifier("settings.general.language")
        }
        .padding(.vertical, DesignTokens.Row.verticalPadding)
    }

    private var shortcutRow: some View {
        let title = L10n.string("shortcuts.global_settings.title")
        let recordingHint =
            recorder.liveModifierPreview.isEmpty
            ? L10n.string("shortcuts.recording.combo")
            : L10n.format("shortcuts.recording.live_preview", recorder.liveModifierPreview.compactSymbols)

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Row.iconSpacing) {
                SettingsRowIcon(symbol: "keyboard")
                Text(title).accessibilityHidden(settings.settingsHotKey != nil)
                Spacer(minLength: DesignTokens.Spacing.md)
                ShortcutRecorderButton(
                    keys: settings.settingsHotKey?.keycapSymbols ?? [],
                    placeholder: L10n.string("shortcuts.placeholder.not_set"),
                    isRecording: recorder.isRecordingGlobalHotKey,
                    enabled: settings.enableSettingsHotKey,
                    recordingHint: recordingHint
                ) {
                    recorder.toggleRecording()
                }
                if settings.settingsHotKey != nil {
                    Toggle(title, isOn: $settings.enableSettingsHotKey)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(title)
                        .accessibilityIdentifier("settings.general.shortcut.toggle")
                        .disabled(recorder.isRecordingGlobalHotKey && !settings.enableSettingsHotKey)
                }
            }
            if recorder.isRecordingGlobalHotKey {
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.md) {
                    Text(L10n.string("shortcuts.recording.cancel"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if settings.settingsHotKey != nil {
                        Button(L10n.string("shortcuts.clear")) { recorder.clearGlobalSettingsHotKey() }
                            .buttonStyle(.link)
                            .fixedSize()
                            .accessibilityIdentifier("settings.general.shortcut.clear")
                    }
                }
                .font(.callout)
                .padding(.leading, DesignTokens.Row.indent)
            } else if let feedback = settingsHotKeyFeedback {
                ShortcutFeedbackBanner(result: feedback)
                    .padding(.leading, DesignTokens.Row.indent)
            }
        }
        .padding(.vertical, DesignTokens.Row.verticalPadding)
    }
}
