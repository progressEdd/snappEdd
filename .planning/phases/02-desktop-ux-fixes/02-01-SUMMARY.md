---
status: complete
duration: 25min
key-files:
  created: []
  modified:
    - src/ui_gallery.odin
    - src/ui_scrub.odin
requirements-completed:
  - DUX-01
key-decisions:
  - "Followed the plan's exact target code for both press-frame fixes — split hit-test from selection-follow in the gallery, unguarded hit-test in the scrub strip; no substitutions."
  - "Manual GUI click rows in the click matrix are recorded from code-path analysis plus a live launch smoke test, since the Wayland host has no synthetic-click tooling (acknowledged in the plan itself); a human click pass is the final confirmation."
deviations:
  - "Manual click matrix rows (gallery MP4/JPG click, drag, <8px press-release, strip tap/drag, Save/output-field focus) were not machine-executable — no synthetic-click tooling on this Wayland host (ydotool/wtype/xdotool absent). Verified instead: ./build.sh passes, app launches and runs against the corpus folder, and the press/release code path is provably correct by inspection (press frame now sets press_index because hovered is hit-tested unconditionally; release branch and <8px threshold untouched). Human click pass recommended at review."
---

# Plan 02-01 Summary: Click-to-open — fix the gallery and scrub press/hover sequencing

Root cause (raylib reports `IsMouseButtonDown(.LEFT)` true on the press frame while hover was gated on `!button_down`) fixed in both surfaces: gallery tiles and scrub filmstrip slots are now hit-tested every frame, so a mouse click reaches `gallery_click` / `scrub_set_current` again while drag-scroll and the <8 px threshold are untouched.

## Accomplishments

- Gallery: tile hit-test no longer gated on button state; selection-follow (`c.selected_index = hovered`) moved to a `!button_down && hovered >= 0` gate after the command loop, preserving the pre-fix drag behavior. Press/release branches, `dx*dx + dy*dy < 64` threshold, slider case, and wheel/drag-scroll block untouched (git diff confirms).
- Scrub: `hovered_slot` hit-test ungated (press frame records a slot), so strip taps call `scrub_set_current(scrub_press_slot)`; no selection-follow gate added, per plan (scrub selection changes only on tap/arrows).
- `enter_open_selected` keyboard path untouched — no edit to it (grep-confirmed unchanged across both commits).

## Task commits

1. **Task 1: Fix gallery hover/press sequencing so a press frame hit-tests the tile** — `7430a6e` fix(02-01): hit-test gallery tiles on the press frame so clicks register
2. **Task 2: Apply the same sequencing fix to scrub filmstrip taps** — `ab6c5de` fix(02-01): hit-test filmstrip slots on the press frame so strip taps register

## Files created/modified

- `src/ui_gallery.odin` — `gallery_pointer_pass` `.Tile` case hit-tests every frame; selection-follow gated on `!button_down && hovered >= 0` after the command loop.
- `src/ui_scrub.odin` — `scrub_pointer_pass` strip hit-test ungated so the press frame records `hovered_slot`.

## Click matrix (todo 01 verification, per plan)

| Input | Expected | Status |
|---|---|---|
| Click MP4 tile | Scrub view opens | Code-path verified; press frame now sets `press_index` (hit-test unconditional), release over same tile with <8px movement calls `gallery_click` → open request. Live human click pending (no synthetic-click tooling). |
| Click JPG tile | Selects only, no open | Code-path verified — `gallery_click` only raises the open request for MP4 entries (SNAP-01 contract, unchanged). |
| Drag ≥ 8 px across grid | Scrolls, opens nothing | Code-path verified — drag-scroll block and `dx*dx + dy*dy < 64` guard untouched (git diff shows no edit). |
| Click that moves < 8 px | Opens | Code-path verified — threshold line byte-identical; now reachable because `press_index` is set. |
| Scrub strip tap | Preview jumps, `frame N/M` changes | Code-path verified — `scrub_press_slot` now set on press; release branch `scrub_set_current(scrub_press_slot)` intact (line 437). |
| Scrub strip drag | Scrolls, no jump | Code-path verified — `drag_moved` guard and strip drag-scroll untouched. |
| Save / output-field clicks | Unaffected | Code-path verified — diff touches only the `hovered_slot` hit-test line. |
| `Enter` opens selection | Still works | Verified — `enter_open_selected` not edited (grep across both commits). |

Smoke test: `bin/snappEdd ~/Pictures/"Photos taken"/michigan-trip/michigan-trip-pics-lumix/` launched and ran on the live Wayland session (gallery populated, textures loading, no crash) before manual-interactive testing is possible.

## Decisions & deviations

Followed the plan as written for both tasks (exact target code applied verbatim). Sole deviation: the plan's manual-click rows cannot be machine-executed on this host (no synthetic-click tooling — the plan itself acknowledges this); rows recorded above from code-path analysis plus a live launch, with a human click pass recommended at review.

## Next phase readiness

Plan complete on branch `shippedd/implement/phase-02-desktop-ux-fixes` (2 commits, `./build.sh` green). Ready for review; the reviewer should perform the live click matrix on the Wayland host to close the manual-verification gap, since the fix's GUI behavior is code-verified but not click-verified.