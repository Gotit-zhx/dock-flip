#!/bin/bash
# Exercises actual startup/termination callbacks without activating an application.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
ui="$root/Sources/DockFlip"
core="$root/Sources/DockFlipCore"
export CLANG_MODULE_CACHE_PATH="$root/.build/clang-cache"
export SWIFT_MODULE_CACHE_PATH="$root/.build/swift-module-cache"
mkdir -p "$SWIFT_MODULE_CACHE_PATH" "$CLANG_MODULE_CACHE_PATH"
work=$(mktemp -d "$root/.build/first-launch.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
app="$work/FirstLaunch.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
bundle="local.firstlaunch.$(uuidgen)"
cat > "$app/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp -R "$core/Resources/." "$app/Resources"
swift -module-cache-path "$SWIFT_MODULE_CACHE_PATH" "$root/scripts/generate_icon.swift" "$app/Resources/AppIcon.icns"
mkdir core
cp "$core"/*.swift core/
echo 'import Foundation
extension Bundle { static let module = Bundle.main }' > core/Bundle.swift
sed -e 's/CGEvent\.tap/MockTap.tap/g' -e 's/AXIsProcessTrusted()/MockTap.trusted/g' \
    -e 's/return AXIsProcessTrustedWithOptions(options)/_ = options; return MockTap.trusted/' \
    -e 's/event\.post(tap: tapLoc)/_ = tapLoc; fatalError("unexpected synthetic event")/' \
    -e 's/event\.tapPostEvent(proxy)/_ = proxy; fatalError("unexpected synthetic event")/' \
    "$core/DockEventTapService.swift" > core/DockEventTapService.swift
if grep -Eq 'CGEvent\.tap|AXIsProcessTrusted|\.(post|tapPostEvent)\(' core/DockEventTapService.swift; then exit 2; fi
swiftc -module-cache-path "$SWIFT_MODULE_CACHE_PATH" -emit-library -emit-module -module-name DockFlipCore \
    -o "$work/libDockFlipCore.dylib" \
    core/*.swift "$here/../Interaction/Lifecycle/MockTap.swift"

# Keep AppDelegate and the real window controllers, isolating only OS-facing boundaries.
sed 's/SMAppService/StubLoginService/g' "$ui/LaunchAtLoginManager.swift" > Login.swift
sed -e 's/RegisterEventHotKey(/StubHotKeys.register(/g' \
    -e 's/UnregisterEventHotKey(/StubHotKeys.unregister(/g' \
    -e '/guard ensureEventHandler()/d' "$ui/GlobalHotKeyMonitor.swift" > HotKeys.swift
sed -e 's/com\.dockflip\.app/local.firstlaunch/g' \
    -e 's/NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)/Trial.instances(bundleID)/' \
    -e 's/CGSessionCopyCurrentDictionary() as? \[String: Any\]/Trial.sessionInfo()/g' \
    -e 's/DistributedNotificationCenter.default()/Trial.notifications/g' \
    -e 's/NSWorkspace.shared.notificationCenter/Trial.workspace/g' \
    -e 's/NSApp.activationPolicy()/Trial.policy/g' \
    -e 's/NSApp.setActivationPolicy(targetPolicy)/Trial.policy = targetPolicy/' \
    -e 's/NSApp.terminate(nil)/Trial.terminated = true/g' \
    -e '/NSApp.activate(ignoringOtherApps: true)/d' \
    -e '/NSRunningApplication.current.activate(options:/d' \
    -e '/^    private func syncStatusItemVisibility(/,/^    }$/c\
    private func syncStatusItemVisibility(hide: Bool) { Trial.statusVisible = !hide }
' \
    -e '/^    private func setupStatusItem()/,/^    }$/d' \
    -e '/^    private func installPopoverOutsideClickMonitor()/,/^    }$/c\
    private func installPopoverOutsideClickMonitor() { fatalError("unexpected outside click monitor") }
' \
    -e 's/window.makeKeyAndOrderFront(nil)/Trial.present(window)/g' \
    -e '/window.orderFrontRegardless()/d' \
    "$ui/AppDelegate.swift" > Delegate.swift
sed -e '/NSApp.activate(ignoringOtherApps: true)/d' \
    -e 's/window.makeKeyAndOrderFront(nil)/Trial.present(window)/' \
    -e '/orderFrontRegardless()/d' \
    -e 's/permissionWindow?.isVisible ?? false/permissionWindow != nil \&\& !Trial.hidden/' \
    -e 's/NSWorkspace.shared.open(/Trial.open(/g' \
    -e 's/NSAccessibility.post(/Trial.announce(/' \
    -e '/^    private func findSystemSettingsWindowCocoaRect()/,/^    }$/c\
    private func findSystemSettingsWindowCocoaRect() -> CGRect? { nil }
' \
    "$ui/PermissionOnboardingController.swift" >> Delegate.swift
if grep -Eq 'SMAppService|RegisterEventHotKey|UnregisterEventHotKey|NSApp\.activate|NSApp\.setActivationPolicy|\.makeKeyAndOrderFront|orderFrontRegardless|NSAccessibility\.post|NSWorkspace.shared.open|addGlobalMonitorForEvents|DistributedNotificationCenter|NSStatusBar.system.statusItem|com\.dockflip\.app' Delegate.swift Login.swift HotKeys.swift; then
    echo "Review FirstLaunch adapters before touching system services." >&2
    exit 2
fi
cat "$here/Probe.swift" >> Delegate.swift
swiftc -module-cache-path "$SWIFT_MODULE_CACHE_PATH" -parse-as-library -I . -L . -lDockFlipCore Delegate.swift Login.swift HotKeys.swift \
    "$here"/../Interaction/{Report,Settings/ServiceStubs}.swift \
    "$ui"/{AboutView,ApplicationRulesView,DesignComponents,SettingsPopoverView,SettingsWindowView,ShortcutRecorderComponents,WelcomeArtworkView}.swift \
    -o "$app/MacOS/Probe"

# Relaunch is a new process reading the random disposable bundle's defaults.
failed=0
for scenario in first locked grant silent-revoke dismiss hidden hide-success configure manual quit upgrade relaunch damaged conflict; do
    case "$scenario" in
        first|hidden|relaunch) "$app/MacOS/Probe" "$scenario" || failed=1 ;;
        *) "$app/MacOS/Probe" "$scenario" --open-settings || failed=1 ;;
    esac
done
exit "$failed"
