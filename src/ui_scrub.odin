package app

// Scrub view (01-05 Task 2): the Clay element tree for an opened MP4 —
// top bar (clip filename | output-folder field | Save), letterboxed preview,
// a filmstrip of DEDUPLICATED unique frames with level badges (SNAP-14/15),
// and the status line that carries every save result or error ("save
// feedback = status line", no dialogs). The save flow itself lands in
// Task 3 behind the scrub_save_current seam.
//
// Same division of labour as the gallery: Clay owns geometry, this file owns
// pixels. Custom elements carry a ScrubPayload (magic-tagged so app.odin's
// draw dispatch can tell scrub commands from gallery ones) through the
// render-command stream. Scroll is app-owned (strip_scroll_x rides in
// through clip.childOffset) — the same proven pattern as grid_scroll_y.

import "core:c"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import rl "vendor:raylib"
import clay "local:vendor/clay"

// ---------------------------------------------------------------------------
// Layout constants
// ---------------------------------------------------------------------------

SCRUB_PREVIEW_W :: 720   // preview strip decode width (01-02 cache)
TOP_BAR_H       :: 44
STRIP_H         :: 110   // filmstrip band ~110 px (plan)
STATUS_H        :: 30
STRIP_TILE_W    :: 96    // ~96 px thumbnail (plan)
STRIP_TILE_H    :: 64    // 3:2 thumb
STRIP_GAP       :: 8
DOT_ROW_H       :: 12
OUT_FIELD_W     :: 340
OUT_FIELD_H     :: 26

// ---------------------------------------------------------------------------
// Scrub payloads (custom elements → draw/pointer passes)
// ---------------------------------------------------------------------------

// Magic tag in the payload's first field — app.odin's draw dispatch reads it
// to route scrub custom commands here (gallery payloads start with an
// OverlayKind enum, values 0..4, which can never collide).
SCRUB_PAYLOAD_MAGIC :: 0x53435542 // "SCUB"

ScrubPayload :: struct {
	magic:       i32,
	slot:        int, // -1 = preview_area, -2 = output field, ≥0 = unique slot
	frame_index: int, // clip frame index behind the slot (-1 for non-tiles)
	badged:      bool,
}

// Stable-address payloads for the fixed custom elements.
scrub_preview_payload : ScrubPayload = {magic = SCRUB_PAYLOAD_MAGIC, slot = -1, frame_index = -1}
scrub_outbox_payload  : ScrubPayload = {magic = SCRUB_PAYLOAD_MAGIC, slot = -2, frame_index = -1}

// Tile payloads for the current frame — rebuilt (fixed size) before element
// emission so the rawptrs handed to Clay stay valid through draw + pointer.
strip_payloads: [dynamic]ScrubPayload

// ---------------------------------------------------------------------------
// Scrub session state (owned here; app.odin's input map mutates it)
// ---------------------------------------------------------------------------

ScrubSession :: struct {
	clip_path:   string,
	initialized: bool,
	strip:       []Frame, // preview strip — borrowed from the PreviewCache
	uniques:     []int,       // unique frame indices into strip
	badges:      map[int]bool, // clip frame index → badged (level frames)
	tilts:       map[int]f32, // clip frame index → horizon tilt (degrees)
	textures:    map[int]rl.Texture2D, // unique slot → uploaded thumb
	current_unique: int,      // index into uniques
	strip_scroll_x: f32,      // app-owned filmstrip scroll (px from content left)
	output_field:  string,   // output-folder override text (pre-filled, typed verbatim)
	output_focus:  bool,     // output field takes typed characters while focused
	status_error:  string,   // last error (replaces the status line)
	saved_name:    string,   // last saved basename ("· saved <name>" suffix)
	zoom:        f32,       // 1.0 = fit-to-preview; > 1.0 while zoomed in
	pan:         rl.Vector2, // pan offset in screen px (zoomed state)
	fullres:     rl.Texture2D, // lazy full-res texture for the current frame (id 0 = none)
	fullres_idx: int,      // clip frame index fullres belongs to (-1 = none)
	pinch_prev_dist: f32,  // two-finger pinch: previous inter-point distance (0 = no gesture)
}

scrub: ScrubSession

// ---------------------------------------------------------------------------
// Clip open / analysis (once per clip, cached alongside the strip)
// ---------------------------------------------------------------------------

folder_of :: proc(path: string) -> string {
	i := strings.last_index(path, "/")
	if i < 0 { return "." }
	if i == 0 { return "/" }
	return path[:i]
}

base_of :: proc(path: string) -> string {
	i := strings.last_index(path, "/")
	base := path[i+1:]
	if j := strings.last_index(base, "."); j >= 0 { return base[:j] }
	return base
}

// unload_scrub_textures — drop every cached filmstrip texture and nil the
// map (the teardown ensure_scrub_clip performs on clip change). set_transform
// performs it on a transform edit so strip_texture rebuilds transformed.
unload_scrub_textures :: proc() {
	if scrub.textures != nil {
		for _, t in scrub.textures { rl.UnloadTexture(t) }
		scrub.textures = nil
	}
}

// ---------------------------------------------------------------------------
// Zoom / pan helpers (03-06 Task 1, VFX-06 decision 13) — in-place zoom
// inside the scrub view. zoom 1.0 = fit-to-preview; > 1.0 while zoomed in,
// pan carries the drag offset in screen px. Every zoom mutation converges on
// scrub_set_zoom, which clamps to ≥ 1.0 and snaps back to fit (pan zeroed)
// when zoomed out past 1.0.
// ---------------------------------------------------------------------------

