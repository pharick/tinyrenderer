package render

import "core:math/linalg"
import "core:slice"
import "tr:framebuffer"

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

/*
Fills a triangle with one color by drawing horizontal lines between its edges.

The older rasterizer from the triangle lesson, kept for reference; `draw_triangle` replaces it.

Inputs:
- fb: The color buffer to draw into
- vertices: The triangle corners in pixels, in any order
- color: The fill color
*/
draw_triangle_scanline :: proc(
	fb: framebuffer.Buffer2D([4]u8),
	vertices: [3][2]int,
	color: [4]u8,
) {
	vertices := vertices
	slice.sort_by(vertices[:], proc(a, b: [2]int) -> bool {
		return a.y < b.y
	})
	a, b, c := expand_values(vertices)

	if a.y == c.y {
		return
	}

	edge_x :: proc(p, q: [2]int, y: int) -> int {
		dx, dy := f32(q.x - p.x), f32(q.y - p.y)
		return p.x + int((f32(y - p.y) / dy) * dx)
	}

	for y in a.y ..= c.y {
		ac_x_intersect := edge_x(a, c, y)

		if y < b.y {
			ab_x_intersect := edge_x(a, b, y)
			draw_line(fb, {ac_x_intersect, y}, {ab_x_intersect, y}, color)
		} else if b.y == c.y {
			draw_line(fb, b, c, color)
		} else {
			bc_x_intersect := edge_x(b, c, y)
			draw_line(fb, {ac_x_intersect, y}, {bc_x_intersect, y}, color)
		}
	}
}

/*
A triangle corner as `draw_triangle` takes it.
*/
Triangle_Vertex :: struct {
	pos:   [4]f32, // window space, from to_window: pixel x, y, NDC z, 1/w
	color: [4]u8,
}

/*
Computes twice the signed area of triangle `abc`.

Inputs:
- a: The first corner
- b: The second corner
- c: The third corner

Returns:
- The doubled area: positive if `a`, `b`, `c` go counter-clockwise (with y up), negative if clockwise, 0 if degenerate
*/
double_signed_triangle_area :: proc(a, b, c: [2]f32) -> f32 {
	return linalg.cross(b - a, c - a)
}

/*
Rasterizes a triangle with depth testing, blending the corner colors with barycentric coordinates.

Pixels are sampled at their centers. Triangles that are clockwise on screen (back faces)
or degenerate are skipped. A pixel is drawn only if its depth is smaller (closer)
than the value already in the depth buffer, which it then replaces.

Inputs:
- fb: The framebuffer to draw into
- vertices: The triangle corners in window space, counter-clockwise for front faces
- outline: If greater than 0, only pixels whose smallest barycentric coordinate is at most `outline` are drawn, which leaves a band along the edges (default: 0, filled)
*/
draw_triangle :: proc(
	fb: framebuffer.Framebuffer,
	vertices: [3]Triangle_Vertex,
	outline: f32 = 0,
) {
	a, b, c := expand_values(vertices)
	total := double_signed_triangle_area(a.pos.xy, b.pos.xy, c.pos.xy)
	if total <= 0 do return // back face (clockwise on screen) or degenerate

	// pixels whose centers may be inside the triangle, clamped to the screen
	bounding_box_min := cast([2]int)linalg.floor(linalg.min(a.pos.xy, b.pos.xy, c.pos.xy))
	bounding_box_max := cast([2]int)linalg.ceil(linalg.max(a.pos.xy, b.pos.xy, c.pos.xy))
	bounding_box_min = linalg.max(bounding_box_min, 0)
	bounding_box_max = linalg.min(bounding_box_max, framebuffer.framebuffer_size(fb) - 1)

	// each pixel can be calculated in parallel
	for y in bounding_box_min.y ..= bounding_box_max.y {
		for x in bounding_box_min.x ..= bounding_box_max.x {
			center := [2]f32{f32(x), f32(y)} + 0.5 // sample at the pixel center, like a GPU
			alpha := double_signed_triangle_area(center, b.pos.xy, c.pos.xy) / total
			beta := double_signed_triangle_area(center, c.pos.xy, a.pos.xy) / total
			gamma := double_signed_triangle_area(center, a.pos.xy, b.pos.xy) / total
			if alpha < 0 || beta < 0 || gamma < 0 do continue
			if outline > 0 && min(alpha, beta, gamma) > outline do continue
			z := alpha * a.pos.z + beta * b.pos.z + gamma * c.pos.z
			if z >= framebuffer.get_pixel(fb.depth, {x, y}) do continue // something closer is already there
			framebuffer.set_pixel(fb.depth, {x, y}, z)
			color := linalg.to_u8(
				alpha * linalg.to_f32(a.color) +
				beta * linalg.to_f32(b.color) +
				gamma * linalg.to_f32(c.color),
			)
			framebuffer.set_pixel(fb.color, {x, y}, color)
		}
	}
}
