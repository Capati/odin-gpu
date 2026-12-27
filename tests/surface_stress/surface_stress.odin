// Single-threaded Vulkan surface lifecycle stress test, standalone: no example
// framework involved. Creates its own window, device and surface directly
// through gpu plus GLFW, then repeatedly unconfigures and reconfigures the
// surface between frames while exercising the abandonment paths (unfinished
// encoders, unsubmitted command buffers, discarded frames, plain presents).
//
// The Vulkan backend is single-threaded by contract, so the reconfiguration is
// performed inline between frames rather than from worker threads.
// Exits on its own with an explicit PASS line.
#+build windows
package main

// Core
import "core:fmt"
import "core:os"
import "core:strings"

import win32 "core:sys/windows"

// Vendor
import "vendor:glfw"

// Local
import "../../gpu"

TITLE  :: "Vulkan Surface Stress"
WIDTH  :: 640
HEIGHT :: 480

SURFACE_STRESS_RECONFIGURES    :: 8
SURFACE_STRESS_REQUIRED_FRAMES :: 12

Stress_State :: struct {
    instance:    gpu.Instance,
    adapter:     gpu.Adapter,
    device:      gpu.Device,
    queue:       gpu.Queue,
    surface:     gpu.Surface,
    config:      gpu.Surface_Configuration,
    window:      glfw.WindowHandle,
    render_pass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
    frames:                    int,
    no_draw_frames:            int,
    abandoned_encoders:        int,
    abandoned_command_buffers: int,
    reconfigures:              int,
}

state: Stress_State

setup_window :: proc() -> glfw.WindowHandle {
    if !glfw.Init() {
        fmt.eprintln("surface_stress: glfw.Init failed")
        return nil
    }

    ta := context.temp_allocator
    c_title := strings.clone_to_cstring(TITLE, ta)

    glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
    window := glfw.CreateWindow(i32(WIDTH), i32(HEIGHT), c_title, nil, nil)
    assert(window != nil)
    return window
}

setup_device :: proc(window: glfw.WindowHandle) -> bool {
    instance_descriptor: gpu.Instance_Descriptor
    when ODIN_DEBUG {
        instance_descriptor.flags = {.Debug, .Validation}
    }
    instance := gpu.create_instance(context.allocator, instance_descriptor)
    if instance == {} {
        fmt.eprintln("surface_stress: instance creation failed")
        return false
    }

    surface := gpu.instance_create_surface(instance, {
        label  = TITLE,
        source = gpu.Surface_Source_Windows_HWND {
            hinstance = win32.GetModuleHandleW(nil),
            hwnd      = glfw.GetWin32Window(window),
        },
    })
    if surface == {} {
        fmt.eprintln("surface_stress: surface creation failed")
        return false
    }

    // Native instances are Vulkan-only, so no backend filter is needed.
    adapter := gpu.instance_create_adapter(instance, {
        power_preference       = .High_Performance,
        force_fallback_adapter = false,
        compatible_surface     = surface,
    })
    if adapter == {} {
        fmt.eprintln("surface_stress: no compatible adapter")
        return false
    }

    caps := gpu.surface_get_capabilities(surface, adapter, context.allocator)
    if len(caps.formats) == 0 {
        fmt.eprintln("surface_stress: surface has no formats")
        return false
    }
    format := caps.formats[0]
    present_mode := gpu.Present_Mode.Fifo
    for m in caps.present_modes {
        if m == .Mailbox {
            present_mode = m
            break
        }
    }
    gpu.surface_capabilities_free_members(caps, context.allocator)

    device := gpu.adapter_create_device(adapter, {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        default_queue   = {},
    })
    if device == {} {
        fmt.eprintln("surface_stress: device creation failed")
        return false
    }
    queue := gpu.device_get_queue(device)
    if queue == {} {
        fmt.eprintln("surface_stress: no default queue")
        return false
    }

    width, height := framebuffer_size(window)
    state.config = gpu.Surface_Configuration {
        device                        = device,
        usage                         = {.Render_Attachment},
        format                        = format,
        width                         = width,
        height                        = height,
        present_mode                  = present_mode,
        desired_maximum_frame_latency = 2,
        alpha_mode                    = .Opaque,
    }
    gpu.surface_configure(surface, state.config)

    state.window = window
    state.instance = instance
    state.adapter = adapter
    state.device = device
    state.queue = queue
    state.surface = surface
    return true
}

framebuffer_size :: proc(window: glfw.WindowHandle) -> (width, height: u32) {
    iw, ih := glfw.GetFramebufferSize(window)
    return u32(iw), u32(ih)
}

// Replaces the swapchain between frames. Must not run while an image is
// acquired, which is why the main loop calls it after the frame was presented
// or discarded.
reconfigure_surface :: proc() {
    gpu.surface_unconfigure(state.surface)
    width, height := framebuffer_size(state.window)
    state.config.width = width
    state.config.height = height
    gpu.surface_configure(state.surface, state.config)
    state.reconfigures += 1
}

