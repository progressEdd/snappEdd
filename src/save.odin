package app

// Save pipeline (01-03): encode a decoded frame as JPEG, splice the lifted
// PANA APP1 in immediately after SOI, and write it under a source-derived
// name that never overwrites (SNAP-03/04/06 in one composition).
//
// The EXIF story in one line: stb encodes pixels only; the camera's own
// APP1 segment (lifted verbatim by find_pana_app1) is spliced in front of
// everything except SOI, so the saved file carries byte-identical EXIF to
// what the camera wrote into the MP4's PANA atom.
//
// stb bindings: Odin dev-2026-12 refuses foreign imports of .h/.c sources,
// so build.sh precompiles the vendored implementation TUs into
// vendor/stb/libstb.a and we import that archive — the same
// precompiled-library pattern vendor/clay uses. Android (01-06) imports the
// arm64 archive built by build.sh from the same sources.
// Signatures below match the
// vendored headers exactly (stb_image_write.h master, 2026):
//   int stbi_write_jpg_to_func(stbi_write_func *func, void *context,
//                              int x, int y, int comp, const void *data,
//                              int quality)
//   typedef int (*stbi_write_func)(void *context, void *data, int size);

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"

JPEG_QUALITY :: 95 // near-camera quality; EXIF carries the truth, pixels stay clean

when ODIN_PLATFORM_SUBTARGET == .Android {
	foreign import stb_w "../vendor/stb/android/libstb.a"
} else {
	foreign import stb_w "../vendor/stb/libstb.a"
}
foreign stb_w {
	stbi_write_jpg_to_func :: proc "c" (
		func: proc "c" (user_ctx: rawptr, data: rawptr, size: i32) -> i32,
		user_ctx: rawptr, x, y, comp: i32, data: rawptr, quality: i32,
	) -> i32 ---
}

when ODIN_PLATFORM_SUBTARGET == .Android {
	foreign import stb_r "../vendor/stb/android/libstb.a"
} else {
	foreign import stb_r "../vendor/stb/libstb.a"
}
foreign stb_r {
	stbi_load       :: proc "c" (filename: cstring, x, y, comp_in: ^i32, req: i32) -> ^u8 ---
	stbi_image_free :: proc "c" (data: rawptr) ---
}

// Encode RGB24 → JPEG at JPEG_QUALITY, splice `app1` immediately after SOI,
// write to out_path. Returns "" on success, else an error message. The path
// comes from frame_output_name — writes never target an existing file, so
// camera-extracted JPGs are untouched by construction (SNAP-06).
save_frame_jpeg :: proc(f: Frame, app1: []u8, out_path: string) -> string {
	if f.width <= 0 || f.height <= 0 do return "save: non-positive frame dimensions"
	if len(f.rgb) != int(f.width)*int(f.height)*3 do return "save: rgb buffer size mismatch"
	// app1 must be a complete APP1 segment: FFE1 + len16 + payload.
	if len(app1) < 4 || app1[0] != 0xff || app1[1] != 0xe1 do return "save: app1 segment malformed"

	// Encode into a growable buffer via stbi_write_jpg_to_func (no temp
	// files). The callback is proc "c" — no Odin context in scope there,
	// so it adopts runtime.default_context() (the compiler's own pattern;
	// this app runs entirely on the default allocator) and passes the
	// caller's allocator explicitly anyway.
	sink := JpegSink{alloc = context.allocator, ok = true}
	ret := stbi_write_jpg_to_func(stb_write_cb, rawptr(&sink), f.width, f.height, 3, rawptr(&f.rgb[0]), JPEG_QUALITY)
	if ret <= 0 || !sink.ok || sink.used == 0 do return "save: JPEG encode failed"

	// Wrap the raw sink buffer into an Odin slice for the splice step.
	jpeg := make([]u8, sink.used)
	mem.copy(rawptr(&jpeg[0]), sink.data, sink.used)
	mem.free(sink.data)

	// The encoder's output must start with SOI — splice_app1 assumes it.
	if len(jpeg) < 2 || jpeg[0] != 0xff || jpeg[1] != 0xd8 do return "save: encoder output missing SOI"

	merged := splice_app1(jpeg, app1)
	delete(jpeg)

	fh, oerr := os.open(out_path, {.Write, .Create})
	if oerr != nil do return fmt.aprintf("save: cannot open %s", out_path)
	defer os.close(fh)
	_, werr := os.write(fh, merged)
	if werr != nil do return fmt.aprintf("save: write failed for %s", out_path)
	return ""
}

// <base>_f<NNNN>.JPG, e.g. P1020803_f0042.JPG — zero-padded 4-digit frame
// index. Scans upward from `index` until a free name (SNAP-06: never
// overwrite; the first file's bytes are untouched by later saves).
frame_output_name :: proc(dir, base: string, index: int) -> string {
	for i := index; ; i += 1 { // SNAP-06: never overwrite
		cand := fmt.aprintf("%s/%s_f%04d.JPG", dir, base, i)
		if !file_exists(cand) { return cand }
	}
}

// Splice an APP1 segment in immediately after SOI (the whole EXIF story):
// jpeg[0:2] == FFD8 (SOI); app1 begins FFE1 and carries its own 2-byte length.
splice_app1 :: proc(jpeg, app1: []u8) -> []u8 {
	out := make([]u8, 2 + len(app1) + len(jpeg) - 2)
	copy(out[0        : 2              ], jpeg[0:2])
	copy(out[2        : 2 + len(app1)  ], app1)
	copy(out[2+len(app1):               ], jpeg[2:])
	return out
}

file_exists :: proc(path: string) -> bool {
	return os.exists(path)
}

// ---------------------------------------------------------------------------
// Growable sink for stbi_write_jpg_to_func.
// ---------------------------------------------------------------------------

JpegSink :: struct {
	alloc: mem.Allocator, // caller's allocator, passed explicitly
	data:  rawptr, // growable buffer, capacity `cap`
	cap:   int,
	used:  int, // valid bytes in data[:used]
	ok:    bool, // flipped false on allocation failure
}

// stbi_write_func: int (*)(void *context, void *data, int size).
// proc "c" — no Odin context in scope; adopt the default one (this app runs
// entirely on the default allocator) and pass the caller's allocator from
// the sink explicitly. Raw copy is contextless core:mem.
stb_write_cb :: proc "c" (user_ctx: rawptr, data: rawptr, size: i32) -> i32 {
	context = runtime.default_context()
	sink := (^JpegSink)(user_ctx)
	if !sink.ok do return 0
	n := int(size)
	if n <= 0 do return 1
	if sink.used + n > sink.cap {
		new_cap := max(sink.cap*2, sink.used + n, 1 << 16)
		p: rawptr
		aerr: mem.Allocator_Error
		if sink.data == nil {
			p, aerr = mem.alloc(new_cap, mem.DEFAULT_ALIGNMENT, sink.alloc)
		} else {
			p, aerr = mem.resize(sink.data, sink.cap, new_cap, mem.DEFAULT_ALIGNMENT, sink.alloc)
		}
		if aerr != nil {
			sink.ok = false
			return 0
		}
		sink.data = p
		sink.cap = new_cap
	}
	mem.copy(rawptr(uintptr(sink.data)+uintptr(sink.used)), data, n)
	sink.used += n
	return 1
}