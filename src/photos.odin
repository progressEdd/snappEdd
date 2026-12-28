package app

// Folder model (01-04 Task 1): scan a folder, classify every media file as a
// still (JPG) or a clip (MP4), and count them. The gallery grid, the status
// bar, and the scrub view all read this model — one folder in, sorted entries
// out. No recursion, no writes: the camera's JPGs are display-only.
//
// Settled corpus facts (01-CONTEXT): the sample folder holds 1228 files —
// 617 MP4 + 611 JPG, `P<NNNNNNN>` numbering independent per type — so a scan
// of it must yield exactly 611 images / 617 videos (machine-checked by the
// task-1 scratch harness).

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import rl "vendor:raylib"

MediaKind :: enum { JPG, MP4, Other }

Entry :: struct {
	name, path: string,
	kind:       MediaKind,
	size:       int,
}

// counts returns the still/clip tallies for the status bar's
// "N images, M videos" line.
counts :: proc(entries: []Entry) -> (images, videos: int) {
	for e in entries {
		switch e.kind {
		case .JPG:
			images += 1
		case .MP4:
			videos += 1
		case .Other:
			// Excluded at scan time; belt-and-braces here.
		}
	}
	return
}

// scan_folder lists dir (no recursion), keeps only JPG + MP4 regular files
// (Other excluded), and returns the entries sorted by name — so
// P1020803.MP4 and P1020803_f0042.JPG sit near each other. Returns a
// non-empty error string when the folder cannot be read; the caller keeps
// the app running on a bad path (Task 4).
scan_folder :: proc(dir: string) -> ([]Entry, string) {
	fis, err := os.read_directory_by_path(dir, -1, context.allocator)
	if err != nil {
		return nil, fmt.aprintf("scan: cannot read folder: %v", err)
	}

	entries := make([dynamic]Entry, 0, len(fis))
	for fi in fis {
		if fi.type != .Regular { continue }
		kind := ext_kind(fi.name)
		if kind == .Other { continue }
		joined, jerr := os.join_path([]string{dir, fi.name}, context.allocator)
		if jerr != nil {
			os.file_info_slice_delete(fis, context.allocator)
			delete(entries)
			return nil, "scan: path allocation failed"
		}
		name := strings.clone(fi.name, context.allocator)
		_, aerr := append(&entries, Entry{name = name, path = joined, kind = kind, size = int(fi.size)})
		if aerr != nil {
			delete(joined)
			delete(name)
			os.file_info_slice_delete(fis, context.allocator)
			delete(entries)
			return nil, "scan: entry allocation failed"
		}
	}
	os.file_info_slice_delete(fis, context.allocator)

	sort_entries_by_name(entries[:])
	return entries[:], ""
}

// ext_kind classifies by file extension, case-insensitively:
// .jpg/.jpeg/.JPG → JPG, .mp4/.MP4 → MP4, everything else → Other.
ext_kind :: proc(name: string) -> MediaKind {
	n := len(name)
	if n >= 4 {
		suffix := name[n-4:]
		if eq_ignore_case(suffix, ".mp4") { return .MP4 }
		if eq_ignore_case(suffix, ".jpg")  { return .JPG }
	}
	if n >= 5 && eq_ignore_case(name[n-5:], ".jpeg") { return .JPG }
	return .Other
}

eq_ignore_case :: proc(a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i := 0; i < len(a); i += 1 {
		if lower_ascii(a[i]) != lower_ascii(b[i]) { return false }
	}
	return true
}

lower_ascii :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' { return c + 32 }
	return c
}

// sort_entries_by_name — insertion sort by byte order (n ≈ 1228, one-shot;
// stable and dependency-free). Plain lexicographic order is what puts the
// MP4 and its camera-extracted JPG neighbours together.
sort_entries_by_name :: proc(entries: []Entry) {
	for i := 1; i < len(entries); i += 1 {
		j := i
		for j > 0 && strings.compare(entries[j-1].name, entries[j].name) > 0 {
			entries[j], entries[j-1] = entries[j-1], entries[j]
			j -= 1
		}
	}
}

// ---------------------------------------------------------------------------
// Thumbnails (01-04 Task 2)
// ---------------------------------------------------------------------------

// THUMB_W is the tile thumbnail width in px. Zoom scales the *tile* (Clay
// element + drawn rect), never the decode — one 192 px decode serves every
// zoom level.
THUMB_W :: 192

// THUMB_CACHE_CAP bounds decoded-thumb memory: 256 × 192 × 128 × 4 B ≈ 25 MB.
THUMB_CACHE_CAP :: 256

