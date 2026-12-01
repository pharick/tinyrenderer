package main

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:mem"
import "core:os"
import "tr:framebuffer"
import "tr:mesh"
import "tr:platform"
import "tr:render"

WHITE :: [4]u8{255, 255, 255, 255}
GREEN :: [4]u8{0, 255, 0, 255}
RED :: [4]u8{255, 0, 0, 255}
BLUE :: [4]u8{64, 128, 255, 255}
YELLOW :: [4]u8{255, 200, 0, 255}

FRAMEBUFFER_SIZE: [2]int : {800, 800}

/*
Shader data for triangles filled with one random color each.

Fields:
- transform: Uniform: model space to world space
- view: Uniform: world space to view space
- projection: Uniform: view space to clip space
- gen: Picks the colors; reseed it every frame to get the same colors
- color: The current triangle's color, picked by `vertex_shader`
*/
Shader_Data :: struct {
	transform, view, projection: linalg.Matrix4f32,
	gen:                         runtime.Random_Generator,
	color:                       [4]u8,
}

/*
Transforms a vertex to clip space, and picks a new color at the first corner of each triangle.
*/
vertex_shader :: proc(data: ^Shader_Data, v: mesh.Vertex, corner: int) -> (clip: [4]f32) {
	if corner == 0 {
		data.color = {
			u8(rand.int_max(256, data.gen)),
			u8(rand.int_max(256, data.gen)),
			u8(rand.int_max(256, data.gen)),
			255,
		}
	}
	world_pos := data.transform * [4]f32{v.position.x, v.position.y, v.position.z, 1}
	view_pos := data.view * world_pos // camera at the origin, looking down -z
	return data.projection * view_pos
}

/*
Fills the whole triangle with its color.
*/
fragment_shader :: proc(data: ^Shader_Data, bar: [3]f32) -> (color: [4]u8, discard: bool) {
	return data.color, false
}

/*
Loads the model and renders it in a window every frame until the window is closed,
then saves the last frame's color and depth buffers as TGA files.
*/
main :: proc() {
	// Debug builds only. Set up first so its defer runs last, after everything else is freed.
	when ODIN_DEBUG {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		context.allocator = mem.tracking_allocator(&track)
		defer report_and_destroy_tracking_allocator(&track)
	}

	context.logger = log.create_console_logger(
		lowest = .Debug when ODIN_DEBUG else .Info,
		opt = {.Level, .Terminal_Color, .Short_File_Path, .Line},
	)
	defer log.destroy_console_logger(context.logger)

	fb := framebuffer.make_framebuffer(FRAMEBUFFER_SIZE)
	defer framebuffer.delete_framebuffer(fb)

	fb_size := framebuffer.framebuffer_size(fb)
	viewport := [4]int{0, 0, fb_size.x, fb_size.y}

	window := platform.open_window("tinyrenderer", fb_size)
	defer platform.close_window(&window)

	model_path :: "assets/diablo3_pose.obj"
	model, err := mesh.load_from_obj(model_path)
	if err != nil {
		log_load_error(model_path, err)
		return
	}
	defer mesh.delete_mesh(&model)

	random_state := rand.create(42)
	shader_data := Shader_Data {
		transform  = linalg.MATRIX4F32_IDENTITY,
		view       = linalg.matrix4_look_at_f32({0, 0, 2.5}, {0, 0, 0}, {0, 1, 0}),
		projection = linalg.matrix4_perspective(
			linalg.to_radians(f32(45)),
			f32(fb_size.x) / f32(fb_size.y),
			0.1,
			100.0,
		),
		gen        = rand.default_random_generator(&random_state),
	}
	shaders := render.Shaders_Interface(mesh.Vertex, Shader_Data) {
		data     = &shader_data,
		vertex   = vertex_shader,
		fragment = fragment_shader,
	}

	for platform.poll_events(&window) {
		rand.reset(42, shader_data.gen)
		framebuffer.clear_framebuffer(fb)
		render.draw_triangles(fb, model.vertices[:], model.indices[:], viewport, shaders)
		platform.present(&window, fb.color.data, fb_size)
	}

	if err := framebuffer.save_to_file(fb.color, "output.tga"); err != nil {
		fmt.eprintfln("Failed to save TGA: %v", err)
	} else {
		fmt.println("Saved output.tga")
	}

	depth_img := depth_to_image(fb.depth)
	defer framebuffer.delete_buffer(depth_img)

	if err := framebuffer.save_to_file(depth_img, "zbuff.tga"); err != nil {
		fmt.eprintfln("Failed to save TGA: %v", err)
	} else {
		fmt.println("Saved zbuff.tga")
	}
}

/*
Converts a depth buffer to a grey image, stretching the covered depth range to greys 32..255 (0 is left for the background).

*Allocates Using Provided Allocator*

Inputs:
- depth: The depth buffer, smaller is closer
- allocator: The allocator for the image (default: context.allocator)

Returns:
- An opaque grey image: the closest pixels are white, the farthest dark grey, the background black; if every pixel has the same depth, it is white
*/
depth_to_image :: proc(
	depth: framebuffer.Buffer2D(f32),
	allocator := context.allocator,
) -> framebuffer.Buffer2D([4]u8) {
	lo, hi := math.inf_f32(1), math.inf_f32(-1)
	for z in depth.data {
		if math.is_inf(z) do continue
		lo = min(lo, z)
		hi = max(hi, z)
	}
	range := hi - lo
	img := framebuffer.make_buffer([4]u8, depth.size, allocator)
	for z, i in depth.data {
		if math.is_inf(z) {
			img.data[i] = {0, 0, 0, 255}
			continue
		}
		t := range > 0 ? (hi - z) / range : 1 // 1 = closest; all at one depth: show it at full brightness
		v := u8(math.lerp(f32(32), 255, t)) // farthest is dark grey, so it stays visible on the black background
		img.data[i] = {v, v, v, 255}
	}
	return img
}

/*
Prints every allocation that was never freed to stderr, then destroys the tracking allocator.

Inputs:
- track: The tracking allocator to report on and destroy
*/
report_and_destroy_tracking_allocator :: proc(track: ^mem.Tracking_Allocator) {
	if n := len(track.allocation_map); n > 0 {
		fmt.eprintfln("=== %d allocation(s) not freed ===", n)
		for _, entry in track.allocation_map {
			fmt.eprintfln("  %v bytes at %v", entry.size, entry.location)
		}
	}
	mem.tracking_allocator_destroy(track)
}

/*
Logs a model loading error, with the line number for parse errors.

Inputs:
- path: The path of the file that failed to load
- err: The error returned by `mesh.load_from_obj`
- loc: The caller location reported in the log (default: #caller_location)
*/
log_load_error :: proc(path: string, err: mesh.Load_Error, loc := #caller_location) {
	switch e in err {
	case Maybe(mesh.Parse_Error):
		pe := e.?
		log.errorf("%s:%d: %s", path, pe.line, mesh.parse_error_string(pe.kind), location = loc)
	case os.Error:
		log.errorf("%s: %s", path, os.error_string(e), location = loc)
	}
}
