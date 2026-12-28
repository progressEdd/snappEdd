---
status: complete
duration: 81min (attempt 2; attempt 1 interrupted mid-task-4)
key-files:
  created:
    - src/photos.odin
    - src/ui_gallery.odin
  modified:
    - src/app.odin
    - src/main.odin
    - .gitignore
requirements-completed:
  - SNAP-01
  - SNAP-13
  - SNAP-07 (first half — desktop keyboard/mouse map; second half lands with the 01-05 scrub view)
key-decisions:
  - "Scroll state is app-owned (AppState.grid_scroll_y) and rides into Clay through clip.childOffset — Clay's internal scroll containers only move the container under the pointer, and scrollPosition mutated between layouts is ignored; wheel, drag, and keys all drive one offset"
  - "Only the `if clay.UI(...)` form closes a Clay element; every childless element uses the empty if-body form (proven empirically with scratch/clayprobe)"
  - "The prompt-box overlay owns background + text + caret — Clay emits a custom command BEFORE the element's background rect, so a Clay-drawn background would cover typed text"
  - "Touch = mouse through raylib/GLFW: tap-to-click + drag-scroll is one code path for both input types (an 8px drag threshold suppresses the tile click)"
deviations:
  - "Attempt 1 was interrupted mid-task-4 (harness died, no error) — NOT a plan failure; attempt 2 resumed from its uncommitted work: reviewed, fixed, finished"
  - "Fixed three defects found while resuming: bare clay.UI() calls never closed elements (task-3 tree nested siblings inside images/spacers); draw_prompt_box ran in the pointer pass before BeginDrawing so its draws were erased; Clay's internal scroll ignored externally-mutated scrollPosition (replaced with app-owned offset via clip.childOffset)"
  - "No momentum scrolling — drag-scroll is direct, because Clay momentum requires UpdateScrollContainers, which conflicts with the app-owned offset (keyboard paging + headless verifies need that)"
---

# Plan 01-04 Summary: Gallery view — Gwenview-style grid, folder pick, keyboard + touch

Virtualized thumbnail grid over the full corpus (611 JPGs + 617 MP4s), typed-path folder pick, and one input map shared by keyboard, mouse, and touch — the desktop gallery the 01-05 scrub view inherits.

## Accomplishments

- Folder model (Task 1): scan/classify/count with last-used folder persisted in `~/.config/snappEdd/prefs`; corpus verifies 611 images / 617 videos.
- Thumbnails (Task 2): stb (JPG) / ffmpeg first-frame (MP4) decode → box downscale to 192px → LRU cache (cap 256). Worst cold decode 188.1 ms (< the ~200 ms/visible-tile bar); zero second-call decodes >1ms; 0 bad thumbs.
- Clay gallery layout (Task 3): breadcrumb bar, virtualized grid (±5 margin rows), status bar ("611 images, 617 videos"), zoom slider (tile width 96..384px, default 160), hit-test seams — 17 gallerycheck seams pass.
- Folder pick + input map (Task 4): typed-path prompt with error paths, arrows/Home/End/PageUp/PageDown/±zoom/Enter/Esc, wheel + drag scroll, slider drag, pick-folder button — keycheck all seams pass.
- Manual check (Task 2 acceptance): MP4 tiles show the decoded first frame — pixel-verified from a corpus screenshot: tile 0 (P1020473.MP4) has a wide luminance spread (real photo, not a flat placeholder) plus filmstrip bands (lum-10 band, lum-130 sprockets, top and bottom); the first JPG tile (P1020487.JPG) shows plain thumbnail pixels with no band. gallerydump logs textures decoded during layout.
- Only MP4s open (Enter/click) — JPG tiles stay gallery-only; no JPG writes outside `save_frame_jpeg` (grep-verified; app writes prefs only).

## Task commits

1. **Folder model — scan, classify, count** — `356d3c1` feat(01-04): folder model — scan, classify, count
2. **Thumbnails — stb/ffmpeg decode, box downscale, LRU cache** — `9dd7495` feat(01-04): thumbnails — stb/ffmpeg decode, box downscale, LRU cache
3. **Clay gallery layout — grid, breadcrumb, bars, zoom slider, hit-testing** — `0b37d17` feat(01-04): Clay gallery layout — grid, breadcrumb, bars, zoom slider, hit-testing
4. **Folder pick (typed path) + input map** — `fa3a610` feat(01-04): folder pick (typed path) + keyboard/touch input map

## Files created/modified

- `src/photos.odin` — folder scan/classify/count, `AppState` (entries, selection, tile_w, grid_scroll_y), prefs persistence.
- `src/ui_gallery.odin` — Clay gallery tree (breadcrumb / grid_scroll / status / slider / prompt), pointer pass (hover, click, slider drag, wheel + drag scroll), draw pass (thumbnails, filmstrip borders, selection outline, prompt overlay), scroll seams (`scroll_by`, `scroll_selection_into_view`, `clamp_scroll_y`), input seams (`gallery_key_action`, `gallery_click_semantics`, `pick_folder_action`).
- `src/app.odin` — main-loop glue; `open_folder` (resets scroll to top), `consume_open_request` (MP4-only gate), `handle_input` dispatch.
- `src/main.odin` — per-frame pipeline (pointer → input → Clay layout → pointer pass → draw); removed `Clay_UpdateScrollContainers` (scroll is app-owned now).
- `.gitignore` — `scratch/` (verification harnesses stay out of the branch).

## Decisions & deviations

- **Clay element-close semantics (new finding):** a bare `clay.UI(id)({...});` statement does NOT close the element — every following element nests inside it. Only `if clay.UI(id)({...}) { ... }` closes (binding `deferred_none`). All childless elements converted to the empty if-body form; the finding is documented in a code comment and reproducible via `scratch/clayprobe`.
- **Prompt rendering:** `draw_prompt_box` moved from the pointer pass (which runs before `BeginDrawing`/`ClearBackground` — its draws were erased) to the draw pass; the box draws its own background rect because Clay emits the custom command before the element background.
- **Scroll refactor (new finding):** Clay's `UpdateScrollContainers` only moves the container under the pointer, and mutating `ScrollContainerData.scrollPosition` between layouts is not applied to child geometry (both proven with gallerydump). Scroll became app-owned state (`AppState.grid_scroll_y`) fed through `clip.childOffset` each frame; wheel + drag-scroll live in the pointer pass, keys drive the same offset, virtualization and clamping read the same value, and `open_folder` resets it. Verified: scroll 2000px shifts tiles to exact row boundaries (rows 14..21, 130.67px pitch), overflow clamps to content−viewport, bars/slider stay fixed.
- **Deviations:** attempt 1 interrupted mid-task-4 and resumed from its uncommitted work (per fix instructions — not a plan failure); no momentum scrolling (see frontmatter); gallerydump gained optional scroll args (scratch-only, gitignored).

## Next phase readiness

01-05 (scrub view) inherits: the input-map seams (`gallery_key_action` + `handle_input` dispatch), the pointer-pass pattern (commands-driven hit-testing), the thumbnail cache (`thumb_for`), filmstrip-border rendering, and the open-request flow (MP4-only gate on the producer side; the scrub view extends the consumer). The gallery itself is fully usable over the corpus: keyboard grid nav, zoom, scroll, folder pick, and prefs persistence all verified by harnesses (gallerycheck 17 seams, keycheck all seams) plus screenshot pixel checks.