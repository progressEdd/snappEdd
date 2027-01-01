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

// Bird's-eye navigator (04-09, decision 24) — corner thumbnail shown whenever
// zoom > 1.0. Sized in ui-scaled px so it respects the 04-03 font/scale work.
BIRD_EYE_W      :: 168 // ui-scaled thumbnail width
BIRD_EYE_MARGIN :: 12  // gap from the preview area's bottom-right corner
BIRD_EYE_ALPHA  :: 215 // panel background alpha (translucent, matches theme)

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

// Per-slot tilt labels (03-01 Task 2): "−14°" / "+3°" / "—" (99 sentinel).
// Formatted ONCE per unique slot in ensure_scrub_clip — Clay's measure cache
// holds string pointers, so a fresh fmt.aprintf every frame would dangle
// (same discipline as scrub_status_text).
strip_tilt_labels: [dynamic]string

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
	// --- VFX-06 (03-06): in-place zoom/pan in the scrub view (decision 13) ---
	zoom:        f32,      // 1.0 = fit-to-preview; > 1.0 while zoomed in
	pan:         rl.Vector2, // pan offset in screen px (zoomed state)
	fullres:     rl.Texture2D, // lazy full-res texture for the current frame (id 0 = none)
	fullres_idx: int,    // clip frame index fullres belongs to (-1 = none)
	pinch_dist:  f32,     // pinch gesture: last inter-point distance (≤ 0 = no gesture)
	loading:     bool,      // clip open in progress — worker decoding (04-02)
	f0_tex:      rl.Texture2D, // frame-0 placeholder texture (id 0 = none)
	last_dw:     f32,     // last drawn zoomed-frame width (px) — the pan-clamp bound
	last_dh:     f32,     // last drawn zoomed-frame height (px)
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

// ensure_scrub_clip (re)initializes the session when the open clip changed:
// preview_for(clip, 720) via the app cache, then unique_frame_indices +
// level_badges computed ONCE per clip. The strip is cache-owned — it stays
// valid while the scrub view holds the clip (only preview_for evicts, and
// nothing else requests strips while scrubbing).
ensure_scrub_clip :: proc(c: ^AppState) {
	if scrub.initialized && scrub.clip_path == c.scrub_path { return }

	// Fresh clip: drop the previous clip's textures.
	invalidate_scrub_textures()
	scrub.clip_path = c.scrub_path
	scrub.initialized = true
	scrub.uniques = nil
	scrub.badges = nil
	scrub.tilts = nil
	delete(strip_tilt_labels) // no stale labels from the previous clip
	strip_tilt_labels = {} // zero the header — the decode-failure path returns
	                      // before the rebuild below; a stale header here is a
	                      // double-free hazard on the NEXT clip change (04-01)
	scrub.current_unique = 0
	scrub.strip_scroll_x = 0
	// VFX-06 (03-06 Task 1): a fresh clip starts at fit — zoom, pan, and the
	// pinch gesture reset alongside the other session resets.
	scrub.zoom = 1.0
	scrub.pan = rl.Vector2{0, 0}
	birdseye_dragging = false
	scrub.pinch_dist = 0
	scrub.loading = false // (the async branch below sets it true on a cache miss)
	release_scrub_fullres() // clip change frees the lazy full-res slot (Task 2)
	release_scrub_f0()       // clip change frees the frame-0 placeholder slot (04-02)
	scrub.output_field = folder_of(c.scrub_path) // pre-filled with the clip's folder
	scrub.output_focus = false
	scrub.status_error = ""
	scrub.saved_name = ""

	// 04-02 (UIF-03): cache hit → initialize now; miss → the worker decodes
	// (frame-0 placeholder first, full strip after) and collect initializes
	// the session via scrub_strip_ready. No main-thread decode, ever.
	if strip, ok := preview_cache_get(&preview_cache, c.scrub_path); ok {
		scrub_strip_ready(c)
	} else {
		scrub.loading = true
		scrub.status_error = fmt.aprintf("loading %s…", scrub_basename(c.scrub_path))
		preview_request(c.scrub_path)
	}
}

// scrub_strip_ready — initialize the session from the cached strip: uniques,
// level badges, tilts, and the per-slot tilt labels (one fmt.aprintf per
// unique slot, called once per clip — Clay's measure cache holds the string
// pointers). Called from ensure_scrub_clip on a cache hit and from
// preview_worker_collect when the worker's strip lands (04-02).
scrub_strip_ready :: proc(c: ^AppState) {
	strip, ok := preview_cache_get(&preview_cache, c.scrub_path)
	if !ok { return }
	scrub.loading = false
	scrub.status_error = ""
	scrub.strip = strip
	scrub.uniques = unique_frame_indices(strip)
	scrub.badges = level_badges(strip, scrub.uniques)
	scrub.tilts = frame_tilts(strip, scrub.uniques)
	strip_tilt_labels = make([dynamic]string, 0, len(scrub.uniques))
	for slot := 0; slot < len(scrub.uniques); slot += 1 {
		t := scrub.tilts[scrub.uniques[slot]]
		if t == NO_HORIZON_TILT {
			append(&strip_tilt_labels, "—")
		} else {
			append(&strip_tilt_labels, fmt.aprintf("%+.0f°", t))
		}
	}
}

// invalidate_scrub_textures — drop every cached strip texture (the same
// teardown ensure_scrub_clip performs on clip change) so strip_texture
// rebuilds from the (possibly transformed) strip on the next frame. Called
// by set_transform (src/transforms.odin) on every transform edit — VFX-05
// (03-04 Task 2): a transform change must re-render the filmstrip.
// VFX-06 (03-06 Task 2): the lazy full-res slot invalidates on the same
// signal — the zoom view must re-render from the transformed pixels too.
invalidate_scrub_textures :: proc() {
	if scrub.textures != nil {
		for _, t in scrub.textures { rl.UnloadTexture(t) }
		scrub.textures = nil
	}
	release_scrub_fullres()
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
	// VFX-05 (03-04 Task 2): apply the open clip's stored transform before
	// upload — the filmstrip always shows the clip in its stored orientation
	// (same fixed order as the save path: rotate CW^k → mirror → flip).
	if t := transform_for(scrub.clip_path); !transform_is_identity(t) {
		trgba, new_w, new_h := transform_frame_rgb(rgba, int(tw), int(th), t)
		delete(rgba)
		rgba, tw, th = trgba, i32(new_w), i32(new_h)
	}
	defer delete(rgba)
	tex := upload_rgba_texture(rgba, tw, th)
	if tex.id == 0 { return nil }
	scrub.textures[slot] = tex
	return tex
}

