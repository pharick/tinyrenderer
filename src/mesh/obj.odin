package mesh

import vmem "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "tr:parsing"

/*
What went wrong on an OBJ line; `parse_error_string` gives a readable message.
*/
Parse_Error_Kind :: enum {
	Unknown_Keyword,
	Invalid_V,
	Invalid_VT,
	Invalid_VN,
	Invalid_F,
}

/*
An OBJ parse error.

Fields:
- line: The 1-based line number
- kind: What went wrong
*/
Parse_Error :: struct {
	line: int,
	kind: Parse_Error_Kind,
}

/*
The error from `load_from_obj`: the file could not be read, or could not be parsed. `nil` on success.
*/
Load_Error :: union #shared_nil {
	Maybe(Parse_Error),
	os.Error,
}

/*
Data collected while parsing and thrown away afterwards.

Fields:
- positions: The `v` lines read so far
- uvs: The `vt` lines read so far
- normals: The `vn` lines read so far
- corner_to_index: The mesh vertex already made for each (position, uv, normal) index triple, so repeated corners share one vertex
*/
Parse_Temp_Data :: struct {
	positions:       [dynamic][3]f32,
	uvs:             [dynamic][2]f32,
	normals:         [dynamic][3]f32,
	corner_to_index: map[[3]int]int,
}

/*
Loads a mesh from a Wavefront OBJ file, and computes its tangents with `compute_tangents`.

*Allocates Using Provided Allocator*

Inputs:
- path: The path of the OBJ file
- allocator: (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- mesh: The loaded mesh, to be freed with `delete_mesh`; empty on error
- err: An `os.Error` if the file could not be read, a `Parse_Error` with the line number if it is malformed, `nil` otherwise
*/
load_from_obj :: proc(
	path: string,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	mesh: Mesh,
	err: Load_Error,
) {
	load_arena: vmem.Arena
	defer vmem.arena_destroy(&load_arena)
	load_arena_allocator := vmem.arena_allocator(&load_arena)

	data := os.read_entire_file(path, load_arena_allocator) or_return
	mesh = parse_obj(string(data), allocator, loc, load_arena_allocator) or_return
	compute_tangents(&mesh, load_arena_allocator, loc)
	return
}

/*
Parses a mesh from the contents of a Wavefront OBJ file.

Faces with more than 3 corners are split into a triangle fan. Corners that share
the same position, uv and normal indices become a single vertex.

*Allocates Using Provided Allocator*

Inputs:
- data: The OBJ file contents
- allocator: The allocator for the mesh (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)
- temp_allocator: The allocator for scratch data, which is not freed (default: context.temp_allocator)

Returns:
- mesh: The parsed mesh, to be freed with `delete_mesh`; empty on error
- err: The line number and kind of the first error, `nil` otherwise
*/
parse_obj :: proc(
	data: string,
	allocator := context.allocator,
	loc := #caller_location,
	temp_allocator := context.temp_allocator,
) -> (
	mesh: Mesh,
	err: Maybe(Parse_Error),
) {
	tmp_data: Parse_Temp_Data
	tmp_data.positions = make([dynamic][3]f32, temp_allocator)
	tmp_data.uvs = make([dynamic][2]f32, temp_allocator)
	tmp_data.normals = make([dynamic][3]f32, temp_allocator)
	tmp_data.corner_to_index = make(map[[3]int]int, temp_allocator)

	mesh.vertices = make([dynamic]Vertex, allocator, loc)
	mesh.indices = make([dynamic]int, allocator, loc)

	line_idx := 1
	data := data
	for line in strings.split_lines_iterator(&data) {
		if err = parse_line(line, line_idx, &tmp_data, &mesh, loc, temp_allocator); err != nil {
			delete_mesh(&mesh)
			return {}, err
		}
		line_idx += 1
	}

	return mesh, nil
}

/*
Frees the mesh's vertices and indices.

Inputs:
- mesh: The mesh to free, reset to its zero value afterwards
*/
delete_mesh :: proc(mesh: ^Mesh) {
	delete(mesh.vertices)
	delete(mesh.indices)
	mesh^ = {}
}

PARSE_ERROR_STRINGS := [Parse_Error_Kind]string { 	// a missing kind is a compile error
	.Unknown_Keyword = "unknown keyword",
	.Invalid_V       = "invalid vertex position",
	.Invalid_VT      = "invalid texture coordinate",
	.Invalid_VN      = "invalid vertex normal",
	.Invalid_F       = "invalid face",
}

/*
Returns a human-readable description of a parse error kind.

Inputs:
- kind: The parse error kind

Returns:
- A short lowercase description, e.g. "invalid face"
*/
parse_error_string :: proc(kind: Parse_Error_Kind) -> string {
	return PARSE_ERROR_STRINGS[kind]
}

