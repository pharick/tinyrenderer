package platform

// Minimal Linux window using only Xlib, the X11 client library; under Wayland it runs through XWayland.
// Pixels are shown by sending them to the X server with XPutImage each frame.

import "core:strings"
import X "vendor:x11/xlib"

/*
An X11 window that shows a CPU-side pixel buffer. Create with `open_window`.

Fields:
- mouse: The mouse state, updated by `poll_events`; read it, don't write it
- (the others are the X server connection and the state owned by the window)
*/
Window :: struct {
	display:          ^X.Display,
	x_window:         X.Window,
	gc:               X.GC,
	wm_delete_window: X.Atom, // the message the window manager sends when the close button is clicked
	size:             [2]int, // the size of the drawing area, which the window manager may change
	frame:            [][4]u8, // the last presented frame at `size`, in the server's pixel order (BGRX); redrawn on Expose
	image:            ^X.XImage, // describes `frame` to Xlib, which doesn't own it
	cursor:           [2]i32, // the pointer position of the last motion, from the top-left of the drawing area
	cursor_known:     bool, // whether the next motion's change from `cursor` counts as a move
	close_requested:  bool,
	mouse:            Mouse,
}

// The wheel comes as one button press per notch; macOS counts a notch as 10 points.
@(private = "file")
POINTS_PER_WHEEL_NOTCH :: 10

/*
Opens a window and brings it to the front.

Inputs:
- title: The window title
- size: The size of the drawing area in pixels

Returns:
- window: The new window, to be closed with `close_window`
*/
open_window :: proc(title: string, size: [2]int) -> (window: Window) {
	window.display = X.OpenDisplay(nil)
	assert(window.display != nil, "can't connect to the X server: is DISPLAY set?")
	display := window.display
	screen := X.DefaultScreen(display)

	// `present` writes 32-bit BGRX pixels, which only suits 24-bit RGB visuals (nearly all of them today)
	visual := X.DefaultVisual(display, screen)
	assert(
		X.DefaultDepth(display, screen) == 24 &&
		visual.red_mask == 0xff0000 &&
		visual.green_mask == 0x00ff00 &&
		visual.blue_mask == 0x0000ff,
		"only 24-bit RGB displays are supported",
	)

	screen_size := [2]i32{X.DisplayWidth(display, screen), X.DisplayHeight(display, screen)}
	pos := (screen_size - {i32(size.x), i32(size.y)}) / 2 // centered on the screen
	black := X.BlackPixel(display, screen)
	window.x_window = X.CreateSimpleWindow(
		display,
		X.RootWindow(display, screen),
		pos.x,
		pos.y,
		u32(size.x),
		u32(size.y),
		0,
		black,
		black, // the background, until the first frame
	)
	window.size = size

	X.SelectInput(
		display,
		window.x_window,
		{
			.ButtonPress,
			.ButtonRelease,
			.PointerMotion,
			.EnterWindow,
			.LeaveWindow,
			.Exposure,
			.StructureNotify,
		},
	)

	// Ask for a fixed size, and for the position above, which window managers otherwise pick themselves.
	hints := X.XSizeHints {
		flags      = {.PPosition, .PMinSize, .PMaxSize},
		x          = pos.x,
		y          = pos.y,
		min_width  = i32(size.x),
		min_height = i32(size.y),
		max_width  = i32(size.x),
		max_height = i32(size.y),
	}
	X.SetWMNormalHints(display, window.x_window, &hints)

	// Without this, the close button disconnects us from the X server and the process exits.
	window.wm_delete_window = X.InternAtom(display, "WM_DELETE_WINDOW", false)
	X.SetWMProtocols(display, window.x_window, &window.wm_delete_window, 1)

	// WM_NAME, for old window managers, is Latin-1; modern ones read the UTF-8 _NET_WM_NAME.
	X.StoreName(display, window.x_window, strings.clone_to_cstring(title, context.temp_allocator))
	X.ChangeProperty(
		display,
		window.x_window,
		X.InternAtom(display, "_NET_WM_NAME", false),
		X.InternAtom(display, "UTF8_STRING", false),
		8,
		X.PropModeReplace,
		raw_data(title),
		i32(len(title)),
	)

	window.gc = X.CreateGC(display, window.x_window, {}, nil)
	X.MapWindow(display, window.x_window)
	X.Flush(display)
	return
}

/*
Closes the window if it is still open and releases its resources.

Inputs:
- window: The window to close, reset to its zero value afterwards
*/
close_window :: proc(window: ^Window) {
	if window.image != nil {
		X.Free(window.image) // only the XImage itself; `frame` is ours
	}
	delete(window.frame)
	X.FreeGC(window.display, window.gc)
	X.DestroyWindow(window.display, window.x_window)
	X.CloseDisplay(window.display)
	window^ = {}
}

/*
Handles all pending events (clicks, the close button) without waiting for new ones,
and updates `window.mouse`. Call it once per frame: the mouse deltas cover the time since the previous call.

Inputs:
- window: The window to handle events for

Returns:
- `false` once the window has been closed, `true` otherwise (also while minimized)
*/
poll_events :: proc(window: ^Window) -> bool {
	window.mouse.delta = {}
	window.mouse.scroll = {}

	for X.Pending(window.display) > 0 {
		event: X.XEvent
		X.NextEvent(window.display, &event)
		handle_event(window, &event)
	}

	// Drop buttons released while the window wasn't getting events, e.g. after another client grabbed the mouse.
	root, child: X.Window
	root_x, root_y, x, y: i32
	mask: X.InputMask
	X.QueryPointer(window.display, window.x_window, &root, &child, &root_x, &root_y, &x, &y, &mask)
	held: bit_set[Mouse_Button]
	if .Button1Mask in mask do held += {.Left}
	if .Button2Mask in mask do held += {.Middle}
	if .Button3Mask in mask do held += {.Right}
	window.mouse.buttons &= held

	return !window.close_requested
}

