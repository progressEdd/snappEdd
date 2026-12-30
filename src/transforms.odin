package app

// Per-clip transform STATE (VFX-05, Immich pattern — research set D): the
// reversible source of truth lives outside the media files; every rendered
// output is oriented by it; the original is never modified. EXIF Orientation
// is never written (Immich reads it, never writes it as an edit mechanism).

import libc "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

ClipTransform :: struct {
	rotate90: int,  // clockwise quarter turns, 0–3
	mirror:   bool, // horizontal mirror
	flip:     bool, // vertical flip
}

// Store: ~/.local/state/snappEdd/transforms.tsv — one line per TRANSFORMED
// clip only (write-on-edit; tiny per entry):
//   <path>\t<size>\t<mtime>\t<rotate90>\t<mirror 0|1>\t<flip 0|1>
// Keyed by path + size + mtime. Never written into the source media folder
// (CONTEXT decision 11).
//
// mtime caveat (plan 03-04 Task 1): this Odin build's os.File_Info carries
// modification_time (time.Time, unix nanoseconds) and size, so the key is
// read straight from core:os — the decode.odin:250-262 minimal-libc-stat
// fallback is not needed.

transforms: map[string]ClipTransform

// transforms_store_path — ~/.local/state/snappEdd/transforms.tsv; "" when
// HOME is unset (the store is then simply unavailable — state stays in-memory).
transforms_store_path :: proc() -> string {
	home := libc.getenv("HOME")
	if home == nil do return ""
	return fmt.aprintf("%s/.local/state/snappEdd/transforms.tsv", home)
}

// transforms_load — called once at startup (src/main.odin), before the first
// folder scan. Reads the TSV and validates each line's key with os.stat:
// file missing, or size/mtime mismatched → the line is pruned (dropped from
// the map; the store file itself is rewritten lazily on the next set_transform).
// Surviving entries go into transforms: map[string]ClipTransform.
transforms_load :: proc() {
	transforms = make(map[string]ClipTransform)
	store := transforms_store_path()
	if len(store) == 0 do return
	data, rerr := read_whole_file(store)
	if rerr != "" do return // no store yet — empty map, nothing to load
	text := string(data)
	start := 0
	for start <= len(text) {
		end := start
		for end < len(text) && text[end] != '\n' { end += 1 }
		line := text[start:end]
		start = end + 1
		if len(line) == 0 { continue }
		// <path>\t<size>\t<mtime>\t<rotate90>\t<mirror 0|1>\t<flip 0|1>
		f: [6]string
		n := 0
		ls := 0
		for i := 0; i <= len(line); i += 1 {
			if i == len(line) || line[i] == '\t' {
				if n < 6 { f[n] = line[ls:i] }
				n += 1
				ls = i + 1
			}
		}
		if n != 6 { continue } // malformed line → prune
		size,  ok1 := strconv.parse_int(f[1], 10)
		mtime, ok2 := strconv.parse_int(f[2], 10)
		rot,   ok3 := strconv.parse_int(f[3], 10)
		mir,   ok4 := strconv.parse_int(f[4], 10)
		fli,   ok5 := strconv.parse_int(f[5], 10)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 { continue }
		// Key validation: the file must exist with the stored size+mtime.
		fi, serr := os.stat(f[0], context.allocator)
		if serr != nil { continue } // file missing → prune
		stale := int(fi.size) != size || i64(mtime) != time.time_to_unix_nano(fi.modification_time)
		os.file_info_delete(fi, context.allocator)
		if stale { continue } // size/mtime mismatch → prune
		transforms[f[0]] = {rotate90 = rot, mirror = mir == 1, flip = fli == 1}
	}
}

// transform_for — the stored transform for path; zero value when absent.
transform_for :: proc(path: string) -> ClipTransform {
	if t, ok := transforms[path]; ok do return t
	return {}
}

// bool_to_int — TSV serialization of the mirror/flip flags (0|1).
bool_to_int :: proc(b: bool) -> int { if b do return 1; return 0 }

