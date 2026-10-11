#!/bin/bash
set -euo pipefail

SOURCE_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
if [ "$#" -ne 1 ]; then
    echo "Usage: $0 PATH_TO_RELEASE_ZIP" >&2
    exit 2
fi
ARCHIVE=$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mpv-package-tests.XXXXXX")
cleanup() {
    local result=$?
    if [ "$result" -ne 0 ]; then
        echo 'Packaging regression failed. Last packaging output:' >&2
        if [ -f "$WORK_DIR/run.log" ]; then cat "$WORK_DIR/run.log" >&2; fi
        if [ -f "$WORK_DIR/metadata.log" ]; then cat "$WORK_DIR/metadata.log" >&2; fi
    fi
    rm -rf "$WORK_DIR"
    exit "$result"
}
trap cleanup EXIT
TEST_ROOT="$WORK_DIR/source with spaces"
mkdir "$TEST_ROOT" "$WORK_DIR/fixture"
/usr/bin/perl "$SOURCE_DIR/scripts/verify-release-zip.pl" "$ARCHIVE"
/usr/bin/ditto -x -k "$ARCHIVE" "$WORK_DIR/fixture"
export MPV_PACKAGE_TEST_APP="$WORK_DIR/fixture/mpv Launcher.app"
/usr/bin/codesign --verify --deep --strict "$MPV_PACKAGE_TEST_APP"
cp -X "$SOURCE_DIR/package-release.sh" "$TEST_ROOT/"
cp -X "$SOURCE_DIR/LICENSE" "$TEST_ROOT/"
cmp "$TEST_ROOT/LICENSE" "$MPV_PACKAGE_TEST_APP/Contents/Resources/LICENSE"
mkdir "$TEST_ROOT/scripts"
cp -X "$SOURCE_DIR/scripts/verify-release-zip.pl" "$TEST_ROOT/scripts/"
cp -X "$MPV_PACKAGE_TEST_APP/Contents/Info.plist" "$TEST_ROOT/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TEST_ROOT/Info.plist")
ARCHIVE_NAME="mpv-launcher-$VERSION-macos-arm64.zip"
FINAL_DIR="$TEST_ROOT/dist/v$VERSION"

