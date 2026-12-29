---
map-impact: none
---

# Phase 01-live-photo-v1 Research

**Researched:** 2026-12-27 — inline run `01-research`

> **Evidence basis (read first).** The dispatch anticipated `web_search`/`glm_web_search`, but **neither tool was available in this research session** (toolset was read/grep/find/ls/write only; no repo web helpers found — grep for `web_search|glm_web` across `.agents/skills` returns nothing). All findings below therefore come from the researcher's training knowledge (cutoff ≈ early 2025), not live web verification. Qualitative platform facts (e.g. "PySide6 has no Android target", "SAF `ACTION_OPEN_DOCUMENT_TREE` is the folder pick/write pattern") are stable and high-confidence. Every version number, release date, repo owner handle, and package name is marked **[verify]** and must be confirmed by web search before the planner locks anything in. Nothing here is invented — hypotheses are labeled as such, per researcher discipline.

## Question

Three questions from the phase grilling (`.planning/phases/01-live-photo-v1/01-CONTEXT.md`, Open questions):

1. **Stack pick** for a cross-platform app (Linux + Android in v1; macOS/Windows/iOS later). Headliners: **Odin + Clay** and **Qt + Python (PySide6/PyQt)**. Hard constraints: no Electron, no Rust. Must run on Linux and Android with first-class touch AND keyboard. Linux: run from source + nix flake/package; Android: sideloadable APK. App: browse folders of Panasonic GF9 live photos (h264 MP4s ~1 s, 3504×2336), scrub frames, save a frame as JPEG with EXIF lifted from the MP4's embedded `PANA` payload.
2. **Video decode path** — how to decode individual frames from a ~1 s h264 MP4 reliably on Linux AND Android (ffmpeg subprocess vs platform-native APIs vs bundled decoder), how scrubbing UIs get preview frames, and licensing implications (GPL vs LGPL ffmpeg).
3. **Android storage access** — what the app must do to browse user photo folders and write JPEGs back on Android today; the cleanest pattern for "pick a folder, read MP4s, write JPGs into it".

## Findings

### Evidence-base caveat per finding

Unless a finding cites a repo file or CONTEXT.md, it is training knowledge as labeled above. **[v]** = version/date/handle detail to verify.

### Q1 — Stack candidates

#### Headliner A: Odin + Clay — language + layout primitive, not an app stack

- **Odin** (`https://github.com/odin-lang/Odin`, `https://odin-lang.org`) is an actively developed systems language with rolling releases **[v: activity, latest release]**. It has an `android` vendor target and cross-compiles to Android from Linux via the NDK **[v: verify vendor:android support status and toolchain requirements]**. nixpkgs ships an `odin` package **[v]**.
- **Clay** is a single-header, MIT-licensed C *dynamic layout* library popular in the Odin community **[v: repo owner handle — not verified this session; commonly cited as a `clay.h` single file]**. Clay does **layout only**: no widgets, no rendering, no event loop, no input handling, no file access, no dialogs, no media.
- Consequence for v1 scope: everything the app actually needs would be first-party work on both platforms:
  - **Android:** no UI toolkit exists for Odin on Android. The path is Odin → shared library (NDK cross-compile) → a Kotlin/Java shell app that creates a GL surface and forwards touch/key events through JNI, plus JNI calls for SAF folder picking, plus a bundled Android ffmpeg/decoder lib, plus EXIF handling — the Android half is effectively written in Kotlin anyway.
  - **Linux:** render via GLFW/SDL2/GL (Odin has SDL bindings in its vendor dir **[v]**), but still: directory picking, keyboard/touch event plumbing, ffmpeg binding, JPEG encode, EXIF injection — all hand-rolled.
- Video decode / EXIF ecosystem for Odin: none found in training knowledge — no established bindings, no EXIF library. (Absence-of-evidence finding: I have no knowledge of an Odin EXIF or libav package; a web search should confirm.)
- **Verdict (evidence-based):** Odin+Clay is viable as a *language study*, not as a v1 delivery vehicle for a media app on two platforms with touch+keyboard. Highest engineering cost of any candidate; every requirement SNAP-01…SNAP-10 touches unbuilt territory.

#### Headliner B: Qt + Python (PySide6/PyQt) — excellent Linux, Android is the blocker

