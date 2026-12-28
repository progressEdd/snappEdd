---
status: blocked  # complete | blocked — a blocked run still writes this record in full
duration: ~170min
key-files:
  created:
    - scripts/build-ffmpeg-android.sh
    - scripts/build-raylib-android.sh
    - scripts/README-android.md
    - src/android_main.odin
    - vendor/ffmpeg-android/LICENSE-ffmpeg.md
    - vendor/ffmpeg-android/arm64-v8a/libavformat.so
    - vendor/ffmpeg-android/arm64-v8a/libavcodec.so
    - vendor/ffmpeg-android/arm64-v8a/libavutil.so
    - vendor/ffmpeg-android/arm64-v8a/libswscale.so
    - android/AndroidManifest.xml
    - android/res/values/strings.xml
  modified:
    - build.sh
    - src/main.odin
    - src/save.odin
    - vendor/clay/clay.odin
    - .gitignore
requirements-completed:
  - "Task 1 — NDK + Android cross-compile (arm64-v8a shared lib): COMPLETE"
  - "Task 2 — bundled LGPL ffmpeg 9.1 arm64 shared libs: COMPLETE"
  - "Task 3 — APK bundle/sign/install/launch: PARTIAL (see deviations)"
key-decisions:
  - "raylib bundled as a SHARED lib on Android (not static): static raylib exports its stb_image/stb_image_write symbols globally and collides with the app's own vendor/stb archive; shared hides them via C_VISIBILITY_PRESET."
  - "clay.a / libstb.a compiled -fPIC for the android target — they link into a shared object."
  - "Android entry lives in src/android_main.odin behind #+build linux:android (Odin forbids `import` inside `when`); main.odin dispatches to it under ODIN_PLATFORM_SUBTARGET == .Android."
  - "Decode FFI link flags are per-platform: Linux links nix-shell system ffmpeg; Android links the bundled LGPL arm64 libs + -lEGL -lGLESv3."
  - "Debug keystore is a personal sideload key (keys/ gitignored, never committed) per plan decision 11."
deviations:
  - "Task 3 not fully verifiable: the Android UI render path is not implemented (android bootstrap is a logging stub) and on-device decode is blocked by the emulator's ARM translator — details below."
---

# Plan 01-06 Summary: Android — NDK cross-build, bundled ffmpeg, APK smoke test

The Odin codebase now cross-compiles to an arm64-v8a Android shared library against a bundled LGPL ffmpeg 9.1, bundles into a signed debug APK that installs and launches on an Android 15 emulator — but the on-device gallery UI does not render and the decode probe cannot be verified on the x86_64 emulator, so Task 3's acceptance criteria are not fully met.

## Accomplishments

- **Android cross-build works.** `./build.sh android` produces `bin/android/libsnapped.so` — a verified AArch64 ELF whose DT_NEEDED carries `libavformat/libavcodec/libavutil/libswscale/libraylib/libEGL/libGLESv3`. Linux default build still passes.
- **Bundled LGPL ffmpeg.** `scripts/build-ffmpeg-android.sh` cross-builds ffmpeg 9.1 (arm64-v8a, API 29, `--disable-everything` + mov demux / h264 decode+parser / file protocol) and bundles four AArch64 shared libs (unversioned SONAMEs) into `vendor/ffmpeg-android/arm64-v8a/`, with `LICENSE-ffmpeg.md` recording the LGPL dynamic-linking posture and build provenance. Re-run reproduces the libs.
- **raylib 6.2 arm64 shared lib** via `scripts/build-raylib-android.sh` (NDK CMake toolchain), bundled beside the app lib.
- **Signed debug APK.** `./build.sh apk` assembles `android-bundle/` (manifest + res + all six `.so` under `lib/arm64-v8a/`) and runs `odin bundle android` → `bin/snappEdd-debug.apk`. `apksigner verify` passes (CN=snappEdd debug); `aapt2 dump badging` reports `native-code: 'arm64-v8a'` and launchable `org.odin_lang.OdinActivity`.
- **On-device install + launch verified** on an Android 15 (API 35) x86_64 emulator with ARM64 translation: `adb install` succeeds; launching logs `snappEdd android starting` and `window created: 1080x2400` under logcat tag `snappEdd` — the library loads and `native_app_glue` runs `main`.
- **Reproducible toolchain documented** in `scripts/README-android.md` (versions, NixOS install commands, env vars, build/bundle commands, gotchas, and the on-device smoke status).

## Task commits