// ---------------------------------------------------------------------------
// Lazy full-res slot (VFX-06, 03-06 Task 2; research set E shape B): ONE
// full-res texture (~31.2 MiB RGBA at native 3504×2336), served lazily on
// zoom-in, unloaded on clip change and on zoom exit. Interactive frame
// stepping stays on the 720 px strip — the slot never follows j/k steps.
// ---------------------------------------------------------------------------

// ensure_fullres — decode the current clip frame at native resolution
// (decode_frame_full, src/decode.odin — from-clip-start with no seeking,
// "< 1 s" per the in-repo comment; acceptable for the lazy zoom path, which
// loads on zoom-in rather than per frame step), apply the clip transform
// (transform_frame_rgb, 03-04 — same fixed order as the strip and the save
// path), upload once. Returns the cached texture when fullres_idx already
// matches the frame index.
ensure_fullres :: proc(c: ^AppState) -> Maybe(rl.Texture2D) {
	if len(scrub.uniques) == 0 { return nil }
	idx := scrub.uniques[scrub.current_unique]
	if scrub.fullres.id != 0 && scrub.fullres_idx == idx { return scrub.fullres }
	// Slot occupied by another frame (or stale) — free it before decoding
	// the replacement (the slot holds exactly one texture, ever).
	release_scrub_fullres()
	frame, derr := decode_frame_full(scrub.clip_path, cast(i32) idx)
	if derr != "" { return nil }
	defer delete(frame.rgb)
	// scale_box with dst_w == source width is the identity box pass that
	// converts RGB24 → RGBA32 (raylib's format) — the same move as
	// strip_texture.
	rgba, tw, th := scale_box(frame.rgb, frame.width, frame.height, 3, frame.width)
	if t := transform_for(scrub.clip_path); !transform_is_identity(t) {
		trgba, new_w, new_h := transform_frame_rgb(rgba, int(tw), int(th), t)
		delete(rgba)
		rgba, tw, th = trgba, i32(new_w), i32(new_h)
	}
	defer delete(rgba)
	tex := upload_rgba_texture(rgba, tw, th)
	if tex.id == 0 { return nil }
	scrub.fullres = tex
	scrub.fullres_idx = idx
	return tex
}

// release_scrub_fullres — unload the single full-res slot (idempotent, id-0
// safe) and reset the cache key. Unload lifecycle (03-06 Task 2): clip
// change (ensure_scrub_clip), zoom exit (set_scrub_zoom when zoom returns to
// ≤ 1.0; unwind_scrub_zoom on Esc), and transform change
// (invalidate_scrub_textures — the same invalidation as scrub.textures).
release_scrub_fullres :: proc() {
	if scrub.fullres.id != 0 { rl.UnloadTexture(scrub.fullres) }
	scrub.fullres = rl.Texture2D{}
	scrub.fullres_idx = -1
}

// release_scrub_f0 — unload the frame-0 placeholder slot (idempotent, id-0
// safe). Called on clip change and once the full strip lands.
release_scrub_f0 :: proc() {
	if scrub.f0_tex.id != 0 { rl.UnloadTexture(scrub.f0_tex) }
	scrub.f0_tex = rl.Texture2D{}
}

// ---------------------------------------------------------------------------
// Zoom/pan (VFX-06, 03-06 Task 1): in-place zoom inside the scrub view — no
// new screen (CONTEXT decision 13). Inputs: Ctrl+wheel and two-finger pinch
// and drag-pan (this file's pointer pass), Ctrl+Plus/Minus and the Esc
// unwind (app.odin's handle_scrub_input). The gallery grid keeps its
// tile-resize zoom — photo zoom triggers HERE, on selection (decision 7).
// ---------------------------------------------------------------------------

// scrub_preview_box — the preview-area rect, refreshed every pointer pass
// from the preview_area custom element's bounding box. The zoom inputs and
// drag-pan gate on it.
scrub_preview_box: rl.Rectangle

// pinch_active — a two-finger gesture is live INSIDE the preview area; while
// true, drag-pan and filmstrip drag-scroll are suppressed mid-gesture.
pinch_active: bool

// set_scrub_zoom — one convergence point for every zoom input. Clamps ≥ 1.0
// (fit is the floor); when the full-res slot is loaded, also clamps to the
// native bound (1 screen px per texel — research set E: never magnify blur).
// Snapping back to ≤ 1.0 resets pan and releases the zoom state (the zoom-exit
// unload lifecycle — Task 2 unloads the texture here).
set_scrub_zoom :: proc(z: f32) {
	nz := z
	if nz < 1.0 { nz = 1.0 }
	if scrub.fullres.id != 0 && scrub_preview_box.width > 0 && scrub_preview_box.height > 0 {
		sc := min(f32(scrub_preview_box.width)/f32(scrub.fullres.width), f32(scrub_preview_box.height)/f32(scrub.fullres.height))
		// Native bound, never below fit: 1.0/sc screen px per texel.
		if sc > 0 { nz = min(nz, max(1.0/sc, 1.0)) }
	}
	scrub.zoom = nz
	if scrub.zoom <= 1.0 {
		scrub.pan = rl.Vector2{0, 0}
		birdseye_dragging = false
		release_scrub_fullres() // zoom exit frees the full-res slot (Task 2)
	}
}