iterate :: proc() -> bool {
    tex := gpu.surface_get_current_texture(state.surface)
    if tex.status != .Success {
        if tex.texture != {} {
            gpu.texture_release(tex.texture)
        }
        return true
    }
    view := gpu.texture_create_view(tex.texture)

    switch state.frames % 4 {
    case 0:
        // Deliberately do not create an encoder. Present must still consume the
        // acquire semaphore and leave this image in PRESENT_SRC_KHR.
        state.no_draw_frames += 1
    case 1:
        // Abandon an encoder with an open render pass.
        encoder := gpu.device_create_command_encoder(state.device)
        state.render_pass.colors[0].view = view
        pass := gpu.command_encoder_begin_render_pass(encoder, state.render_pass.descriptor)
        gpu.render_pass_release(pass)
        gpu.command_encoder_release(encoder)
        state.abandoned_encoders += 1
        state.no_draw_frames += 1
    case 2:
        // Finish an encoder but abandon its command buffer without submitting.
        encoder := gpu.device_create_command_encoder(state.device)
        state.render_pass.colors[0].view = view
        pass := gpu.command_encoder_begin_render_pass(encoder, state.render_pass.descriptor)
        gpu.render_pass_end(pass)
        gpu.render_pass_release(pass)
        command_buffer := gpu.command_encoder_finish(encoder)
        gpu.command_buffer_release(command_buffer)
        gpu.command_encoder_release(encoder)
        state.abandoned_command_buffers += 1
        state.no_draw_frames += 1
    case 3:
        encoder := gpu.device_create_command_encoder(state.device)
        defer gpu.command_encoder_release(encoder)

        state.render_pass.colors[0].view = view
        pass := gpu.command_encoder_begin_render_pass(encoder, state.render_pass.descriptor)
        defer gpu.render_pass_release(pass)
        gpu.render_pass_end(pass)

        command_buffer := gpu.command_encoder_finish(encoder)
        defer gpu.command_buffer_release(command_buffer)
        gpu.queue_submit(state.queue, {command_buffer})

        gpu.texture_view_release(view)
        gpu.texture_release(tex.texture)
        gpu.surface_texture_present(tex)
    }

    if state.frames%4 != 3 {
        // The abandonment paths must cancel their acquired command buffer before
        // presenting the frame with the internal fallback command buffer.
        gpu.texture_view_release(view)
        gpu.texture_release(tex.texture)
        gpu.surface_texture_discard(tex)
    }

    state.frames += 1
    return state.frames < SURFACE_STRESS_REQUIRED_FRAMES ||
        state.reconfigures < SURFACE_STRESS_RECONFIGURES
}

teardown :: proc(window: glfw.WindowHandle) {
    if state.frames < SURFACE_STRESS_REQUIRED_FRAMES ||
       state.reconfigures != SURFACE_STRESS_RECONFIGURES {
        fmt.printfln(
            "SURFACE_STRESS FAIL frames=%d reconfigures=%d no_draws=%d abandoned_encoders=%d abandoned_command_buffers=%d",
            state.frames,
            state.reconfigures,
            state.no_draw_frames,
            state.abandoned_encoders,
            state.abandoned_command_buffers,
        )
    } else {
        fmt.printfln(
            "SURFACE_STRESS PASS frames=%d reconfigures=%d no_draws=%d abandoned_encoders=%d abandoned_command_buffers=%d",
            state.frames,
            state.reconfigures,
            state.no_draw_frames,
            state.abandoned_encoders,
            state.abandoned_command_buffers,
        )
    }
    os.flush(os.stdout)

    gpu.adapter_release(state.adapter)
    gpu.surface_release(state.surface)
    gpu.queue_release(state.queue)
    gpu.device_release(state.device)
    gpu.instance_release(state.instance)

    glfw.DestroyWindow(window)
    glfw.Terminate()
}

main :: proc() {
    window := setup_window()
    if window == nil {
        os.exit(1)
    }

    if !setup_device(window) {
        glfw.DestroyWindow(window)
        glfw.Terminate()
        os.exit(1)
    }

    state.render_pass.colors[0] = {
        ops = {.Clear, .Store, gpu.COLOR_BLUE},
    }
    state.render_pass.descriptor = {
        label             = "Surface stress pass",
        color_attachments = state.render_pass.colors[:],
    }

    for state.frames < SURFACE_STRESS_REQUIRED_FRAMES ||
        state.reconfigures < SURFACE_STRESS_RECONFIGURES {
        glfw.PollEvents()
        if glfw.WindowShouldClose(window) {
            break
        }
        if !iterate() {
            break
        }
        // Between frames: no image is acquired here, so replacing the swapchain
        // is legal.
        if state.reconfigures < SURFACE_STRESS_RECONFIGURES && state.frames % 2 == 0 {
            reconfigure_surface()
        }
    }

    teardown(window)
}
