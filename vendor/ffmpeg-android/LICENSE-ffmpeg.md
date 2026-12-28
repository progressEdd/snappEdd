# Bundled ffmpeg — license and provenance

## What is bundled

`arm64-v8a/` contains four ffmpeg 9.1 shared libraries, built for Android
arm64-v8a (AArch64 ELF, SONAME `lib<name>.so`):

| Library           | Role in snappEdd                       |
|-------------------|----------------------------------------|
| `libavformat.so`  | mov/MP4 demux (GF9 live-photo clips)   |
| `libavcodec.so`   | h264 decode                            |
| `libavutil.so`    | utilities (av_image, pix_fmt, dicts)   |
| `libswscale.so`   | yuvj420p → RGB24 scaling for previews  |

## License status — LGPL-2.1+, dynamically linked

ffmpeg is licensed **LGPL 2.1+** (the build enables no GPL components:
`--disable-everything` plus an explicit allowlist — see the build script
below; no x264/x265/libaom/etc. GPL-or-patent-encumbered encoders are
enabled, and snappEdd only decodes).

The libraries are **dynamically linked**: `libsnapped.so` carries
`DT_NEEDED` entries for `libavformat.so` / `libavcodec.so` / `libavutil.so` /
`libswscale.so`, resolved at runtime from the APK's `lib/arm64-v8a/`
directory. Users may relink or replace them; no static linking of ffmpeg
into the app happens, so the LGPL §4 relinkability obligation is met by the
dynamic arrangement itself. (For a personal sideload this is moot, but it is
recorded per the 01-06 research decision.)

## Build provenance

Rebuild with `scripts/build-ffmpeg-android.sh` (in the repo root):

- Source: ffmpeg **release 9.1** (`https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz`),
  extracted to `~/android/src/ffmpeg-9.1` (override with `FFMPEG_SRC`).
  The same ffmpeg version the Linux build links against — `src/decode.odin`'s
  struct offsets were verified against ffmpeg 9.1.
- Toolchain: Android **NDK r30 (30.0.16248370)**, clang 21.0.0
  (`ODIN_ANDROID_NDK`, default `~/android/ndk/30.0.16248370`),
  `--target-os=android --arch=aarch64 --cpu=cortex-a76`, API 29.
- Configure surface ("everything off, enable what we use"):
  `--enable-shared --disable-static --disable-everything
  --enable-protocol=file --enable-demuxer=mov --enable-decoder=h264
  --enable-parser=h264` — no bitstream filters (hevc_metadata dropped: v1
  decodes h264 only), no encoders, no network protocols.
- The script verifies each produced lib is AArch64 ELF with the expected
  unversioned SONAME before copying it into `arm64-v8a/`.

ffmpeg is copyright the FFmpeg developers; the full license text ships with
the ffmpeg source tree (`COPYING.LGPL` / `LICENSE.md` at
`https://ffmpeg.org/download.html`).