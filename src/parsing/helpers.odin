package parsing

import "core:strconv"
import "core:strings"

/*
Parses whitespace-separated floats from a string until `out` is full.

Inputs:
- str: The string to read from, advanced past the parsed tokens
- out: Where to write the parsed values; its length is how many floats to parse

Returns:
- ok: `false` if there were fewer than `len(out)` tokens or a token was not a valid float
*/
parse_floats :: proc(str: ^string, out: []f32) -> (ok: bool) {
	for &value in out {
		token := strings.fields_iterator(str) or_return
		value = strconv.parse_f32(token) or_return
	}
	return true
}
