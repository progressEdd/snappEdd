{
  description = "snappEdd — GF9 live-photo frame extractor";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        raylib = pkgs.raylib;
        ffmpeg = pkgs.ffmpeg;
        # Linker search + runtime-resolution paths for the FFI deps (raylib
        # via odin's `system:raylib` import, ffmpeg via build.sh's
        # -lavformat/-lavcodec/-lswscale/-lavutil). NIX_LDFLAGS is handed to
        # the linker raw (no driver), so the rpath entries use ld's native
        # `-rpath=` form — they make the built binary find the shared libs at
        # runtime without LD_LIBRARY_PATH.
        ffiFlags =
          "-L${raylib}/lib -L${ffmpeg}/lib"
          + " -rpath=${raylib}/lib -rpath=${ffmpeg}/lib";
      in
      {
        devShells.default = pkgs.mkShell {
          packages = with pkgs; [ odin raylib ffmpeg clang exiftool ];
          # build.sh's Linux path expects the nix-shell wrapper's NIX_LDFLAGS
          # (-L paths for raylib + ffmpeg); inside this shell they are already
          # present, so mark the wrap as done and reinforce the FFI paths.
          SNAPPEDD_NIX_SHELL = "1";
          NIX_LDFLAGS = "${ffiFlags} \${NIX_LDFLAGS-}";
        };

        packages.default = pkgs.stdenv.mkDerivation {
          pname = "snappEdd";
          version = "0.1.0";
          src = ./.;

          nativeBuildInputs = with pkgs; [ odin clang pkg-config ];
          buildInputs = with pkgs; [ raylib ffmpeg ];

          buildPhase = ''
            export HOME=$TMPDIR
            # Skip build.sh's nix-shell re-wrap (the deps are already here)
            # and hand the linker the raylib/ffmpeg search + rpath flags.
            export SNAPPEDD_NIX_SHELL=1
            export NIX_LDFLAGS="${ffiFlags} ''${NIX_LDFLAGS-}"
            # Explicit bash: the build sandbox has no /usr/bin/env for the
            # shebang (stdenv's bash is on PATH, though).
            bash ./build.sh
          '';

          installPhase = ''
            mkdir -p $out/bin
            cp bin/snappEdd $out/bin/
          '';
        };
      });
}