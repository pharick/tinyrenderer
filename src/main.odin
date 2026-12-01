package main

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:os"
import "tr:framebuffer"
import "tr:mesh"
import "tr:platform"
import "tr:render"

FRAMEBUFFER_SIZE: [2]int : {800, 800}

/*
Uniforms for Phong lighting (ambient + diffuse + specular), with vertex normals interpolated across each triangle.

Fields:
- transform: Model space to world space
- view: World space to view space (camera at the origin, looking down -z)
- projection: View space to clip space
- normal_model_to_view: Model space to view space for normals: the inverse transpose of the 3x3 part of `view * transform`; recompute it when either changes
- ambient_light_intensity: Brightness every pixel gets, 0..1
- diffuse_light_intensity: Extra brightness for surfaces turned toward the light, 0..1
- specular_light_intensity: Brightness of the highlight where the light reflects toward the viewer, 0..1
- material_shininess: The specular exponent: larger values give a smaller, sharper highlight
- light_dir_view: Unit direction toward the light, in view space; recompute it when `view` changes
*/
Shader_Uniforms :: struct {
	transform, view, projection: linalg.Matrix4f32,
	normal_model_to_view:        linalg.Matrix3f32,
	ambient_light_intensity:     f32,
	diffuse_light_intensity:     f32,
	specular_light_intensity:    f32,
	material_shininess:          f32,
	light_dir_view:              [3]f32,
}

/*
Varyings: what `vertex_shader` outputs per vertex and `fragment_shader` receives, interpolated for each pixel.

Fields:
- normal: The surface normal in view space; not unit length after interpolation
- view_pos: The surface position in view space, for the direction to the viewer
*/
Vertex_Shader_Output :: struct {
	normal:   [3]f32,
	view_pos: [3]f32,
}

/*
Transforms a vertex to clip space, and its normal and position to view space.

Inputs:
- uniforms: The matrices
- v: The vertex

Returns:
- clip: The position in clip space
- out: The varyings for `fragment_shader`
*/
vertex_shader :: proc(
	uniforms: Shader_Uniforms,
	v: mesh.Vertex,
) -> (
	clip: [4]f32,
	out: Vertex_Shader_Output,
) {
	world_pos := uniforms.transform * [4]f32{v.position.x, v.position.y, v.position.z, 1}
	view_pos := uniforms.view * world_pos // camera at the origin, looking down -z

	clip = uniforms.projection * view_pos
	out.normal = uniforms.normal_model_to_view * v.normal // to view space, like the light
	out.view_pos = view_pos.xyz
	return
}

/*
Lights a pixel with the Phong model: ambient + diffuse + specular, using its interpolated normal,
so shading varies smoothly across triangles. Surfaces turned away from the light get no highlight.

Inputs:
- uniforms: The light, its intensities and the material shininess
- input: The varyings, interpolated for this pixel

Returns:
- color: The lit color as 0..1 floats, opaque
- discard: Always false
*/
fragment_shader :: proc(
	uniforms: Shader_Uniforms,
	input: Vertex_Shader_Output,
) -> (
	color: [4]f32,
	discard: bool,
) {
	COLOR :: [3]f32{1, 1, 1}

	normal := linalg.normalize(input.normal)

	cos_angle_of_light_incidence := linalg.dot(normal, uniforms.light_dir_view)

	ambient := uniforms.ambient_light_intensity
	diffuse := uniforms.diffuse_light_intensity * clamp(cos_angle_of_light_incidence, 0., 1.)

	dir_to_viewer := linalg.normalize(-input.view_pos)
	reflection := linalg.reflect(-uniforms.light_dir_view, normal)

	phong_term: f32 = 0.0
	if cos_angle_of_light_incidence > 0.0 {
		phong_term = math.pow(
			clamp(linalg.dot(reflection, dir_to_viewer), 0., 1.),
			uniforms.material_shininess,
		)
	}
	specular := uniforms.specular_light_intensity * phong_term

	final_color := (ambient + diffuse + specular) * COLOR

	return {final_color.x, final_color.y, final_color.z, 1}, false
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

	model_path :: "assets/african_head.obj"
	model, err := mesh.load_from_obj(model_path)
	if err != nil {
		log_load_error(model_path, err)
		return
	}
	defer mesh.delete_mesh(&model)

	// starts where the tutorial's camera is: eye {-1, 0, 2}, but 3 units away so the head fits
	camera := Orbit_Camera {
		target   = {0, 0, 0},
		distance = 3,
		yaw      = math.atan2(f32(-1), 2),
		pitch    = 0,
	}

	projection_matrix := linalg.matrix4_perspective(
		linalg.to_radians(f32(45)),
		f32(fb_size.x) / f32(fb_size.y),
		0.1,
		100.0,
	)

	uniforms := Shader_Uniforms {
		transform                = linalg.MATRIX4F32_IDENTITY,
		projection               = projection_matrix,
		ambient_light_intensity  = 0.2,
		diffuse_light_intensity  = 0.6,
		specular_light_intensity = 0.5,
		material_shininess       = 16,
	}
	program := render.Shader_Program(Shader_Uniforms, mesh.Vertex, Vertex_Shader_Output) {
		vertex   = vertex_shader,
		fragment = fragment_shader,
	}

	light_dir_world := linalg.normalize([3]f32{1, 1, 1})

	for platform.poll_events(&window) {
		framebuffer.clear_framebuffer(fb)

		orbit_camera_update(&camera, window.mouse)
		uniforms.view = orbit_camera_view(camera)

		// the light stays fixed in the world, so bring it into view space again whenever the camera moves;
		// a direction only rotates: use the 3x3 part of `view`, which has no translation
		uniforms.light_dir_view = linalg.matrix3_from_matrix4(uniforms.view) * light_dir_world

		model_view := linalg.matrix3_from_matrix4(uniforms.view * uniforms.transform)
		uniforms.normal_model_to_view = linalg.inverse_transpose(model_view)

		render.draw_triangles(fb, model.vertices[:], model.indices[:], viewport, program, uniforms)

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
