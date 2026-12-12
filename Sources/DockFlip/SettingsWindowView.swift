import AppKit
import Combine
import DockFlipCore
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case general, behavior, shortcuts, rules

    var title: String { L10n.string("tab." + rawValue) }
    var identifier: NSToolbarItem.Identifier { .init(rawValue) }
    var symbol: String {
        switch self {
        case .behavior: return "dock.rectangle"
        case .rules: return "square.grid.2x2"
        case .shortcuts: return "keyboard"
        case .general: return "gearshape"
        }
    }
}

@MainActor
final class SettingsNavigationState: ObservableObject {
    private let defaults: UserDefaults?
    private static let paneKey = "dockflip.selectedSettingsPane"

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        selectedTab = defaults?.string(forKey: Self.paneKey).flatMap(SettingsTab.init(rawValue:)) ?? .behavior
    }

    @Published var selectedTab: SettingsTab {
        didSet {
            if selectedTab != oldValue { defaults?.set(selectedTab.rawValue, forKey: Self.paneKey) }
        }
    }
    @Published var showingShortcutReset = false
    @Published var showingReset = false
}

/// 使用系统偏好设置工具栏。切换面板时保持窗口顶边位置，避免工具栏在指针下移动。
@MainActor
final class SettingsWindow: NSWindow, NSToolbarDelegate {
    private let pane: SettingsWindowView
    private var observers = Set<AnyCancellable>()
    private var manualSize: NSSize?

    func rememberUserSize() {
        manualSize = contentRect(forFrameRect: frame).size
    }

