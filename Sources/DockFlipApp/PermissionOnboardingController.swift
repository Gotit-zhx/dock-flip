import AppKit
import Combine
import DockFlipCore
import SwiftUI
import os

struct PermissionResult: Equatable, Sendable {
    enum Action: String, Sendable { case finish, resume, retry }
    let action: Action
    let detail: String
}

@MainActor
final class PermissionOnboardingViewModel: ObservableObject {
    enum Stage: Equatable, Sendable {
        case opening
        case positioned(GuidePlacement.Side)
        case manual
    }
    @Published var guide: Stage?
    @Published var result: PermissionResult?
    @Published var settingsBehind = false
    @Published var isDragging = false
    @Published var dropped = false
    var isAuthorized: Bool { result != nil }
    var slowMotion = false
    var settings: DockFlipSettings?
    var onOpenSystemSettings: (() -> Void)?
    var onCloseGuide: (() -> Void)?
    var onConfirm: (() -> Void)?

    init() {}

    var buttonTitle: String {
        switch guide {
        case nil: return L10n.string("onboarding.open_settings")
        case .opening: return L10n.string("onboarding.opening")
        case .positioned, .manual: return L10n.string("onboarding.reopen_settings")
        }
    }

    var paneName: String {
        if #available(macOS 27, *) { return L10n.string("onboarding.pane.device") }
        return L10n.string("onboarding.pane.accessibility")
    }

    var instructions: String {
        switch settings?.flipAction {
        case .hide, nil: return L10n.string("onboarding.welcome.subtitle")
        case .minimize: return L10n.string("onboarding.minimize")
        case .cycle: return L10n.string("onboarding.cycle")
        }
    }
}

struct PermissionSheetView: View {
    static let size = CGSize(
        width: DesignTokens.Window.onboardingWidth,
        height: DesignTokens.Window.onboardingHeight
    )

    @ObservedObject var viewModel: PermissionOnboardingViewModel
    @Environment(\.interfaceDisplay) private var display

    @ViewState private var appeared = false

    init(viewModel: PermissionOnboardingViewModel) {
        self.viewModel = viewModel
    }

    private var secondary: Color { display.highContrast ? .primary : .secondary }
    private var transition: AnyTransition {
        display.reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(maxWidth: .infinity)
            Spacer(minLength: DesignTokens.Spacing.section)
            Group {
                if let result = viewModel.result {
                    resultView(result).transition(transition)
                } else {
                    permissionView.transition(transition)
                }
            }
            .padding(.bottom, 28)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            if display.reduceTransparency || display.highContrast {
                Color(nsColor: .windowBackgroundColor)
            } else if #available(macOS 26, *) {
                Color.clear
            } else {
                Rectangle().fill(.regularMaterial)
            }
        }
        .animation(display.reduceMotion ? nil : .easeInOut(duration: 0.23), value: viewModel.result)
        .animation(
            display.reduceMotion ? nil : .easeInOut(duration: DesignTokens.Animation.smooth), value: viewModel.guide
        )
        .onAppear { appeared = true }
    }

    private var header: some View {
        VStack(spacing: 0) {
            DockFlipWelcomeArtworkRepresentable(
                reduceMotion: display.reduceMotion,
                isAuthorized: viewModel.result?.action == .finish,
                slowMotion: viewModel.slowMotion
            )
            .frame(
                width: DockFlipWelcomeArtworkNSView.stageSize.width,
                height: DockFlipWelcomeArtworkNSView.stageSize.height
            )
            .help(L10n.string("onboarding.drag_help"))
            .accessibilityHidden(true)
            .padding(.top, 28)

            Text(L10n.string(viewModel.isAuthorized ? "onboarding.authorized" : "onboarding.welcome.title"))
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.top, DesignTokens.Spacing.lg)
            Text(viewModel.result?.detail ?? viewModel.instructions)
                .font(.title3)
                .lineSpacing(3)
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, DesignTokens.Spacing.md)
                .offset(y: appeared || display.reduceMotion ? 0 : 6)
                .animation(display.reduceMotion ? nil : .easeOut(duration: 0.36), value: appeared)
        }
    }

    private var permissionView: some View {
        VStack(spacing: 0) {
            Label(
                viewModel.guide == .manual ? L10n.format("onboarding.path", viewModel.paneName) : viewModel.paneName,
                systemImage: "lock"
            )
            .font(.headline)
            Text(L10n.string(viewModel.guide == .manual ? "onboarding.manual" : "onboarding.purpose"))
                .font(.callout)
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, DesignTokens.Spacing.xs)
            primaryButton(viewModel.buttonTitle, identifier: "onboarding.primaryButton") {
                viewModel.onOpenSystemSettings?()
            }
            .disabled(viewModel.guide == .opening)
            .padding(.top, DesignTokens.Spacing.xxl)
        }
    }

    private func resultView(_ result: PermissionResult) -> some View {
        VStack(spacing: DesignTokens.Spacing.xxl) {
            if result.action == .finish {
                Label {
                    Text(L10n.string("onboarding.running"))
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(display.highContrast ? Color.primary : Color.green)
                }
                .font(.body.weight(.medium))
                .transition(transition)
                .accessibilityIdentifier("onboarding.runningStatus")
            }
            primaryButton(L10n.string("onboarding." + result.action.rawValue), identifier: "onboarding.resultButton") {
                viewModel.onConfirm?()
            }
        }
    }

    private func primaryButton(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.body.weight(.medium)).frame(minWidth: 210, minHeight: 27)
        }
        .controlSize(.large)
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier(identifier)
    }
}

