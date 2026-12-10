package texture

import "base:runtime"
import "core:image"
import "core:math/linalg"
import "tr:framebuffer"

/*
An image for shaders to read with `sample`, stored as bytes like a GPU's RGBA8 texture.
The first row of `data` is the top of the image; texture coordinate (0, 0) is its bottom-left corner.
*/
Texture :: framebuffer.Buffer2D([4]u8)

/*
Loads a TGA file as a texture. 24-bit and grayscale files get an opaque alpha channel.

*Allocates Using Provided Allocator*

Inputs:
- filename: The path of the TGA file
- allocator: (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- texture: The texture, to be freed with `delete_texture`
- err: An image error if the file can't be read or decoded
*/
load_from_tga :: proc(
	filename: string,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	texture: Texture,
	err: image.Error,
) {
	return framebuffer.load_from_tga(filename, allocator, loc)
}

/*
Makes a 1x1 texture: `sample` returns its one color everywhere. Gives a mesh without its own maps a constant
material, e.g. a flat normal map or a black glow map, so it can use the same shaders as textured meshes.

*Allocates Using Provided Allocator*

Inputs:
- color: The color of the single texel
- allocator: (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- texture: The texture, to be freed with `delete_texture`
- err: An optional allocator error
*/
make_solid_texture :: proc(
	color: [4]u8,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	texture: Texture,
	err: runtime.Allocator_Error,
) #optional_allocator_error {
	texture = framebuffer.make_buffer([4]u8, {1, 1}, allocator, loc) or_return
	framebuffer.fill_buffer(texture, color)
	return
}

/*
Frees a texture made with `load_from_tga` or `make_solid_texture`.

Inputs:
- texture: The texture to free
- loc: The caller location for debugging purposes (default: #caller_location)
*/
delete_texture :: proc(texture: Texture, loc := #caller_location) -> runtime.Allocator_Error {
	return framebuffer.delete_buffer(texture, loc)
}

/*
Reads a texture at a texture coordinate, like GLSL's `texture()` with linear filtering and repeat wrapping:
blends the four texels nearest to `uv`, weighted by how close it is to each texel's center.

Inputs:
- texture: The texture
- uv: The texture coordinate; (0, 0) is the bottom-left corner of the image, (1, 1) the top-right; outside [0, 1] the texture repeats

Returns:
- The blended color as 0..1 floats
*/
sample :: proc(texture: Texture, uv: [2]f32) -> [4]f32 {
	p := uv * cast([2]f32)texture.size - 0.5 // texel units; whole numbers are texel centres
	base := linalg.floor(p)
	f := p - base // how far past the base texel, 0..1 on each axis
	i := cast([2]int)base

	c00 := fetch(texture, i)
	c10 := fetch(texture, i + {1, 0})
	c01 := fetch(texture, i + {0, 1})
	c11 := fetch(texture, i + {1, 1})
	return linalg.lerp(linalg.lerp(c00, c10, f.x), linalg.lerp(c01, c11, f.x), f.y)
}

/*
Reads one texel, repeating outside the texture.

Inputs:
- texture: The texture
- texel: The texel position, with y = 0 at the bottom; any integers, wrapped into range

Returns:
- The texel's color as 0..1 floats
*/
@(private)
fetch :: proc(texture: Texture, texel: [2]int) -> [4]f32 {
	x := (texel.x % texture.size.x + texture.size.x) % texture.size.x // wraps negatives too
	y := (texel.y % texture.size.y + texture.size.y) % texture.size.y
	row := texture.size.y - 1 - y // data is top row first, but y = 0 is the bottom
	return linalg.to_f32(texture.data[row * texture.size.x + x]) / 255
}
