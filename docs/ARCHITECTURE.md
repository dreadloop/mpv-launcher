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
| `ContentView.swift` | UI, `LauncherViewModel`, launch-state transitions, input gathering, partial-validation prompts, config-folder actions |
| `MPVProcessManager.swift` | Target normalization/resolution/validation, mpv discovery, persistence, child-process launch, IPC observation, cleanup |
| `MPVPlayerBundle.swift` | Executable validation and atomic preparation, verification, and bounded recovery of player identity bundles |
| `MPVRecentTitle.swift` | Bounded title-source fields and pure, conservative movie and show/episode resolution |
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
    K --> L["Start mpv with private IPC socket and -- separator"]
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
from Clipboard** (**Command-U**, the **Paste URL** tile), **Recently Opened**
(**Shift-Command-R**), and **Reopen Most Recent** (**Command-R**), followed
by the nil-target **Close Window** (**Command-W**). Closing the window quits
the app, as described above.
**Recently Opened** opens the same in-window history page as the launcher's
**Show All** link. **Reopen Most Recent** reopens the newest stored batch; it
has no window control because the launcher lists recent rows directly.
**Open mpv’s config folder** remains in the **mpv Launcher** application menu.
Both recent-launch commands are disabled when no accepted launch is stored.
Opening the history page is additionally disabled during validation/process
loading; it navigates directly from failure. Reopen Most Recent remains enabled
and replaces pending work. See the product contract for drop behavior.

Finder file events and URL events reuse the same view model and batch pipeline.
The delegate does not launch one process per target.