- **PySide6** (official Qt for Python, `https://doc.qt.io/qtforpython-6/`, LGPL; PyQt is GPL/commercial — PySide is the permissive-friendly choice **[v: current Qt/PySide6 versions, 6.7/6.8 era])**. Linux desktop support is first-class: `pip install PySide6` works on Linux; Qt handles keyboard and touch (Qt point/tablet events, QShortcut) well. nixpkgs ships `pyside6` in its Python package set **[v]** — a nix flake for Linux (SNAP-09) is straightforward: Python + pyside6 + ffmpeg.
- **The Android problem:** Qt itself officially supports Android (Qt 6.x, `https://doc.qt.io/qt-6/android-getting-started.html`) — but **only for C++/QML**. There is **no official Qt Python binding for Android**, and no credible workaround in training knowledge:
  - **Chaquopy** (embeds CPython in Android apps, `https://chaquopy.com/`) ships pure-Python packages and ABI3-native wheels — **PySide6 is not available/packaged for Android ABIs**, and Qt-for-Android's native library layout is not something Chaquopy can carry **[v: confirm no PySide6 Android wheels exist]**.
  - **BeeWare/Briefcase** (`https://beeware.org/`) can package Python apps for Android, but its widget toolkit is Toga (early-stage Android support), and it does not package PySide6 for Android **[v]**. Briefcase Linux targets exist (`linux.appimage`, `linux.flatpak`, added ~BeeWare 1.6+ **[v]**) but are secondary.
  - **QPython/SL4A**-style runtimes are stale (last real activity years ago, Android-version-behind) **[v]**.
- So "Qt + Python" as a single codebase for Linux+Android **does not exist today** on available evidence. Options that *do* exist:
  - **Qt 6 QML/C++** (drop Python): official Android + Linux support, QtMultimedia for decode — but that abandons the Python half of the user's headliner.
  - **PySide6 for Linux only + separate native Android app**: two codebases, against the spirit of one app.
- EXIF on the Python side is easy: Pillow can write EXIF (`img.save(..., exif=exif_bytes)`) and `piexif` exists **[v: maintained status]** — but this only helps the Linux half.
- **Verdict:** Qt+Python wins Linux decisively and cannot ship the Android APK without dropping Python or forking the codebase.

#### Candidate C: Flutter — strongest out-of-the-box Linux+Android fit

- Officially supports **Android** (`flutter build apk` → directly sideloadable; `https://docs.flutter.dev/deployment/android`) and **Linux desktop** (`flutter build linux`, `https://docs.flutter.dev/platform-integration/linux/building`) **[v: current stable version/cadence — 3.x, ~quarterly releases as of cutoff]**. Google-backed, very active.
- **Touch + keyboard:** both first-class — Flutter's input system (gestures, `HardwareKeyboard`/`Shortcuts`/`Actions`) covers touch on Android and full keyboard on desktop without extra plumbing.
- **Video decode:** stock `video_player` (ExoPlayer/MPV-backed) is *not* frame-scrub-accurate. The credible route is a bundled ffmpeg: **ffmpeg-kit / ffmpeg_kit_flutter** packages ship prebuilt ffmpeg native libs for Android + desktop with **both LGPL and GPL build flavors** **[v: exact package names/versions]**, or **media_kit** (`https://github.com/media-kit/media-kit`, libmpv-based — mpv default builds are GPL **[v]**). A pub.dev package for direct frame extraction (`image_ffumpeg` or similar) may exist **[v: existence/license unverified]**.
- **EXIF:** Dart `exif` package on pub.dev is primarily a reader **[v]**. But the cleanest route is stack-independent (see Q2/Q3 below): the `PANA` payload contains a full JPEG-with-EXIF, and the EXIF APP1 segment can be **spliced byte-wise** into the encoded output JPEG — trivial in any language, and guarantees verbatim EXIF (SNAP-04).
- **Packaging:** APK sideload trivial. Linux from source: Flutter SDK + `flutter build linux`/`flutter run -d linux`. **Nix flake:** nixpkgs has a `flutter` package **[v]** but Flutter builds want the SDK + platform toolchains; a flake is feasible but heavier than a PySide6 flake — a genuine planning cost.
- **Costs:** Dart is a new language for the user (unknown preference); ~15–20 MB APKs; ffmpeg bundling is the main license/deployment wrinkle (manageable via LGPL flavor).
- **Verdict:** the only headliner-adjacent option where *both* v1 platforms are official, supported targets with first-class touch+keyboard and a routine APK path.

