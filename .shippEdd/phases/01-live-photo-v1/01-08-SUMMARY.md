---
status: complete
duration: ~55min
key-files:
  created:
    - flake.nix
    - flake.lock
    - LICENSE
    - NOTICE
  modified:
    - README.md
    - .gitignore
requirements-completed:
  - SNAP-09
  - SNAP-11
  - SNAP-12
  - "ROADMAP success criteria 1-4 (Linux-only scope; Android SAF deferred per 01-CONTEXT skipped-plans)"
key-decisions:
  - "NIX_LDFLAGS carries the raylib/ffmpeg -L paths AND ld-native `-rpath=` entries (Nix passes NIX_LDFLAGS raw to the linker, so `-Wl,-rpath,` form fails) — the packaged binary resolves its FFI libs at runtime with no LD_LIBRARY_PATH wrapper"
  - "buildPhase sets SNAPPEDD_NIX_SHELL=1 and invokes `bash ./build.sh` (sandbox has no /usr/bin/env for the shebang); nixpkgs odin is dev-2026-12, matching the toolchain the app was built with — no version pin or tarball fetch needed"
  - "master reshape removed tracked android/ (manifest+res) and .python-version: outside the Task-4 allow-list and Android is deferred (todo 05-android-support-deferred); 01-06 history, scripts/, and vendor/ffmpeg-android provenance all remain"
deviations:
  - "flake buildPhase runs `bash ./build.sh` instead of `./build.sh` (sandbox lacks /usr/bin/env); rpath flags use ld-native `-rpath=` instead of `-Wl,-rpath,` — both anticipated pitfalls, resolved in flake.nix only"
  - "gh-mirror.sh run from the worktree reported 'mirror: off' (no .planning at the worktree toplevel); re-run from the main repo root succeeded for all four tasks (issue #23)"
  - "flake.lock committed as a follow-up chore (reproducibility); Task-1's declared file list was flake.nix only"
---

# Plan 01-08 Summary: Nix flake, README/LICENSE, master reshape, final acceptance

Phase closeout: the app now builds and runs from a nix flake on Linux, ships a real README telling the GF9 numbering story, carries MIT LICENSE + NOTICE for its vendored components, and the branch tree is reshaped to runnable app code only — with the full phase acceptance sweep exercised on the real corpus.

## Accomplishments

- **Nix flake (SNAP-09):** `nix build` produces a working `result/bin/snappEdd` (clean `ldd`, runs on the desktop); `nix run . -- <folder>` opens the corpus with a **byte-identical** gallery screenshot to the source build (sha256 `bce16fd7…` for both); `nix develop` yields odin dev-2026-12 + raylib + ffmpeg 9.1 + clang + exiftool 13.69.
- **README (SNAP-12):** the real story — GF9's independent extraction numbering (`P1020803.MP4` → `P1030498.JPG`), snappEdd's `<source>_f<NNNN>.JPG` naming (`P1020803_f0042.JPG`) and byte-for-byte `PANA` EXIF lift; Linux build/run from source and via nix; Android marked coming-soon with no sideload instructions; full keyboard/touch control tables; third-party license table; development-branch note. No python/pyproject/uv references remain.
- **LICENSE + NOTICE:** MIT (c) 2026 progressEdd; NOTICE covers every vendored directory (clay MIT, raylib zlib, stb public-domain, ffmpeg-android LGPL-2.1+ with `scripts/build-ffmpeg-android.sh` pointer and `vendor/ffmpeg-android/LICENSE-ffmpeg.md` provenance) plus Odin's zlib note.
- **Master reshape + acceptance sweep:** tracked tree is exactly `README.md LICENSE NOTICE flake.nix flake.lock build.sh .gitignore src/ vendor/ scripts/` — no planning state, no template scaffolding, no Android strays; all five acceptance-sweep criteria verified on Linux against the 1228-file corpus (below).

## Task commits

1. **Task 1: nix flake — devShell + buildable package** — `28dcc69` feat(01-08): nix flake — devShell + buildable package (raylib/ffmpeg rpath via NIX_LDFLAGS) (+ `644a247` chore(01-08): commit flake.lock)
2. **Task 2: README — the project story, build/run, controls** — `115319b` docs(01-08): real README — GF9 numbering story, Linux build/run, controls, licenses
3. **Task 3: LICENSE + third-party notices** — `52903c9` docs(01-08): MIT LICENSE + NOTICE for vendored components
4. **Task 4: Master tree-shape audit + phase acceptance sweep** — `a9965bc` chore(01-08): master reshape — drop android/ + .python-version strays, ignore nix result

## Files created/modified

- `flake.nix` — devShell (odin, raylib, ffmpeg, clang, exiftool) + `packages.default` mkDerivation running `build.sh` with `HOME=$TMPDIR`, `SNAPPEDD_NIX_SHELL=1`, and NIX_LDFLAGS `-L`/`-rpath=` for the FFI libs
- `flake.lock` — pinned inputs (nixos-unstable + flake-utils)
- `README.md` — replaced the template; eight sections per plan (story, why, features, Linux build/run, Android coming-soon, controls, licenses, dev note)
- `LICENSE` — MIT, (c) 2026 progressEdd
- `NOTICE` — vendored-component licenses, one entry per `vendor/` directory
- `.gitignore` — added `result` (nix build artifact)

