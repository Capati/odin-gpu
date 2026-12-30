#+build !js
package application

// Core
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

// Vendor
import "vendor:glfw"

// Local packages
import gpu "../../gpu"

when !ODIN_DEBUG {
    // `fmt` is only used by the debug window-title stats block.
    _ :: fmt
}

OS :: struct {
    window: glfw.WindowHandle,
}

os_init :: proc(title: string, width, height: u32) {
    if !glfw.Init() {
        panic("[GLFW] init failure")
    }

    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    c_title := strings.clone_to_cstring(title, ta)

    glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
    if capture_window_hidden() {
        glfw.WindowHint(glfw.VISIBLE, 0)
    }
    g_ctx.os.window = glfw.CreateWindow(i32(width), i32(height), c_title, nil, nil)
    assert(g_ctx.os.window != nil)

    glfw.SetKeyCallback(g_ctx.os.window, key_callback)
    glfw.SetMouseButtonCallback(g_ctx.os.window, mouse_button_callback)
    glfw.SetCursorPosCallback(g_ctx.os.window, cursor_pos_callback)
    glfw.SetScrollCallback(g_ctx.os.window, scroll_callback)
    glfw.SetCharCallback(g_ctx.os.window, char_callback)
    glfw.SetFramebufferSizeCallback(g_ctx.os.window, size_callback)
    glfw.SetWindowIconifyCallback(g_ctx.os.window, minimized_callback)
    glfw.SetWindowFocusCallback(g_ctx.os.window, focus_callback)
}

os_quit :: proc() {
    glfw.DestroyWindow(g_ctx.os.window)
    glfw.Terminate()
}

os_run :: proc() {
    context = g_ctx.custom_ctx
    defer quit()

    target_fps := g_ctx.desc.target_fps

    budget: time.Duration
    if target_fps > 0 {
        budget = time.Second / time.Duration(target_fps)
    }

    last_tick := time.tick_now()
    for !glfw.WindowShouldClose(g_ctx.os.window) {
        // When minimized, don't spin: block on events until restored.
        if g_ctx.is_minimized {
            glfw.WaitEventsTimeout(0.1)
            last_tick = time.tick_now()
            continue
        }

        frame_start := time.tick_now()

        // Wait for the swapchain's frame-latency gate (if any) before sampling
        // input and updating, matching Microsoft's waitable-swapchain pattern.
        gpu.surface_wait_frame(g_ctx.surface)

        glfw.PollEvents()

        delta := f32(time.duration_seconds(time.tick_since(last_tick)))
        last_tick = time.tick_now()

        when ODIN_DEBUG {
            if !capture_active() {
                update_window_title(delta)
            }
        }

        if !iterate_frame(delta) {
            glfw.SetWindowShouldClose(g_ctx.os.window, true)
            break
        }

        // CPU frame pacing after present, before the next poll, so input
        // sampled at the top is as fresh as possible.
        if target_fps > 0 {
            for wait := budget - time.tick_since(frame_start); wait > 0; {
                glfw.WaitEventsTimeout(time.duration_seconds(wait))
                wait = budget - time.tick_since(frame_start)
            }
        }
    }
}

when ODIN_DEBUG {
    // Window title stats are refreshed at most four times a second so the
    // title stays readable and SetWindowTitle stays off the per-frame hot path.
    TITLE_STATS_INTERVAL :: 0.25

    // Match Dear ImGui's Framerate estimate: rolling average over the last
    // 60 frames, which keeps the title stable at vsync.
    TITLE_STATS_WINDOW :: 60

    @(private = "file")
    title_stats: struct {
        elapsed: f32,
        samples: [TITLE_STATS_WINDOW]f32,
        index:   int,
        count:   int,
        sum:     f32,
    }

    @(private = "file")
    update_window_title :: proc(delta: f32) {
        if delta <= 0 {
            return
        }

        stats := &title_stats
        stats.sum += delta - stats.samples[stats.index]
        stats.samples[stats.index] = delta
        stats.index = (stats.index + 1) % TITLE_STATS_WINDOW
        stats.count = min(stats.count + 1, TITLE_STATS_WINDOW)

        stats.elapsed += delta
        if stats.elapsed < TITLE_STATS_INTERVAL {
            return
        }
        stats.elapsed -= TITLE_STATS_INTERVAL

        avg_ms := stats.sum * 1000 / f32(stats.count)
        fps := 1000 / avg_ms
        buf: [256]u8
        title := fmt.bprintf(
            buf[:len(buf) - 1],
            "%s - %.3f ms/frame (%.1f fps) %s",
            g_ctx.desc.title,
            avg_ms,
            fps,
            backend_display_name(g_ctx.info.backend),
        )
        buf[len(title)] = 0
        glfw.SetWindowTitle(g_ctx.os.window, cstring(raw_data(buf[:])))
    }
}

