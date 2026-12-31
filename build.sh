#!/usr/bin/env bash
# One command builds the Linux binary: ./build.sh
# One command cross-builds the Android arm64 shared library: ./build.sh android
#
# NixOS note: X11/GL development libraries are NOT in the default linker
# search paths on NixOS, so a bare `odin build` cannot resolve -lraylib/-lX11.
# This script therefore re-invokes itself inside `nix-shell -p raylib ffmpeg`,
# which exports NIX_LDFLAGS with the -L paths for raylib and its X11/GL deps
# plus the ffmpeg decode libs (Route A of the 01-01 attempt-2 fix law — never
# hand-search /nix/store for library paths). Set SNAPPEDD_NIX_SHELL=1 to
# skip re-wrapping (e.g. when already inside an appropriate shell).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p bin

# ---------------------------------------------------------------------------
# Android cross-build (01-06): Odin's -subtarget:android, arm64-v8a only for
# v1. `android` builds the shared lib; `apk` additionally bundles the signed
# debug APK. No nix-shell wrap — the Android toolchain is the NDK
# (ODIN_ANDROID_NDK), and every dependency (raylib, clay, stb, ffmpeg) is a
# prebuilt arm64 artifact under vendor/ (see scripts/README-android.md).
# ---------------------------------------------------------------------------
if [ "${1:-}" = "android" ] || [ "${1:-}" = "apk" ]; then
	MODE="$1"
	shift
	ABI="${1:-arm64}" # v1 ships arm64-v8a only
	[ "$ABI" = "arm64" ] || { echo "unsupported ABI '$ABI' — v1 ships arm64-v8a only"; exit 1; }

	NDK="${ODIN_ANDROID_NDK:-$HOME/android/ndk/30.0.16248370}"
	export ODIN_ANDROID_NDK="$NDK" # odin itself locates its linker/sysroot through this
	TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
	CLANG="$TC/bin/aarch64-linux-android29-clang" # Odin android requires API 29+
	[ -x "$CLANG" ] || { echo "NDK clang not found: $CLANG (set ODIN_ANDROID_NDK)"; exit 1; }
	LLVM_AR="$TC/bin/llvm-ar"

	mkdir -p bin/android

	# clay: single-file library — compile the implementation TU with the NDK
	# clang into the arm64 archive clay.odin's android branch imports.
	if [ ! -f vendor/clay/android/clay.a ] || [ vendor/clay/clay.h -nt vendor/clay/android/clay.a ]; then
		mkdir -p vendor/clay/android
		printf '#define CLAY_IMPLEMENTATION\n#include "clay.h"\n' > vendor/clay/android/clay_impl.c
		"$CLANG" -O2 -fPIC -Ivendor/clay -c vendor/clay/android/clay_impl.c -o vendor/clay/android/clay_impl.o
		"$LLVM_AR" rcs vendor/clay/android/clay.a vendor/clay/android/clay_impl.o
	fi

	# stb: same precompiled-archive pattern as Linux, arm64 objects.
	if [ ! -f vendor/stb/android/libstb.a ] || [ vendor/stb/stb_image.h -nt vendor/stb/android/libstb.a ] || [ vendor/stb/stb_image_write.h -nt vendor/stb/android/libstb.a ]; then
		mkdir -p vendor/stb/android
		"$CLANG" -O2 -fPIC -c vendor/stb/stb_image_impl.c       -o vendor/stb/android/stb_image_impl.o
		"$CLANG" -O2 -fPIC -c vendor/stb/stb_image_write_impl.c -o vendor/stb/android/stb_image_write.o
		"$LLVM_AR" rcs vendor/stb/android/libstb.a vendor/stb/android/stb_image_impl.o vendor/stb/android/stb_image_write.o
	fi

	# raylib + ffmpeg arm64 artifacts (scripts/build-raylib-android.sh,
	# scripts/build-ffmpeg-android.sh) must exist — they are heavy external
	# builds, not rebuilt here.
	[ -f vendor/raylib/android/libraylib.so ] || { echo "missing vendor/raylib/android/libraylib.so — run scripts/build-raylib-android.sh"; exit 1; }
	[ -f vendor/ffmpeg-android/arm64-v8a/libavformat.so ] || { echo "missing vendor/ffmpeg-android/arm64-v8a — run scripts/build-ffmpeg-android.sh"; exit 1; }

	# Decode FFI link flags are per-platform (01-06): Linux links the
	# nix-shell system ffmpeg, Android the bundled LGPL arm64 libs.
	ANDROID_LINK_FLAGS="-Lvendor/raylib/android -Lvendor/ffmpeg-android/arm64-v8a -lavformat -lavcodec -lswscale -lavutil -lEGL -lGLESv3"

	odin build src \
		-target:linux_arm64 -subtarget:android -minimum-os-version:29 -build-mode:shared \
		-out:bin/android/libsnapped.so \
		-collection:vendor=vendor -collection:local=. \
		-extra-linker-flags:"$ANDROID_LINK_FLAGS" "$@"
	echo "android artifact: bin/android/libsnapped.so"

	# ---- apk mode: bundle + sign with `odin bundle android` (01-06 Task 3) ----
	if [ "$MODE" = "apk" ]; then
		SDK="${ODIN_ANDROID_SDK:-$HOME/android/sdk}"
		[ -d "$SDK/build-tools" ] || { echo "Android SDK not found: $SDK (set ODIN_ANDROID_SDK)"; exit 1; }
		command -v java >/dev/null || [ -n "${JAVA_HOME:-}" ] || { echo "no java found — set JAVA_HOME or put it on PATH (needed by odin bundle android)"; exit 1; }

		# Assemble the bundle dir the packager wants: manifest + res + every
		# shared lib under lib/<abi>/ (the loader extracts them beside
		# libsnapped.so and resolves DT_NEEDED from there).
		BUNDLE="android-bundle"
		rm -rf "$BUNDLE"
		mkdir -p "$BUNDLE/lib/arm64-v8a" "$BUNDLE/res/values"
		cp android/AndroidManifest.xml "$BUNDLE/"
		cp android/res/values/strings.xml "$BUNDLE/res/values/"
		cp bin/android/libsnapped.so "$BUNDLE/lib/arm64-v8a/"
		cp vendor/raylib/android/libraylib.so "$BUNDLE/lib/arm64-v8a/"
		cp vendor/ffmpeg-android/arm64-v8a/libavformat.so \
		   vendor/ffmpeg-android/arm64-v8a/libavcodec.so \
		   vendor/ffmpeg-android/arm64-v8a/libavutil.so \
		   vendor/ffmpeg-android/arm64-v8a/libswscale.so \
		   "$BUNDLE/lib/arm64-v8a/"

		odin bundle android "$BUNDLE" \
			-minimum-os-version:29 \
			-android-keystore:keys/debug.keystore \
			-android-keystore-alias:snappEdd \
			-android-keystore-password:snappEdd \
			-out:bin/snappEdd-debug.apk
		echo "apk artifact: bin/snappEdd-debug.apk"
	fi
	exit 0
