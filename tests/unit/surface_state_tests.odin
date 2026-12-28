#+build windows, linux
package unit_tests

import "base:runtime"
import "core:testing"
import gpu "../../gpu"

surface_test_present_calls: int
surface_test_discard_calls: int

surface_test_present :: proc(surface: gpu.Surface, loc: runtime.Source_Code_Location) -> gpu.Status {
    surface_test_present_calls += 1
    return .Success
}

surface_test_discard :: proc(surface: gpu.Surface, loc: runtime.Source_Code_Location) -> gpu.Status {
    surface_test_discard_calls += 1
    return .Success
}

@(test)
test_surface_texture_state_validation :: proc(t: ^testing.T) {
    core := new(gpu._Surface_Impl, context.allocator)
    defer free(core, context.allocator)

    api: gpu.Backend_Api
    api.surface.present = surface_test_present
    api.surface.discard = surface_test_discard
    core.active_backend = .Vulkan
    core.backends[.Vulkan] = gpu._Surface_Backend {
        api    = &api,
        native = rawptr(core),
    }
    surface := cast(gpu.Surface)core

    frame_texture := gpu.Texture{handle = 42}
    frame := gpu.Surface_Texture {
        surface = surface,
        texture = frame_texture,
        status  = .Success,
    }

    // No acquired frame: nothing to present or discard.
    surface_test_present_calls = 0
    surface_test_discard_calls = 0
    testing.expect_value(t, gpu.surface_texture_present(frame), gpu.Status.Error)
    testing.expect_value(t, gpu.surface_texture_discard(frame), gpu.Status.Error)
    testing.expect_value(t, surface_test_present_calls, 0)
    testing.expect_value(t, surface_test_discard_calls, 0)

    // A different acquired handle must not present or discard this frame.
    core.acquired_texture = gpu.Texture{handle = 7}
    testing.expect_value(t, gpu.surface_texture_present(frame), gpu.Status.Error)
    testing.expect_value(t, gpu.surface_texture_discard(frame), gpu.Status.Error)
    testing.expect_value(t, surface_test_present_calls, 0)
    testing.expect_value(t, surface_test_discard_calls, 0)

    // A non-success status is rejected even when the handle matches.
    core.acquired_texture = frame_texture
    failed_frame := frame
    failed_frame.status = .Outdated
    testing.expect_value(t, gpu.surface_texture_present(failed_frame), gpu.Status.Error)
    testing.expect_value(t, gpu.surface_texture_discard(failed_frame), gpu.Status.Error)
    testing.expect_value(t, surface_test_present_calls, 0)
    testing.expect_value(t, surface_test_discard_calls, 0)

    // Present consumes the acquired frame once.
    testing.expect_value(t, gpu.surface_texture_present(frame), gpu.Status.Success)
    testing.expect_value(t, surface_test_present_calls, 1)
    testing.expect_value(t, core.acquired_texture, {})
    testing.expect_value(t, gpu.surface_texture_present(frame), gpu.Status.Error)
    testing.expect_value(t, surface_test_present_calls, 1)

    // Discard uses the backend discard hook once and clears the frame.
    core.acquired_texture = frame_texture
    testing.expect_value(t, gpu.surface_texture_discard(frame), gpu.Status.Success)
    testing.expect_value(t, surface_test_discard_calls, 1)
    testing.expect_value(t, core.acquired_texture, {})
    testing.expect_value(t, gpu.surface_texture_discard(frame), gpu.Status.Error)
    testing.expect_value(t, surface_test_discard_calls, 1)
}

@(test)
test_gl_surface_acquire_present_discard_state :: proc(t: ^testing.T) {
    core := new(gpu._Surface_Impl, context.allocator)
    impl := new(gpu.GL_Surface_Impl, context.allocator)
    defer {
        free(impl, context.allocator)
        free(core, context.allocator)
    }

    impl.base = core
    core.backends[gpu.Backend_Type.OpenGL].native = rawptr(impl)
    impl.configured = true
    impl.gl_texture = 1
    swapchain_texture := gpu.Texture{handle = 1}
    impl.swapchain_texture = swapchain_texture
    surface := cast(gpu.Surface)core

    // Present and discard require an acquired frame.
    testing.expect_value(t, gpu.gl_surface_present(surface), gpu.Status.Error)
    testing.expect_value(t, gpu.gl_surface_discard(surface), gpu.Status.Error)

    first := gpu.gl_surface_get_current_texture(surface)
    testing.expect_value(t, first.status, gpu.Surface_Get_Current_Texture_Status.Success)
    testing.expect_value(t, first.texture, swapchain_texture)
    testing.expect(t, impl.acquired)

    // Repeated mid-frame acquires return the outstanding frame.
    second := gpu.gl_surface_get_current_texture(surface)
    testing.expect_value(t, second.status, gpu.Surface_Get_Current_Texture_Status.Success)
    testing.expect_value(t, second.texture, swapchain_texture)

    // Discard releases the frame without presenting it.
    testing.expect_value(t, gpu.gl_surface_discard(surface), gpu.Status.Success)
    testing.expect(t, !impl.acquired)
    testing.expect_value(t, gpu.gl_surface_present(surface), gpu.Status.Error)
    testing.expect_value(t, gpu.gl_surface_discard(surface), gpu.Status.Error)

    // The next acquire succeeds after a discard.
    third := gpu.gl_surface_get_current_texture(surface)
    testing.expect_value(t, third.status, gpu.Surface_Get_Current_Texture_Status.Success)
    testing.expect_value(t, third.texture, swapchain_texture)
    testing.expect(t, impl.acquired)
}
