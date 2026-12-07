<img src="icon/icon-1024.png" width="160" alt="Mavka icon">

# Mavka

Named after Mavka, the forest spirit of Ukrainian folklore and heroine of
Lesya Ukrainka's *The Forest Song*, who comes alive through the sound of a flute.

A menu bar screen recorder for capturing on-screen videos with their **own** sound:
the audio is taken digitally from macOS (ScreenCaptureKit), never from the microphone
or the speakers, so room noise can't get in.

## Use

1. Open the page, start the video, put it full screen.
2. Press **⌃⌥⌘R** (Control-Option-Command-R). A red "● REC" badge flashes briefly.
3. Press **⌃⌥⌘R** again to stop, or let it stop on its own after the chosen duration.
   A green "● Saved" badge confirms the file is written.

Recordings go to `~/Movies/Mavka/` as `.mp4` (H.264 + AAC, native resolution, 60 fps).
In full-screen mode it records the display the mouse pointer is on.

### Recording only part of the screen

1. Press **⌃⌥⌘A** (or menu › Select Area…). The screen dims.
2. Drag a rectangle. Drag inside it to move it; drag outside to redraw it.
3. Press **Return** (or double-click inside) to confirm, **Esc** to cancel.
4. Press **⌃⌥⌘R** to record just that area. A red frame shows the area while
   recording; the frame is not in the video.

The area is remembered. Switch between **Record Full Screen** and
**Record Selected Area** in the menu. Turn on **Start Recording Right After Selecting**
to begin recording as soon as you confirm the area.

Menu bar icon options: duration (until stopped, 30 s … 1 h, or custom),
show/hide mouse pointer, start/stop sounds, open recordings folder, launch at login.

The REC/Saved badges and start/stop sounds are excluded from the recording.

## Build / install

```sh
./build.sh        # builds and installs ~/Applications/Mavka.app
open ~/Applications/Mavka.app
```

Needs macOS 15+ and the Xcode command line tools.

### DMG installer

```sh
./make-dmg.sh     # creates build/Mavka-<version>.dmg (Apple Silicon + Intel)
```

Open the DMG and drag Mavka onto Applications. The app is ad-hoc signed, not
notarized: on another Mac, the first launch needs right-click › Open (or
System Settings › Privacy & Security › Open Anyway).

## Permission

On first use, allow Mavka in **System Settings › Privacy & Security ›
Screen & System Audio Recording**, then quit and reopen it.
Because the app is ad-hoc signed, a rebuild may require re-enabling it there.

## Download page

`website/` is a static download page in the same arcade style as Tatko and Zhaba,
published at https://gauthiervasseur.github.io/mavka/.
On every push to `main`, the GitHub Actions workflow in `.github/workflows/pages.yml`
builds the DMG on a Mac runner (`./make-dmg.sh` fills `website/download/`) and deploys `website/`.
