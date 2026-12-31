#+build !js
package application

import "core:math"
import "core:testing"
import la "core:math/linalg"

camera_almost_eq_vec3 :: proc(a, b: la.Vector3f32, eps: f32 = 1e-4) -> bool {
    return math.abs(a.x - b.x) <= eps && math.abs(a.y - b.y) <= eps && math.abs(a.z - b.z) <= eps
}

camera_almost_eq_vec4 :: proc(a, b: la.Vector4f32, eps: f32 = 1e-4) -> bool {
    return (
        math.abs(a.x - b.x) <= eps &&
        math.abs(a.y - b.y) <= eps &&
        math.abs(a.z - b.z) <= eps &&
        math.abs(a.w - b.w) <= eps \
    )
}

camera_transform_point :: proc(
    m: la.Matrix4f32,
    point: la.Vector3f32,
) -> la.Vector4f32 {
    return m * la.Vector4f32{point.x, point.y, point.z, 1}
}

@(test)
camera_init_sets_c_defaults :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)

    testing.expect_value(t, camera.type, Camera_Type.Orbit)
    testing.expect_value(t, camera.rotation_speed, 0.25)
    testing.expect_value(t, camera.movement_speed, 1.0)
    testing.expect_value(t, camera.pan_speed, 0.003)
    testing.expect_value(t, camera.zoom_speed, 0.0015)
    testing.expect_value(t, camera.wheel_speed, 0.5)
    testing.expect_value(t, camera.smoothing_tau, 0.1)
    testing.expect(t, !camera.updated)
    testing.expect_value(t, camera.position, la.Vector3f32{0, 0, 0})
    testing.expect_value(t, camera.rotation, la.Vector3f32{0, 0, 0})
    testing.expect_value(t, camera.target, la.Vector3f32{0, 0, 0})
}

@(test)
camera_set_position_uses_world_space_eye :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    camera_set_position(&camera, {1, 2, 3})

    testing.expect(t, camera_almost_eq_vec3(camera.position, {1, 2, 3}))
    testing.expect(t, camera_almost_eq_vec4(camera.view_pos, {1, 2, 3, 1}))
    // With zero rotation, the view matrix is translate(-position).
    testing.expect(
        t,
        camera_almost_eq_vec4(
            camera_transform_point(camera.matrices.view, {0, 0, 0}),
            {-1, -2, -3, 1},
        ),
    )
}

@(test)
camera_set_orbit_centers_target :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    target := la.Vector3f32{1, 2, 3}
    rotation := la.Vector3f32{20, 30, 10}
    camera_set_orbit(&camera, target, 5, rotation)

    testing.expect_value(t, camera.type, Camera_Type.Orbit)
    testing.expect(t, camera_almost_eq_vec3(camera.target, target))
    testing.expect(t, camera_almost_eq_vec3(camera.rotation, rotation))
    testing.expect(t, math.abs(la.length(camera.position - target) - 5.0) <= 1e-4)

    // The target sits on the view axis in front of the orbit eye.
    view_target := camera_transform_point(camera.matrices.view, target)
    testing.expect(t, abs(view_target.x) <= 1e-4)
    testing.expect(t, abs(view_target.y) <= 1e-4)
    testing.expect(t, abs(view_target.z + 5.0) <= 1e-4)

    // Forward points from the eye toward the target.
    forward := camera_forward(&camera)
    to_target := la.normalize(target - camera.position)
    testing.expect_value(t, la.dot(forward, to_target), 1.0)

    // Rotating an orbit camera keeps the target centered at the same radius.
    previous_position := camera.position
    camera_rotate(&camera, {10, -15, 0})
    testing.expect(t, math.abs(la.length(camera.position - target) - 5.0) <= 1e-4)
    testing.expect(t, !camera_almost_eq_vec3(camera.position, previous_position))
    view_target = camera_transform_point(camera.matrices.view, target)
    testing.expect(t, abs(view_target.x) <= 1e-4)
    testing.expect(t, abs(view_target.y) <= 1e-4)
    testing.expect(t, abs(view_target.z + 5.0) <= 1e-4)
}

@(test)
camera_look_at_uses_world_eye_and_target :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    eye := la.Vector3f32{7.5, 2.5, 2.5}
    target := la.Vector3f32{0, 2.5, 2.5}
    camera_look_at(&camera, eye, target)

    testing.expect(t, camera_almost_eq_vec3(camera.position, eye))
    testing.expect(t, camera_almost_eq_vec3(camera.target, target))
    testing.expect(t, camera_almost_eq_vec3(camera.rotation, {0, -90, 0}))
    testing.expect(t, camera_almost_eq_vec3(camera_forward(&camera), {-1, 0, 0}))

    view_target := camera_transform_point(camera.matrices.view, target)
    testing.expect(t, abs(view_target.x) <= 1e-4)
    testing.expect(t, abs(view_target.y) <= 1e-4)
    testing.expect(t, abs(view_target.z + 7.5) <= 1e-4)
}

