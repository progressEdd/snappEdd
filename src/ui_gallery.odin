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
import "core:math"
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
GRID_PAD     :: 10      // grid outer padding
TILE_GAP     :: 8       // gap between tiles in a row
TILE_ASPECT  :: 1.5     // 3:2 tiles — camera stills and GF9 clips both
CAPTION_FONT :: 17      // readable floor (02-04 decision 3; supersedes 01-04's ≤ 12 px) — 04-03 raise 14→17
CAPTION_H    :: 32      // caption block height (lineHeight 24 + childGap 2 + pad 4 + 2 slack) — must match the tile's laid-out caption block or row_h drifts
ZOOM_MIN     :: 96      // slider range (plan: 96–384 px tile width)
ZOOM_MAX     :: 384
ZOOM_DEFAULT :: 160
ZOOM_STEP    :: 32      // +/− key step
SLIDER_W     :: 180
SLIDER_H     :: 18
KNOB_W       :: 14
FILM_BAND_H  :: 8       // ~8 px band (plan)
SPROCKET_GAP :: 18      // perforation pitch along the band
DATE_HEADER_H :: 30     // date header row height (ui-scaled at emit, like STATUS_H)

// scaled zoom range seam — every clamp/step/slider mapping reads these
zoom_min :: proc() -> f32 { return ui(f32(ZOOM_MIN)) }
// zoom_max — the deepest tile width: one tile fills the grid's content width
// (single column — 04-07, decision 25). Window-resize-aware: consumers call
// it live (slider_width, zoom_step, gallery_zoom_at all read it per event).
// NOTE (accepted tradeoff): thumbs decode at thumb_decode_w() ≈ 384 px, so
// deep zoom GPU-upscales — soft, but the structure (one huge tile) is what
// decision 25 asks for; adaptive decode width is a deferred follow-up.
zoom_max :: proc() -> f32 {
	return f32(rl.GetScreenWidth()) - 2 * ui(f32(GRID_PAD))
}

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

// grid_scroll_dir — +1 scrolling toward later rows (down), -1 toward earlier
// rows (up); set from the sign of the delta every scroll applies (04-05).
// The look-ahead emit window extends in this direction only (UIF-06).
grid_scroll_dir: int = 1

// Status-bar text, rebuilt only when the counts change (Clay's measure cache
// holds string pointers — a fresh fmt.aprintf every frame would dangle).
status_text: string

update_status_text :: proc(c: ^AppState) {
	fresh := ""
	if vim_msg_timer > 0 {
		fresh = vim_msg // 04-11: transient "vim mode enabled/disabled"
	} else {
		fresh = fmt.aprintf("%d images, %d videos", c.image_count, c.video_count)
	}
	if fresh != status_text {
		status_text = fresh // the previous string is bounded-leaked (one per
		                   // change) — deliberately: never freed while a
		                   // layout may still reference it.
	}
}

// Zoom-pill text (04-10, UIF-13): "NNN%" — percent of ZOOM_DEFAULT. Same
// Clay-string discipline as status_text above: rebuilt only when the value
// changes; the previous string is bounded-leaked by design (one small
// string per distinct zoom value — never freed while a layout may reference
// it). Text-only per the requirement — no icon glyph.
zoom_pill_text: string
zoom_pill_hover: bool = false

update_zoom_pill_text :: proc(c: ^AppState) {
	pct := int(math.round(c.tile_w / ui(f32(ZOOM_DEFAULT)) * 100.0))
	fresh := fmt.aprintf("%d%%", pct)
	if fresh != zoom_pill_text {
		zoom_pill_text = fresh
	}
}

// clay.Color is [4]c.float in 0..255; raylib colors convert across.
clay_color :: proc(col: rl.Color) -> clay.Color {
	return clay.Color{f32(col.r), f32(col.g), f32(col.b), f32(col.a)}
}

// ---------------------------------------------------------------------------
// Grid geometry + scrolling
// ---------------------------------------------------------------------------

