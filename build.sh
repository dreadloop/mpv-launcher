#!/bin/bash
set -euo pipefail

SOURCE_DIR=$(cd "$(dirname "$0")" && pwd -P)
OUTPUT_DIR="$SOURCE_DIR"
REGISTER_APP=1

while [ "$#" -gt 0 ]; do
    case "$1" in
        --output-dir)
            if [ "$#" -lt 2 ] || [ -z "$2" ] || [[ "$2" = --* ]]; then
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
INSTALLED_APP="/Applications/${APP_NAME}.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Rebuild only a recognizable generated bundle. Unknown files and symlinks may
# belong to the user; never remove them while replacing a build.
check_previous_bundle() {
    if [ -L "$BUNDLE_DIR" ] || { [ -e "$BUNDLE_DIR" ] && [ ! -d "$BUNDLE_DIR" ]; }; then
        echo "The app destination must be a real directory." >&2
        return 1
    fi
    if [ -d "$BUNDLE_DIR" ]; then
        local entry relative entries
        if ! entries=$(find "$BUNDLE_DIR" -mindepth 1 -print); then
            echo "Cannot inspect the app destination; leave it untouched." >&2
            return 1
        fi
        while IFS= read -r entry; do
            relative=${entry#"$BUNDLE_DIR"/}
            case "$relative" in
                Contents|Contents/MacOS|Contents/Resources|Contents/_CodeSignature)
                    if [ ! -d "$entry" ] || [ -L "$entry" ]; then
                        echo "The app destination contains an unexpected directory type; leave it untouched." >&2
                        return 1
                    fi ;;
                Contents/Info.plist|Contents/MacOS/'mpv Launcher'|Contents/MacOS/'MPV Launcher'|Contents/Resources/AppIcon.icns|Contents/Resources/Assets.car|Contents/Resources/LICENSE|Contents/_CodeSignature/CodeResources)
                    if [ ! -f "$entry" ] || [ -L "$entry" ]; then
                        echo "The app destination contains an unexpected file type; leave it untouched." >&2
                        return 1
                    fi ;;
                *) echo "The app destination contains unexpected files; leave it untouched." >&2; return 1 ;;
            esac
        done <<< "$entries"
        if [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUNDLE_DIR/Contents/Info.plist" 2>/dev/null)" != \
             "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$SOURCE_DIR/Info.plist")" ]; then
            echo "The app destination has an unexpected bundle identity; leave it untouched." >&2
            return 1
        fi
    fi
}
check_previous_bundle
/usr/bin/perl "$SOURCE_DIR/scripts/check-build-sources.pl" "$SOURCE_DIR"

LOCK_DIR="$OUTPUT_DIR/.mpv-launcher-build.lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "Another build may be active. If none is running, remove .mpv-launcher-build.lock from the output directory." >&2
    exit 1
fi
WORK_DIR=""
PREVIOUS_BUNDLE=""
PUBLISHED=0
cleanup() {
    local result=$?
    trap - EXIT
    trap '' INT TERM
    if [ -n "$PREVIOUS_BUNDLE" ] && [ "$PUBLISHED" -eq 0 ]; then
        if [ -e "$BUNDLE_DIR" ] || [ -L "$BUNDLE_DIR" ] ||
           ! mv "$PREVIOUS_BUNDLE" "$BUNDLE_DIR"; then
            echo "Previous app retained at $PREVIOUS_BUNDLE." >&2
            WORK_DIR=""
            result=1
        fi
    fi
    if [ -n "$WORK_DIR" ]; then rm -rf "$WORK_DIR"; fi
    rmdir "$LOCK_DIR"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
WORK_DIR=$(mktemp -d "$OUTPUT_DIR/.mpv-launcher-build.XXXXXX")
STAGED_BUNDLE="$WORK_DIR/$APP_NAME.app"

echo "Building ${APP_NAME}…"

mkdir -p "${STAGED_BUNDLE}/Contents/MacOS" "${STAGED_BUNDLE}/Contents/Resources"

# Keep compiler modules outside the project path. macOS paths are
# case-insensitive, but Swift's module cache records path spelling; sharing a
# relative cache between `Documents` and `documents` can load duplicate modules
# and crash the compiler.
MODULE_CACHE_DIR="${TMPDIR:-/tmp}/mpv-launcher-swift-module-cache-$(id -u)"
mkdir -p "${MODULE_CACHE_DIR}"

# The native icon stack and older-system fallback are generated together from
# AppIcon.icon. Copy checked-in resources so normal builds need no asset compiler.
for resource in AppIcon.icns Assets.car; do
    if [ ! -f "$resource" ]; then
        echo "Missing app icon resource: $resource" >&2
        exit 1
    fi
    cp -X "$resource" "${STAGED_BUNDLE}/Contents/Resources/$resource"
done

if [ ! -f "$SOURCE_DIR/LICENSE" ] || [ ! -s "$SOURCE_DIR/LICENSE" ] || [ -L "$SOURCE_DIR/LICENSE" ]; then
    echo "LICENSE must be a nonempty regular file." >&2
    exit 1
fi
cp -X "$SOURCE_DIR/LICENSE" "${STAGED_BUNDLE}/Contents/Resources/LICENSE"

cp -X Info.plist "${STAGED_BUNDLE}/Contents/Info.plist"

SDK_PATH=$(xcrun --show-sdk-path)

swiftc -O -whole-module-optimization -parse-as-library \
  -swift-version 6 \
  -sdk "${SDK_PATH}" \
  -target arm64-apple-macosx14.0 \
  -module-cache-path "${MODULE_CACHE_DIR}" \
  MPVProcessManager.swift \
  MPVLaunchSession.swift \
  MPVControlChannel.swift \
  MPVChildIdentity.swift \
  BlockingWork.swift \
  MPVIPCMessages.swift \
  MPVLaunchPersistence.swift \
  MPVChildProcess.swift \
  MPVRecentDocuments.swift \
  MPVRecentPresentation.swift \
  MPVReleaseName.swift \
  MPVRecentTitle.swift \
  MPVPlayerBundle.swift \
  MPVStartupOutputCapture.swift \
  AppDelegate.swift \
  ContentView.swift \
  LauncherViewModel.swift \
  RecentLaunchViews.swift \
  MPVLauncherApp.swift \
  -o "${STAGED_BUNDLE}/Contents/MacOS/${APP_NAME}"

check_previous_bundle
if [ -d "$BUNDLE_DIR" ]; then
    PREVIOUS_BUNDLE="$WORK_DIR/previous.app"
    mv "$BUNDLE_DIR" "$PREVIOUS_BUNDLE"
fi
# Replacing the directory also updates a legacy case-only spelling on APFS.
mv "$STAGED_BUNDLE" "$BUNDLE_DIR"
PUBLISHED=1

# Touch bundle and notify LaunchServices to force Finder icon cache refresh.
# Both copies share a bundle ID, so registering this one while another is
# installed can make macOS open the user's videos with the development build.
touch "${BUNDLE_DIR}"
if [ "$REGISTER_APP" -eq 1 ]; then
    if [ -d "$INSTALLED_APP" ] && ! [ "$BUNDLE_DIR" -ef "$INSTALLED_APP" ]; then
        echo "Not registering this build with macOS, because ${INSTALLED_APP} is installed."
    else
        "$LSREGISTER" -f "${BUNDLE_DIR}" > /dev/null 2>&1 || true
    fi
fi

echo "Successfully built ${BUNDLE_DIR}"
