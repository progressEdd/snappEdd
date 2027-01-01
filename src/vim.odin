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