package render

import "core:math/linalg"

/*
A shader program: the two programmable stages of the pipeline, like a linked vertex + fragment shader in OpenGL.

The type parameters are the three kinds of shader input:
- UNIFORMS: Uniforms, the same for the whole draw (matrices, light, material); passed by value, so shaders cannot change them
- VERTEX_DATA: The vertex type, whatever the vertex buffer holds (e.g. `mesh.Vertex`); the pipeline never looks inside it
- VERTEX_OUTPUT: Varyings, the vertex shader's outputs, interpolated across the triangle and given to the fragment shader; must contain only `f32`s and arrays of `f32` (see `interpolate`)

Fields:
- vertex: Called once per vertex, independently of other vertices; returns its clip-space position and varyings
- fragment: Called for each pixel that passes the depth test, with the varyings interpolated for that pixel; returns its color as 0..1 floats, or `discard = true` to leave the pixel unchanged
*/
Shader_Program :: struct($UNIFORMS, $VERTEX_DATA, $VERTEX_OUTPUT: typeid) {
	vertex:   proc(uniforms: UNIFORMS, input: VERTEX_DATA) -> (clip: [4]f32, out: VERTEX_OUTPUT),
	fragment: proc(uniforms: UNIFORMS, input: VERTEX_OUTPUT) -> (color: [4]f32, discard: bool),
}

/*
Blends the varyings of a triangle's three corners with barycentric weights.

Treats the varyings struct as an array of `f32`s, so it must contain only `f32`s and arrays of `f32`:
an `int` field would be blended as meaningless bits.

Inputs:
- v: The varyings of corners 0, 1, 2
- bar: The weights of the corners, summing to 1

Returns:
- The blended varyings
*/
interpolate :: proc(v: [3]$O, bar: [3]f32) -> O {
	#assert(size_of(O) % size_of(f32) == 0, "varyings must contain only f32s")
	N :: size_of(O) / size_of(f32)
	when N == 0 {
		return {} // no varyings; [0]f32 arithmetic crashes the compiler
	} else {
		a := transmute([N]f32)v[0]
		b := transmute([N]f32)v[1]
		c := transmute([N]f32)v[2]
		return transmute(O)(bar.x * a + bar.y * b + bar.z * c)
	}
}

/*
Blends the varyings of two vertices, for a point on the edge between them.

Like `interpolate`, treats the varyings struct as an array of `f32`s.

Inputs:
- a: The varyings at t = 0
- b: The varyings at t = 1
- t: How far along the edge, 0..1

Returns:
- The blended varyings
*/
lerp_varyings :: proc(a, b: $O, t: f32) -> O {
	#assert(size_of(O) % size_of(f32) == 0, "varyings must contain only f32s")
	N :: size_of(O) / size_of(f32)
	when N == 0 {
		return {} // no varyings; [0]f32 arithmetic crashes the compiler
	} else {
		fa := transmute([N]f32)a
		fb := transmute([N]f32)b
		return transmute(O)(fa + (fb - fa) * t)
	}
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
  - w: `1 / w_clip`, which `rasterize_triangle` uses for perspective-correct interpolation
*/
clip_to_viewport :: proc(clip: [4]f32, viewport: [4]int) -> [4]f32 {
	ndc := clip.xyz / clip.w
	vp := cast([4]f32)viewport
	return {vp.x + (ndc.x + 1) * vp.z / 2, vp.y + (ndc.y + 1) * vp.w / 2, ndc.z, 1 / clip.w}
}

/*
Converts a 0..1 color to bytes for an RGBA8 buffer, like a GPU writing to a `GL_RGBA8` target.

Inputs:
- color: The color; channels outside [0, 1] are clamped

Returns:
- The color with each channel rounded to 0..255
*/
color_to_unorm8 :: proc(color: [4]f32) -> [4]u8 {
	return linalg.to_u8(linalg.saturate(color) * 255 + 0.5) // saturate = clamp to [0, 1]
}
