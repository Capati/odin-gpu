#+build windows
package vulkan_tests

// Core
import "core:testing"
import win32 "core:sys/windows"

// Vendor
import "vendor:glfw"

// Local
import gpu "../../gpu"

/*
Regression test for copying a swapchain image to a buffer.

A swapchain image is owned by the presentation engine and is not tracked as
zero-initialized by the memory-init system. Reading one must not inject a
pre-copy clear: host-written contents before any render, and rendered contents
from a separate command encoder, must both reach the readback buffer unchanged.
*/

@(thread_local)
vk_swapchain_copy_errors: int
@(thread_local)
vk_swapchain_copy_error_buf: [512]u8
@(thread_local)
vk_swapchain_copy_error_len: int

@(private = "file")
vk_swapchain_copy_error_cb :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    vk_swapchain_copy_errors += 1
    n := min(len(message), len(vk_swapchain_copy_error_buf))
    for i in 0 ..< n {
        vk_swapchain_copy_error_buf[i] = message[i]
    }
    vk_swapchain_copy_error_len = n
}

@(private = "file")
vk_swapchain_copy_error_text :: proc() -> string {
    return string(vk_swapchain_copy_error_buf[:vk_swapchain_copy_error_len])
}

@(private = "file")
VK_Swapchain_Copy_Fixture :: struct {
    window:   glfw.WindowHandle,
    instance: gpu.Instance,
    surface:  gpu.Surface,
    adapter:  gpu.Adapter,
    device:   gpu.Device,
    queue:    gpu.Queue,
}

@(private = "file")
vk_swapchain_copy_fixture_create :: proc() -> (fixture: VK_Swapchain_Copy_Fixture, ok: bool) {
    if !glfw.Init() {
        return
    }
    glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
    glfw.WindowHint(glfw.VISIBLE, 0)
    fixture.window = glfw.CreateWindow(64, 64, "swapchain copy test", nil, nil)
    if fixture.window == nil {
        glfw.Terminate()
        return
    }

    fixture.instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if fixture.instance == nil {
        glfw.DestroyWindow(fixture.window)
        glfw.Terminate()
        return
    }

    fixture.surface = gpu.instance_create_surface(
        fixture.instance,
        {
            label = "swapchain copy test surface",
            source = gpu.Surface_Source_Windows_HWND {
                hinstance = win32.GetModuleHandleW(nil),
                hwnd = glfw.GetWin32Window(fixture.window),
            },
        },
    )
    if fixture.surface == nil {
        glfw.DestroyWindow(fixture.window)
        glfw.Terminate()
        return
    }

    fixture.adapter = gpu.instance_create_adapter(
        fixture.instance,
        {compatible_surface = fixture.surface},
    )
    if fixture.adapter == {} {
        glfw.DestroyWindow(fixture.window)
        glfw.Terminate()
        return
    }

    vk_swapchain_copy_errors = 0
    vk_swapchain_copy_error_len = 0
    fixture.device = gpu.adapter_create_device(
        fixture.adapter,
        {
            required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
            uncaptured_error_callback_info = {callback = vk_swapchain_copy_error_cb},
        },
    )
    if fixture.device == nil {
        glfw.DestroyWindow(fixture.window)
        glfw.Terminate()
        return
    }
    fixture.queue = gpu.device_get_queue(fixture.device)
    ok = true
    return
}

@(private = "file")
vk_swapchain_copy_fixture_destroy :: proc(fixture: ^VK_Swapchain_Copy_Fixture) {
    if fixture.queue != {} {
        gpu.queue_release(fixture.queue)
    }
    if fixture.surface != nil {
        gpu.surface_unconfigure(fixture.surface)
        gpu.surface_release(fixture.surface)
    }
    if fixture.device != nil {
        gpu.device_release(fixture.device)
    }
    if fixture.adapter != {} {
        gpu.adapter_release(fixture.adapter)
    }
    if fixture.instance != nil {
        gpu.instance_release(fixture.instance)
    }
    if fixture.window != nil {
        glfw.DestroyWindow(fixture.window)
    }
    glfw.Terminate()
}

