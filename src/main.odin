package app

import rl "vendor:raylib"
// Vendored per joakin/odin-clay-raylib-example: odin compiles the C static library
// sitting in this package directory alongside the binding (foreign import "linux/clay.a").
import clay "local:vendor/clay"


COLOR_BACKGROUND :: rl.Color{18, 18, 18, 255}

main :: proc() {
	rl.InitWindow(1280, 800, "snappEdd")
	rl.SetTargetFPS(60)
	defer rl.CloseWindow()

	init_clay_app(1280, 800)
	defer shutdown_clay_app()

	for !rl.WindowShouldClose() {
		// 1. feed raylib mouse/keyboard state into Clay's hit-test grid
		update_clay_pointer(rl.GetMousePosition(), rl.IsMouseButtonDown(.LEFT))

		// 2. clay layout: root element named "snapped_root" containing one
		//    element named "app_title" with text "snappEdd"
		commands := clay_begin_frame()

		// 3. rl.BeginDrawing / clear dark background {18,18,18,255} / draw clay
		//    commands / rl.EndDrawing
		rl.BeginDrawing()
		rl.ClearBackground(COLOR_BACKGROUND)
		draw_clay_commands(commands)
		rl.EndDrawing()
	}
}
