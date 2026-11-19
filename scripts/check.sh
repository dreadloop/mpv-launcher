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
LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 swift test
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
