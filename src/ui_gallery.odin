package app

// Gallery UI (01-04 Task 3): the Clay element tree for the gallery view —
// breadcrumb bar, virtualized thumbnail grid (filmstrip-bordered MP4 tiles,
// plain-bordered camera JPG tiles, filenames under each), zoom slider, and
// the "N images, M videos" status bar — plus the raylib overlay pass that
// draws thumbnails/borders/selection behind Clay's geometry boxes.
//
// Division of labour: Clay owns geometry (where boxes are), this file owns
// pixels (what goes in them). Custom-element payloads carry a TileInfo /
// OverlayKind through the render-command stream so the draw pass knows what
// each box means. The folder prompt (Task 4) and the scrub-view stub (01-05
// fills it in) live here too, so one file owns every view's tree.
//
// Virtualization: the corpus is 1228 entries — emitting every tile would blow
// Clay's 8192-element budget and decode thumbnails nobody sees. Only rows in
// (or within one screen of) the viewport are emitted; hidden rows are
// replaced by fixed-height spacers so scroll geometry stays exact.

import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import rl "vendor:raylib"
import clay "local:vendor/clay"

// ---------------------------------------------------------------------------
// Theme + layout constants (plan Task 3: dark theme; no collisions with the
// COLOR_BACKGROUND / COLOR_BAR / COLOR_TEXT defined in app.odin)
// ---------------------------------------------------------------------------

COLOR_TILE_BG     :: rl.Color{38, 38, 38, 255}   // tile background
COLOR_TEXT_DIM    :: rl.Color{150, 150, 150, 255} // captions, hints
COLOR_ACCENT      :: rl.Color{74, 158, 232, 255}  // selection outline #4A9EE8 (plan)
COLOR_FILM_BAND   :: rl.Color{10, 10, 10, 255}    // filmstrip band on MP4 tiles
COLOR_SPROCKET    :: rl.Color{130, 130, 130, 255} // sprocket perforations
COLOR_BORDER_JPG  :: rl.Color{90, 90, 90, 255}    // plain thin border (still JPGs)
COLOR_PLACEHOLDER :: rl.Color{45, 45, 45, 255}    // thumb not decoded / decode failed
COLOR_TRACK       :: rl.Color{70, 70, 70, 255}    // slider track
COLOR_KNOB        :: rl.Color{160, 160, 160, 255} // slider knob (idle)
COLOR_ERROR       :: rl.Color{224, 108, 108, 255} // prompt-screen errors

BREADCRUMB_H :: 40      // top path bar
BOTTOM_BAR_H :: 34      // status + slider bar
DATE_HEADER_H :: 30     // date header row height (ui-scaled at emit, like the bar heights)
GRID_PAD     :: 10      // grid outer padding
TILE_GAP     :: 8       // gap between tiles in a row
TILE_ASPECT  :: 1.5     // 3:2 tiles — camera stills and GF9 clips both
CAPTION_FONT :: 14      // readable floor (02-04 decision 3; supersedes 01-04's ≤ 12 px)
CAPTION_H    :: 26      // caption block height (child gap 2 + lineHeight 20 + pad 4)
                        // — must equal the emitted thumb_tile block exactly;
                        // row_h (scroll math, spacers, content height) is
                        // tile_h + ui(CAPTION_H). Was 28 ("pad 6") until 03-07
                        // Task 2 measured the emit at 26, drifting 2 px/row.
ZOOM_MIN     :: 96      // slider range (plan: 96–384 px tile width)
ZOOM_MAX     :: 384
ZOOM_DEFAULT :: 160
ZOOM_STEP    :: 32      // +/− key step
SLIDER_W     :: 180
SLIDER_H     :: 18
KNOB_W       :: 14
FILM_BAND_H  :: 8       // ~8 px band (plan)
SPROCKET_GAP :: 18      // perforation pitch along the band

// scaled zoom range seam — every clamp/step/slider mapping reads these
zoom_min :: proc() -> f32 { return ui(f32(ZOOM_MIN)) }
zoom_max :: proc() -> f32 { return ui(f32(ZOOM_MAX)) }

// ---------------------------------------------------------------------------
// Render-command payloads (Clay custom elements → raylib overlay pass)
// ---------------------------------------------------------------------------

OverlayKind :: enum {
	None,       // unused payload slot (partial last row)
	Tile,       // thumbnail tile (TileInfo)
	Slider,     // zoom slider
	PromptBox,  // folder-prompt text input (Task 4)
	OpenButton, // folder-prompt "Open" button (Task 4)
}

TileInfo :: struct {
	kind:       OverlayKind, // first field: ^OverlayKind cast works on this too
	index:      int,         // entry index (-1 = unused slot)
	entry_kind: MediaKind,
	path:       string,
}

Payload :: struct {
	kind: OverlayKind,
}

// Tile payloads for the current frame. Rebuilt (fixed size) before element
// emission, so the rawptrs handed to Clay stay valid through the draw pass.
tile_payloads: [dynamic]TileInfo

// Stable-address payloads for the fixed custom elements (vars, not consts —
// the draw pass takes their addresses).
slider_payload    : Payload = {kind = .Slider}
promptbox_payload : Payload = {kind = .PromptBox}
openbtn_payload   : Payload = {kind = .OpenButton}

// Click tracking (press → release over the same tile, no drag = a click).
press_index: int  = -1
press_pos:   rl.Vector2
slider_dragging: bool = false

