package app

// ---------------------------------------------------------------------------
// Recents + Places persistence (04-12, UIF-16, CONTEXT decision 22).
//
// Two one-path-per-line files beside the existing prefs file:
//   ~/.config/snappEdd/recents_folders — folders opened via open_folder
//   ~/.config/snappEdd/recents_files   — clips opened via consume_open_request
// Newest first, deduped, capped at RECENTS_CAP (Gwenview's HistoryModel
// maxCount, lib/historymodel.h:38-56). Stateless read-modify-write per push:
// ≤20 lines, no cache, no concurrency concerns. Failures are silent — a
// read-only config must not kill the app (same contract as save_prefs_last_folder).
// ---------------------------------------------------------------------------

import "core:os"
import "core:strings"
import "core:fmt"

RECENTS_CAP :: 20

recents_cfg_dir :: proc() -> string {
	p := prefs_path() // src/app.odin:234 — $HOME/.config/snappEdd/prefs
	if p == "" { return "" }
	return p[:len(p) - len("/prefs")]
}

recents_path :: proc(kind: string) -> string {
	dir := recents_cfg_dir()
	if dir == "" { return "" }
	p, _ := os.join_path([]string{dir, kind}, context.allocator)
	return p
}

// load_recents returns the stored paths (newest first; "" list when absent).
load_recents :: proc(kind: string) -> [dynamic]string {
	out: [dynamic]string
	p := recents_path(kind)
	if p == "" { return out }
	f, err := os.open(p)
	if err != nil { return out }
	defer os.close(f)
	buf := make([]u8, 64*1024) // 20 paths; 64 KiB is generous
	defer delete(buf)
	n, _ := os.read(f, buf)
	if n > 0 {
		s := string(buf[:n])
		start := 0
		for i := 0; i <= len(s); i += 1 {
			if i == len(s) || s[i] == '\n' {
				line := strings.trim_space(s[start:i])
				if line != "" { append(&out, line) }
				start = i + 1
			}
		}
	}
	return out
}

// push_recent prepends entry (deduped), caps at RECENTS_CAP, writes the file.
push_recent :: proc(kind: string, entry: string) {
	if entry == "" { return }
	p := recents_path(kind)
	if p == "" { return }
	os.make_directory_all(recents_cfg_dir())
	existing := load_recents(kind)
	out: [dynamic]string
	append(&out, entry)
	for e in existing {
		if e != entry && len(out) < RECENTS_CAP { append(&out, e) }
	}
	// Rewrite (Trunc) — one write per open, file stays tiny.
	f, err := os.open(p, {.Write, .Create, .Trunc})
	if err != nil { return }
	defer os.close(f)
	for e in out {
		os.write_string(f, e)
		os.write_string(f, "\n")
	}
}

push_recent_folder :: proc(dir: string) { push_recent("recents_folders", dir) }
push_recent_file :: proc(path: string) { push_recent("recents_files", path) }

// --- Places -----------------------------------------------------------------

Place :: struct { name, path: string }

places_cache: [dynamic]Place

// user_dirs_value returns the path XDG user-dirs.dirs defines for `name`
// (e.g. "PICTURES" → XDG_PICTURES_DIR="$HOME/Pictures"), with $HOME expanded;
// "" when the file or the entry is absent. Manual line scan — the file is a
// handful of KEY="value" lines; no split dependency needed.
user_dirs_value :: proc(name: string, home: string) -> string {
	p, _ := os.join_path([]string{home, ".config", "user-dirs.dirs"}, context.allocator)
	defer delete(p)
	f, err := os.open(p)
	if err != nil { return "" }
	defer os.close(f)
	buf := make([]u8, 16*1024)
	defer delete(buf)
	n, _ := os.read(f, buf)
	if n <= 0 { return "" }
	s := string(buf[:n])
	key := fmt.aprintf("XDG_%s_DIR", name)
	start := 0
	for i := 0; i <= len(s); i += 1 {
		if i == len(s) || s[i] == '\n' {
			line := strings.trim_space(s[start:i])
			start = i + 1
			if len(line) < len(key)+2 || line[:len(key)] != key || line[len(key)] != '=' { continue }
			// The '=' separator is consumed here — rest is the quoted value.
			rest := strings.trim_space(line[len(key) + 1:])
			if len(rest) < 2 || rest[0] != '"' || rest[len(rest) - 1] != '"' { continue }
			val := rest[1:len(rest) - 1]
			if len(val) > 5 && val[:5] == "$HOME" {
				// Dynamic-string concat isn't allowed in this Odin build — fmt splice.
				val = fmt.aprintf("%s%s", home, val[5:])
			} else {
				// Clone: `val` views `buf`, which dies at return — the caller owns the result.
				val = strings.clone(val, context.allocator)
			}
			return val
		}
	}
	return ""
}

dir_exists :: proc(path: string) -> bool {
	f, err := os.open(path)
	if err != nil { return false }
	os.close(f)
	return true
}

// places_load returns the places list: Home first, then the well-known set
// (user-dirs.dirs location when defined, else $HOME/<NAME>), skipping any
// directory that does not exist (Gwenview seeding rule, kfileplacesmodel.cpp:256-295).
places_load :: proc() -> [dynamic]Place {
	out: [dynamic]Place
	home, err := os.user_home_dir(context.allocator)
	if err != nil { return out }
	// `home` is stored verbatim in the cache (Place.path) — deliberately NOT
	// deleted here; the cache lives for the app's lifetime.
	append(&out, Place{name = "Home", path = home})
	names := []string{"Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos", "Templates", "Public"}
	for nm in names {
		up, _ := strings.to_upper(nm) // #optional_allocator_error: err ignored
		p := user_dirs_value(up, home)
		delete(up)
		if p == "" { p, _ = os.join_path([]string{home, nm}, context.allocator) }
		if dir_exists(p) {
			append(&out, Place{name = nm, path = p}) // p owned by the cache — not deleted
		} else {
			delete(p)
		}
	}
	return out
}

// places returns the cached places list (loaded once on first call).
places :: proc() -> []Place {
	if len(places_cache) == 0 { places_cache = places_load() }
	return places_cache[:]
}