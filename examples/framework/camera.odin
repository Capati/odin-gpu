package application

// Core
import "core:math"
import la "core:math/linalg"

Camera_Type :: enum {
    // Orbit around `target`: rotation changes orbit the eye at a fixed
    // distance, and panning moves both the eye and target.
    Orbit,
    // Free camera: movement follows the camera's forward/right basis.
    First_Person,
}

Camera_Keys :: struct {
    left, right, up, down: bool,
}

Camera_Mouse_Buttons :: struct {
    left, middle, right: bool,
}

CAMERA_MAX_TOUCH_POINTS :: 2

Camera_Touch_Point :: struct {
    id:     int,
    pos:    [2]f32,
    active: bool,
}

// Tracks up to two active fingers. One finger orbits like a left drag; two
// fingers pan by their midpoint and dolly by their separation change.
Camera_Touch_State :: struct {
    points:        [CAMERA_MAX_TOUCH_POINTS]Camera_Touch_Point,
    count:         int,
    last_center:   [2]f32,
    last_distance: f32,
}

/*
A Y-up camera using standard world-space coordinates.

- `position` is the world-space eye (glTF/WebGPU Y-up units).
- `rotation` is a Y-up view rotation in degrees: x = pitch around X,
  y = yaw around Y, z = roll around Z. The matching world-to-view rotation is
  `Rx(pitch) * Ry(yaw) * Rz(roll)`.
- `target` is the orbit pivot used by `.Orbit` input handling (default origin).
- `view_pos` mirrors `position` as a vec4 with w = 1 for shader uploads.

The view matrix is always `rotation * translate(-position)`. There are no
implicit axis flips or hidden Y negations; renderers use WebGPU-style Y-up clip
space on every backend, matching glTF geometry directly.
*/
Camera :: struct {
    position:       la.Vector3f32,
    rotation:       la.Vector3f32,
    target:         la.Vector3f32,
    view_pos:       la.Vector4f32,
    type:           Camera_Type,
    fov:            f32, // degrees
    znear:          f32,
    zfar:           f32,
    rotation_speed: f32, // orbit degrees per pixel (mouse left-drag)
    movement_speed: f32,
    pan_speed:      f32, // world units per pixel (middle-drag)
    zoom_speed:     f32, // world units per pixel (right-drag)
    wheel_speed:    f32, // world units per wheel notch
    // Exponential mouse smoothing time constant in seconds. When <= 0 raw
    // deltas are applied immediately (legacy behavior); otherwise
    // camera_on_input_event accumulates them and camera_update eases them in
    // frame-independently each frame.
    smoothing_tau:  f32,
    updated:        bool,
    invert_dx:      bool,
    invert_dy:      bool,
    matrices: struct {
        perspective: la.Matrix4f32,
        view:        la.Matrix4f32,
    },
    keys:                Camera_Keys,
    mouse_buttons:       Camera_Mouse_Buttons,
    last_mouse_position: [2]f32,
    has_mouse_position:  bool,
    touch:               Camera_Touch_State,
    // Accumulated mouse deltas not yet applied by camera_update (see
    // smoothing_tau). Rotation is in degrees; translation is world-space.
    pending_rotate:      la.Vector3f32,
    pending_translate:   la.Vector3f32,
}

Camera_Clip_Space_Near_Z :: enum {
    Negative_One, // OpenGL-style clip-space Z range [-1, 1]
    Zero,         // WebGPU/D3D/Vulkan-style clip-space Z range [0, 1]
}

camera_init :: proc(camera: ^Camera) {
    assert(camera != nil)
    camera^ = {
        type           = .Orbit,
        rotation_speed = 0.25,
        movement_speed = 1,
        pan_speed      = 0.003,
        zoom_speed     = 0.0015,
        wheel_speed    = 0.5,
        smoothing_tau  = 0.1,
        updated        = false,
    }
}

