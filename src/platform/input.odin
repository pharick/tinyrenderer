package platform

/*
A mouse button.
*/
Mouse_Button :: enum {
	Left,
	Right,
	Middle,
}

/*
The mouse state of a window, updated by `poll_events`.

All values are in points, the units of the window's drawing area. With a window as big as the
framebuffer (as `open_window` makes it), one point is one framebuffer pixel.

Fields:
- position: The cursor position over the drawing area, with (0, 0) at the bottom-left, like framebuffer coordinates; outside the area while a drag leaves the window
- delta: How far the cursor moved since the previous `poll_events`; y points up. On macOS it keeps counting when the cursor is stopped by the screen edge. On Windows and Linux it is the change in cursor position, so it stops there, and it only counts moves over the window or during a drag
- scroll: How far the wheel or trackpad scrolled since the previous `poll_events`; y > 0 is "scroll up", x > 0 is "scroll left", following the user's natural-scrolling setting. Mouse wheel notches count as 10 points each
- buttons: The buttons held down right now, for presses that started inside the drawing area
*/
Mouse :: struct {
	position: [2]f32,
	delta:    [2]f32,
	scroll:   [2]f32,
	buttons:  bit_set[Mouse_Button],
}
