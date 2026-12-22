import DockFlipCore
import SwiftUI

/// Per-application Dock click rules pane.
/// Keeps a direct grouped `Form` inside `ScrollViewReader` so `scrollTo(id)` works for large rule sets,
/// while reporting scroll-invariant document height via `RulesBoundsExtentKey` -> `SettingsContentHeightKey`.
struct ApplicationRulesView: View {
    private static let formCoordinateSpace = "DockFlip.RulesFormSpace"

    @ObservedObject var settings: DockFlipSettings
    @StateObject private var editor = RuleEditorViewModel()
    private let onContentHeightChanged: ((CGFloat) -> Void)?

    @ViewState private var dropTarget = false
    @ViewState private var highlightedPath: String?

    init(settings: DockFlipSettings, onContentHeightChanged: ((CGFloat) -> Void)? = nil) {
        self.settings = settings
        self.onContentHeightChanged = onContentHeightChanged
    }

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
        .accessibilityIdentifier("settings.rules.add")
    }

    @ViewBuilder
    private var dropHint: some View {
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
        let rules = RuleEditorViewModel.matchingApps(settings.applicationRules, query: editor.query, path: \.path)
        let duplicates = RuleEditorViewModel.duplicateNames(settings.applicationRules.lazy.map(\.path))
        ScrollViewReader { proxy in
            Form {
                Section {
                    if editor.rejectedFiles || !editor.droppedURLs.isEmpty {
                        dropHint
                            .trackFormContentBounds(in: Self.formCoordinateSpace)
                    }
                    if editor.filteredPath != nil {
                        Button(L10n.string("rules.search.reveal")) { editor.query = "" }
                            .buttonStyle(.link)
                            .accessibilityIdentifier("settings.rules.revealFiltered")
                            .trackFormContentBounds(in: Self.formCoordinateSpace)
                    }
                    if settings.applicationRules.isEmpty {
                        VStack(spacing: DesignTokens.Spacing.sm) {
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
                        .trackFormContentBounds(in: Self.formCoordinateSpace)
                    } else if rules.isEmpty && editor.filteredPath == nil {
                        noMatchRow
                            .trackFormContentBounds(in: Self.formCoordinateSpace)
                    } else {
                        ForEach(rules) { rule in
                            ruleRow(rule, showFolder: duplicates.contains(rule.url.lastPathComponent.lowercased()))
                                .background(
                                    highlightedPath == rule.id
                                        ? Color.accentColor.opacity(DesignTokens.Opacity.highlight)
                                        : .clear
                                )
                                .id(rule.id)
                                .trackFormContentBounds(in: Self.formCoordinateSpace)
                        }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                        HStack {
                            Text(L10n.format("rules.list", String(settings.applicationRules.count)))
                            Spacer()
                            addButton
                        }
                        if settings.applicationRules.count > 5 || !editor.query.isEmpty {
                            RuleSearchField(query: $editor.query, accessibilityID: "settings.rules.search")
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 1)
                        }
                    }
                    .trackFormContentBounds(in: Self.formCoordinateSpace)
                } footer: {
                    if !settings.applicationRules.isEmpty {
                        Text(L10n.format("rules.default", settings.defaultBehavior.title))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .trackFormContentBounds(in: Self.formCoordinateSpace)
                    }
                }
            }
            .formStyle(.grouped)
            .observeGroupedFormContentHeight(
                in: Self.formCoordinateSpace,
                verticalPadding: settings.applicationRules.isEmpty ? 50 : 40,
                onChange: onContentHeightChanged
            )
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
                DesignTokens.Radius.shape(DesignTokens.Radius.sheet)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(DesignTokens.Spacing.md)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, !editor.isPresented, editor.droppedURLs.isEmpty else { return false }
            editor.droppedURLs = urls
            return true
        } isTargeted: {
            dropTarget = $0
        }
        .task(id: editor.droppedURLs) { await editor.prepareDrop(in: settings) }
        .task(id: settings.applicationRules.isEmpty) {
            if settings.applicationRules.isEmpty {
                editor.filteredPath = nil
                editor.query = ""
            }
        }
        .sheet(
            isPresented: $editor.isPresented,
            onDismiss: { editor.clear() },
            content: {
                RuleSelectionSheet(editor: editor, settings: settings)
            }
        )
    }

    private var noMatchRow: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Text(L10n.string("rules.search.empty"))
                .foregroundStyle(.secondary)
            Button(L10n.string("rules.search.clear")) { editor.query = "" }
                .buttonStyle(.link)
                .accessibilityIdentifier("settings.rules.search.clear")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Spacing.xs)
    }

    private func ruleRow(_ rule: ApplicationRule, showFolder: Bool) -> some View {
        let appName = rule.url.deletingPathExtension().lastPathComponent
        return HStack(spacing: DesignTokens.Row.iconSpacing) {
            RuleAppLabel(url: rule.url, showFolder: showFolder)
            RuleActionPicker(
                url: rule.url,
                behavior: rule.behavior,
                allowInherit: false,
                accessibilityID: "settings.rules.row.picker.\(appName)"
            ) { behavior in
                if let behavior {
                    settings.setApplicationRule(for: rule.url, behavior: behavior)
                } else {
                    settings.removeApplicationRule(for: rule.url)
                }
            }

            let remove = L10n.format("rules.remove", appName)
            Button {
                settings.removeApplicationRule(for: rule.url)
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: DesignTokens.Row.iconSize, height: DesignTokens.Row.iconSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(remove)
            .accessibilityHint(rule.path)
            .accessibilityIdentifier("settings.rules.row.remove.\(appName)")
            .help(remove)
        }
        // Reserve the second line while checking missing apps off the main thread.
        // ScrollViewReader then scrolls to the same offset before and after icons load.
        .frame(minHeight: DesignTokens.Row.minHeight)
        .padding(.vertical, DesignTokens.Row.verticalPadding)
    }
}
