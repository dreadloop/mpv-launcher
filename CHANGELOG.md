# Changelog

Notable user-visible changes to mpv Launcher. Entries for a release move here from
`Unreleased` when the version is prepared.

## Unreleased

- mpv Launcher can be installed with Homebrew: `brew install --cask dreadloop/tap/mpv-launcher`.

## 1.1.3

- Scrolling **Recently Opened** closes an open tooltip instead of leaving it showing another row's name.

## 1.1.2

- Launch errors, **Open URL…**, and other prompts now restore a minimized launcher window. Before, they stayed hidden, and **Open URL…** could stop responding.
- Canceled checks of items on an unresponsive disk no longer hold up later launches.
- **Recently Opened** redraws faster when it holds large batches.

## 1.1.1

### Recently Opened labels

- Episode names in release filenames are kept. `Show.S01E02.Pilot.1080p.WEB-DL.mkv` now shows as `Show - S01E02 - Pilot` instead of `Show - S01E02`.
- Dolby Atmos audio tags such as `DDPA5.1` and `DDA5.1` are recognized as release details, so they no longer end up in the title.
- Resolutions such as `1920x1080` and release groups written as `(GROUP)` or `{GROUP}` are removed with the other release details.
- Episode ranges read `S01E02-E04`, and single-digit forms such as `1x2` are read as episode codes. Existing history shows the new labels without being rewritten.
- Hover text puts a blank line between the title and the filename.

## 1.1.0

### Launcher and history

- The launcher is redesigned. **Recently Opened** now lives on the main screen as a scrolling list of 25 batches, with keyboard selection, **Clear History…**, and Finder actions. The separate history page is gone.
- Recent rows show one fuller label: an mpv script's canonical title, then a real title from mpv or the file, then a cleaned movie or episode filename.
- The Dock menu lists recently opened files, folders, and URLs.
- Holding Backspace removes only one row, Escape leaves the failure page and clears keyboard focus, and reopening **Open URL…** keeps your draft.

### mpv integration

- The launcher no longer overrides your mpv configuration. It watches mpv over a private connection, so an `input-ipc-server` socket set in `mpv.conf` now works in launched players.
- mpv started from Finder or the Dock runs in your home folder instead of `/`, so default screenshots and relative config paths work.
- A file that never gets a playable audio or video track is no longer reported as launched.
- A fast load with `track-auto-selection=no` is no longer missed, and an oversized message from an mpv script after a load no longer stops the player.
- Startup errors keep mpv's own output when it sends no log messages.

### Input and validation

- Local input must be an absolute path, a `~/` path, or a file URL. Relative paths such as `Movies/video.mkv` are rejected.
- Exact file paths are preserved, including names with leading or trailing spaces.
- Permission problems are reported as **Item isn’t readable**, and malformed URLs are rejected.
- `.webloc` files open only web, streaming, `mpv://`, and file links. Other link types show **Unsupported internet shortcut**; you can still open them by entering the URL in **Open URL…**.
- Batches of more than 4,094 items show an error instead of crashing, and failure messages no longer show URL credentials or tokens.

## 1.0.0

Initial release.
