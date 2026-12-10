package main

import "core:math/linalg"
import "tr:framebuffer"
import "tr:mesh"
import "tr:render"

/*
Builds the matrix from world space to the clip space of a directional light's shadow map:
an orthographic view along the light direction (its rays are parallel), with a box just around the model.

Assumes the model, after its transform, fits in the cube from -1 to 1.

Inputs:
- light_dir_world: Unit direction toward the light, in world space; must not be straight up or down,
  where it is parallel to the `up` vector and `look_at` breaks

Returns:
- The light's projection times its view, for `render_shadow_map` and for finding a point in the shadow map
*/
compute_world_to_light_clip :: proc(light_dir_world: [3]f32) -> linalg.Matrix4f32 {
	// the model fits in a cube from -1 to 1: no part of it is farther from its centre than the corner {1, 1, 1}
	model_radius := linalg.length([3]f32{1, 1, 1}) // sqrt(3)
	// where the shadow map's eye sits along the light direction; any value above model_radius gives the same
	// image (orthographic), as long as near and far follow it
	light_eye_distance := 3 * model_radius

	light_view := linalg.matrix4_look_at_f32(
	light_dir_world * light_eye_distance, // the light comes from this direction
	{0, 0, 0}, // the model's centre
	{0, 1, 0}, // up
	)
	// a box just around the model's bounding sphere
	light_projection := linalg.matrix_ortho3d_f32(
		-model_radius,
		model_radius,
		-model_radius,
		model_radius,
		light_eye_distance - model_radius,
		light_eye_distance + model_radius,
	)
	return light_projection * light_view
}

/*
Renders the shadow map: the model's depth as seen from the light, into `shadow_fb.depth`.
Each texel holds the depth of the surface closest to the light along that ray; a point farther than that is in shadow.

Re-render it when the light or the model's transform changes; moving the camera doesn't change it.

Inputs:
- shadow_fb: The framebuffer to render into; cleared first, and only its depth buffer is meaningful afterwards
- model: The mesh that casts shadows
- transform: Model space to world space
- world_to_light_clip: World space to the light's clip space, from `compute_world_to_light_clip`
*/
render_shadow_map :: proc(
	shadow_fb: framebuffer.Framebuffer,
	model: mesh.Mesh,
	transform, world_to_light_clip: linalg.Matrix4f32,
) {
	framebuffer.clear_framebuffer(shadow_fb)
	size := framebuffer.framebuffer_size(shadow_fb)

	uniforms := Shadow_Uniforms {
		model_to_light_clip = world_to_light_clip * transform,
	}
	program := render.Shader_Program(Shadow_Uniforms, mesh.Vertex, Shadow_Varyings) {
		vertex   = shadow_vertex_shader,
		fragment = shadow_fragment_shader,
	}
	render.draw_triangles(
		shadow_fb,
		model.vertices[:],
		model.indices[:],
		{0, 0, size.x, size.y},
		program,
		uniforms,
	)
}

/*
Looks a point up in the shadow map, to tell whether the light reaches it.

The point is in shadow if the shadow map holds a surface closer to the light at the same spot.
Points outside the shadow map's box are lit: nothing there was rendered into it.

Inputs:
- shadow_map: The depth buffer `render_shadow_map` rendered into
- light_clip_pos: The point in the light's clip space: `world_to_light_clip * world_pos`

Returns:
- 1 if the light reaches the point, 0 if it is in shadow
*/
light_visibility :: proc(
	shadow_map: framebuffer.Buffer2D(f32),
	light_clip_pos: [4]f32,
	bias: f32 = 0.005,
) -> f32 {
	// what the rasterizer did to the shadow map's vertices: perspective divide, then viewport
	ndc := light_clip_pos.xyz / light_clip_pos.w // w is 1 for an orthographic light, but this keeps it general
	window_xy := (ndc.xy + 1) / 2 * cast([2]f32)shadow_map.size
	texel := cast([2]int)linalg.floor(window_xy) // the texel whose area contains the point

	if texel.x < 0 || texel.x >= shadow_map.size.x || texel.y < 0 || texel.y >= shadow_map.size.y {
		return 1
	}
	closest_to_light := framebuffer.get_pixel(shadow_map, texel)
	return f32(ndc.z) - bias > closest_to_light ? 0 : 1 // farther from the light than what the light sees: blocked
}

/*
Uniforms for the shadow pass.

Fields:
- model_to_light_clip: Model space to the light's clip space: `world_to_light_clip * transform`, combined once on the CPU
*/
Shadow_Uniforms :: struct {
	model_to_light_clip: linalg.Matrix4f32,
}

/*
Varyings for the shadow pass: none, it only produces depth.
*/
Shadow_Varyings :: struct {}

/*
Transforms a vertex to the light's clip space.

Inputs:
- uniforms: The matrix
- v: The vertex; only its position is used

Returns:
- clip: The position in the light's clip space
- out: No varyings
*/
shadow_vertex_shader :: proc(
	uniforms: Shadow_Uniforms,
	v: mesh.Vertex,
) -> (
	clip: [4]f32,
	out: Shadow_Varyings,
) {
	clip = uniforms.model_to_light_clip * [4]f32{v.position.x, v.position.y, v.position.z, 1}
	return
}

/*
Does nothing: the rasterizer writes the depth, which is all the shadow map needs.

Inputs:
- uniforms: Unused
- input: Unused

Returns:
- color: Transparent black; the color buffer is never read
- discard: Always false, so the depth is written
*/
shadow_fragment_shader :: proc(
	uniforms: Shadow_Uniforms,
	input: Shadow_Varyings,
) -> (
	color: [4]f32,
	discard: bool,
) {
	return
}
