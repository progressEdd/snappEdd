---
status: complete
duration: 42min
key-files:
  created:
    - src/frames.odin
    - src/ui_scrub.odin
    - src/cmd/framesmoke/main.odin
  modified:
    - src/app.odin
requirements-completed:
  - SNAP-02
  - SNAP-14
  - SNAP-15
  - SNAP-07 (second half — scrub keyboard/touch map)
  - SNAP-03 (in-app save wiring; pipeline itself landed in 01-03)
  - SNAP-04 (in-app save wiring — PANA lift gates every save)
  - SNAP-05 (output-folder field, typed path verbatim)
  - SNAP-06 (in-app next-free write via frame_output_name)
key-decisions:
  - "Sobel gradient differences are taken in `int`, not u8 — u8 arithmetic wraps at 255 in Odin dev-2026-12, which turned every negative gradient into a large positive and made horizon_tilt report garbage; the synthetic tiltunit harness caught exactly this"
  - "DEDUPE_MAX_HAMMING stays at the plan's default 6 — corpus dedupe collapses static clips to 1–10 uniques out of 30 without any loosening"
  - "Scrub session state (strip/uniques/badges/textures/current_unique/scroll/output field) lives as a package-level ScrubSession in ui_scrub.odin; the preview strip is borrowed from a new session-wide PreviewCache instance (app.odin) — no second decode path"
  - "Scrub custom elements are magic-tagged (SCRUB_PAYLOAD_MAGIC 'SCUB' as the first payload field) so app.odin's single draw dispatch routes them without touching gallery payloads; the scrub pointer pass runs from clay_begin_frame so main.odin keeps its single pointer-pass call site"
  - "Filmstrip scroll is app-owned (scrub.strip_scroll_x through clip.childOffset) — the proven 01-04 pattern; tap-to-jump uses an 8px drag threshold so drag-scroll and tap never fight"
  - "Save uses the TRUE clip frame index behind current_unique for the filename, lifts PANA APP1 before decoding (no EXIF ⇒ abort, never write EXIF-less frames), and every outcome lands in the status line — no dialogs"
deviations:
  - "Task 3 touched only ui_scrub.odin — src/save.odin needed no changes because the 01-03 pipeline (save_frame_jpeg / frame_output_name / splice_app1) was already complete; the task simply composes it"
  - "The gallery's build_scrub_stub remains in ui_gallery.odin as dead code — Task 2's file list is ui_scrub.odin + app.odin only, so the stub was left untouched rather than widening the commit"
---

# Plan 01-05 Summary: Scrub view — deduplicated filmstrip, level badges, save flow

The complete desktop loop now works: open an MP4 from the gallery, page through its DEDUPLICATED unique frames on a filmstrip with the most horizon-level frames badged, and save a chosen full-res frame with byte-identical camera EXIF — keyboard, mouse, and touch.

## Accomplishments

- Frame analysis (Task 1): `dhash`/`hash_dist`/`unique_frame_indices` collapse 30-frame clips to 1–21 uniques on the corpus (static clips → 1); `horizon_tilt` structure-tensor estimator validates on synthetic horizons (0°, ±5°, −8°, +12° all reported within 1°, vertical/flat → "no horizon"); `level_badges` picks ≤3 smallest-|tilt| frames per clip, all |tilt| ≤ 5°.
- Scrub view (Task 2): `scrub_root` tree — top bar (filename | typed output-folder field | Save), letterboxed preview, ~110px filmstrip of unique frames with accent `badge_dot`s, status line. Screenshots verified: P1020488 shows 7 unique tiles + 3 badges + selection outline; P1020473 (static indoor clip) shows a single tile, no badges. Arrows/Home/End/`s`/Esc mapped; strip taps and drag-scroll share the tap/drag threshold pattern from 01-04.
- Save flow (Task 3): frame 22 of P1020488 saved as `P1020488_f0022.JPG` into the source folder (empty field = default); re-save produced `f0023` with `f0022` byte-identical (sha256 checked); `/tmp` override landed `f0027` there. `exiftool`: Make=Panasonic, Model=DC-GF9, DateTimeOriginal 2026:05:31 18:45:36 — identical to the source clip. Error paths land in the status line (verified: unwritable dir → red "save: cannot open …", no dialog).
- framesmoke (Task 4): `bin/framesmoke <folder> 12` prints per-clip `raw/unique/badges/tilts`, exits 0; fails loudly on decode errors or dedupe regressions (30/30 unique with consecutive dHash-equal frames).