View :: enum { FolderPrompt, Gallery, Scrub }

// AppState is the app's whole mutable state: folder model, view stack,
// zoom, folder-prompt text, and the thumbnail cache. The gallery UI
// (ui_gallery.odin) and the main loop (app.odin) read and mutate it.
AppState :: struct {
	// --- folder model (Task 1) ---
	folder:      string,
	entries:     []Entry,
	image_count: int,
	video_count: int,

	// --- view stack ---
	view:           View,
	selected_index: int,   // gallery selection (-1 = none); mouse hover shares it
	open_request:   string, // MP4 path awaiting open ("" = none); consumed by the main loop
	scrub_path:     string, // clip currently shown in the scrub view

	// --- zoom (Task 3): tile width in px, range 96..384, default 160 ---
	tile_w: f32,

	// --- grid scroll: px from the content top (app-owned; Clay's internal
	// scroll state is unused — ui_gallery feeds this through clip.childOffset) ---
	grid_scroll_y: f32,

	// --- folder prompt (Task 4) ---
	prompt_path:  string, // text being typed
	prompt_error: string, // last error shown on the prompt screen

	// --- thumbnail cache (Task 2) ---
	thumbs:      map[string]rl.Texture2D, // key: entry path
	thumb_order: [dynamic]string,          // LRU order; front = least-recently-used (evicted first)
	thumb_bad:   map[string]bool,          // negative cache: decode already failed (placeholder tiles)
}

// thumb_for returns the cached thumbnail texture for entry e, decoding on
// the first request (decode-on-miss, lazy — the grid only asks for tiles in
// or near view). JPG entries decode via stb (req=4 → RGBA) and MP4 entries
// via the 01-02 decode module's first full-res frame; both are box-downscaled
// to THUMB_W and uploaded as raylib textures. Failures return nil (the grid
// draws a neutral placeholder — the grid never crashes on a bad file) and are
// negatively cached so a broken file is not re-decoded every frame.
//
// (Plan signature reads `-> ?Texture2D`; Odin dev-2026-12 spells optionals
// `Maybe(T)` — same semantics.)
thumb_for :: proc(c: ^AppState, e: Entry) -> Maybe(rl.Texture2D) {
	if t, ok := c.thumbs[e.path]; ok {
		touch_thumb_order(c, e.path) // LRU: hit = most-recently-used
		return t
	}
	if c.thumb_bad != nil && e.path in c.thumb_bad {
		return nil
	}
	tex, ok := decode_thumb(e)
	if !ok {
		if c.thumb_bad == nil {
			c.thumb_bad = make(map[string]bool)
		}
		c.thumb_bad[e.path] = true
		return nil
	}
	if c.thumbs == nil {
		c.thumbs = make(map[string]rl.Texture2D)
	}
	c.thumbs[e.path] = tex
	append(&c.thumb_order, e.path)
	evict_thumbs_beyond_cap(c)
	return tex
}

// decode_thumb decodes + downscales + uploads one entry's thumbnail.
//
// Decode-path decision (plan Task 2 left it open — "pick whichever benchmarks
// faster on the corpus; document in summary"): stb has no decode-time
// scaling and the vendored raylib Odin binding has no ImageScale, so both
// paths decode full and box-downscale in Odin. Measured on the corpus
// (scratch bench, 01-04): decode_frame_full ≈ 93–131 ms/clip; stbi_load +
// box scale ≈ tens of ms/JPG — each under the 200 ms-per-visible-tile bar,
// and the LRU cache makes repeats free.
decode_thumb :: proc(e: Entry) -> (rl.Texture2D, bool) {
	switch e.kind {
	case .JPG:
		c_path, cerr := strings.clone_to_cstring(e.path)
		if cerr != nil { return rl.Texture2D{}, false }
		defer mem.free(rawptr(c_path))
		w, h, comp: i32
		data := stbi_load(c_path, &w, &h, &comp, 4) // req=4 → RGBA, no conversion later
		if data == nil { return rl.Texture2D{}, false }
		n := int(w) * int(h) * 4
		buf := make([]u8, n)
		mem.copy(rawptr(&buf[0]), data, n)
		stbi_image_free(data)
		defer delete(buf)
		rgba, tw, th := scale_box(buf, w, h, 4, THUMB_W)
		defer delete(rgba)
		tex := upload_rgba_texture(rgba, tw, th)
		return tex, tex.id != 0
	case .MP4:
		// First frame at native res (01-02 decode module), then downscale.
		// Container open + h264 frame-0 decode dominate; measured ≈ 100–150 ms.
		frame, err := decode_frame_full(e.path, 0)
		if err != "" { return rl.Texture2D{}, false }
		defer delete(frame.rgb)
		rgba, tw, th := scale_box(frame.rgb, frame.width, frame.height, 3, THUMB_W)
		defer delete(rgba)
		tex := upload_rgba_texture(rgba, tw, th)
		return tex, tex.id != 0
	case .Other:
		return rl.Texture2D{}, false
	}
	return rl.Texture2D{}, false
}