@(private = "file")
vk_swapchain_copy_readback :: proc(
    t: ^testing.T,
    fixture: ^VK_Swapchain_Copy_Fixture,
    texture: gpu.Texture,
    readback: gpu.Buffer,
) -> rawptr {
    gpu.device_push_error_scope(fixture.device, .Validation)
    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        popped := vk_test_pop_error_scope(fixture.device)
        testing.expectf(t, false, "command encoder creation failed: %s", vk_test_pop_error_message(&popped))
        return nil
    }
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        {texture = texture, aspect = .All},
        {
            buffer = readback,
            layout = {offset = 0, bytes_per_row = 256, rows_per_image = 4},
        },
        {width = 4, height = 4, depth_or_array_layers = 1},
    )
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf != {} {
        gpu.queue_submit(fixture.queue, {cmdbuf})
        gpu.command_buffer_release(cmdbuf)
    }

    mapped := gpu.buffer_map_sync(readback, .Read, 0, 256 * 4)
    testing.expect(t, mapped != nil, "swapchain copy readback mapping failed")
    popped := vk_test_pop_error_scope(fixture.device)
    testing.expectf(
        t,
        popped.type == .No_Error,
        "swapchain copy reported: %s",
        vk_test_pop_error_message(&popped),
    )
    return mapped
}

