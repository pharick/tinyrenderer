package platform

// Minimal macOS window using only system frameworks (AppKit, CoreGraphics, QuartzCore).
// Pixels are shown by handing a CGImage to the content view's CALayer each frame.

import CG "core:sys/darwin/CoreGraphics"
import NS "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"

/*
A macOS window that shows a CPU-side pixel buffer. Create with `open_window`.

Fields:
- mouse: The mouse state, updated by `poll_events`; read it, don't write it
- (the others are AppKit and CoreGraphics objects owned by the window)
*/
Window :: struct {
	app:         ^NS.Application,
	ns_window:   ^NS.Window,
	view:        ^NS.View,
	layer:       ^CA.Layer,
	color_space: CG.ColorSpaceRef,
	delegate:    ^NS.WindowDelegate,
	mouse:       Mouse,
}

// Mouse wheels report scrolling in lines, trackpads in points; convert lines so both feel alike.
@(private = "file")
POINTS_PER_SCROLL_LINE :: 10

// Set by the window delegate when the window closes. The delegate callback gets no user data,
// so this is global, which means only one window per process is supported.
@(private = "file")
close_requested: bool

/*
Opens a window and brings it to the front. Only one window per process is supported.

Inputs:
- title: The window title
- size: The size of the drawing area in points

Returns:
- window: The new window, to be closed with `close_window`
*/
open_window :: proc(title: string, size: [2]int) -> (window: Window) {
	window.app = NS.Application.sharedApplication()
	window.app->setActivationPolicy(.Regular) // show in Dock, can take focus
	window.app->finishLaunching()

	rect := NS.Rect{{0, 0}, {CG.Float(size.x), CG.Float(size.y)}}
	window.ns_window = NS.Window.alloc()->initWithContentRect(
		rect,
		{.Titled, .Closable, .Miniaturizable},
		.Buffered,
		false,
	)
	window.ns_window->setReleasedWhenClosed(false) // we release it ourselves in close_window

	// Track closing explicitly: isVisible() is also false while the window is minimized.
	close_requested = false
	window.delegate = NS.window_delegate_register_and_alloc(
		{windowWillClose = proc(_: ^NS.Notification) {close_requested = true}},
		"TinyrendererWindowDelegate",
		context,
	)
	assert(window.delegate != nil, "only one window per process is supported")
	window.ns_window->setDelegate(window.delegate)

	ns_title := NS.String.alloc()->initWithOdinString(title)
	window.ns_window->setTitle(ns_title)
	ns_title->release()

	window.view = window.ns_window->contentView()
	window.view->setWantsLayer(true)
	window.layer = window.view->layer()
	window.layer->setMagnificationFilter(CA.FilterNearest) // crisp pixels on Retina, no blur

	window.ns_window->setAcceptsMouseMovedEvents(true) // keep `mouse.position` current without a button held

	window.color_space = CG.ColorSpaceCreateDeviceRGB()

	window.ns_window->center()
	window.ns_window->makeKeyAndOrderFront(nil)
	window.app->activate()
	return
}

/*
Closes the window if it is still open and releases its resources.

Inputs:
- window: The window to close, reset to its zero value afterwards
*/
close_window :: proc(window: ^Window) {
	CG.ColorSpaceRelease(window.color_space)
	window.ns_window->setDelegate(nil) // the window doesn't retain its delegate, so detach before releasing
	window.ns_window->close()
	window.ns_window->release()
	window.delegate->release()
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
	NS.scoped_autoreleasepool()

	window.mouse.delta = {}
	window.mouse.scroll = {}

	for {
		event := window.app->nextEventMatchingMask(
			NS.EventMaskAny,
			NS.Date.distantPast(),
			NS.DefaultRunLoopMode,
			true,
		)
		if event == nil do break
		handle_mouse_event(window, event)
		window.app->sendEvent(event) // still let AppKit handle it: title bar drags, the close button, ...
	}

	// Drop buttons released while the window wasn't getting events, e.g. after switching apps mid-drag.
	pressed := NS.Event.pressedMouseButtons() // the hardware state: bit 0 left, 1 right, 2 middle
	held: bit_set[Mouse_Button]
	if pressed & 1 != 0 do held += {.Left}
	if pressed & 2 != 0 do held += {.Right}
	if pressed & 4 != 0 do held += {.Middle}
	window.mouse.buttons &= held

	return !close_requested
}

/*
Updates `window.mouse` from one event; ignores events that aren't from the mouse.

Inputs:
- window: The window whose mouse state to update
- event: The event, before AppKit handles it
*/
@(private = "file")
handle_mouse_event :: proc(window: ^Window, event: ^NS.Event) {
	#partial switch event->type() {
	case .LeftMouseDown, .RightMouseDown, .OtherMouseDown:
		update_mouse_position(window, event)
		bounds := window.view->bounds()
		p := window.mouse.position
		inside := p.x >= 0 && p.y >= 0 && f64(p.x) < bounds.size.width && f64(p.y) < bounds.size.height
		if !inside do return // e.g. a click on the title bar, which AppKit uses to move the window
		if button, ok := mouse_button(event); ok {
			window.mouse.buttons += {button}
		}

	case .LeftMouseUp, .RightMouseUp, .OtherMouseUp:
		update_mouse_position(window, event)
		if button, ok := mouse_button(event); ok {
			window.mouse.buttons -= {button}
		}

	case .MouseMoved, .LeftMouseDragged, .RightMouseDragged, .OtherMouseDragged:
		update_mouse_position(window, event)
		// AppKit's deltaY is positive downwards; flip it to match `position`, where y points up
		window.mouse.delta += {f32(event->deltaX()), -f32(event->deltaY())}

	case .ScrollWheel:
		scroll := [2]f32{f32(event->scrollingDeltaX()), f32(event->scrollingDeltaY())}
		if !event->hasPreciseScrollingDeltas() {
			scroll *= POINTS_PER_SCROLL_LINE // a mouse wheel: lines, not points
		}
		window.mouse.scroll += scroll
	}
}

/*
Sets `window.mouse.position` from where a mouse event happened.

Inputs:
- window: The window whose mouse state to update
- event: A mouse event
*/
@(private = "file")
update_mouse_position :: proc(window: ^Window, event: ^NS.Event) {
	p := window.view->convertPoint_fromView(event->locationInWindow(), nil) // window to drawing-area coordinates
	window.mouse.position = {f32(p.x), f32(p.y)}
}

/*
Tells which button a mouse-down or mouse-up event is for.

Inputs:
- event: A mouse-down or mouse-up event

Returns:
- button: The button
- ok: `false` for buttons beyond the middle one (side buttons), which are ignored
*/
@(private = "file")
mouse_button :: proc(event: ^NS.Event) -> (button: Mouse_Button, ok: bool) {
	switch event->buttonNumber() {
	case 0:
		return .Left, true
	case 1:
		return .Right, true
	case 2:
		return .Middle, true
	}
	return {}, false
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
	ctx := CG.BitmapContextCreate(
		raw_data(pixels),
		uint(size.x),
		uint(size.y),
		8,
		uint(size.x * 4),
		window.color_space,
		CG.BitmapInfo(CG.ImageAlphaInfo.NoneSkipLast),
	)
	defer CG.ContextRelease(ctx)

	image := CG.BitmapContextCreateImage(ctx) // copies the pixels, so we can keep drawing into them
	defer CG.ImageRelease(image)

	window.layer->setContents(cast(CA.id)image) // the layer retains the image
	CA.Transaction.flush()
}
