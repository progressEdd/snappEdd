---
status: complete
duration: ~55min
key-files:
  created:
    - scratch/stallbench/main.odin   # baseline bench harness (gitignored)
    - scratch/workercheck/main.odin  # worker collect-latency harness (gitignored)
    - scratch/qprobe/main.odin       # queue-pattern crash isolator (gitignored)
    - scratch/xthread/main.odin      # cross-thread alloc probe (gitignored)
    - scratch/delprobe/main.odin     # delete()-semantics probe (gitignored)
  modified:
    - src/photos.odin
    - src/ui_gallery.odin
    - src/main.odin
requirements-completed:
  - DUX-02 (todo 02) — gallery scroll no longer stalls per notch; thumb decode off the render thread
key-decisions:
  - "Worker done-list drain swaps the header out under the lock instead of snapshot+delete: this Odin build's delete() on a [dynamic] frees the buffer but leaves the header stale, so a later append would realloc freed memory (found via qprobe + coredump; delprobe confirms the semantics)."
  - "thumb_pending_clear rebuilds the map per completion — Odin maps have no single-key delete; same pattern as evict_thumbs_beyond_cap."
  - "Worker stop uses thread.destroy as join+free (create_and_start with self_cleanup=false)."
  - "workercheck opens a real raylib window so the timed thumb_worker_collect calls are genuine GPU texture uploads, not headless no-ops."
deviations:
  - "Plan sketch spellings adapted to this Odin build's actual API: sync.lock/unlock → sync.mutex_lock/mutex_unlock; struct fields comma-separated; delete_remove_front absent → manual shift + resize (the plan's own stated fallback). Semantics identical to the plan."
  - "Live-scroll verify constrained: this Wayland session has no synthetic-input tooling (no ydotool/wtype/xdotool), so scripted notch-scrolling was impossible. Substituted: 15 s live corpus run (stable, 79 thumbnails filled asynchronously, worker at ~150% CPU), SNAPPEDD_SHOT screenshot (gallery renders, placeholders = decode-in-flight look), grep proof the render path contains zero decode calls, and workercheck max single collect 0.66 ms (< 5 ms bar)."
  - "Task 1 baseline measured well above the 01-04 bench note (93–131 ms/clip): cold run worst single entry 641.4 ms, warm 259.4 ms — same conclusion, far past the 33 ms frame budget; worker mandatory."
---

# Plan 02-03 Summary: Scroll stops stalling — thumbnail decode off the render thread

Gallery scroll no longer decodes on the render thread: a bounded background worker
(THUMB_WORKER_CAP 128) does ffmpeg/stb decode + box-downscale, and the main thread only
uploads finished RGBA buffers per frame — the pre-fix worst scroll notch cost ~3.9–5.9 s
of synchronous decode; post-fix the render path contains zero decode calls.

## Accomplishments

- Quantified the stall: `scratch/stallbench` on the 1228-file corpus measured
  **worst-notch-ms 5868.1 (cold) / 3946.0 (warm)** and worst single-entry decode
  **641.4 ms (cold) / 259.4 ms (warm)** over the first 8 rows (56 entries at the
  default-zoom 7 columns) — every MP4 decode is multiples of the 16.7 ms frame budget,
  so the worker is mandatory (decision rule settled by measurement, per 02-CONTEXT 2).
- Split `decode_thumb` at the upload seam: `decode_thumb_rgba` (decode + scale_box, no
  upload — the worker's entry point) + `decode_thumb` (composes rgba + upload, kept for
  the scratch harnesses).
- Bounded worker machinery in `src/photos.odin`: `thumb_worker_start/stop/request/collect`,
  `ThumbRequest`/`ThumbResult`, mutex+cond queue, `THUMB_WORKER_CAP :: 128`, pending-set
  dedupe. Worker idles on cond_wait (no polling); decode_frame_full's per-call ffmpeg
  session makes it thread-safe; rgba buffers are allocated under the worker thread's
  context and freed by the main thread after upload.