// Status-bar text, rebuilt only when the counts change (Clay's measure cache
// holds string pointers — a fresh fmt.aprintf every frame would dangle).
status_text: string

update_status_text :: proc(c: ^AppState) {
	fresh := fmt.aprintf("%d images, %d videos", c.image_count, c.video_count)
	if fresh != status_text {
		status_text = fresh // the previous string is bounded-leaked (one per
		                   // folder open) — deliberately: never freed while a
		                   // layout may still reference it.
	}
}

// clay.Color is [4]c.float in 0..255; raylib colors convert across.
clay_color :: proc(col: rl.Color) -> clay.Color {
	return clay.Color{f32(col.r), f32(col.g), f32(col.b), f32(col.a)}
}

// ---------------------------------------------------------------------------
// Grid geometry + scrolling
// ---------------------------------------------------------------------------

// Date header rows (plan 03-07 Task 2): entries sort date-then-name, so a
// date group can start mid-grid; row r gets a header row above it iff its
// first entry's date differs from the previous row's first entry's date
// (always for row 0). Headers insert spacers between groups, so the row→y
// mapping is no longer row*row_h — every consumer (grid_row_top, content
// height, scroll clamp, scroll-into-view, emit-window spacers) adds the
// prefix count of header rows.

// date_header_at — does row r (entries start at r*cols) carry a date header?
date_header_at :: proc(c: ^AppState, r: int, cols: int) -> bool {
	if r == 0 { return true }
	return c.entries[r*cols].date != c.entries[(r - 1)*cols].date
}

// headers_before — prefix count: date header rows above row r. Rows are few
// (the emit window, not the full grid), so a direct scan beats a cached
// prefix array that would need invalidating on every zoom/folder change.
headers_before :: proc(c: ^AppState, r: int, cols: int) -> int {
	n := 0
	for rr := 0; rr < r; rr += 1 {
		if date_header_at(c, rr, cols) { n += 1 }
	}
	return n
}

// count_date_headers — total header rows across the whole grid (content
// height + bottom-spacer math).
count_date_headers :: proc(c: ^AppState, cols: int, total_rows: int) -> int {
	n := 0
	for r := 0; r < total_rows; r += 1 {
		if date_header_at(c, r, cols) { n += 1 }
	}
	return n
}

// grid_row_top — content-space y of row r's top edge (thumb_grid border-box
// coordinates, the space grid_scroll_y lives in): row stride plus every date
// header above it — headers_before(r+1) counts row r's OWN header too, which
// sits above the row (the prefix-count update the row→y mapping needs once
// headers insert spacers between groups).
grid_row_top :: proc(c: ^AppState, r: int) -> f32 {
	cols, _, row_h, _, _, _ := grid_metrics(c)
	return ui(f32(GRID_PAD)) + f32(r)*row_h + f32(headers_before(c, r + 1, cols))*ui(f32(DATE_HEADER_H))
}

// grid_metrics resolves the whole grid layout from the current zoom + window
// size: columns, total rows, row height, tile height, content height, and
// the scroll viewport's size.
grid_metrics :: proc(c: ^AppState) -> (cols: int, total_rows: int, row_h: f32, tile_h: f32, content_h: f32, viewport_h: f32) {
	tile_h = c.tile_w / TILE_ASPECT
	row_h = tile_h + ui(f32(CAPTION_H))
	viewport_w := f32(rl.GetScreenWidth()) - 2 * ui(f32(GRID_PAD))
	viewport_h = f32(rl.GetScreenHeight()) - ui(f32(BREADCRUMB_H)) - ui(f32(BOTTOM_BAR_H))
	if viewport_h < 1 { viewport_h = 1 }
	cols = max(1, int((viewport_w + ui(f32(TILE_GAP))) / (c.tile_w + ui(f32(TILE_GAP)))))
	n := len(c.entries)
	if n > 0 {
		total_rows = (n + cols - 1) / cols
	} else {
		total_rows = 0
	}
	// Content height carries the date-header spacers too (plan 03-07 Task 2)
	// — scroll clamp and the emitted tree's natural height both read this.
	content_h = ui(f32(GRID_PAD)) + f32(total_rows)*row_h +
		f32(count_date_headers(c, cols, total_rows))*ui(f32(DATE_HEADER_H))
	return
}

// Scroll state is app-owned (AppState.grid_scroll_y) and fed to Clay through
// the clip config's childOffset every frame. Clay's own scroll containers
// only move the container under the pointer, and mutating their
// scrollPosition between layouts is not applied to child geometry (both
// proven with scratch/gallerydump) — so wheel, drag, and keys all drive one
// app-owned offset instead.
grid_scroll_y :: proc(c: ^AppState) -> f32 {
	return c.grid_scroll_y
}

// clamp_scroll_y keeps a scroll offset inside [0, content−viewport].
clamp_scroll_y :: proc(c: ^AppState, y: f32) -> f32 {
	_, _, _, _, content_h, viewport_h := grid_metrics(c)
	out := y
	if out < 0 { out = 0 }
	if out > content_h - viewport_h { out = content_h - viewport_h }
	return out
}