fi

if [ -z "${SNAPPEDD_NIX_SHELL:-}" ] && [ -e /etc/NIXOS ]; then
	export SNAPPEDD_NIX_SHELL=1
	exec nix-shell -p raylib ffmpeg clang --run "./build.sh $*"
fi

# Local collections: raylib from the vendored official Odin vendor binding,
# clay from vendor/clay (official Odin bindings + prebuilt C static lib),
# following joakin/odin-clay-raylib-example's `-collection:local=$(CURDIR)`
# pattern.
# ffmpeg link flags for the decode layer (src/decode.odin): the nix-shell
# wrapper supplies the -L search paths; these supply the library names.
FFMPEG_LINK_FLAGS="-lavformat -lavcodec -lswscale -lavutil"

# stb static library (01-03 Task 1): Odin dev-2026-12 refuses foreign
# imports of .h/.c sources ("you must precompile the library and link
# against that"), so compile the two implementation TUs into libstb.a —
# the same precompiled-library pattern vendor/clay uses. Rebuilt only when
# a vendored header is newer than the archive.
STB_LIB="vendor/stb/libstb.a"
if [ ! -f "$STB_LIB" ] || [ vendor/stb/stb_image.h -nt "$STB_LIB" ] || [ vendor/stb/stb_image_write.h -nt "$STB_LIB" ]; then
	"${CC:-cc}" -O2 -c vendor/stb/stb_image_impl.c       -o vendor/stb/stb_image_impl.o
	"${CC:-cc}" -O2 -c vendor/stb/stb_image_write_impl.c -o vendor/stb/stb_image_write_impl.o
	ar rcs "$STB_LIB" vendor/stb/stb_image_impl.o vendor/stb/stb_image_write_impl.o
fi

odin build src -out:bin/snappEdd -collection:vendor=vendor -collection:local=. -extra-linker-flags:"$FFMPEG_LINK_FLAGS" "$@"

# Headless decode test harness (01-02 Task 2). Imports the app package (src)
# for decode_clip_preview / decode_frame_full; same collections + link flags.
# Note: importing src pulls in the raylib/clay imports of main.odin/app.odin,
# so this binary links them too — but it never opens a window (headless).
odin build src/cmd/decodedump -out:bin/decodedump -collection:vendor=vendor -collection:local=. -extra-linker-flags:"$FFMPEG_LINK_FLAGS"

# EXIF lift harness (01-03 Task 2). Imports src for find_pana_app1 /
# find_jpeg_app1 / read_whole_file; same collections + link flags.
odin build src/cmd/exifdump -out:bin/exifdump -collection:vendor=vendor -collection:local=. -extra-linker-flags:"$FFMPEG_LINK_FLAGS"

# Saved-frame smoke harness (01-03 Task 4; also the 01-07 on-device check).
# decode → PANA lift → encode/splice → name → write, one command.
odin build src/cmd/savesmoke -out:bin/savesmoke -collection:vendor=vendor -collection:local=. -extra-linker-flags:"$FFMPEG_LINK_FLAGS"

# Dedupe/badge validation harness (01-05 Task 4; novelty-floor regression
# check added by 03-01 Task 3).
odin build src/cmd/framesmoke -out:bin/framesmoke -collection:vendor=vendor -collection:local=. -extra-linker-flags:"$FFMPEG_LINK_FLAGS"