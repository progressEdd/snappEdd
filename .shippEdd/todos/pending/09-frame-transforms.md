---
name: frame-transforms
captured: 2026-12-29
what: "Rotate, mirror, and flip a video — applying to all frames — the way Gwenview does"
severity: low
context: "New feature: per-clip orientation transforms (rotate/mirror/flip) set once and carried into every frame the scrub view shows and the save flow writes"
files:
  - src/save.odin
  - src/frames.odin
  - src/photos.odin
---

## Problem

not stated — capability gap: snappEdd has no orientation controls, while Gwenview (the app this project mirrors) lets the user rotate/mirror/flip and carries the transform through to extracted/saved frames.

## Solution

- Per-clip transform state (rotate 90° steps, mirror, flip) set in the scrub view.
- The transform applies to **all frames**: the scrub filmstrip preview and every frame written by the save pipeline (`<base>_fNNNN.JPG` output).
- Decide whether the transform is baked at save time (JPEG pixels rotated — traceable, self-contained) or stored as EXIF Orientation (lossless but camera/viewer-dependent) — baked pixels are the safer default for a tool whose promise is "the frame you picked is the frame you get".

## Research

Gwenview as the parity reference: https://github.com/kde/gwenview — it exposes rotate/mirror/flip and applies them to the frame being worked on.

## Decisions

none