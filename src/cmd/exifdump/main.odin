package main

// exifdump — headless harness for the EXIF lift layer (src/exif.odin).
//
//   exifdump <file.MP4|file.JPG>   → APP1 segment on stdout, diagnostics (incl.
//                                    `orientation: <v>`, 04-06) on stderr
//   exifdump <dir>                  → corpus mode: `orientation: <v>` per media
//                                    file on stdout (04-06 Task 1 verify)
//
// Writes the extracted APP1 segment (FFE1 + len16 + payload, payload
// starting "Exif\0\0") as raw bytes to stdout; diagnostics (segment length,
// payload prefix) go to stderr. That split makes the MP4 ↔ camera-JPG
// byte-equality check a one-liner (01-03-PLAN.md Task 2):
//
//   CLIPS="$HOME/Pictures/Photos taken/michigan-trip/michigan-trip-pics-lumix"
//   bin/exifdump "$CLIPS/P1020803.MP4"  > /tmp/pana.app1
//   bin/exifdump "$CLIPS/P1030498.JPG"  > /tmp/cam.app1
//   cmp /tmp/pana.app1 /tmp/cam.app1
//
// MP4s are lifted from moov/udta/PANA (find_pana_app1); JPGs from the
// segment right after SOI (find_jpeg_app1) — the camera's own extraction
// of the same source, for diffing.

import "core:fmt"
import "core:os"
import app "local:src"

fail :: proc(msg: string) {
	fmt.eprintln("exifdump error:", msg)
	os.exit(1)
}

usage :: proc() {
	fmt.eprintln("usage: exifdump <file.MP4|file.JPG>")
	os.exit(2)
}

// Hex-encode the payload prefix for the stderr diagnostic line.
hex_prefix :: proc(b: []u8) -> string {
	digits := "0123456789abcdef"
	buf := make([dynamic]u8, 0, len(b)*2)
	defer delete(buf)
	for c in b {
		append(&buf, u8(digits[int(c)>>4]))
		append(&buf, u8(digits[int(c)&15]))
	}
	return string(buf[:])
}

// corpus_mode — directory argument: print `orientation: <v>` per media file
// (extension-classified via app.ext_kind; non-media files skipped). Exit 0.
corpus_mode :: proc(dir: string) {
	fis, derr := os.read_directory_by_path(dir, -1, context.allocator)
	if derr != nil do fail(fmt.aprintf("cannot read directory: %v", derr))
	for fi in fis {
		if fi.type != .Regular { continue }
		kind := app.ext_kind(fi.name)
		if kind == app.MediaKind.Other { continue }
		path, jerr := os.join_path([]string{dir, fi.name}, context.allocator)
		if jerr != nil { continue }
		o := app.read_orientation(path, kind)
		fmt.printf("orientation: %d\t%s\n", o, fi.name)
		delete(path)
	}
	os.file_info_slice_delete(fis, context.allocator)
}

main :: proc() {
	args := os.args
	if len(args) < 2 do usage()

	// Directory argument → corpus mode (04-06 Task 1 verify shape).
	st, serr := os.stat(args[1], context.allocator)
	if serr == nil && st.type == .Directory {
		corpus_mode(args[1])
		return
	}

	data, err := app.read_whole_file(args[1])
	if err != "" do fail(err)
	defer delete(data)

	is_jpeg := len(data) >= 2 && data[0] == 0xff && data[1] == 0xd8
	app1: []u8
	if is_jpeg {
		app1 = app.find_jpeg_app1(data)
	} else {
		app1 = app.find_pana_app1(data)
	}
	if app1 == nil do fail("no APP1 segment found (no PANA atom / no EXIF?)")

	// Diagnostics → stderr; the raw segment → stdout (see header comment).
	fmt.eprintf("source=%s app1_segment_len=%d payload_prefix=%s\n",
		args[1], len(app1), hex_prefix(app1[4:min(4+12, len(app1))]))
	// 04-06 Task 1: the Orientation fact, one line (kind from the same magic
	// probe the APP1 lift above uses: FFD8 → JPG, else the MP4/PANA path).
	kind := app.MediaKind.MP4
	if is_jpeg { kind = app.MediaKind.JPG }
	fmt.eprintf("orientation: %d\n", app.read_orientation(args[1], kind))
	if len(app1) < 8 || app1[4] != 'E' || app1[5] != 'x' || app1[6] != 'i' || app1[7] != 'f' {
		fmt.eprintln("exifdump warning: APP1 payload does not start with 'Exif\\0\\0'")
	}

	_, werr := os.write(os.stdout, app1)
	if werr != nil do fail("stdout write failed")
}