/// Escape follows the same delegate path as the red close button in every stage.
private final class PermissionWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard UInt32(event.keyCode) == KeyCodeConstants.escape,
            event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        else {
            return super.performKeyEquivalent(with: event)
        }
        performClose(nil)
        return true
    }
}

/// `NSWindowController` managing the onboarding sheet and floating drag-helper panel while System Settings owns focus.
@MainActor
final class PermissionOnboardingController: NSWindowController, NSWindowDelegate {
    private struct TaskStorage {
        var tracking: Task<Void, Never>?
        var verification: Task<Void, Never>?
    }

    package let viewModel = PermissionOnboardingViewModel()
    private let ports: AppLifecyclePort
    private var panel: NSPanel?
    private let tasks = OSAllocatedUnfairLock(initialState: TaskStorage())

    var onCompletedAuthorization: (() -> Void)?
    var onCheckPermission: (() -> Void)?
    var onResolve: ((PermissionResult.Action) -> Void)?
    var onDidClose: (() -> Void)?

    convenience init(settings: DockFlipSettings) {
        self.init(settings: settings, ports: SystemAppLifecyclePort.shared)
    }

    package init(settings: DockFlipSettings, ports: AppLifecyclePort) {
        self.ports = ports
        super.init(window: nil)
        viewModel.settings = settings
        #if DEBUG
            viewModel.slowMotion = ports.commandLineArguments.contains("--slow-motion")
        #endif
        viewModel.onOpenSystemSettings = { [weak self] in self?.openSystemSettings() }
        viewModel.onConfirm = { [weak self] in self?.confirm() }
        viewModel.onCloseGuide = { [weak self] in self?.stopGuide() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    deinit {
        let taken = tasks.withLock { state -> TaskStorage in
            let old = state
            state = TaskStorage()
            return old
        }
        taken.tracking?.cancel()
        taken.verification?.cancel()
    }

    var isShowingAnyUI: Bool {
        (window?.isVisible ?? false) || panel?.isVisible == true
    }

    func showWelcome(activate: Bool = true) {
        if window == nil {
            let created = PermissionWindow(
                contentRect: NSRect(origin: .zero, size: PermissionSheetView.size),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            created.title = L10n.string("app.name")
            created.tabbingMode = .disallowed
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.isMovableByWindowBackground = true
            created.isReleasedWhenClosed = false
            created.delegate = self
            let host = NSHostingController(rootView: PermissionSheetView(viewModel: viewModel))
            host.sizingOptions = []
            created.contentViewController = host
            created.setContentSize(PermissionSheetView.size)
            created.center()
            self.window = created
        }
        guard let window else { return }
        if activate {
            ports.activateIgnoringOtherApps()
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
    }

    func handleAuthorizationGranted(_ result: PermissionResult) {
        guard !viewModel.isAuthorized else {
            if viewModel.result != result { viewModel.result = result }
            return
        }
        guard isShowingAnyUI else {
            dismiss()
            return
        }
        let wasGuiding = viewModel.guide != nil
        stopGuide()
        viewModel.result = result
        if wasGuiding
            && (ports.frontmostApplication()?.bundleIdentifier == DockFlipConstants.systemSettingsBundleIdentifier
                || ports.isApplicationActive)
        {
            showWelcome()
        }
        ports.postAccessibilityAnnouncement(
            L10n.format("onboarding.authorized.announcement", L10n.string("onboarding.authorized"), result.detail)
        )
        // A late revocation notification may be missed. Revalidate once, never auto-advance.
        let verifyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if !self.isShowingAnyUI {
                self.dismiss()
            } else if !self.ports.isAccessibilityTrusted() {
                self.onCheckPermission?()
            }
        }
        replaceVerificationTask(verifyTask)
    }

    func handleAuthorizationRevoked() {
        replaceVerificationTask(nil)
        viewModel.result = nil
    }

    func closeAll() {
        replaceVerificationTask(nil)
        stopGuide()
        guard let currentWindow = window else { return }
        window = nil
        currentWindow.delegate = nil
        currentWindow.orderOut(nil)
        currentWindow.contentViewController = nil
        currentWindow.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow, closedWindow === window else { return }
        closedWindow.delegate = nil
        closedWindow.contentViewController = nil
        window = nil
        dismiss()
    }

    /// Pause tracking while another app is active. Only this short-lived session queries the WindowServer.
    func frontmostChanged(_ bundleID: String?) {
        guard case .positioned = viewModel.guide, !viewModel.isDragging else { return }
        let behind = bundleID != DockFlipConstants.systemSettingsBundleIdentifier
        guard behind != viewModel.settingsBehind else { return }
        viewModel.settingsBehind = behind
        if behind {
            replaceTrackingTask(nil)
            panel?.level = .normal
        } else {
            panel?.level = .floating
            followSettings()
        }
    }

    // MARK: - Internal Helpers

    package func confirmForTesting() {
        confirm()
    }

    package func openSystemSettingsForTesting() {
        openSystemSettings()
    }

    package var guidePanelForTesting: NSPanel? { panel }

    package var hasTrackingTaskForTesting: Bool {
        tasks.withLock { $0.tracking != nil }
    }

    package func cancelTrackingForTesting() {
        replaceTrackingTask(nil)
    }

    package func placeGuideForTesting(at target: GuidePlacement) {
        guard let card = panel else { return }
        place(card, at: target)
    }

    private func confirm() {
        guard let result = viewModel.result else { return }
        guard ports.isAccessibilityTrusted() else {
            handleAuthorizationRevoked()
            onCheckPermission?()
            return
        }
        if result.action == .finish {
            let completed = onCompletedAuthorization
            closeAll()
            completed?()
            onDidClose?()
        } else {
            onResolve?(result.action)
        }
    }

    private func dismiss() {
        closeAll()
        onDidClose?()
    }

    private func stopGuide() {
        replaceTrackingTask(nil)
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        viewModel.guide = nil
        viewModel.settingsBehind = false
        viewModel.isDragging = false
        viewModel.dropped = false
    }

    private func openSystemSettings() {
        guard viewModel.guide != .opening, !viewModel.isDragging else { return }
        guard !ports.isAccessibilityTrusted() else {
            onCheckPermission?()
            return
        }
        stopGuide()
        viewModel.guide = .opening
        let screen = window?.screen ?? NSScreen.main
        let area = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        let x = (window?.frame.midX ?? area.midX) - 150
        let y = window.map { $0.frame.minY + 22 } ?? area.midY - 26
        let start = CGRect(
            x: max(area.minX, min(x, area.maxX - 300)),
            y: max(area.minY, min(y, area.maxY - 52)),
            width: 300,
            height: 52
        )
        let card = NSPanel(
            contentRect: start,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        card.title = viewModel.paneName
        card.tabbingMode = .disallowed
        card.hidesOnDeactivate = false
        card.isReleasedWhenClosed = false
        card.isOpaque = false
        card.backgroundColor = .clear
        card.hasShadow = true
        card.level = .floating
        card.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: PermissionGuide(model: viewModel))
        host.sizingOptions = []
        card.contentView = host
        panel = card

        let reduce = ports.reduceMotionEnabled
        if !reduce { card.alphaValue = 0 }
        card.orderFrontRegardless()
        if !reduce {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DesignTokens.Animation.quick
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                card.animator().alphaValue = 1
            }
        }

        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
            ports.openURL(url)
        else {
            ports.openURL(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
            manualPath()
            return
        }
        followSettings()
    }

    private func manualPath() {
        stopGuide()
        viewModel.guide = .manual
        if ports.isApplicationActive
            || ports.frontmostApplication()?.bundleIdentifier == DockFlipConstants.systemSettingsBundleIdentifier
        {
            showWelcome()
        }
    }

    private func followSettings() {
        let task = Task { @MainActor [weak self] in
            var identifier: CGWindowID?
            var lastMatch = MonotonicClock.uptimeSeconds()
            let end = lastMatch + 180
            while !Task.isCancelled {
                guard let self, let card = self.panel else { return }
                let frontApp = self.ports.frontmostApplication()
                if self.viewModel.isDragging {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    continue
                }
                if frontApp?.bundleIdentifier == DockFlipConstants.systemSettingsBundleIdentifier,
                    let pid = frontApp?.pid,
                    let height = self.ports.primaryScreenHeight(),
                    let target = await self.ports.settingsWindowInfo(pid: pid, id: identifier)
                {
                    guard !Task.isCancelled, card === self.panel else { return }
                    identifier = target.id
                    lastMatch = MonotonicClock.uptimeSeconds()
                    let rect = CGRect(
                        x: target.rect.minX,
                        y: height - target.rect.maxY,
                        width: target.rect.width,
                        height: target.rect.height
                    )
                    if !self.viewModel.isDragging {
                        guard let placement = GuidePlacement.beside(rect, screens: self.ports.screenVisibleFrames())
                        else {
                            self.manualPath()
                            return
                        }
                        self.place(card, at: placement)
                    }
                } else if !Task.isCancelled {
                    identifier = nil
                    self.frontmostChanged(frontApp?.bundleIdentifier)
                    if MonotonicClock.uptimeSeconds() - lastMatch > 5 {
                        self.manualPath()
                        return
                    }
                }
                if MonotonicClock.uptimeSeconds() > end {
                    self.frontmostChanged(nil)
                    return
                }
                try? await Task.sleep(nanoseconds: identifier == nil ? 150_000_000 : 330_000_000)
            }
        }
        replaceTrackingTask(task)
    }

    private func place(_ card: NSPanel, at target: GuidePlacement) {
        let stage = PermissionOnboardingViewModel.Stage.positioned(target.side)
        guard card.frame != target.frame || viewModel.guide != stage else { return }
        let first = viewModel.guide == .opening
        let reduce = ports.reduceMotionEnabled
        viewModel.guide = stage
        if let host = card.contentView as? NSHostingView<PermissionGuide> {
            let compact = target.frame.width < 400
            if host.rootView.compact != compact {
                host.rootView = PermissionGuide(model: viewModel, compact: compact)
            }
        }
        let distance = hypot(card.frame.midX - target.frame.midX, card.frame.midY - target.frame.midY)
        if first || distance > 400 || reduce || card.frame.size != target.frame.size {
            var start = target.frame
            if !reduce {
                card.alphaValue = 0
                // Enter from the gap beside the list, never sweep over its controls.
                switch target.side {
                case .below: start.origin.y += 6
                case .above: start.origin.y -= 6
                case .left: start.origin.x += 6
                case .right: start.origin.x -= 6
                }
            }
            card.setFrame(start, display: true)
            card.invalidateShadow()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduce ? 0 : DesignTokens.Animation.smooth
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            if card.frame != target.frame { card.animator().setFrame(target.frame, display: true) }
            card.animator().alphaValue = 1
        }
    }

    private func replaceTrackingTask(_ next: Task<Void, Never>?) {
        let previous = tasks.withLock { state -> Task<Void, Never>? in
            let old = state.tracking
            state.tracking = next
            return old
        }
        previous?.cancel()
    }

    private func replaceVerificationTask(_ next: Task<Void, Never>?) {
        let previous = tasks.withLock { state -> Task<Void, Never>? in
            let old = state.verification
            state.verification = next
            return old
        }
        previous?.cancel()
    }
}
