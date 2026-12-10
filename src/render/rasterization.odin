package render

import "core:math/linalg"
import "tr:framebuffer"

/*
Rasterizes a triangle: perspective divide and viewport, then depth testing, then the fragment shader.

Pixels are sampled at their centers. Triangles that are clockwise on screen (back faces)
or degenerate are skipped. A pixel passes the depth test if its depth is smaller (closer)
than the value in the depth buffer; it is written only if the fragment shader does not discard it.
Depth is interpolated linearly on screen; varyings are interpolated perspective-correctly.

Inputs:
- fb: The framebuffer to draw into
- clip: The triangle corners in clip space, all in front of the near plane (`clip_triangle_to_near_plane`); counter-clockwise on screen for front faces
- out: The varyings of the three corners
- viewport: The target rectangle in pixels: x, y of the bottom-left corner, then width and height
- program: The shader program; only its fragment shader is used here
- uniforms: The values the fragment shader sees
*/
rasterize_triangle :: proc(
	fb: framebuffer.Framebuffer,
	clip: [3][4]f32,
	out: [3]$O,
	viewport: [4]int,
	program: Shader_Program($U, $V, O),
	uniforms: U,
) {
	a := clip_to_viewport(clip[0], viewport)
	b := clip_to_viewport(clip[1], viewport)
	c := clip_to_viewport(clip[2], viewport)

	total := double_signed_triangle_area(a.xy, b.xy, c.xy)
	if total <= 0 do return // back face (clockwise on screen) or degenerate

	// pixels whose centers may be inside the triangle, clamped to the screen
	bounding_box_min := cast([2]int)linalg.floor(linalg.min(a.xy, b.xy, c.xy))
	bounding_box_max := cast([2]int)linalg.ceil(linalg.max(a.xy, b.xy, c.xy))
	bounding_box_min = linalg.max(bounding_box_min, 0)
	bounding_box_max = linalg.min(bounding_box_max, framebuffer.framebuffer_size(fb) - 1)

	for y in bounding_box_min.y ..= bounding_box_max.y {
		for x in bounding_box_min.x ..= bounding_box_max.x {
			center := [2]f32{f32(x), f32(y)} + 0.5 // sample at the pixel center, like a GPU
			areas := [3]f32 {
				double_signed_triangle_area(center, b.xy, c.xy),
				double_signed_triangle_area(center, c.xy, a.xy),
				double_signed_triangle_area(center, a.xy, b.xy),
			}
			bar := areas / total
			if bar.x < 0 || bar.y < 0 || bar.z < 0 do continue
			z := linalg.dot(bar, [3]f32{a.z, b.z, c.z})
			if z >= framebuffer.get_pixel(fb.depth, {x, y}) do continue // early depth test, before shading
			// varyings: undo the perspective squeeze by weighting each corner with its 1/w
			weighted := bar * [3]f32{a.w, b.w, c.w}
			bar_persp := weighted / (weighted.x + weighted.y + weighted.z)
			color, discard := program.fragment(uniforms, interpolate(out, bar_persp))
			if discard do continue // a discarded fragment writes nothing, depth included
			framebuffer.set_pixel(fb.depth, {x, y}, z)
			framebuffer.set_pixel(fb.color, {x, y}, color_to_unorm8(color))
		}
	}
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
