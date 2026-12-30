---
name: preview-reload-cache
captured: 2026-12-29
what: "Previews reload on every window resize and render super pixelated — cache decoded textures and question whether raylib should own photo loading at all"
severity: medium
context: "An LRU thumb cache already exists (THUMB_CACHE_CAP=256) yet resize still triggers full texture reloads per the run log; thumbs decode at a fixed 192px so zoom upscales them — pixelation is likely decode-resolution, not upload"
files:
  - src/photos.odin
  - src/ui_scrub.odin:111
  - src/app.odin:305
---

## Problem

Three linked complaints from running the app:

1. **Resize reloads everything.** Every window resize re-decodes/re-uploads previews — the run log shows a stream of fresh texture loads (`INFO: TEXTURE: [ID 46] Texture loaded successfully (192x128 | R8G8B8A8 | 1 mipmaps)`, IDs climbing), meaning the existing LRU cache is not serving the resize path.
2. **Previews are super pixelated.** Thumbnails are decoded once at a fixed `THUMB_W = 192` px and the code explicitly documents "Zoom scales the *tile* (Clay element + drawn rect), never the decode" (`src/photos.odin:127-130`) — so any tile drawn larger than 192 px is a straight GPU upscale of a 192 px buffer.
3. **Architecture doubt.** The user questions whether raylib should be doing photo loading/texture management at all: raylib should own the app window; image decode/cache policy looks like app-level machinery being pushed into the wrong layer.

## Solution

- Diagnose why resize misses the cache: the cache (`c.thumbs`, LRU via `evict_thumbs_beyond_cap`, `src/photos.odin:475-490`) exists — find what the resize path (`apply_window_size`, `src/app.odin:305`) actually invalidates or re-requests, and make resize a pure relayout over cached textures.
- Fix pixelation at the source: either decode thumbs at a resolution that serves the max zoom tile (memory-bounded, e.g. zoom_max × 192), or keep a second full-res texture for the scrub/saved views — decide after measuring what "pixelated" costs at current zoom ranges.
- Study Gwenview's thumbnail + rendering architecture as the parity reference for how a mature gallery separates decode/cache from the windowing layer, then re-evaluate whether the raylib texture path for photos should be thinned to "window + blit cached surfaces".

## Research

- Code-verified (phase-02 worktree, `5293429`):
  - `src/photos.odin` — thumb pipeline: `decode_thumb_rgba` + box-downscale to `THUMB_W=192` (`:127-130, :208-242`), worker-thread decode (02-03, `THUMB_WORKER_CAP=128`), LRU texture cache `c.thumbs` capped at `THUMB_CACHE_CAP=256` (~25 MB, `:132-133`), upload via `upload_rgba_texture` (`:292-304`).
  - `src/ui_scrub.odin:111` — scrub view unloads its textures on close (separate lifecycle from the gallery cache).
  - Nothing in `src/` clears `c.thumbs` on resize — yet the log shows climbing texture IDs, so the reload trigger is elsewhere (tile-size-dependent requests, or the log's build differing from this tree — confirm against the exact build under test).
- Run log evidence (user-provided, 2026-12-29): repeated `INFO: TEXTURE: [ID 46/47] Texture loaded successfully (192x128 | R8G8B8A8 | 1 mipmaps)` interleaved with ffmpeg edit-list warnings and a swscaler range warning. Note: the `INFO: TEXTURE:` string appears nowhere in this repo's source or vendored raylib bindings — it comes from the runtime raylib build in use.
- Gwenview repo to study: https://github.com/kde/gwenview

## Decisions

none