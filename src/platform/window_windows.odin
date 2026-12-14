package platform

// Minimal Windows window using only Win32 (user32, gdi32).
// Pixels are shown by copying them into the window with StretchDIBits each frame.
//
// The process isn't marked DPI-aware, so on high-DPI screens Windows scales the whole window up
// (slightly blurry), and all sizes and mouse positions stay in points, as on macOS.

import "base:runtime"
import win "core:sys/windows"

/*
A Win32 window that shows a CPU-side pixel buffer. Create with `open_window`.

Fields:
- mouse: The mouse state, updated by `poll_events`; read it, don't write it
- (the others are the Win32 window and state owned by it)
*/
Window :: struct {
	hwnd:            win.HWND,
	frame:           [][4]u8, // the last presented frame in GDI's pixel order (BGRX), redrawn on WM_PAINT
	frame_size:      [2]int,
	cursor:          [2]i32, // the cursor position of the last WM_MOUSEMOVE, in client coordinates (y down)
	cursor_known:    bool, // whether the next WM_MOUSEMOVE's change from `cursor` counts as a move
	close_requested: bool,
	mouse:           Mouse,
}

@(private = "file")
WINDOW_CLASS_NAME :: "TinyrendererWindow"

// Wheel messages come in WHEEL_DELTA units per notch; macOS counts a notch as 10 points.
@(private = "file")
POINTS_PER_WHEEL_NOTCH :: 10

/*
Opens a window and brings it to the front.

Inputs:
- title: The window title
- size: The size of the drawing area in points

Returns:
- window: The new window, to be closed with `close_window`
*/
open_window :: proc(title: string, size: [2]int) -> (window: Window) {
	instance := win.HINSTANCE(win.GetModuleHandleW(nil))

	class := win.WNDCLASSEXW {
		cbSize        = size_of(win.WNDCLASSEXW),
		lpfnWndProc   = window_proc,
		hInstance     = instance,
		hCursor       = win.LoadCursorW(nil, win.wstring(win._IDC_ARROW)),
		hbrBackground = win.HBRUSH(win.GetStockObject(win.BLACK_BRUSH)), // until the first frame
		lpszClassName = win.L(WINDOW_CLASS_NAME),
	}
	// Fails for a second window, as the class is already registered; it's the same class, so that's fine.
	win.RegisterClassExW(&class)

	style := win.WS_OVERLAPPED | win.WS_CAPTION | win.WS_SYSMENU | win.WS_MINIMIZEBOX // not resizable
	rect := win.RECT{0, 0, i32(size.x), i32(size.y)}
	win.AdjustWindowRectEx(&rect, style, false, 0) // grow by the title bar and borders
	outer := [2]i32{rect.right - rect.left, rect.bottom - rect.top}
	screen := [2]i32{win.GetSystemMetrics(win.SM_CXSCREEN), win.GetSystemMetrics(win.SM_CYSCREEN)}
	pos := (screen - outer) / 2 // centered on the primary screen

	window.hwnd = win.CreateWindowExW(
		0,
		win.L(WINDOW_CLASS_NAME),
		win.utf8_to_wstring(title, context.temp_allocator),
		style,
		pos.x,
		pos.y,
		outer.x,
		outer.y,
		nil,
		nil,
		instance,
		nil,
	)
	assert(window.hwnd != nil, "CreateWindowExW failed")

	win.ShowWindow(window.hwnd, win.SW_SHOWNORMAL)
	win.SetForegroundWindow(window.hwnd)
	return
}

/*
Closes the window if it is still open and releases its resources.

Inputs:
- window: The window to close, reset to its zero value afterwards
*/
close_window :: proc(window: ^Window) {
	win.DestroyWindow(window.hwnd)
	delete(window.frame)
	window^ = {}
}

/*
Handles all pending OS events (clicks, keys, the close button) without waiting for new ones,
and updates `window.mouse`. Call it once per frame: the mouse deltas cover the time since the previous call.

Inputs:
- window: The window to handle events for

Returns:
- `false` once the window has been closed, `true` otherwise (also while minimized)
*/
poll_events :: proc(window: ^Window) -> bool {
	window.mouse.delta = {}
	window.mouse.scroll = {}

	// `window_proc` finds the window through this pointer. It's only set while messages are handled here,
	// as the caller may move the `Window` between calls.
	win.SetWindowLongPtrW(window.hwnd, win.GWLP_USERDATA, int(uintptr(window)))
	defer win.SetWindowLongPtrW(window.hwnd, win.GWLP_USERDATA, 0)

	msg: win.MSG
	for win.PeekMessageW(&msg, nil, 0, 0, win.PM_REMOVE) {
		win.TranslateMessage(&msg) // turns key presses into WM_SYSCHAR, for Alt+Space
		win.DispatchMessageW(&msg) // calls `window_proc`
	}

	return !window.close_requested
}

