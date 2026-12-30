---
name: date-grouping
captured: 2026-12-29
what: "Group videos (and photos) by date/time taken in the gallery"
severity: low
context: "New feature: the gallery is a flat folder scan; user wants date/time grouping like Fossify Gallery — the app already lifts DateTimeOriginal from the MP4's PANA EXIF payload, so the data exists"
files:
  - src/photos.odin
  - src/ui_gallery.odin
---

## Problem

`scan_folder` (`src/photos.odin:46-51`) lists a folder flat — JPGs and MP4s in one undated grid. For a camera-roll-scale folder (hundreds of clips across trips) the user wants entries grouped by when they were taken, the way Fossify Gallery presents a library.

## Solution

- Group gallery entries by date/time taken, with date headers between groups (Fossify-style).
- Source of truth per file: for MP4s, the lifted PANA EXIF `DateTimeOriginal` (already parsed for the save pipeline); for JPGs, their EXIF DateTimeOriginal; filesystem mtime as fallback.

## Research

- Code-verified (phase-02 worktree, `5293429`): `scan_folder` is flat, no time data on `Entry` today; but the save pipeline already parses full PANA APP1 EXIF including `DateTimeOriginal` (`src/exif.odin`, per README) — the decode-side machinery for MP4 dates exists and can be reused for grouping.
- Fossify Gallery as the reference implementation: https://github.com/FossifyOrg/Gallery/tree/main

## Decisions

none