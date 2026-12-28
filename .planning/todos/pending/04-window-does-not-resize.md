---
name: window-does-not-resize
captured: 2026-12-28
what: "The app window does not resize"
severity: medium
context: "First real desktop test feedback; the resize plumbing looks present in code, so reproduce first to tell window-manager issue from layout-reflow issue"
files:
  - src/main.odin:32-33
  - src/app.odin:282-285
---

## Problem

User feedback (2026-12-28): "the window does not resize." Ambiguous whether the OS window refuses to resize or the Clay layout/content fails to reflow after a resize.

## Solution

Reproduce on the test desktop (X11 vs Wayland matters): if the window itself won't resize, check window flags/WM interaction around `rl.InitWindow`; if it resizes but content doesn't follow, check the per-frame `apply_window_size` → `clay.SetLayoutDimensions` path and grid re-wrap. Fix whichever layer fails; verify by dragging the window edge and confirming grid/bars reflow.

## Research

Code read (implement branch): `src/main.odin` creates the window with `rl.InitWindow(1280, 800, "snappEdd")` + `rl.SetWindowMinSize(640, 400)` and calls `apply_window_size()` every frame; `src/app.odin:282-285` sets Clay layout dimensions from `rl.GetScreenWidth()/GetScreenHeight()` each frame, and the grid computes its viewport from screen width per layout pass. On paper resize is handled — so the failure is either environmental (WM/compositor), a raylib/GLFW flag issue, or something in the reflow path not yet identified. No reproduction yet.

## Decisions

none
