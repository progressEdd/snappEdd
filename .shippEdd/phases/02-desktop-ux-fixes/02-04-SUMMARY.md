---
status: complete
duration: 36min
key-files:
  created: []
  modified:
    - src/app.odin
    - src/main.odin
    - src/ui_gallery.odin
    - src/ui_scrub.odin
requirements-completed:
  - DUX-03
  - DUX-04
key-decisions:
  - "GetWindowScaleDPI() kept as the single scale source — probe showed (1.0, 1.0) on the Wayland host; the physical-size derivation (~1.08 from 3840x2160 px / 941x529 mm) is EDID noise, not a real HiDPI scale, so the fallback derivation was NOT adopted"
  - "Clay's u16-typed fields (fontSize, lineHeight, padding, childGap) take u16(ui(...)) wraps; rl.DrawRectangle sprocket widths take c.int(ui(...)) — hairlines (1-2 px borders, caret width) stay unscaled per plan"
  - "Wheel-scroll step scales with ui(60) but the 8 px drag threshold stays raw px — input contract, not layout (per plan)"
  - "SCRUB_PREVIEW_W :: 720 and THUMB_W stay unscaled — decode widths, not layout (per plan)"
deviations:
  - "Task 1: strconv.atof32 does not exist in this Odin build — used strconv.parse_f32_prefix(string(s)) for the SNAPPEDD_UI_SCALE env override instead (src/app.odin)"
---

# Plan 02-04 Summary: DPI-aware UI — content-scale sizing + readable font floors

Gallery, scrub, and prompt UI now scales as a whole unit with the display's content scale via a single `ui()` seam, and every font sits at a readable floor (captions 11→14 px, labels/status 12→15 px) — so todo 03's complaint is fixed even on the scale-1.0 test host, and DUX-04's physically-consistent-UI claim is verifiable via `SNAPPEDD_UI_SCALE`.

## Accomplishments

- **Scale detection with override** (`src/app.odin`): `ui_scale`, `ui(base)`, `detect_ui_scale()` honoring `SNAPPEDD_UI_SCALE` (clamped 1.0–3.0), falling back to `min(GetWindowScaleDPI().x, .y)` clamped to [1.0, 3.0]; wired in `src/main.odin` before `init_clay_app`. Android branch untouched (ui_scale stays 1.0).
- **Probe result (Task 1 acceptance)**: `GetWindowScaleDPI() = (1.0, 1.0)`; monitor physical 941×529 mm, pixels 3840×2160 → derived scale ≈ 1.0797. Judged EDID noise on Wayland, **not** a real HiDPI scale — kept `GetWindowScaleDPI()` as the single source (no physical-size derivation in shipped code).
- **Gallery + prompt** (Task 2): font floors raised per the decision-3 table (CAPTION_FONT 11→14, CAPTION_H 24→28, caption lineHeight 18→20, breadcrumb/status/Open button →15, prompt subtitle →16, prompt status →14, ext label →15); every layout constant routed through `ui()`; zoom state scales as a unit via new `zoom_min()`/`zoom_max()` seams (`slider_width`, `zoom_step`, key clamps, slider `t` mapping); `state.tile_w = ui(f32(ZOOM_DEFAULT))` in main. Grep contract clean: zero `fontSize = <literal>` and zero unscaled `SizingFixed(<literal>` in `src/ui_gallery.odin`. COLOR_* palette untouched.
- **Scrub view** (Task 3): clip name / Save → 15, status → 14, output-field text → 14; TOP_BAR_H, STRIP_H, STATUS_H, STRIP_TILE_W/H, STRIP_GAP, DOT_ROW_H, OUT_FIELD_W/H, badge dots, paddings, childGaps, and the filmstrip row's centered-tile padding expression all scaled; `strip_metrics` stride + end padding scaled; wheel step `ui(60)`; aspect-fit letterbox math left scale-free. `SCRUB_PREVIEW_W :: 720` unchanged. Grep contract clean.

## Task commits

1. **ui_scale — detect content scale, env override, ui() helper** — `c5f2919` feat(02-04): detect content scale with env override and ui() helper
2. **Readable font floors + whole-UI scaling — gallery and prompt** — `6fc5bc5` feat(02-04): readable font floors + whole-UI ui() scaling for gallery and prompt
3. **Whole-UI scaling — scrub view** — `5293429` feat(02-04): whole-UI scaling for scrub view — floors, ui() routing, letterbox invariant

## Files created/modified

