package mesh

import "base:runtime"
import "core:slice"

/*
Makes a flat square in the xz plane, centred on the origin and facing up (+y), e.g. for a floor.

The UVs go from 0 to 1 across it, u along +x and v along -z, so a texture reads upright when seen from +z.
Normals and tangents are set directly, so it doesn't need `compute_tangents`.

*Allocates Using Provided Allocator*

Inputs:
- size: The length of each side (default: 2, as wide as a model that fits from -1 to 1)
- allocator: (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- mesh: 4 vertices and 2 triangles, to be freed with `delete_mesh`; empty on error
- err: An optional allocator error
*/
make_plane :: proc(
	size: f32 = 2,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	mesh: Mesh,
	err: runtime.Allocator_Error,
) #optional_allocator_error {
	h := size / 2
	normal := [3]f32{0, 1, 0}
	// u grows along +x; cross(normal, tangent) = -z is where v grows, so the frame isn't mirrored: w = 1
	tangent := [4]f32{1, 0, 0, 1}
	vertices := [4]Vertex {
		{position = {-h, 0, h}, uv = {0, 0}, normal = normal, tangent = tangent},
		{position = {h, 0, h}, uv = {1, 0}, normal = normal, tangent = tangent},
		{position = {h, 0, -h}, uv = {1, 1}, normal = normal, tangent = tangent},
		{position = {-h, 0, -h}, uv = {0, 1}, normal = normal, tangent = tangent},
	}
	// counter-clockwise seen from above: the top is the front face, and the plane is culled when seen from below
	indices := [6]int{0, 1, 2, 0, 2, 3}

	mesh.vertices = slice.clone_to_dynamic(vertices[:], allocator, loc) or_return
	mesh.indices, err = slice.clone_to_dynamic(indices[:], allocator, loc)
	// not in a `defer`: the results are copied before deferred code runs, so it couldn't empty them
	if err != nil do delete_mesh(&mesh)
	return
}
