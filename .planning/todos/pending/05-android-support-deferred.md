---
name: android-support-deferred
captured: 2026-12-28
what: "Android support deferred from phase 01: on-device decode verification, SAF storage, and the full touch-only flow"
severity: medium
context: "Deferred 2026-12-28 to focus on Linux desktop; blocked on arm64 test hardware and an Android UI render-path decision — detailed breakdown lives in plans 01-06/01-07"
files:
  - .planning/phases/01-live-photo-v1/01-06-PLAN.md
  - .planning/phases/01-live-photo-v1/01-07-PLAN.md
  - src/android_main.odin
---

## Problem

Android was a v1 platform for snappEdd, but on-device verification is blocked on this host:

- The APK is arm64-v8a only; the host is x86_64 NixOS with no arm64 device. x86_64 Waydroid images need an ARM translation layer (libndk_translation/libhoudini) that isn't installed, and 01-06 found arm64 ffmpeg decode SIGILLs under `ndk_translation` even with `--disable-asm` (proven by a pure-C probe).
- The Android UI render path is an unresolved architectural decision: raylib's Android backend owns its own activity lifecycle, conflicting with Odin's bundled `native_app_glue` bootstrap — `src/android_main.odin` is currently a logging stub.
- Waydroid itself isn't usable yet: kernel 7.4.0 has Rust binder (`CONFIG_ANDROID_BINDER_IPC_RUST=y`) but lacks C `ANDROID_BINDER_IPC`/`ANDROID_BINDERFS`, so the NixOS waydroid module's `requiredKernelConfig` can't be satisfied; no binder nodes exist and setup needs root.

## Solution

When Android resumes:

1. Decide the Android UI render path (integrate raylib's Android backend vs. reconciling the `native_app_glue` lifecycle).
2. Establish an arm64 test path — either real arm64 hardware, or rebuild ffmpeg + raylib for `x86_64-android` so the app runs natively under Waydroid (Odin is already proven to emit x86_64-android shared libs).
3. Complete 01-06 task 3: on-device decode smoke test.
4. Implement 01-07: SAF storage (`ACTION_OPEN_DOCUMENT_TREE` + persistable permission, `src/android_saf.odin`, `FolderProvider` abstraction) and the full touch-only on-device flow.

## Research

- 01-06 tasks 1–2 complete: NDK r30 cross-compile (arm64-v8a), bundled LGPL ffmpeg 9.1 arm64 shared libs, signed debug APK that installs and launches (`bin/snappEdd-debug.apk`, package `org.snappEdd.snapped`).
- Waydroid investigation (2026-12-28): waydroid 1.6.3 present (user nix-env profile, not system), not initialized; kernel binder is Rust-only; no ARM translation layer; no adb/scrcpy on PATH.
- Feasibility artifact: Odin builds x86_64-android shared libs via `ODIN_ANDROID_NDK` + `-target:linux_amd64 -subtarget:android -build-mode:shared` (verified: ELF64 x86-64 Android `.so`).

## Decisions

- 2026-12-28 (user): defer Android; focus on Linux desktop. Android to be revisited later as its own effort.
- Plans 01-06/01-07 remain in phase 01 as the detailed task breakdown for when Android resumes.