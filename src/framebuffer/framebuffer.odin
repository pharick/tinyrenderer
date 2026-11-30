package framebuffer

import "core:math"

/*
The buffers a frame is rendered into, all of the same size.

Fields:
- color: RGBA colors
- depth: NDC z per pixel, smaller is closer
*/
Framebuffer :: struct {
	color: Buffer2D([4]u8),
	depth: Buffer2D(f32),
}

/*
Allocates a framebuffer whose buffers all share one size.

*Allocates Using Provided Allocator*

Inputs:
- size: The width and height in pixels
- allocator: (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- The framebuffer, to be freed with `delete_framebuffer`; call `clear_framebuffer` before drawing
*/
make_framebuffer :: proc(
	size: [2]int,
	allocator := context.allocator,
	loc := #caller_location,
) -> Framebuffer {
	return {
		color = make_buffer([4]u8, size, allocator, loc),
		depth = make_buffer(f32, size, allocator, loc),
	}
}

/*
Frees all buffers of a framebuffer.

Inputs:
- fb: The framebuffer to free
- loc: The caller location for debugging purposes (default: #caller_location)
*/
delete_framebuffer :: proc(fb: Framebuffer, loc := #caller_location) {
	delete_buffer(fb.color, loc)
	delete_buffer(fb.depth, loc)
}

/*
Prepares a framebuffer for a new frame: color to transparent black, depth to +inf (farther than anything).

Inputs:
- fb: The framebuffer to clear
*/
clear_framebuffer :: proc(fb: Framebuffer) {
	clear_buffer(fb.color)
	fill_buffer(fb.depth, math.inf_f32(1)) // smaller z = closer, so everything is in front of +inf
}

/*
Returns the size shared by all buffers of a framebuffer.

Inputs:
- fb: The framebuffer

Returns:
- The width and height in pixels
*/
framebuffer_size :: proc(fb: Framebuffer) -> [2]int {
	return fb.color.size
}
