package app

// Per-clip transform state (VFX-05, 03-04; Immich pattern — research set D):
// the reversible source of truth lives OUTSIDE the media files; every rendered
// output is oriented by it; the original is never modified. EXIF Orientation
// is never written (Immich reads it, never writes it as an edit mechanism).
//
// Store: ~/.local/state/snappEdd/transforms.tsv — one line per TRANSFORMED
// clip only (write-on-edit; tiny per entry):
//   <path>\t<size>\t<mtime>\t<rotate90>\t<mirror 0|1>\t<flip 0|1>
// Keyed by path + size + mtime, validated via os.stat on load: file missing,
// or size/mtime mismatched → the line is pruned. Never written into the
// source media folder (CONTEXT decision 11).
//
// mtime note: this Odin build's core:os File_Info DOES carry size +
// modification_time (stat.odin — statx-backed on Linux/Android), so the
// libc `struct stat` fallback the plan contemplated (the decode.odin
// minimal-struct precedent) is not needed; os.stat supplies both key fields.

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

// The live state: clip path → transform. Populated by transforms_load at
// startup (stale entries pruned there) and mutated by set_transform
// (write-through to the TSV on every edit).
transforms: map[string]ClipTransform

// Key material per entry (size + mtime in nanoseconds since epoch) — what
// transforms_load validates against os.stat and what set_transform writes
// through. Kept beside `transforms` so a full-file rewrite can reproduce
// every line verbatim.
TransformKey :: struct {
	size:  i64,
	mtime: i64,
}
transform_keys: map[string]TransformKey

transform_is_identity :: proc(t: ClipTransform) -> bool {
	return t.rotate90 == 0 && !t.mirror && !t.flip
}

// transforms_path — ~/.local/state/snappEdd/transforms.tsv ("" if home is
// unavailable; the same home-resolution pattern as prefs_path).
transforms_path :: proc() -> string {
	home, err := os.user_home_dir(context.allocator)
	if err != nil { return "" }
	defer delete(home)
	p, _ := os.join_path([]string{home, ".local", "state", "snappEdd", "transforms.tsv"}, context.allocator)
	return p
}

// stat_key — the (size, mtime) key material for path; (0, 0) when the file
// cannot be stat'd (the entry then prunes on the next load — correct for a
// file that no longer exists).
stat_key :: proc(path: string) -> TransformKey {
	fi, err := os.stat(path, context.allocator)
	if err != nil { return {0, 0} }
	return {fi.size, time.time_to_unix_nano(fi.modification_time)}
}

// transforms_load — called once at startup (src/main.odin, before the first
// folder scan). Reads the TSV; each line's key is validated with os.stat on
// the stored path — missing file or size/mtime mismatch prunes the line.
// Survivors land in `transforms`; the pruned file is rewritten so the store
// stays bounded (CONTEXT decision 11: prune-on-load).
transforms_load :: proc() {
	p := transforms_path()
	if p == "" { return }

	// Fresh state (idempotent re-load).
	if transforms != nil { delete(transforms) }
	transforms = make(map[string]ClipTransform)
	if transform_keys != nil { delete(transform_keys) }
	transform_keys = make(map[string]TransformKey)

	f, err := os.open(p)
	if err != nil { // no store yet — nothing to load
		transforms_write_all()
		return
	}
	defer os.close(f)
	n, _ := os.file_size(f)
	if n <= 0 {
		transforms_write_all()
		return
	}
	buf := make([]u8, n)
	defer delete(buf)
	read_n, rerr := os.read_full(f, buf)
	if rerr != nil || read_n <= 0 {
		transforms_write_all()
		return
	}

	lines, _ := strings.split(strings.trim_space(string(buf[:read_n])), "\n")
	for line in lines {
		l := strings.trim_space(line)
		if len(l) == 0 { continue }
		fields, _ := strings.split(l, "\t")
		if len(fields) != 6 { continue } // malformed line → pruned
		// split yields VIEWS of `l` (a view of the temporary file buffer) —
		// the map outlives both, so the path must be cloned into stable
		// storage before it lands in `transforms`.
		path, cerr := strings.clone(fields[0], context.allocator)
		if cerr != nil { continue }
		size, ok1 := strconv.parse_int(fields[1], 10)
		mtime, ok2 := strconv.parse_int(fields[2], 10)
		rot, ok3 := strconv.parse_int(fields[3], 10)
		mir, ok4 := strconv.parse_int(fields[4], 10)
		fli, ok5 := strconv.parse_int(fields[5], 10)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 { continue }

		// Validate the key against the live file: missing or mismatched → prune.
		// (A stat failure is “missing”, never a (0,0) match — a set_transform
		// on a since-deleted file stores 0/0 and must prune here.)
		fi, serr := os.stat(path, context.allocator)
		if serr != nil { continue }
		if fi.size != i64(size) || time.time_to_unix_nano(fi.modification_time) != i64(mtime) { continue }

		transforms[path] = ClipTransform{
			rotate90 = ((rot % 4) + 4) % 4,
			mirror   = mir != 0,
			flip     = fli != 0,
		}
		transform_keys[path] = {fi.size, time.time_to_unix_nano(fi.modification_time)}
	}

	// Rewrite with survivors only — the prune made durable.
	transforms_write_all()
}

