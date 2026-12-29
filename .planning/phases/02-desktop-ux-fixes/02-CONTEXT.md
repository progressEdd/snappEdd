# Phase 02-desktop-ux-fixes Context

**Gathered:** 2026-12-28 — via `/skill:define`, promoted from todos 01–04

**GitHub parent:** #28
**Landing branch:** master
**Todos:** 01–04

## Goal

Deliver the four banked desktop-feedback todos: mouse click opens the scrub view, gallery scroll stops stalling, UI text becomes readable, and the window resizes with content reflow.

## Decisions

| # | Question | Decision | Why | Issue |
|---|----------|----------|--------|
| 1 | todo 01 — clicking an MP4 tile never opens the scrub view | Fix the gallery press/hover sequencing so a mouse click on an MP4 tile opens the scrub view; keep the <8 px drag-vs-click threshold and drag-scroll coexistence | promoted todo 01 (high), captured 2026-12-28 | #29 |
| 2 | todo 02 — scrolling across the gallery is super laggy | Make scroll independent of decode: measure the stall first, then move thumbnail decode off the scroll path (bounded worker / prefetch / LRU cap — mechanism chosen after measurement) | promoted todo 02 (high), captured 2026-12-28 | #30 |
| 3 | todo 03 — UI font is really hard to read | Raise baseline font sizes across gallery/scrub/prompt to a readable floor; spec change from 01-04's "caption font ≤ 12 px" (update that plan line when the fix lands so verify doesn't re-flag it) | promoted todo 03 (medium), captured 2026-12-28 | #31 |
| 4 | todo 04 — the app window does not resize | Root cause found: snappEdd never sets `FLAG_WINDOW_RESIZABLE`, and raylib forces `GLFW_RESIZABLE=FALSE` without it. Fix: `SetConfigFlags(FLAG_WINDOW_RESIZABLE)` before `InitWindow`; verify reflow on edge-drag | promoted todo 04 (medium), captured 2026-12-28; root cause resolved 2026-12-28 | #32 |
| 5 | Font fix approach: constants-only vs DPI-aware scaling | DPI-aware from the start — detect the display's content scale at runtime and multiply font sizes by it, so text is physically consistent across displays | settled in define grilling Q1, 2026-12-28 | #33 |
| 6 | DPI-aware scaling scope: whole UI vs text-only | Whole UI — tiles, spacing, and text all scale with the content scale together (physically consistent HiDPI; fewer tiles visible at once on HiDPI is accepted) | settled in define grilling Q3, 2026-12-28 | #34 |

## Constraints

- none — promoted todos

## Open questions

- none — frontier is clear (2026-12-28). All grilling questions settled: Q1 font approach (DPI-aware), Q2 resize root cause (app-side flag, resolved), Q3 DPI scope (whole UI).

### Resolved during grilling (kept for the record)

- **Q2 resize root cause — CORRECTED 2026-12-28.** An earlier XWayland/toolkit theory was wrong. raylib 6.2 `rcore_desktop_glfw.c:1506-1507` explicitly sets `glfwWindowHint(GLFW_RESIZABLE, GLFW_FALSE)` when `FLAG_WINDOW_RESIZABLE` is unset; snappEdd never calls `SetConfigFlags`, so the window is created non-resizable by omission. Fix: `rl.SetConfigFlags(rl.ConfigFlags.WINDOW_RESIZABLE)` before `InitWindow` (`src/main.odin:32`). The X11-only glfw linkage (nixpkgs `glfw-3.4`, ldd-confirmed) is real but is **not** the resize blocker. Reproduction (build + edge-drag) confirms.

## UI Spec

Settled 2026-12-28 (define grilling, UI-spec round). Polish bar = **fix + refine** (user answer): fix the bugs, scale the whole UI for DPI, and tidy spacing / typography / color wherever the fixes land — keep the existing Gwenview-style dark design, no full redesign. All surfaces already exist (built in phase 01); this phase adds none.

| Surface | Shape | Polish bar |
|---|---|---|
| Gallery (main screen) | Breadcrumb bar · virtualized thumbnail grid (filmstrip-bordered MP4 tiles + plain JPG tiles, filename captions) · zoom slider · "N images, M videos" status bar | Fix + refine — fix click / scroll / DPI-scale / resize-reflow; tidy spacing, typography, color where the fixes land; keep the dark design |
| Scrub view | Top bar (clip filename / output-folder field / Save) · letterboxed preview · deduplicated filmstrip with level badges · status line (save feedback, no dialogs) | Fix + refine — fix font / DPI / resize-reflow; tidy where the fixes land; keep the dark design |
| Folder prompt | Text-input field + "Open" button | Fix + refine — fix font / DPI; tidy where the fixes land |

## Banked research

Preserved verbatim from the promoted todos (they stay in `todos/pending/` until review's ship sweep graduates them).

### todo 01 — mp4-click-no-open

Root cause found by reading `src/ui_gallery.odin` (branch `shippedd/implement/phase-01-live-photo-v1`, not yet on master): tile hover is only updated when `!button_down` (line 423), but raylib reports `IsMouseButtonDown(.LEFT)` true on the press frame — so `hovered` stays -1, the press branch (443-447) never sets `press_index`, and the release branch (452) therefore never calls `gallery_click`. Mouse click is dead for tiles; keyboard `Enter` (`enter_open_selected`) works. Note: code lives on the phase implement worktree until the phase-end merge.

> Update 2026-12-28 (define): PR #24 merged — `src/` is on master now, so the root cause is live on the landing branch, not just the implement worktree.

### todo 02 — gallery-scroll-laggy

`src/photos.odin:208` carries the executor's own benchmark note: `decode_frame_full` ≈ 93–131 ms per MP4 clip (container open dominates), vs stb JPG loads much faster. With lazy decode of visible tiles (+1 screen margin), one scroll notch can enqueue many 100 ms decodes synchronously — consistent with "super laggy". Not yet profiled; the fix plan should measure before choosing the mechanism.

### todo 03 — font-hard-to-read

Sizes are constants/inline literals in `src/ui_gallery.odin` (`CAPTION_FONT :: 11` at line 48; 11–14 px literals at 242, 258, 348, 760-792) and `src/ui_scrub.odin` (12–13 px). The ≤ 12 px caption constraint comes from plan 01-04 Task 3 ("Dark theme: … caption font ≤ 12 px") — the implementation matches spec, so this needs a decisions-level change, not just a constant tweak.

### todo 04 — window-does-not-resize

Code read (implement branch): `src/main.odin` creates the window with `rl.InitWindow(1280, 800, "snappEdd")` + `rl.SetWindowMinSize(640, 400)` and calls `apply_window_size()` every frame; `src/app.odin:282-285` sets Clay layout dimensions from `rl.GetScreenWidth()/GetScreenHeight()` each frame, and the grid computes its viewport from screen width per layout pass. On paper resize is handled — so the failure is either environmental (WM/compositor), a raylib/GLFW flag issue, or something in the reflow path not yet identified. No reproduction yet.

> Update 2026-12-28 (define): the test host session is Wayland (`XDG_SESSION_TYPE=wayland`, `WAYLAND_DISPLAY=wayland-1`) — the X11-vs-Wayland branch of the reproduce step is settled: reproduce under Wayland.
