package main

// decodedump — headless test harness for the ffmpeg decode layer (src/decode.odin).
//
// Makes decode correctness machine-checkable and reusable on Android (01-06):
//
//   decodedump preview <clip> <width>   # decode whole clip, print frame stats
//   decodedump full    <clip> <index>   # decode one native-res frame, print stats
//   decodedump raw     <clip> <width>   # dump all frames' RGB24 bytes to stdout
//   decodedump cache   <clip> <width>   # verify preview_for decode-once caching
//
// `raw` exists so the output can be byte-compared against the ffmpeg CLI
// reference (see 01-02-PLAN.md Task 2).

import "core:fmt"
import "core:os"
import "core:strconv"
import app "local:src"

fail :: proc(msg: string) {
	fmt.eprintln("decodedump error:", msg)
	os.exit(1)
}

usage :: proc() {
	fmt.eprintln("usage:")
	fmt.eprintln("  decodedump preview <clip> <width>")
	fmt.eprintln("  decodedump full    <clip> <index>")
	fmt.eprintln("  decodedump raw     <clip> <width>")
	fmt.eprintln("  decodedump cache   <clip> <width>")
	os.exit(2)
}

// min/max/mean over every byte of every frame's RGB buffer.
stats :: proc(frames: []app.Frame) -> (gmin, gmax: int, mean: f64) {
	gmin, gmax = 255, 0
	sum := i64(0)
	count := i64(0)
	for f in frames {
		for b in f.rgb {
			v := int(b)
			if v < gmin do gmin = v
			if v > gmax do gmax = v
			sum += i64(v)
			count += 1
		}
	}
	if count > 0 do mean = f64(sum) / f64(count)
	return
}

// decodedump preview <clip> <width>
cmd_preview :: proc(clip_path: string, width: i32) {
	frames, err := app.decode_clip_preview(clip_path, width)
	if err != "" do fail(err)
	if len(frames) == 0 do fail("no frames decoded")
	gmin, gmax, mean := stats(frames[:])
	f0 := frames[0]
	fmt.printf("frames=%d size=%dx%d min=%d max=%d mean=%.2f\n",
		len(frames), f0.width, f0.height, gmin, gmax, mean)
}

// decodedump full <clip> <index>
//
// Prints the target frame's native-res stats plus the clip's total frame count
// (counted with a width-1 preview pass, which decodes every frame but keeps
// only a 1px-wide buffer each — cheap in memory).
cmd_full :: proc(clip_path: string, index: i32) {
	frame, err := app.decode_frame_full(clip_path, index)
	if err != "" do fail(err)

	// Clip frame count via a minimal-footprint full decode pass.
	count_frames, cerr := app.decode_clip_preview(clip_path, 1)
	if cerr != "" do fail(cerr)

	one := [1]app.Frame{frame}
	gmin, gmax, mean := stats(one[:])
	fmt.printf("frames=%d size=%dx%d min=%d max=%d mean=%.2f\n",
		len(count_frames), frame.width, frame.height, gmin, gmax, mean)
	delete(count_frames)
}

// decodedump raw <clip> <width> — write every frame's RGB24 bytes to stdout,
// concatenated (matches ffmpeg `-f rawvideo` ordering) for `cmp` against the
// CLI reference.
cmd_raw :: proc(clip_path: string, width: i32) {
	frames, err := app.decode_clip_preview(clip_path, width)
	if err != "" do fail(err)
	for f in frames {
		_, werr := os.write(os.stdout, f.rgb)
		if werr != nil do fail("stdout write failed")
	}
}

// decodedump cache <clip> <width> — verify preview_for decode-once caching: two
// calls for the same path must return the identical backing slice (no second
// decode). Prints frames + size + whether slice identity holds.
cmd_cache :: proc(clip_path: string, width: i32) {
	cache := app.PreviewCache{}
	a := app.preview_for(&cache, clip_path, width)
	b := app.preview_for(&cache, clip_path, width)
	if len(a) == 0 do fail("cache: no frames decoded")
	identity := len(b) == len(a) && &a[0] == &b[0]
	fmt.printf("cache: frames=%d size=%dx%d identity=%v\n",
		len(a), a[0].width, a[0].height, identity)
	if !identity do fail("cache: second call re-decoded (slice identity lost)")
}

parse_i32 :: proc(s: string) -> i32 {
	v, ok := strconv.parse_int(s, 10)
	if !ok do fail(fmt.aprintf("not an integer: %s", s))
	return i32(v)
}

main :: proc() {
	args := os.args
	if len(args) < 2 do usage()
	mode := args[1]

	if mode == "preview" {
		if len(args) < 4 do usage()
		cmd_preview(args[2], parse_i32(args[3]))
	} else if mode == "full" {
		if len(args) < 4 do usage()
		cmd_full(args[2], parse_i32(args[3]))
	} else if mode == "raw" {
		if len(args) < 4 do usage()
		cmd_raw(args[2], parse_i32(args[3]))
	} else if mode == "cache" {
		if len(args) < 4 do usage()
		cmd_cache(args[2], parse_i32(args[3]))
	} else {
		usage()
	}
}