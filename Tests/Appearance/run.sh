#!/bin/bash
# bash Tests/Appearance/run.sh [PNG output directory]   (macOS GUI session)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
ui="$root/Sources/DockFlip"
core="$root/Sources/DockFlipCore"
if (( $# > 1 )); then echo "Usage: $0 [PNG output directory]" >&2; exit 2; fi
output=""
if (( $# )); then
    mkdir -p "$1"
    output=$(cd "$1" && pwd)
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/dockflip-appearance.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
work=$(pwd -P)

# A disposable main bundle gives the icon loader the same resource layout as the app.
contents="$work/DockFlipAppearance.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
built="$root/build/DockFlip.app/Contents"
info="$root/Resources/Info.plist"
if [[ -f "$built/Info.plist" ]]; then info="$built/Info.plist"; fi
cp "$info" "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string "local.dockflip.appearance.$(uuidgen)" "$contents/Info.plist"
swift "$root/scripts/generate_icon.swift" "$contents/Resources/AppIcon.icns" "$root/Resources/AppIcon.png"
iconutil -c iconset -o "$work/Decoded.iconset" "$contents/Resources/AppIcon.icns"
for size in 16 32 128 256 512; do
    for suffix in '' '@2x'; do
        test -s "$work/Decoded.iconset/icon_${size}x${size}${suffix}.png"
    done
done
cp -R "$core/Resources" "$contents/Resources/Locales.bundle"
echo 'import Foundation
extension Bundle { static let module = Bundle(url: Bundle.main.url(forResource: "Locales", withExtension: "bundle")!)! }' > Bundle.swift
swiftc -emit-library -emit-module -module-name DockFlipCore -o "$work/libDockFlipCore.dylib" \
    Bundle.swift "$core"/{Models,Shortcuts,Localization}.swift

# Compile AppState only. No production entry point, login items, global hotkeys or event tap.
sed '/^final class AppDelegate:/,$d' "$ui/AppDelegate.swift" | sed '$d' > State.swift
sed '/^final class PermissionOnboardingController:/,$d' "$ui/PermissionOnboardingController.swift" | sed '$d' > Permission.swift
sed 's/SMAppService/StubLoginService/g' "$ui/LaunchAtLoginManager.swift" > Login.swift
if grep -Eq 'class AppDelegate|SMAppService' State.swift Login.swift; then exit 2; fi
sed 's/SettingsHostingController(rootView: AnyView(view))/SettingsHostingController(rootView: AnyView(Preview(display: .shared, content: view)))/' \
    "$ui/SettingsWindowView.swift" > Settings.swift
grep -q 'Preview(display:' Settings.swift
swiftc -I . -L . -lDockFlipCore State.swift Login.swift "$here/../Interaction/Settings/ServiceStubs.swift" \
    Permission.swift Settings.swift "$ui"/{AboutView,ApplicationRulesView,DesignComponents,PermissionGuide,ShortcutRecorderComponents,WelcomeArtworkView}.swift \
    "$here/main.swift" -o "$contents/MacOS/DockFlip"
# These are argument-domain overrides in the isolated preview, never defaults writes.
case "${DOCKFLIP_TEST_ACCENT:-system}" in
    system) "$contents/MacOS/DockFlip" "$output" ;;
    purple) "$contents/MacOS/DockFlip" "$output" -AppleAccentColor 5 -AppleAquaColorVariant 1 ;;
    graphite) "$contents/MacOS/DockFlip" "$output" -AppleAquaColorVariant 6 ;;
    *) echo "Unknown DOCKFLIP_TEST_ACCENT" >&2; exit 2 ;;
esac
