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
    let navigation = SettingsNavigationState()
    let shortcutRecorder = ShortcutRecorderController()

    @Published var isAccessibilityTrusted: Bool = false
    @Published var isEventTapRunning: Bool = false
    @Published var hotKeyRegistrationError: String? = nil

    var onOpenSettingsWindow: (() -> Void)?
    var onOpenPermissionOnboarding: (() -> Void)?
    var onSuspendGlobalHotKey: ((Bool) -> Void)?
    var onQuit: (() -> Void)?

    init(settings: DockFlipSettings, launchAtLogin: LaunchAtLoginManager) {
        self.settings = settings
        self.launchAtLogin = launchAtLogin
    }

    func openSettingsWindow() {
        onOpenSettingsWindow?()
    }

    func openPermissionOnboarding() {
        onOpenPermissionOnboarding?()
    }

    func quitApp() {
        onQuit?()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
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
    private var popover: NSPopover?
    private var popoverOutsideClickMonitor: Any?
    private var lastPopoverCloseTime: TimeInterval = 0
    private var settingsWindow: NSWindow?

    private var isAccessibilityTrusted: Bool = false
    private var isEventTapRunning: Bool = false
    private var hotKeyRegistrationError: String? = nil
    private var hotKeyMonitor: GlobalHotKeyMonitor?
    private var permissionTimer: Timer?
    private var pendingOpenSettingsAfterAuth: Bool = false
    private var wakeRecoveryWorkItems: [DispatchWorkItem] = []
    private var memoryReclaimWorkItem: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var terminatedAsDuplicate: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例硬守卫：禁止同时运行多个 DockFlip（避免重复拦截或互相重置 TCC 权限）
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

        syncDockIconVisibility(showInDock: settings.showInDock)

        setupMainMenu()
        configureCallbacks()
        syncStatusItemVisibility(hide: settings.hideStatusBarIcon)
        syncGlobalHotKey(enabled: settings.enableSettingsHotKey, hotKey: settings.settingsHotKey)
        observeSystemChanges()

        refreshDockZones()
        let trusted = startEventTapOrPollPermissions()
        updateStatusIconAppearance()

        let requestedSettings = CommandLine.arguments.contains("--open-settings")
        if !trusted {
            pendingOpenSettingsAfterAuth = requestedSettings
            showPermissionOnboarding()
        } else if requestedSettings {
            showSettingsWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if eventTapService.shouldSuppressSelfReopen() {
            return false
        }
        handleReopenRequest()
        return true
    }

    private func handleReopenRequest() {
        if !DockEventTapService.isAccessibilityTrusted() {
            showPermissionOnboarding()
        } else {
            showSettingsWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if terminatedAsDuplicate {
            return
        }
        cancelWakeRecoveryWorkItems()
        memoryReclaimWorkItem?.cancel()
        memoryReclaimWorkItem = nil
        permissionTimer?.invalidate()
        permissionTimer = nil
        permissionOnboarding?.closeAll()
        permissionOnboarding = nil
        closeAndReleasePopover()
        closeAndReleaseSettingsWindow()
        hotKeyMonitor?.stop()
        hotKeyMonitor = nil
        eventTapService.stop()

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
        let appMenu = NSMenu()
        appMenu.addItem(
            NSMenuItem(
                title: L10n.string("menu.settings"),
                action: #selector(menuOpenSettingsWindow),
                keyEquivalent: ","
            )
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            NSMenuItem(
                title: L10n.string("action.quit_app"),
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: "q"
            )
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: L10n.string("menu.window"))
        windowMenu.addItem(
            NSMenuItem(
                title: L10n.string("menu.close_window"),
                action: #selector(NSWindow.performClose(_:)),
                keyEquivalent: "w"
            )
        )
        windowMenu.addItem(
            NSMenuItem(
                title: L10n.string("menu.minimize"),
                action: #selector(NSWindow.performMiniaturize(_:)),
                keyEquivalent: "m"
            )
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func ensureUIContext() -> (AppState, LaunchAtLoginManager) {
        let loginManager = launchAtLogin ?? {
            let created = LaunchAtLoginManager()
            launchAtLogin = created
            return created
        }()
        let state = appState ?? {
            let created = AppState(settings: settings, launchAtLogin: loginManager)
            created.isAccessibilityTrusted = isAccessibilityTrusted
            created.isEventTapRunning = isEventTapRunning
            created.hotKeyRegistrationError = hotKeyRegistrationError
            created.onOpenSettingsWindow = { [weak self] in
                self?.showSettingsWindow()
            }
            created.onOpenPermissionOnboarding = { [weak self] in
                guard let self = self else { return }
                self.closeAndReleasePopover()
                self.showPermissionOnboarding()
            }
            created.onSuspendGlobalHotKey = { [weak self] suspended in
                guard let self = self else { return }
                if suspended {
                    self.hotKeyMonitor?.stop()
                } else {
                    self.syncGlobalHotKey(enabled: self.settings.enableSettingsHotKey, hotKey: self.settings.settingsHotKey)
                }
            }
            created.onQuit = {
                NSApp.terminate(nil)
            }
            created.shortcutRecorder.attach(
                settings: settings,
                onSuspendGlobalHotKey: created.onSuspendGlobalHotKey
            )
            appState = created
            return created
        }()
        return (state, loginManager)
    }

    private func releaseUIContextIfIdle() {
        guard settingsWindow == nil, popover == nil, permissionOnboarding == nil else { return }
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
                  self.popover == nil,
                  self.permissionOnboarding == nil else {
                return
            }
            malloc_zone_pressure_relief(nil, 0)
        }
        memoryReclaimWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func showPermissionOnboarding() {
        let controller = permissionOnboarding ?? {
            let created = PermissionOnboardingController()
            created.onCompletedAuthorization = { [weak self] in
                guard let self = self else { return }
                if self.pendingOpenSettingsAfterAuth {
                    self.pendingOpenSettingsAfterAuth = false
                    self.showSettingsWindow()
                }
            }
            created.onDidClose = { [weak self] in
                self?.permissionOnboarding = nil
                self?.releaseUIContextIfIdle()
            }
            permissionOnboarding = created
            return created
        }()
        controller.showWelcome()
    }

    private func configureCallbacks() {
        eventTapService.onAccessibilityRevoked = { [weak self] in
            Task { @MainActor in
                guard let self = self else { return }
                self.setStatusFlags(trusted: false, running: false)
                self.ensurePermissionPollingTimer()
                self.updateStatusIconAppearance()
            }
        }

        settings.$isEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self = self else { return }
                self.eventTapService.setPaused(!enabled)
                self.setStatusFlags(
                    trusted: self.isAccessibilityTrusted,
                    running: enabled && self.eventTapService.isRunning
                )
                self.updateStatusIconAppearance()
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
                guard let self = self else { return }
                self.syncGlobalHotKey(enabled: self.settings.enableSettingsHotKey, hotKey: combo)
            }
            .store(in: &cancellables)

        settings.$appLanguage
            .dropFirst()
            .sink { [weak self] _ in
                self?.refreshLocalizedChrome()
            }
            .store(in: &cancellables)
    }

    private func refreshLocalizedChrome() {
        setupMainMenu()
        settingsWindow?.title = L10n.string("window.settings.title")
        statusItem?.button?.toolTip = L10n.string("status_item.tooltip")
        appState?.shortcutRecorder.clearFeedback()
        if hotKeyRegistrationError != nil, let hotKey = settings.settingsHotKey {
            let errorMessage = L10n.format("conflict.global_occupied", hotKey.displayString)
            hotKeyRegistrationError = errorMessage
            appState?.hotKeyRegistrationError = errorMessage
        }
    }

    private func setStatusFlags(trusted: Bool, running: Bool) {
        isAccessibilityTrusted = trusted
        isEventTapRunning = running
        appState?.isAccessibilityTrusted = trusted
        appState?.isEventTapRunning = running
    }

    private func syncDockIconVisibility(showInDock: Bool) {
        let targetPolicy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != targetPolicy else { return }

        let settingsWasVisible = settingsWindow?.isVisible ?? false
        NSApp.setActivationPolicy(targetPolicy)
        if showInDock, let appIcon = NSImage(named: NSImage.applicationIconName) {
            NSApp.applicationIconImage = appIcon
        }
        if settingsWasVisible, let window = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func syncStatusItemVisibility(hide: Bool) {
        if hide {
            closeAndReleasePopover()
            if let item = statusItem {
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

    private func syncGlobalHotKey(enabled: Bool, hotKey: KeyCombo?) {
        if enabled, let hotKey = hotKey {
            if hotKeyMonitor == nil {
                hotKeyMonitor = GlobalHotKeyMonitor { [weak self] in
                    Task { @MainActor in
                        self?.showSettingsWindow()
                    }
                }
            }
            let registered = hotKeyMonitor?.start(hotKey: hotKey) ?? false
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
        if let button = item.button {
            button.image = makeStatusBarTemplateIcon()
            button.imagePosition = .imageOnly
            button.toolTip = L10n.string("status_item.tooltip")
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item
    }

    /// 矢量绘制 macOS 18×18 pt 标准模板状态栏图标（自动适配浅色/深色菜单栏）
    /// 造型：圆角窗口带标题栏线 + 从窗口内优雅翻出并垂直指向下方的弧形箭头 + 底部程序坞横线
    private func makeStatusBarTemplateIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else {
                return false
            }

            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            // 1. 顶部窗口圆角框（底边中部留白，右侧平滑汇入弧形箭头起笔）
            let winLeft: CGFloat = 2.0
            let winRight: CGFloat = 16.0
            let winBottom: CGFloat = 7.7
            let winTop: CGFloat = 16.3
            let r: CGFloat = 1.9
            let gapLeft: CGFloat = 6.9
            let archRightX: CGFloat = 12.5

            ctx.setLineWidth(1.48)
            let winPath = CGMutablePath()
            winPath.move(to: CGPoint(x: gapLeft, y: winBottom))
            winPath.addLine(to: CGPoint(x: winLeft + r, y: winBottom))
            winPath.addArc(
                tangent1End: CGPoint(x: winLeft, y: winBottom),
                tangent2End: CGPoint(x: winLeft, y: winBottom + r),
                radius: r
            )
            winPath.addLine(to: CGPoint(x: winLeft, y: winTop - r))
            winPath.addArc(
                tangent1End: CGPoint(x: winLeft, y: winTop),
                tangent2End: CGPoint(x: winLeft + r, y: winTop),
                radius: r
            )
            winPath.addLine(to: CGPoint(x: winRight - r, y: winTop))
            winPath.addArc(
                tangent1End: CGPoint(x: winRight, y: winTop),
                tangent2End: CGPoint(x: winRight, y: winTop - r),
                radius: r
            )
            winPath.addLine(to: CGPoint(x: winRight, y: winBottom + r))
            winPath.addArc(
                tangent1End: CGPoint(x: winRight, y: winBottom),
                tangent2End: CGPoint(x: winRight - r, y: winBottom),
                radius: r
            )
            winPath.addLine(to: CGPoint(x: archRightX, y: winBottom))
            ctx.addPath(winPath)
            ctx.strokePath()

            // 2. 窗口顶部标题栏横线
            let titleBarY: CGFloat = 13.9
            ctx.setLineWidth(1.32)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: winLeft + 0.4, y: titleBarY))
            ctx.addLine(to: CGPoint(x: winRight - 0.4, y: titleBarY))
            ctx.strokePath()

            // 3. 弧形向下收起箭头
            ctx.setLineWidth(1.48)
            let arrowShaft = CGMutablePath()
            arrowShaft.move(to: CGPoint(x: archRightX, y: winBottom))
            arrowShaft.addCurve(
                to: CGPoint(x: 9.0, y: 9.5),
                control1: CGPoint(x: archRightX, y: 11.7),
                control2: CGPoint(x: 9.0, y: 11.7)
            )
            arrowShaft.addLine(to: CGPoint(x: 9.0, y: 4.0))
            ctx.addPath(arrowShaft)
            ctx.strokePath()

            // 向下箭头尖端 ∨
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 6.7, y: 6.2))
            ctx.addLine(to: CGPoint(x: 9.0, y: 3.8))
            ctx.addLine(to: CGPoint(x: 11.3, y: 6.2))
            ctx.strokePath()

            // 4. 底部程序坞横线
            ctx.setLineWidth(1.55)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 3.6, y: 1.5))
            ctx.addLine(to: CGPoint(x: 14.4, y: 1.5))
            ctx.strokePath()

            return true
        }
        image.isTemplate = true
        return image
    }

    private func makePopover() -> NSPopover {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = StatusPopoverViewController(
            settings: settings,
            isTrusted: isAccessibilityTrusted,
            isRunning: isEventTapRunning,
            onOpenSettings: { [weak self] in
                self?.showSettingsWindow()
            },
            onOpenOnboarding: { [weak self] in
                guard let self = self else { return }
                self.closeAndReleasePopover()
                self.showPermissionOnboarding()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
        return pop
    }

    private func installPopoverOutsideClickMonitor() {
        removePopoverOutsideClickMonitor()
        popoverOutsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closeAndReleasePopover()
            }
        }
    }

    private func removePopoverOutsideClickMonitor() {
        if let monitor = popoverOutsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            popoverOutsideClickMonitor = nil
        }
    }

    private func closeAndReleasePopover() {
        removePopoverOutsideClickMonitor()
        guard let pop = popover else { return }
        pop.delegate = nil
        if pop.isShown {
            lastPopoverCloseTime = ProcessInfo.processInfo.systemUptime
            pop.performClose(nil)
        }
        pop.contentViewController = nil
        popover = nil
        releaseUIContextIfIdle()
    }

    private func closeAndReleaseSettingsWindow() {
        appState?.shortcutRecorder.stopRecording()
        guard let window = settingsWindow else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.contentViewController = nil
        window.close()
        settingsWindow = nil
        releaseUIContextIfIdle()
    }

    func popoverDidClose(_ notification: Notification) {
        removePopoverOutsideClickMonitor()
        lastPopoverCloseTime = ProcessInfo.processInfo.systemUptime
        popover?.contentViewController = nil
        popover?.delegate = nil
        popover = nil
        releaseUIContextIfIdle()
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

    func showSettingsWindow() {
        closeAndReleasePopover()

        refreshDockZones()
        pollAccessibilityStatus()
        let (state, loginManager) = ensureUIContext()
        loginManager.refreshStatus()

        if settingsWindow == nil {
            let hostingController = NSHostingController(
                rootView: SettingsWindowView(
                    appState: state,
                    settings: settings,
                    launchAtLogin: loginManager,
                    navigation: state.navigation,
                    recorder: state.shortcutRecorder
                )
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 490),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = L10n.string("window.settings.title")
            window.titlebarSeparatorStyle = .automatic
            window.isMovableByWindowBackground = false
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentViewController = hostingController
            window.center()
            self.settingsWindow = window
        }

        guard let window = settingsWindow else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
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
            wsCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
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

        let wakeNotifications: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in wakeNotifications {
            workspaceObservers.append(
                wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.handleSystemWakeOrSessionActive()
                    }
                }
            )
        }
    }

    @objc private func handleWorkspaceAppDidActivate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        eventTapService.recordApplicationActivated(pid: app.processIdentifier)
    }

    private func cancelWakeRecoveryWorkItems() {
        for item in wakeRecoveryWorkItems {
            item.cancel()
        }
        wakeRecoveryWorkItems.removeAll()
    }

    private func handleSystemWakeOrSessionActive() {
        cancelWakeRecoveryWorkItems()
        refreshDockZones()

        let firstCheck = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.refreshDockZones()
                self?.eventTapService.ensureHealthy(forceReinstall: true)
            }
        }
        let secondCheck = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.eventTapService.ensureHealthy(forceReinstall: false)
            }
        }
        wakeRecoveryWorkItems = [firstCheck, secondCheck]
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: firstCheck)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: secondCheck)
    }

    private func refreshDockZones() {
        let zones = DockHitZoneTester.currentDockZones()
        eventTapService.updateDockZones(zones)
    }

    @discardableResult
    private func startEventTapOrPollPermissions() -> Bool {
        let trusted = DockEventTapService.isAccessibilityTrusted()

        if trusted {
            if settings.isEnabled {
                let started = eventTapService.start()
                setStatusFlags(trusted: true, running: started)
                if started {
                    permissionTimer?.invalidate()
                    permissionTimer = nil
                } else {
                    ensurePermissionPollingTimer()
                }
            } else {
                eventTapService.setPaused(true)
                setStatusFlags(trusted: true, running: false)
                permissionTimer?.invalidate()
                permissionTimer = nil
            }
        } else {
            setStatusFlags(trusted: false, running: false)
            ensurePermissionPollingTimer()
        }

        updateStatusIconAppearance()
        return trusted
    }

    private func ensurePermissionPollingTimer() {
        guard permissionTimer == nil else { return }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollAccessibilityStatus()
            }
        }
    }

    private func pollAccessibilityStatus() {
        let trusted = DockEventTapService.isAccessibilityTrusted()
        if trusted {
            refreshDockZones()
            let running: Bool
            if settings.isEnabled {
                running = eventTapService.start()
            } else {
                eventTapService.setPaused(true)
                running = false
            }
            setStatusFlags(trusted: true, running: running)
            if running || !settings.isEnabled {
                permissionTimer?.invalidate()
                permissionTimer = nil
            }
            permissionOnboarding?.handleAuthorizationGranted()
        } else {
            setStatusFlags(trusted: false, running: false)
        }
        updateStatusIconAppearance()
    }

    private func updateStatusIconAppearance() {
        guard let button = statusItem?.button else { return }
        let active = isAccessibilityTrusted && settings.isEnabled && isEventTapRunning
        button.appearsDisabled = !active
    }

    @objc private func handleStatusItemClick(_ sender: AnyObject?) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            closeAndReleasePopover()
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if let existing = popover, existing.isShown {
            closeAndReleasePopover()
            return
        }
        if ProcessInfo.processInfo.systemUptime - lastPopoverCloseTime < 0.2 {
            return
        }

        refreshDockZones()
        pollAccessibilityStatus()
        let pop = makePopover()
        self.popover = pop
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()

        let hasOtherVisibleWindow = (settingsWindow != nil) || (permissionOnboarding?.isShowingAnyUI ?? false)
        if !hasOtherVisibleWindow && !settings.showInDock {
            NSRunningApplication.current.activate(options: [])
        }
        installPopoverOutsideClickMonitor()
    }

    private func showContextMenu() {
        guard let item = statusItem, let button = item.button else { return }
        let menu = NSMenu()

        // 1. 若尚未授权，置顶显示授权入口
        if !isAccessibilityTrusted {
            let permItem = NSMenuItem(title: L10n.string("menu.grant_accessibility"), action: #selector(menuOpenAccessibility), keyEquivalent: "")
            permItem.target = self
            menu.addItem(permItem)
            menu.addItem(.separator())
        }

        // 2. 运行启停控制
        let toggleTitle = settings.isEnabled
            ? L10n.string("menu.pause")
            : L10n.string("menu.resume")
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggleEnabled), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        // 3. 点击动作模式切换（隐藏 / 最小化）
        let hideModeItem = NSMenuItem(title: FlipAction.hide.title, action: #selector(menuSelectHideMode), keyEquivalent: "")
        hideModeItem.target = self
        hideModeItem.state = (settings.flipAction == .hide) ? .on : .off
        menu.addItem(hideModeItem)

        let minimizeModeItem = NSMenuItem(title: FlipAction.minimize.title, action: #selector(menuSelectMinimizeMode), keyEquivalent: "")
        minimizeModeItem.target = self
        minimizeModeItem.state = (settings.flipAction == .minimize) ? .on : .off
        menu.addItem(minimizeModeItem)

        menu.addItem(.separator())

        // 4. 设置与退出（遵循 macOS HIG：设置靠下、退出始终置底）
        let settingsItem = NSMenuItem(title: L10n.string("menu.open_settings"), action: #selector(menuOpenSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L10n.string("action.quit_app"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    @objc private func menuOpenSettingsWindow() {
        showSettingsWindow()
    }

    @objc private func menuToggleEnabled() {
        settings.isEnabled.toggle()
    }

    @objc private func menuSelectHideMode() {
        settings.flipAction = .hide
    }

    @objc private func menuSelectMinimizeMode() {
        settings.flipAction = .minimize
    }

    @objc private func menuOpenAccessibility() {
        showPermissionOnboarding()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