/*
Returns the world-to-view rotation matrix for Y-up Euler angles in degrees.

The rotation order is X (pitch), then Y (yaw), then Z (roll):
`Rx(rotation.x) * Ry(rotation.y) * Rz(rotation.z)`.
*/
camera_rotation_matrix :: proc "contextless" (
    rotation: la.Vector3f32,
) -> la.Matrix4f32 {
    result := la.MATRIX4F32_IDENTITY
    result = result * la.matrix4_rotate_f32(
        camera_degrees_to_radians(rotation.x), {1, 0, 0})
    result = result * la.matrix4_rotate_f32(
        camera_degrees_to_radians(rotation.y), {0, 1, 0})
    result = result * la.matrix4_rotate_f32(
        camera_degrees_to_radians(rotation.z), {0, 0, 1})
    return result
}

// Converts a direction in view space (right +X, up +Y, forward -Z) to world
// space using the camera's view rotation.
@(private = "file")
camera_view_to_world_direction :: proc "contextless" (
    rotation: la.Vector3f32,
    local: la.Vector3f32,
) -> la.Vector3f32 {
    rotation_matrix := camera_rotation_matrix(rotation)
    world := la.matrix_mul_vector(
        la.transpose(rotation_matrix),
        la.Vector4f32{local.x, local.y, local.z, 0},
    )
    return {world.x, world.y, world.z}
}

// World-space unit vector pointing from the camera toward the scene (-Z view).
camera_forward :: proc (camera: ^Camera) -> la.Vector3f32 {
    assert(camera != nil)
    return camera_view_to_world_direction(camera.rotation, {0, 0, -1})
}

// World-space unit vector pointing to the camera's right (+X view).
camera_right :: proc (camera: ^Camera) -> la.Vector3f32 {
    assert(camera != nil)
    return camera_view_to_world_direction(camera.rotation, {1, 0, 0})
}

// World-space unit vector pointing up in the camera frame (+Y view).
camera_up :: proc (camera: ^Camera) -> la.Vector3f32 {
    assert(camera != nil)
    return camera_view_to_world_direction(camera.rotation, {0, 1, 0})
}

// Handles mouse gestures and WASD/arrow-key movement. Mouse positions in the
// framework are absolute, so the camera stores the previous cursor position to
// derive the deltas consumed by the C version's input-event API.
camera_on_input_event :: proc(camera: ^Camera, event: Event) {
    assert(camera != nil)

    #partial switch ev in event {
    case Key_Event:
        if ev.action == .None {
            return
        }
        camera_set_key(camera, ev.key, ev.action == .Pressed)

    case Mouse_Button_Event:
        pressed := ev.action == .Pressed
        #partial switch ev.button {
        case .Left:   camera.mouse_buttons.left   = pressed
        case .Middle: camera.mouse_buttons.middle = pressed
        case .Right:  camera.mouse_buttons.right  = pressed
        case:
        }
        // Start dragging from the press position instead of jumping from the
        // last unrelated cursor position.
        camera.last_mouse_position = ev.pos
        camera.has_mouse_position = true

    case Mouse_Motion_Event:
        if !camera.has_mouse_position {
            camera.last_mouse_position = ev.pos
            camera.has_mouse_position = true
            return
        }

        delta := [2]f32{
            ev.pos[0] - camera.last_mouse_position[0],
            ev.pos[1] - camera.last_mouse_position[1],
        }
        camera.last_mouse_position = ev.pos
        inv_dy: f32 = 1.0 if !camera.invert_dy else -1.0

        // Rotation deltas are in degrees around the Y-up camera axes. Keep the
        // framework's established drag mapping: dragging right adds yaw
        // (positive Y rotation), dragging down adds pitch (positive X).
        rotate := la.Vector3f32{0, 0, 0}
        translate := la.Vector3f32{0, 0, 0}
        if camera.mouse_buttons.left {
            rotate = camera_orbit_delta(camera, delta)
        } else if camera.mouse_buttons.middle {
            // Pan in the camera's screen plane: dragging right moves the eye
            // right, dragging down moves the eye down (camera follows the
            // drag, matching the reference first-person middle-mouse pan).
            translate += camera_pan_delta(camera, delta)
        }
        if camera.mouse_buttons.right {
            // Right-drag zooms along the view direction.
            forward := camera_forward(camera)
            translate += forward * (-delta.y * inv_dy * camera.zoom_speed)
        }
        camera_apply_mouse_delta(camera, rotate, translate)

    case Mouse_Wheel_Event:
        // Positive wheel motion moves the eye forward (zoom in).
        forward := camera_forward(camera)
        camera_apply_mouse_delta(
            camera,
            {},
            forward * (ev[1] * camera.wheel_speed),
        )

    case Touch_Event:
        camera_handle_touch(camera, ev)
    }
}

