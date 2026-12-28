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