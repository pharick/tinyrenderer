package render

import "tr:framebuffer"

/*
Draws the edges of indexed triangles. Ignores and does not update depth.

Inputs:
- fb: The framebuffer to draw into
- vertices: The vertex buffer
- indices: Indices into `vertices`; every 3 consecutive ones form a triangle
- color: The line color
- viewport: The target rectangle in pixels: x, y of the bottom-left corner, then width and height
- program: The shader program; only its vertex shader is used
- uniforms: The values the vertex shader sees
*/
draw_wireframe :: proc(
	fb: framebuffer.Framebuffer,
	vertices: []$V,
	indices: []int,
	color: [4]f32,
	viewport: [4]int,
	program: Shader_Program($U, V, $O),
	uniforms: U,
) {
	for face in 0 ..< len(indices) / 3 {
		p: [3][2]int
		for corner in 0 ..< 3 {
			v := vertices[indices[face * 3 + corner]]
			clip, _ := program.vertex(uniforms, v)
			p[corner] = cast([2]int)clip_to_viewport(clip, viewport).xy
		}
		draw_line(fb.color, p[0], p[1], color)
		draw_line(fb.color, p[1], p[2], color)
		draw_line(fb.color, p[2], p[0], color)
	}
}

/*
Draws a line with Bresenham's algorithm, both endpoints included.

Inputs:
- fb: The color buffer to draw into
- a: The first endpoint in pixels
- b: The second endpoint in pixels
- color: The line color
*/
draw_line :: proc(fb: framebuffer.Buffer2D([4]u8), a, b: [2]int, color: [4]f32) {
	a, b := a, b

	// if line is steep, transpose it
	line_is_steep := abs(a.x - b.x) < abs(a.y - b.y)
	if line_is_steep {
		a = a.yx
		b = b.yx
	}

	// make it left-to-right
	if a.x > b.x {
		a, b = b, a
	}

	y := a.y
	ierror := 0

	color_u8 := color_to_unorm8(color)

	for x := a.x; x <= b.x; x += 1 {
		// if transposed, detranspose
		if line_is_steep {
			framebuffer.set_pixel(fb, {y, x}, color_u8)
		} else {
			framebuffer.set_pixel(fb, {x, y}, color_u8)
		}

		ierror += 2 * abs(b.y - a.y)
		if ierror > b.x - a.x {
			y += b.y > a.y ? 1 : -1
			ierror -= 2 * (b.x - a.x)
		}
	}
}
