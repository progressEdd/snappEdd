package app

// App wiring (01-04): state ownership, the per-frame pipeline (pointer →
// scroll containers → Clay layout → raylib draw), keyboard input map, prefs
// persistence, and the scrub-view stub (filled in by 01-05).
//
// View stack: FolderPrompt → Gallery → Scrub. Only MP4s open (into the scrub
// stub); camera JPGs are display-only and are never written to anywhere in
// this app (JPEG writes go exclusively through save_frame_jpeg in save.odin,
// used by the 01-03 pipeline — nothing in the gallery touches it).

import "core:c"
import libc "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

import rl "vendor:raylib"
import clay "local:vendor/clay"

// ---------------------------------------------------------------------------
// Theme (plan 01-04 Task 3: dark theme)
// ---------------------------------------------------------------------------

COLOR_BACKGROUND :: rl.Color{18, 18, 18, 255} // bg {18,18,18}
COLOR_BAR        :: rl.Color{28, 28, 28, 255} // bars {28,28,28}
COLOR_TEXT       :: rl.Color{220, 220, 220, 255}

// app_font — the ONE font for the whole app (VFX-02). Load order:
//   1. $SNAPPEDD_FONT if set and loadable (override for testing)
//   2. vendor/fonts/JetBrainsMono-Regular.ttf (vendored, the shipped path)
//   3. rl's default bitmap font + stderr warning (degraded, logged)
app_font: rl.Font

load_app_font :: proc() -> rl.Font {
	// raylib 6.2's LoadFont silently returns the built-in default font on
	// failure — a NON-ZERO texture id, indistinguishable by texture.id alone
	// (scratch/fontprobe.odin evidence) — so each candidate path is
	// pre-checked for existence; a missing file is the logged failure mode.
	// core:os has no getenv in this Odin build; libc.getenv matches the
	// existing SNAPPEDD_UI_SCALE pattern in detect_ui_scale above.
	if s := libc.getenv("SNAPPEDD_FONT"); s != nil {
		p := string(s)
		if file_exists(p) {
			if f := rl.LoadFont(cstring(s)); f.texture.id != 0 { return f }
		}
		fmt.eprintf("snappEdd: SNAPPEDD_FONT=%s failed to load — falling back\n", p)
	}
	if file_exists("vendor/fonts/JetBrainsMono-Regular.ttf") {
		if f := rl.LoadFont("vendor/fonts/JetBrainsMono-Regular.ttf"); f.texture.id != 0 { return f }
	}
	fmt.eprintln("snappEdd: vendored JetBrains Mono missing — default-font fallback (text will render soft)")
	return rl.GetFontDefault()
}

// --- DPI scaling (02-CONTEXT decisions 5/6: content-scale-aware, whole UI) ---
ui_scale: f32 = 1.0

// ui() scales any base-px layout constant by the display's content scale.
ui :: proc(base: f32) -> f32 { return base*ui_scale }

detect_ui_scale :: proc() -> f32 {
	// 04-03: explicit f32 — untyped 0.0 defaults to f64 in this Odin build.
	scale := f32(0.0)
	// SNAPPEDD_UI_SCALE: verifies override — exercises scaling on the
	// scale-1 test host (02-04 Task 1).
	if s := libc.getenv("SNAPPEDD_UI_SCALE"); s != nil {
		if v, _, ok := strconv.parse_f32_prefix(string(s)); ok && v >= 1.0 && v <= 3.0 { scale = v }
	}
	if scale == 0 {
		dpi := rl.GetWindowScaleDPI()
		scale = min(dpi.x, dpi.y)
		// Probe (02-04 Task 1, scratch/scaleprobe.odin): the physical-size
		// derivation (941 mm / 3840 px → ~1.08) is EDID noise on Wayland —
		// GetWindowScaleDPI stays the single source.
		if scale <= 0 { scale = 1.0 }
	}
	// 04-03 (UIF-01, decision 19): SNAPPEDD_FONT_SCALE multiplies on top of
	// the detected content scale (and on top of SNAPPEDD_UI_SCALE when both
	// are set) — manual control for displays where content-scale detection
	// under-reports. Final clamp [1.0, 3.0] covers both.
	if s := libc.getenv("SNAPPEDD_FONT_SCALE"); s != nil {
		if v, _, ok := strconv.parse_f32_prefix(string(s)); ok && v > 0 { scale *= v }
	}
	return min(max(scale, 1.0), 3.0)
}