scrub_set_zoom :: proc(z: f32) {
	if z <= 1.0 {
		// Zoom-out past fit snaps back to fit: zoom unwinds, pan resets, and
		// the lazy full-res slot is freed (03-06 Task 2 — zoom exit).
		if scrub.zoom > 1.0 {
			scrub.zoom = 1.0
			scrub.pan = rl.Vector2{0, 0}
			unload_fullres()
		}
		return
	}
	scrub.zoom = z
}

// clamp_scrub_pan — clamp pan so the drawn frame's edges cannot be dragged
// past the preview-area center (03-06 Task 1): per axis |pan| ≤ half the
// drawn size, drawn size = fit size × zoom (fit taken from the current
// strip texture's aspect — the filmstrip and the preview never disagree on
// orientation).
clamp_scrub_pan :: proc(box: rl.Rectangle) {
	if scrub.zoom <= 1.0 {
		scrub.pan = rl.Vector2{0, 0}
		return
	}
	t := strip_texture(scrub.current_unique)
	if t == nil { return }
	tex := t.?
	sc := min(box.width/f32(tex.width), box.height/f32(tex.height))
	clamp_pan_scrub(f32(tex.width)*sc*scrub.zoom, f32(tex.height)*sc*scrub.zoom)
}

// clamp_pan_scrub — the pan clamp itself (drawn dest size in screen px).
clamp_pan_scrub :: proc(dw, dh: f32) {
	scrub.pan.x = min(max(scrub.pan.x, -dw/2), dw/2)
	scrub.pan.y = min(max(scrub.pan.y, -dh/2), dh/2)
}

// ---------------------------------------------------------------------------
// Lazy full-res zoom texture (03-06 Task 2; research set E shape B) — ONE
// full-res slot (~31.2 MiB) served lazily: decode the current clip frame at
// native resolution on zoom-in, unload on clip change / zoom exit / transform
// change. Interactive frame stepping stays on the 720 px strip; the decode
// is from-clip-start with no seeking ("< 1 s" per decode_frame_full's
// in-repo comment), which the lazy zoom path tolerates — it loads on zoom-in,
// not per frame step.
// ---------------------------------------------------------------------------

// unload_fullres — free the full-res slot (id 0 = empty) and reset its
// frame-index key. Idempotent; called on clip change, zoom exit, and
// transform change (the same invalidation scrub.textures gets, 03-04).
unload_fullres :: proc() {
	if scrub.fullres.id != 0 { rl.UnloadTexture(scrub.fullres) }
	scrub.fullres = rl.Texture2D{}
	scrub.fullres_idx = -1
}

// ensure_fullres — decode the current clip frame at native resolution
// (decode_frame_full, src/decode.odin:128), apply the clip transform
// (transform_frame_rgb, 03-04), upload once. Returns the cached texture when
// fullres_idx already matches the frame index; a stale slot is unloaded
// before the new upload so repeated zoom/step cycles never grow the
// texture-ID stream.
ensure_fullres :: proc(c: ^AppState) -> Maybe(rl.Texture2D) {
	if len(scrub.uniques) == 0 { return nil }
	idx := scrub.uniques[scrub.current_unique]
	if scrub.fullres.id != 0 && scrub.fullres_idx == idx { return scrub.fullres }
	frame, derr := decode_frame_full(scrub.clip_path, cast(i32) idx)
	if derr != "" { return nil } // lazy path degrades to the 720 px strip
	defer delete(frame.rgb)
	// RGB24 → RGBA32 (identity box pass — the same conversion strip_texture
	// uses; upload_rgba_texture wants raylib's format).
	rgba, tw, th := scale_box(frame.rgb, frame.width, frame.height, 3, frame.width)
	// Clip transform (03-04/03-05): same fixed order as filmstrip + save, so
	// the zoomed preview never disagrees with the strip or the saved JPEG.
	if t := transform_for(scrub.clip_path); t.rotate90 != 0 || t.mirror || t.flip {
		tout, tow, toh := transform_frame_rgb(rgba, int(tw), int(th), t)
		delete(rgba)
		rgba, tw, th = tout, i32(tow), i32(toh)
	}
	defer delete(rgba)
	// Stale slot: unload before the new upload (no texture-ID growth).
	unload_fullres()
	tex := upload_rgba_texture(rgba, tw, th)
	if tex.id == 0 { return nil }
	scrub.fullres = tex
	scrub.fullres_idx = idx
	return tex
}

// ---------------------------------------------------------------------------
// Transform helpers (03-05 Task 1) — the scrub keymap and the transform bar
// converge here. Each reads transform_for(scrub.clip_path), applies the step,
// persists via set_transform (writes ~/.local/state/snappEdd/transforms.tsv,
// which also unloads scrub.textures), then invalidates the strip textures so
// the filmstrip re-renders immediately from the transformed pixels.
// ---------------------------------------------------------------------------

// transform_rotate — step the clip's clockwise quarter turns by dir (+1 CW,
// -1 CCW), mod 4, and persist.
transform_rotate :: proc(c: ^AppState, dir: int) {
	t := transform_for(scrub.clip_path)
	t.rotate90 = ((t.rotate90 + dir) % 4 + 4) % 4
	set_transform(scrub.clip_path, t)
	unload_scrub_textures() // strip rebuilds transformed (set_transform also does this)
	unload_fullres()        // zoomed preview invalidates with the strip (03-06 Task 2)
}

// toggle_mirror — flip the clip's horizontal-mirror flag and persist.
toggle_mirror :: proc(c: ^AppState) {
	t := transform_for(scrub.clip_path)
	t.mirror = !t.mirror
	set_transform(scrub.clip_path, t)
	unload_scrub_textures()
	unload_fullres()
}

