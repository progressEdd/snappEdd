---
status: complete
duration: ~95min
key-files:
  created: []
  modified:
    - src/main.odin
requirements-completed:
  - DUX-05
key-decisions:
  - "Task 1 flag spelling is the bit_set literal `rl.ConfigFlags{ .WINDOW_RESIZABLE }` — this Odin build rejects both the plan's cast form and the member form; the plan explicitly allowed keeping whichever the compiler accepts."
  - "No OUT_FIELD_W fallback fired: measured scrub top bar at 640x400 shows Save ending at x=629 (exactly the 10px right padding) with the clip name fully visible, so `OUT_FIELD_W` stays 340 and src/ui_scrub.odin is untouched."
  - "Resize verification was driven server-side (XResizeWindow) against an XWayland instance because the native Wayland window is not addressable through the X protocol and the host has no synthetic-input tooling; this exercises the same GLFW/raylib resize path and per-frame Clay reflow as an edge drag."
deviations:
  - "Task 1 used `rl.SetConfigFlags(rl.ConfigFlags{ .WINDOW_RESIZABLE })` instead of the plan's cast spelling — both the cast form `rl.ConfigFlags(rl.ConfigFlag.WINDOW_RESIZABLE)` and the member form `rl.ConfigFlags.WINDOW_RESIZABLE` fail to compile on this Odin build (ConfigFlags is a distinct bit_set); src/main.odin only."
  - "Verification transport deviated from a live Wayland edge-drag: native session log reads `PLATFORM: DESKTOP (GLFW - Wayland)` which X tooling cannot see, and no ydotool/wtype/xdotool exists on this host (XTEST events are absorbed by KWin 6.8.4), so the matrix ran on an XWayland instance (`env -u WAYLAND_DISPLAY`, log `GLFW - X11`) with server-side XResizeWindow; the physical edge-drag on the Wayland session remains for a human pass."
  - "Scrub view was opened for the matrix with a temporary verify-only patch (set `state.open_request` to the first MP4 before the main loop, plus stderr view tracing), reverted with `git restore src/main.odin` and rebuilt before writing this record; no product code change shipped."
  - "Resize matrix only partially completed live: steps 1-2 geometry/clamp and step 3 top-bar reflow are captured evidence; step 3 preview-letterbox/filmstrip visuals and the step 4 x3 sweep could not be observed because co-tenant GPU/CPU load (LLM server at ~151% CPU, load avg ~6) kept video decode from completing and KWin eventually unmapped the XWayland window mid-sequence (later relaunches stalled before the main loop). Column-count change at the two extremes is code-path evidence (grid_metrics recomputes cols from GetScreenWidth every frame: 7 cols at 1280, 9 at 1600, 3 at 640), not a capture; a human resize pass on an idle session is recommended (same precedent as 02-01)."
  - "Task 2 produced no commit — it is verification-only and its conditional code change (OUT_FIELD_W fallback) did not fire."
---

# Plan 02-02 Summary: Resizable window — FLAG_WINDOW_RESIZABLE + reflow verification

The one-line root-cause fix landed and the window now resizes (1600x900 accepted, 320x200 requests clamped to the 640x400 minimum); the reflow matrix is recorded below with the scrub top bar measured clean at 640 px, so no fallback edit was needed.

## Accomplishments

- `rl.SetConfigFlags(rl.ConfigFlags{ .WINDOW_RESIZABLE })` set immediately before `rl.InitWindow` in the Linux path only (after the Android early return), un-blocking raylib's forced `GLFW_RESIZABLE=FALSE` and making the existing `SetWindowMinSize(640, 400)` effective.
- Live proof the flag took effect: XWayland instance accepted a 1280x800 -> 1600x900 resize and a 1600x900 -> 640x400 resize; a 320x200 request was refused by the compositor at the 640x400 minimum (observed twice, gallery and scrub view).
- Scrub top bar reflow captured at 1600x900 and 640x400: clip filename left, 340 px output field + Save right, Save fully on-screen at the minimum width (right edge x=629 = 640 - 10 px padding) -> plan's overflow fallback not needed, `src/ui_scrub.odin` untouched.
- Reflow mechanism confirmed per-frame by code path: `apply_window_size` pushes live screen size into Clay every frame, `grid_metrics` recomputes column count from width, `strip_metrics` reads screen width live, `clamp_scroll_y` runs every layout.

## Resize matrix (plan Task 2, four steps)

1. **Wider than 1280** — PASS (geometry + bars): 1600x900 accepted and rendered; top/status bars span full width; status text intact. Column gain (7 -> 9) is code-path evidence only; gallery tiles never finished loading under host load for a visual count.
2. **640x400 minimum** — PASS (clamp): 320x200 requests clamp to 640x400 (twice); grid re-wrap to 3 columns is code-path evidence; `viewport_h` clamp unchanged.
3. **Scrub view resize** — PARTIAL: top bar / status reflow verified in captures at 1600x900 and 640x400 (no overflow at 640 -> fallback not applied); preview letterbox and filmstrip viewport tracking not visually confirmed — video decode never completed on the loaded host, preview area stayed black in captures. Code path is width-driven per frame, same mechanism as the gallery.
4. **Back and forth x3** — PARTIAL: 1280 -> 1600 -> 640 -> (320 clamped) cycles ran with no crash and no stuck tiles / ghost spacers in any capture, but KWin unmapped the window mid-sequence and relaunches stalled pre-loop under host contention, so the full x3 sweep was not completed.

## Task commits

1. **Task 1: Set FLAG_WINDOW_RESIZABLE before InitWindow** — `f449efa` feat(02-02): set FLAG_WINDOW_RESIZABLE before InitWindow
2. **Task 2: Verify reflow at the size extremes and fix any top-bar overflow** — no commit (verification-only; the conditional `OUT_FIELD_W` fallback did not fire)

## Files created/modified

- `src/main.odin` — flag block (comment + `rl.SetConfigFlags(rl.ConfigFlags{ .WINDOW_RESIZABLE })`) between the Android early return and `rl.InitWindow`; nothing else touched.

## Decisions & deviations

- Flag spelling: bit_set literal, because this Odin build rejects the plan's cast form and the member form (compile errors captured during the task); the plan allowed keeping whichever spelling compiles.
- Verification transport: XWayland + server-side `XResizeWindow` instead of a native Wayland edge drag (no synthetic-input tooling on host; KWin absorbs XTEST; native Wayland window invisible to X tooling). The resize path exercised is the same GLFW/raylib path an edge drag takes.
- Scrub entry for the matrix used a temporary verify-only patch, fully reverted (`git restore src/main.odin`) and rebuilt before this record; final tree is clean at `f449efa`.
- Matrix steps 3 (preview/filmstrip visuals) and 4 (x3 sweep) and the visual column counts are recorded as partial with the host-contention reason above; recommend a human click/resize pass on an idle Wayland session before ship (02-01 precedent for GUI rows).

## Next phase readiness

DUX-05 (todo 04) is code-complete and resize/clamp behavior is proven on this host; the only open item is the human Wayland edge-drag pass for the record. No blockers for the next plan.