# Product behavior

This document is the behavioral contract for mpv Launcher. It describes what
the current implementation does, including edge cases that are easy to lose
during a refactor. It is not a roadmap.

For implementation details, see [Architecture](ARCHITECTURE.md). For validation
steps, see [Development](DEVELOPMENT.md).

## Core contract

Given one or more candidate targets, mpv Launcher:

1. normalizes input according to its entry point;
2. resolves `.webloc` files;
3. validates every target before creating an mpv process;
4. offers to skip invalid members of a mixed batch;
5. launches all accepted targets in one mpv process;
6. observes mpv over a private JSON IPC connection;
7. closes only after mpv loads at least one target; and
8. otherwise remains open and presents an actionable error.

mpv Launcher validates the shape and accessibility of a target. mpv decides
whether the media itself is supported.

## UI copy conventions

The app's name is **mpv Launcher**. References to the separate player use
**mpv**, including at the start of a sentence and in headings or controls.
Names such as Finder and macOS, and acronyms such as URL and IPC, retain their
standard spelling.

Menus, buttons, page titles, and file-picker titles use title case, with short
connecting words such as "in", "or", "for", and "from" lowercase.
The **Open mpv’s config folder** link and matching app-menu item use sentence case.
Alerts, launch-failure headings, empty-state messages, loading statuses, help
text, and accessibility descriptions use sentence case. Accessibility labels
that name a control match its title. Icon-only controls use a full action
label, such as "Copy Details" for the failure screen's copy button. User-facing copy calls a file, folder, or URL an
"item", never a "target". Apostrophes use the typographic ’ character.
Named controls and pages, such as
**Recently Opened**, retain their capitalization when referenced in prose.
Open controls that require more input use the ellipsis character ("…") in both
the window and the menu.

User-supplied media titles, filenames, URLs, and diagnostic output retain their
own capitalization. The convention changes presentation copy, not executable
names, paths, preference keys, or code identifiers.

## Visual conventions

Purple is the app's only accent color. Fills, tints, and white-text prominent
buttons use the brand purple; purple text and glyphs use a lighter shade in
dark mode so small text stays readable. Keyboard focus rings keep the system
accent color. No control has one when the window opens, and clicking empty space
or the title bar clears one. Text uses semantic system text styles; only the loading heading
and monospaced diagnostic text use fixed sizes. Page actions such as Cancel,
Retry, and Back sit in a fixed footer. Buttons and panels use rounded
rectangles; footer buttons override macOS 26's default capsule shape for large
controls. Only the floating, icon-only copy button is circular.

The launcher window hides its title and title bar background. The window still
has the title "mpv Launcher" for the system.

## Entry points

| Entry point | Value passed into validation | Multi-item behavior |
| --- | --- | --- |
| File picker | File-system paths | One batch |
| Finder / LaunchServices files | Absolute file URL string | One batch per open event |
| macOS open-URL event | Absolute URL string, with file authority preserved | One batch |
| Web link dropped on the Dock icon | Absolute URL string, delivered as a macOS open-URL event | One batch per dropped link |
| Drag and drop onto the launcher page | Absolute URL string, with file authority preserved; plain text → unchanged text | One batch after every provider loads |
| URL sheet | Trimmed text, with `https://` added if no scheme exists | Single target |
| **Paste URL** button | Trimmed clipboard text, with `https://` added if no scheme exists | Single target |
| Reopen Most Recent | Newest stored resolved strings | One batch; moves to the front after success |
| Dock menu recent item | File-system path, or the URL inside a private link file | One item |
| Recently Opened row | Selected stored resolved strings | One batch; moves to the front after success |

Only the explicit URL sheet and **Paste URL** add a missing web scheme.
General launch input must not silently become an HTTPS URL because it may be a
file path.
In explicit URL input, a qualified hostname or `localhost` followed by a numeric
port is interpreted as a scheme-less web address, even though Foundation can
parse the hostname as an opaque scheme. For example, `example.com:8443/video`
becomes `https://example.com:8443/video`. Other explicit schemes are preserved.

An `mpv://` open-URL event is preserved as an absolute URL string. With mpv
0.40 or newer, mpv strips that wrapper and opens the nested safe network URL.
The launcher does not unwrap or percent-decode the nested value itself.

For each dropped item provider, the launcher prefers a URL object and falls
back to plain text when no URL object can be loaded. Plain text does not gain an
`https://` prefix. If any provider can produce neither representation, the
entire drop is rejected. The failure includes the first useful provider error,
or a generic explanation when the provider supplies no error details. If every
provider produces a target but some targets fail validation, the normal
mixed-batch prompt applies. Only the first result from each provider counts;
repeated callbacks cannot complete a batch early or launch it again.
While providers are loading, Cancel abandons that
drop. New input, opening URL entry or the picker, and app shutdown
invalidate its callbacks so delayed results cannot override newer work.

