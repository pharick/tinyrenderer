package render

import "tr:framebuffer"

/*
Draws indexed triangles with a shader program, like `glDrawElements`.

For each triangle, runs the vertex shader on its three vertices, then rasterizes it,
running the fragment shader for its visible pixels.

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
		rasterize_triangle(fb, clip, out, viewport, program, uniforms)
	}
}
