---
name: jetbrains-mono-font
captured: 2026-12-29
what: "UI font is still blurry after the phase-02 DPI fixes — switch to JetBrains Mono (nerd-fonts.jetbrains-mono), the same font ghostty uses"
severity: medium
context: "All text renders through raylib's built-in default font (GetFontDefault at 5 call sites); phase-02 raised sizes/content-scale but the typeface itself is the blurry part — swap in JetBrains Mono"
files:
  - src/app.odin:88-92
  - src/app.odin:134
  - src/ui_gallery.odin:539
  - src/ui_gallery.odin:748
  - src/ui_scrub.odin:515
---

## Problem

Phase 02 (todo 03-font-hard-to-read, shipped as plans 02-04) raised font floors and added content-scale sizing, but the UI text is still blurry. The cause is structural, not sizing: every text surface — Clay's text-measurement path, Clay's render-command font, and the gallery/scrub `DrawText`-style calls — goes through `rl.GetFontDefault()`, raylib's embedded default typeface, which is a bitmap-style font that degrades badly at the fractional desktop sizes the app now uses. No amount of size tuning fixes a blurry typeface; the font itself must change.

## Solution

- Load JetBrains Mono as the app font (nix package `nerd-fonts.jetbrains-mono` provides the TTFs) via `rl.LoadFont`, and route every text site through it instead of `GetFontDefault()`:
  - `src/app.odin:88-92` — Clay text measurement (`MeasureTextEx` uses `GetFontDefault()`)
  - `src/app.odin:134` — the font assigned into Clay's render config
  - `src/ui_gallery.odin:539`, `src/ui_gallery.odin:748`, `src/ui_scrub.odin:515` — per-view text draws
- Decide bundling: vendor the TTF into the repo (embedded/loaded at startup, works on Android too) vs. runtime path lookup — bundling is the portable choice given the Android build exists.
- Verify the phase-02 DPI work still holds with the new font (content-scale sizing was tuned around the old font's metrics).

## Research

- Code-verified (phase-02 worktree, `5293429`): `grep GetFontDefault src/*.odin` → exactly the five call sites listed above; no custom font is loaded anywhere in the app.
- User statement: ghostty uses JetBrains Mono and renders it correctly — same font (and same nix package, `nerd-fonts.jetbrains-mono`) wanted here.
- Phase-02 context: plan 02-04 (DPI-aware UI) shipped the content-scale + font-floor machinery in `ui()`; this todo sits on top of it, not against it.

## Decisions

- Font is JetBrains Mono via `nerd-fonts.jetbrains-mono` — do not reopen font choice.