# Development

This guide covers the working loop for changing MPV Launcher. Read
[Product behavior](PRODUCT_BEHAVIOR.md) before modifying launch, validation,
persistence, or lifecycle code, and use [Architecture](ARCHITECTURE.md) for the
component boundaries.

## Prerequisites

- An Apple Silicon Mac running macOS 12 or newer
- Xcode Command Line Tools for app compilation
- A current full Xcode installation for the `Testing` framework used by the
  test target
- mpv for end-to-end checks; version 0.40 or newer is required for
  `mpv://https://…` custom-scheme checks

Confirm the active developer directory and toolchain when builds behave
unexpectedly:

```sh
xcode-select -p
swift --version
```

If full Xcode is installed but not selected, select it according to your local
Xcode setup before testing.

## Repository layout

```text
.
├── MPVLauncherApp.swift       SwiftUI app entry
├── AppDelegate.swift          macOS lifecycle and external open events
├── ContentView.swift          UI and LauncherViewModel
├── MPVProcessManager.swift    validation, process launch, IPC, persistence
├── Info.plist                 bundle metadata and LaunchServices declarations
├── Package.swift              package and test targets
├── build.sh                   local .app bundle build
├── Tests/                     Swift Testing suites
├── docs/                      behavior, architecture, and development docs
└── AGENTS.md                  agent-specific repository rules
```

The repository intentionally has no Xcode project and no external package
dependencies.

## Build

Build the actual app bundle:

```sh
./build.sh
```

This command:

1. creates `MPV Launcher.app/Contents/MacOS` and `Contents/Resources`;
2. copies `Info.plist` and the canonical `AppIcon.icns`;
3. compiles the four production Swift sources with optimization, Swift 6, the
   active macOS SDK, and an `arm64-apple-macosx12.0` target; and
4. asks LaunchServices to refresh the local app registration.

The result is ignored by Git. The build does not sign, notarize, package, or
produce a universal binary.

Run it with:

```sh
open "MPV Launcher.app"
```

`swift build` can compile the package target, but it does not replace the bundle
build: it does not assemble the production `Info.plist`, icon, or LaunchServices
registration.

### Adding or removing source files

Production sources are listed independently in:

- `Package.swift` under `sources`; and
- `build.sh` in the `swiftc` invocation.

Update both lists in the same change. A successful package build alone does not
prove that the app-bundle build contains a new source.

## Automated tests

Run:

```sh
swift test
```

The tests use Apple's Swift Testing framework (`import Testing`), not XCTest.
The current suite covers explicit web-URL normalization, its integration with
target validation, and preservation of `mpv://` targets for mpv to interpret.
It also covers drop-provider behavior and the pure parsing, retention bounds,
and failure-detail composition used for mpv diagnostics. It does not re-test
mpv's own protocol implementation or a live IPC session.

If the tool reports `no such module 'Testing'`, the selected Command Line Tools
toolchain does not provide the framework used by this package. Use a current
full Xcode toolchain. Cache or sandbox warnings from an automation environment
are environment problems, not reasons to weaken the package or commit generated
cache directories.

Add focused automated coverage for every pure rule you touch. High-value gaps
include:

- target normalization and missing-path classification;
- URL scheme and host validation;
- `.webloc` resolution and size/change checks;
- mixed-batch decision behavior;
- legacy and current persistence formats;
- IPC event parsing and launch outcome transitions; and
- cancellation cleanup.

Keep tests deterministic: use temporary directories and synthetic data rather
than network media or the user's real mpv configuration.

### Deferred local test-toolchain setup

Full Xcode installation is intentionally deferred on the primary development
machine until macOS 27 leaves beta. The standalone Command Line Tools remain
enough to build the app bundle, but they are not enough to compile this
project's Swift Testing suites.

With the macOS 27 beta Command Line Tools and Swift 6.4, the default SwiftBuild
engine currently fails during initialization with the misleading diagnostic
`Unknown error parsing property list`. The package manifest, project
`Info.plist`, SDK settings, and SwiftBuild framework property lists have been
validated; using a fresh build directory produces the same error. Selecting the
deprecated native build system gets past that initialization failure, then
correctly reports `no such module 'Testing'`.

Do not respond by converting the suite to XCTest, adding a homegrown test
runner, or weakening the package. Until the deferred setup is complete:

- continue to run `./build.sh`, `plutil -lint Info.plist`,
  `git diff --check`, and the relevant manual regression checks;
- test planning, fixture design, and pure-logic boundaries may be prepared, but
  new Swift Testing coverage is not complete until it compiles and passes; and
- report `swift test` as unverified because the selected toolchain lacks the
  `Testing` module, rather than reporting a project test failure.

After macOS 27 is stable:

1. Install a current full Xcode release compatible with the installed macOS.
2. Select its developer directory with `xcode-select`.
3. Complete Xcode's first-launch setup and confirm `xcodebuild -version`.
4. Run `swift test` using the normal default build system.
5. Only after that succeeds, begin or validate the broader automated test
   expansion described above and remove this machine-specific deferral note.

## Manual smoke tests

The app coordinates LaunchServices, AppKit, Finder, a real child process, Unix
IPC, and mpv behavior. Until those boundaries have automated integration tests,
manual validation is required.

### Minimum check for every change

1. Run `swift test`.
2. Run `./build.sh`.
3. Launch the built app and open a known-good local video.
4. Confirm the loading screen stays visible until mpv accepts the file, then the
   launcher exits without closing mpv.
5. Open the app again and confirm **Reopen Last** works.
6. Start another launch and cancel while it is loading; confirm the pending mpv
   process is terminated and the launcher returns to idle.

### Targeted regression matrix

