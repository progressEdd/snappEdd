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
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import rl "vendor:raylib"

MediaKind :: enum { JPG, MP4, Other }

Entry :: struct {
	name, path: string,
	kind:       MediaKind,
	size:       int,
	date:       string, // "YYYY-MM-DD" — EXIF DateTimeOriginal, mtime fallback (03-07)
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
// (Other excluded), and returns the entries sorted date-then-name (03-07:
// every entry stamped "YYYY-MM-DD" — EXIF DateTimeOriginal first, file mtime
// as fallback — so P1020803.MP4 and P1020803_f0042.JPG still sit adjacent
// within a date group). Returns a non-empty error string when the folder
// cannot be read; the caller keeps the app running on a bad path (Task 4).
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
		// 03-07 Task 1: stamp the capture date — bounded head read → EXIF
		// DateTimeOriginal, mtime fallback when no EXIF date is present.
		date := stamp_entry_date(joined, kind, fi.modification_time)
		_, aerr := append(&entries, Entry{name = name, path = joined, kind = kind, size = int(fi.size), date = date})
		if aerr != nil {
			delete(joined)
			delete(name)
			delete(date)
			os.file_info_slice_delete(fis, context.allocator)
			delete(entries)
			return nil, "scan: entry allocation failed"
		}
	}
	os.file_info_slice_delete(fis, context.allocator)

	sort_entries_date_name(entries[:])
	return entries[:], ""
}

// stamp_entry_date — one entry's "YYYY-MM-DD": fetch the bounded head
// (MP4 → MP4_HEAD_CAP → find_pana_app1; JPG → JPG_HEAD_CAP →
// find_jpeg_app1), run parse_datetime_original; when nil (or no APP1 /
// unreadable head), fall back to the file's mtime. MP4 live photos: the
// head read covers the PANA atom; if the clip's PANA EXIF carries no
// SubIFD date, the mtime fallback applies.
stamp_entry_date :: proc(path: string, kind: MediaKind, mtime: time.Time) -> string {
	switch kind {
	case .MP4:
		data, err := read_head(path, MP4_HEAD_CAP)
		if err == "" {
			defer delete(data)
			if app1 := find_pana_app1(data); app1 != nil {
				if d := parse_datetime_original(app1); d != nil { return d.? }
			}
		}
	case .JPG:
		data, err := read_head(path, JPG_HEAD_CAP)
		if err == "" {
			defer delete(data)
			if app1 := find_jpeg_app1(data); app1 != nil {
				if d := parse_datetime_original(app1); d != nil { return d.? }
			}
		}
	case .Other:
	}
	return date_from_unix(time.time_to_unix(mtime))
}

// date_from_unix — "YYYY-MM-DD" from unix seconds via Howard Hinnant's
// civil-from-days algorithm (days-since-epoch → y/m/d, pure integer
// arithmetic — no libc time.h). Epoch-relative, so the date is UTC-day based.
date_from_unix :: proc(sec: i64) -> string {
	day_num := floor_div_i64(sec, 86400) // days since 1970-01-01 (floor)
	z := day_num + 719468                // shift era so March is month 1
	era := floor_div_i64(z, 146097)
	doe := z - era*146097 //                       [0, 146096]
	yoe := (doe - doe/1460 + doe/36524 - doe/146096) / 365 // [0, 399]
	y := yoe + era*400
	doy := doe - (365*yoe + yoe/4 - yoe/100) //               [0, 365]
	// March-based day-of-year → calendar month/day (Hinnant canonical tail):
	// mp = 0 → March … mp = 9 → December, mp = 10/11 → January/February.
	mp := (5*doy + 2) / 153 // [0, 11]
	day := doy - (153*mp + 2)/5 + 1 //                       [1, 31]
	mon := int(mp) + 3
	if mp >= 10 { mon = int(mp) - 9 } // [1, 12]
	// Canonical return is y + (m <= 2): the march-based year y already
	// counts Jan/Feb of the NEXT calendar year inside y.
	year := y
	if mon <= 2 { year += 1 }
	yr := year
	// Format "YYYY-MM-DD" (10 bytes; years past 9999 clamp formatting-wise —
	// camera dates are four digits, this is belt-and-braces).
	buf: [16]u8
	p := 0
	for div := i64(1000); div > 0; div /= 10 {
		buf[p] = u8('0' + int((yr/div) % 10))
		p += 1
	}
	buf[p] = '-'; p += 1
	buf[p] = u8('0' + mon/10); p += 1
	buf[p] = u8('0' + mon%10); p += 1
	buf[p] = '-'; p += 1
	buf[p] = u8('0' + day/10); p += 1
	buf[p] = u8('0' + day%10); p += 1
	return strings.clone(string(buf[:p]), context.allocator)
}

