package mesh

/*
A mesh vertex. `uv` and `normal` are zero when the source file has none.
*/
Vertex :: struct {
	position: [3]f32,
	uv:       [2]f32,
	normal:   [3]f32,
}

/*
An indexed triangle mesh: every 3 consecutive `indices` form one triangle.
*/
Mesh :: struct {
	vertices: [dynamic]Vertex,
	indices:  [dynamic]int,
}