@(test)
test_vk_swapchain_copy_before_render_preserves_contents :: proc(t: ^testing.T) {
    fixture, ok := vk_swapchain_copy_fixture_create()
    testing.expect(t, ok, "failed to create swapchain copy fixture")
    if !ok {
        return
    }
    defer vk_swapchain_copy_fixture_destroy(&fixture)

    caps := gpu.surface_get_capabilities(fixture.surface, fixture.adapter, context.allocator)
    defer gpu.surface_capabilities_free_members(caps, context.allocator)
    if len(caps.formats) == 0 {
        return
    }
    if .Copy_Src not_in caps.usages || .Copy_Dst not_in caps.usages {
        // This test exercises readback of the swapchain image; surfaces that
        // cannot use it as a transfer source/destination have nothing to check.
        return
    }

    // Pick an 8-bit color format so raw copy bytes can be compared directly.
    format: gpu.Texture_Format
    candidates := [4]gpu.Texture_Format {
        .BGRA8_Unorm,
        .RGBA8_Unorm,
        .BGRA8_Unorm_Srgb,
        .RGBA8_Unorm_Srgb,
    }
    for candidate in candidates {
        for supported in caps.formats {
            if supported == candidate {
                format = candidate
                break
            }
        }
        if format != .Undefined {
            break
        }
    }
    if format == .Undefined {
        return
    }

    config := gpu.surface_get_default_config(
        fixture.surface,
        fixture.adapter,
        64,
        64,
        context.allocator,
    )
    config.device = fixture.device
    config.format = format
    config.usage = {.Render_Attachment, .Copy_Src, .Copy_Dst}
    gpu.surface_configure(fixture.surface, config)
    _, configured := gpu.surface_get_configuration(fixture.surface)
    testing.expectf(
        t,
        configured,
        "surface configuration failed: %s",
        vk_swapchain_copy_error_text(),
    )
    if !configured {
        return
    }

    readback := gpu.device_create_buffer(
        fixture.device,
        {
            label = "swapchain copy readback",
            size = 256 * 4,
            usage = {.Map_Read, .Copy_Dst},
        },
    )
    testing.expect(t, readback != {}, "failed to create swapchain copy readback buffer")
    if readback == {} {
        return
    }
    defer gpu.buffer_release(readback)

    // Frame 1: prepare known 4x4 pixel contents without rendering, then copy
    // the swapchain image before any render pass touches it.
    first := gpu.surface_get_current_texture(fixture.surface)
    testing.expectf(t, first.status == .Success, "first swapchain acquire failed: %v", first.status)
    if first.status != .Success {
        return
    }
    first_texture := first.texture

    pattern: [4 * 4 * 4]u8
    for i in 0 ..< len(pattern) {
        pattern[i] = u8(10 + i % 4 * 10)
    }
    gpu.queue_write_texture(
        fixture.queue,
        {texture = first.texture, aspect = .All},
        pattern[:],
        {bytes_per_row = 4 * 4, rows_per_image = 4},
        {width = 4, height = 4, depth_or_array_layers = 1},
    )

    mapped := vk_swapchain_copy_readback(t, &fixture, first.texture, readback)
    if mapped != nil {
        bytes := ([^]u8)(mapped)
        for y in 0 ..< 4 {
            for x in 0 ..< 4 {
                base := y * 256 + x * 4
                for channel in 0 ..< 4 {
                    expected := pattern[(y * 4 + x) * 4 + channel]
                    testing.expectf(
                        t,
                        bytes[base + channel] == expected,
                        "pre-render swapchain pixel (%d,%d) channel %d is %d, want %d",
                        x,
                        y,
                        channel,
                        bytes[base + channel],
                        expected,
                    )
                }
            }
        }
        gpu.buffer_unmap(readback)
    }

    _ = gpu.surface_texture_present(first)
    gpu.texture_release(first.texture)

    // Frame 2: the next acquired image has never been written. Render red into
    // it, then copy it from a separate command encoder. Before the fix the copy
    // submitted an init clear for the swapchain image and read back zeros.
    second := gpu.surface_get_current_texture(fixture.surface)
    testing.expectf(t, second.status == .Success, "second swapchain acquire failed: %v", second.status)
    if second.status != .Success {
        return
    }
    defer gpu.texture_release(second.texture)
    testing.expectf(
        t,
        second.texture != first_texture,
        "second acquire reused the host-written swapchain image",
    )

    view := gpu.texture_create_view(second.texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "swapchain view creation failed")
    if view != {} {
        defer gpu.texture_view_release(view)

        encoder := gpu.device_create_command_encoder(fixture.device)
        if encoder != {} {
            pass := gpu.command_encoder_begin_render_pass(
                encoder,
                {
                    color_attachments = []gpu.Render_Pass_Color_Attachment {
                        {
                            view = view,
                            ops = {
                                load = .Clear,
                                store = .Store,
                                clear_value = gpu.COLOR_RED,
                            },
                        },
                    },
                },
            )
            gpu.render_pass_end(pass)
            gpu.render_pass_release(pass)
            render_cmdbuf := gpu.command_encoder_finish(encoder)
            gpu.command_encoder_release(encoder)
            if render_cmdbuf != {} {
                gpu.queue_submit(fixture.queue, {render_cmdbuf})
                gpu.command_buffer_release(render_cmdbuf)
            }

            mapped = vk_swapchain_copy_readback(t, &fixture, second.texture, readback)
            if mapped != nil {
                bytes := ([^]u8)(mapped)
                is_bgra := format == .BGRA8_Unorm || format == .BGRA8_Unorm_Srgb
                expected_0 := u8(0) if is_bgra else u8(255)
                expected_2 := u8(255) if is_bgra else u8(0)
                testing.expectf(
                    t,
                    bytes[0] == expected_0 &&
                    bytes[1] == 0 &&
                    bytes[2] == expected_2 &&
                    bytes[3] == 255,
                    "rendered swapchain pixel is (%d,%d,%d,%d), want red",
                    bytes[0],
                    bytes[1],
                    bytes[2],
                    bytes[3],
                )
                gpu.buffer_unmap(readback)
            }
        }
    }

    _ = gpu.surface_texture_present(second)
    testing.expect_value(t, vk_swapchain_copy_errors, 0)
}