**Open URL…** works from every main-window screen. Canceling its sheet returns
to the previous page or launch state; submitting a URL replaces pending work.
If validation finishes while a newer URL draft is open, its success, failure,
or mixed-batch prompt waits until that sheet is canceled. Submitting the draft
or canceling/replacing the original operation discards the deferred result.
An mpv process already being observed continues its normal lifecycle.

An existing launch failing while the file picker is open does not discard the
selected files. Canceling the picker leaves that failure visible. New input,
cancellation, another input surface, or app shutdown supersedes an older picker
selection.

## Target normalization and validation

Validation runs off the main actor. Cancel and replacement input invalidate
its result immediately; no child can start from stale validation. An operating
system filesystem call already in progress can still finish later. Each batch
is checked serially and stops before checking further items after cancellation.

Raw null characters, including decoded nulls in file URLs and shortcut values,
are rejected before filesystem/process use. Other rules run in this order:

1. Keep an absolute path unchanged if that exact directory entry exists.
   Otherwise, trim surrounding whitespace and newlines.
2. Convert a valid file URL to a path, accepting scheme capitalization and
   requiring an absolute path with an empty or `localhost` host. Reject other
   hosts, credentials, and ports rather than discarding them. Whitespace decoded
   from the URL stays in the filename.
3. Expand a leading `~/`.
4. If the normalized value is an absolute path ending in `.webloc`
   (case-insensitive) and points to an existing non-directory, resolve its `URL`
   property. Apply the same file-URL
   authority and null checks to that value without resolving another shortcut.
5. Reject an empty result.
6. If the result is an absolute path, require it to exist and be readable. Report
   **Item not found** if it is missing and **Item isn’t readable** if permissions
   block the lookup.
7. Reject explicitly relative paths (`./` or `../`) with **Full path needed**.
8. Otherwise reject line breaks and other control characters, then require a
   URL scheme.
9. Reject `fd://` and `fdclose://` URLs, which would open the descriptors the
   launcher gives mpv, including its control connection. For HTTP(S), FTP(S),
   RTMP, and RTSP, also require a host.
10. Require Foundation to be able to construct a URL from the full string.

Existing local directories pass validation. Local input must be an absolute
path, a `~/` path, or a local file URL, because apps opened from Finder or the
Dock start in `/` and a relative path has no useful base there. Bare names such
as `video.mp4` or `Movies/video.mp4` have no URL scheme, so they produce an
invalid-URL error even if a matching item exists.

### `.webloc` safety rules

An existing regular `.webloc` file:

- must be readable;
- must have a known size no larger than 1 MiB;
- is opened with nonblocking flags and inspected through that same descriptor;
- must be a regular file (a FIFO is rejected without waiting for a writer);
- is read through a bounded file handle until EOF, including short reads;
- must retain its size and modification/change timestamps while being read;
- must contain a property-list dictionary with a nonempty string under `URL`;
- may point only to an `http`, `https`, `rtsp`, `rtmp`, `rtmps`, `mpv`, or
  `file` URL, because whoever made the file chose that URL and mpv trusts its
  command line; other schemes fail with **Unsupported internet shortcut**, and
  can still be opened by entering the URL in **Open URL…**; and
- contributes the resolved URL, not the shortcut's file path, to mpv and
  **Recently Opened**.

The private link files behind Dock menu URLs follow the same rules, although they
have no extension, except the scheme rule: they hold URLs the user already
opened, so they keep any scheme. Other files without an extension remain ordinary media targets.

A directory whose name ends in `.webloc` is passed through as a directory.

## Batch behavior

- All targets are validated before mpv starts.
- If all targets are invalid, no process starts and the first validation failure
  is shown.
- The mixed-batch prompt requires a deliberate choice. Opening the valid
  remainder is not a Return-key default.
- If valid and invalid targets are mixed, the app shows up to five invalid
  items, reports any additional count, and asks whether to open the valid
  remainder.
- Accepted targets keep their original order.
- A batch can launch at most 4,094 accepted items, the limit imposed by
  Foundation's process arguments. A larger batch fails before mpv starts.
- One mpv process receives the accepted values after a `--` argument separator,
  so the values form one playlist and cannot be interpreted as launcher-added
  mpv options.
- A failed playlist entry is retained as a possible diagnostic while mpv is
  allowed to advance. Loading any later entry makes the launch successful.
- Each stored recent launch is the entire validated, resolved playlist that was
  submitted, including entries that did not load.

## Launch lifecycle

The UI has three primary states:

| State | Meaning | Allowed transition |
| --- | --- | --- |
| Idle | Waiting for input | Validate and launch |
| Loading | Drop providers or validation are pending, or mpv is being observed | Success, failure, or cancel |
| Failure | Nothing was accepted, startup failed, or every target failed | Retry when targets exist, or return |

The loading screen shows a spinner, the **Opening…** heading, a card for the
first item once items are known, the status line, and Cancel in a fixed
footer. A local item's card shows its file-type icon, name, and folder; a
network item shows a globe and its redacted label. Batches replace the folder
with "and N more items". After validation the card describes the resolved
value, such as a `.webloc` file's URL. The card derives icons from file
extensions and never reads the filesystem. "Preparing launch…" appears
immediately. Later statuses can
report that the app is reading dropped items, checking targets, connecting to
mpv, waiting for media to load, or finishing after mpv loads a file. A requested status appears only if it remains
current for 300 ms, so fast stages may never appear. The status gives no
percentage or time estimate. A failed playlist entry does not become a failure
status while mpv may advance to another entry.

Starting a new launch cancels the currently observed launch first.
While a launch is pending, the launcher prevents App Nap so the control
connection, load observation, cancellation, and the five-second startup deadline continue
to run when the app is not frontmost. Cancellation keeps a separate activity
until the child exits or its termination grace task finishes.

macOS starts apps opened from Finder or the Dock in `/`, which is read-only. In
that case mpv starts in the home folder, so screenshots save there unless the
mpv configuration sets `screenshot-dir` or pseudo-GUI mode. If the launcher
started anywhere else, or the home folder is unusable, mpv inherits the
launcher's working directory.

The launcher adds one mpv option, `--input-ipc-client=fd://3`, which hands mpv
its end of a private connection created for this launch. mpv 0.33 and newer
support it. The rest of the mpv configuration applies unchanged, including an
`input-ipc-server` socket for other tools. mpv quits when that connection
closes, so mpv's standard input holds a second copy of the launcher's end and
the player keeps running after the launcher exits. mpv never reads its standard
input; helpers started with mpv's `subprocess` command get `/dev/null` instead.
At handoff the launcher asks mpv to stop sending events and log messages on the
connection, because nothing reads it afterwards. The launch counts as successful
at once, but the app keeps reading until mpv confirms, for at most 500 ms,
before it quits. This keeps mpv's control thread from being left blocked on a
write, because mpv waits for that thread when it quits.

### Success

A `file-loaded` event or a selected audio or video track proves that mpv accepted
a target. An opened file with neither, such as a subtitle-only file, is not accepted. After that:

- a visible layer-zero mpv window completes the launch, checked from 150 ms after
  the load so title metadata reported just after it can arrive;
- otherwise a 750 ms fallback completes it for audio-only targets and
  `force-window=no` configurations; or
- an extremely short target that exits after loading is still treated as
  successful when mpv exits normally. A nonzero exit can also count as success
  if an earlier playlist entry failed but a later one loaded.

