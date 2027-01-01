package app

// ---------------------------------------------------------------------------
// Pi-style overlay scrollbars (04-13, UIF-11, CONTEXT decision 23).
//
// Every vertical scroller — gallery grid, Places sidebar, home recent list —
// gets the same floating bar: hidden until the cursor reaches the panel's
// right edge or something scrolls (1 s activity reveal, pi's
// scrollbarHideDelayMs), transparent track + thumb that widen on hover/drag,
// click-to-jump (track press centers the thumb) and click-and-drag. No
// layout width is reserved: quads drawn after draw_clay_commands, alpha over
// content. Geometry formulas are pi's verbatim (layout.ts:287-306):
//   thumbH = clamp(trackH²/contentH, SB_MIN_THUMB, trackH)
//   thumbY = trackY + scroll/maxScroll * (trackH − thumbH)
// ---------------------------------------------------------------------------

import rl "vendor:raylib"

SB_ZONE :: 16.0       // hover zone: rightmost px of the panel, full height (hit-testable while hidden)
SB_TRACK_W :: 8.0     // thumb width when hover/drag ("active")
SB_TRACK_IDLE :: 4.0  // thumb width idle (pi's ┃ vs █, in pixels)
SB_EDGE :: 4.0        // track inset from the panel's right edge
SB_PAD :: 4.0         // track vertical inset
SB_MIN_THUMB :: 24.0  // pi's "min 2 rows", in pixels
SB_ACTIVITY_S :: 1.0  // activity-reveal duration (pi: 1000 ms)

ScrollBarState :: struct {
	dragging: bool,
	grab_offset: f32,   // pointer Y − thumb Y at drag start
	activity: f32,      // seconds of reveal remaining
	hover: bool,
	visible: bool,      // computed by tick, read by draw
	thumb_w: f32,
	track_rect: rl.Rectangle, // computed by tick, read by draw (plan code
	                         // requires it; the struct listing omitted it)
	thumb_rect: rl.Rectangle,
	prev_scroll: f32,
}

grid_sb: ScrollBarState
sidebar_sb: ScrollBarState
home_sb: ScrollBarState

// --- panel rects (shared by tick, draw, and the pointer-pass guards) ---

grid_sb_panel :: proc(c: ^AppState) -> rl.Rectangle {
	x := ui(f32(SIDEBAR_W))
	y := ui(f32(BREADCRUMB_H))
	return rl.Rectangle{x, y, f32(rl.GetScreenWidth()) - x,
		f32(rl.GetScreenHeight()) - y - ui(f32(BOTTOM_BAR_H))}
}

sidebar_sb_panel :: proc() -> rl.Rectangle {
	return rl.Rectangle{0, 0, ui(f32(SIDEBAR_W)), f32(rl.GetScreenHeight())}
}

home_sb_panel :: proc() -> rl.Rectangle {
	x := ui(f32(SIDEBAR_W))
	return rl.Rectangle{x, 0, f32(rl.GetScreenWidth()) - x, f32(rl.GetScreenHeight())}
}

in_sb_zone :: proc(panel: rl.Rectangle, mouse: rl.Vector2) -> bool {
	zone := rl.Rectangle{panel.x + panel.width - SB_ZONE, panel.y, SB_ZONE, panel.height}
	return point_in_box(mouse, zone)
}

// --- tick: hover / press / drag / activity / geometry (runs BEFORE the
// pointer passes so their guards see fresh drag state on the press frame) ---

