
// Appended to a temporary copy of ApplicationRulesView.swift by run.sh.
private extension ApplicationRulesView {
    init(settings: DockFlipSettings, editor: RuleEditor) {
        self.settings = settings
        _editor = StateObject(wrappedValue: editor)
    }
}

private extension RuleEditor {
    func useRunningFixtures(_ urls: [URL]) { runningApps = urls }
}

private extension NSView {
    var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) }
}

private struct Failure: Error { let message: String }

@MainActor private func exercise(_ language: String, dark: Bool) throws {
    let suite = "DockFlipRulesUI-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    L10n.overrideLanguageCodeForTesting = language
    let settings = DockFlipSettings(userDefaults: defaults)
    let editor = RuleEditor()
    let mode = dark ? "dark" : "light"
    let output = CommandLine.arguments[1]
    func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure(message: "\(language) \(mode) \(message)") }
    }

    // No window is ever ordered on screen. Compare real scroll geometry, not machine-specific pixels.
    @MainActor func snapshot(_ stage: String, picker: Bool = false, search: Bool = false) throws -> CGFloat {
        let size = picker ? NSSize(width: 420, height: 404) : NSSize(width: 428, height: 444)
        let bounds = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let root = picker ? AnyView(RuleSelectionSheet(editor: editor, settings: settings))
                          : AnyView(ApplicationRulesView(settings: settings, editor: editor))
        let view = NSHostingView(rootView: root.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.accessibilityEnabled, true))
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.10))
        view.layoutSubtreeIfNeeded()
        let name = "\(language)-\(stage)-\(mode)"
        guard let image = view.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure(message: name) }
        view.cacheDisplay(in: bounds, to: image)
        if !output.isEmpty {
            let file = URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name + ".png")
            try image.representation(using: .png, properties: [:])!.write(to: file)
        }
        let views = view.descendants
        let field = views.compactMap { $0 as? NSSearchField }.first
        try check((field != nil) == search, "\(stage) search visibility")
        if let field {
            try check(field.stringValue == (picker ? editor.runningQuery : editor.query), "\(stage) search value")
            try check(field.accessibilityLabel() == L10n.string("rules.search"), "\(stage) search label")
        }
        guard let scroll = views.compactMap({ $0 as? NSScrollView }).first else {
            try check(stage == "empty" || stage == "behavior", "\(stage) missing scroll view")
            return 0
        }
        let height = scroll.documentView?.frame.height ?? 0
        if stage.hasSuffix("many"), let field {
            try check(window.makeFirstResponder(field), "\(stage) cannot focus search")
            guard let text = field.currentEditor() as? NSTextView else { throw Failure(message: "\(stage) no field editor") }
            text.insertText("Preview", replacementRange: text.selectedRange())
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            try check((picker ? editor.runningQuery : editor.query) == "Preview", "\(stage) live search")
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                          isARepeat: false, keyCode: 53)!
            text.interpretKeyEvents([escape])
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            try check((picker ? editor.runningQuery : editor.query).isEmpty, "\(stage) Escape failed to clear")
        }
        if stage == "reveal" {
            let visible = scroll.documentVisibleRect
            try check(editor.revealPath == nil && visible.minY > 0 && visible.maxY >= height - 2,
                      "last rule did not scroll into view")
        }
        if stage.hasSuffix("no-match"), let field {
            if picker {
                let top = view.convert(field.bounds, from: field).maxY
                let bottom = view.convert(scroll.bounds, from: scroll).minY
                let links = views.compactMap { $0 as? NSButton }.filter {
                    let y = view.convert($0.bounds, from: $0).midY
                    return top < y && y < bottom
                }
                try check(links.count == 1, "\(stage) missing clear link")
                links[0].performClick(nil)
            } else {
                // Grouped Forms virtualize offscreen SwiftUI link buttons; exercise the exact same row view directly.
                let rowHost = NSHostingController(rootView: ApplicationRulesView(settings: settings, editor: editor).noMatchRow
                    .frame(width: size.width, height: 48))
                let rowWin = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: size.width, height: 48)),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                rowWin.contentViewController = rowHost
                defer { rowWin.contentViewController = nil; rowWin.close() }
                rowHost.view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                let rowButtons = rowHost.view.descendants.compactMap { $0 as? NSButton }
                try check(rowButtons.count == 1, "\(stage) missing clear link")
                rowButtons[0].performClick(nil)
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            try check((picker ? editor.runningQuery : editor.query).isEmpty, "\(stage) failed to clear")
            let restored = view.descendants.compactMap { $0 as? NSScrollView }.first
            try check((restored?.documentView?.frame.height ?? 0) > size.height, "\(stage) list not restored")
        }
        return height
    }

    let urls = ["/System/Library/CoreServices/Finder.app", "/System/Applications/Notes.app",
                "/System/Applications/TextEdit.app", "/System/Applications/Calculator.app",
                "/System/Applications/Preview.app"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    try check(L10n.string("rules.search.clear") == (language == "en" ? "Clear Filter" : "清除筛选"), "locale")
    _ = try snapshot("empty")

    // Exercise the drop handler with local fixtures, without posting events or opening any applications.
    func drop(_ files: [URL]) throws {
        editor.droppedURLs = files
        Task { await editor.prepareDrop(in: settings) }
        let timeout = Date(timeIntervalSinceNow: 2)
        while !editor.droppedURLs.isEmpty && Date() < timeout {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        try check(editor.droppedURLs.isEmpty, "drop timed out")
    }
    let invalidApp = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Empty.app", isDirectory: true)
    try FileManager.default.createDirectory(at: invalidApp, withIntermediateDirectories: true)
    try drop([invalidApp, URL(fileURLWithPath: "/System/Applications"), URL(string: "https://example.org/Fake.app")!])
    try check(editor.rejectedFiles && !editor.isPresented && settings.applicationRules.isEmpty, "invalid drop")
    try drop([urls[1], urls[1], urls[2]])
    try check(!editor.rejectedFiles && editor.isPresented && editor.selectedApp?.path == urls[1].path
              && settings.applicationRules.isEmpty, "drop should not pin the default")
    editor.choose(nil, for: urls[1], in: settings)
    try check(editor.selectedApp?.path == urls[2].path && settings.applicationRules.isEmpty,
              "deduplicate and follow default")
    editor.choose(.minimizeFront, for: urls[2], in: settings)
    editor.clear()
    try check(!editor.isPresented && settings.applicationRules.count == 1
              && settings.applicationRule(for: urls[2])?.behavior == .minimizeFront, "explicit choice")
    editor.revealPath = nil
    editor.query = "no-match"
    try drop([urls[2]])
    try check(!editor.isPresented && editor.filteredPath == urls[2].path && editor.query == "no-match"
              && settings.applicationRules.count == 1, "existing filtered rule")
    editor.query = ""
    try check(editor.filteredPath == nil && editor.revealPath == urls[2].path, "clear and reveal")
    editor.revealPath = nil
    editor.useRunningFixtures(urls)
    editor.isPresented = true
    try check(editor.selectedApp == nil, "running picker unexpectedly opened a detail pane")
    editor.choose(nil, for: urls[2], in: settings)
    editor.clear()
    try check(!editor.isPresented && settings.applicationRules.isEmpty, "follow default removes an existing rule")
    editor.useRunningFixtures(urls)
    editor.isPresented = true
    _ = try snapshot("running", picker: true)
    try check(settings.applicationRules.isEmpty, "opening the running picker pinned the default")
    editor.choose(.hide, for: urls[1], in: settings)
    try check(!editor.isPresented && editor.selectedApp == nil
              && settings.applicationRule(for: urls[1])?.behavior == .hide,
              "running apps should accept an explicit rule in place")
    editor.clear()
    settings.removeApplicationRule(for: urls[1])
    try drop([urls[1]])
    editor.isPresented = false
    editor.clear()
    try check(settings.applicationRules.isEmpty, "cancelled drop must not save a rule")
    try check(duplicateNames(["/One/A.app", "/Two/a.app", "/One/B.app"]) == ["a.app"], "same-name apps")
    print("PASS \(language) \(mode) · drop, cancel, inheritance, existing rule, filters and invalid files")
    for (url, behavior) in zip(urls, ApplicationBehavior.allCases) {
        settings.setApplicationRule(for: url, behavior: behavior)
    }
    try check(settings.applicationRules.map(\.behavior) == ApplicationBehavior.allCases, "five modes")
    let full = try snapshot("full")
    editor.useRunningFixtures(urls)
    _ = try snapshot("picker", picker: true)
    editor.selectedApp = urls.last
    _ = try snapshot("behavior", picker: true)
    editor.clear()
    for n in 1...80 {
        let url = URL(fileURLWithPath: "/Applications/Fixtures/Test \(n).app", isDirectory: true)
        settings.setApplicationRule(for: url, behavior: .hide)
    }
    let rules = settings.applicationRules
    try check(rules.count == 85, "fixture count")
    try check(matchingApps(rules, query: " preVIEW ", path: \.path).map(\.url) == [urls[4]], "name")
    try check(matchingApps(rules, query: "/SYSTEM/Applications/", path: \.path).count == 4, "path")
    try check(matchingApps(rules, query: "   ", path: \.path).count == 85, "blank query")
    try check(matchingApps([NSHomeDirectory() + "/Applications/Tool.app"], query: "~/Applications", path: \.self).count == 1, "home")
    editor.useRunningFixtures(rules.map(\.url))
    for picker in [false, true] {
        let prefix = picker ? "picker-" : ""
        let query = picker ? \RuleEditor.runningQuery : \RuleEditor.query
        let all = try snapshot(prefix + "many", picker: picker, search: true)
        editor[keyPath: query] = "preVIEW"
        let one = try snapshot(prefix + "matched", picker: picker, search: true)
        editor[keyPath: query] = "/System/Applications/"
        let four = try snapshot(prefix + "path", picker: picker, search: true)
        editor[keyPath: query] = "no-such-app"
        let zero = try snapshot(prefix + "no-match", picker: picker, search: true)
        try check(zero < one && one < four && four < full && full < all, prefix + "filtered list heights")
    }
    editor.revealPath = rules.last?.path
    _ = try snapshot("reveal", search: true)
    print("PASS \(language) \(mode) · 5 examples, 85 rules, search, clear, reveal, picker")
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    do {
        for language in ["zh-Hans", "en"] {
            try exercise(language, dark: false)
            try exercise(language, dark: true)
        }
    } catch {
        fputs("RulesUI failed: \(error)\n", stderr)
        exit(1)
    }
}