// floor_div_i64 — Euclidean-style floor division (Hinnant's algorithm needs
// floor, and Odin's `/` truncates toward zero).
floor_div_i64 :: proc(a, b: i64) -> i64 {
	q := a / b
	if a % b != 0 && ((a < 0) != (b < 0)) { q -= 1 }
	return q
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

// sort_entries_date_name — insertion sort by (date, name) byte order
// (n ≈ 1228, one-shot; stable and dependency-free). Date-first grouping
// (03-07) with the name tie-break keeps P1020803.MP4 and its camera-extracted
// JPG neighbours adjacent inside each date group.
sort_entries_date_name :: proc(entries: []Entry) {
	for i := 1; i < len(entries); i += 1 {
		j := i
		for j > 0 {
			cmp := strings.compare(entries[j-1].date, entries[j].date)
			if cmp == 0 { cmp = strings.compare(entries[j-1].name, entries[j].name) }
			if cmp <= 0 { break }
			entries[j], entries[j-1] = entries[j-1], entries[j]
			j -= 1
		}
	}
}

// ---------------------------------------------------------------------------
// Thumbnails (01-04 Task 2)
// ---------------------------------------------------------------------------

// thumb_decode_w — decode width in px = max tile draw width, so no tile ever
// GPU-upscales past 1:1 at ZOOM_MAX. ui_scale is session-constant (detected
// before Clay boots, src/main.odin), so the width never changes mid-session
// and the path-only cache key stays safe.
thumb_decode_w :: proc() -> int { return int(ui(f32(ZOOM_MAX))) } // ≈ 384 at scale 1

// thumb_cache_cap — budget-based cache cap. ~192 MiB of RGBA32 textures at
// 3:2 aspect: cap = budget / (W × 2W/3 × 4), clamped to [32, 512].
thumb_cache_cap :: proc() -> int {
	w := thumb_decode_w()
	budget := 192 * 1024 * 1024
	per_tex := w * (w * 2 / 3) * 4
	n := budget / per_tex
	return max(32, min(512, n))
}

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
	thumb_hits:  map[string]int,           // path → hit count; eviction picks the min (03-03 Task 1)
	thumb_seq:   map[string]int,           // path → insertion counter; eviction tie-break: first inserted (03-03 Task 1)
	thumb_bad:   map[string]bool,          // negative cache: decode already failed (placeholder tiles)

	// --- emit-stamp protection (03-03 Task 2) ---
	thumb_emit_stamp: map[string]int, // path → frame counter of the last frame that emitted it
	frame_count:      int,            // incremented once per frame in main; the emit-stamp clock
}

// thumb_insert_seq — monotonic insertion counter backing thumb_seq's
// first-inserted tie-break (03-03 Task 1). Never reset: a session-scoped int
// cannot plausibly overflow, and overflow-friendliness beats a wrap that
// would scramble tie order.
thumb_insert_seq: int

// thumb_for returns the cached thumbnail texture for entry e — CACHE-ONLY
// (02-03): decode now happens exclusively in the thumb worker
// (thumb_worker_request → decode_thumb_rgba off-thread → thumb_worker_collect
// uploads on the main thread). The grid draws placeholders until a collect
// lands a texture; a miss here is simply "not cached yet, bad, or decode in
// flight" — no decode, no negative-cache write on this path.
//
// (Plan signature reads `-> ?Texture2D`; Odin dev-2026-12 spells optionals
// `Maybe(T)` — same semantics.)
thumb_for :: proc(c: ^AppState, e: Entry) -> Maybe(rl.Texture2D) {
	if t, ok := c.thumbs[e.path]; ok {
		c.thumb_hits[e.path] += 1 // 03-03 Task 1: hit count drives eviction (min evicted first)
		return t
	}
	return nil
}