scrollbar_tick :: proc(st: ^ScrollBarState, panel: rl.Rectangle, scroll: ^f32,
                      content_h: f32, viewport_h: f32, dt: f32) {
	mouse := rl.GetMousePosition()
	overflow := content_h > viewport_h + 1.0
	track := rl.Rectangle{panel.x + panel.width - SB_EDGE - SB_TRACK_W,
		panel.y + SB_PAD, SB_TRACK_W, max(1.0, panel.height - 2*SB_PAD)}
	st.track_rect = track
	max_scroll := max(0.0, content_h - viewport_h)
	thumb_h := min(max(track.height*track.height / max(content_h, 1.0),
		SB_MIN_THUMB), track.height)
	thumb_y := track.y
	if max_scroll > 0 {
		thumb_y = track.y + scroll^/max_scroll * (track.height - thumb_h)
	}
	st.thumb_rect = rl.Rectangle{track.x + (SB_TRACK_W - st.thumb_w)/2, thumb_y, st.thumb_w, thumb_h}

	// Activity-reveal: any scroll change (wheel, drag, keynav — whatever moved
	// it) restarts the 1 s timer. No call-site hooks needed.
	if scroll^ != st.prev_scroll { st.activity = SB_ACTIVITY_S }
	st.prev_scroll = scroll^
	st.activity = max(0.0, st.activity - dt)

	st.hover = overflow && in_sb_zone(panel, mouse)

	// Press: thumb → preserve grab offset; track → jump-and-center (pi).
	if rl.IsMouseButtonPressed(.LEFT) && st.hover {
		if point_in_box(mouse, rl.Rectangle{st.thumb_rect.x, st.thumb_rect.y, st.thumb_rect.width, st.thumb_rect.height}) {
			st.grab_offset = mouse.y - st.thumb_rect.y
		} else {
			if max_scroll > 0 {
				scroll^ = min(max((mouse.y - track.y - thumb_h/2) / max(1.0, track.height - thumb_h) * max_scroll, 0.0), max_scroll)
			}
			st.grab_offset = thumb_h/2
		}
		st.dragging = true
	}
	if st.dragging {
		if rl.IsMouseButtonDown(.LEFT) {
			if max_scroll > 0 {
				scroll^ = min(max((mouse.y - track.y - st.grab_offset) / max(1.0, track.height - thumb_h) * max_scroll, 0.0), max_scroll)
			}
		} else {
			st.dragging = false
		}
	}

	// Width lerp: 4 px idle → 8 px hover/drag (~12/s ≈ pi's 100 ms).
	// (Statement form — inline if-expressions do not compile in this build,
	// the 04-12-established pattern.)
	target_w: f32 = SB_TRACK_IDLE
	if st.hover || st.dragging { target_w = SB_TRACK_W }
	st.thumb_w += (target_w - st.thumb_w) * min(1.0, dt * 12.0)

	st.visible = overflow && (st.activity > 0 || st.hover || st.dragging)
}

// --- draw: transparent track + thumb (runs after draw_clay_commands) ---

scrollbar_draw :: proc(st: ^ScrollBarState) {
	if !st.visible { return }
	rl.DrawRectangleRec(st.track_rect, rl.Color{255, 255, 255, 14})
	thumb_col := rl.Color{255, 255, 255, 80}
	if st.hover || st.dragging { thumb_col = rl.Color{255, 255, 255, 150} }
	rl.DrawRectangleRec(st.thumb_rect, thumb_col)
}

// --- the two passes ----------------------------------------------------------

update_overlay_scrollbars :: proc(c: ^AppState) {
	dt := rl.GetFrameTime()
	pl_rows := f32(len(places()))
	sidebar_content_h := ui(24) + pl_rows*ui(f32(HOME_ROW_H)) + ui(16)
	switch c.view {
	case .Gallery:
		_, _, _, _, content_h, viewport_h := grid_metrics(c)
		scrollbar_tick(&grid_sb, grid_sb_panel(c), &c.grid_scroll_y, content_h, viewport_h, dt)
		scrollbar_tick(&sidebar_sb, sidebar_sb_panel(), &sidebar_scroll_y, sidebar_content_h, f32(rl.GetScreenHeight()), dt)
	case .Home:
		scrollbar_tick(&home_sb, home_sb_panel(), &home_scroll_y, home_content_h(), home_viewport_h(), dt)
		scrollbar_tick(&sidebar_sb, sidebar_sb_panel(), &sidebar_scroll_y, sidebar_content_h, f32(rl.GetScreenHeight()), dt)
	case .Scrub, .FolderPrompt: // no vertical scrollers (decision 23)
	}
}

draw_overlay_scrollbars :: proc() {
	scrollbar_draw(&grid_sb)
	scrollbar_draw(&sidebar_sb)
	scrollbar_draw(&home_sb)
}