// toggle_flip — flip the clip's vertical-flip flag and persist.
toggle_flip :: proc(c: ^AppState) {
	t := transform_for(scrub.clip_path)
	t.flip = !t.flip
	set_transform(scrub.clip_path, t)
	unload_scrub_textures()
	unload_fullres()
}

// ensure_scrub_clip (re)initializes the session when the open clip changed:
// preview_for(clip, 720) via the app cache, then unique_frame_indices +
// level_badges computed ONCE per clip. The strip is cache-owned — it stays
// valid while the scrub view holds the clip (only preview_for evicts, and
// nothing else requests strips while scrubbing).
ensure_scrub_clip :: proc(c: ^AppState) {
	if scrub.initialized && scrub.clip_path == c.scrub_path { return }

	// Fresh clip: drop the previous clip's textures.
	unload_scrub_textures()
	scrub.clip_path = c.scrub_path
	scrub.initialized = true
	scrub.uniques = nil
	scrub.badges = nil
	scrub.tilts = nil
	delete(strip_tilt_labels) // labels live exactly as long as the clip
	strip_tilt_labels = nil    // this Odin build's delete leaves the header dangling — nil it (03-05: the clip-change path double-freed here once h/l made clip changes reachable in-session)
	scrub.current_unique = 0
	scrub.strip_scroll_x = 0
	scrub.output_field = folder_of(c.scrub_path) // pre-filled with the clip's folder
	scrub.output_focus = false
	scrub.status_error = ""
	scrub.saved_name = ""
	// Zoom resets on clip change (03-06): the new clip opens at fit.
	scrub.zoom = 1.0
	scrub.pan = rl.Vector2{0, 0}
	unload_fullres() // clip change frees the lazy full-res slot (03-06 Task 2)
	scrub.pinch_prev_dist = 0

	strip := preview_for(&preview_cache, c.scrub_path, SCRUB_PREVIEW_W)
	if strip == nil {
		scrub.strip = nil
		scrub.status_error = fmt.aprintf("decode failed: %s", scrub_basename(c.scrub_path))
		return
	}
	scrub.strip = strip
	scrub.uniques = unique_frame_indices(strip)
	scrub.badges = level_badges(strip, scrub.uniques)
	scrub.tilts = frame_tilts(strip, scrub.uniques)
	rebuild_tilt_labels() // clip changed → labels rebuilt here, never per frame
}

// strip_tilt_labels — per-unique-slot tilt labels for the badge row
// ("−14°" / "+3°" / "—" for the 99 sentinel), indexed by slot. Rebuilt
// exactly when the clip changes (ensure_scrub_clip), never per frame: Clay's
// measure cache holds string pointers, so a fresh fmt.aprintf every frame
// would dangle (the same dangling-pointer discipline as the status text).
strip_tilt_labels: [dynamic]string

rebuild_tilt_labels :: proc() {
	delete(strip_tilt_labels)
	strip_tilt_labels = nil // delete does not nil the header here — nil before re-make (03-05 double-free fix)
	n := len(scrub.uniques)
	strip_tilt_labels = make([dynamic]string, 0, n)
	for slot := 0; slot < n; slot += 1 {
		tilt := f32(NO_HORIZON_TILT)
		if t, ok := scrub.tilts[scrub.uniques[slot]]; ok { tilt = t }
		if tilt == NO_HORIZON_TILT {
			append(&strip_tilt_labels, "—")
			continue
		}
		mag := int(math.round(f64(math.abs(tilt))))
		sign := "+"
		if tilt < 0 { sign = "−" }
		append(&strip_tilt_labels, fmt.aprintf("%s%d°", sign, mag))
	}
}

// strip_texture uploads (once per unique slot) the RGBA texture for a
// unique frame from the cached strip. scale_box with dst_w == source width
// is an identity box pass that converts RGB24 → RGBA32 (raylib's format).
strip_texture :: proc(slot: int) -> Maybe(rl.Texture2D) {
	if slot < 0 || slot >= len(scrub.uniques) { return nil }
	if scrub.textures == nil { scrub.textures = make(map[int]rl.Texture2D) }
	if t, ok := scrub.textures[slot]; ok { return t }
	f := scrub.strip[scrub.uniques[slot]]
	rgba, tw, th := scale_box(f.rgb, f.width, f.height, 3, f.width)
	// VFX-05 (03-04): the filmstrip shows the clip in its stored orientation
	// — apply the per-clip transform before upload (same fixed order as the
	// save path, so strip and saved JPEG never disagree).
	if t := transform_for(scrub.clip_path); t.rotate90 != 0 || t.mirror || t.flip {
		tout, tow, toh := transform_frame_rgb(rgba, int(tw), int(th), t)
		delete(rgba)
		rgba, tw, th = tout, i32(tow), i32(toh)
	}
	defer delete(rgba)
	tex := upload_rgba_texture(rgba, tw, th)
	if tex.id == 0 { return nil }
	scrub.textures[slot] = tex
	return tex
}

// ---------------------------------------------------------------------------
// Status line — "frame 14/30 · saved <name>" / errors (rebuilt only when a
// component changes; Clay's measure cache holds string pointers, so a fresh
// fmt.aprintf every frame would dangle — the gallery's status_text pattern).
// ---------------------------------------------------------------------------

scrub_status_text: string

