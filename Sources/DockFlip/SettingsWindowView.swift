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
    @Published var showingReset = false
    @Published var showingMinimizeRules = false
}

/// 监听分组表单内真实文档高度，自动驱动设置窗口上下放缩，不再依赖手写像素高度。
@MainActor
final class SettingsHostingController<Content: View>: NSHostingController<Content> {
    var onContentHeightChanged: ((CGFloat) -> Void)?
    private weak var observedDocument: NSView?

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if let height = refreshScrollViewAndMeasure() {
            onContentHeightChanged?(height)
        }
    }

    func measuredContentHeight() -> CGFloat? {
        view.layoutSubtreeIfNeeded()
        return refreshScrollViewAndMeasure()
    }

    private func refreshScrollViewAndMeasure() -> CGFloat? {
        let scrollView = findActiveScrollView(in: view)
        syncDocumentObserver(for: scrollView)
        return contentHeight(for: scrollView)
    }

    private func syncDocumentObserver(for scrollView: NSScrollView?) {
        let document = scrollView?.documentView
        guard document !== observedDocument else { return }
        if let previous = observedDocument {
            // 临时隐藏时不测量，但保留监听，重新显示同一文档时可能没有布局回调。
            if document == nil, previous.isDescendant(of: view), previous.isHiddenOrHasHiddenAncestor { return }
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: previous)
        }
        observedDocument = document
        guard let document else { return }
        document.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(documentFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: document
        )
    }

    @objc private func documentFrameDidChange(_ notification: Notification) {
        // 旧滚动视图即便尚未隐藏或移除，也可能已被新视图取代；始终以当前活动滚动视图为准。
        let scrollView = findActiveScrollView(in: view)
        let previousDocument = observedDocument
        syncDocumentObserver(for: scrollView)
        guard let height = contentHeight(for: scrollView) else { return }
        if let sender = notification.object as? NSView,
           sender !== observedDocument,
           previousDocument === observedDocument {
            return
        }
        onContentHeightChanged?(height)
    }

    private func contentHeight(for scrollView: NSScrollView?) -> CGFloat? {
        guard let scrollView, let document = scrollView.documentView else { return nil }
        let height = document.frame.height + scrollView.contentInsets.top + scrollView.contentInsets.bottom
        return height.isFinite && height > 1 ? ceil(height) : nil
    }

    private func findActiveScrollView(in root: NSView) -> NSScrollView? {
        func search(_ current: NSView) -> NSScrollView? {
            if let scrollView = current as? NSScrollView {
                return scrollView.isHiddenOrHasHiddenAncestor ? nil : scrollView
            }
            for subview in current.subviews.reversed() {
                if let match = search(subview) { return match }
            }
            return nil
        }
        return search(root)
    }
}

/// 使用系统偏好设置工具栏。切换面板或内容高度变化时保持窗口顶边位置，避免工具栏在指针下移动。
@MainActor
final class SettingsWindow: NSWindow, NSToolbarDelegate {
    static let defaultWidth: CGFloat = 620
    static let minimumWidth: CGFloat = 580
    static let minimumHeight: CGFloat = 90
    static let maximumAutoHeight: CGFloat = 580

    private let pane: SettingsWindowView
    private let hostingController: SettingsHostingController<AnyView>
    private var observers = Set<AnyCancellable>()
    private var lastMeasuredHeight: CGFloat = 220
    private var lastAppliedAutoHeight: CGFloat = 220
    private var manualHeight: CGFloat?
    private var resizePending = false

    func handleLiveResizeEnded() {
        let currentHeight = contentRect(forFrameRect: frame).height
        if abs(currentHeight - lastAppliedAutoHeight) > 1.5 {
            manualHeight = currentHeight
        } else {
            // 仅调整了宽度时重新测量，适配换行后的真实高度。
            manualHeight = nil
            scheduleFit()
        }
    }

    func fitContentNow() {
        fitContent(animated: false)
    }