    init(view: SettingsWindowView) {
        pane = view
        super.init(contentRect: NSRect(origin: .zero, size: view.paneSize),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        contentViewController = controller
        let bar = NSToolbar(identifier: "DockFlip.Settings")
        bar.allowsUserCustomization = false
        bar.autosavesConfiguration = false
        bar.allowsExtensionItems = false
        if #available(macOS 15, *) { bar.allowsDisplayModeCustomization = false }
        bar.displayMode = .iconAndLabel
        bar.delegate = self
        toolbarStyle = .preference
        toolbar = bar
        showsToolbarButton = false
        collectionBehavior = [.fullScreenNone]
        standardWindowButton(.zoomButton)?.isEnabled = false
        setContentSize(view.paneSize)
        refreshLabels()

        view.navigation.$selectedTab.removeDuplicates().dropFirst()
            // Wait for @Published to commit the new pane before resizing lays out SwiftUI.
            .receive(on: RunLoop.main)
            .sink { [weak self] tab in
                self?.selectPane(tab)
            }
            .store(in: &observers)
        view.settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.resizePane() }
            .store(in: &observers)
        view.settings.$appLanguage.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshLabels() }
            .store(in: &observers)
    }

    func refreshLabels() {
        selectPane(pane.navigation.selectedTab)
        for item in toolbar?.items ?? [] {
            if let tab = SettingsTab(rawValue: item.itemIdentifier.rawValue) {
                configure(item, for: tab)
            }
        }
    }

    private func configure(_ item: NSToolbarItem, for tab: SettingsTab) {
        item.label = tab.title
        item.paletteLabel = tab.title
        item.toolTip = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
    }

    private func selectPane(_ tab: SettingsTab) {
        title = tab.title
        toolbar?.selectedItemIdentifier = tab.identifier
        if tab != .shortcuts { pane.recorder.stopRecording() }
        resizePane(tab)
    }

    private func resizePane(_ selected: SettingsTab? = nil) {
        let tab = selected ?? pane.navigation.selectedTab
        // 分组表单能够滚动。规则页的搜索框、添加按钮和说明在列表外，需要为它们保留空间。
        let minimum = NSSize(width: 560, height: tab == .rules ? 300 : 188)
        if contentMinSize != minimum { contentMinSize = minimum }
        var size = manualSize ?? pane.size(for: tab)
        size.height = max(size.height, minimum.height)
        var next = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        guard abs(next.height - frame.height) > 0.5 || abs(next.width - frame.width) > 0.5 else { return }
        next.origin = NSPoint(x: frame.minX, y: frame.maxY - next.height)
        if let screen {
            // A short pane may have been moved near the Dock before it expands.
            let visible = screen.visibleFrame
            next.size.height = min(next.height, visible.height)
            next.origin.y = max(visible.minY, frame.maxY - next.height)
            next = constrainFrameRect(next, to: screen)
        }
        setFrame(next, display: isVisible, animate: isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.identifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = SettingsTab(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        configure(item, for: tab)
        item.target = self
        item.action = #selector(switchPane(_:))
        return item
    }

    @objc private func switchPane(_ item: NSToolbarItem) {
        guard let tab = SettingsTab(rawValue: item.itemIdentifier.rawValue), tab != pane.navigation.selectedTab else { return }
        pane.navigation.selectedTab = tab
    }
}

struct SettingsWindowView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: DockFlipSettings
    @ObservedObject var launchAtLogin: LaunchAtLoginManager
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var recorder: ShortcutRecorderController

    private typealias RowLink = (title: String, action: () -> Void)

    private var editShortcutsLink: RowLink {
        (L10n.string("action.edit_shortcuts"), { navigation.selectedTab = .shortcuts })
    }

    private var loginItemsLink: RowLink? {
        guard launchAtLogin.needsApproval else { return nil }
        return (L10n.string("general.launch_at_login.open"), { launchAtLogin.openLoginItems() })
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding<Bool>(
            get: { launchAtLogin.isRequested },
            set: { launchAtLogin.setEnabled($0) }
        )
    }

    private var appVersionText: String? {
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return L10n.format("general.version", version)
        }
        return nil
    }

    private var usesMinimizeOptions: Bool {
        settings.flipAction == .minimize || settings.applicationRules.contains {
            $0.behavior == .minimizeAll || $0.behavior == .minimizeFront
        }
    }

    var paneSize: NSSize { size(for: navigation.selectedTab) }

    func size(for tab: SettingsTab) -> NSSize {
        let height: CGFloat
        switch tab {
        case .behavior:
            if settings.flipAction == .minimize { height = 460 }
            else { height = usesMinimizeOptions ? 422 : 188 }
        case .rules: height = 460
        case .shortcuts: height = 230
        case .general: height = 460
        }
        return NSSize(width: 680, height: height)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch navigation.selectedTab {
                case .behavior: Form { behavior }
                case .rules: ApplicationRulesView(settings: settings)
                case .shortcuts: Form { shortcuts }
                case .general: Form { generalSection }
                }
            }
            .id(navigation.selectedTab)
            .formStyle(.grouped)
            Divider()
            settingsFooter
        }
        .id(settings.appLanguage)
        .onDisappear { recorder.stopRecording() }
        .alert(L10n.string(settings.applicationRules.isEmpty ? "settings.reset.title" : "rules.reset.title"),
               isPresented: $navigation.showingReset) {
            Button(L10n.string("rules.cancel"), role: .cancel) {}
            Button(L10n.string(settings.applicationRules.isEmpty ? "action.reset_all_defaults" : "rules.reset.confirm"),
                   role: .destructive) {
                settings.resetToDefaults(resetHotKey: false)
                navigation.selectedTab = recorder.resetGlobalSettingsHotKey() ? .behavior : .shortcuts
            }
        } message: {
            Text(L10n.string(settings.applicationRules.isEmpty ? "action.reset_app_help" : "rules.reset.details"))
        }
    }

    private var status: MonitoringStatus {
        MonitoringStatus(isTrusted: appState.isAccessibilityTrusted,
                         isEnabled: settings.isEnabled, isRunning: appState.isEventTapRunning)
    }

    @ViewBuilder private var behavior: some View {
        Section {
            HStack(spacing: 10) {
                SettingsRowIcon(symbol: SettingsTab.behavior.symbol)
                Text(L10n.string("rules.default.action"))
                Spacer()
                Picker(L10n.string("rules.default.action"), selection: $settings.flipAction) {
                    ForEach(FlipAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .padding(.vertical, 2)
        } footer: {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.string(settings.flipAction == .hide ? "settings.action.hide" : "settings.action.minimize"))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.string("rules.manage")) { navigation.selectedTab = .rules }
                    .buttonStyle(.link)
                    .fixedSize()
            }
        }
        if usesMinimizeOptions {
            Section {
                if settings.flipAction == .minimize {
                    Picker(L10n.string("behavior.minimize_scope.title"), selection: $settings.minimizeScope) {
                        ForEach(MinimizeScope.allCases) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.menu)
                }
                settingsToggleRow(symbol: "square.stack", title: L10n.string("behavior.restore_all_minimized.title"),
                                  subtitle: L10n.string("behavior.restore_all_minimized.subtitle"),
                                  isOn: $settings.restoreAllMinimizedOnClick)
                settingsToggleRow(symbol: "rectangle.split.3x1", title: L10n.string("behavior.current_space_only.title"),
                                  subtitle: L10n.string("behavior.current_space_only.subtitle"),
                                  isOn: $settings.currentSpaceOnly)
                settingsToggleRow(symbol: "eye.slash", title: L10n.string("behavior.fallback_hide.title"),
                                  subtitle: L10n.string("behavior.fallback_hide.subtitle"),
                                  isOn: $settings.fallbackToHideOnNonMinimizable)
            } header: {
                Label(L10n.string("behavior.section.minimize"), systemImage: "macwindow")
            }
        }
    }

    private var settingsHotKeyFeedback: ShortcutConflictResult? {
        // 重置默认组合失败时，即便之前已关闭快捷键，也需要说明原因。
        if recorder.feedbackResult.severity != .none { return recorder.feedbackResult }
        guard settings.enableSettingsHotKey, settings.settingsHotKey != nil else { return nil }
        return appState.hotKeyRegistrationError.map { ShortcutConflictResult(severity: .blocking, message: $0) }
    }

    private var shortcuts: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    SettingsRowIcon(symbol: "keyboard")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.string("shortcuts.global_settings.title"))
                            .font(.body)
                        Text(L10n.string(settings.settingsHotKey == nil && settings.enableSettingsHotKey
                             ? "shortcuts.global_settings.unset" : "shortcuts.global_settings.subtitle"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    ShortcutRecorderButton(
                        keys: settings.settingsHotKey?.keycapSymbols ?? [],
                        placeholder: L10n.string("shortcuts.placeholder.not_set"),
                        isRecording: recorder.isRecordingGlobalHotKey,
                        recordingHint: recorder.liveModifierPreview.isEmpty
                            ? L10n.string("shortcuts.recording.combo")
                            : "\(recorder.liveModifierPreview.compactSymbols) + ?"
                    ) { recorder.toggleRecording() }
                    .disabled(!settings.enableSettingsHotKey)
                    if settings.settingsHotKey != nil {
                        Button { recorder.clearGlobalSettingsHotKey() } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(L10n.string("shortcuts.clear.global_hotkey"))
                        .help(L10n.string("shortcuts.clear.global_hotkey"))
                        .buttonStyle(.borderless)
                        .disabled(!settings.enableSettingsHotKey)
                    }
                    Toggle(L10n.string("shortcuts.global_settings.title"), isOn: $settings.enableSettingsHotKey)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                if let feedback = settingsHotKeyFeedback {
                    ShortcutFeedbackBanner(result: feedback)
                        .padding(.leading, 32)
                }
            }
            .padding(.vertical, 2)
        } header: {
            HStack {
                Text(L10n.string("shortcuts.section.global"))
                Spacer()
                Button(L10n.string("action.reset_shortcut")) {
                    recorder.stopRecording()
                    navigation.showingShortcutReset = true
                }
                .buttonStyle(.link)
                .font(.callout)
                .alert(L10n.string("reset.shortcuts.title"), isPresented: $navigation.showingShortcutReset) {
                    Button(L10n.string("rules.cancel"), role: .cancel) {}
                    Button(L10n.string("action.reset_shortcut"), role: .destructive) {
                        recorder.resetGlobalSettingsHotKey()
                    }
                } message: {
                    Text(L10n.format("reset.shortcuts.message", KeyCombo.defaultSettingsHotKey.displayString))
                }
            }
        } footer: {
            Text(L10n.string("shortcuts.footer"))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 通用与状态栏

    private var menuBarHint: String {
        if settings.enableSettingsHotKey, let key = settings.settingsHotKey {
            if appState.hotKeyRegistrationError != nil {
                return L10n.string("general.hide_menubar.subtitle.occupied")
            }
            return L10n.format("general.hide_menubar.subtitle.hotkey", key.displayString)
        }
        return L10n.string(settings.showInDock
            ? "general.hide_menubar.subtitle.dock"
            : "general.hide_menubar.subtitle.no_hotkey")
    }

    @ViewBuilder private var generalSection: some View {
        Section {
            HStack(spacing: 10) {
                AppBrandIconView(size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string("app.name")).font(.headline)
                    if let appVersionText { Text(appVersionText).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                Button(L10n.string("action.quit_app")) { appState.quitApp() }
                    .help(L10n.string("general.quit.subtitle"))
            }
        }
        Section {
            languageSelectorRow

            settingsToggleRow(
                symbol: "power",
                title: L10n.string("general.launch_at_login.title"),
                subtitle: launchAtLogin.lastErrorMessage ?? L10n.string(launchAtLogin.needsApproval
                    ? "general.launch_at_login.pending" : "general.launch_at_login.subtitle"),
                subtitleIsError: launchAtLogin.lastErrorMessage != nil,
                link: loginItemsLink,
                isOn: launchAtLoginBinding
            )

            settingsToggleRow(
                symbol: "menubar.rectangle",
                title: L10n.string("settings.show_menubar"),
                subtitle: menuBarHint,
                subtitleIsError: settings.enableSettingsHotKey && appState.hotKeyRegistrationError != nil,
                link: settings.enableSettingsHotKey && appState.hotKeyRegistrationError != nil
                    ? editShortcutsLink : nil,
                isOn: Binding(get: { !settings.hideStatusBarIcon }, set: { settings.hideStatusBarIcon = !$0 })
            )

            settingsToggleRow(
                symbol: "dock.rectangle",
                title: L10n.string("general.show_dock.title"),
                subtitle: L10n.string("general.show_dock.subtitle"),
                isOn: $settings.showInDock
            )
        }
    }

    private var languageSelectorRow: some View {
        let isSystem = settings.appLanguage == L10n.systemLanguageOption
        let currentSystemName = L10n.nativeDisplayName(forLocalization: L10n.systemResolvedLanguageCode)
        let subtitle = isSystem
            ? L10n.format("general.language.subtitle.system", currentSystemName)
            : L10n.string("general.language.subtitle.manual")

        return HStack(spacing: 10) {
            SettingsRowIcon(symbol: "globe")
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.string("general.language.title"))
                    .font(.body)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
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
            .frame(width: 142)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Persistent service controls

    private var statusAction: RowLink? {
        switch status {
        case .permissionNeeded:
            return (L10n.string("action.authorize"), { appState.openPermissionOnboarding() })
        case .stopped:
            return (L10n.string("action.retry"), { appState.onRetry?() })
        case .running, .paused: return nil
        }
    }

    private var settingsFooter: some View {
        HStack(spacing: 10) {
            if appState.isAccessibilityTrusted {
                Toggle(L10n.string("behavior.enable.title"), isOn: $settings.isEnabled)
                    .toggleStyle(.switch)
                    .accessibilityLabel(L10n.string("behavior.enable.title"))
                    .help(settings.isEnabled ? L10n.string("popover.toggle.pause_help") : L10n.string("popover.toggle.resume_help"))
                Divider().frame(height: 14)
            }
            Label(status.title, systemImage: status.symbol)
                .labelStyle(StatusLabelStyle(color: Color(nsColor: status.color)))
            if let link = statusAction {
                Button(link.title, action: link.action)
            }
            Spacer(minLength: 4)
            Button(L10n.string("action.reset_all_defaults") + "…") {
                recorder.stopRecording()
                navigation.showingReset = true
            }
            .fixedSize()
            .help(L10n.string("action.reset_app_help"))
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private struct StatusLabelStyle: LabelStyle {
        let color: Color
        @Environment(\.interfaceDisplay) private var display

        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 5) {
                configuration.icon.foregroundStyle(display.highContrast ? Color.primary : color)
                configuration.title
            }
        }
    }

    private func settingsToggleRow(
        symbol: String,
        title: String,
        subtitle: String?,
        subtitleIsError: Bool = false,
        link: RowLink? = nil,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            SettingsRowIcon(symbol: symbol)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.body)
                if let subtitle = subtitle, !subtitle.isEmpty {
                    Group {
                        if subtitleIsError {
                            Label(subtitle, systemImage: "exclamationmark.triangle.fill")
                                .labelStyle(StatusLabelStyle(color: .orange))
                        } else {
                            Text(subtitle).foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let link {
                    Button(link.title, action: link.action)
                        .buttonStyle(.link)
                        .font(.callout)
                        .padding(.top, 3)
                }
            }
            Spacer(minLength: 10)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityHint(subtitle ?? "")
        }
        .padding(.vertical, 2)
    }
}