# Substitute only compilation. Signing, archiving, extraction, validation, and
# publication use the real macOS tools and a compiled release fixture.
cat > "$TEST_ROOT/build.sh" <<'BUILD'
#!/bin/bash
set -euo pipefail
[ "$#" -eq 3 ] && [ "$1" = '--output-dir' ] && [ "$3" = '--no-register' ]
root=$(cd "$(dirname "$0")" && pwd -P)
failure=$(cat "$root/failure" 2>/dev/null || true)
if [ "$failure" = build ]; then exit 1; fi
app="$2/mpv Launcher.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X "$MPV_PACKAGE_TEST_APP/Contents/MacOS/mpv Launcher" "$app/Contents/MacOS/"
cp -X "$MPV_PACKAGE_TEST_APP/Contents/Resources/AppIcon.icns" "$app/Contents/Resources/"
cp -X "$MPV_PACKAGE_TEST_APP/Contents/Resources/Assets.car" "$app/Contents/Resources/"
cp -X "$root/LICENSE" "$app/Contents/Resources/"
cp -X "$root/Info.plist" "$app/Contents/Info.plist"
if [ "$failure" = version ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 999' "$app/Contents/Info.plist"
fi
if [ "$failure" = name ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleName Incorrect Name' "$app/Contents/Info.plist"
fi
if [ "$failure" = executable ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable Missing Executable' "$app/Contents/Info.plist"
fi
if [ "$failure" = icon-name ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIconName Incorrect' "$app/Contents/Info.plist"
fi
if [ "$failure" = missing-assets ]; then rm "$app/Contents/Resources/Assets.car"; fi
if [ "$failure" = missing-license ]; then rm "$app/Contents/Resources/LICENSE"; fi
if [ "$failure" = altered-license ]; then printf 'Incorrect license\n' > "$app/Contents/Resources/LICENSE"; fi
if [ "$failure" = empty-license ]; then : > "$app/Contents/Resources/LICENSE"; fi
if [ "$failure" = symlink-license ]; then
    rm "$app/Contents/Resources/LICENSE"
    ln -s "$root/LICENSE" "$app/Contents/Resources/LICENSE"
fi
if [ "$failure" = extra ]; then printf 'unexpected' > "$app/Contents/extra.txt"; fi
if [ "$failure" = symlink ]; then
    rm "$app/Contents/Resources/AppIcon.icns"
    ln -s "$MPV_PACKAGE_TEST_APP/Contents/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
fi
if [ "$failure" = symlink-assets ]; then
    rm "$app/Contents/Resources/Assets.car"
    ln -s "$MPV_PACKAGE_TEST_APP/Contents/Resources/Assets.car" "$app/Contents/Resources/Assets.car"
fi
BUILD
chmod +x "$TEST_ROOT/build.sh"

run_package() {
    (cd "$WORK_DIR" && "$TEST_ROOT/package-release.sh") > "$WORK_DIR/run.log" 2>&1
}
expect_failure() {
    if run_package; then
        echo "Packaging unexpectedly succeeded." >&2
        exit 1
    fi
}
check_unchanged() {
    cmp "$WORK_DIR/previous.zip" "$FINAL_DIR/$ARCHIVE_NAME"
    cmp "$WORK_DIR/previous-checksums" "$FINAL_DIR/SHA256SUMS"
    [ ! -e "$TEST_ROOT/dist/.package-release.lock" ]
    [ -z "$(find "$TEST_ROOT/dist" -maxdepth 1 -name '.package-release.*' -print)" ]
}

# Exercise valid archives carrying the precise local metadata that ditto left
# behind. A clean central directory alone must not make the verifier pass.
cp "$ARCHIVE" "$WORK_DIR/local-extra.zip"
/usr/bin/perl -e '
    use strict; use warnings;
    open my $file, "+<:raw", $ARGV[0] or die;
    local $/; my $data = <$file>;
    my $central = unpack("V", substr($data, -6, 4));
    my $local = unpack("V", substr($data, $central + 42, 4));
    my $name_length = unpack("v", substr($data, $local + 26, 2));
    # A local-only UID/GID extra field. Move the central directory and all
    # affected local offsets while leaving the central extra fields empty.
    my $extra = pack("vvVVvv", 0x5855, 12, 0, 0, 12345, 23456);
    substr($data, $local + 28, 2) = pack("v", length($extra));
    substr($data, $local + 30 + $name_length, 0) = $extra;
    $central += length($extra);
    my $position = $central;
    while (unpack("V", substr($data, $position, 4)) == 0x02014b50) {
        my $offset = unpack("V", substr($data, $position + 42, 4));
        substr($data, $position + 42, 4) = pack("V", $offset + length($extra)) if $offset > $local;
        my ($n, $e, $c) = unpack("vvv", substr($data, $position + 28, 6));
        $position += 46 + $n + $e + $c;
    }
    substr($data, -6, 4) = pack("V", $central);
    seek($file, 0, 0) or die; print {$file} $data; close $file or die;
' "$WORK_DIR/local-extra.zip"
/usr/bin/unzip -tq "$WORK_DIR/local-extra.zip" > /dev/null
if /usr/bin/perl "$SOURCE_DIR/scripts/verify-release-zip.pl" "$WORK_DIR/local-extra.zip" > "$WORK_DIR/metadata.log" 2>&1; then
    echo "Verifier accepted a local-only ownership field." >&2
    exit 1
fi
grep -q 'Local ZIP header contains metadata' "$WORK_DIR/metadata.log"

cp "$ARCHIVE" "$WORK_DIR/comment.zip"
printf 'disposable archive comment\n' | /usr/bin/zip -q -z "$WORK_DIR/comment.zip"
if /usr/bin/perl "$SOURCE_DIR/scripts/verify-release-zip.pl" "$WORK_DIR/comment.zip" > /dev/null 2>&1; then
    echo "Verifier accepted an archive comment." >&2
    exit 1
fi

run_package
(cd "$FINAL_DIR" && /usr/bin/shasum -a 256 -c SHA256SUMS)
/usr/bin/ditto -x -k "$FINAL_DIR/$ARCHIVE_NAME" "$WORK_DIR/license-check"
cmp "$TEST_ROOT/LICENSE" "$WORK_DIR/license-check/mpv Launcher.app/Contents/Resources/LICENSE"
[ "$(stat -f '%Lp' "$WORK_DIR/license-check/mpv Launcher.app/Contents/Resources/LICENSE")" = 644 ]
# A previous local draft with the old archive spelling migrates on rebuild.
LEGACY_ARCHIVE_NAME="MPV-Launcher-$VERSION-macos-arm64.zip"
/bin/mv "$FINAL_DIR/$ARCHIVE_NAME" "$FINAL_DIR/$LEGACY_ARCHIVE_NAME"
(cd "$FINAL_DIR" && /usr/bin/shasum -a 256 "$LEGACY_ARCHIVE_NAME" > SHA256SUMS)
run_package
[ "$(find "$FINAL_DIR" -maxdepth 1 -name '*.zip' -exec basename {} \;)" = "$ARCHIVE_NAME" ]
(cd "$FINAL_DIR" && /usr/bin/shasum -a 256 -c SHA256SUMS)
# Rebuilding the same version is an ordinary local-draft operation.
run_package
cp "$FINAL_DIR/$ARCHIVE_NAME" "$WORK_DIR/previous.zip"
cp "$FINAL_DIR/SHA256SUMS" "$WORK_DIR/previous-checksums"
for failure in build version name executable icon-name missing-assets missing-license altered-license empty-license symlink-license extra symlink symlink-assets; do
    printf '%s\n' "$failure" > "$TEST_ROOT/failure"
    expect_failure
    if [ "$failure" = version ]; then
        grep -q 'Release verification failed: CFBundleShortVersionString' "$WORK_DIR/run.log"
    fi
    case "$failure" in
        *license) grep -q 'bundled LICENSE must match the source LICENSE' "$WORK_DIR/run.log" ;;
    esac
    check_unchanged
done
rm "$TEST_ROOT/failure"

mv "$TEST_ROOT/LICENSE" "$WORK_DIR/source-license"
expect_failure
grep -q 'LICENSE must be a nonempty regular file' "$WORK_DIR/run.log"
check_unchanged
touch "$TEST_ROOT/LICENSE"
expect_failure
check_unchanged
rm "$TEST_ROOT/LICENSE"
ln -s "$WORK_DIR/source-license" "$TEST_ROOT/LICENSE"
expect_failure
check_unchanged
rm "$TEST_ROOT/LICENSE"
mv "$WORK_DIR/source-license" "$TEST_ROOT/LICENSE"

printf 'preserve me' > "$FINAL_DIR/unrelated.txt"
expect_failure
[ "$(cat "$FINAL_DIR/unrelated.txt")" = 'preserve me' ]
rm "$FINAL_DIR/unrelated.txt"
check_unchanged

mkdir "$WORK_DIR/bin"
export MPV_PACKAGE_TEST_RENAME_FAILURE="$WORK_DIR/rename-failure"
cat > "$WORK_DIR/bin/mv" <<'MOVE'
#!/bin/bash
set -euo pipefail
if [ "$(basename "$1")" = downloads ] && [ -f "$MPV_PACKAGE_TEST_RENAME_FAILURE" ]; then
    exit 1
fi
exec /bin/mv "$@"
MOVE
chmod +x "$WORK_DIR/bin/mv"
touch "$MPV_PACKAGE_TEST_RENAME_FAILURE"
PATH="$WORK_DIR/bin:$PATH" expect_failure
check_unchanged
rm "$MPV_PACKAGE_TEST_RENAME_FAILURE"

mkdir "$TEST_ROOT/dist/.package-release.lock"
expect_failure
[ -d "$TEST_ROOT/dist/.package-release.lock" ]
rmdir "$TEST_ROOT/dist/.package-release.lock"
check_unchanged

mv "$FINAL_DIR" "$WORK_DIR/previous-downloads"
ln -s "$WORK_DIR/previous-downloads" "$FINAL_DIR"
expect_failure
[ -L "$FINAL_DIR" ]
cmp "$WORK_DIR/previous.zip" "$WORK_DIR/previous-downloads/$ARCHIVE_NAME"
rm "$FINAL_DIR"
mv "$WORK_DIR/previous-downloads" "$FINAL_DIR"
check_unchanged

mv "$TEST_ROOT/dist" "$WORK_DIR/previous-dist"
ln -s "$WORK_DIR/previous-dist" "$TEST_ROOT/dist"
expect_failure
[ -L "$TEST_ROOT/dist" ]
cmp "$WORK_DIR/previous.zip" "$WORK_DIR/previous-dist/v$VERSION/$ARCHIVE_NAME"
rm "$TEST_ROOT/dist"
mv "$WORK_DIR/previous-dist" "$TEST_ROOT/dist"
check_unchanged

/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString ../escape' "$TEST_ROOT/Info.plist"
expect_failure
[ ! -e "$TEST_ROOT/escape" ]
check_unchanged
echo 'Release packaging success, rebuild, and failure-preservation checks passed.'
