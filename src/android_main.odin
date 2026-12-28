#+build linux:android
package app

// Android bootstrap (01-06 Task 1) — built only for the android subtarget.
//
// Runs under Odin's native_app_glue: importing it exports the
// ANativeActivity_onCreate entry point the bundled OdinActivity calls, and
// `main` (src/main.odin) then runs on a looper thread of its own, dispatching
// here. The raylib window loop in main.odin is Linux-only — raylib's android
// backend owns its own activity lifecycle, which Odin's bundled OdinActivity
// does not expose — so the on-device render path is carried into the 01-06
// Task 3 smoke. What this bootstrap proves on-device: the library loads, the
// activity runs, and the bundled ffmpeg decode FFI works (Task 3's logcat
// check drives decode_clip_preview against an adb-pushed test clip).

import "core:log"
import "core:os"
import "core:sys/android"
import glue "core:sys/android/native_app_glue"

// Task 3's on-device FFI check: the app's external files dir (adb-pushable
// without run-as on API 29+) and the private files dir (cwd) are probed for
// a test clip; when present, decode_clip_preview runs against it and the
// frame count lands in logcat (tag `snappEdd`).
test_clip_paths :: []string{
	"/storage/emulated/0/Android/data/org.snappEdd.snapped/files/test.MP4",
	"test.MP4",
}

probe_decode :: proc() {
	for p in test_clip_paths {
		if _, err := os.stat(p, context.temp_allocator); err != nil { continue }
		frames, derr := decode_clip_preview(p, 64)
		if derr != "" {
			log.errorf("decode probe %s: %v", p, derr)
		} else {
			log.infof("decode probe %s: %d frames", p, len(frames))
			for i in 0..<len(frames) { delete(frames[i].rgb) }
			delete(frames)
		}
		return
	}
	log.info("decode probe: no test.MP4 in the app files dirs (adb push one, then relaunch)")
}

android_main :: proc() {
	context.logger = log.create_console_logger(ident="snappEdd")
	log.infof("snappEdd android starting, args=%v", os.args)

	app := glue.app()
	app.onAppCmd = proc(app: ^glue.android_app, cmd: i32) {
		switch cmd {
		case glue.APP_CMD_INIT_WINDOW:
			log.infof("window created: %dx%d",
				android.ANativeWindow_getWidth(app.window),
				android.ANativeWindow_getHeight(app.window))
			probe_decode()
		case glue.APP_CMD_TERM_WINDOW:
			log.info("window destroyed")
		case glue.APP_CMD_DESTROY:
			log.info("activity destroying")
		}
	}

	for app.destroyRequested == 0 {
		source: ^glue.android_poll_source
		if android.ALooper_pollOnce(-1, nil, nil, (^rawptr)(&source)) >= 0 && source != nil {
			source.process(app, source)
		}
	}
	log.info("android main returns")
}