// caption_scale (04-07, decision 25): caption font multiplier, 1.0 at the
// default zoom, 2.0 (the cap) once tiles reach 2× the default width. Drives
// BOTH the caption font size and the caption block height so row_h never
// drifts from Clay's laid-out caption block.
caption_scale :: proc(c: ^AppState) -> f32 {
	return min(max(c.tile_w / ui(f32(ZOOM_DEFAULT)), 1.0), 2.0)
}

// caption_h — the laid-out caption block height at the current scale.
// CAPTION_H (32 = lineHeight 24 + childGap 2 + pad 4 + slack 2) equals the
// laid-out block at scale 1. Only the lineHeight component scales with the
// font: the tile's childGap/padding are fixed ui() constants in build_gallery
// and do NOT scale — so the block is 24×s + 8, i.e. CAPTION_H plus the
// scaled lineHeight's delta over the base. (04-07 measurement: the naive
// CAPTION_H×s form overshoots Clay's laid-out block by 10 px/row at the 2×
// cap — 8 px/row of NEW drift against the baseline 2 px slack — the exact
// row_h desync the CAPTION_H comment warns of.)
caption_h :: proc(c: ^AppState) -> f32 {
	return ui(f32(CAPTION_H)) + (caption_scale(c) - 1.0) * ui(f32(24))
}

// grid_metrics resolves the whole grid layout from the current zoom + window
// size: columns, total rows, row height, tile height, content height, and
// the scroll viewport's size. Content height includes the date-header
// spacers (03-07): one DATE_HEADER_H block above every date group.
grid_metrics :: proc(c: ^AppState) -> (cols: int, total_rows: int, row_h: f32, tile_h: f32, content_h: f32, viewport_h: f32) {
	tile_h = c.tile_w / TILE_ASPECT
	row_h = tile_h + caption_h(c)
	viewport_w := f32(rl.GetScreenWidth()) - ui(f32(SIDEBAR_W)) - 2 * ui(f32(GRID_PAD))
	viewport_h = f32(rl.GetScreenHeight()) - ui(f32(BREADCRUMB_H)) - ui(f32(BOTTOM_BAR_H))
	if viewport_h < 1 { viewport_h = 1 }
	cols = max(1, int((viewport_w + ui(f32(TILE_GAP))) / (c.tile_w + ui(f32(TILE_GAP)))))
	n := len(c.entries)
	if n > 0 {
		total_rows = (n + cols - 1) / cols
	} else {
		total_rows = 0
	}
	// Date-header spacers: one per date group (03-07). Direct scan of the
	// date-change flags — rows are few relative to the emit window's cost.
	total_headers := 0
	for r := 0; r < total_rows; r += 1 {
		if row_has_date_header(c, cols, r) { total_headers += 1 }
	}
	content_h = ui(f32(GRID_PAD)) + f32(total_rows)*row_h + f32(total_headers)*ui(f32(DATE_HEADER_H))
	return
}

// row_has_date_header — a date header row is emitted above grid row `r`
// iff r == 0 or the row's first entry's date differs from the previous
// row's date (03-07). Entries are sorted date-then-name, so a date change
// marks exactly the start of a new group.
row_has_date_header :: proc(c: ^AppState, cols: int, r: int) -> bool {
	if r == 0 { return true }
	if r*cols >= len(c.entries) { return false }
	return c.entries[r*cols].date != c.entries[(r-1)*cols].date
}

