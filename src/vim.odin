// ---------------------------------------------------------------------------
package app

// ---------------------------------------------------------------------------
// Vim mode + command palette (04-11, UIF-10, CONTEXT decision 18).
//
// Space toggles an app-wide vim flag with a transient status-line message;
// vim mode layers gg/G + word-style jumps on top of the existing j/k/h/l
// (scrub's are always-on; the gallery's arrive with the mode). ':' opens a
// keyboard-only command palette — open-folder / save-frame / reset-zoom /
// quit — regardless of the mode (discoverability, same reasoning as decision
// 20's u/i placement). Everything suspends inside text fields: the scrub
// output-field block returns before this code (src/app.odin:290-304) and the
// prompt view never routes here.
// ---------------------------------------------------------------------------

import "core:fmt"
import "core:mem"
import "core:strings"
import rl "vendor:raylib"

// --- state (file-scope, package app — same pattern as scrub's globals) ---

vim_mode:       bool    = false
vim_pending_g:  bool    = false // first 'g' arms; second fires gg (decision: no timer)
vim_msg:        string  = ""    // transient status-line message
vim_msg_timer:  f32     = 0     // seconds remaining; > 0 → status lines show vim_msg
palette_open:   bool    = false
palette_query:  string  = ""
palette_sel:    int     = 0
// Fixed backing array + slice view: this Odin rejects assigning a slice to a
// [4]int variable (plan 04-11 note), so the re-slice target is the []int
// alias and the [4]int backing never grows.
palette_filtered_idx: [4]int = {0, 1, 2, 3} // indices into palette_cmds
palette_filtered:     []int  = palette_filtered_idx[:]

palette_cmds: [4]string = {"open-folder", "save-frame", "reset-zoom", "quit"}

// --- toggle + per-frame tick ---

vim_toggle :: proc(c: ^AppState) {
	vim_mode = !vim_mode
	vim_pending_g = false
	// (No inline if-expression in this Odin — precomputed via statement,
	// same adaptation as 04-10's pill colors; values are the plan's.)
	if vim_mode { vim_msg = "vim mode enabled" } else { vim_msg = "vim mode disabled" }
	vim_msg_timer = 2.0
}

// vim_tick runs once per frame from handle_input (every view) — decays the
// transient message timer.
vim_tick :: proc() {
	if vim_msg_timer > 0 { vim_msg_timer = max(0, vim_msg_timer - rl.GetFrameTime()) }
}

// --- word-jump helpers (gallery only — decision 1) ---

