---
name: single-frame-clip
captured: 2026-12-29
what: "P1040791.MP4 shows only 1 frame in the scrub view"
severity: high
context: "A real GF9 clip decodes to a single frame instead of its full motion file — the run log shows ffmpeg edit-list/index errors around the same decode, pointing at timestamp-seek handling in the decode path"
files:
  - ~/Pictures/Photos taken/December New Mexico Trip/P1040791.MP4
  - src/decode.odin
  - src/frames.odin
---

## Problem

Opening `~/Pictures/Photos taken/December New Mexico Trip/P1040791.MP4` in the scrub view yields only 1 frame — the clip's motion content is not fully decoded. This is the app's core loop (browse a clip's frames, pick one to save) failing on a real user file, so it's high severity: whatever makes this clip special (edit list, timestamp indexing) will exist in other GF9 clips too.

## Solution

not stated — reproduce first, then localize: is the clip fully decoded and the dedup/filmstrip collapsing it to one frame, or does ffmpeg itself stop after the first frame?

## Research

Run log around this clip (user-provided, 2026-12-29):

```
[mov,mp4,m4a,3gp,3g2,mj2 @ 0x7a1de0000c40] st: 0 edit list: 1 Missing key frame while searching for timestamp: 3003
[mov,mp4,m4a,3gp,3g2,mj2 @ 0x7a1de0000c40] st: 0 edit list 1 Cannot find an index entry before timestamp: 3003.
[swscaler @ 0x7a1de01249c0] deprecated pixel format used, make sure you did set range correctly
```

- The edit-list errors say ffmpeg's seek landed at timestamp 3003 with no index entry/keyframe before it — consistent with the demuxer starting mid-clip (or failing to start) and yielding a single frame.
- Reproduction assets: `src/cmd/decodedump/`, `src/cmd/framesmoke/` are existing CLI harnesses for exactly this kind of decode-path inspection.
- Decode path context: `decode_frame_full` opens its own ffmpeg session per call (`src/photos.odin` comments); whole-clip decode is the 01-02 "decode-whole-clip to RGB24 strip" machinery in `src/decode.odin` / `src/frames.odin`.

## Decisions

none