/*
Parses one line of an OBJ file. Blank lines and `#` comments are skipped;
`g`, `o`, `s`, `mtllib` and `usemtl` are accepted and ignored.

Inputs:
- line: The line to parse
- line_idx: The 1-based line number, for errors
- tmp_data: The positions, uvs and normals read so far
- mesh: The mesh to add vertices and indices to
- loc: The caller location for debugging purposes (default: #caller_location)
- temp_allocator: The allocator for scratch data (default: context.temp_allocator)

Returns:
- err: The error for this line, `nil` if it parsed
*/
@(private = "file")
parse_line :: proc(
	line: string,
	line_idx: int,
	tmp_data: ^Parse_Temp_Data,
	mesh: ^Mesh,
	loc := #caller_location,
	temp_allocator := context.temp_allocator,
) -> (
	err: Maybe(Parse_Error),
) {
	line := line

	// strip comments and whitespace
	if hash_pos := strings.index_byte(line, '#'); hash_pos >= 0 {
		line = line[:hash_pos]
	}
	line = strings.trim_space(line)
	if len(line) == 0 do return nil

	// tokenize
	rest := line
	keyword, _ := strings.fields_iterator(&rest)

	switch keyword {
	case "v":
		v: [3]f32
		if !parsing.parse_floats(&rest, v[:]) do return Parse_Error{line = line_idx, kind = .Invalid_V}
		append(&tmp_data.positions, v)
	case "vt":
		v: [2]f32
		if !parsing.parse_floats(&rest, v[:]) do return Parse_Error{line = line_idx, kind = .Invalid_VT}
		append(&tmp_data.uvs, v)
	case "vn":
		v: [3]f32
		if !parsing.parse_floats(&rest, v[:]) do return Parse_Error{line = line_idx, kind = .Invalid_VN}
		append(&tmp_data.normals, v)
	case "f":
		return parse_face(&rest, line_idx, tmp_data, mesh, loc, temp_allocator)
	case "g", "o", "s", "mtllib", "usemtl":
	// not implemented
	case:
		return Parse_Error{line = line_idx, kind = .Unknown_Keyword}
	}

	return nil
}

/*
Parses the corners of an `f` line and appends its triangles to the mesh as a fan.

Inputs:
- rest: The rest of the line after the `f` keyword
- line_idx: The 1-based line number, for errors
- tmp_data: The positions, uvs and normals read so far
- mesh: The mesh to add vertices and indices to
- loc: The caller location for debugging purposes (default: #caller_location)
- temp_allocator: The allocator for scratch data (default: context.temp_allocator)

Returns:
- err: An `Invalid_F` error if a corner is invalid or there are fewer than 3, `nil` otherwise
*/
@(private = "file")
parse_face :: proc(
	rest: ^string,
	line_idx: int,
	tmp_data: ^Parse_Temp_Data,
	mesh: ^Mesh,
	loc := #caller_location,
	temp_allocator := context.temp_allocator,
) -> (
	err: Maybe(Parse_Error),
) {
	corners := make([dynamic]int, temp_allocator)

	for token in strings.fields_iterator(rest) {
		corner, ok := parse_corner(token, tmp_data, temp_allocator)
		if !ok do return Parse_Error{line = line_idx, kind = .Invalid_F}
		append(&corners, resolve_corner(corner, tmp_data, mesh, loc))
	}

	if len(corners) < 3 do return Parse_Error{line = line_idx, kind = .Invalid_F}

	for i in 1 ..< len(corners) - 1 {
		append(&mesh.indices, corners[0], corners[i], corners[i + 1], loc = loc)
	}

	return nil
}

/*
Parses one face corner: `v`, `v/vt`, `v//vn` or `v/vt/vn`.

Inputs:
- token: The corner text
- tmp_data: The positions, uvs and normals read so far, to check index ranges
- temp_allocator: The allocator for scratch data (default: context.temp_allocator)

Returns:
- corner: The 0-based position, uv and normal indices, -1 for a missing uv or normal
- ok: `false` if the corner is malformed, has no position or an index is out of range
*/
@(private = "file")
parse_corner :: proc(
	token: string,
	tmp_data: ^Parse_Temp_Data,
	temp_allocator := context.temp_allocator,
) -> (
	corner: [3]int,
	ok: bool,
) {
	corner = {-1, -1, -1}
	parts := strings.split(token, "/", temp_allocator)
	if len(parts) < 1 || len(parts) > 3 do return corner, false

	counts := [3]int{len(tmp_data.positions), len(tmp_data.uvs), len(tmp_data.normals)}
	for part, i in parts {
		if len(part) == 0 do continue
		corner[i] = parse_obj_index(part, counts[i]) or_return
	}

	return corner, corner[0] >= 0
}

/*
Converts an OBJ index to a 0-based index. OBJ indices start at 1;
negative ones count back from the last element read so far.

Inputs:
- str: The index text
- max_index: The number of elements read so far

Returns:
- idx: The 0-based index
- ok: `false` if the text is not an integer, is 0, or the index is out of range
*/
@(private = "file")
parse_obj_index :: proc(str: string, max_index: int) -> (idx: int, ok: bool) {
	i := strconv.parse_int(str, 10) or_return
	switch {
	case i > 0:
		idx = i - 1
	case i < 0:
		idx = max_index + i
	case:
		return -1, false
	}
	return idx, idx >= 0 && idx < max_index
}

/*
Returns the mesh vertex for a corner, adding a new vertex the first time a corner is seen.

Inputs:
- corner: The 0-based position, uv and normal indices from `parse_corner`
- tmp_data: The positions, uvs and normals read so far, and the corners already added
- mesh: The mesh to add the vertex to
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- The index of the vertex in `mesh.vertices`
*/
@(private = "file")
resolve_corner :: proc(
	corner: [3]int,
	tmp_data: ^Parse_Temp_Data,
	mesh: ^Mesh,
	loc := #caller_location,
) -> int {
	if idx, found := tmp_data.corner_to_index[corner]; found {
		return idx
	}

	vertex := Vertex {
		position = tmp_data.positions[corner[0]],
	}
	if corner[1] >= 0 {
		vertex.uv = tmp_data.uvs[corner[1]]
	}
	if corner[2] >= 0 {
		vertex.normal = tmp_data.normals[corner[2]]
	}

	idx := len(mesh.vertices)
	tmp_data.corner_to_index[corner] = idx
	append(&mesh.vertices, vertex, loc)
	return idx
}
