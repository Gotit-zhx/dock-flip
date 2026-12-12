#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="DockFlip"
BUNDLE_ID="com.dockflip.app"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
TMP_ICNS="$BUILD_DIR/AppIcon.icns"
SWIFT_MODULE_CACHE="$ROOT_DIR/.build/swift-module-cache"
CLANG_MODULE_CACHE="$ROOT_DIR/.build/clang-cache"
UNIVERSAL="${DOCKFLIP_UNIVERSAL:-0}"
VERSION_OVERRIDE="${DOCKFLIP_VERSION:-}"
# Swift Build 在部分 Command Line Tools 上会把部署下限同时写成链接 SDK。
# AppKit 通过链接 SDK 选择界面代际，故使用编译所用的实际 SDK 版本。
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
MIN_SYSTEM="$(plutil -extract LSMinimumSystemVersion raw "$ROOT_DIR/Resources/Info.plist")"
PLATFORM_FLAGS=()
if [[ "$SDK_PATH" == */CommandLineTools/* ]]; then
    # Xcode's universal builder uses clang, which derives these values from
    # -target and -isysroot and rejects raw ld platform arguments.
    PLATFORM_FLAGS=(-Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_SYSTEM" -Xlinker "$SDK_VERSION")
fi

# 若未通过环境变量显式指定签名配置，则自动加载本机持久化签名证书（跨更新保留辅助功能权限）
LOCAL_SIGN_ENV="${DOCKFLIP_LOCAL_SIGN_ENV:-$HOME/.config/dockflip/signing.env}"
if [[ -z "${DOCKFLIP_SIGN_IDENTITY:-}" && -f "$LOCAL_SIGN_ENV" ]]; then
    # shellcheck disable=SC1090
    source "$LOCAL_SIGN_ENV"
fi

SIGN_IDENTITY="${DOCKFLIP_SIGN_IDENTITY:--}"
SIGN_KEYCHAIN="${DOCKFLIP_SIGN_KEYCHAIN:-}"
SIGN_KEYCHAIN_PASSWORD="${DOCKFLIP_SIGN_KEYCHAIN_PASSWORD:-}"
SIGN_REQUIREMENTS="${DOCKFLIP_SIGN_REQUIREMENTS:-}"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

mkdir -p "$BUILD_DIR" "$SWIFT_MODULE_CACHE" "$CLANG_MODULE_CACHE"
# 阻止 Spotlight 索引本地构建产物目录，避免系统 App 列表出现重复的 DockFlip 图标
touch "$BUILD_DIR/.metadata_never_index"
rm -rf "$BUILD_DIR/AppIcon.iconset"

ARCH_ARGS=()
if [[ "$UNIVERSAL" == "1" ]]; then
    ARCH_ARGS=(--arch arm64 --arch x86_64)
    echo "==> [1/4] 编译 Universal Binary (arm64 + x86_64) Release 版本 $APP_NAME..."
else
    echo "==> [1/4] 编译 Release 版本 $APP_NAME..."
fi

CLANG_MODULE_CACHE_PATH="$CLANG_MODULE_CACHE" \
swift build -c release \
    ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} \
    --sdk "$SDK_PATH" \
    --package-path "$ROOT_DIR" \
    --disable-sandbox \
    --scratch-path "$ROOT_DIR/.build" \
    -Xswiftc -module-cache-path -Xswiftc "$SWIFT_MODULE_CACHE" \
    -Xswiftc -Osize \
    ${PLATFORM_FLAGS[@]+"${PLATFORM_FLAGS[@]}"} \
    -Xlinker -dead_strip \
    --product "$APP_NAME"

BIN_DIR="$(
    CLANG_MODULE_CACHE_PATH="$CLANG_MODULE_CACHE" \
    swift build -c release \
        ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} \
        --sdk "$SDK_PATH" \
        --package-path "$ROOT_DIR" \
        --disable-sandbox \
        --scratch-path "$ROOT_DIR/.build" \
        -Xswiftc -module-cache-path -Xswiftc "$SWIFT_MODULE_CACHE" \
        --show-bin-path
)"
BINARY_PATH="$BIN_DIR/$APP_NAME"
if [[ ! -f "$BINARY_PATH" ]]; then
    echo "错误：未找到编译产物 $BINARY_PATH" >&2
    exit 1
fi

# 检查所有架构的实际链接结果，防止发布时回退到旧版系统界面。
if ! xcrun otool -arch all -l "$BINARY_PATH" | awk -v sdk="$SDK_VERSION" -v minimum="$MIN_SYSTEM" '
    $1 == "cmd" && $2 == "LC_BUILD_VERSION" { builds++ }
    $1 == "minos" && $2 == minimum { targets++ }
    $1 == "sdk" && $2 == sdk { versions++ }
    END { exit !(builds && targets == builds && versions == builds) }
'; then
    echo "链接版本不符，期望 macOS SDK ${SDK_VERSION}，最低 macOS ${MIN_SYSTEM}。" >&2
    exit 1
fi
echo "   已核对 macOS SDK ${SDK_VERSION}，最低 macOS ${MIN_SYSTEM}"

echo "==> [2/4] 使用 ImageIO 和 iconutil 生成多分辨率应用图标 AppIcon.icns..."
rm -f "$TMP_ICNS"
CLANG_MODULE_CACHE_PATH="$CLANG_MODULE_CACHE" \
swift -module-cache-path "$SWIFT_MODULE_CACHE" \
    "$ROOT_DIR/scripts/generate_icon.swift" "$TMP_ICNS"

echo "==> [3/4] 组装 $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BINARY_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
# 剥离本地非导出调试符号，缩小二进制体积与常驻内存页占用
/usr/bin/strip -x "$MACOS_DIR/$APP_NAME" || true
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
if [[ -n "$VERSION_OVERRIDE" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION_OVERRIDE" "$CONTENTS_DIR/Info.plist"
fi
cp "$TMP_ICNS" "$RESOURCES_DIR/AppIcon.icns"
rm -f "$TMP_ICNS"
# 复制 SwiftPM 多语言资源 Bundle（供 Bundle.module 加载各语种 .lproj/Localizable.strings）
CORE_RESOURCE_BUNDLE="$BIN_DIR/DockFlip_DockFlipCore.bundle"
if [[ ! -d "$CORE_RESOURCE_BUNDLE" ]]; then
    CORE_RESOURCE_BUNDLE="$(find "$ROOT_DIR/.build" -maxdepth 5 -type d -name 'DockFlip_DockFlipCore.bundle' -path '*/[Rr]elease/*' | head -n 1 || true)"
fi
if [[ -n "$CORE_RESOURCE_BUNDLE" && -d "$CORE_RESOURCE_BUNDLE" ]]; then
    cp -R "$CORE_RESOURCE_BUNDLE" "$RESOURCES_DIR/"
else
    echo "错误：未找到多语言资源包 DockFlip_DockFlipCore.bundle（已搜索 $BIN_DIR 及 $ROOT_DIR/.build）" >&2
    exit 1
fi
printf "APPL????" > "$CONTENTS_DIR/PkgInfo"

echo "==> [4/4] 执行代码签名与校验..."
if [[ -n "$SIGN_KEYCHAIN" && -n "$SIGN_KEYCHAIN_PASSWORD" && -f "$SIGN_KEYCHAIN" ]]; then
    /usr/bin/security unlock-keychain -p "$SIGN_KEYCHAIN_PASSWORD" "$SIGN_KEYCHAIN" >/dev/null
fi
CODESIGN_ARGS=(--force --deep --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID")
if [[ -n "$SIGN_KEYCHAIN" ]]; then
    CODESIGN_ARGS+=(--keychain "$SIGN_KEYCHAIN")
fi
if [[ -n "$SIGN_REQUIREMENTS" ]]; then
    CODESIGN_ARGS+=(--requirements "$SIGN_REQUIREMENTS")
fi
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    echo "   使用持久化证书签名：$SIGN_IDENTITY"
else
    echo "   使用本地 Ad-Hoc 签名（如需跨版本保留辅助功能授权，请配置持久化签名证书）"
fi

/usr/bin/codesign "${CODESIGN_ARGS[@]}" "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -u "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

echo ""
echo "✅ 构建完成：$APP_BUNDLE"
if command -v lipo >/dev/null 2>&1; then
    echo "   架构信息：$(lipo -info "$MACOS_DIR/$APP_NAME")"
fi
echo "   签名约束：$(/usr/bin/codesign -d -r - "$APP_BUNDLE" 2>&1 | grep 'designated =>' || true)"