update_scrub_status :: proc() {
	fresh := ""
	if scrub.status_error != "" {
		fresh = scrub.status_error
	} else if len(scrub.uniques) > 0 {
		frame_no := scrub.uniques[scrub.current_unique] + 1
		fresh = fmt.aprintf("frame %d/%d", frame_no, len(scrub.strip))
		if scrub.saved_name != "" {
			fresh = fmt.aprintf("%s · saved %s", fresh, scrub.saved_name)
		}
	} else {
		fresh = scrub_basename(scrub.clip_path)
	}
	if fresh != scrub_status_text {
		scrub_status_text = fresh // previous string bounded-leaks (one per change)
	}
}

// ---------------------------------------------------------------------------
// Element tree (names are the grep contract)
// ---------------------------------------------------------------------------

build_scrub :: proc(c: ^AppState) {
	ensure_scrub_clip(c)
	update_scrub_status()

	// Tile payloads: fixed size before emission; pointers stay valid.
	delete(strip_payloads)
	n_uniq := len(scrub.uniques)
	strip_payloads = make([dynamic]ScrubPayload, 0, max(n_uniq, 1))
	for slot := 0; slot < n_uniq; slot += 1 {
		fi := scrub.uniques[slot]
		append(&strip_payloads, ScrubPayload{
			magic = SCRUB_PAYLOAD_MAGIC, slot = slot,
			frame_index = fi, badged = fi in scrub.badges,
		})
	}

	if clay.UI(clay.ID("scrub_root"))({
		layout = {
			sizing = {clay.SizingGrow(), clay.SizingGrow()},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = clay_color(COLOR_BACKGROUND),
	}) {
		// --- scrub_top_bar: clip filename | output-folder field | Save ---
		if clay.UI(clay.ID("scrub_top_bar"))({
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(TOP_BAR_H)))},
				padding = {left = u16(ui(10)), right = u16(ui(10))},
				childAlignment = {x = .Left, y = .Center},
				childGap = u16(ui(10)),
			},
			backgroundColor = clay_color(COLOR_BAR),
		}) {
			if clay.UI(clay.ID("scrub_clip_name"))({layout = {sizing = {clay.SizingFit(), clay.SizingFit()}}}) {
				clay.TextDynamic(scrub_basename(scrub.clip_path), {
					textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(15)), wrapMode = .None,
				})
			}
			if clay.UI(clay.ID("top_spacer"))({layout = {sizing = {clay.SizingGrow(), clay.SizingFit()}}}) {}
			// output_box — typed path; the overlay pass draws box + text +
			// caret (accent border while focused). Click toggles focus.
			if clay.UI(clay.ID("output_box"))({
				layout = {sizing = {clay.SizingFixed(ui(f32(OUT_FIELD_W))), clay.SizingFixed(ui(f32(OUT_FIELD_H)))}},
				custom = {customData = rawptr(&scrub_outbox_payload)},
			}) {}
			// save_button — plain Clay rect, hit-tested by id in the pointer
			// pass (same pattern as the gallery's open_button).
			if clay.UI(clay.ID("save_button"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(14)), right = u16(ui(14)), top = u16(ui(4)), bottom = u16(ui(4))}},
				backgroundColor = clay_color(COLOR_ACCENT),
			}) {
				clay.TextStatic("Save", {textColor = clay_color(COLOR_BACKGROUND), fontSize = u16(ui(15))})
			}
		}

		// --- preview_area: current unique frame, letterboxed by the overlay ---
		if clay.UI(clay.ID("preview_area"))({
			layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}},
			custom = {customData = rawptr(&scrub_preview_payload)},
		}) {}

		// --- xform_bar: always-visible transform controls (VFX-05, 03-05
		// Task 1) — rotate-left / rotate-right / mirror / flip between preview
		// and filmstrip. Same bar vocabulary as the top bar (STATUS_H-scale
		// chrome, COLOR_BAR row, Clay dark-theme colors). Mirror/flip carry the
		// accent background while active; rotate buttons are stateless (they
		// step). Hit-tested by id in scrub_pointer_pass.
		tcur := transform_for(scrub.clip_path)
		// Active-state colors (mirror/flip accent while set; the save button's
		// accent/dark-text pairing inverted for the inactive tile look).
		mir_bg, mir_fg := COLOR_TILE_BG, COLOR_TEXT
		if tcur.mirror { mir_bg, mir_fg = COLOR_ACCENT, COLOR_BACKGROUND }
		flip_bg, flip_fg := COLOR_TILE_BG, COLOR_TEXT
		if tcur.flip { flip_bg, flip_fg = COLOR_ACCENT, COLOR_BACKGROUND }
		if clay.UI(clay.ID("xform_bar"))({
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(STATUS_H)))},
				padding = {left = u16(ui(10)), right = u16(ui(10))},
				childAlignment = {x = .Left, y = .Center},
				childGap = u16(ui(8)),
			},
			backgroundColor = clay_color(COLOR_BAR),
		}) {
			if clay.UI(clay.ID("xform_rot_ccw"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(10)), right = u16(ui(10)), top = u16(ui(4)), bottom = u16(ui(4))}},
				backgroundColor = clay_color(COLOR_TILE_BG),
			}) {
				clay.TextStatic("−90°", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(13)), wrapMode = .None})
			}
			if clay.UI(clay.ID("xform_rot_cw"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(10)), right = u16(ui(10)), top = u16(ui(4)), bottom = u16(ui(4))}},
				backgroundColor = clay_color(COLOR_TILE_BG),
			}) {
				clay.TextStatic("+90°", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(13)), wrapMode = .None})
			}
			if clay.UI(clay.ID("xform_mirror"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(10)), right = u16(ui(10)), top = u16(ui(4)), bottom = u16(ui(4))}},
				backgroundColor = clay_color(mir_bg),
			}) {
				clay.TextStatic("MIRROR", {
					textColor = clay_color(mir_fg),
					fontSize = u16(ui(13)), wrapMode = .None,
				})
			}
			if clay.UI(clay.ID("xform_flip"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(10)), right = u16(ui(10)), top = u16(ui(4)), bottom = u16(ui(4))}},
				backgroundColor = clay_color(flip_bg),
			}) {
				clay.TextStatic("FLIP", {
					textColor = clay_color(flip_fg),
					fontSize = u16(ui(13)), wrapMode = .None,
				})
			}
		}

		// --- filmstrip_scroll: horizontal, app-owned scroll offset ---
		if clay.UI(clay.ID("filmstrip_scroll"))({
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(STRIP_H)))},
				childAlignment = {x = .Left, y = .Center}, // Clay defaults to center — pin the row left
			},
			clip = {horizontal = true, vertical = false, childOffset = {-scrub.strip_scroll_x, 0}},
			backgroundColor = clay_color(COLOR_BAR),
		}) {
			if clay.UI(clay.ID("filmstrip_row"))({
				layout = {
					sizing = {clay.SizingFit(), clay.SizingFit()},
					layoutDirection = .LeftToRight,
					childGap = u16(ui(f32(STRIP_GAP))),
					padding = {left = u16(ui(10)), right = u16(ui(10)), top = u16(ui((f32(STRIP_H) - f32(DOT_ROW_H) - 2) / 2 - f32(STRIP_TILE_H) / 2)), bottom = 0},
				},
			}) {
				for slot := 0; slot < n_uniq; slot += 1 {
					payload_ptr := rawptr(&strip_payloads[slot])
					badged := strip_payloads[slot].badged
					if clay.UI(clay.ID_LOCAL("strip_frame", u32(slot)))({
						layout = {
							sizing = {clay.SizingFixed(ui(f32(STRIP_TILE_W))), clay.SizingFixed(ui(f32(DOT_ROW_H + 2 + STRIP_TILE_H)))},
							layoutDirection = .TopToBottom,
							childGap = u16(ui(2)),
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = clay_color(COLOR_TILE_BG),
					}) {
						// badge row — every kept frame carries its horizon
						// tilt label (VFX-01): accent when level
						// (|tilt| ≤ LEVEL_BADGE_TILT_DEG), dim otherwise.
						// The fixed DOT_ROW_H row keeps tiles aligned.
						if clay.UI(clay.ID_LOCAL("badge_row"))({
							layout = {
								sizing = {clay.SizingPercent(1.0), clay.SizingFixed(ui(f32(DOT_ROW_H)))},
								childAlignment = {x = .Right, y = .Center},
								padding = {right = u16(ui(4))},
							},
						}) {
							tilt := f32(NO_HORIZON_TILT)
							if t, ok := scrub.tilts[scrub.uniques[slot]]; ok { tilt = t }
							badge_col := COLOR_TEXT_DIM
							if math.abs(tilt) <= LEVEL_BADGE_TILT_DEG { badge_col = COLOR_ACCENT }
							clay.TextDynamic(strip_tilt_labels[slot], {
								textColor = clay_color(badge_col), fontSize = u16(ui(10)), wrapMode = .None,
							})
						}
						if clay.UI(clay.ID_LOCAL("strip_thumb"))({
							layout = {sizing = {clay.SizingFixed(ui(f32(STRIP_TILE_W - 4))), clay.SizingFixed(ui(f32(STRIP_TILE_H)))}},
							custom = {customData = payload_ptr},
						}) {}
					}
				}
			}
		}

		// --- scrub_status: status line, left ---
		if clay.UI(clay.ID("scrub_status"))({
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(STATUS_H)))},
				padding = {left = u16(ui(10)), right = u16(ui(10))},
				childAlignment = {x = .Left, y = .Center},
			},
			backgroundColor = clay_color(COLOR_BAR),
		}) {
			col := COLOR_TEXT
			if scrub.status_error != "" { col = COLOR_ERROR }
			clay.TextDynamic(scrub_status_text, {textColor = clay_color(col), fontSize = u16(ui(14)), wrapMode = .None})
		}
	}
}

