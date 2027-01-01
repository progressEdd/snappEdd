package app

// ---------------------------------------------------------------------------
// Home / start page + shared Places sidebar (04-12, UIF-16, decision 22).
//
// Launch lands here: left Places sidebar (persistent, file-explorer style —
// also used by the gallery in Task 3), right content = Recent Folders +
// Recent Files rows in an app-owned scroll container (home_scroll_y — the
// third overlay-scrollbar surface of decision 23; 04-13 wires the edge
// reveal). Clicking a recent folder or place calls open_folder (scan + view
// switch — decision 22: straight into the browse grid); clicking a recent
// file opens its parent folder and selects the entry.
// ---------------------------------------------------------------------------

import "core:fmt"
import "core:strings"
import rl "vendor:raylib"
import clay "local:vendor/clay"

SIDEBAR_W :: 220        // unscaled base — routes through ui() like every layout constant
HOME_HEADER_H :: 34
HOME_ROW_H :: 30

home_scroll_y: f32 = 0
sidebar_scroll_y: f32 = 0 // 04-13: app-owned Places sidebar scroll (decision 23 scrollbar surface)
home_sel: int = -1      // index into [recent folders…, recent files…]
home_row_count: int = 0 // flattened row count (folders + files), set by build_home

clamp_sidebar_scroll :: proc(y: f32) -> f32 {
	content_h := ui(24) + f32(len(places()))*ui(f32(HOME_ROW_H)) + ui(16)
	viewport_h := f32(rl.GetScreenHeight())
	return min(max(y, 0), max(0, content_h - viewport_h))
}

// Row lists are loaded ONCE per frame by build_home into these file-scope
// slices; every geometry/scroll proc below reads them (never re-reads the
// recents files per call).
home_folders: [dynamic]string
home_files: [dynamic]string

home_content_h :: proc() -> f32 {
	n := len(home_folders) + len(home_files)
	return ui(f32(HOME_ROW_H))*f32(n) + 2 * ui(f32(HOME_HEADER_H)) + ui(20)
}

home_viewport_h :: proc() -> f32 {
	h := f32(rl.GetScreenHeight()) - ui(20)
	if h < 1 { h = 1 }
	return h
}

clamp_home_scroll :: proc(y: f32) -> f32 {
	return min(max(y, 0), max(0, home_content_h() - home_viewport_h()))
}

// build_places_sidebar — shared by home and gallery (Task 3). Plain Clay rows,
// hit-tested by id (place_0, place_1, …) in the pointer passes.
build_places_sidebar :: proc(c: ^AppState) {
	_ = c // shared signature — the sidebar reads only the places cache
	if clay.UI(clay.ID("places_sidebar"))({
		layout = {
			sizing = {clay.SizingFixed(ui(f32(SIDEBAR_W))), clay.SizingGrow()},
			padding = {left = u16(ui(8)), right = u16(ui(8)), top = u16(ui(8)), bottom = u16(ui(8))},
			childGap = u16(ui(2)),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = clay_color(COLOR_BAR),
	}) {
		clay.TextStatic("Places", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(13)), wrapMode = .None})
		// 04-13: the rows move into a clip container with app-owned
		// sidebar_scroll_y (same pattern as grid_scroll_y / home_scroll_y); the
		// "Places" header stays outside the clip.
		if clay.UI(clay.ID_LOCAL("sidebar_scroll"))({
			layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}},
			clip = {horizontal = false, vertical = true, childOffset = {0, -sidebar_scroll_y}},
		}) {
			if clay.UI(clay.ID_LOCAL("sidebar_content"))({layout = {sizing = {clay.SizingGrow(), clay.SizingFit()}, layoutDirection = .TopToBottom, childGap = u16(ui(2))}}) {
				ps := places()
				for i := 0; i < len(ps); i += 1 {
					id := fmt.aprintf("place_%d", i)
					if clay.UI(clay.ID(id))({
						layout = {
							sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(HOME_ROW_H)))},
							padding = {left = u16(ui(8))},
							childAlignment = {x = .Left, y = .Center},
						},
						backgroundColor = clay_color(rl.Color{0, 0, 0, 0}), // transparent rows — the sidebar is a flat list; hover/overlay styling is 04-13's surface
					}) {
						clay.TextDynamic(ps[i].name, {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(14)), wrapMode = .None})
					}
				}
			}
		}
	}
}