Use the rows related to the code you changed:

| Area | Check | Expected result |
| --- | --- | --- |
| File input | Pick one readable media file | One mpv process starts; launcher closes after acceptance |
| Batch input | Pick multiple valid files | Original order is preserved in one mpv playlist |
| Mixed batch | Submit one valid and one missing path | Prompt names the invalid item; **Open Remaining** launches only the valid item |
| All-invalid batch | Submit only missing paths | No mpv process starts; a failure is shown |
| Failed playlist item | Put an invalid media target before a valid one | mpv advances; the later load makes the handoff successful |
| Folder input | Pick a readable directory | Launcher passes the directory; mpv determines behavior |
| URL sheet | Enter `example.com/video` | Input becomes `https://example.com/video` |
| Explicit scheme | Enter an `rtsp://` or `http://` URL | Scheme is preserved |
| Custom URL scheme | With mpv 0.40+, run `open 'mpv://https://example.com/video'` using a known playable URL | The launcher passes the wrapper unchanged; mpv opens the nested URL |
| Clipboard | Use an empty clipboard value | **No URL on Clipboard** appears with no Retry button |
| Drag and drop | Drop several readable files | Provider order is preserved and the batch launches once |
| Plain-text URL drop | Drag a complete highlighted URL from a browser or text editor | The text is accepted without rewriting its scheme |
| Drop provider failure | Drop an item that cannot be read as a URL or plain text | Entire drop is rejected |
| `.webloc` | Open a valid internet shortcut | Resolved URL is sent and stored |
| Invalid `.webloc` | Open malformed or oversized shortcut data | A specific shortcut failure is shown; mpv does not start |
| Audio-only | Open a known audio file with no mpv window | Launcher exits shortly after `file-loaded` |
| Suppressed window | Use `force-window=no` | Successful load still completes |
| Load failure | Open an existing but unplayable file | Launcher remains, reports that mpv could not load it, and shows a bounded selectable diagnostic tail when mpv emitted warnings or errors |
| Network extractor failure | Open a URL that produces a known yt-dlp error | Failure details include mpv's relevant warning or error without saving it |
| Diagnostic success cleanup | Open a valid item after mpv emits an unrelated startup warning | Successful handoff is unchanged; launcher exits and leaves mpv running |
| Reopen privacy | Launch a URL, inspect Reopen, then clear it | Reopen repeats the resolved batch; trash disables it |
| Config directory | Test with `~/.config/mpv` present | Finder opens it |
| Missing config | Test without that directory in an isolated account | App asks before creation |
| Finder integration | Use **Open With** on a media file | Existing/new launcher window handles the file |
| App shutdown | Close the launcher while a target is pending | Pending child is terminated and IPC temp files are removed |

Do not alter or remove a user's real mpv configuration merely to run a test.
Use a temporary account/configuration or an explicit mpv test setup for
configuration-dependent cases.

## Validation commands

Before handing off a change:

```sh
swift test
./build.sh
plutil -lint Info.plist
git diff --check
git status --short
```

Also review the diff for:

- accidental edits to generated `.app` or `.build` content;
- production source-list drift between `Package.swift` and `build.sh`;
- changed user-visible behavior without corresponding documentation;
- new pure logic without tests; and
- stale bundle versions or deployment claims.

## Common change paths

### Adding a UI control

Keep presentation in `ContentView`, put behavior and state in
`LauncherViewModel`, and reuse the existing validation/launch pipeline. Add a
keyboard shortcut, accessibility label, and help text when appropriate. Check
the fixed 340×338 window at macOS 12-compatible APIs and in both light and dark
appearance.

### Changing input or validation

Update `MPVProcessManager` and add unit tests. Preserve the separation between
general normalization and explicit web normalization. Recheck file URLs,
tilde paths, missing paths, `.webloc`, non-HTTP schemes, and mixed batches.
Update `PRODUCT_BEHAVIOR.md` if any ordered rule changes.

### Changing launch or IPC behavior

Read the full `MPVLaunchSession` before editing. Test success, all-failed,
partial-failure, audio-only, early exit, five-second IPC timeout, cancel, and
cleanup. Preserve the one-terminal-transition rule and the ability to unblock a
socket read.

### Changing bundle integration

Keep `Info.plist`, `Package.swift`'s macOS minimum, and `build.sh`'s compiler
target consistent. Rebuild and test Finder/LaunchServices behavior. For
`mpv://`, preserve the wrapper through the launcher and test it with mpv 0.40 or
newer, which owns the safe-network translation.

## Release hygiene

There is no automated release pipeline. For a distributable release, the
current local build process would need explicit work for:

- versioning `CFBundleShortVersionString` and `CFBundleVersion`;
- a stable reverse-DNS bundle identifier owned by the publisher;
- Developer ID signing;
- hardened runtime and entitlements review;
- notarization and stapling;
- universal or architecture-specific packaging; and
- installation and upgrade testing on a clean supported macOS system.

Do not describe a local `build.sh` output as Developer ID-signed, notarized, or
production-ready.

## Documentation maintenance

Documentation changes are part of the definition of done:

- Update `README.md` for setup, user workflow, requirements, privacy, or
  troubleshooting changes.
- Update `PRODUCT_BEHAVIOR.md` for observable behavior and edge cases.
- Update `ARCHITECTURE.md` for ownership, data flow, lifecycle, persistence,
  security, or concurrency changes.
- Update this guide for commands, tooling, source layout, or validation changes.
- Update `AGENTS.md` only for durable repository-wide instructions and
  invariants, not temporary task notes.

Prefer precise present-tense statements backed by code or a passing check.
Record limitations honestly instead of documenting intended behavior as if it
already exists.
