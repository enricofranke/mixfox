#!/bin/bash
# Makes the download: a universal app, signed with a Developer ID and notarized by Apple.
# The signing key may live on another Mac, so every step runs on its own:
#
#   tools/release.sh build      universal app in build/release/Mixfox.app
#   tools/release.sh sign       sign it (MIXFOX_SIGN_IDENTITY="Developer ID Application: ...")
#   tools/release.sh notarize   notarize and staple it, write build/release/Mixfox.zip
#
# "sign" needs only this script and build/release/Mixfox.app, in the same folder layout.
# "notarize" needs an App Store Connect API key: NOTARY_KEY (path to the .p8 file),
# NOTARY_KEY_ID and NOTARY_ISSUER.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=build/release
APP="$OUT/Mixfox.app"

case "${1:-}" in
build)
    MIXFOX_UNIVERSAL=1 MIXFOX_SIGN_IDENTITY=- ./build.sh
    rm -rf "$OUT"
    mkdir -p "$OUT"
    ditto build/Mixfox.app "$APP"
    lipo -archs "$APP/Contents/MacOS/Mixfox"
    ;;
sign)
    : "${MIXFOX_SIGN_IDENTITY:?set MIXFOX_SIGN_IDENTITY to your Developer ID Application identity}"
    codesign --force --options runtime --timestamp --sign "$MIXFOX_SIGN_IDENTITY" \
        --identifier ai.ezfox.mixfox "$APP"
    codesign --verify --strict --verbose=2 "$APP"
    ;;
notarize)
    : "${NOTARY_KEY:?set NOTARY_KEY to the path of the App Store Connect API key (.p8)}"
    : "${NOTARY_KEY_ID:?set NOTARY_KEY_ID}"
    : "${NOTARY_ISSUER:?set NOTARY_ISSUER}"
    ditto -c -k --keepParent "$APP" "$OUT/upload.zip"
    xcrun notarytool submit "$OUT/upload.zip" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" \
        --issuer "$NOTARY_ISSUER" --wait
    rm "$OUT/upload.zip"
    xcrun stapler staple "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
    rm -f "$OUT/Mixfox.zip"
    ditto -c -k --keepParent "$APP" "$OUT/Mixfox.zip"
    shasum -a 256 "$OUT/Mixfox.zip"
    ;;
*)
    sed -n '2,12p' "$0"
    exit 1
    ;;
esac
