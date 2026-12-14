import AppKit
import DockFlipCore
import SwiftUI
import UniformTypeIdentifiers

extension DockFlipSettings {
    // Keep existing stored preferences and use the same three names in Settings and App Rules.
    var defaultBehavior: ApplicationBehavior {
        get {
            if flipAction == .hide { return .hide }
            return minimizeScope == .allWindows ? .minimizeAll : .minimizeFront
        }
        set {
            switch newValue {
            case .hide:
                if flipAction != .hide { flipAction = .hide }
            case .minimizeAll, .minimizeFront:
                let scope: MinimizeScope = newValue == .minimizeAll ? .allWindows : .frontWindowOnly
                if minimizeScope != scope { minimizeScope = scope }
                if flipAction != .minimize { flipAction = .minimize }
            case .system, .managed:
                break // Per-app only.
            }
        }
    }
}

/// 仅在用户打开选择器时列出运行中的应用，不扫描磁盘上的应用。
@MainActor
private final class RuleEditor: ObservableObject {
    @Published var isPresented = false
    @Published var selectedApp: URL?
    private(set) var runningApps: [URL] = []
    @Published var query = "" {
        didSet {
            if let filteredPath { reveal(filteredPath) }
        }
    }
    @Published var runningQuery = ""
    @Published var revealPath: String?
    @Published var filteredPath: String?
    @Published var droppedURLs = [URL]()
    @Published var rejectedFiles = false
    private var savedPath: String?
    private var pendingApps = ArraySlice<URL>()

