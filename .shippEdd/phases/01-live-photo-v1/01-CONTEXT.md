# Phase 01-live-photo-v1 Context

**Gathered:** 2026-12-27 — via `/skill:define` grilling

**GitHub parent:** #1
**Landing branch:** master

## Goal

Ship a first runnable version of snappEdd on Linux and Android that browses Panasonic Lumix GF9 live photos, extracts a chosen frame from the motion file, and saves it as a JPEG carrying the source photo's EXIF data and file name — with master reshaped to contain only runnable app code plus a README explaining the project.

## Decisions

| # | Question | Decision | Why | Issue |
|---|-----------------------------------|-------------------|---------------------------|
| 1 | Framework direction | candidates open for research: Odin + Clay, Qt + Python, and other non-Electron/non-Rust stacks | user wants research-backed pick; headliners are Odin + Clay and Qt + Python | #2 |
| 2 | Platform scope for v1 | Linux + Android first; macOS/Windows/iOS later | v1 target | #3 |
| 3 | Input modes | both touch and keyboard, first-class | user requirement | #4 |
| 4 | GF9 live-photo layout | the app browses MP4 motion files (the "live photo"/source); camera-extracted frames land as JPGs under an unrelated photo sequence | confirmed from real files: one folder, 617 MP4 + 611 JPG, `P…` numbering independent per type — e.g. extraction `P1030498.JPG` from source `P1020803.MP4` | #5 |
| 5 | Saved-frame naming | source MP4 base name + frame marker, e.g. `P1020803_f0042.JPG` | keeps frames traceable to their source and lets multiple frames coexist | #6 |
| 6 | Landing branch / base | land on master; the work branches off `origin/00-experiments` (clean base, no template scaffolding) and master ends up containing only app code | avoids cleaning template junk out of master; python scaffolding (`pyproject.toml`, `uv.lock`, `sandbox.ipynb`) gets removed if the stack isn't python | #7 |
| 7 | EXIF semantics | lift the MP4's embedded `PANA` EXIF payload verbatim into the saved frame | byte-equivalent to the camera's own extractions — DateTimeOriginal, exposure block, everything | #8 |
| 8 | Output location | saved frames go into the source MP4's folder by default, with an option to pick a different output folder | keeps frames next to their source; configurable | #9 |
| 9 | v1 distribution | Linux: run from source (README instructions) + a nix flake/package; Android: a sideloadable APK | v1 keeps packaging light; nix is the user's preferred package channel | #10 |
| 10 | Stack pick | **raylib + Clay + Odin** — raylib (official Odin vendor binding) for window/input/render on Linux + Android, Clay (official Odin bindings in `nicbarker/clay/bindings/odin`) for layout; reference app: `joakin/odin-clay-raylib-example` | user chose it deliberately after research: building on Odin is the point; effort on UI plumbing + ffmpeg FFI + SAF accepted | #11 |
| 11 | Android build friction | accepted as part of decision 10 — v1 sideloads a personal APK; CI speed is not a concern | user ruling: Q2 moot under the chosen stack | #12 |
| 12 | Gallery shape | Gwenview-style thumbnail gallery: breadcrumb bar, grid of thumbnails with filenames, filmstrip-bordered video tiles, zoom slider, status bar with counts; shows **all media** in the folder (JPGs as stills, MP4s as clips) — only MP4s open into scrub view | user pointed at their Gwenview screenshot of the real corpus | #13 |
| 13 | Filmstrip content | filmstrip shows **deduplicated unique frames** — perceptual-hash dedupe of the clip's 30 near-identical frames; tap/click to jump, arrow keys step | 1 s clips are mostly repeats; unique frames are what a human actually picks from | #14 |
| 14 | Level-frame detection | v1 estimates horizon tilt per frame and badges the most level ones in the filmstrip (gradient/edge analysis) | user's actual workflow: photos "level out" — they want to pick level frames | #15 |

## Constraints