A web link dropped on the Dock icon arrives as a raw `kAEGetURL` Apple event,
which current macOS does not route through `application(_:open:)`. The
delegate installs an Apple-event handler at launch that forwards the absolute
URL string into the same view-model launch path. This works only because the
bundle claims the `http` and `https` schemes; see
[Bundle integration](PRODUCT_BEHAVIOR.md#bundle-integration) for why document
types alone never enable Dock URL drops.

## View-model state and input coordination

`LauncherViewModel` is isolated to `@MainActor` and owns:

- the idle/loading/failure state shown by the root view;
- modal sheets and alerts;
- the active `MPVLaunchSession`;
- a validated batch waiting for the user's mixed-input decision; and
- the recent-launch collection and its in-window page state.

Calling `launch` first cancels an existing active session and discards any
pending mixed-batch decision. It validates targets once off the main actor, keeps
`ValidatedTarget` values, and passes those exact resolved values into process
creation. This avoids validation-to-launch drift and prevents a `.webloc` file
from being parsed twice.

Every new submitted input invalidates pending drop callbacks and cancels an
active session, including input-collection failures such as an empty clipboard.
Validation tasks are canceled and guarded by the session ID before and after
awaiting each result. The live validator runs filesystem work in a detached task;
it cannot interrupt a filesystem syscall already in progress. Each drop has an operation ID; callbacks from replaced or canceled operations
are ignored. Collection uses the loading surface so Cancel also works before
providers finish. Opening the picker, URL sheet, or history abandons pending
drop collection. The modal picker snapshots a separate input ID and discards its selection if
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
menu commands work from history, loading, and failure. Canceling URL entry
preserves the underlying launch or page. Submitted input clears the history-page
flag before validation, so later failure/cancellation returns to the launcher.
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

`MPVPlayerBundle` provides a persistent, minimal `mpv.app` under
`~/Library/Application Support/MPV Launcher Players/<path-and-metadata-hash>/`.
Its executable is a symlink to the discovered mpv path, not a copy or a helper
process. Launching through this bundle gives macOS separate player metadata;
an unbundled child can otherwise inherit the launcher's application identity,
even with a clean environment. Do not resolve the bundle's executable symlink
before passing it to `Process`. The link retains Homebrew's stable `bin/mpv`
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

The child is created with Foundation `Process`, not a shell:

```text
<managed mpv.app/Contents/MacOS/mpv symlink> --input-ipc-server=<private socket> -- <target 1> <target 2> …
```

The `--` separator is a security and correctness boundary: every user-controlled
target after it is an operand, even if it begins with a hyphen. The launcher
adds only its IPC option and otherwise leaves mpv configuration in control.

`MPVStartupOutputCapture` connects both stdout and stderr to one anonymous
Unix stream socket pair. mpv sends some startup errors, including option
errors, to stdout; runtime/loader failures may instead use stderr. The writer
has `O_NONBLOCK` and `SO_NOSIGPIPE`, and requests a 64 KiB kernel send buffer.
A serial dispatch source drains into a 16 KiB byte tail; each drain turn is
bounded so a continuous writer cannot starve cleanup. The parent closes its
writer copy after `Process.run` and closes the reader on completion. Child
writes then fail without blocking or SIGPIPE, even after the launcher exits.

This is best-effort diagnostic capture: a burst that outruns the bounded
socket buffer can lose output. No captured output is written to disk. This avoids
both an unbounded unlinked log and a pipe that can block or signal mpv after
the launcher stops draining it. Capture state is confined to its serial queue;
EOF and cancellation close the descriptor on that queue.

## Launch-session state machine

`MPVLaunchSession` is `@MainActor`-isolated. It owns the child `Process`, IPC
resources, watcher tasks, accumulated outcome flags, and callbacks.

```mermaid
stateDiagram-v2
    [*] --> initialized
    initialized --> observing: "process.run succeeds"
    initialized --> failed: "process.run fails"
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

Before the child starts, the session creates a unique directory resembling
`/tmp/mpvl-<uid>-<uuid>`:

- `mkdir` and `chmod` set mode `0700`;
- `lstat` verifies it is a directory owned by the effective user with no
  group/other permissions; and
- the socket path is checked against `sockaddr_un.sun_path` capacity.

The actual socket is created by mpv. A detached task retries connecting every
10 ms while the session is active. Once connected, it:

1. requests warning and error `log-message` events;
2. observes `media-title` and `filename` for recent-launch labels;
3. probes `file-format` to recover a load that completed before connection;
4. probes `idle-active` to recover an early all-failed state;
5. observes future `idle-active` changes;
6. observes whitelisted `metadata/by-key/<key>` display tags, without requesting
   the complete metadata map;
7. observes the optional `user-data/media-identity` record, whose observer ID
   follows the metadata tag range; and
8. reads newline-delimited JSON events.

Socket messages and unterminated buffers are limited to 1 MiB. Socket work is
performed off the main thread; parsed events are delivered back to the
main-actor session. Newline scanning examines only newly appended bytes, keeping
framing work linear even for large messages.

If the connection and monitoring requests are not established within five
seconds, the session records a terminal monitoring failure and terminates the
child. A disconnect before acceptance starts another five-second connection
deadline; reconnection cancels it. This
does not impose a deadline on media loading while monitoring remains connected.
On process termination, readiness timers stop and the IPC reader drains through
EOF before finalization. A 250 ms shutdown timer bounds a reader retained by
another process. The reader does not stop merely because `Process.isRunning`
became false.

### Success detection

An IPC `file-loaded` event or successful `file-format` probe sets
`didLoadFile`. Only then does the app start polling the on-screen window list.
This avoids global window polling while a slow network target is loading.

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

Completion cancels the observers and removes the socket and directory. It does
not terminate mpv.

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

Failures that occur before the IPC connection is established additionally
include a bounded tail of mpv's captured stdout/stderr (at most 16 KiB,
decoded without splitting multi-byte characters) under an "mpv startup
output:" heading. This is what makes configuration parse errors, unknown
options, and startup crashes visible. Failures after connection use only the
warning and error log events so the same text never appears twice; mpv echoes
those events on its terminal streams too. Captured bytes are discarded on completion.
A crash can leave the IPC directory behind, so the next launcher startup
best-effort removes, on a detached utility task, verified `mpvl-<uid>-<UUID>` directories whose newest
directory or expected-child timestamp is more than 24 hours old. The only
expected child is `ipc.sock`; directories containing other entries remain
untouched.
Cleanup uses descriptor-relative, no-follow inspection; it skips entries with
unexpected names, ownership, types, permissions, or contents rather than
recursively deleting them.

Process termination combines exit status, termination reason, confirmed-load
state, retained IPC errors, diagnostic log tail, and any pre-connection
stdout/stderr tail into the final user-facing failure.

### Cancellation and cleanup

Cancellation moves the session to a terminal state, cancels watcher tasks,
shuts down any active IPC descriptor to unblock its reader, terminates a running
child, and unlinks the socket and directory. Cleanup functions tolerate already
absent paths. Child termination captures the PID and `proc_pid_rusage` process birth time,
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
falls back to Foundation's immediate
termination request, never a delayed raw-PID kill. If a terminal startup failure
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
200 characters. The session parses only `full`, `short`, and `pending` from the
record into `MediaIdentity`; the pending flag stays in the session and is never
stored. `MPVLaunchPersistence.store` keeps sources that resolve in either
Short Title or Full Title mode, so a record with only `fullTitle` survives. The pure resolver distinguishes absent, invalid, and
parsed episode evidence. It validates complete tokens before formatting their
numeric season, ordered episodes, and optional range end. Filename and show
cleanup share an initials-aware separator helper. A validated trailing year in a
parsed show name is reformatted as `Show (Year)`; show tags keep their wording.
Each supplied numeric tag must agree before a show tag enriches a bare episode
code.
Movie filenames use complete recognised technical suffixes, balanced brackets,
and conservative year handling. Edition and language tokens are secondary
evidence; they cannot establish a suffix without technical evidence, and a
validated trailing year is required to remove them before the first technical
token. The resolver accepts an injectable `currentYear` for deterministic tests;
production uses the current calendar year.
Independent descriptive media titles retain precedence over filename evidence.
For a movie title with a recognised release suffix, the resolver compares its
separator-normalized stem with the filename. Only matching stems that produce
the same cleaned movie title can prefer an embedded metadata title or the cleaned
filename. Spaced release-name parsing is limited to this comparison and embedded
metadata that resolves to the same movie title and year as the filename. Other
descriptive metadata keeps its wording, including technical terms.
See [title rules](PRODUCT_BEHAVIOR.md#recent-launches-and-privacy) for precedence
and bounds.

`LauncherViewModel.recentTitleDisplayMode` owns the history display preference,
stored as `filename`, `mediaTitle`, or `smartTitle` under `recentTitleDisplayMode`
in `UserDefaults`. The visible names are Filename, Full Title (`mediaTitle`), and
Short Title (`smartTitle`); the raw values predate the rename and stay
unchanged so saved choices survive. Fresh preferences and malformed values default to Short Title. If the
new key is absent, the old `parseRecentTitles` Boolean selects Short Title when
true and Full Title when false. A mode change writes the new key and removes
the old key; reading history does not rewrite its records. Live dependencies
use `.standard`; injected dependencies default to no preferences store and can
supply an isolated suite.

`RecentlyOpenedPage` places `RecentTitleModePicker` at the bottom left of the
page, beside **Clear History…**, and omits both from the empty state.
`RecentTitleModePicker` wraps AppKit's
`NSSegmentedControl` with select-one tracking, SF Symbol images, per-segment
tooltips, and image accessibility descriptions. Its coordinator updates the
current binding and honours the enabled state.
The native File submenu routes named selections and Shift-Command-T cycling
through guarded view-model actions. Menu validation checks the current mode
and disables changes outside idle history, independently of keyboard focus.
`RecentlyOpenedPage` passes the mode through row presentation. Filename mode
selects the submitted target's basename independently of accepted-item title
evidence. Full Title selects `fullTitle`, else sanitized captured wording;
Short Title selects `shortTitle`, else the local resolver. Clearing history does not reset the display preference.

`RecentLaunch` encodes only targets and optional source fields. It ignores the
removed `title` field when decoding existing batches. `displayTitle` resolves
stored sources in Short Title mode; `displayTitle(mode:)` selects one of the
three modes at presentation time. Full Title and Short Title can supply a recognisable media basename
from a single stored target when filename evidence is missing. Display does not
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
The main-window shortcut reloads the collection and opens its newest batch
through the same path. Individual removal rewrites the bounded collection;
clearing removes the history key and obsolete single-launch keys.

The app's store also publishes local targets to `NSDocumentController`'s recent
documents through `MPVRecentDocumentList`, which supplies the Dock menu while
the launcher isn't running. Accepted launches only add items, and those writes
survive the immediate termination after handoff. AppKit can't remove one item,
so removal clears the list and adds the remaining history. Clearing finishes
asynchronously and can drop items added right after it, so the rebuild waits
until the list reads empty. Stores created without the list, including tests,
never touch the user's Dock menu.

Recent row context menus live in `ContentView.swift`. The pure
`RecentTargetAction` classifier distinguishes local paths and file URLs from non-file
URLs without filesystem reads or shortcut resolution. Local actions require an
absolute path or an absolute file URL; unresolved stored paths have no action.
The classifier retains URL text for copying and supplies ordered menu items with
position numbers. Presentation keeps unsupported scheme-less values generic.
Action classification intentionally permits missing local items and never runs
the launch validator's `.webloc` resolution.

`LauncherViewModel.performRecentTargetAction` uses injectable clipboard-write,
asynchronous local-existence, and Finder-reveal dependencies. Live filesystem
checks use `lstat` in a detached task so a broken symlink still exists as a
directory entry. `RecentLocalItemProbe` resumes its caller after five seconds or
caller cancellation. A syscall cannot be interrupted this way; the probe retains
its single outstanding slot until the worker returns and rejects further checks
while that slot is occupied. Late completions cannot resume the caller twice.
Clipboard and Finder operations run on the main
actor. Launcher rows and history-page rows share `RecentLaunchRow`, so both
offer these actions. Reveal completions check the action ID, input ID, idle
state, and continued presence of the batch. Navigation, replacement input, another target action,
history removal or clearing, config-folder interaction, or shutdown discards
obsolete results. Input entry points clear recent-action errors, and other
alerts, including the **Clear History…** confirmation, prevent recent actions.
The view model owns that confirmation flag so leaving the page or new input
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
- Stale-resource reaping runs off the main actor so filesystem enumeration
  cannot delay the first window.
- The blocking Unix-socket read loop lives in a detached task.
- Cross-actor queries and IPC events use `await`.
- Process termination callbacks hop explicitly back to `MainActor`.
- UI callbacks capture owners weakly so a terminal session does not keep the UI
  alive.

When changing concurrency, preserve the single terminal transition and ensure a
blocked socket read can still be interrupted during cancellation.

## Testing boundaries

Production behavior remains on the same paths used by the app, with three
narrow seams for deterministic testing:

- `MPVLaunchOutcomeTracker` owns the pure load/failure/termination decisions
  used by `MPVLaunchSession`.
- `MPVLaunchPersistence` can use an isolated `UserDefaults` suite while the app
  continues to use `.standard`.
- `LauncherViewModel.Dependencies` substitutes validation, session creation,
  persistence actions, and application activation/termination in view-model
  tests.

The package also builds a test-only `FakeMPV` executable. Integration tests
launch it through the real `MPVLaunchSession`, communicate over a real Unix
socket, and verify arguments, IPC permissions, lifecycle outcomes, child
termination, and cleanup. The helper is under `Tests/`, is excluded from the app
target, and is not included by `build.sh`.

## Architectural invariants

These are design constraints, not incidental implementation details:

1. There is at most one active launch session per view model.
2. A batch creates at most one mpv process.
3. Validation finishes before process creation.
4. The resolved values validated are the values launched.
5. Explicit web normalization is not general path normalization.
6. User-controlled targets remain after an mpv `--` separator.
7. Process creation alone is never considered launch success.
8. One failed playlist item does not preempt a later valid item.
9. mpv remains alive after successful handoff.
10. The pending mpv child is terminated on cancellation or terminal all-failed
    behavior.
11. Persistence happens only after observed acceptance.
12. IPC paths stay private, bounded, unique, verified, and cleaned up,
    while startup output uses bounded in-memory storage with a safe detached writer.

Player executable paths must retain their managed bundle symlink when passed
to `Process`; resolving it would discard the separate application identity.
