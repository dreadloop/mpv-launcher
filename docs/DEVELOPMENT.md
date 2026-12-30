# Development

This guide covers the working loop for changing mpv Launcher. The
[documentation map](../AGENTS.md#start-here) lists the sections to read for each
kind of change.

## Prerequisites

- An Apple Silicon Mac running macOS 14 or newer
- Xcode Command Line Tools with a Swift 6 compiler for app compilation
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
├── MPVLauncherApp.swift       AppKit application entry
├── AppDelegate.swift          macOS lifecycle and external open events
├── ContentView.swift          root view and main pages
├── LauncherViewModel.swift    launch state and input coordination
├── RecentLaunchViews.swift    Recently Opened list and rows
├── MPVProcessManager.swift    validation, mpv discovery, launch setup
├── MPVLaunchSession.swift     child process, IPC read loop, launch outcome, cleanup
├── MPVControlChannel.swift    control connection and wake pipe
├── MPVChildIdentity.swift     identity-safe child signaling
├── BlockingWork.swift         blocking calls outside the cooperative pool
├── MPVIPCMessages.swift       IPC requests and event parsing
├── MPVLaunchPersistence.swift Recently Opened storage
├── MPVChildProcess.swift      posix_spawn child start and reaping
├── MPVRecentDocuments.swift   Dock recent documents and private URL links
├── MPVRecentPresentation.swift recent labels and target actions
├── MPVRecentTitle.swift       bounded title evidence and local movie/episode labels
├── MPVReleaseName.swift       release-filename grammar shared with TitleOracle
├── MPVPlayerBundle.swift      separate player application identity
├── MPVStartupOutputCapture.swift bounded in-memory startup capture
├── Info.plist                 bundle metadata and LaunchServices declarations
├── LICENSE                    MIT license included in every built app
├── Package.swift              package and test targets
├── build.sh                   local .app bundle build
├── package-release.sh         verified app ZIP and checksums
├── scripts/                   icon generator, source-list and ZIP metadata verifiers
├── Tests/                     Swift Testing suites and build/packaging regressions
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

1. checks that production sources match `Package.swift` and `build.sh`, then
   creates a fresh temporary bundle in the output directory;
2. copies `Info.plist`, the checked-in `Assets.car` and `AppIcon.icns`, and
   `LICENSE` into the bundle;
3. compiles the production Swift sources with whole-module optimization, Swift 6, the
   active macOS SDK, and an `arm64-apple-macosx14.0` target;
4. replaces the previous recognized bundle only after compilation succeeds; and
5. asks LaunchServices to refresh the local app registration, unless another copy is
   installed in `/Applications`, so your files keep opening with the installed app.

The result is ignored by Git and has only the linker's ad hoc signature. The
build does not apply a Developer ID signature, notarize, package, or produce a
universal binary.

Run it with:

```sh
open "mpv Launcher.app"
```

`swift build` can compile the package target, but it does not replace the bundle
build: it does not assemble the production `Info.plist`, icon, or LaunchServices
registration.

For a staging build, use `./build.sh --output-dir DIR --no-register`. The output
directory contains `mpv Launcher.app`; `--no-register` skips LaunchServices
registration. The default command retains the repository-root bundle and local
registration behavior. Compilation or publication failure preserves the previous
app. Existing destinations with unexpected contents, types, symlinks, or bundle
identity are refused without replacement. Fresh staging removes stale signature
files and legacy executable capitalization. An output-directory lock prevents
competing builds. If a run is forcibly stopped, confirm no build remains active
before removing `.mpv-launcher-build.lock`. If restoration fails, the command
prints the retained previous app's recovery path.

### App icon

`AppIcon.icon` is the editable Icon Composer source for the Violet to Plum
icon. Its two SVG foreground layers contain the satin silver portal and the
violet-to-plum play triangle on 1024-pixel canvases. The graphite background is
defined separately in `icon.json`. Do not add a rounded tile, outer mask, or
background shadow to the foreground artwork. macOS supplies the final shape
and edge treatment. The foreground glass effects are disabled to preserve the
satin finish. Mono variants use contrasting silver and white fills.

After editing the source in Icon Composer or changing the SVG artwork,
regenerate the packaged resources using full Xcode with Icon Composer:

```sh
scripts/generate-icon.sh
./build.sh
```

Apple's asset compiler generates `Assets.car` with the native icon stack and
appearance variants, plus raster fallback images for the macOS 14 deployment
target. `AppIcon.icns` contains all standalone sizes through 1024 pixels.
`CFBundleIconName` selects the native catalog; `CFBundleIconFile` names the
fallback. Keep both resources and plist keys together. The generator also
exports `icon.png` as a reference preview. This PNG is not the source artwork.
Normal builds copy the checked-in compiled resources and need no asset
compiler. The editable source, reference PNG, and generator are not packaged.

After regeneration, check default, dark, tinted, and clear previews, inspect
16-, 32-, and 64-pixel sizes, then inspect the rebuilt app in Finder and the
Dock. Inspect the system-rendered icon, not only the standalone PNG or ICNS.
The artwork must fill a single system container without a nested tile.

### Adding or removing source files

Production sources are listed independently in:

- `Package.swift` under `sources`; and
- `build.sh` in the `swiftc` invocation.

Update both lists in the same change. A successful package build alone does not
prove that the app-bundle build contains a new source. The bundle build runs
`scripts/check-build-sources.pl` and rejects disagreement between both lists and
root production Swift files. Run the checker directly with
`perl scripts/check-build-sources.pl "$PWD"`.

Build-script regressions use disposable directories and compiler/SDK stubs:

```sh
Tests/build-script-tests.sh
```

They exercise option parsing, source drift, occupied destinations, fresh assembly,
locks, and preservation/rollback on failure. They do not compile or launch Swift;
run the real build separately.

## Automated tests

Run:

```sh
swift test
```

The tests use Apple's Swift Testing framework (`import Testing`), not XCTest.
The suite covers target and explicit web-URL normalization, broader file and URL
validation, `.webloc` parsing and bounds, mixed-batch view-model decisions,
recent-launch persistence, launch-outcome transitions,
drop-provider behavior, IPC event parsing, and diagnostic retention.

A test-only `FakeMPV` executable also exercises the real `posix_spawn` and
inherited-connection boundary. It verifies the inherited descriptors and reset
signal state, that the connection stays open after handoff and receives the
detach requests, the argument separator and target order, successful no-window handoff, all-failed
diagnostics, later playlist acceptance and complete-batch persistence (including
an immediate nonzero exit), a deadline for a child that never answers,
pre-connection startup-output capture with its size bound,
rejection of oversized IPC framing, stubborn-child cancellation, immediate-exit
IPC draining, a deadline after an early close, and child termination. Regression cases cover terminal errors followed by load/fallback,
stale drop callbacks, retry history modes, optional source-field decoding,
conservative movie/episode parsing, source redaction and playlist ownership,
optional observer errors, and large unrelated metadata. Output-flooding cases
cover successful handoff without SIGPIPE, blocking, or a disk log. The suite
checks delayed loading status updates, stale progress callbacks, and progress
reports across the IPC connection and file load. It
also checks `start-file` progress and ignores later playlist loads after the
first accepted item. The `monitoringRecovery` case covers a connection that
closes while mpv keeps running, which is not practical to trigger manually.
The suite does not infer a percentage or time estimate from those
events. Manager-level tests cover empty input and process-start failure
without invoking the user's mpv installation. The suite uses synthetic events
and temporary files; it does not read the user's mpv configuration, launch real
media, or access the network.

Player-bundle tests cover deterministic metadata fingerprints, executable
validation, modified contents, private storage, concurrent publication, and
stable Homebrew links. Environment tests verify that only the parent identity
hints are removed and empty inherited `PATH` components cannot add implicit
working-directory helper lookup. Manager tests must pass a temporary-only `playerBundleRoots`
list whenever injecting an executable, including failure fixtures; never write
test bundles to the real Application Support folder. Manager fixtures use the
raw FakeMPV path and assert the actual session executable is the managed bundle
path.
A nonexistent-interpreter fixture exercises a spawn failure independently of
executable pre-validation.

If the tool reports `no such module 'Testing'`, the selected Command Line Tools
toolchain does not provide the framework used by this package. Use a current
full Xcode toolchain. Cache or sandbox warnings from an automation environment
are environment problems, not reasons to weaken the package or commit generated
cache directories.

Keep tests deterministic: use temporary directories and synthetic data rather
than network media or the user's real mpv configuration. Prefer testing
documented behavior and security/lifecycle invariants over private
implementation details or a numeric coverage target.

### Optional real mpv smoke tests

FakeMPV cannot prove mpv's event order. To check the launch session against the
installed player without using your configuration or media, run:

```sh
MPV_LAUNCHER_REAL_MPV_TESTS=1 swift test --filter RealMPVSmokeTests
```

The tests use a temporary `MPV_HOME`, null audio and video output, and generated
input. They are skipped by default so the normal suite stays deterministic.

### Local Xcode selection

If `xcode-select` points to standalone Command Line Tools, select a full Xcode
installation for Swift Testing. Alternatively, set `DEVELOPER_DIR` for that
command, using the actual installed application path. For example:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

An installation with another name needs its corresponding developer path.
When full Xcode is selected globally, use the normal `swift test` command.

## Manual smoke tests

The automated suite covers the child-process and Unix-IPC boundary with a
synthetic helper. Manual validation remains necessary for the real mpv binary,
media playback, AppKit presentation, Finder, LaunchServices, and system window
detection.

### Minimum check for every change

1. Run `swift test`.
2. Run `./build.sh`.
3. Launch a scratch copy of the built app with its own bundle identifier and a
   private `MPV_HOME`, as in the [capture notes](images/CAPTURE.md#app), and open
   a known-good disposable video.
4. Confirm the loading screen stays visible until mpv accepts the file, then the
   launcher exits without closing mpv.
5. Open the app again and confirm that clicking a launcher row and **Reopen Most
   Recent** work.
6. Start another launch and cancel while it is loading; confirm the pending mpv
   process is terminated and the launcher returns to idle.

### Targeted regression matrix

Use the rows related to the code you changed:

| Area | Check | Expected result |
| --- | --- | --- |
| UI copy | Inspect the menus, launcher, URL sheet, picker, context menus, alerts, failures, help text, and accessibility labels | Copy follows the [UI copy conventions](PRODUCT_BEHAVIOR.md#ui-copy-conventions); player references use "mpv"; controls and menus use matching labels and ellipses |
| Appearance | Inspect every page, the URL sheet, and alerts in light and dark appearance, with and without Increase Contrast | Purple is the only accent and follows the [visual conventions](PRODUCT_BEHAVIOR.md#visual-conventions); purple text stays readable in dark mode; tiles show a pressed state; footer buttons are rounded rectangles; with zero, two, and four recent rows the launcher panel ends at the same place and the drop overlay has equal insets |
| Keyboard focus | With macOS keyboard navigation on, Tab through the launcher tiles, **Clear History…**, recent rows and their remove controls, and the failure copy button | No control shows a focus ring when the window opens; after the first Tab, each control shows a visible ring; Space activates it; on the launcher, Escape clears the ring and the next Tab enters the controls again; clicking empty space, including inside the recent panel, or the title bar clears the ring; the window still drags by its title bar |
| Standard menus | Use ⌘W, ⌘M, ⌘H, ⌥⌘H, **Show All**, and **Window → Bring All to Front** | Standard AppKit behavior; ⌘W closes the window and quits the app |
| File input | Pick one readable media file | One mpv process starts; launcher closes after acceptance |
| Screenshot location | With no `screenshot-dir` or pseudo-GUI mode in a disposable mpv configuration, open the app from Finder, launch a video, and press `s` | The screenshot saves in the home folder |
| Batch input | Pick multiple valid files | Original order is preserved in one mpv playlist |
| Mixed batch | Submit one valid and one missing path | Prompt names the invalid item; **Open Remaining** launches only the valid item |
| All-invalid batch | Submit only missing paths | No mpv process starts; a failure is shown |
| Failed playlist item | Put an invalid media target before a valid one | mpv advances; the later load makes the handoff successful |
| Loading status | Hold a drop, validation, or media load longer than 300 ms for a local file, a URL, a `.webloc`, and a batch | The single status line names the current stage; the card shows the file icon and folder, the globe and redacted label, the resolved URL, or "and N more items"; Cancel stays in the footer |
| Folder input | Pick a readable directory | Launcher passes the directory; mpv determines behavior |
| URL sheet | Enter `example.com/video` | Input becomes `https://example.com/video` |
| URL with port | Enter `example.com:8443/video` or `localhost:8080/video` | Input gains `https://`; explicit schemes such as `rtsp://localhost:554/live` remain unchanged |
| Explicit scheme | Enter an `rtsp://` or `http://` URL | Scheme is preserved |
| Custom URL scheme | With mpv 0.40+, run `open 'mpv://https://example.com/video'` using a known playable URL | The launcher passes the wrapper unchanged; mpv opens the nested URL |
| Dock web-link drop | Drag a link from a browser address bar onto the launcher's Dock icon (rebuild + restart the Dock after changing scheme claims) | The icon accepts the drop; the URL is validated, played, and stored after acceptance |
| Clipboard | Use an empty clipboard value while a launch is pending | The pending child is canceled; **No URL on clipboard** appears with no Retry button |
| Cross-screen URL input | Use Open URL from the launcher, loading, and failure; cancel the sheet | The sheet opens immediately; Cancel preserves the underlying page or launch |
| Delayed drop | Begin a slow drop, then cancel or submit newer input | The stale callback cannot launch anything or replace the current screen |
| URL field focus | Open the sheet, type without clicking the field, paste, then use Return or Escape | Initial focus and Paste return to the field; Return submits and Escape cancels |
| URL input replacement | Use Open URL, submit an invalid target, then use Back; repeat with a canceled launch | Returns to the launcher |
| File URL authority | Submit mixed-case local/localhost file URLs and a nonlocal-host file URL, including shortcut values | Local files resolve; nonlocal authority is rejected rather than dropped |
| Text editing | In the URL sheet field, use ⌘A, ⌘C, ⌘X, ⌘V, ⌘Z, ⇧⌘Z | Standard editing behavior applies; File-menu shortcuts and sheet Esc cancel still work |
| Drag and drop | Drop several readable files onto the tiles, the recent rows, and the empty-history area | Every part of the launcher shows the drop overlay; provider order is preserved and the batch launches once |
| Drop overlay | Drag over the launcher, then leave without dropping | The overlay appears while targeted and disappears when the pointer leaves |
| Plain-text URL drop | Drag a complete highlighted URL from a browser or text editor | The text is accepted without rewriting its scheme |
| Drop provider failure | Drop an item that cannot be read as a URL or plain text | Entire drop is rejected |
| `.webloc` | Open a valid internet shortcut | Resolved URL is sent and stored |
| Invalid `.webloc` | Open malformed or oversized shortcut data, or a shortcut to an `smb://` URL | A specific shortcut failure is shown; mpv does not start |
| Protected-folder access | Open disposable media in Documents/Desktop with existing permissions; do not reset TCC | Record playback and any prompt attribution; an already-authorized account does not test fresh-install prompts |
| Audio-only | Open a known audio file with no mpv window | Launcher exits shortly after `file-loaded` |
| Suppressed window | Use `force-window=no` | Successful load still completes |
| Load failure | Open an existing but unplayable file | Launcher remains, reports that mpv could not load it, and shows a bounded selectable diagnostic tail when mpv emitted warnings or errors |
| Failure details copy | On failures with one-line and long details, click the copy button and paste elsewhere | The box fits short details and scrolls long ones; the button shows a checkmark briefly and the clipboard holds the full details |
| Startup output | Use a disposable exec fixture to add an unknown command-line option to real mpv before the session arguments | Failure details include the option error under “mpv startup output:”; nothing is stored |
| Network extractor failure | Open a URL that produces a known yt-dlp error | Failure details include mpv's relevant warning or error without saving it |
| Diagnostic success cleanup | Open a valid item after mpv emits an unrelated startup warning | Successful handoff is unchanged; launcher exits and leaves mpv running |
| Reopen most recent | Accept a multi-item launch, accept an older launch, then use ⌘R and **File → Reopen Most Recent** | The complete newest batch reopens in order and remains at the top without a duplicate |
| Launcher recent rows | Accept five or more launches, scroll the launcher list, drop a file on it, use the arrow keys, Return, Backspace, and Escape, including after the URL sheet and a failed launch, then click, hover-remove, and right-click rows | Every batch is reachable, newest first, and part of the fifth row shows before scrolling; the drop opens; no row starts selected, and Return and Backspace do nothing until an arrow key selects one; the selection stays in view; Tab still reaches the controls with keyboard navigation on; clicking empty space or the title bar clears the selection; clicking reopens; × removes only that batch; the context menu leaves the launcher open |
| History row layout | Inspect long titles and subtitles, local, network, and batch rows, then focus/hover the remove control in light and dark appearance | Episode titles keep their code visible, other titles and subtitles truncate in the middle; glyphs match the row kind; local rows show their folder and batches their item count; rows with and without subtitles are the same height and four rows fill the launcher panel; the remove control has a descriptive accessibility label |
| History labels | Use isolated history with local filenames, embedded titles, folders/playlists, movie releases, episode titles, long names, and network URLs; restart and hover over rows | Each row shows the fullest safe label, long episode titles keep their code visible, other long titles shorten in the middle, and hover text gives the complete label and submitted filename; **File** has no label menu |
| Loading accessibility | Inspect the loading spinner through accessibility while a slow target is pending | The spinner has an Opening label and the current status as its value; check announcements separately with VoiceOver |
| Recent removal | Hover or keyboard-focus a recent row, remove it, then use **Clear History…**, cancel, and repeat with **Clear History** | The × removes only that batch; Cancel keeps history; confirming shows the empty-history hint and removes **Clear History…** |
| Recent context menus | Right-click and Control-click single-target and mixed-batch rows, including a row other than the keyboard selection | The menu acts on the clicked row; batches have numbered target submenus in submitted order; dismissing the menu does not launch media |
| Recent URL copy | Copy a URL with credentials, query, fragment, percent encoding, and an `mpv://` wrapper | The clipboard contains the exact stored URL; row and menu labels remain redacted; history is unchanged |
| Recent Finder reveal | Reveal a file, a folder, a valid symlink, and a broken symlink; then try a missing item | Finder selects the requested entry in its containing folder; missing items produce a dismissible error and remain in history |
| Unsupported stored paths | Inspect a synthetic history entry with `watch?token=secret`, `./movie.mkv`, or `~/Movies/movie.mkv` | There is no copy or reveal action; labels do not expose a private query or fragment |
| Row tooltips | Hover over a row until its tooltip appears, then scroll with a trackpad and with a mouse wheel | The tooltip closes, then the row now under the pointer shows its own |
| Minimized window | Minimize the launcher, then use ⇧⌘O; minimize it again and use ⌘U with an empty clipboard; minimize it while a launch that will fail is loading | The window returns each time and shows the URL sheet or the error |
| Recent error replacement | Show a recent-action error, then use the File menu to open the picker or URL sheet, or use the app menu to open the config folder | The recent error clears before the other interaction; Cancel does not restore that error |
| Delayed recent reveal | Start a reveal on an unavailable or slow volume, then submit new input or remove the batch | A stale result does not open Finder or display an error; launcher input remains responsive |
| Context menu removal and opening | Remove a batch using its menu, navigate with arrow keys, and use the menu to reopen an older batch | Removal retains the existing selection/focus behavior; Open in mpv moves the entire batch to the top only after success |
| History retry | Reopen an older entry, fail, then retry successfully | Failure preserves history; successful Retry moves the accepted batch to the top and preserves its stored title |
| Recent title retention | Reopen an older batch with rich title sources while mpv reports only an episode code | Successful reopening promotes the batch and retains its captured sources |
| Partial history reopen | Reopen a batch with a missing item, then choose Open Remaining; repeat with 25 stored batches | Only the accepted remainder is promoted or recorded after success; original entries keep their data until normal oldest-entry eviction |
| Recent titles | Open an episode release filename, a bare episode tag with a descriptive filename, explicit show/season/episode tags, and movie release filenames with and without a year; then inspect history | Episode entries use `Show - S01E02`, followed by the episode name when the filename has one, when supported by evidence; movie filenames show readable title/year labels; URL/path fallbacks stay redacted and handoff does not wait without a pending identity record |
| Script-formatted episode titles | Open a video that reports `Show - S01E02 - Pilot`, then one with an episode range; inspect history without relying on complete TV tags | History keeps the episode name and the code or range, and does not wait for a script's later `media-title` updates |
| Expanded filename rules | Open files with bracketed episode markers, `S.W.A.T.` initials, and movie edition/language labels in a bracketed technical suffix | Brackets do not enter the show name; initials retain their dots; confirmed movie suffix labels are omitted; descriptive title words survive |
| Ambiguous episode and movie evidence | Inspect malformed ranges, multiple episode markers, conflicting partial TV tags, yearless edition words, unknown movie suffixes, and out-of-range years | Safe original episode labels survive; conflicting tags do not supply a show; uncertain movie words and numbers stay in the title |
| Movie ambiguity | Open movies with descriptive metadata, numeric titles such as `1917` or `Class of 1984`, and unknown suffix words | Good metadata and numeric title words survive; unknown suffixes are preserved |
| Movie title precedence | Inspect a stored UHD BluRay remux record whose media title contains release details and whose embedded title is clean; also open a matching local fixture with HDR10P and HYBRID tags | History uses the embedded title, or the cleaned filename when no embedded title exists; reading existing records preserves the stored data |
| Embedded release metadata | Open a movie whose embedded title is a spaced release name, then one whose embedded title is `Movies in 4K` | A release name matching the filename becomes a clean movie label; descriptive metadata retains its technical words |
| History privacy purge | Seed obsolete single-launch keys in an isolated defaults domain along with current history, then clear history | Current history and obsolete private targets are removed; unrelated preferences remain |
| Media identity record | With a disposable mpv config whose script publishes `user-data/media-identity`, open an episode and a movie; then make the script hold `pending` true, and finally run with a stock config | Rows show `full`, including `?` in an episode name; a pending lookup delays the launcher's exit by at most about one second and Cancel during it stops mpv; the stock config uses the local labels with no extra delay |
| Display metadata | Open a file with explicit show/season/episode tags and unrelated tags whose combined metadata map exceeds 1 MiB | Scalar display tags supply the label; the unrelated map cannot trigger the IPC frame limit |
| Title lifecycle | Launch a failed entry followed by an episode, then a playlist that advances immediately after its first accepted item | Failed/next entries cannot supply the accepted item's title evidence; complete targets still persist |
| Removed history metadata | Inspect a current-format batch with only an old `title` field, then one with `titleSources` | The old field is ignored; sources still supply labels; targets and order remain intact; new records omit `title` |
| Recent privacy | Launch a URL containing sensitive components and inspect **Recently Opened** | The stored URL reopens exactly; its label omits credentials, query, and fragment |
| Dock recent documents | With the launcher pinned, open a local file and a URL, quit, then right-click the Dock icon and choose each item; start the launcher by choosing an entry after its history changed, remove a **Recently Opened** row, then use **Clear History** | Both are listed with clean names while the app isn't running; choosing either opens it in mpv; startup refreshes stale links, and removal and clearing update the menu and link folder, which stays private and absent from Spotlight |
| Config directory | Test with `~/.config/mpv` present | Finder opens it |
| Missing config | Test without that directory in an isolated account | App asks before creation |
| Finder integration | Use **Open With** on a media file | Existing/new launcher window handles the file |
| Bundle recovery | With isolated storage/history, damage a slot, then separately block the primary root | Verified recovery and secondary bundles retain mpv identity and Finder location; reuse adds no further slots; failed recovery preserves history |
| Player identity | Open a video through the built launcher, then inspect mpv's Dock name and **Options → Show in Finder** | mpv is named **mpv**; Finder reveals the managed `mpv.app`, whose executable links to the discovered mpv; launcher exits and player remains alive |
| `.webloc` via Finder | Right-click an internet shortcut and choose **Open With → mpv Launcher** (the app must be in `/Applications`, or freshly rebuilt with no copy installed there) | The app is listed; opening it resolves the URL, sends it to mpv, and stores the resolved value |
| `.webloc` via Dock | Drag a `.webloc` file onto the launcher's Dock icon | Same resolution and storage as the window drop |
| `.webloc` default unchanged | Double-click a `.webloc` in Finder | It still opens in the default browser; the launcher never takes over the default handler |
| App shutdown | Close the launcher while a target is pending | Pending child is terminated |
| Configured IPC socket | With `input-ipc-server` set in a disposable mpv configuration, launch a video and connect to that socket | The socket exists and answers while mpv plays |

Do not alter or remove a user's real mpv configuration merely to run a test.
Use a temporary account/configuration or an explicit mpv test setup for
configuration-dependent cases. For native recovery and history checks, isolate
both managed storage and preferences (for example, in a disposable app with a
separate bundle identifier) and use a private `MPV_HOME`. Compare normal launcher
preferences before and after testing; remove only test-owned artifacts.

Unit tests cannot establish Dock/Finder identity. Check the running player's
bundle ID and bundle path with `lsappinfo`, then exercise **Show in Finder**.
Neither identity checks nor existing privacy permissions establish fresh-install
permission behavior or compatibility with untested macOS versions.

## Validation commands

Before handing off a change, run the complete local check:

```sh
scripts/check.sh
git status --short
```

It takes about a minute. It checks metadata and script syntax, compares the
source lists, runs `swift test` with Swift's cooperative pool limited to one
thread, so a task that blocks it hangs here as it would on a small CI runner,
runs both shell regression suites, and builds and
verifies a release package in a temporary copy, so it leaves `dist/` alone. The
tests, the build-script suite, and packaging run at the same time; the last two
print their output when the tests end, and every failing stage is reported. It
does not update `mpv Launcher.app` or register anything with LaunchServices. Run
`./build.sh` when you want to test the local app.

Also review the diff for:

- accidental edits to generated `.app` or `.build` content;
- production source-list drift between `Package.swift` and `build.sh`;
- changed user-visible behavior without corresponding documentation;
- new pure logic without tests; and
- stale bundle versions or deployment claims.

## GitHub checks

[CI](../.github/workflows/ci.yml) runs for each pull request, for each `v*`
version tag, and on manual runs from GitHub's Actions tab (`gh workflow run CI`).
[Nightly](../.github/workflows/nightly.yml) runs it for `main` once a night if
the latest commit has not been tested. Pushes to `main` do not start it, so run
the checks locally too.

If the tests
run longer than five minutes there, `scripts/check.sh` prints a stack sample of
each test process and the remaining child processes, then fails, so a hang
reports where it is stuck. The tests run before the other stages there, because
they have deadlines and the runner has few cores. CI uses an
Apple Silicon `macos-15` runner with full Xcode 16.4 and the checked-in icon
resources.

The workflow runs `scripts/check.sh`, then confirms that generated files leave
the tracked source unchanged. The packaging script owns the release checks.

CI has read-only repository access and does not publish downloads or releases.
Its automated checks do not replace the manual smoke checks or the privacy
review before sharing source or downloads. When changing the runner or Xcode
version, confirm that Swift Testing and the macOS 14 build target still work.

## Common change paths

### Adding a UI control

Keep presentation in the SwiftUI views, put behavior and state in
`LauncherViewModel`, and reuse the existing validation/launch pipeline. Add a
keyboard shortcut, accessibility label, and help text when appropriate. Check
the fixed 340×358 window at macOS 14-compatible APIs and in both light and dark
appearance.

### Changing input or validation

Update `MPVProcessManager` and add unit tests. Preserve the separation between
general normalization and explicit web normalization. Recheck file URLs,
tilde paths, missing paths, `.webloc`, non-HTTP schemes, and mixed batches.
Update `PRODUCT_BEHAVIOR.md` if any ordered rule changes.

### Changing launch or IPC behavior

Read the full `MPVLaunchSession` before editing. Test success, all-failed,
partial-failure, audio-only, early exit, five-second IPC timeout, cancel, and
the connection after handoff. Preserve the one-terminal-transition rule, the
ability to wake the reader, and the launcher's copy of the connection on mpv's
standard input.

### Changing bundle integration

Keep `Info.plist`, `Package.swift`'s macOS minimum, and `build.sh`'s compiler
target consistent. Rebuild and test Finder/LaunchServices behavior. The
`http`/`https` scheme claims are what let the Dock accept browser-link drops;
removing them silently breaks that entry point. For `mpv://`, preserve the
wrapper through the launcher and test it with mpv 0.40 or newer, which owns
the safe-network translation.

## Release packaging and checks

Run from the repository root:

```sh
./package-release.sh
```

`Info.plist` is the version authority. Set `CFBundleShortVersionString` for the
release version and increment `CFBundleVersion` for a new build. Move the
`Unreleased` entries in `CHANGELOG.md` into a section named for the version.
Packaging keeps the `com.user.mpvlauncher` bundle identifier, which preserves
the app's existing preferences domain.

The script builds in fresh temporary staging with
`build.sh --output-dir DIR --no-register`, then signs the complete app ad hoc.
Unlike the linker's executable-only signature in a local build, this signature
covers the plist and icon too. It does not use a Developer ID certificate,
notarize, or bundle mpv.

Every built app includes the root MIT license at `Contents/Resources/LICENSE`.
Packaging requires that copy to match the source license exactly and includes
it in the complete-bundle signature.

The script creates a ZIP, extracts it into a separate temporary directory, and
checks the signature, expected contents, license, file modes, architecture,
versions, and checksum before publishing the generated files locally. For
version `1.1.3`, the output is:

```text
dist/v1.1.3/mpv-launcher-1.1.3-macos-arm64.zip
dist/v1.1.3/SHA256SUMS
```

ZIP creation uses the system Info-ZIP tool with extra fields disabled and a
fixed 1980-01-01 UTC file date. The system Perl verifier checks both local
headers and the central directory for extra fields, comments, and build dates.
This excludes local ownership IDs and Finder metadata from the archive.

`dist/` is ignored by Git. A failed build or verification leaves previous
downloads intact. Rebuilding the same version replaces its generated directory
only after verification succeeds. Preserve any already-shared artifact before
rebuilding, or increment the version/build as appropriate. The command does not
commit, tag, create a GitHub release, or upload files.

Run packaging regressions against a generated ZIP:

```sh
Tests/package-release-tests.sh dist/v1.1.3/mpv-launcher-1.1.3-macos-arm64.zip
```

The checks use disposable directories and the compiled ZIP as a fixture. They
exercise rebuilding, failed compilation and publication, mismatched metadata,
unexpected bundle files, symlink destinations, and a competing run's lock.
They also reject a valid ZIP with a local-only ownership field and an archive
comment.
They do not launch the app or use personal preferences or media.
If packaging was forcibly stopped and reports an existing lock, confirm that
no packaging run remains active before removing `dist/.package-release.lock`.

Local recovery copies belong under Git-ignored `.local-backups/`. Upload only
the intended branch and the two versioned release files, never recovery copies
or a ZIP of the workspace or `.git` directory.

Before sharing a package:

1. Run the normal validation commands and the relevant manual smoke checks.
2. Verify installation and upgrade using the extracted app and disposable media
   with isolated preferences, managed player storage, and mpv configuration.
   Check successful video handoff, failure diagnostics, cancellation while
   loading, and Recently Opened.
3. Test an actual downloaded ZIP for first-launch macOS security behavior.
   Packaging and signature checks do not establish Gatekeeper acceptance.
4. Review the exact final archive and all source/history that will be uploaded
   for private paths, identities, credentials, and embedded metadata.
5. Compare the README images with the release build and recapture any that no
   longer match, following [the capture notes](images/CAPTURE.md).
6. After any upload, download the assets into a fresh directory and run
   `shasum -a 256 -c SHA256SUMS` there before testing the extracted app.

Right after publishing the release on GitHub, start the Homebrew tap's update:

```sh
gh workflow run update-casks.yml --repo dreadloop/homebrew-tap
```

It updates the cask, audits it, test-installs the app, and pushes the change to the
tap. Confirm that the run succeeds. The tap also checks for new releases once a day, so
a missed step delays the Homebrew update instead of losing it.

The deployment target is macOS 14, but targeting that version does not prove
runtime compatibility. Record the macOS versions actually tested in release
notes. Developer ID signing and notarization require separate work if adopted;
neither local build nor packaging output should be described as having them.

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
already exists. Keep dated verification results, test counts, and review history
in the task handoff or PR description, not this guide.

## Targeted regression checks

- Use the active test bundle's build directory for FakeMPV discovery, including
  scratch/release builds; do not fall back to a fixed repository build path.
- The helper checks all monitoring requests before emitting events. Integration
  cleanup uses captured process identities even when assertions throw.
- Test delayed validation completion after Cancel and replacement input.
- Test a shortcut FIFO and a symlink to a regular shortcut; only the latter
  resolves as a shortcut. Null-bearing targets must fail before launch.
- Test a control connection that closes early, slow connected media, immediate load-and-exit, and a child that permanently ignores SIGTERM.
- In the app, check selected accessibility state and long scrollable failures.

### Lifecycle regressions

The gated native wrapper fixture waits until the launcher has captured its
identity, then `exec`s a second executable using argv directly. Tests cover exec
before cancellation, during the grace period, on app shutdown, and before a
terminal load failure. Cleanup retains the original process lifetime identity.
Tests also reject a mismatched birth time and inject unavailable/denied signaling
to verify the bounded failure path. These tests do not prove macOS 14.0 runtime
compatibility; inspect undefined symbols as well as testing on the current OS.

Delayed validation tests open a newer URL draft before resolving valid, invalid,
and mixed batches. Canceling the sheet resumes the original result; submitting
new input or canceling the operation discards it.

Further regression cases inject initial identity-capture failure: a stubborn
child must yield a bounded error, while graceful exit and cancellation retain
their normal outcomes. Picker tests inject events during selection to verify
that existing-session failure preserves a choice while newer input or shutdown
discards it. For native verification, hold a launch pending, open the file picker,
let the old launch fail, then select a readable file; it must be submitted.