// Handles single-finger orbit and two-finger pan/pinch dollying.
@(private = "file")
camera_handle_touch :: proc(camera: ^Camera, event: Touch_Event) {
    state := &camera.touch

    switch event.phase {
    case .Down:
        if camera_touch_index(state, event.id) >= 0 {
            return
        }
        if state.count >= len(state.points) {
            return
        }
        state.points[state.count] = {
            id     = event.id,
            pos    = event.pos,
            active = true,
        }
        state.count += 1
        if state.count == 1 {
            state.last_center = event.pos
            state.last_distance = 0
        } else {
            state.last_center = camera_touch_center(state)
            state.last_distance = camera_touch_distance(state)
        }

    case .Move:
        index := camera_touch_index(state, event.id)
        if index < 0 {
            return
        }
        state.points[index].pos = event.pos
        switch state.count {
        case 1:
            delta := [2]f32{
                event.pos[0] - state.last_center[0],
                event.pos[1] - state.last_center[1],
            }
            state.last_center = event.pos
            camera_apply_mouse_delta(camera, camera_orbit_delta(camera, delta), {})

        case 2:
            center := camera_touch_center(state)
            distance := camera_touch_distance(state)
            delta_center := [2]f32{
                center[0] - state.last_center[0],
                center[1] - state.last_center[1],
            }
            previous_distance := state.last_distance
            state.last_center = center
            state.last_distance = distance
            camera_apply_touch_pan_pinch(camera, delta_center, previous_distance, distance)
        }

    case .Up, .Cancel:
        index := camera_touch_index(state, event.id)
        if index < 0 {
            return
        }
        if index == 0 && state.count == 2 {
            state.points[0] = state.points[1]
        }
        state.count -= 1
        if state.count == 1 {
            // Resume orbiting from the remaining finger's current position
            // without a jump from the old midpoint.
            state.last_center = state.points[0].pos
            state.last_distance = 0
        } else {
            state.last_distance = 0
        }
    }
}

@(private = "file")
camera_touch_index :: proc(state: ^Camera_Touch_State, id: int) -> int {
    for i in 0 ..< state.count {
        if state.points[i].active && state.points[i].id == id {
            return i
        }
    }
    return -1
}

@(private = "file")
camera_touch_center :: proc(state: ^Camera_Touch_State) -> [2]f32 {
    assert(state.count >= 1)
    if state.count == 1 {
        return state.points[0].pos
    }
    return {
        (state.points[0].pos[0] + state.points[1].pos[0]) * 0.5,
        (state.points[0].pos[1] + state.points[1].pos[1]) * 0.5,
    }
}

@(private = "file")
camera_touch_distance :: proc(state: ^Camera_Touch_State) -> f32 {
    if state.count < 2 {
        return 0
    }
    dx := state.points[1].pos[0] - state.points[0].pos[0]
    dy := state.points[1].pos[1] - state.points[0].pos[1]
    return math.sqrt(dx * dx + dy * dy)
}

@(private = "file")
camera_orbit_delta :: proc(camera: ^Camera, delta: [2]f32) -> la.Vector3f32 {
    inv_dx: f32 = 1.0 if !camera.invert_dx else -1.0
    inv_dy: f32 = 1.0 if !camera.invert_dy else -1.0
    return {
        delta[1] * inv_dy * camera.rotation_speed,
        delta[0] * inv_dx * camera.rotation_speed,
        0,
    }
}

