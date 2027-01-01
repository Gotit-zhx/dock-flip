import AppKit
import DockFlipCore
import Foundation

/// Owns the macOS menu bar `NSStatusItem`, dynamic status menus (standard / context / Option-diagnostics),
/// the application `NSMenu` bar, and diagnostics clipboard export.
@MainActor
package final class StatusMenuController: NSObject, NSMenuDelegate {
    package enum Mode: Equatable {
        case standard
        case context
        case diagnostics

        init(event: NSEvent?) {
            if event?.modifierFlags.contains(.option) == true {
                self = .diagnostics
            } else if event?.type == .rightMouseDown || event?.type == .rightMouseUp
                || event?.modifierFlags.contains(.control) == true
            {
                self = .context
            } else {
                self = .standard
            }
        }
    }

    struct Actions {
        let onPrepareMenuOpen: @MainActor () -> Bool
        let onRetry: @MainActor () -> Void
        let onToggleEnabled: @MainActor () -> Void
        let onSelectBehavior: @MainActor (ApplicationBehavior) -> Void
        let onToggleExposeClose: @MainActor () -> Void
        let onToggleExposeSpaceClose: @MainActor () -> Void
        let onOpenSettings: @MainActor (SettingsTab?) -> Void
        let onQuit: @MainActor () -> Void
    }

    private let settings: DockFlipSettings
    private let runtimeStatus: RuntimeStatusStore
    private let ports: AppLifecyclePort
    private let actions: Actions
    private(set) var statusItem: NSStatusItem?

    init(
        settings: DockFlipSettings,
        runtimeStatus: RuntimeStatusStore,
        ports: AppLifecyclePort,
        actions: Actions
    ) {
        self.settings = settings
        self.runtimeStatus = runtimeStatus
        self.ports = ports
        self.actions = actions
        super.init()
    }

    func syncStatusItemVisibility(hide: Bool) {
        if !runtimeStatus.isAccessibilityTrusted || hide {
            if let item = statusItem {
                item.menu?.cancelTracking()
                item.menu?.delegate = nil
                ports.removeStatusItem(item)
                statusItem = nil
            }
        } else {
            if statusItem == nil {
                let item = ports.makeStatusItem()
                item.button?.imagePosition = .imageOnly
                let menu = NSMenu(title: L10n.string("app.name"))
                menu.delegate = self
                item.menu = menu
                statusItem = item
            }
            updateStatusIconAppearance()
        }
    }

    func updateStatusIconAppearance() {
        guard let button = statusItem?.button else { return }
        let status = runtimeStatus.monitoringStatus(isEnabled: settings.isEnabled)
        let image = StatusItemIcon.image(for: status)
        if button.image !== image {
            button.image = image
        }
        button.setAccessibilityLabel(L10n.string("app.name"))
        button.setAccessibilityValue(status.title)
        button.toolTip = L10n.format("status.tooltip", L10n.string("app.name"), status.title)
    }

    func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: L10n.string("app.name"))

        guard runtimeStatus.isAccessibilityTrusted else {
            appMenu.addItem(
                withTitle: L10n.string("menu.close_window"),
                action: #selector(NSWindow.performClose(_:)),
                keyEquivalent: "w"
            )
            appMenu.addItem(
                withTitle: L10n.string("action.quit_app"),
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: "q"
            )
            appMenuItem.submenu = appMenu
            mainMenu.addItem(appMenuItem)
            ports.setMainMenu(mainMenu, windowsMenu: nil, servicesMenu: nil)
            return
        }

        appMenu.addItem(
            withTitle: L10n.string("menu.about"),
            action: #selector(menuOpenAbout),
            keyEquivalent: ""
        ).target = self
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: L10n.string("menu.settings"),
            action: #selector(menuOpenSettingsWindow),
            keyEquivalent: ","
        ).target = self
        appMenu.addItem(.separator())
        let services = NSMenu(title: L10n.string("menu.services"))
        appMenu.addItem(withTitle: services.title, action: nil, keyEquivalent: "").submenu = services
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: L10n.string("menu.hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: L10n.string("menu.hide_others"),
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(
            withTitle: L10n.string("menu.show_all"),
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: L10n.string("action.quit_app"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let file = NSMenu(title: L10n.string("menu.file"))
        file.addItem(
            withTitle: L10n.string("menu.close_window"),
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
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
        edit.addItem(
            withTitle: L10n.string("menu.select_all"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editMenuItem = NSMenuItem()
        editMenuItem.submenu = edit
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: L10n.string("menu.window"))
        windowMenu.addItem(
            withTitle: L10n.string("menu.minimize"),
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        windowMenu.addItem(
            withTitle: L10n.string("menu.zoom"),
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        windowMenu.addItem(.separator())
        windowMenu.addItem(
            withTitle: L10n.string("menu.front"),
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: ""
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        ports.setMainMenu(mainMenu, windowsMenu: windowMenu, servicesMenu: services)
    }

    // AppKit owns tracking, focus, keyboard navigation and dismissal.
    package func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        let mode = Mode(event: ports.currentEvent)
        guard actions.onPrepareMenuOpen() else {
            menu.removeAllItems()
            menu.cancelTracking()
            return
        }
        populateStatusMenu(menu, mode: mode)
    }

    func populateStatusMenu(_ menu: NSMenu, mode: Mode) {
        menu.removeAllItems()
        guard runtimeStatus.isAccessibilityTrusted else { return }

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
            if settings.isEnabled && !runtimeStatus.isEventTapRunning {
                command(L10n.string("menu.retry"), "arrow.clockwise", #selector(menuRetry))
            }
            command(
                L10n.string(settings.isEnabled ? "menu.pause" : "menu.resume"),
                settings.isEnabled ? "pause.circle" : "play.circle",
                #selector(menuToggleEnabled)
            )
            if mode == .context {
                menu.addItem(.separator())
                for behavior in ApplicationBehavior.defaultChoices {
                    let item = menu.addItem(
                        withTitle: behavior.title,
                        action: #selector(menuSelectBehavior(_:)),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = behavior
                    item.state = settings.defaultBehavior == behavior ? .on : .off
                }
                command(L10n.string("rules.manage"), SettingsTab.rules.symbol, #selector(menuOpenRules))
                menu.addItem(.separator())
                let exposeItem = command(
                    L10n.string("menu.expose_right_click_close"),
                    "xmark.circle",
                    #selector(menuToggleExposeRightClickClose)
                )
                exposeItem.state = settings.rightClickCloseInExpose ? .on : .off
                let exposeSpaceItem = command(
                    L10n.string("menu.expose_right_click_close_space"),
                    "xmark.rectangle",
                    #selector(menuToggleExposeRightClickCloseSpace)
                )
                exposeSpaceItem.state = settings.rightClickCloseSpaceInExpose ? .on : .off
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
        guard runtimeStatus.isAccessibilityTrusted else { return }
        let config = settings.configSnapshot()
        let zones = ports.currentDockZones()
        let orientation = DockOrientation.current()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let lines = [
            "DockFlip \(version) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "AccessibilityTrusted: \(runtimeStatus.isAccessibilityTrusted), EventTapRunning: \(runtimeStatus.isEventTapRunning)",
            "Enabled: \(config.isEnabled), Action: \(config.flipAction.rawValue), Scope: \(config.minimizeScope.rawValue), CurrentSpaceOnly: \(config.currentSpaceOnly), ExposeRightClickClose: \(config.rightClickCloseInExpose), ExposeRightClickCloseSpace: \(config.rightClickCloseSpaceInExpose)",
            "RulesCount: \(settings.applicationRules.count)",
            "DockOrientation: \(orientation.rawValue), DockZones: \(zones.count), Screens: \(ports.screenCount())"
        ]
        ports.copyToPasteboard(lines.joined(separator: "\n"))
    }

    @objc private func menuRetry() { actions.onRetry() }
    @objc private func menuOpenRules() { actions.onOpenSettings(.rules) }
    @objc private func menuOpenAbout() { actions.onOpenSettings(.about) }
    @objc private func menuOpenSettingsWindow() { actions.onOpenSettings(nil) }

    @objc private func menuToggleEnabled() {
        guard runtimeStatus.isAccessibilityTrusted else { return }
        actions.onToggleEnabled()
    }

    @objc private func menuToggleExposeRightClickClose() {
        guard runtimeStatus.isAccessibilityTrusted else { return }
        actions.onToggleExposeClose()
    }

    @objc private func menuToggleExposeRightClickCloseSpace() {
        guard runtimeStatus.isAccessibilityTrusted else { return }
        actions.onToggleExposeSpaceClose()
    }

    @objc private func menuSelectBehavior(_ item: NSMenuItem) {
        guard runtimeStatus.isAccessibilityTrusted, let behavior = item.representedObject as? ApplicationBehavior else {
            return
        }
        actions.onSelectBehavior(behavior)
    }

    @objc private func menuQuit() { actions.onQuit() }
}
