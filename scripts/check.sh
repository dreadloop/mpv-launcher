#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$ROOT"

plutil -lint Info.plist
bash -n build.sh package-release.sh scripts/check.sh scripts/generate-icon.sh \
    Tests/build-script-tests.sh Tests/package-release-tests.sh
for script in scripts/*.pl; do
    /usr/bin/perl -c "$script"
done
/usr/bin/perl scripts/check-build-sources.pl "$ROOT"
git diff --check

# One cooperative thread exposes any task that blocks Swift's shared pool,
# which a small CI runner would otherwise hit as a silent hang.
run_tests() { LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 swift test; }

# CI sets a limit so a hung suite reports where it is stuck instead of
# timing out silently: sample every test process, list children, then fail.
if [ -n "${MPV_LAUNCHER_TEST_WATCHDOG_SECONDS:-}" ]; then
    run_tests &
    test_pid=$!
    waited=0
    while kill -0 "$test_pid" 2>/dev/null; do
        if [ "$waited" -ge "$MPV_LAUNCHER_TEST_WATCHDOG_SECONDS" ]; then
            echo "Tests ran longer than ${MPV_LAUNCHER_TEST_WATCHDOG_SECONDS}s. Process stacks follow." >&2
            ps -axo pid,ppid,stat,etime,command | grep -E 'swiftpm-testing-helper|xctest|swift-test|FakeMPV|bin/mpv' | grep -v grep >&2 || true
            for pid in $(pgrep -f 'swiftpm-testing-helper|xctest' || true); do
                sample "$pid" 3 >&2 || true
            done
            pkill -f 'swiftpm-testing-helper|xctest|FakeMPV' || true
            kill "$test_pid" 2>/dev/null || true
            exit 1
        fi
        sleep 5
        waited=$((waited + 5))
    done
    wait "$test_pid"
else
    run_tests
fi
Tests/build-script-tests.sh

# Packaging replaces dist/v<version>. Use a copy so a routine check cannot
# overwrite a release you have already shared.
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mpv-launcher-check.XXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT
git ls-files -z --cached --others --exclude-standard |
    while IFS= read -r -d '' file; do
        if [ -e "$file" ]; then printf '%s\0' "$file"; fi
    done |
    COPYFILE_DISABLE=1 tar --null -T - -cf - |
    tar -xf - -C "$WORK_DIR"

cd "$WORK_DIR"
./package-release.sh
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
Tests/package-release-tests.sh "dist/v$VERSION/mpv-launcher-$VERSION-macos-arm64.zip"

echo "All checks passed."