@(private = "file")
camera_pan_delta :: proc(camera: ^Camera, delta: [2]f32) -> la.Vector3f32 {
    inv_dx: f32 = 1.0 if !camera.invert_dx else -1.0
    inv_dy: f32 = 1.0 if !camera.invert_dy else -1.0
    right := camera_right(camera)
    up := camera_up(camera)
    translate := right * (delta[0] * inv_dx * camera.pan_speed)
    translate += up * (-delta[1] * inv_dy * camera.pan_speed)
    return translate
}

// Two-finger drags pan in the screen plane; spreading or pinching the fingers
// dollies along the view direction. In orbit mode the dolly is proportional to
// the current orbit radius so pinch zoom feels scale-independent.
@(private = "file")
camera_apply_touch_pan_pinch :: proc(
    camera: ^Camera,
    delta_center: [2]f32,
    previous_distance, distance: f32,
) {
    translate := la.Vector3f32{0, 0, 0}
    // Touch panning keeps direct-manipulation semantics: dragging fingers
    // right moves the eye left so content follows the fingers.
    translate += camera_pan_delta(camera, {-delta_center[0], -delta_center[1]})

    if previous_distance > 0 && distance > 0 {
        forward := camera_forward(camera)
        zoom: f32
        if camera.type == .Orbit {
            radius := la.length(camera.position - camera.target)
            zoom = radius * (1 - previous_distance / distance)
        } else {
            zoom = (distance - previous_distance) * camera.zoom_speed
        }
        translate += forward * zoom
    }
    camera_apply_mouse_delta(camera, {}, translate)
}

// Reports whether a touch gesture is currently in progress (one or two fingers
// down). ImGui input gating uses this to keep delivering events until release.
camera_touch_active :: proc(camera: ^Camera) -> bool {
    assert(camera != nil)
    return camera.touch.count > 0
}

// Applies mouse deltas immediately when smoothing is disabled, or accumulates
// them for camera_update to ease in otherwise. `rotate` is in degrees;
// `translate` is a world-space offset.
camera_apply_mouse_delta :: proc(camera: ^Camera, rotate, translate: la.Vector3f32) {
    assert(camera != nil)
    if camera.smoothing_tau > 0 {
        camera.pending_rotate += rotate
        camera.pending_translate += translate
    } else {
        camera_rotate(camera, rotate)
        camera_translate(camera, translate)
    }
}

camera_update :: proc(camera: ^Camera, delta_time: f32) {
    assert(camera != nil)
    camera.updated = false

    // Ease accumulated mouse deltas in for every camera type; the sections
    // below only handle first-person keyboard/gamepad movement.
    apply_smoothed_mouse_input(camera, delta_time)

    if camera.type != .First_Person || !camera_moving(camera) {
        return
    }

    front := camera_forward(camera)
    right := la.normalize(la.cross(front, la.Vector3f32{0, 1, 0}))
    move_speed := delta_time * camera.movement_speed

    if camera.keys.up {
        camera.position += front * move_speed
    }
    if camera.keys.down {
        camera.position -= front * move_speed
    }
    if camera.keys.left {
        camera.position -= right * move_speed
    }
    if camera.keys.right {
        camera.position += right * move_speed
    }
    camera_update_view_matrix(camera)
}

// Applies a frame-independent fraction of the mouse deltas accumulated by
// camera_on_input_event so the camera eases toward the target instead of
// stepping by raw event deltas. No-op when smoothing is disabled.
apply_smoothed_mouse_input :: proc(camera: ^Camera, delta_time: f32) {
    assert(camera != nil)
    if camera.smoothing_tau <= 0 {
        return
    }
    if camera.pending_rotate == {} && camera.pending_translate == {} {
        return
    }
    alpha := 1.0 - math.exp(-delta_time / camera.smoothing_tau)
    rotate := camera.pending_rotate * alpha
    translate := camera.pending_translate * alpha
    camera_rotate(camera, rotate)
    camera_translate(camera, translate)
    camera.pending_rotate -= rotate
    camera.pending_translate -= translate
}

