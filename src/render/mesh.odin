package render

import "core:math/linalg"
import "core:math/rand"
import "tr:framebuffer"
import "tr:mesh"

/*
Draws every triangle of a mesh, each with a random flat color.

Inputs:
- fb: The framebuffer to draw into
- model: The mesh to draw
- transform: Model space to world space
- view: World space to view space
- projection: View space to clip space
- viewport: The target rectangle in pixels: x, y of the bottom-left corner, then width and height
- gen: The random generator for the face colors; reseed it to get the same colors every frame (default: context.random_generator)
*/
draw_mesh :: proc(
	fb: framebuffer.Framebuffer,
	model: mesh.Mesh,
	transform, view, projection: linalg.Matrix4f32,
	viewport: [4]int,
	gen := context.random_generator,
) {
	for i in 0 ..< len(model.indices) / 3 {
		color := [4]u8 {
			u8(rand.int_max(256, gen)),
			u8(rand.int_max(256, gen)),
			u8(rand.int_max(256, gen)),
			255,
		}
		triangle: [3]Triangle_Vertex
		for j in 0 ..< 3 {
			v := model.vertices[model.indices[i * 3 + j]]
			clip := vertex_shader(v.position, transform, view, projection)
			triangle[j] = {to_window(clip, viewport), color}
		}
		draw_triangle(fb, triangle)
	}
}