If the accepted item's latest
[media identity record](#optional-media-identity-record) is marked pending when
the window or fallback completes the launch, the launcher waits up to one more
second. It finishes as soon as the record changes, including when it stops being
pending, or when mpv starts another playlist item. After the second it finishes
with the best names it has. No record, or a record that is not pending, adds no
wait. A failure during the wait fails the launch as usual, and Cancel during the
wait stops mpv like any other pending launch. Process exit after a confirmed
load completes immediately.

On success, observers and the temporary IPC resources are removed, the target
list is stored when appropriate, and mpv Launcher terminates. The mpv process is
left running.

The player is identified as **mpv**. Dock **Show in Finder** reveals its managed
`mpv.app` under `~/Library/Application Support/MPV Launcher Players/`, rather
than `mpv Launcher.app`; automatic recovery can use the sibling
`MPV Launcher Recovery Players` folder. This small bundle links to the installed mpv executable;
it contains no second copy of mpv and does not change mpv's configuration.

### Failure

Damaged managed bundles are bypassed automatically, with a secondary persistent
storage location tried when necessary. Only failure of all recovery attempts uses
**Couldn’t prepare mpv**, with details summarizing unusable locations and
underlying errors. Invalid executables and failures while preparing or starting
the player process use **mpv couldn’t start**. Neither records a successful launch.

The launch fails when, among other cases:

- mpv cannot be found or started;
- the control connection cannot be prepared;
- mpv does not answer on the control connection within five seconds;
- the connection closes before any load and mpv does not exit within five
  seconds;
- IPC sends an individual or unterminated message larger than 1 MiB before any
  target loads;
- mpv becomes idle without ever loading a target; or
- mpv exits before a target is accepted.

The failure page uses **Couldn’t complete the launch** for media-load and
monitoring failures. Its message names a single item with the redacted
**Recently Opened** label; the details can still contain mpv's exact output. The message and details describe the observed condition
without assuming that mpv rejected the media or that a silent connection means
mpv failed to start.

If all playlist entries fail and an `idle=yes` configuration keeps mpv alive,
the launcher terminates that mpv process so it can surface the retained error.
Once a terminal failure is recorded, later events cannot turn it into success.
An oversized IPC message after a target loads is not a failure. The launcher
stops observing, completes the handoff, and leaves mpv running.
Input-collection failures also cancel any pending launch before replacing its
loading screen, so a failure never hides that child's Cancel control.

A failure or prompt restores and activates a minimized launcher window, and so do
**Open File…**, **Open URL…**, **Open URL from Clipboard**, and **Reopen Most
Recent**.

Both stdout and stderr use one bounded in-memory startup capture, with no log
file; mpv can report startup errors on either stream. After the JSON IPC connection is established, the launcher requests warning and error log
events from mpv and keeps only the newest 50 nonempty lines, bounded to 64 KiB.
If the launch fails, those human-readable messages are appended to the existing
structured failure reason in the selectable details area. They are hints for
the user and are never parsed to determine launch success or failure.

Failures that happen before IPC connects, or before any warning or error log
event arrives, include a bounded tail of mpv's combined stdout/stderr (at most
16 KiB) under an "mpv startup output:" heading in the same details area; this is
how configuration parse errors, unknown options, and startup crashes become
visible. Failures with log events use only those events, so mpv's echoed text
does not appear twice. The startup tail is shown only while presenting that failure;
like the in-memory log tail it is discarded afterwards and never written to
preferences or another file. Text from either source comes from mpv and may
contain private paths, URLs, query parameters, or tokens. Startup capture is
best effort: output can be dropped if a burst exceeds the socket buffer. After
handoff, further stdout/stderr writes neither accumulate on disk nor block or signal
mpv when the launcher exits.

A connected, slow-loading target has no media-load deadline. On child exit,
the launcher drains pending IPC events before deciding the outcome, with a
250 ms bound if another process keeps the connection open. The failure screen
centers its title and message above a fixed Retry/Back footer. Details appear
in a selectable box sized to their text, up to a scrolling maximum, with a
floating copy button that briefly shows a checkmark after a successful copy.
When details are present, a long message truncates in the middle after four
lines. Return and Escape both choose Back.

### Cancellation

Canceling the loading screen, closing the app during a pending launch, or
starting another launch stops observation, closes the launcher's end of the
connection, and terminates the mpv process created for that pending launch. Cancellation
after success does nothing because the session is already terminal.

For a child whose process identity was obtained, cancellation and terminal failure
send SIGTERM, then SIGKILL after a one-second grace period when macOS supports
identity-safe signaling. The identity survives a wrapper's `exec`; each signal
uses a fresh image token checked against the original process birth time.
App shutdown forces pending children immediately, including previously canceled
children still in that grace period. No delayed raw-PID signal is used.

If initial process identity capture fails, on macOS versions without identity-safe
signaling, or when macOS denies it,
the launcher uses Foundation's immediate termination request. An uncooperative
child cannot be safely force-stopped there. A terminal startup failure then
reports **mpv couldn’t be stopped** instead of waiting indefinitely; cancellation
still returns to idle and signaling errors are logged without target data.

## Recent launches and privacy

`UserDefaults` stores at most 25 recent launch batches under
`recentMPVLaunchesV1`, newest first. Each batch contains its complete ordered
resolved target list. An exact duplicate moves to the front rather than being
stored twice. Only this batch collection is read and written; obsolete
single-launch preference keys are ignored.

Malformed current-format batches are skipped independently, preserving other
valid records. A malformed or empty target invalidates its whole batch rather
than silently shortening its playlist. Malformed optional title sources do not
discard the batch.

