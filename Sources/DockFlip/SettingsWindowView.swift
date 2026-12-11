import DockFlipCore
import SwiftUI

/// 设置窗口侧边栏分页
enum SettingsTab: String, CaseIterable, Identifiable {
    case behavior
    case shortcuts
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .behavior:
            return L10n.string("tab.behavior")
        case .shortcuts:
            return L10n.string("tab.shortcuts")
        case .general:
            return L10n.string("tab.general")
        }
    }

    var symbol: String {
        switch self {
        case .behavior:
            return "dock.rectangle"
        case .shortcuts:
            return "keyboard.fill"
        case .general:
            return "gearshape.fill"
        }
    }

    var tint: Color {
        switch self {
        case .behavior:
            return .blue
        case .shortcuts:
            return .indigo
        case .general:
            return .gray
        }
    }
}

/// 侧边栏导航状态容器（零 @State 宏，兼容 Command Line Tools 环境）
@MainActor
final class SettingsNavigationState: ObservableObject {
    @Published var selectedTab: SettingsTab = .behavior
}

/// 独立设置窗口视图：极简原生 macOS 侧边栏分组表单布局（无冗余小字提示）
struct SettingsWindowView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: DockFlipSettings
    @ObservedObject var launchAtLogin: LaunchAtLoginManager
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var recorder: ShortcutRecorderController

    private var launchAtLoginBinding: Binding<Bool> {
        Binding<Bool>(
            get: { launchAtLogin.isEnabled },
            set: { launchAtLogin.setEnabled($0) }
        )
    }

    private var appVersionText: String {
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "DockFlip v\(version)"
        }
        return "DockFlip"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarPane
                .frame(width: 192)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 0.5)

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .id(settings.appLanguage)
        .frame(width: 620, height: 490)
        .onDisappear {
            recorder.stopRecording()
        }
    }

    // MARK: - 左侧原生毛玻璃侧边栏

    private var sidebarPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    AppBrandIconView(size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.string("app.name"))
                            .font(.system(size: 13.5, weight: .semibold))
                        StatusCapsuleBadge(
                            isTrusted: appState.isAccessibilityTrusted,
                            isEnabled: settings.isEnabled,
                            isRunning: appState.isEventTapRunning
                        )
                    }
                    Spacer(minLength: 0)
                }

                if !appState.isAccessibilityTrusted {
                    Button(L10n.string("action.grant_permission")) {
                        appState.openPermissionOnboarding()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                } else {
                    HStack {
                        Text(settings.isEnabled ? L10n.string("status.enabled_short") : L10n.string("status.paused_short"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Toggle("", isOn: $settings.isEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Rectangle()
                .fill(Color.primary.opacity(0.065))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            VStack(spacing: 3) {
                ForEach(SettingsTab.allCases) { tab in
                    sidebarRow(for: tab)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            Spacer(minLength: 8)

            HStack {
                Text(appVersionText)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .background(
            VisualEffectSurfaceView(material: .sidebar, blendingMode: .behindWindow)
        )
    }

    private func sidebarRow(for tab: SettingsTab) -> some View {
        let isSelected = navigation.selectedTab == tab
        let hasShortcutAlert = (tab == .shortcuts)
            && settings.enableSettingsHotKey
            && settings.settingsHotKey != nil
            && (appState.hotKeyRegistrationError != nil)

        return Button {
            if navigation.selectedTab != tab {
                recorder.stopRecording()
                navigation.selectedTab = tab
            }
        } label: {
            HStack(spacing: 9) {
                SettingsCategoryBadge(symbol: tab.symbol, tint: tab.tint, size: 22)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                Spacer(minLength: 4)
                if hasShortcutAlert {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6.5, height: 6.5)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 右侧详情区域

    private var detailPane: some View {
        Form {
            switch navigation.selectedTab {
            case .behavior:
                behaviorActionSection
                minimizeOptionsSection
            case .shortcuts:
                globalShortcutSection
            case .general:
                generalStartupSection
                appearanceSection
                applicationQuitSection
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            harmoniousBottomBar
        }
    }

    // MARK: - Page 1: 点击行为

    private var behaviorActionSection: some View {
        Section(L10n.string("behavior.section.action")) {
            ForEach(FlipAction.allCases) { action in
                flipActionOptionRow(action)
            }
        }
        .disabled(!settings.isEnabled)
        .opacity(settings.isEnabled ? 1.0 : 0.55)
    }

    private func flipActionOptionRow(_ action: FlipAction) -> some View {
        let isSelected = settings.flipAction == action
        let badgeTint: Color = (action == .hide) ? .indigo : .teal

        return Button {
            settings.flipAction = action
        } label: {
            HStack(spacing: 10) {
                SettingsCategoryBadge(symbol: action.symbol, tint: badgeTint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(action.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                    Text(action.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 10)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.4))
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var minimizeOptionsSection: some View {
        let isMinimizeActive = settings.isEnabled && settings.flipAction == .minimize

        return Section(L10n.string("behavior.section.minimize")) {
            HStack(spacing: 10) {
                SettingsCategoryBadge(symbol: "macwindow.on.rectangle", tint: .teal)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.string("behavior.minimize_scope.title"))
                        .font(.system(size: 13))
                    Text(settings.minimizeScope.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 10)
                Picker("", selection: $settings.minimizeScope) {
                    ForEach(MinimizeScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 148)
            }
            .padding(.vertical, 2)

            settingsToggleRow(
                symbol: "arrow.up.left.and.arrow.down.right",
                tint: .blue,
                title: L10n.string("behavior.restore_all_minimized.title"),
                subtitle: L10n.string("behavior.restore_all_minimized.subtitle"),
                isOn: $settings.restoreAllMinimizedOnClick
            )

            settingsToggleRow(
                symbol: "rectangle.on.rectangle",
                tint: .orange,
                title: L10n.string("behavior.current_space_only.title"),
                subtitle: L10n.string("behavior.current_space_only.subtitle"),
                isOn: $settings.currentSpaceOnly
            )

            settingsToggleRow(
                symbol: "arrow.triangle.branch",
                tint: .purple,
                title: L10n.string("behavior.fallback_hide.title"),
                subtitle: L10n.string("behavior.fallback_hide.subtitle"),
                isOn: $settings.fallbackToHideOnNonMinimizable
            )
        }
        .disabled(!isMinimizeActive)
        .opacity(isMinimizeActive ? 1.0 : 0.50)
    }

    // MARK: - Page 2: 快捷键

    private var globalShortcutSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    SettingsCategoryBadge(symbol: "keyboard.fill", tint: .indigo)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.string("shortcuts.global_settings.title"))
                            .font(.system(size: 13))
                        Text(L10n.string("shortcuts.global_settings.subtitle"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    ShortcutRecorderButton(
                        keys: settings.settingsHotKey?.keycapSymbols ?? [],
                        placeholder: L10n.string("shortcuts.placeholder.not_set"),
                        isRecording: recorder.isRecordingGlobalHotKey,
                        recordingHint: recorder.liveModifierPreview.isEmpty
                            ? L10n.string("shortcuts.recording.combo")
                            : "\(recorder.liveModifierPreview.compactSymbols) + ?"
                    ) {
                        recorder.toggleRecording()
                    }
                    .disabled(!settings.enableSettingsHotKey)
                    .opacity(settings.enableSettingsHotKey ? 1.0 : 0.5)

                    if settings.settingsHotKey != nil {
                        Button {
                            recorder.clearGlobalSettingsHotKey()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13.5))
                                .foregroundStyle(.tertiary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("shortcuts.clear.global_hotkey"))
                        .disabled(!settings.enableSettingsHotKey)
                        .opacity(settings.enableSettingsHotKey ? 1.0 : 0.5)
                    }

                    Toggle("", isOn: $settings.enableSettingsHotKey)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }

                if recorder.feedbackResult.severity != .none {
                    ShortcutFeedbackBanner(result: recorder.feedbackResult)
                        .padding(.leading, 34)
                } else if settings.enableSettingsHotKey, settings.settingsHotKey != nil, let regErr = appState.hotKeyRegistrationError {
                    ShortcutFeedbackBanner(result: ShortcutConflictResult(severity: .blocking, message: regErr))
                        .padding(.leading, 34)
                }
            }
            .padding(.vertical, 2)
        } header: {
            HStack {
                Text(L10n.string("general.section.shortcut"))
                Spacer()
                Button(L10n.string("action.reset_shortcut")) {
                    recorder.resetGlobalSettingsHotKey()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }
        }
    }

    // MARK: - Page 3: 通用与状态栏

    private var generalStartupSection: some View {
        Section(L10n.string("general.section")) {
            settingsToggleRow(
                symbol: "power",
                tint: .green,
                title: L10n.string("general.launch_at_login.title"),
                subtitle: launchAtLogin.lastErrorMessage ?? L10n.string("general.launch_at_login.subtitle"),
                subtitleIsError: launchAtLogin.lastErrorMessage != nil,
                isOn: launchAtLoginBinding
            )

            languageSelectorRow
        }
    }

    private var appearanceSection: some View {
        Section(L10n.string("general.section.appearance")) {
            settingsToggleRow(
                symbol: "eye.slash.fill",
                tint: .gray,
                title: L10n.string("general.hide_menubar.title"),
                subtitle: (settings.enableSettingsHotKey ? settings.settingsHotKey : nil).map {
                    L10n.format("general.hide_menubar.subtitle.hotkey", $0.displayString)
                } ?? L10n.string("general.hide_menubar.subtitle.no_hotkey"),
                isOn: $settings.hideStatusBarIcon
            )

            settingsToggleRow(
                symbol: "dock.rectangle",
                tint: .blue,
                title: L10n.string("general.show_dock.title"),
                subtitle: L10n.string("general.show_dock.subtitle"),
                isOn: $settings.showInDock
            )
        }
    }

    private var applicationQuitSection: some View {
        Section(L10n.string("general.section.app")) {
            HStack(spacing: 10) {
                SettingsCategoryBadge(symbol: "rectangle.portrait.and.arrow.right", tint: .red)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.string("general.quit.title"))
                        .font(.system(size: 13))
                    Text(L10n.string("general.quit.subtitle"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(L10n.string("action.quit")) {
                    appState.quitApp()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(.vertical, 2)
        }
    }

    private var languageSelectorRow: some View {
        let isSystem = settings.appLanguage == L10n.systemLanguageOption
        let currentSystemName = L10n.nativeDisplayName(forLocalization: L10n.systemResolvedLanguageCode)
        let subtitle = isSystem
            ? L10n.format("general.language.subtitle.system", currentSystemName)
            : L10n.string("general.language.subtitle.manual")

        return HStack(spacing: 10) {
            SettingsCategoryBadge(symbol: "globe", tint: .purple)
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.string("general.language.title"))
                    .font(.system(size: 13))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 10)
            Picker("", selection: $settings.appLanguage) {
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
            .frame(width: 142)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 底部栏

    private var harmoniousBottomBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(0.065))
                .frame(height: 0.5)

            HStack(spacing: 14) {
                Text(navigation.selectedTab.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)

                Spacer()

                Button {
                    recorder.stopRecording()
                    recorder.clearFeedback()
                    settings.resetToDefaults()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(L10n.string("action.reset_all_defaults"))
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .background(
            VisualEffectSurfaceView(material: .headerView, blendingMode: .withinWindow)
        )
    }

    // MARK: - 通用分组行

    private func settingsToggleRow(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String?,
        subtitleIsError: Bool = false,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            SettingsCategoryBadge(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13))
                if let subtitle = subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(subtitleIsError ? Color.red : Color.secondary)
                        .lineLimit(subtitleIsError ? 2 : 1)
                }
            }
            Spacer(minLength: 10)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.vertical, 2)
    }
}
