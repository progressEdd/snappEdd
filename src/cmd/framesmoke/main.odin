package main

// framesmoke — headless dedupe/badge validation over the corpus (01-05 Task
// 4; makes Task 1's sanity bar a repeatable command):
//
//   odin build src/cmd/framesmoke -out:bin/framesmoke
//   bin/framesmoke "$HOME/Pictures/Photos taken/michigan-trip/michigan-trip-pics-lumix" 10
//
// Decodes up to N corpus clips at preview width 320 (fast — dedupe/badge
// math is resolution-independent enough for validation), prints per clip:
//
//   <basename> | raw=30 unique=<U> badges=[indices] tilts=[…]
//
// Exits non-zero if any clip fails to decode, or if the novelty floor
// collapses a clip that demonstrably has motion: max consecutive-frame
// novelty ≥ NOVELTY_MIN_MEAN_DELTA with unique=1 means dedupe is broken,
// not that the clip is a still (research set A's mirror failure — 03-01
// Task 3; the old byte-identical-dHash check is replaced).

import "core:fmt"
import "core:os"
import "core:strings"
import app "local:src"

PREVIEW_W :: 320 // fast decode; validation, not pixels

fail :: proc(msg: string) {
	fmt.eprintln("framesmoke error:", msg)
	os.exit(1)
}

usage :: proc() {
	fmt.eprintln("usage: framesmoke <folder> [clip-count]")
	os.exit(2)
}

main :: proc() {
	if len(os.args) < 2 do usage()
	folder := os.args[1]
	limit := 10
	if len(os.args) >= 3 {
		n := 0
		for ch in os.args[2] { if ch >= '0' && ch <= '9' { n = n*10 + int(ch - '0') } }
		if n > 0 { limit = n }
	}

	// Collect .MP4 entries (sorted read_dir order is fine — the corpus is a
	// flat folder; we take the first `limit`).
	fis, derr := os.read_directory_by_path(folder, -1, context.allocator)
	if derr != nil do fail(fmt.aprintf("cannot read folder: %s", folder))
	clips := make([dynamic]string, 0, len(fis))
	for fi in fis {
		if fi.type != .Regular { continue }
		if strings.has_suffix(strings.to_lower(fi.name), ".mp4") {
			append(&clips, fmt.aprintf("%s/%s", folder, fi.name))
		}
	}
	os.file_info_slice_delete(fis, context.allocator)
	if len(clips) == 0 do fail("no .MP4 clips in folder")
	if len(clips) > limit {
		trunc := make([dynamic]string, 0, limit)
		for i := 0; i < limit; i += 1 { append(&trunc, clips[i]) }
		delete(clips)
		clips = trunc
	}

	bad := false
	for clip in clips {
		frames, err := app.decode_clip_preview(clip, PREVIEW_W)
		if err != "" {
			fmt.eprintf("%s | DECODE-FAIL %s\n", app_scrub_basename(clip), err)
			bad = true
			continue
		}
		uniq := app.unique_frame_indices(frames)
		badges := app.level_badges(frames, uniq)

		// Novelty metric (same mean_abs_delta over luma_grid grids the dedupe
		// uses): the largest consecutive-frame novelty inside the clip.
		grids := make([][]f32, len(frames))
		for i := 0; i < len(frames); i += 1 {
			grids[i] = make([]f32, app.NOVELTY_GW * app.NOVELTY_GH)
			app.luma_grid(frames[i], grids[i])
		}
		max_consecutive_delta: f32 = 0
		for i := 1; i < len(frames); i += 1 {
			d := app.mean_abs_delta(grids[i-1], grids[i])
			if d > max_consecutive_delta { max_consecutive_delta = d }
		}
		for g in grids { delete(g) }
		delete(grids)

		// tilts for every unique frame (99 ⇒ "no horizon") — built with
		// aprintf (no runtime string concatenation in this dialect).
		tilt_str := ""
		badge_str := ""
		for i := 0; i < len(uniq); i += 1 {
			fi := uniq[i]
			t := app.horizon_tilt(frames[fi])
			piece := fmt.aprintf("f%02d:%+.1f", fi, t)
			if len(tilt_str) == 0 { tilt_str = piece } else { tilt_str = fmt.aprintf("%s, %s", tilt_str, piece) }
			if fi in badges {
				bpiece := fmt.aprintf("%d", fi)
				if len(badge_str) == 0 { badge_str = bpiece } else { badge_str = fmt.aprintf("%s, %s", badge_str, bpiece) }
			}
		}
		fmt.printf("%s | raw=%d unique=%d max=%.1f badges=[%s] tilts=[%s]\n",
			app_scrub_basename(clip), len(frames), len(uniq), max_consecutive_delta, badge_str, tilt_str)

		// DEDUPE-FAIL (03-01 Task 3): real motion (consecutive novelty ≥ the
		// novelty floor) collapsed to a single unique frame — the mirror of
		// the old byte-identical-dHash failure, and exactly what P1040791
		// showed under the dHash policy.
		if max_consecutive_delta >= app.NOVELTY_MIN_MEAN_DELTA && len(uniq) == 1 {
			fmt.eprintf("%s | DEDUPE-FAIL: consecutive novelty %.1f ≥ floor %.1f but unique=1\n",
				app_scrub_basename(clip), max_consecutive_delta, app.NOVELTY_MIN_MEAN_DELTA)
			bad = true
		}
		for i := 0; i < len(frames); i += 1 { delete(frames[i].rgb) }
		delete(frames)
	}
	if bad do os.exit(1)
	fmt.printf("framesmoke: %d clips OK\n", len(clips))
}

// app_scrub_basename — basename helper (app package keeps its own private
// copy; the CLI does not export it).
app_scrub_basename :: proc(path: string) -> string {
	i := len(path)
	for i > 0 && path[i-1] != '/' { i -= 1 }
	return path[i:]
}