@(test)
camera_look_at_preserves_non_zero_y_eye_and_target :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    eye := la.Vector3f32{4, 2.5, -3}
    target := la.Vector3f32{-2, 2.5, 5}
    camera_look_at(&camera, eye, target)

    testing.expect(t, camera_almost_eq_vec3(camera.position, eye))
    testing.expect(t, camera_almost_eq_vec3(camera.target, target))
    testing.expect(t, camera_almost_eq_vec4(camera.view_pos, {4, 2.5, -3, 1}))

    // The view transform maps the world eye to the view-space origin and the
    // target onto negative view Z at the eye-target distance.
    view_eye := camera_transform_point(camera.matrices.view, eye)
    testing.expect(t, abs(view_eye.x) <= 1e-4)
    testing.expect(t, abs(view_eye.y) <= 1e-4)
    testing.expect(t, abs(view_eye.z) <= 1e-4)
    testing.expect_value(t, view_eye.w, 1.0)

    distance := la.length(target - eye)
    view_target := camera_transform_point(camera.matrices.view, target)
    testing.expect(t, abs(view_target.x) <= 1e-4)
    testing.expect(t, abs(view_target.y) <= 1e-4)
    testing.expect(t, abs(view_target.z + distance) <= 1e-4)

    // Forward matches eye->target and +Y stays up in view space.
    forward := camera_forward(&camera)
    testing.expect_value(t, la.dot(forward, la.normalize(target - eye)), 1.0)
    testing.expect(t, camera_up(&camera).y > 0)
}

@(test)
camera_migrated_orbit_pose_matches_reference_view_matrix :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    rotation := la.Vector3f32{25, 23.75, 0}
    camera_set_orbit(&camera, {0, 0, 0}, 3.5, rotation)

    // The reference-style look-at matrix for the Y-up adapted pose is
    // translate({0, 0, -radius}) * R(rotation).
    expected := la.matrix4_translate_f32({0, 0, -3.5}) *
        camera_rotation_matrix(rotation)
    for row in 0 ..< 4 {
        for col in 0 ..< 4 {
            testing.expect(
                t,
                math.abs(camera.matrices.view[row, col] - expected[row, col]) <= 1e-4,
            )
        }
    }

    // The standard world-space eye sits above the target, with no hidden Y
    // negation, and view_pos mirrors that eye with w = 1.
    testing.expect(t, camera.position.y > 0)
    testing.expect(
        t,
        camera_almost_eq_vec4(
            camera.view_pos,
            {camera.position.x, camera.position.y, camera.position.z, 1},
        ),
    )
}

@(test)
camera_translate_splits_orbit_pan_and_zoom :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    camera_set_orbit(&camera, {0, 0, 0}, 5, {0, 0, 0})
    testing.expect(t, camera_almost_eq_vec3(camera.position, {0, 0, 5}))

    // Perpendicular translation pans eye and target together.
    camera_translate(&camera, {1, 2, 0})
    testing.expect(t, camera_almost_eq_vec3(camera.position, {1, 2, 5}))
    testing.expect(t, camera_almost_eq_vec3(camera.target, {1, 2, 0}))

    // Depth translation changes orbit distance without moving the target.
    camera_translate(&camera, {0, 0, -1})
    testing.expect(t, camera_almost_eq_vec3(camera.position, {1, 2, 4}))
    testing.expect(t, camera_almost_eq_vec3(camera.target, {1, 2, 0}))
    testing.expect_value(t, la.length(camera.position - camera.target), 4.0)
}

@(test)
camera_mouse_drag_rotates_from_press_position :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)

    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Left,
        pos    = {10, 20},
        action = .Pressed,
    })
    camera_on_input_event(&camera, Mouse_Motion_Event{pos = {18, 24}})

    // With smoothing enabled the deltas are accumulated (scaled by the 0.25
    // default rotation_speed) and applied by camera_update.
    testing.expect_value(t, camera.pending_rotate.x, 1.0) // 4 px * 0.25
    testing.expect_value(t, camera.pending_rotate.y, 2.0) // 8 px * 0.25
    testing.expect_value(t, camera.rotation.x, 0.0)

    camera_update(&camera, 5.0) // large dt: alpha ~ 1, whole delta applied

    testing.expect_value(t, camera.rotation.x, 1.0)
    testing.expect_value(t, camera.rotation.y, 2.0)
    testing.expect(t, camera.updated)
    testing.expect(t, camera.pending_rotate == la.Vector3f32{0, 0, 0})

    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Left,
        pos    = {18, 24},
        action = .Released,
    })
}

