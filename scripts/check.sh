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

# Packaging replaces dist/v<version>. Use a copy so a routine check cannot
# overwrite a release you have already shared.
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mpv-launcher-check.XXXXXX")
stage_pids=()
test_pid=""
cleanup() {
    local result=$?
    trap - EXIT
    trap '' INT TERM
    # Each stage leads its own process group, so this also stops its compilers.
    for pid in $test_pid ${stage_pids[@]+"${stage_pids[@]}"}; do
        kill -TERM -- "-$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
    rm -rf "$WORK_DIR"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

package_and_verify() {
    mkdir "$WORK_DIR/source"
    git ls-files -z --cached --others --exclude-standard |
        while IFS= read -r -d '' file; do
            if [ -e "$file" ]; then printf '%s\0' "$file"; fi
        done |
        COPYFILE_DISABLE=1 tar --null -T - -cf - |
        tar -xf - -C "$WORK_DIR/source"
    cd "$WORK_DIR/source"
    ./package-release.sh
    local version
    version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
    Tests/package-release-tests.sh "dist/v$version/mpv-launcher-$version-macos-arm64.zip"
}

# One cooperative thread exposes any task that blocks Swift's shared pool,
# which a small CI runner would otherwise hit as a silent hang.
run_tests() { LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 swift test; }

# CI sets a limit so a hung suite reports where it is stuck instead of
# timing out silently: sample every test process, list children, then fail.
run_tests_with_watchdog() {
    set -m
    run_tests < /dev/null &
    set +m
    test_pid=$!
    local waited=0 result=0
    while kill -0 "$test_pid" 2>/dev/null; do
        if [ "$waited" -ge "$MPV_LAUNCHER_TEST_WATCHDOG_SECONDS" ]; then
            echo "Tests ran longer than ${MPV_LAUNCHER_TEST_WATCHDOG_SECONDS}s. Process stacks follow." >&2
            ps -axo pid,ppid,stat,etime,command | grep -E 'swiftpm-testing-helper|xctest|swift-test|FakeMPV|bin/mpv' | grep -v grep >&2 || true
            for pid in $(pgrep -f 'swiftpm-testing-helper|xctest' || true); do
                sample "$pid" 3 >&2 || true
            done
            pkill -f 'swiftpm-testing-helper|xctest|FakeMPV' || true
            kill -TERM -- "-$test_pid" 2>/dev/null || true
            test_pid=""
            return 1
        fi
        sleep 5
        waited=$((waited + 5))
    done
    wait "$test_pid" || result=$?
    test_pid=""
    return "$result"
}

# The stages share no files, so they run together. The tests print as they go;
# the other stages print once they end.
start_stage() {
    # Bash can print a harmless "child setpgid" warning here. Both it and the
    # child set the group, and the second attempt can fail.
    set -m
    ( set -euo pipefail; "$2" ) > "$WORK_DIR/$1.log" 2>&1 < /dev/null &
    set +m
    stage_pids+=("$!")
}
failed=0
finish_stage() {
    local result=0
    wait "$2" || result=$?
    echo "== $1"
    cat "$WORK_DIR/$1.log"
    if [ "$result" -ne 0 ]; then
        echo "$1 failed with exit code $result." >&2
        failed=1
    fi
}

# The CI runner has few cores and the tests have deadlines, so with the CI limit
# set the tests run alone.
tests_result=0
if [ -n "${MPV_LAUNCHER_TEST_WATCHDOG_SECONDS:-}" ]; then
    run_tests_with_watchdog || tests_result=$?
fi
start_stage build-script-tests Tests/build-script-tests.sh
start_stage packaging package_and_verify
if [ -z "${MPV_LAUNCHER_TEST_WATCHDOG_SECONDS:-}" ]; then
    run_tests || tests_result=$?
fi
finish_stage build-script-tests "${stage_pids[0]}"
finish_stage packaging "${stage_pids[1]}"
stage_pids=()
if [ "$tests_result" -ne 0 ]; then
    echo "Swift tests failed with exit code $tests_result." >&2
    failed=1
fi
if [ "$failed" -ne 0 ]; then exit 1; fi

echo "All checks passed."
