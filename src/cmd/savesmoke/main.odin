package main

// savesmoke — headless end-to-end check of the saved-frame pipeline
// (01-03 Task 4; this same command is the Android on-device check in 01-07):
// decode one frame of a clip at full resolution, lift the camera's PANA APP1
// verbatim, encode + splice + write under a next-free source-derived name.
//
//   savesmoke <clip.MP4> <frame-index> [output-dir]
//
// output-dir defaults to the clip's own folder. Exits non-zero if the PANA
// APP1 is missing — a saved frame without EXIF is a bug, not a fallback
// (SNAP-04 is the whole point of the pipeline).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import app "local:src"

fail :: proc(msg: string) {
	fmt.eprintln("savesmoke error:", msg)
	os.exit(1)
}

usage :: proc() {
	fmt.eprintln("usage: savesmoke <clip.MP4> <frame-index> [output-dir]")
	os.exit(2)
}

main :: proc() {
	if len(os.args) < 3 do usage()
	clip := os.args[1]
	index, ok := strconv.parse_int(os.args[2], 10)
	if !ok do fail(fmt.aprintf("bad frame index: %s", os.args[2]))
	if index < 0 do fail("negative frame index")

	// Default output dir: the clip's own folder.
	out_dir := ""
	if len(os.args) >= 4 do out_dir = os.args[3]
	if len(out_dir) == 0 {
		if i := strings.last_index(clip, "/"); i >= 0 do out_dir = clip[:i]
		if len(out_dir) == 0 do out_dir = "."
	}

	// PANA lift first: no PANA → no save (SNAP-04).
	mp4_data, rerr := app.read_whole_file(clip)
	if rerr != "" do fail(rerr)
	app1 := app.find_pana_app1(mp4_data)
	if len(app1) == 0 do fail(fmt.aprintf("no PANA APP1 in %s — nothing to lift", clip))
	// NOTE: app1 views mp4_data (find_pana_app1 contract) — the buffer must
	// stay alive until save_frame_jpeg has spliced the segment out.

	f, derr := app.decode_frame_full(clip, cast(i32) index)
	if derr != "" do fail(derr)

	// base = file stem (directory + extension stripped)
	base := clip
	if i := strings.last_index(clip, "/"); i >= 0 do base = clip[i+1:]
	if i := strings.last_index(base, "."); i >= 0 do base = base[:i]

	out_path := app.frame_output_name(out_dir, base, index)
	msg := app.save_frame_jpeg(f, app1, out_path)
	if msg != "" do fail(msg)

	// Prove the write landed: re-read the header — SOI, then the spliced
	// APP1. A saved frame whose EXIF went missing is a bug, not a fallback.
	written, werr := app.read_whole_file(out_path)
	if werr != "" do fail(werr)
	if len(written) < 4 || written[0] != 0xff || written[1] != 0xd8 ||
		written[2] != 0xff || written[3] != 0xe1 {
		delete(written)
		fail(fmt.aprintf("saved %s is missing the spliced APP1 — internal error", out_path))
	}
	delete(written)

	fmt.printf("saved %s (exif: yes, pana_app1: %d bytes)\n", out_path, len(app1))
}