// scroll_selection_into_view pages the grid so the selected tile is visible
// (keyboard navigation — arrows/Home/End land here). grid_row_top carries the
// header spacers, so the tile lands below its date header (plan 03-07 Task 2).
scroll_selection_into_view :: proc(c: ^AppState) {
	cols_n := grid_columns(c)
	if cols_n <= 0 { return }
	_, _, row_h, _, _, viewport_h := grid_metrics(c)
	row := c.selected_index / cols_n
	tile_top := grid_row_top(c, row)
	tile_bot := tile_top + row_h
	scroll_y := c.grid_scroll_y
	if tile_top < scroll_y { scroll_y = tile_top }
	if tile_bot > scroll_y + viewport_h { scroll_y = tile_bot - viewport_h }
	c.grid_scroll_y = clamp_scroll_y(c, scroll_y)
}

// scroll_by pages the grid by dy pixels (PageUp / PageDown, wheel, drag).
scroll_by :: proc(c: ^AppState, dy: f32) {
	c.grid_scroll_y = clamp_scroll_y(c, c.grid_scroll_y + dy)
}

grid_columns :: proc(c: ^AppState) -> int {
	cols, _, _, _, _, _ := grid_metrics(c)
	return cols
}

// ---------------------------------------------------------------------------
// Gallery element tree (plan Task 3: names are the grep contract)
// ---------------------------------------------------------------------------

