import AppKit
import DockFlipCore
import SwiftUI
import UniformTypeIdentifiers

/// 仅在用户打开选择器时列出运行中的应用，不扫描磁盘上的应用。
@MainActor
private final class RuleEditor: ObservableObject {
    @Published var isPresented = false
    @Published var selectedApp: URL?
    private(set) var runningApps: [URL] = []
    @Published var query = ""
    @Published var runningQuery = ""
    @Published var revealPath: String?
    var savedPath: String?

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
        runningApps.removeAll()
        runningQuery = ""
        savedPath = nil
        selectedApp = nil
    }

    func browse() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = L10n.string("rules.choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectedApp = url.resolvingSymlinksInPath()
    }
}

struct ApplicationRulesView: View {
    @ObservedObject var settings: DockFlipSettings
    @StateObject private var editor = RuleEditor()

    private var defaultBehavior: ApplicationBehavior {
        if settings.flipAction == .hide { return .hide }
        return settings.minimizeScope == .allWindows ? .minimizeAll : .minimizeFront
    }

    private var addButton: some View {
        Button { editor.show() } label: {
            Label(L10n.string("rules.add"), systemImage: "plus")
        }
        .keyboardShortcut("n", modifiers: .command)
        .buttonStyle(.bordered)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if settings.applicationRules.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(L10n.string("rules.empty.title"))
                        .font(.headline)
                    Text(L10n.format("rules.empty.detail", defaultBehavior.title))
                        .multilineTextAlignment(.center)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    addButton.padding(.top, 4)
                    Text(L10n.string("rules.drop_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    handleAppDrop(providers)
                }
            } else {
                HStack {
                    Text(L10n.format("rules.list", String(settings.applicationRules.count)))
                        .font(.headline)
                    Spacer()
                    addButton
                }
                .padding(.horizontal, 10)
                let rules = matchingApps(settings.applicationRules, query: editor.query, path: \.path)
                RuleSearch(query: $editor.query, count: settings.applicationRules.count, isEmpty: rules.isEmpty)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rules) { rule in
                                VStack(spacing: 0) {
                                    if rule.id != rules.first?.id {
                                        Divider().padding(.horizontal, 10)
                                    }
                                    ruleRow(rule)
                                }
                                .id(rule.id)
                            }
                        }
                        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .id(editor.query)
                    .task(id: editor.revealPath) {
                        guard let id = editor.revealPath else { return }
                        proxy.scrollTo(id, anchor: .center)
                        editor.revealPath = nil
                    }
                }
                Text(L10n.format("rules.default", defaultBehavior.title) + " " + L10n.string("rules.drop_hint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
        }
        .padding(20)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleAppDrop(providers)
        }
        .task(id: settings.applicationRules.isEmpty) {
            if settings.applicationRules.isEmpty { editor.query = "" }
        }
        .sheet(isPresented: $editor.isPresented, onDismiss: {
            if let path = editor.savedPath {
                let term = searchTerm(editor.query)
                if !term.isEmpty && !path.localizedStandardContains(term) { editor.query = "" }
                editor.revealPath = path
            }
            editor.clear()
        }) {
            RuleSelectionSheet(editor: editor, settings: settings)
        }
    }

    private func handleAppDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL, url.pathExtension.lowercased() == "app" else { return }
                Task { @MainActor in
                    let resolved = url.resolvingSymlinksInPath()
                    if settings.applicationRule(for: resolved) == nil {
                        settings.setApplicationRule(for: resolved, behavior: defaultBehavior)
                    }
                    editor.revealPath = resolved.path
                }
            }
        }
        return accepted
    }

    private func ruleRow(_ rule: ApplicationRule) -> some View {
        HStack(spacing: 10) {
            Button { editor.show(rule.url) } label: {
                RuleAppLabel(url: rule.url)
            }
            .buttonStyle(.plain)
            .accessibilityHint(L10n.string("rules.details"))
            Picker(L10n.format("rules.action", rule.url.deletingPathExtension().lastPathComponent), selection: Binding(
                get: { rule.behavior },
                set: { settings.setApplicationRule(for: rule.url, behavior: $0) }
            )) {
                ForEach(ApplicationBehavior.allCases) { behavior in
                    if behavior != .managed || rule.path != Bundle.main.bundleURL.path {
                        Text(behavior.title).tag(behavior)
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 146)
            .help(rule.behavior.subtitle)
            .accessibilityHint(rule.path)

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
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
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
                let currentBehavior = settings.applicationRule(for: url)?.behavior
                RuleAppLabel(url: url, showFullPath: true)
                Divider()
                ForEach(ApplicationBehavior.allCases) { behavior in
                    let selected = currentBehavior == behavior
                    let unavailable = behavior == .managed && url.path == Bundle.main.bundleURL.path
                    Button {
                        settings.setApplicationRule(for: url, behavior: behavior)
                        editor.savedPath = settings.applicationRule(for: url)?.path
                        editor.isPresented = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: behavior.symbol)
                                .font(.title3)
                                .frame(width: 24)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(behavior.title).fontWeight(.medium)
                                Text(unavailable ? L10n.string("rules.managed.self") : behavior.subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(unavailable)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            } else {
                Text(L10n.string("rules.running")).font(.headline)
                if editor.runningApps.isEmpty {
                    Text(L10n.string("rules.no_running")).foregroundStyle(.secondary)
                } else {
                    let apps = matchingApps(editor.runningApps, query: editor.runningQuery, path: \.path)
                    RuleSearch(query: $editor.runningQuery, count: editor.runningApps.count, isEmpty: apps.isEmpty)
                    ScrollView {
                        LazyVStack(spacing: 9) {
                            ForEach(apps, id: \.path) { url in
                                Button {
                                    editor.selectedApp = url.resolvingSymlinksInPath()
                                } label: {
                                    HStack {
                                        RuleAppLabel(url: url)
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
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
                } else if !editor.runningApps.isEmpty {
                    Button(L10n.string("rules.change_app")) { editor.show() }
                }
                Spacer()
                Button(L10n.string("rules.cancel")) { editor.isPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420, height: 404)
    }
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
    @StateObject private var info = AppInfo()

    @MainActor
    private final class AppInfo: ObservableObject {
        enum Status { case loading, installed(NSImage), missing }
        @Published private(set) var status = Status.loading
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
        let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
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
                    Text(showFullPath ? url.path : folder)
                        .foregroundStyle(.secondary)
                        .lineLimit(showFullPath ? 2 : 1)
                        .truncationMode(.middle)
                }
                .font(.subheadline)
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
