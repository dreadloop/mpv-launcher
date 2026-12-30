#!/bin/bash
set -euo pipefail

SOURCE_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mpv-build-tests.XXXXXX")
cleanup() {
    local result=$?
    if [ "$result" -ne 0 ] && [ -f "$WORK_DIR/run.log" ]; then
        echo 'Build regression failed. Last build output:' >&2
        cat "$WORK_DIR/run.log" >&2
    fi
    rm -rf "$WORK_DIR"
    exit "$result"
}
trap cleanup EXIT
TEST_ROOT="$WORK_DIR/source with spaces"
OUTPUT_DIR="$WORK_DIR/output with spaces"
mkdir -p "$TEST_ROOT/scripts" "$WORK_DIR/bin" "$WORK_DIR/tmp" "$OUTPUT_DIR"
cp -X "$SOURCE_DIR/build.sh" "$SOURCE_DIR/Info.plist" "$SOURCE_DIR/AppIcon.icns" "$SOURCE_DIR/Assets.car" "$SOURCE_DIR/LICENSE" "$TEST_ROOT/"
cp -X "$SOURCE_DIR"/*.swift "$TEST_ROOT/"
cp -X "$SOURCE_DIR/scripts/check-build-sources.pl" "$TEST_ROOT/scripts/"

# Only the compiler/SDK lookup are substituted. The real script owns parsing,
# source checking, bundle assembly, publication, rollback, and cleanup.
cat > "$WORK_DIR/bin/xcrun" <<'SDK'
#!/bin/bash
[ "$#" -eq 1 ] && [ "$1" = '--show-sdk-path' ] || exit 1
printf '%s\n' /disposable-sdk
SDK
cat > "$WORK_DIR/bin/swiftc" <<'COMPILER'
#!/bin/bash
set -euo pipefail
if [ -f "$MPV_BUILD_TEST_ROOT/fail-compilation" ]; then
    echo 'Disposable compiler failure.' >&2
    exit 1
fi
while [ "$#" -gt 0 ]; do
    if [ "$1" = '-o' ]; then
        printf 'compiled fixture\n' > "$2"
        chmod 755 "$2"
        exit 0
    fi
    shift
done
exit 1
COMPILER
cat > "$WORK_DIR/bin/find" <<'FIND'
#!/bin/bash
if [ -f "$MPV_BUILD_TEST_ROOT/fail-enumeration" ]; then
    printf '%s/Contents\n' "$1"
    exit 1
fi
exec /usr/bin/find "$@"
FIND
cat > "$WORK_DIR/bin/mv" <<'MOVE'
#!/bin/bash
if [[ "$1" = */.mpv-launcher-build.*/mpv\ Launcher.app ]] &&
   [ -f "$MPV_BUILD_TEST_ROOT/fail-publication" ]; then
    echo 'Disposable publication failure.' >&2
    exit 1
fi
exec /bin/mv "$@"
MOVE
chmod +x "$WORK_DIR/bin/xcrun" "$WORK_DIR/bin/swiftc" "$WORK_DIR/bin/find" "$WORK_DIR/bin/mv"
export PATH="$WORK_DIR/bin:$PATH" MPV_BUILD_TEST_ROOT="$TEST_ROOT" TMPDIR="$WORK_DIR/tmp/"
APP="$OUTPUT_DIR/mpv Launcher.app"
run_build() {
    (cd "$WORK_DIR" && "$TEST_ROOT/build.sh" "$@") > "$WORK_DIR/run.log" 2>&1
}
expect_failure() {
    if run_build "$@"; then
        echo 'Build unexpectedly succeeded.' >&2
        exit 1
    fi
}
check_clean() {
    [ ! -e "$OUTPUT_DIR/.mpv-launcher-build.lock" ]
    [ -z "$(find "$OUTPUT_DIR" -maxdepth 1 -name '.mpv-launcher-build.*' -print)" ]
}
check_unchanged() {
    cmp "$WORK_DIR/previous-executable" "$APP/Contents/MacOS/mpv Launcher"
    cmp "$WORK_DIR/previous-plist" "$APP/Contents/Info.plist"
    cmp "$WORK_DIR/previous-icon" "$APP/Contents/Resources/AppIcon.icns"
    cmp "$WORK_DIR/previous-assets" "$APP/Contents/Resources/Assets.car"
    cmp "$WORK_DIR/previous-license" "$APP/Contents/Resources/LICENSE"
    check_clean
}

