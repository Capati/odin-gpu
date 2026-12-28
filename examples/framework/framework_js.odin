#+build js
package application

// Core
import "core:time"
import "core:sys/wasm/js"

DEFAULT_CANVAS_ID :: #config(CANVAS_ID, "#canvas")

OS :: struct {
    start_time:  time.Time,
    canvas_id:   string,
    initialized: bool,
}

os_init :: proc(title: string, width, height: u32) {
	g_ctx.os.canvas_id = DEFAULT_CANVAS_ID
	g_ctx.os.start_time = time.now()
	id := string(g_ctx.os.canvas_id[1:]) // remove the #
    ensure(js.add_window_event_listener(.Key_Down, nil, key_callback))
	ensure(js.add_window_event_listener(.Key_Up, nil, key_callback))
	ensure(js.add_window_event_listener(.Mouse_Down, nil, mouse_button_callback))
	ensure(js.add_window_event_listener(.Mouse_Up, nil, mouse_button_callback))
	ensure(js.add_event_listener(id, .Mouse_Move, nil, mouse_move_callback))
	ensure(js.add_window_event_listener(.Wheel, nil, scroll_callback))
	ensure(js.add_window_event_listener(.Resize, nil, size_callback))
	ensure(js.add_window_event_listener(.Blur, nil, focus_callback))
	ensure(js.add_window_event_listener(.Focus, nil, focus_callback))
	ensure(js.add_document_event_listener(.Visibility_Change, nil, visibility_callback))
}

os_quit :: proc() {
	id := string(g_ctx.os.canvas_id[1:]) // remove the #
	js.remove_window_event_listener(.Key_Down, nil, key_callback)
	js.remove_window_event_listener(.Key_Up, nil, key_callback)
	js.remove_window_event_listener(.Mouse_Down, nil, mouse_button_callback)
	js.remove_window_event_listener(.Mouse_Up, nil, mouse_button_callback)
	js.remove_event_listener(id, .Mouse_Move, nil, mouse_move_callback)
	js.remove_window_event_listener(.Wheel, nil, scroll_callback)
	js.remove_window_event_listener(.Resize, nil, size_callback)
	js.remove_window_event_listener(.Blur, nil, focus_callback)
	js.remove_window_event_listener(.Focus, nil, focus_callback)
	js.remove_document_event_listener(.Visibility_Change, nil, visibility_callback)
}

// NOTE: frame loop is done by the runtime.js repeatedly calling `step`.
os_run :: proc() {
	g_ctx.os.initialized = true
}

@(private="file", export)
step :: proc(dt: f32) -> bool {
	context = g_ctx.custom_ctx

	if g_ctx.quit_done { return false }
	if !g_ctx.os.initialized { return false }

    if g_ctx.desc.iterate_cb != nil {
        if !g_ctx.desc.iterate_cb(&g_ctx, dt) {
            quit()
            return false
        }
    }

	return true
}

get_framebuffer_size :: proc() -> (width, height: u32) {
    rect := js.get_bounding_client_rect("body")
	dpi := get_dpi()
	return u32(f32(rect.width) * dpi), u32(f32(rect.height) * dpi)
}

get_dpi :: proc() -> f32 {
	ratio := f32(js.device_pixel_ratio())
	return ratio
}

get_time :: proc() -> f32 {
    return f32(time.duration_seconds(time.since(g_ctx.os.start_time)))
}

hide_window :: proc() {
}

@(private="file")
key_callback :: proc(event: js.Event) {
    key := to_key(event.key.key)

    action := Input_Action.None
    #partial switch event.kind {
    case .Key_Down: action = .Pressed
    case .Key_Up:   action = .Released
    }

    ev := Key_Event{
        key      = key,
        scancode = Scancode(to_scancode(event.key.code)),
        action   = action,
        ctrl     = event.key.ctrl,
        shift    = event.key.shift,
        alt      = event.key.alt,
    }

    dispatch_event(ev)

    // DOM reports the produced text in `key` for printable keys; named keys
    // ("Enter", "ArrowLeft", ...) are multi-byte ASCII and get filtered out.
    if event.kind == .Key_Down && !event.key.ctrl && !event.key.alt {
        text := event.key.key
        if len(text) >= 1 && len(text) <= 4 && (len(text) > 1 || (text[0] >= 0x20 && text[0] < 0x7f)) {
            bytes: [4]u8
            for i in 0 ..< len(text) {
                bytes[i] = text[i]
            }
            dispatch_event(Char_Event{bytes, len(text)})
        }
    }
}

@(private="file")
mouse_button_callback :: proc(event: js.Event) {
    dpi := js.device_pixel_ratio()

    pos := [2]f32{
        cast(f32)(f64(event.mouse.offset.x) * dpi),
        cast(f32)(f64(event.mouse.offset.y) * dpi),
    }

    button: Mouse_Button
    switch event.mouse.button {
    case 0: button = .Left
    case 1: button = .Middle
    case 2: button = .Right
    case:   button = .Unknown
    }

    action: Input_Action
    #partial switch event.kind {
    case .Mouse_Down: action = .Pressed
    case .Mouse_Up:   action = .Released
    case:             action = .None
    }

    dispatch_event(Mouse_Button_Event{
        button = button,
        pos    = pos,
        action = action,
    })
}

@(private="file")
mouse_move_callback :: proc(event: js.Event) {
    dpi := js.device_pixel_ratio()

    dispatch_event(Mouse_Motion_Event{
        pos = {
            cast(f32)(f64(event.mouse.offset.x) * dpi),
            cast(f32)(f64(event.mouse.offset.y) * dpi),
        },
    })
}

// DOM wheel deltas arrive in pixels, lines or pages depending on the browser
// and device; normalize them to wheel notches, the unit GLFW reports natively,
// so the camera and UI see the same scroll scale and sign on native and the
// web. DOM deltaY is positive scrolling down while GLFW yoffset is positive
// scrolling up, so the vertical delta is negated.
WHEEL_PIXELS_PER_NOTCH :: 100.0
WHEEL_LINES_PER_NOTCH  :: 3.0

@(private="file")
scroll_callback :: proc(event: js.Event) {
    delta := event.wheel.delta
    scale: f64
    #partial switch event.wheel.delta_mode {
    case .Pixel: scale = 1.0 / WHEEL_PIXELS_PER_NOTCH
    case .Line:  scale = 1.0 / WHEEL_LINES_PER_NOTCH
    case .Page:  scale = 1.0
    case:        scale = 1.0 / WHEEL_PIXELS_PER_NOTCH
    }
    dispatch_event(Mouse_Wheel_Event({
        f32(delta.x * scale),
        f32(-delta.y * scale),
    }))
}

@(private="file")
size_callback :: proc(event: js.Event) {
    w, h := get_framebuffer_size()
    if g_ctx.width == w && g_ctx.height == h {
        return
    }
    g_ctx.width = w
    g_ctx.height = h
    dispatch_event(Resize_Event{ w, h })
}

// Window focus loss (opening DevTools, switching apps or tabs) must reach the
// ImGui backend so it can clear held modifiers and mouse buttons. Otherwise a
// shortcut such as Ctrl+Shift+I can leave Ctrl latched when focus moves to
// DevTools and the matching keyup is delivered there instead of the page;
// ImGui then treats the next slider click as Ctrl+click text entry.
@(private="file")
focus_callback :: proc(event: js.Event) {
    dispatch_event(Restored_Event{event.kind == .Focus})
}

@(private="file")
visibility_callback :: proc(event: js.Event) {
    dispatch_event(Restored_Event{event.visibility_change.is_visible})
}