// App state is owned here; the gallery view (ui_gallery.odin) reads/mutates it.
state: AppState

// ---------------------------------------------------------------------------
// Clay bootstrapping
// ---------------------------------------------------------------------------

// App state (view stack: gallery/scrub) — grows in 01-04/01-05.
clay_memory: []u8

// Clay calls the error handler from C; keep it contextless-safe.
handle_clay_error :: proc "c" (error_data: clay.ErrorData) {}

init_clay_app :: proc(width, height: f32) {
	min_memory_size := clay.MinMemorySize()
	clay_memory = make([]u8, int(min_memory_size))
	arena := clay.CreateArenaWithCapacityAndMemory(c.size_t(min_memory_size), raw_data(clay_memory))
	clay.Initialize(arena, {width, height}, {handler = handle_clay_error})
	clay.SetMeasureTextFunction(measure_text, nil)
}

shutdown_clay_app :: proc() {
	if clay_memory != nil {
		delete(clay_memory)
		clay_memory = nil
	}
}

// Copy a clay StringSlice into a NUL-terminated C buffer.
copy_to_cstring :: proc "contextless" (text: clay.StringSlice, buffer: []c.char) {
	count := c.int(min(c.int(text.length), 4095))
	for i := i32(0); i < count; i += 1 {
		buffer[i] = text.chars[i]
	}
	buffer[count] = 0
}

// Text measurement for Clay, backed by the app font (app_font — VFX-02:
// Clay measures and draws with the SAME font or layout widths drift).
measure_text :: proc "c" (text: clay.StringSlice, config: ^clay.TextElementConfig, user_data: rawptr) -> clay.Dimensions {
	buffer: [4096]c.char
	copy_to_cstring(text, buffer[:])
	size := rl.MeasureTextEx(app_font, cstring(&buffer[0]), f32(config.fontSize), f32(config.letterSpacing))
	return {width = size.x, height = size.y}
}

// Feed raylib mouse state into Clay's hit-test grid.
update_clay_pointer :: proc(position: rl.Vector2, pointer_down: bool) {
	clay.SetPointerState({position.x, position.y}, pointer_down)
}

// clay_begin_frame lays out the element tree for the current view and returns
// Clay's render commands. Gallery / folder-prompt / scrub trees live in
// ui_gallery.odin.
clay_begin_frame :: proc(c: ^AppState) -> clay.ClayArray(clay.RenderCommand) {
	clay.BeginLayout()
	#partial switch c.view { // 04-12: .Home case lands with Task 2 (build_home)
	case .Gallery:
		build_gallery(c)
	case .FolderPrompt:
		build_folder_prompt(c)
	case .Scrub:
		build_scrub(c)
	}
	commands := clay.EndLayout(rl.GetFrameTime())
	// Scrub pointer pass (01-05 Task 2): strip taps / drag-scroll / Save /
	// output-field focus need this frame's commands and must run before the
	// draw pass — main.odin keeps a single gallery_pointer_pass call, and the
	// scrub view dispatches from here instead of adding a second call site.
	if c.view == .Scrub {
		scrub_pointer_pass(c, commands)
	}
	return commands
}

clay_to_rl_color :: proc(color: clay.Color) -> rl.Color {
	return rl.Color{u8(color[0]), u8(color[1]), u8(color[2]), u8(color[3])}
}