expect_failure --output-dir --no-register
grep -q 'requires a directory' "$WORK_DIR/run.log"
[ ! -e "$WORK_DIR/--no-register" ]
expect_failure --output-dir
expect_failure --unknown
run_build --output-dir ./--named-directory --no-register
[ -f "$WORK_DIR/--named-directory/mpv Launcher.app/Contents/MacOS/mpv Launcher" ]
run_build --output-dir "$OUTPUT_DIR" --no-register
cp -X "$APP/Contents/MacOS/mpv Launcher" "$WORK_DIR/previous-executable"
cp -X "$APP/Contents/Info.plist" "$WORK_DIR/previous-plist"
cp -X "$APP/Contents/Resources/AppIcon.icns" "$WORK_DIR/previous-icon"
cp -X "$APP/Contents/Resources/Assets.car" "$WORK_DIR/previous-assets"
cmp "$TEST_ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"
cp -X "$APP/Contents/Resources/LICENSE" "$WORK_DIR/previous-license"

# Existing builds made before license packaging remain safe to replace.
rm "$APP/Contents/Resources/LICENSE"
run_build --output-dir "$OUTPUT_DIR" --no-register
check_unchanged

mv "$TEST_ROOT/LICENSE" "$WORK_DIR/source-license"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
grep -q 'LICENSE must be a nonempty regular file' "$WORK_DIR/run.log"
check_unchanged
touch "$TEST_ROOT/LICENSE"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
check_unchanged
rm "$TEST_ROOT/LICENSE"
ln -s "$WORK_DIR/source-license" "$TEST_ROOT/LICENSE"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
check_unchanged
rm "$TEST_ROOT/LICENSE"
mv "$WORK_DIR/source-license" "$TEST_ROOT/LICENSE"

# A missing native icon catalog must not replace a working bundle with a
# legacy-only build that macOS may wrap in a second container.
mv "$TEST_ROOT/Assets.car" "$WORK_DIR/source-assets"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
grep -q 'Missing app icon resource: Assets.car' "$WORK_DIR/run.log"
mv "$WORK_DIR/source-assets" "$TEST_ROOT/Assets.car"
check_unchanged
touch "$TEST_ROOT/fail-compilation"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
grep -q 'Disposable compiler failure' "$WORK_DIR/run.log"
check_unchanged
rm "$TEST_ROOT/fail-compilation"

touch "$TEST_ROOT/fail-enumeration"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
grep -q 'Cannot inspect the app destination' "$WORK_DIR/run.log"
rm "$TEST_ROOT/fail-enumeration"
check_unchanged

touch "$TEST_ROOT/fail-publication"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
grep -q 'Disposable publication failure' "$WORK_DIR/run.log"
rm "$TEST_ROOT/fail-publication"
check_unchanged

mkdir "$APP/Contents/_CodeSignature"
printf obsolete > "$APP/Contents/_CodeSignature/CodeResources"
/bin/mv "$APP/Contents/MacOS/mpv Launcher" "$APP/Contents/MacOS/MPV Launcher"
run_build --output-dir "$OUTPUT_DIR" --no-register
[ ! -e "$APP/Contents/_CodeSignature" ]
[ "$(find "$APP/Contents/MacOS" -mindepth 1 -maxdepth 1 -exec basename {} \;)" = 'mpv Launcher' ]
check_unchanged

/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier example.unrelated' "$APP/Contents/Info.plist"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
grep -q 'unexpected bundle identity' "$WORK_DIR/run.log"
cp -X "$WORK_DIR/previous-plist" "$APP/Contents/Info.plist"
check_unchanged

printf 'preserve me' > "$APP/Contents/unrelated.txt"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
[ "$(cat "$APP/Contents/unrelated.txt")" = 'preserve me' ]
rm "$APP/Contents/unrelated.txt"
check_unchanged

mv "$APP/Contents/Resources/AppIcon.icns" "$WORK_DIR/original-icon"
ln -s "$WORK_DIR/original-icon" "$APP/Contents/Resources/AppIcon.icns"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
[ -L "$APP/Contents/Resources/AppIcon.icns" ]
rm "$APP/Contents/Resources/AppIcon.icns"
mv "$WORK_DIR/original-icon" "$APP/Contents/Resources/AppIcon.icns"
check_unchanged