- `src/app.odin` — `ui_scale`, `ui()`, `detect_ui_scale()` (env override + GetWindowScaleDPI fallback, clamped 1.0–3.0); added `libc` + `strconv` imports.
- `src/main.odin` — `ui_scale = detect_ui_scale()` before `init_clay_app`; `state.tile_w = ui(f32(ZOOM_DEFAULT))`.
- `src/ui_gallery.odin` — Pass-A font floors + Pass-B `ui()` routing over bars, grid, slider, filmstrip border, prompt box, folder prompt; `zoom_min()`/`zoom_max()` seams.
- `src/ui_scrub.odin` — floors + `ui()` routing over top bar, output field, Save, filmstrip band, status line; scaled strip stride/scroll/wheel; letterbox math untouched.
- Scratch (gitignored, not committed): `scratch/scaleprobe.odin`, `scratch/scrubshot.odin`, `scratch/scrublive.odin`, `scratch/gallerylive.odin`, `scratch/scrub-regress-{1.0x,1.5x}.sh`, `scratch/gallery-regress.sh` — probe + Xvfb/xdotool-driven live regression harnesses.

## Verification checklist (plan §Verification)

- [x] `./build.sh` exits 0; `grep -rnE 'fontSize = [0-9]' src/` returns nothing.
- [x] Default run (no override) at content scale 1.0: same 7-column geometry as master, but captions/bars visibly larger — side-by-side against a master-built binary (`/tmp/ui-master.png` vs `/tmp/ui-1x.png`: 11 px captions → 14 px, 12 px status → 15 px, identical tile layout).
- [x] `SNAPPEDD_UI_SCALE=1.5` screenshots prove fonts/tiles/spacing scale together: `/tmp/ui-1x.png` (7-col grid) vs `/tmp/ui-1.5x.png` (5-col grid, larger tiles/captions/bars/sprockets); scrub pairs `/tmp/scrub-1x.png` vs `/tmp/scrub-1.5x.png` (top bar, filmstrip tiles, status scale together; preview stays letterboxed).
- [x] Regression-checked at both 1.0× and 1.5× under Xvfb + xdotool against live harnesses:
  - zoom ± keys: 1.5× 240→336→576 (clamp = ui(384)) →480; 1.0× 160→256→384 (clamp)→320 — scaled ZOOM_STEP and clamps exact.
  - zoom slider drag: 1.5× pointer sweep drove tile_w 247.8→576 (clamped); 1.0× 160→370→240→109 across the track — `slider_width` mapping live.
  - wheel scroll: smooth per-notch steps, 1086 px @1.5× vs 724 px @1.0× (= same base stride × scale).
  - filmstrip: strip tap selected tile 3 at both scales (`current_unique=3`), selection scrolled into view.
  - save flow: output field typed `/tmp/snappEdd-save-test` at both scales; Save button click wrote `P1020488_f0022.JPG` (the tile-3 frame) to the typed dir with zero errors (`/tmp/scrub-{1.0x,1.5x}-regress.png` show status "Frame 23/30 · saved …").
- [x] 02-01–03 behaviors intact: click-to-open still opens (gallery tile click → Scrub at both scales, Escape returns); thumbnails still stream via the worker in live runs (no per-frame `ui()` stall — scroll steps constant); folder open/prompt path unchanged. Corpus restored/verified at 1228 files after all save tests; no test artifacts left in the corpus.

## Decisions & deviations

- **Scale source decision** (above): probe output recorded; `GetWindowScaleDPI()` retained.
- **Deviation (Task 1)**: `strconv.atof32` doesn't exist in this Odin build → `strconv.parse_f32_prefix(string(s))` (`src/app.odin`). Behavior identical for the override's purposes.
- **Deviation (Tasks 2–3, forced by Clay types)**: `fontSize`/`lineHeight`/`padding`/`childGap` are `u16` fields, so scaled sites use `u16(ui(...))`; `rl.DrawRectangle` sprocket widths use `c.int(ui(...))`. No behavioral difference — Clay only ever received whole-pixel values anyway.
- Observation (not a defect): at 1.5× in a 1280 px-wide window the scrub clip name (wrapMode None) can run under the output field; the resizable window reflows and this is a width-budget artifact, not a scaling error.

## Next phase readiness

Nothing blocking. The `ui()` seam is the single knob for any future density work; if Android density scaling is ever un-banked, `detect_ui_scale()` is the only place to extend. Review may proceed on the three commits above.