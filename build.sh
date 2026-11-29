#!/bin/bash
# Builds build/Mixfox.app. With "install": also copies it to /Applications and starts it.
# For a download others can open without warnings, see tools/release.sh.
set -euo pipefail
cd "$(dirname "$0")"

# MIXFOX_UNIVERSAL=1 builds for Apple silicon and Intel in one binary.
ARCH_FLAGS=""
if [ "${MIXFOX_UNIVERSAL:-}" = "1" ]; then ARCH_FLAGS="--arch arm64 --arch x86_64"; fi
# shellcheck disable=SC2086
swift build -c release $ARCH_FLAGS
# shellcheck disable=SC2086
BIN="$(swift build -c release $ARCH_FLAGS --show-bin-path)/Mixfox"

if [ ! -f Resources/AppIcon.icns ]; then
    TMP="$(mktemp -d)"
    swift tools/make-icon.swift "$TMP/icon.png"
    mkdir "$TMP/AppIcon.iconset"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
        sips -z "$((size * 2))" "$((size * 2))" "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
    rm -rf "$TMP"
fi

APP=build/Mixfox.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Mixfox"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/*.lproj "$APP/Contents/Resources/"

# A real signing identity keeps the audio permission across rebuilds; ad-hoc asks again every time.
IDENTITY="${MIXFOX_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" --identifier ai.ezfox.mixfox "$APP"
echo "Built $APP (signed: ${IDENTITY:-ad-hoc})"

if [ "${1:-}" = "install" ]; then
    pkill -x Mixfox 2>/dev/null || true
    rm -rf /Applications/Mixfox.app
    ditto "$APP" /Applications/Mixfox.app
    open /Applications/Mixfox.app
    echo "Installed and started /Applications/Mixfox.app"
fi