mv "$APP/Contents/Resources/Assets.car" "$WORK_DIR/original-assets"
ln -s "$WORK_DIR/original-assets" "$APP/Contents/Resources/Assets.car"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
[ -L "$APP/Contents/Resources/Assets.car" ]
rm "$APP/Contents/Resources/Assets.car"
mv "$WORK_DIR/original-assets" "$APP/Contents/Resources/Assets.car"
check_unchanged

mv "$APP/Contents/Resources/LICENSE" "$WORK_DIR/original-license"
ln -s "$WORK_DIR/original-license" "$APP/Contents/Resources/LICENSE"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
[ -L "$APP/Contents/Resources/LICENSE" ]
rm "$APP/Contents/Resources/LICENSE"
mkdir "$APP/Contents/Resources/LICENSE"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
[ -d "$APP/Contents/Resources/LICENSE" ]
rmdir "$APP/Contents/Resources/LICENSE"
mv "$WORK_DIR/original-license" "$APP/Contents/Resources/LICENSE"
check_unchanged

mv "$APP" "$WORK_DIR/previous-app"
ln -s "$WORK_DIR/previous-app" "$APP"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
[ -L "$APP" ]
rm "$APP"
mv "$WORK_DIR/previous-app" "$APP"
check_unchanged

touch "$TEST_ROOT/UnlistedProduction.swift"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
grep -q 'source lists disagree' "$WORK_DIR/run.log"
rm "$TEST_ROOT/UnlistedProduction.swift"
check_unchanged

mkdir "$OUTPUT_DIR/.mpv-launcher-build.lock"
expect_failure --output-dir "$OUTPUT_DIR" --no-register
[ -d "$OUTPUT_DIR/.mpv-launcher-build.lock" ]
rmdir "$OUTPUT_DIR/.mpv-launcher-build.lock"
check_unchanged

# On a case-sensitive filesystem, a distinct old bundle belongs to its owner.
# On a case-insensitive filesystem, rebuild its alias with the new spelling.
LEGACY_APP="$OUTPUT_DIR/MPV Launcher.app"
/bin/mv "$APP" "$LEGACY_APP"
if [ "$APP" -ef "$LEGACY_APP" ]; then
    run_build --output-dir "$OUTPUT_DIR" --no-register
    [ "$(find "$OUTPUT_DIR" -mindepth 1 -maxdepth 1 -name '*.app' -exec basename {} \;)" = 'mpv Launcher.app' ]
else
    run_build --output-dir "$OUTPUT_DIR" --no-register
    [ -d "$LEGACY_APP" ]
    cmp "$WORK_DIR/previous-executable" "$LEGACY_APP/Contents/MacOS/mpv Launcher"
fi
check_unchanged

# A build registers with macOS only when no other copy is installed. Point the
# copied script at a disposable install location and a recording stand-in.
INSTALLED="$WORK_DIR/Applications/mpv Launcher.app"
REGISTRATIONS="$WORK_DIR/registrations"
cat > "$WORK_DIR/bin/lsregister" <<REGISTER
#!/bin/bash
printf '%s\n' "\$*" >> "$REGISTRATIONS"
REGISTER
chmod +x "$WORK_DIR/bin/lsregister"
/usr/bin/sed -i '' \
    -e "s|^INSTALLED_APP=.*|INSTALLED_APP=\"$INSTALLED\"|" \
    -e "s|^LSREGISTER=.*|LSREGISTER=\"$WORK_DIR/bin/lsregister\"|" "$TEST_ROOT/build.sh"
grep -Fxq "INSTALLED_APP=\"$INSTALLED\"" "$TEST_ROOT/build.sh"
grep -Fxq "LSREGISTER=\"$WORK_DIR/bin/lsregister\"" "$TEST_ROOT/build.sh"

run_build --output-dir "$OUTPUT_DIR"
[ "$(cat "$REGISTRATIONS")" = "-f $(cd "$OUTPUT_DIR" && pwd -P)/mpv Launcher.app" ]
rm "$REGISTRATIONS"

mkdir -p "$INSTALLED"
run_build --output-dir "$OUTPUT_DIR"
[ ! -e "$REGISTRATIONS" ]
grep -q 'Not registering this build' "$WORK_DIR/run.log"
rmdir "$INSTALLED"

# Building straight into the install location still registers it.
run_build --output-dir "$WORK_DIR/Applications"
[ -s "$REGISTRATIONS" ]

echo 'Build parsing, source lists, rebuild, registration, and failure-preservation checks passed.'
