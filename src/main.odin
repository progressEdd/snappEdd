package app

// snappEdd main loop (01-04): window + 60 fps + the per-frame pipeline
// pointer → input → Clay layout → pointer pass (hover/click/scroll) → draw.
//
// Dev hook: `snappEdd <folder>` opens the folder directly (skips the folder
// prompt) — used by the 01-04 task verifies before the typed-path picker
// (Task 4) existed. The shipping entry point is the prompt screen.
//
// Dev hook: SNAPPEDD_SHOT=<path> saves one framebuffer screenshot after the
// first fully-drawn frames and exits — lets the 01-04 task verifies capture
// the gallery on boxes with no synthetic-input or compositor screenshot
// tooling (spectacle returns black surfaces under this Wayland session).

import libc "core:c/libc"
import "core:os"

import rl "vendor:raylib"

// Android entry (01-06): the android subtarget runs the app through
// core:sys/android/native_app_glue — src/android_main.odin (built only for
// linux:android) exports the ANativeActivity_onCreate entry point the
// bundled OdinActivity calls, and `main` then runs on a looper thread of its
// own. The raylib window loop below is the Linux path.

main :: proc() {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		android_main()
		return
	}

	// raylib forces GLFW_RESIZABLE=FALSE when this flag is unset — the window
	// was non-resizable by omission (todo 04 root cause). Must precede
	// InitWindow. SetConfigFlags accumulates. This Odin build rejects both the
	// cast form `rl.ConfigFlags(rl.ConfigFlag.WINDOW_RESIZABLE)` and the member
	// form `rl.ConfigFlags.WINDOW_RESIZABLE` — only the bit_set literal
	// `{ .WINDOW_RESIZABLE }` compiles, so that is the spelling kept here.
	// 04-03 (UIF-01, decision 19): WINDOW_HIGHDPI makes GLFW report the
	// display's content scale through GetWindowScaleDPI() — without it the
	// window is scale-agnostic and detect_ui_scale lands at 1.0 on HiDPI
	// displays. Same bit_set-literal spelling rule as WINDOW_RESIZABLE
	// (cast and member forms do not compile in this Odin build).
	rl.SetConfigFlags(rl.ConfigFlags{ .WINDOW_RESIZABLE, .WINDOW_HIGHDPI })

	rl.InitWindow(1280, 800, "snappEdd")

	// VFX-02: the ONE font for the whole app — must load after InitWindow,
	// raylib font loading requires the GL context.
	app_font = load_app_font()

	rl.SetWindowMinSize(640, 400)
	rl.SetTargetFPS(60)
	defer rl.CloseWindow()
	rl.SetExitKey(rl.KeyboardKey.KEY_NULL) // Esc is Backspace-to-gallery / scrub-back, never "quit"

	// 02-04: detect the display's content scale once, before Clay boots —
	// every layout constant routes through ui() (Android keeps 1.0: it
	// returns above; density scaling is banked, not this phase).
	ui_scale = detect_ui_scale()

	init_clay_app(1280, 800)
	defer shutdown_clay_app()

	// Thumb decode worker (02-03): ffmpeg/stb decode + downscale off the
	// render thread; per-frame collect below uploads finished textures.
	thumb_worker_start()
	defer thumb_worker_stop()

	// Preview worker (04-02): whole-clip scrub decode off the render thread.
	preview_worker_start()
	defer preview_worker_stop()

	// Initial state: home page (04-12, UIF-16 — decision 22), prompt_path still
	// prefilled with the last-used folder for the typed-path picker.
	state.view = .Home
	state.tile_w = ui(f32(ZOOM_DEFAULT))
	state.selected_index = -1
	if last := load_prefs_last_folder(); last != "" {
		state.prompt_path = last
	}
	// VFX-05 (03-04 Task 1): per-clip transform state loads once at startup,
	// before the first folder scan — entries whose file went missing or whose
	// size/mtime drifted are pruned here (src/transforms.odin).
	transforms_load()
	// Dev hook: explicit folder on the command line opens straight into the
	// gallery (task verifies; the prompt remains the shipping path).
	if len(os.args) > 1 {
		if err := open_folder(&state, os.args[1]); err != "" {
			state.view = .FolderPrompt
			state.prompt_error = err
			state.prompt_path = os.args[1]
		}
	}

	shot_c := libc.getenv("SNAPPEDD_SHOT")
	frame := 0
	for !rl.WindowShouldClose() {
		// 03-03 Task 2: one frame counter for the whole frame — build_gallery
		// emit-stamps with it, evict_thumbs_beyond_cap reads it.
		state.frame_count += 1

		apply_window_size()

		// 1. feed raylib mouse/keyboard state into Clay's hit-test grid
		mouse := rl.GetMousePosition()
		update_clay_pointer(mouse, rl.IsMouseButtonDown(.LEFT))

		// 2. keyboard input map (gallery / prompt / scrub)
		handle_input(&state)
		if state.quit { break } // 04-11: palette "quit"

		// 3. clay layout for the current view
		commands := clay_begin_frame(&state)

		// 3b. overlay scrollbars (04-13): hover/drag/geometry solved BEFORE the
		// pointer passes so their guards read fresh drag state on the press frame.
		update_overlay_scrollbars(&state)

		// 4. pointer pass: hover / click / slider drag / wheel + drag scroll
		//    (needs this frame's render commands; mutates state the draw pass
		//    consumes). Scroll is app-owned — no Clay_UpdateScrollContainers:
		//    grid_scroll_y rides in through clip.childOffset instead.
		gallery_pointer_pass(&state, commands)

		// 4b. drain finished thumb decodings (02-03): upload on the main
		//     thread (GL context lives here) into the LRU cache.
		thumb_worker_collect(&state)

		// 4c. drain finished preview-strip decodings (04-02): cache insert +
		//     session init on the main thread.
		preview_worker_collect(&state)

		// 5. rl.BeginDrawing / clear dark background / draw clay commands
		//    (custom payloads — thumbnails, filmstrip borders, selection,
		//    slider knob — dispatch to the gallery overlay pass) / rl.EndDrawing
		rl.BeginDrawing()
		rl.ClearBackground(COLOR_BACKGROUND)
		draw_clay_commands(&state, commands)
		draw_overlay_scrollbars() // 04-13: overlay floats above content, below the shot
		if shot_c != nil {
			frame += 1
			if frame >= 3 {
				// raylib batches draw calls; switch shaders to force the pending
				// batch to flush so the screenshot sees the whole frame (a shot
				// taken mid-batch misses the tail of the command stream).
				sh := rl.LoadShaderFromMemory(
					"#version 330 core\nin vec3 vertexPosition;in vec2 vertexTexCoord;in vec4 vertexColor;uniform mat4 mproj;out vec2 fragTexCoord;out vec4 fragColor;void main(){fragTexCoord=vertexTexCoord;fragColor=vertexColor;gl_Position=mproj*vec4(vertexPosition,1.0);}",
					"#version 330 core\nin vec2 fragTexCoord;in vec4 fragColor;out vec4 finalColor;uniform sampler2D texture0;void main(){finalColor=texture(texture0,fragTexCoord)*fragColor;}")
				rl.BeginShaderMode(sh)
				rl.EndShaderMode()
				rl.UnloadShader(sh)
				rl.TakeScreenshot(shot_c)
				break
			}
		}
		if palette_open { draw_palette(&state) } // 04-11: overlay on top of everything
		rl.EndDrawing()

		// 6. consume open requests raised by clicks / Enter (MP4 only).
		consume_open_request(&state)
	}
}
