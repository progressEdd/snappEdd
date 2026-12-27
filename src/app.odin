package app

import "core:c"

import rl "vendor:raylib"
import clay "local:vendor/clay"

// App state (view stack: gallery/scrub) — grows in 01-04/01-05.
clay_memory: []u8

// Clay calls the error handler from C; keep it contextless-safe.
handle_clay_error :: proc "c" (error_data: clay.ErrorData) {}

init_clay_app :: proc(width, height: f32) {
	min_memory_size := clay.MinMemorySize()
	clay_memory = make([]u8, int(min_memory_size))
	arena := clay.CreateArenaWithCapacityAndMemory(c.size_t(min_memory_size), raw_data(clay_memory))
	clay.Initialize(arena, {width, height}, {handler = handle_clay_error})
	clay.SetMeasureTextFunction(measure_text, nil)
}

shutdown_clay_app :: proc() {
	if clay_memory != nil {
		delete(clay_memory)
		clay_memory = nil
	}
}

// Copy a clay StringSlice into a NUL-terminated C buffer.
copy_to_cstring :: proc "contextless" (text: clay.StringSlice, buffer: []c.char) {
	count := c.int(min(c.int(text.length), 4095))
	for i := i32(0); i < count; i += 1 {
		buffer[i] = text.chars[i]
	}
	buffer[count] = 0
}

// Text measurement for Clay, backed by raylib's default font.
measure_text :: proc "c" (text: clay.StringSlice, config: ^clay.TextElementConfig, user_data: rawptr) -> clay.Dimensions {
	buffer: [4096]c.char
	copy_to_cstring(text, buffer[:])
	size := rl.MeasureTextEx(rl.GetFontDefault(), cstring(&buffer[0]), f32(config.fontSize), f32(config.letterSpacing))
	return {width = size.x, height = size.y}
}

// Feed raylib mouse state into Clay's hit-test grid.
update_clay_pointer :: proc(position: rl.Vector2, pointer_down: bool) {
	clay.SetPointerState({position.x, position.y}, pointer_down)
}

clay_begin_frame :: proc() -> clay.ClayArray(clay.RenderCommand) {
	clay.BeginLayout()

	// Root element named "snapped_root" containing one element named "app_title"
	// with text "snappEdd".
	if clay.UI(clay.ID("snapped_root"))({
		layout = {
			sizing          = {clay.SizingGrow(), clay.SizingGrow()},
			layoutDirection = .TopToBottom,
			childAlignment  = {x = .Center, y = .Center},
		},
	}) {
		if clay.UI(clay.ID("app_title"))({
			layout = {sizing = {clay.SizingFit(), clay.SizingFit()}},
		}) {
			clay.Text("snappEdd", {
				textColor = clay.Color{230, 230, 230, 255},
				fontSize  = 48,
			})
		}
	}

	return clay.EndLayout(rl.GetFrameTime())
}

clay_to_rl_color :: proc(color: clay.Color) -> rl.Color {
	return rl.Color{u8(color[0]), u8(color[1]), u8(color[2]), u8(color[3])}
}

// Draw the Clay render commands with raylib.
draw_clay_commands :: proc(commands: clay.ClayArray(clay.RenderCommand)) {
	font := rl.GetFontDefault()
	for i := i32(0); i < commands.length; i += 1 {
		command := commands.internalArray[i]
		bounds := rl.Rectangle{command.boundingBox.x, command.boundingBox.y, command.boundingBox.width, command.boundingBox.height}
		switch command.commandType {
		case .Rectangle:
			rl.DrawRectangleRec(bounds, clay_to_rl_color(command.renderData.rectangle.backgroundColor))
		case .Text:
			buffer: [4096]c.char
			copy_to_cstring(command.renderData.text.stringContents, buffer[:])
			rl.DrawTextEx(
				font,
				cstring(&buffer[0]),
				rl.Vector2{bounds.x, bounds.y},
				f32(command.renderData.text.fontSize),
				f32(command.renderData.text.letterSpacing),
				rl.Color{
					u8(command.renderData.text.textColor[0]),
					u8(command.renderData.text.textColor[1]),
					u8(command.renderData.text.textColor[2]),
					u8(command.renderData.text.textColor[3]),
				},
			)
		case .ScissorStart:
			rl.BeginScissorMode(c.int(bounds.x), c.int(bounds.y), c.int(bounds.width), c.int(bounds.height))
		case .ScissorEnd:
			rl.EndScissorMode()
		case .None, .Border, .Image, .OverlayColorStart, .OverlayColorEnd, .Custom:
			// Not drawn in the skeleton; later plans add borders/images/overlays.
		}
	}
}