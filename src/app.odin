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

// --- DPI scaling (02-CONTEXT decisions 5/6: content-scale-aware, whole UI) ---
ui_scale: f32 = 1.0

// ui() scales any base-px layout constant by the display's content scale.
ui :: proc(base: f32) -> f32 { return base*ui_scale }

detect_ui_scale :: proc() -> f32 {
	// Override for verifies: exercises scaling on the scale-1 test host.
	if s := libc.getenv("SNAPPEDD_UI_SCALE"); s != nil {
		if v, _, ok := strconv.parse_f32_prefix(string(s)); ok && v >= 1.0 && v <= 3.0 { return v }
	}
	dpi := rl.GetWindowScaleDPI()
	s := min(dpi.x, dpi.y)
	// Probe (02-04 Task 1, scratch/scaleprobe.odin): GetWindowScaleDPI()
	// reports (1.0, 1.0) on this host; the physical-size derivation
	// (941 mm / 3840 px → ~1.08) is EDID noise on Wayland, not a real scale —
	// GetWindowScaleDPI stays the single source.
	if s <= 0 { s = 1.0 }
	return min(max(s, 1.0), 3.0)
}

// App state is owned here; the gallery view (ui_gallery.odin) reads/mutates it.
state: AppState

// app_font — the ONE font for the whole app (VFX-02). Load order:
//   1. $SNAPPEDD_FONT if set and loadable (override for testing)
//   2. vendor/fonts/JetBrainsMono-Regular.ttf (vendored, the shipped path)
//   3. rl.GetFontDefault() + stderr warning (degraded, logged)
app_font: rl.Font

load_app_font :: proc() -> rl.Font {
	// NOTE: raylib 6.2's LoadFont silently returns the DEFAULT font when the
	// file won't open (texture.id != 0 either way — probe: LoadFont
	// "/nonexistent" → texture.id 2 == GetFontDefault().texture.id), so each
	// candidate path is existence-probed first; "loadable" means a real file.
	if ep := libc.getenv("SNAPPEDD_FONT"); ep != nil {
		p := string(ep)
		if _, err := os.stat(p, context.temp_allocator); err == nil {
			if f := rl.LoadFont(ep); f.texture.id != 0 { return f }
		}
		fmt.eprintf("snappEdd: SNAPPEDD_FONT=%s failed to load — falling back\n", p)
	}
	if _, err := os.stat("vendor/fonts/JetBrainsMono-Regular.ttf", context.temp_allocator); err == nil {
		if f := rl.LoadFont("vendor/fonts/JetBrainsMono-Regular.ttf"); f.texture.id != 0 { return f }
	}
	fmt.eprintln("snappEdd: vendored JetBrains Mono missing — GetFontDefault fallback (text will render soft)")
	return rl.GetFontDefault()
}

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

