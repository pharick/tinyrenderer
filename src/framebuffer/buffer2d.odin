package framebuffer

import "base:runtime"
import "core:image"
import "core:image/tga"
import "core:slice"

/*
A 2D grid of values, such as colors or depths, stored row by row.

Fields:
- size: The width and height in values
- data: `size.x * size.y` values, the top row first (`set_pixel` and `get_pixel` flip y so that y = 0 is the bottom)
- allocator: The allocator `data` came from, used by `delete_buffer`
*/
Buffer2D :: struct($T: typeid) {
	size:      [2]int,
	data:      []T,
	allocator: runtime.Allocator,
}

/*
Allocates a buffer with every value zeroed.

*Allocates Using Provided Allocator*

Inputs:
- T: The value type
- size: The width and height, both greater than 0
- allocator: (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- The buffer, to be freed with `delete_buffer`
- An optional allocator error
*/
make_buffer :: proc(
	$T: typeid,
	size: [2]int,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	Buffer2D(T),
	runtime.Allocator_Error,
) #optional_allocator_error {
	width, height := size.x, size.y
	assert(width > 0 && height > 0)
	data, err := make([]T, width * height, allocator, loc)
	return Buffer2D(T){size = size, data = data, allocator = allocator}, err
}

/*
Frees a buffer's data with the allocator it was made with.

Inputs:
- buffer: The buffer to free
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- An optional allocator error
*/
delete_buffer :: proc(buffer: Buffer2D($T), loc := #caller_location) -> runtime.Allocator_Error {
	return delete(buffer.data, buffer.allocator, loc)
}

/*
Sets every value of a buffer to zero.

Inputs:
- buffer: The buffer to clear
*/
clear_buffer :: proc(buffer: Buffer2D($T)) {
	slice.zero(buffer.data)
}

/*
Sets every value of a buffer to `val`.

Inputs:
- buffer: The buffer to fill
- val: The value to write everywhere
*/
fill_buffer :: proc(buffer: Buffer2D($T), val: T) {
	slice.fill(buffer.data, val)
}

/*
Writes one value. Coordinates outside the buffer are ignored.

Inputs:
- buffer: The buffer to write into
- coord: The position, with y = 0 at the bottom
- val: The value to write
*/
set_pixel :: proc(buffer: Buffer2D($T), coord: [2]int, val: T) {
	width, height := buffer.size.x, buffer.size.y
	if coord.x < 0 || coord.x >= width || coord.y < 0 || coord.y >= height {
		return
	}
	y_flip := height - 1 - coord.y // we want y=0 at the bottom
	idx := y_flip * width + coord.x
	buffer.data[idx] = val
}

/*
Reads one value.

Inputs:
- buffer: The buffer to read from
- coord: The position, with y = 0 at the bottom

Returns:
- The value, or the zero value if `coord` is outside the buffer
*/
get_pixel :: proc(buffer: Buffer2D($T), coord: [2]int) -> T {
	width, height := buffer.size.x, buffer.size.y
	if coord.x < 0 || coord.x >= width || coord.y < 0 || coord.y >= height {
		return T{}
	}
	y_flip := height - 1 - coord.y // we want y=0 at the bottom
	idx := y_flip * width + coord.x
	return buffer.data[idx]
}

/*
Saves a color buffer as an uncompressed 32-bit TGA file, alpha included.

Inputs:
- buffer: The color buffer to save
- filename: The path of the file to write

Returns:
- An optional TGA error
*/
save_to_file :: proc(buffer: Buffer2D([4]u8), filename: string) -> tga.Error {
	pixels := slice.into_dynamic(slice.to_bytes(buffer.data))
	non_zero_resize(&pixels, cap(pixels))
	out_img := image.Image {
		width    = buffer.size.x,
		height   = buffer.size.y,
		channels = 4,
		depth    = 8,
		pixels   = pixels,
	}
	return tga.save_to_file(filename, &out_img)
}

/*
Loads a TGA file as a color buffer. 24-bit and grayscale files get an opaque alpha channel.

*Allocates Using Provided Allocator*

Inputs:
- filename: The path of the TGA file
- allocator: (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- buffer: The pixels with y = 0 at the bottom, like `get_pixel`, to be freed with `delete_buffer`
- err: An image error if the file can't be read or decoded
*/
load_from_tga :: proc(
	filename: string,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	buffer: Buffer2D([4]u8),
	err: image.Error,
) {
	// decoded with the caller's allocator, so it is really freed below (the temp allocator can't free
	// single allocations) and visible to leak tracking
	img := tga.load_from_file(filename, {.alpha_add_if_missing}, allocator) or_return
	defer image.destroy(img, allocator)
	if img.depth != 8 {
		return {}, .Invalid_Image_Depth
	}
	assert(img.channels == 4 && len(img.pixels) == img.width * img.height * 4)
	data := slice.clone(img.pixels[:], allocator, loc) or_return
	return {
			size = {img.width, img.height},
			data = slice.reinterpret([][4]u8, data),
			allocator = allocator,
		},
		nil
}

/*
Makes a new buffer of the same size by applying `f` to every value, e.g. depths to colors.

*Allocates Using Provided Allocator*

Inputs:
- buffer: The buffer to read from
- f: The conversion for each value
- allocator: (default: context.allocator)

Returns:
- The new buffer, to be freed with `delete_buffer`
*/
map_buffer :: proc(
	buffer: Buffer2D($T),
	f: proc(_: T) -> $U,
	allocator := context.allocator,
) -> Buffer2D(U) {
	return {
		size = buffer.size,
		data = slice.mapper(buffer.data, f, allocator),
		allocator = allocator,
	}
}
