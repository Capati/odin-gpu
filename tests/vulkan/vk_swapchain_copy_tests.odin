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
Regression tests for copying swapchain images to buffers.

Swapchain images reset their initialization state on every fresh acquire. A copy
before any write/clear must therefore read zeros, including when a previously
used swapchain image is acquired again. Host writes and stored render passes mark
the image initialized and preserve their contents; partial writes zero-fill the
rest, and discarded attachments become undefined again (so a later copy reads
zeros).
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
    queue:      gpu.Queue,
    format:     gpu.Texture_Format,
    width:      u32,
    height:     u32,
    row_pitch:  u32,
    image_bytes: int,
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
vk_swapchain_copy_configure :: proc(
    t: ^testing.T,
    fixture: ^VK_Swapchain_Copy_Fixture,
) -> bool {
    caps := gpu.surface_get_capabilities(fixture.surface, fixture.adapter, context.allocator)
    defer gpu.surface_capabilities_free_members(caps, context.allocator)
    if len(caps.formats) == 0 {
        return false
    }
    if .Copy_Src not_in caps.usages || .Copy_Dst not_in caps.usages {
        return false
    }

    // Pick an 8-bit color format so raw copy bytes can be compared directly.
    candidates := [4]gpu.Texture_Format {
        .BGRA8_Unorm,
        .RGBA8_Unorm,
        .BGRA8_Unorm_Srgb,
        .RGBA8_Unorm_Srgb,
    }
    for candidate in candidates {
        for supported in caps.formats {
            if supported == candidate {
                fixture.format = candidate
                break
            }
        }
        if fixture.format != .Undefined {
            break
        }
    }
    if fixture.format == .Undefined {
        return false
    }

    config := gpu.surface_get_default_config(
        fixture.surface,
        fixture.adapter,
        64,
        64,
        context.allocator,
    )
    config.device = fixture.device
    config.format = fixture.format
    config.usage = {.Render_Attachment, .Copy_Src, .Copy_Dst}
    gpu.surface_configure(fixture.surface, config)
    resolved, configured := gpu.surface_get_configuration(fixture.surface)
    testing.expectf(
        t,
        configured,
        "surface configuration failed: %s",
        vk_swapchain_copy_error_text(),
    )
    if !configured {
        return false
    }
    fixture.width = resolved.width
    fixture.height = resolved.height
    row_bytes := fixture.width * 4
    fixture.row_pitch = (row_bytes + gpu.COPY_BYTES_PER_ROW_ALIGNMENT - 1) &
        ~u32(gpu.COPY_BYTES_PER_ROW_ALIGNMENT - 1)
    fixture.image_bytes = int(fixture.row_pitch) * int(fixture.height)
    return fixture.width >= 4 && fixture.height >= 4
}

@(private = "file")
vk_swapchain_copy_acquire :: proc(
    t: ^testing.T,
    fixture: ^VK_Swapchain_Copy_Fixture,
    label: string,
) -> (frame: gpu.Surface_Texture, ok: bool) {
    frame = gpu.surface_get_current_texture(fixture.surface)
    testing.expectf(t, frame.status == .Success, "%s swapchain acquire failed: %v", label, frame.status)
    if frame.status != .Success {
        return frame, false
    }
    return frame, true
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
            layout = {
                offset         = 0,
                bytes_per_row  = fixture.row_pitch,
                rows_per_image = fixture.height,
            },
        },
        {width = fixture.width, height = fixture.height, depth_or_array_layers = 1},
    )
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf != {} {
        gpu.queue_submit(fixture.queue, {cmdbuf})
        gpu.command_buffer_release(cmdbuf)
    }

    mapped := gpu.buffer_map_sync(readback, .Read, 0, uint(fixture.image_bytes))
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

@(private = "file")
vk_swapchain_expect_zero :: proc(
    t: ^testing.T,
    fixture: ^VK_Swapchain_Copy_Fixture,
    bytes: [^]u8,
    label: string,
) {
    mismatches := 0
    for y in 0 ..< int(fixture.height) {
        for x in 0 ..< int(fixture.width) {
            base := y * int(fixture.row_pitch) + x * 4
            for channel in 0 ..< 4 {
                if bytes[base + channel] != 0 {
                    mismatches += 1
                }
            }
        }
    }
    testing.expectf(t, mismatches == 0, "%s: %d non-zero bytes", label, mismatches)
}