// Gamepad layout: left stick moves, right stick rotates. Returns true when the
// camera changed.
camera_update_pad :: proc(
    camera: ^Camera,
    axis_left, axis_right: [2]f32,
    delta_time: f32,
) -> bool {
    assert(camera != nil)
    if camera.type != .First_Person {
        return false
    }

    dead_zone: f32 = 0.0015
    range: f32 = 1.0 - dead_zone
    front := camera_forward(camera)
    changed := false
    move_speed := delta_time * camera.movement_speed * 2.0
    rotation_speed := delta_time * camera.rotation_speed * 50.0

    if math.abs(axis_left[1]) > dead_zone {
        amount := (math.abs(axis_left[1]) - dead_zone) / range
        direction: f32 = 1.0 if axis_left[1] > 0 else -1.0
        camera.position -= front * (amount * direction * move_speed)
        changed = true
    }
    if math.abs(axis_left[0]) > dead_zone {
        amount := (math.abs(axis_left[0]) - dead_zone) / range
        direction: f32 = 1.0 if axis_left[0] > 0 else -1.0
        right := la.normalize(la.cross(front, la.Vector3f32{0, 1, 0}))
        camera.position += right * (amount * direction * move_speed)
        changed = true
    }
    if math.abs(axis_right[0]) > dead_zone {
        amount := (math.abs(axis_right[0]) - dead_zone) / range
        direction: f32 = 1.0 if axis_right[0] > 0 else -1.0
        camera.rotation.y += amount * direction * rotation_speed
        changed = true
    }
    if math.abs(axis_right[1]) > dead_zone {
        amount := (math.abs(axis_right[1]) - dead_zone) / range
        direction: f32 = 1.0 if axis_right[1] > 0 else -1.0
        camera.rotation.x -= amount * direction * rotation_speed
        changed = true
    }

    if changed {
        camera_update_view_matrix(camera)
    }
    return changed
}

/*
Rebuilds the view matrix and shader-facing eye vector from `position` and
`rotation`.

The view matrix is `camera_rotation_matrix(rotation) * translate(-position)`.
`view_pos` is the world-space eye as a vec4 with w = 1. No renderer-specific
Y flip is applied here; every backend consumes WebGPU-style Y-up clip space.
*/
camera_update_view_matrix :: proc(camera: ^Camera) {
    assert(camera != nil)
    rotation := camera_rotation_matrix(camera.rotation)
    translation := la.matrix4_translate_f32(-camera.position)
    camera.matrices.view = rotation * translation
    camera.view_pos = {camera.position.x, camera.position.y, camera.position.z, 1}
    camera.updated = true
}

/*
Sets the world-space eye position, updates the view matrix and marks the
camera changed.

For an orbit camera whose target should remain on the view axis, prefer
`camera_set_orbit()` or `camera_look_at()`.
*/
camera_set_position :: proc(camera: ^Camera, position: la.Vector3f32) {
    assert(camera != nil)
    camera.position = position
    camera_update_view_matrix(camera)
}

/*
Sets the Y-up view rotation in degrees (pitch, yaw, roll) and updates the view
matrix.

This only changes the view orientation; it does not reposition an orbit eye.
Use `camera_rotate()` for orbit input or `camera_set_orbit()` / `camera_look_at()`
to establish a tracked orbit pose.
*/
camera_set_rotation :: proc(camera: ^Camera, rotation: la.Vector3f32) {
    assert(camera != nil)
    camera.rotation = rotation
    camera_update_view_matrix(camera)
}