// Text measurement for Clay, backed by app_font (same font draw_clay_commands draws with).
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
	switch c.view {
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
	switch c.view {
	case .FolderPrompt:
		handle_prompt_input(c)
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
	for ch := rl.GetCharPressed(); ch > 0; ch = rl.GetCharPressed() {
		if rune(ch) == 's' || rune(ch) == 'S' { scrub_save_current(c) }
	}
	// --- transform + navigation key map (VFX-05, CONTEXT decision 12; 03-05
	// Task 2) — AFTER the output-focus guard above, so typed characters never
	// leak into transform shortcuts while the output field has focus. Each
	// transform key goes through the same helpers as the transform bar:
	// set_transform persists to ~/.local/state/snappEdd/transforms.tsv and
	// invalidates scrub.textures.
	for ch := rl.GetCharPressed(); ch > 0; ch = rl.GetCharPressed() {
		switch rune(ch) {
		case ',':
			transform_rotate(c, -1) // rotate CCW, persists via set_transform
		case '.':
			transform_rotate(c, +1) // rotate CW
		case 'm', 'M':
			toggle_mirror(c)
		case 'n', 'N':
			toggle_flip(c)
		}
	}
	if rl.IsKeyPressed(.J) { scrub_set_current(scrub.current_unique - 1) } // prev frame
	if rl.IsKeyPressed(.K) { scrub_set_current(scrub.current_unique + 1) } // next frame
	if rl.IsKeyPressed(.H) { scrub_jump_clip(c, -1) } // prev MP4 in folder
	if rl.IsKeyPressed(.L) { scrub_jump_clip(c, +1) } // next MP4 in folder
	// --- zoom key bindings (03-06 Task 1; VFX-06 decision 13) — Ctrl+Plus /
	// Ctrl+Minus step zoom by 1.25×; scrub_set_zoom applies the same clamps as
	// the wheel (≥ 1.0, snap-back to fit zeroes pan). Plus is the Equal key on
	// the US layout (no numpad-plus binding exists in the raylib bindings).
	if rl.IsKeyDown(.LEFT_CONTROL) {
		if rl.IsKeyPressed(.EQUAL) { scrub_set_zoom(scrub.zoom * 1.25) }
		if rl.IsKeyPressed(.MINUS) { scrub_set_zoom(scrub.zoom / 1.25) }
	}
	if rl.IsKeyPressed(.ESCAPE) || rl.IsKeyPressed(.BACKSPACE) {
		if scrub.zoom > 1.0 {
			// Esc unwinds zoom before it leaves the view (decision 13).
			scrub.zoom = 1.0
			scrub.pan = rl.Vector2{0, 0}
		} else {
			c.view = .Gallery
		}
	}
}

// scrub_jump_clip (03-05 Task 2) — walk c.entries (filtered to .MP4) around
// the current c.scrub_path by delta clips and raise the open through the
// existing path (consume_open_request assigns c.scrub_path; ensure_scrub_clip
// reinitializes on the change). Clamped at the ends — no wrap past the first
// or last clip. Entries are name-sorted, so the MP4 subsequence keeps folder
// order.
scrub_jump_clip :: proc(c: ^AppState, delta: int) {
	// Position of the current clip within the MP4-only subsequence (-1 = not found).
	pos := -1
	count := 0
	for e in c.entries {
		if e.kind != .MP4 { continue }
		if e.path == c.scrub_path { pos = count }
		count += 1
	}
	if pos < 0 || count == 0 { return } // current clip not in the folder list
	target := pos + delta
	if target < 0 { target = 0 }        // clamp — no wrap
	if target >= count { target = count - 1 }
	if target == pos { return }         // already at the end — nothing to do
	// Walk to the target MP4 and raise the open request through the existing
	// open path (consume_open_request assigns scrub_path + switches view).
	target_path := ""
	count2 := 0
	for e in c.entries {
		if e.kind != .MP4 { continue }
		if count2 == target { target_path = e.path; break }
		count2 += 1
	}
	if len(target_path) == 0 { return }
	c.open_request = target_path
	consume_open_request(c)
}

// ---------------------------------------------------------------------------
// Main-loop helpers
// ---------------------------------------------------------------------------

// consume_open_request transitions Gallery → Scrub when a click/Enter raised
// an open request on an MP4. JPGs never raise one (enforced in the gallery).
consume_open_request :: proc(c: ^AppState) {
	if c.open_request != "" {
		c.scrub_path = c.open_request
		c.open_request = ""
		c.view = .Scrub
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

// preview_for returns the cached preview strip for clip_path, decoding on the
// first request (decode-on-miss). Repeated calls for the same path return the
// identical backing slice (no re-decode) — machine-checked by `decodedump cache`.
preview_for :: proc(c: ^PreviewCache, clip_path: string, width: i32 = 720) -> []Frame {
	if c.entries == nil {
		c.entries = make(map[string][]Frame)
	}
	// Cache hit — identical backing slice, no decode.
	if frames, ok := c.entries[clip_path]; ok {
		return frames
	}
	// Decode-on-miss.
	frames, err := decode_clip_preview(clip_path, width)
	if err != "" {
		return nil
	}
	c.entries[clip_path] = frames
	append(&c.order, clip_path)
	// Evict oldest-inserted beyond the cap (insertion-order LRU, v1).
	for len(c.order) > PREVIEW_CACHE_CAP {
		oldest := c.order[0]
		if old, ok := c.entries[oldest]; ok {
			for i := 0; i < len(old); i += 1 {
				delete(old[i].rgb)
			}
			delete(old)
			delete(c.entries[oldest])
		}
		// Rebuild order without the front (cap is tiny; eviction is rare).
		trimmed := make([dynamic]string, 0, PREVIEW_CACHE_CAP)
		for i := 1; i < len(c.order); i += 1 {
			append(&trimmed, c.order[i])
		}
		delete(c.order)
		c.order = trimmed
	}
	return frames
}

// preview_cache — the session-wide preview-strip cache instance (01-02 Task 3
// machinery; 01-05 Task 2 owns the instance). One instance keeps the decode-once
// guarantee across views: the gallery thumbs use decode_frame_full directly
// (photos.odin), so strips are only ever requested through here.
preview_cache: PreviewCache