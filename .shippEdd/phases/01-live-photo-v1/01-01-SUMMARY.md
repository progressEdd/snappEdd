---
status: complete
duration: ~30min
key-files:
  created:
    - src/main.odin
    - src/app.odin
    - build.sh
    - vendor/raylib/ (15 tracked files: official Odin vendor raylib binding v6.2)
    - vendor/clay/ (clay.h, clay.odin, LICENSE.md, per-platform prebuilt static libs incl. linux/clay.a)
  modified:
    - .gitignore
requirements-completed:
  - "#16 (plan 01-01): repo scaffold + runnable Odin/raylib/Clay window on Linux"
key-decisions:
  - "Raylib vendored from the Odin installation's official vendor collection (raylib binding v6.2) rather than a fetch command — odin dev-2026-12 has no `odin fetch` subcommand."
  - "Clay vendored as clay.h (single-header C source — the repo no longer has a ui/ directory) plus the official Odin bindings from nicbarker/clay bindings/odin, including the prebuilt x86-64 linux/clay.a the binding's foreign import expects."
  - "build.sh auto-wraps itself in `nix-shell -p raylib` on NixOS (Route A of the attempt-2 fix law): nix-shell exports NIX_LDFLAGS with the -L paths for raylib and its X11/GL deps, which a bare linker cannot find on NixOS."
  - "build.sh passes `-collection:vendor=vendor -collection:local=.` so imports resolve against the committed vendor/ trees (joakin example pattern), not odin-root's vendor collection."
deviations:
  - "Task 1: no second worktree created (`git worktree add …` not executed) — the dispatch worktree already exists; per fix instructions the origin/00-experiments tree was adopted in-place (commit f63f868) and the python scaffolding removed (commit b846a4b)."
  - "Task 1 acceptance: branch base is master (machinery fork contract), NOT origin/00-experiments — superseded reading; equivalent satisfied: branch tree equals origin/00-experiments minus pyproject.toml/uv.lock/sandbox.ipynb, and no progressEdd content enters the tree."
  - "Plan verification checklist 'scaffolding removal is the first commit' — superseded by the fix instructions' reconciliation: the tree-adoption commit (f63f868) precedes the removal commit (b846a4b)."
  - "Task 3: `odin fetch github.com/odin-lang/vendor/raylib` is not a command in odin dev-2026-12; vendored by copying the identical official vendor/raylib binding from the odin installation. Bundled linux-arm64 prebuilts excluded (this machine is x86_64; the binding links system:raylib)."
  - "Task 4: build.sh deviates from the plan's literal 4-line form — it adds the NixOS nix-shell wrapper and collection flags; without them the build cannot link on this NixOS machine (the attempt-1 failure mode)."
  - "Window manual check recorded via raylib runtime logs (window/screen/render size 1280×800, GL 4.6 init, render loop at 60 fps, zero errors) — no screenshot tooling (grim/scrot/imagemagick import) available on this machine to capture pixels."
---

# Plan 01-01 Summary: Repo scaffold + runnable Odin/raylib/Clay window on Linux

The snappEdd skeleton now builds and runs on this NixOS machine: a 1280×800 dark window titled "snappEdd" renders one Clay layout element ("snapped_root" → "app_title" with text "snappEdd"), built by a single `./build.sh` from a committed vendor/ tree.

## Accomplishments

- Phase base rooted at `origin/00-experiments` with the Python scaffolding (pyproject.toml, uv.lock, sandbox.ipynb) removed — the stack is Odin + raylib + Clay.
- Odin toolchain verified present: dev-2026-12 (≥ dev-2026-11 required by the Android half of the phase).
- raylib (official Odin vendor binding, v6.2) and Clay (official Odin bindings + single-header C source + prebuilt x86-64 linux static lib) vendored and committed — 15 tracked files under vendor/.
- NixOS linking problem (attempt 1's 3-hour loop) solved on the first sanctioned route: `build.sh` detects NixOS and re-invokes itself inside `nix-shell -p raylib`, whose NIX_LDFLAGS supply the -lraylib/-lX11/-lGL search paths. One minimal link test confirmed the route before the app was written.
- `src/main.odin` + `src/app.odin`: window loop, Clay arena init, raylib-backed text measurement, mouse-state feed into Clay's hit-test grid, per-frame Clay layout + render-command drawing (rectangles, text, scissor) with raylib.
- Clean-checkout verification: fresh `git clone` of the worktree branch builds with `./build.sh` (exit 0, zero errors) and the binary runs a 1280×800 window.

## Task commits

1. **Task 1: Root phase base at origin/00-experiments, remove Python scaffolding** — `f63f868` chore(01-01): adopt origin/00-experiments tree as the phase base; `b846a4b` chore(01-01): remove python scaffolding — stack is odin + raylib + clay
2. **Task 2: Install the Odin toolchain** — no commit (toolchain outside repo; `odin version` → dev-2026-12 verified)
3. **Task 3: Vendor raylib + Clay bindings** — `df995f5` chore(01-01): vendor raylib (official Odin vendor binding) and Clay (official Odin bindings)
4. **Task 4: Project skeleton — window + one Clay element** — `0598a04` feat(01-01): project skeleton — 1280x800 snappEdd window with one Clay element

## Files created/modified

- `src/main.odin` — entry point: `rl.InitWindow(1280, 800, "snappEdd")`, 60 fps loop, per-frame Clay pointer feed → layout ("snapped_root"/"app_title") → dark-background draw
- `src/app.odin` — Clay arena lifecycle, raylib-backed measure-text callback, render-command drawing (rectangle/text/scissor), app-state home for 01-04/01-05
- `build.sh` — one-command Linux build; NixOS-aware (self-wraps in `nix-shell -p raylib`), passes `-collection:vendor=vendor -collection:local=.`
- `.gitignore` — bin/, *.log
- `vendor/raylib/` — official Odin vendor raylib binding (v6.2): raylib.odin, raymath.odin, easings.odin, raygui.odin, rlgl/
- `vendor/clay/` — clay.h + LICENSE.md (C source) and official Odin bindings (clay.odin + linux/macos/windows/wasm prebuilt static libs)

## Decisions & deviations

- Key decisions are listed in the frontmatter (vendoring source, Clay single-header reality, NixOS wrapper, collection flags).
- Deviations: all six frontmatter deviation lines — chiefly the Task-1 worktree reconciliation carried from the fix instructions (no second worktree; master-descended branch with tree == origin/00-experiments minus python scaffolding), the missing `odin fetch` command, and the build.sh NixOS wrapper. No screenshot capture was possible (no screenshot tooling installed); window verification rests on raylib runtime logs showing the 1280×800 window, successful GL init, and a running render loop with zero errors.

## Next phase readiness

- The vendoring pattern (committed vendor/, collection flags, NixOS-aware build.sh) is established for all remaining plans of the phase; 01-02 onward can fill src/ without touching the build system.
- `bin/` is gitignored; `./build.sh` is the single build entry point (also the shape 01-08's nix flake will wrap).
- Note for 01-06/01-07 (Android): `odin bundle android` path and Clay's lack of a prebuilt android static lib in bindings/odin will need attention — clay.h can be compiled from source there, as the vendored clay.h supports CLAY_IMPLEMENTATION builds.