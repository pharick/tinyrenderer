package platform

// Minimal macOS window using only system frameworks (AppKit, CoreGraphics, QuartzCore).
// Pixels are shown by handing a CGImage to the content view's CALayer each frame.

import CG "core:sys/darwin/CoreGraphics"
import NS "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"

/*
A macOS window that shows a CPU-side pixel buffer. Create with `open_window`.
*/
Window :: struct {
	app:         ^NS.Application,
	ns_window:   ^NS.Window,
	layer:       ^CA.Layer,
	color_space: CG.ColorSpaceRef,
	delegate:    ^NS.WindowDelegate,
}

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

	view := window.ns_window->contentView()
	view->setWantsLayer(true)
	window.layer = view->layer()
	window.layer->setMagnificationFilter(CA.FilterNearest) // crisp pixels on Retina, no blur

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
Handles all pending OS events (clicks, keys, the close button) without waiting for new ones.

Inputs:
- window: The window to handle events for

Returns:
- `false` once the window has been closed, `true` otherwise (also while minimized)
*/
poll_events :: proc(window: ^Window) -> bool {
	NS.scoped_autoreleasepool()
	for {
		event := window.app->nextEventMatchingMask(
			NS.EventMaskAny,
			NS.Date.distantPast(),
			NS.DefaultRunLoopMode,
			true,
		)
		if event == nil do break
		window.app->sendEvent(event)
	}
	return !close_requested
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
