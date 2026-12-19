import AppKit
import DockFlipCore
import SwiftUI

// Give offscreen controls the key-window appearance without ordering a window on screen.
private final class PreviewWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

enum Profile: String, CaseIterable {
    case light, dark
    case contrastLight = "contrast-light", contrastDark = "contrast-dark"
    case opaqueLight = "opaque-light", opaqueDark = "opaque-dark"

    var dark: Bool { rawValue.hasSuffix("dark") }
    var contrast: Bool { rawValue.hasPrefix("contrast") }
    var opaque: Bool { rawValue.hasPrefix("opaque") }
    var appearance: NSAppearance {
        let name: NSAppearance.Name = contrast
            ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (dark ? .darkAqua : .aqua)
        return NSAppearance(named: name)!
    }
}

final class Display: ObservableObject {
    static let shared = Display()
    @Published var profile = Profile.light
}

// Isolate the display profile without changing global macOS preferences.
struct Preview<Content: View>: View {
    @ObservedObject var display: Display
    let content: Content

    var body: some View {
        content
            .environment(\.controlActiveState, .key)
            .environment(\.interfaceDisplay, InterfaceDisplay(highContrast: display.profile.contrast,
                reduceTransparency: display.profile.opaque, reduceMotion: display.profile.opaque))
            .transaction { $0.disablesAnimations = true }
    }
}

private struct Failure: Error { let reason: String }

@MainActor private func verifyIcons() throws {
    guard AppIconLoader.loadSmallIcon(pointSize: 44) != nil else {
        throw Failure(reason: "Cannot load AppIcon.icns from preview bundle")
    }
    var masks = Set<[UInt8]>()
    for status: MonitoringStatus in [.running, .paused, .stopped] {
        guard let icon = AppIconLoader.menuBarIcon(for: status), icon.isTemplate,
              icon.size == NSSize(width: 22, height: 18), icon.size.height <= NSStatusBar.system.thickness,
              let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw Failure(reason: "\(status) invalid menu bar template")
        }
        let bitmap = NSBitmapImageRep(cgImage: cg)
        var mask = [UInt8]()
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                mask.append(UInt8((bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) * 255))
            }
        }
        guard mask.contains(where: { $0 > 200 }), masks.insert(mask).inserted else {
            throw Failure(reason: "\(status) blank or duplicate menu bar template")
        }
        print("PASS \(status) template \(icon.size.width)×\(icon.size.height) pt")
    }
}

private typealias AccessibleItem = (node: AnyObject, name: String, value: String?)

