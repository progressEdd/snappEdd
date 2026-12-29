---
issue: "#27"
wave: 9
depends_on: []
target: master
fixes: 01-06
---

# Plan 01-FX3: Make `build.sh apk` fail early with a deferral pointer and de-stale scripts/README-android.md

**Objective:** Close VERIFICATION gap 3 — the 01-08 reshape (`a9965bc`) removed `android/AndroidManifest.xml` and `android/res/values/strings.xml` from the tracked tree (Task-4 allow-list, Android deferred), but `build.sh`'s `apk` mode still `cp`s both files (fails with an opaque "No such file" deep inside bundle assembly, after the heavy cross-build), and `scripts/README-android.md` calls the manifest "the committed manifest source" — no longer true from a clean checkout. `./build.sh android` (shared-lib target) is unaffected; Android APK work is deferred by recorded user decision (`01-CONTEXT.md` → `## Skipped plans`, todo `05-android-support-deferred`).

**Fix shape (and why not the alternative):** VERIFICATION offers two smallest fixes — restore `android/` from history (`e72f4e8`), or update `build.sh`/`scripts/README-android.md` to reflect the deferral. This plan takes the **second**: restoring the files would re-add a root `android/` directory that 01-08's recorded tree-shape acceptance ("root contains exactly: README.md, LICENSE, NOTICE, flake.nix, build.sh, .gitignore, src/, vendor/, scripts/") deliberately excludes while Android is deferred, and 01-08-SUMMARY.md already records the path as fully reconstructible from git history + this doc. So: guard `apk` mode to fail fast with the reconstruct command, and correct the doc to say where the manifest source lives now. The `fixes:` field points at 01-06 because `build.sh`'s apk mode and `scripts/README-android.md` are 01-06 deliverables; the removal itself was 01-08 Task 4 acting as recorded.

## Tasks

<task>
<name>Task 1: Guard `apk` mode in build.sh with an early, actionable failure</name>
<files>build.sh</files>
<action>
In the `if [ "$MODE" = "apk" ]; then` block, insert the guard as the FIRST statements — before the `SDK=` check — so the failure is immediate and never follows a full NDK cross-build:

```bash
	# Android APK pipeline is deferred (todo 05-android-support-deferred): the
	# manifest source (android/AndroidManifest.xml + res/) was removed from the
	# tracked tree by the 01-08 reshape (a9965bc) to keep master app-code-only.
	# Fail fast with the reconstruct command instead of an opaque cp error later.
	if [ ! -f android/AndroidManifest.xml ]; then
		echo "apk mode: android/AndroidManifest.xml is not in the tracked tree."
		echo "Android APK packaging is deferred (todo 05-android-support-deferred)."
		echo "Reconstruct the manifest source first:  git checkout e72f4e8 -- android/"
		echo "(see scripts/README-android.md for the full Android build path)"
		exit 1
	fi
```

The existing `cp android/AndroidManifest.xml` / `cp android/res/values/strings.xml` lines stay as they are — once the files are reconstructed they work unchanged. Do not touch the `android` (shared-lib) mode or the Linux path.
</action>
<verify>
```bash
bash -n build.sh && echo SYNTAX-OK
# guard present and names the reconstruct command + the todo:
grep -q 'git checkout e72f4e8 -- android/' build.sh && echo OK
grep -q '05-android-support-deferred' build.sh && echo OK
# guard precedes the first manifest cp and the SDK default (line numbers must ascend):
grep -n 'android/AndroidManifest.xml is not in the tracked tree' build.sh | head -1
grep -n 'cp android/AndroidManifest.xml' build.sh
grep -n 'ODIN_ANDROID_SDK:-' build.sh
```
</verify>
<acceptance_criteria>
- `bash -n build.sh` exits 0
- `build.sh` contains `git checkout e72f4e8 -- android/` and `05-android-support-deferred` inside the apk-mode block, positioned before the `ODIN_ANDROID_SDK` default assignment and before the first `cp android/AndroidManifest.xml`
- The guard's message names todo `05-android-support-deferred` and points at `scripts/README-android.md`
- The `android` shared-lib mode and the Linux build path are byte-unchanged
</acceptance_criteria>
</task>

<task>
<name>Task 2: De-stale scripts/README-android.md (manifest source location + deferral status)</name>
<files>scripts/README-android.md</files>
<action>
Two edits; keep the rest of the document byte-unchanged.

1. Add a deferral banner directly under the intro paragraph ("Reproducible toolchain + commands for the Android arm64-v8a build. …"):

```markdown
> **Status (deferred):** Android packaging is deferred by user decision
> 2026-12-28 (`01-CONTEXT.md` → `## Skipped plans`, todo
> `05-android-support-deferred`). The manifest source (`android/`) was removed
> from the tracked tree by the 01-08 reshape; `./build.sh apk` fails fast with
> the reconstruct command until it is restored. `./build.sh android`
> (arm64 shared-lib cross-build) still works as documented below.
```

2. Replace the paragraph beginning `` `android/AndroidManifest.xml` (+ `android/res/values/strings.xml`) is the committed manifest source: `` with:

````markdown
`android/AndroidManifest.xml` (+ `android/res/values/strings.xml`) was the
committed manifest source (package `org.snappEdd.snapped`, activity
`org.odin_lang.OdinActivity`, `meta-data android.app.lib_name = snapped`
→ `lib/arm64-v8a/libsnapped.so`) until the 01-08 tree reshape removed it.
Reconstruct it from git history when the Android follow-up picks it up:

```sh
git checkout e72f4e8 -- android/
```
````

Keep the paragraph's trailing sentence ("The bundle dir assembles every shared lib — `libsnapped.so`, `libraylib.so`, the four `libav*.so`/`libswscale.so` — into `lib/arm64-v8a/`; …") intact.
</action>
<verify>
```bash
grep -q '05-android-support-deferred' scripts/README-android.md && echo OK
grep -q 'git checkout e72f4e8 -- android/' scripts/README-android.md && echo OK
grep -q 'is the committed manifest source:' scripts/README-android.md && echo STALE || echo OK
# the rest of the doc survives: the bundle-dir sentence is still there
grep -q 'The bundle dir assembles every shared' scripts/README-android.md && echo OK
grep -q 'org.snappEdd.snapped' scripts/README-android.md && echo OK
```
</verify>
<acceptance_criteria>
- `scripts/README-android.md` contains the deferral banner citing todo `05-android-support-deferred` and `./build.sh android`'s continued validity
- The stale claim `is the committed manifest source:` is gone, replaced by the reconstruct command `git checkout e72f4e8 -- android/`
- The package/activity/lib_name facts (`org.snappEdd.snapped`, `org.odin_lang.OdinActivity`, `lib_name=snapped`) are preserved in the corrected paragraph
- All other sections (toolchain table, build commands, on-device smoke status, platform guards, gotchas) are byte-unchanged
</acceptance_criteria>
</task>

## Verification

Before declaring this plan complete:

- [ ] `bash -n build.sh` passes; the apk guard is the first thing apk mode does
- [ ] From a clean checkout, `./build.sh apk` (on a machine with the NDK) exits 1 with the deferral message and the `git checkout e72f4e8 -- android/` pointer — NOT an opaque `cp: cannot stat 'android/AndroidManifest.xml'` after the cross-build
- [ ] `./build.sh android` and the plain Linux `./build.sh` paths are untouched
- [ ] `scripts/README-android.md` no longer describes removed files as committed sources, and the deferral is stated up front
- [ ] This plan writes files under `build.sh` + `scripts/` only — never STATE.md, ROADMAP.md, or anything under `.planning/` beyond this plan's own SUMMARY
