#!/bin/bash
set -e

APP_NAME="MPV Launcher"
BUNDLE_DIR="${APP_NAME}.app"

echo "🔨 Building ${APP_NAME}..."

mkdir -p "${BUNDLE_DIR}/Contents/MacOS"
mkdir -p "${BUNDLE_DIR}/Contents/Resources"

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
cp AppIcon.icns "${BUNDLE_DIR}/Contents/Resources/AppIcon.icns"
echo "🎨 Installed AppIcon.icns."

cp Info.plist "${BUNDLE_DIR}/Contents/Info.plist"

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
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${BUNDLE_DIR}" > /dev/null 2>&1 || true

echo "✅ Successfully built ${BUNDLE_DIR}"