@(private = "file")
vk_swapchain_expect_solid :: proc(
    t: ^testing.T,
    fixture: ^VK_Swapchain_Copy_Fixture,
    bytes: [^]u8,
    color: [4]u8,
    label: string,
) {
    mismatches := 0
    for y in 0 ..< int(fixture.height) {
        for x in 0 ..< int(fixture.width) {
            base := y * int(fixture.row_pitch) + x * 4
            for channel in 0 ..< 4 {
                if bytes[base + channel] != color[channel] {
                    mismatches += 1
                }
            }
        }
    }
    testing.expectf(
        t,
        mismatches == 0,
        "%s: %d bytes differ from (%d,%d,%d,%d)",
        label,
        mismatches,
        color[0],
        color[1],
        color[2],
        color[3],
    )
}

@(private = "file")
vk_swapchain_expect_partial_pattern :: proc(
    t: ^testing.T,
    fixture: ^VK_Swapchain_Copy_Fixture,
    bytes: [^]u8,
    pattern: [4 * 4 * 4]u8,
    label: string,
) {
    mismatches := 0
    for y in 0 ..< int(fixture.height) {
        for x in 0 ..< int(fixture.width) {
            base := y * int(fixture.row_pitch) + x * 4
            for channel in 0 ..< 4 {
                expected := u8(0)
                if x < 4 && y < 4 {
                    expected = pattern[(y * 4 + x) * 4 + channel]
                }
                if bytes[base + channel] != expected {
                    mismatches += 1
                }
            }
        }
    }
    testing.expectf(t, mismatches == 0, "%s: %d bytes differ from partial write pattern", label, mismatches)
}

@(private = "file")
vk_swapchain_clear_and_copy :: proc(
    t: ^testing.T,
    fixture: ^VK_Swapchain_Copy_Fixture,
    texture: gpu.Texture,
    readback: gpu.Buffer,
    color: gpu.Color,
    store: gpu.Store_Op,
) -> rawptr {
    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "swapchain view creation failed")
    if view == {} {
        return nil
    }
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return nil
    }
    pass := gpu.command_encoder_begin_render_pass(
        encoder,
        {
            color_attachments = []gpu.Render_Pass_Color_Attachment {
                {
                    view = view,
                    ops = {
                        load        = .Clear,
                        store       = store,
                        clear_value = color,
                    },
                },
            },
        },
    )
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    render_cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if render_cmdbuf == {} {
        return nil
    }
    gpu.queue_submit(fixture.queue, {render_cmdbuf})
    gpu.command_buffer_release(render_cmdbuf)

    return vk_swapchain_copy_readback(t, fixture, texture, readback)
}

@(private = "file")
vk_swapchain_store_then_discard_and_copy :: proc(
    t: ^testing.T,
    fixture: ^VK_Swapchain_Copy_Fixture,
    texture: gpu.Texture,
    readback: gpu.Buffer,
) -> rawptr {
    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "swapchain view creation failed")
    if view == {} {
        return nil
    }
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(fixture.device)
    if encoder == {} {
        return nil
    }
    // First pass defines the image (red, stored), second pass discards it again
    // (blue clear with Store_Discard). The copy must see undefined contents and
    // therefore zero, not the red or blue clear color.
    for color in ([2]gpu.Color{gpu.COLOR_RED, gpu.COLOR_BLUE}) {
        store: gpu.Store_Op = .Store if color == gpu.COLOR_RED else .Discard
        pass := gpu.command_encoder_begin_render_pass(
            encoder,
            {
                color_attachments = []gpu.Render_Pass_Color_Attachment {
                    {
                        view = view,
                        ops = {
                            load        = .Clear,
                            store       = store,
                            clear_value = color,
                        },
                    },
                },
            },
        )
        gpu.render_pass_end(pass)
        gpu.render_pass_release(pass)
    }
    render_cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if render_cmdbuf == {} {
        return nil
    }
    gpu.queue_submit(fixture.queue, {render_cmdbuf})
    gpu.command_buffer_release(render_cmdbuf)

    return vk_swapchain_copy_readback(t, fixture, texture, readback)
}

