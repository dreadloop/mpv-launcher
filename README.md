<p align="center">
  <img src="icon.png" width="112" alt="">
</p>

<h1 align="center">mpv Launcher</h1>

<p align="center">A home screen for mpv. For those allergic to terminals.</p>

<p align="center">
  <img src="docs/images/launcher.png" width="340" alt="The mpv Launcher window with Open File, Open URL, and Paste URL buttons above a Recently Opened list">
</p>

mpv Launcher is a small Mac window for opening files, folders, playlists, and
network URLs in [mpv](https://mpv.io/). It also lists what you opened recently,
so you can open it again with a click.

The app checks what you open, starts mpv as a separate process with your own mpv
configuration, and closes after mpv loads at least one item.

## Features

- Open one or many files or folders with a picker, Finder, or drag and drop.
- Open URLs from a text field or the clipboard; `https://` is added when the
  explicit URL input has no scheme.
- Resolve macOS `.webloc` internet shortcuts to web, streaming, and `mpv://`
  links before passing them to mpv.
- Send a valid multi-item batch to one mpv process as a playlist.
- Offer to skip invalid items when the rest of a batch is usable.
- Choose from 25 recently opened launch batches, with descriptive media titles
  and readable movie filename or show/episode labels when available. An mpv
  script can supply canonical names through an optional
  [media identity record](docs/PRODUCT_BEHAVIOR.md#optional-media-identity-record).
- Reopen the most recent launch directly.
- Open, or offer to create, `~/.config/mpv`.
- Report startup and load failures with recent mpv diagnostics, including
  mpv's own startup output when a launch fails before diagnostics connect.

## Requirements

- macOS 14 or newer
- Apple Silicon for the provided build and packaged app
- [mpv](https://mpv.io/installation/) installed in one of these locations:
  `/opt/homebrew/bin/mpv`, `/usr/local/bin/mpv`, `/usr/bin/mpv`,
  `~/.homebrew/bin/mpv`, or a directory on `PATH`
- mpv 0.33 or newer, and 0.40 or newer to open browser-style
  `mpv://https://…` links

Building from source also requires Xcode Command Line Tools with a Swift 6
compiler. Running the Swift Testing-based test suite requires a current full
Xcode installation. Neither is needed to use a packaged app.

## Install a packaged app

To install with [Homebrew](https://brew.sh), which also installs mpv if it is missing:

```sh
brew install --cask dreadloop/tap/mpv-launcher
```

To install without Homebrew:

1. Install mpv separately. The app ZIP does not include it.
2. Download the app ZIP and its accompanying `SHA256SUMS` into the same folder.
   In Terminal, change to that folder and verify the download:

   ```sh
   shasum -a 256 -c SHA256SUMS
   ```

3. Double-click the ZIP in Finder, then move `mpv Launcher.app` to
   `/Applications` and open it.

The packaged app is ad hoc signed, without a Developer ID certificate or
notarization. macOS may block its first launch. If you trust the download,
attempt to open it, then use **System Settings → Privacy & Security → Open
Anyway** if that option appears. See
[Apple's instructions](https://support.apple.com/en-us/102445).

## Build and install

From the repository root:

```sh
./build.sh
open "mpv Launcher.app"
```

The script creates `mpv Launcher.app` in the repository. Move that bundle to
`/Applications` if you want it available system-wide or in Finder's **Open
With** menu.

The build is:

- compiled for `arm64-apple-macosx14.0`;
- optimized;
- assembled directly with `swiftc`, rather than through an Xcode project; and
- ad hoc linker-signed, with no Developer ID signature or notarization.

For a ZIP with a signature covering the complete bundle, use the packaging
command below.

## Package a download

From the repository root:

```sh
./package-release.sh
```

The command reads the version and build number from `Info.plist`, builds a fresh
app, signs the complete bundle ad hoc, and verifies it after ZIP extraction.
It produces a versioned ZIP and `SHA256SUMS` under Git-ignored `dist/`. For
version `1.1.3`, the files are:

```text
dist/v1.1.3/mpv-launcher-1.1.3-macos-arm64.zip
dist/v1.1.3/SHA256SUMS
```

Packaging uses macOS's installed tools and does not register its temporary app
with LaunchServices or upload anything. See
[release packaging and checks](docs/DEVELOPMENT.md#release-packaging-and-checks)
before sharing a download.

## Use

| Action | Control | Shortcut |
| --- | --- | --- |
| Choose files or folders | **Open File…** or **File → Open File…** | <kbd>⌘O</kbd> |
| Enter a URL | **Open URL…** or **File → Open URL…** | <kbd>⇧⌘O</kbd> |
| Open a URL from the clipboard | **Paste URL** or **File → Open URL from Clipboard** | <kbd>⌘U</kbd> |
| Reopen a recent launch | Click a row under **Recently Opened** | — |
| Reopen the most recent launch | **File → Reopen Most Recent** | <kbd>⌘R</kbd> |
| Copy a recent URL or reveal a local item | Right-click or Control-click a Recently Opened row | — |
| Forget recent launches | Hover a row and click its ×, or use **Clear History…** above the list | — |
| Reopen a recent file, folder, or URL | Right-click the launcher's Dock icon, then choose the item | — |

![Clicking a Recently Opened movie, the loading screen, and the movie playing in mpv](docs/images/reopen.gif)

Video shown: [Sintel](https://durian.blender.org/), © Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).

You can also:

- drop files, folders, or links on the launcher page;
- use **Open With → mpv Launcher** in Finder;
- drag a link from a browser address bar onto the launcher's Dock icon; or
- click **Open mpv’s config folder** to reveal `~/.config/mpv`. If the directory
  does not exist, the app asks before creating it.

Right-click or Control-click a **Recently Opened** row to open its batch, copy
a URL, reveal a file or folder in Finder, or remove the batch from history.
A successful reopen moves the batch to the top of the list and keeps its stored
title sources. Failed or canceled
attempts preserve its position. Rows show the fullest useful name: an mpv
script's title, then a real title from mpv or the file, then a cleaned filename
such as `Show - S01E02` or `Movie (2020)`. Long names shorten without hiding an episode code, and
hovering over a row shows the whole name and the filename. Network entries
without a useful name keep a redacted URL label.
For a batch, each target has a numbered submenu
in its original order.
**Copy URL** copies the complete stored URL, including any credentials, query
parameters, fragments, or `mpv://` wrapper. **Reveal in Finder** selects the
item in its containing folder, including a broken symlink. If the item is missing
or unavailable, the app reports the problem and keeps the history entry.

The loading screen remains visible until mpv reports a loaded target and the
launcher completes handoff. For video, the launcher normally closes as soon as
mpv's window appears. Audio-only media or configurations that suppress the video
window use a short fallback after mpv confirms the load. If an mpv script reports
that it is still looking up the item's canonical name, the launcher waits up to
one more second for it. The loading screen first
says "Preparing launch…". It can then report reading dropped items, input checks,
the mpv connection, media loading, and the final handoff when those
stages last long enough to show. It does not estimate playback progress or
remaining time. Cancel stays responsive during validation and loading.

The launcher's **Recently Opened** list is hidden during validation and player
startup. Cancel the launch to return to it. **Reopen Most Recent** (Command-R) replaces pending work with the newest
stored batch.

### Accepted input

mpv Launcher checks that local paths exist and are readable. It does not decide
whether mpv supports a particular file, directory layout, playlist, codec, or
URL service; mpv remains the authority on media compatibility.

URLs entered in the URL sheet or read from the clipboard are trimmed and gain
an `https://` prefix if they do not already have a scheme. Other entry points
must already provide a complete URL, including URL text dragged from another
app.
Qualified hostnames and `localhost` with a numeric port, such as
`example.com:8443/video`, also gain `https://` in explicit URL input.

For a mixed batch, the app lists the invalid items and asks whether to open the
remaining valid ones. Once handed to mpv, the batch follows mpv's normal
playlist behavior, including advancing past an entry that fails.

The app bundle registers the `mpv://` custom URL scheme for browser integrations.
For example, `mpv://https://example.com/video` is passed unchanged to mpv.
Starting with mpv 0.40, mpv safely removes the wrapper and opens the nested
network URL. Older mpv versions do not support this protocol.

The player appears as **mpv** in the Dock. **Show in Finder** reveals a small
managed `mpv.app` under `~/Library/Application Support/MPV Launcher Players/`.
Automatic recovery can instead use the sibling `MPV Launcher Recovery Players` folder.
It links to your installed mpv; it is not a second installation. This gives
macOS a separate player identity while retaining monitored startup and Cancel.

## Privacy

mpv Launcher contains no telemetry and makes no network requests itself.
Network access and playback are performed by the separate mpv process.

After mpv accepts a launch, the app stores up to 25 complete resolved target
lists and bounded title-source fields in local macOS
preferences for **Recently Opened**.
That data can contain local file paths or full URLs, including private query
parameters or tokens. Visible recent-launch labels omit URL credentials,
queries, and fragments. Remove one entry from the **Recently Opened** list, or
use **Clear History…** above it to remove the entire history. Labels use captured
title sources when available, otherwise a filename or redacted target label.
Older title-only metadata is ignored.

Accepted files, folders, and URLs also appear in the launcher's Dock menu through
the macOS recent-documents list. For each listed URL, the app keeps a small
private shortcut file containing the full URL in
`~/Library/Application Support/MPV Launcher Recent Links.noindex`. Those files
are excluded from backups and Spotlight. Removing an entry or clearing history
updates the list and deletes shortcuts that are no longer needed.

While a launch is pending, mpv Launcher keeps a small in-memory tail of mpv
warning and error messages. It displays that text only if the launch fails and
does not save it. Startup stdout/stderr also use bounded in-memory capture; unusually
large bursts can lose diagnostic output. Diagnostic text can still contain
private paths or URLs. See [recent-launch privacy](docs/PRODUCT_BEHAVIOR.md#recent-launches-and-privacy)
for display-title handling.

## Troubleshooting

### mpv is not found

Install mpv with Homebrew or make sure the executable is in one of the locations
listed under [Requirements](#requirements). GUI apps often inherit a smaller
`PATH` than your interactive shell, which is why the common Homebrew locations
are checked explicitly.

### A URL is rejected

Use **Open URL…** or **Paste URL** if you want the app to add
`https://`. URLs delivered through other entry points need a scheme. HTTP(S),
FTP(S), RTMP, and RTSP URLs also need a host name.

### mpv starts but the launcher reports a failure

mpv Launcher watches mpv over a private control connection to see whether an
item loads. The app reports a failure if mpv does not answer on that connection
within five seconds, if the connection closes before an item loads and mpv does
not exit within five seconds, if every playlist entry fails, or if mpv exits
before accepting an item. When available, recent mpv warning and error messages appear in the
selectable details area, and failures from before that connection include the
last part of mpv's startup output instead. These details may identify
configuration, yt-dlp, network, format, or codec problems. If no diagnostic text
appears, check your mpv configuration and try the same item directly with mpv.

### Couldn’t prepare mpv

The launcher automatically bypasses damaged bundle slots and, if necessary, tries
`~/Library/Application Support/MPV Launcher Recovery Players/` after the normal
`MPV Launcher Players` folder. Recovery is silent and retains mpv's identity.
This error appears only when neither location can supply a verified bundle.
Details summarize unusable locations and underlying errors. Check permissions or
free space as appropriate; deleting bundles does not fix an inaccessible parent
folder or a broken mpv installation.

Damaged bundles are left untouched. Each location supports the normal slot plus
32 recovery slots for each executable/metadata fingerprint. Existing Dock pins
to damaged bundles may need repinning to the recovered player.

Old slots and hidden staging folders left by a crash are not automatically deleted.
They contain no media, history, or mpv configuration. For optional manual cleanup,
quit all players first, then remove affected slots from either storage folder.
Removing a slot can invalidate Dock pins. **mpv couldn’t start** instead identifies
an unusable executable or a failure to create the actual player process.

### Finder does not show the app

Move the built bundle to `/Applications` and launch it once. If no copy is installed
there, rebuilding also registers the build with LaunchServices. The document registration is
broad, and `.webloc` shortcuts appear under **Open With → mpv Launcher** after
that registration; mpv still determines whether a resolved target is playable.

## AI use

This project was written entirely by AI. I made most of the product and design
calls, but I haven't read or written a single line in this repo... except this one.

## License

mpv Launcher is available under the [MIT license](LICENSE). Built apps include
the same license in `Contents/Resources/LICENSE`. mpv is installed separately
and retains its own license.

## Project documentation

- [Product behavior](docs/PRODUCT_BEHAVIOR.md) covers the user-visible contract and
  regression checklist
- [Architecture](docs/ARCHITECTURE.md) explains launch flow, component boundaries,
  lifecycle, security, and persistence
- [Development](docs/DEVELOPMENT.md) lists setup, build/test commands, manual
  checks, and release hygiene
- [Changelog](CHANGELOG.md) lists user-visible changes per release
- [Contributing](CONTRIBUTING.md) explains how to report bugs, suggest ideas, and
  propose code
- [Security policy](SECURITY.md) explains how to report a vulnerability privately
- [AGENTS.md](AGENTS.md) contains repository-specific operating instructions for
  coding agents

The implementation is the final authority. If behavior changes, update the
relevant documentation and tests in the same change.