// grid_row_top — y of the top of row `r`'s group inside the grid container,
// WITH the date-header spacers prepended (03-07): the row→y mapping is no
// longer row*row_h because headers insert fixed-height blocks between
// groups. A row that opens a date group has its own header counted, so the
// returned y is the top of the group's header when there is one — scroll
// consumers that target it land entries below their header.
grid_row_top :: proc(c: ^AppState, r: int) -> f32 {
	cols, _, row_h, _, _, _ := grid_metrics(c)
	hdr_h := ui(f32(DATE_HEADER_H))
	n_hdr := 0
	for i := 0; i < r; i += 1 {
		if i*cols < len(c.entries) && row_has_date_header(c, cols, i) { n_hdr += 1 }
	}
	return ui(f32(GRID_PAD)) + f32(r)*row_h + f32(n_hdr)*hdr_h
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
// (keyboard navigation — arrows/Home/End land here).
scroll_selection_into_view :: proc(c: ^AppState) {
	cols_n := grid_columns(c)
	if cols_n <= 0 { return }
	_, _, row_h, _, _, viewport_h := grid_metrics(c)
	row := c.selected_index / cols_n
	// grid_row_top includes the group header above the row, so scrolling up
	// to it lands the entry below its own date header (03-07).
	group_top := grid_row_top(c, row)
	tile_top := group_top
	if row_has_date_header(c, cols_n, row) {
		tile_top += ui(f32(DATE_HEADER_H))
	}
	tile_bot := tile_top + row_h
	scroll_y := c.grid_scroll_y
	if group_top < scroll_y { scroll_y = group_top }
	if tile_bot > scroll_y + viewport_h { scroll_y = tile_bot - viewport_h }
	c.grid_scroll_y = clamp_scroll_y(c, scroll_y)
}

// scroll_by pages the grid by dy pixels (PageUp / PageDown, wheel, drag).
scroll_by :: proc(c: ^AppState, dy: f32) {
	if dy > 0 { grid_scroll_dir = 1 } else if dy < 0 { grid_scroll_dir = -1 }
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
	// 04-06: a set_transform happened since the last frame — every cached
	// thumb may hold pre-transform pixels. Clear wholesale (rare, user-driven).
	// (c.thumbs is map[string]rl.Texture2D per the thumb_cache contract —
	// thumb_bad/thumb_pending hold no pixels and need no clearing.)
	if thumbs_dirty {
		for _, v in c.thumbs { rl.UnloadTexture(v) }
		delete(c.thumbs)
		c.thumbs = make(map[string]rl.Texture2D)
		thumbs_dirty = false
	}
	cols, total_rows, row_h, tile_h, content_h, viewport_h := grid_metrics(c)
	update_status_text(c)
	update_zoom_pill_text(c)
	n := len(c.entries)
	// Zoom changes can shrink the content below the current scroll — clamp.
	c.grid_scroll_y = clamp_scroll_y(c, c.grid_scroll_y)

	// --- virtualization window: visible rows ± one screen of margin, PLUS a
	// directional look-ahead of one screen in the scroll direction (04-05,
	// UIF-06 — decode runs ahead of the viewport instead of behind it) ---
	first_row, last_row := 0, total_rows - 1
	first_vis, last_vis := 0, total_rows - 1
	if total_rows > 0 && row_h > 0 {
		scroll_y := c.grid_scroll_y
		first_vis = max(0, int((scroll_y - ui(f32(GRID_PAD)))/row_h))
		last_vis = min(total_rows - 1, int((scroll_y + viewport_h - ui(f32(GRID_PAD)))/row_h) + 1)
		margin_rows := max(1, int(viewport_h/row_h))
		// Look-ahead rows: one extra screen toward later rows when scrolling
		// down, toward earlier rows when scrolling up.
		la_lo, la_hi := 0, 0
		if grid_scroll_dir >= 0 { la_hi = margin_rows } else { la_lo = margin_rows }
		// Emit-window budget (VFX-03, 03-03 Task 2): shrink look-ahead first,
		// then the symmetric margin (never below 1) — a window bigger than the
		// thumb cache cannot be retained, so emit less rather than thrash.
		for {
			emitted := (last_vis - first_vis + 1 + 2*margin_rows + la_lo + la_hi) * cols
			if emitted <= thumb_cache_cap() { break }
			if la_hi > la_lo { la_hi -= 1 } else if la_lo > 0 { la_lo -= 1 } else if margin_rows > 1 { margin_rows -= 1 } else { break }
		}
		first_row = max(0, first_vis - margin_rows - la_lo)
		last_row = min(total_rows - 1, last_vis + margin_rows + la_hi)
	}

	// --- tile payloads: fixed size before emission; pointers stay valid ---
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
				// 03-03 Task 2: emit-stamp — this path is in the live emit set
				// this frame, so evict_thumbs_beyond_cap never picks it (VFX-03).
				if c.thumb_emit_stamp == nil { c.thumb_emit_stamp = make(map[string]int) }
				c.thumb_emit_stamp[c.entries[idx].path] = c.frame_count
				// 02-03: enqueue the miss for the decode worker; 04-05: rows
				// outside the visible window go to the look-ahead segment.
				if r < first_vis || r > last_vis {
					thumb_worker_request_ahead(c, c.entries[idx])
				} else {
					thumb_worker_request(c, c.entries[idx])
				}
			} else {
				append(&tile_payloads, TileInfo{kind = .None, index = -1})
			}
		}
	}

	// --- element tree ---
	if clay.UI(clay.ID("gallery_root"))({
		layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}, layoutDirection = .LeftToRight},
		backgroundColor = clay_color(COLOR_BACKGROUND),
	}) {
		build_places_sidebar(c) // 04-12: persistent left Places sidebar (decision 22)
		if clay.UI(clay.ID("gallery_main"))({
			layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}, layoutDirection = .TopToBottom},
		}) {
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
				clay.TextDynamic(c.folder, {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(18)), wrapMode = .None})
				// Spacer pushes "Pick folder…" to the right edge. NOTE: only the
				// `if clay.UI(...)` form closes an element (the binding's deferred_none);
				// a bare statement leaves it open and the next element nests inside it —
				// every childless element here uses the empty if-body form for that reason
				// (scratch/clayprobe proves it).
				if clay.UI(clay.ID("breadcrumb_spacer"))({layout = {sizing = {clay.SizingGrow(), clay.SizingFit()}}}) {}
				// "Home" left of "Pick folder…" (04-12, decision 22): the file-explorer
				// back path — hit-tested by id in the pointer pass, like the other buttons.
				if clay.UI(clay.ID("home_btn"))({
					layout = {
						sizing = {clay.SizingFit(), clay.SizingFit()},
						padding = {left = u16(ui(8)), right = u16(ui(8)), top = u16(ui(3)), bottom = u16(ui(3))},
					},
					backgroundColor = clay_color(COLOR_TILE_BG),
				}) {
					clay.TextStatic("Home", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(17))})
				}
				// "Pick folder…" at the right edge re-opens the folder prompt
				// (hit-tested by id in the pointer pass — a plain Clay rect).
				if clay.UI(clay.ID("pick_folder_btn"))({
					layout = {
						sizing = {clay.SizingFit(), clay.SizingFit()},
						padding = {left = u16(ui(8)), right = u16(ui(8)), top = u16(ui(3)), bottom = u16(ui(3))},
					},
					backgroundColor = clay_color(COLOR_TILE_BG),
				}) {
					clay.TextStatic("Pick folder…", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(17))})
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
					// Hidden rows + date headers above the window — fixed-height
					// spacer keeps scroll geometry exact (03-07: the spacer spans
					// hidden rows AND the header blocks interleaved with them).
					hdr_h := ui(f32(DATE_HEADER_H))
					if first_row > 0 {
						spacer_top := grid_row_top(c, first_row) - ui(f32(GRID_PAD))
						if clay.UI(clay.ID("grid_spacer_top"))({
							layout = {sizing = {clay.SizingFit(), clay.SizingFixed(spacer_top)}},
						}) {}
					}
					headers_emitted := 0
					for r := first_row; r <= last_row; r += 1 {
						in_row := min(cols, n - r*cols)
						// date_header — group label above the first row of each date
						// group (03-07). Entries are sorted date-then-name, so a date
						// change marks a new group; the label is that group's date.
						if row_has_date_header(c, cols, r) {
							headers_emitted += 1
							if clay.UI(clay.ID("date_header", u32(r)))({
								layout = {
									sizing = {clay.SizingFixed(f32(rl.GetScreenWidth()) - ui(f32(SIDEBAR_W)) - 2*ui(f32(GRID_PAD))), clay.SizingFixed(hdr_h)}, // 04-12: sidebar-subtracted viewport (matches grid_metrics)
									padding = {left = u16(ui(10))},
									childAlignment = {x = .Left, y = .Center},
								},
								backgroundColor = clay_color(COLOR_BAR),
							}) {
								clay.TextDynamic(c.entries[r*cols].date, {
									textColor = clay_color(COLOR_TEXT),
									fontSize = u16(ui(17)),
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
											fontSize = u16(ui(f32(CAPTION_FONT)) * caption_scale(c)),
											lineHeight = u16(ui(24) * caption_scale(c)),
											wrapMode = .None,
											textAlignment = .Center,
										})
									}
								}
							}
						}
					}
					// Hidden rows + date headers below the window: everything the
					// content height says exists but the emitted elements don't
					// cover (03-07 — headers included).
					spacer_bottom := content_h - ui(f32(GRID_PAD))
					if first_row > 0 { spacer_bottom -= grid_row_top(c, first_row) - ui(f32(GRID_PAD)) }
					spacer_bottom -= f32(headers_emitted)*hdr_h + f32(last_row - first_row + 1)*row_h
					if spacer_bottom > 0 {
						if clay.UI(clay.ID("grid_spacer_bottom"))({
							layout = {sizing = {clay.SizingFit(), clay.SizingFixed(spacer_bottom)}},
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
					clay.TextDynamic(status_text, {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(18))})
				}
				if clay.UI(clay.ID("bottom_spacer"))({layout = {sizing = {clay.SizingGrow(), clay.SizingFit()}}}) {}
				// Pill colors (04-10): dark text on the accent hover fill keeps
				// contrast; idle is light text on COLOR_TILE_BG. Odin has no inline
				// if-expression — the established precompute pattern (ui_scrub's
				// `col`) carries the plan's values.
				pill_bg := COLOR_TILE_BG
				pill_fg := COLOR_TEXT
				if zoom_pill_hover {
					pill_bg = COLOR_ACCENT
					pill_fg = rl.Color{18, 18, 18, 255}
				}
				if clay.UI(clay.ID("zoom_pill"))({
					layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(4)), right = u16(ui(4)), top = u16(ui(4)), bottom = u16(ui(4))}},
					backgroundColor = clay_color(pill_bg),
				}) {
					clay.TextDynamic(zoom_pill_text, {
						textColor = clay_color(pill_fg),
						fontSize  = u16(ui(14)),
						wrapMode  = .None,
					})
				}
				if clay.UI(clay.ID("zoom_slider"))({
					layout = {sizing = {clay.SizingFixed(ui(f32(SLIDER_W))), clay.SizingFixed(ui(f32(SLIDER_H)))}},
					custom = {customData = rawptr(&slider_payload)},
				}) {}
			}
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
	if palette_open { return } // 04-11: the palette overlay eats pointer input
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
			if cmd.id == clay.ID("home_btn").id && point_in_box(mouse, box) {
				c.view = .Home // 04-12: file-explorer back path
			}
			// Places sidebar rows (04-12: the sidebar is persistent — home AND
			// gallery; this block is view-agnostic, so place_N lands here).
			ps := places()
			for pi := 0; pi < len(ps); pi += 1 {
				if cmd.id == clay.ID(fmt.aprintf("place_%d", pi)).id && point_in_box(mouse, box) {
					open_folder(c, ps[pi].path)
				}
			}
			if cmd.id == clay.ID("zoom_pill").id && point_in_box(mouse, box) {
				c.tile_w = ui(f32(ZOOM_DEFAULT)) // UIF-13: click resets to default
				c.grid_scroll_y = clamp_scroll_y(c, c.grid_scroll_y) // zoom-out can shrink content
			}
		}
	}
	if c.view != .Gallery { return }
	mouse := rl.GetMousePosition()
	button_down := rl.IsMouseButtonDown(.LEFT)

	// Zoom-pill hover (04-10): per-frame hit-test; the layout reads
	// zoom_pill_hover for the accent fill.
	zoom_pill_hover = false
	for i := i32(0); i < commands.length; i += 1 {
		cmd := commands.internalArray[i]
		if cmd.id == clay.ID("zoom_pill").id {
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			if point_in_box(mouse, box) { zoom_pill_hover = true }
			break
		}
	}

	// Wheel + drag scrolling — app-owned grid_scroll_y (see scroll_by). Touch
	// drag arrives as a mouse drag through raylib/GLFW: one code path for both
	// input types. A drag past the 8 px click threshold below suppresses the
	// tile click, so dragging and clicking coexist.
	in_grid := mouse.x >= ui(f32(SIDEBAR_W)) && mouse.y >= ui(f32(BREADCRUMB_H)) && mouse.y < f32(rl.GetScreenHeight()) - ui(f32(BOTTOM_BAR_H))
	if in_grid {
		// Ctrl+wheel: cursor-anchored zoom (04-07, decision 25) — same modifier
		// vocabulary as the scrub view's zoom (Ctrl+Plus/Minus) and Krita's
		// wheel-zoom convention. Plain wheel keeps scrolling.
		if wheel := rl.GetMouseWheelMove(); wheel != 0 {
			if rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL) {
				factor := wheel > 0 ? f32(1.15) : f32(1.0) / f32(1.15)
				gallery_zoom_at(c, c.tile_w * factor, mouse)
			} else {
				_, _, row_h, _, _, _ := grid_metrics(c)
				scroll_by(c, -wheel * 3 * row_h) // three rows per notch
			}
		}
		if button_down {
			// 04-13: while a scrollbar drag is active the grid does not drag-scroll.
			if !grid_sb.dragging {
				if d := rl.GetMouseDelta(); d.y != 0 {
					scroll_by(c, -d.y)
				}
			}
		}
	} else if wheel := rl.GetMouseWheelMove(); wheel != 0 && mouse.x < ui(f32(SIDEBAR_W)) {
		// 04-13: wheel over the Places sidebar scrolls it (app-owned sidebar_scroll_y).
		sidebar_scroll_y = clamp_sidebar_scroll(sidebar_scroll_y - wheel * 3 * ui(f32(HOME_ROW_H)))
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
		// 04-13: a press that starts on the overlay scrollbar's zone never
		// becomes a tile click.
		if !in_sb_zone(grid_sb_panel(c), mouse) {
			if hovered >= 0 {
				press_index = hovered
				press_pos = mouse
			}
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

// draw_tile renders one thumbnail: the decoded texture (centered cover-crop,
// 04-06 decision 21) or a neutral placeholder, then the video/still border
// (SNAP-13) and the selection outline.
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
			sz := ui(18)
			tw := rl.MeasureTextEx(font, ext_c, sz, 1).x
			rl.DrawTextEx(font, ext_c, rl.Vector2{box.x + (box.width - tw)/2, box.y + (box.height - sz)/2}, sz, 1, COLOR_TEXT_DIM)
		}
	} else {
		t := tex.?
		// Cover-crop (04-06, decision 21): fill the tile box, cropping the
		// overflow symmetrically — portrait photos fill the landscape tile
		// instead of letterboxing. Source rect = the largest box with the
		// TILE aspect that fits inside the texture; DrawTexturePro scales it
		// onto the full box; scissor clips nothing (the dst == box), but keep
		// the scissor for safety during future zoom work.
		aspect := box.width / box.height
		tex_aspect := f32(t.width) / f32(t.height)
		src := rl.Rectangle{0, 0, f32(t.width), f32(t.height)}
		if tex_aspect > aspect {
			// Texture wider than tile: crop left/right.
			cw := f32(t.height) * aspect
			src.x = (f32(t.width) - cw) / 2
			src.width = cw
		} else if tex_aspect < aspect {
			// Texture taller than tile (portrait): crop top/bottom.
			ch := f32(t.width) / aspect
			src.y = (f32(t.height) - ch) / 2
			src.height = ch
		}
		dst := rl.Rectangle{box.x, box.y, box.width, box.height}
		rl.BeginScissorMode(i32(box.x), i32(box.y), i32(box.width), i32(box.height))
		rl.DrawTexturePro(t, src, dst, rl.Vector2{0, 0}, 0, rl.WHITE)
		rl.EndScissorMode()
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

// gallery_zoom_at (04-07, decision 25): set tile width to `want` (clamped to
// [zoom_min(), zoom_max()]) while keeping the row under `anchor` pinned at
// the same screen y. Vertical anchor only — the grid scrolls vertically;
// columns re-wrap with no horizontal scroll to anchor. The row under the
// cursor is found by walking grid_row_top (the same mapping build_gallery
// emits with), its fractional offset within the row is preserved across the
// row_h change, and grid_scroll_y is re-solved so the row stays put.
gallery_zoom_at :: proc(c: ^AppState, want: f32, anchor: rl.Vector2) {
	old_w := c.tile_w
	new_w := min(max(want, zoom_min()), zoom_max())
	if new_w == old_w { return }

	_, _, row_h_old, _, _, _ := grid_metrics(c)

	// Row under the anchor: screen y → grid-content y, then walk the
	// monotonic grid_row_top mapping for the row index.
	anchor_grid_y := anchor.y - ui(f32(BREADCRUMB_H)) + c.grid_scroll_y
	row := 0
	for r := 0; r < 4096; r += 1 {
		if grid_row_top(c, r) > anchor_grid_y { row = max(0, r - 1); break }
	}
	row_top_old := grid_row_top(c, row)
	frac := (anchor_grid_y - row_top_old) / row_h_old // 0..1 within the row

	// Apply the zoom. Every row above the anchor grows by Δrow_h in grid
	// space, so the anchor row's own top moves too — re-locate it with
	// grid_row_top AFTER the width change and keep the cursor's fractional
	// offset within the row pinned at the anchor's screen y (04-07: the
	// plan's row_top_old + frac·Δrow_h form measured a 216 px row jump over a
	// 5-notch gesture — it dropped the r·Δrow_h shift of every row above —
	// so the anchor re-solves against the new row top instead).
	c.tile_w = new_w
	_, _, row_h_new, _, _, _ := grid_metrics(c)
	target_grid_y := grid_row_top(c, row) + frac * row_h_new
	c.grid_scroll_y = clamp_scroll_y(c, target_grid_y - (anchor.y - ui(f32(BREADCRUMB_H))))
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
	case .ESCAPE:
		c.view = .Home // 04-12: gallery → home (scrub's Esc→gallery cascade untouched)
	case .MINUS:
		zoom_step(c, -1)
	case .EQUAL:
		zoom_step(c, +1)
	case:
	}
}

handle_gallery_input :: proc(c: ^AppState) {
	// 04-11: ':' opens the palette; Space toggles vim; vim motions ride the
	// char queue when the mode is on. Unconsumed chars fall through and are
	// dropped (the gallery has no text input).
	for ch := rl.GetCharPressed(); ch > 0; ch = rl.GetCharPressed() {
		_ = vim_char(c, rune(ch))
	}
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
	sz := ui(18) // prompt text size — caret ty math reads the same var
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
		clay.TextStatic("Open photo folder", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(19))})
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
			clay.TextStatic("Open", {textColor = clay_color(COLOR_BACKGROUND), fontSize = u16(ui(18))})
		}
		if clay.UI(clay.ID("prompt_status"))({layout = {sizing = {clay.SizingFit(), clay.SizingFit()}}}) {
			status := c.prompt_error
			col := COLOR_ERROR
			if status == "" {
				status = "type a folder path, then press Open or Enter"
				col = COLOR_TEXT_DIM
			}
			clay.TextDynamic(status, {textColor = clay_color(col), fontSize = u16(ui(17))})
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