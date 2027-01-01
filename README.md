# snappEdd

Browse Panasonic Lumix GF9 **live photos**, pick a frame from the MP4 motion
file, and save it as a JPEG that carries the source photo's EXIF verbatim and
a file name derived from the source.

## Why it exists

The GF9's live-photo handling breaks traceability. When the camera extracts a
frame from a live photo, it files that extraction into a **separate numbering
sequence** that has nothing to do with the source clip — a frame extracted
from source `P1020803.MP4` can land on disk as `P1030498.JPG`, with no way to
tell which motion file it came from. Across hundreds of clips the photo and
video sequences drift apart entirely, and the camera's extractions become
orphans.

snappEdd fixes the numbering at the source: every frame you save is named
`<source>_f<NNNN>.JPG` — for example, frame 42 of `P1020803.MP4` saves as
`P1020803_f0042.JPG` — so the frame is always traceable to its clip, and
re-saving never collides with an earlier save. Alongside the name, snappEdd
lifts the camera's **full EXIF** (DateTimeOriginal, the exposure block,
make/model) byte-for-byte from the MP4's embedded `PANA` payload and splices
it into the saved JPEG — the same metadata the camera would have written,
without the camera's numbering chaos.

## Features

- **Gwenview-style gallery** — shows *all* media in a folder: JPGs as stills,
  MP4s as clips with filmstrip-bordered video tiles; breadcrumb bar, zoom
  slider, and a status bar with image/video counts.
- **Scrub view** — open any clip to scrub its frames on a filmstrip of
  **deduplicated unique frames** (static clips collapse to a handful), with
  **horizon-level badges** marking the straightest frames.
- **Never-overwrite saving** — saves always take the next free frame number;
  existing files are never touched.
- **Keyboard + touch** — every action is reachable by keyboard; the gallery,
  scrubber, and save flow also work by tap, drag, and slider.

## Build & run on Linux

### From source

Dependencies: **Odin** (dev-2026-11 or newer; built and tested on dev-2026-12),
**raylib**, **ffmpeg** (libs for the decode FFI), and **clang** (Odin's C
backend). On NixOS the build script re-invokes itself inside
`nix-shell -p raylib ffmpeg clang` automatically.

```sh
./build.sh        # builds bin/snappEdd
./bin/snappEdd    # or pass a folder to open it directly: ./bin/snappEdd <folder>
```

### Via nix

```sh
nix run github:progressEdd/snappEdd    # build + run
nix develop                             # shell with odin, raylib, ffmpeg, clang, exiftool
nix build                               # package only → result/bin/snappEdd
```

## Android — coming soon

This v1 ships **Linux-only**. An arm64 Android build already exists (NDK
cross-compile, bundled LGPL ffmpeg), but on-device verification and SAF
storage access are deferred — Android support is in progress, and this README
will carry install instructions once the on-device smoke test passes.

## Controls

### Gallery

| Key | Action |
| --- | --- |
| ← / → / ↑ / ↓ | move selection (column-aware across the grid) |
| PageUp / PageDown | move a full screen of rows |
| Home / End | first / last entry |
| Enter | open the selected clip (MP4 → scrub view) |
| + / − | zoom tiles |
| Esc | back to the home page |
| j / k / h / l | selection moves — vim mode only (see below) |
| gg / G | first / last entry — vim mode only |
| w / b / e | jump between filename word groups — vim mode only |
| Space | toggle vim mode (status-line confirmation) |
| : | command palette (open-folder, save-frame, reset-zoom, quit) |

Click the **zoom pill** (bottom bar, left of the slider) to reset zoom to
default. The overlay scrollbar appears when the cursor reaches the right edge
or while scrolling — drag it, or click the track to jump.

### Home

| Key / input | Action |
| --- | --- |
| ↑ / ↓ | move selection across recent folders + files |
| Enter | open the selected folder / file |
| wheel | scroll the recent list |
| click | open a recent folder, recent file, or Places entry |

### Folder prompt

| Key | Action |
| --- | --- |
| (typing) | type the folder path |
| Backspace | trim the typed path |
| Enter | open the folder |

### Scrub view

| Key | Action |
| --- | --- |
| ← / → | step through unique frames |
| j / k | previous / next unique frame (same as ← / →) |
| h / l | previous / next clip in the folder |
| u / i | previous / next level frame (blue-dot marked) |
| Home / End | first / last unique frame |
| , / . | rotate counter-clockwise / clockwise |
| m | mirror |
| n | flip |
| s | save the current frame as `<source>_f<NNNN>.JPG` |
| Ctrl + wheel | zoom anchored at the cursor |
| middle-drag | pan the zoomed frame (hand cursor) |
| Shift + wheel | pan horizontally |
| Ctrl + Plus / Ctrl + Minus | zoom (keyboard) |
| Esc / Backspace | unwind zoom first, then back to the gallery |
| gg / G | first / last unique frame — vim mode only |
| Space | toggle vim mode |
| : | command palette |

Click the **zoom pill** (status bar, right end) to reset zoom to fit. A
magnifier lens shows while Ctrl+wheel zooming; a bird's-eye navigator appears
bottom-right whenever zoomed in — drag its viewport square to pan.

In the save flow's output field, typing overrides the destination folder;
Enter or Esc defocuses it. Vim keys and `:` are suspended while it has focus.

### Vim mode

Space toggles vim mode app-wide (the status line confirms). It layers extra
motions over the always-on keys: **gg** / **G** jump to first/last, and
**w** / **b** / **e** jump between filename word groups (gallery). The `:`
command palette (open-folder, save-frame, reset-zoom, quit) is available with
or without vim mode. Destructive and insert-mode keys are deliberately
unbound; the mode suspends inside text fields.

### Touch / mouse

Tap a tile to select it (tap an MP4 to open it), drag to scroll the grid or
the filmstrip, drag the slider to zoom, tap the on-screen buttons (Open, Pick
folder…, Home, Save), and click the zoom pill to reset zoom. Ctrl+wheel zooms
at the cursor, middle-drag pans, and Shift+wheel pans horizontally on pointer
devices; touch gets tap, drag-scroll, and pinch-zoom. The overlay scrollbar on
every vertical list reveals at the right edge and drags like a file explorer's.

## Third-party components & licenses

| Component | License | Notes |
| --- | --- | --- |
| [raylib](https://www.raylib.com) | zlib | vendored via the official Odin binding (`vendor/raylib`) |
| [Clay UI](https://github.com/nicbarker/clay) | zlib | official Odin bindings + prebuilt static lib (`vendor/clay`) |
| [stb_image / stb_image_write](https://github.com/nothings/stb) | public domain | JPEG decode/encode (`vendor/stb`) |
| [Odin](https://github.com/odin-lang/Odin) | zlib | language toolchain (not vendored) |
| ffmpeg | LGPL 2.1+ | linked dynamically on Linux; bundled dynamically on Android with the build script included (`scripts/build-ffmpeg-android.sh`, provenance in `vendor/ffmpeg-android/LICENSE-ffmpeg.md`) |

See `LICENSE` (snappEdd's own code) and `NOTICE` (vendored components).

## Development note

Planning and development history live on the `progressEdd` branch; `master`
carries only runnable app code.