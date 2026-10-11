#!/bin/bash
set -euo pipefail

if [ "$#" -ne 0 ]; then
    echo "Usage: $0" >&2
    exit 2
fi
SOURCE_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mpv-icon.XXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT

# Compile the native icon stack and the older-system raster fallback together.
# Full standalone representations also support tools that read ICNS directly.
xcrun actool "$SOURCE_DIR/AppIcon.icon" \
    --compile "$WORK_DIR" \
    --platform macosx \
    --minimum-deployment-target 14.0 \
    --app-icon AppIcon \
    --standalone-icon-behavior all \
    --output-partial-info-plist "$WORK_DIR/partial.plist" \
    --output-format human-readable-text --warnings --errors --notices

for key in CFBundleIconFile CFBundleIconName; do
    if [ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$WORK_DIR/partial.plist")" != \
         "$(/usr/libexec/PlistBuddy -c "Print :$key" "$SOURCE_DIR/Info.plist")" ]; then
        echo "Info.plist does not match the compiled $key." >&2
        exit 1
    fi
done

DEVELOPER_PATH=$(xcode-select -p)
ICON_TOOL="$DEVELOPER_PATH/../Applications/Icon Composer.app/Contents/Executables/ictool"
if [ ! -x "$ICON_TOOL" ]; then
    echo "Icon regeneration requires full Xcode with Icon Composer." >&2
    exit 1
fi
"$ICON_TOOL" "$SOURCE_DIR/AppIcon.icon" \
    --export-image --output-file "$WORK_DIR/icon.png" \
    --platform macOS --rendition Default --width 1024 --height 1024 --scale 1

for file in AppIcon.icns Assets.car icon.png; do
    if [ ! -s "$WORK_DIR/$file" ]; then
        echo "Missing generated icon resource: $file" >&2
        exit 1
    fi
done
for file in AppIcon.icns Assets.car icon.png; do
    cp -X "$WORK_DIR/$file" "$SOURCE_DIR/$file"
done
echo "Generated native icon resources and reference preview."
