import AppKit
import Combine
import DockFlipCore
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case general, behavior, rules, about

    var title: String { L10n.string("tab." + rawValue) }
    var identifier: NSToolbarItem.Identifier { .init(rawValue) }
    var symbol: String {
        switch self {
        case .behavior: return "dock.rectangle"
        case .rules: return "square.grid.2x2"
        case .general: return "gearshape"
        case .about: return "info.circle"
        }
    }
}

@MainActor
final class SettingsNavigationState: ObservableObject {
    private let defaults: UserDefaults?
    private static let paneKey = "dockflip.selectedSettingsPane"

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let saved = defaults?.string(forKey: Self.paneKey)
        // The single global shortcut moved to General. Honor the old selection on upgrade.
        selectedTab = saved == "shortcuts" ? .general : saved.flatMap(SettingsTab.init(rawValue:)) ?? .behavior
    }

    @Published var selectedTab: SettingsTab {
        didSet {
            if selectedTab != oldValue { defaults?.set(selectedTab.rawValue, forKey: Self.paneKey) }
        }
    }
    @Published var showingShortcutReset = false
    @Published var showingReset = false
    @Published var showingMinimizeRules = false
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
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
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
        setContentSize(view.paneSize)
        refreshLabels()

        view.navigation.$selectedTab.removeDuplicates().dropFirst()
            // Wait for @Published to commit the new pane before resizing lays out SwiftUI.
            .receive(on: RunLoop.main)
            .sink { [weak self] tab in
                self?.selectPane(tab)
            }
            .store(in: &observers)
        // Only these options can change the behavior pane's natural height.
        view.settings.$flipAction.removeDuplicates().dropFirst().map { _ in () }
            .merge(with: view.settings.$applicationRules.dropFirst().map { _ in () },
                   view.navigation.$showingMinimizeRules.removeDuplicates().dropFirst().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self, self.pane.navigation.selectedTab == .behavior else { return }
                self.resizePane()
            }
            .store(in: &observers)
        view.launchAtLogin.objectWillChange
            .merge(with: view.appState.$hotKeyRegistrationError.removeDuplicates().dropFirst().map { _ in () },
                   view.settings.$hideStatusBarIcon.removeDuplicates().dropFirst().map { _ in () },
                   view.appState.$isEventTapRunning.removeDuplicates().dropFirst().map { _ in () },
                   view.settings.$isEnabled.removeDuplicates().dropFirst().map { _ in () },
                   view.recorder.$feedbackResult.dropFirst().map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self, self.pane.navigation.selectedTab == .general else { return }
                self.resizePane()
            }
            .store(in: &observers)
        view.settings.$appLanguage.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.pane.recorder.stopRecording()
                self?.refreshLabels()
            }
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
        if tab != .general { pane.recorder.stopRecording() }
        resizePane(tab)
    }

    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval {
        min(0.16, super.animationResizeTime(newFrame))
    }

    private func resizePane(_ selected: SettingsTab? = nil) {
        let tab = selected ?? pane.navigation.selectedTab
        // 分组表单能够滚动。规则页的搜索框、添加按钮和说明在列表外，需要为它们保留空间。
        let top = frame.maxY
        let minimum = NSSize(width: 560, height: tab == .rules ? 260 : 128)
        if contentMinSize != minimum { contentMinSize = minimum }
        var size = manualSize ?? pane.size(for: tab)
        size.height = max(size.height, minimum.height)
        var next = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        guard abs(next.height - frame.height) > 0.5 || abs(next.width - frame.width) > 0.5 ||
              abs(frame.maxY - top) > 0.5 else { return }
        next.origin = NSPoint(x: frame.minX, y: top - next.height)
        if let screen {
            // A short pane may have been moved near the Dock before it expands.
            let visible = screen.visibleFrame
            next.size.height = min(next.height, visible.height)
            next.origin.y = max(visible.minY, top - next.height)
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
    @Environment(\.interfaceDisplay) private var display

    private var fade: Animation? { display.reduceMotion ? nil : .easeInOut(duration: 0.14) }
    private var transition: AnyTransition { display.reduceMotion ? .identity : .opacity }

    private typealias RowLink = (title: String, action: () -> Void)

    private var loginItemsLink: RowLink? {
        guard launchAtLogin.needsApproval || launchAtLogin.lastErrorMessage != nil else { return nil }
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

    private var minimizeRuleCount: Int {
        // Smart Minimize uses its own fixed scope and restore policy.
        settings.applicationRules.reduce(into: 0) { count, rule in
            if rule.behavior == .minimizeAll || rule.behavior == .minimizeFront { count += 1 }
        }
    }

    private var listenerStopped: Bool {
        settings.isEnabled && !appState.isEventTapRunning
    }

    var paneSize: NSSize { size(for: navigation.selectedTab) }

    func size(for tab: SettingsTab) -> NSSize {
        let height: CGFloat
        switch tab {
        case .behavior:
            if settings.flipAction == .minimize { height = 308 }
            else if minimizeRuleCount > 0 { height = navigation.showingMinimizeRules ? 302 : 196 }
            else { height = 128 }
        case .rules: height = 384
        case .general:
            let loginHint: CGFloat = launchAtLogin.lastErrorMessage != nil ? 52 : (launchAtLogin.needsApproval ? 20 : 0)
            let shortcutHint: CGFloat = settingsHotKeyFeedback == nil ? 0 : 28
            height = 388 + loginHint + shortcutHint + (settings.hideStatusBarIcon ? 20 : 0) + (listenerStopped ? 20 : 0)
        case .about: height = 188
        }
        return NSSize(width: 680, height: height)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                switch navigation.selectedTab {
                case .behavior:
                    // Keep the segmented picker in place while the hint and options crossfade.
                    Form { behavior }.animation(fade, value: settings.flipAction)
                case .rules: ApplicationRulesView(settings: settings)
                case .general: Form { generalSection }
                case .about: Form { AboutView(version: appVersionText) }
                }
            }
            .formStyle(.grouped)
            .id(navigation.selectedTab)
            .transition(transition)
        }
        .animation(fade, value: navigation.selectedTab)
        .id(settings.appLanguage)
        .onDisappear { recorder.stopRecording() }
        .alert(L10n.string(settings.applicationRules.isEmpty ? "settings.reset.title" : "rules.reset.title"),
               isPresented: $navigation.showingReset) {
            Button(L10n.string("rules.cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button(L10n.string(settings.applicationRules.isEmpty ? "action.reset_all_defaults" : "rules.reset.confirm"),
                   role: .destructive) {
                settings.resetToDefaults(resetHotKey: false)
                recorder.resetGlobalSettingsHotKey()
            }
        } message: {
            Text(settings.applicationRules.isEmpty
                 ? L10n.string("action.reset_app_help")
                 : L10n.format("rules.reset.details", String(settings.applicationRules.count)))
        }
    }

    @ViewBuilder private var behavior: some View {
        Section {
            HStack(spacing: 10) {
                SettingsRowIcon(symbol: SettingsTab.behavior.symbol)
                Text(L10n.string("rules.default.action")).accessibilityHidden(true)
                Spacer()
                Picker(L10n.string("rules.default.action"), selection: $settings.defaultBehavior) {
                    ForEach([ApplicationBehavior.hide, .minimizeAll, .minimizeFront]) { action in
                        Text(action.title).tag(action)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .padding(.vertical, 2)
        } footer: {
            Text(L10n.string(settings.flipAction == .hide ? "behavior.hint.hide" : "behavior.hint.restore"))
                .fixedSize(horizontal: false, vertical: true)
                .id(settings.flipAction)
                .transition(transition)
        }
        if settings.flipAction == .minimize {
            Section { minimizeOptions }
                .transition(transition)
        } else {
            let count = minimizeRuleCount
            if count > 0 {
                Section {
                    DisclosureGroup(isExpanded: $navigation.showingMinimizeRules) {
                        minimizeOptions
                    } label: {
                        Text(L10n.format("behavior.minimize_rules", String(count)))
                    }
                }
                .transition(transition)
            }
        }
    }

    @ViewBuilder private var minimizeOptions: some View {
        settingsToggleRow(symbol: "square.stack", title: L10n.string("behavior.restore_all_minimized.title"),
                          hint: L10n.string("behavior.restore_all_minimized.subtitle"),
                          isOn: $settings.restoreAllMinimizedOnClick)
        settingsToggleRow(symbol: "rectangle.split.3x1", title: L10n.string("behavior.current_space_only.title"),
                          subtitle: L10n.string("behavior.current_space_only.subtitle"),
                          isOn: $settings.currentSpaceOnly)
        settingsToggleRow(symbol: "eye.slash", title: L10n.string("behavior.fallback_hide.title"),
                          hint: L10n.string("behavior.fallback_hide.subtitle"),
                          isOn: $settings.fallbackToHideOnNonMinimizable)
    }

    private var settingsHotKeyFeedback: ShortcutConflictResult? {
        // 重置默认组合失败时，即便之前已关闭快捷键，也需要说明原因。
        if recorder.feedbackResult.severity != .none { return recorder.feedbackResult }
        guard settings.enableSettingsHotKey, settings.settingsHotKey != nil else { return nil }
        return appState.hotKeyRegistrationError.map { ShortcutConflictResult(severity: .blocking, message: $0) }
    }

    private var shortcutRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                let title = L10n.string("shortcuts.global_settings.title")
                if settings.settingsHotKey != nil {
                    labeledSwitch(symbol: "keyboard", title: title, isOn: $settings.enableSettingsHotKey)
                        .disabled(recorder.isRecordingGlobalHotKey && !settings.enableSettingsHotKey)
                } else {
                    SettingsRowIcon(symbol: "keyboard")
                    Text(title).accessibilityHidden(true)
                    Spacer(minLength: 8)
                }
                if recorder.isRecordingGlobalHotKey {
                    if settings.settingsHotKey != nil {
                        Button(L10n.string("shortcuts.clear.global_hotkey")) { recorder.clearGlobalSettingsHotKey() }
                            .buttonStyle(.link)
                    }
                } else if settings.settingsHotKey != .defaultSettingsHotKey {
                    Button(L10n.string("action.reset_shortcut") + "…") {
                        navigation.showingShortcutReset = true
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                    .alert(L10n.string("reset.shortcuts.title"), isPresented: $navigation.showingShortcutReset) {
                        Button(L10n.string("rules.cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
                        Button(L10n.string("action.reset_shortcut"), role: .destructive) {
                            recorder.resetGlobalSettingsHotKey()
                        }
                    } message: {
                        Text(L10n.format("reset.shortcuts.message", KeyCombo.defaultSettingsHotKey.displayString))
                    }
                }
                ShortcutRecorderButton(
                    keys: settings.settingsHotKey?.keycapSymbols ?? [],
                    placeholder: L10n.string("shortcuts.placeholder.not_set"),
                    isRecording: recorder.isRecordingGlobalHotKey,
                    enabled: settings.enableSettingsHotKey,
                    recordingHint: recorder.liveModifierPreview.isEmpty
                        ? L10n.string("shortcuts.recording.combo")
                        : "\(recorder.liveModifierPreview.compactSymbols) + ?"
                ) { recorder.toggleRecording() }
            }
            if let feedback = settingsHotKeyFeedback {
                ShortcutFeedbackBanner(result: feedback)
                    .padding(.leading, 32)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 通用

    private var menuBarHint: String {
        if settings.enableSettingsHotKey, appState.hotKeyRegistrationError == nil, let key = settings.settingsHotKey {
            return L10n.format("general.hide_menubar.subtitle.hotkey", key.displayString)
        }
        return L10n.string(settings.showInDock
            ? "general.hide_menubar.subtitle.dock"
            : "general.hide_menubar.subtitle.no_hotkey")
    }

    @ViewBuilder var generalSection: some View {
        Section {
            settingsToggleRow(
                symbol: "power",
                title: L10n.string("behavior.enable.title"),
                subtitle: listenerStopped ? L10n.string("status.stopped") : nil,
                subtitleIsError: listenerStopped,
                link: listenerStopped ? (L10n.string("action.retry"), { appState.onRetry?() }) : nil,
                isOn: $settings.isEnabled
            )

            settingsToggleRow(
                symbol: "person.crop.circle",
                title: L10n.string("general.launch_at_login.title"),
                subtitle: launchAtLogin.lastErrorMessage ?? (launchAtLogin.needsApproval
                    ? L10n.string("general.launch_at_login.pending") : nil),
                subtitleIsError: launchAtLogin.lastErrorMessage != nil,
                link: loginItemsLink,
                isOn: launchAtLoginBinding
            )

            settingsToggleRow(
                symbol: "menubar.rectangle",
                title: L10n.string("settings.show_menubar"),
                subtitle: settings.hideStatusBarIcon ? menuBarHint : nil,
                hint: menuBarHint,
                isOn: Binding(get: { !settings.hideStatusBarIcon }, set: { settings.hideStatusBarIcon = !$0 })
            )

            settingsToggleRow(
                symbol: "dock.rectangle",
                title: L10n.string("general.show_dock.title"),
                hint: L10n.string("general.show_dock.subtitle"),
                isOn: $settings.showInDock
            )
        }
        Section {
            languageSelectorRow
            shortcutRow
        } footer: {
            HStack {
                if settings.hideStatusBarIcon {
                    Button(L10n.string("action.quit_app")) { appState.quitApp() }
                        .help(L10n.string("general.quit.subtitle"))
                }
                Spacer()
                Button(L10n.string("action.reset_all_defaults") + "…") {
                    recorder.stopRecording()
                    navigation.showingReset = true
                }
                .help(L10n.string("action.reset_app_help"))
            }
            .controlSize(.small)
            .padding(.top, 8)
        }
    }

    private var languageSelectorRow: some View {
        HStack(spacing: 10) {
            SettingsRowIcon(symbol: "globe")
            Text(L10n.string("general.language.title")).accessibilityHidden(true)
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
            .help(settings.appLanguage == L10n.systemLanguageOption
                ? L10n.format("general.language.subtitle.system", L10n.nativeDisplayName(forLocalization: L10n.systemResolvedLanguageCode))
                : L10n.string("general.language.subtitle.manual"))
        }
        .padding(.vertical, 2)
    }

    private func labeledSwitch(symbol: String, title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                SettingsRowIcon(symbol: symbol)
                Text(title)
                Spacer(minLength: 10)
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.switch)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }

    @ViewBuilder private func settingsToggleRow(
        symbol: String,
        title: String,
        subtitle: String? = nil,
        subtitleIsError: Bool = false,
        hint: String? = nil,
        link: RowLink? = nil,
        isOn: Binding<Bool>
    ) -> some View {
        let row = VStack(alignment: .leading, spacing: 1) {
            labeledSwitch(symbol: symbol, title: title, isOn: isOn)
                .accessibilityHint(subtitle ?? hint ?? "")
            if let subtitle, !subtitle.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if subtitleIsError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(display.highContrast ? Color.primary : .orange)
                            .accessibilityHidden(true)
                    }
                    Text(subtitle)
                        .foregroundStyle(subtitleIsError ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                    if let link {
                        Button(link.title, action: link.action)
                            .buttonStyle(.link)
                            .fixedSize()
                    }
                }
                .font(.callout)
                .padding(.leading, 32)
            }
        }
        .padding(.vertical, 2)

        if let hint { row.help(hint) } else { row }
    }
}
