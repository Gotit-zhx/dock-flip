import AppKit
import Combine
import Darwin
import DockFlipCore
import Foundation

/// DockFlip process entry point invoked by the thin executable wrapper (`Sources/DockFlip/main.swift`).
public enum DockFlipApplication {
    /// Handles `--version` inspection or starts the `NSApplication` run loop with `AppDelegate`.
    @MainActor
    public static func run() {
        // Allow an installed binary to verify bundle loading without starting a second listener.
        if CommandLine.arguments.dropFirst().elementsEqual(["--version"]) {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            print("\(L10n.string("app.name")) \(version)")
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    package static let reopenExistingInstanceNotification = Notification.Name("com.dockflip.app.reopenExistingInstance")
    package static let dockPrefChangedNotification = Notification.Name("com.apple.dock.prefchanged")
    package static let accessibilityChangedNotification = Notification.Name("com.apple.accessibility.api")

    package let settings: DockFlipSettings
    package let runtimeStatus: RuntimeStatusStore
    private let eventTapService: EventTapControlling
    private let ports: AppLifecyclePort
    private let minimizedRegistry: MinimizedWindowSpaceRegistry
    private let loginServiceFactory: @MainActor () -> LoginServiceProviding
    private let hotKeyMonitorFactory: @MainActor (@escaping @MainActor () -> Void) -> HotKeyRegistering
    private let navigationDefaults: UserDefaults?

    private let suspensionCoordinator = SystemSuspensionCoordinator()
    private let recoveryCoordinator = AccessibilityRecoveryCoordinator()
    private lazy var statusMenuController = StatusMenuController(
        settings: settings,
        runtimeStatus: runtimeStatus,
        ports: ports,
        actions: .init(
            onPrepareMenuOpen: { [weak self] in
                guard let self else { return false }
                self.reconcileActiveSession()
                return self.allowAppAccess()
            },
            onRetry: { [weak self] in self?.retryMonitoring() },
            onToggleEnabled: { [weak self] in self?.settings.isEnabled.toggle() },
            onSelectBehavior: { [weak self] behavior in self?.settings.defaultBehavior = behavior },
            onToggleExposeClose: { [weak self] in self?.settings.rightClickCloseInExpose.toggle() },
            onOpenSettings: { [weak self] tab in self?.showSettingsWindow(selecting: tab) },
            onQuit: { [weak self] in self?.ports.terminate() }
        )
    )

    // 全部 UI 相关对象按需懒创建并在关闭后立即释放，后台常驻时零 SwiftUI / CoreAnimation / GPU 显存占用
    private var launchAtLogin: LaunchAtLoginManager?
    private var appState: AppState?
    package private(set) var permissionOnboarding: PermissionOnboardingController?
    package private(set) var settingsWindowController: SettingsWindowController?
    private var hotKeyMonitor: HotKeyRegistering?

    private var terminating = false
    private var deferredLaunch = false
    private var pendingOpenSettingsAfterAuth = false
    private var didPresentLaunchUI = false
    private var memoryReclaimWorkItem: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var terminatedAsDuplicate = false

    override convenience init() {
        let settings = DockFlipSettings()
        self.init(
            settings: settings,
            eventTapService: DockEventTapService(settings: settings),
            ports: SystemAppLifecyclePort.shared,
            minimizedRegistry: .shared,
            loginServiceFactory: { SystemLoginServiceProvider() },
            hotKeyMonitorFactory: { GlobalHotKeyMonitor(onTrigger: $0) },
            navigationDefaults: .standard
        )
    }

    package init(
        settings: DockFlipSettings,
        eventTapService: EventTapControlling,
        ports: AppLifecyclePort = SystemAppLifecyclePort.shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared,
        loginServiceFactory: @escaping @MainActor () -> LoginServiceProviding = { SystemLoginServiceProvider() },
        hotKeyMonitorFactory: @escaping @MainActor (@escaping @MainActor () -> Void) -> HotKeyRegistering = {
            GlobalHotKeyMonitor(onTrigger: $0)
        },
        navigationDefaults: UserDefaults? = .standard
    ) {
        self.settings = settings
        self.runtimeStatus = RuntimeStatusStore()
        self.eventTapService = eventTapService
        self.ports = ports
        self.minimizedRegistry = minimizedRegistry
        self.loginServiceFactory = loginServiceFactory
        self.hotKeyMonitorFactory = hotKeyMonitorFactory
        self.navigationDefaults = navigationDefaults
        super.init()
    }

    // MARK: - NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例硬守卫：禁止同时运行多个 DockFlip（避免重复拦截）
        if ports.hasOtherRunningInstance(bundleIdentifier: ports.bundleIdentifier, currentPID: ports.currentPID) {
            terminatedAsDuplicate = true
            ports.postReopenNotification(Self.reopenExistingInstanceNotification)
            ports.terminate()
            return
        }

        configureCallbacks()
        observeSystemChanges()
        suspensionCoordinator.detectAtLaunch(ports.sessionDictionary())
        guard !suspensionCoordinator.isSuspended else {
            deferredLaunch = true
            return
        }
        pollAccessibilityStatus()
        presentLaunchUI()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        reconcileActiveSession()
        if !runtimeStatus.isAccessibilityTrusted {
            checkPermissionOnActivation()
        } else if settingsWindowController != nil || permissionOnboarding != nil {
            pollAccessibilityStatus()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if eventTapService.shouldSuppressSelfReopen() {
            return false
        }
        showSettingsWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if terminatedAsDuplicate { return }
        suspensionCoordinator.cancelWakeRecovery()
        memoryReclaimWorkItem?.cancel()
        memoryReclaimWorkItem = nil
        terminating = true
        recoveryCoordinator.cancel()
        permissionOnboarding?.closeAll()
        permissionOnboarding = nil
        statusMenuController.syncStatusItemVisibility(hide: true)
        closeAndReleaseSettingsWindow()
        hotKeyMonitor?.stop()
        hotKeyMonitor = nil
        eventTapService.stop()
        minimizedRegistry.clearManagedWindows()

        cancellables.removeAll()
        if let screenObserver {
            ports.applicationNotificationCenter.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        for observer in workspaceObservers {
            ports.workspaceNotificationCenter.removeObserver(observer)
        }
        ports.workspaceNotificationCenter.removeObserver(self)
        workspaceObservers.removeAll()
        for observer in distributedObservers {
            ports.distributedNotificationCenter.removeObserver(observer)
        }
        distributedObservers.removeAll()
    }

    // MARK: - Window & Onboarding Presentation

    func showSettingsWindow(selecting tab: SettingsTab? = nil) {
        guard allowAppAccess() else { return }
        // 用户可能已通过菜单或快捷键打开设置，无须在授权完成后再次唤起。
        pendingOpenSettingsAfterAuth = false
        permissionOnboarding?.closeAll()
        permissionOnboarding = nil

        let (state, loginManager) = ensureUIContext()
        if let tab { state.navigation.selectedTab = tab }
        loginManager.refreshStatus()

        if settingsWindowController == nil {
            let controller = SettingsWindowController(appState: state)
            controller.onWindowDidBecomeKey = { [weak self] in
                self?.launchAtLogin?.refreshStatus()
                self?.pollAccessibilityStatus()
            }
            controller.onWindowWillClose = { [weak self, weak controller] in
                guard let self, self.settingsWindowController === controller else { return }
                self.settingsWindowController = nil
                self.releaseUIContextIfIdle()
            }
            controller.settingsWindow?.center()
            settingsWindowController = controller
        }

        guard let window = settingsWindowController?.settingsWindow else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        ports.activateIgnoringOtherApps()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Testing Inspection Helpers

    package var statusItemForTesting: NSStatusItem? { statusMenuController.statusItem }
    package var hasTransientUIContextForTesting: Bool { appState != nil || launchAtLogin != nil }
    package var isSystemSuspendedForTesting: Bool { suspensionCoordinator.isSuspended }
    package var isDuplicateTerminatedForTesting: Bool { terminatedAsDuplicate }
    package var recoveryReasonForTesting: AccessibilityRecoveryCoordinator.RetryReason? { recoveryCoordinator.reason }
    package var recoveryTimerForTesting: Timer? { recoveryCoordinator.timerForTesting }
    package var recoveryAttemptsForTesting: Int { recoveryCoordinator.attemptsForTesting }
    package var deferredLaunchForTesting: Bool { deferredLaunch }
    package var pendingOpenSettingsForTesting: Bool { pendingOpenSettingsAfterAuth }
    package var hasObserversForTesting: Bool { !workspaceObservers.isEmpty || !distributedObservers.isEmpty }

    package func fireRecoveryTimerForTesting() {
        recoveryCoordinator.fireTimerForTesting()
    }

    package func populateStatusMenuForTesting(mode: StatusMenuController.Mode) -> NSMenu {
        let menu = NSMenu()
        statusMenuController.populateStatusMenu(menu, mode: mode)
        return menu
    }

    package func setupMainMenuForTesting() {
        statusMenuController.setupMainMenu()
    }

    package func handleSuspensionForTesting(_ reason: SystemSuspensionCoordinator.Reason, entering: Bool) {
        handleSuspension(reason, entering: entering)
    }

    package func checkPermissionOnActivationForTesting() {
        checkPermissionOnActivation()
    }

    package func retryMonitoringForTesting() {
        retryMonitoring()
    }

    package func triggerStatusMenuUpdateForTesting() -> NSMenu? {
        guard let menu = statusMenuController.statusItem?.menu else { return nil }
        statusMenuController.menuNeedsUpdate(menu)
        return menu
    }

    package func pollAccessibilityStatusForTesting(trusted: Bool? = nil) -> Bool {
        pollAccessibilityStatus(trusted: trusted)
    }

    // MARK: - Private Setup & Callbacks

    private func presentLaunchUI() {
        deferredLaunch = false
        didPresentLaunchUI = true
        syncAccessUI()
        let trusted = runtimeStatus.isAccessibilityTrusted
        let requestedSettings = ports.commandLineArguments.contains("--open-settings")
        #if DEBUG
            if ports.commandLineArguments.contains("--preview-welcome") {
                showPermissionOnboarding()
                return
            }
        #endif
        if !trusted {
            pendingOpenSettingsAfterAuth = requestedSettings
            showPermissionOnboarding()
        } else if requestedSettings {
            showSettingsWindow()
        }
    }

    private func ensureUIContext() -> (AppState, LaunchAtLoginManager) {
        let loginManager =
            launchAtLogin
            ?? {
                let created = LaunchAtLoginManager(service: loginServiceFactory())
                launchAtLogin = created
                return created
            }()
        let state =
            appState
            ?? {
                let created = AppState(
                    settings: settings,
                    runtimeStatus: runtimeStatus,
                    launchAtLogin: loginManager,
                    navigationDefaults: navigationDefaults
                )
                created.onSuspendGlobalHotKey = { [weak self] suspended in
                    guard let self else { return }
                    if suspended {
                        self.hotKeyMonitor?.stop()
                    } else {
                        self.syncGlobalHotKey(
                            enabled: self.settings.enableSettingsHotKey, hotKey: self.settings.settingsHotKey)
                    }
                }
                created.onRetry = { [weak self] in self?.retryMonitoring() }
                created.onQuit = { [weak self] in self?.ports.terminate() }
                created.shortcutRecorder.attach(
                    settings: settings,
                    onSuspendGlobalHotKey: created.onSuspendGlobalHotKey,
                    tryRegister: { [weak self] combo in
                        self?.ensureHotKeyMonitor().start(hotKey: combo) ?? false
                    }
                )
                appState = created
                return created
            }()
        return (state, loginManager)
    }

    private func releaseUIContextIfIdle() {
        guard settingsWindowController == nil, permissionOnboarding == nil else { return }
        appState = nil
        launchAtLogin = nil
        scheduleIdleMemoryReclaim()
    }

    /// 窗口与弹窗全部关闭后，温和触发 libmalloc 释放空闲脏页归还系统，压低后台常驻物理内存占用
    private func scheduleIdleMemoryReclaim() {
        memoryReclaimWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                    self.settingsWindowController == nil,
                    self.permissionOnboarding == nil
                else { return }
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        memoryReclaimWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func showPermissionOnboarding(activate: Bool = true) {
        let controller =
            permissionOnboarding
            ?? {
                let created = PermissionOnboardingController(settings: settings, ports: ports)
                created.onCheckPermission = { [weak self] in self?.pollAccessibilityStatus() }
                created.onResolve = { [weak self] action in
                    guard let self else { return }
                    switch action {
                    case .finish: break
                    case .resume: self.settings.isEnabled = true
                    case .retry: self.retryMonitoring()
                    }
                }
                created.onCompletedAuthorization = { [weak self] in
                    guard let self else { return }
                    if self.pendingOpenSettingsAfterAuth { self.showSettingsWindow() }
                }
                created.onDidClose = { [weak self, weak created] in
                    guard let self, self.permissionOnboarding === created else { return }
                    self.pendingOpenSettingsAfterAuth = false
                    self.permissionOnboarding = nil
                    guard self.runtimeStatus.isAccessibilityTrusted else {
                        self.recoveryCoordinator.cancel()
                        self.ports.terminate()
                        return
                    }
                    self.scheduleRecovery()
                    self.releaseUIContextIfIdle()
                }
                permissionOnboarding = created
                return created
            }()
        controller.showWelcome(activate: activate)
        scheduleRecovery()
    }

    private func configureCallbacks() {
        eventTapService.onAccessibilityRevoked = { [weak self] in
            Task { @MainActor in
                self?.pollAccessibilityStatus()
            }
        }
        eventTapService.onHealthChanged = { [weak self] running in
            Task { @MainActor in
                guard let self,
                    !self.terminating,
                    !self.suspensionCoordinator.isSuspended,
                    self.settings.isEnabled,
                    self.runtimeStatus.isAccessibilityTrusted
                else { return }
                self.updateRunningStatus(running)
            }
        }

        settings.didChange
            .sink { [weak self] change in
                self?.handleSettingsChange(change)
            }
            .store(in: &cancellables)
    }

    private func handleSettingsChange(_ change: DockFlipSettingsChange) {
        switch change {
        case .isEnabled:
            if !settings.isEnabled {
                recoveryCoordinator.cancel()
                eventTapService.setPaused(true)
            }
            pollAccessibilityStatus()

        case .applicationRules(let previous, let current):
            let previousManaged = Set(previous.filter { $0.behavior == .managed }.map(\.path))
            let retainedManaged = Set(current.filter { $0.behavior == .managed }.map(\.path))
            let removed = previousManaged.subtracting(retainedManaged)
            guard !removed.isEmpty else { return }
            for app in ports.runningApplications() {
                guard minimizedRegistry.hasManagedActivity(pid: app.processIdentifier) else { continue }
                if let url = app.bundleURL {
                    let key = ApplicationRule.lookupPath(url.path)
                    if removed.contains(key) {
                        minimizedRegistry.clearManagedWindows(pid: app.processIdentifier)
                    }
                }
            }

        case .hideStatusBarIcon:
            statusMenuController.syncStatusItemVisibility(hide: settings.hideStatusBarIcon)

        case .showInDock:
            syncDockIconVisibility(showInDock: settings.showInDock)

        case .enableSettingsHotKey:
            syncGlobalHotKey(enabled: settings.enableSettingsHotKey, hotKey: settings.settingsHotKey)

        case .settingsHotKey:
            guard settings.enableSettingsHotKey else { return }
            syncGlobalHotKey(enabled: true, hotKey: settings.settingsHotKey)

        case .appLanguage:
            refreshLocalizedChrome()
        }
    }

    private func refreshLocalizedChrome() {
        statusMenuController.setupMainMenu()
        statusMenuController.updateStatusIconAppearance()
        appState?.shortcutRecorder.clearFeedback()
        if runtimeStatus.hotKeyRegistrationError != nil, let hotKey = settings.settingsHotKey {
            runtimeStatus.hotKeyRegistrationError = L10n.format("conflict.global_occupied", hotKey.displayString)
        }
    }

    private func setStatusFlags(trusted: Bool, running: Bool) {
        if trusted { recoveryCoordinator.clearAuthorizingInSettings() }
        let accessChanged = runtimeStatus.isAccessibilityTrusted != trusted
        if accessChanged {
            runtimeStatus.isAccessibilityTrusted = trusted
        }
        if runtimeStatus.isEventTapRunning != running {
            runtimeStatus.isEventTapRunning = running
        }
        if accessChanged && didPresentLaunchUI {
            syncAccessUI()
            if !trusted && permissionOnboarding == nil {
                showPermissionOnboarding(activate: ports.isApplicationActive)
            }
        }
        statusMenuController.updateStatusIconAppearance()
    }

    // Only the permission window is available until macOS grants access.
    private func syncAccessUI() {
        if !runtimeStatus.isAccessibilityTrusted { closeAndReleaseSettingsWindow() }
        statusMenuController.setupMainMenu()
        statusMenuController.syncStatusItemVisibility(hide: settings.hideStatusBarIcon)
        syncGlobalHotKey(enabled: settings.enableSettingsHotKey, hotKey: settings.settingsHotKey)
        syncDockIconVisibility(showInDock: settings.showInDock)
    }

    private func allowAppAccess() -> Bool {
        guard !terminating, !suspensionCoordinator.isSuspended else { return false }
        pollAccessibilityStatus()
        guard runtimeStatus.isAccessibilityTrusted else {
            showPermissionOnboarding()
            return false
        }
        return true
    }

    private func syncDockIconVisibility(showInDock: Bool) {
        let targetPolicy: NSApplication.ActivationPolicy =
            runtimeStatus.isAccessibilityTrusted && showInDock ? .regular : .accessory
        guard ports.activationPolicy() != targetPolicy else { return }

        let settingsWasVisible = settingsWindowController?.settingsWindow?.isVisible ?? false
        ports.setActivationPolicy(targetPolicy)
        if settingsWasVisible, let window = settingsWindowController?.settingsWindow {
            ports.activateIgnoringOtherApps()
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func ensureHotKeyMonitor() -> HotKeyRegistering {
        if let hotKeyMonitor { return hotKeyMonitor }
        let monitor = hotKeyMonitorFactory { [weak self] in
            self?.showSettingsWindow()
        }
        hotKeyMonitor = monitor
        return monitor
    }

    private func syncGlobalHotKey(enabled: Bool, hotKey: KeyCombo?) {
        if runtimeStatus.isAccessibilityTrusted, enabled, let hotKey {
            let registered = ensureHotKeyMonitor().start(hotKey: hotKey)
            runtimeStatus.hotKeyRegistrationError =
                registered
                ? nil
                : L10n.format("conflict.global_occupied", hotKey.displayString)
        } else {
            hotKeyMonitor?.stop()
            runtimeStatus.hotKeyRegistrationError = nil
        }
    }

    private func closeAndReleaseSettingsWindow() {
        guard let controller = settingsWindowController else { return }
        settingsWindowController = nil
        controller.closeAndDetach()
        releaseUIContextIfIdle()
    }

    // MARK: - System Notifications & Suspension

    private func observeSystemChanges() {
        screenObserver = ports.applicationNotificationCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDockZones()
            }
        }

        let wsCenter = ports.workspaceNotificationCenter
        // 监听应用激活事件：通过 @objc selector 直接同步写入刚激活保护时间窗（零闭包/Task 分配）
        wsCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceAppDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else {
                    return
                }
                let pid = app.processIdentifier
                MainActor.assumeIsolated {
                    self?.minimizedRegistry.clear(pid: pid)
                }
            }
        )

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.eventTapService.recordActiveSpaceChanged()
                    self?.refreshDockZones()
                }
            }
        )

        let dnc = ports.distributedNotificationCenter
        func observeDistributed(
            _ name: Notification.Name, _ handler: @escaping @MainActor @Sendable (AppDelegate) -> Void
        ) {
            distributedObservers.append(
                dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        handler(self)
                    }
                }
            )
        }

        observeDistributed(Self.reopenExistingInstanceNotification) { $0.showSettingsWindow() }
        observeDistributed(Self.dockPrefChangedNotification) { $0.refreshDockZones() }
        observeDistributed(Self.accessibilityChangedNotification) { $0.pollAccessibilityStatus() }
        for (name, entering) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            observeDistributed(.init(name)) { $0.handleSuspension(.locked, entering: entering) }
        }

        let transitions: [(Notification.Name, SystemSuspensionCoordinator.Reason, Bool)] = [
            (NSWorkspace.willSleepNotification, .sleep, true),
            (NSWorkspace.didWakeNotification, .sleep, false),
            (NSWorkspace.screensDidSleepNotification, .display, true),
            (NSWorkspace.screensDidWakeNotification, .display, false),
            (NSWorkspace.sessionDidResignActiveNotification, .inactiveUser, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, .inactiveUser, false)
        ]
        for (name, reason, entering) in transitions {
            workspaceObservers.append(
                wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleSuspension(reason, entering: entering)
                    }
                }
            )
        }
    }

    @objc private func handleWorkspaceAppDidActivate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        handleActivatedApplication(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier)
    }

    package func handleActivatedApplication(pid: pid_t, bundleIdentifier: String?) {
        guard !suspensionCoordinator.isSuspended else { return }
        eventTapService.recordApplicationActivated(pid: pid)
        permissionOnboarding?.frontmostChanged(bundleIdentifier)
        if recoveryCoordinator.handleFrontmostBundleChanged(
            bundleIdentifier,
            isTrusted: runtimeStatus.isAccessibilityTrusted
        ) {
            checkPermissionOnActivation()
        }
    }

    private func reconcileActiveSession() {
        suspensionCoordinator.reconcileActiveSession(ports.sessionDictionary()) { [weak self] entering in
            self?.applySuspensionTransition(entering: entering)
        }
    }

    private func handleSuspension(_ reason: SystemSuspensionCoordinator.Reason, entering: Bool) {
        guard !terminating else { return }
        suspensionCoordinator.transition(reason, entering: entering) { [weak self] isEntering in
            self?.applySuspensionTransition(entering: isEntering)
        }
    }

    private func applySuspensionTransition(entering: Bool) {
        if entering {
            recoveryCoordinator.clearAuthorizingInSettings()
            appState?.shortcutRecorder.stopRecording()
            recoveryCoordinator.cancel()
            eventTapService.setPaused(true)
            setStatusFlags(trusted: runtimeStatus.isAccessibilityTrusted, running: false)
            return
        }

        pollAccessibilityStatus()
        if deferredLaunch { presentLaunchUI() }
        guard runtimeStatus.isEventTapRunning else { return }
        // 唤醒后再核对一次显示器和监听状态。仅失效的监听需要修复。
        suspensionCoordinator.scheduleWakeRecovery { [weak self] in
            guard let self, !self.terminating, !self.suspensionCoordinator.isSuspended,
                self.runtimeStatus.isEventTapRunning
            else { return }
            self.refreshDockZones()
            self.eventTapService.ensureHealthy()
        }
    }

    private func refreshDockZones() {
        guard !suspensionCoordinator.isSuspended else { return }
        eventTapService.updateDockZones(ports.currentDockZones())
    }

    private func retryMonitoring() {
        recoveryCoordinator.cancel()
        pollAccessibilityStatus()
    }

    private func updateRunningStatus(_ running: Bool) {
        setStatusFlags(trusted: true, running: running)
        if let permissionOnboarding {
            let result: PermissionResult
            if !settings.isEnabled {
                result = PermissionResult(action: .resume, detail: L10n.string("onboarding.paused"))
            } else if !runtimeStatus.isEventTapRunning {
                result = PermissionResult(action: .retry, detail: L10n.string("onboarding.stopped"))
            } else {
                let key = settings.flipAction == .hide ? "onboarding.welcome.subtitle" : "onboarding.minimize"
                let detail = settings.applicationRules.isEmpty ? L10n.string(key) : L10n.string("onboarding.with_rules")
                result = PermissionResult(action: .finish, detail: detail)
            }
            permissionOnboarding.handleAuthorizationGranted(result)
        }
        scheduleRecovery()
    }

    private func scheduleRecovery() {
        recoveryCoordinator.schedule(
            isTerminating: terminating,
            isSuspended: suspensionCoordinator.isSuspended,
            isTrusted: runtimeStatus.isAccessibilityTrusted,
            isEnabled: settings.isEnabled,
            isSnapshotEnabled: settings.configSnapshot().isEnabled,
            isEventTapRunning: runtimeStatus.isEventTapRunning,
            isShowingOnboardingUI: permissionOnboarding?.isShowingAnyUI == true,
            checkTrusted: { [weak self] in self?.ports.isAccessibilityTrusted() ?? false },
            onPoll: { [weak self] trusted in _ = self?.pollAccessibilityStatus(trusted: trusted) }
        )
    }

    private func checkPermissionOnActivation() {
        guard !terminating, !suspensionCoordinator.isSuspended, !runtimeStatus.isAccessibilityTrusted else { return }
        recoveryCoordinator.cancel()
        pollAccessibilityStatus()
    }

    @discardableResult
    private func pollAccessibilityStatus(trusted supplied: Bool? = nil) -> Bool {
        guard !terminating, !suspensionCoordinator.isSuspended else {
            return runtimeStatus.isAccessibilityTrusted
        }
        let trusted = supplied ?? ports.isAccessibilityTrusted()
        guard trusted else {
            eventTapService.setPaused(true)
            if runtimeStatus.isAccessibilityTrusted {
                minimizedRegistry.clearManagedWindows()
                permissionOnboarding?.handleAuthorizationRevoked()
            }
            setStatusFlags(trusted: false, running: false)
            scheduleRecovery()
            return false
        }
        if settings.isEnabled {
            if !runtimeStatus.isEventTapRunning { refreshDockZones() }
            updateRunningStatus(eventTapService.start())
        } else {
            eventTapService.setPaused(true)
            updateRunningStatus(false)
        }
        return true
    }
}
