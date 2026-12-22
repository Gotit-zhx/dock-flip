import DockFlipCore
import SwiftUI

/// Behavior settings pane: default Dock click action, minimize options, and Exposé right-click close.
struct BehaviorSettingsPane: View {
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
        // Smart Minimize uses its own fixed scope and restore policy.
        settings.applicationRules.reduce(into: 0) { count, rule in
            if rule.behavior.minimizeScope != nil { count += 1 }
        }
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
            HStack(spacing: DesignTokens.Row.iconSpacing) {
                SettingsRowIcon(symbol: SettingsTab.behavior.symbol)
                Text(L10n.string("rules.default.action")).accessibilityHidden(true)
                Spacer()
                Picker(L10n.string("rules.default.action"), selection: $settings.defaultBehavior) {
                    ForEach(ApplicationBehavior.defaultChoices) { action in
                        Text(action.title).tag(action)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .help(L10n.string(settings.flipAction == .hide ? "behavior.hint.hide" : "behavior.hint.restore"))
                .accessibilityIdentifier("settings.behavior.defaultAction")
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
