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

    // Keeps macOS 13-15 lazy grouped Form viewports tall enough to materialize Section 2 and its footer on General.
    var minimumAutoHeight: CGFloat {
        switch self {
        case .general: return 360
        case .behavior, .rules, .about: return DesignTokens.Window.settingsMinHeight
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
            if selectedTab != oldValue {
                defaults?.set(selectedTab.rawValue, forKey: Self.paneKey)
            }
        }
    }

    @Published var showingReset = false
    @Published var showingMinimizeRules = false
}

/// Bridges SwiftUI form measurements to the settings window.
struct SettingsWindowRootView: View {
    @MainActor
    final class SizeBridge {
        var onHeightChange: ((CGFloat) -> Void)?
        var onMinimumWidthChange: ((CGFloat) -> Void)?
    }

    let appState: AppState
    let sizeBridge: SizeBridge

    var body: some View {
        SettingsWindowView(appState: appState) { height in
            sizeBridge.onHeightChange?(height)
        }
        .onPreferenceChange(BehaviorSettingsPane.ActionRowWidthKey.self) { width in
            sizeBridge.onMinimumWidthChange?(width)
        }
    }
}

/// Preferences window subclass exposing standardized `DesignTokens.Window` bounds.
@MainActor
final class SettingsWindow: NSWindow {
    static let defaultWidth: CGFloat = DesignTokens.Window.settingsDefaultWidth
    static let minimumWidth: CGFloat = DesignTokens.Window.settingsMinWidth
    static let minimumHeight: CGFloat = DesignTokens.Window.settingsMinHeight
    static let maximumAutoHeight: CGFloat = DesignTokens.Window.settingsMaxAutoHeight

    var minimumContentWidth = SettingsWindow.minimumWidth {
        didSet {
            if oldValue != minimumContentWidth { minSize = minimumFrameFloor }
        }
    }

    private var minimumFrameFloor: NSSize {
        frameRect(
            forContentRect: NSRect(
                origin: .zero,
                size: NSSize(width: max(Self.minimumWidth, minimumContentWidth), height: Self.minimumHeight)
            )
        ).size
    }

    override var minSize: NSSize {
        get {
            let floor = minimumFrameFloor
            let current = super.minSize
            return NSSize(width: max(current.width, floor.width), height: max(current.height, floor.height))
        }
        set {
            let floor = minimumFrameFloor
            super.minSize = NSSize(width: max(newValue.width, floor.width), height: max(newValue.height, floor.height))
        }
    }
}