// ---------------------------------------------------------------------------
// Pointer pass — tap strip_frame to jump, drag to scroll the strip, click
// Save / the output field. Touch arrives as mouse events through
// raylib/GLFW: tap = click, drag = drag-scroll — one code path (gallery
// pattern). Runs from clay_begin_frame after EndLayout, before the draw.
// ---------------------------------------------------------------------------

// strip metrics: content width and the scroll viewport width.
strip_metrics :: proc() -> (content_w: f32, viewport_w: f32) {
	content_w = f32(len(scrub.uniques)) * (ui(f32(STRIP_TILE_W)) + ui(f32(STRIP_GAP))) + ui(20)
	viewport_w = f32(rl.GetScreenWidth())
	return
}

clamp_strip_scroll :: proc(x: f32) -> f32 {
	content_w, viewport_w := strip_metrics()
	out := x
	if out < 0 { out = 0 }
	if out > content_w - viewport_w { out = content_w - viewport_w }
	return out
}

// scroll_current_into_view keeps the selected tile visible (arrow keys).
scroll_current_into_view :: proc() {
	if len(scrub.uniques) == 0 { return }
	_, viewport_w := strip_metrics()
	tile_x := f32(scrub.current_unique) * (ui(f32(STRIP_TILE_W)) + ui(f32(STRIP_GAP))) + ui(10)
	if tile_x < scrub.strip_scroll_x {
		scrub.strip_scroll_x = tile_x
	} else if tile_x + ui(f32(STRIP_TILE_W)) > scrub.strip_scroll_x + viewport_w {
		scrub.strip_scroll_x = tile_x + ui(f32(STRIP_TILE_W)) - viewport_w
	}
	scrub.strip_scroll_x = clamp_strip_scroll(scrub.strip_scroll_x)
}

