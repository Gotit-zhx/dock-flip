import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import Testing

@testable import DockFlipApp
@testable import DockFlipCore

@MainActor
private final class MockLoginServiceProvider: LoginServiceProviding {
    var status: SMAppService.Status = .notRegistered
    var rejectRegistration = false
    var openLoginItemsCount = 0

    func register() throws {
        if rejectRegistration {
            throw NSError(
                domain: "DockFlipTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Registration rejected"])
        }
        status = .requiresApproval
    }

    func unregister() throws {
        status = .notRegistered
    }

    func openLoginItems() {
        openLoginItemsCount += 1
    }
}

@MainActor
private final class MockHotKeyRegistrar: HotKeyRegistering {
    var active: KeyCombo?
    var rejectedKeyCode: UInt32?

    @discardableResult
    func start(hotKey: KeyCombo) -> Bool {
        if rejectedKeyCode == hotKey.keyCode { return false }
        active = hotKey
        return true
    }

    func stop() {
        active = nil
    }
}

extension DockFlipAppSuite {
    @Suite("Settings Controls, Shortcuts, Window Controller & Design System", .serialized)
    @MainActor
    struct SettingsAndControlsTests {
        @Test("ShortcutRecorderController key handling, conflict rollback, and disabled-to-enabled recording (E01)")
        func shortcutRecorderLifecycle() throws {
            DockFlipAppTestHarness.ensureApplication()
            let suite = "com.dockflip.apptests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
            let recorder = ShortcutRecorderController()
            recorder.attach(settings: settings, onSuspendGlobalHotKey: nil)

            for (code, mask, disable) in [
                (KeyCodeConstants.escape, NSEvent.ModifierFlags(), false),
                (UInt32(0), NSEvent.ModifierFlags(), false),
                (UInt32(12), NSEvent.ModifierFlags.command, false),
                (UInt32(13), NSEvent.ModifierFlags.command, true)
            ] {
                recorder.startRecording()
                if disable { settings.enableSettingsHotKey = false }
                let key = try #require(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: mask, timestamp: 0,
                        windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: UInt16(code)
                    )
                )
                let consumed = recorder.handleLocalEvent(key) == nil
                let severity = recorder.feedbackResult.severity
                #expect(consumed != disable)
                #expect(!recorder.isRecordingGlobalHotKey)
                #expect(settings.settingsHotKey == .defaultSettingsHotKey)
                #expect(severity == (disable || code == KeyCodeConstants.escape ? .none : .blocking))
            }

