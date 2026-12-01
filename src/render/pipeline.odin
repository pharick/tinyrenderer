package render

/*
The programmable stages of the pipeline, like the tutorial's `IShader`: two procedures and the data they share.

`D` is the shader's own data, so each shader can have any parameters it needs:
- uniforms: values that are the same for the whole draw (matrices, a light direction, textures), set before drawing
- varyings: values that `vertex` stores for each corner of the current triangle and `fragment` interpolates with the barycentric coordinates

`V` is the vertex type, whatever the vertex buffer holds (e.g. `mesh.Vertex`). The pipeline never looks inside it, only passes it to `vertex`.

Fields:
- data: The shader's data, passed to both procedures
- vertex: Called with the vertex of corners 0, 1, 2 of each triangle in turn; returns the corner's position in clip space
- fragment: Called for each pixel of the triangle that passes the depth test; returns its color, or `discard = true` to leave the pixel unchanged
*/
Shaders_Interface :: struct($V, $D: typeid) {
	data:     ^D,
	vertex:   proc(data: ^D, v: V, corner: int) -> (clip: [4]f32),
	fragment: proc(data: ^D, bar: [3]f32) -> (color: [4]u8, discard: bool),
}

/*
Applies the perspective divide and the viewport transform, like `glViewport`.

Inputs:
- clip: The position in clip space, from the vertex shader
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