scrub_press_slot: int = -1
scrub_press_pos:  rl.Vector2
strip_dragging: bool = false
drag_moved: bool = false

scrub_pointer_pass :: proc(c: ^AppState, commands: clay.ClayArray(clay.RenderCommand)) {
	if c.view != .Scrub { return }
	mouse := rl.GetMousePosition()
	button_down := rl.IsMouseButtonDown(.LEFT)

	// Buttons hit-tested by element id (works in every view — same pattern
	// as the gallery's open_button / pick_folder_btn).
	if rl.IsMouseButtonReleased(.LEFT) {
		for i := i32(0); i < commands.length; i += 1 {
			cmd := commands.internalArray[i]
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			if cmd.id == clay.ID("save_button").id && point_in_box(mouse, box) {
				scrub_save_current(c)
			}
			// Transform bar (03-05 Task 1) — same id hit-test pattern as the
			// save button. Each helper persists via set_transform and invalidates
			// scrub.textures so the strip re-renders immediately.
			if cmd.id == clay.ID("xform_rot_ccw").id && point_in_box(mouse, box) {
				transform_rotate(c, -1) // CCW = rotate90 -= 1 (mod 4), persist + invalidate
			}
			if cmd.id == clay.ID("xform_rot_cw").id && point_in_box(mouse, box) {
				transform_rotate(c, +1)
			}
			if cmd.id == clay.ID("xform_mirror").id && point_in_box(mouse, box) {
				toggle_mirror(c)
			}
			if cmd.id == clay.ID("xform_flip").id && point_in_box(mouse, box) {
				toggle_flip(c)
			}
		}
	}

	// Output-field focus: click inside toggles; a click anywhere outside
	// (top bar included) defocuses. Enter/Esc defocus via the key map.
	if rl.IsMouseButtonPressed(.LEFT) {
	 clicked_outside := true
		for i := i32(0); i < commands.length; i += 1 {
			cmd := commands.internalArray[i]
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			if cmd.id == clay.ID("output_box").id && point_in_box(mouse, box) {
				scrub.output_focus = true // idempotent: clicking in keeps focus
				clicked_outside = false
			}
		}
		if clicked_outside { scrub.output_focus = false }
	}

	// --- zoom inputs (03-06 Task 1): Ctrl+wheel, two-finger pinch, drag-pan.
	// The preview-area box is hit-tested from this frame's commands (same id
	// pattern as the filmstrip search below).
	in_preview := false
	preview_box := rl.Rectangle{}
	for i := i32(0); i < commands.length; i += 1 {
		cmd := commands.internalArray[i]
		if cmd.id == clay.ID("preview_area").id {
			preview_box = rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			in_preview = point_in_box(mouse, preview_box)
			break
		}
	}

	// Ctrl+wheel zoom — wheel-down (negative y) zooms IN:
	// zoom *= pow(1.25, -wheel.y), gated on Left Ctrl; scrub_set_zoom clamps
	// to ≥ 1.0 and snaps back to fit (pan zeroed) on zoom-out.
	if rl.IsKeyDown(.LEFT_CONTROL) {
		if wheel := rl.GetMouseWheelMove(); wheel != 0 {
			scrub_set_zoom(scrub.zoom * f32(math.pow(1.25, f64(-wheel))))
		}
	}

	// Two-finger pinch (touch) — manual distance-ratio scaling: while 2 touch
	// points are down inside the preview area, zoom scales by new/prev
	// inter-point distance. Mid-gesture the drag-pan and the filmstrip
	// drag-scroll stay disabled (pinch_active gates them below).
	pinch_active := false
	if rl.GetTouchPointCount() >= 2 {
		p0 := rl.GetTouchPosition(0)
		p1 := rl.GetTouchPosition(1)
		if point_in_box(p0, preview_box) && point_in_box(p1, preview_box) {
			pinch_active = true
			dist := rl.Vector2Distance(p0, p1)
			if scrub.pinch_prev_dist > 0 && dist > 0 {
				scrub_set_zoom(scrub.zoom * dist/scrub.pinch_prev_dist)
			}
			scrub.pinch_prev_dist = dist
		}
	} else if scrub.pinch_prev_dist != 0 {
		scrub.pinch_prev_dist = 0 // gesture ended — reset the tracker
	}

	// Drag-pan while zoomed: a left-drag inside the preview area moves pan by
	// the mouse delta (screen px), clamped so the frame edges cannot be
	// dragged past the preview-area center beyond fit. Pinch suppresses it.
	if scrub.zoom > 1.0 && !pinch_active && in_preview && button_down {
		d := rl.GetMouseDelta()
		scrub.pan.x += d.x
		scrub.pan.y += d.y
		clamp_scrub_pan(preview_box)
	}

	// Filmstrip drag-scroll + horizontal wheel (app-owned strip_scroll_x).
	in_strip := false
	for i := i32(0); i < commands.length; i += 1 {
		cmd := commands.internalArray[i]
		if cmd.id == clay.ID("filmstrip_scroll").id {
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			in_strip = point_in_box(mouse, box)
			break
		}
	}
	if in_strip {
		if wheel := rl.GetMouseWheelMoveV(); wheel.x != 0 {
			scrub.strip_scroll_x = clamp_strip_scroll(scrub.strip_scroll_x - wheel.x * ui(60))
		}
		if button_down && !pinch_active { // mid-pinch: no filmstrip drag-scroll (03-06)
			if d := rl.GetMouseDelta(); d.x != 0 {
				scrub.strip_scroll_x = clamp_strip_scroll(scrub.strip_scroll_x - d.x)
				drag_moved = true
			}
		}
	}

	// Strip tile taps: press records the slot, release over the same slot
	// with < 8 px of movement jumps current_unique there (drag suppresses).
	hovered_slot := -1
	for i := i32(0); i < commands.length; i += 1 {
		cmd := commands.internalArray[i]
		if cmd.commandType != .Custom { continue }
		payload_ptr := cmd.renderData.custom.customData
		if payload_ptr == nil { continue }
		if (^i32)(payload_ptr)^ != SCRUB_PAYLOAD_MAGIC { continue }
		sp := (^ScrubPayload)(payload_ptr)
		if sp.slot < 0 { continue }
		box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
		// Hit-test on every frame, press included (same press-frame fix as
		// the gallery — todo 01): the old `!button_down` guard meant the
		// press frame never recorded a slot, killing every strip tap.
		if point_in_box(mouse, box) { hovered_slot = sp.slot }
	}

	if rl.IsMouseButtonPressed(.LEFT) {
		scrub_press_slot = -1
		drag_moved = false
		if hovered_slot >= 0 {
			scrub_press_slot = hovered_slot
			scrub_press_pos = mouse
			strip_dragging = in_strip
		}
	}
	if rl.IsMouseButtonReleased(.LEFT) {
		strip_dragging = false
		if scrub_press_slot >= 0 && hovered_slot == scrub_press_slot && !drag_moved {
			scrub_set_current(scrub_press_slot)
		}
		scrub_press_slot = -1
	}
}

