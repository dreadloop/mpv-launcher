# Architecture

mpv Launcher is a Swift 6, SwiftUI/AppKit macOS app with no third-party
dependencies. It builds a conventional `.app` bundle with a small SwiftUI
surface and launches mpv as a separate child process.

The [product behavior contract](PRODUCT_BEHAVIOR.md) is the best reference for
observable behavior. This document explains how the implementation produces it.

## Component map

| File | Responsibility |
| --- | --- |
| `MPVLauncherApp.swift` | AppKit entry point; installs `AppDelegate` without creating a SwiftUI scene |
| `AppDelegate.swift` | Owns the single shared view model and window; receives Finder files, URL events, and Dock web-link drops |
| `ContentView.swift` | Root view, launcher, loading, failure, and URL pages, and app-level prompts |
| `LauncherViewModel.swift` | Launch-state transitions, input gathering, drop loading, partial-validation decisions, config-folder actions |
| `RecentLaunchViews.swift` | **Recently Opened** list, rows, selection, and key handling |
| `MPVProcessManager.swift` | Target normalization/resolution/validation, `.webloc` reading, mpv discovery, launch setup |
| `MPVLaunchSession.swift` | Child-process launch, IPC read loop, launch outcomes, timeouts, cancellation, cleanup |
| `MPVControlChannel.swift` | Control-connection socket pair, wake pipe, and socket reads and writes |
| `MPVChildIdentity.swift` | Identity-safe child signaling from process birth time and audit token |
| `BlockingWork.swift` | Runs blocking calls on dispatch queues, outside Swift's cooperative pool |
| `MPVIPCMessages.swift` | mpv IPC requests, event parsing, detach confirmation, message size bound |
| `MPVLaunchPersistence.swift` | **Recently Opened** storage |
| `MPVChildProcess.swift` | `posix_spawn` child start with exact descriptor inheritance, exit watching, and main-actor reaping |
| `MPVPlayerBundle.swift` | Executable validation and atomic preparation, verification, and bounded recovery of player identity bundles |
| `MPVRecentDocuments.swift` | Dock recent-documents updates and private link files for URLs |
| `MPVRecentPresentation.swift` | Pure recent-item labels, target classification, and row actions shared by UI, history, and Dock code |
| `MPVRecentTitle.swift` | Bounded title-source fields and pure, conservative movie and show/episode resolution |
| `MPVReleaseName.swift` | Release-filename grammar ported from TitleOracle, an mpv title script |
| `MPVStartupOutputCapture.swift` | Bounded in-memory startup output capture with a safe post-handoff writer |
| `Info.plist` | Bundle identity, deployment target, icon, document types, URL scheme |
| `Package.swift` | Swift Package Manager targets used for compilation and tests |
| `build.sh` | Optimized arm64 app-bundle assembly and LaunchServices registration |
| `package-release.sh` | Fresh staging build, complete-bundle ad hoc signing, ZIP verification, and local versioned downloads |
| `scripts/check-build-sources.pl` | Checks production source lists against each other and root Swift files |
| `scripts/verify-release-zip.pl` | Local and central ZIP header checks that reject ownership metadata, comments, and build dates |
| `Tests/` | Swift Testing suites and release-packaging regressions |

There is no Xcode project. Any production source added or removed must be kept
in sync in both `Package.swift` and `build.sh`. The bundle build runs the
source-list checker before compilation.