// Draw the Clay render commands with raylib. Custom commands (tiles, slider,
// prompt box, buttons) dispatch to ui_gallery.odin's overlay pass — it draws
// thumbnails, filmstrip borders, selection outlines, and the slider knob so
// scissor state and payload travel together in one walk.
draw_clay_commands :: proc(st: ^AppState, commands: clay.ClayArray(clay.RenderCommand)) {
	font := app_font
	for i := i32(0); i < commands.length; i += 1 {
		command := commands.internalArray[i]
		bounds := rl.Rectangle{command.boundingBox.x, command.boundingBox.y, command.boundingBox.width, command.boundingBox.height}
		switch command.commandType {
		case .Rectangle:
			rl.DrawRectangleRec(bounds, clay_to_rl_color(command.renderData.rectangle.backgroundColor))
		case .Text:
			buffer: [4096]c.char
			copy_to_cstring(command.renderData.text.stringContents, buffer[:])
			rl.DrawTextEx(
				font,
				cstring(&buffer[0]),
				rl.Vector2{bounds.x, bounds.y},
				f32(command.renderData.text.fontSize),
				f32(command.renderData.text.letterSpacing),
				rl.Color{
					u8(command.renderData.text.textColor[0]),
					u8(command.renderData.text.textColor[1]),
					u8(command.renderData.text.textColor[2]),
					u8(command.renderData.text.textColor[3]),
				},
			)
		case .ScissorStart:
			rl.BeginScissorMode(c.int(bounds.x), c.int(bounds.y), c.int(bounds.width), c.int(bounds.height))
		case .ScissorEnd:
			rl.EndScissorMode()
		case .Custom:
			// Scrub custom elements are magic-tagged (first payload field);
			// gallery payloads start with an OverlayKind enum (0..4), so the
			// magic can never collide.
			custom_data := command.renderData.custom.customData
			if custom_data != nil && (^i32)(custom_data)^ == SCRUB_PAYLOAD_MAGIC {
				draw_scrub_custom(st, command)
			} else {
				draw_custom_command(st, command)
			}
		case .None, .Border, .Image, .OverlayColorStart, .OverlayColorEnd:
			// Borders/images/overlays: skeleton-only for now (01-04 draws its
			// borders in the overlay pass instead).
		}
	}
}

// ---------------------------------------------------------------------------
// Folder open (shared by the prompt screen, the argv hook, and prefs restore)
// ---------------------------------------------------------------------------

// open_folder scans dir into the app state and switches to the gallery on
// success. On failure it returns the error text and leaves the app running
// (the prompt screen shows it in the status label — plan Task 4).
open_folder :: proc(c: ^AppState, dir: string) -> string {
	entries, err := scan_folder(dir)
	if err != "" { return err }
	c.folder = dir
	c.entries = entries
	c.image_count, c.video_count = counts(entries)
	if len(entries) > 0 {
		c.selected_index = 0
	} else {
		c.selected_index = -1
	}
	c.grid_scroll_y = 0 // fresh folder starts at the top
	c.view = .Gallery
	save_prefs_last_folder(dir) // last-used folder persists across restarts
	push_recent_folder(dir) // 04-12: recents list (decision 22)
	return ""
}

// ---------------------------------------------------------------------------
// Prefs (~/.config/snappEdd/prefs — one-line last-used folder path)
// ---------------------------------------------------------------------------

prefs_path :: proc() -> string {
	home, err := os.user_home_dir(context.allocator)
	if err != nil { return "" }
	defer delete(home)
	p, _ := os.join_path([]string{home, ".config", "snappEdd", "prefs"}, context.allocator)
	return p
}

// load_prefs_last_folder returns the persisted last-used folder ("", if none).
load_prefs_last_folder :: proc() -> string {
	p := prefs_path()
	if p == "" { return "" }
	f, err := os.open(p)
	if err != nil { return "" }
	defer os.close(f)
	buf := make([]u8, 4096) // one-line path; 4 KiB is generous
	defer delete(buf)
	n, _ := os.read(f, buf)
	if n <= 0 { return "" }
	return strings.trim_space(strings.clone(string(buf[:n]), context.allocator))
}