build_gallery :: proc(c: ^AppState) {
	cols, total_rows, row_h, tile_h, _, viewport_h := grid_metrics(c)
	update_status_text(c)
	n := len(c.entries)
	// Zoom changes can shrink the content below the current scroll — clamp.
	c.grid_scroll_y = clamp_scroll_y(c, c.grid_scroll_y)

	hdr_h := ui(f32(DATE_HEADER_H))
	viewport_w := f32(rl.GetScreenWidth()) - 2*ui(f32(GRID_PAD))

	// --- virtualization window: visible rows ± one screen of margin ---
	// Date headers break the linear row→y mapping, so walk the rows once and
	// pick the exact rows intersecting the viewport window (rows are few —
	// the emit window, not the full grid).
	first_row, last_row := 0, total_rows - 1
	if total_rows > 0 && row_h > 0 {
		scroll_y := c.grid_scroll_y
		margin_rows := max(1, int(viewport_h/row_h))
		first_vis, last_vis := -1, 0
		y := ui(f32(GRID_PAD)) // child-space row top; each row's own header sits above it
		for r := 0; r < total_rows; r += 1 {
			if date_header_at(c, r, cols) { y += hdr_h }
			row_top := y
			row_bot := y + row_h
			y = row_bot
			if first_vis < 0 && row_bot > scroll_y { first_vis = r }
			if row_top < scroll_y + viewport_h { last_vis = r }
		}
		if first_vis < 0 { first_vis = 0 }
		// Emit margin shrinks toward 1 row when the emit window would
		// outgrow the thumb cache — a window bigger than the cache cannot
		// be retained, so emit less rather than thrash (VFX-03).
		for margin_rows > 1 {
			emitted := (last_vis - first_vis + 1 + 2 * margin_rows) * cols
			if emitted <= thumb_cache_cap() { break }
			margin_rows -= 1
		}
		first_row = max(0, first_vis - margin_rows)
		last_row = min(total_rows - 1, last_vis + margin_rows)
	}

	// --- tile payloads: fixed size before emission; pointers stay valid ---
	if c.thumb_emit_stamp == nil { c.thumb_emit_stamp = make(map[string]int) }
	delete(tile_payloads)
	rows_emitted := 0
	if total_rows > 0 { rows_emitted = last_row - first_row + 1 }
	tile_payloads = make([dynamic]TileInfo, 0, rows_emitted*cols)
	for r := first_row; r <= last_row; r += 1 {
		in_row := min(cols, n - r*cols)
		for k := 0; k < cols; k += 1 {
			if k < in_row {
				idx := r*cols + k
				append(&tile_payloads, TileInfo{
					kind = .Tile, index = idx,
					entry_kind = c.entries[idx].kind, path = c.entries[idx].path,
				})
				// 03-03 Task 2: emit stamp — every path emitted this frame is
				// marked with the frame counter, so eviction never picks a
				// tile from the live emit set (evicted-but-emitted thrash fix).
				c.thumb_emit_stamp[c.entries[idx].path] = c.frame_count
				// 02-03: enqueue the miss for the decode worker (cache-only
				// draw_tile shows a placeholder until thumb_worker_collect lands).
				thumb_worker_request(c, c.entries[idx])
			} else {
				append(&tile_payloads, TileInfo{kind = .None, index = -1})
			}
		}
	}

	// --- element tree ---
	if clay.UI(clay.ID("gallery_root"))({
		layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}, layoutDirection = .TopToBottom},
		backgroundColor = clay_color(COLOR_BACKGROUND),
	}) {
		// breadcrumb_bar — the opened folder's path (Task 4 adds the
		// "Pick folder…" button at its right edge).
		if clay.UI(clay.ID("breadcrumb_bar"))({
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(BREADCRUMB_H)))},
				padding = {left = u16(ui(10)), right = u16(ui(10))},
				childAlignment = {x = .Left, y = .Center},
				childGap = u16(ui(8)),
			},
			backgroundColor = clay_color(COLOR_BAR),
		}) {
			clay.TextDynamic(c.folder, {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(15)), wrapMode = .None})
			// Spacer pushes "Pick folder…" to the right edge. NOTE: only the
			// `if clay.UI(...)` form closes an element (the binding's deferred_none);
			// a bare statement leaves it open and the next element nests inside it —
			// every childless element here uses the empty if-body form for that reason
			// (scratch/clayprobe proves it).
			if clay.UI(clay.ID("breadcrumb_spacer"))({layout = {sizing = {clay.SizingGrow(), clay.SizingFit()}}}) {}
			// "Pick folder…" at the right edge re-opens the folder prompt
			// (hit-tested by id in the pointer pass — a plain Clay rect).
			if clay.UI(clay.ID("pick_folder_btn"))({
				layout = {
					sizing = {clay.SizingFit(), clay.SizingFit()},
					padding = {left = u16(ui(8)), right = u16(ui(8)), top = u16(ui(3)), bottom = u16(ui(3))},
				},
				backgroundColor = clay_color(COLOR_TILE_BG),
			}) {
				clay.TextStatic("Pick folder…", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(14))})
			}
		}

		// grid_scroll — vertical scroll container. The scroll offset is app-owned
		// (grid_scroll_y) and rides in through clip.childOffset; wheel + drag-scroll
		// are handled in the pointer pass (one code path for mouse and touch).
		if clay.UI(clay.ID("grid_scroll"))({
			layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}},
			clip = {horizontal = false, vertical = true, childOffset = {0, -c.grid_scroll_y}},
		}) {
			if clay.UI(clay.ID("thumb_grid"))({
				layout = {
					sizing = {clay.SizingFit(), clay.SizingFit()},
					layoutDirection = .TopToBottom,
					padding = {left = u16(ui(f32(GRID_PAD))), right = u16(ui(f32(GRID_PAD))), top = u16(ui(f32(GRID_PAD)))},
				},
			}) {
				// Hidden rows above the window — fixed-height spacer keeps
				// scroll geometry exact (date-header spacers included).
				if first_row > 0 {
					top_hidden := f32(first_row)*row_h + f32(headers_before(c, first_row, cols))*hdr_h
					if clay.UI(clay.ID("grid_spacer_top"))({
						layout = {sizing = {clay.SizingFit(), clay.SizingFixed(top_hidden)}},
					}) {}
				}
				for r := first_row; r <= last_row; r += 1 {
					in_row := min(cols, n - r*cols)
					// Date header row (plan 03-07 Task 2): spans the grid
					// width, styled like the existing Clay dark-theme bars
					// (COLOR_BAR background family, COLOR_TEXT label).
					if date_header_at(c, r, cols) {
						if clay.UI(clay.ID("date_header", u32(r)))({
							layout = {
								sizing = {clay.SizingFixed(viewport_w), clay.SizingFixed(hdr_h)},
								padding = {left = u16(ui(10))},
								childAlignment = {x = .Left, y = .Center},
							},
							backgroundColor = clay_color(COLOR_BAR),
						}) {
							clay.TextDynamic(c.entries[r*cols].date, {
								textColor = clay_color(COLOR_TEXT),
								fontSize = u16(ui(15)),
								wrapMode = .None,
							})
						}
					}
					if clay.UI(clay.ID("grid_row", u32(r)))({
						layout = {
							sizing = {clay.SizingFit(), clay.SizingFit()},
							layoutDirection = .LeftToRight,
							childGap = u16(ui(f32(TILE_GAP))),
						},
					}) {
						for k := 0; k < in_row; k += 1 {
							idx := r*cols + k
							payload_ptr := rawptr(&tile_payloads[(r - first_row)*cols + k])
							if clay.UI(clay.ID_LOCAL("thumb_tile", u32(idx)))({
								layout = {
									sizing = {clay.SizingFixed(c.tile_w), clay.SizingFit()},
									layoutDirection = .TopToBottom,
									childGap = u16(ui(2)),
									padding = {bottom = u16(ui(4))},
								},
								backgroundColor = clay_color(COLOR_TILE_BG),
							}) {
								// tile_image — aspect-locked box; the overlay pass draws the thumbnail
								// + borders here. Empty if-body closes the element so tile_caption lands
								// below it (a bare statement would nest the caption inside the image box).
								if clay.UI(clay.ID_LOCAL("tile_image"))({
									layout = {sizing = {clay.SizingPercent(1.0), clay.SizingFixed(tile_h)}},
									custom = {customData = payload_ptr},
								}) {}
								// tile_caption — filename under the tile.
								if clay.UI(clay.ID_LOCAL("tile_caption"))({
									layout = {sizing = {clay.SizingFit(), clay.SizingFit()}},
								}) {
									clay.TextDynamic(c.entries[idx].name, {
										textColor = clay_color(COLOR_TEXT_DIM),
										fontSize = u16(ui(f32(CAPTION_FONT))),
										lineHeight = u16(ui(20)),
										wrapMode = .None,
										textAlignment = .Center,
									})
								}
							}
						}
					}
				}
				// Hidden rows below the window (date-header spacers included).
				bottom_hidden := total_rows - 1 - last_row
				if bottom_hidden > 0 {
					bottom_hdrs := count_date_headers(c, cols, total_rows) - headers_before(c, last_row + 1, cols)
					bottom_h := f32(bottom_hidden)*row_h + f32(bottom_hdrs)*hdr_h
					if clay.UI(clay.ID("grid_spacer_bottom"))({
						layout = {sizing = {clay.SizingFit(), clay.SizingFixed(bottom_h)}},
					}) {}
				}
			}
		}

		// bottom_bar — status left, zoom slider right.
		if clay.UI(clay.ID("bottom_bar"))({
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(BOTTOM_BAR_H)))},
				padding = {left = u16(ui(10)), right = u16(ui(10))},
				childAlignment = {x = .Left, y = .Center},
				childGap = u16(ui(10)),
			},
			backgroundColor = clay_color(COLOR_BAR),
		}) {
			if clay.UI(clay.ID("status_bar"))({layout = {sizing = {clay.SizingFit(), clay.SizingFit()}}}) {
				clay.TextDynamic(status_text, {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(15))})
			}
			if clay.UI(clay.ID("bottom_spacer"))({layout = {sizing = {clay.SizingGrow(), clay.SizingFit()}}}) {}
			if clay.UI(clay.ID("zoom_slider"))({
				layout = {sizing = {clay.SizingFixed(ui(f32(SLIDER_W))), clay.SizingFixed(ui(f32(SLIDER_H)))}},
				custom = {customData = rawptr(&slider_payload)},
			}) {}
		}
	}
}

