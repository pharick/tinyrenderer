package main

import "core:math"
import "core:math/linalg"
import "tr:framebuffer"
import "tr:mesh"
import "tr:render"

/*
A mesh that casts shadows: it is drawn into the shadow map.

Fields:
- mesh: The mesh
- transform: Model space to world space, the same one it is drawn on screen with
*/
Shadow_Caster :: struct {
	mesh:      mesh.Mesh,
	transform: linalg.Matrix4f32,
}

/*
Builds the matrix from world space to the clip space of a directional light's shadow map:
an orthographic view along the light direction (its rays are parallel), with a box just around the shadow casters.

Recompute it when the light or a caster moves.

Inputs:
- light_dir_world: Unit direction toward the light, in world space; must not be straight up or down,
  where it is parallel to the `up` vector and `look_at` breaks
- casters: The meshes that cast shadows, at least one with some extent; the box is fitted around them

Returns:
- The light's projection times its view, for `render_shadow_map` and for finding a point in the shadow map
*/
compute_world_to_light_clip :: proc(
	light_dir_world: [3]f32,
	casters: []Shadow_Caster,
) -> linalg.Matrix4f32 {
	// a sphere, not a box, so it fits the casters however the light turns
	center, radius := shadow_casters_bounding_sphere(casters)
	assert(radius > 0, "no shadow casters to fit the shadow map around")
	// where the shadow map's eye sits along the light direction; any value above radius gives the same
	// image (orthographic), as long as near and far follow it
	light_eye_distance := 3 * radius

	light_view := linalg.matrix4_look_at_f32(
		center + light_dir_world * light_eye_distance, // the light comes from this direction
		center,
		{0, 1, 0}, // up
	)
	// a box just around the bounding sphere: a cube, so the depth error per texel, and with it the bias
	// `light_visibility` needs, doesn't depend on the radius
	light_projection := linalg.matrix_ortho3d_f32(
		-radius,
		radius,
		-radius,
		radius,
		light_eye_distance - radius,
		light_eye_distance + radius,
	)
	return light_projection * light_view
}

/*
Finds a sphere around all the shadow casters' vertices, in world space.

Not the smallest one, but close: it is centred in the middle of their bounding box,
with a radius that reaches the farthest vertex.

Inputs:
- casters: The meshes that cast shadows

Returns:
- center: The centre of the sphere
- radius: The radius; 0 if there are no vertices
*/
shadow_casters_bounding_sphere :: proc(casters: []Shadow_Caster) -> (center: [3]f32, radius: f32) {
	lo, hi: [3]f32 = math.F32_MAX, -math.F32_MAX
	for caster in casters {
		for v in caster.mesh.vertices {
			p := (caster.transform * [4]f32{v.position.x, v.position.y, v.position.z, 1}).xyz
			lo = linalg.min(lo, p)
			hi = linalg.max(hi, p)
		}
	}
	if lo.x > hi.x do return // no vertices

	center = (lo + hi) / 2
	for caster in casters {
		for v in caster.mesh.vertices {
			p := (caster.transform * [4]f32{v.position.x, v.position.y, v.position.z, 1}).xyz
			radius = max(radius, linalg.distance(p, center))
		}
	}
	return
}

/*
Renders the shadow map: the depth of the shadow casters as seen from the light, into `shadow_fb.depth`.
Each texel holds the depth of the surface closest to the light along that ray; a point farther than that is in shadow.

Re-render it when the light or a caster moves; moving the camera doesn't change it.

Inputs:
- shadow_fb: The framebuffer to render into; cleared first, and only its depth buffer is meaningful afterwards
- casters: The meshes that cast shadows
- world_to_light_clip: World space to the light's clip space, from `compute_world_to_light_clip` with the same casters
*/
render_shadow_map :: proc(
	shadow_fb: framebuffer.Framebuffer,
	casters: []Shadow_Caster,
	world_to_light_clip: linalg.Matrix4f32,
) {
	framebuffer.clear_framebuffer(shadow_fb)
	size := framebuffer.framebuffer_size(shadow_fb)

	program := render.Shader_Program(Shadow_Uniforms, mesh.Vertex, Shadow_Varyings) {
		vertex   = shadow_vertex_shader,
		fragment = shadow_fragment_shader,
	}
	// all into one depth buffer, so the depth test keeps whichever is closest to the light:
	// that is how one caster shadows another
	for caster in casters {
		uniforms := Shadow_Uniforms {
			model_to_light_clip = world_to_light_clip * caster.transform,
		}
		render.draw_triangles(
			shadow_fb,
			caster.mesh.vertices[:],
			caster.mesh.indices[:],
			{0, 0, size.x, size.y},
			program,
			uniforms,
		)
	}
}

/*
Looks a point up in the shadow map, to tell whether the light reaches it.

The point is in shadow if the shadow map holds a surface closer to the light at the same spot.
Points beside the shadow map's box are lit: the box encloses every caster, so none is in their way.

Inputs:
- shadow_map: The depth buffer `render_shadow_map` rendered into
- light_clip_pos: The point in the light's clip space: `world_to_light_clip * world_pos`
- bias: How much farther from the light than the stored depth the point must be to count as shadowed, in NDC
  depth. It hides shadow acne: a surface shadowing itself, because each texel stores the depth at its centre only.
  Too large and shadows come loose from their casters (peter-panning). The default fits `SHADOW_MAP_SIZE` 1024:
  it covers surfaces lit at up to about 74 degrees from head-on; a smaller map needs more (default: 0.005)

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
	return ndc.z - bias > closest_to_light ? 0 : 1 // farther from the light than what the light sees: blocked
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