// scrub_set_current — jump to a unique slot (tap, arrow keys, Home/End all
// converge here) and keep the strip scrolled to it.
scrub_set_current :: proc(slot: int) {
	if len(scrub.uniques) == 0 { return }
	scrub.current_unique = min(max(slot, 0), len(scrub.uniques) - 1)
	scroll_current_into_view()
}

// ---------------------------------------------------------------------------
// Draw pass — scrub custom commands (preview letterbox, output field, strip
// thumbs + selection). Dispatched from app.odin by payload magic.
// ---------------------------------------------------------------------------

draw_scrub_custom :: proc(c: ^AppState, command: clay.RenderCommand) {
	payload_ptr := command.renderData.custom.customData
	if payload_ptr == nil { return }
	sp := (^ScrubPayload)(payload_ptr)
	box := rl.Rectangle{command.boundingBox.x, command.boundingBox.y, command.boundingBox.width, command.boundingBox.height}
	if sp.slot == -1 {
		draw_scrub_preview(c, box)
	} else if sp.slot == -2 {
		draw_scrub_output_box(c, box)
	} else {
		draw_strip_thumb(sp, box)
	}
}

// draw_scrub_preview — the current unique frame, aspect-fit (letterboxed)
// inside preview_area. While zoomed (03-06 Task 2) the lazy full-res slot
// replaces the 720 px strip texture instead — sharp at native detail; the
// filmstrip keeps drawing strip textures as today.
draw_scrub_preview :: proc(c: ^AppState, box: rl.Rectangle) {
	if len(scrub.uniques) == 0 { return }
	// Full-res slot lifecycle (03-06 Task 2): the slot exists only while
	// zoomed in — every path that returns zoom to 1.0 (Esc, wheel-out,
	// pinch-out, Ctrl+Minus snap-back) frees it here at the top of the draw.
	if scrub.zoom <= 1.0 && scrub.fullres.id != 0 { unload_fullres() }
	if scrub.zoom > 1.0 {
		if ft := ensure_fullres(c); ft != nil {
			tex := ft.?
			fit_sc := min(box.width/f32(tex.width), box.height/f32(tex.height))
			if fit_sc > 0 {
				// Native bound (research set E): the draw never exceeds 1
				// screen px per texel — dest = fit × zoom ≤ native ⟺
				// zoom ≤ 1/fit_sc; clamp to the native bound instead of
				// magnifying blur (fit draws ~924–1344 px from native
				// 3504 → ≈2.6–3.8× before camera-limited pixelation).
				if scrub.zoom > 1.0/fit_sc { scrub.zoom = 1.0/fit_sc }
				dw := f32(tex.width)*fit_sc*scrub.zoom
				dh := f32(tex.height)*fit_sc*scrub.zoom
				clamp_pan_scrub(dw, dh) // frame edges cannot pass the preview center
				dst := rl.Rectangle{
					box.x + (box.width - dw)/2 + scrub.pan.x,
					box.y + (box.height - dh)/2 + scrub.pan.y,
					dw, dh,
				}
				src := rl.Rectangle{0, 0, f32(tex.width), f32(tex.height)}
				// In-place (decision 13): scissor the zoomed draw to the
				// preview area so it never spills over the surrounding bars.
				rl.BeginScissorMode(i32(box.x), i32(box.y), i32(box.width), i32(box.height))
				rl.DrawTexturePro(tex, src, dst, rl.Vector2{0, 0}, 0, rl.WHITE)
				rl.EndScissorMode()
				return
			}
		}
	}
	t := strip_texture(scrub.current_unique)
	if t == nil {
		rl.DrawRectangleRec(box, COLOR_PLACEHOLDER)
		return
	}
	tex := t.?
	sc := min(box.width/f32(tex.width), box.height/f32(tex.height))
	dw := f32(tex.width)*sc
	dh := f32(tex.height)*sc
	dst := rl.Rectangle{box.x + (box.width - dw)/2, box.y + (box.height - dh)/2, dw, dh}
	src := rl.Rectangle{0, 0, f32(tex.width), f32(tex.height)}
	rl.DrawTexturePro(tex, src, dst, rl.Vector2{0, 0}, 0, rl.WHITE)
}