// ---------------------------------------------------------------------------
// Pointer pass (hover / click / slider drag) — runs after layout, before draw
// ---------------------------------------------------------------------------

point_in_box :: proc(p: rl.Vector2, b: rl.Rectangle) -> bool {
	return p.x >= b.x && p.x < b.x + b.width && p.y >= b.y && p.y < b.y + b.height
}

// gallery_pointer_pass feeds raylib mouse state into the gallery: hover shares
// selected_index with keyboard selection, a click on an MP4 tile raises the
// open request (a JPG click only selects — SNAP-01), and the slider drags
// tile width live. Touch arrives here as mouse events through raylib/GLFW —
// tap = click, drag = drag-scroll (scroll_by): one code path for both input types.
gallery_pointer_pass :: proc(c: ^AppState, commands: clay.ClayArray(clay.RenderCommand)) {
	// Buttons are plain Clay rects, hit-tested by element id (works in every
	// view: Open on the prompt, "Pick folder…" in the breadcrumb).
	if rl.IsMouseButtonReleased(.LEFT) {
		mouse := rl.GetMousePosition()
		for i := i32(0); i < commands.length; i += 1 {
			cmd := commands.internalArray[i]
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			if cmd.id == clay.ID("open_button").id && point_in_box(mouse, box) {
				prompt_submit(c)
			}
			if cmd.id == clay.ID("pick_folder_btn").id && point_in_box(mouse, box) {
				pick_folder_action(c)
			}
		}
	}
	if c.view != .Gallery { return }
	mouse := rl.GetMousePosition()
	button_down := rl.IsMouseButtonDown(.LEFT)

	// Wheel + drag scrolling — app-owned grid_scroll_y (see scroll_by). Touch
	// drag arrives as a mouse drag through raylib/GLFW: one code path for both
	// input types. A drag past the 8 px click threshold below suppresses the
	// tile click, so dragging and clicking coexist.
	in_grid := mouse.y >= ui(f32(BREADCRUMB_H)) && mouse.y < f32(rl.GetScreenHeight()) - ui(f32(BOTTOM_BAR_H))
	if in_grid {
		if wheel := rl.GetMouseWheelMove(); wheel != 0 {
			_, _, row_h, _, _, _ := grid_metrics(c)
			scroll_by(c, -wheel * 3 * row_h) // three rows per notch
		}
		if button_down {
			if d := rl.GetMouseDelta(); d.y != 0 {
				scroll_by(c, -d.y)
			}
		}
	}

	hovered := -1
	for i := i32(0); i < commands.length; i += 1 {
		cmd := commands.internalArray[i]
		if cmd.commandType != .Custom { continue }
		// The payload pointer rides in the custom render data (Clay passes the
		// element config's customData through verbatim); the payload's first
		// field is an OverlayKind — cast + deref reads it for both TileInfo
		// and the bare Payload structs.
		payload_ptr := cmd.renderData.custom.customData
		if payload_ptr == nil { continue }
		kind := (^OverlayKind)(payload_ptr)^
		box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
		switch kind {
		case .Tile:
			// Hit-test runs even on the press frame: raylib reports
			// IsMouseButtonDown(.LEFT) true the instant the button goes
			// down, so the old `!button_down` guard here left `hovered` at
			// -1 on the press frame and killed every mouse click (todo 01).
			if point_in_box(mouse, box) {
				ti := (^TileInfo)(payload_ptr)
				if ti.index >= 0 { hovered = ti.index }
			}
		case .Slider:
			if rl.IsMouseButtonPressed(.LEFT) && point_in_box(mouse, box) { slider_dragging = true }
			if slider_dragging {
				// Drag continues even when the pointer leaves the track
				// (Gwenview-style); the box is this frame's slider geometry.
				t := (mouse.x - box.x - ui(f32(KNOB_W))/2) / (box.width - ui(f32(KNOB_W)))
				t = min(max(t, 0), 1)
				c.tile_w = slider_width(t) // grid re-wraps live
			}
		case .None, .PromptBox, .OpenButton:
		}
	}

	// Selection follows hover only while no button is held, so drag-scroll
	// never repaints selection under the cursor (pre-fix behavior kept).
	if !button_down && hovered >= 0 {
		c.selected_index = hovered
	}

	if rl.IsMouseButtonPressed(.LEFT) {
		press_index = -1
		if hovered >= 0 {
			press_index = hovered
			press_pos = mouse
		}
	}
	if rl.IsMouseButtonReleased(.LEFT) {
		slider_dragging = false
		if press_index >= 0 && hovered == press_index {
			dx := mouse.x - press_pos.x
			dy := mouse.y - press_pos.y
			if dx*dx + dy*dy < 64 { // < 8 px of movement = a click, not a drag
				gallery_click(c, press_index)
			}
		}
		press_index = -1
	}
}

