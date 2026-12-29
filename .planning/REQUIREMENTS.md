# Requirements: snappEdd

**Defined:** 2026-12-27

## v1 requirements (phase 01: live-photo-v1)

| ID | Requirement | Phase | Status |
|-------|-------------------------------------------|---------|---------|
| SNAP-01 | The user can point the app at a folder and browse the GF9 motion files (MP4s) it contains; existing JPGs in the folder are never touched | 01-live-photo-v1 | Pending |
| SNAP-02 | The user can scrub a motion file frame-by-frame and preview any frame before saving | 01-live-photo-v1 | Pending |
| SNAP-03 | Saving a frame writes a JPEG named after its source MP4 — source base name + frame marker (e.g. `P1020803_f0042.JPG`) | 01-live-photo-v1 | Pending |
| SNAP-04 | A saved frame's EXIF is lifted verbatim from the source MP4's embedded `PANA` payload — DateTimeOriginal, exposure block, and camera make/model match the camera's own extractions | 01-live-photo-v1 | Pending |
| SNAP-05 | Saved frames land in the source MP4's folder by default, and the user can choose a different output folder | 01-live-photo-v1 | Pending |
| SNAP-06 | The app never overwrites an existing output file — it uses the next free frame marker | 01-live-photo-v1 | Pending |
| SNAP-07 | Every app function is operable by touch on Android and by keyboard on desktop Linux | 01-live-photo-v1 | Pending |
| SNAP-08 | On Android the app installs as a sideloadable APK and reads/writes user-selected storage | 01-live-photo-v1 | Pending |
| SNAP-09 | On Linux the app runs from source via README instructions and via a nix flake/package | 01-live-photo-v1 | Pending |
| SNAP-10 | The app's stack contains no Electron and no Rust | 01-live-photo-v1 | Pending |
| SNAP-11 | The phase's work roots at `00-experiments` and lands on master, which ends up containing only app code, build files, README, and LICENSE | 01-live-photo-v1 | Pending |
| SNAP-12 | master's README explains the project: browsing GF9 live photos, extracting frames with preserved EXIF and source-derived file names, and why the GF9's numbering created the need | 01-live-photo-v1 | Pending |
| SNAP-13 | The main screen is a Gwenview-style gallery: breadcrumb path bar, thumbnail grid with filenames (filmstrip-bordered video tiles, still JPG tiles), zoom slider, image/video count status bar, showing all media in the picked folder | 01-live-photo-v1 | Pending |
| SNAP-14 | The scrub view's filmstrip shows deduplicated unique frames of the clip (perceptual-hash dedupe), navigable by tap/click and arrow keys | 01-live-photo-v1 | Pending |
| SNAP-15 | The filmstrip badges the most horizon-level frames — per-frame tilt estimation surfaces which frames to pick | 01-live-photo-v1 | Pending |

## v2 requirements (phase 02: desktop-ux-fixes)

| ID | Requirement | Phase | Status |
|-------|-------------------------------------------|---------|---------|
| DUX-01 | A mouse click on a gallery tile (including MP4 clips) opens the scrub view; drag-scroll and the <8 px drag-vs-click threshold keep working | 02-desktop-ux-fixes | Complete |
| DUX-02 | Scrolling across the gallery shows no visible stall per scroll notch | 02-desktop-ux-fixes | Complete |
| DUX-03 | Gallery, scrub, and prompt UI text is readable at desktop scale — caption and bar sizes raised off the ≤ 12 px spec | 02-desktop-ux-fixes | Complete |
| DUX-04 | The UI is DPI-aware — fonts, tiles, and spacing scale together with the display's content scale (whole UI), so the interface is physically consistent across displays | 02-desktop-ux-fixes | Complete |
| DUX-05 | Dragging the window edge resizes the window and the grid/bars reflow to fit the new size | 02-desktop-ux-fixes | Complete |

## Deferred (v2+)

- macOS, Windows, and iOS platform support — deferred because v1 targets Linux + Android only.

## Out of scope

| Feature | Reason |
|--------------|--------------------------------------|
| Electron-based stack | excluded by user |
| Rust-based stack (e.g. Tauri) | excluded by user |

<!--
Conventions:
- Statuses: Pending → In progress → Complete | Blocked.
- IDs are <CAT>-<NN> (e.g. AUTH-01) once categories emerge; plain REQ-NN is fine to start.
- Every v1 requirement maps to exactly one phase; unmapped = roadmap gap.
- /skill:review verifies each requirement and flips its status to Complete.
-->
