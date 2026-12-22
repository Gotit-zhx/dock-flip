#!/usr/bin/env bash
# Verify a signed release and optionally replace an earlier version in a private directory.
set -euo pipefail
if (( $# < 1 || $# > 2 )); then
    echo "Usage: bash Tests/Distribution/run.sh NEW.dmg [PREVIOUS.dmg]" >&2
    exit 2
fi
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
min_system="$(plutil -extract LSMinimumSystemVersion raw "$root/Resources/Info.plist")"
work="$(mktemp -d "${TMPDIR:-/tmp}/DockFlipInstall.XXXXXXXX")"
mount="$work/image"
apps="$work/Test Applications"
app="$apps/DockFlip.app"
mounted=false
cleanup() {
    local detach_status=0
    if [[ "$mounted" == true ]]; then
        hdiutil detach "$mount" -quiet || hdiutil detach "$mount" -force -quiet || detach_status=$?
    fi
    rm -rf "$work"
    return "$detach_status"
}
trap cleanup EXIT
mkdir -p "$apps"

read_image() {
    local image="$1" destination="$2" expected
    expected="$(awk 'NR == 1 {print $1}' "$image.sha256")"
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]]
    test "$expected" = "$(shasum -a 256 "$image" | awk '{print $1}')"
    hdiutil verify -quiet "$image"
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet "$image"
    mounted=true
    test "$(readlink "$mount/Applications")" = /Applications
    test -d "$mount/DockFlip.app"
    test ! -L "$mount/DockFlip.app"
    ditto "$mount/DockFlip.app" "$destination"
    hdiutil detach -quiet "$mount"
    mounted=false
    codesign --verify --all-architectures --deep --strict "$destination"
    test "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" = com.dockflip.app
    echo "PASS $(basename "$image") checksum, image, Applications link, copied signature, bundle ID"
}

if [[ -n "${2:-}" ]]; then
    read_image "$2" "$app"
    previous_build="$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")"
    requirement="$(codesign -dr - "$app" 2>&1 | sed -n 's/^designated => //p')"
    [[ "$requirement" == *"certificate leaf"* ]]
    mv "$app" "$work/Previous.app"
fi
read_image "$1" "$app"
plist="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/DockFlip"
test -x "$binary"
for key in CFBundleVersion CFBundleShortVersionString LSMinimumSystemVersion CFBundleExecutable; do
    test "$(plutil -extract "$key" raw "$plist")" = "$(plutil -extract "$key" raw "$root/Resources/Info.plist")"
done
if [[ -n "${2:-}" ]]; then
    test "$(plutil -extract CFBundleVersion raw "$plist")" -gt "$previous_build"
    codesign --verify --strict --all-architectures -R "=$requirement" "$app"
    echo "PASS upgrade matches previous designated requirement and increases build number"
fi
if [[ -n "${DOCKFLIP_EXPECTED_CERT:-}" ]]; then
    [[ "$DOCKFLIP_EXPECTED_CERT" =~ ^[a-fA-F0-9]{40}$ ]]
    codesign --verify --strict --all-architectures -R "=identifier \"com.dockflip.app\" and certificate leaf = H\"$DOCKFLIP_EXPECTED_CERT\"" "$app"
fi
codesign -dr - "$app" 2>&1 | grep 'designated => .*certificate leaf' >/dev/null
for arch in arm64 x86_64; do
    lipo "$binary" -verify_arch "$arch"
    xcrun otool -arch "$arch" -l "$binary" | awk -v arch="$arch" -v min_system="$min_system" '
        $1 == "minos" { minos=$2 }
        $1 == "sdk" { sdk=$2 }
        END {
            if (minos != min_system || sdk+0 < 26) exit 1
            print "PASS", arch, "minimum", minos, "SDK", sdk
        }'
done
iconutil -c iconset -o "$work/Test.iconset" "$app/Contents/Resources/AppIcon.icns"
test "$(find "$work/Test.iconset" -name 'icon_*.png' | wc -l)" -eq 10
for language in en zh-Hans; do
    file="$(find "$app/Contents/Resources" -ipath "*/$language.lproj/Localizable.strings" -print -quit)"
    if [[ -z "$file" || ! -f "$file" ]]; then
        echo "Missing $language.lproj/Localizable.strings inside $app" >&2
        exit 1
    fi
    plutil -lint "$file" >/dev/null
    plutil -convert json -o "$work/$language.json" "$file"
    plutil -convert json -o "$work/$language.source.json" "$root/Sources/DockFlipCore/Resources/$language.lproj/Localizable.strings"
done
python3 - "$work" <<'PY'
import json, pathlib, re, sys
def load(stem):
    return json.loads((pathlib.Path(sys.argv[1]) / (stem + ".json")).read_text())
en, zh = load("en"), load("zh-Hans")
assert en and en == load("en.source") and zh == load("zh-Hans.source")
assert en.keys() == zh.keys()
for key in en:
    assert en[key] and zh[key], key
    assert re.findall(r"%[@dfi]", en[key]) == re.findall(r"%[@dfi]", zh[key]), key
print(f"PASS 10 icons, {len(en)} localized strings per language and matching format arguments")
PY
version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
test "$("$binary" --version)" = "DockFlip $version"
echo "PASS installed binary loads its bundle and reports $version on $(uname -m)"
if [[ "${TEST_ROSETTA:-0}" == 1 ]]; then
    test "$(arch -x86_64 "$binary" --version)" = "DockFlip $version"
    echo "PASS x86_64 executable loads its bundle"
fi
mv "$app" "$work/Removed.app"
test ! -e "$app"
echo "PASS removal from isolated application directory"
