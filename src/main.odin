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
import "tr:texture"

FRAMEBUFFER_SIZE: [2]int : {800, 800}
SHADOW_MAP_SIZE: [2]int : {1024, 1024}
MODEL_PATH :: "assets/diablo3_pose.obj"
NORMAL_MAP_TEXTURE_PATH :: "assets/diablo3_pose_nm_tangent.tga"
DIFFUSE_MAP_TEXTURE_PATH :: "assets/diablo3_pose_diffuse.tga"
SPECULAR_MAP_TEXTURE_PATH :: "assets/diablo3_pose_spec.tga"
GLOW_MAP_TEXTURE_PATH :: "assets/diablo3_pose_glow.tga"

/*
Uniforms for textured Phong lighting (ambient + diffuse + specular) plus glow, with shadows.
All maps are sampled at the varying `uv`.

Fields:
- transform: Model space to world space
- view: World space to view space (camera at the origin, looking down -z)
- projection: View space to clip space
- normal_model_to_view: Model space to view space for normals: the inverse transpose of the 3x3 part of `view * transform`; recompute it when either changes
- tangent_model_to_view: Model space to view space for tangents, which lie along the surface like differences of positions: the 3x3 part of `view * transform` itself; recompute it together with `normal_model_to_view`
- normal_map_texture: Tangent-space normals encoded as colors (each component mapped from -1..1 to 0..1): x along the tangent (where u grows), y along the bitangent (where v grows), z along the surface normal
- diffuse_map_texture: The surface color (albedo), multiplied into ambient and diffuse light
- specular_map_texture: How shiny each point is, in the red channel; scales the highlight by `0.5 + 2 * value`
- glow_map_texture: Light the surface emits itself (eyes, the gem), black elsewhere; added after lighting, so it shows even in shadow
- ambient_light_intensity: Brightness every pixel gets, 0..1
- diffuse_light_intensity: Extra brightness for surfaces turned toward the light, 0..1
- material_shininess: The specular exponent: larger values give a smaller, sharper highlight
- glow_intensity: Multiplies the glow map; the result saturates to white above 1
- light_dir_view: Unit direction toward the light, in view space; recompute it when `view` changes
- world_to_light_clip: World space to the light's clip space, the matrix the shadow map was rendered with
- shadow_map: The depth of the surfaces closest to the light, from `render_shadow_map`
*/
Shader_Uniforms :: struct {
	transform, view, projection: linalg.Matrix4f32,
	normal_model_to_view:        linalg.Matrix3f32,
	tangent_model_to_view:       linalg.Matrix3f32,
	normal_map_texture:          texture.Texture,
	diffuse_map_texture:         texture.Texture,
	specular_map_texture:        texture.Texture,
	glow_map_texture:            texture.Texture,
	ambient_light_intensity:     f32,
	diffuse_light_intensity:     f32,
	material_shininess:          f32,
	glow_intensity:              f32,
	light_dir_view:              [3]f32,
	world_to_light_clip:         linalg.Matrix4f32,
	shadow_map:                  framebuffer.Buffer2D(f32),
}

/*
Varyings: what `vertex_shader` outputs per vertex and `fragment_shader` receives, interpolated for each pixel.

Fields:
- view_pos: The surface position in view space, for the direction to the viewer
- uv: The texture coordinate, for sampling the maps
- normal: The surface normal in view space; with `tangent` and `handedness`, the frame the normal map is read in
- tangent: The direction in which u grows, in view space
- handedness: 1, or -1 where the UVs are mirrored: the bitangent is `cross(normal, tangent) * handedness`
- light_clip_pos: The surface position in the light's clip space, for the shadow map lookup
*/
Vertex_Shader_Output :: struct {
	view_pos:       [3]f32,
	uv:             [2]f32,
	normal:         [3]f32,
	tangent:        [3]f32,
	handedness:     f32,
	light_clip_pos: [4]f32,
}

