package parsing

import "core:strconv"
import "core:strings"

/*
Parses the next `N` whitespace-separated floats from a string.

Inputs:
- str: The string to read from, advanced past the parsed tokens
- N: The number of floats to parse

Returns:
- out: The parsed values
- ok: `false` if there were fewer than `N` tokens or a token was not a valid float
*/
parse_floats :: proc(str: ^string, $N: int) -> (out: [N]f32, ok: bool) {
	for i in 0 ..< N {
		token := strings.fields_iterator(str) or_return
		out[i] = strconv.parse_f32(token) or_return
	}
	return out, true
}