- Wired the gallery: `thumb_for` is now cache-only (hit → LRU touch + texture; miss →
  nil, placeholder drawn); `build_gallery` enqueues every real tile via
  `thumb_worker_request`; `main` starts the worker before the loop and drains
  `thumb_worker_collect(&state)` every frame after the pointer pass.
- Found and worked around a real trap in this Odin build: `delete()` on a `[dynamic]`
  frees the buffer but leaves the header stale — the drain swaps the done-list out
  under the lock instead (isolated with `scratch/qprobe`, confirmed by `scratch/delprobe`).
- Regression-checked the intentionally-synchronous paths: scrub preview
  (`decodedump preview` → 30 frames, 640x426) and the save pipeline (`savesmoke` →
  saved frame with PANA APP1, 26110 bytes).

## Task commits

1. **Task 1: Measure the synchronous-decode baseline** — no commit (harness lives in
   gitignored `scratch/`; baseline numbers recorded above and in Decisions)
2. **Task 2: Thumbnail decode worker** — `179ea50` feat(02-03): bounded background thumb-decode worker, uploads stay on main thread
3. **Task 3: Wire the gallery to the worker — thumb_for becomes cache-only** — `c193589` feat(02-03): gallery renders cache-only, worker feeds thumbnails per frame

## Files created/modified

- `scratch/stallbench/main.odin` — baseline harness: per-entry decode ms + sliding
  3-row×columns worst-notch sum (gitignored).
- `scratch/workercheck/main.odin` — starts the worker, requests 40 corpus entries,
  loops collect + 2 ms sleeps; prints max single collect duration (gitignored).
- `scratch/qprobe/main.odin`, `scratch/xthread/main.odin`, `scratch/delprobe/main.odin` —
  debugging probes that isolated the stale-header delete() semantics (gitignored).
- `src/photos.odin` — `decode_thumb_rgba` split, worker machinery, cache-only `thumb_for`.
- `src/ui_gallery.odin` — `thumb_worker_request(c, c.entries[idx])` after each real-tile
  append in `build_gallery`.
- `src/main.odin` — `thumb_worker_start()` / `defer thumb_worker_stop()` around the frame
  loop; `thumb_worker_collect(&state)` per frame after `gallery_pointer_pass`.

## Decisions & deviations

- Drain-by-swap instead of snapshot+delete (Odin dev-2026-12 `delete()` leaves `[dynamic]`
  headers stale — use-after-free on the next append; core dump traced it, `delprobe`
  confirmed). Noted in code comments at both the collect and stop sites.
- Plan-sketch API spellings adapted to the toolchain (mutex_lock/unlock, comma struct
  fields, manual queue front-removal via shift+resize — the plan's stated fallback for
  the absent `delete_remove_front`).
- Live-scroll verification could not be scripted (no synthetic-input tooling on this
  Wayland session — same constraint 01-04 recorded). Evidence instead: app stable over a
  15 s corpus run with 79 thumbnails uploaded asynchronously by the worker;
  `SNAPPEDD_SHOT` capture shows the gallery with placeholder tiles (the decode-in-flight
  look, as designed); grep shows `LoadTextureFromImage`/`upload_rgba_texture` reachable
  only from `decode_thumb` and `thumb_worker_collect` (both main-thread), and `thumb_for`
  contains no decode call; `workercheck` max single collect **0.66 ms** (< 5 ms bar),
  40/40 resolved, all cached.
- Baseline numbers exceed the 01-04 note (93–131 ms) — cold page cache and this
  machine's ffmpeg open cost; the decision rule (single decode > 33 ms ⇒ worker
  mandatory) holds either way.

## Next phase readiness

Scroll-stall mechanism is gone from the render thread; the LRU cap (256) and negative
cache are unchanged and still bounded. Remaining phase work (02-04 and later plans)
can build on this branch. Watch item for any future plan touching thumbnails: never
`delete()` a `[dynamic]` and reuse it in this Odin build — swap or reassign after
delete. The worker's queue cap (128) drops requests beyond one screen+margin by design;
the next frame re-requests still-visible tiles.