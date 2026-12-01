package main

import "core:math"
import "core:math/linalg"
import "tr:platform"

/*
A camera that circles a target point, controlled with the mouse:
drag with the left button to rotate around the target, scroll to move closer or farther.

Fields:
- target: The point the camera looks at and circles around
- distance: How far the camera is from `target`
- yaw: The angle around the vertical axis in radians; 0 puts the camera on the +z side of `target`
- pitch: The angle above the horizon in radians, kept within ±`ORBIT_MAX_PITCH`
*/
Orbit_Camera :: struct {
	target:   [3]f32,
	distance: f32,
	yaw:      f32,
	pitch:    f32,
}

ORBIT_ROTATE_SPEED :: 0.01 // radians per point dragged
ORBIT_ZOOM_SPEED :: 0.005 // fraction of the distance per point scrolled
// Short of straight up or down: there the view direction is parallel to the up vector and `look_at` breaks.
ORBIT_MAX_PITCH :: 89 * math.RAD_PER_DEG
ORBIT_MIN_DISTANCE :: 0.5
ORBIT_MAX_DISTANCE :: 50

/*
Rotates and zooms the camera from this frame's mouse input.

Dragging moves the model under the cursor, as if grabbing it:
dragging right turns its front to the right, dragging up tilts it up.

Inputs:
- camera: The camera to update
- mouse: The mouse state from `platform.poll_events`
*/
orbit_camera_update :: proc(camera: ^Orbit_Camera, mouse: platform.Mouse) {
	if .Left in mouse.buttons {
		// the camera moves opposite to the drag, so the model appears to follow the cursor
		camera.yaw -= mouse.delta.x * ORBIT_ROTATE_SPEED
		camera.pitch -= mouse.delta.y * ORBIT_ROTATE_SPEED
		camera.pitch = clamp(camera.pitch, -ORBIT_MAX_PITCH, ORBIT_MAX_PITCH)
	}

	// multiply rather than add, so each scroll step changes the distance by the same proportion
	camera.distance *= math.exp(-mouse.scroll.y * ORBIT_ZOOM_SPEED)
	camera.distance = clamp(camera.distance, ORBIT_MIN_DISTANCE, ORBIT_MAX_DISTANCE)
}

/*
Computes where the camera is.

Inputs:
- camera: The camera

Returns:
- The camera position in world space, on a sphere of radius `distance` around `target`
*/
orbit_camera_eye :: proc(camera: Orbit_Camera) -> [3]f32 {
	offset := [3]f32 {
		math.sin(camera.yaw) * math.cos(camera.pitch),
		math.sin(camera.pitch),
		math.cos(camera.yaw) * math.cos(camera.pitch),
	}
	return camera.target + camera.distance * offset
}

/*
Computes the view matrix for the camera.

Inputs:
- camera: The camera

Returns:
- The world-to-view matrix: the camera at the origin, looking down -z at `target`, with world +y up on screen
*/
orbit_camera_view :: proc(camera: Orbit_Camera) -> linalg.Matrix4f32 {
	return linalg.matrix4_look_at_f32(orbit_camera_eye(camera), camera.target, {0, 1, 0})
}
