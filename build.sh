#!/usr/bin/env bash
# One command builds the Linux binary: ./build.sh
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