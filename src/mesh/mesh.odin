package mesh

import "core:math/linalg"

/*
A mesh vertex. `uv` and `normal` are zero when the source file has none;
`tangent` is computed from them by `compute_tangents`.
*/
Vertex :: struct {
	position: [3]f32,
	uv:       [2]f32,
	normal:   [3]f32,
	tangent:  [4]f32, // the 3D direction in which u grows, plus the handedness of the frame
}

/*
An indexed triangle mesh: every 3 consecutive `indices` form one triangle.
*/
Mesh :: struct {
	vertices: [dynamic]Vertex,
	indices:  [dynamic]int,
}

/*
Computes a tangent for every vertex, for tangent-space normal maps: the surface direction in which u grows,
plus the handedness of the frame, so the bitangent can be rebuilt as `cross(normal, tangent) * w`.

`load_from_obj` calls it; call it again after changing positions, UVs or normals.
Triangles with no area in UV space are skipped; vertices without a normal get a zero tangent.

Inputs:
- m: The mesh, with normals and UVs; fills each vertex's `tangent`
- temp_allocator: The allocator for scratch data, freed before it returns if the allocator can free; the default temp arena keeps it until `free_all` (default: context.temp_allocator)
- loc: The caller location for debugging purposes (default: #caller_location)
*/
compute_tangents :: proc(
	m: ^Mesh,
	temp_allocator := context.temp_allocator,
	loc := #caller_location,
) {
	// sums over the triangles around each vertex
	tangents := make([][3]f32, len(m.vertices), temp_allocator, loc)
	defer delete(tangents, temp_allocator, loc)
	bitangents := make([][3]f32, len(m.vertices), temp_allocator, loc)
	defer delete(bitangents, temp_allocator, loc)

	for face in 0 ..< len(m.indices) / 3 {
		corners := [3]int{m.indices[face * 3], m.indices[face * 3 + 1], m.indices[face * 3 + 2]}
		v0, v1, v2 := m.vertices[corners[0]], m.vertices[corners[1]], m.vertices[corners[2]]
		// the triangle's edges in 3D and in UV space: the tutorial's E and U
		e0, e1 := v1.position - v0.position, v2.position - v0.position
		d0, d1 := v1.uv - v0.uv, v2.uv - v0.uv
		det := d0.x * d1.y - d1.x * d0.y
		if abs(det) < 1e-12 do continue // no area in UV space
		// (t b) = E * U^-1: the 3D directions in which u and v grow
		t := (e0 * d1.y - e1 * d0.y) / det
		b := (e1 * d0.x - e0 * d1.x) / det
		for c in corners {
			tangents[c] += t
			bitangents[c] += b
		}
	}

	for &v, i in m.vertices {
		if v.normal == ([3]f32{}) {
			v.tangent = {} // no normal to build the frame around; normalizing it would give NaN
			continue
		}
		n := linalg.normalize(v.normal)
		t := tangents[i] - n * linalg.dot(n, tangents[i]) // Gram-Schmidt: make it perpendicular to the normal
		if linalg.length(t) < 1e-12 {
			// no usable UVs around this vertex: any perpendicular direction will do
			t = linalg.cross(n, abs(n.x) < 0.9 ? [3]f32{1, 0, 0} : [3]f32{0, 1, 0})
		}
		t = linalg.normalize(t)
		w: f32 = linalg.dot(linalg.cross(n, t), bitangents[i]) < 0 ? -1 : 1 // -1 where the UVs are mirrored
		v.tangent = {t.x, t.y, t.z, w}
	}
}
