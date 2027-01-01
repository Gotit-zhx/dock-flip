import DockFlipCore
import SwiftUI

/// Behavior settings pane: default Dock click action, minimize options, and Exposé right-click close.
struct BehaviorSettingsPane: View {
    struct ActionRowWidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value += nextValue()
        }
    }

    @ObservedObject var settings: DockFlipSettings
    @ObservedObject var navigation: SettingsNavigationState
    var onContentHeightChanged: ((CGFloat) -> Void)?
    @Environment(\.interfaceDisplay) private var display

    private var fade: Animation? {
        display.reduceMotion ? nil : .easeOut(duration: DesignTokens.Animation.quick)
    }

    private var transition: AnyTransition {
        display.reduceMotion ? .identity : .asymmetric(insertion: .opacity, removal: .identity)
    }

    private var minimizeRuleCount: Int {
        // Smart Minimize and Cycle Windows have fixed scope and restore policies.
        settings.applicationRules.reduce(into: 0) { count, rule in
            if rule.behavior.minimizeScope != nil { count += 1 }
        }
    }

    private var actionHint: String {
        switch settings.flipAction {
        case .hide: return L10n.string("behavior.hint.hide")
        case .minimize: return L10n.string("behavior.hint.restore")
        case .cycle: return ApplicationBehavior.cycle.subtitle
        }
    }

    private var actionLabel: some View {
        HStack(spacing: DesignTokens.Row.iconSpacing) {
            SettingsRowIcon(symbol: SettingsTab.behavior.symbol)
            Text(L10n.string("rules.default.action"))
        }
        .accessibilityHidden(true)
    }

    private var actionPicker: some View {
        Picker(L10n.string("rules.default.action"), selection: $settings.defaultBehavior) {
            ForEach(ApplicationBehavior.defaultChoices) { action in
                Text(action.title).tag(action)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .accessibilityHint(actionHint)
        .accessibilityIdentifier("settings.behavior.defaultAction")
    }

    private static let formSpace = "DockFlip.BehaviorFormSpace"

    var body: some View {
        Form {
            sections
                .trackFormContentBounds(in: Self.formSpace)
        }
        .formStyle(.grouped)
        .animation(fade, value: settings.flipAction)
        .observeGroupedFormContentHeight(
            in: Self.formSpace,
            verticalPadding: 60,
            onChange: onContentHeightChanged
        )
    }

    @ViewBuilder
    var sections: some View {
        Section {
            HStack(spacing: DesignTokens.Spacing.section) {
                actionLabel
                    .fixedSize()
                    .background {
                        GeometryReader { label in
                            // 只计入标题、两侧表单边距与最小间距，不把手动拉宽后的空白计入下限。
                            let inset = label.frame(in: .named(Self.formSpace)).minX
                            Color.clear.preference(
                                key: ActionRowWidthKey.self,
                                value: label.size.width + 2 * inset + DesignTokens.Spacing.section
                            )
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                actionPicker
                    .fixedSize()
                    .background {
                        GeometryReader { picker in
                            Color.clear.preference(key: ActionRowWidthKey.self, value: picker.size.width)
                        }
                    }
            }
            .padding(.vertical, DesignTokens.Row.verticalPadding)
        }
        if settings.flipAction == .minimize {
            Section { minimizeOptions }
                .transition(transition)
        } else {
            let count = minimizeRuleCount
            if count > 0 {
                Section {
                    DisclosureGroup(isExpanded: $navigation.showingMinimizeRules) {
                        minimizeOptions
                    } label: {
                        Text(L10n.format("behavior.minimize_rules", String(count)))
                    }
                    .accessibilityIdentifier("settings.behavior.minimizeRulesDisclosure")
                }
                .transition(transition)
            }
        }
        Section(L10n.string("behavior.expose_section.title")) {
            SettingsToggleRow(
                symbol: "xmark.circle",
                title: L10n.string("behavior.expose_right_click_close.title"),
                hint: L10n.string("behavior.expose_right_click_close.subtitle"),
                accessibilityID: "settings.behavior.exposeRightClickClose",
                isOn: $settings.rightClickCloseInExpose
            )
            SettingsToggleRow(
                symbol: "xmark.rectangle",
                title: L10n.string("behavior.expose_right_click_close_space.title"),
                hint: L10n.string("behavior.expose_right_click_close_space.subtitle"),
                accessibilityID: "settings.behavior.exposeRightClickCloseSpace",
                isOn: $settings.rightClickCloseSpaceInExpose
            )
        }
    }

    @ViewBuilder
    private var minimizeOptions: some View {
        SettingsToggleRow(
            symbol: "square.stack",
            title: L10n.string("behavior.restore_all_minimized.title"),
            hint: L10n.string("behavior.restore_all_minimized.subtitle"),
            accessibilityID: "settings.behavior.restoreAllMinimized",
            isOn: $settings.restoreAllMinimizedOnClick
        )
        SettingsToggleRow(
            symbol: "rectangle.split.3x1",
            title: L10n.string("behavior.current_space_only.title"),
            hint: L10n.string("behavior.current_space_only.subtitle"),
            accessibilityID: "settings.behavior.currentSpaceOnly",
            isOn: $settings.currentSpaceOnly
        )
        SettingsToggleRow(
            symbol: "eye.slash",
            title: L10n.string("behavior.fallback_hide.title"),
            hint: L10n.string("behavior.fallback_hide.subtitle"),
            accessibilityID: "settings.behavior.fallbackHide",
            isOn: $settings.fallbackToHideOnNonMinimizable
        )
    }
}