## Task commits

1. **Perceptual-hash dedupe + horizon-tilt estimation** — `bec5d3e` feat(01-05): dHash dedupe + structure-tensor horizon tilt with level badges
2. **Scrub view UI — preview, filmstrip, badges, controls** — `db8df3d` feat(01-05): scrub view — dedup filmstrip, level badges, preview, input map
3. **Save flow — full-res decode → EXIF splice → next-free write, output folder override** — `b2443da` feat(01-05): save flow — full-res decode, EXIF splice, next-free write, folder override
4. **framesmoke CLI — dedupe/badge validation over the corpus** — `cc16495` feat(01-05): framesmoke CLI — dedupe/badge validation over the corpus

## Files created/modified

- `src/frames.odin` — pure analysis: dHash (9×8 box-downscale gradient hash), `unique_frame_indices` (run-head dedupe, DEDUPE_MAX_HAMMING=6), `horizon_tilt` (Sobel → edge mask mag>30 → structure tensor → φ=½·atan2(2Sxy, Sxx−Syy), wrap into (−90°,90°], |tilt|>15° or degenerate tensor → 99 sentinel), `level_badges` (≤3 smallest-|tilt|, threshold 5°).
- `src/ui_scrub.odin` — scrub view: Clay tree (all grep-contract element names), session state, once-per-clip analysis cached with the preview strip, lazy per-slot texture upload (RGB24→RGBA via identity `scale_box`), pointer pass (tap-jump, drag/wheel scroll, Save hit-test, output-field focus), draw pass (letterbox, thumbs, selection, badge dots, field + caret), and the save flow composing the 01-03 pipeline.
- `src/cmd/framesmoke/main.odin` — headless corpus validation CLI (preview width 320; per-clip raw/unique/badges/tilts; non-zero exit on decode failure or dedupe regression).
- `src/app.odin` — session-wide `preview_cache` instance; `clay_begin_frame` dispatches to `build_scrub` + runs the scrub pointer pass; draw dispatch routes magic-tagged custom commands to `draw_scrub_custom`; `handle_scrub_input` full key map (arrows/Home/End/`s`/Esc/Backspace + output-field text input with its own Backspace/Enter/Esc semantics).

## Decisions & deviations

- **u8 wraparound bug (new dialect finding):** `u8 - u8` wraps in Odin dev-2026-12; the first `horizon_tilt` computed Sobel differences in u8 and reported +44–54° garbage on every corpus frame. Fixed by taking differences in `int`; the synthetic unit harness (scratch/tiltunit) now pins 0°/±5°/−8°/+12°/vertical/flat. Worth remembering for any future pixel math.
- **No runtime string concatenation** in this dialect (`s += "x"` is a compile error even with constants on one side) — status/tilt strings are built with `fmt.aprintf` re-assignment.
- **Pointer-pass placement:** scrub's pass runs inside `clay_begin_frame` (after EndLayout, before draw) rather than adding a second call in main.odin — same-frame semantics, narrower file footprint per the task list.
- **Deviations:** Task 3 required no `save.odin` changes (pipeline already existed — composition only); the 01-04 scrub stub is left as dead code in `ui_gallery.odin` to keep Task 2's commit within its declared file list; test artifacts written into the corpus folder during verification were removed afterwards.
- **Touch caveat:** touch events arrive as raylib mouse events (GLFW), so tap/drag share the verified mouse paths; raw touch/keys can't be synthesized headlessly, so those seams are verified at the state level (`scrub_set_current`, `scrub_save_current`) — the same constraint 01-04 hit, worked around there with action-dispatcher seams that scrub mirrors.

## Next phase readiness

- The full desktop loop (prompt → gallery → scrub → save) is functional and verified end-to-end; 01-06+ can build on the scrub view without touching `frames.odin` or the save pipeline.
- Android (01-07) inherits: the save flow is pure app-layer (no desktop deps beyond decode), `savesmoke` remains the on-device check pattern, and framesmoke gives on-device dedupe/badge validation for free.
- Known v1 limits (documented, not blocking): preview strips are cache-owned (scrub holds the only live reference while open), full-res save decode is synchronous (~100–300 ms freeze acceptable at 60fps idle), no EXIF-less fallback by design.