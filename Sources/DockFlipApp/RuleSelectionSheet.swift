import AppKit
import DockFlipCore
import SwiftUI

extension ApplicationBehavior {
    var symbol: String {
        switch self {
        case .system: return "cursorarrow.click"
        case .hide: return "eye.slash"
        case .minimizeAll: return "macwindow.on.rectangle"
        case .minimizeFront: return "macwindow"
        case .cycle: return FlipAction.cycle.symbol
        case .managed: return "rectangle.stack"
        }
    }
}

/// Existing rule rows show explicit modes (remove via minus button); running app pickers include Use Default.
struct RuleActionPicker: View {
    let url: URL
    let behavior: ApplicationBehavior?
    var allowInherit: Bool = true
    var accessibilityID: String?
    let choose: (ApplicationBehavior?) -> Void

    var body: some View {
        Picker(
            L10n.format("rules.action", url.deletingPathExtension().lastPathComponent),
            selection: Binding(get: { behavior }, set: { choose($0) })
        ) {
            if allowInherit {
                Text(L10n.string("rules.inherit")).tag(nil as ApplicationBehavior?)
                Divider()
            }
            ForEach(ApplicationBehavior.allCases) { option in
                if option.isAvailable(forApplicationAt: url) {
                    Text(option.title).tag(Optional(option))
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: 146)
        .help(behavior?.subtitle ?? url.path)
        .accessibilityHint(url.path)
        .modifier(OptionalAccessibilityIdentifier(id: accessibilityID))
    }
}

/// Keep the standard search field, focus ring, clear button and text editing commands.
struct RuleSearchField: NSViewRepresentable {
    @Binding var query: String
    var accessibilityID: String = "settings.rules.search"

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
        field.setAccessibilityIdentifier(accessibilityID)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.query = $query
        let localizedPlaceholder = L10n.string("rules.search")
        if field.placeholderString != localizedPlaceholder {
            field.placeholderString = localizedPlaceholder
            field.setAccessibilityLabel(localizedPlaceholder)
        }
        if field.accessibilityIdentifier() != accessibilityID {
            field.setAccessibilityIdentifier(accessibilityID)
        }
        if field.stringValue != query { field.stringValue = query }
    }
}

struct RuleSearch: View {
    @Binding var query: String
    let count: Int
    let isEmpty: Bool
    var accessibilityID: String = "settings.rules.sheet.search"