// save_prefs_last_folder writes the one-line prefs file, creating the config
// directory if needed. Failure is silent — a read-only config must not kill
// the app.
save_prefs_last_folder :: proc(dir: string) {
	p := prefs_path()
	if p == "" { return }
	// Ensure <home>/.config/snappEdd exists (make_directory_all is idempotent).
	cfg_dir := p[:len(p) - len("/prefs")]
	os.make_directory_all(cfg_dir)
	f, err := os.open(p, {.Write, .Create, .Trunc})
	if err != nil { return }
	defer os.close(f)
	os.write_string(f, dir)
	os.write_string(f, "\n")
}

// ---------------------------------------------------------------------------
// Keyboard input map (plan 01-04 Task 4; the same map drives the scrub view
// in 01-05). Gallery actions live in ui_gallery.odin.
// ---------------------------------------------------------------------------

handle_input :: proc(c: ^AppState) {
	vim_tick() // 04-11: decay the transient status message (every view, every frame)
	if palette_open {
		palette_input(c) // 04-11: palette owns all input while open
		return
	}
	#partial switch c.view { // 04-12: .Home case lands with Task 2 (handle_home_input)
	case .FolderPrompt:
		handle_prompt_input(c) // vim is inert while typing a path
	case .Gallery:
		handle_gallery_input(c)
	case .Scrub:
		handle_scrub_input(c)
	}
}

handle_scrub_input :: proc(c: ^AppState) {
	// --- output-field text input (takes priority while focused) ---
	if scrub.output_focus {
		for ch := rl.GetCharPressed(); ch > 0; ch = rl.GetCharPressed() {
			if ch >= 32 && ch < 127 {
				scrub.output_field = fmt.aprintf("%s%c", scrub.output_field, rune(ch))
			}
		}
		if rl.IsKeyPressed(.BACKSPACE) && len(scrub.output_field) > 0 {
			// strip one trailing character (bytes; typed paths are ASCII).
			scrub.output_field = scrub.output_field[:len(scrub.output_field) - 1]
		}
		if rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.ESCAPE) {
			scrub.output_focus = false // Esc defocuses first; a second press leaves
		}
		return
	}

	// --- scrub key map (plan 01-05 Task 2) ---
	if rl.IsKeyPressed(.LEFT) { scrub_set_current(scrub.current_unique - 1) }
	if rl.IsKeyPressed(.RIGHT) { scrub_set_current(scrub.current_unique + 1) }
	if rl.IsKeyPressed(.HOME) { scrub_set_current(0) }
	if rl.IsKeyPressed(.END) { scrub_set_current(len(scrub.uniques) - 1) }
	// --- transform + navigation key map (VFX-05, CONTEXT decision 12) ---
	// ONE GetCharPressed drain serves both this map and the save `s` — raylib
	// pops the char queue per call, so two consecutive loops would starve the
	// second one (the plan's separate transform loop merged here for that
	// reason; every key contract is unchanged).
	for ch := rl.GetCharPressed(); ch > 0; ch = rl.GetCharPressed() {
		if vim_char(c, rune(ch)) { continue } // 04-11: ':' / Space / g / G (j/k/h/l/w/b/e stay with the maps below or go unclaimed)
		switch rune(ch) {
		case ',':
			transform_rotate(c, -1) // rotate CCW, persists via set_transform
		case '.':
			transform_rotate(c, +1) // rotate CW
		case 'm', 'M':
			toggle_mirror(c)
		case 'n', 'N':
			toggle_flip(c)
		case 's', 'S':
			scrub_save_current(c) // existing save key (plan 01-05 Task 2)
		}
	}
	if rl.IsKeyPressed(.J) { scrub_set_current(scrub.current_unique - 1) } // prev frame
	if rl.IsKeyPressed(.K) { scrub_set_current(scrub.current_unique + 1) } // next frame
	if rl.IsKeyPressed(.H) { scrub_jump_clip(c, -1) } // prev MP4 in folder
	if rl.IsKeyPressed(.L) { scrub_jump_clip(c, +1) } // next MP4 in folder
	// --- level-frame jumps (04-04, UIF-05, decision 20): always active ---
	if rl.IsKeyPressed(.U) { scrub_jump_level(-1) } // previous level frame
	if rl.IsKeyPressed(.I) { scrub_jump_level(+1) } // next level frame
	// --- zoom key map (VFX-06, 03-06 Task 1): Ctrl+Plus / Ctrl+Minus ---
	// Plus covers '=' (the US-layout '+' is Shift+'=') and the keypad '+';
	// Minus covers '-' and the keypad '-'. Same clamps as every other zoom
	// input (set_scrub_zoom: floor 1.0, native bound once fullres is loaded).
	if rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL) {
		if rl.IsKeyPressed(.EQUAL) || rl.IsKeyPressed(.KP_ADD) || rl.IsKeyPressed(.KP_EQUAL) {
			set_scrub_zoom(scrub.zoom * 1.25)
		}
		if rl.IsKeyPressed(.MINUS) || rl.IsKeyPressed(.KP_SUBTRACT) {
			set_scrub_zoom(scrub.zoom / 1.25)
		}
	}
	if rl.IsKeyPressed(.ESCAPE) || rl.IsKeyPressed(.BACKSPACE) {
		if scrub.zoom > 1.0 {
			// Esc unwinds zoom before it leaves the view (decision 13).
			unwind_scrub_zoom()
		} else {
			c.view = .Gallery
		}
	}
}