@(test)
test_vk_swapchain_copy_initialization_and_contents :: proc(t: ^testing.T) {
    fixture, ok := vk_swapchain_copy_fixture_create()
    testing.expect(t, ok, "failed to create swapchain copy fixture")
    if !ok {
        return
    }
    defer vk_swapchain_copy_fixture_destroy(&fixture)
    if !vk_swapchain_copy_configure(t, &fixture) {
        return
    }

    readback := gpu.device_create_buffer(
        fixture.device,
        {
            label = "swapchain copy readback",
            size  = u64(fixture.image_bytes),
            usage = {.Map_Read, .Copy_Dst},
        },
    )
    testing.expect(t, readback != {}, "failed to create swapchain copy readback buffer")
    if readback == {} {
        return
    }
    defer gpu.buffer_release(readback)

    // Fresh acquire, no write: copy reads zeros.
    fresh, fresh_ok := vk_swapchain_copy_acquire(t, &fixture, "fresh")
    if !fresh_ok {
        return
    }
    mapped := vk_swapchain_copy_readback(t, &fixture, fresh.texture, readback)
    if mapped != nil {
        vk_swapchain_expect_zero(t, &fixture, ([^]u8)(mapped), "fresh pre-write copy")
        gpu.buffer_unmap(readback)
    }
    _ = gpu.surface_texture_present(fresh)
    gpu.texture_release(fresh.texture)

    // Partial host write: written pixels keep their bytes, untouched pixels are
    // zero, and copy-into-image writes mark the image initialized.
    partial, partial_ok := vk_swapchain_copy_acquire(t, &fixture, "partial write")
    if !partial_ok {
        return
    }
    pattern: [4 * 4 * 4]u8
    for i in 0 ..< len(pattern) {
        pattern[i] = u8(10 + i % 4 * 10)
    }
    gpu.queue_write_texture(
        fixture.queue,
        {texture = partial.texture, aspect = .All},
        pattern[:],
        {bytes_per_row = 4 * 4, rows_per_image = 4},
        {width = 4, height = 4, depth_or_array_layers = 1},
    )
    mapped = vk_swapchain_copy_readback(t, &fixture, partial.texture, readback)
    if mapped != nil {
        vk_swapchain_expect_partial_pattern(t, &fixture, ([^]u8)(mapped), pattern, "partial write copy")
        gpu.buffer_unmap(readback)
    }
    _ = gpu.surface_texture_present(partial)
    gpu.texture_release(partial.texture)

    // Render store: contents are preserved through a separate copy encoder.
    rendered, rendered_ok := vk_swapchain_copy_acquire(t, &fixture, "render")
    if !rendered_ok {
        return
    }
    rendered_texture := rendered.texture
    mapped = vk_swapchain_clear_and_copy(
        t,
        &fixture,
        rendered.texture,
        readback,
        gpu.COLOR_RED,
        .Store,
    )
    if mapped != nil {
        is_bgra := fixture.format == .BGRA8_Unorm || fixture.format == .BGRA8_Unorm_Srgb
        red := [4]u8{0, 0, 255, 255} if is_bgra else [4]u8{255, 0, 0, 255}
        vk_swapchain_expect_solid(t, &fixture, ([^]u8)(mapped), red, "render-then-copy")
        gpu.buffer_unmap(readback)
    }
    _ = gpu.surface_texture_present(rendered)
    gpu.texture_release(rendered.texture)

    // Render discard: discarded contents become undefined and a later copy sees
    // zeros, not the discarded clear color.
    discarded, discarded_ok := vk_swapchain_copy_acquire(t, &fixture, "discard")
    if !discarded_ok {
        return
    }
    mapped = vk_swapchain_store_then_discard_and_copy(
        t,
        &fixture,
        discarded.texture,
        readback,
    )
    if mapped != nil {
        vk_swapchain_expect_zero(t, &fixture, ([^]u8)(mapped), "discarded-attachment copy")
        gpu.buffer_unmap(readback)
    }
    _ = gpu.surface_texture_present(discarded)
    gpu.texture_release(discarded.texture)

    // Reacquire a previously rendered image with no writes in between: the
    // per-acquire reset makes a pre-write copy read zeros again.
    reused := false
    for _ in 0 ..< 16 {
        probe, probe_ok := vk_swapchain_copy_acquire(t, &fixture, "reuse probe")
        if !probe_ok {
            return
        }
        if probe.texture == rendered_texture {
            mapped = vk_swapchain_copy_readback(t, &fixture, probe.texture, readback)
            if mapped != nil {
                vk_swapchain_expect_zero(t, &fixture, ([^]u8)(mapped), "reused pre-write copy")
                gpu.buffer_unmap(readback)
            }
            reused = true
            _ = gpu.surface_texture_present(probe)
            gpu.texture_release(probe.texture)
            break
        }
        _ = gpu.surface_texture_present(probe)
        gpu.texture_release(probe.texture)
    }
    testing.expect(t, reused, "did not reacquire a previously rendered swapchain image")

    testing.expect_value(t, vk_swapchain_copy_errors, 0)
}