// slider_width — pure seam: maps slider position t ∈ [0,1] to tile width in
// pixels (scaled ZOOM_MIN..ZOOM_MAX via zoom_min()/zoom_max()). The scratch harness drives this to verify the
// zoom range without a GUI.
slider_width :: proc(t: f32) -> f32 {
	return zoom_min() + t*(zoom_max() - zoom_min())
}

// gallery_click selects entry `index`; MP4 entries raise an open request (the
// main loop flips to the scrub view), JPG entries only select — camera JPGs
// never open a scrub view and are never written to (SNAP-01). Pure seam: the
// scratch harness drives this to verify the click contract without a GUI.
gallery_click :: proc(c: ^AppState, index: int) {
	if index < 0 || index >= len(c.entries) { return }
	e := c.entries[index]
	c.selected_index = index
	if e.kind == .MP4 {
		c.open_request = e.path
	}
}

// ---------------------------------------------------------------------------
// Draw pass — Clay custom commands render here (thumbnails, filmstrip
// borders, selection, slider). Called from draw_clay_commands so scissor
// state and z-order travel with the command stream.
// ---------------------------------------------------------------------------

draw_custom_command :: proc(c: ^AppState, command: clay.RenderCommand) {
	payload_ptr := command.renderData.custom.customData
	if payload_ptr == nil { return }
	kind := (^OverlayKind)(payload_ptr)^
	box := rl.Rectangle{command.boundingBox.x, command.boundingBox.y, command.boundingBox.width, command.boundingBox.height}
	switch kind {
	case .Tile:
		draw_tile(c, (^TileInfo)(payload_ptr), box)
	case .Slider:
		draw_slider(c, box)
	case .PromptBox:
		// The folder prompt's typed path + caret. Drawn here — inside
		// BeginDrawing, in command order. NOT in the pointer pass, which runs
		// before BeginDrawing/ClearBackground and whose draws are erased.
		draw_prompt_box(c, box)
	case .OpenButton, .None:
		// Unused slots draw nothing (the tile background Clay already drew
		// shows through).
	}
}

// draw_tile renders one thumbnail: the decoded texture (aspect-fit) or a
// neutral placeholder, then the video/still border (SNAP-13) and the
// selection outline.
draw_tile :: proc(c: ^AppState, ti: ^TileInfo, box: rl.Rectangle) {
	if ti.index < 0 || ti.index >= len(c.entries) {
		rl.DrawRectangleRec(box, COLOR_PLACEHOLDER)
		return
	}
	e := c.entries[ti.index]
	tex := thumb_for(c, e) // lazy decode-on-miss; cached + LRU-evicted
	if tex == nil {
		// Failed decode: neutral placeholder + extension label, never a crash.
		rl.DrawRectangleRec(box, COLOR_PLACEHOLDER)
		ext := "JPG"
		if ti.entry_kind == .MP4 { ext = "MP4" }
		font := app_font
		ext_c, cerr := strings.clone_to_cstring(ext)
		if cerr == nil {
			defer mem.free(rawptr(ext_c))
			sz := ui(15)
			tw := rl.MeasureTextEx(font, ext_c, sz, 1).x
			rl.DrawTextEx(font, ext_c, rl.Vector2{box.x + (box.width - tw)/2, box.y + (box.height - sz)/2}, sz, 1, COLOR_TEXT_DIM)
		}
	} else {
		t := tex.?
		// Aspect-fit the thumbnail inside the tile box.
		sc := min(box.width/f32(t.width), box.height/f32(t.height))
		dw := f32(t.width)*sc
		dh := f32(t.height)*sc
		dst := rl.Rectangle{box.x + (box.width - dw)/2, box.y + (box.height - dh)/2, dw, dh}
		src := rl.Rectangle{0, 0, f32(t.width), f32(t.height)}
		rl.DrawTexturePro(t, src, dst, rl.Vector2{0, 0}, 0, rl.WHITE)
	}

	// Video/still distinction (SNAP-13): filmstrip border on MP4s, plain
	// thin border on camera JPGs.
	if ti.entry_kind == .MP4 {
		draw_filmstrip_border(box)
	} else {
		rl.DrawRectangleLinesEx(box, 1, COLOR_BORDER_JPG)
	}

	// Selection outline — keyboard selection and mouse hover share it.
	if c.selected_index == ti.index {
		rl.DrawRectangleLinesEx(rl.Rectangle{box.x - 2, box.y - 2, box.width + 4, box.height + 4}, 2, COLOR_ACCENT)
	}
}

// draw_filmstrip_border paints the MP4 tile's filmstrip look: dark bands
// along the top/bottom edges with light sprocket perforations, closed by a
// thin dark outline.
draw_filmstrip_border :: proc(box: rl.Rectangle) {
	band_h := ui(f32(FILM_BAND_H))
	rl.DrawRectangleRec(rl.Rectangle{box.x, box.y, box.width, band_h}, COLOR_FILM_BAND)
	rl.DrawRectangleRec(rl.Rectangle{box.x, box.y + box.height - band_h, box.width, band_h}, COLOR_FILM_BAND)
	y_top := box.y + band_h/2 - 2
	y_bot := box.y + box.height - band_h/2 - 2
	gap := ui(f32(SPROCKET_GAP))
	n_holes := int((box.width - ui(10)) / gap)
	for i := 0; i <= n_holes; i += 1 {
		x := box.x + ui(5) + f32(i)*gap
		rl.DrawRectangle(c.int(x), c.int(y_top), c.int(ui(8)), c.int(ui(4)), COLOR_SPROCKET)
		rl.DrawRectangle(c.int(x), c.int(y_bot), c.int(ui(8)), c.int(ui(4)), COLOR_SPROCKET)
	}
	rl.DrawRectangleLinesEx(box, 1, COLOR_FILM_BAND)
}