// ---------------------------------------------------------------------------
// Main-loop helpers
// ---------------------------------------------------------------------------

// consume_open_request transitions Gallery → Scrub when a click/Enter raised
// an open request on an MP4. JPGs never raise one (enforced in the gallery).
consume_open_request :: proc(c: ^AppState) {
	if c.open_request != "" {
		c.scrub_path = c.open_request
		push_recent_file(c.scrub_path) // 04-12: recent clips (decision 2)
		c.open_request = ""
		c.view = .Scrub
	}
}

// scrub_jump_clip (03-05 Task 2): move the open clip by `delta` MP4s through
// c.entries (the folder scan, name-sorted), clamped at the ends — never wraps
// past the first/last clip. The destination rides the existing open path:
// open_request → consume_open_request (main loop, end of frame) sets
// scrub_path; the next build_scrub re-initializes the session for the new
// clip (ensure_scrub_clip keys on the path change).
scrub_jump_clip :: proc(c: ^AppState, delta: int) {
	// MP4-only walk over the folder's entries, in scan order.
	mp4s: [dynamic]int
	for e, idx in c.entries {
		if e.kind == .MP4 { append(&mp4s, idx) }
	}
	defer delete(mp4s)
	if len(mp4s) == 0 { return }

	// Position of the current clip in that list (a miss — clip not from this
	// scan — is a no-op).
	pos := -1
	for entry_idx, p in mp4s {
		if c.entries[entry_idx].path == c.scrub_path { pos = p; break }
	}
	if pos < 0 { return }

	pos += delta
	if pos < 0 { pos = 0 }                  // clamp at the ends — no wrap
	if pos >= len(mp4s) { pos = len(mp4s) - 1 }

	target := c.entries[mp4s[pos]].path
	if target != c.scrub_path {
		c.open_request = target // consume_open_request applies it end-of-frame
	}
}

// apply_window_size keeps Clay's layout dimensions in sync with the window.
apply_window_size :: proc() {
	clay.SetLayoutDimensions({f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())})
}

// scrub_stub_path — basename of the open clip, for the stub's title.
scrub_basename :: proc(path: string) -> string {
	i := len(path)
	for i > 0 && path[i-1] != '/' { i -= 1 }
	return path[i:]
}