- No Electron.
- No Rust (Tauri is out unless the user changes their mind).
- v1 platforms: Linux and Android only — desktop-mac/win and iOS are future work.
- Works with touch and with keyboard.
- master must end up containing only the code to run the app (plus README/LICENSE); progressEdd is the development branch; the work roots at `origin/00-experiments`.
- Extracted frames must preserve the source photo's EXIF data and a file name derived from the source MP4's name.

## Facts (settled from the repo and real camera files)

- GF9 motion files: `P<NNNNNNN>.MP4` (~1 s, h264 3504×2336 @ 29.97 fps + AAC), stored in the same folder as stills; video and photo numbering sequences are independent, so the camera's on-device frame extractions get names unrelated to their source (e.g. source `P1020803.MP4` → extraction `P1030498.JPG`).
- Camera-extracted JPGs carry a full Panasonic EXIF block: `Make: Panasonic`, `Model: DC-GF9`, `DateTimeOriginal` matching the MP4's `creation_time` to the second, full exposure data (ISO, F-number, focal length, exposure time), 3504×2336 pixel dims.
- The source MP4 embeds that same metadata: `moov/udta/PANA` (vendor atom, ~131 KB) contains a complete embedded JPEG (`FFD8 FFE1`) with full EXIF — the app can read the camera's own EXIF payload straight from the source file.
- Sample corpus: `~/Pictures/Photos taken/michigan-trip/michigan-trip-pics-lumix/` (1228 files: 617 MP4 + 611 JPG).
- `origin/00-experiments` is a minimal uv/python template (pyproject.toml, uv.lock, sandbox.ipynb, README, one commit) — a clean base with no app code yet.
- The main checkout is on `progressEdd` (dev/planning branch); `master` still holds the old repo template.

## Open questions

- Decode path specifics for Odin: ffmpeg FFI vs bundled-ffmpeg subprocess on Linux/Android; full-range yuvj420p handling — parked on: planner + spike (settled facts: 30 frames/clip, yuvj420p pc-range bt709)
- Android SAF storage access via Odin's Java/NDK bindings (folder pick + write-into-tree) — parked on: planner (research settled the pattern: ACTION_OPEN_DOCUMENT_TREE + persistable permission)
- Carried defaults (raise in confirmation if wrong): never overwrite an existing output file — use the next free frame marker; the app browses MP4s and leaves camera JPGs untouched

## UI Spec

| Surface | Shape | Polish bar |
|---|---|---|
| Gallery (main screen) | Gwenview-style: breadcrumb path bar on top; thumbnail grid with filename under each tile; MP4 tiles get filmstrip borders, JPG tiles render as stills; zoom slider bottom-right; status bar "N images, M videos" bottom-left; click/tap MP4 → scrub view; keyboard navigation across the grid | functional and clean — dark theme, legible layout, sensible default window size; no animations, no branding beyond the app name |
| Scrub view | opened clip: large frame preview center; filmstrip of deduplicated unique frames along the bottom (tap/click jumps, arrows step); most-level frames badged; save button writes `<source>_f<NNNN>.JPG` with verbatim PANA EXIF; output folder defaults to source folder, changeable | same dark functional bar; save feedback = status line, no dialogs beyond output-folder choice |
| Folder pick | Linux: native directory dialog or typed path; Android: SAF tree picker (ACTION_OPEN_DOCUMENT_TREE + persistable permission) | functional, unstyled beyond platform default |

## Skipped plans

Deferred 2026-12-28 — user decision to focus on Linux desktop; Android revisited later as its own effort. Banked as todo `05-android-support-deferred`.

- **01-07** (Android SAF storage + full on-device flow + signed APK) — deferred entirely; depends on 01-06.
- **01-06** (Android NDK cross-build + bundled ffmpeg + APK) — tasks 1–2 complete and committed (arm64-v8a cross-compile, bundled LGPL ffmpeg 9.1, signed debug APK that installs/launches); task 3 (on-device decode smoke test) deferred with the Android follow-up.

Pending decision: **01-08** (ship prep: nix flake, README/LICENSE, master reshape, final acceptance) is gated on 01-07 but is mostly Linux/closeout work — decide whether to proceed Linux-only or defer it alongside Android.