// set_scrub_zoom_at — 04-08 (todo 14): zoom anchored at a screen point
// (cursor for wheel, gesture midpoint for pinch). The content point under
// `anchor` stays put while the frame scales — the KoZoomController::setZoom
// contract (research/krita-wheel-zoom-pan.md §1.4). Keyboard zoom keeps the
// centered set_scrub_zoom; this is the pointer-gesture convergence point.
set_scrub_zoom_at :: proc(z: f32, anchor: rl.Vector2) {
	// "Before" geometry: last drawn frame (fit branch writes these too —
	// Task 1a), centered at box.center + pan.
	cx := scrub_preview_box.x + scrub_preview_box.width*0.5
	cy := scrub_preview_box.y + scrub_preview_box.height*0.5
	odw := scrub.last_dw
	odh := scrub.last_dh
	old_pan := scrub.pan

	set_scrub_zoom(z) // clamp + zoom-exit lifecycle unchanged
	if scrub.zoom <= 1.0 { return } // back at fit: pan is zero by definition

	// Content point under the anchor, normalized 0..1 across the drawn frame.
	ux := (anchor.x - cx - old_pan.x)/max(odw, 1.0) + 0.5
	uy := (anchor.y - cy - old_pan.y)/max(odh, 1.0) + 0.5

	// "After" drawn size — same formula as draw_scrub_preview's zoom branch:
	// tex.size × sc × eff, eff = min(zoom, max(1/sc, 1)). When full-res is
	// not loaded yet (first zoom-in frame), scale the fit size by the zoom
	// ratio instead — the anchor is approximate for exactly one frame and
	// exact from the next wheel/pinch step on.
	ndw := odw * scrub.zoom
	ndh := odh * scrub.zoom
	if scrub.fullres.id != 0 && scrub_preview_box.width > 0 && scrub_preview_box.height > 0 {
		sc := min(f32(scrub_preview_box.width)/f32(scrub.fullres.width), f32(scrub_preview_box.height)/f32(scrub.fullres.height))
		if sc > 0 {
			eff := min(scrub.zoom, max(1.0/sc, 1.0))
			ndw = f32(scrub.fullres.width) * sc * eff
			ndh = f32(scrub.fullres.height) * sc * eff
		}
	}

	// Pan that keeps the anchored content point under `anchor`.
	scrub.pan.x = (anchor.x - cx) - (ux - 0.5) * ndw
	scrub.pan.y = (anchor.y - cy) - (uy - 0.5) * ndh
	clamp_scrub_pan()
}

// unwind_scrub_zoom — Esc's first press: back to fit-to-preview with pan
// zeroed; the filmstrip keeps browsing from here (decision 13: Esc unwinds
// zoom before it leaves the view).
unwind_scrub_zoom :: proc() {
	scrub.zoom = 1.0
	scrub.pan = rl.Vector2{0, 0}
	birdseye_dragging = false
	release_scrub_fullres() // Esc zoom-exit frees the full-res slot (Task 2)
}

// clamp_scrub_pan — keeps the zoomed frame's edges from being dragged past
// the preview area: pan is bounded by the frame's overflow past the area
// (draw_scrub_preview writes the drawn size into last_dw/last_dh each frame);
// a frame that fits the area has zero pan.
clamp_scrub_pan :: proc() {
	if scrub.zoom <= 1.0 {
		scrub.pan = rl.Vector2{0, 0}
		birdseye_dragging = false
		return
	}
	mx := max(0.0, (scrub.last_dw - scrub_preview_box.width) * 0.5)
	my := max(0.0, (scrub.last_dh - scrub_preview_box.height) * 0.5)
	scrub.pan.x = min(max(scrub.pan.x, -mx), mx)
	scrub.pan.y = min(max(scrub.pan.y, -my), my)
}

// ---------------------------------------------------------------------------
// Status line — "frame 14/30 · saved <name>" / errors (rebuilt only when a
// component changes; Clay's measure cache holds string pointers, so a fresh
// fmt.aprintf every frame would dangle — the gallery's status_text pattern).
// ---------------------------------------------------------------------------

scrub_status_text: string

update_scrub_status :: proc() {
	fresh := ""
	if vim_msg_timer > 0 {
		fresh = vim_msg // 04-11: transient toggle confirmation
	} else if scrub.status_error != "" {
		fresh = scrub.status_error
	} else if len(scrub.uniques) > 0 {
		frame_no := scrub.uniques[scrub.current_unique] + 1
		fresh = fmt.aprintf("frame %d/%d", frame_no, len(scrub.strip))
		if scrub.saved_name != "" {
			fresh = fmt.aprintf("%s · saved %s", fresh, scrub.saved_name)
		}
	} else if scrub.loading {
		fresh = "loading clip…" // existing branch — kept (the plan's snippet
		                         // predates it; dropping it would regress the
		                         // loading status line).
	} else {
		fresh = scrub_basename(scrub.clip_path)
	}
	if vim_mode && vim_msg_timer <= 0 {
		fresh = fmt.aprintf("%s · VIM", fresh) // decision 18: make the invisible mode visible
	}
	if fresh != scrub_status_text {
		scrub_status_text = fresh // previous string bounded-leaks (one per change)
	}
}

// Zoom-pill text (04-10, UIF-13): "NNN%" — percent of fit (scrub.zoom 1.0 =
// 100%). Same Clay-string discipline as scrub_status_text: rebuilt only when
// the value changes; previous string bounded-leaked by design. Text-only —
// no icon glyph.
zoom_pill_scrub_text: string

update_zoom_pill_scrub_text :: proc() {
	pct := int(math.round(scrub.zoom * 100.0))
	fresh := fmt.aprintf("%d%%", pct)
	if fresh != zoom_pill_scrub_text {
		zoom_pill_scrub_text = fresh
	}
}

// ---------------------------------------------------------------------------
// Element tree (names are the grep contract)
// ---------------------------------------------------------------------------