// draw_strip_thumb — one filmstrip tile's pixels: the unique frame's thumb
// (aspect-fit) + the selection outline on current_unique.
draw_strip_thumb :: proc(sp: ^ScrubPayload, box: rl.Rectangle) {
	t := strip_texture(sp.slot)
	if t == nil {
		rl.DrawRectangleRec(box, COLOR_PLACEHOLDER)
	} else {
		tex := t.?
		sc := min(box.width/f32(tex.width), box.height/f32(tex.height))
		dw := f32(tex.width)*sc
		dh := f32(tex.height)*sc
		dst := rl.Rectangle{box.x + (box.width - dw)/2, box.y + (box.height - dh)/2, dw, dh}
		src := rl.Rectangle{0, 0, f32(tex.width), f32(tex.height)}
		rl.DrawTexturePro(tex, src, dst, rl.Vector2{0, 0}, 0, rl.WHITE)
	}
	if sp.slot == scrub.current_unique {
		rl.DrawRectangleLinesEx(rl.Rectangle{box.x - 2, box.y - 2, box.width + 4, box.height + 4}, 2, COLOR_ACCENT)
	}
}

// draw_scrub_output_box — the output-folder field: background, typed path,
// caret (blink; accent border while focused).
draw_scrub_output_box :: proc(c: ^AppState, box: rl.Rectangle) {
	rl.DrawRectangleRec(box, COLOR_TILE_BG)
	border := COLOR_BORDER_JPG
	if scrub.output_focus { border = COLOR_ACCENT }
	rl.DrawRectangleLinesEx(box, 1, border)
	font := app_font
	path := scrub.output_field
	if len(path) > 2000 { path = path[:2000] }
	path_c, _ := strings.clone_to_cstring(path)
	defer mem.free(rawptr(path_c))
	tx := box.x + ui(8)
	sz := ui(14) // output-field text size — caret ty math reads the same var
	ty := box.y + (box.height - sz) / 2
	rl.DrawTextEx(font, path_c, rl.Vector2{tx, ty}, sz, 1, COLOR_TEXT)
	if scrub.output_focus && int(rl.GetTime()*2)%2 == 0 {
		tw := rl.MeasureTextEx(font, path_c, sz, 1).x
		rl.DrawRectangleRec(rl.Rectangle{tx + tw + 2, box.y + ui(5), 2, box.height - ui(10)}, COLOR_TEXT_DIM)
	}
}

// ---------------------------------------------------------------------------
// Save flow (Task 3) — button, touch, and the `s` key all converge here.
// Full-res decode → PANA APP1 lift → next-free write; every outcome (success
// or error) lands in the status line — no dialogs (UI spec: "save feedback =
// status line").
// ---------------------------------------------------------------------------

scrub_save_current :: proc(c: ^AppState) {
	if len(scrub.uniques) == 0 {
		scrub.status_error = "nothing to save — no frames decoded"
		return
	}
	// 1. The saved name uses the TRUE clip frame index behind current_unique
	//    (the filmstrip shows uniques; P1020803_f0042 style).
	index := scrub.uniques[scrub.current_unique]

	// 2. PANA lift first: no PANA APP1 ⇒ no save (SNAP-04 — never write
	//    EXIF-less frames; a frame without camera EXIF is a bug, not a
	//    fallback).
	mp4_data, rerr := read_whole_file(scrub.clip_path)
	if rerr != "" {
		scrub.status_error = rerr
		return
	}
	defer delete(mp4_data)
	app1 := find_pana_app1(mp4_data)
	if len(app1) == 0 {
		scrub.status_error = "no EXIF in source"
		return
	}
	// app1 views mp4_data (find_pana_app1 contract) — mp4_data stays alive
	// via the defer until save_frame_jpeg has spliced the segment out.

	// 3. Full-res decode (native 3504×2336).
	frame, derr := decode_frame_full(scrub.clip_path, cast(i32) index)
	if derr != "" {
		scrub.status_error = derr
		return
	}

	// 3b. VFX-05 (03-04): bake the clip's stored transform into the full-res
	//     pixels BEFORE encode — the saved JPEG carries the orientation. The
	//     lifted PANA APP1 is spliced as-is: Orientation stays 1/absent; never
	//     bake pixels AND write a non-1 tag (that double-rotates — the hazard
	//     Immich's decode comment warns about, research set D finding 3).
	if t := transform_for(scrub.clip_path); t.rotate90 != 0 || t.mirror || t.flip {
		tout, tow, toh := transform_frame_rgb(frame.rgb, int(frame.width), int(frame.height), t)
		delete(frame.rgb)
		frame.rgb = tout
		frame.width = i32(tow)
		frame.height = i32(toh)
	}
	defer delete(frame.rgb)

	// 4. Output folder: typed path verbatim (SNAP-05); empty = clip's folder.
	dir := strings.trim_space(scrub.output_field)
	if len(dir) == 0 { dir = folder_of(scrub.clip_path) }

	// 5. Next-free name (SNAP-06): never overwrites an earlier save.
	path := frame_output_name(dir, base_of(scrub.clip_path), index)

	// 6. Encode + splice + write (SNAP-03/04).
	msg := save_frame_jpeg(frame, app1, path)
	if msg != "" {
		scrub.status_error = msg
		return
	}

	// 7. Status line confirms: "Saved <basename>" (and the steady-state
		// "frame N/M · saved <name>" suffix carries it forward).
	scrub.status_error = ""
	scrub.saved_name = scrub_basename(path)
}