1. **Task 1 — NDK + Android cross-compile** — `0f75057` feat(01-06): NDK + Android cross-compile of the app (arm64-v8a shared lib)
2. **Task 2 — bundled LGPL ffmpeg arm64** — `85a4535` feat(01-06): bundle LGPL ffmpeg 9.1 arm64 shared libs (h264/mov/swscale)
3. **Task 3 — APK bundle + on-device smoke** — `e72f4e8` feat(01-06): bundle + sign debug APK, on-device install/launch verified

## Files created/modified

- `scripts/build-ffmpeg-android.sh` — cross-builds + bundles the four ffmpeg arm64 shared libs; verifies AArch64 ELF + SONAME.
- `scripts/build-raylib-android.sh` — cross-builds raylib 6.2 as an arm64 **shared** lib (avoids the stb symbol collision static raylib causes).
- `scripts/README-android.md` — full reproducible toolchain + commands, env vars, gotchas, and the on-device smoke status / known gaps.
- `src/android_main.odin` — `#+build linux:android` Android entry: native_app_glue looper, window logging, and the `decode_clip_preview` probe against a pushed test clip.
- `vendor/ffmpeg-android/arm64-v8a/lib{avformat,avcodec,avutil,swscale}.so` + `LICENSE-ffmpeg.md` — bundled LGPL ffmpeg.
- `android/AndroidManifest.xml`, `android/res/values/strings.xml` — committed manifest source (package `org.snappEdd.snapped`, `OdinActivity`, `lib_name=snapped`).
- `build.sh` — `android` and `apk` modes (NDK env, per-ABI clay/stb `-fPIC` archives, raylib/ffmpeg artifact preconditions, per-platform ffmpeg link flags, bundle + sign step).
- `src/main.odin` — dispatches to `android_main()` under `ODIN_PLATFORM_SUBTARGET == .Android`; raylib window loop stays the Linux path.
- `src/save.odin`, `vendor/clay/clay.odin` — platform-guarded foreign imports (android archives vs Linux archives).
- `.gitignore` — android rebuild artifacts (`vendor/{clay,stb,raylib}/android/`), `android-bundle/`, `keys/`.

## Decisions & deviations

**Decisions:** raylib shared (not static) on Android to avoid the stb symbol collision; clay/stb compiled `-fPIC`; Android entry isolated in a `#+build linux:android` file because Odin forbids `import` inside `when`; per-platform ffmpeg link flags; personal gitignored debug keystore.

**Deviations / blockers (Task 3 acceptance not fully met):**

1. **Android UI render path not implemented.** Task 3 requires "app window renders on device; touch reaches the UI" (the dark folder-prompt window). The existing gallery UI is the raylib + Clay loop in `main.odin`, which is Linux-only. On Android, raylib's android backend owns its own activity lifecycle and conflicts with Odin's `native_app_glue` (a single `ANativeActivity_onCreate`), so `src/android_main.odin` is deliberately a logging bootstrap — the window is created by the system but renders no UI and handles no touch. Carrying the UI onto Android is an architectural decision (raylib android backend integration vs a native Odin UI) that the plan did not specify; it belongs in a follow-up plan, not a 01-06 deviation.

2. **On-device decode not verifiable on the emulator.** Task 3 requires "logcat confirms bundled libav* loaded and a test clip decodes to 30 frames on-device." The decode probe is wired (`src/android_main.odin` runs `decode_clip_preview` against `test.MP4` pushed to the app's external files dir), but it SIGILLs on the x86_64 emulator. This was proven to be the emulator's `ndk_translation`, **not** the app: a pure-C probe (no Odin) calling the same ffmpeg API also SIGILLs after `avformat_open_input` succeeds — even against a `--disable-asm` ffmpeg build — while a hello-world arm64 binary runs fine. ffmpeg's arm64 decode path needs a **real arm64 device** to verify.

**Where I stopped:** Tasks 1 and 2 are complete and committed. Task 3's packaging is complete and committed (APK builds, signs, installs, launches). The two Task 3 acceptance criteria above remain unverified/unimplemented and need (a) a planning decision on the Android UI path and (b) a real arm64 device for the decode smoke.

## Next phase readiness

- **Ready:** the Android toolchain, cross-build, bundled ffmpeg, and APK pipeline are reproducible and documented; a real arm64 device can immediately run `./build.sh apk` + `adb install` and observe the decode probe (the FFI path is wired and the mov demux + `avformat_open_input` already run on-device).
- **Blocking for 01-07 (SAF storage + on-device save):** the Android UI render path must be decided and implemented first — 01-07's save flow needs a running Android UI to attach to. The raylib-Android vs `native_app_glue` lifecycle conflict is the key design question to resolve before 01-07.
- **Observation (outside plan):** the emulator's ARM translation is not instruction-complete for ffmpeg's arm64 decode path; CI-style on-device decode checks will require real hardware or an arm64 host.