@MainActor private func accessibilityItems(in root: NSView) -> [AccessibleItem] {
    var seen = Set<ObjectIdentifier>()
    var elements: [AccessibleItem] = []
    func visit(_ node: AnyObject) {
        guard seen.insert(ObjectIdentifier(node)).inserted else { return }
        func text(_ selector: Selector) -> String? {
            guard let object = node as? NSObject, object.responds(to: selector),
                  let value = object.perform(selector)?.takeUnretainedValue() else { return nil }
            return (value as? NSAttributedString)?.string ?? (value as? String)
        }
        let name = text(#selector(NSAccessibilityProtocol.accessibilityLabel))
            ?? text(#selector(NSAccessibilityProtocol.accessibilityTitle)) ?? ""
        elements.append((node, name, text(#selector(NSAccessibilityProtocol.accessibilityValue))))
        for child in node.accessibilityChildren?() ?? [] { visit(child as AnyObject) }
    }
    visit(root)
    return elements
}

@MainActor private func verifyGeneral(_ view: SettingsWindowView) throws {
    let keys = ["behavior.enable.title", "general.launch_at_login.title", "settings.show_menubar",
                "general.show_dock.title", "shortcuts.global_settings.title"]
    for hidden in [false, true] {
        view.settings.hideStatusBarIcon = hidden
        let content = VStack { view.generalSection }.frame(width: 630)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingController(rootView: content)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.view.fittingSize),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentViewController = host
        defer { window.contentViewController = nil }
        host.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        let elements = accessibilityItems(in: host.view)
        for key in keys {
            let label = L10n.string(key)
            let choices = elements.filter { $0.name == label || $0.value == label }
            guard choices.count == 1, choices[0].node.accessibilityRole?() == .checkBox else {
                throw Failure(reason: "Missing or duplicate switch label \(key) in \(elements.map(\.name))")
            }
        }
        let quit = elements.filter { $0.name == L10n.string("action.quit_app") }
        guard quit.count == (hidden ? 1 : 0),
              elements.contains(where: { $0.name == L10n.string("action.reset_all_defaults") + "…" }) else {
            throw Failure(reason: "Unexpected footer actions in \(elements.map(\.name))")
        }
        guard let toggle = elements.first(where: { $0.name == L10n.string("settings.show_menubar") }),
              toggle.node.accessibilityPerformPress?() == true, view.settings.hideStatusBarIcon != hidden else {
            throw Failure(reason: "The labeled menu bar switch did not toggle via accessibility")
        }
    }
    view.settings.hideStatusBarIcon = false
    print("PASS five accessible switches and conditional Quit")
}

// A grouped Form can hide its virtual accessibility children offscreen. Host the same
// sections separately and intercept every SwiftUI Link before it reaches a browser.
@MainActor private func verifyAbout(_ language: String) throws {
    let profile = "/Gotit-zhx", project = profile + "/dock-flip"
    let expected: [(AboutLink, String, String, String?)] = [
        (.developer, "@Gotit-zhx", profile, nil),
        (.project, L10n.string("about.project"), project, nil),
        (.question, L10n.string("about.question"), project + "/issues/new", "question.md"),
        (.feature, L10n.string("about.feature"), project + "/issues/new", "feature_request.md"),
        (.bug, L10n.string("about.bug"), project + "/issues/new", "bug_report.md")
    ]
    let keys = ["menu.about", "tab.about", "about.summary", "about.developer", "about.project",
                "about.feedback", "about.question", "about.feature", "about.bug", "about.public"]
    guard let strings = L10n.stringsDictionary(forLocalization: language),
          keys.allSatisfy({ strings[$0] == L10n.string($0) && !L10n.string($0).isEmpty }),
          SettingsTab.allCases.last == .about, SettingsTab.about.symbol == "info.circle",
          SettingsTab.about.title == (language == "en" ? "About" : "关于") else {
        throw Failure(reason: "\(language) missing About labels or toolbar item")
    }
    var opened = [URL]()
    let version = L10n.format("general.version", "1.2.3")
    // Menu items stay virtual until opened. Exercise the same links in the offscreen host.
    let about = AboutView(version: version)
    let view = VStack { about; about.feedbackLinks }.frame(width: 630)
        .environment(\.accessibilityEnabled, true)
        .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
    let host = NSHostingController(rootView: view)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.view.fittingSize),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.contentViewController = host
    defer { window.contentViewController = nil }
    host.view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
    let elements = accessibilityItems(in: host.view)
    let labels = Set(elements.map(\.name) + elements.compactMap(\.value))
    var links = [String: AnyObject]()
    for element in elements where element.node.accessibilityRole?() == .link { links[element.name] = element.node }
    guard opened.isEmpty, links.count == expected.count, AboutLink.allCases.count == expected.count,
          labels.contains(version), labels.contains(L10n.string("about.public")) else {
        throw Failure(reason: "\(language) missing About version, public notice or links: \(labels)")
    }
    for (link, name, path, template) in expected {
        guard links[name]?.accessibilityPerformPress?() == true, opened == [link.url],
              let url = URLComponents(url: link.url, resolvingAgainstBaseURL: false),
              url.scheme == "https", url.host == "github.com", url.path == path,
              url.queryItems?.first(where: { $0.name == "template" })?.value == template else {
            throw Failure(reason: "\(language) incorrect About destination for \(name): \(opened)")
        }
        opened.removeAll()
    }
    print("PASS \(language) About version, public notice and five links")
}

// A synchronous resize during @Published.willSet can select the new toolbar item
// while laying out the old form. Check the rendered controls as well as the title.
@MainActor private func verifyPane(_ window: NSWindow, tab: SettingsTab, emptyRules: Bool = false) throws {
    func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
    guard let content = window.contentView, let toolbar = window.toolbar,
          toolbar.items.map(\.itemIdentifier) == SettingsTab.allCases.map(\.identifier),
          toolbar.items.allSatisfy({
              $0.image?.accessibilityDescription == $0.label && $0.toolTip == $0.label &&
                  SettingsTab(rawValue: $0.itemIdentifier.rawValue)?.title == $0.label
          }),
          toolbar.selectedItemIdentifier == tab.identifier, window.title == tab.title else {
        throw Failure(reason: "Missing or incorrect preferences toolbar for \(tab.rawValue)")
    }
    let controls = descendants(content)
    let switches = controls.filter { $0 is NSSwitch }.count
    let matches: Bool
    switch tab {
    case .behavior:
        matches = controls.contains { ($0 as? NSSegmentedControl)?.segmentCount == 3 }
    case .rules: matches = switches == 0 && controls.contains { $0 is NSScrollView }
    case .general: matches = switches == 5
    case .about: matches = switches == 0 && controls.contains { $0 is NSScrollView }
    }
    if !matches { throw Failure(reason: "Stale content on \(tab.rawValue) pane") }
    if let scroll = controls.compactMap({ $0 as? NSScrollView }).first,
       let document = scroll.documentView {
        let overflow = document.frame.height - scroll.contentView.bounds.height
        let contentHeight = window.contentRect(forFrameRect: window.frame).height
        print("  \(tab.rawValue) form \(document.frame.height) / \(scroll.contentView.bounds.height) pt")
        if contentHeight < SettingsWindow.maximumAutoHeight - 1 && overflow > 1 {
            throw Failure(reason: "\(tab.rawValue) form overflows by \(overflow) pt")
        }
    }
}

@MainActor private func exercise(_ language: String) throws {
    let suite = "DockFlipAppearance-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("shortcuts", forKey: "dockflip.selectedSettingsPane")
    guard SettingsNavigationState(defaults: defaults).selectedTab == .general else {
        throw Failure(reason: "Legacy shortcut pane did not move to General")
    }
    defaults.removeObject(forKey: "dockflip.selectedSettingsPane")
    let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: true)
    settings.appLanguage = language
    try verifyAbout(language)
    let login = LaunchAtLoginManager()
    let state = AppState(settings: settings, launchAtLogin: login, navigationDefaults: defaults)
    state.shortcutRecorder.attach(settings: settings, onSuspendGlobalHotKey: nil)
    state.isEventTapRunning = true
    let display = Display.shared
    let output = CommandLine.arguments[1]
    let apps = ["/System/Library/CoreServices/Finder.app", "/System/Applications/Notes.app",
                "/System/Applications/TextEdit.app", "/System/Applications/Calculator.app",
                "/System/Applications/Preview.app"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    // Cycle the same view and window through all appearances, including light after dark.
    @MainActor func capture(_ stage: String, window: NSWindow, surface: NSView, appKit: Bool = false) throws {
        // AppKit has no per-window override for the system Reduce Transparency preference.
        let profiles = Profile.allCases.filter { !appKit || !$0.opaque }
        for profile in profiles {
            let name = "\(language)-\(stage)-\(profile.rawValue)"
            let appearance = profile.appearance
            NSApp.appearance = appearance
            window.appearance = appearance
            display.profile = profile
            if window is PreviewWindow {
                appearance.performAsCurrentDrawingAppearance {
                    surface.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                }
            }
            window.contentView?.layoutSubtreeIfNeeded()
            surface.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.09))
            surface.layoutSubtreeIfNeeded()
            let bounds = surface.bounds
            guard !window.isVisible, surface.effectiveAppearance.name == appearance.name,
                  let image = surface.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw Failure(reason: "\(name) did not adopt \(appearance.name)")
            }
            surface.cacheDisplay(in: bounds, to: image)
            if !output.isEmpty {
                let file = URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name + ".png")
                try image.representation(using: .png, properties: [:])!.write(to: file)
            }
            // Sample multiple rows so a single line of text cannot decide the background color.
            let samples = [1, 2, 3].flatMap { row in
                (1...15).compactMap { column in
                    image.colorAt(x: image.pixelsWide * column / 16, y: image.pixelsHigh * row / 4)?
                        .usingColorSpace(.sRGB)?.brightnessComponent
                }
            }
            guard samples.count == 45 else { throw Failure(reason: "\(name) incomplete color samples") }
            let median = samples.sorted()[22]
            guard (median < 0.55) == profile.dark else {
                throw Failure(reason: "\(name) unexpected rendered brightness (median \(median))")
            }
        }
        let size = surface.bounds.size
        print("PASS \(language) \(stage) \(Int(size.width))×\(Int(size.height)) · \(profiles.count) appearances")
    }

    @MainActor func standalone(_ stage: String, _ view: NSView, size: NSSize, appKit: Bool = false) throws {
        let bounds = NSRect(origin: .zero, size: size)
        let window = PreviewWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let surface = NSView(frame: bounds)
        surface.wantsLayer = true
        window.contentView = surface
        surface.addSubview(view)
        view.frame = bounds
        try capture(stage, window: window, surface: surface, appKit: appKit)
    }
    let longName = language == "en" ? "Experimental Browser Tools — Community Edition (Beta Preview)"
                                    : "开发者专用调试浏览器（内部预览测试版）"
    let longURL = URL(fileURLWithPath: "/Applications/Other Apps/Experimental/\(longName).app", isDirectory: true)
    let settingsView = SettingsWindowView(appState: state, settings: settings,
        launchAtLogin: login, navigation: state.navigation, recorder: state.shortcutRecorder)
    try verifyGeneral(settingsView)
    let window = SettingsWindow(view: settingsView)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    guard let frame = window.contentView?.superview else { throw Failure(reason: "Missing window frame") }
    if language == "zh-Hans" {
        // Use AppKit to render the three real template images together for visual review.
        let strip = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 32))
        for (index, status) in [MonitoringStatus.running, .paused, .stopped].enumerated() {
            let view = NSImageView(frame: NSRect(x: index * 40, y: 0, width: 40, height: 32))
            view.image = AppIconLoader.menuBarIcon(for: status)
            view.contentTintColor = .labelColor
            strip.addSubview(view)
        }
        try standalone("templates", strip, size: strip.frame.size, appKit: true)
    }
    try capture("behavior-default", window: window, surface: frame)
    try verifyPane(window, tab: .behavior)
    // Go through the actual segmented control so this also verifies the SwiftUI binding.
    func selectAction(_ index: Int) throws {
        func findPicker(_ view: NSView) -> NSSegmentedControl? {
            if let picker = view as? NSSegmentedControl { return picker }
            return view.subviews.compactMap(findPicker).first
        }
        guard let picker = findPicker(frame), picker.segmentCount == 3 else {
            throw Failure(reason: "Missing the three default actions")
        }
        picker.selectedSegment = index
        guard picker.sendAction(picker.action, to: picker.target) else {
            throw Failure(reason: "Default action picker did not send the selected value")
        }
    }
    try selectAction(2)
    guard settings.flipAction == .minimize && settings.minimizeScope == .frontWindowOnly else {
        throw Failure(reason: "Front-window selection did not persist its scope")
    }
    try capture("behavior-minimize", window: window, surface: frame)
    try verifyPane(window, tab: .behavior)
    try selectAction(1)
    guard DockFlipSettings(userDefaults: defaults).defaultBehavior == .minimizeAll else {
        throw Failure(reason: "All-window selection did not persist")
    }
    try selectAction(0)
    guard settings.flipAction == .hide else { throw Failure(reason: "Hide action did not persist") }
    state.navigation.selectedTab = .rules
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    try capture("rules-empty", window: window, surface: frame)
    try verifyPane(window, tab: .rules, emptyRules: true)
    for code in [language == "en" ? "zh-Hans" : "en", language] {
        settings.appLanguage = code
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        try verifyPane(window, tab: .rules, emptyRules: true)
    }
    // Exercise real toolbar target/action delivery. Change several tabs before a single
    // run-loop turn, then verify the last selection against the actual hosted controls.
    let tabs = SettingsTab.allCases
    for end in tabs {
        for tab in tabs + [end] {
            guard let item = window.toolbar?.items.first(where: { $0.itemIdentifier == tab.identifier }),
                  let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
                throw Failure(reason: "Toolbar did not handle \(tab.rawValue)")
            }
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        try verifyPane(window, tab: end, emptyRules: true)
    }
    print("PASS \(language) \(tabs.count * (tabs.count + 1)) rapid toolbar actions and live language changes")
    for long in [false, true] {
        let suffix = long ? "-long" : ""
        if long {
            for url in apps { settings.removeApplicationRule(for: url) }
            settings.setApplicationRule(for: longURL, behavior: .managed)
            settings.flipAction = .minimize
            state.isEventTapRunning = false
            state.hotKeyRegistrationError = L10n.format("conflict.global_unchanged", "⌃⌥⇧⌘.")
            StubLoginService.mainApp.status = .requiresApproval
            login.refreshStatus()
        }
        for (url, behavior) in zip(apps, ApplicationBehavior.allCases) {
            settings.setApplicationRule(for: url, behavior: behavior)
        }
        for tab in SettingsTab.allCases {
            state.navigation.selectedTab = tab
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
            try capture(tab.rawValue + suffix, window: window, surface: frame)
            try verifyPane(window, tab: tab)
            guard SettingsNavigationState(defaults: defaults).selectedTab == tab else {
                throw Failure(reason: "New window did not restore the selected pane")
            }
            if tab == .behavior && !long {
                let collapsed = window.frame
                state.navigation.showingMinimizeRules = true
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
                try capture("behavior-rules-expanded", window: window, surface: frame)
                try verifyPane(window, tab: .behavior)
                guard window.frame.height > collapsed.height, window.frame.maxY == collapsed.maxY else {
                    throw Failure(reason: "Expanding rule options moved the toolbar or clipped the controls")
                }
                state.navigation.showingMinimizeRules = false
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
                guard window.frame == collapsed else { throw Failure(reason: "Rule options did not collapse") }
            }
            if tab == .rules && !long {
                let populatedHeight = window.frame.height
                for url in apps { settings.removeApplicationRule(for: url) }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
                let emptyHeight = window.frame.height
                guard emptyHeight < populatedHeight else {
                    throw Failure(reason: "Rules pane did not shrink when rules were removed (\(populatedHeight) -> \(emptyHeight))")
                }
                for (url, behavior) in zip(apps, ApplicationBehavior.allCases) {
                    settings.setApplicationRule(for: url, behavior: behavior)
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
                guard abs(window.frame.height - populatedHeight) < 2 else {
                    throw Failure(reason: "Rules pane did not grow back when rules were added (\(emptyHeight) -> \(window.frame.height), expected \(populatedHeight))")
                }
            }
            if tab == .general && !long {
                let originalSize = window.frame.size
                settings.hideStatusBarIcon = true
                try capture("general-hidden", window: window, surface: frame)
                try verifyPane(window, tab: tab)
                guard window.frame.size == originalSize else {
                    throw Failure(reason: "Menu bar visibility changed the General window size")
                }
                if language == "zh-Hans" {
                    settings.appLanguage = L10n.systemLanguageOption
                    try capture("general-system", window: window, surface: frame)
                    try verifyPane(window, tab: tab)
                    settings.appLanguage = language
                }
                settings.hideStatusBarIcon = false
                let saved = settings.settingsHotKey
                state.shortcutRecorder.clearGlobalSettingsHotKey()
                try capture("shortcut-unset", window: window, surface: frame)
                state.shortcutRecorder.startRecording()
                try capture("shortcut-recording", window: window, surface: frame)
                settings.enableSettingsHotKey = false
                guard !state.shortcutRecorder.isRecordingGlobalHotKey else {
                    throw Failure(reason: "Disabling the shortcut left the recorder active")
                }
                settings.settingsHotKey = saved
                try capture("shortcut-disabled", window: window, surface: frame)
                state.shortcutRecorder.startRecording()
                guard state.shortcutRecorder.isRecordingGlobalHotKey && !settings.enableSettingsHotKey else {
                    throw Failure(reason: "Recording prematurely enabled the previous shortcut")
                }
                state.shortcutRecorder.stopRecording()
                guard !settings.enableSettingsHotKey && settings.settingsHotKey == saved else {
                    throw Failure(reason: "Cancelling did not keep the disabled shortcut")
                }
                settings.enableSettingsHotKey = true
            }
        }
    }
    guard window.styleMask.contains(.resizable) else { throw Failure(reason: "Cannot resize settings") }
    let beforeResize = window.frame
    window.setContentSize(NSSize(width: 730, height: window.contentRect(forFrameRect: beforeResize).height))
    window.handleLiveResizeEnded()
    state.navigation.selectedTab = .behavior
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    let resizedWidth = window.contentRect(forFrameRect: window.frame).width
    guard abs(resizedWidth - 730) < 1 else { throw Failure(reason: "Pane switch discarded manual window width") }
    window.setContentSize(NSSize(width: 730, height: 510))
    window.handleLiveResizeEnded()
    let manual = window.frame
    state.navigation.selectedTab = .about
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    guard abs(window.contentRect(forFrameRect: window.frame).width - 730) < 1,
          window.frame.height < manual.height else {
        throw Failure(reason: "Pane switch did not auto-fit height after manual vertical resize")
    }

    // 回归：旧滚动视图迟到的尺寸变化（隐藏 / 移除 / 共存 / 空窗期 / 父容器隐藏）不得清除用户手动高度；
    // 同时验证当前活动文档真实变矮时仍能正常清除手动高度并自动收缩。
    for mode in ["hidden", "detached", "overlap", "gap", "ancestor"] {
        let testWindow = SettingsWindow(view: settingsView)
        testWindow.isReleasedWhenClosed = false
        defer { testWindow.close() }
        guard let hostView = testWindow.contentView else { throw Failure(reason: "Missing host view for \(mode)") }
        for existing in hostView.subviews { existing.isHidden = true }
        let bounds = NSRect(x: 0, y: 0, width: 400, height: 80)
        let wrapper = NSView(frame: bounds)
        let first = NSScrollView(frame: bounds)
        first.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 410))
        wrapper.addSubview(first)
        hostView.addSubview(wrapper)
        testWindow.fitContentNow()
        testWindow.setContentSize(NSSize(width: 620, height: 300))
        testWindow.handleLiveResizeEnded()
        let next = NSScrollView(frame: bounds)
        next.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        switch mode {
        case "gap":
            first.isHidden = true
            first.documentView!.setFrameSize(NSSize(width: 400, height: 215))
            hostView.addSubview(next)
        case "ancestor":
            wrapper.isHidden = true
            hostView.addSubview(next, positioned: .below, relativeTo: wrapper)
            guard !first.isHidden && first.isHiddenOrHasHiddenAncestor && !next.isHiddenOrHasHiddenAncestor else {
                throw Failure(reason: "ancestor: unexpected hidden state setup")
            }
            first.documentView!.setFrameSize(NSSize(width: 400, height: 215))
        default:
            if mode == "hidden" { first.isHidden = true }
            if mode == "detached" { first.removeFromSuperview() }
            hostView.addSubview(next)
            first.documentView!.setFrameSize(NSSize(width: 400, height: 215))
        }
        testWindow.fitContentNow()
        let heightAfterStale = testWindow.contentRect(forFrameRect: testWindow.frame).height
        guard abs(heightAfterStale - 300) < 0.5 else {
            throw Failure(reason: "\(mode): stale document notification cleared manual height (got \(heightAfterStale), expected 300)")
        }
        // 新活动文档继续增高时，手动高度应仍有效而不回弹
        next.documentView!.setFrameSize(NSSize(width: 400, height: 450))
        testWindow.fitContentNow()
        let heightAfterGrow = testWindow.contentRect(forFrameRect: testWindow.frame).height
        guard abs(heightAfterGrow - 300) < 0.5 else {
            throw Failure(reason: "\(mode): manual height did not persist on active growth (got \(heightAfterGrow), expected 300)")
        }
    }
    do {
        let testWindow = SettingsWindow(view: settingsView)
        testWindow.isReleasedWhenClosed = false
        defer { testWindow.close() }
        guard let hostView = testWindow.contentView else { throw Failure(reason: "Missing host view for shrink test") }
        for existing in hostView.subviews { existing.isHidden = true }
        let active = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        active.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 410))
        hostView.addSubview(active)
        testWindow.fitContentNow()
        testWindow.setContentSize(NSSize(width: 620, height: 300))
        testWindow.handleLiveResizeEnded()
        active.documentView!.setFrameSize(NSSize(width: 400, height: 215))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let shrunkHeight = testWindow.contentRect(forFrameRect: testWindow.frame).height
        guard abs(shrunkHeight - 215) < 0.5 else {
            throw Failure(reason: "Active document shrink did not auto-fit from manual 300 to 215 (got \(shrunkHeight))")
        }
    }
    print("PASS \(language) stale document notifications preserve manual height and active shrink auto-fits")

    // 重新显示原文档不一定触发布局，直接验证通知，避免 fitContentNow() 重新绑定观察者。
    do {
        let controller = SettingsHostingController(rootView: EmptyView())
        let wrapper = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        let scroll = NSScrollView(frame: wrapper.bounds)
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 410))
        scroll.documentView = document
        wrapper.addSubview(scroll)
        controller.view.addSubview(wrapper)
        _ = controller.measuredContentHeight()
        var reports: [CGFloat] = []
        controller.onContentHeightChanged = { reports.append($0) }
        wrapper.isHidden = true
        document.setFrameSize(NSSize(width: 400, height: 390))
        wrapper.isHidden = false
        document.setFrameSize(NSSize(width: 400, height: 230))
        document.setFrameSize(NSSize(width: 400, height: 380))
        guard reports == [230, 380] else {
            throw Failure(reason: "Expected only visible document heights after resuming without layout, got \(reports)")
        }
    }
    print("PASS \(language) document observation resumes without layout")

    StubLoginService.mainApp.status = .notRegistered
    let onboarding = PermissionOnboardingViewModel()
    // Capture the inactive window shown beside System Settings. Active glass relies on
    // the WindowServer compositor and cannot be captured by cacheDisplay offscreen.
    let host = NSHostingController(rootView: Preview(display: display,
        content: PermissionSheetView(viewModel: onboarding)
            .environment(\.controlActiveState, .inactive)
            .background(Color(nsColor: .windowBackgroundColor))))
    let size = host.view.fittingSize
    guard size.width == PermissionSheetView.size.width, size.height >= PermissionSheetView.size.height else {
        throw Failure(reason: "Unexpected permission guide dimensions")
    }
    let guide = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
    guide.isReleasedWhenClosed = false
    guide.contentViewController = host
    defer { guide.contentViewController = nil; guide.close() }
    try capture("permission", window: guide, surface: host.view)
    onboarding.result = .init(action: .finish, detail: L10n.string("onboarding.welcome.subtitle"))
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
    try capture("authorized", window: guide, surface: host.view)

    var authorize = 0
    onboarding.result = nil
    for compact in [false, true] {
        onboarding.guide = .positioned(compact ? .right : .below)
        onboarding.settingsBehind = compact
        let testCard = Preview(display: display, content: PermissionGuide(model: onboarding, compact: compact))
        let box = NSHostingView(rootView: testCard)
        box.sizingOptions = []
        try standalone(compact ? "auth-compact" : "auth-card", box,
                       size: compact ? NSSize(width: 252, height: 182) : NSSize(width: 400, height: 138))
    }
    onboarding.guide = nil
    onboarding.onOpenSystemSettings = { authorize += 1 }
    guide.contentViewController = NSHostingController(rootView: PermissionSheetView(viewModel: onboarding)
        .environment(\.controlActiveState, .key))
    guide.contentView?.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: guide.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36) else { throw Failure(reason: "Missing key event") }
    _ = guide.performKeyEquivalent(with: key)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    guard authorize == 1 else { throw Failure(reason: "Guide Return dispatched \(authorize) times") }
    print("PASS \(language) permission guide Return")
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    do {
        for profile in Profile.allCases.prefix(4) {
            profile.appearance.performAsCurrentDrawingAppearance {
                let color = NSColor.controlAccentColor.usingColorSpace(.sRGB)!
                print("\(profile.rawValue) → \(profile.appearance.name.rawValue), accent \(color)")
            }
        }
        try verifyIcons()
        for language in ["zh-Hans", "en"] { try exercise(language) }
    } catch {
        fputs("Appearance failed: \(error)\n", stderr)
        exit(1)
    }
}
