import AppKit
import Combine
import Darwin
import DockFlipCore
import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    let settings: DockFlipSettings
    let launchAtLogin: LaunchAtLoginManager
    let navigation: SettingsNavigationState
    let shortcutRecorder = ShortcutRecorderController()

    @Published var isEventTapRunning: Bool = false
    @Published var hotKeyRegistrationError: String? = nil

    var onSuspendGlobalHotKey: ((Bool) -> Void)?
    var onQuit: (() -> Void)?
    var onRetry: (() -> Void)?

    init(settings: DockFlipSettings, launchAtLogin: LaunchAtLoginManager, navigationDefaults: UserDefaults? = nil) {
        navigation = SettingsNavigationState(defaults: navigationDefaults)
        self.settings = settings
        self.launchAtLogin = launchAtLogin
    }

    func quitApp() {
        onQuit?()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private static let reopenExistingInstanceNotification = Notification.Name("com.dockflip.app.reopenExistingInstance")
    private static let dockPrefChangedNotification = Notification.Name("com.apple.dock.prefchanged")
    private static let accessibilityChangedNotification = Notification.Name("com.apple.accessibility.api")

    private let settings = DockFlipSettings()
    private lazy var eventTapService = DockEventTapService(settings: settings)

    // 全部 UI 相关对象按需懒创建并在关闭后立即释放，后台常驻时零 SwiftUI / CoreAnimation / GPU 显存占用
    private var launchAtLogin: LaunchAtLoginManager?
    private var appState: AppState?
    private var permissionOnboarding: PermissionOnboardingController?
    private var statusItem: NSStatusItem?
    private var settingsWindow: SettingsWindow?

    private var isAccessibilityTrusted: Bool = false
    private var isEventTapRunning: Bool = false
    private var hotKeyRegistrationError: String? = nil
    private var hotKeyMonitor: GlobalHotKeyMonitor?
    private var recoveryTimer: Timer?
    private var retryReason: RetryReason?
    private var retryAttempt = 0
    private var terminating = false
    private var deferredLaunch = false
    private var authorizingInSettings = false
    private var pendingOpenSettingsAfterAuth = false
    private var didPresentLaunchUI = false
    private var wakeRecoveryWorkItem: DispatchWorkItem?
    private enum Suspension { case sleep, display, inactiveUser, locked }
    private var suspensions = Set<Suspension>()
    private var systemSuspended: Bool { !suspensions.isEmpty }
    private var memoryReclaimWorkItem: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var terminatedAsDuplicate: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例硬守卫：禁止同时运行多个 DockFlip（避免重复拦截）
        let bundleID = Bundle.main.bundleIdentifier ?? "com.dockflip.app"
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let existingInstances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
        if !existingInstances.isEmpty {
            terminatedAsDuplicate = true
            DistributedNotificationCenter.default().postNotificationName(
                Self.reopenExistingInstanceNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            NSApp.terminate(nil)
            return
        }

        configureCallbacks()
        observeSystemChanges()
        detectSuspensionAtLaunch(CGSessionCopyCurrentDictionary() as? [String: Any])
        guard !systemSuspended else {
            deferredLaunch = true
            return
        }
        pollAccessibilityStatus()
        presentLaunchUI()
    }

    private func detectSuspensionAtLaunch(_ info: [String: Any]?) {
        if info?["CGSSessionScreenIsLocked"] as? Bool == true { handleSuspension(.locked, entering: true) }
        if info?[kCGSessionOnConsoleKey as String] as? Bool == false { handleSuspension(.inactiveUser, entering: true) }
    }

    // 休眠时分布式通知可能丢失。用户实际回到应用时，核实登录会话后再解除挂起。
    private func reconcileActiveSession() {
        guard systemSuspended, let info = CGSessionCopyCurrentDictionary() as? [String: Any],
              info[kCGSessionOnConsoleKey as String] as? Bool == true,
              info["CGSSessionScreenIsLocked"] as? Bool != true else { return }
        handleSuspension(.locked, entering: false)
        handleSuspension(.inactiveUser, entering: false)
        handleSuspension(.display, entering: false)
        handleSuspension(.sleep, entering: false)
    }

    private func presentLaunchUI() {
        deferredLaunch = false
        didPresentLaunchUI = true
        syncAccessUI()
        let trusted = isAccessibilityTrusted
        let requestedSettings = CommandLine.arguments.contains("--open-settings")
        #if DEBUG
        if CommandLine.arguments.contains("--preview-welcome") {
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

    func applicationDidBecomeActive(_ notification: Notification) {
        reconcileActiveSession()
        if !isAccessibilityTrusted { checkPermissionOnActivation() }
        else if settingsWindow != nil || permissionOnboarding != nil { pollAccessibilityStatus() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if eventTapService.shouldSuppressSelfReopen() {
            return false
        }
        handleReopenRequest()
        return true
    }

    private func handleReopenRequest() {
        showSettingsWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if terminatedAsDuplicate {
            return
        }
        wakeRecoveryWorkItem?.cancel()
        memoryReclaimWorkItem?.cancel()
        memoryReclaimWorkItem = nil
        terminating = true
        cancelRecovery()
        permissionOnboarding?.closeAll()
        permissionOnboarding = nil
        syncStatusItemVisibility(hide: true)
        closeAndReleaseSettingsWindow()
        hotKeyMonitor?.stop()
        hotKeyMonitor = nil
        eventTapService.stop()
        MinimizedWindowSpaceRegistry.shared.clearManagedWindows()

        if let screenObserver = screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        workspaceObservers.removeAll()
        for observer in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        distributedObservers.removeAll()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: L10n.string("app.name"))
        guard isAccessibilityTrusted else {
            appMenu.addItem(withTitle: L10n.string("menu.close_window"),
                            action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
            appMenu.addItem(withTitle: L10n.string("action.quit_app"),
                            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            appMenuItem.submenu = appMenu
            mainMenu.addItem(appMenuItem)
            NSApp.windowsMenu = nil
            NSApp.servicesMenu = nil
            NSApp.mainMenu = mainMenu
            return
        }
        appMenu.addItem(withTitle: L10n.string("menu.about"),
                        action: #selector(menuOpenAbout), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.string("menu.settings"),
                        action: #selector(menuOpenSettingsWindow), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        let services = NSMenu(title: L10n.string("menu.services"))
        appMenu.addItem(withTitle: services.title, action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.string("menu.hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: L10n.string("menu.hide_others"),
                                         action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: L10n.string("menu.show_all"),
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.string("action.quit_app"),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let file = NSMenu(title: L10n.string("menu.file"))
        file.addItem(withTitle: L10n.string("menu.close_window"),
                     action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let fileMenuItem = NSMenuItem()
        fileMenuItem.submenu = file
        mainMenu.addItem(fileMenuItem)

        // Route editing shortcuts through the responder chain, including the search field editor.
        let edit = NSMenu(title: L10n.string("menu.edit"))
        edit.addItem(withTitle: L10n.string("menu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: L10n.string("menu.redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: L10n.string("menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L10n.string("menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L10n.string("menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L10n.string("menu.select_all"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editMenuItem = NSMenuItem()
        editMenuItem.submenu = edit
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: L10n.string("menu.window"))
        windowMenu.addItem(withTitle: L10n.string("menu.minimize"),
                           action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L10n.string("menu.zoom"),
                           action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: L10n.string("menu.front"),
                           action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    private func ensureUIContext() -> (AppState, LaunchAtLoginManager) {
        let loginManager = launchAtLogin ?? {
            let created = LaunchAtLoginManager()
            launchAtLogin = created
            return created
        }()
        let state = appState ?? {
            let created = AppState(settings: settings, launchAtLogin: loginManager, navigationDefaults: .standard)
            created.isEventTapRunning = isEventTapRunning
            created.hotKeyRegistrationError = hotKeyRegistrationError
            created.onSuspendGlobalHotKey = { [weak self] suspended in
                guard let self = self else { return }
                if suspended {
                    self.hotKeyMonitor?.stop()
                } else {
                    self.syncGlobalHotKey(enabled: self.settings.enableSettingsHotKey, hotKey: self.settings.settingsHotKey)
                }
            }
            created.onRetry = { [weak self] in self?.retryMonitoring() }
            created.onQuit = {
                NSApp.terminate(nil)
            }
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
        guard settingsWindow == nil, permissionOnboarding == nil else { return }
        appState = nil
        launchAtLogin = nil
        scheduleIdleMemoryReclaim()
    }

    /// 窗口与弹窗全部关闭后，温和触发 libmalloc 释放空闲脏页归还系统，压低后台常驻物理内存占用
    private func scheduleIdleMemoryReclaim() {
        memoryReclaimWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self,
                  self.settingsWindow == nil,
                  self.permissionOnboarding == nil else {
                return
            }
            malloc_zone_pressure_relief(nil, 0)
        }
        memoryReclaimWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func showPermissionOnboarding(activate: Bool = true) {
        let controller = permissionOnboarding ?? {
            let created = PermissionOnboardingController(settings: settings)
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
                guard self.isAccessibilityTrusted else {
                    self.cancelRecovery()
                    NSApp.terminate(nil)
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
            self?.pollAccessibilityStatus()
        }
        eventTapService.onHealthChanged = { [weak self] running in
            guard let self, !self.terminating, !self.systemSuspended, self.settings.isEnabled, self.isAccessibilityTrusted else { return }
            self.updateRunningStatus(running)
        }

        settings.$isEnabled
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                // @Published 在 didSet 更新配置快照前发送。暂停立即取消动作，恢复须等快照写入。
                if !enabled {
                    self.cancelRecovery()
                    self.eventTapService.setPaused(true)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.settings.isEnabled == enabled else { return }
                    self.pollAccessibilityStatus()
                }
            }
            .store(in: &cancellables)

        settings.$applicationRules
            .dropFirst()
            .sink { [weak self] rules in
                guard let self else { return }
                let previous = self.settings.applicationRules.filter { $0.behavior == .managed }
                let retained = Set(rules.filter { $0.behavior == .managed }.map(\.path))
                let removed = Set(previous.map(\.path)).subtracting(retained)
                guard !removed.isEmpty else { return }
                for app in NSWorkspace.shared.runningApplications {
                    guard MinimizedWindowSpaceRegistry.shared.hasManagedActivity(pid: app.processIdentifier) else { continue }
                    if let url = app.bundleURL, let oldRule = self.settings.applicationRule(for: url),
                       removed.contains(oldRule.path) {
                        MinimizedWindowSpaceRegistry.shared.clearManagedWindows(pid: app.processIdentifier)
                    }
                }
            }
            .store(in: &cancellables)

        settings.$hideStatusBarIcon
            .dropFirst()
            .sink { [weak self] hide in
                self?.syncStatusItemVisibility(hide: hide)
            }
            .store(in: &cancellables)

        settings.$showInDock
            .dropFirst()
            .sink { [weak self] show in
                self?.syncDockIconVisibility(showInDock: show)
            }
            .store(in: &cancellables)

        settings.$enableSettingsHotKey
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self = self else { return }
                self.syncGlobalHotKey(enabled: enabled, hotKey: self.settings.settingsHotKey)
            }
            .store(in: &cancellables)

        settings.$settingsHotKey
            .dropFirst()
            .sink { [weak self] combo in
                guard let self, self.settings.enableSettingsHotKey else { return }
                self.syncGlobalHotKey(enabled: true, hotKey: combo)
            }
            .store(in: &cancellables)

        settings.$appLanguage
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshLocalizedChrome()
            }
            .store(in: &cancellables)
    }

    private func refreshLocalizedChrome() {
        setupMainMenu()
        updateStatusIconAppearance()
        appState?.shortcutRecorder.clearFeedback()
        if hotKeyRegistrationError != nil, let hotKey = settings.settingsHotKey {
            let errorMessage = L10n.format("conflict.global_occupied", hotKey.displayString)
            hotKeyRegistrationError = errorMessage
            appState?.hotKeyRegistrationError = errorMessage
        }
    }

    private func setStatusFlags(trusted: Bool, running: Bool) {
        if trusted { authorizingInSettings = false }
        let accessChanged = isAccessibilityTrusted != trusted
        if accessChanged {
            isAccessibilityTrusted = trusted
        }
        if isEventTapRunning != running {
            isEventTapRunning = running
            appState?.isEventTapRunning = running
        }
        if accessChanged && didPresentLaunchUI {
            syncAccessUI()
            if !trusted && permissionOnboarding == nil {
                showPermissionOnboarding(activate: NSApp.isActive)
            }
        }
        updateStatusIconAppearance()
    }

    // Only the permission window is available until macOS grants access.
    private func syncAccessUI() {
        if !isAccessibilityTrusted { closeAndReleaseSettingsWindow() }
        setupMainMenu()
        syncStatusItemVisibility(hide: settings.hideStatusBarIcon)
        syncGlobalHotKey(enabled: settings.enableSettingsHotKey, hotKey: settings.settingsHotKey)
        syncDockIconVisibility(showInDock: settings.showInDock)
    }

    private func allowAppAccess() -> Bool {
        guard !terminating, !systemSuspended else { return false }
        pollAccessibilityStatus()
        guard isAccessibilityTrusted else {
            showPermissionOnboarding()
            return false
        }
        return true
    }

    private func syncDockIconVisibility(showInDock: Bool) {
        let targetPolicy: NSApplication.ActivationPolicy = isAccessibilityTrusted && showInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != targetPolicy else { return }

        let settingsWasVisible = settingsWindow?.isVisible ?? false
        NSApp.setActivationPolicy(targetPolicy)
        if settingsWasVisible, let window = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func syncStatusItemVisibility(hide: Bool) {
        if !isAccessibilityTrusted || hide {
            if let item = statusItem {
                item.menu?.cancelTracking()
                item.menu?.delegate = nil
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        } else {
            if statusItem == nil {
                setupStatusItem()
            }
            updateStatusIconAppearance()
        }
    }

    private func ensureHotKeyMonitor() -> GlobalHotKeyMonitor {
        if let hotKeyMonitor { return hotKeyMonitor }
        let monitor = GlobalHotKeyMonitor { [weak self] in
            Task { @MainActor in
                self?.showSettingsWindow()
            }
        }
        hotKeyMonitor = monitor
        return monitor
    }

    private func syncGlobalHotKey(enabled: Bool, hotKey: KeyCombo?) {
        if isAccessibilityTrusted, enabled, let hotKey {
            let registered = ensureHotKeyMonitor().start(hotKey: hotKey)
            let errorMessage = registered ? nil : L10n.format("conflict.global_occupied", hotKey.displayString)
            hotKeyRegistrationError = errorMessage
            appState?.hotKeyRegistrationError = errorMessage
        } else {
            hotKeyMonitor?.stop()
            hotKeyRegistrationError = nil
            appState?.hotKeyRegistrationError = nil
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageOnly
        let menu = NSMenu(title: L10n.string("app.name"))
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func closeAndReleaseSettingsWindow() {
        appState?.shortcutRecorder.stopRecording()
        guard let window = settingsWindow else { return }
        // A file chooser can itself be attached to a rule editor sheet.
        var sheets = [NSWindow]()
        var current = window.attachedSheet
        while let sheet = current {
            sheets.append(sheet)
            current = sheet.attachedSheet
        }
        for sheet in sheets.reversed() { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
        window.delegate = nil
        window.orderOut(nil)
        window.contentViewController = nil
        window.close()
        settingsWindow = nil
        releaseUIContextIfIdle()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        launchAtLogin?.refreshStatus()
        pollAccessibilityStatus()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        appState?.shortcutRecorder.stopRecording()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window = notification.object as? SettingsWindow, window === settingsWindow else { return }
        window.handleLiveResizeEnded()
    }

    func windowWillMiniaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        appState?.shortcutRecorder.stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow, closedWindow === settingsWindow else {
            return
        }
        appState?.shortcutRecorder.stopRecording()
        settingsWindow?.contentViewController = nil
        settingsWindow?.delegate = nil
        settingsWindow = nil
        releaseUIContextIfIdle()
    }

    func showSettingsWindow(selecting tab: SettingsTab? = nil) {
        guard allowAppAccess() else { return }
        // 用户可能已通过菜单或快捷键打开设置，无须在授权完成后再次唤起。
        pendingOpenSettingsAfterAuth = false
        permissionOnboarding?.closeAll()
        permissionOnboarding = nil

        let (state, loginManager) = ensureUIContext()
        if let tab { state.navigation.selectedTab = tab }
        loginManager.refreshStatus()

        if settingsWindow == nil {
            let view = SettingsWindowView(
                appState: state, settings: settings, launchAtLogin: loginManager,
                navigation: state.navigation, recorder: state.shortcutRecorder
            )
            let window = SettingsWindow(view: view)
            window.delegate = self
            window.center()
            self.settingsWindow = window
        }

        guard let window = settingsWindow else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func observeSystemChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDockZones()
            }
        }

        let wsCenter = NSWorkspace.shared.notificationCenter

        // 监听应用激活事件：通过 @objc selector 直接同步写入刚激活保护时间窗（零闭包/Task 分配、零额外派发）
        wsCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceAppDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                MinimizedWindowSpaceRegistry.shared.clear(pid: app.processIdentifier)
            }
        )

        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.eventTapService.recordActiveSpaceChanged()
                    self?.refreshDockZones()
                }
            }
        )

        let dnc = DistributedNotificationCenter.default()

        // 监听二次启动发来的唤起通知（隐藏状态栏图标后再次打开应用直接进入设置）
        distributedObservers.append(
            dnc.addObserver(
                forName: Self.reopenExistingInstanceNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.handleReopenRequest()
                }
            }
        )

        // 监听系统 Dock 偏好变更（如用户切换 Dock 位置：底部/左侧/右侧 或调整图标大小）
        distributedObservers.append(
            dnc.addObserver(
                forName: Self.dockPrefChangedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshDockZones()
                }
            }
        )

        // 事件驱动监听辅助功能权限变更，授权或吊销时无需等待轮询立即响应
        distributedObservers.append(
            dnc.addObserver(
                forName: Self.accessibilityChangedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.pollAccessibilityStatus()
                }
            }
        )

        // 锁屏、显示器休眠、系统睡眠和快速切换用户可重叠，只有最后一个状态解除才恢复。
        for (name, entering) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributedObservers.append(dnc.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSuspension(.locked, entering: entering) }
            })
        }
        let transitions: [(Notification.Name, Suspension, Bool)] = [
            (NSWorkspace.willSleepNotification, .sleep, true),
            (NSWorkspace.didWakeNotification, .sleep, false),
            (NSWorkspace.screensDidSleepNotification, .display, true),
            (NSWorkspace.screensDidWakeNotification, .display, false),
            (NSWorkspace.sessionDidResignActiveNotification, .inactiveUser, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, .inactiveUser, false)
        ]
        for (name, reason, entering) in transitions {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSuspension(reason, entering: entering) }
            })
        }
    }

    @objc private func handleWorkspaceAppDidActivate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        guard !systemSuspended else { return }
        eventTapService.recordApplicationActivated(pid: app.processIdentifier)
        checkSettingsTransition(app)
    }

    private func handleSuspension(_ reason: Suspension, entering: Bool) {
        guard !terminating else { return }
        let wasSuspended = systemSuspended
        if entering { suspensions.insert(reason) } else { suspensions.remove(reason) }
        guard wasSuspended != systemSuspended else { return }
        wakeRecoveryWorkItem?.cancel()
        wakeRecoveryWorkItem = nil
        if entering {
            authorizingInSettings = false
            appState?.shortcutRecorder.stopRecording()
            cancelRecovery()
            eventTapService.setPaused(true)
            setStatusFlags(trusted: isAccessibilityTrusted, running: false)
            return
        }

        pollAccessibilityStatus()
        if deferredLaunch { presentLaunchUI() }
        guard isEventTapRunning else { return }
        // 唤醒后再核对一次显示器和监听状态。仅失效的监听需要修复。
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.wakeRecoveryWorkItem = nil
            guard !self.terminating, !self.systemSuspended, self.isEventTapRunning else { return }
            self.refreshDockZones()
            self.eventTapService.ensureHealthy()
        }
        wakeRecoveryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
    }

    private func refreshDockZones() {
        guard !systemSuspended else { return }
        eventTapService.updateDockZones(DockHitZoneTester.currentDockZones())
    }

    private func retryMonitoring() {
        cancelRecovery()
        pollAccessibilityStatus()
    }

    private func updateRunningStatus(_ running: Bool) {
        setStatusFlags(trusted: true, running: running)
        if let permissionOnboarding {
            let result: PermissionResult
            if !settings.isEnabled {
                result = .init(action: .resume, detail: L10n.string("onboarding.paused"))
            } else if !isEventTapRunning {
                result = .init(action: .retry, detail: L10n.string("onboarding.stopped"))
            } else {
                let key = settings.flipAction == .hide ? "onboarding.welcome.subtitle" : "onboarding.minimize"
                let detail = settings.applicationRules.isEmpty ? L10n.string(key) : L10n.string("onboarding.with_rules")
                result = .init(action: .finish, detail: detail)
            }
            permissionOnboarding.handleAuthorizationGranted(result)
        }
        scheduleRecovery()
    }

    // 通知和主动打开设置随时生效。计时器只兜底漏掉的通知或启动失败，每次仅保留一个。
    private enum RetryReason {
        case guide, permission, listener

        func delay(after attempts: Int) -> TimeInterval {
            switch self {
            case .guide:
                // 进入引导的前半分钟保持快速响应，长时间未操作时逐步放缓。
                if attempts < 60 { return 0.5 }
                if attempts < 120 { return 1 }
                if attempts < 144 { return 5 }
                return 30
            case .permission, .listener:
                let delays: [TimeInterval] = self == .listener
                    ? [1, 3, 10, 30, 60, 120, 300] : [5, 15, 30, 60, 120, 300]
                return delays[min(attempts, delays.count - 1)]
            }
        }
    }

    private func cancelRecovery() {
        recoveryTimer?.invalidate()
        recoveryTimer = nil
        retryReason = nil
        retryAttempt = 0
    }

    private func scheduleRecovery() {
        guard !terminating, !systemSuspended else { cancelRecovery(); return }
        let reason: RetryReason
        if !isAccessibilityTrusted && (permissionOnboarding?.isShowingAnyUI == true || (authorizingInSettings && settings.configSnapshot().isEnabled)) {
            reason = .guide
        } else if settings.isEnabled && !isEventTapRunning {
            reason = isAccessibilityTrusted ? .listener : .permission
        } else {
            cancelRecovery()
            return
        }
        if retryReason != reason {
            cancelRecovery()
            retryReason = reason
        }
        guard recoveryTimer == nil else { return }
        let interval = reason.delay(after: retryAttempt)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.recoveryTimer === timer else { return }
                self.recoveryTimer = nil
                self.retryAttempt += 1
                // 权限未变时不重复刷新界面或操作监听。
                let trusted = DockEventTapService.isAccessibilityTrusted()
                if !trusted && !self.isAccessibilityTrusted {
                    self.scheduleRecovery()
                } else {
                    self.pollAccessibilityStatus(trusted: trusted)
                }
            }
        }
        timer.tolerance = interval / 10
        recoveryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkSettingsTransition(_ app: NSRunningApplication) {
        permissionOnboarding?.frontmostChanged(app.bundleIdentifier)
        let leaving = authorizingInSettings
        authorizingInSettings = !isAccessibilityTrusted && app.bundleIdentifier == "com.apple.systempreferences"
        if leaving || authorizingInSettings { checkPermissionOnActivation() }
    }

    private func checkPermissionOnActivation() {
        guard !terminating, !systemSuspended, !isAccessibilityTrusted else { return }
        cancelRecovery()
        pollAccessibilityStatus()
    }

    @discardableResult
    private func pollAccessibilityStatus(trusted supplied: Bool? = nil) -> Bool {
        guard !terminating, !systemSuspended else { return isAccessibilityTrusted }
        let trusted = supplied ?? DockEventTapService.isAccessibilityTrusted()
        guard trusted else {
            eventTapService.setPaused(true)
            if isAccessibilityTrusted {
                MinimizedWindowSpaceRegistry.shared.clearManagedWindows()
                permissionOnboarding?.handleAuthorizationRevoked()
            }
            setStatusFlags(trusted: false, running: false)
            scheduleRecovery()
            return false
        }
        if settings.isEnabled {
            if !isEventTapRunning { refreshDockZones() }
            updateRunningStatus(eventTapService.start())
        } else {
            eventTapService.setPaused(true)
            updateRunningStatus(false)
        }
        return true
    }

    private func updateStatusIconAppearance() {
        guard let button = statusItem?.button else { return }
        let status = MonitoringStatus(isEnabled: settings.isEnabled, isRunning: isEventTapRunning)
        let image = AppIconLoader.menuBarIcon(for: status)
        if button.image !== image { button.image = image }
        button.setAccessibilityLabel(L10n.string("app.name"))
        button.setAccessibilityValue(status.title)
        button.toolTip = L10n.string("app.name") + " — " + status.title
    }

    private enum StatusMenuMode {
        case standard, context, diagnostics

        init(event: NSEvent?) {
            if event?.modifierFlags.contains(.option) == true {
                self = .diagnostics
            } else if event?.type == .rightMouseDown || event?.type == .rightMouseUp
                        || event?.modifierFlags.contains(.control) == true {
                self = .context
            } else {
                self = .standard
            }
        }
    }

    // AppKit owns tracking, focus, keyboard navigation and dismissal.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        let mode = StatusMenuMode(event: NSApp.currentEvent)
        reconcileActiveSession()
        guard allowAppAccess() else {
            menu.removeAllItems()
            menu.cancelTracking()
            return
        }
        populateStatusMenu(menu, mode: mode)
    }

    private func populateStatusMenu(_ menu: NSMenu, mode: StatusMenuMode) {
        menu.removeAllItems()
        guard isAccessibilityTrusted else { return }
        @discardableResult
        func command(_ title: String, _ symbol: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }

        if mode == .diagnostics {
            command(L10n.string("menu.copy_diagnostics"), "doc.on.doc", #selector(menuCopyDiagnostics))
            command(L10n.string("rules.manage"), SettingsTab.rules.symbol, #selector(menuOpenRules))
        } else {
            if settings.isEnabled && !isEventTapRunning {
                command(L10n.string("menu.retry"), "arrow.clockwise", #selector(menuRetry))
            }
            command(L10n.string(settings.isEnabled ? "menu.pause" : "menu.resume"),
                    settings.isEnabled ? "pause.circle" : "play.circle", #selector(menuToggleEnabled))
            if mode == .context {
                menu.addItem(.separator())
                for behavior in [ApplicationBehavior.hide, .minimizeAll, .minimizeFront] {
                    let item = menu.addItem(withTitle: behavior.title, action: #selector(menuSelectBehavior(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = behavior
                    item.state = settings.defaultBehavior == behavior ? .on : .off
                }
                command(L10n.string("rules.manage"), SettingsTab.rules.symbol, #selector(menuOpenRules))
                menu.addItem(.separator())
                let exposeItem = command(L10n.string("menu.expose_right_click_close"), "xmark.rectangle", #selector(menuToggleExposeRightClickClose))
                exposeItem.state = settings.rightClickCloseInExpose ? .on : .off
            }
        }
        menu.addItem(.separator())
        command(L10n.string("menu.settings"), "gearshape", #selector(menuOpenSettingsWindow), key: ",")
        if mode == .context {
            command(L10n.string("menu.about"), SettingsTab.about.symbol, #selector(menuOpenAbout))
        }
        command(L10n.string("action.quit_app"), "power", #selector(menuQuit), key: "q")
    }

    @objc private func menuCopyDiagnostics() {
        guard isAccessibilityTrusted else { return }
        let config = settings.configSnapshot()
        let zones = DockHitZoneTester.currentDockZones()
        let orientation = DockOrientation.current()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let lines = [
            "DockFlip \(version) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "AccessibilityTrusted: \(isAccessibilityTrusted), EventTapRunning: \(isEventTapRunning)",
            "Enabled: \(config.isEnabled), Action: \(config.flipAction.rawValue), Scope: \(config.minimizeScope.rawValue), CurrentSpaceOnly: \(config.currentSpaceOnly), ExposeRightClickClose: \(config.rightClickCloseInExpose)",
            "RulesCount: \(settings.applicationRules.count)",
            "DockOrientation: \(orientation.rawValue), DockZones: \(zones.count), Screens: \(NSScreen.screens.count)"
        ]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    @objc private func menuRetry() { retryMonitoring() }

    @objc private func menuOpenRules() {
        showSettingsWindow(selecting: .rules)
    }

    @objc private func menuOpenAbout() { showSettingsWindow(selecting: .about) }

    @objc private func menuOpenSettingsWindow() {
        showSettingsWindow()
    }

    @objc private func menuToggleEnabled() {
        guard isAccessibilityTrusted else { return }
        settings.isEnabled.toggle()
    }

    @objc private func menuToggleExposeRightClickClose() {
        guard isAccessibilityTrusted else { return }
        settings.rightClickCloseInExpose.toggle()
    }

    @objc private func menuSelectBehavior(_ item: NSMenuItem) {
        guard isAccessibilityTrusted, let behavior = item.representedObject as? ApplicationBehavior else { return }
        settings.defaultBehavior = behavior
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
