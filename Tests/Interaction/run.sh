#!/bin/bash
# Interaction regressions for macOS. Compile temporary copies only.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
core="$here/../../Sources/DockFlipCore"
ui="$here/../../Sources/DockFlip"
work=$(mktemp -d "${TMPDIR:-/tmp}/dockflip-ux.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"

# Replace OS calls at the source boundary because the production implementations
# are final and their callbacks are private. Compile failures require reviewing
# these adapters when the interfaces change. Never launch the app or a real tap.
case "${1:-}" in
    windows)
        sed -n '
            1,/^import os$/p
            /^public protocol AppFlipping:/,/^public final class SystemDockItemInspector:/ {
                /^public final class SystemDockItemInspector:/!p
            }
            /^public final class SystemAppFlipper:/,$p
        ' "$core/WindowActionController.swift" | sed \
            -e 's/NSRunningApplication/StubApp/g' -e 's/NSWorkspace/StubWorkspace/g' \
            -e 's/AXUIElementCopy/MockCopy/g' -e 's/AXUIElementSet/MockSet/g' \
            -e 's/AXUIElementPerformAction/MockPerformAction/g' > Controller.swift
        sed -n '
            1,/^    public static let shared = SpaceWindowResolver()/p
            /^    public static func isVisibleWindowOnActiveSpaces(/,/^    \/\/ MARK: - SkyLight/p
        ' "$core/SpaceWindowResolver.swift" > Space.swift
        echo '}' >> Space.swift
        sed '/^public final class DockFlipSettings/,$d' "$core/Models.swift" > Types.swift
        echo 'enum L10n { static func string(_ key: String) -> String { key } }' >> Types.swift
        swiftc "$here/Report.swift" ./*.swift "$here"/Windows/*.swift -o probe
        ./probe
        ;;
    events)
        cp "$core"/*.swift .
        sed -e 's/event\.post(tap: tapLoc)/probePosted(event, at: tapLoc)/' \
            -e 's/event\.tapPostEvent(proxy)/_ = proxy; recordReplay(event, ordered: true)/' \
            -e 's/CGEventSource\.buttonState(.hidSystemState, button: .left)/probeButtonIsDown()/' \
            -e 's/CGEventSource\.buttonState(.combinedSessionState, button: .left)/probeSessionButtonIsDown()/' \
            -e 's/NSWorkspace\.shared\.frontmostApplication/fakeFront/' \
            "$core/DockEventTapService.swift" > DockEventTapService.swift
        if grep -Eq '\.(post|tapPostEvent)\(|CGEventSource\.buttonState' DockEventTapService.swift ||
           ! grep -Fq 'probePosted(event, at: tapLoc)' DockEventTapService.swift ||
           ! grep -Fq 'recordReplay(event, ordered: true)' DockEventTapService.swift; then
            echo 'Event posting code changed. Check the adapter before running.' >&2
            exit 2
        fi
        sed '
            /^public final class SystemDockItemInspector:/,/^public final class SystemAppFlipper:/ {
                s/NSRunningApplication/ProbeApplication/g
                s/NSWorkspace/ProbeWorkspace/g
                s/AXUIElementCopyElementAtPosition(/ProbeWorkspace.hit(/g
                s/AXUIElementCopyMultipleAttributeValues(/ProbeWorkspace.attributes(/g
                s/AXUIElementCopyAttributeValue(/ProbeWorkspace.attribute(/g
                s/CGWindowListCopyWindowInfo(/ProbeWorkspace.windows(/g
            }
        ' "$core/WindowActionController.swift" > WindowActionController.swift
        sed -e 's/NSRunningApplication.runningApplications/ExposeProbe.runningApplications/g' \
            -e 's/spaceResolver\./ExposeProbe./g' \
            -e 's/AXUIElementCopyElementAtPosition(/ExposeProbe.element(/g' \
            -e 's/AXUIElementCopyMultipleAttributeValues(/ExposeProbe.attributes(/g' \
            -e 's/AXUIElementCopyAttributeValue(/ExposeProbe.attribute(/g' \
            "$core/ExposeWindowInspector.swift" > ExposeWindowInspector.swift
        cat "$here"/Events/TapProbe.swift >> DockEventTapService.swift
        swiftc "$here/Report.swift" ./*.swift "$here"/Events/{InspectorProbe,ExposeProbe,main}.swift -o probe
        ./probe
        ;;
    lifecycle|tap-lifecycle)
        cp "$core"/*.swift .
        echo 'import Foundation
extension Bundle { static let module = Bundle.main }' > Bundle.swift
        sed -e 's/CGEvent\.tap/MockTap.tap/g' -e 's/AXIsProcessTrusted()/MockTap.trusted/g' \
            "$core/DockEventTapService.swift" > DockEventTapService.swift
        if grep -Eq 'CGEvent\.tap|AXIsProcessTrusted\(' DockEventTapService.swift; then
            echo 'System listeners must be stubbed.' >&2
            exit 2
        fi
        if [[ "$1" == tap-lifecycle ]]; then
            sed -i '' -e 's/guard let loop = CFRunLoopGetCurrent()/Workers.enter(); defer { Workers.leave() }; guard let loop = CFRunLoopGetCurrent()/' \
                -e 's/event\.post(tap: tapLoc)/_ = tapLoc; fatalError("unexpected event")/' \
                -e 's/event\.tapPostEvent(proxy)/_ = proxy; fatalError("unexpected event")/' DockEventTapService.swift
            if ! grep -q 'Workers.enter()' DockEventTapService.swift ||
               grep -Eq '\.(post|tapPostEvent)\(' DockEventTapService.swift; then exit 2; fi
            cat "$here/TapLifecycle/Probe.swift" >> DockEventTapService.swift
            swiftc "$here/Report.swift" ./*.swift "$here/Lifecycle/MockTap.swift" "$here/TapLifecycle/main.swift" -o probe
            ./probe
            exit
        fi
        swiftc -emit-library -emit-module -module-name DockFlipCore -o "$work/libDockFlipCore.dylib" \
            ./*.swift "$here/Lifecycle/MockTap.swift"
        echo 'private let testSuite = "DockFlip-Lifecycle-" + UUID().uuidString' > Delegate.swift
        sed 's/let settings = DockFlipSettings()/let settings = DockFlipSettings(userDefaults: UserDefaults(suiteName: testSuite)!)/' \
            "$ui/AppDelegate.swift" >> Delegate.swift
        cat "$here/Lifecycle/Probe.swift" >> Delegate.swift
        swiftc -parse-as-library -I . -L . -lDockFlipCore "$here/Report.swift" Delegate.swift \
            "$ui"/{AboutView,ApplicationRulesView,DesignComponents,GlobalHotKeyMonitor,LaunchAtLoginManager,PermissionGuide,PermissionOnboardingController,SettingsWindowView,ShortcutRecorderComponents,WelcomeArtworkView}.swift -o probe
        ./probe
        ;;
    settings)
        cp -R "$core/Resources" Locales.bundle
        echo 'import Foundation
extension Bundle { static let module = Bundle(path: FileManager.default.currentDirectoryPath + "/Locales.bundle")! }' > Bundle.swift
        swiftc -emit-library -emit-module -module-name DockFlipCore -o "$work/libDockFlipCore.dylib" \
            Bundle.swift "$core"/{Models,Shortcuts,Localization}.swift
        sed -e 's/private func handleLocalEvent/func handleLocalEvent/' \
            -e 's/validateGlobalSettingsHotKey(combo)/validateGlobalSettingsHotKey(combo, systemHotKeys: [])/g' \
            "$ui/ShortcutRecorderComponents.swift" > Recorder.swift
        sed 's/SMAppService/StubLoginService/g' "$ui/LaunchAtLoginManager.swift" > Login.swift
        sed -e 's/RegisterEventHotKey(/StubHotKeys.register(/g' \
            -e 's/UnregisterEventHotKey(/StubHotKeys.unregister(/g' \
            -e '/guard ensureEventHandler()/d' \
            "$ui/GlobalHotKeyMonitor.swift" > HotKeys.swift
        if grep -Eq 'SMAppService|RegisterEventHotKey|UnregisterEventHotKey' Login.swift HotKeys.swift; then
            echo 'Review settings adapters before using system services.' >&2
            exit 2
        fi
        swiftc "$here/Report.swift" -I . -L . -lDockFlipCore "$ui/DesignComponents.swift" \
            Recorder.swift Login.swift HotKeys.swift "$here"/Settings/*.swift -o probe
        ./probe
        ;;
    *)
        echo 'Usage: bash Tests/Interaction/run.sh {windows|events|settings|lifecycle|tap-lifecycle}' >&2
        exit 2
        ;;
esac