Storage happens only after mpv accepts at least one target. Choosing any recent
entry uses the stored resolved values and moves the accepted batch to the front
after success, without duplicating it. Failed or canceled attempts preserve
history. Retry uses the same success-only update, including after validation
failure. If the user opens only a valid remainder, success stores that remainder
as its own batch rather than replacing the original batch. The 25-batch limit
still applies. **File → Reopen Most Recent** and its Command-R shortcut open
the complete newest batch through that same path. Reopen Most Recent remains
available during pending work and cancels that work before launching the batch.
The launcher lists every stored batch, newest first, below its action tiles. The
list scrolls in a panel that fills the space above the config-folder link whether
it holds rows or the empty-history hint. Four rows fit, and part of a fifth shows
when there is more history. Clicking a
row reopens it, and each row has a remove control and a context menu. With no history, that area instead explains that items
can be dropped anywhere in the window. No launcher row starts selected. Either
arrow key selects the newest row, then the arrow keys move the selection and keep
it in view. With a row selected, Return opens it, Backspace removes it and selects
the row that takes its place. Escape clears the selection and keyboard focus. Without
a selection, Return and Backspace do nothing. Clicking empty space or the title bar also clears the selection,
and it resets when another page replaces the launcher. A drop shows a full-window overlay
until the pointer leaves or the drop is released. **Clear History…** sits at the right of the
section heading while history exists. Each row shows a drive glyph for a
local item, a globe for a network item, or a stack for a batch. A batch row is
titled by its first item and subtitled with its item count. A single local row
is subtitled with its tilde-abbreviated folder, and a
titled network row with its redacted URL label. Every row
reserves two lines of height, so a row without a subtitle keeps the same
height and centers its title. The selected row
uses a purple highlight. A long episode title shortens its show name and
the text after the code separately, so the code stays visible; other long titles
shorten in the middle. Hovering over a row shows the complete title and
the submitted item's filename. Each row has a remove control
that appears on hover or keyboard focus, with a descriptive accessibility label.
An individual remove control forgets one batch. **Clear History…** asks for
confirmation; its **Clear History** button forgets all batches by removing the
history key. New input, the URL sheet, or the config-folder
interaction dismisses the confirmation without clearing. Clearing also deletes the obsolete
`lastMPVLaunchTarget` and `lastMPVLaunchTargets` keys, which can contain private
targets. The app never reads or migrates those keys.

Right-click or Control-click a row to open its context menu. **Open in mpv**
reopens the complete batch through the same success-only history update.
**Remove from Recently Opened** removes the complete batch through the existing
selection and keyboard-focus handling. Menu actions use the clicked row,
regardless of the keyboard selection. Opening or dismissing a menu does not
launch anything.

A single-target row offers **Copy URL** for a non-file URL or **Reveal in Finder**
for a local file or folder. A batch offers numbered target submenus in submitted
order, with the corresponding action inside each submenu. Menu labels retain
the existing privacy redaction. Local actions require an absolute path or an
absolute file URL with an empty or `localhost` host and no credentials or port.
Relative paths, tilde paths, and values without a URL scheme
have no target-specific action. Unsupported scheme-less values retain the
generic "Recently opened item" label. Empty targets and malformed URLs also
have no target-specific action.
Copy writes the exact stored URL as plain text, including credentials, query
parameters, fragments, percent encoding, and any `mpv://` wrapper. Reveal selects
the item in its containing Finder folder without resolving symlinks, including
broken symlinks. Both actions
leave the current page open and preserve history order and contents.

Local directory-entry checks run off the main actor only after a reveal request.
The caller waits at most five seconds. A filesystem call may remain blocked
after that timeout; further reveal requests report unavailability until that
check finishes or the app restarts. Only one check can remain outstanding.
A missing or unavailable item produces a dismissible error and stays in history;
a failed clipboard write also produces a dismissible error. A delayed reveal
result cannot open Finder or report an error after navigation, replacement input,
another target action, history removal/clearing, or shutdown. Current `.webloc`
entries contain their resolved URL and therefore offer Copy URL. Opening the
picker, URL sheet, or config-folder interaction clears recent-action errors and
invalidates pending reveals. Other alerts, including the clear confirmation,
prevent recent target actions.
Menus never read or resolve shortcuts.

The launcher's Dock menu lists recent files, folders, and URLs through the macOS
recent-documents list, including while the app isn't running. After mpv accepts
a batch, its items join that list with the first item on top. Failed and canceled
launches add nothing. macOS limits the list to its recent-items count, which is
10 by default, and omits items it can't find. Choosing an item submits it as a new
one-item batch, like **Open With**.

The list holds only files, so each listed URL has a private link file. A single
URL uses its **Recently Opened** label; a URL in a batch uses its own filename or
redacted URL label. Dock labels are limited to 64 characters and keep an episode
code. Local files keep their actual filenames. Link folders use mode `0700`, link
files use `0600`, and both are excluded from backups and Spotlight.

Removing a batch rebuilds the list from the remaining history, and
**Clear History** empties it and deletes every link file. Cleanup removes only
recognized link files inside private link folders. The Dock doesn't notice
renamed or deleted files, so the launcher can't change the list while quitting
after a handoff. At its next startup, it rebuilds the list if link files or Dock
entries differ from history. That applies updated labels, removes links that aged
out, and adds URLs from older history. A startup with a pending launch
does this after validation, before mpv starts, and **Retry** then uses the link's
URL.

The stored values are local but not redacted. They may include private paths,
URL query strings, fragments, credentials, or access tokens. Labels on the
**Recently Opened** list omit URL credentials, queries, and fragments.