// draw_slider renders the zoom slider: a thin track + a knob positioned by
// the current tile width (accent while dragging).
draw_slider :: proc(c: ^AppState, box: rl.Rectangle) {
	track_h := ui(4)
	ty := box.y + (box.height - track_h)/2
	rl.DrawRectangleRec(rl.Rectangle{box.x, ty, box.width, track_h}, COLOR_TRACK)
	t := (c.tile_w - zoom_min())/(zoom_max() - zoom_min())
	t = min(max(t, 0), 1)
	knob_w := ui(f32(KNOB_W))
	kx := box.x + t*(box.width - knob_w)
	knob_col := COLOR_KNOB
	if slider_dragging { knob_col = COLOR_ACCENT }
	rl.DrawRectangleRec(rl.Rectangle{kx, box.y, knob_w, box.height}, knob_col)
}

// ---------------------------------------------------------------------------
// Keyboard input (plan 01-04 Task 4). The polling procs below drain raylib's
// key/char queues and dispatch to pure seams (gallery_key_action,
// prompt_key_action, prompt_submit) — the scratch harness drives the seams
// directly so the map is verifiable without synthetic input tooling.
// ---------------------------------------------------------------------------

// select_index — clamp an absolute index into the grid and scroll it into view.
select_index :: proc(c: ^AppState, i: int) {
	if len(c.entries) == 0 {
		c.selected_index = -1
		return
	}
	c.selected_index = min(max(i, 0), len(c.entries) - 1)
	scroll_selection_into_view(c)
}

// zoom_step — +/- key zoom: one scaled ZOOM_STEP px toward zoom_min()/zoom_max().
zoom_step :: proc(c: ^AppState, dir: int) {
	c.tile_w = min(max(c.tile_w + f32(dir)*ui(f32(ZOOM_STEP)), zoom_min()), zoom_max())
}

// enter_open_selected — Enter on the selection: MP4 raises the open request,
// JPG is a no-op (SNAP-01: stills never open, never get written).
enter_open_selected :: proc(c: ^AppState) {
	if c.selected_index < 0 || c.selected_index >= len(c.entries) { return }
	e := c.entries[c.selected_index]
	if e.kind == .MP4 {
		c.open_request = e.path
	}
}

// gallery_key_action — one keyboard event → gallery state change (pure seam).
// Arrows are column-aware across the wrapped grid; PageUp/PageDown move a
// whole screen of rows; Home/End jump to first/last entry.
gallery_key_action :: proc(c: ^AppState, key: rl.KeyboardKey) {
	cols, _, row_h, _, _, viewport_h := grid_metrics(c)
	#partial switch key {
	case .LEFT:
		select_index(c, c.selected_index - 1)
	case .RIGHT:
		select_index(c, c.selected_index + 1)
	case .UP:
		select_index(c, c.selected_index - cols)
	case .DOWN:
		select_index(c, c.selected_index + cols)
	case .HOME:
		select_index(c, 0)
	case .END:
		select_index(c, len(c.entries) - 1)
	case .PAGE_UP, .PAGE_DOWN:
		rows_page := max(1, int(viewport_h / row_h))
		step := cols * rows_page
		if key == .PAGE_UP {
			select_index(c, c.selected_index - step)
		} else {
			select_index(c, c.selected_index + step)
		}
	case .ENTER:
		enter_open_selected(c)
	case .MINUS:
		zoom_step(c, -1)
	case .EQUAL:
		zoom_step(c, +1)
	case:
	}
}

handle_gallery_input :: proc(c: ^AppState) {
	for {
		k := rl.GetKeyPressed()
		if k == .KEY_NULL { break }
		gallery_key_action(c, k)
	}
}

// prompt_key_action — Backspace trims the typed path, Enter submits.
prompt_key_action :: proc(c: ^AppState, key: rl.KeyboardKey) {
	#partial switch key {
	case .BACKSPACE:
		if len(c.prompt_path) > 0 {
			c.prompt_path = c.prompt_path[:len(c.prompt_path) - 1]
		}
	case .ENTER:
		prompt_submit(c)
	case:
	}
}

// prompt_submit — Open button / Enter: empty or invalid path shows the error
// in the status label and keeps the app running; a good path opens the gallery
// and persists the folder (open_folder writes the prefs file).
prompt_submit :: proc(c: ^AppState) {
	p := strings.trim_space(c.prompt_path)
	if p == "" {
		c.prompt_error = "no folder path — type one, then press Open"
		return
	}
	if err := open_folder(c, p); err != "" {
		c.prompt_error = err
	} else {
		c.prompt_error = ""
		c.prompt_path = p
	}
}

// pick_folder_action — "Pick folder…": back to the prompt, pre-filled with
// the current folder.
pick_folder_action :: proc(c: ^AppState) {
	if c.folder != "" { c.prompt_path = c.folder }
	c.prompt_error = ""
	c.view = .FolderPrompt
}

