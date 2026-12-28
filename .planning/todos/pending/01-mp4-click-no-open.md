---
name: mp4-click-no-open
captured: 2026-12-28
what: "Clicking an MP4 tile in the gallery does not open the scrub view (mouse click never registers)"
severity: high
context: "Core loop broken for mouse users — keyboard Enter still opens; root cause located in the gallery pointer pass on the implement branch"
files:
  - src/ui_gallery.odin:423-459
  - src/app.odin:274-279
---

## Problem

User feedback (2026-12-28, Linux desktop test): "clicking on a mp4 file doesn't open the editor for me to view each frame." The open-request pipeline itself is wired (`gallery_click` → `open_request` → `consume_open_request` → `.Scrub`), but mouse clicks never reach `gallery_click`.

## Solution

Fix the press/hover sequencing in `gallery_pointer_pass` so a press on a hovered tile records `press_index` even though `button_down` is already true on the press frame; keep the <8 px drag-vs-click threshold and the drag-scroll coexistence. Verify with a real mouse click on an MP4 tile opening the scrub view.

## Research

Root cause found by reading `src/ui_gallery.odin` (branch `shippedd/implement/phase-01-live-photo-v1`, not yet on master): tile hover is only updated when `!button_down` (line 423), but raylib reports `IsMouseButtonDown(.LEFT)` true on the press frame — so `hovered` stays -1, the press branch (443-447) never sets `press_index`, and the release branch (452) therefore never calls `gallery_click`. Mouse click is dead for tiles; keyboard `Enter` (`enter_open_selected`) works. Note: code lives on the phase implement worktree until the phase-end merge.

## Decisions

none
