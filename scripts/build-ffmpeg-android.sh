#!/usr/bin/env bash
# Build the LGPL ffmpeg shared libraries for Android arm64-v8a (01-06 Task 2).
#
# Android has no system ffmpeg: the app dlopends/links the bundled libs under
# vendor/ffmpeg-android/arm64-v8a/ (dynamic linking keeps the build LGPL-clean
# — see vendor/ffmpeg-android/LICENSE-ffmpeg.md). Decode-only surface: h264
# decode + mov demux + swscale ("everything off, enable what we use").
#
# Toolchain: Android NDK r30 (clang 21), ffmpeg release 9.1 — the same ffmpeg
# version the Linux build links against (decode.odin's struct offsets are
# verified against ffmpeg 9.1).
#
# Usage: ./scripts/build-ffmpeg-android.sh
#   Overrides: FFMPEG_SRC (source tree), ODIN_ANDROID_NDK (NDK root).
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"

FFMPEG_VERSION=9.1
NDK="${ODIN_ANDROID_NDK:-$HOME/android/ndk/30.0.16248370}"
SRC="${FFMPEG_SRC:-$HOME/android/src/ffmpeg-$FFMPEG_VERSION}"
API=29                       # Odin android requires API 29+
TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
CC="$TC/bin/aarch64-linux-android$API-clang"
OUT="$REPO/vendor/ffmpeg-android/arm64-v8a"

[ -x "$CC" ]            || { echo "NDK clang not found: $CC (set ODIN_ANDROID_NDK)"; exit 1; }
[ -d "$SRC" ]           || { echo "ffmpeg source not found: $SRC"; exit 1; }

cd "$SRC"
make distclean >/dev/null 2>&1 || true

# "Everything off, enable what we use": file protocol + mov demux + h264
# decode/parser. No bsf (hevc_metadata is unused — v1 decodes h264 only).
# libswscale/libavutil/libavcodec/libavformat all build from the same tree.
./configure \
	--cc="$CC" \
	--ar="$TC/bin/llvm-ar" \
	--ranlib="$TC/bin/llvm-ranlib" \
	--nm="$TC/bin/llvm-nm" \
	--strip="$TC/bin/llvm-strip" \
	--enable-cross-compile \
	--target-os=android --arch=aarch64 --cpu=cortex-a76 \
	--enable-shared --disable-static \
	--disable-everything \
	--enable-protocol=file \
	--enable-demuxer=mov \
	--enable-decoder=h264 --enable-parser=h264

make -j"$(nproc)"

# Verify: four arm64 shared libs (AArch64 ELF), then bundle. ffmpeg builds
# each lib as lib<name>.so.<major> in its own subdir (soname is already the
# unversioned lib<name>.so — Android loads by exact filename); bundle the
# versioned file under the plain name the app links against.
mkdir -p "$OUT"
for lib in avformat avcodec avutil swscale; do
	src_lib=$(ls "$SRC"/lib$lib/lib$lib.so.* 2>/dev/null | head -1)
	[ -n "$src_lib" ] && [ -f "$src_lib" ] || { echo "missing lib$lib shared lib"; exit 1; }
	"$TC/bin/llvm-readelf" -h "$src_lib" | grep -q "AArch64" \
		|| { echo "$src_lib is not AArch64"; exit 1; }
	"$TC/bin/llvm-readelf" -d "$src_lib" | grep -q "SONAME.*lib$lib.so\b" \
		|| { echo "lib$lib soname is not lib$lib.so"; exit 1; }
	cp "$src_lib" "$OUT/lib$lib.so"
done

echo "bundled:"
ls -la "$OUT"