build_home :: proc(c: ^AppState) {
	_ = c
	delete(home_folders)
	delete(home_files)
	home_folders = load_recents("recents_folders")
	home_files = load_recents("recents_files")
	home_row_count = len(home_folders) + len(home_files)
	home_scroll_y = clamp_home_scroll(home_scroll_y)
	sidebar_scroll_y = clamp_sidebar_scroll(sidebar_scroll_y) // 04-13: clamp once per frame
	if home_sel >= home_row_count { home_sel = home_row_count - 1 }

	if clay.UI(clay.ID("home_root"))({
		layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}, layoutDirection = .LeftToRight},
		backgroundColor = clay_color(COLOR_BACKGROUND),
	}) {
		build_places_sidebar(c)
		if clay.UI(clay.ID("home_main"))({
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingGrow()},
				padding = {left = u16(ui(10)), right = u16(ui(10)), top = u16(ui(10)), bottom = u16(ui(10))},
				layoutDirection = .TopToBottom,
			},
		}) {
			clay.TextDynamic("snappEdd", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(22)), wrapMode = .None})
			if clay.UI(clay.ID("home_scroll"))({
				layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}},
				clip = {horizontal = false, vertical = true, childOffset = {0, -home_scroll_y}},
			}) {
				if clay.UI(clay.ID_LOCAL("home_content"))({layout = {sizing = {clay.SizingGrow(), clay.SizingFit()}, childGap = u16(ui(2)), layoutDirection = .TopToBottom}}) {
					clay.TextStatic("Recent Folders", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(13)), wrapMode = .None})
					if len(home_folders) == 0 {
						clay.TextStatic("No recent folders yet", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(13)), wrapMode = .None})
					}
					for i := 0; i < len(home_folders); i += 1 {
						id := fmt.aprintf("recent_folder_%d", i)
						sel := i == home_sel
						// Precomputed row colors — no inline if-expressions in this build
						// (the established pattern from ui_gallery's zoom pill).
						row_bg := COLOR_TILE_BG
						row_fg := COLOR_TEXT
						if sel { row_bg = COLOR_ACCENT; row_fg = rl.Color{18, 18, 18, 255} }
						if clay.UI(clay.ID(id))({
							layout = {sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(HOME_ROW_H)))},
								padding = {left = u16(ui(8))}, childAlignment = {x = .Left, y = .Center}},
							backgroundColor = clay_color(row_bg),
						}) {
							clay.TextDynamic(scrub_basename(home_folders[i]), {
								textColor = clay_color(row_fg),
								fontSize = u16(ui(14)), wrapMode = .None,
							})
						}
					}
					clay.TextStatic("Recent Files", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(13)), wrapMode = .None})
					if len(home_files) == 0 {
						clay.TextStatic("No recent files yet", {textColor = clay_color(COLOR_TEXT_DIM), fontSize = u16(ui(13)), wrapMode = .None})
					}
					for i := 0; i < len(home_files); i += 1 {
						id := fmt.aprintf("recent_file_%d", i)
						sel := len(home_folders) + i == home_sel
						row_bg := COLOR_TILE_BG
						row_fg := COLOR_TEXT
						if sel { row_bg = COLOR_ACCENT; row_fg = rl.Color{18, 18, 18, 255} }
						if clay.UI(clay.ID(id))({
							layout = {sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(HOME_ROW_H)))},
								padding = {left = u16(ui(8))}, childAlignment = {x = .Left, y = .Center}},
							backgroundColor = clay_color(row_bg),
						}) {
							clay.TextDynamic(scrub_basename(home_files[i]), {
								textColor = clay_color(row_fg),
								fontSize = u16(ui(14)), wrapMode = .None,
							})
						}
					}
				}
			}
		}
	}
}

