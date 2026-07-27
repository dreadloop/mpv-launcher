# MPV Launcher

A tiny native macOS launcher for opening files, folders, playlists, and URLs in
[mpv](https://mpv.io/). It stays out of the way: choose or drop something, and
the launcher closes once mpv accepts it.

## Requirements

- macOS 12 or newer
- Apple Silicon (the current build script targets `arm64`)
- [mpv](https://mpv.io/installation/) installed in Homebrew’s standard location
  or available on `PATH`
- Xcode Command Line Tools to build the app

## Build and run

```sh
./build.sh
open "MPV Launcher.app"
```

Move `MPV Launcher.app` to `/Applications` if you want it available system-wide.
Build the app locally; the script does not create a signed or notarized
distribution build.

## Use

- Pick one or more files or folders.
- Enter a URL, use the clipboard shortcut, or drag items onto the window.
  For normal web addresses, `https://` is optional.
- Use **Reopen Last** to repeat the last successful launch.
- Use **Open MPV Config Folder** to open or create `~/.config/mpv`.

The registered `mpv://` URL handler can wrap another URL, for example:

```sh
open "mpv://https://example.com/video"
```

## Privacy

MPV Launcher has no telemetry and makes no network requests itself. Network
playback is handled by mpv. **Reopen Last** stores the resolved file paths or
full URLs from the last successful launch in local macOS preferences; use the
trash button to clear them.

## Troubleshooting

- **MPV Not Found:** install mpv in `/opt/homebrew/bin` or `/usr/local/bin`, or
  add it to `PATH`.
- **A URL fails:** check that the address is complete and doesn’t contain spaces
  or other invalid characters.
- **Custom mpv behavior:** inspect your configuration with **Open MPV Config
  Folder**.