Before normal handoff, the launcher observes mpv's `media-title`, `filename`,
the optional `user-data/media-identity` record, and individual display metadata
tags when available. It does not observe the
complete metadata map, so unrelated large comments and descriptions do not enter
the launch-monitoring socket. Unsupported tag observations do not fail a launch.
Recent labels use spaced hyphens between a show name and its episode code. Hyphens are conventional and use
less horizontal space. Input parsing still accepts hyphens and Unicode dashes.
Each row has one label, chosen in this order:

1. `fullTitle`, then `shortTitle`, from an
   [optional media identity record](#optional-media-identity-record);
2. a real title from mpv or the file; and
3. a cleaned filename.

Without a record, the launcher's local title resolver applies these rules.
Filenames are read with the grammar of TitleOracle, an mpv title script, so the
launcher labels a release name as TitleOracle would without that script
installed. TitleOracle's optional GuessIt hints are not used.

- Recognisable `S01E30` or `1x30` episode names become `Show Name - S01E30`.
  Filename separators are normalized and the trailing release details omitted.
  Words between the code and the release details are kept as the episode name,
  so `Show.S01E02.Pilot.1080p.WEB-DL.mkv` becomes `Show - S01E02 - Pilot`.
  A leading bracketed release group such as `[Group] Show 1x06` and a
  production-code bracket such as `[1ABC05]` after the code are omitted.
  A premiere year after the show name is shown in parentheses, so
  `Show.2021.S01E02` and `Show [2021] S01E02` become `Show (2021) - S01E02`. A
  show named only by a year, or a year after next year, keeps its original form.
  Repeated episode numbers and increasing episode ranges are retained as
  `S01E02E03` and `S01E02-E04`, including `1x02x3` and same-season `1x02-1x04`
  ranges. A positive version suffix such as `S01E02v2` is omitted. A leading
  `10x10` before a year is a title, a resolution such as `1920x1080` is release
  detail, and `S21 Edge` is not an episode code. Malformed continuations, ranges
  after repeated numbers, backward or equal-ended ranges, cross-season ranges,
  and separate episode markers keep their original label.
  Matching brackets around an episode marker are removed, and uppercase dotted
  initials such as `S.W.A.T.` survive filename separator cleanup.
- Text without a video extension can be a title rather than a filename. It
  supplies episode structure only when nothing, release details, or a spaced
  label follows the code. A complete `Show - S01E02 - Episode Name` title
  therefore supplies its own structure, even without a filename or TV tags, and
  history keeps the episode name. Spaced Unicode dash separators work too.
  Ordinary sentences that merely mention an episode code, and compact names such
  as `Show.S01E02.Pilot`, keep their label.
- A bare episode title can gain the show from a filename or metadata title with
  the same episode code, or from an explicit show tag. Conflicting complete
  season/episode evidence is not combined. Each available numeric tag must agree
  before an explicit show tag supplies a missing show; a single episode tag
  cannot confirm a multi-episode code.
- Explicit show, season-number, and episode-number tags can supply a label even
  when the media title is only an episode name, which then follows the code:
  `Show - S01E02 - Pilot`. A title that repeats the show contributes only the
  rest of its text, and a matching filename can supply the name instead. Tag
  availability varies by file.
- Otherwise, descriptive media titles (including movie years and punctuation)
  are preserved ahead of filenames. Ambiguous names keep the existing label.
- If a movie media title matches its filename's release name or a partially
  cleaned version, a safe embedded title takes precedence. Without an embedded
  title, the resolver uses the cleaned filename. Independent descriptive media
  titles retain their precedence. Stored source records receive these labels
  when displayed, without reopening the item or rewriting history.
  A spaced embedded release name is cleaned only if it resolves to the same
  movie title and year as the filename. Descriptive metadata such as
  `Movies in 4K` keeps its technical words; episode metadata cannot replace a
  matching movie label.
- Movie video filenames become readable titles, with recognised resolution,
  source, codec, audio, and release-group suffixes removed. For example,
  `Movie.Title.2026.1080p.WEB-DL.x265-GROUP.mkv` becomes `Movie Title (2026)`;
  yearless release names become `Movie Title`. A trailing year is formatted only
  with release evidence or explicit brackets. Plain numeric title words such as
  `Class.of.1984.mkv` stay part of the title. The suffix may include short numeric
  audio channel counts and one arbitrary alphanumeric group after a final hyphen
  or inside final brackets, as in `-GROUP`, `[GROUP]`, or `(GROUP)`.
  A final group joined with a dot or underscore is removed after a release year
  (`Movie.2020.BluRay.Remux.Group.mkv` becomes `Movie (2020)`). Without a year
  it also needs a source or codec tag and at least two release tags, so
  `The.BluRay.Experiment.mkv` keeps its title words.
  UHD, HDR10P, and HYBRID release tags are recognised.
  Known edition, language, and language-qualified subtitle labels are omitted
  within a fully recognised technical suffix. Such labels before the first
  technical token require a valid trailing year to establish the boundary;
  words in yearless titles such as `The.Extended.1080p.mkv` stay in the title.
  Bracketed technical tokens and counted language blocks such as `[2xUKR_ENG]`
  are supported. Bare `Sub` does not count as a subtitle label.
  Filename-derived release years range from 1888 through the current year plus
  one. Out-of-range numbers remain title text. Descriptive metadata retains its
  own years and punctuation.
  Other unknown suffix words stay intact. This also applies when mpv reports a
  filename as its title.
- A video filename that the grammar does not recognise, which TitleOracle would
  leave unchanged, keeps its words with separators cleaned. A trailing release
  suffix that starts at a resolution, source, or codec tag is removed, so
  `Movie.Title.1080p.mkv` becomes `Movie Title`. Names with a malformed episode
  code or a long hexadecimal hash keep their original label.

A single target can supply a missing filename; batches never combine their first
target with a title from a later accepted item. Without a usable source, the row
uses its filename or redacted target label. Captured titles may already contain
formatting applied by mpv or its scripts.

A row's hover text adds, after a blank line, the basename of the first stored
local target, including its extension. Folders and playlists use their own names, regardless of which
item mpv loaded inside them. A single network entry uses a safe captured
filename when available, otherwise a recognisable media basename from its URL.
A network batch uses its first submitted target's recognisable media basename,
without borrowing the filename of a later accepted item. Hover text omits a
filename that is missing or matches the title. Labels never require a network
request or a read of the target. Internet shortcuts retain their resolved URL
because the shortcut filename is not stored. Scrolling the list closes an open
tooltip; hovering shows the current row's again.

Single network rows show the label above the redacted target label, local rows
show their folder, and batches show their item count. URL/path-like title sources are discarded.
Descriptive slash titles such as `AC/DC: Live at Donington`
remain valid. Explicit path roots, backslash paths, relative media paths, and
compact paths with multiple slashes are rejected. Source title and filename
fields are single-line text bounded at 1024 characters, show names at 200, and
numeric fields at up to three digits. Structured labels accept seasons 0 through
99 and episodes 0 through 999.
Only recognised metadata fields are retained, never arbitrary comments or tags.
Final titles remain limited to 200 characters. For episode labels, a long show
name is shortened before the episode code, so the code remains visible within
that limit.

The stored optional source fields allow labels to be recomputed as formatting
rules evolve. Records contain targets and optional `titleSources`; the old
`title` field is ignored and is not written. Existing batches retain their
targets and order, but records without source fields may show less descriptive
labels. A single target with a recognisable media basename can supply missing
filename evidence. A batch's first target is never combined with a title
potentially obtained from a later accepted item.

These fields can contain private media names; removing the entry or clearing
history removes them too. The launcher makes no extra network request, does not
infer a show from neighbouring history, and delays handoff for title data only
during the bounded pending-record wait.
Successful reopening preserves an existing batch's captured title sources,
so weaker load-time reports cannot downgrade its label. New submissions can
refresh title sources. A new valid remainder records only its own accepted
item's sources, without borrowing titles from the original batch.

### Optional media identity record

An mpv script, such as a title lookup script in the user's mpv configuration,
can publish the mpv property `user-data/media-identity` as a map. The launcher
reads only three keys:

- `full`, a complete display name such as `Show - S03E03 - Episode Name` or
  `Movie (2020)`;
- `short`, a compact name such as `Show - S03E03`; and
- `pending`, true while a lookup that may still change the names is running.

Other keys are ignored. A missing, null, or non-map value means there is no
record, which is normal for a stock mpv configuration. The record follows the
same accepted-item rules as other title sources: a new playlist item clears it,
and only the first accepted item's record is stored. `full` and `short` are
stored as optional `fullTitle` and `shortTitle` source fields. They are
single-line text limited to 200 characters. Unlike other sources they may
contain `?`, `#`, and `@`, because canonical episode names such as
`Who Are You?` do. Values that look like URLs or paths are discarded. A pending
record can delay handoff by up to one second; see [Success](#success).

Rows show the stored `fullTitle` when present, then `shortTitle`, and otherwise
use the rules above. History stored before this record existed has no such fields
and keeps its local labels.

## Configuration folder behavior

**Open mpv’s config folder** targets `~/.config/mpv`:

- an existing directory is opened in Finder;
- a missing path prompts for permission to create the directory hierarchy;
- creation or Finder failures are shown in an alert; and
- an existing non-directory at that path is treated as missing, after which a
  creation attempt will fail and be reported.

The launcher does not read, write, or validate mpv configuration files.

## Bundle integration

`Info.plist` declares:

- macOS 14 as the minimum system version;
- an alternate Viewer role for a broad set of movie, video, audio, item, and
  data types;
- an alternate Viewer role for `.webloc` internet locations under the content
  types `com.apple.web-internet-location` and `com.apple.web-location`; and
- the custom `mpv` URL scheme plus the `http` and `https` web-link schemes.

The broad document declaration makes the app eligible for many **Open With**
requests; it does not imply mpv compatibility.

The separate internet-location declaration is what makes Finder routing work:
LaunchServices does not offer apps that claim only generic ancestors such as
`public.data` as handlers for stored-URL types like `.webloc`, even though
those types nominally conform to `public.data`. Only a specific declaration
makes the app appear in **Open With**, Dock-icon drops, and drag-to-Dock.
Both identifiers are declared because system versions differ on which one they
assign to `.webloc`; unknown identifiers are ignored. The rank stays
**Alternate** so double-clicking a `.webloc` still opens it in the default
browser, while **Open With → mpv Launcher** resolves the URL through the same
pipeline as a window drop.

The Dock accepts a browser link dragged onto the icon only because the bundle
claims the link's scheme. Document-type declarations alone never make the Dock
offer non-file URL or text drags; browsers accept them through their own
scheme claims. A dropped link arrives as an open-URL event, and the app forwards
its absolute URL into normal validation, which still requires a host for
HTTP(S). Claiming `http`/`https` adds the launcher as a candidate handler for
web links; it does not by itself make it the default browser.

The launcher passes a value such as `mpv://https://example.com/video` to mpv
unchanged. mpv 0.40 and newer define `mpv://` as a URL-handler protocol: mpv
strips the outer protocol and opens the remainder only when it is a safe network
URL. This keeps protocol safety in mpv rather than duplicating its rules in the
launcher. Older mpv versions do not support wrapped URLs.

Because the launcher validates and persists the submitted value, a successful
wrapped launch is stored in its `mpv://…` form for **Recently Opened**.

## Current non-goals and limitations

- The provided build and package are Apple Silicon-only. The local build has
  the linker's ad hoc signature; packaging signs the complete bundle ad hoc.
  Neither has a Developer ID signature or notarization. mpv must be installed
  separately. See [installation](../README.md#install-a-packaged-app) and
  [packaging checks](DEVELOPMENT.md#release-packaging-and-checks).
- There is no updater, installer, preferences UI, telemetry, or media playback
  engine.
- Helpers started with mpv's `run` command inherit mpv's standard streams, so
  their standard input is the launcher's end of the connection. A helper that
  reads standard input waits instead of reaching end-of-file, and one that writes
  to it sends commands to mpv. They never receive mpv's own connection
  descriptor.
- Startup command-line arguments are deliberately not accepted as media
  targets. Terminal automation should invoke mpv directly.
- Diagnostics include warning and error events emitted after mpv processes the
  launcher's log request, plus a bounded stdout/stderr tail when those events
  supply nothing; full debug output remains unavailable.
- Bare scheme-less web text is normalized only in explicit URL entry points.
- The app does not verify that a target's codec, site, directory contents, or
  playlist format is playable.
- Automated tests cover normalization and validation, `.webloc` parsing and
  bounds, mixed-batch decisions, history persistence, drop providers, launch
  outcomes, IPC parsing and diagnostics, and real child-process and connection
  success, failure, cancellation, and cleanup using a synthetic mpv helper.
  Optional smoke tests can exercise the installed mpv. Real playback, mpv's own
  protocol implementation, Finder, LaunchServices, system window detection, and
  most AppKit presentation remain manual checks.

## Regression checklist

When changing launch behavior, explicitly verify:

- Which entry points are affected?
- Does URL normalization remain scoped to explicit URL entry?
- Are all members of a batch still validated before process creation?
- Is target order preserved and is `--` still before user-controlled targets?
- Can one failed playlist entry still advance to a valid later entry?
- Is success based on an observed load rather than process creation alone?
- Do audio-only and no-window configurations still complete?
- Does cancel terminate only the pending mpv child?
- Are stored values written only after acceptance and clearable by the user?
- Does mpv still receive only its standard streams and its connection, with the
  launcher's copy on standard input, and are the 1 MiB message bounds intact?
- Do failures before mpv answers surface mpv's startup output without
  persisting it anywhere?
- Do `Package.swift` and `build.sh` still compile the same production sources?
- Were tests, this contract, architecture notes, and user-facing docs updated
  where their claims changed?