// home_open_selection — Enter / click on a flattened row.
home_open_selection :: proc(c: ^AppState, idx: int) {
	if idx < 0 || idx >= home_row_count { return }
	if idx < len(home_folders) {
		open_folder(c, home_folders[idx])
		return
	}
	path := home_files[idx - len(home_folders)]
	// Parent folder of the clip; strip the trailing "/name".
	slash := strings.last_index_byte(path, '/')
	if slash < 0 { return }
	parent := path[:slash]
	if open_folder(c, parent) == "" {
		// Select the entry by path match (stills never open — SNAP-01 — but a
		// recent file is always an MP4 by construction; selecting lands the
		// user on it in the grid).
		for i := 0; i < len(c.entries); i += 1 {
			if c.entries[i].path == path { select_index(c, i); return }
		}
	}
}

home_pointer_pass :: proc(c: ^AppState, commands: clay.ClayArray(clay.RenderCommand)) {
	if c.view != .Home { return }
	if rl.IsMouseButtonReleased(.LEFT) {
		mouse := rl.GetMousePosition()
		for i := i32(0); i < commands.length; i += 1 {
			if in_sb_zone(home_sb_panel(), mouse) { continue } // 04-13: a press that starts on the bar never hit-tests rows
			cmd := commands.internalArray[i]
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			if !point_in_box(mouse, box) { continue }
			id := cmd.id
			// Places sidebar rows.
			ps := places()
			for pi := 0; pi < len(ps); pi += 1 {
				if id == clay.ID(fmt.aprintf("place_%d", pi)).id {
					open_folder(c, ps[pi].path)
					return
				}
			}
			for fi := 0; fi < len(home_folders); fi += 1 {
				if id == clay.ID(fmt.aprintf("recent_folder_%d", fi)).id { home_open_selection(c, fi); return }
			}
			for fi := 0; fi < len(home_files); fi += 1 {
				if id == clay.ID(fmt.aprintf("recent_file_%d", fi)).id { home_open_selection(c, len(home_folders) + fi); return }
			}
		}
	}
	// Wheel scroll (app-owned, like the grid).
	mouse := rl.GetMousePosition()
	if mouse.x >= ui(f32(SIDEBAR_W)) {
		if wheel := rl.GetMouseWheelMove(); wheel != 0 {
			home_scroll_y = clamp_home_scroll(home_scroll_y - f32(wheel) * 3 * ui(f32(HOME_ROW_H)))
		}
	} else if wheel := rl.GetMouseWheelMove(); wheel != 0 {
		// 04-13: wheel-over-sidebar scrolls the Places list (mirrored branch).
		sidebar_scroll_y = clamp_sidebar_scroll(sidebar_scroll_y - f32(wheel) * 3 * ui(f32(HOME_ROW_H)))
	}
	// Hover syncs selection (same rule as the grid: never under a held button).
	if !rl.IsMouseButtonDown(.LEFT) {
		for i := i32(0); i < commands.length; i += 1 {
			cmd := commands.internalArray[i]
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			if !point_in_box(mouse, box) { continue }
			for fi := 0; fi < len(home_folders); fi += 1 {
				if cmd.id == clay.ID(fmt.aprintf("recent_folder_%d", fi)).id { home_sel = fi }
			}
			for fi := 0; fi < len(home_files); fi += 1 {
				if cmd.id == clay.ID(fmt.aprintf("recent_file_%d", fi)).id { home_sel = len(home_folders) + fi }
			}
		}
	}
}

handle_home_input :: proc(c: ^AppState) {
	if rl.IsKeyPressed(.UP) { home_sel = max(0, home_sel - 1) }
	if rl.IsKeyPressed(.DOWN) { home_sel = min(home_row_count - 1, home_sel + 1) }
	if rl.IsKeyPressed(.ENTER) { home_open_selection(c, home_sel) }
}