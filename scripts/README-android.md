# Android build notes (snappEdd, plan 01-06)

Reproducible toolchain + commands for the Android arm64-v8a build. Linux is
the default path (`./build.sh`); Android is `./build.sh android`.

## Toolchain versions (as built and verified)

| Component        | Version                | Notes |
|------------------|------------------------|-------|
| Odin             | dev-2026-12            | `-subtarget:android` is first-class (no Java, no Gradle); `odin bundle android` signs the APK |
| Android NDK      | r30 / 30.0.16248370    | clang 21.0.0; Odin's generated bindings come from NDK r30 |
| ffmpeg           | 9.1 (release)          | same version the Linux build links; decode.odin offsets verified against 9.1 |
| raylib           | 6.2                    | official Odin vendor binding; source built per-ABI |
| Clay             | vendored (`vendor/clay/clay.h`) | single-file lib, compiled per-platform |
| Android SDK      | build-tools 35.0.0 + platform android-35 | needed only for `odin bundle android` (aapt2/d8/apksigner) |
| JDK              | OpenJDK 21             | `odin bundle android` needs it (JAVA_HOME or PATH) |
| Min API          | 29                     | Odin android requires API 29+ |

Install on NixOS (unfree — NDK/SDK zips):

```sh
NIXPKGS_ALLOW_UNFREE=1 nix build --impure --expr \
  'let pkgs = import <nixpkgs> {}; in pkgs.androidenv.androidPkgs.all.packages.ndk.v30_0_16248370' -o /tmp/ndk-out
# unzip into ~/android/ndk/30.0.16248370  (the dir build.sh defaults ODIN_ANDROID_NDK to)
# same pattern for packages.build-tools.v35_0_0 and packages.platforms.v35 into ~/android/sdk/{build-tools,platforms}
# JDK: nix build nixpkgs#jdk  (keytool + java for odin bundle android)
```

Environment variables:

- `ODIN_ANDROID_NDK` — NDK root (build.sh defaults to `~/android/ndk/30.0.16248370`).
- `ODIN_ANDROID_SDK` — SDK root containing `build-tools/` and `platforms/` (only for `odin bundle android`).
- `JAVA_HOME` / `PATH` — JDK for the bundler.

## Build commands

```sh
./scripts/build-ffmpeg-android.sh   # ffmpeg 9.1 arm64 shared libs -> vendor/ffmpeg-android/arm64-v8a/
./scripts/build-raylib-android.sh   # raylib 6.2 arm64 shared lib   -> vendor/raylib/android/
./build.sh android                   # the app -> bin/android/libsnapped.so (arm64-v8a ELF)
```

`build.sh android` additionally compiles the two small vendored archives with
the NDK clang (cached, rebuilt when a vendored header is newer):

- `vendor/clay/android/clay.a` — from `vendor/clay/clay.h` (`-fPIC`)
- `vendor/stb/android/libstb.a` — from the same two TUs as the Linux archive (`-fPIC`)

Bundle into a signed APK (Task 3) — one command:

```sh
ODIN_ANDROID_SDK=~/android/sdk JAVA_HOME=<jdk> ./build.sh apk
#  = ./build.sh android  (cross-build the .so)
#  + assemble android-bundle/ (manifest + res + lib/arm64-v8a/*.so)
#  + odin bundle android android-bundle -minimum-os-version:29 \
#        -android-keystore:keys/debug.keystore -android-keystore-alias:snappEdd \
#        -android-keystore-password:snappEdd -out:bin/snappEdd-debug.apk
```

`android/AndroidManifest.xml` (+ `android/res/values/strings.xml`) is the
committed manifest source: package `org.snappEdd.snapped`, activity
`org.odin_lang.OdinActivity`, `meta-data android.app.lib_name = snapped`
(→ `lib/arm64-v8a/libsnapped.so`). The bundle dir assembles every shared
lib — `libsnapped.so`, `libraylib.so`, the four `libav*.so`/`libswscale.so` —
into `lib/arm64-v8a/`; the loader extracts them beside the app lib and
resolves DT_NEEDED from there. `keys/debug.keystore` is a personal sideload
key (gitignored, never committed).

