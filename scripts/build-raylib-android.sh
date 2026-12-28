#!/usr/bin/env bash
# Cross-build raylib (shared) for Android arm64-v8a (01-06 Task 1).
#
# The app links raylib through the official Odin vendor binding's
# `foreign import lib "system:raylib"` — on Android that resolves to the
# arm64 shared lib built here (bundled into the APK beside libsnapped.so),
# not the nix-shell system raylib the Linux build uses. Shared (not static)
# is also what keeps raylib's bundled stb_image/stb_image_write symbols
# hidden (C_VISIBILITY_PRESET), so they do not collide with the app's own
# vendor/stb archive. raylib source is kept outside the repo (it is ~50 MB);
# the script builds it with the NDK's CMake toolchain file.
#
# Usage: ./scripts/build-raylib-android.sh
#   Overrides: RAYLIB_SRC (source tree, raylib 6.2 tag), ODIN_ANDROID_NDK.
set -euo pipefail
cd "$(dirname "$0")/.."

NDK="${ODIN_ANDROID_NDK:-$HOME/android/ndk/30.0.16248370}"
SRC="${RAYLIB_SRC:-$HOME/android/src/raylib-6.2}"
API=29 # Odin android requires API 29+
OUT="vendor/raylib/android"

[ -d "$SRC/src" ] || { echo "raylib source not found: $SRC (set RAYLIB_SRC)"; exit 1; }
[ -f "$NDK/build/cmake/android.toolchain.cmake" ] || { echo "NDK toolchain file missing under $NDK"; exit 1; }

BUILD="$SRC/build-android-arm64"
cmake -G Ninja -S "$SRC" -B "$BUILD" \
	-DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
	-DANDROID_ABI=arm64-v8a \
	-DANDROID_PLATFORM=android-$API \
	-DPLATFORM=Android \
	-DBUILD_SHARED_LIBS=ON \
	-DBUILD_EXAMPLES=OFF
cmake --build "$BUILD" --target raylib

lib=$(find "$BUILD" -name 'libraylib.so*' | head -1)
[ -n "$lib" ] || { echo "libraylib.so not found under $BUILD"; exit 1; }
mkdir -p "$OUT"
cp "$lib" "$OUT/libraylib.so"
echo "bundled: $OUT/libraylib.so"