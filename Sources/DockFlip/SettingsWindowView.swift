import AppKit
import Combine
import DockFlipCore
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case behavior, rules, shortcuts, general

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
    @Published var selectedTab: SettingsTab = .behavior
    @Published var showingReset = false
}

/// 使用系统偏好设置工具栏。切换面板时保持窗口顶边位置，避免工具栏在指针下移动。
@MainActor
final class SettingsWindow: NSWindow, NSToolbarDelegate {
    private let pane: SettingsWindowView
    private var observers = Set<AnyCancellable>()

    init(view: SettingsWindowView) {
        pane = view
        super.init(contentRect: NSRect(origin: .zero, size: view.paneSize),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        contentViewController = controller
        let bar = NSToolbar(identifier: "DockFlip.Settings")
        bar.allowsUserCustomization = false
        bar.autosavesConfiguration = false
        bar.displayMode = .iconAndLabel
        bar.delegate = self
        toolbarStyle = .preference
        toolbar = bar
        showsToolbarButton = false
        setContentSize(view.paneSize)
        refreshLabels()

        view.navigation.$selectedTab.removeDuplicates().dropFirst()
            // Wait for @Published to commit the new pane before resizing lays out SwiftUI.
            .receive(on: RunLoop.main)
            .sink { [weak self] tab in
                self?.selectPane(tab)
            }
            .store(in: &observers)
        view.settings.objectWillChange.merge(with: view.launchAtLogin.objectWillChange)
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
                item.label = tab.title
                item.paletteLabel = tab.title
            }
        }
    }

    private func selectPane(_ tab: SettingsTab) {
        title = tab.title
        toolbar?.selectedItemIdentifier = tab.identifier
        if tab != .shortcuts { pane.recorder.stopRecording() }
        resizePane(tab)
    }

    private func resizePane(_ selected: SettingsTab? = nil) {
        let size = pane.size(for: selected ?? pane.navigation.selectedTab)
        var next = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        guard abs(next.height - frame.height) > 0.5 || abs(next.width - frame.width) > 0.5 else { return }
        next.origin = NSPoint(x: frame.minX, y: frame.maxY - next.height)
        if let screen {
            // A short pane may have been moved near the Dock before it expands.
            let visible = screen.visibleFrame
            next.origin.y = max(visible.minY, next.origin.y)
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
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
        item.target = self
        item.action = #selector(switchPane(_:))
        return item
    }

    @objc private func switchPane(_ item: NSToolbarItem) {
        guard let tab = SettingsTab(rawValue: item.itemIdentifier.rawValue) else { return }
        pane.navigation.selectedTab = tab
    }
}