// ---------------------------------------------------------------------------
// Preview-strip cache (01-02 Task 3)
// ---------------------------------------------------------------------------

// Clips retained before the oldest-inserted preview strip is evicted. Each
// strip is the whole clip (~30 frames) at the requested width, so the cap
// bounds decode-cache memory (8 clips at 720px is a few hundred MB).
PREVIEW_CACHE_CAP :: 8

// Decode-once cache keyed by clip path. The gallery thumbnails (01-04) and the
// scrub view (01-05) request the same clip repeatedly; preview_for guarantees a
// clip is decoded at most once per session. v1 eviction is insertion-order
// (FIFO): beyond the cap the oldest-inserted clip is dropped and its buffers
// freed.
//
// v1 caveat: a returned strip is owned by the cache — consume it before making
// further preview_for calls that could evict (and free) it.
PreviewCache :: struct {
	entries: map[string][]Frame, // key: clip path; value: decode_clip_preview result
	order:   [dynamic]string,    // insertion order; front = oldest (evicted first)
}

// preview_cache_get — cache lookup without decoding. ok=false means "miss —
// the caller decides whether to decode synchronously or request the worker"
// (04-02: the scrub view requests; preview_for and the harnesses decode).
preview_cache_get :: proc(c: ^PreviewCache, clip_path: string) -> ([]Frame, bool) {
	if c.entries == nil { return nil, false }
	if frames, ok := c.entries[clip_path]; ok { return frames, true }
	return nil, false
}

// preview_cache_insert — insert a decoded strip + run the cap eviction. The
// frames are MOVED into the cache (the caller must not free them). Used by
// preview_for (decode-on-miss) and by preview_worker_collect (04-02: the
// worker decodes off-thread, the main thread inserts + evicts here).
preview_cache_insert :: proc(c: ^PreviewCache, clip_path: string, frames: []Frame) {
	if c.entries == nil { c.entries = make(map[string][]Frame) }
	if _, exists := c.entries[clip_path]; exists { return } // never duplicate
	c.entries[clip_path] = frames
	append(&c.order, clip_path)
	// Evict oldest-inserted beyond the cap (insertion-order LRU, v1). The
	// eviction body is the 04-01 map-rebuild form — single-key delete is a
	// double-free hazard in this Odin build.
	for len(c.order) > PREVIEW_CACHE_CAP {
		oldest := c.order[0]
		if old, ok := c.entries[oldest]; ok {
			for i := 0; i < len(old); i += 1 { delete(old[i].rgb) }
			delete(old)
			fresh := make(map[string][]Frame)
			for k, v in c.entries { if k != oldest { fresh[k] = v } }
			delete(c.entries)
			c.entries = fresh
		}
		trimmed := make([dynamic]string, 0, PREVIEW_CACHE_CAP)
		for i := 1; i < len(c.order); i += 1 { append(&trimmed, c.order[i]) }
		delete(c.order)
		c.order = trimmed
	}
}

// preview_for returns the cached preview strip for clip_path, decoding on the
// first request (decode-on-miss). Repeated calls for the same path return the
// identical backing slice (no re-decode) — machine-checked by `decodedump cache`.
preview_for :: proc(c: ^PreviewCache, clip_path: string, width: i32 = 720) -> []Frame {
	if frames, ok := preview_cache_get(c, clip_path); ok { return frames }
	frames, err := decode_clip_preview(clip_path, width)
	if err != "" { return nil }
	preview_cache_insert(c, clip_path, frames)
	return frames
}

// preview_cache — the session-wide preview-strip cache instance (01-02 Task 3
// machinery; 01-05 Task 2 owns the instance). One instance keeps the decode-once
// guarantee across views: the gallery thumbs use decode_frame_full directly
// (photos.odin), so strips are only ever requested through here.
preview_cache: PreviewCache