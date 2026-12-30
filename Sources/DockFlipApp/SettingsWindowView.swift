import DockFlipCore
import SwiftUI

/// Root Settings content view coordinating tab switching, localization refresh, and reset confirmation.
struct SettingsWindowView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var settings: DockFlipSettings
    @ObservedObject private var navigation: SettingsNavigationState
    private let onContentHeightChanged: ((CGFloat, SettingsTab) -> Void)?

    init(appState: AppState, onContentHeightChanged: ((CGFloat, SettingsTab) -> Void)? = nil) {
        self.appState = appState
        self._settings = ObservedObject(wrappedValue: appState.settings)
        self._navigation = ObservedObject(wrappedValue: appState.navigation)
        self.onContentHeightChanged = onContentHeightChanged
    }

    private var appVersionText: String? {
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return L10n.format("general.version", version)
        }
        return nil
    }

    var generalPane: GeneralSettingsPane {
        GeneralSettingsPane(
            settings: appState.settings,
            runtimeStatus: appState.runtimeStatus,
            launchAtLogin: appState.launchAtLogin,
            navigation: appState.navigation,
            recorder: appState.shortcutRecorder,
            onRetry: { appState.onRetry?() },
            onQuit: { appState.quitApp() },
            onContentHeightChanged: { onContentHeightChanged?($0, .general) }
        )
    }

    var body: some View {
        Group {
            switch navigation.selectedTab {
            case .behavior:
                BehaviorSettingsPane(
                    settings: appState.settings,
                    navigation: appState.navigation,
                    onContentHeightChanged: { onContentHeightChanged?($0, .behavior) }
                )
            case .rules:
                ApplicationRulesView(
                    settings: appState.settings,
                    onContentHeightChanged: { onContentHeightChanged?($0, .rules) }
                )
            case .general:
                generalPane
            case .about:
                Form {
                    AboutView(version: appVersionText)
                        .trackFormContentBounds(in: "DockFlip.AboutFormSpace")
                }
                .formStyle(.grouped)
                .observeGroupedFormContentHeight(
                    in: "DockFlip.AboutFormSpace",
                    verticalPadding: 60,
                    onChange: { onContentHeightChanged?($0, .about) }
                )
            }
        }
        .id(navigation.selectedTab)
        .id(settings.appLanguage)
        .onDisappear { appState.shortcutRecorder.stopRecording() }
        .alert(
            L10n.string(settings.applicationRules.isEmpty ? "settings.reset.title" : "rules.reset.title"),
            isPresented: $navigation.showingReset
        ) {
            Button(L10n.string("rules.cancel"), role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            Button(
                L10n.string(settings.applicationRules.isEmpty ? "action.reset_all_defaults" : "rules.reset.confirm"),
                role: .destructive
            ) {
                settings.resetToDefaults(resetHotKey: false)
                appState.shortcutRecorder.resetGlobalSettingsHotKey()
            }
        } message: {
            Text(
                settings.applicationRules.isEmpty
                    ? L10n.string("action.reset_app_help")
                    : L10n.format("rules.reset.details", String(settings.applicationRules.count))
            )
        }
    }
}
