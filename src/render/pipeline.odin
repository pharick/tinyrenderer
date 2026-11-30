package render

import "core:math/linalg"

/*
Vertex shader: transforms a model-space position to clip space, like `gl_Position`.

Applies `projection * view * transform`, read right to left: model to world, world to view, view to clip.

Inputs:
- position: The vertex position in model space
- transform: Model space to world space
- view: World space to view space (camera at the origin, looking down -z)
- projection: View space to clip space

Returns:
- clip: The position in homogeneous clip space
*/
vertex_shader :: proc(
	position: [3]f32,
	transform, view, projection: linalg.Matrix4f32,
) -> (
	clip: [4]f32,
) {
	world_pos := transform * [4]f32{position.x, position.y, position.z, 1}
	view_pos := view * world_pos // camera at the origin, looking down -z
	return projection * view_pos
}

/*
Applies the perspective divide and the viewport transform, like `glViewport`.

Inputs:
- clip: The position in clip space, from `vertex_shader`
- viewport: The target rectangle in pixels: x, y of the bottom-left corner, then width and height

Returns:
- The position in window space:
  - x, y: pixels as floats, the first pixel's center is at 0.5
  - z: NDC z, -1 at the near plane, +1 at the far plane (smaller is closer)
  - w: `1 / w_clip`, kept for perspective-correct interpolation later
*/
to_window :: proc(clip: [4]f32, viewport: [4]int) -> [4]f32 {
	ndc := clip.xyz / clip.w
	vp := cast([4]f32)viewport
	return {vp.x + (ndc.x + 1) * vp.z / 2, vp.y + (ndc.y + 1) * vp.w / 2, ndc.z, 1 / clip.w}
}
