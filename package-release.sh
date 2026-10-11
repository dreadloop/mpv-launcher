#!/bin/bash
set -euo pipefail
umask 077

if [ "$#" -ne 0 ]; then
    echo "Usage: $0" >&2
    exit 2
fi

SOURCE_DIR=$(cd "$(dirname "$0")" && pwd -P)
DIST_DIR="$SOURCE_DIR/dist"
APP_NAME="mpv Launcher.app"
PLIST="$SOURCE_DIR/Info.plist"
plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$2"; }
VERSION=$(plist_value CFBundleShortVersionString "$PLIST")
BUILD_NUMBER=$(plist_value CFBundleVersion "$PLIST")
BUNDLE_ID=$(plist_value CFBundleIdentifier "$PLIST")
MINIMUM_MACOS=$(plist_value LSMinimumSystemVersion "$PLIST")
if [ ! -f "$SOURCE_DIR/LICENSE" ] || [ ! -s "$SOURCE_DIR/LICENSE" ] || [ -L "$SOURCE_DIR/LICENSE" ]; then
    echo "LICENSE must be a nonempty regular file." >&2
    exit 1
fi

# Versions become filenames. Reject separators and option-like values before
# creating output directories or invoking archive tools.
if ! [[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] ||
   ! [[ "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    echo "Release version and build number must contain numeric components." >&2
    exit 1
fi
if [ "$MINIMUM_MACOS" != "14.0" ]; then
    echo "The release verifier expects the current macOS 14.0 build target." >&2
    exit 1
fi
if [ -L "$DIST_DIR" ] || { [ -e "$DIST_DIR" ] && [ ! -d "$DIST_DIR" ]; }; then
    echo "dist must be a real directory." >&2
    exit 1
fi
mkdir -p "$DIST_DIR"
LOCK_DIR="$DIST_DIR/.package-release.lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "Another packaging run may be active. If none is running, remove dist/.package-release.lock." >&2
    exit 1
fi

WORK_DIR=""
FINAL_DIR="$DIST_DIR/v$VERSION"
PREVIOUS_DIR=""
PUBLISHED=0
cleanup() {
    local result=$?
    trap - EXIT
    trap '' INT TERM
    # Restore the preceding release if publication was interrupted between the
    # two renames. Never delete its backup when restoration cannot complete.
    if [ -n "$PREVIOUS_DIR" ] && [ -d "$PREVIOUS_DIR" ] && [ "$PUBLISHED" -eq 0 ]; then
        if [ -e "$FINAL_DIR" ] || [ -L "$FINAL_DIR" ] ||
           ! mv "$PREVIOUS_DIR" "$FINAL_DIR"; then
            echo "Previous downloads retained at $PREVIOUS_DIR." >&2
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
WORK_DIR=$(mktemp -d "$DIST_DIR/.package-release.XXXXXX")
PAYLOAD_DIR="$WORK_DIR/downloads"
STAGING_DIR="$WORK_DIR/build"
EXTRACT_DIR="$WORK_DIR/extracted with spaces"
mkdir "$PAYLOAD_DIR" "$STAGING_DIR" "$EXTRACT_DIR"
ARCHIVE_NAME="mpv-launcher-$VERSION-macos-arm64.zip"
LEGACY_ARCHIVE_NAME="MPV-Launcher-$VERSION-macos-arm64.zip"

# An occupied destination must contain only this command's two generated files.
# This prevents a rebuild from removing unrelated work or following symlinks.
check_previous_downloads() {
    if [ -L "$FINAL_DIR" ] || { [ -e "$FINAL_DIR" ] && [ ! -d "$FINAL_DIR" ]; }; then
        echo "The release destination is not a real directory." >&2
        return 1
    fi
    if [ -d "$FINAL_DIR" ]; then
        local actual expected previous_archive="$ARCHIVE_NAME"
        actual=$(cd "$FINAL_DIR" && find . -print | LC_ALL=C sort)
        expected=$(printf '%s\n' . "./$ARCHIVE_NAME" ./SHA256SUMS | LC_ALL=C sort)
        # A draft from before the name change is still this command's output.
        # Accept it only before replacement; the final download must use the new name.
        if [ "${1:-}" = allow-legacy ] && [ "$actual" != "$expected" ]; then
            previous_archive="$LEGACY_ARCHIVE_NAME"
            expected=$(printf '%s\n' . "./$previous_archive" ./SHA256SUMS | LC_ALL=C sort)
        fi
        if [ "$actual" != "$expected" ] ||
           [ -L "$FINAL_DIR/$previous_archive" ] || [ ! -f "$FINAL_DIR/$previous_archive" ] ||
           [ -L "$FINAL_DIR/SHA256SUMS" ] || [ ! -f "$FINAL_DIR/SHA256SUMS" ]; then
            echo "The release destination contains unexpected files; leave it untouched." >&2
            return 1
        fi
    fi
}
check_previous_downloads allow-legacy

"$SOURCE_DIR/build.sh" --output-dir "$STAGING_DIR" --no-register
APP="$STAGING_DIR/$APP_NAME"
verify_license() {
    local license="$1/Contents/Resources/LICENSE"
    if [ ! -f "$license" ] || [ ! -s "$license" ] || [ -L "$license" ] ||
       ! cmp -s "$SOURCE_DIR/LICENSE" "$license"; then
        echo "Release verification failed: bundled LICENSE must match the source LICENSE." >&2
        return 1
    fi
}
verify_license "$APP"
chmod 755 "$APP" "$APP/Contents" "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/MacOS/mpv Launcher"
chmod 644 "$APP/Contents/Info.plist" "$APP/Contents/Resources/AppIcon.icns" "$APP/Contents/Resources/Assets.car" "$APP/Contents/Resources/LICENSE"
/usr/bin/codesign --force --sign - --timestamp=none "$APP"
chmod 755 "$APP/Contents/_CodeSignature"
chmod 644 "$APP/Contents/_CodeSignature/CodeResources"

expect_value() {
    local label="$1" actual="$2" expected="$3"
    if [ "$actual" != "$expected" ]; then
        echo "Release verification failed: $label (expected $expected)." >&2
        return 1
    fi
}
verify_bundle() {
    local bundle="$1" actual expected
    actual=$(cd "$bundle" && find . -print | LC_ALL=C sort)
    expected=$(printf '%s\n' . ./Contents ./Contents/Info.plist ./Contents/MacOS \
        './Contents/MacOS/mpv Launcher' ./Contents/Resources ./Contents/Resources/AppIcon.icns ./Contents/Resources/Assets.car ./Contents/Resources/LICENSE \
        ./Contents/_CodeSignature ./Contents/_CodeSignature/CodeResources | LC_ALL=C sort)
    if [ "$actual" != "$expected" ] || [ -n "$(find "$bundle" -type l -print)" ]; then
        echo "Unexpected release bundle contents." >&2
        return 1
    fi
    local file
    for file in Contents/Info.plist 'Contents/MacOS/mpv Launcher' \
        Contents/Resources/AppIcon.icns Contents/Resources/Assets.car Contents/Resources/LICENSE Contents/_CodeSignature/CodeResources; do
        if [ ! -f "$bundle/$file" ]; then echo "Missing bundle file: $file" >&2; return 1; fi
    done
    local directory
    for directory in . Contents Contents/MacOS Contents/Resources Contents/_CodeSignature; do
        expect_value "directory mode for $directory" "$(stat -f '%Lp' "$bundle/$directory")" 755 || return 1
    done
    expect_value 'executable mode' "$(stat -f '%Lp' "$bundle/Contents/MacOS/mpv Launcher")" 755 || return 1
    for file in Contents/Info.plist Contents/Resources/AppIcon.icns Contents/Resources/Assets.car Contents/Resources/LICENSE Contents/_CodeSignature/CodeResources; do
        expect_value "file mode for $file" "$(stat -f '%Lp' "$bundle/$file")" 644 || return 1
    done
    verify_license "$bundle" || return 1
    /usr/bin/plutil -lint "$bundle/Contents/Info.plist" || return 1
    expect_value CFBundleName "$(plist_value CFBundleName "$bundle/Contents/Info.plist")" "mpv Launcher" || return 1
    expect_value CFBundleExecutable "$(plist_value CFBundleExecutable "$bundle/Contents/Info.plist")" "mpv Launcher" || return 1
    expect_value CFBundleShortVersionString "$(plist_value CFBundleShortVersionString "$bundle/Contents/Info.plist")" "$VERSION" || return 1
    expect_value CFBundleVersion "$(plist_value CFBundleVersion "$bundle/Contents/Info.plist")" "$BUILD_NUMBER" || return 1
    expect_value CFBundleIdentifier "$(plist_value CFBundleIdentifier "$bundle/Contents/Info.plist")" "$BUNDLE_ID" || return 1
    expect_value CFBundleIconName "$(plist_value CFBundleIconName "$bundle/Contents/Info.plist")" "AppIcon" || return 1
    expect_value LSMinimumSystemVersion "$(plist_value LSMinimumSystemVersion "$bundle/Contents/Info.plist")" "$MINIMUM_MACOS" || return 1
    expect_value architecture "$(/usr/bin/lipo -archs "$bundle/Contents/MacOS/mpv Launcher")" arm64 || return 1
    expect_value 'Mach-O minimum macOS' "$(/usr/bin/otool -l "$bundle/Contents/MacOS/mpv Launcher" |
        awk '/cmd LC_BUILD_VERSION/ { build=1; next } build && $1 == "minos" { minimum=$2; build=0 } END { print minimum }')" "$MINIMUM_MACOS" || return 1
    if [ ! -x "$bundle/Contents/MacOS/mpv Launcher" ]; then
        echo 'Release verification failed: executable is not runnable.' >&2
        return 1
    fi
    /usr/bin/codesign --verify --deep --strict "$bundle" || return 1
    if ! /usr/bin/codesign --display --verbose=2 "$bundle" 2>&1 | grep -x 'Signature=adhoc' > /dev/null; then
        echo 'Release verification failed: signature must be ad hoc.' >&2
        return 1
    fi
}
verify_bundle "$APP"

# ditto leaves UID/GID fields in local ZIP headers even with metadata disabled.
# Info-ZIP -X omits them. Fixed dates also avoid recording local build times.
TZ=UTC find "$APP" -exec /usr/bin/touch -t 198001010000 {} +
(cd "$STAGING_DIR" && TZ=UTC /usr/bin/zip -X -q -r "$PAYLOAD_DIR/$ARCHIVE_NAME" "$APP_NAME")
/usr/bin/perl "$SOURCE_DIR/scripts/verify-release-zip.pl" "$PAYLOAD_DIR/$ARCHIVE_NAME"
/usr/bin/unzip -tq "$PAYLOAD_DIR/$ARCHIVE_NAME"
(cd "$PAYLOAD_DIR" && /usr/bin/shasum -a 256 "$ARCHIVE_NAME" > SHA256SUMS &&
    /usr/bin/shasum -a 256 -c SHA256SUMS)
/usr/bin/ditto -x -k "$PAYLOAD_DIR/$ARCHIVE_NAME" "$EXTRACT_DIR"
EXTRACTED_APP="$EXTRACT_DIR/$APP_NAME"
expect_value 'extracted top-level contents' "$(find "$EXTRACT_DIR" -mindepth 1 -maxdepth 1 -print)" "$EXTRACTED_APP"
verify_bundle "$EXTRACTED_APP"
for file in Contents/Info.plist 'Contents/MacOS/mpv Launcher' \
    Contents/Resources/AppIcon.icns Contents/Resources/Assets.car Contents/Resources/LICENSE Contents/_CodeSignature/CodeResources; do
    cmp "$APP/$file" "$EXTRACTED_APP/$file"
    expect_value "extracted mode for $file" "$(stat -f '%Lp' "$EXTRACTED_APP/$file")" "$(stat -f '%Lp' "$APP/$file")"
done
chmod 755 "$PAYLOAD_DIR"
chmod 644 "$PAYLOAD_DIR/$ARCHIVE_NAME" "$PAYLOAD_DIR/SHA256SUMS"

check_previous_downloads allow-legacy
if [ -d "$FINAL_DIR" ]; then
    PREVIOUS_DIR="$WORK_DIR/previous"
    mv "$FINAL_DIR" "$PREVIOUS_DIR"
fi
mv "$PAYLOAD_DIR" "$FINAL_DIR"
check_previous_downloads
PUBLISHED=1
echo "Verified downloads: dist/v$VERSION/$ARCHIVE_NAME and SHA256SUMS"