@(test)
camera_mouse_drag_rotates_immediately_without_smoothing :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    camera.smoothing_tau = 0
    camera.rotation_speed = 1 // legacy default

    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Left,
        pos    = {10, 20},
        action = .Pressed,
    })
    camera_on_input_event(&camera, Mouse_Motion_Event{pos = {18, 24}})

    testing.expect_value(t, camera.rotation.x, 4.0)
    testing.expect_value(t, camera.rotation.y, 8.0)
    testing.expect(t, camera.updated)

    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Left,
        pos    = {18, 24},
        action = .Released,
    })

    // Inverted axes apply to their matching screen axis.
    camera.rotation = {}
    camera.invert_dx = true
    camera.invert_dy = true
    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Left,
        pos    = {10, 20},
        action = .Pressed,
    })
    camera_on_input_event(&camera, Mouse_Motion_Event{pos = {18, 24}})
    testing.expect_value(t, camera.rotation.x, -4.0)
    testing.expect_value(t, camera.rotation.y, -8.0)
    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Left,
        pos    = {18, 24},
        action = .Released,
    })
}

@(test)
camera_mouse_pan_and_wheel_use_camera_basis :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    camera.smoothing_tau = 0
    camera.pan_speed = 0.1
    camera.wheel_speed = 0.5
    camera_set_orbit(&camera, {0, 0, 0}, 5, {0, 0, 0})

    // Middle-drag right moves the eye right and drag down moves the eye down;
    // both eye and target translate with the drag.
    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Middle,
        pos    = {10, 20},
        action = .Pressed,
    })
    camera_on_input_event(&camera, Mouse_Motion_Event{pos = {20, 20}})
    testing.expect(t, camera_almost_eq_vec3(camera.position, {1, 0, 5}))
    testing.expect(t, camera_almost_eq_vec3(camera.target, {1, 0, 0}))
    camera_on_input_event(&camera, Mouse_Motion_Event{pos = {20, 30}})
    testing.expect(t, camera_almost_eq_vec3(camera.position, {1, -1, 5}))
    testing.expect(t, camera_almost_eq_vec3(camera.target, {1, -1, 0}))
    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Middle,
        pos    = {20, 30},
        action = .Released,
    })

    // Positive wheel zooms in along the view direction without moving target.
    camera_on_input_event(&camera, Mouse_Wheel_Event{0, 1})
    testing.expect(t, camera_almost_eq_vec3(camera.position, {1, -1, 4.5}))
    testing.expect(t, camera_almost_eq_vec3(camera.target, {1, -1, 0}))
}

@(test)
camera_reset_mouse_input_clears_pending_deltas :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)

    camera_on_input_event(&camera, Mouse_Button_Event{
        button = .Left,
        pos    = {10, 20},
        action = .Pressed,
    })
    camera_on_input_event(&camera, Mouse_Motion_Event{pos = {18, 24}})
    camera_on_input_event(&camera, Touch_Event{
        id    = 1,
        phase = .Down,
        pos   = {30, 40},
    })

    camera_reset_mouse_input(&camera)
    testing.expect(t, camera.pending_rotate == la.Vector3f32{})
    testing.expect(t, camera.pending_translate == la.Vector3f32{})
    testing.expect(t, !camera.mouse_buttons.left)
    testing.expect(t, !camera.has_mouse_position)
    testing.expect(t, !camera_touch_active(&camera))
}

@(test)
camera_single_touch_drag_rotates_like_left_mouse :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    camera.smoothing_tau = 0
    camera.rotation_speed = 1

    camera_on_input_event(&camera, Touch_Event{
        id    = 7,
        phase = .Down,
        pos   = {10, 20},
    })
    testing.expect(t, camera_touch_active(&camera))

    camera_on_input_event(&camera, Touch_Event{
        id    = 7,
        phase = .Move,
        pos   = {18, 24},
    })
    testing.expect_value(t, camera.rotation.x, 4.0)
    testing.expect_value(t, camera.rotation.y, 8.0)
    testing.expect(t, camera.updated)

    camera_on_input_event(&camera, Touch_Event{
        id    = 7,
        phase = .Up,
        pos   = {18, 24},
    })
    testing.expect(t, !camera_touch_active(&camera))
}