get_framebuffer_size :: proc() -> (width, height: u32) {
    if capture_active() {
        return g_ctx.width, g_ctx.height
    }
    iw, ih := glfw.GetFramebufferSize(g_ctx.os.window)
    return u32(iw), u32(ih)
}

get_time :: proc() -> f32 {
    if capture_active() {
        return capture_get_time()
    }
    return f32(glfw.GetTime())
}

hide_window :: proc() {
    glfw.HideWindow(g_ctx.os.window)
}

@(private = "file")
size_callback :: proc "c" (window: glfw.WindowHandle, width, height: i32) {
    context = g_ctx.custom_ctx
    w, h := u32(width), u32(height)
    if g_ctx.width == w && g_ctx.height == h {
        return
    }
    g_ctx.width = w
    g_ctx.height = h
    dispatch_event(Resize_Event{w, h})
}

@(private = "file")
key_callback :: proc "c" (handle: glfw.WindowHandle, key, scancode, action, mods: i32) {
    context = g_ctx.custom_ctx

    event := Key_Event {
        key      = to_key(key),
        scancode = to_scancode(scancode),
        action   = to_input_action(action),
        ctrl     = mods & glfw.MOD_CONTROL != 0,
        shift    = mods & glfw.MOD_SHIFT != 0,
        alt      = mods & glfw.MOD_ALT != 0,
    }

    dispatch_event(event)
}

@(private = "file")
mouse_button_callback :: proc "c" (handle: glfw.WindowHandle, button, action, mods: i32) {
    context = g_ctx.custom_ctx

    xpos, ypos := glfw.GetCursorPos(handle)

    event := Mouse_Button_Event {
        button = to_mouse_button(button),
        pos    = {f32(xpos), f32(ypos)},
        action = to_input_action(action),
    }

    dispatch_event(event)
}

@(private = "file")
to_mouse_button :: proc(button: i32) -> Mouse_Button {
    switch button {
    case glfw.MOUSE_BUTTON_LEFT:
        return .Left
    case glfw.MOUSE_BUTTON_MIDDLE:
        return .Middle
    case glfw.MOUSE_BUTTON_RIGHT:
        return .Right
    case glfw.MOUSE_BUTTON_4:
        return .Four
    case glfw.MOUSE_BUTTON_5:
        return .Five
    case:
        return .Unknown
    }
}

@(private = "file")
cursor_pos_callback :: proc "c" (handle: glfw.WindowHandle, xpos, ypos: f64) {
    context = g_ctx.custom_ctx

    dispatch_event(Mouse_Motion_Event {
        pos = {f32(xpos), f32(ypos)},
    })
}

@(private = "file")
scroll_callback :: proc "c" (handle: glfw.WindowHandle, xoffset, yoffset: f64) {
    context = g_ctx.custom_ctx
    event := Mouse_Wheel_Event{f32(xoffset), f32(yoffset)}
    dispatch_event(event)
}

@(private = "file")
char_callback :: proc "c" (window: glfw.WindowHandle, ch: rune) {
    context = g_ctx.custom_ctx
    bytes, size := utf8.encode_rune(ch)
    dispatch_event(Char_Event{bytes, size})
}

@(private = "file")
minimized_callback :: proc "c" (handle: glfw.WindowHandle, iconified: i32) {
    context = g_ctx.custom_ctx
    g_ctx.is_minimized = bool(iconified)
    dispatch_event(Minimized_Event{g_ctx.is_minimized})
}

@(private = "file")
focus_callback :: proc "c" (handle: glfw.WindowHandle, focused: i32) {
    context = g_ctx.custom_ctx
    dispatch_event(Restored_Event{bool(focused)})
}
