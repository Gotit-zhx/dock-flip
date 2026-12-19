import CoreGraphics
import DockFlipCore
import Foundation

func checkApplicationRules(_ check: (Bool, String) -> Void) {
    let name = "DockFlip-RuleTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }

    let first = URL(fileURLWithPath: "/Applications/Studio/Editor.app", isDirectory: true)
    let second = URL(fileURLWithPath: "/Applications/Beta/Editor.app", isDirectory: true)
    func load() -> DockFlipSettings { DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false) }
    let settings = load()
    check(settings.applicationRules.isEmpty, "Existing installations keep their default behavior")
    settings.flipAction = .hide
    settings.currentSpaceOnly = false
    settings.restoreAllMinimizedOnClick = false
    settings.setApplicationRule(for: second, behavior: .system)

    func click(_ url: URL?, visible: Bool = true, minimized: Bool = false, other: Bool = false) -> DockClickDecision {
        DockClickDecisionEngine().evaluate(
            event: .init(timestamp: 1),
            clickedApp: DockClickedAppSnapshot(
                pid: 123, isRunning: true, isFrontmost: visible, isHidden: false,
                hasVisibleWindowOnCurrentSpace: visible, hasMinimizedWindowOnCurrentSpace: minimized,
                hasWindowOnOtherSpace: other, applicationPath: url?.path),
            config: settings.configSnapshot())
    }

    for behavior in ApplicationBehavior.allCases {
        settings.setApplicationRule(for: first, behavior: behavior)
        let label = behavior.rawValue
        check(load().applicationRule(for: first)?.behavior == behavior, "\(label) survives restart")
        check(settings.applicationRules.map(\.path) == [second.path, first.path], "\(label) updates in place")
        check(click(second) == .passThrough, "\(label) does not affect a second app with the same name")
        settings.isEnabled = false
        check(click(first) == .passThrough, "\(label) respects pause")
        settings.isEnabled = true
        let expected: DockClickDecision
        switch behavior {
        case .system: expected = .passThrough
        case .hide: expected = .flip(pid: 123, action: .hide, minimizeScope: .allWindows, fallbackToHide: true)
        case .minimizeAll:
            expected = .flip(pid: 123, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true)
        case .minimizeFront:
            expected = .flip(pid: 123, action: .minimize, minimizeScope: .frontWindowOnly, fallbackToHide: true)
        case .managed: expected = .flip(pid: 123, action: .minimize, minimizeScope: .allWindows, fallbackToHide: false)
        }
        check(click(first) == expected, "\(label) target mode and scope")
    }
    check(
        click(first, visible: false, minimized: true) == .restoreAllMinimized(pid: 123),
        "Managed restore ignores global hide")
    check(click(first, visible: false, other: true) == .passThrough, "Managed mode never expands another desktop")
    check(click(nil) == .passThrough, "Unknown target cannot accidentally bypass native-only rules")
    let snapshot = settings.configSnapshot()
    let resolved = snapshot.resolved(for: first.path)
    check(
        resolved.managedOnly && resolved.currentSpaceOnly && resolved.restoreAllMinimizedOnClick,
        "Managed scope is local")
    check(snapshot.flipAction == .hide && !snapshot.currentSpaceOnly, "Global settings remain independent")
    settings.removeApplicationRule(for: first)
    check(
        load().applicationRule(for: first) == nil
            && click(first)
                == .flip(
                    pid: 123, action: .hide, minimizeScope: .allWindows, fallbackToHide: true),
        "Removing a rule restores global behavior")
    check(snapshot.resolved(for: first.path).managedOnly, "In-flight snapshots are immutable")
    settings.setApplicationRule(for: URL(string: "https://example.invalid/Editor.app")!, behavior: .managed)
    settings.setApplicationRule(for: URL(fileURLWithPath: "/tmp/note.txt"), behavior: .system)
    check(settings.applicationRules.count == 1, "Only local application bundles can have rules")
    let remote = URL(string: "file://other.invalid/Applications/Beta/Editor.app")!
    settings.removeApplicationRule(for: remote)
    check(settings.applicationRule(for: remote) == nil && settings.applicationRule(for: second)?.behavior == .system,
          "A remote URL cannot read or remove a same-path local rule")
    let privateApp = URL(fileURLWithPath: "/private/var/tmp/RuleExample.app", isDirectory: true)
    let alias = URL(fileURLWithPath: "/var/tmp/RuleExample.app", isDirectory: true)
    settings.setApplicationRule(for: privateApp, behavior: .managed)
    check(load().applicationRule(for: alias)?.behavior == .managed
          && load().configSnapshot().resolved(for: privateApp.path).managedOnly, "Aliases survive reload")
    settings.removeApplicationRule(for: alias)
    check(!settings.configSnapshot().resolved(for: privateApp.path).managedOnly,
          "Rule removal through an alias disables smart mode immediately")
    settings.resetToDefaults()
    check(
        load().applicationRules.isEmpty && load().configSnapshot() == DockFlipConfig(), "Reset clears saved overrides")

    defaults.set(
        [
            ["path": first.path, "behavior": "minimizeAll"], ["path": first.path, "behavior": "system"],
            ["path": "/tmp/../Bad.app", "behavior": "managed"], ["path": "relative.app", "behavior": "hide"],
            ["path": second.path, "behavior": "unknown"], 42,
        ] as [Any], forKey: "dockflip.applicationRules")
    let recovered = load()
    check(
        recovered.applicationRules.count == 1 && recovered.applicationRule(for: first)?.behavior == .minimizeAll,
        "Malformed, duplicate and unknown entries are isolated")

    check(ApplicationBehavior.defaultChoices == [.hide, .minimizeAll, .minimizeFront],
          "Default behavior choices remain canonical")
    check(ApplicationBehavior.minimizeAll.minimizeScope == .allWindows
          && ApplicationBehavior.minimizeFront.minimizeScope == .frontWindowOnly
          && ApplicationBehavior.hide.minimizeScope == nil
          && ApplicationBehavior.managed.minimizeScope == nil,
          "ApplicationBehavior.minimizeScope maps only standard minimize modes")
    let selfBundle = URL(fileURLWithPath: "/private/var/tmp/DockFlip.app", isDirectory: true)
    let selfAlias = URL(fileURLWithPath: "/var/tmp/DockFlip.app", isDirectory: true)
    check(!ApplicationBehavior.managed.isAvailable(forApplicationAt: selfAlias, currentAppBundleURL: selfBundle)
          && ApplicationBehavior.hide.isAvailable(forApplicationAt: selfAlias, currentAppBundleURL: selfBundle)
          && ApplicationBehavior.managed.isAvailable(forApplicationAt: first, currentAppBundleURL: selfBundle),
          "Managed mode excludes self bundle including symlinked path alias")
    check(ApplicationRule.isLocal(first)
          && ApplicationRule.isLocal(URL(string: "file://localhost/Applications/Editor.app")!)
          && !ApplicationRule.isLocal(URL(string: "file://remote.invalid/Applications/Editor.app")!)
          && !ApplicationRule.isLocal(URL(string: "https://example.invalid/Editor.app")!),
          "ApplicationRule.isLocal accepts only local file URLs")
    settings.defaultBehavior = .minimizeFront
    check(settings.defaultBehavior == .minimizeFront
          && settings.configSnapshot().flipAction == .minimize
          && settings.configSnapshot().minimizeScope == .frontWindowOnly,
          "defaultBehavior setter atomically updates flipAction, minimizeScope and snapshot")
    settings.defaultBehavior = .managed
    check(settings.defaultBehavior == .minimizeFront, "Per-app behaviors are ignored by defaultBehavior setter")
}
