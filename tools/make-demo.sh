#!/bin/bash
# Renders the screenshots and the demo animation from the app itself, off screen and without touching audio.
# Needs build/Mixfox.app (./build.sh), ffmpeg and img2webp (brew install ffmpeg webp).
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/Mixfox.app
[ -d "$APP" ] || { echo "Run ./build.sh first." >&2; exit 1; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# -g keeps the app in the background, -W waits until it has written its files.
render() { open -g -n -W "$APP" --args "$@"; }

for lang in en de; do
    locale=en_US
    [ "$lang" = de ] && locale=de_DE
    mkdir "$TMP/$lang"
    render --snapshot "$TMP/$lang.png" demo 3 -AppleLanguages "($lang)" -AppleLocale "$locale"
    render --snapshot-frames "$TMP/$lang" 2 -AppleLanguages "($lang)" -AppleLocale "$locale"

    cp "$TMP/$lang.png" "site/assets/screenshot-$lang.png"
    # The app rows only. The offset follows the layout of the menu at 3 pixels per point.
    sips -c 590 1020 --cropOffset 505 0 "$TMP/$lang.png" --out "site/assets/apps-$lang.png" >/dev/null
    # 20 frames per second, with the rounded corners kept transparent.
    img2webp -loop 0 -d 50 -lossy -q 84 -m 4 -mixed "$TMP/$lang"/frame-*.png -o "site/assets/demo-$lang.webp" >/dev/null 2>&1
done

sips -Z 826 "$TMP/en.png" --out docs/screenshot.png >/dev/null
# GIF has no soft transparency, so the README version sits on a dark stage.
ffmpeg -hide_banner -loglevel error -y -framerate 20 -i "$TMP/en/frame-%03d.png" -filter_complex \
    "color=c=0x0c0c0b:s=800x946:r=20[bg];[bg][0:v]overlay=60:60:shortest=1,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
    -loop 0 docs/demo.gif

echo "Wrote site/assets/{screenshot,apps,demo}-{en,de}.*, docs/screenshot.png and docs/demo.gif"
