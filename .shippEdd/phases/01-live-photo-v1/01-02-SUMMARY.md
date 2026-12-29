---
status: complete
duration: ~60min
key-files:
  created:
    - src/decode.odin
    - src/cmd/decodedump/main.odin
  modified:
    - build.sh
    - src/app.odin
requirements-completed:
  - "#17 (plan 01-02): video decode module — ffmpeg FFI, whole-clip decode, full-range preserved"
key-decisions:
  - "FFI over subprocess: one bundled libav decode implementation shared by Linux and Android (01-06); Android cannot rely on a system ffmpeg binary, and 'the frame I previewed is the frame I saved' requires one decoder."
  - "swscale context created lazily from a decoded frame's pixel format (sess.frame.format), not the container's AVCodecParameters: for h264 the container reports AV_PIX_FMT_NONE (-1) until the first bitstream frame decodes, tripping swscale's `Assertion desc failed at swscale_internal.h:777`."
  - "Preview height = truncate then round up to even, minimum clamp 2 — matches ffmpeg scale=W:-2 (3504x2336 -> 640x426) and keeps degenerate tiny-width counting passes valid."
  - "Preview cache eviction is insertion-order FIFO (PREVIEW_CACHE_CAP=8) and frees the evicted clip's RGB buffers; v1 caveat documented — a returned strip is owned by the cache."
deviations:
  - "Link flag: the plan's `-lavswscale` does not exist — ffmpeg's swscale library is `libswscale.so`, so the flag is `-lswscale` (every other av lib is `libav*.so`). Files: build.sh."
  - "Task 2 acceptance 'frame-0 bytes identical (or mean diff < 1.0) to the ffmpeg CLI reference' is NOT met: best legacy-swscale config (bicubic) gives mean abs diff 1.49 (frame 0) / 1.52 (whole clip), max 11. ffmpeg 9.1's scale filter uses a redesigned internal swscale path unreachable via sws_getContext flags — a broad flag/modifier sweep found none byte-identical. Full range IS preserved (min=0, max=255), the load-bearing requirement. Files: src/decode.odin."
  - "Plan states preview height 422 (640*422*3); ffmpeg's scale=640:-2 actually yields 426 (2336*640/3504 = 426.7 -> even 426). Used 426 — matches the CLI reference's total size exactly (24537600 bytes). Files: src/decode.odin, src/cmd/decodedump/main.odin."
  - "Task 2 landed as two atomic commits (fix f73dbb4 + harness 99fda22) rather than one — the lazy-swscale fix surfaced mid-task and was kept separate per the atomic-commit contract. Files: src/decode.odin, src/cmd/decodedump/main.odin."
  - "Task 3 extended src/cmd/decodedump with a `cache` subcommand to machine-check decode-once (the plan's Task 3 verify sanctions 'via decodedump'); src/decode.odin needed no change (preview_for reuses decode_clip_preview) though the plan listed it in Task 3's <files>. Files: src/app.odin, src/cmd/decodedump/main.odin."
---

# Plan 01-02 Summary: Video decode module (ffmpeg FFI, whole-clip, full-range preserved)

The app now has its single decode layer: `src/decode.odin` drives libavformat/libavcodec/libswscale through Odin `foreign import` blocks, decoding a whole clip into a cached RGB24 preview strip and any single frame at native resolution — full range preserved (the corpus clip decodes to min=0, max=255).

## Accomplishments

- `src/decode.odin` (package `app`): the contract every later plan uses — `Frame {width, height, rgb}`, `decode_clip_preview(clip_path, preview_width)` (whole clip → RGB24 strip), `decode_frame_full(clip_path, index)` (native-res single frame). Minimal struct declarations at C-`offsetof`-verified offsets; full avformat_open_input → find-stream → decode → sws_scale → owned-buffer lifecycle with cleanup on every exit path.
- Full-range preserved (load-bearing): source is yuvj420p / color_range=pc; swscale sees the JPEG-range flag and converts full→RGB. Corpus clip → min=0, max=255 (extremes survive; not washed out).
- `src/cmd/decodedump`: headless harness (`preview` / `full` / `raw` / `cache`) making decode correctness machine-checkable and reusable on Android (01-06). Corpus-validated: 30 frames at 3504x2336 full-res and 640x426 preview.
- `src/app.odin`: `PreviewCache` + `preview_for` — decode-once cache keyed by clip path (insertion-order FIFO, cap 8), so gallery (01-04) and scrub view (01-05) never re-decode a clip. Verified: two calls for the same path return the identical backing slice.
- `build.sh` extended (not replaced): nix-shell package list `raylib ffmpeg` + `-lavformat -lavcodec -lswscale -lavutil`; builds `bin/snappEdd` and `bin/decodedump`.

## Task commits

1. **Task 1: ffmpeg FFI package — decode whole clip to an RGB24 strip** — `7bf9d85` feat(01-02): ffmpeg FFI decode module — whole-clip preview strip + full-res frame
2. **Task 2: decodedump test harness + corpus validation** — `f73dbb4` fix(01-02): lazily create swscale context; guard tiny preview heights + `99fda22` feat(01-02): decodedump harness — corpus-validated ffmpeg decode
3. **Task 3: Preview-strip cache in the app layer** — `dde539c` feat(01-02): preview-strip decode-once cache (PreviewCache + preview_for)

## Files created/modified

- `src/decode.odin` — ffmpeg FFI decode layer: `Frame`, `decode_clip_preview`, `decode_frame_full`, lazy swscale context, `scale_frame_to_rgb`, owned RGB buffers
- `src/cmd/decodedump/main.odin` — headless harness: `preview` / `full` / `raw` / `cache` subcommands; imports `app "local:src"`; corpus-validated
- `build.sh` — added `ffmpeg` to the nix-shell wrapper and the `-lav*` link flags; builds `bin/decodedump` alongside `bin/snappEdd`
- `src/app.odin` — `PreviewCache` struct + `preview_for` decode-once cache (insertion-order FIFO, cap 8)

## Decisions & deviations

- Key decisions are in the frontmatter (FFI over subprocess, lazy swscale context from the decoded frame, preview-height formula, FIFO cache eviction).
- Deviations (all in the frontmatter): the plan's `-lavswscale` flag corrected to `-lswscale`; the byte-identical / `mean diff < 1.0` bar against the ffmpeg CLI reference is **not met** (best mean abs diff 1.49 frame-0 / 1.52 whole, max 11 — ffmpeg 9.1's scale filter is a redesigned internal path unreachable via legacy `sws_getContext` flags; a broad flag/modifier sweep found none identical) while full range — the load-bearing requirement — is preserved; the plan's preview height 422 was an arithmetic slip (ffmpeg yields 426, used); Task 2 split into fix+harness commits; Task 3 added a decodedump `cache` subcommand and needed no decode.odin change.

## Next phase readiness

- The decode contract (`Frame`, `decode_clip_preview`, `decode_frame_full`, `preview_for`) is stable for 01-03 (stb encode of the saved frame), 01-04 (gallery thumbnails), and 01-05 (scrub view).
- Save path: `decode_frame_full` yields the native-res frame — "the frame I previewed is the frame I saved" holds (same decoder, full range).
- Android (01-06): the FFI decode + decodedump harness are portable; bundling the ffmpeg libs and the `odin bundle android` path remain (Clay has no prebuilt android static lib — compile clay.h from source).
- Preview cache caveat for 01-04/01-05: a returned strip is owned by the cache — consume it before further `preview_for` calls that could evict (and free) it.