@(test)
camera_two_finger_drag_pans_and_pinch_dollies :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    camera.smoothing_tau = 0
    camera.pan_speed = 0.1
    camera_set_orbit(&camera, {0, 0, 0}, 5, {0, 0, 0})

    // Two fingers 100 px apart centered at x = 50. Moving both right by 10 px
    // pans the orbit target left by 10 * pan_speed without changing distance.
    camera_on_input_event(&camera, Touch_Event{id = 1, phase = .Down, pos = {0, 0}})
    camera_on_input_event(&camera, Touch_Event{id = 2, phase = .Down, pos = {100, 0}})
    camera_on_input_event(&camera, Touch_Event{id = 1, phase = .Move, pos = {10, 0}})
    camera_on_input_event(&camera, Touch_Event{id = 2, phase = .Move, pos = {110, 0}})
    testing.expect(t, camera_almost_eq_vec3(camera.position, {-1, 0, 5}))
    testing.expect(t, camera_almost_eq_vec3(camera.target, {-1, 0, 0}))

    // Spreading the fingers from 100 px to 150 px around the same midpoint
    // keeps the target fixed and shrinks the orbit radius by 100 / 150.
    camera_on_input_event(&camera, Touch_Event{id = 1, phase = .Move, pos = {-15, 0}})
    camera_on_input_event(&camera, Touch_Event{id = 2, phase = .Move, pos = {135, 0}})
    testing.expect(t, camera_almost_eq_vec3(camera.target, {-1, 0, 0}))
    testing.expect(
        t,
        camera_almost_eq_vec3(camera.position, {-1, 0, 10.0 / 3.0}),
    )

    // Lifting one finger resumes single-finger orbit from the remaining finger
    // without a jump; lifting the last finger clears the gesture state.
    camera_on_input_event(&camera, Touch_Event{id = 1, phase = .Up, pos = {-15, 0}})
    testing.expect(t, camera_touch_active(&camera))
    previous_rotation := camera.rotation
    camera_on_input_event(&camera, Touch_Event{id = 2, phase = .Move, pos = {135, 0}})
    testing.expect(t, camera_almost_eq_vec3(camera.rotation, previous_rotation))
    camera_on_input_event(&camera, Touch_Event{id = 2, phase = .Up, pos = {135, 0}})
    testing.expect(t, !camera_touch_active(&camera))
}

@(test)
camera_first_person_keyboard_moves_forward :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    camera.type = .First_Person
    camera_on_input_event(&camera, Key_Event{key = .W, action = .Pressed})
    camera_update(&camera, 2.0)

    // Rotation zero means forward is world -Z; the eye moves two units there.
    testing.expect_value(t, camera.position.x, 0.0)
    testing.expect_value(t, camera.position.y, 0.0)
    testing.expect_value(t, camera.position.z, -2.0)
    testing.expect(t, camera.updated)

    camera_on_input_event(&camera, Key_Event{key = .W, action = .Released})
    testing.expect(t, !camera_moving(&camera))
}

@(test)
camera_gamepad_rotation_uses_rotation_speed :: proc(t: ^testing.T) {
    camera: Camera
    camera_init(&camera)
    camera.type = .First_Person
    camera.rotation_speed = 0.5
    camera.movement_speed = 10

    changed := camera_update_pad(&camera, {0, 0}, {1, 0}, 1.0)
    testing.expect(t, changed)
    testing.expect(
        t,
        math.abs(camera.rotation.y - 0.5 * 50.0) <= 1e-4,
    )
}

@(test)
camera_rotation_matrix_matches_euler_order :: proc(t: ^testing.T) {
    rotation := la.Vector3f32{20, 30, 10}
    rotation_matrix := camera_rotation_matrix(rotation)

    // The rotation is Rx * Ry * Rz.
    expected := la.MATRIX4F32_IDENTITY
    expected = expected * la.matrix4_rotate_f32(
        math.to_radians(rotation.x), {1, 0, 0})
    expected = expected * la.matrix4_rotate_f32(
        math.to_radians(rotation.y), {0, 1, 0})
    expected = expected * la.matrix4_rotate_f32(
        math.to_radians(rotation.z), {0, 0, 1})

    for row in 0 ..< 4 {
        for col in 0 ..< 4 {
            testing.expect_value(t, rotation_matrix[row, col], expected[row, col])
        }
    }
}

@(test)
camera_clip_space_conversion_round_trips_identity :: proc(t: ^testing.T) {
    projection := la.MATRIX4F32_IDENTITY
    camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    testing.expect_value(t, projection[2, 2], 0.5)
    testing.expect_value(t, projection[2, 3], 0.5)

    camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Negative_One,
        .Zero,
    )
    for y in 0..<4 {
        for x in 0..<4 {
            expected := f32(1) if y == x else f32(0)
            testing.expect_value(t, projection[y, x], expected)
        }
    }
}
