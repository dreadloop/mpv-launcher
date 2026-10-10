#!/bin/bash
set -euo pipefail

SOURCE_DIR=$(cd "$(dirname "$0")" && pwd -P)
OUTPUT_DIR="$SOURCE_DIR"
REGISTER_APP=1

while [ "$#" -gt 0 ]; do
    case "$1" in
        --output-dir)
            if [ "$#" -lt 2 ] || [ -z "$2" ]; then
                echo "--output-dir requires a directory." >&2
                exit 2
            fi
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --no-register)
            REGISTER_APP=0
            shift
            ;;
        *)
            echo "Usage: $0 [--output-dir DIR] [--no-register]" >&2
            exit 2
            ;;
    esac
done

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR=$(cd "$OUTPUT_DIR" && pwd -P)
cd "$SOURCE_DIR"

APP_NAME="mpv Launcher"
BUNDLE_DIR="${OUTPUT_DIR}/${APP_NAME}.app"

# Case-insensitive volumes retain existing directory-entry spelling. Rename
# only an old spelling that aliases this output, leaving distinct bundles alone.
LEGACY_BUNDLE_DIR="${OUTPUT_DIR}/MPV Launcher.app"
if [ ! -L "$LEGACY_BUNDLE_DIR" ] && [ -d "$LEGACY_BUNDLE_DIR" ] &&
   [ "$LEGACY_BUNDLE_DIR" -ef "$BUNDLE_DIR" ]; then
    /bin/mv "$LEGACY_BUNDLE_DIR" "$BUNDLE_DIR"
fi

echo "🔨 Building ${APP_NAME}..."

mkdir -p "${BUNDLE_DIR}/Contents/MacOS"
mkdir -p "${BUNDLE_DIR}/Contents/Resources"

LEGACY_EXECUTABLE="${BUNDLE_DIR}/Contents/MacOS/MPV Launcher"
EXECUTABLE="${BUNDLE_DIR}/Contents/MacOS/${APP_NAME}"
if [ ! -L "$LEGACY_EXECUTABLE" ] && [ -f "$LEGACY_EXECUTABLE" ] &&
   [ "$LEGACY_EXECUTABLE" -ef "$EXECUTABLE" ]; then
    /bin/mv "$LEGACY_EXECUTABLE" "$EXECUTABLE"
fi

# Keep compiler modules outside the project path. macOS paths are
# case-insensitive, but Swift's module cache records path spelling; sharing a
# relative cache between `Documents` and `documents` can load duplicate modules
# and crash the compiler.
MODULE_CACHE_DIR="${TMPDIR:-/tmp}/mpv-launcher-swift-module-cache"
mkdir -p "${MODULE_CACHE_DIR}"

# AppIcon.icns is the canonical, known-good app icon. Copying it avoids the
# unreliable iconset conversion in the current macOS command-line tools.
if [ ! -f "AppIcon.icns" ]; then
    echo "❌ AppIcon.icns is missing."
    exit 1
fi
cp -X AppIcon.icns "${BUNDLE_DIR}/Contents/Resources/AppIcon.icns"
echo "🎨 Installed AppIcon.icns."

cp -X Info.plist "${BUNDLE_DIR}/Contents/Info.plist"

SDK_PATH=$(xcrun --show-sdk-path)

swiftc -O -parse-as-library \
  -swift-version 6 \
  -sdk "${SDK_PATH}" \
  -target arm64-apple-macosx14.0 \
  -module-cache-path "${MODULE_CACHE_DIR}" \
  MPVProcessManager.swift \
  MPVRecentTitle.swift \
  MPVPlayerBundle.swift \
  MPVStartupOutputCapture.swift \
  AppDelegate.swift \
  ContentView.swift \
  MPVLauncherApp.swift \
  -o "${BUNDLE_DIR}/Contents/MacOS/${APP_NAME}"

# Touch bundle and notify LaunchServices to force Finder icon cache refresh
touch "${BUNDLE_DIR}"
if [ "$REGISTER_APP" -eq 1 ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${BUNDLE_DIR}" > /dev/null 2>&1 || true
fi

echo "✅ Successfully built ${BUNDLE_DIR}"