    // A drop only queues choices. Existing rules are never overwritten by a batch drop.
    func prepareDrop(in settings: DockFlipSettings) async {
        let urls = droppedURLs
        guard !urls.isEmpty else { return }
        let (choices, invalid) = await Task.detached(priority: .userInitiated) {
            var seen = Set<String>()
            var invalid = false
            let apps = urls.compactMap { url -> URL? in
                guard url.isFileURL, ["", "localhost"].contains(url.host?.lowercased() ?? "") else {
                    invalid = true
                    return nil
                }
                let app = url.resolvingSymlinksInPath()
                guard app.pathExtension.lowercased() == "app",
                      Bundle(url: app)?.executableURL != nil else {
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
        pendingApps = choices.filter { url in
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

    func choose(_ behavior: ApplicationBehavior?, for url: URL, in settings: DockFlipSettings) {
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

    func reveal(_ path: String) {
        let term = searchTerm(query)
        if term.isEmpty || path.localizedStandardContains(term) {
            filteredPath = nil
            revealPath = path
        } else {
            filteredPath = path
        }
    }

    func show(_ url: URL? = nil) {
        if url == nil {
            var paths = Set<String>()
            runningApps = NSWorkspace.shared.runningApplications.compactMap { app -> URL? in
                guard !app.isTerminated, app.activationPolicy == .regular, let url = app.bundleURL,
                      url.pathExtension.lowercased() == "app", paths.insert(url.path).inserted else { return nil }
                return url
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        selectedApp = url
        isPresented = true
    }

    func clear() {
        if let savedPath { reveal(savedPath) }
        pendingApps = []
        runningApps.removeAll()
        runningQuery = ""
        savedPath = nil
        selectedApp = nil
    }

    func browse() {
        guard let sheet = NSApp.keyWindow, isPresented else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = L10n.string("rules.choose")
        // Attach the file chooser to this rule sheet instead of running an app-wide modal loop.
        panel.beginSheetModal(for: sheet) { [weak self] response in
            guard response == .OK, let self, self.isPresented, let url = panel.url else { return }
            self.selectedApp = url.resolvingSymlinksInPath()
        }
    }
}

struct ApplicationRulesView: View {
    @ObservedObject var settings: DockFlipSettings
    @StateObject private var editor = RuleEditor()

    @ViewState private var dropTarget = false
    @ViewState private var highlightedPath: String?

    private var addButton: some View {
        Button {
            editor.rejectedFiles = false
            editor.show()
        } label: {
            Label(L10n.string("rules.add"), systemImage: "plus")
        }
        .keyboardShortcut("n", modifiers: .command)
        .help(L10n.string("rules.drop_hint"))
        .buttonStyle(.bordered)
        .disabled(!editor.droppedURLs.isEmpty)
    }

    @ViewBuilder private var dropHint: some View {
        if editor.rejectedFiles {
            Label(L10n.string("rules.drop_invalid"), systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } else if !editor.droppedURLs.isEmpty {
            Text(L10n.string("rules.drop_checking"))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        let rules = matchingApps(settings.applicationRules, query: editor.query, path: \.path)
        let duplicates = duplicateNames(settings.applicationRules.lazy.map(\.path))
        ScrollViewReader { proxy in
            Form {
                Section {
                    if editor.rejectedFiles || !editor.droppedURLs.isEmpty {
                        dropHint
                    }
                    if editor.filteredPath != nil {
                        Button(L10n.string("rules.search.reveal")) { editor.query = "" }
                            .buttonStyle(.link)
                    }
                    if settings.applicationRules.isEmpty {
                        VStack(spacing: 6) {
                            Text(L10n.string("rules.empty.title"))
                                .fontWeight(.medium)
                            Text(L10n.format("rules.empty.detail", settings.defaultBehavior.title))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(L10n.string("rules.drop_hint"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                    } else if rules.isEmpty && editor.filteredPath == nil {
                        noMatchRow
                    } else {
                        ForEach(rules) { rule in
                            ruleRow(rule, showFolder: duplicates.contains(rule.url.lastPathComponent.lowercased()))
                                .background(highlightedPath == rule.id ? Color.accentColor.opacity(0.13) : .clear)
                                .id(rule.id)
                        }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.format("rules.list", String(settings.applicationRules.count)))
                            Spacer()
                            addButton
                        }
                        if settings.applicationRules.count > 5 || !editor.query.isEmpty {
                            RuleSearchField(query: $editor.query)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 1)
                        }
                    }
                } footer: {
                    if !settings.applicationRules.isEmpty {
                        Text(L10n.format("rules.default", settings.defaultBehavior.title))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .task(id: editor.revealPath) {
                guard let id = editor.revealPath else { return }
                proxy.scrollTo(id, anchor: .center)
                highlightedPath = id
                editor.revealPath = nil
            }
            .task(id: highlightedPath) {
                guard highlightedPath != nil else { return }
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                highlightedPath = nil
            }
        }
        .contentShape(Rectangle())
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(8).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, !editor.isPresented, editor.droppedURLs.isEmpty else { return false }
            editor.droppedURLs = urls
            return true
        } isTargeted: { dropTarget = $0 }
        .task(id: editor.droppedURLs) { await editor.prepareDrop(in: settings) }
        .task(id: settings.applicationRules.isEmpty) {
            if settings.applicationRules.isEmpty {
                editor.filteredPath = nil
                editor.query = ""
            }
        }
        .sheet(isPresented: $editor.isPresented, onDismiss: { editor.clear() }) {
            RuleSelectionSheet(editor: editor, settings: settings)
        }
    }

    var noMatchRow: some View {
        HStack(spacing: 6) {
            Text(L10n.string("rules.search.empty"))
                .foregroundStyle(.secondary)
            Button(L10n.string("rules.search.clear")) { editor.query = "" }
                .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func ruleRow(_ rule: ApplicationRule, showFolder: Bool) -> some View {
        HStack(spacing: 10) {
            RuleAppLabel(url: rule.url, showFolder: showFolder)
            RuleActionPicker(url: rule.url, behavior: rule.behavior, allowInherit: false) { behavior in
                if let behavior { settings.setApplicationRule(for: rule.url, behavior: behavior) }
                else { settings.removeApplicationRule(for: rule.url) }
            }

            let remove = L10n.format("rules.remove", rule.url.deletingPathExtension().lastPathComponent)
            Button {
                settings.removeApplicationRule(for: rule.url)
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(remove)
            .accessibilityHint(rule.path)
            .help(remove)
        }
        // Reserve the second line while checking missing apps off the main thread.
        // ScrollViewReader then scrolls to the same offset before and after icons load.
        .frame(minHeight: 34)
        .padding(.vertical, 2)
    }
}

/// Existing rule rows show explicit modes (remove via minus button); running app pickers include Use Default.
private struct RuleActionPicker: View {
    let url: URL
    let behavior: ApplicationBehavior?
    var allowInherit: Bool = true
    let choose: (ApplicationBehavior?) -> Void

    var body: some View {
        Picker(L10n.format("rules.action", url.deletingPathExtension().lastPathComponent),
               selection: Binding(get: { behavior }, set: choose)) {
            if allowInherit {
                Text(L10n.string("rules.inherit")).tag(nil as ApplicationBehavior?)
                Divider()
            }
            ForEach(ApplicationBehavior.allCases) { option in
                if option != .managed || url.path != Bundle.main.bundleURL.path {
                    Text(option.title).tag(Optional(option))
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: 146)
        .help(behavior?.subtitle ?? url.path)
        .accessibilityHint(url.path)
    }
}

private extension ApplicationBehavior {
    var symbol: String {
        switch self {
        case .system: return "cursorarrow.click"
        case .hide: return "eye.slash"
        case .minimizeAll: return "macwindow.on.rectangle"
        case .minimizeFront: return "macwindow"
        case .managed: return "rectangle.stack"
        }
    }
}

private struct RuleSelectionSheet: View {
    @ObservedObject var editor: RuleEditor
    @ObservedObject var settings: DockFlipSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let url = editor.selectedApp {
                let path = ApplicationRule.lookupPath(url.path)
                let currentBehavior = settings.applicationRules.first { $0.path == path }?.behavior
                RuleAppLabel(url: url, showFullPath: true)
                    .id(url)
                Divider()
                ScrollView {
                    VStack(spacing: 12) {
                        if currentBehavior != nil {
                            choice(nil, for: url, selected: false)
                        }
                        ForEach(ApplicationBehavior.allCases) { behavior in
                            choice(behavior, for: url, selected: currentBehavior == behavior,
                                   unavailable: behavior == .managed && url.path == Bundle.main.bundleURL.path)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .id(url)
            } else {
                Text(L10n.string("rules.running")).font(.headline)
                if editor.runningApps.isEmpty {
                    Text(L10n.string("rules.no_running")).foregroundStyle(.secondary)
                } else {
                    let apps = matchingApps(editor.runningApps, query: editor.runningQuery, path: \.path)
                    let duplicates = duplicateNames(editor.runningApps.lazy.map(\.path))
                    let behaviors = Dictionary(uniqueKeysWithValues: settings.applicationRules.map { ($0.path, $0.behavior) })
                    RuleSearch(query: $editor.runningQuery, count: editor.runningApps.count, isEmpty: apps.isEmpty)
                    ScrollView {
                        LazyVStack(spacing: 9) {
                            ForEach(apps, id: \.path) { url in
                                HStack(spacing: 10) {
                                    RuleAppLabel(url: url, showFolder: duplicates.contains(url.lastPathComponent.lowercased()))
                                    RuleActionPicker(url: url, behavior: behaviors[ApplicationRule.lookupPath(url.path)]) {
                                        editor.choose($0, for: url, in: settings)
                                    }
                                }
                                .frame(minHeight: 34)
                            }
                        }
                        .padding(10)
                    }
                    .id(editor.runningQuery)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            Spacer(minLength: 0)
            HStack {
                if editor.selectedApp == nil {
                    Button(L10n.string("rules.browse")) { editor.browse() }
                        .keyboardShortcut("o", modifiers: .command)
                } else if !editor.runningApps.isEmpty {
                    Button(L10n.string("rules.change_app")) { editor.selectedApp = nil }
                }
                Spacer()
                Button(L10n.string("rules.cancel"), role: .cancel) { editor.isPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420, height: 404)
    }

    private func choice(_ behavior: ApplicationBehavior?, for url: URL, selected: Bool, unavailable: Bool = false) -> some View {
        Button { editor.choose(behavior, for: url, in: settings) } label: {
            HStack(spacing: 10) {
                Image(systemName: behavior?.symbol ?? "arrow.uturn.backward")
                    .frame(width: 24)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(behavior?.title ?? L10n.format("rules.inherit_action", settings.defaultBehavior.title))
                        .fontWeight(.medium)
                    if let behavior {
                        Text(unavailable ? L10n.string("rules.managed.self") : behavior.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private func duplicateNames(_ paths: some Sequence<String>) -> Set<String> {
    var seen = Set<String>()
    var duplicates = Set<String>()
    for path in paths {
        let name = (path as NSString).lastPathComponent.lowercased()
        if !seen.insert(name).inserted { duplicates.insert(name) }
    }
    return duplicates
}

private func searchTerm(_ query: String) -> String {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    // 用户可能按列表中显示的主目录缩写输入路径。
    return text.hasPrefix("~/") ? NSHomeDirectory() + text.dropFirst() : text
}

private func matchingApps<T>(_ apps: [T], query: String, path: KeyPath<T, String>) -> [T] {
    let term = searchTerm(query)
    return term.isEmpty ? apps : apps.filter { $0[keyPath: path].localizedStandardContains(term) }
}

/// Keep the standard search field, focus ring, clear button and text editing commands.
private struct RuleSearchField: NSViewRepresentable {
    @Binding var query: String

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var query: Binding<String>
        init(_ query: Binding<String>) { self.query = query }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            query.wrappedValue = field.stringValue
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($query) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.placeholderString = L10n.string("rules.search")
        field.setAccessibilityLabel(L10n.string("rules.search"))
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.query = $query
        if field.stringValue != query { field.stringValue = query }
    }
}

private struct RuleSearch: View {
    @Binding var query: String
    let count: Int
    let isEmpty: Bool

    var body: some View {
        if count > 5 || !query.isEmpty {
            RuleSearchField(query: $query)
                .fixedSize(horizontal: false, vertical: true)
            if isEmpty {
                HStack {
                    Text(L10n.string("rules.search.empty")).foregroundStyle(.secondary)
                    Button(L10n.string("rules.search.clear")) { query = "" }
                        .buttonStyle(.link)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct RuleAppLabel: View {
    let url: URL
    var showFullPath = false
    var showFolder = false
    @StateObject private var info = AppInfo()

    @MainActor
    private final class AppInfo: ObservableObject {
        enum Status { case loading, installed(NSImage), missing }
        @Published private(set) var status = Status.loading
        var isMissing: Bool {
            if case .missing = status { return true }
            return false
        }
        private var request: Operation?

        // 慢卷可能阻塞文件查询。限制并发，避免快速滚动时创建大量工作线程。
        private static let queue: OperationQueue = {
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 4
            queue.qualityOfService = .userInitiated
            return queue
        }()

        func refresh(_ url: URL) {
            cancel()
            if case .missing = status { status = .loading }
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let operation, !operation.isCancelled else { return }
                let app = URL(fileURLWithPath: url.path, isDirectory: true)
                let installed = (try? app.resourceValues(forKeys: [.isApplicationKey]).isApplication) == true
                guard !operation.isCancelled else { return }
                let result: Status = installed ? .installed(NSWorkspace.shared.icon(forFile: app.path)) : .missing
                DispatchQueue.main.async { [weak self] in
                    guard self?.request === operation else { return }
                    self?.status = result
                    self?.request = nil
                }
            }
            request = operation
            Self.queue.addOperation(operation)
        }

        func cancel() {
            request?.cancel()
            request = nil
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                switch info.status {
                case .loading:
                    Image(systemName: "app")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                case .installed(let icon):
                    Image(nsImage: icon).resizable()
                case .missing:
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(Color(nsColor: .systemOrange))
                }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    if case .missing = info.status {
                        Text(L10n.string("rules.missing"))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                            .fixedSize()
                    }
                    if showFullPath || showFolder || info.isMissing {
                        let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                        Text(showFullPath ? url.path : folder)
                            .foregroundStyle(.secondary)
                            .lineLimit(showFullPath ? 2 : 1)
                            .truncationMode(.middle)
                    }
                }
                .font(.callout)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .help(url.path)
        .onAppear { info.refresh(url) }
        .onDisappear { info.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            info.refresh(url)
        }
    }
}
