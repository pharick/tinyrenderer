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
- shaders: The vertex shader and its data; the fragment shader is not used
*/
draw_wireframe :: proc(
	fb: framebuffer.Framebuffer,
	vertices: []$V,
	indices: []int,
	color: [4]u8,
	viewport: [4]int,
	shaders: Shaders_Interface(V, $D),
) {
	for face in 0 ..< len(indices) / 3 {
		p: [3][2]int
		for corner in 0 ..< 3 {
			v := vertices[indices[face * 3 + corner]]
			p[corner] = cast([2]int)to_window(shaders.vertex(shaders.data, v, corner), viewport).xy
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
draw_line :: proc(fb: framebuffer.Buffer2D([4]u8), a, b: [2]int, color: [4]u8) {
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

	for x := a.x; x <= b.x; x += 1 {
		// if transposed, detranspose
		if line_is_steep {
			framebuffer.set_pixel(fb, {y, x}, color)
		} else {
			framebuffer.set_pixel(fb, {x, y}, color)
		}

		ierror += 2 * abs(b.y - a.y)
		if ierror > b.x - a.x {
			y += b.y > a.y ? 1 : -1
			ierror -= 2 * (b.x - a.x)
		}
	}
}