/*
Places the camera in orbit mode around `target`.

The eye is placed `radius` units behind `target` along the negative forward
axis of `rotation`, so `target` stays centered on the view axis:

    position = target - camera_forward_from_rotation(rotation) * radius

Inputs:

- `camera`: Camera to configure.
- `target`: World-space orbit pivot.
- `radius`: Non-negative distance from target to eye.
- `rotation`: Y-up view rotation in degrees.
*/
camera_set_orbit :: proc(
    camera: ^Camera,
    target: la.Vector3f32,
    radius: f32,
    rotation: la.Vector3f32,
) {
    assert(camera != nil)
    camera.type = .Orbit
    camera.target = target
    camera.rotation = rotation
    forward := camera_view_to_world_direction(rotation, {0, 0, -1})
    camera.position = target - forward * radius
    camera_update_view_matrix(camera)
}

/*
Aims the camera at `target` from world-space `eye` with +Y up.

Sets `position`, `target` and the roll-free Y-up `rotation` (pitch/yaw), then
updates the view matrix. The camera type is left unchanged.
*/
camera_look_at :: proc(
    camera: ^Camera,
    eye, target: la.Vector3f32,
) {
    assert(camera != nil)
    forward := la.normalize(target - eye)
    pitch := math.asin(clamp(-forward.y, -1, 1))
    yaw := math.atan2(forward.x, -forward.z)
    camera.position = eye
    camera.target = target
    camera.rotation = {
        pitch * (180.0 / math.PI),
        yaw * (180.0 / math.PI),
        0,
    }
    camera_update_view_matrix(camera)
}

/*
Rotates the camera by an Euler delta in degrees.

In `.First_Person` mode this only changes orientation. In `.Orbit` mode the
eye is repositioned around `target` at the current distance so the orbit pivot
stays centered.
*/
camera_rotate :: proc(camera: ^Camera, delta: la.Vector3f32) {
    assert(camera != nil)
    if camera.type == .Orbit {
        offset := camera.position - camera.target
        distance := la.length(offset)
        camera.rotation += delta
        if distance > 0 {
            forward := camera_view_to_world_direction(camera.rotation, {0, 0, -1})
            camera.position = camera.target - forward * distance
        }
    } else {
        camera.rotation += delta
    }
    camera_update_view_matrix(camera)
}

/*
Translates the camera by a world-space offset.

The eye moves by the full offset. In `.Orbit` mode the component of the offset
perpendicular to the view direction also moves `target` (screen-plane panning),
while the component along the view direction only changes the eye-to-target
distance (zoom/dolly).
*/
camera_translate :: proc(camera: ^Camera, delta: la.Vector3f32) {
    assert(camera != nil)
    camera.position += delta
    if camera.type == .Orbit {
        forward := camera_view_to_world_direction(camera.rotation, {0, 0, -1})
        parallel := forward * la.dot(delta, forward)
        camera.target += delta - parallel
    }
    camera_update_view_matrix(camera)
}

camera_set_rotation_speed :: proc(camera: ^Camera, rotation_speed: f32) {
    assert(camera != nil)
    camera.rotation_speed = rotation_speed
}

camera_set_movement_speed :: proc(camera: ^Camera, movement_speed: f32) {
    assert(camera != nil)
    camera.movement_speed = movement_speed
}

// Drops any in-flight mouse or touch drag state so a partially-eased gesture
// cannot bleed into a newly framed model or camera view.
camera_reset_mouse_input :: proc(camera: ^Camera) {
    assert(camera != nil)
    camera.mouse_buttons = {}
    camera.has_mouse_position = false
    camera.touch = {}
    camera.pending_rotate = {}
    camera.pending_translate = {}
}

// `fov` is in degrees.
camera_set_perspective :: proc(camera: ^Camera, fov, aspect, znear, zfar: f32) {
    assert(camera != nil)
    camera.fov = fov
    camera.znear = znear
    camera.zfar = zfar
    camera.matrices.perspective = la.matrix4_perspective_f32(
        camera_degrees_to_radians(fov), aspect, znear, zfar)
}