struct SettingsWindowView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: DockFlipSettings
    @ObservedObject var launchAtLogin: LaunchAtLoginManager
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var recorder: ShortcutRecorderController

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
            if settings.flipAction == .minimize { height = 444 }
            else { height = usesMinimizeOptions ? 406 : 196 }
        case .rules: height = 438
        case .shortcuts: height = 228
        case .general: height = 386 + (launchAtLogin.needsApproval || launchAtLogin.lastErrorMessage != nil ? 50 : 0)
        }
        return NSSize(width: 560, height: height)
    }

    var body: some View {
        Group {
            switch navigation.selectedTab {
            case .behavior: Form { behavior }
            case .rules: ApplicationRulesView(settings: settings)
            case .shortcuts: Form { shortcuts }
            case .general: Form { general }
            }
        }
        .id(settings.appLanguage)
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .onDisappear { recorder.stopRecording() }
        .alert(L10n.string(settings.applicationRules.isEmpty ? "settings.reset.title" : "rules.reset.title"),
               isPresented: $navigation.showingReset) {
            Button(L10n.string("rules.cancel"), role: .cancel) {}
            Button(L10n.string(settings.applicationRules.isEmpty ? "action.reset_all_defaults" : "rules.reset.confirm"),
                   role: .destructive) {
                settings.resetToDefaults(resetHotKey: false)
                if !recorder.resetGlobalSettingsHotKey() { navigation.selectedTab = .shortcuts }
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
                AppBrandIconView(size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DockFlip").font(.headline)
                    HStack(spacing: 4) {
                        Image(systemName: status.symbol)
                            .foregroundStyle(Color(nsColor: status.color))
                            .accessibilityHidden(true)
                        Text(status.title)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if status == .permissionNeeded {
                    Button(L10n.string("action.grant_permission")) { appState.openPermissionOnboarding() }
                        .buttonStyle(.borderedProminent)
                } else {
                    if status == .stopped {
                        Button(L10n.string("action.retry")) { appState.onRetry?() }
                    }
                    Toggle(L10n.string("behavior.enable.title"), isOn: $settings.isEnabled)
                        .labelsHidden()
                        .help(L10n.string(settings.isEnabled ? "menu.pause" : "menu.resume"))
                }
            }
        }

        Section {
            Picker(selection: $settings.flipAction) {
                ForEach(FlipAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            } label: {
                Text(L10n.string("rules.default.action"))
            }
            .pickerStyle(.segmented)
        } footer: {
            Text(L10n.string(settings.flipAction == .hide ? "settings.action.hide" : "settings.action.minimize"))
                .fixedSize(horizontal: false, vertical: true)
        }
        if usesMinimizeOptions {
            Section(L10n.string("behavior.section.minimize")) {
                if settings.flipAction == .minimize {
                    Picker(L10n.string("behavior.minimize_scope.title"), selection: $settings.minimizeScope) {
                        ForEach(MinimizeScope.allCases) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.menu)
                }
                option("behavior.restore_all_minimized", $settings.restoreAllMinimizedOnClick)
                option("behavior.current_space_only", $settings.currentSpaceOnly)
                option("behavior.fallback_hide", $settings.fallbackToHideOnNonMinimizable)
            }
        }
    }

    private func option(_ key: String, _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            Text(L10n.string(key + ".title"))
            Text(L10n.string(key + ".subtitle"))
        }
    }

    @ViewBuilder private var shortcuts: some View {
        Section {
            Toggle(L10n.string("general.section.shortcut"), isOn: $settings.enableSettingsHotKey)
            LabeledContent(L10n.string("shortcuts.global_settings.title")) {
                HStack(spacing: 8) {
                    ShortcutRecorderButton(
                        keys: settings.settingsHotKey?.keycapSymbols ?? [],
                        placeholder: L10n.string("shortcuts.placeholder.not_set"),
                        isRecording: recorder.isRecordingGlobalHotKey,
                        recordingHint: recorder.liveModifierPreview.isEmpty
                            ? L10n.string("shortcuts.recording.combo")
                            : "\(recorder.liveModifierPreview.compactSymbols) + ?"
                    ) { recorder.toggleRecording() }
                    if settings.settingsHotKey != nil {
                        Button { recorder.clearGlobalSettingsHotKey() } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel(L10n.string("shortcuts.clear.global_hotkey"))
                        .help(L10n.string("shortcuts.clear.global_hotkey"))
                        .buttonStyle(.borderless)
                    }
                }
            }
            .disabled(!settings.enableSettingsHotKey)
        } footer: {
            if recorder.feedbackResult.severity != .none {
                ShortcutFeedbackBanner(result: recorder.feedbackResult)
            } else if settings.enableSettingsHotKey, settings.settingsHotKey != nil,
                      let error = appState.hotKeyRegistrationError {
                ShortcutFeedbackBanner(result: ShortcutConflictResult(severity: .blocking, message: error))
            } else {
                Text(L10n.string(recorder.isRecordingGlobalHotKey ? "shortcuts.recording.cancel" : "settings.shortcut.hint"))
            }
        }
        HStack {
            Spacer()
            Button(L10n.string("action.reset_shortcut")) { recorder.resetGlobalSettingsHotKey() }
        }
        .listRowBackground(Color.clear)
    }

    @ViewBuilder private var general: some View {
        Section {
            Toggle(L10n.string("general.launch_at_login.title"), isOn: Binding(
                get: { launchAtLogin.isRequested }, set: { launchAtLogin.setEnabled($0) }
            ))
            if let error = launchAtLogin.lastErrorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
            }
            if launchAtLogin.needsApproval {
                LabeledContent(L10n.string("general.launch_at_login.pending")) {
                    Button(L10n.string("general.launch_at_login.open")) { launchAtLogin.openLoginItems() }
                }
            }
            Picker(L10n.string("general.language.title"), selection: $settings.appLanguage) {
                Text(L10n.format("general.language.subtitle.system",
                                 L10n.nativeDisplayName(forLocalization: L10n.systemResolvedLanguageCode)))
                    .tag(L10n.systemLanguageOption)
                Divider()
                ForEach(L10n.bundledLanguageOptions) { option in
                    Text(option.displayName).tag(option.code)
                }
            }
            .pickerStyle(.menu)
        }
        Section(L10n.string("general.section.appearance")) {
            Toggle(isOn: Binding(get: { !settings.hideStatusBarIcon }, set: { settings.hideStatusBarIcon = !$0 })) {
                Text(L10n.string("settings.show_menubar"))
                if let hotKey = settings.settingsHotKey, settings.enableSettingsHotKey, appState.hotKeyRegistrationError == nil {
                    Text(L10n.format("general.hide_menubar.subtitle.hotkey", hotKey.displayString))
                } else {
                    Text(L10n.string("general.hide_menubar.subtitle.no_hotkey"))
                }
            }
            option("general.show_dock", $settings.showInDock)
        }
        HStack {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            Text(verbatim: version.map { "DockFlip \($0)" } ?? "DockFlip")
                .font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button(L10n.string("action.reset_all_defaults") + "…") { navigation.showingReset = true }
                .help(L10n.string("action.reset_app_help"))
            Button(L10n.string("action.quit_app")) { appState.quitApp() }
        }
        .listRowBackground(Color.clear)
    }
}
