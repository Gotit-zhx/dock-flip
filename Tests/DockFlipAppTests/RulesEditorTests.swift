import AppKit
import Foundation
import SwiftUI
import Testing

@testable import DockFlipApp
@testable import DockFlipCore

extension DockFlipAppSuite {
    @Suite("Application Rules Editor & Search (DI)", .serialized)
    @MainActor
    struct RulesEditorTests {
        @Test("RuleEditorViewModel drop validation, deduplication, inheritance, reveal, and search")
        func ruleEditorDropAndSearchWorkflow() async throws {
            let suite = "com.dockflip.rulesui.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
            let urls = [
                "/System/Library/CoreServices/Finder.app",
                "/System/Applications/Notes.app",
                "/System/Applications/TextEdit.app",
                "/System/Applications/Calculator.app",
                "/System/Applications/Preview.app"
            ].map { URL(fileURLWithPath: $0, isDirectory: true) }

            let editor = RuleEditorViewModel(runningAppsProvider: { urls })

            // 1. Invalid drops (empty bundle without executable, folder, remote URL) rejected cleanly
            let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
                "DockFlipRulesTest-\(UUID().uuidString)", isDirectory: true)
            let emptyApp = tempDir.appendingPathComponent("Empty.app", isDirectory: true)
            try FileManager.default.createDirectory(at: emptyApp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            editor.droppedURLs = [
                emptyApp, URL(fileURLWithPath: "/System/Applications"), URL(string: "https://example.org/Fake.app")!
            ]
            await editor.prepareDrop(in: settings)
            #expect(
                editor.droppedURLs.isEmpty && editor.rejectedFiles && !editor.isPresented
                    && settings.applicationRules.isEmpty)

            // 2. Valid batch drop deduplicates and queues without saving until user confirms
            editor.droppedURLs = [urls[1], urls[1], urls[2]]
            await editor.prepareDrop(in: settings)
            #expect(
                !editor.rejectedFiles && editor.isPresented && editor.selectedApp?.path == urls[1].path
                    && settings.applicationRules.isEmpty)

            // Inherit skips saving urls[1] and advances to urls[2]
            editor.choose(nil, for: urls[1], in: settings)
            #expect(editor.selectedApp?.path == urls[2].path && settings.applicationRules.isEmpty)

            editor.choose(.minimizeFront, for: urls[2], in: settings)
            editor.clear()
            #expect(!editor.isPresented && settings.applicationRules.count == 1)
            #expect(settings.applicationRule(for: urls[2])?.behavior == .minimizeFront)

            // 3. Dropping an existing rule while search filters it out sets filteredPath; clearing query reveals it
            editor.revealPath = nil
            editor.query = "no-match"
            editor.droppedURLs = [urls[2]]
            await editor.prepareDrop(in: settings)
            #expect(
                !editor.isPresented && editor.filteredPath == urls[2].path && editor.query == "no-match"
                    && settings.applicationRules.count == 1)

            editor.query = ""
            #expect(editor.filteredPath == nil && editor.revealPath == urls[2].path)

            // 4. Running picker shows injected apps and removes rule on nil choice
            editor.revealPath = nil
            editor.show()
            #expect(editor.isPresented && editor.selectedApp == nil && editor.runningApps == urls)
            editor.choose(nil, for: urls[2], in: settings)
            editor.clear()
            #expect(!editor.isPresented && settings.applicationRules.isEmpty)

            // 5. Cancelled drop does not persist
            editor.droppedURLs = [urls[1]]
            await editor.prepareDrop(in: settings)
            editor.isPresented = false
            editor.clear()
            #expect(settings.applicationRules.isEmpty)

            // 6. Duplicate name detection & search matching (name, path, blank, ~/ home expansion)
            #expect(RuleEditorViewModel.duplicateNames(["/One/A.app", "/Two/a.app", "/One/B.app"]) == ["a.app"])

            for (url, behavior) in zip(urls, ApplicationBehavior.allCases) {
                settings.setApplicationRule(for: url, behavior: behavior)
            }
            for n in 1...80 {
                let url = URL(fileURLWithPath: "/Applications/Fixtures/Test \(n).app", isDirectory: true)
                settings.setApplicationRule(for: url, behavior: .hide)
            }
            let rules = settings.applicationRules
            #expect(rules.count == 85)
            #expect(RuleEditorViewModel.matchingApps(rules, query: " preVIEW ", path: \.path).map(\.url) == [urls[4]])
            #expect(RuleEditorViewModel.matchingApps(rules, query: "/SYSTEM/Applications/", path: \.path).count == 4)
            #expect(RuleEditorViewModel.matchingApps(rules, query: "   ", path: \.path).count == 85)
            #expect(
                RuleEditorViewModel.matchingApps(
                    [NSHomeDirectory() + "/Applications/Tool.app"], query: "~/Applications", path: \.self
                ).count == 1)

            // 7. Offscreen ApplicationRulesView renders search field when > 5 rules exist
            DockFlipAppTestHarness.ensureApplication()
            let host = NSHostingController(
                rootView: ApplicationRulesView(settings: settings).frame(width: 460, height: 420))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: NSSize(width: 460, height: 420)),
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = host
            defer {
                window.contentViewController = nil
                window.close()
            }
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            host.view.layoutSubtreeIfNeeded()
            func findSearchField(_ view: NSView) -> NSSearchField? {
                if let field = view as? NSSearchField { return field }
                for subview in view.subviews {
                    if let match = findSearchField(subview) { return match }
                }
                return nil
            }
            #expect(findSearchField(host.view) != nil)
        }
    }
}