// set_transform — mutate the map and write the line through to the TSV
// immediately (write-on-edit; tiny per entry). Creates
// ~/.local/state/snappEdd/ with make_directory_all if needed. Callers
// invalidate cached textures on a change (03-04 Task 2 wires the scrub
// unload; the 03-05 controls ride on top).
set_transform :: proc(path: string, t: ClipTransform) {
	if transforms == nil { transforms = make(map[string]ClipTransform) }
	transforms[path] = t

	store := transforms_store_path()
	if len(store) == 0 do return
	dir := store[:strings.last_index(store, "/")]
	// .Exist is the success case when the directory is already there
	// (make_directory_all reports .Exist when nothing was created).
	if e := os.make_directory_all(dir); e != nil && e != .Exist {
		fmt.eprintf("transforms: cannot create %s\n", dir)
		return
	}

	// Key fields for the fresh line: size + mtime from the live file.
	size := i64(0)
	mtime := i64(0)
	have_key := false
	if fi, serr := os.stat(path, context.allocator); serr == nil {
		size = fi.size
		mtime = time.time_to_unix_nano(fi.modification_time)
		have_key = true
		os.file_info_delete(fi, context.allocator)
	}

	// Write-through: keep every other clip's line, replace (or drop, when
	// the source is gone) this clip's line.
	keep := make([dynamic]string, 0, 16)
	defer delete(keep)
	if data, rerr := read_whole_file(store); rerr == "" {
		text := string(data)
		ls := 0
		for i := 0; i <= len(text); i += 1 {
			if i == len(text) || text[i] == '\n' {
				line := text[ls:i]
				if len(line) > 0 {
					// path field = up to the first tab
					lpath := line
					if tab := strings.index(line, "\t"); tab >= 0 { lpath = line[:tab] }
					if lpath != path { append(&keep, line) }
				}
				ls = i + 1
			}
		}
	}
	fh, oerr := os.open(store, {.Write, .Create, .Trunc})
	if oerr != nil {
		fmt.eprintf("transforms: cannot open %s for write\n", store)
		return
	}
	defer os.close(fh)
	nl: string = "\n"
	for line in keep {
		if _, werr := os.write(fh, transmute([]u8)(line)); werr != nil {
			fmt.eprintf("transforms: write failed for %s\n", store)
			return
		}
		os.write(fh, transmute([]u8)(nl))
	}
	if have_key {
		entry := fmt.aprintf("%s\t%d\t%d\t%d\t%d\t%d\n",
			path, size, mtime, t.rotate90, bool_to_int(t.mirror), bool_to_int(t.flip))
		if _, werr := os.write(fh, transmute([]u8)(entry)); werr != nil {
			fmt.eprintf("transforms: write failed for %s\n", store)
		}
	}

	// A transform change invalidates the filmstrip: drop every cached strip
	// texture so strip_texture rebuilds from the transformed pixels (03-04
	// Task 2; the 03-05 controls call set_transform from the UI thread).
	unload_scrub_textures()
}
// ---------------------------------------------------------------------------
// Pixel transform (03-04 Task 2) — applied at render time (filmstrip) AND
// baked into JPEG pixels at save; one order everywhere so the two never
// disagree.
// ---------------------------------------------------------------------------

// transform_frame_rgb — single deterministic order: rotate CW^k, then
// mirror, then flip. One order everywhere (render AND save) so the filmstrip
// and the saved JPEG never disagree. Returns a new buffer; caller owns it.
//
// Channel count follows the input: RGB24 (len == w*h*3 — the save path) or
// RGBA32 (len == w*h*4 — the filmstrip path); the transform is
// channel-agnostic. rotate90 steps: k=1 → (w,h)→(h,w); k=2 → (w,h);
// k=3 → (h,w). mirror: x → w-1-x ; flip: y → h-1-y. Applied in the fixed
// order above.
transform_frame_rgb :: proc(src: []u8, w, h: int, t: ClipTransform) -> (rgba_out: []u8, ow, oh: int) {
	if w <= 0 || h <= 0 { return }
	ch := len(src) / (w * h)
	if ch != 3 && ch != 4 { return } // not a frame this transform knows
	k := ((t.rotate90 % 4) + 4) % 4
	// Output dims after rotate CW^k (one quarter turn swaps w/h).
	ow, oh = w, h
	if k == 1 || k == 3 { ow, oh = h, w }
	rgba_out = make([]u8, ow*oh*ch)
	for sy := 0; sy < h; sy += 1 {
		for sx := 0; sx < w; sx += 1 {
			// 1. rotate CW^k: one quarter turn maps (x,y) → (H-1-y, x)
			//    with dims (W,H) → (H,W); apply it k times.
			x, y := sx, sy
			cw, chh := w, h
			for i := 0; i < k; i += 1 {
				nx := chh - 1 - y
				ny := x
				x, y = nx, ny
				cw, chh = chh, cw
			}
			// 2. mirror (horizontal), then 3. flip (vertical) — fixed order.
			if t.mirror { x = cw - 1 - x }
			if t.flip   { y = chh - 1 - y }
			si := (sy*w + sx)*ch
			di := (y*ow + x)*ch
			for c := 0; c < ch; c += 1 { rgba_out[di + c] = src[si + c] }
		}
	}
	return
}
