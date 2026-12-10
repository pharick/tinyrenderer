package render

import "tr:framebuffer"

/*
Draws indexed triangles with a shader program, like `glDrawElements`.

For each triangle, runs the vertex shader on its three vertices, clips it against the near plane,
then rasterizes it, running the fragment shader for its visible pixels.

Inputs:
- fb: The framebuffer to draw into
- vertices: The vertex buffer
- indices: Indices into `vertices`; every 3 consecutive ones form a triangle
- viewport: The target rectangle in pixels: x, y of the bottom-left corner, then width and height
- program: The vertex and fragment shaders
- uniforms: The values both shaders see for the whole draw
*/
draw_triangles :: proc(
	fb: framebuffer.Framebuffer,
	vertices: []$V,
	indices: []int,
	viewport: [4]int,
	program: Shader_Program($U, V, $O),
	uniforms: U,
) {
	for face in 0 ..< len(indices) / 3 {
		clip: [3][4]f32
		out: [3]O
		for corner in 0 ..< 3 {
			clip[corner], out[corner] = program.vertex(
				uniforms,
				vertices[indices[face * 3 + corner]],
			)
		}
		polygon, polygon_out, n := clip_triangle_to_near_plane(clip, out)
		for i in 1 ..< n - 1 { 	// a fan of triangles around the first corner; none if n is 0
			rasterize_triangle(
				fb,
				[3][4]f32{polygon[0], polygon[i], polygon[i + 1]},
				[3]O{polygon_out[0], polygon_out[i], polygon_out[i + 1]},
				viewport,
				program,
				uniforms,
			)
		}
	}
}

/*
Clips a triangle against the near plane, like a GPU's clipping stage, keeping the part in front of it.

Corners behind the camera have `w <= 0` in clip space, and the perspective divide would flip them to the
wrong side of the screen, so they must be cut off before it. The other sides of the view volume need no
clipping: the rasterizer only visits pixels on screen.

Inputs:
- clip: The triangle corners in clip space, from the vertex shader
- out: The varyings of the three corners

Returns:
- polygon: The corners of the part in front of the near plane, in the same winding order
- polygon_out: Their varyings; new corners on a cut edge get them blended from the edge's ends
- n: How many corners are used: 0 if the triangle is all behind the near plane, 3 if the plane cuts off
  nothing or two corners, 4 if it cuts off one corner
*/
clip_triangle_to_near_plane :: proc(
	clip: [3][4]f32,
	out: [3]$O,
) -> (
	polygon: [4][4]f32,
	polygon_out: [4]O,
	n: int,
) {
	for i in 0 ..< 3 {
		j := (i + 1) % 3
		// signed distance from the near plane, where NDC z = -1, so z = -w in clip space; inside if >= 0
		di := clip[i].z + clip[i].w
		dj := clip[j].z + clip[j].w
		if di >= 0 {
			polygon[n], polygon_out[n] = clip[i], out[i]
			n += 1
		}
		if (di >= 0) != (dj >= 0) {
			// the edge i -> j crosses the plane: add the crossing point. Clip space is before the divide,
			// so positions and varyings are both linear along the edge and can be blended with the same t
			t := di / (di - dj)
			polygon[n] = clip[i] + (clip[j] - clip[i]) * t
			polygon_out[n] = lerp_varyings(out[i], out[j], t)
			n += 1
		}
	}
	return
}
