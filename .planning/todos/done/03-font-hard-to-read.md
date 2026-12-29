---
name: font-hard-to-read
captured: 2026-12-28
what: "UI font is really hard to read"
severity: medium
context: "First real desktop test feedback; current sizes follow the 01-04 plan spec (caption ≤ 12 px), so this is a spec change, not a deviation"
files:
  - src/ui_gallery.odin:48
  - src/ui_gallery.odin:242
  - src/ui_scrub.odin:217
---

## Problem

User feedback (2026-12-28): "font is really hard to read." Captions render at 11 px (`CAPTION_FONT :: 11`), breadcrumb/status at 12 px, prompt labels 11–14 px — small on a high-DPI desktop.

## Solution

Raise baseline font sizes across gallery/scrub/prompt (captions and bars to a readable floor, e.g. 14–16 px, with tile captions scaling sensibly with zoom); consider DPI awareness if raylib's default font scaling leaves text tiny on HiDPI. Update the 01-04 plan's "caption font ≤ 12 px" spec line when the fix lands so verify doesn't re-flag it.

## Research

Sizes are constants/inline literals in `src/ui_gallery.odin` (`CAPTION_FONT :: 11` at line 48; 11–14 px literals at 242, 258, 348, 760-792) and `src/ui_scrub.odin` (12–13 px). The ≤ 12 px caption constraint comes from plan 01-04 Task 3 ("Dark theme: … caption font ≤ 12 px") — the implementation matches spec, so this needs a decisions-level change, not just a constant tweak.

## Decisions

none
