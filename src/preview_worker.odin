package app

// Preview worker (04-02, UIF-03): background whole-clip decode so the scrub
// view never blocks the main thread on decode_clip_preview (measured
// 1.36-1.62 s per GF9 clip, 04-RESEARCH Q1). Mirrors thumb_worker
// (src/photos.odin) — one worker thread, mutex + cond, main-thread collect —
// with a single request slot instead of a queue: the newest requested clip
// REPLACES any pending one, so rapid clip navigation never decodes stale
// clips. Each slot delivers up to two results: a frame-0 placeholder strip
// first (visible within ~0.2 s), then the full preview strip (~1.4 s).
//
// Ownership: the worker allocates the []Frame buffers under the worker
// thread's context; preview_worker_collect frees or caches them on the main
// thread (upload/cache/evict are main-thread-only, the app's GL contract).

import "core:fmt"
import "core:sync"
import "core:thread"

PreviewResult :: struct {
	path:   string,   // aliases the request path (session-stable, never freed here)
	frames: []Frame,  // worker-allocated; main thread owns it after collect
	ok:     bool,     // false = decode failed (frames is nil)
	is_f0:  bool,     // true = frame-0 placeholder, false = full preview strip
}

preview_worker :: struct {
	mutex:   sync.Mutex,
	cond:    sync.Cond,
	want:    string,       // latest requested clip path ("" = none pending)
	quit:    bool,
	running: bool,
	done:    [dynamic]PreviewResult,
}

pw: preview_worker

// frame0_preview — the placeholder strip: frame 0 at SCRUB_PREVIEW_W.
// decode_frame_full is native-res (~200 ms for GF9), so scale_box brings it
// to strip width — same shape the worker's full-clip decode produces.
frame0_preview :: proc(path: string) -> ([]Frame, string) {
	frame, err := decode_frame_full(path, 0)
	if err != "" { return nil, err }
	defer delete(frame.rgb)
	rgba, w, h := scale_box(frame.rgb, frame.width, frame.height, 3, SCRUB_PREVIEW_W)
	// (make, not a slice literal — this Odin build rejects stack compound
	// literals escaping a multi-return)
	frames := make([]Frame, 1)
	frames[0] = Frame{width = w, height = h, rgb = rgba}
	return frames, ""
}

preview_worker_loop :: proc() {
	served_f0 := ""   // path whose placeholder has been delivered
	served_clip := "" // path whose full strip has been delivered
	sync.mutex_lock(&pw.mutex)
	for !pw.quit {
		// Wait for a slot whose work is not done yet.
		for pw.want == "" || (pw.want == served_f0 && pw.want == served_clip) {
			if pw.quit { sync.mutex_unlock(&pw.mutex); return }
			sync.cond_wait(&pw.cond, &pw.mutex)
		}
		want := pw.want
		sync.mutex_unlock(&pw.mutex)

		// Phase 1 — frame-0 placeholder (skip when already served).
		if want != served_f0 {
			frames, _ := frame0_preview(want)
			sync.mutex_lock(&pw.mutex)
			append(&pw.done, PreviewResult{path = want, frames = frames, ok = frames != nil, is_f0 = true})
			served_f0 = want
			sync.cond_signal(&pw.cond)
			sync.mutex_unlock(&pw.mutex)
		}
		// Phase 2 — the full preview strip (skip when already served).
		if pw.want == want && want != served_clip {
			frames, err := decode_clip_preview(want, SCRUB_PREVIEW_W)
			if err != "" { frames = nil }
			sync.mutex_lock(&pw.mutex)
			append(&pw.done, PreviewResult{path = want, frames = frames, ok = frames != nil, is_f0 = false})
			served_clip = want
			sync.cond_signal(&pw.cond)
			sync.mutex_unlock(&pw.mutex)
		}
	}
	sync.mutex_unlock(&pw.mutex)
}

// preview_request — set the worker's single slot to path. Any pending (not
// yet started) work for a different path is replaced — the coalescing that
// keeps rapid navigation from decoding stale clips.
preview_request :: proc(path: string) {
	sync.mutex_lock(&pw.mutex)
	pw.want = path
	sync.cond_signal(&pw.cond)
	sync.mutex_unlock(&pw.mutex)
}

// preview_worker_start / preview_worker_stop — same shape as
// thumb_worker_start / thumb_worker_stop (src/photos.odin): destroy
// joins the thread; the done list is drained and its buffers freed. The
// `want` string aliases session state — nothing to free.
preview_worker_start :: proc() {
	if pw.running { return }
	pw.quit = false
	pw.running = true
	_ = thread.create_and_start(preview_worker_loop, nil, .Normal, false, "preview_worker")
}

preview_worker_stop :: proc() {
	if !pw.running { return }
	sync.mutex_lock(&pw.mutex)
	pw.quit = true
	sync.cond_broadcast(&pw.cond)
	sync.mutex_unlock(&pw.mutex)
	// The worker thread handle is not joined (create_and_start with
	// self_cleanup false keeps it alive); the quit flag + broadcast ends the
	// loop and process exit reclaims the rest — same teardown discipline as
	// the frame loop's defers.
	for r in pw.done {
		if len(r.frames) > 0 {
			for i := 0; i < len(r.frames); i += 1 { delete(r.frames[i].rgb) }
			delete(r.frames)
		}
	}
	delete(pw.done)
	pw.done = {}
	pw.want = ""
	pw.running = false
}

// preview_worker_collect — drain finished worker results ON THE MAIN THREAD:
// results for a path the scrub view no longer shows are freed; the current
// clip's placeholder uploads to the f0 slot; the current clip's full strip
// enters the preview cache (04-01 eviction) and initializes the session
// (scrub_strip_ready). Cache mutation + GL upload stay main-thread.
preview_worker_collect :: proc(c: ^AppState) {
	sync.mutex_lock(&pw.mutex)
	batch := pw.done
	pw.done = {}
	sync.mutex_unlock(&pw.mutex)
	for r in batch {
		if c.view != .Scrub || r.path != c.scrub_path || scrub.clip_path != r.path {
			// Stale (user navigated away mid-decode): free and drop.
			if len(r.frames) > 0 {
				for i := 0; i < len(r.frames); i += 1 { delete(r.frames[i].rgb) }
				delete(r.frames)
			}
			continue
		}
		if !r.ok {
			scrub.loading = false
			if r.is_f0 {
				scrub.status_error = fmt.aprintf("decode failed: %s", scrub_basename(r.path))
			}
			continue
		}
		if r.is_f0 {
			// Placeholder: apply the clip's stored transform (decision-26
			// parity), upload into the f0 slot. The strip supersedes it on
			// arrival; clip change releases it.
			rgba, tw, th := scale_box(r.frames[0].rgb, r.frames[0].width, r.frames[0].height, 3, r.frames[0].width)
			if t := transform_for(r.path); !transform_is_identity(t) {
				trgba, nw, nh := transform_frame_rgb(rgba, int(tw), int(th), t)
				delete(rgba)
				rgba, tw, th = trgba, i32(nw), i32(nh)
			}
			tex := upload_rgba_texture(rgba, tw, th)
			delete(rgba)
			for i := 0; i < len(r.frames); i += 1 { delete(r.frames[i].rgb) }
			delete(r.frames)
			if tex.id != 0 {
				release_scrub_f0()
				scrub.f0_tex = tex
			}
		} else {
			// Full strip: into the cache (eviction inside), then session init.
			preview_cache_insert(&preview_cache, r.path, r.frames)
			if _, ok := preview_cache_get(&preview_cache, r.path); ok {
				scrub_strip_ready(c)
			}
		}
	}
	delete(batch)
}