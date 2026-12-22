import AppKit
import DockFlipCore
import Foundation
import UniformTypeIdentifiers

/// 仅在用户打开选择器时列出运行中的应用，不扫描磁盘上的应用。
@MainActor
package final class RuleEditorViewModel: ObservableObject {
    @Published package var isPresented = false
    @Published package var selectedApp: URL?
    @Published package private(set) var runningApps: [URL] = []
    @Published package var query = "" {
        didSet {
            if let filteredPath { reveal(filteredPath) }
        }
    }
    @Published package var runningQuery = ""
    @Published package var revealPath: String?
    @Published package var filteredPath: String?
    @Published package var droppedURLs = [URL]()
    @Published package var rejectedFiles = false

    private var savedPath: String?
    private var pendingApps = ArraySlice<URL>()
    private let runningAppsProvider: @MainActor () -> [URL]
    private let appBundleValidator: @Sendable (URL) -> Bool

    package init(
        runningAppsProvider: @escaping @MainActor () -> [URL] = { RuleEditorViewModel.defaultRunningApps() },
        appBundleValidator: @escaping @Sendable (URL) -> Bool = { RuleEditorViewModel.defaultValidateAppBundle($0) }
    ) {
        self.runningAppsProvider = runningAppsProvider
        self.appBundleValidator = appBundleValidator
    }

    package static func defaultRunningApps() -> [URL] {
        var paths = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app -> URL? in
            guard !app.isTerminated, app.activationPolicy == .regular, let url = app.bundleURL,
                url.pathExtension.lowercased() == "app", paths.insert(url.path).inserted
            else { return nil }
            return url
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    package nonisolated static func defaultValidateAppBundle(_ app: URL) -> Bool {
        app.pathExtension.lowercased() == "app" && Bundle(url: app)?.executableURL != nil
    }

    // A drop only queues choices. Existing rules are never overwritten by a batch drop.
    package func prepareDrop(in settings: DockFlipSettings) async {
        let urls = droppedURLs
        guard !urls.isEmpty else { return }
        let validator = appBundleValidator
        let (choices, invalid) = await Task.detached(priority: .userInitiated) {
            var seen = Set<String>()
            var invalid = false
            let apps = urls.compactMap { url -> URL? in
                guard ApplicationRule.isLocal(url) else {
                    invalid = true
                    return nil
                }
                let app = url.resolvingSymlinksInPath()
                guard validator(app) else {
                    invalid = true
                    return nil
                }
                return seen.insert(ApplicationRule.lookupPath(app.path)).inserted ? app : nil
            }
            return (apps, invalid)
        }.value
        guard !Task.isCancelled, urls == droppedURLs else { return }
        droppedURLs = []
        guard !isPresented else { return }
        rejectedFiles = invalid
        filteredPath = nil
        // Use the same lookup key as the event tap. A batch needs one pass and no disk access here.
        let existing = Set(settings.applicationRules.map(\.path))
        var existingPath: String?
        pendingApps =
            choices.filter { url in
                let path = ApplicationRule.lookupPath(url.path)
                guard existing.contains(path) else { return true }
                existingPath = existingPath ?? path
                return false
            }[...]
        if let first = pendingApps.popFirst() {
            show(first)
        } else if let existingPath {
            reveal(existingPath)
        }
    }

    package func choose(_ behavior: ApplicationBehavior?, for url: URL, in settings: DockFlipSettings) {
        if let behavior {
            settings.setApplicationRule(for: url, behavior: behavior)
            savedPath = settings.applicationRule(for: url)?.path
        } else {
            settings.removeApplicationRule(for: url)
        }
        if let next = pendingApps.popFirst() {
            selectedApp = next
        } else {
            isPresented = false
        }
    }

    package func reveal(_ path: String) {
        let term = Self.searchTerm(query)
        if term.isEmpty || path.localizedStandardContains(term) {
            filteredPath = nil
            revealPath = path
        } else {
            filteredPath = path
        }
    }

    package func show(_ url: URL? = nil) {
        if url == nil {
            runningApps = runningAppsProvider()
        }
        selectedApp = url
        isPresented = true
    }

    package func clear() {
        if let savedPath { reveal(savedPath) }
        pendingApps = []
        runningApps.removeAll()
        runningQuery = ""
        savedPath = nil
        selectedApp = nil
    }

    package func browse() {
        guard let sheet = NSApp.keyWindow, isPresented else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = L10n.string("rules.choose")
        // Attach the file chooser to this rule sheet instead of running an app-wide modal loop.
        panel.beginSheetModal(for: sheet) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let self, self.isPresented, let url = panel.url else { return }
                self.selectedApp = url.resolvingSymlinksInPath()
            }
        }
    }

    package static func duplicateNames(_ paths: some Sequence<String>) -> Set<String> {
        var seen = Set<String>()
        var duplicates = Set<String>()
        for path in paths {
            let name = (path as NSString).lastPathComponent.lowercased()
            if !seen.insert(name).inserted { duplicates.insert(name) }
        }
        return duplicates
    }

    package static func searchTerm(_ query: String) -> String {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // 用户可能按列表中显示的主目录缩写输入路径。
        return text.hasPrefix("~/") ? NSHomeDirectory() + text.dropFirst() : text
    }

    package static func matchingApps<T>(_ apps: [T], query: String, path: KeyPath<T, String>) -> [T] {
        let term = searchTerm(query)
        return term.isEmpty ? apps : apps.filter { $0[keyPath: path].localizedStandardContains(term) }
    }
}
