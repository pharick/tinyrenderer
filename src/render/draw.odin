package render

import "tr:framebuffer"

/*
Draws indexed triangles with the given shaders.

For each triangle, calls `shaders.vertex` for corners 0, 1, 2, then rasterizes it,
calling `shaders.fragment` for its visible pixels.

Inputs:
- fb: The framebuffer to draw into
- vertices: The vertex buffer
- indices: Indices into `vertices`; every 3 consecutive ones form a triangle
- viewport: The target rectangle in pixels: x, y of the bottom-left corner, then width and height
- shaders: The vertex and fragment shaders and their data
*/
draw_triangles :: proc(
	fb: framebuffer.Framebuffer,
	vertices: []$V,
	indices: []int,
	viewport: [4]int,
	shaders: Shaders_Interface(V, $D),
) {
	for face in 0 ..< len(indices) / 3 {
		clip: [3][4]f32
		for corner in 0 ..< 3 {
			clip[corner] = shaders.vertex(
				shaders.data,
				vertices[indices[face * 3 + corner]],
				corner,
			)
		}
		rasterize_triangle(fb, clip, viewport, shaders)
	}
}
