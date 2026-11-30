package render

import "core:math/linalg"
import "tr:framebuffer"
import "tr:mesh"

/*
Draws the edges of every triangle of a mesh. Ignores and does not update depth.

Inputs:
- fb: The framebuffer to draw into
- model: The mesh to draw
- color: The line color
- transform: Model space to world space
- view: World space to view space
- projection: View space to clip space
- viewport: The target rectangle in pixels: x, y of the bottom-left corner, then width and height
*/
draw_wireframe :: proc(
	fb: framebuffer.Framebuffer,
	model: mesh.Mesh,
	color: [4]u8,
	transform, view, projection: linalg.Matrix4f32,
	viewport: [4]int,
) {
	for i in 0 ..< len(model.indices) / 3 {
		idx0 := model.indices[i * 3 + 0]
		idx1 := model.indices[i * 3 + 1]
		idx2 := model.indices[i * 3 + 2]

		v0 := model.vertices[idx0].position
		v1 := model.vertices[idx1].position
		v2 := model.vertices[idx2].position

		p0 := cast([2]int)to_window(vertex_shader(v0, transform, view, projection), viewport).xy
		p1 := cast([2]int)to_window(vertex_shader(v1, transform, view, projection), viewport).xy
		p2 := cast([2]int)to_window(vertex_shader(v2, transform, view, projection), viewport).xy

		draw_line(fb.color, p0, p1, color)
		draw_line(fb.color, p1, p2, color)
		draw_line(fb.color, p2, p0, color)
	}
}