## Phase acceptance sweep (Task 4 record)

- [x] **Success criterion 1 (Linux):** folder pick + browse works on Linux with the corpus — Android (SAF) deferred per scope note.
  Evidence: `SNAPPEDD_SHOT=/tmp/acc1-prompt.png ./result/bin/snappEdd` (no args) renders the typed-path folder prompt (screenshot verified: path field pre-filled, Open button, "type a folder path, then press Open or Enter"); `SNAPPEDD_SHOT=/tmp/snappnix-shot.png ./result/bin/snappEdd ~/Pictures/"Photos taken"/michigan-trip/michigan-trip-pics-lumix/` exits 0 with the gallery rendering **611 images, 617 videos**, filmstrip-bordered MP4 tiles, JPG stills; screenshot sha256 `bce16fd79b1ec76b3639c03d8b0f11c368b0681740ecb82ef6569a9028600d5b` — **identical** to the same command on the source build `./bin/snappEdd` and to `nix run . -- <folder>`.
- [x] **Success criterion 2:** saved frame carries source EXIF and source-derived name — verified on Linux.
  Evidence: `./bin/savesmoke <corpus>/P1020473.MP4 22 /tmp/acc2` → `saved /tmp/acc2/P1020473_f0022.JPG (exif: yes, pana_app1: 26110 bytes)`; `exiftool` on the saved frame: Make=Panasonic, Camera Model Name=DC-GF9, Date/Time Original=2026:05:31 18:21:38 — **identical** to `exiftool` on the source `P1020473.MP4`.
- [x] **Success criterion 3 (Linux):** keyboard-only operation exercised end to end — touch-only (Android) deferred per scope note.
  Evidence: `./bin/keycheck <corpus>` — "keycheck: all seams pass", exit 0: column-aware arrows/Home/End/PageUp/PageDown, +/- zoom clamps, Enter raises open on MP4 and never on JPG, typed-path prompt (chars, Backspace, empty/invalid-path errors keep the app running, valid path opens the gallery with counts 611/617, prefs persistence, Pick-folder… re-open). Scrub-view key map (←/→/Home/End, `s` save, Esc/Backspace back) per 01-05 Task 2, same handler chain (`handle_input` dispatch).
- [x] **Success criterion 4:** tree audit passes.
  Evidence: `git ls-tree -r --name-only HEAD | sed 's|/.*||' | sort -u` → exactly `build.sh flake.nix .gitignore LICENSE NOTICE README.md scripts src vendor` (plus flake.lock under root); `git ls-tree -r --name-only HEAD | grep -E '^(\.planning|\.agents|\.pi|00-|01-|02-|\.foam|pyproject|uv\.lock|sandbox)'` → empty (exit 1). Landing on master per CONTEXT decision 6 is the orchestrator's ship step.
- [x] **SNAP-10:** `find . -name '*.rs' -o -name 'Cargo.toml'` → empty. `git grep -il electron` hits only two **vendored ffmpeg arm64 binaries** (the string "Electronic" inside libavcodec.so/libavformat.so — third-party binary content, not app code); app code (`src/ scripts/ build.sh flake.nix README.md`) is clean (exit 1).

## Decisions & deviations

- Nix pitfalls resolved as the plan anticipated: sandbox has no `$HOME` (→ `HOME=$TMPDIR`), no `/usr/bin/env` (→ `bash ./build.sh`), and NIX_LDFLAGS is handed to the linker raw so rpath uses ld's native `-rpath=` form; nixpkgs `odin` is dev-2026-12 — same as the host toolchain, so no pin/tarball fetch was needed.
- `android/` (AndroidManifest.xml + res/) and `.python-version` were removed from the tracked tree (Task-4 allow-list; Android deferred). Consequence, noted not fixed: `./build.sh apk` no longer finds `android/AndroidManifest.xml` from a clean master — the Android path is fully reconstructible from `scripts/README-android.md` + git history when todo `05-android-support-deferred` picks it up.
- gh-mirror: first invocation per task ran from the worktree and reported "mirror: off" (state-dir resolves against the git toplevel); re-running from the main repo root flipped all four task lines on issue #23 successfully.
- Observations outside plan scope (not acted on): `bin/` in the worktree still holds untracked dev-harness binaries from earlier plans; `scratch/` remains untracked by design.

## Next phase readiness

Phase 01 is ship-ready on Linux: the branch carries only runnable app code plus README/LICENSE/NOTICE/flake, `nix run` works end-to-end, and the acceptance sweep is fully evidenced above. The orchestrator's merge-back to master and `/skill:review` own STATE/ROADMAP updates; Android resumption is queued as todo `05-android-support-deferred`.