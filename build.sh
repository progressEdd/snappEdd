#!/usr/bin/env bash
# One command builds the Linux binary: ./build.sh
#
# NixOS note: X11/GL development libraries are NOT in the default linker
# search paths on NixOS, so a bare `odin build` cannot resolve -lraylib/-lX11.
# This script therefore re-invokes itself inside `nix-shell -p raylib`, which
# exports NIX_LDFLAGS with the -L paths for raylib and its X11/GL deps
# (Route A of the 01-01 attempt-2 fix law). Set SNAPPEDD_NIX_SHELL=1 to
# skip re-wrapping (e.g. when already inside an appropriate shell).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p bin

if [ -z "${SNAPPEDD_NIX_SHELL:-}" ] && [ -e /etc/NIXOS ]; then
	export SNAPPEDD_NIX_SHELL=1
	exec nix-shell -p raylib --run "./build.sh $*"
fi

# Local collections: raylib from the vendored official Odin vendor binding,
# clay from vendor/clay (official Odin bindings + prebuilt C static lib),
# following joakin/odin-clay-raylib-example's `-collection:local=$(CURDIR)`
# pattern.
odin build src -out:bin/snappEdd -collection:vendor=vendor -collection:local=. "$@"