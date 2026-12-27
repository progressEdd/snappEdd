# Roadmap: snappEdd

## Overview

snappEdd is a cross-platform app for browsing Panasonic Lumix live photos and extracting frames from their motion files while preserving the source photo's EXIF data and file name — built because the GF9 names saved frames in a numbering order unrelated to the source. Development (planning, skills, dev log) lives on the progressEdd branch; master carries only the code needed to run the app. v1 targets Linux and Android with full touch and keyboard input.

## Next up

**⏭️ 01-live-photo-v1** — research-backed stack choice, v1 app on Linux + Android, and master reshaped into app-only code with a real README. Start it with `/skill:define`.

## Phases

- [ ] **Phase 01: live-photo-v1** — v1 app: browse GF9 live photos, extract a frame with the source photo's EXIF and file name, on Linux + Android; master becomes app-only code.

## Phase details

### Phase 01: live-photo-v1

- **Goal:** A first runnable version of snappEdd on Linux and Android that browses Lumix GF9 live photos, lets the user pick a frame from the motion file, and saves it as a JPEG carrying the source photo's EXIF data and file name — with master reshaped to contain only runnable app code plus a README explaining the project.
- **Depends on:** nothing
- **Requirements:** SNAP-01 … SNAP-15
- **Success criteria** (what must be TRUE):
  1. A user can point the app at a folder of GF9 camera files on Linux and on Android and browse the live photos found there.
  2. Saving a chosen frame produces a JPEG that carries the source photo's EXIF data and the source photo's file name.
  3. The app is fully operable by touch (Android) and by keyboard (desktop).
  4. master contains only the app code, build files, README, and LICENSE — planning and template scaffolding stay on progressEdd.

Plans:
- [ ] 01-01: Scaffold + runnable window — worktree at origin/00-experiments, Python scaffolding removed, Odin + raylib + Clay vendored, dark window builds on Linux
- [ ] 01-02: Decode module — libav FFI, decode-whole-clip to RGB24 strip, full-range yuvj420p preserved, preview cache
- [ ] 01-03: EXIF + save pipeline — PANA APP1 lift, stb JPEG encode, splice-after-SOI, `<base>_fNNNN.JPG` naming
- [ ] 01-04: Gallery — Gwenview-style grid, filmstrip-bordered MP4 tiles, JPG stills, zoom, counts bar, keyboard map
- [ ] 01-05: Scrub view — dHash unique-frame filmstrip, horizon-level badges, arrows/touch, save flow
- [ ] 01-06: Android build — NDK cross-compile, bundled LGPL ffmpeg, debug-signed APK
- [ ] 01-07: Android storage + full loop — FolderProvider, SAF tree pick/write, touch-only E2E on device
- [ ] 01-08: Ship prep — nix flake, README with the GF9 story, license/provenance, master app-only audit

## Progress

| Phase | Plans complete | Status | Completed |
|-------|----------------|--------|-----------|
| 01 `live-photo-v1` | 0/8 | Planned | — |

<!--
Conventions:
- Integer phases (1, 2, 3) are planned work; decimal phases (2.1) are urgent insertions.
- Phase numbering never restarts; completed milestones collapse into <details> blocks.
- Only /skill:review (ship) ticks boxes or edits history here.
-->
