#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "${RELEASE_BUILD:-0}" != 1 ]; then
    SIGN_IDENTITY=${SIGN_IDENTITY:--}
fi
APP="$ROOT/.build/Pressuremon.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
"$ROOT/scripts/release-signing.sh" write-plist "$APP/Contents/Info.plist"
"$ROOT/scripts/build-blood-core.sh"
cd "$ROOT"
swift build -c release
cp "$ROOT/.build/release/Pressuremon" "$APP/Contents/MacOS/Pressuremon"
cp -R "$ROOT/.build/release/pressuremon_PressuremonKit.bundle" "$APP/Contents/Resources/"
cp -R "$ROOT/.build/release/pressuremon_PressuremonApp.bundle" "$APP/Contents/Resources/"
SRC_ICON="$ROOT/Assets/Logo/pressure_mon_app_icon.png"
ICONSET="$ROOT/.build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
sips -z 16 16 "$SRC_ICON" --out "$ICONSET/icon_16x16.png" >/dev/null
sips -z 32 32 "$SRC_ICON" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
sips -z 32 32 "$SRC_ICON" --out "$ICONSET/icon_32x32.png" >/dev/null
sips -z 64 64 "$SRC_ICON" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$SRC_ICON" --out "$ICONSET/icon_128x128.png" >/dev/null
sips -z 256 256 "$SRC_ICON" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$SRC_ICON" --out "$ICONSET/icon_256x256.png" >/dev/null
sips -z 512 512 "$SRC_ICON" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$SRC_ICON" --out "$ICONSET/icon_512x512.png" >/dev/null
sips -z 1024 1024 "$SRC_ICON" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
SPARKLE=$(find "$ROOT/.build/artifacts" -type d \
    -path '*/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework')
if [ ! -d "$SPARKLE" ]; then
    echo "Expected exactly one Sparkle.framework under .build/artifacts, found: $SPARKLE" >&2
    exit 1
fi
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE" "$FRAMEWORK"
rm -rf "$FRAMEWORK/Versions/B/XPCServices" "$FRAMEWORK/XPCServices"
for xpc in "$FRAMEWORK/Versions/B/XPCServices" "$FRAMEWORK/XPCServices"; do
    if [ -e "$xpc" ] || [ -L "$xpc" ]; then
        echo "Sparkle XPC services were not removed: $xpc" >&2
        exit 1
    fi
done

BINARY="$APP/Contents/MacOS/Pressuremon"
rpaths() {
    otool -l "$BINARY" | sed -n '/LC_RPATH/,/path /s/^ *path \(.*\) (offset [0-9]*)$/\1/p'
}
rpaths | grep '/\.build/' | while IFS= read -r rpath; do
    install_name_tool -delete_rpath "$rpath" "$BINARY"
done
if rpaths | grep -q '/\.build/' ||
    ! rpaths | grep -Fqx '@executable_path/../Frameworks' ||
    ! otool -L "$BINARY" | grep -Fq '@rpath/Sparkle.framework/Versions/B/Sparkle '; then
    echo "Packaged binary does not load Sparkle only from its own Frameworks folder" >&2
    exit 1
fi

sign() {
    if [ "$SIGN_IDENTITY" = "-" ]; then
        codesign --force --sign - "$1"
    else
        codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$1"
    fi
}
sign "$FRAMEWORK/Versions/B/Autoupdate"
sign "$FRAMEWORK/Versions/B/Updater.app"
sign "$FRAMEWORK"
sign "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