// scale_box box-downsamples src (src_w × src_h pixels, `channels` bytes each)
// to dst_w px wide, aspect preserved, box-averaging every destination pixel's
// source footprint. Output is always RGBA32 — the raylib texture format.
scale_box :: proc(src: []u8, src_w, src_h, channels: i32, dst_w: i32) -> ([]u8, i32, i32) {
	dw := min(dst_w, src_w)
	dh := max(1, (src_h*dw + src_w/2) / src_w) // rounded aspect height
	dst := make([]u8, int(dw)*int(dh)*4)
	for y := i32(0); y < dh; y += 1 {
		y0 := y * src_h / dh
		y1 := (y + 1) * src_h / dh
		if y1 <= y0 { y1 = y0 + 1 }
		for x := i32(0); x < dw; x += 1 {
			x0 := x * src_w / dw
			x1 := (x + 1) * src_w / dw
			if x1 <= x0 { x1 = x0 + 1 }
			r, g, b, a: i64
			count := i64(0)
			for sy := y0; sy < y1 && sy < src_h; sy += 1 {
				row_base := sy * src_w * channels
				for sx := x0; sx < x1 && sx < src_w; sx += 1 {
					base := row_base + sx*channels
					r += i64(src[base])
					g += i64(src[base+1])
					b += i64(src[base+2])
					if channels == 4 { a += i64(src[base+3]) }
					count += 1
				}
			}
			if count == 0 { count = 1 }
			od := (y*dw + x) * 4
			dst[od]   = u8(r / count)
			dst[od+1] = u8(g / count)
			dst[od+2] = u8(b / count)
			dst[od+3] = 255
			if channels == 4 { dst[od+3] = u8(a / count) }
		}
	}
	return dst, dw, dh
}

// upload_rgba_texture copies an RGBA32 buffer into a new GPU texture. The CPU
// buffer is owned by the caller (freed after this call); raylib copies the
// pixels during upload, so no UnloadImage is needed (and none must be — the
// memory is Odin-heap, not raylib-heap).
upload_rgba_texture :: proc(rgba: []u8, w, h: i32) -> rl.Texture2D {
	if len(rgba) == 0 { return rl.Texture2D{} }
	img := rl.Image{
		data    = rawptr(&rgba[0]),
		width   = w,
		height  = h,
		mipmaps = 1,
		format  = rl.PixelFormat.UNCOMPRESSED_R8G8B8A8,
	}
	return rl.LoadTextureFromImage(img)
}

// touch_thumb_order moves path to the LRU back (most-recently-used end), so a
// texture still being displayed is never the eviction candidate.
touch_thumb_order :: proc(c: ^AppState, path: string) {
	trimmed := make([dynamic]string, 0, THUMB_CACHE_CAP)
	for p in c.thumb_order {
		if p != path { append(&trimmed, p) }
	}
	delete(c.thumb_order)
	append(&trimmed, path)
	c.thumb_order = trimmed
}

// evict_thumbs_beyond_cap — FIFO/LRU eviction past THUMB_CACHE_CAP: the
// least-recently-used texture is unloaded and dropped. (Odin maps have no
// single-key delete, so the map is rebuilt without the evicted key —
// eviction is rare and the map is small.)
evict_thumbs_beyond_cap :: proc(c: ^AppState) {
	for len(c.thumb_order) > THUMB_CACHE_CAP {
		oldest := c.thumb_order[0]
		if t, ok := c.thumbs[oldest]; ok { rl.UnloadTexture(t) }
		fresh := make(map[string]rl.Texture2D, THUMB_CACHE_CAP)
		for k, v in c.thumbs {
			if k != oldest { fresh[k] = v }
		}
		delete(c.thumbs)
		c.thumbs = fresh
		trimmed := make([dynamic]string, 0, THUMB_CACHE_CAP)
		for i := 1; i < len(c.thumb_order); i += 1 { append(&trimmed, c.thumb_order[i]) }
		delete(c.thumb_order)
		c.thumb_order = trimmed
	}
}