// prompt_type_char — one typed character into the path (ASCII v1).
prompt_type_char :: proc(c: ^AppState, ch: rune) {
	if ch < 32 || ch >= 127 { return }
	buf := [1]u8{u8(ch)}
	// this Odin dialect only concatenates constants with `+` — go via strings
	c.prompt_path, _ = strings.concatenate({c.prompt_path, string(buf[:])})
}

handle_prompt_input :: proc(c: ^AppState) {
	// typed characters (ASCII v1; GLFW delivers them through GetCharPressed)
	for {
		ch := rl.GetCharPressed()
		if ch == 0 { break }
		prompt_type_char(c, ch)
	}
	for {
		k := rl.GetKeyPressed()
		if k == .KEY_NULL { break }
		prompt_key_action(c, k)
	}
}

// draw_prompt_box — the prompt box's full chrome: background, the typed
// path, and a blinking caret. Called from the draw pass
// (draw_custom_command) on the PromptBox custom command — inside
// BeginDrawing, so it actually reaches the screen.
draw_prompt_box :: proc(c: ^AppState, box: rl.Rectangle) {
	rl.DrawRectangleRec(box, COLOR_TILE_BG)
	font := app_font
	path := c.prompt_path
	if len(path) > 4000 { path = path[:4000] }
	path_c, _ := strings.clone_to_cstring(path)
	defer mem.free(rawptr(path_c))
	tx := box.x + ui(8)
	sz := ui(15) // prompt text size — caret ty math reads the same var
	ty := box.y + (box.height - sz) / 2
	rl.DrawTextEx(font, path_c, rl.Vector2{tx, ty}, sz, 1, COLOR_TEXT)
	// caret — 2 Hz blink, one line-height tall inside the box
	if int(rl.GetTime()*2)%2 == 0 {
		tw := rl.MeasureTextEx(font, path_c, sz, 1).x
		rl.DrawRectangleRec(rl.Rectangle{tx + tw + 2, box.y + ui(8), 2, box.height - ui(16)}, COLOR_TEXT_DIM)
	}
}

// ---------------------------------------------------------------------------
// Folder prompt (Task 3: minimal screen so the app compiles and runs; Task 4
// adds the typed-path input, Open button, and error status wiring)
// ---------------------------------------------------------------------------

build_folder_prompt :: proc(c: ^AppState) {
	if clay.UI(clay.ID("folder_prompt_root"))({
		layout = {
			sizing = {clay.SizingGrow(), clay.SizingGrow()},
			layoutDirection = .TopToBottom,
			childAlignment = {x = .Center, y = .Center},
			childGap = u16(ui(12)),
		},
		backgroundColor = clay_color(COLOR_BACKGROUND),
	}) {
		clay.TextStatic("snappEdd", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(40))})
		clay.TextStatic("Open photo folder", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(16))})
		// prompt_box — typed path; the overlay pass draws the whole box
		// (background + text + caret). No Clay backgroundColor: Clay emits the
		// custom command BEFORE the element's background rect, so a Clay-drawn
		// background would cover the typed text — the overlay owns all of it.
		// Empty if-body closes the element so open_button / prompt_status are
		// siblings below (a bare statement would nest them inside the box).
		if clay.UI(clay.ID("prompt_box"))({
			layout = {
				sizing = {clay.SizingFixed(ui(520)), clay.SizingFixed(ui(34))},
				padding = {left = u16(ui(8)), right = u16(ui(8))},
			},
			custom = {customData = rawptr(&promptbox_payload)},
		}) {}
		// open_button — click or Enter submits the typed path.
		if clay.UI(clay.ID("open_button"))({
			layout = {
				sizing = {clay.SizingFit(), clay.SizingFit()},
				padding = {left = u16(ui(18)), right = u16(ui(18)), top = u16(ui(6)), bottom = u16(ui(6))},
			},
			backgroundColor = clay_color(COLOR_ACCENT),
		}) {
			clay.TextStatic("Open", {textColor = clay_color(COLOR_BACKGROUND), fontSize = u16(ui(15))})
		}
		if clay.UI(clay.ID("prompt_status"))({layout = {sizing = {clay.SizingFit(), clay.SizingFit()}}}) {
			status := c.prompt_error
			col := COLOR_ERROR
			if status == "" {
				status = "type a folder path, then press Open or Enter"
				col = COLOR_TEXT_DIM
			}
			clay.TextDynamic(status, {textColor = clay_color(col), fontSize = u16(ui(14))})
		}
	}
}

// ---------------------------------------------------------------------------
// Scrub-view stub (01-05 fills this in; Task 3 only needs the view to exist
// so opening an MP4 has somewhere to land)
// ---------------------------------------------------------------------------

build_scrub_stub :: proc(c: ^AppState) {
	if clay.UI(clay.ID("scrub_root"))({
		layout = {
			sizing = {clay.SizingGrow(), clay.SizingGrow()},
			layoutDirection = .TopToBottom,
			childAlignment = {x = .Center, y = .Center},
			childGap = u16(ui(10)),
		},
		backgroundColor = clay_color(COLOR_BACKGROUND),
	}) {
		clay.TextDynamic(scrub_basename(c.scrub_path), {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(20))})
		clay.TextStatic("Scrub view — frame strip lands here in 01-05", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(13))})
		clay.TextStatic("Esc / Backspace — back to gallery", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(12))})
	}
}