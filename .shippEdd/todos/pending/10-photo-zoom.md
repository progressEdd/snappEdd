---
name: photo-zoom
captured: 2026-12-29
what: "Zoom into photos — pinch on touchscreens, Ctrl+mousewheel (down = in, up = out), Ctrl+Plus/Minus"
severity: low
context: "New feature: photo-level zoom with touch and desktop bindings; today zoom only scales gallery tiles (Clay grid), there is no zoom-into-a-photo view with pan"
files:
  - src/ui_gallery.odin
  - src/ui_scrub.odin
---

## Problem

The only zoom today is the gallery tile zoom (`ZOOM_MIN`/`ZOOM_MAX` slider + keyboard, `src/ui_gallery.odin:60-62`) which rescales grid tiles — there is no way to zoom *into* a photo to inspect it, and no touch/desktop zoom bindings for that.

## Solution

Photo-level zoom with pan, driven by:

- **Touch:** pinch-to-zoom
- **Desktop:** Ctrl+mousewheel — wheel down zooms in, wheel up zooms out
- **Desktop:** Ctrl+Plus / Ctrl+Minus

Scope question for planning: which views get it (gallery single-photo view, scrub view frames, or both), and whether zoomed photos pan by drag.

## Research

- Code-verified (phase-02 worktree, `5293429`): existing zoom is tile-only — `zoom_min()/zoom_max()` + zoom slider in `src/ui_gallery.odin`; thumbs decode at fixed 192 px regardless of zoom (`src/photos.odin:127-130`), so a photo-zoom feature will need higher-res sources than the thumb cache serves (see sibling todo 07-preview-reload-cache).
- Phase 01 already committed to full touch + keyboard operability (SNAP reqs), so pinch is a parity expectation, not new surface.

## Decisions

none