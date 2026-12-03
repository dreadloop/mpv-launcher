# README image capture

How the README images were made, so they can be recaptured when the window changes.

| File | Size | Shows |
| --- | --- | --- |
| `launcher.png` | 680x780 (340x390 pt) | The launcher window with Open File, Open URL, Paste URL, and four Recently Opened items |
| `reopen.gif` | 820x500, 12 fps | The pointer moving over Recently Opened, choosing Sintel, and the movie opening in mpv |

## Ground rules

- Use only the fixtures below and a scratch copy of the app with its own preferences. Never capture a personal library, history, or account.
- Capture only the app's window with `screencapture -x -o -l <window id>`, taking the ID from `CGWindowListCopyWindowInfo`. Never capture the full screen.
- Start with the screen unlocked and leave the mouse and keyboard alone while frames are taken. Notifications and other windows can appear in the capture.
- Launch the app in the foreground. A window started in the background can render blank.
- Captures are Display P3. Convert them to sRGB with `sips -m "/System/Library/ColorSync/Profiles/sRGB Profile.icc" <file>` before compressing.

## Media

The items are open movies licensed CC BY, credited in the README:

- Sintel (2010), `sintel-2048-stereo.mp4` from archive.org
- Big Buck Bunny (2008), from download.blender.org/peach
- Elephants Dream, as the archive.org page URL

Put local files in `/Users/Shared/Movies` so their labels never show a home folder. Remove that folder afterwards.

## App

1. Build the app, copy it to a scratch folder, change its bundle ID to `dev.capture.mpvlauncher`, and sign the copy ad hoc.
2. Run the copy's executable directly with `HOME` and `CFFIXED_USER_HOME` set to a scratch home. Give that home an mpv config with an `autofit` size so the player window is predictable.
3. Seed Recently Opened before launch with `defaults write dev.capture.mpvlauncher recentMPVLaunchesV1 -data <hex>`. The value is a binary plist array of `{targets: [...], titleSources: {filename}}` records for Sintel (2010).mkv, the Elephants Dream URL, Big Buck Bunny (2008).mkv, and Pioneer One - S01E02.mkv, newest first.

## Still

Capture the window with `screencapture -x -o -l <window id>` with the pointer outside it. Convert to sRGB and compress with `pngquant --quality 85-98`.

## Animation

1. Hover needs real pointer events. Post HID `mouseMoved` events at x = 215 points in the window, stepping through y = 372 (outside the list), 302, 258, 215, and 170, with steps of 8, 4, 2, then 0 points as the pointer settles. Capture the window at each row's hover state, then put the pointer back.
2. Press Sintel through the Accessibility API. Capture 12 frames of the loading state, then 24 frames of the mpv window, which belongs to the managed `mpv.app` copy.
3. Composite each frame on an 820x500 `#2b2b30` canvas with the launcher scaled to 422 pixels wide. Use the hover capture for the row under the pointer, and overlay a 30-pixel pointer image.
4. Build it, then lengthen the final frame to 1.5 seconds:

   ```sh
   gifski --fps 12 --width 820 --quality 90 --motion-quality 100 --lossy-quality 85 -o reopen.gif frames/*.png
   ```

Afterwards, run `defaults delete dev.capture.mpvlauncher` and remove the scratch app, scratch home, and `/Users/Shared/Movies`.

## Before committing

- Look at every still and a contact sheet of each animation (ffmpeg `tile` filter) for names, home-folder paths, notifications, other windows, and the real pointer.
- Run `exiftool` on each image and confirm it carries no EXIF, XMP, or tool metadata.
- Keep each animation under about 5 MB, and update the README alt text if the content changed.