    var body: some View {
        if count > 5 || !query.isEmpty {
            RuleSearchField(query: $query, accessibilityID: accessibilityID)
                .fixedSize(horizontal: false, vertical: true)
            if isEmpty {
                HStack {
                    Text(L10n.string("rules.search.empty")).foregroundStyle(.secondary)
                    Button(L10n.string("rules.search.clear")) { query = "" }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("settings.rules.sheet.search.clear")
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

struct RuleSelectionSheet: View {
    @ObservedObject var editor: RuleEditorViewModel
    @ObservedObject var settings: DockFlipSettings
    @Environment(\.interfaceDisplay) private var display

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
            if let url = editor.selectedApp {
                let path = ApplicationRule.lookupPath(url.path)
                let currentBehavior = settings.applicationRules.first { $0.path == path }?.behavior
                RuleAppLabel(url: url, showFullPath: true)
                    .id(url)
                Divider()
                ScrollView {
                    VStack(spacing: DesignTokens.Spacing.md) {
                        if currentBehavior != nil {
                            RuleBehaviorChoiceRow(
                                behavior: nil,
                                defaultBehaviorTitle: settings.defaultBehavior.title,
                                selected: false,
                                unavailable: false
                            ) {
                                editor.choose(nil, for: url, in: settings)
                            }
                        }
                        ForEach(ApplicationBehavior.allCases) { behavior in
                            RuleBehaviorChoiceRow(
                                behavior: behavior,
                                defaultBehaviorTitle: settings.defaultBehavior.title,
                                selected: currentBehavior == behavior,
                                unavailable: !behavior.isAvailable(forApplicationAt: url)
                            ) {
                                editor.choose(behavior, for: url, in: settings)
                            }
                        }
                    }
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                }
                .id(url)
            } else {
                Text(L10n.string("rules.running")).font(.headline)
                if editor.runningApps.isEmpty {
                    Text(L10n.string("rules.no_running")).foregroundStyle(.secondary)
                } else {
                    let apps = RuleEditorViewModel.matchingApps(
                        editor.runningApps, query: editor.runningQuery, path: \.path)
                    let duplicates = RuleEditorViewModel.duplicateNames(editor.runningApps.lazy.map(\.path))
                    let behaviors = Dictionary(
                        uniqueKeysWithValues: settings.applicationRules.map { ($0.path, $0.behavior) })
                    RuleSearch(query: $editor.runningQuery, count: editor.runningApps.count, isEmpty: apps.isEmpty)
                    ScrollView {
                        LazyVStack(spacing: DesignTokens.Spacing.md) {
                            ForEach(apps, id: \.path) { url in
                                HStack(spacing: DesignTokens.Row.iconSpacing) {
                                    RuleAppLabel(
                                        url: url,
                                        showFolder: duplicates.contains(url.lastPathComponent.lowercased())
                                    )
                                    RuleActionPicker(
                                        url: url,
                                        behavior: behaviors[ApplicationRule.lookupPath(url.path)]
                                    ) {
                                        editor.choose($0, for: url, in: settings)
                                    }
                                }
                                .frame(minHeight: DesignTokens.Row.minHeight)
                            }
                        }
                        .padding(DesignTokens.Spacing.standard)
                    }
                    .id(editor.runningQuery)
                    .background(
                        Color(nsColor: .controlBackgroundColor), in: DesignTokens.Radius.shape(DesignTokens.Radius.card)
                    )
                    .overlay(
                        DesignTokens.Radius.shape(DesignTokens.Radius.card)
                            .strokeBorder(
                                .primary.opacity(
                                    display.highContrast
                                        ? DesignTokens.Opacity.highContrastBorder : DesignTokens.Opacity.subtleBorder))
                    )
                }
            }
            Spacer(minLength: 0)
            HStack {
                if editor.selectedApp == nil {
                    Button(L10n.string("rules.browse")) { editor.browse() }
                        .keyboardShortcut("o", modifiers: .command)
                        .accessibilityIdentifier("settings.rules.sheet.browse")
                } else if !editor.runningApps.isEmpty {
                    Button(L10n.string("rules.change_app")) { editor.selectedApp = nil }
                        .accessibilityIdentifier("settings.rules.sheet.changeApp")
                }
                Spacer()
                Button(L10n.string("rules.cancel"), role: .cancel) { editor.isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings.rules.sheet.cancel")
            }
        }
        .padding(DesignTokens.Spacing.section)
        .frame(width: 420, height: 404)
    }
}

private struct RuleBehaviorChoiceRow: View {
    let behavior: ApplicationBehavior?
    let defaultBehaviorTitle: String
    let selected: Bool
    let unavailable: Bool
    let action: () -> Void

    @Environment(\.interfaceDisplay) private var display
    @ViewState private var isHovered = false

    private var secondaryColor: Color {
        display.highContrast ? .primary : .secondary
    }

    private var backgroundColor: Color {
        if unavailable { return .clear }
        if selected {
            return Color.accentColor.opacity(display.highContrast ? 0.22 : DesignTokens.Opacity.highlight)
        }
        if isHovered {
            return Color.primary.opacity(display.highContrast ? 0.14 : 0.06)
        }
        return .clear
    }

    private var borderColor: Color {
        if selected {
            return display.highContrast ? Color.primary : Color.accentColor.opacity(0.45)
        }
        if isHovered && !unavailable {
            return Color.primary.opacity(
                display.highContrast ? DesignTokens.Opacity.highContrastBorder : DesignTokens.Opacity.subtleBorder)
        }
        return display.highContrast ? Color.primary.opacity(0.25) : .clear
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DesignTokens.Row.iconSpacing) {
                Image(systemName: behavior?.symbol ?? "arrow.uturn.backward")
                    .frame(width: 24)
                    .foregroundStyle(secondaryColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text(behavior?.title ?? L10n.format("rules.inherit_action", defaultBehaviorTitle))
                        .fontWeight(.medium)
                    if let behavior {
                        Text(unavailable ? L10n.string("rules.managed.self") : behavior.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(secondaryColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(display.highContrast ? Color.primary : Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.vertical, DesignTokens.Spacing.sm)
            .frame(minHeight: DesignTokens.Row.iconSize)
            .background(backgroundColor, in: DesignTokens.Radius.shape(DesignTokens.Radius.control))
            .overlay(
                DesignTokens.Radius.shape(DesignTokens.Radius.control)
                    .strokeBorder(borderColor, lineWidth: display.highContrast ? 1.25 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable)
        .opacity(unavailable ? 0.5 : 1)
        .onHover { isHovered = $0 }
        .animation(display.reduceMotion ? nil : .easeOut(duration: DesignTokens.Animation.fast), value: isHovered)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.rules.sheet.choice.\(behavior?.rawValue ?? "inherit")")
    }
}