Packaging reuses `build.sh` with an explicit output directory and registration
disabled. It leaves the source bundle identity and launch pipeline intact;
mpv remains separately installed. `Info.plist` supplies the release version and
build number. See [release packaging and checks](DEVELOPMENT.md#release-packaging-and-checks)
for the archive verification and local publication contract.

## End-to-end flow

```mermaid
flowchart TD
    A["AppDelegate or UI entry point"] --> B{"Explicit URL text?"}
    B -- "Yes" --> C["Trim and add https:// when scheme-less"]
    B -- "No" --> D["Use general target normalization"]
    C --> E["Resolve .webloc when applicable"]
    D --> E
    E --> F["Validate every target"]
    F --> G{"Valid batch?"}
    G -- "None valid" --> H["Show validation failure"]
    G -- "Mixed" --> I["Ask whether to skip invalid items"]
    I -- "Cancel" --> J["Return to idle"]
    I -- "Open Remaining" --> K["Find mpv, prepare player bundle, create session"]
    G -- "All valid" --> K
    K --> L["Start mpv with its control connection and -- separator"]
    L --> M{"Observed outcome"}
    M -- "At least one file loaded" --> N["Remember resolved batch; terminate launcher"]
    M -- "Startup/load failure" --> O["Keep launcher open; show failure"]
    M -- "User cancel" --> P["Terminate pending mpv; return to idle"]
```

## App and UI ownership

`MPVLauncherApp` starts `NSApplication` and delegates lifecycle handling to one `AppDelegate`. The delegate
creates one `LauncherViewModel`, then embeds `ContentView` in a manually
configured `NSWindow`. Reopening the app reuses this window wherever the
user left it; only first creation centers it on the main screen.
Closing the last window terminates the app. Because the entry point does not
declare a SwiftUI `Settings` scene, the app has neither a blank Settings window
nor a Settings command. It installs a minimal native application menu with
About, the standard Hide commands (**Command-H**, **Option-Command-H**, Show
All), and **Quit mpv Launcher** (**Command-Q**). A
standard **Edit** menu follows **File**; its nil-target Undo, Redo, Cut,
Copy, Paste, Delete, and Select All items resolve through the responder
chain so standard keyboard text editing works in SwiftUI text fields and
selectable text. A **Window** menu with nil-target Minimize (**Command-M**)
and Bring All to Front is registered as the app's `windowsMenu`, so AppKit
adds the window list and tiling commands. Its
**File** menu exposes the same shared view-model actions as the window:
**Open File…** (**Command-O**), **Open URL…** (**Shift-Command-O**), **Open URL
from Clipboard** (**Command-U**, the **Paste URL** tile), and **Reopen Most
Recent** (**Command-R**), followed
by the nil-target **Close Window** (**Command-W**). Closing the window quits
the app, as described above.
**Reopen Most Recent** reopens the newest stored batch; it
has no window control because the launcher lists recent rows directly.
It is disabled when no accepted launch is stored. It remains enabled during
validation and process loading, and replaces pending work.
**Open mpv’s config folder** remains in the **mpv Launcher** application menu.
See the product contract for drop behavior.

Finder file events and URL events reuse the same view model and batch pipeline.
The delegate does not launch one process per target.

AppKit never shows a sheet or alert requested while its window is minimized, and
activating the app does not restore the window. The view model therefore calls
its `presentLauncher` dependency before showing a prompt, on every failure, and
at the start of each menu action that uses the window. The live version is
`AppDelegate.showLauncherWindow`. It leaves keyboard focus alone while the file
picker is open.

AppKit delivers a web link dropped on the Dock icon through
`application(_:open:)`, which forwards its absolute URL string into the same
view-model launch path. The Dock offers this drop only because the
bundle claims the `http` and `https` schemes; see
[Bundle integration](PRODUCT_BEHAVIOR.md#bundle-integration) for why document
types alone never enable Dock URL drops.

## View-model state and input coordination

`LauncherViewModel` is isolated to `@MainActor` and owns:

- the idle/loading/failure state shown by the root view;
- modal sheets and alerts;
- the active `MPVLaunchSession`;
- a validated batch waiting for the user's mixed-input decision; and
- the recent-launch collection.

Calling `launch` first cancels an existing active session and discards any
pending mixed-batch decision. It validates targets once off the main actor, keeps
`ValidatedTarget` values, and passes those exact resolved values into process
creation. This avoids validation-to-launch drift and prevents a `.webloc` file
from being parsed twice.

Every new submitted input invalidates pending drop callbacks and cancels an
active session, including input-collection failures such as an empty clipboard.
Validation tasks are canceled and guarded by the session ID before and after
awaiting each result. The live validator runs filesystem work on a dispatch queue;
it cannot interrupt a filesystem syscall already in progress. Each drop has an operation ID; callbacks from replaced or canceled operations
are ignored. Collection uses the loading surface so Cancel also works before
providers finish. Opening the picker or URL sheet abandons pending drop
collection. The modal picker snapshots a separate input ID and discards its selection if
new input, cancellation, another input surface, or shutdown superseded it during
the modal loop. An existing session failing does not invalidate that selection.
Session callbacks are
likewise tied to the current session ID.

`LaunchState.loading` carries the retry targets, the displayed targets, and the
displayed status. Displayed targets start as the submitted input and become the
resolved values once validation succeeds, so a `.webloc` card shows its URL.
`RecentLaunchPresentation.pendingItem` turns them into the loading card's
name, folder or remaining-item count, and optional local URL without touching
the filesystem.
The view model delays each requested status by 300 ms and cancels that task when
a newer status, input, or terminal outcome arrives. It maps session progress
callbacks to UI text only for the current session ID. The session reports IPC
connection, disconnection after a confirmed connection, `start-file`, and the
first confirmed file load. It does not use warnings or cache properties as
progress signals. Connection and `start-file` share one waiting message, since
either event can arrive too quickly to warrant separate text. An IPC loss still
starts the existing startup timeout before any file loads.

Retry retains the original history mode, including validation failures
and mixed batches. The URL sheet is attached to the stable root view so File
menu commands work from the launcher, loading, and failure. Canceling URL entry
preserves the underlying launch or screen.
Validation completion is deferred while
a newer URL sheet is open, so it cannot dismiss the draft, start a process, or
present a competing mixed-batch prompt. Sheet cancellation applies the retained
result with its original session ID and history mode; new input/shutdown
clears it before dismissing the sheet.

Drag providers load asynchronously. `DropTargetLoader` first requests a URL
object, preserves its absolute string and authority, and falls back to plain
text when needed.
`DropAccumulator` preserves provider order by recording each result at its
original index and launches only after all providers finish. It accepts each
index once, so repeated callbacks cannot decrement the outstanding count twice. The resulting
strings use general target normalization, so a plain-text drop does not gain an
implicit web scheme.

## Target pipeline

`MPVProcessManager.ValidatedTarget` separates:

- `original`: input retained for retry; and
- `resolved`: the path or URL passed to mpv, shown while loading, and stored
  after success.

`normalizedTarget` handles whitespace, `file://`, and `~/`. The separate
`normalizedWebURLInput` function exists specifically for explicit web-input
controls. Keeping them separate prevents a missing local filename from being
silently converted into an HTTPS URL.
Explicit URL input also distinguishes qualified hostnames and `localhost` with
numeric ports from Foundation's opaque-scheme interpretation.

`targetResolution` handles bounded `.webloc` parsing. `validatedTarget` then
distinguishes existing local items, missing path-shaped items, and URLs. See
[Target normalization and validation](PRODUCT_BEHAVIOR.md#target-normalization-and-validation)
for the ordered rules.

### Custom `mpv://` URLs

LaunchServices delivers registered `mpv://` URLs to `AppDelegate`, which
preserves each non-file URL's absolute string. The normal target pipeline
validates the outer scheme and passes the value unchanged to mpv.

mpv 0.40 and newer implement the URL-handler protocol themselves: they strip
the `mpv://` wrapper and accept only nested safe network protocols. The launcher
deliberately does not duplicate that translation or percent-decoding logic.
Consequently, custom-scheme support requires mpv 0.40 or newer, and a successful
wrapped launch is persisted in its original wrapped form.

## Process launch

`findMPVURL` checks fixed common installation paths first, then every directory
on the app process's `PATH`. The child environment prepends common Homebrew
`bin` and `sbin` locations so mpv can find tools such as `yt-dlp` in a GUI-app
environment.
`childSearchPath` omits empty inherited components, including a missing or empty
`PATH`, so helper lookup never implicitly searches the working directory.
`MPVLaunchSession` replaces an inherited `/` with `HOME` and updates `PWD` to
match, because mpv's `working-directory` property prefers `PWD`. It passes no
`--screenshot-dir`, which would override the user's configuration. See the
[launch contract](PRODUCT_BEHAVIOR.md#launch-lifecycle).

`MPVPlayerBundle` provides a persistent, minimal `mpv.app` under
`~/Library/Application Support/MPV Launcher Players/<path-and-metadata-hash>/`.
Its executable is a symlink to the discovered mpv path, not a copy or a helper
process. Launching through this bundle gives macOS separate player metadata;
an unbundled child can otherwise inherit the launcher's application identity,
even with a clean environment. Do not resolve the bundle's executable symlink
before spawning it. The link retains Homebrew's stable `bin/mpv`
path so package upgrades keep working. The bundle survives handoff so Dock
**Show in Finder** has a real, persistent player location.

The slot name hashes the discovered executable path, a NUL separator, and
sorted-key JSON serialization of the metadata. Metadata changes create a new
slot without altering older bundles; unchanged metadata reuses the same slot.
Previous path-only slots remain usable by already running or pinned players.
No automatic pruning occurs: obsolete slots and crash-left staging directories
can remain. See README troubleshooting for manual removal.

Bundle creation uses private owned directories and atomic publication. Reuse
verifies directory ownership/type/permissions, metadata, and the executable
link. Unrelated extra files are not enumerated or rejected. Invalid slots are
bypassed without modification. After the normal hash slot,
preparation tries `<hash>-recovery-1` through `<hash>-recovery-32` in order,
reusing a verified candidate or publishing into the first missing one. `lstat`
recognizes dangling links as occupied. Exclusive atomic `renamex_np` publication
never replaces an existing candidate; a concurrent winner is verified before use.
Only the current attempt's staging directory is cleaned up. If a bundle this
attempt successfully published fails verification, preparation stops that root
instead of repeatedly creating more bundles. A lost publication race still
verifies the winner and can bypass it if invalid.

An unusable root, creation failure, or exhausted candidate list moves preparation
to `~/Library/Application Support/MPV Launcher Recovery Players`. The primary
root is tried first on every launch. Both roots are persistent, and the secondary
is created only when needed. Exhausting both produces a preparation error with
structured path/cause diagnostics. Displayed details summarize exhausted roots
with three examples and an omitted count, retaining every underlying cause in
memory and displaying relevant recovery guidance once. There is no
raw-executable fallback.

The storage folders retain their original names after the app's rename to
mpv Launcher so existing bundles and Dock pins remain usable. Bundle identifiers
and preference keys also remain unchanged.

The launch session also removes inherited `__CFBundleIdentifier` and
`XPC_SERVICE_NAME` hints. Playback/configuration/proxy settings remain intact.
The managed bundle contains no media, history, or mpv configuration and does
not register file types or URL schemes.

`MPVChildProcess` starts the child with `posix_spawn`, not a shell:

```text
<managed mpv.app/Contents/MacOS/mpv symlink> --input-ipc-client=fd://3 -- <target 1> <target 2> …
```

The `--` separator is a security and correctness boundary: every user-controlled
target after it is an operand, even if it begins with a hyphen. The launcher
adds only its control option and otherwise leaves mpv configuration in control,
including any `input-ipc-server` socket.

Foundation's `Process` cannot pass a descriptor beyond standard input, output,
and error, so the launcher spawns mpv itself and matches what `Process` sets up:
`POSIX_SPAWN_CLOEXEC_DEFAULT` closes every descriptor that is not mapped,
`POSIX_SPAWN_SETSIGDEF` and an empty mask reset signals, and the child leads a
new process group. The mapped descriptors are:

| Child descriptor | Contents |
| --- | --- |
| 0 | A copy of the launcher's end of the control connection |
| 1, 2 | The startup output capture |
| 3 | mpv's end of the control connection |

Sources are first duplicated above descriptor 10 so one mapping cannot overwrite
another's source. A dedicated thread waits for exit with `waitid(WNOWAIT)` and
leaves the child unreaped. The main actor then reaps it with `waitpid`, so an
immediate `kill` from the main actor can never reach a recycled PID.

`MPVStartupOutputCapture` connects both stdout and stderr to one anonymous
Unix stream socket pair. mpv sends some startup errors, including option
errors, to stdout; runtime/loader failures may instead use stderr. The writer
has `O_NONBLOCK` and `SO_NOSIGPIPE`, and requests a 64 KiB kernel send buffer.
A serial dispatch source drains into a 16 KiB byte tail; each drain turn is
bounded so a continuous writer cannot starve cleanup. The parent closes its
writer copy once the child starts and closes the reader on completion. Child
writes then fail without blocking or SIGPIPE, even after the launcher exits.

This is best-effort diagnostic capture: a burst that outruns the bounded
socket buffer can lose output. No captured output is written to disk. This avoids
both an unbounded unlinked log and a pipe that can block or signal mpv after
the launcher stops draining it. Capture state is confined to its serial queue;
EOF and cancellation close the descriptor on that queue.

## Launch-session state machine

`MPVLaunchSession` is `@MainActor`-isolated. It owns the child process, the
control connection, watcher tasks, accumulated outcome flags, and callbacks.

```mermaid
stateDiagram-v2
    [*] --> initialized
    initialized --> observing: "spawn succeeds"
    initialized --> failed: "spawn fails"
    observing --> succeeded: "load + window or fallback"
    observing --> failed: "terminal load/startup outcome"
    observing --> cancelled: "user/app cancellation"
    succeeded --> [*]
    failed --> [*]
    cancelled --> [*]
```

Terminal phases are guarded so racing window, IPC, process-termination, timeout,
and cancellation events cannot complete the session more than once. A recorded
terminal failure immediately cancels readiness tasks and blocks later loads,
window detection, and fallback success while child termination is pending.

### IPC setup and watcher

`MPVControlChannel` creates a Unix stream socket pair and a wake pipe for each
session, all close-on-exec. mpv receives one end as descriptor 3 and treats it
as an accepted IPC client. mpv quits when that connection closes, so its standard
input holds a copy of the launcher's end; the connection then outlives the
launcher. mpv never reads that input, and its `subprocess` helpers get
`/dev/null` instead. Never shut the socket down, because that would close mpv's
copy too. The parent closes its copy of mpv's end right after spawning, so mpv's
exit reaches the reader as end-of-file.

mpv delivers every event from the moment it creates the client, so a load that
finishes before the launcher's requests arrive is still reported. A detached
task sends these requests, then reads replies and events:

1. requests warning and error `log-message` events;
2. observes `media-title` and `filename` for recent-launch labels;
3. probes the selected video and audio tracks;
4. probes `idle-active` to recover an early all-failed state;
5. observes future `idle-active` changes;
6. observes whitelisted `metadata/by-key/<key>` display tags, without requesting
   the complete metadata map;
7. observes the optional `user-data/media-identity` record, whose observer ID
   follows the metadata tag range; and
8. reads newline-delimited JSON events.

The reader waits in `poll` on the connection and the wake pipe, so stopping
observation wakes it without closing anything mpv holds. Writes from the main
actor use `MSG_DONTWAIT` and never block.

Socket messages and unterminated buffers are limited to 1 MiB. Exceeding the
limit is a terminal failure before a load. After a load, it ends observation
with a successful handoff so the launcher cannot stop a playing mpv. Connection work is
performed off the main thread; parsed events are delivered back to the
main-actor session. Newline scanning examines only newly appended bytes, keeping
framing work linear even for large messages.

The first message from mpv marks the connection as live. If none arrives within
five seconds, the session records a terminal monitoring failure and terminates
the child. If the connection closes before acceptance while mpv keeps running,
another five-second deadline starts; mpv's exit normally ends the launch first.
This does not impose a deadline on media loading while mpv is answering.
On process termination, readiness timers stop and the IPC reader drains through
end-of-file before finalization. A 250 ms timer wakes a reader whose connection
another process keeps open.

### Success detection

An IPC `file-loaded` event or a selected audio or video track sets
`didLoadFile`. The probe does not use `file-format`, which mpv can report for a
file that never gets a playable track. After a 150 ms settle for metadata that
follows `file-loaded`, the app polls the on-screen window list. This avoids
global window polling while a slow network target is loading.

Success completes on the first of:

- a visible, nontrivial, layer-zero window owned by the child PID;
- a 750 ms post-load fallback for audio or suppressed windows; or
- qualifying normal process termination after a confirmed load.

The window and fallback paths both call `reachReadiness`. If the accepted item
is still current and its latest media identity record has `pending == true`, it
cancels window polling and the fallback and starts `canonicalTitleWaitTask`, a
1 s sleep that then calls `finishSuccessfully`. Any later identity event for
that item that is no longer pending or differs from the previous record calls
`finishSuccessfully` at once, as does `start-file`, because the accepted
sources are then frozen. Otherwise `reachReadiness` finishes immediately.
The phase stays `observing` during the wait, so IPC events, terminal failures,
process termination, and cancellation keep their normal behavior: a terminal
failure cancels the wait, termination after a confirmed load finishes without
it, and cancel terminates the child. `finishSuccessfully` remains the only
path that reports readiness, so history is still written only after observed
acceptance.

Completion asks mpv to stop sending, with `disable_event all`,
`request_log_messages no`, and an `unobserve_property` for each observer,
followed by a `get_property` with request ID 900, and reports readiness in the
same main-actor turn. The reader keeps reading, discarding everything, until a
top-level reply with that ID arrives, with a 500 ms bound. The app quits only
after every such drain ends: the view model's termination and
`applicationShouldTerminate` both go through
`MPVLaunchSession.afterPendingHandoffs`, which never waits synchronously,
because the drain may need the main actor that reported success. Input that
arrives before that deferred quit cancels it. A logout, restart, or shutdown
quits at once, because postponing it would cancel it. Without this, a message still in flight
at handoff can leave mpv's control thread blocked writing to a connection
nobody reads, and mpv waits for that thread when it quits. mpv keeps its copies
of the connection, so it keeps running.

### Failure accumulation

An `end-file` event with reason `error` is retained, but does not immediately
fail a multi-target launch; mpv can advance to the next entry. If no entry ever
loads and mpv becomes idle, the retained error becomes terminal. A successful
later load clears the pending error.

Human-readable `log-message` events are retained separately in a bounded
in-memory tail. The session keeps at most 50 nonempty rendered lines and 64 KiB.
The log is never interpreted as state: existing IPC events and process
termination remain authoritative. On failure, the tail is appended to the
structured reason; on success or cancellation it is discarded. Because the
text may repeat private paths or URLs supplied to mpv, it is never persisted.

Failures that occur before mpv answers, or that have no
warning or error log event, additionally include a bounded tail of mpv's captured stdout/stderr (at most 16 KiB,
decoded without splitting multi-byte characters) under an "mpv startup
output:" heading. This is what makes configuration parse errors, unknown
options, and startup crashes visible. Failures with log events use only those
events so the same text does not appear twice; mpv echoes them on its terminal
streams too. Captured bytes are discarded on completion.
Process termination combines exit status, termination reason, confirmed-load
state, retained IPC errors, diagnostic log tail, and any pre-connection
stdout/stderr tail into the final user-facing failure.

### Cancellation and cleanup

Cancellation moves the session to a terminal state, cancels watcher tasks,
wakes the reader, and terminates a running child. Child termination captures the PID and `proc_pid_rusage` process birth time,
which remains stable across `exec`. Before each signal, `MPVChildIdentity` obtains
a fresh audit token through a task-name port, then verifies the original birth
time. The ordering prevents adopting a recycled PID; the kernel atomically
rejects an intervening exec or exit when signaling the token. A token rejected
with ESRCH is retried up to three times with the same lifetime check.

SIGTERM is followed by SIGKILL after one second. A main-actor registry retains
force-stop operations until escalation finishes, so app shutdown also handles
children whose view-model sessions have been replaced. Successful handoffs never
enter the registry. Signal errors are checked and logged without target data.

The audit-token signaling function is resolved with `dlsym` because older
macOS 14 libproc versions lack the symbol despite the current SDK's unannotated
declaration. Missing initial process identity or an unavailable/denied capability
falls back to an immediate SIGTERM from
`MPVChildProcess`, which is safe because the child is reaped only on the main
actor. It never uses a delayed raw-PID kill. If a terminal startup failure
cannot stop the child, it reports that condition after the grace period rather
than remaining in loading indefinitely. Injectable identity capture and signaling operations test
these paths without requiring an older OS or changing machine permissions.
Identity capture failure still schedules the reporting deadline, but never
registers a force-stop operation or adopts a later process identity.

## Persistence

After `MPVLaunchSession` reports success, `MPVProcessManager.launch` adds the
entire resolved target array to a `UserDefaults` history. The `HistoryMode`
parameter distinguishes `.record` for new input from `.reopen` for history
selection. Both write only after observed success. `MPVLaunchPersistence`
encodes up to 25 batches under
`recentMPVLaunchesV1`, removes exact duplicates before prepending, and sanitizes
empty or malformed decoded batches. Records decode independently; invalid
required targets discard that entire batch, while other batches survive.
Absent or corrupt history produces an empty collection. Obsolete single-launch
keys are never read or written. Clearing history deletes them to remove any
remaining private targets.

Each batch can include optional `titleSources` from the first accepted item.
The session snapshots all current source fields on the
first load, accepts updates while that item is current, and freezes the snapshot
when another playlist item starts. Starting a new item clears the current fields,
so a failed entry's filename or metadata cannot enrich a later entry's title.
Readiness waits only for a pending media identity record, as described in
[Success detection](#success-detection).
Each scalar tag update replaces only that key. The resolver selects recognised
aliases from the current item's tags. Unknown-property command responses are
ignored; they cannot establish acceptance or a terminal failure. The 1 MiB
protocol limit still applies to every received frame, including a pathological
individual title or display-tag value.

`MPVRecentTitle.Sources` retains only media title, filename, metadata title, show
name, season number, episode number, and the media identity record's
`fullTitle` and `shortTitle`. Construction and decoding sanitize and
bound each optional field independently; malformed metadata cannot invalidate a
required target batch. Records written before the identity fields existed decode
with them absent, and encoding omits absent fields. The identity fields use
`identityText`, which shares `safeText`'s whitespace collapsing and URL/path
checks (`isURLOrPath`) but permits `?`, `#`, and `@` and bounds the result at
200 characters. `MPVIPCMessages` parses only `full`, `short`, and `pending` from
the record into `MediaIdentity`; the pending flag stays in the session and is never
stored. `MPVLaunchPersistence.store` keeps sources that resolve to a label. The pure
resolver in `MPVRecentTitle` implements the
[title rules](PRODUCT_BEHAVIOR.md#recent-launches-and-privacy). It ranks the
sources and decides when a title is a filename. `MPVReleaseName` parses each
name: a port of TitleOracle's built-in filename grammar, which validates complete
episode tokens before formatting them. Lua patterns match bytes with ASCII
classes, so the port reads a Latin-1 view of the UTF-8 bytes and keeps Lua's byte
offsets. `MPVReleaseNameTests` holds TitleOracle's filename cases with its
results; a grammar fix adds its case to both projects. The resolver adds its own
rules for prose titles, `10x10.2018` titles, and names TitleOracle leaves alone.
For a movie title with a recognised release suffix, it compares the
separator-normalized stem with the filename. It accepts an injectable
`currentYear` for deterministic tests; production uses the current calendar year.

History has one label, so no display preference exists; the old
`recentTitleDisplayMode` and `parseRecentTitles` keys are ignored. `RecentLaunchTitle`
splits episode labels at their code with
`RecentLaunchPresentation.episodeTitleParts` and truncates each side; other labels
truncate in the middle. `RecentLaunchRow` uses `RecentLaunchPresentation.hoverText`
for the complete label and the submitted target's name. AppKit leaves an open
tooltip on screen when a row scrolls away from the pointer, and SwiftUI's `help`
modifier cannot close it, so each row owns an AppKit tooltip
(`RecentLaunchTooltip`) that `RecentLaunchList` removes while scrolling. The same
text stays available to VoiceOver as the row's hint.

`RecentLaunch` encodes only targets and optional source fields. It ignores the
removed `title` field when decoding existing batches. `displayTitle` resolves
stored sources at presentation time and can use a recognisable media basename
from a single stored target when filename evidence is missing. `displayFilename`
names the submitted target independently of accepted-item evidence. Display does not
mutate persistence. Missing or malformed optional source fields remain optional.
New unresolvable source updates retain previous usable evidence without saving
the partial fields. Deduplication and removal use ordered targets, not display
metadata. A duplicate launch without new usable evidence retains its source fields.

Reopening a stored batch uses `.reopen`, including every retry. Success
prepends an exact existing batch without replacing its title sources. A new
load can report weaker titles or accept a different playlist item, so promotion
does not merge evidence across launches. A batch absent from history, including
a valid remainder, uses the normal recording rules with its own accepted-item
sources. Failure and cancellation leave history untouched.
The **Reopen Most Recent** menu command reloads the collection and opens its newest batch
through the same path. Individual removal rewrites the bounded collection;
clearing removes the history key and obsolete single-launch keys.

The app's store also publishes targets to `NSDocumentController`'s recent
documents through `MPVRecentDocumentList`, which supplies the Dock menu while the
launcher isn't running. The list accepts files, so `MPVRecentLinks` writes each
listed URL to an extensionless property-list file named after its label. The Dock
displays complete filenames, including `.webloc`. `targetResolution` reads files
directly inside a link folder through the existing `.webloc` path, so a Dock click
launches and stores the URL.

Accepted launches only add items, and those writes survive the immediate
termination after handoff. AppKit can't remove one item, and the Dock keeps old
names after a file changes, so `replace` clears the list, updates link files, and
adds the listed documents again. Clearing finishes asynchronously and can drop
items added right after it, so the rebuild waits until the list reads empty.
`reconcile` runs once per startup and rebuilds only when link files or listed
entries differ from history. Cleanup recognizes only regular files in owned,
digest-named directories and never follows a symlink. A pending startup launch may be reading a link, so `LauncherViewModel` defers
reconcile until `startLaunch`. A validated link's retry target is its URL because
reconcile can rename or delete the file. Stores
created without the list, including tests, never touch the user's Dock menu.

Recent row context menus live in `RecentLaunchViews.swift`. The pure
`RecentTargetAction` classifier in `MPVRecentPresentation.swift` distinguishes local paths and file URLs from non-file
URLs without filesystem reads or shortcut resolution. Local actions require an
absolute path or an absolute file URL; unresolved stored paths have no action.
The classifier retains URL text for copying and supplies ordered menu items with
position numbers. Presentation keeps unsupported scheme-less values generic.
Action classification intentionally permits missing local items and never runs
the launch validator's `.webloc` resolution.

`LauncherViewModel.performRecentTargetAction` uses injectable clipboard-write,
asynchronous local-existence, and Finder-reveal dependencies. Live filesystem
checks use `lstat` on the same queue so a broken symlink still exists as a
directory entry. `RecentLocalItemProbe` resumes its caller after five seconds or
caller cancellation. A syscall cannot be interrupted this way; the probe retains
its single outstanding slot until the worker returns and rejects further checks
while that slot is occupied. Late completions cannot resume the caller twice.
Clipboard and Finder operations run on the main
actor. Each launcher row is a `RecentLaunchRow` and offers these actions through
`RecentLaunchMenu`, a separate view so that a row redraw does not build a menu
entry for every item in a batch. Reveal completions check the action ID, input ID, idle
state, and continued presence of the batch. Replacement input, another target action,
history removal or clearing, config-folder interaction, or shutdown discards
obsolete results. Input entry points clear recent-action errors, and other
alerts, including the **Clear History…** confirmation, prevent recent actions.
The view model owns that confirmation flag so new input
dismisses it without clearing. Ordered targets identify a batch independently
of optional title metadata. Errors use a separate
dismissible alert rather than the launch-failure state. Finder selection requests
do not supply an acknowledgement that Finder displayed the item.

## Concurrency model

- App delegate, view model, process manager, and launch-session mutation live on
  `@MainActor`.
- Each observing launch holds a user-initiated `ProcessInfo` activity so App Nap
  cannot suspend the five-second IPC deadline or delay load observation. Every
  terminal path ends that activity. A separate activity belongs to the pending
  child's termination grace task. It ends when child exit cancels the task or
  escalation finishes.
- The control-connection reader runs in a detached task, but every call that
  can wait (`poll`, `recv`, sending, and the handoff drain) runs on the
  channel's own dispatch queue through `performBlocking`. Swift's cooperative
  pool has about one thread per core, so a waiting reader there could stall
  every other task on a small machine. A wake pipe stops the reader.
- Launch validation and recent-item checks run on the concurrent
  `DispatchQueue.filesystemChecks`. A syscall on an unresponsive disk can hold its
  thread even after Cancel, so later checks and other tasks must not depend on
  that thread.
- A dedicated thread waits for child exit without reaping it, and the main actor
  reaps the child.
- Cross-actor queries and IPC events use `await`.
- UI callbacks capture owners weakly so a terminal session does not keep the UI
  alive.

When changing concurrency, preserve the single terminal transition and ensure a
waiting reader can still be woken during cancellation.

## Testing boundaries

Production behavior remains on the same paths used by the app, with narrow seams
for deterministic testing. The main ones are:

- `MPVLaunchOutcomeTracker` owns the pure load/failure/termination decisions
  used by `MPVLaunchSession`.
- `MPVLaunchPersistence` can use an isolated `UserDefaults` suite while the app
  continues to use `.standard`.
- `LauncherViewModel.Dependencies` substitutes validation, session creation,
  persistence actions, window presentation, and termination in view-model
  tests.

The package also builds a test-only `FakeMPV` executable. Integration tests
launch it through the real `MPVLaunchSession`, communicate over the real inherited
connection, and verify arguments, inherited descriptors and signal state,
lifecycle outcomes, the connection after handoff, and child termination. The helper is under `Tests/`, is excluded from the app
target, and is not included by `build.sh`.

## Architectural invariants

The [behavior invariants](../AGENTS.md#behavior-invariants) are the design
constraints for this architecture.

Player executable paths must retain their managed bundle symlink when spawned;
resolving it would discard the separate application identity.
