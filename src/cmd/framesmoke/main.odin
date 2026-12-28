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
// Exits non-zero if any clip fails to decode, or if dedupe leaves 30/30
// unique on a clip whose consecutive frames are byte-identical in dHash
// (that would mean the dedupe threshold is broken, not that the clip is
// genuinely 30 distinct frames).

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
		fmt.printf("%s | raw=%d unique=%d badges=[%s] tilts=[%s]\n",
			app_scrub_basename(clip), len(frames), len(uniq), badge_str, tilt_str)

		// Sanity: 30/30 unique is only OK if no two consecutive frames share
		// a dHash — otherwise dedupe is broken (Task 1's threshold bar).
		if len(uniq) == len(frames) && len(frames) > 1 {
			for i := 1; i < len(frames); i += 1 {
				if app.hash_dist(app.dhash(frames[i-1]), app.dhash(frames[i])) == 0 {
					fmt.eprintf("%s | DEDUPE-FAIL: consecutive frames share a dHash but stayed unique\n",
						app_scrub_basename(clip))
					bad = true
					break
				}
			}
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