#### Candidate D: Compose Multiplatform (Kotlin/JVM) — native-feeling, more plumbing

- JetBrains-backed (`https://www.jetbrains.com/compose-multiplatform/`, `https://github.com/JetBrains/compose-multiplatform`), very active; **Android is its home turf**; **desktop (JVM/Linux) reached stable-ish status in the 1.6→1.7 line (~2024) [v: exact stabilization version/date]**. Kotlin, active language, strong long-term health.
- **Touch+keyboard:** touch native on Android; keyboard handling on Compose Desktop is good but less battle-tested than Android **[v]**. Desktop-Linux touchscreens are niche — the requirement (touch on Android, keyboard on desktop) fits.
- **Video decode:** Android side has **MediaCodec** (hardware h264 decode, built into the OS, zero licensing issues) and media3/ExoPlayer; desktop side would shell out to system ffmpeg or bundle JavaCV (ffmpeg LGPL builds) **[v]**. Two decode implementations, or one ffmpeg path shared via JVM process on desktop + MediaCodec on Android.
- **EXIF:** `androidx.exifinterface` reads/writes on Android **[v: write support scope]**; desktop needs manual APP1 splice or a Java EXIF writer (Drewno's metadata-extractor is read-only **[v]**). APP1 splice is the uniform answer again.
- **Packaging:** APK via Gradle — trivial sideload. Nix: JDK + Gradle packaging is possible but Gradle's dependency fetching fights sandboxed/offline nix builds **[v: feasibility judgment]** — heavier than PySide6, comparable to Flutter.
- **Verdict:** credible, native-feeling, but more first-party plumbing than Flutter for this specific app (decode on two platforms, EXIF writing on desktop).

#### Candidates E–G: surfaced for completeness

- **Kivy (Python)** (`https://kivy.org/`) — official Linux **and** Android support in one Python codebase (python-for-android toolchain), touch-first with keyboard support **[v: Android build ergonomics today]**. MIT-licensed, moderate activity. Video via GStreamer/ffmpeg depending on platform. This is the *only* single-Python-codebase route to both platforms — worth naming to the user since Qt+Python's Android half is broken; Kivy's desktop polish and widget set are well below Qt/Flutter.
- **Fyne (Go)** (`https://fyne.io/`, `https://github.com/fyne-io/fyne`) — desktop Linux + Android supported; Android packaging via `fyne package -os android` (needs Android SDK/NDK) **[v]**. But: cgo everywhere, ffmpeg via cgo bindings on Android is heavy lifting, and Go EXIF *writing* libraries are sparse in training knowledge. Higher friction than Flutter/CMP for this app.
- **Godot 4** (`https://godotengine.org/`, MIT) — supports Linux + Android, touch+keyboard, but it's a game engine: SAF folder access, EXIF writing, and ffmpeg frame extraction all need plugins/GDExtension work; no EXIF write support out of the box **[v]**. Mentioned only to close the "credible non-Electron/non-Rust" survey.
- **GTK (PyGObject/C/Vala)** — **eliminated**: no practical GTK application target for Android today **[v: confirm]**. Fails the Android constraint outright.
- **Excluded by constraints regardless:** Electron (banned), Tauri/Rust (banned).

#### Cross-cutting facts relevant to the pick

- Both v1 targets produce sideloadable/installable artifacts in every candidate above except where noted — APK generation is routine in Flutter, CMP, Kivy, Fyne; the differentiator is *codebase count* and *per-platform plumbing burden*.
- Nix flake difficulty ordering (evidence-weighted, **[v]**): PySide6 (easiest — nixpkgs python+pyside6) < Godot/Fyne (medium, cgo/engine) ≈ CMP (Gradle/JDK) ≈ Flutter (SDK + toolchains, possible but fiddly). Odin itself is in nixpkgs but you'd still be flaking your own NDK cross-build.
- Repo-shape note from CONTEXT decision #6: `origin/00-experiments` is a uv/python template whose scaffolding gets removed *if the stack isn't Python* — the pick determines whether that cleanup fires (PySide6 or Kivy keep Python; everything else deletes it).

### Q2 — Video decode path

Facts about the media (from CONTEXT.md, confirmed against real files there): ~1 s, h264 3504×2336 @ 29.97 fps + AAC → roughly **30–60 frames per clip**. This is the key fact: the clips are tiny, so *decode-whole-clip* strategies are cheap and frame-accurate seeking is nearly pointless.

- **Frame-accurate scrubbing pattern (platform-independent):** decode the entire clip once into a downscaled preview strip (e.g. 480–720 px wide: ~30 frames × ~0.5–1 MB ≈ 15–30 MB RAM — trivial), keep it cached in memory (optionally on-disk keyed by MP4 path+mtime); scrub UI pages through the cached strip; on save, decode that one frame at full 3504×2336 and encode JPEG. Full-res decode of a 1 s h264 clip takes well under a second on any modern device. This is how thumbnail-scrubbers generally work; seek-to-PTS tricks matter for long videos, not 1 s clips.
- **Linux options:**
  - **ffmpeg subprocess** (recommended default): `ffmpeg -i in.MP4 -vf scale=... -vsync 0 -f rawvideo -` piped to the app, or write a temp strip. Frame-accurate by construction (decode from start — clip is 1 s). ffmpeg is in nixpkgs and standard on distros; licensing: **decode-only h264 needs no GPL components** — ffmpeg's own h264 decoder is LGPL-2.1+ (see licensing bullet), so shipping/linking an **LGPL build is sufficient and keeps the app out of GPL territory** (`https://ffmpeg.org/legal.html` **[v: confirm current license text/version]**).
  - **Native bindings:** PyAV (`https://github.com/PyAV-Org/PyAV`, Python, libav bindings) for a Python stack; libav cgo/JNI otherwise. More integrated than subprocess, more build surface.
- **Android options:**
  - **No ffmpeg binary exists on Android** — a subprocess path requires bundling a statically-linked ffmpeg per ABI (arm64-v8a, armv7) inside the APK. Prebuilt options: ffmpeg-kit (LGPL flavor available **[v]**). Static linking has LGPL relinkability caveats; dynamic `.so` bundling is the clean route; for a personal sideloaded app the practical exposure is nil, but the artifact should record it.
  - **MediaCodec (platform-native):** hardware h264 decode built into every Android device, zero licensing issues, no bundling. Frame-accurate extraction requires decoding from a sync frame with flush handling; `MediaMetadataRetriever.getFrameAtTime()` is **approximate** (nearest keyframe-ish) — inadequate for SNAP-02 frame-scrub **[v: confirm current retriever behavior]**. For a 1 s clip, a straightforward MediaCodec decode-from-start loop is very manageable on Android-native stacks.
  - **libmpv/libav bundled via the framework** (Flutter's media_kit / ffmpeg-kit; CMP via JavaCV or bundled lib) — one decode implementation shared with desktop where possible.
- **Cross-platform consistency:** identical decoded pixels on Linux and Android matter for "the frame I previewed is the frame I saved". A single bundled decoder (ffmpeg LGPL) used on both platforms guarantees this; platform-native MediaCodec (Android) + system ffmpeg (Linux) can differ in color range/chroma handling (h264 full-range vs limited-range is a classic pitfall at 8-bit consumer footage **[v: GF9 files may be limited-range — worth checking with ffprobe during planning]**).
- **EXIF delivery (SNAP-04):** CONTEXT already settled the source — the MP4's `moov/udta/PANA` atom contains an embedded JPEG (`FFD8 FFE1`) with full EXIF. The stack-independent implementation: parse the JPEG segment chain, extract the APP1/Exif payload, encode the scrubbed frame as JPEG, splice APP1 in immediately after SOI. Verbatim by construction, no EXIF library needed on any platform. (Note: the *image* in the PANA payload is not necessarily the frame the user scrubs to — decision #7 only locks EXIF verbatim, which this satisfies.)

### Q3 — Android storage access

- **Scoped storage is mandatory-era policy:** since Android 10 (API 29) scoped storage is the default, and apps targeting SDK 30+ (Android 11) have it enforced (`https://developer.android.com/about/versions/10/storage`, `https://developer.android.com/training/data-storage/use-cases` **[v: current API-level guidance wording]**).
- **The three routes, judged:**
  - `MANAGE_EXTERNAL_STORAGE` ("All files access", API 30+, `https://developer.android.com/about/versions/11/all-files-access-permission`): full filesystem, but user must grant via a Settings screen, Google Play restricts the permission to narrow use cases, and it's the bluntest tool. Sideloading dodges Play review but not the UX/clunkiness. **Not the cleanest.**
  - **MediaStore** (`https://developer.android.com/training/data-storage/shared/media`): indexes media content; querying *videos* in an arbitrary folder and writing JPEGs back into the *same folder as owned entries* is awkward and historically media-type-scoped. **Wrong tool for this job.**
  - **SAF — `ACTION_OPEN_DOCUMENT_TREE`** (`https://developer.android.com/training/data-storage/use-cases` → "Access files in external storage"): the canonical pattern. User picks the camera folder once; app calls `takePersistableUriPermission` on the returned tree URI (survives restarts, no re-prompt); reads MP4s via `DocumentsContract.queryChild` + `openInputStream`; writes JPEGs via `DocumentsContract.createDocument` into the same tree. No runtime permissions, works from API 21 up, works on any folder (unlike MediaStore's media-only history), and is exactly "pick a folder, read, write" — SNAP-08's pattern.
- **Framework support variance (the real planning risk):** SAF is an Android API, so the question becomes how each candidate stack reaches it —
  - Native Kotlin/CMP: `DocumentsContract` directly — first-class.
  - Flutter: plugin ecosystem — `file_picker` supports directory selection on Android (SAF-backed) and document plugins exist **[v: which plugin, current version, write-into-tree support]** — needs verification during planning; worst case is a small Kotlin plugin over `DocumentsContract`.
  - Qt: QFileDialog on Android routes through native pickers and Qt 6 handles `content://` URIs partially **[v: verify write-into-SAFTree support — this is a known soft spot]**.
  - On first folder pick, the app should also detect the GF9 layout (folders containing `P*.MP4` + `P*.JPG`) to satisfy SNAP-01's "browse the motion files it contains".
- Linux side has no analogous constraint — plain filesystem paths; folder choice is a native directory dialog (or a typed path).

## Verification pass (orchestrator, 2026-12-27, live web search)

The dispatch's web tools were unavailable to the researcher session; the orchestrator ran the verification sweep afterward. Load-bearing corrections:

- **PySide6-on-Android is real — the research's central negative is outdated.** Qt ships official Android wheels since **Qt 6.8** and an official deployment tool, **`pyside6-android-deploy`** (doc.qt.io — arm64-v8a + x86_64; Unix host, Python 3.10+; internally buildozer/python-for-android with `--requirements=pyside6,shiboken6`). Current line: **Qt for Python 6.12** (release notes Oct 2026; Android wheel fixes, host Pythons 3.10–3.14, 16 KB page support). Community tooling exists too (PySide6-Android-Native: Chaquopy-runtime APKs, 7–15 s incremental rebuilds vs 30–60 min p4a builds). So Qt+Python is a single-codebase Linux+Android path — the research's "does not exist today" verdict is **wrong as of 2025–2026**.
- **Qt-on-Android storage:** Qt 6 implements a DocumentsContract-backed file hierarchy for Android shared storage (Qt blog "Qt for Android Storage Updates", refreshed Oct 2025) — but community libraries (StorageKit) still document gaps: **no persistable permissions, no create/rename/move/delete through content URIs**. The write-into-SAFTree gap is real and is the hidden Android workload for any Qt route.
- **Odin shipped first-class Android in dev-2026-11** (Nov 3, 2026): `-subtarget:android` arm64/arm32/amd64/i386 at API 29+, NDK + Java bindings, `odin bundle android` → signed APK/AAB, NativeActivity examples, "no Java, no Gradle". The research's "no Android target" is outdated — but the support is **weeks old**, and Clay remains layout-only: video decode, EXIF, SAF, file dialogs, and widgets are all still first-party work. Verdict stands (highest-effort option), with the caveat removed.
- **Flutter ecosystem confirmed active for exactly this app shape:** `ffmpeg_kit_flutter_new` (GPL, Nov 2026) / `ffmpeg_kit_extended_flutter` (FFmpeg 9.0.3, Dec 2026, incl. Linux) / maintained `ffmpeg_kit_flutter` fork (upstream arthenica FFmpegKit is no longer developed); **`nokarin-dev/FrameExtractor`** is a shipped Flutter app doing local-video frame extraction with bundled ffmpeg (Linux + Windows + Android builds). Flutter remains the smoothest both-platforms path; decode via bundled ffmpeg is a proven pattern.
- **Compose Multiplatform:** desktop (Windows/macOS/Linux) is badged stable (Sept 2026 commentary); version 1.13.0-rc01 in circulation (4 days ago). CMP remains credible.
- **GF9 file color facts (settled, from ffprobe on the real corpus):** `pix_fmt=yuvj420p`, `color_range=pc` (**full range**), `color_space=bt709`, **exactly 30 frames per clip** @ 29.97 fps, 3504×2336. The full-range flag is load-bearing: the decode pipeline must preserve it (JPEG from yuvj420p/full-range is the standard, correct conversion path — but limited-range-assuming decoders will visibly wash out the output).

## Recommendation

The evidence does not support either headliner as-is: **Qt+Python has no Android target** (PySide6 cannot ship to Android; the Android half would require dropping Python or a second codebase), and **Odin+Clay is a language plus a layout primitive with no UI toolkit, no Android app plumbing, and no media/EXIF ecosystem** — v1 on Odin is effectively an OS-project. The credible single-codebase candidates for Linux+Android with first-class touch+keyboard are **Flutter** (both platforms official, routine APK, keyboard+gestures built in; costs: Dart, heavier nix flake, ffmpeg bundling) and **Compose Multiplatform** (native Android decode via MediaCodec + JetBrains-backed JVM desktop; costs: more first-party decode/EXIF plumbing, Gradle-in-nix friction). **Kivy** is the sole way to keep *one Python codebase* on both platforms if staying in Python matters more than desktop polish; **PySide6 remains the best Linux-only option** if the user would accept Linux-first with Android deferred. The decode path should be **decode-whole-clip into a cached downscaled preview strip, full-res decode on save** (clips are ~30–60 frames — accuracy comes free), via an **LGPL ffmpeg** on Linux (decode-only h264 is LGPL-clean; no GPL components needed) and a bundled ffmpeg or MediaCodec on Android, with EXIF delivered by **APP1 splice of the PANA payload** on every platform, and Android storage via **SAF `ACTION_OPEN_DOCUMENT_TREE` + persistable permission**. This is a recommendation of what the evidence points to — the pick is the user's.

## Risks / unknowns

- **⚠️ No live web verification was possible this session** (web_search/glm_web_search absent from the toolset). Every **[v]**-marked item — versions (Qt 6.x/PySide6, Flutter 3.x, CMP 1.6/1.7, ffmpeg), release dates, repo handles (Clay's owner, ffmpeg-kit package names), package existence (`image_ffumpeg`, nixpkgs `flutter`/`odin`/`pyside6`), and the Chaquopy/PySide6 Android claim — is training-data hypothesis (cutoff ≈ early 2025) and **must be re-confirmed by a web-connected run before the plan locks a stack**. The qualitative architecture of the answer (headliner gaps, decode pattern, SAF pattern, licensing shape) is stable knowledge and low-risk, but this research set was posed as "evidence via web search" and was not delivered as such.
- **Qt-on-Android-with-Python is a load-bearing negative** — if a web search finds a PySide6/Android path I don't know about, the Qt+Python calculus changes materially. Worth an explicit search.
- **h264 color range on GF9 files** (full vs limited range) is unverified; a wrong assumption visibly shifts saved JPEG colors. Check with `ffprobe` on the sample corpus during planning.
- **ffmpeg LGPL static-vs-dynamic linking on Android** needs a licensing read at plan time if the bundled-ffmpeg route is chosen (LGPL §4 relinkability; practically moot for personal sideload, but the artifact should record the decision).
- **SAF plugin quality on Flutter/Qt** is unverified; if plugin write-into-tree support is thin, budget a small native plugin (Kotlin) — that's the hidden Android workload in any non-native stack.
- **Nix flake effort is stack-dependent and unmeasured** (SNAP-09): Flutter/CMP flakes are materially more work than a PySide6 flake; nobody has tried either in this repo yet.
- Unanswered from the questions themselves: **user language preference** (Dart/Kotlin/Python/C-ish) was not part of the grilling and is the natural tiebreaker among the credible candidates — raise in confirmation.