camera_update_aspect_ratio :: proc(camera: ^Camera, aspect: f32) {
    assert(camera != nil)
    camera.matrices.perspective = la.matrix4_perspective_f32(
        camera_degrees_to_radians(camera.fov), aspect, camera.znear, camera.zfar)
}

camera_moving :: proc(camera: ^Camera) -> bool {
    assert(camera != nil)
    return camera.keys.left || camera.keys.right || camera.keys.up || camera.keys.down
}

camera_get_near_clip :: proc(camera: ^Camera) -> f32 {
    assert(camera != nil)
    return camera.znear
}

camera_get_far_clip :: proc(camera: ^Camera) -> f32 {
    assert(camera != nil)
    return camera.zfar
}

// Converts between clip-space conventions using the same conversion matrices
// as the C framework's camera projection helpers.
camera_projection_matrix_convert_clip_space_near_z :: proc(
    projection: ^la.Matrix4f32,
    destination, source: Camera_Clip_Space_Near_Z,
) {
    assert(projection != nil)
    if destination == source {
        return
    }

    OPENGL_TO_WEBGPU :: la.Matrix4f32{
        1, 0, 0,   0,
        0, 1, 0,   0,
        0, 0, 0.5, 0.5,
        0, 0, 0,   1,
    }
    WEBGPU_TO_OPENGL :: la.Matrix4f32{
        1, 0, 0,  0,
        0, 1, 0,  0,
        0, 0, 2, -1,
        0, 0, 0,  1,
    }

    if destination == .Zero {
        projection^ = OPENGL_TO_WEBGPU * projection^
    } else {
        projection^ = WEBGPU_TO_OPENGL * projection^
    }
}

// The reversed-Z helpers take fovy in radians, like their C counterparts.
camera_perspective_matrix_reversed_z :: proc(
    fovy, aspect, znear, zfar: f32,
) -> (projection: la.Matrix4f32) {
    tan_half_fovy := math.tan(fovy * 0.5)
    range := zfar / (znear - zfar)
    projection[0, 0] = (1 / tan_half_fovy) / aspect
    projection[1, 1] = 1 / tan_half_fovy
    projection[2, 2] = -range - 1
    projection[2, 3] = -znear * range
    projection[3, 2] = -1
    return
}

camera_perspective_matrix_reversed_z_infinite_far :: proc(
    fovy, aspect, znear: f32,
) -> (projection: la.Matrix4f32) {
    tan_half_fovy := math.tan(fovy * 0.5)
    projection[0, 0] = (1 / tan_half_fovy) / aspect
    projection[1, 1] = 1 / tan_half_fovy
    projection[2, 3] = znear
    projection[3, 2] = -1
    return
}

// WebGPU/D3D/Metal [0, 1] projection helper. Pass nil for an infinite far plane.
camera_perspective_zo :: proc(
    fovy, aspect, znear: f32,
    zfar: Maybe(f32),
) -> (projection: la.Matrix4f32) {
    tan_half_fovy := math.tan(fovy * 0.5)
    projection[0, 0] = 1 / (aspect * tan_half_fovy)
    projection[1, 1] = 1 / tan_half_fovy
    projection[3, 2] = -1

    if far, ok := zfar.?; ok && !math.is_inf(far) {
        nf := 1 / (znear - far)
        projection[2, 2] = far * nf
        projection[2, 3] = far * znear * nf
    } else {
        projection[2, 2] = -1
        projection[2, 3] = -znear
    }
    return
}

@(private="file")
camera_set_key :: proc(camera: ^Camera, key: Key, pressed: bool) {
    #partial switch key {
    case .A, .Left:  camera.keys.left  = pressed
    case .D, .Right: camera.keys.right = pressed
    case .W, .Up:    camera.keys.up    = pressed
    case .S, .Down:  camera.keys.down  = pressed
    case:
    }
}

@(private="file")
camera_degrees_to_radians :: #force_inline proc "contextless" (degrees: f32) -> f32 {
    return degrees * (math.PI / 180)
}