    init(view: SettingsWindowView) {
        pane = view
        let controller = SettingsHostingController(rootView: AnyView(view))
        controller.sizingOptions = []
        hostingController = controller
        let initialSize = NSSize(width: Self.defaultWidth, height: 220)
        super.init(contentRect: NSRect(origin: .zero, size: initialSize),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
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
        contentMinSize = NSSize(width: Self.minimumWidth, height: Self.minimumHeight)
        setContentSize(initialSize)
        refreshLabels()

        // 首次显示前同步测量真实内容高度，避免首次弹出时窗口跳动。
        layoutIfNeeded()
        if let initial = controller.measuredContentHeight() {
            lastMeasuredHeight = initial
            applyHeight(initial, animated: false)
        }

        controller.onContentHeightChanged = { [weak self] height in
            self?.handleMeasuredHeight(height)
        }

        view.navigation.$selectedTab.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] tab in
                guard let self else { return }
                self.manualHeight = nil
                self.selectPane(tab)
            }
            .store(in: &observers)
        view.settings.$appLanguage.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.manualHeight = nil
                self.pane.recorder.stopRecording()
                self.refreshLabels()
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
        scheduleFit()
    }

    private func shouldAutoFit(for height: CGFloat) -> Bool {
        guard let manual = manualHeight else { return true }
        if height < manual - 1 {
            manualHeight = nil
            return true
        }
        return false
    }

    private func fitContent(animated: Bool) {
        resizePending = false
        guard !inLiveResize else { return }
        if let latest = hostingController.measuredContentHeight() {
            lastMeasuredHeight = latest
        }
        guard shouldAutoFit(for: lastMeasuredHeight) else { return }
        applyHeight(lastMeasuredHeight, animated: animated)
    }

    private func handleMeasuredHeight(_ height: CGFloat) {
        lastMeasuredHeight = height
        guard !inLiveResize, shouldAutoFit(for: height) else { return }
        scheduleFit()
    }

    private func scheduleFit() {
        guard !resizePending else { return }
        resizePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.fitContent(animated: self.isVisible)
        }
    }

    private func applyHeight(_ measured: CGFloat, animated: Bool) {
        let top = frame.maxY
        let chromeHeight = frameRect(forContentRect: .zero).height
        let visibleFrame = screen?.visibleFrame
        let screenMaxContent = visibleFrame.map { max(Self.minimumHeight, $0.height - chromeHeight) } ?? Self.maximumAutoHeight
        let targetHeight = min(max(measured, Self.minimumHeight), min(Self.maximumAutoHeight, screenMaxContent))
        let currentWidth = max(Self.minimumWidth, contentRect(forFrameRect: frame).width)
        var next = frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: currentWidth, height: targetHeight)))
        next.origin = NSPoint(x: frame.minX, y: top - next.height)
        if let screen, let visible = visibleFrame {
            // A short pane may have been moved near the Dock before it expands.
            next.size.height = min(next.height, visible.height)
            next.origin.y = max(visible.minY, top - next.height)
            next = constrainFrameRect(next, to: screen)
        }
        lastAppliedAutoHeight = contentRect(forFrameRect: next).height
        guard abs(next.height - frame.height) > 0.5 || abs(next.width - frame.width) > 0.5 ||
              abs(next.origin.y - frame.origin.y) > 0.5 else { return }
        let shouldAnimate = animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(next, display: true)
            }
        } else {
            setFrame(next, display: isVisible)
        }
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

    private var fade: Animation? { display.reduceMotion ? nil : .easeOut(duration: 0.14) }
    private var transition: AnyTransition {
        display.reduceMotion ? .identity : .asymmetric(insertion: .opacity, removal: .identity)
    }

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
            if rule.behavior.minimizeScope != nil { count += 1 }
        }
    }

    private var listenerStopped: Bool {
        settings.isEnabled && !appState.isEventTapRunning
    }

    var body: some View {
        Group {
            switch navigation.selectedTab {
            case .behavior:
                Form { behavior }
                    .formStyle(.grouped)
                    .animation(fade, value: settings.flipAction)
            case .rules:
                ApplicationRulesView(settings: settings)
            case .general:
                Form { generalSection }
                    .formStyle(.grouped)
            case .about:
                Form { AboutView(version: appVersionText) }
                    .formStyle(.grouped)
            }
        }
        .id(navigation.selectedTab)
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
                    ForEach(ApplicationBehavior.defaultChoices) { action in
                        Text(action.title).tag(action)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .help(L10n.string(settings.flipAction == .hide ? "behavior.hint.hide" : "behavior.hint.restore"))
            }
            .padding(.vertical, 2)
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
        Section(L10n.string("behavior.expose_section.title")) {
            settingsToggleRow(
                symbol: "xmark.circle",
                title: L10n.string("behavior.expose_right_click_close.title"),
                hint: L10n.string("behavior.expose_right_click_close.subtitle"),
                isOn: $settings.rightClickCloseInExpose
            )
        }
    }

    @ViewBuilder private var minimizeOptions: some View {
        settingsToggleRow(symbol: "square.stack", title: L10n.string("behavior.restore_all_minimized.title"),
                          hint: L10n.string("behavior.restore_all_minimized.subtitle"),
                          isOn: $settings.restoreAllMinimizedOnClick)
        settingsToggleRow(symbol: "rectangle.split.3x1", title: L10n.string("behavior.current_space_only.title"),
                          hint: L10n.string("behavior.current_space_only.subtitle"),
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
        let title = L10n.string("shortcuts.global_settings.title")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SettingsRowIcon(symbol: "keyboard")
                Text(title).accessibilityHidden(settings.settingsHotKey != nil)
                Spacer(minLength: 8)
                ShortcutRecorderButton(
                    keys: settings.settingsHotKey?.keycapSymbols ?? [],
                    placeholder: L10n.string("shortcuts.placeholder.not_set"),
                    isRecording: recorder.isRecordingGlobalHotKey,
                    enabled: settings.enableSettingsHotKey,
                    recordingHint: recorder.liveModifierPreview.isEmpty
                        ? L10n.string("shortcuts.recording.combo")
                        : "\(recorder.liveModifierPreview.compactSymbols) + ?"
                ) { recorder.toggleRecording() }
                if settings.settingsHotKey != nil {
                    Toggle(title, isOn: $settings.enableSettingsHotKey)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(title)
                        .disabled(recorder.isRecordingGlobalHotKey && !settings.enableSettingsHotKey)
                }
            }
            if recorder.isRecordingGlobalHotKey {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L10n.string("shortcuts.recording.cancel"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if settings.settingsHotKey != nil {
                        Button(L10n.string("shortcuts.clear")) { recorder.clearGlobalSettingsHotKey() }
                            .buttonStyle(.link)
                            .fixedSize()
                    }
                }
                .font(.callout)
                .padding(.leading, 32)
            } else if let feedback = settingsHotKeyFeedback {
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

    // macOS 26 起，菜单箭头的可见边缘比同一表单内的开关内缩 3.5 pt。
    private var languageMenuTrailingInset: CGFloat {
        if #available(macOS 26, *) { return -3.5 }
        return 0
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
            .fixedSize()
            .padding(.trailing, languageMenuTrailingInset)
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
        let row = VStack(alignment: .leading, spacing: 2) {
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