/// `NSWindowController` managing the preferences toolbar, SwiftUI height auto-fitting, and window lifecycle.
@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    private let appState: AppState
    private let sizeBridge = SettingsWindowRootView.SizeBridge()
    private let hostingController: NSHostingController<SettingsWindowRootView>
    private var observers = Set<AnyCancellable>()
    private var lastMeasuredHeight: CGFloat = 220
    private var lastRawMeasuredHeight: CGFloat = 0
    private var lastAppliedAutoHeight: CGFloat = 220
    private var manualHeight: CGFloat?
    private var preferredWidth = SettingsWindow.defaultWidth
    private var measuredMinimumWidth = SettingsWindow.minimumWidth
    private var resizePending = false
    private var activePaneRevision: UInt64 = 0

    var onWindowDidBecomeKey: (() -> Void)?
    var onWindowWillClose: (() -> Void)?

    var settingsWindow: SettingsWindow? {
        window as? SettingsWindow
    }

    init(appState: AppState) {
        self.appState = appState
        let initialSize = NSSize(width: SettingsWindow.defaultWidth, height: 220)
        let settingsWin = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        settingsWin.isReleasedWhenClosed = false

        let rootView = SettingsWindowRootView(appState: appState, sizeBridge: sizeBridge)
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = []
        self.hostingController = controller

        super.init(window: settingsWin)

        sizeBridge.onHeightChange = { [weak self] height in
            self?.handleMeasuredHeight(height)
        }
        sizeBridge.onMinimumWidthChange = { [weak self] width in
            guard let self, width.isFinite else { return }
            self.measuredMinimumWidth = max(SettingsWindow.minimumWidth, ceil(width))
            self.scheduleFit()
        }

        settingsWin.contentViewController = controller
        settingsWin.delegate = self

        let bar = NSToolbar(identifier: "DockFlip.Settings")
        bar.allowsUserCustomization = false
        bar.autosavesConfiguration = false
        bar.allowsExtensionItems = false
        if #available(macOS 15, *) { bar.allowsDisplayModeCustomization = false }
        bar.displayMode = .iconAndLabel
        bar.delegate = self
        settingsWin.toolbarStyle = .preference
        settingsWin.toolbar = bar
        settingsWin.showsToolbarButton = false
        settingsWin.collectionBehavior = [.fullScreenNone]
        settingsWin.minSize =
            settingsWin.frameRect(
                forContentRect: NSRect(
                    origin: .zero,
                    size: NSSize(width: SettingsWindow.minimumWidth, height: SettingsWindow.minimumHeight)
                )
            ).size
        settingsWin.setContentSize(initialSize)

        refreshLabels()
        settingsWin.layoutIfNeeded()
        controller.view.layoutSubtreeIfNeeded()
        fitContent(animated: false)

        appState.navigation.$selectedTab.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] tab in
                guard let self else { return }
                self.activePaneRevision &+= 1
                self.manualHeight = nil
                self.selectPane(tab)
            }
            .store(in: &observers)

        appState.settings.didChange
            .sink { [weak self] change in
                guard let self, case .appLanguage = change else { return }
                self.activePaneRevision &+= 1
                self.manualHeight = nil
                self.appState.shortcutRecorder.stopRecording()
                self.refreshLabels()
            }
            .store(in: &observers)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refreshLabels() {
        selectPane(appState.navigation.selectedTab)
        for item in settingsWindow?.toolbar?.items ?? [] {
            if let tab = SettingsTab(rawValue: item.itemIdentifier.rawValue) {
                configure(item, for: tab)
            }
        }
    }

    func handleLiveResizeEnded() {
        guard let window = settingsWindow else { return }
        let current = window.contentRect(forFrameRect: window.frame).size
        if abs(current.width - max(preferredWidth, measuredMinimumWidth)) > 0.5 {
            preferredWidth = current.width
        }
        if abs(current.height - lastAppliedAutoHeight) > 1.5 {
            manualHeight = current.height
        } else {
            // 仅调整了宽度时重新测量，适配换行后的真实高度。
            manualHeight = nil
            scheduleFit()
        }
    }

    func fitContentNow() {
        fitContent(animated: false)
    }

    func closeAndDetach() {
        appState.shortcutRecorder.stopRecording()
        observers.removeAll()
        guard let window = settingsWindow else { return }
        // A file chooser can itself be attached to a rule editor sheet.
        var sheets = [NSWindow]()
        var current = window.attachedSheet
        while let sheet = current {
            sheets.append(sheet)
            current = sheet.attachedSheet
        }
        for sheet in sheets.reversed() {
            sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
        }
        window.delegate = nil
        window.orderOut(nil)
        window.contentViewController = nil
        window.close()
    }

    package var currentPaneRevisionForTesting: UInt64 { activePaneRevision }
    package var lastRawMeasuredHeightForTesting: CGFloat { lastRawMeasuredHeight }

    package func reportMeasuredHeightForTesting(_ height: CGFloat, revision: UInt64? = nil) {
        if let revision, revision != activePaneRevision { return }
        handleMeasuredHeight(height)
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        onWindowDidBecomeKey?()
    }

    func windowDidResignKey(_ notification: Notification) {
        appState.shortcutRecorder.stopRecording()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        handleLiveResizeEnded()
    }

    func windowWillMiniaturize(_ notification: Notification) {
        appState.shortcutRecorder.stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        appState.shortcutRecorder.stopRecording()
        observers.removeAll()
        if let window = settingsWindow {
            window.delegate = nil
            window.contentViewController = nil
        }
        onWindowWillClose?()
    }

    // MARK: - NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.identifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        configure(item, for: tab)
        item.target = self
        item.action = #selector(switchPane(_:))
        return item
    }

    @objc private func switchPane(_ item: NSToolbarItem) {
        guard let tab = SettingsTab(rawValue: item.itemIdentifier.rawValue),
            tab != appState.navigation.selectedTab
        else { return }
        appState.navigation.selectedTab = tab
    }

    // MARK: - Content Auto-Fitting

    private func configure(_ item: NSToolbarItem, for tab: SettingsTab) {
        item.label = tab.title
        item.paletteLabel = tab.title
        item.toolTip = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
    }

    private func selectPane(_ tab: SettingsTab) {
        settingsWindow?.title = tab.title
        settingsWindow?.toolbar?.selectedItemIdentifier = tab.identifier
        if tab != .general {
            appState.shortcutRecorder.stopRecording()
        }
        lastRawMeasuredHeight = 0
        lastMeasuredHeight = max(lastMeasuredHeight, tab.minimumAutoHeight)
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

    private func handleMeasuredHeight(_ height: CGFloat) {
        guard height.isFinite, height > 1 else { return }
        let raw = ceil(height)
        lastRawMeasuredHeight = raw
        let rounded = max(raw, appState.navigation.selectedTab.minimumAutoHeight)
        lastMeasuredHeight = rounded
        guard let window = settingsWindow, !window.inLiveResize, shouldAutoFit(for: rounded) else { return }
        scheduleFit()
    }

    private func scheduleFit() {
        guard !resizePending else { return }
        resizePending = true
        let mainLoop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(mainLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fitContent(animated: self.settingsWindow?.isVisible == true)
            }
        }
        CFRunLoopWakeUp(mainLoop)
    }

    private func fitContent(animated: Bool) {
        resizePending = false
        guard let window = settingsWindow, !window.inLiveResize else { return }
        let original = window.frame
        let top = original.maxY
        let chromeHeight = window.frameRect(forContentRect: .zero).height
        let visibleFrame = window.screen?.visibleFrame
        let widthLimit = visibleFrame?.width ?? .greatestFiniteMagnitude
        window.minimumContentWidth = min(measuredMinimumWidth, widthLimit)
        let targetWidth = min(max(preferredWidth, window.minimumContentWidth), widthLimit)

        let fitHeight = shouldAutoFit(for: lastMeasuredHeight)
        let screenMaxContent =
            visibleFrame.map { max(SettingsWindow.minimumHeight, $0.height - chromeHeight) }
            ?? SettingsWindow.maximumAutoHeight
        let targetHeight =
            fitHeight
            ? min(
                max(lastMeasuredHeight, SettingsWindow.minimumHeight),
                SettingsWindow.maximumAutoHeight, screenMaxContent
            )
            : window.contentRect(forFrameRect: original).height
        var next = window.frameRect(
            forContentRect: NSRect(origin: .zero, size: NSSize(width: targetWidth, height: targetHeight))
        )
        next.origin = NSPoint(x: original.midX - next.width / 2, y: top - next.height)
        if let screen = window.screen, let visible = visibleFrame {
            // A short pane may have been moved near the Dock before it expands.
            next.size.height = min(next.height, visible.height)
            next.origin.x = min(max(next.minX, visible.minX), visible.maxX - next.width)
            next.origin.y = max(visible.minY, top - next.height)
            next = window.constrainFrameRect(next, to: screen)
        }
        if fitHeight { lastAppliedAutoHeight = window.contentRect(forFrameRect: next).height }
        guard
            abs(next.height - window.frame.height) > 0.5
                || abs(next.width - window.frame.width) > 0.5
                || abs(next.origin.x - window.frame.origin.x) > 0.5
                || abs(next.origin.y - window.frame.origin.y) > 0.5
        else { return }

        let shouldAnimate = animated && window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DesignTokens.Animation.standard
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().setFrame(next, display: true)
            }
        } else {
            window.setFrame(next, display: window.isVisible)
        }
    }
}