Verified: `apksigner verify` passes (CN=snappEdd debug), `aapt2 dump badging`
reports `native-code: 'arm64-v8a'` + launchable `org.odin_lang.OdinActivity`,
and the APK contains all six `.so` + `classes.dex`.

## On-device smoke status (01-06 Task 3)

Verified on an Android 15 (API 35) **x86_64 emulator with ARM64 translation**
(`ro.dalvik.vm.native.bridge = ndk_translation_program_runner_binfmt_misc_arm64`):

- `adb install -r bin/snappEdd-debug.apk` → **Success**.
- Launch → logcat tag `snappEdd`: `snappEdd android starting` +
  `window created: 1080x2400` — the library loads and `native_app_glue` runs.
- **Not verified — emulator translator limit:** the decode probe
  (`decode_clip_preview` against a pushed `test.MP4`) SIGILLs. Proven to be
  the emulator's `ndk_translation`, not the app: a pure-C probe (no Odin)
  calling the same ffmpeg API also SIGILLs after `avformat_open_input`
  succeeds, even against a `--disable-asm` ffmpeg build, while a hello-world
  arm64 binary runs fine. ffmpeg's arm64 decode path needs a **real arm64
  device** to verify.
- **Not implemented — Android UI render path:** `src/android_main.odin` is a
  logging bootstrap. The folder-prompt/gallery UI (raylib + Clay) does not
  render on Android: raylib's android backend owns its own activity
  lifecycle, which conflicts with Odin's `native_app_glue` (single
  `ANativeActivity_onCreate`). Carrying the UI onto Android is an
  architectural decision for a follow-up plan, not a 01-06 deviation.

## Platform guards (01-06 Task 1)

- `ODIN_PLATFORM_SUBTARGET == .Android` is the guard (ODIN_OS stays `.Linux`
  on the android subtarget): `vendor/clay/clay.odin` picks `android/clay.a`,
  `src/save.odin` picks `vendor/stb/android/libstb.a`.
- `src/android_main.odin` (`#+build linux:android`) is the Android entry:
  Odin's `native_app_glue` exports `ANativeActivity_onCreate`, the bundled
  `OdinActivity` loads `libsnapped.so`, and `main` runs on a looper thread.
  The raylib window loop in `main.odin` is the Linux path — raylib's android
  backend owns its own activity lifecycle, which Odin's OdinActivity does not
  expose, so the on-device render path is the 01-06 Task 3 smoke's problem.
- Decode FFI link flags are per-platform: Linux links the nix-shell system
  ffmpeg (`-lavformat -lavcodec -lswscale -lavutil`); Android links the
  bundled LGPL arm64 libs (`-Lvendor/ffmpeg-android/arm64-v8a`) plus
  `-lEGL -lGLESv3` for raylib. `libsnapped.so`'s DT_NEEDED carries
  `libav*.so`/`libraylib.so`, all bundled beside it in the APK.

## Gotchas hit (kept so the next rebuild does not re-hit them)

- ffmpeg's configure needs `--enable-cross-compile` with the NDK clang or the
  C compiler test fails.
- raylib must be built **shared** for Android: its bundled stb_image/stb_image_write
  symbols would otherwise collide with the app's own `vendor/stb` archive
  (static raylib exports them globally; shared hides them).
- clay.a / libstb.a must be compiled `-fPIC` — they link into a shared object.
- ffmpeg builds `lib<name>.so.<major>` per subdir but the SONAME is already
  the unversioned `lib<name>.so`; bundle the versioned file under the plain
  name (Android loads by exact filename, DT_NEEDED matches the soname).
- `odin build` does not create the output directory (`mkdir -p bin/android`).