/*
Transforms a vertex to clip space, and passes its view-space position, texture coordinate,
tangent frame (normal, tangent, handedness) and light clip-space position to `fragment_shader`.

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

	out.view_pos = view_pos.xyz
	out.uv = v.uv
	out.normal = uniforms.normal_model_to_view * v.normal
	out.tangent = uniforms.tangent_model_to_view * v.tangent.xyz
	out.handedness = v.tangent.w
	// a linear function of the position, so interpolating it across the triangle is exact
	out.light_clip_pos = uniforms.world_to_light_clip * world_pos

	return
}

/*
Lights a pixel with textured Phong lighting plus glow:
`(ambient + visibility * diffuse) * albedo + visibility * specular + glow`.

- normal: from the tangent-space normal map, turned into view space with the interpolated tangent frame,
  so the lighting shows detail finer than the mesh's triangles
- visibility: 1 where the light reaches the surface, 0 in shadow, from the shadow map; a shadow blocks
  only the light coming from the light source (diffuse and specular), not ambient light or glow
- albedo: from the diffuse map; it colors only ambient and diffuse light
- specular: strength from the specular map; the highlight keeps the light's color (white), as on non-metals.
  Surfaces turned away from the light get none
- glow: from the glow map, added unlit, so it shows even in shadow

Inputs:
- uniforms: The light, its intensities, the material, the four maps and the shadow map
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
	n := linalg.normalize(input.normal)
	t := linalg.normalize(input.tangent - n * linalg.dot(n, input.tangent)) // re-orthogonalize after interpolation
	b := linalg.cross(n, t) * input.handedness
	tn := texture.sample(uniforms.normal_map_texture, input.uv).xyz * 2 - 1 // tangent-space normal
	normal := linalg.normalize(t * tn.x + b * tn.y + n * tn.z)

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
	specular_light_intensity := 0.5 + 2 * texture.sample(uniforms.specular_map_texture, input.uv).r
	specular := specular_light_intensity * phong_term

	glow := texture.sample(uniforms.glow_map_texture, input.uv).rgb * uniforms.glow_intensity

	visibility := light_visibility(uniforms.shadow_map, input.light_clip_pos)

	base_color := texture.sample(uniforms.diffuse_map_texture, input.uv).xyz
	final_color := (ambient + visibility * diffuse) * base_color + visibility * specular + glow

	return {final_color.x, final_color.y, final_color.z, 1}, false
}

/*
Loads the model and puts a ground plane under it, renders the model's shadow map once, then renders both
in a window every frame until the window is closed.
Then saves the last frame's color and depth buffers and the shadow map as TGA files.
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

	model, model_load_err := mesh.load_from_obj(MODEL_PATH)
	if model_load_err != nil {
		log_model_load_error(MODEL_PATH, model_load_err)
		return
	}
	defer mesh.delete_mesh(&model)

	normal_map_texture, normal_map_texture_load_err := texture.load_from_tga(
		NORMAL_MAP_TEXTURE_PATH,
	)
	if normal_map_texture_load_err != nil {
		log.errorf("%s: %v", NORMAL_MAP_TEXTURE_PATH, normal_map_texture_load_err)
		return
	}
	defer texture.delete_texture(normal_map_texture)

	diffuse_map_texture, diffuse_map_texture_load_err := texture.load_from_tga(
		DIFFUSE_MAP_TEXTURE_PATH,
	)
	if diffuse_map_texture_load_err != nil {
		log.errorf("%s: %v", DIFFUSE_MAP_TEXTURE_PATH, diffuse_map_texture_load_err)
		return
	}
	defer texture.delete_texture(diffuse_map_texture)

	specular_map_texture, specular_map_texture_load_err := texture.load_from_tga(
		SPECULAR_MAP_TEXTURE_PATH,
	)
	if specular_map_texture_load_err != nil {
		log.errorf("%s: %v", SPECULAR_MAP_TEXTURE_PATH, specular_map_texture_load_err)
		return
	}
	defer texture.delete_texture(specular_map_texture)

	glow_map_texture, glow_map_texture_load_err := texture.load_from_tga(GLOW_MAP_TEXTURE_PATH)
	if glow_map_texture_load_err != nil {
		log.errorf("%s: %v", GLOW_MAP_TEXTURE_PATH, glow_map_texture_load_err)
		return
	}
	defer texture.delete_texture(glow_map_texture)

	// the ground: wide enough to catch the whole shadow, which the 2-unit-tall model casts about 2.8 units
	// away (2 * sqrt(2)), as the light comes in at 35 degrees above the horizon
	plane := mesh.make_plane(6)
	defer mesh.delete_mesh(&plane)

	// a constant material for it, as 1x1 textures, so it can use the model's shaders
	flat_normal_texture := texture.make_solid_texture({128, 128, 255, 255}) // (0, 0, 1): along the surface normal
	defer texture.delete_texture(flat_normal_texture)
	grey_texture := texture.make_solid_texture({220, 220, 220, 255})
	defer texture.delete_texture(grey_texture)
	black_texture := texture.make_solid_texture({0, 0, 0, 255}) // the lowest specular strength; no glow
	defer texture.delete_texture(black_texture)

	// starts where the tutorial's camera is: eye {-1, 0, 2}, but 3 units away so the model fits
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

	light_dir_world := linalg.normalize([3]f32{1, 1, 1})
	model_transform := linalg.MATRIX4F32_IDENTITY

	shadow_fb := framebuffer.make_framebuffer(SHADOW_MAP_SIZE)
	defer framebuffer.delete_framebuffer(shadow_fb)

	// only the model casts shadows: nothing is under the plane for it to shade, and the shadow map's box
	// would have to stretch over the whole plane, so the model's shadows would get blockier
	shadow_casters := []Shadow_Caster{{mesh = model, transform = model_transform}}
	// nothing moves, so the shadow map is rendered once
	world_to_light_clip := compute_world_to_light_clip(light_dir_world, shadow_casters)
	render_shadow_map(shadow_fb, shadow_casters, world_to_light_clip)

	model_uniforms := Shader_Uniforms {
		transform               = model_transform,
		projection              = projection_matrix,
		normal_map_texture      = normal_map_texture,
		diffuse_map_texture     = diffuse_map_texture,
		specular_map_texture    = specular_map_texture,
		glow_map_texture        = glow_map_texture,
		ambient_light_intensity = 0.2,
		diffuse_light_intensity = 0.6,
		material_shininess      = 32,
		glow_intensity          = 2,
		world_to_light_clip     = world_to_light_clip,
		shadow_map              = shadow_fb.depth,
	}
	// the same light, shadow map and lighting, with the plane's own placement and material,
	// like binding other textures between two draw calls in OpenGL
	plane_uniforms := model_uniforms
	plane_uniforms.transform = linalg.matrix4_translate_f32({0, -1, 0}) // the model's feet are at y = -1
	plane_uniforms.normal_map_texture = flat_normal_texture
	plane_uniforms.diffuse_map_texture = grey_texture
	plane_uniforms.specular_map_texture = black_texture
	plane_uniforms.glow_map_texture = black_texture

	program := render.Shader_Program(Shader_Uniforms, mesh.Vertex, Vertex_Shader_Output) {
		vertex   = vertex_shader,
		fragment = fragment_shader,
	}

	for platform.poll_events(&window) {
		framebuffer.clear_framebuffer(fb)

		orbit_camera_update(&camera, window.mouse)
		view := orbit_camera_view(camera)

		set_view(&model_uniforms, view, light_dir_world)
		render.draw_triangles(
			fb,
			model.vertices[:],
			model.indices[:],
			viewport,
			program,
			model_uniforms,
		)

		// drawn after the model, so the depth test skips shading the floor hidden behind it
		set_view(&plane_uniforms, view, light_dir_world)
		render.draw_triangles(
			fb,
			plane.vertices[:],
			plane.indices[:],
			viewport,
			program,
			plane_uniforms,
		)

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

	shadow_img := depth_to_image(shadow_fb.depth)
	defer framebuffer.delete_buffer(shadow_img)

	if err := framebuffer.save_to_file(shadow_img, "shadow.tga"); err != nil {
		fmt.eprintfln("Failed to save TGA: %v", err)
	} else {
		fmt.println("Saved shadow.tga")
	}
}

/*
Sets the camera's view matrix, and recomputes the uniforms that depend on it: the light direction in view space,
and the matrices that bring normals and tangents to view space. Call it when the camera or `transform` changes.

Inputs:
- uniforms: The uniforms to update; their `transform` is used, so set it first
- view: World space to view space
- light_dir_world: Unit direction toward the light, in world space
*/
set_view :: proc(uniforms: ^Shader_Uniforms, view: linalg.Matrix4f32, light_dir_world: [3]f32) {
	uniforms.view = view

	// the light stays fixed in the world, so bring it into view space again whenever the camera moves;
	// a direction only rotates: use the 3x3 part of `view`, which has no translation
	uniforms.light_dir_view = linalg.matrix3_from_matrix4(view) * light_dir_world

	model_view := linalg.matrix3_from_matrix4(view * uniforms.transform)
	uniforms.normal_model_to_view = linalg.inverse_transpose(model_view)
	uniforms.tangent_model_to_view = model_view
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
log_model_load_error :: proc(path: string, err: mesh.Load_Error, loc := #caller_location) {
	switch e in err {
	case Maybe(mesh.Parse_Error):
		pe := e.?
		log.errorf("%s:%d: %s", path, pe.line, mesh.parse_error_string(pe.kind), location = loc)
	case os.Error:
		log.errorf("%s: %s", path, os.error_string(e), location = loc)
	}
}