/*
Handles one event: updates `window.mouse` from pointer events, notes the close button,
keeps `window.size` current, redraws the last frame when the server asks to.

Inputs:
- window: The window the event is for
- event: The event
*/
@(private = "file")
handle_event :: proc(window: ^Window, event: ^X.XEvent) {
	#partial switch event.type {
	// Only presses on the drawing area come here. While a button is held, the window gets all
	// pointer events, even from outside it, and the release.
	case .ButtonPress:
		e := event.xbutton
		update_mouse_position(window, e.x, e.y)
		switch i32(e.button) {
		case 1:
			window.mouse.buttons += {.Left}
		case 2:
			window.mouse.buttons += {.Middle}
		case 3:
			window.mouse.buttons += {.Right}
		// the wheel: 4 is "scroll up", 5 down, 6 left, 7 right
		case 4:
			window.mouse.scroll.y += POINTS_PER_WHEEL_NOTCH
		case 5:
			window.mouse.scroll.y -= POINTS_PER_WHEEL_NOTCH
		case 6:
			window.mouse.scroll.x += POINTS_PER_WHEEL_NOTCH
		case 7:
			window.mouse.scroll.x -= POINTS_PER_WHEEL_NOTCH
		}

	case .ButtonRelease:
		e := event.xbutton
		update_mouse_position(window, e.x, e.y)
		switch i32(e.button) {
		case 1:
			window.mouse.buttons -= {.Left}
		case 2:
			window.mouse.buttons -= {.Middle}
		case 3:
			window.mouse.buttons -= {.Right}
		}

	case .MotionNotify:
		e := event.xmotion
		move_cursor(window, {e.x, e.y})

	case .EnterNotify, .LeaveNotify:
		e := event.xcrossing
		if event.type == .EnterNotify && window.mouse.buttons == {} {
			// Back from outside, where moves aren't reported: the jump to here isn't a move.
			window.cursor_known = false
		}
		move_cursor(window, {e.x, e.y})

	case .Expose:
		if event.xexpose.count == 0 do draw_frame(window) // the last of a series: redraw once

	case .ConfigureNotify:
		window.size = {int(event.xconfigure.width), int(event.xconfigure.height)}

	case .ClientMessage:
		if X.Atom(event.xclient.data.l[0]) == window.wm_delete_window {
			window.close_requested = true // `close_window` destroys the window, not the window manager
		}
	}
}

/*
Moves the cursor to a new position, adding the change to `window.mouse.delta`
unless the previous position is unknown.

Inputs:
- window: The window whose mouse state to update
- p: The pointer position, from the top-left of the drawing area
*/
@(private = "file")
move_cursor :: proc(window: ^Window, p: [2]i32) {
	if window.cursor_known {
		d := p - window.cursor
		window.mouse.delta += {f32(d.x), -f32(d.y)} // X11's y points down; flip it so y points up
	}
	window.cursor = p
	window.cursor_known = true
	update_mouse_position(window, p.x, p.y)
}

/*
Sets `window.mouse.position` from the position of a pointer event.

Inputs:
- window: The window whose mouse state to update
- x, y: The pointer position, from the top-left of the drawing area
*/
@(private = "file")
update_mouse_position :: proc(window: ^Window, x, y: i32) {
	window.mouse.position = {f32(x), f32(window.size.y - 1 - int(y))} // flip, so y = 0 is the bottom row
}

/*
Shows a pixel buffer in the window, stretched to fill it. The pixels are copied,
so the buffer can be changed right after the call.

Inputs:
- window: The window to draw into
- pixels: RGBA pixels, top row first; alpha is ignored
- size: The width and height of `pixels`
*/
present :: proc(window: ^Window, pixels: [][4]u8, size: [2]int) {
	assert(len(pixels) == size.x * size.y)
	dst_size := window.size
	if dst_size.x <= 0 || dst_size.y <= 0 do return

	if window.image == nil || window.image.width != i32(dst_size.x) || window.image.height != i32(dst_size.y) {
		if window.image != nil do X.Free(window.image)
		delete(window.frame)
		window.frame = make([][4]u8, dst_size.x * dst_size.y)
		window.image = X.CreateImage(
			window.display,
			X.DefaultVisual(window.display, X.DefaultScreen(window.display)),
			24,
			.ZPixmap,
			0,
			raw_data(window.frame),
			u32(dst_size.x),
			u32(dst_size.y),
			32,
			0, // bytes per row: computed from the width
		)
		assert(window.image.bits_per_pixel == 32)
		// The pixels are BGRX in memory, so the 32-bit values are 0x00RRGGBB with the low byte first.
		// Xlib converts them if the server stores them the other way around.
		window.image.byte_order = i32(X.ByteOrder.LSBFirst)
	}

	// Nearest-neighbor scaling, for when the window manager gives the window another size than asked.
	for y in 0 ..< dst_size.y {
		src_row := pixels[y * size.y / dst_size.y * size.x:]
		dst_row := window.frame[y * dst_size.x:]
		for x in 0 ..< dst_size.x {
			dst_row[x] = src_row[x * size.x / dst_size.x].bgra // the 4th byte is unused
		}
	}

	draw_frame(window)
	X.Flush(window.display)
}

/*
Draws the last presented frame. Does nothing before the first `present`.

Inputs:
- window: The window whose frame to draw
*/
@(private = "file")
draw_frame :: proc(window: ^Window) {
	if window.image == nil do return
	X.PutImage(
		window.display,
		window.x_window,
		window.gc,
		window.image,
		0,
		0,
		0,
		0,
		u32(window.image.width),
		u32(window.image.height),
	)
}
