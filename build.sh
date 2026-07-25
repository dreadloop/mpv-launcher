#!/bin/bash
set -e

APP_NAME="MPV Launcher"
BUNDLE_DIR="${APP_NAME}.app"

echo "🔨 Building ${APP_NAME}..."

mkdir -p "${BUNDLE_DIR}/Contents/MacOS"
mkdir -p "${BUNDLE_DIR}/Contents/Resources"
mkdir -p .build/ModuleCache

# Generate icon if icon.jpg is present
if [ -f "icon.jpg" ]; then
    echo "🎨 Building AppIcon.icns..."
    sips -s format png icon.jpg --out icon.png > /dev/null 2>&1
    mkdir -p AppIcon.iconset
    sips -z 16 16 icon.png --out AppIcon.iconset/icon_16x16.png > /dev/null 2>&1
    sips -z 32 32 icon.png --out AppIcon.iconset/icon_16x16@2x.png > /dev/null 2>&1
    sips -z 32 32 icon.png --out AppIcon.iconset/icon_32x32.png > /dev/null 2>&1
    sips -z 64 64 icon.png --out AppIcon.iconset/icon_32x32@2x.png > /dev/null 2>&1
    sips -z 128 128 icon.png --out AppIcon.iconset/icon_128x128.png > /dev/null 2>&1
    sips -z 256 256 icon.png --out AppIcon.iconset/icon_128x128@2x.png > /dev/null 2>&1
    sips -z 256 256 icon.png --out AppIcon.iconset/icon_256x256.png > /dev/null 2>&1
    sips -z 512 512 icon.png --out AppIcon.iconset/icon_256x256@2x.png > /dev/null 2>&1
    sips -z 512 512 icon.png --out AppIcon.iconset/icon_512x512.png > /dev/null 2>&1
    sips -z 1024 1024 icon.png --out AppIcon.iconset/icon_512x512@2x.png > /dev/null 2>&1
    if ! iconutil -c icns AppIcon.iconset -o "${BUNDLE_DIR}/Contents/Resources/AppIcon.icns"; then
        if [ -f "${BUNDLE_DIR}/Contents/Resources/AppIcon.icns" ]; then
            echo "⚠️  iconutil rejected the icon set; keeping the existing AppIcon.icns."
        else
            echo "❌ iconutil rejected the icon set and no existing AppIcon.icns is available."
            exit 1
        fi
    fi
    rm -rf AppIcon.iconset icon.png
fi

cp Info.plist "${BUNDLE_DIR}/Contents/Info.plist"

SDK_PATH=$(xcrun --show-sdk-path)

swiftc -O -parse-as-library \
  -sdk "${SDK_PATH}" \
  -module-cache-path ./.build/ModuleCache \
  MPVProcessManager.swift \
  AppDelegate.swift \
  ContentView.swift \
  MPVLauncherApp.swift \
  -o "${BUNDLE_DIR}/Contents/MacOS/${APP_NAME}"

# Touch bundle and notify LaunchServices to force Finder icon cache refresh
touch "${BUNDLE_DIR}"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${BUNDLE_DIR}" > /dev/null 2>&1 || true

echo "✅ Successfully built ${BUNDLE_DIR}"