/*
Handles a message for the window: updates `mouse` from mouse messages, notes the close button,
redraws the last frame when Windows asks to. Leaves the rest (title bar drags, Alt+F4, ...) to Windows.

Inputs:
- hwnd: The window
- msg, wparam, lparam: The message and its parameters

Returns:
- The message's result: 0 for the messages handled here
*/
@(private = "file")
window_proc :: proc "system" (
	hwnd: win.HWND,
	msg: win.UINT,
	wparam: win.WPARAM,
	lparam: win.LPARAM,
) -> win.LRESULT {
	context = runtime.default_context()

	window := (^Window)(uintptr(win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)))
	if window == nil {
		// outside `poll_events`: while the window is created or destroyed
		return win.DefWindowProcW(hwnd, msg, wparam, lparam)
	}

	switch msg {
	case win.WM_CLOSE:
		window.close_requested = true // `close_window` destroys the window, not Windows
		return 0

	case win.WM_PAINT:
		ps: win.PAINTSTRUCT
		hdc := win.BeginPaint(hwnd, &ps)
		draw_frame(window, hdc)
		win.EndPaint(hwnd, &ps)
		return 0

	// Only presses on the drawing area come here: the title bar and borders get WM_NC*BUTTONDOWN instead.
	case win.WM_LBUTTONDOWN, win.WM_RBUTTONDOWN, win.WM_MBUTTONDOWN:
		update_mouse_position(window, lparam)
		if window.mouse.buttons == {} {
			win.SetCapture(hwnd) // keep getting mouse messages while a drag leaves the window
		}
		window.mouse.buttons += {mouse_button(msg)}
		return 0

	case win.WM_LBUTTONUP, win.WM_RBUTTONUP, win.WM_MBUTTONUP:
		update_mouse_position(window, lparam)
		window.mouse.buttons -= {mouse_button(msg)}
		if window.mouse.buttons == {} {
			win.ReleaseCapture() // sends WM_CAPTURECHANGED
		}
		return 0

	case win.WM_CAPTURECHANGED:
		// Either the last button was released, or the capture was taken away, e.g. by switching apps
		// mid-drag; then the releases won't come here, so drop the buttons. Either way, moves outside
		// the window stop coming, so the next one starts over.
		window.mouse.buttons = {}
		window.cursor_known = false
		return 0

	case win.WM_MOUSEMOVE:
		update_mouse_position(window, lparam)
		p := [2]i32{win.GET_X_LPARAM(lparam), win.GET_Y_LPARAM(lparam)}
		if window.cursor_known {
			d := p - window.cursor
			window.mouse.delta += {f32(d.x), -f32(d.y)} // client y points down; flip it so y points up
		} else {
			// The cursor came in from outside, where moves aren't reported: the jump to here isn't a move.
			// Ask for WM_MOUSELEAVE, to know when that happens again.
			track := win.TRACKMOUSEEVENT {
				cbSize    = size_of(win.TRACKMOUSEEVENT),
				dwFlags   = win.TME_LEAVE,
				hwndTrack = hwnd,
			}
			win.TrackMouseEvent(&track)
			window.cursor_known = true
		}
		window.cursor = p
		return 0

	case win.WM_MOUSELEAVE:
		// While a button is held, the capture keeps moves coming from outside, so keep counting them.
		if window.mouse.buttons == {} {
			window.cursor_known = false
		}
		return 0

	case win.WM_MOUSEWHEEL:
		// > 0 is away from the user: "scroll up"
		notches := f32(win.GET_WHEEL_DELTA_WPARAM(wparam)) / win.WHEEL_DELTA
		window.mouse.scroll.y += notches * POINTS_PER_WHEEL_NOTCH
		return 0

	case win.WM_MOUSEHWHEEL:
		// > 0 is "scroll right", which is negative in `scroll`
		notches := f32(win.GET_WHEEL_DELTA_WPARAM(wparam)) / win.WHEEL_DELTA
		window.mouse.scroll.x -= notches * POINTS_PER_WHEEL_NOTCH
		return 0
	}

	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

/*
Sets `window.mouse.position` from the client coordinates of a mouse message.

Inputs:
- window: The window whose mouse state to update
- lparam: The message's lparam: x and y from the top-left corner of the drawing area, in points
*/
@(private = "file")
update_mouse_position :: proc(window: ^Window, lparam: win.LPARAM) {
	client: win.RECT
	win.GetClientRect(window.hwnd, &client)
	x, y := win.GET_X_LPARAM(lparam), win.GET_Y_LPARAM(lparam)
	window.mouse.position = {f32(x), f32(client.bottom - 1 - y)} // flip, so y = 0 is the bottom row
}

/*
Tells which button a button-down or button-up message is for.

Inputs:
- msg: A WM_*BUTTONDOWN or WM_*BUTTONUP message for the left, right or middle button

Returns:
- The button
*/
@(private = "file")
mouse_button :: proc(msg: win.UINT) -> Mouse_Button {
	switch msg {
	case win.WM_RBUTTONDOWN, win.WM_RBUTTONUP:
		return .Right
	case win.WM_MBUTTONDOWN, win.WM_MBUTTONUP:
		return .Middle
	}
	return .Left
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
	if window.frame_size != size {
		delete(window.frame)
		window.frame = make([][4]u8, len(pixels))
		window.frame_size = size
	}
	for p, i in pixels {
		window.frame[i] = p.bgra // the 4th byte is unused
	}

	hdc := win.GetDC(window.hwnd)
	draw_frame(window, hdc)
	win.ReleaseDC(window.hwnd, hdc)
}

/*
Draws the last presented frame, stretched to fill the drawing area. Does nothing before the first `present`.

Inputs:
- window: The window whose frame to draw
- hdc: The device context of the window's drawing area
*/
@(private = "file")
draw_frame :: proc(window: ^Window, hdc: win.HDC) {
	if window.frame == nil do return

	info := win.BITMAPINFO {
		bmiHeader = {
			biSize        = size_of(win.BITMAPINFOHEADER),
			biWidth       = i32(window.frame_size.x),
			biHeight      = -i32(window.frame_size.y), // negative: the top row comes first
			biPlanes      = 1,
			biBitCount    = 32,
			biCompression = win.BI_RGB,
		},
	}
	client: win.RECT
	win.GetClientRect(window.hwnd, &client)
	win.StretchDIBits(
		hdc,
		0,
		0,
		client.right,
		client.bottom,
		0,
		0,
		info.bmiHeader.biWidth,
		i32(window.frame_size.y),
		raw_data(window.frame),
		&info,
		win.DIB_RGB_COLORS,
		win.SRCCOPY,
	)
}