build_scrub :: proc(c: ^AppState) {
	ensure_scrub_clip(c)
	update_scrub_status()
	update_zoom_pill_scrub_text()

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
					textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(18)), wrapMode = .None,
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
				clay.TextStatic("Save", {textColor = clay_color(COLOR_BACKGROUND), fontSize = u16(ui(18))})
			}
		}

		// --- preview_area: current unique frame, letterboxed by the overlay ---
		if clay.UI(clay.ID("preview_area"))({
			layout = {sizing = {clay.SizingGrow(), clay.SizingGrow()}},
			custom = {customData = rawptr(&scrub_preview_payload)},
		}) {}

		// --- scrub_transform_bar (VFX-05, CONTEXT decision 12): always-visible
		// row between preview and filmstrip — rotate-left / rotate-right /
		// mirror / flip. Same bar vocabulary as the save_button row: dark-theme
		// Clay colors only, STATUS_H-scale chrome, COLOR_TILE_BG-family
		// background. Mirror/flip carry COLOR_ACCENT while the clip's stored
		// transform has the flag set; the rotate buttons are stateless (they
		// step).
		xform_t := transform_for(scrub.clip_path)
		mir_bg := COLOR_BAR
		if xform_t.mirror { mir_bg = COLOR_ACCENT }
		mir_fg := COLOR_TEXT
		if xform_t.mirror { mir_fg = COLOR_BACKGROUND }
		flip_bg := COLOR_BAR
		if xform_t.flip { flip_bg = COLOR_ACCENT }
		flip_fg := COLOR_TEXT
		if xform_t.flip { flip_fg = COLOR_BACKGROUND }
		if clay.UI(clay.ID("scrub_transform_bar"))({
			layout = {
				sizing = {clay.SizingGrow(), clay.SizingFixed(ui(f32(STATUS_H)))},
				childAlignment = {x = .Center, y = .Center},
				childGap = u16(ui(10)),
				padding = {left = u16(ui(10)), right = u16(ui(10))},
			},
			backgroundColor = clay_color(COLOR_TILE_BG),
		}) {
			if clay.UI(clay.ID("xform_rot_ccw"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(12)), right = u16(ui(12)), top = u16(ui(3)), bottom = u16(ui(3))}, childAlignment = {x = .Center, y = .Center}},
				backgroundColor = clay_color(COLOR_BAR),
			}) {
				clay.TextStatic("ROT CCW", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(16))})
			}
			if clay.UI(clay.ID("xform_rot_cw"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(12)), right = u16(ui(12)), top = u16(ui(3)), bottom = u16(ui(3))}, childAlignment = {x = .Center, y = .Center}},
				backgroundColor = clay_color(COLOR_BAR),
			}) {
				clay.TextStatic("ROT CW", {textColor = clay_color(COLOR_TEXT), fontSize = u16(ui(16))})
			}
			if clay.UI(clay.ID("xform_mirror"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(12)), right = u16(ui(12)), top = u16(ui(3)), bottom = u16(ui(3))}, childAlignment = {x = .Center, y = .Center}},
				backgroundColor = clay_color(mir_bg),
			}) {
				clay.TextStatic("MIRROR", {textColor = clay_color(mir_fg), fontSize = u16(ui(16))})
			}
			if clay.UI(clay.ID("xform_flip"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(12)), right = u16(ui(12)), top = u16(ui(3)), bottom = u16(ui(3))}, childAlignment = {x = .Center, y = .Center}},
				backgroundColor = clay_color(flip_bg),
			}) {
				clay.TextStatic("FLIP", {textColor = clay_color(flip_fg), fontSize = u16(ui(16))})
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
					if clay.UI(clay.ID_LOCAL("strip_frame", u32(slot)))({
						layout = {
							sizing = {clay.SizingFixed(ui(f32(STRIP_TILE_W))), clay.SizingFixed(ui(f32(DOT_ROW_H + 2 + STRIP_TILE_H)))},
							layoutDirection = .TopToBottom,
							childGap = u16(ui(2)),
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = clay_color(COLOR_TILE_BG),
					}) {
						// badge row — tilt label on EVERY tile (03-01 Task 2):
						// accent when the frame counts as level
						// (|tilt| ≤ LEVEL_BADGE_TILT_DEG), dim otherwise.
						// Labels come from strip_tilt_labels (rebuilt only on
						// clip change — Clay's measure cache holds pointers).
						if clay.UI(clay.ID_LOCAL("badge_row"))({
							layout = {
								sizing = {clay.SizingPercent(1.0), clay.SizingFixed(ui(f32(DOT_ROW_H)))},
								childAlignment = {x = .Right, y = .Center},
								childGap = u16(ui(3)),
								padding = {right = u16(ui(4))},
							},
						}) {
							// 04-04 (UIF-04, decision 17): the blue level dot —
							// accent-filled when the frame is level (badged by
							// level_badges: |tilt| ≤ 5°, ≤ 3 per clip), dim
							// otherwise. Same 8 px square vocabulary as the
							// pre-phase-03 badge_dot; the tilt label stays.
							badged := slot in scrub.badges
							dot_col := COLOR_TEXT_DIM
							if badged { dot_col = COLOR_ACCENT }
							if clay.UI(clay.ID_LOCAL("level_dot", u32(slot)))({
								layout = {sizing = {clay.SizingFixed(ui(8)), clay.SizingFixed(ui(8))}},
								backgroundColor = clay_color(dot_col),
							}) {}
							label := ""
							if slot < len(strip_tilt_labels) { label = strip_tilt_labels[slot] }
							col := COLOR_TEXT_DIM
							if math.abs(scrub.tilts[scrub.uniques[slot]]) <= LEVEL_BADGE_TILT_DEG {
								col = COLOR_ACCENT
							}
							clay.TextDynamic(label, {textColor = clay_color(col), fontSize = u16(ui(15)), wrapMode = .None})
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
			clay.TextDynamic(scrub_status_text, {textColor = clay_color(col), fontSize = u16(ui(17)), wrapMode = .None})
			// Zoom pill (04-10, UIF-13): grow spacer pushes it to the bar's
			// right end. Dark text on the accent hover fill keeps contrast;
			// idle is light text on COLOR_TILE_BG. Odin has no inline
			// if-expression — the precompute pattern above carries the plan's
			// values.
			if clay.UI(clay.ID_LOCAL("pill_spacer"))({layout = {sizing = {clay.SizingGrow(), clay.SizingFit()}}}) {}
			pill_bg := COLOR_TILE_BG
			pill_fg := COLOR_TEXT
			if zoom_pill_scrub_hover {
				pill_bg = COLOR_ACCENT
				pill_fg = rl.Color{18, 18, 18, 255}
			}
			if clay.UI(clay.ID("zoom_pill"))({
				layout = {sizing = {clay.SizingFit(), clay.SizingFit()}, padding = {left = u16(ui(4)), right = u16(ui(4)), top = u16(ui(4)), bottom = u16(ui(4))}},
				backgroundColor = clay_color(pill_bg),
			}) {
				clay.TextDynamic(zoom_pill_scrub_text, {
					textColor = clay_color(pill_fg),
					fontSize  = u16(ui(14)),
					wrapMode  = .None,
				})
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Transform step helpers (03-05): the transform bar's buttons and the scrub
// key map (app.odin) both converge here. Each helper reads the open clip's
// stored transform, applies the step, persists via set_transform (write-
// through to ~/.local/state/snappEdd/transforms.tsv), and invalidates
// scrub.textures so the strip re-renders immediately (set_transform signals
// the same teardown — the explicit call is idempotent and keeps the bar's
// contract visible at the call site).
// ---------------------------------------------------------------------------

transform_rotate :: proc(c: ^AppState, dir: int) {
	t := transform_for(scrub.clip_path)
	t.rotate90 += dir // set_transform normalizes mod 4 (CW quarter turns)
	set_transform(scrub.clip_path, t)
	invalidate_scrub_textures()
}

toggle_mirror :: proc(c: ^AppState) {
	t := transform_for(scrub.clip_path)
	t.mirror = !t.mirror
	set_transform(scrub.clip_path, t)
	invalidate_scrub_textures()
}

toggle_flip :: proc(c: ^AppState) {
	t := transform_for(scrub.clip_path)
	t.flip = !t.flip
	set_transform(scrub.clip_path, t)
	invalidate_scrub_textures()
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
	// UIF-02 (decision 17): only clamp to the upper bound when the content
	// actually overflows — with content narrower than the viewport the old
	// unconditional clamp made the bound negative and every scroll yanked
	// the strip left-of-origin (content shifts RIGHT on `k` in few-unique
	// clips like P1040503.MP4). Lower bound 0 wins for short strips.
	max_off := content_w - viewport_w
	if max_off > 0 && out > max_off { out = max_off }
	// Content narrower than the viewport: pin to origin so a stray positive
	// offset can never scroll a fitting strip sideways ("lower bound 0 wins
	// for short strips" — keeps the harness contract: clamp(±x) == 0).
	if max_off <= 0 { out = 0 }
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

// Middle-drag pan state (04-08, todo 14) — KisPanAction mirror (research
// §2.1): press inside the preview records the grab point + pan origin;
// every move translates pan 1:1 with the cursor (canvas follows the
// cursor); release restores the default cursor. Works at any zoom (at fit
// clamp_scrub_pan zeroes the pan, so the gesture is a harmless no-op).
middle_pan_active: bool = false
middle_pan_origin: rl.Vector2
middle_pan_grab:   rl.Vector2

// Zoom-lens state (04-09, todo 26 / decision 24): the magnifier lens is a
// DRAWN sprite (raylib primitives), not a custom cursor — raylib 6.2's
// SetMouseCursor only wraps GLFW standard cursors (libraylib disassembly:
// glfwCreateStandardCursor(enum + 0x36000)), so a magnifier glyph would need
// platform cursor code raylib does not expose. Drawing it is the
// research-endorsed route (research/gwenview-zoom-ux.md line 110).
// Trigger = ACTIVE Ctrl+wheel zoom gesture only (decision 24: "only during
// an active zoom gesture", "pointer/mouse devices only, never touch") — the
// timer is set by the Ctrl+wheel block and decays; pinch (touch) never sets
// it, so the lens is structurally mouse-only.
zoom_gesture_timer: f32 = 0.0 // seconds remaining of "gesture live" (set 0.35 per wheel step)
zoom_lens_alpha:    f32 = 0.0 // eased 0..1 — fades the lens in/out

// Bird's-eye drag state (04-09, decision 24) — press inside the navigator
// panel pans the main preview; the viewport square follows the cursor.
birdseye_dragging: bool = false

// Zoom-pill hover (04-10) — set by scrub_pointer_pass, read by the layout
// next frame (one frame of lag, invisible).
zoom_pill_scrub_hover: bool = false

// draw_scrub_overlays — per-frame lens bookkeeping + the bird's-eye call
// (Task 2). Called from draw_scrub_preview's zoom branch. `box` is the
// preview custom-command box; `mouse` the cursor; `tex` the drawn frame
// texture (full-res while zoomed).
draw_scrub_overlays :: proc(tex: rl.Texture2D, box: rl.Rectangle, mouse: rl.Vector2) {
	// Gesture timer decay (04-09).
	zoom_gesture_timer = max(0.0, zoom_gesture_timer - rl.GetFrameTime())

	// Lens live only during the active gesture with the cursor over the
	// preview (decision 24). Ease alpha ~12/s so it fades in on gesture
	// start and out on release.
	lens_on := zoom_gesture_timer > 0.0 && point_in_box(mouse, box)
	target: f32 = 0.0 // explicit f32 — bare 0.0 would be f64 (Odin default)
	if lens_on { target = 1.0 }
	zoom_lens_alpha += (target - zoom_lens_alpha) * min(1.0, rl.GetFrameTime() * 12.0)
	if zoom_lens_alpha < 0.01 { zoom_lens_alpha = 0.0 }

	if zoom_lens_alpha > 0.0 { draw_zoom_lens(tex, box, mouse, zoom_lens_alpha) }
}

// draw_zoom_lens — magnifier loupe drawn at the cursor (04-09, decision 24).
// Shows the frame region under the cursor at 2× the CURRENT drawn scale:
// drawn scale is scrub.last_dw / tex.width screen px per texel, the lens is
// 2r screen px wide, so the source window is r / drawn_scale texels wide.
// `alpha` fades the whole sprite. Drawn AFTER the preview scissor ends, so
// it is never clipped; its center is clamped on-screen so it stays whole.
draw_zoom_lens :: proc(tex: rl.Texture2D, box: rl.Rectangle, mouse: rl.Vector2, alpha: f32) {
	if alpha <= 0.0 { return }
	r := ui(36) // lens radius (ui-scaled — 04-03)

	// Frame top-left in screen coords (same formula as the zoom branch's dst).
	fl := box.x + box.width*0.5 + scrub.pan.x - scrub.last_dw*0.5
	ft := box.y + box.height*0.5 + scrub.pan.y - scrub.last_dh*0.5

	// Cursor → texel coords in `tex`.
	cx := (mouse.x - fl) / scrub.last_dw * f32(tex.width)
	cy := (mouse.y - ft) / scrub.last_dh * f32(tex.height)

	// Source window: 2× the drawn scale. drawn_scale = last_dw / tex.width
	// screen px per texel → window width in texels = (2r) / (2 * drawn_scale)
	// = r * tex.width / last_dw. Guard against last_dw == 0 (first frame).
	sw := r * f32(tex.width) / max(scrub.last_dw, 1.0)
	sh := r * f32(tex.height) / max(scrub.last_dh, 1.0)
	src := rl.Rectangle{cx - sw*0.5, cy - sh*0.5, sw, sh}

	// Keep the lens center on-screen (margin for the handle at 45°).
	lx := min(max(mouse.x, r + 4), f32(rl.GetScreenWidth()) - r - 24)
	ly := min(max(mouse.y, r + 4), f32(rl.GetScreenHeight()) - r - 24)

	// Dark translucent fill so the lens reads over bright frames.
	rl.DrawCircleV(rl.Vector2{lx, ly}, r, rl.Color{10, 10, 10, u8(140 * alpha)})
	// Magnified content, scissored to the lens bounding box.
	rl.BeginScissorMode(i32(lx - r), i32(ly - r), i32(r*2), i32(r*2))
	rl.DrawTexturePro(tex, src, rl.Rectangle{lx - r, ly - r, r*2, r*2}, rl.Vector2{0, 0}, 0, rl.Color{255, 255, 255, u8(220 * alpha)})
	rl.EndScissorMode()
	// Ring + handle at 45°.
	rl.DrawCircleLinesEx(rl.Vector2{lx, ly}, r, ui(2.5), rl.Color{220, 220, 220, u8(230 * alpha)})
	hd := rl.Vector2{r*0.7071, r*0.7071}
	rl.DrawLineEx(rl.Vector2{lx + hd.x, ly + hd.y}, rl.Vector2{lx + hd.x*1.9, ly + hd.y*1.9}, ui(4), rl.Color{220, 220, 220, u8(230 * alpha)})
	// Crosshair at the lens center marks the exact pixel of interest.
	rl.DrawLineEx(rl.Vector2{lx - 4, ly}, rl.Vector2{lx + 4, ly}, 1, rl.Color{220, 220, 220, u8(160 * alpha)})
	rl.DrawLineEx(rl.Vector2{lx, ly - 4}, rl.Vector2{lx, ly + 4}, 1, rl.Color{220, 220, 220, u8(160 * alpha)})
}

// draw_birdseye — corner navigator (04-09, decision 24): shown whenever
// scrub.zoom > 1.0. Translucent panel + full-frame thumbnail + viewport
// square in COLOR_ACCENT marking the visible region. Dragging the panel
// pans (Task 3).
draw_birdseye :: proc(box: rl.Rectangle) {
	t := strip_texture(scrub.current_unique)
	if t == nil { return }
	tex := t.?

	// Thumbnail geometry — bottom-right corner of the preview area.
	tw := ui(f32(BIRD_EYE_W))
	th := tw * f32(tex.height) / f32(tex.width)
	tx := box.x + box.width - tw - ui(f32(BIRD_EYE_MARGIN))
	ty := box.y + box.height - th - ui(f32(BIRD_EYE_MARGIN))
	panel := rl.Rectangle{tx, ty, tw, th}

	// Panel background (translucent dark) + full-frame thumbnail. The strip
	// texture has the frame's aspect, so the letterbox is effectively exact.
	rl.DrawRectangleRec(panel, rl.Color{18, 18, 18, u8(BIRD_EYE_ALPHA)})
	sc := min(tw/f32(tex.width), th/f32(tex.height))
	dw := f32(tex.width)*sc
	dh := f32(tex.height)*sc
	dst := rl.Rectangle{tx + (tw - dw)*0.5, ty + (th - dh)*0.5, dw, dh}
	src := rl.Rectangle{0, 0, f32(tex.width), f32(tex.height)}
	rl.DrawTexturePro(tex, src, dst, rl.Vector2{0, 0}, 0, rl.WHITE)

	// Viewport square — the visible preview window mapped into the thumbnail.
	// Frame top-left in screen coords (same formula as draw_zoom_lens).
	if scrub.last_dw > 0 && scrub.last_dh > 0 {
		fl := box.x + box.width*0.5 + scrub.pan.x - scrub.last_dw*0.5
		ft := box.y + box.height*0.5 + scrub.pan.y - scrub.last_dh*0.5
		vx0 := (box.x - fl) / scrub.last_dw * dw
		vy0 := (box.y - ft) / scrub.last_dh * dh
		vw := box.width / scrub.last_dw * dw
		vh := box.height / scrub.last_dh * dh
		// Clamp into the thumbnail rect.
		vx0 = min(max(vx0, dst.x), dst.x + dw)
		vy0 = min(max(vy0, dst.y), dst.y + dh)
		vw = min(vw, dst.x + dw - vx0)
		vh = min(vh, dst.y + dh - vy0)
		rl.DrawRectangleLinesEx(rl.Rectangle{vx0, vy0, vw, vh}, ui(2), COLOR_ACCENT)
	}
	rl.DrawRectangleLinesEx(panel, 1, rl.Color{220, 220, 220, 90})
}

// birdseye_panel_rect — the navigator panel's screen rect, derived from the
// preview box exactly as draw_birdseye draws it (04-09). Width 0 when the
// bird's-eye is not showing (zoom ≤ 1.0 or no strip texture) so callers skip.
birdseye_panel_rect :: proc(box: rl.Rectangle) -> rl.Rectangle {
	if scrub.zoom <= 1.0 { return rl.Rectangle{} }
	t := strip_texture(scrub.current_unique)
	if t == nil { return rl.Rectangle{} }
	tex := t.?
	tw := ui(f32(BIRD_EYE_W))
	th := tw * f32(tex.height) / f32(tex.width)
	return rl.Rectangle{
		box.x + box.width - tw - ui(f32(BIRD_EYE_MARGIN)),
		box.y + box.height - th - ui(f32(BIRD_EYE_MARGIN)),
		tw, th,
	}
}

scrub_pointer_pass :: proc(c: ^AppState, commands: clay.ClayArray(clay.RenderCommand)) {
	if palette_open { return } // 04-11: the palette overlay eats pointer input
	if c.view != .Scrub { birdseye_dragging = false; return }
	mouse := rl.GetMousePosition()
	button_down := rl.IsMouseButtonDown(.LEFT)

	// Zoom-pill hover (04-10).
	zoom_pill_scrub_hover = false
	for i := i32(0); i < commands.length; i += 1 {
		cmd := commands.internalArray[i]
		if cmd.id == clay.ID("zoom_pill").id {
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			if point_in_box(mouse, box) { zoom_pill_scrub_hover = true }
			break
		}
	}

	// Buttons hit-tested by element id (works in every view — same pattern
	// as the gallery's open_button / pick_folder_btn).
	if rl.IsMouseButtonReleased(.LEFT) {
		for i := i32(0); i < commands.length; i += 1 {
			cmd := commands.internalArray[i]
			box := rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			if cmd.id == clay.ID("save_button").id && point_in_box(mouse, box) {
				scrub_save_current(c)
			}
			if cmd.id == clay.ID("zoom_pill").id && point_in_box(mouse, box) {
				unwind_scrub_zoom() // UIF-13: reset to fit — same path Esc uses
			}
			// Transform bar (03-05 Task 1) — same id + point_in_box pattern.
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

	// --- VFX-06 zoom inputs (03-06 Task 1): preview-area rect, Ctrl+wheel,
	// two-finger pinch, drag-pan. Runs before the filmstrip handling so a
	// live pinch can suppress the strip's drag-scroll mid-gesture.
	preview_box := rl.Rectangle{}
	for i := i32(0); i < commands.length; i += 1 {
		cmd := commands.internalArray[i]
		if cmd.commandType != .Custom { continue }
		payload_ptr := cmd.renderData.custom.customData
		if payload_ptr == nil { continue }
		if (^i32)(payload_ptr)^ != SCRUB_PAYLOAD_MAGIC { continue }
		if (^ScrubPayload)(payload_ptr).slot == -1 {
			preview_box = rl.Rectangle{cmd.boundingBox.x, cmd.boundingBox.y, cmd.boundingBox.width, cmd.boundingBox.height}
			break
		}
	}
	scrub_preview_box = preview_box
	in_preview := point_in_box(mouse, preview_box)

	// Ctrl+wheel — Krita direction (04-08, todo 14): wheel UP = zoom IN
	// (research/krita-wheel-zoom-pan.md §1.1), anchored at the cursor —
	// the content point under the pointer stays put (§1.4).
	if rl.IsKeyDown(.LEFT_CONTROL) && in_preview {
		if wheel := rl.GetMouseWheelMove(); wheel != 0 {
			set_scrub_zoom_at(scrub.zoom * math.pow(1.25, wheel), mouse)
			zoom_gesture_timer = 0.35 // lens trigger (04-09, decision 24)
		}
	}

	// Shift+wheel — GIMP axis swap (04-08, todo 14; research/gimp-shift-wheel-
	// scroll.md §1-2): vertical wheel motion pans horizontally while zoomed.
	// Ctrl is checked first (Ctrl+Shift+wheel still zooms). Step is
	// viewport-relative like GIMP's scroll_unit (min(page/2, page^(2/3)) —
	// here simply preview-width/3, clamped by clamp_scrub_pan).
	if rl.IsKeyDown(.LEFT_SHIFT) && !rl.IsKeyDown(.LEFT_CONTROL) && in_preview && scrub.zoom > 1.0 {
		if wheel := rl.GetMouseWheelMove(); wheel != 0 {
			step := min(scrub_preview_box.width/3.0, math.pow(scrub_preview_box.width, 2.0/3.0))
			// Wheel up pans left (content moves right) — the GIMP 2.10
			// UP→LEFT swap direction (research §1, 2.10 comparison).
			scrub.pan.x += wheel * step
			clamp_scrub_pan()
		}
	}

	// Two-point pinch (touch) — manual: track the inter-point distance and
	// scale zoom by new_dist / prev_dist (prev rides in session state,
	// scrub.pinch_dist). Inside the preview area the gesture suppresses
	// drag-pan and filmstrip drag-scroll; outside it, nothing zooms.
	if rl.GetTouchPointCount() >= 2 {
		p0 := rl.GetTouchPosition(0)
		p1 := rl.GetTouchPosition(1)
		dx, dy := p1.x - p0.x, p1.y - p0.y
		dist := math.sqrt(dx*dx + dy*dy)
		if point_in_box(p0, preview_box) && point_in_box(p1, preview_box) {
			pinch_active = true
			if scrub.pinch_dist > 0 && dist > 0 {
				// Anchor at the gesture midpoint (04-08, todo 14).
				mid := rl.Vector2{(p0.x + p1.x)*0.5, (p0.y + p1.y)*0.5}
				set_scrub_zoom_at(scrub.zoom * dist / scrub.pinch_dist, mid)
			}
			scrub.pinch_dist = dist
		} else {
			scrub.pinch_dist = 0
		}
	} else {
		scrub.pinch_dist = 0 // gesture ended (or never two points)
	}

	// Drag-pan — while zoom > 1.0, a left-drag inside the preview area moves
	// pan (screen px), clamped so the frame edges cannot be dragged past the
	// preview area beyond fit (clamp_scrub_pan against the drawn size).
	if scrub.zoom > 1.0 && !pinch_active && !birdseye_dragging && rl.IsMouseButtonDown(.LEFT) && in_preview {
		if d := rl.GetMouseDelta(); d.x != 0 || d.y != 0 {
			scrub.pan.x += d.x
			scrub.pan.y += d.y
			clamp_scrub_pan()
		}
	}

	// Middle-drag pan (04-08, todo 14) — Krita's KisPanAction (research §2.1):
	// pan translates 1:1 with the cursor; the standard grabbing hand shows
	// during the gesture. raylib's SetMouseCursor(.POINTING_HAND) IS the GLFW
	// standard hand — libraylib maps enum+0x36000 to glfwCreateStandardCursor
	// (disassembly of libraylib-6.2 SetMouseCursor @ 0x4c4f0; POINTING_HAND=4
	// → 0x36004 = GLFW_POINTING_HAND_CURSOR, glfw3.h:1212/1287). No GLFW
	// import needed.
	if rl.IsMouseButtonPressed(.MIDDLE) && in_preview {
		middle_pan_active = true
		middle_pan_origin = scrub.pan
		middle_pan_grab = mouse
		rl.SetMouseCursor(.POINTING_HAND)
	}
	if middle_pan_active {
		if rl.IsMouseButtonDown(.MIDDLE) {
			d := rl.GetMouseDelta()
			scrub.pan.x = middle_pan_origin.x + (mouse.x - middle_pan_grab.x)
			scrub.pan.y = middle_pan_origin.y + (mouse.y - middle_pan_grab.y)
			clamp_scrub_pan()
		} else {
			// Release (even outside the window — IsMouseButtonDown is false):
			// end the gesture, restore the arrow.
			middle_pan_active = false
			rl.SetMouseCursor(.DEFAULT)
		}
	}

	// Bird's-eye drag-to-pan (04-09, decision 24): press inside the navigator
	// panel → pan so the grabbed content point centers in the preview; drag
	// keeps panning. The grab point maps thumbnail → frame-normalized → pan.
	be := birdseye_panel_rect(preview_box)
	if be.width > 0 {
		if rl.IsMouseButtonPressed(.LEFT) && point_in_box(mouse, be) {
			birdseye_dragging = true
		}
		if birdseye_dragging {
			if rl.IsMouseButtonDown(.LEFT) {
				if t := strip_texture(scrub.current_unique); t != nil {
					tex := t.?
					sc := min(be.width/f32(tex.width), be.height/f32(tex.height))
					dw := f32(tex.width)*sc
					dh := f32(tex.height)*sc
					ix := be.x + (be.width - dw)*0.5 // thumbnail image origin
					iy := be.y + (be.height - dh)*0.5
					fx := min(max((mouse.x - ix) / dw, 0.0), 1.0) // 0..1 across frame
					fy := min(max((mouse.y - iy) / dh, 0.0), 1.0)
					// Center that frame point in the preview: pan = -(f-0.5)*drawn.
					if scrub.last_dw > 0 && scrub.last_dh > 0 {
						scrub.pan.x = -(fx - 0.5) * scrub.last_dw
						scrub.pan.y = -(fy - 0.5) * scrub.last_dh
						clamp_scrub_pan()
					}
				}
			} else {
				birdseye_dragging = false
			}
		}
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
		if button_down && !pinch_active { // a live pinch suppresses strip drag-scroll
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
		if scrub_press_slot >= 0 && hovered_slot == scrub_press_slot && !drag_moved && !pinch_active {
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

// scrub_jump_level (04-04, UIF-05, decision 20): jump to the previous (dir < 0)
// / next (dir > 0) LEVEL frame relative to current_unique. Badged frames are
// the level_badges contract (|tilt| ≤ LEVEL_BADGE_TILT_DEG, ≤ 3 per clip) —
// every badged frame is a unique by construction (level_badges iterates the
// uniq slice, src/frames.odin:249), so slot comparison is direct. No wrap:
// at the ends the key is a no-op. Always active — decision 20 explicitly does
// NOT gate this behind vim mode.
scrub_jump_level :: proc(dir: int) {
	if len(scrub.uniques) == 0 { return }
	slots: [dynamic]int
	for slot := 0; slot < len(scrub.uniques); slot += 1 {
		if scrub.badges != nil && scrub.uniques[slot] in scrub.badges {
			append(&slots, slot)
		}
	}
	defer delete(slots)
	if len(slots) == 0 { return }
	if dir < 0 {
		// Last badged slot strictly before current.
		target := -1
		for s in slots {
			if s < scrub.current_unique { target = s }
		}
		if target >= 0 { scrub_set_current(target) }
	} else {
		// First badged slot strictly after current.
		for s in slots {
			if s > scrub.current_unique { scrub_set_current(s); break }
		}
	}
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
// inside preview_area. While zoomed (VFX-06, 03-06 Task 2) the letterbox
// path switches to the lazy full-res texture instead of the 720 px strip:
// the frame is centered in preview_area plus pan, dest = fit-size × zoom,
// and the effective scale is clamped so the draw never exceeds 1 screen px
// per texel — beyond native resolution (research set E: fit draws ~924–1344
// px from native 3504, so ≈2.6–3.8× before camera-limited pixelation) the
// zoom clamps to the native bound instead of magnifying blur. The filmstrip
// keeps drawing 720 px strip textures as today — the full-res slot is
// zoom-view-only.
draw_scrub_preview :: proc(c: ^AppState, box: rl.Rectangle) {
	if len(scrub.uniques) == 0 {
		// 04-02: strip still decoding — show the frame-0 placeholder
		// (letterboxed, transform applied at upload) or the neutral box.
		if scrub.f0_tex.id != 0 {
			tex := scrub.f0_tex
			sc := min(box.width/f32(tex.width), box.height/f32(tex.height))
			dw, dh := f32(tex.width)*sc, f32(tex.height)*sc
			dst := rl.Rectangle{box.x + (box.width - dw)/2, box.y + (box.height - dh)/2, dw, dh}
			src := rl.Rectangle{0, 0, f32(tex.width), f32(tex.height)}
			rl.BeginScissorMode(i32(box.x), i32(box.y), i32(box.width), i32(box.height))
			rl.DrawTexturePro(tex, src, dst, rl.Vector2{0, 0}, 0, rl.WHITE)
			rl.EndScissorMode()
		} else {
			rl.DrawRectangleRec(box, COLOR_PLACEHOLDER)
		}
		return
	}
	if scrub.zoom > 1.0 {
		if t := ensure_fullres(c); t != nil {
			tex := t.?
			sc := min(box.width/f32(tex.width), box.height/f32(tex.height))
			if sc > 0 {
				// Effective scale: fit × zoom, clamped to ≤ 1 screen px per
				// texel (never below fit, never past the native bound).
				eff := min(scrub.zoom, max(1.0/sc, 1.0))
				scrub.last_dw = f32(tex.width) * sc * eff
				scrub.last_dh = f32(tex.height) * sc * eff
				clamp_scrub_pan() // pan clamps against the drawn frame edges
				dw, dh := scrub.last_dw, scrub.last_dh
				cx := box.x + box.width*0.5 + scrub.pan.x
				cy := box.y + box.height*0.5 + scrub.pan.y
				dst := rl.Rectangle{cx - dw*0.5, cy - dh*0.5, dw, dh}
				src := rl.Rectangle{0, 0, f32(tex.width), f32(tex.height)}
				// Scissored to preview_area — a zoomed frame must never bleed
				// over the transform bar or filmstrip.
				rl.BeginScissorMode(i32(box.x), i32(box.y), i32(box.width), i32(box.height))
				rl.DrawTexturePro(tex, src, dst, rl.Vector2{0, 0}, 0, rl.WHITE)
				rl.EndScissorMode()
				// Zoom feedback (04-09): magnifier lens during the Ctrl+wheel
				// gesture; bird's-eye navigator whenever zoomed in.
				draw_scrub_overlays(tex, box, rl.GetMousePosition())
				draw_birdseye(box)
				return
			}
		} else {
			// Full-res decode failed — unwind instead of retrying every frame;
			// the status line carries the error ("save feedback = status line").
			unwind_scrub_zoom()
			scrub.status_error = fmt.aprintf("zoom: full-res decode failed (%s)", scrub_basename(scrub.clip_path))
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
	// Fit-branch drawn size (04-08): the anchor math in set_scrub_zoom_at
	// needs a valid "before" geometry even when zooming in from fit — the
	// zoom branch writes these every frame while zoom > 1.0.
	scrub.last_dw = dw
	scrub.last_dh = dh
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
	sz := ui(17) // output-field text size — caret ty math reads the same var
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

	// 3b. VFX-05 (03-04 Task 2): bake the clip's stored transform into the
	// decoded pixels BEFORE the JPEG encode, so the saved file carries the
	// orientation in its pixels. The lifted PANA APP1 is spliced as-is
	// downstream with Orientation left at 1/absent — never bake pixels AND
	// write a non-1 tag (that double-rotates; research set D finding 3).
	if t := transform_for(scrub.clip_path); !transform_is_identity(t) {
		trgb, new_w, new_h := transform_frame_rgb(frame.rgb, int(frame.width), int(frame.height), t)
		delete(frame.rgb)
		frame.rgb = trgb
		frame.width = i32(new_w)
		frame.height = i32(new_h)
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