// transform_for — the stored transform for path; zero value (identity) when
// the clip has no entry.
transform_for :: proc(path: string) -> ClipTransform {
	if transforms == nil { return {} }
	t, _ := transforms[path]
	return t
}

// orientation_to_transform — the ClipTransform that displays stored pixels
// upright for EXIF Orientation values 1–8. Pre-verified against Pillow's
// exif_transpose (04-06 Task 2):
//   1 identity | 2 mirror | 3 mirror+flip (180°) | 4 flip
//   5 rotate1+mirror | 6 rotate1 | 7 rotate1+flip | 8 rotate1+mirror+flip
// (rotate90 = quarter turns CW as transform_frame_rgb applies them.)
orientation_to_transform :: proc(o: i32) -> ClipTransform {
	switch o {
	case 2: return ClipTransform{rotate90 = 0, mirror = true,  flip = false}
	case 3: return ClipTransform{rotate90 = 0, mirror = true,  flip = true}
	case 4: return ClipTransform{rotate90 = 0, mirror = false, flip = true}
	case 5: return ClipTransform{rotate90 = 1, mirror = true,  flip = false}
	case 6: return ClipTransform{rotate90 = 1, mirror = false, flip = false}
	case 7: return ClipTransform{rotate90 = 1, mirror = false, flip = true}
	case 8: return ClipTransform{rotate90 = 1, mirror = true,  flip = true}
	}
	return {} // 1, 0, anything else: identity
}

// display_transform_for — the two-stage transform for gallery/filmstrip
// rendering: EXIF Orientation first (04-06, decision 26), then the user's
// stored transform. Returns the orientation transform when the user has no
// entry; both stages are applied by the callers via two transform_frame_rgb
// passes (orientation is 99.9% identity — the second pass is skipped then).
display_transform_for :: proc(path: string, kind: MediaKind) -> (orient: ClipTransform, user: ClipTransform) {
	return orientation_to_transform(entry_orientation(path, kind)), transform_for(path)
}

// set_transform — mutate the map, write the line through to the TSV
// immediately (write-on-edit), creating ~/.local/state/snappEdd/ if needed
// (os.make_directory_all — this build's os.make_path equivalent), and signal
// callers to invalidate cached textures (wired in 03-04 Task 2:
// invalidate_scrub_textures; the 03-05 control bar rides the same path).
set_transform :: proc(path: string, t: ClipTransform) {
	// Normalize rotate90 into 0–3 (quarter turns are modular).
	nt := ClipTransform{
		rotate90 = ((t.rotate90 % 4) + 4) % 4,
		mirror   = t.mirror,
		flip     = t.flip,
	}
	if transforms == nil { transforms = make(map[string]ClipTransform) }
	if transform_keys == nil { transform_keys = make(map[string]TransformKey) }
	transforms[path] = nt
	transform_keys[path] = stat_key(path)

	// Ensure ~/.local/state/snappEdd exists (idempotent).
	p := transforms_path()
	if p != "" {
		dir := p[:len(p) - len("/transforms.tsv")]
		os.make_directory_all(dir)
	}
	transforms_write_all()

	// Invalidation signal: the filmstrip textures were baked from the
	// untransformed strip — drop them so the next frame re-renders
	// transformed (ui_scrub.odin's invalidate_scrub_textures; the 03-05
	// control bar rides this same path).
	invalidate_scrub_textures()

	// 04-06 (decision 26): gallery thumbs bake the display transform too —
	// flag the thumb cache for a wholesale clear on the next gallery frame.
	thumbs_dirty = true
}