vim_leading_word :: proc(path: string) -> string {
	name := scrub_basename(path)
	is_word :: proc(ch: u8) -> bool {
		return (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_'
	}
	i := 0
	for i < len(name) && !is_word(name[i]) { i += 1 }
	j := i
	for j < len(name) && is_word(name[j]) { j += 1 }
	return name[i:j]
}

vim_word_jump :: proc(c: ^AppState, ch: rune) {
	if len(c.entries) == 0 || c.selected_index < 0 { return }
	cur := vim_leading_word(c.entries[c.selected_index].path)
	switch ch {
	case 'w':
		for i := c.selected_index + 1; i < len(c.entries); i += 1 {
			if vim_leading_word(c.entries[i].path) != cur { select_index(c, i); return }
		}
		select_index(c, c.selected_index + 1) // homogeneous folder: ±1 (clamped)
	case 'b':
		for i := c.selected_index - 1; i >= 0; i -= 1 {
			if vim_leading_word(c.entries[i].path) != cur { select_index(c, i); return }
		}
		select_index(c, c.selected_index - 1)
	case 'e':
		last := c.selected_index
		for i := c.selected_index + 1; i < len(c.entries); i += 1 {
			if vim_leading_word(c.entries[i].path) != cur { break }
			last = i
		}
		select_index(c, last)
	case:
	}
}

// --- goto helpers ---

vim_goto_first :: proc(c: ^AppState) {
	if c.view == .Gallery { select_index(c, 0) }
	if c.view == .Scrub && len(scrub.uniques) > 0 { scrub_set_current(0) }
}

vim_goto_last :: proc(c: ^AppState) {
	if c.view == .Gallery && len(c.entries) > 0 { select_index(c, len(c.entries) - 1) }
	if c.view == .Scrub && len(scrub.uniques) > 0 { scrub_set_current(len(scrub.uniques) - 1) }
}

// --- palette: filter ---------------------------------------------------------
// (Moved up from Task 3: vim_char below calls palette_refilter, so Task 1's
// "compiles clean" verify requires it here. Body is verbatim from the plan.)

palette_refilter :: proc() {
	q := strings.to_lower(palette_query)
	n := 0
	// Restore the full backing length before writing: a previous refilter
	// truncated the slice to [:n], and writing at index ≥ len would panic
	// (the plan's verbatim body does exactly that — e.g. "reset" → "" —
	// so the backing array is re-attached at the top of every call).
	palette_filtered = palette_filtered_idx[:]
	for i := 0; i < len(palette_cmds); i += 1 {
		name := strings.to_lower(palette_cmds[i])
		if q == "" || strings.contains(name, q) {
			palette_filtered[n] = i
			n += 1
		}
	}
	palette_filtered = palette_filtered[:n]
	palette_sel = min(palette_sel, max(0, n - 1))
}

// --- char router -------------------------------------------------------------
// Returns true when the char was consumed. Both view char-drains call this
// FIRST, then fall through to their existing handling — so scrub's j/k/h/l
// (IsKeyPressed, always-on) and its , . m n s map are untouched, and the
// gallery's GetKeyPressed drain never double-fires (j/k/h/l are not in
// gallery_key_action).

vim_char :: proc(c: ^AppState, ch: rune) -> bool {
	if ch == ':' {
		palette_open = true
		palette_query = ""
		palette_sel = 0
		palette_refilter()
		vim_pending_g = false
		return true
	}
	if ch == ' ' {
		vim_toggle(c)
		return true
	}
	if !vim_mode { vim_pending_g = false; return false }
	switch ch {
	case 'g':
		if vim_pending_g {
			vim_pending_g = false
			vim_goto_first(c)
			return true
		}
		vim_pending_g = true
		return true
	case 'G':
		vim_pending_g = false
		vim_goto_last(c)
		return true
	case 'w', 'b', 'e':
		vim_pending_g = false
		if c.view == .Gallery { vim_word_jump(c, ch) }
		return c.view == .Gallery // scrub: unclaimed (decision 1)
	case 'j', 'k', 'h', 'l':
		vim_pending_g = false
		if c.view != .Gallery { return false } // scrub: IsKeyPressed owns these
		switch ch {
		case 'j': gallery_key_action(c, .DOWN)
		case 'k': gallery_key_action(c, .UP)
		case 'h': gallery_key_action(c, .LEFT)
		case 'l': gallery_key_action(c, .RIGHT)
		}
		return true
	}
	vim_pending_g = false
	return false
}
// --- palette: keyboard input (the ONLY input while palette_open) ------------
// (Moved up from Task 3: handle_input in src/app.odin routes to palette_input
// as soon as the palette opens, so Task 2's "compiles clean" verify requires
// it here. Bodies are verbatim from the plan.)

palette_input :: proc(c: ^AppState) {
	for ch := rl.GetCharPressed(); ch > 0; ch = rl.GetCharPressed() {
		if ch >= 32 && ch < 127 {
			palette_query = fmt.aprintf("%s%c", palette_query, rune(ch))
			palette_refilter()
		}
	}
	if rl.IsKeyPressed(.BACKSPACE) && len(palette_query) > 0 {
		palette_query = palette_query[:len(palette_query) - 1] // ASCII-only queries
		palette_refilter()
	}
	if rl.IsKeyPressed(.UP) && len(palette_filtered) > 0 {
		palette_sel = (palette_sel + len(palette_filtered) - 1) % len(palette_filtered)
	}
	if rl.IsKeyPressed(.DOWN) && len(palette_filtered) > 0 {
		palette_sel = (palette_sel + 1) % len(palette_filtered)
	}
	if rl.IsKeyPressed(.ESCAPE) {
		palette_open = false
		return
	}
	if rl.IsKeyPressed(.ENTER) && len(palette_filtered) > 0 && palette_sel < len(palette_filtered) {
		palette_run(c, palette_cmds[palette_filtered[palette_sel]])
	}
}

palette_run :: proc(c: ^AppState, cmd: string) {
	palette_open = false
	switch cmd {
	case "open-folder":
		c.view = .FolderPrompt
		if c.folder != "" { c.prompt_path = c.folder }
	case "save-frame":
		if c.view == .Scrub {
			scrub_save_current(c)
		} else {
			vim_msg = "save-frame — no clip open" // status-line feedback, same channel as the toggle message
			vim_msg_timer = 2.0
		}
	case "reset-zoom":
		if c.view == .Gallery {
			c.tile_w = ui(f32(ZOOM_DEFAULT))
			c.grid_scroll_y = clamp_scroll_y(c, c.grid_scroll_y)
		} else {
			unwind_scrub_zoom()
		}
	case "quit":
		c.quit = true
	case:
	}
}

// --- palette: draw (raylib primitives, after draw_clay_commands) ------------

draw_palette :: proc(c: ^AppState) {
	sw := f32(rl.GetScreenWidth())
	sh := f32(rl.GetScreenHeight())
	// scrim
	rl.DrawRectangleRec(rl.Rectangle{0, 0, sw, sh}, rl.Color{10, 10, 10, 210})
	// box geometry
	row_h := ui(30)
	header_h := ui(44)
	pad := ui(12)
	n := len(palette_filtered)
	box_h := header_h + f32(n)*row_h + pad*2
	box_w := min(520.0, sw - ui(40))
	bx := (sw - box_w)/2
	by := (sh - box_h)/2
	rl.DrawRectangleRec(rl.Rectangle{bx, by, box_w, box_h}, COLOR_BAR)
	rl.DrawRectangleLinesEx(rl.Rectangle{bx, by, box_w, box_h}, 2, COLOR_ACCENT)
	// header: ":" + query
	header := fmt.aprintf(":%s", palette_query)
	hc, _ := strings.clone_to_cstring(header)
	defer mem.free(rawptr(hc))
	sz := ui(16)
	rl.DrawTextEx(app_font, hc, rl.Vector2{bx + pad, by + pad}, sz, 1, COLOR_TEXT)
	// rows
	for i := 0; i < n; i += 1 {
		ry := by + header_h + f32(i)*row_h
		sel := i == palette_sel
		if sel {
			rl.DrawRectangleRec(rl.Rectangle{bx + ui(4), ry, box_w - ui(8), row_h}, COLOR_ACCENT)
		}
		rc, _ := strings.clone_to_cstring(palette_cmds[palette_filtered[i]])
		// (No inline if-expression in this Odin — precomputed local carrying
		// the plan's exact values, same adaptation as 04-10.)
		txt_col := COLOR_TEXT
		if sel { txt_col = rl.Color{18, 18, 18, 255} }
		rl.DrawTextEx(app_font, rc, rl.Vector2{bx + pad + ui(6), ry + (row_h - sz)/2}, sz, 1, txt_col)
		mem.free(rawptr(rc))
	}
	// hint line
	hint_c, _ := strings.clone_to_cstring("up/down select · enter run · esc close")
	rl.DrawTextEx(app_font, hint_c, rl.Vector2{bx + pad, by + box_h - pad - ui(14)}, ui(12), 1, COLOR_TEXT_DIM)
	mem.free(rawptr(hint_c))
}
