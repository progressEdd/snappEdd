---
status: complete
duration: 49min
key-files:
  created:
    - vendor/stb/stb_image.h
    - vendor/stb/stb_image_write.h
    - vendor/stb/stb_image_impl.c
    - vendor/stb/stb_image_write_impl.c
    - src/exif.odin
    - src/cmd/exifdump/main.odin
    - src/save.odin
    - src/cmd/savesmoke/main.odin
  modified:
    - build.sh
    - .gitignore
requirements-completed:
  - SNAP-03
  - SNAP-04
  - SNAP-06
key-decisions:
  - "stb vendored as a precompiled static lib (vendor/stb/libstb.a via cc+ar, built by build.sh) — Odin dev-2026-12 refuses foreign imports of .h/.c sources; same precompiled-library pattern vendor/clay uses"
  - "stbi_write_jpg_to_func binding adapted to current stb master signature: (func, context, x, y, comp, data, quality) -> int; Odin 'context' is a keyword so the param is user_ctx"
  - "JPEG sink callback is proc \"c\" (no Odin context): adopts runtime.default_context() (compiler-suggested pattern) and carries the caller's allocator explicitly; raw copies use contextless core:mem.copy"
  - "find_pana_app1 returns a view into the file buffer (documented contract); savesmoke keeps the buffer alive until after the splice"
  - "frame_output_name scans upward from the requested index until a free name — SNAP-06 holds by construction, writes never target an existing path"
deviations:
  - "stb interop: plan's foreign-import-of-.h blocks replaced by precompiled libstb.a + adapted master-branch signature (i32 return, param order); files: vendor/stb/*, build.sh, src/save.odin"
  - "CORPUS REALITY (Task 2 premise false on GF9 data): PANA APP1 is the VIDEO's EXIF (ImageQuality '4k Movie', Audio 'Stereo', 26110 B), not byte-equal to the paired still JPG's APP1 (still EXIF, 50590 B); DateTimeOriginal differs by 1 s (video 11:02:06 vs still 11:02:07). Verified on two pairs (P1020803/P1030498, P1020473). The lift itself is verbatim-correct: exiftool parses it, Exif\\0\\0 present, exposure block identical to the camera still (ISO 1600, f/6.3, 1/200, 14 mm), DateTimeOriginal matches the MP4 mvhd creation_time to the second. Saved frames therefore carry the camera's video EXIF — the plan's byte-equality acceptance criterion cannot hold on this corpus; no files changed, finding documented here."
  - "Verification frame index 42 → 12: corpus clips decode to 30 frames, so index 42 is out of range; no-overwrite behavior verified identically (f0012 then f0013, first file md5 unchanged)"
  - "fmt.Sprintf → fmt.aprintf: core:fmt in dev-2026-12 has no Sprintf; file: src/save.odin"
  - "PANA thumbnail is degenerate (ThumbnailOffset 5620, ThumbnailLength 0 — no embedded thumbnail); noted for later gallery/thumbnail work, no files changed"
---

# Plan 01-03 Summary: EXIF lift (PANA→APP1), JPEG encode + splice, source-derived naming

The phase's signature transaction now works end to end on real corpus data: decode a GF9 live-photo frame at full resolution, lift the camera's PANA APP1 verbatim out of the MP4, encode the frame as JPEG at q95, splice the APP1 in immediately after SOI, and write it under a next-free `P<digits>_f<NNNN>.JPG` name — proven byte-exact with exiftool and identify against the michigan-trip corpus.

## Accomplishments

- stb_image/stb_image_write vendored and linked into the Odin build as `vendor/stb/libstb.a` (build.sh compiles the implementation TUs with cc and archives them; rebuilds only when a vendored header is newer)
- `src/exif.odin`: ISO BMFF box walk (moov → udta → PANA, 64-bit largesize handled) lifts the complete APP1 segment (FFE1 + len16 + payload) verbatim from the MP4's embedded JPEG; `bin/exifdump` harness dumps the segment for MP4s and camera JPGs alike
- `src/save.odin`: `save_frame_jpeg` (encode → splice → write), `splice_app1` (APP1 in after SOI), `frame_output_name` (zero-padded 4-digit index, scans upward, never overwrites — SNAP-06)
- `bin/savesmoke`: one-command headless pipeline (decode → lift → encode/splice → name → write → re-read header proof); exits non-zero when PANA is missing — a saved frame without EXIF is a bug, not a fallback; doubles as the 01-07 Android on-device check
- Corpus-verified: saved `P1020803_f0012.JPG` is 3504×2336 (identify), spliced APP1 byte-for-byte equal to the PANA lift, exiftool reports Panasonic DC-GF9 / ISO 1600 / f/6.3 / 1/200 / 14.0 mm / DateTimeOriginal 2026:06:01 11:02:06 (matches mvhd creation_time exactly); saving the same index twice yields f0012 then f0013 with the first file's md5 unchanged; clean rebuild from scratch passes