// transforms_write_all — rewrite the whole TSV from `transforms` +
// `transform_keys` (write-through; tiny per entry). Silent on failure — a
// read-only state dir must not kill the app (the prefs pattern).
transforms_write_all :: proc() {
	p := transforms_path()
	if p == "" { return }
	f, err := os.open(p, {.Write, .Create, .Trunc})
	if err != nil { return }
	defer os.close(f)
	for path, t in transforms {
		key := transform_keys[path]
		line := fmt.aprintf("%s\t%d\t%d\t%d\t%d\t%d\n",
			path, key.size, key.mtime, t.rotate90,
			b2i(t.mirror), b2i(t.flip))
		os.write_string(f, line)
	}
}

b2i :: proc(b: bool) -> int {
	if b { return 1 }
	return 0
}

// ---------------------------------------------------------------------------
// Pixel transform (03-04 Task 2) — applied at render time (filmstrip) and
// baked into pixels at save; one order everywhere so the two never disagree.
// ---------------------------------------------------------------------------

// transform_frame_rgb — single deterministic order: rotate CW^k, then
// mirror, then flip. One order everywhere (render AND save) so the filmstrip
// and the saved JPEG never disagree. Returns a new buffer; caller owns it.
//
// src may be RGB24 (3 bytes/px — the save path's decode output) or RGBA32
// (4 bytes/px — the render path's scale_box output); the channel count is
// inferred from len(src)/(w*h) and mirrored in the output, so the same proc
// serves both application points. k=1 → (w,h)→(h,w); k=2 → (w,h); k=3 →
// (h,w). mirror: x → w-1-x; flip: y → h-1-y. Applied in the fixed order.
transform_frame_rgb :: proc(src: []u8, w, h: int, t: ClipTransform) -> (rgba_out: []u8, ow, oh: int) {
	if w <= 0 || h <= 0 || len(src) == 0 { return nil, 0, 0 }
	chans := len(src) / (w * h) // 3 (RGB24) or 4 (RGBA32)
	if chans != 3 && chans != 4 { return nil, 0, 0 }

	// Start from a copy — the caller keeps owning src.
	cur := make([]u8, len(src))
	copy(cur, src)
	cw, ch := w, h

	// 1. rotate CW^k — one deterministic quarter-turn step, applied k times.
	k := ((t.rotate90 % 4) + 4) % 4
	for i := 0; i < k; i += 1 {
		// CW quarter turn: src(x,y) → dst(h-1-y, x); dst is (h, w).
		next := make([]u8, ch*cw*chans)
		for y := 0; y < ch; y += 1 {
			for x := 0; x < cw; x += 1 {
				si := (y*cw + x) * chans
				di := (x*ch + (ch - 1 - y)) * chans
				for c := 0; c < chans; c += 1 { next[di+c] = cur[si+c] }
			}
		}
		cur = next
		cw, ch = ch, cw
	}

	// 2. mirror — horizontal: x → cw-1-x (row-wise swap, in place).
	if t.mirror {
		for y := 0; y < ch; y += 1 {
			for x := 0; x < cw/2; x += 1 {
				a := (y*cw + x) * chans
				b := (y*cw + (cw - 1 - x)) * chans
				for c := 0; c < chans; c += 1 {
					tmp := cur[a+c]; cur[a+c] = cur[b+c]; cur[b+c] = tmp
				}
			}
		}
	}

	// 3. flip — vertical: y → ch-1-y (row swap, in place).
	if t.flip {
		for y := 0; y < ch/2; y += 1 {
			ra := y * cw * chans
			rb := (ch - 1 - y) * cw * chans
			for i := 0; i < cw*chans; i += 1 {
				tmp := cur[ra+i]; cur[ra+i] = cur[rb+i]; cur[rb+i] = tmp
			}
		}
	}

	return cur, cw, ch
}