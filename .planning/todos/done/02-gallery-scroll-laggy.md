---
name: gallery-scroll-laggy
captured: 2026-12-28
what: "Scrolling across the gallery is super laggy"
severity: high
context: "Main-screen usability complaint from the first real Linux desktop test; prime suspect is synchronous MP4 first-frame decode during scroll"
files:
  - src/photos.odin:177-232
  - src/ui_gallery.odin
---

## Problem

User feedback (2026-12-28): "the scroll across the gallery is super laggy." The gallery holds 1228 entries; scrolling pulls thumbnails for newly-visible tiles.

## Solution

Make scroll independent of decode: measure first (which stalls — MP4 first-frame decode, JPG load, or texture upload), then e.g. decode thumbnails off the scroll path (bounded worker / prefetch ahead of scroll direction / raise the LRU cap), keeping the placeholder-tile fallback for not-yet-decoded tiles. Target: no visible stall per scroll notch.

## Research

`src/photos.odin:208` carries the executor's own benchmark note: `decode_frame_full` ≈ 93–131 ms per MP4 clip (container open dominates), vs stb JPG loads much faster. With lazy decode of visible tiles (+1 screen margin), one scroll notch can enqueue many 100 ms decodes synchronously — consistent with "super laggy". Not yet profiled; the fix plan should measure before choosing the mechanism.

## Decisions

none