## Task commits

1. **Task 1: Vendor stb_image for JPEG encode + JPG thumbnail decode** — `d400b02` feat(01-03): vendor stb_image/stb_image_write; build libstb.a for C interop
2. **Task 2: PANA extraction — parse moov/udta/PANA, lift the APP1 segment** — `13c8c2a` feat(01-03): PANA extraction — MP4 box walk lifts APP1 verbatim; exifdump harness
3. **Task 3: JPEG encode + APP1 splice + output naming with next-free marker** — `22a5cf6` feat(01-03): JPEG encode + APP1 splice + next-free output naming
4. **Task 4: savesmoke CLI — full pipeline as one command** — `29ea7b5` feat(01-03): savesmoke CLI — full saved-frame pipeline as one command

## Files created/modified

- `vendor/stb/stb_image.h`, `vendor/stb/stb_image_write.h` — vendored single-header stb images (public domain, master branch, downloaded not hand-written)
- `vendor/stb/stb_image_impl.c`, `vendor/stb/stb_image_write_impl.c` — implementation TUs defining STB_IMAGE_IMPLEMENTATION / STB_IMAGE_WRITE_IMPLEMENTATION
- `src/exif.odin` — `find_pana_app1` (moov/udta/PANA box walk with BOX_MOOV/BOX_UDTA/BOX_PANA constants), `find_jpeg_app1` (SOI→APP1→len16 lift), `read_whole_file`, box-walk helpers; returns views, callers keep the buffer alive
- `src/cmd/exifdump/main.odin` — `bin/exifdump <file.MP4|file.JPG>`: APP1 segment to stdout, diagnostics to stderr; makes the MP4 ↔ camera-JPG diff a one-liner
- `src/save.odin` — `save_frame_jpeg`, `splice_app1`, `frame_output_name`, `JPEG_QUALITY :: 95`, stb foreign bindings, growable `JpegSink` + proc "c" write callback
- `src/cmd/savesmoke/main.odin` — `bin/savesmoke <clip> <frame-index> [output-dir]`: full pipeline, default output dir = clip's folder, non-zero exit on missing PANA, prints `saved <path> (exif: yes, pana_app1: <len> bytes)`
- `build.sh` — nix-shell list gained clang; conditional libstb.a build step; exifdump + savesmoke build lines
- `.gitignore` — `vendor/stb/*.o`, `vendor/stb/libstb.a`

## Decisions & deviations

Key decisions: precompile stb to a static archive (Odin dev-2026-12 rejects foreign imports of .h/.c — "you must precompile the library and link against that"); adapt the write binding to stb master's real signature; keep the C callback contextless-safe by adopting `runtime.default_context()` and passing the caller's allocator explicitly (this app runs entirely on the default allocator); make SNAP-06 structural — `frame_output_name` never returns an existing path, so camera-extracted JPGs are untouched by construction.

Deviations (full list in frontmatter): the significant one is corpus reality — the plan assumed PANA APP1 is byte-identical to the paired still JPG's APP1, but on real GF9 files PANA carries the *video's* EXIF ("4k Movie", "Stereo", timestamp 1 s earlier than the still). The lift and splice are verbatim-correct and the exposure block matches the camera's own extraction exactly; only the plan's byte-equality premise fails, on data, not in code. Minor: frame index 42 → 12 (clips are 30 frames), `fmt.Sprintf` → `fmt.aprintf`, and PANA's embedded thumbnail is degenerate (length 0) — worth knowing before any thumbnail work.

## Next phase readiness

Ready for the app-layer plans: the save pipeline is composable from `decode_frame_full` + `find_pana_app1` + `save_frame_jpeg` + `frame_output_name`, all corpus-proven. `bin/savesmoke` is the headless (and future Android on-device) check. `stbi_load`/`stbi_image_free` are vendored and linked for gallery thumbnails of camera JPGs in later tasks. Two facts for UI work: saved frames carry the video's EXIF (the "4k Movie" tag and 1-s-earlier timestamp are the camera's own PANA truth, not a bug), and GF9 clips decode to ~30 frames, so frame indexes beyond that are out of range.