            // Tab preserves focus navigation; Delete / ForwardDelete clears shortcut
            settings.enableSettingsHotKey = true
            for code in [KeyCodeConstants.tab, KeyCodeConstants.delete, KeyCodeConstants.forwardDelete] {
                settings.settingsHotKey = .defaultSettingsHotKey
                recorder.startRecording()
                let key = try #require(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: UInt16(code)
                    )
                )
                let forwarded = recorder.handleLocalEvent(key) != nil
                #expect(forwarded == (code == KeyCodeConstants.tab))
                #expect(!recorder.isRecordingGlobalHotKey)
                #expect(settings.settingsHotKey == (code == KeyCodeConstants.tab ? .defaultSettingsHotKey : nil))
            }

            // Conflict preserves previous active shortcut; clearing conflict replaces cleanly
            let registrar = MockHotKeyRegistrar()
            let prior = KeyCombo(keyCode: 40, modifiers: [.control, .option, .command])
            settings.enableSettingsHotKey = true
            settings.settingsHotKey = prior
            recorder.attach(
                settings: settings,
                onSuspendGlobalHotKey: { suspended in
                    if suspended {
                        registrar.stop()
                    } else if settings.enableSettingsHotKey, let saved = settings.settingsHotKey {
                        registrar.start(hotKey: saved)
                    }
                },
                tryRegister: { registrar.start(hotKey: $0) }
            )
            registrar.start(hotKey: prior)
            registrar.rejectedKeyCode = KeyCombo.defaultSettingsHotKey.keyCode
            recorder.startRecording()
            let conflict = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.control, .option, .command], timestamp: 0,
                    windowNumber: 0, context: nil, characters: ".", charactersIgnoringModifiers: ".",
                    isARepeat: false, keyCode: UInt16(KeyCombo.defaultSettingsHotKey.keyCode)
                )
            )
            _ = recorder.handleLocalEvent(conflict)
            #expect(settings.settingsHotKey == prior)
            #expect(DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false).settingsHotKey == prior)
            #expect(registrar.active == prior && recorder.feedbackResult.severity == .blocking)
            #expect(!recorder.resetGlobalSettingsHotKey() && settings.settingsHotKey == prior)

            registrar.rejectedKeyCode = nil
            #expect(recorder.resetGlobalSettingsHotKey() && settings.settingsHotKey == .defaultSettingsHotKey)
            #expect(registrar.active == .defaultSettingsHotKey)
            registrar.stop()

            // Recording directly from disabled shortcut enables only when registration succeeds
            settings.enableSettingsHotKey = false
            settings.settingsHotKey = prior
            registrar.rejectedKeyCode = KeyCombo.defaultSettingsHotKey.keyCode
            recorder.startRecording()
            _ = recorder.handleLocalEvent(conflict)
            #expect(!settings.enableSettingsHotKey && settings.settingsHotKey == prior && registrar.active == nil)
            registrar.rejectedKeyCode = nil
            recorder.startRecording()
            _ = recorder.handleLocalEvent(conflict)
            #expect(
                settings.enableSettingsHotKey && settings.settingsHotKey == .defaultSettingsHotKey
                    && registrar.active == .defaultSettingsHotKey)
        }

        @Test("LaunchAtLoginManager approval, cancellation, dynamic error localization (E02)")
        func launchAtLoginManager() {
            let savedOverride = L10n.overrideLanguageCodeForTesting
            defer { L10n.overrideLanguageCodeForTesting = savedOverride }
            L10n.overrideLanguageCodeForTesting = "en"

            let stub = MockLoginServiceProvider()
            let manager = LaunchAtLoginManager(service: stub)
            manager.setEnabled(true)
            #expect(manager.requiresApproval && manager.isRequested)
            manager.setEnabled(false)
            #expect(!manager.isRequested && stub.status == .notRegistered)

            stub.rejectRegistration = true
            manager.setEnabled(true)
            #expect(!manager.isRequested && manager.lastFailureDescription != nil)
            let enError = manager.lastErrorMessage
            L10n.overrideLanguageCodeForTesting = "zh-Hans"
            let zhError = manager.lastErrorMessage
            #expect(enError != nil && zhError != nil && enError != zhError)

            stub.status = .enabled
            manager.refreshStatus()
            #expect(manager.isRequested && !manager.requiresApproval && manager.lastErrorMessage == nil)
            manager.openLoginItems()
            #expect(stub.openLoginItemsCount == 1)
        }

        @Test("SettingsNavigationState migration and SettingsWindowController manual-resize & shrink behavior")
        func settingsNavigationAndWindowAutoResize() throws {
            DockFlipAppTestHarness.ensureApplication()
            let previousLanguage = L10n.overrideLanguageCodeForTesting
            defer { L10n.overrideLanguageCodeForTesting = previousLanguage }
            L10n.overrideLanguageCodeForTesting = "zh-Hans"
            let suite = "com.dockflip.win.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            defaults.set("shortcuts", forKey: "dockflip.selectedSettingsPane")
            #expect(SettingsNavigationState(defaults: defaults).selectedTab == .general)
            defaults.removeObject(forKey: "dockflip.selectedSettingsPane")

            let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
            let login = LaunchAtLoginManager(service: MockLoginServiceProvider())
            let state = AppState(
                settings: settings,
                runtimeStatus: RuntimeStatusStore(isAccessibilityTrusted: true, isEventTapRunning: true),
                launchAtLogin: login, navigationDefaults: defaults)
            let controller = SettingsWindowController(appState: state)
            defer { controller.closeAndDetach() }

            guard let window = controller.settingsWindow else {
                Issue.record("SettingsWindowController missing window")
                return
            }

            func measureScrollOverflow() -> (contentH: CGFloat, docH: CGFloat, overflow: CGFloat) {
                func findScroll(_ view: NSView) -> NSScrollView? {
                    if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor { return scroll }
                    for subview in view.subviews.reversed() {
                        if let hit = findScroll(subview) { return hit }
                    }
                    return nil
                }
                let contentH = window.contentRect(forFrameRect: window.frame).height
                let scroll = window.contentView.flatMap(findScroll)
                let docH = scroll?.documentView?.frame.height ?? 0
                let clipH = scroll?.contentView.bounds.height ?? contentH
                return (contentH, docH, docH - clipH)
            }
            func settle() {
                var previous = window.frame
                var stable = 0
                for _ in 0..<12 {
                    window.layoutIfNeeded()
                    window.contentView?.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
                    window.layoutIfNeeded()
                    window.contentView?.layoutSubtreeIfNeeded()
                    let current = window.frame
                    if abs(current.width - previous.width) < 0.5 && abs(current.height - previous.height) < 0.5
                        && abs(current.origin.y - previous.origin.y) < 0.5
                    {
                        stable += 1
                        if stable >= 2 { break }
                    } else {
                        stable = 0
                        previous = current
                    }
                }
            }
            // Center window so top-anchored auto-fit is never clipped by screen bottom edge
            window.setFrameOrigin(NSPoint(x: 120, y: 260))
            settle()

            // Minimum window bounds survive layout passes and tab switches
            let minContentSize = window.contentRect(forFrameRect: NSRect(origin: .zero, size: window.minSize)).size
            #expect(abs(minContentSize.width - DesignTokens.Window.settingsMinWidth) < 0.5)
            #expect(abs(minContentSize.height - DesignTokens.Window.settingsMinHeight) < 0.5)

            // Behavior hide vs minimize vs disclosure expansion preserves top edge & has zero overflow
            let behaviorHide = measureScrollOverflow()
            #expect(behaviorHide.overflow <= 1 && behaviorHide.contentH > DesignTokens.Window.settingsMinHeight)

            settings.flipAction = .minimize
            settle()
            let behaviorMin = measureScrollOverflow()
            #expect(behaviorMin.overflow <= 1 && behaviorMin.contentH > behaviorHide.contentH + 80)

            settings.defaultBehavior = .cycle
            settle()
            let behaviorCycle = measureScrollOverflow()
            #expect(behaviorCycle.overflow <= 1 && abs(behaviorCycle.contentH - behaviorHide.contentH) < 1)

            func switchLanguage(_ language: String) {
                L10n.overrideLanguageCodeForTesting = language
                settings.appLanguage = language
                settle()
            }

            // Fit the single-line label and picker, then reclaim only the width added by the layout.
            let chinese = window.frame
            switchLanguage("en")
            let english = window.frame
            #expect(english.width > chinese.width && abs(english.width - window.minSize.width) < 1)
            #expect(abs(english.height - chinese.height) < 1 && abs(english.maxY - chinese.maxY) < 1)
            #expect(measureScrollOverflow().overflow <= 1)
            switchLanguage("zh-Hans")
            #expect(abs(window.frame.width - chinese.width) < 1)
            switchLanguage("en")
            #expect(abs(window.frame.width - english.width) < 1)

            settings.flipAction = .hide
            let sampleApps = [
                "/System/Library/CoreServices/Finder.app",
                "/System/Applications/Notes.app",
                "/System/Applications/TextEdit.app",
                "/System/Applications/Calculator.app",
                "/System/Applications/Preview.app"
            ].map { URL(fileURLWithPath: $0, isDirectory: true) }
            for (url, behavior) in zip(sampleApps, ApplicationBehavior.allCases) {
                settings.setApplicationRule(for: url, behavior: behavior)
            }
            settle()
            let collapsedFrame = window.frame
            let behaviorCollapsed = measureScrollOverflow()
            #expect(behaviorCollapsed.overflow <= 1)

            state.navigation.showingMinimizeRules = true
            settle()
            let behaviorExpanded = measureScrollOverflow()
            #expect(behaviorExpanded.overflow <= 1 && window.frame.height > collapsedFrame.height + 50)
            #expect(abs(window.frame.maxY - collapsedFrame.maxY) < 1)

            state.navigation.showingMinimizeRules = false
            settle()
            #expect(abs(window.frame.height - collapsedFrame.height) < 1)

            for url in sampleApps { settings.removeApplicationRule(for: url) }

            // General pane measures real height with zero overflow
            state.navigation.selectedTab = .general
            settle()
            let general = measureScrollOverflow()
            #expect(
                general.overflow <= 1 && abs(general.contentH - general.docH) <= 2,
                """
                general contentH=\(general.contentH) docH=\(general.docH) \
                overflow=\(general.overflow) raw=\(controller.lastRawMeasuredHeightForTesting)
                """
            )

            // About pane measures real height with zero overflow
            state.navigation.selectedTab = .about
            settle()
            let about = measureScrollOverflow()
            #expect(
                about.overflow <= 1 && about.contentH < general.contentH - 100,
                "about contentH=\(about.contentH) overflow=\(about.overflow) general=\(general.contentH)"
            )

            // Rules pane grows smoothly from empty -> 5 rules -> capped 20 rules, then shrinks back cleanly
            state.navigation.selectedTab = .rules
            settle()
            let rulesEmpty = measureScrollOverflow()
            #expect(rulesEmpty.overflow <= 1)

            for (url, behavior) in zip(sampleApps, ApplicationBehavior.allCases) {
                settings.setApplicationRule(for: url, behavior: behavior)
            }
            settle()
            let rules5 = measureScrollOverflow()
            #expect(rules5.overflow <= 1 && rules5.contentH > rulesEmpty.contentH + 150)

            let extraApps = (1...15).map { URL(fileURLWithPath: "/Applications/Fixture-\($0).app", isDirectory: true) }
            for url in extraApps { settings.setApplicationRule(for: url, behavior: .hide) }
            settle()
            let rules20H = window.contentRect(forFrameRect: window.frame).height
            #expect(rules20H <= SettingsWindow.maximumAutoHeight + 0.5 && rules20H > rules5.contentH)

            for url in extraApps + sampleApps { settings.removeApplicationRule(for: url) }
            settle()
            let rulesBackEmpty = measureScrollOverflow()
            #expect(abs(rulesBackEmpty.contentH - rulesEmpty.contentH) <= 2)

            // Minimum size still enforced after all tab switches
            let postSwitchMin = window.contentRect(forFrameRect: NSRect(origin: .zero, size: window.minSize)).size
            #expect(abs(postSwitchMin.width - DesignTokens.Window.settingsMinWidth) < 0.5)
            #expect(abs(postSwitchMin.height - DesignTokens.Window.settingsMinHeight) < 0.5)

            // Simulate active pane measuring 410pt, user manually resizing to 730x300
            controller.reportMeasuredHeightForTesting(410)
            controller.fitContentNow()
            window.setContentSize(NSSize(width: 730, height: 300))
            controller.handleLiveResizeEnded()

            // Stale revision height cannot clobber manual height
            let currentRevision = controller.currentPaneRevisionForTesting
            controller.reportMeasuredHeightForTesting(215, revision: currentRevision &+ 99)
            controller.fitContentNow()
            #expect(abs(window.contentRect(forFrameRect: window.frame).height - 300) < 0.5)

            // Active growth preserves manual height
            controller.reportMeasuredHeightForTesting(450)
            controller.fitContentNow()
            #expect(abs(window.contentRect(forFrameRect: window.frame).height - 300) < 0.5)

            // Active shrink below manual height clears manual height and auto-fits to 215pt while preserving manual width 730pt
            controller.reportMeasuredHeightForTesting(215)
            controller.fitContentNow()
            let shrunk = window.contentRect(forFrameRect: window.frame)
            #expect(abs(shrunk.height - 215) < 0.5 && abs(shrunk.width - 730) < 0.5)

            state.navigation.selectedTab = .behavior
            settle()
            #expect(abs(window.frame.width - max(730, english.width)) < 1)
            switchLanguage("zh-Hans")
            #expect(abs(window.frame.width - 730) < 1)
        }

        @Test("StatusItemIcon produces distinct valid template images and AboutLink URLs are well-formed")
        func statusItemIconsAndAboutLinks() {
            var masks = Set<[UInt8]>()
            for status: MonitoringStatus in [.running, .paused, .stopped] {
                let icon = StatusItemIcon.image(for: status)
                #expect(icon.isTemplate)
                #expect(icon.size == NSSize(width: 22, height: 18))
                let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil)
                #expect(cg != nil)
                if let cg {
                    let bitmap = NSBitmapImageRep(cgImage: cg)
                    var mask = [UInt8]()
                    for y in 0..<bitmap.pixelsHigh {
                        for x in 0..<bitmap.pixelsWide {
                            mask.append(UInt8((bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) * 255))
                        }
                    }
                    #expect(mask.contains(where: { $0 > 200 }))
                    #expect(masks.insert(mask).inserted)
                }
            }

            let expectedAbout: [(AboutLink, String, String?)] = [
                (.developer, "/\(AboutLink.owner)", nil),
                (.project, "/\(AboutLink.owner)/dock-flip", nil),
                (.question, "/\(AboutLink.owner)/dock-flip/issues/new", "question.yml"),
                (.feature, "/\(AboutLink.owner)/dock-flip/issues/new", "feature_request.yml"),
                (.bug, "/\(AboutLink.owner)/dock-flip/issues/new", "bug_report.yml")
            ]
            #expect(AboutLink.allCases.count == expectedAbout.count)
            for (link, expectedPath, expectedTemplate) in expectedAbout {
                let components = URLComponents(url: link.url, resolvingAgainstBaseURL: false)
                #expect(components?.scheme == "https")
                #expect(components?.host == "github.com")
                #expect(components?.path == expectedPath)
                #expect(components?.queryItems?.first(where: { $0.name == "template" })?.value == expectedTemplate)
            }
        }

        @Test("Appearance profiles, InterfaceDisplay, bilingual toolbar/About labels, and PermissionSheet sizing")
        func appearanceProfilesAndBilingualLabels() throws {
            DockFlipAppTestHarness.ensureApplication()
            let savedOverride = L10n.overrideLanguageCodeForTesting
            defer { L10n.overrideLanguageCodeForTesting = savedOverride }

            let suite = "com.dockflip.appearance.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
            let login = LaunchAtLoginManager(service: MockLoginServiceProvider())
            let state = AppState(
                settings: settings,
                runtimeStatus: RuntimeStatusStore(isAccessibilityTrusted: true, isEventTapRunning: true),
                launchAtLogin: login,
                navigationDefaults: defaults
            )
            let controller = SettingsWindowController(appState: state)
            defer { controller.closeAndDetach() }

            guard let window = controller.settingsWindow, let toolbar = window.toolbar else {
                Issue.record("Missing settings window or toolbar")
                return
            }

            // Bilingual toolbar & About tab parity
            for (lang, expectedAboutTitle) in [("en", "About"), ("zh-Hans", "关于")] {
                L10n.overrideLanguageCodeForTesting = lang
                controller.refreshLabels()
                #expect(SettingsTab.allCases.last == .about)
                #expect(SettingsTab.about.symbol == "info.circle")
                #expect(SettingsTab.about.title == expectedAboutTitle)
                #expect(toolbar.items.map(\.itemIdentifier) == SettingsTab.allCases.map(\.identifier))
                for item in toolbar.items {
                    let tab = SettingsTab(rawValue: item.itemIdentifier.rawValue)
                    #expect(tab != nil && item.label == tab?.title && item.toolTip == tab?.title)
                }
            }

            // Rapid toolbar target/action delivery updates selected tab & window title
            L10n.overrideLanguageCodeForTesting = "en"
            controller.refreshLabels()
            for tab in SettingsTab.allCases {
                if let item = toolbar.items.first(where: { $0.itemIdentifier == tab.identifier }),
                    let action = item.action
                {
                    #expect(NSApp.sendAction(action, to: item.target, from: item))
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                #expect(state.navigation.selectedTab == tab && window.title == tab.title)
            }

            // Offscreen rendering across light, dark, high-contrast, and reduce-transparency profiles
            let profiles: [(NSAppearance.Name, InterfaceDisplay)] = [
                (.aqua, InterfaceDisplay(highContrast: false, reduceTransparency: false, reduceMotion: true)),
                (.darkAqua, InterfaceDisplay(highContrast: false, reduceTransparency: false, reduceMotion: true)),
                (
                    .accessibilityHighContrastAqua,
                    InterfaceDisplay(highContrast: true, reduceTransparency: true, reduceMotion: true)
                ),
                (
                    .accessibilityHighContrastDarkAqua,
                    InterfaceDisplay(highContrast: true, reduceTransparency: true, reduceMotion: true)
                )
            ]
            let onboarding = PermissionOnboardingViewModel()
            for (appearanceName, display) in profiles {
                let host = NSHostingController(
                    rootView: PermissionSheetView(viewModel: onboarding)
                        .environment(\.interfaceDisplay, display)
                )
                let size = host.view.fittingSize
                #expect(size.width == PermissionSheetView.size.width && size.height >= PermissionSheetView.size.height)

                let card = NSHostingView(
                    rootView: PermissionGuide(model: onboarding, compact: display.highContrast)
                        .environment(\.interfaceDisplay, display)
                )
                card.appearance = NSAppearance(named: appearanceName)
                card.frame = NSRect(
                    origin: .zero,
                    size: display.highContrast ? NSSize(width: 252, height: 182) : NSSize(width: 400, height: 138))
                card.layoutSubtreeIfNeeded()
                let bitmap = card.bitmapImageRepForCachingDisplay(in: card.bounds)
                #expect(bitmap != nil)
                if let bitmap {
                    card.cacheDisplay(in: card.bounds, to: bitmap)
                }
            }
        }
    }
}