// decode_thumb decodes + downscales + uploads one entry's thumbnail — the
// synchronous composition the scratch harnesses (stallbench) and any
// non-scroll caller use. The decode itself lives in decode_thumb_rgba (the
// worker's entry point); only the texture upload happens here, on the main
// thread (raylib's GL context belongs to the main thread alone).
//
// Decode-path decision (plan Task 2 left it open — "pick whichever benchmarks
// faster on the corpus; document in summary"): stb has no decode-time
// scaling and the vendored raylib Odin binding has no ImageScale, so both
// paths decode full and box-downscale in Odin. Measured on the corpus
// (scratch bench, 01-04): decode_frame_full ≈ 93–131 ms/clip; stbi_load +
// box scale ≈ tens of ms/JPG — each under the 200 ms-per-visible-tile bar,
// and the LRU cache makes repeats free.
decode_thumb :: proc(e: Entry) -> (rl.Texture2D, bool) {
	rgba, w, h, ok := decode_thumb_rgba(e)
	if !ok { return rl.Texture2D{}, false }
	defer delete(rgba) // upload copies the pixels; the buffer is ours to free
	tex := upload_rgba_texture(rgba, w, h)
	return tex, tex.id != 0
}

// decode_thumb_rgba — decode + box-downscale to thumb_decode_w(), NO texture
// upload: the thumb worker's entry point (runs off the main thread; 02-03).
//
// Threading notes (02-03 Task 2 pitfalls, honored here):
//   - Allocations go through the ambient context — the worker loop runs
//     under the worker thread's own context (Odin gives each thread a
//     context via thread.create_and_start), so nothing here ever frees
//     main-context memory. The returned `rgba` buffer is owned by whoever
//     calls: the main thread frees it after upload.
//   - decode_frame_full opens its own ffmpeg session per call — no shared
//     ffmpeg state, safe across threads.
//   - stb_image is stateless per stbi_load call — likewise safe.
decode_thumb_rgba :: proc(e: Entry) -> (rgba: []u8, w, h: i32, ok: bool) {
	switch e.kind {
	case .JPG:
		c_path, cerr := strings.clone_to_cstring(e.path)
		if cerr != nil { return nil, 0, 0, false }
		defer mem.free(rawptr(c_path))
		iw, ih, comp: i32
		data := stbi_load(c_path, &iw, &ih, &comp, 4) // req=4 → RGBA, no conversion later
		if data == nil { return nil, 0, 0, false }
		n := int(iw) * int(ih) * 4
		buf := make([]u8, n)
		mem.copy(rawptr(&buf[0]), data, n)
		stbi_image_free(data)
		defer delete(buf)
		out, tw, th := scale_box(buf, iw, ih, 4, i32(thumb_decode_w()))
		return out, tw, th, true
	case .MP4:
		// First frame at native res (01-02 decode module), then downscale.
		// Container open + h264 frame-0 decode dominate; measured ≈ 100–150 ms.
		frame, err := decode_frame_full(e.path, 0)
		if err != "" { return nil, 0, 0, false }
		defer delete(frame.rgb)
		out, tw, th := scale_box(frame.rgb, frame.width, frame.height, 3, i32(thumb_decode_w()))
		return out, tw, th, true
	case .Other:
		return nil, 0, 0, false
	}
	return nil, 0, 0, false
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

// ---------------------------------------------------------------------------
// Thumb decode worker (02-03 Task 2): ffmpeg/stb decode + box-downscale off
// the render thread; the main thread only uploads finished RGBA buffers.
// ---------------------------------------------------------------------------

THUMB_WORKER_CAP :: 16 // in-flight RGBA buffers are NOT counted in the texture
                       // budget — at W=384 each is ~384 KiB; 16 keeps the
                       // transient backlog bounded (research set E risk)

ThumbRequest :: struct { path: string, kind: MediaKind, } // path aliases c.entries (session-stable)
ThumbResult  :: struct { path: string, ok: bool, rgba: []u8, w, h: i32, }

thumb_worker :: struct {
	mutex:   sync.Mutex,
	cond:    sync.Cond,
	pending: [dynamic]ThumbRequest, // main → worker
	done:    [dynamic]ThumbResult,  // worker → main
	quit:    bool,
	running: bool,
}
tw: thumb_worker
tw_thread: ^thread.Thread

// thumb_worker_loop — the worker body. Idles on cond_wait when the queue is
// empty (no polling). Runs under the worker thread's own context (created by
// thread.create_and_start), so its allocations never touch main-context
// memory; job `path` strings alias c.entries (stable for the session) and are
// never freed here. decode_frame_full opens its own ffmpeg session per call —
// no shared ffmpeg state across threads.
thumb_worker_loop :: proc() {
	sync.mutex_lock(&tw.mutex)
	for !tw.quit {
		for len(tw.pending) == 0 && !tw.quit { sync.cond_wait(&tw.cond, &tw.mutex) }
		if tw.quit || len(tw.pending) == 0 { break }
		req := tw.pending[0]
		// Manual front-removal (the evict_thumbs_beyond_cap pattern — Odin has
		// no delete_remove_front): shift the slice down by one.
		for i := 1; i < len(tw.pending); i += 1 { tw.pending[i-1] = tw.pending[i] }
		resize(&tw.pending, len(tw.pending)-1)
		sync.mutex_unlock(&tw.mutex)
		// Decode happens lock-free — the worker's own thread + context.
		rgba, w, h, ok := decode_thumb_rgba(Entry{path = req.path, kind = req.kind})
		sync.mutex_lock(&tw.mutex)
		append(&tw.done, ThumbResult{path = req.path, ok = ok, rgba = rgba, w = w, h = h})
		sync.cond_signal(&tw.cond)
	}
	sync.mutex_unlock(&tw.mutex)
}

// thumb_worker_start spawns the worker thread when it is not already running.
// Called once from main before the frame loop.
thumb_worker_start :: proc() {
	if tw.running { return }
	tw.quit = false
	tw.running = true
	tw_thread = thread.create_and_start(thumb_worker_loop, nil, .Normal, false, "thumb_worker")
}

// thumb_worker_stop shuts the worker down: quit flag + broadcast wakes it from
// cond_wait, thread.destroy joins it and frees the thread, then any results
// still queued are drained — their rgba buffers deleted (the main thread owns
// freeing worker-decoded buffers; upload copies pixels, so nothing dangles).
// Called via defer from main after the frame loop.
thumb_worker_stop :: proc() {
	if !tw.running { return }
	sync.mutex_lock(&tw.mutex)
	tw.quit = true
	sync.cond_broadcast(&tw.cond)
	sync.mutex_unlock(&tw.mutex)
	thread.destroy(tw_thread) // destroy = join + free (self_cleanup was false)
	tw_thread = nil
	// Drain anything the worker finished after the last collect. delete()
	// leaves the header stale here — zero it so a future start() is clean.
	for r in tw.done {
		if len(r.rgba) > 0 { delete(r.rgba) }
	}
	delete(tw.done)
	tw.done = {}
	delete(tw.pending) // paths alias c.entries — nothing to free
	tw.pending = {}
	tw.running = false
}

thumb_pending: map[string]bool

// thumb_worker_request enqueues a cache miss for the worker: skipped when the
// path is already cached, negatively cached, already pending, or when the
// bounded queue is at THUMB_WORKER_CAP (drops are fine — the next frame
// re-requests what is still visible).
thumb_worker_request :: proc(c: ^AppState, e: Entry) {
	if _, ok := c.thumbs[e.path]; ok { return } // cached
	if c.thumb_bad != nil && e.path in c.thumb_bad { return } // negatively cached
	if thumb_pending != nil && e.path in thumb_pending { return } // already queued
	if len(tw.pending) >= THUMB_WORKER_CAP { return } // bounded queue
	if thumb_pending == nil { thumb_pending = make(map[string]bool) }
	thumb_pending[e.path] = true
	sync.mutex_lock(&tw.mutex)
	append(&tw.pending, ThumbRequest{path = e.path, kind = e.kind})
	sync.cond_signal(&tw.cond)
	sync.mutex_unlock(&tw.mutex)
}

// thumb_worker_collect drains finished decodings ON THE MAIN THREAD: ok →
// upload_rgba_texture (GL context lives here) + insert c.thumbs (+ thumb_hits
// / thumb_seq bookkeeping) + evict_thumbs_beyond_cap; !ok → thumb_bad
// negative cache. The thumb_pending flag clears either way, and each result's
// rgba is deleted after upload (upload copies the pixels).
thumb_worker_collect :: proc(c: ^AppState) {
	// Swap the done list out under the lock, then process it lock-free.
	// NOTE: swap — not snapshot+delete: in this Odin build delete() on a
	// [dynamic] frees the buffer but leaves the header stale (data/len/cap
	// unchanged), so a later append would realloc freed memory. The zero
	// literal resets the header; the old buffer is freed once, below.
	sync.mutex_lock(&tw.mutex)
	batch := tw.done
	tw.done = {}
	sync.mutex_unlock(&tw.mutex)
	for r in batch {
		thumb_pending_clear(r.path) // Odin maps have no single-key delete — rebuild (see evict_thumbs_beyond_cap)
		if r.ok {
			tex := upload_rgba_texture(r.rgba, r.w, r.h)
			delete(r.rgba)
			if tex.id != 0 {
				if _, exists := c.thumbs[r.path]; !exists {
					if c.thumbs == nil { c.thumbs = make(map[string]rl.Texture2D) }
					if c.thumb_hits == nil { c.thumb_hits = make(map[string]int) }
					if c.thumb_seq == nil { c.thumb_seq = make(map[string]int) }
					c.thumbs[r.path] = tex
					c.thumb_hits[r.path] = 0
					c.thumb_seq[r.path] = thumb_insert_seq
					thumb_insert_seq += 1
					evict_thumbs_beyond_cap(c)
				} else {
					// Duplicate landing (evicted + re-requested before this frame):
					// the texture is redundant — UNLOAD it. Dropping without
					// rl.UnloadTexture leaked one GPU texture per duplicate cycle.
					rl.UnloadTexture(tex)
				}
			} else if tex.id == 0 {
				// Upload failed (GL gone / bad buffer): negative-cache like a
				// decode failure so it is not re-requested every frame.
				if c.thumb_bad == nil { c.thumb_bad = make(map[string]bool) }
				c.thumb_bad[r.path] = true
			}
		} else {
			if len(r.rgba) > 0 { delete(r.rgba) }
			if c.thumb_bad == nil { c.thumb_bad = make(map[string]bool) }
			c.thumb_bad[r.path] = true
		}
	}
	delete(batch)
}

// thumb_pending_clear removes path from the pending set (map rebuild — Odin
// maps have no single-key delete; the set is bounded by THUMB_WORKER_CAP).
thumb_pending_clear :: proc(path: string) {
	if thumb_pending == nil { return }
	if !(path in thumb_pending) { return }
	fresh := make(map[string]bool)
	for k, v in thumb_pending {
		if k != path { fresh[k] = v }
	}
	delete(thumb_pending)
	thumb_pending = fresh
}

// evict_thumbs_beyond_cap — min-hit-count eviction past thumb_cache_cap(): the
// texture with the lowest hit count is unloaded and dropped (tie-break:
// first inserted — thumb_seq). A texture still being displayed is hit every
// frame through thumb_for, so it never sorts to the bottom. On top of that,
// emit-stamp protection (03-03 Task 2): a path stamped with the CURRENT frame
// counter by build_gallery is in the live emit set and is never an eviction
// candidate; when every entry is emit-stamped, eviction stops and the cache
// transiently exceeds the cap rather than evicting live tiles (the invariant
// the old LRU comment claimed but FIFO never enforced). (Odin maps have no
// single-key delete, so each map is rebuilt without the evicted key —
// eviction is rare and the maps are bounded by the cap.)
evict_thumbs_beyond_cap :: proc(c: ^AppState) {
	for len(c.thumbs) > thumb_cache_cap() {
		best := ""
		best_hits, best_seq := 0, 0
		found := false
		for k in c.thumbs {
			if s, ok := c.thumb_emit_stamp[k]; ok && s == c.frame_count { continue } // live emit set
			hits := c.thumb_hits[k]
			if !found || hits < best_hits || (hits == best_hits && c.thumb_seq[k] < best_seq) {
				best, best_hits, best_seq, found = k, hits, c.thumb_seq[k], true
			}
		}
		if !found { break } // every candidate is emit-stamped — stop at the cap, keep live tiles
		if t, ok := c.thumbs[best]; ok { rl.UnloadTexture(t) }
		fresh := make(map[string]rl.Texture2D, thumb_cache_cap())
		for k, v in c.thumbs {
			if k != best { fresh[k] = v }
		}
		delete(c.thumbs)
		c.thumbs = fresh
		fh := make(map[string]int, thumb_cache_cap())
		for k, v in c.thumb_hits {
			if k != best { fh[k] = v }
		}
		delete(c.thumb_hits)
		c.thumb_hits = fh
		fs := make(map[string]int, thumb_cache_cap())
		for k, v in c.thumb_seq {
			if k != best { fs[k] = v }
		}
		delete(c.thumb_seq)
		c.thumb_seq = fs
	}
}