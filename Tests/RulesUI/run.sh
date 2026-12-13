#!/bin/bash
# bash Tests/RulesUI/run.sh [PNG output directory]  (macOS GUI session)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
sources="$here/../../Sources"
if (( $# > 1 )); then echo "Usage: $0 [PNG output directory]" >&2; exit 2; fi
output=""
if (( $# )); then
    mkdir -p "$1"
    output=$(cd "$1" && pwd)
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/dockflip-rules-ui.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
cp -R "$sources/DockFlipCore/Resources" Locales.bundle
echo 'import Foundation
extension Bundle { static let module = Bundle(path: FileManager.default.currentDirectoryPath + "/Locales.bundle")! }' > Bundle.swift
swiftc -emit-library -emit-module -module-name DockFlipCore -o "$work/libDockFlipCore.dylib" \
    Bundle.swift "$sources"/DockFlipCore/{Models,Shortcuts,Localization}.swift

# Same-file extensions inject a private editor. No app delegate, login items or global event hooks.
cat "$sources/DockFlip/ApplicationRulesView.swift" "$here/Smoke.swift" > main.swift
swiftc -I . -L . -lDockFlipCore "$sources/DockFlip/DesignComponents.swift" main.swift -o smoke
./smoke "$output"
