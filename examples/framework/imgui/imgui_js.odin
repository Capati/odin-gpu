#+build js
package imgui_app

// Core
import "core:unicode/utf8"

// Vendor
import app ".."
import im "../../../utils/imgui"

@(private="file")
Imgui_Touch_Slot :: struct {
    id:     int,
    pos:    [2]f32,
    active: bool,
}

// Browser touch -> ImGui bridge state. One finger drives the ImGui mouse
// (including touch-screen source), two fingers release it and scroll with wheel
// events so touch scrolling works without a physical wheel.
@(private="file")
Imgui_Touch_State :: struct {
    slots:         [2]Imgui_Touch_Slot,
    count:         int,
    mouse_id:      int,
    mouse_active:  bool,
    mouse_down:    bool,
    scroll_center: [2]f32,
}

@(private="file")
imgui_touch: Imgui_Touch_State

TOUCH_SCROLL_PIXELS_PER_NOTCH :: 80.0

init :: proc(ctx: ^app.Application) {
    imgui_touch = {}
    io := im.GetIO()
    io.BackendPlatformName = "imgui_impl_framework (Odin)"
    // No native platform windows in the browser.
    io.ConfigFlags -= {.ViewportsEnable}
    // No filesystem in the browser: disable automatic .ini load/save.
    io.IniFilename = nil
}

// Fallback frame delta for web frames whose requestAnimationFrame timestamps
// report zero elapsed time (the initial frame, repeated timestamps after a
// refresh/tab restore, or coarse timer resolution). ImGui asserts
// `IO.DeltaTime > 0` once the first frame has been submitted.
DEFAULT_FRAME_DELTA :: 1.0 / 60.0

new_frame :: proc(ctx: ^app.Application, dt: f32) {
    io := im.GetIO()
    io.DisplaySize = {f32(ctx.width), f32(ctx.height)}
    io.DeltaTime = dt if dt > 0 else DEFAULT_FRAME_DELTA
}

shutdown :: proc() {
    imgui_touch = {}
}

handle_events :: proc(event: app.Event) {
    // DOM listeners are installed during os_init, which can fire before the
    // example creates its ImGui context (or after DestroyContext).
    if im.GetCurrentContext() == nil {
        return
    }
    io := im.GetIO()
    #partial switch ev in event {
    case app.Key_Event:
        im.IO_AddKeyEvent(io, im.Key(im.KEY_MOD_CTRL), ev.ctrl)
        im.IO_AddKeyEvent(io, im.Key(im.KEY_MOD_SHIFT), ev.shift)
        im.IO_AddKeyEvent(io, im.Key(im.KEY_MOD_ALT), ev.alt)

        key := imgui_key(ev.key)
        if key != .None {
            #partial switch ev.action {
            case .Pressed:  im.IO_AddKeyEvent(io, key, true)
            case .Released: im.IO_AddKeyEvent(io, key, false)
            }
        }

    case app.Char_Event:
        bytes := ev.bytes // local copy: switch values are not addressable
        r, _ := utf8.decode_rune_in_bytes(bytes[:ev.size])
        im.IO_AddInputCharacter(io, u32(r))

    case app.Mouse_Motion_Event:
        im.IO_AddMouseSourceEvent(io, .Mouse)
        im.IO_AddMousePosEvent(io, ev.pos.x, ev.pos.y)

    case app.Mouse_Button_Event:
        im.IO_AddMouseSourceEvent(io, .Mouse)
        im.IO_AddMousePosEvent(io, ev.pos.x, ev.pos.y)
        #partial switch ev.action {
        case .Pressed:  im.IO_AddMouseButtonEvent(io, imgui_mouse_button(ev.button), true)
        case .Released: im.IO_AddMouseButtonEvent(io, imgui_mouse_button(ev.button), false)
        }

    case app.Mouse_Wheel_Event:
        // Framework wheel events are already normalized to GLFW's sign.
        im.IO_AddMouseWheelEvent(io, ev.x, ev.y)

    case app.Touch_Event:
        imgui_handle_touch(io, ev)

    case app.Restored_Event:
        // Focus loss clears latched modifiers/mouse buttons in ImGui; this is
        // essential after browser shortcuts move focus to DevTools before the
        // matching key-up event can reach the page.
        if !ev.restored {
            imgui_touch = {}
        }
        im.IO_AddFocusEvent(io, ev.restored)
    }
}

@(private="file")
imgui_handle_touch :: proc(io: ^im.IO, event: app.Touch_Event) {
    touch := &imgui_touch
    switch event.phase {
    case .Down:
        if imgui_touch_slot_index(touch, event.id) >= 0 {
            return
        }
        if touch.count >= len(touch.slots) {
            return
        }
        touch.slots[touch.count] = {
            id     = event.id,
            pos    = event.pos,
            active = true,
        }
        touch.count += 1
        if touch.count == 1 {
            touch.mouse_active = true
            touch.mouse_id = event.id
            touch.mouse_down = true
            im.IO_AddMouseSourceEvent(io, .TouchScreen)
            im.IO_AddMousePosEvent(io, event.pos.x, event.pos.y)
            im.IO_AddMouseButtonEvent(io, 0, true)
        } else {
            // The second finger switches from mouse drag to two-finger scroll.
            if touch.mouse_down {
                im.IO_AddMouseButtonEvent(io, 0, false)
            }
            touch.mouse_active = false
            touch.mouse_down = false
            touch.scroll_center = imgui_touch_center(touch)
            im.IO_AddMousePosEvent(
                io,
                touch.scroll_center.x,
                touch.scroll_center.y,
            )
        }

    case .Move:
        index := imgui_touch_slot_index(touch, event.id)
        if index < 0 {
            return
        }
        touch.slots[index].pos = event.pos
        if touch.count == 1 {
            if touch.mouse_active && touch.mouse_id == event.id {
                im.IO_AddMousePosEvent(io, event.pos.x, event.pos.y)
            }
        } else if touch.count == 2 {
            center := imgui_touch_center(touch)
            delta := [2]f32{
                center.x - touch.scroll_center.x,
                center.y - touch.scroll_center.y,
            }
            touch.scroll_center = center
            im.IO_AddMousePosEvent(io, center.x, center.y)
            if delta != {} {
                // ImGui wheel_y > 0 scrolls up and wheel_x > 0 scrolls left,
                // matching dragging the content with the two-finger midpoint.
                im.IO_AddMouseWheelEvent(
                    io,
                    delta.x / TOUCH_SCROLL_PIXELS_PER_NOTCH,
                    delta.y / TOUCH_SCROLL_PIXELS_PER_NOTCH,
                )
            }
        }

    case .Up, .Cancel:
        index := imgui_touch_slot_index(touch, event.id)
        if index < 0 {
            return
        }
        touch.slots[index].pos = event.pos
        if touch.mouse_active && touch.mouse_id == event.id {
            im.IO_AddMousePosEvent(io, event.pos.x, event.pos.y)
            im.IO_AddMouseButtonEvent(io, 0, false)
            touch.mouse_active = false
            touch.mouse_down = false
        }
        if index == 0 && touch.count == 2 {
            touch.slots[0] = touch.slots[1]
        }
        touch.count -= 1
        if touch.count == 0 {
            touch.mouse_id = 0
            touch.mouse_active = false
            touch.mouse_down = false
        }
    }
}

@(private="file")
imgui_touch_slot_index :: proc(state: ^Imgui_Touch_State, id: int) -> int {
    for i in 0 ..< state.count {
        if state.slots[i].active && state.slots[i].id == id {
            return i
        }
    }
    return -1
}

@(private="file")
imgui_touch_center :: proc(state: ^Imgui_Touch_State) -> [2]f32 {
    assert(state.count >= 1)
    if state.count == 1 {
        return state.slots[0].pos
    }
    return {
        (state.slots[0].pos.x + state.slots[1].pos.x) * 0.5,
        (state.slots[0].pos.y + state.slots[1].pos.y) * 0.5,
    }
}

imgui_mouse_button :: proc(button: app.Mouse_Button) -> i32 {
    #partial switch button {
    case .Left:   return 0
    case .Right:  return 1
    case .Middle: return 2
    case .Four:   return 3
    case .Five:   return 4
    case:         return -1
    }
}

imgui_key :: proc(key: app.Key) -> im.Key {
    #partial switch key {
    case .A:           return .A
    case .B:           return .B
    case .C:           return .C
    case .D:           return .D
    case .E:           return .E
    case .F:           return .F
    case .G:           return .G
    case .H:           return .H
    case .I:           return .I
    case .J:           return .J
    case .K:           return .K
    case .L:           return .L
    case .M:           return .M
    case .N:           return .N
    case .O:           return .O
    case .P:           return .P
    case .Q:           return .Q
    case .R:           return .R
    case .S:           return .S
    case .T:           return .T
    case .U:           return .U
    case .V:           return .V
    case .W:           return .W
    case .X:           return .X
    case .Y:           return .Y
    case .Z:           return .Z
    case .Num0:        return ._0
    case .Num1:        return ._1
    case .Num2:        return ._2
    case .Num3:        return ._3
    case .Num4:        return ._4
    case .Num5:        return ._5
    case .Num6:        return ._6
    case .Num7:        return ._7
    case .Num8:        return ._8
    case .Num9:        return ._9
    case .Escape:      return .Escape
    case .L_Control:   return .LeftCtrl
    case .L_Shift:     return .LeftShift
    case .L_Alt:       return .LeftAlt
    case .L_System:    return .LeftSuper
    case .R_Control:   return .RightCtrl
    case .R_Shift:     return .RightShift
    case .R_Alt:       return .RightAlt
    case .R_System:    return .RightSuper
    case .Menu:        return .Menu
    case .L_Bracket:   return .LeftBracket
    case .R_Bracket:   return .RightBracket
    case .Semicolon:   return .Semicolon
    case .Comma:       return .Comma
    case .Period:      return .Period
    case .Apostrophe:  return .Apostrophe
    case .Slash:       return .Slash
    case .Backslash:   return .Backslash
    case .Grave:       return .GraveAccent
    case .Equal:       return .Equal
    case .Hyphen:      return .Minus
    case .Space:       return .Space
    case .Enter:       return .Enter
    case .Backspace:   return .Backspace
    case .Tab:         return .Tab
    case .Page_Up:     return .PageUp
    case .Page_Down:   return .PageDown
    case .End:         return .End
    case .Home:        return .Home
    case .Insert:      return .Insert
    case .Delete:      return .Delete
    case .Add:         return .KeypadAdd
    case .Subtract:    return .KeypadSubtract
    case .Multiply:    return .KeypadMultiply
    case .Divide:      return .KeypadDivide
    case .Left:        return .LeftArrow
    case .Right:       return .RightArrow
    case .Up:          return .UpArrow
    case .Down:        return .DownArrow
    case .Numpad0:     return .Keypad0
    case .Numpad1:     return .Keypad1
    case .Numpad2:     return .Keypad2
    case .Numpad3:     return .Keypad3
    case .Numpad4:     return .Keypad4
    case .Numpad5:     return .Keypad5
    case .Numpad6:     return .Keypad6
    case .Numpad7:     return .Keypad7
    case .Numpad8:     return .Keypad8
    case .Numpad9:     return .Keypad9
    case .F1:          return .F1
    case .F2:          return .F2
    case .F3:          return .F3
    case .F4:          return .F4
    case .F5:          return .F5
    case .F6:          return .F6
    case .F7:          return .F7
    case .F8:          return .F8
    case .F9:          return .F9
    case .F10:         return .F10
    case .F11:         return .F11
    case .F12:         return .F12
    case .F13:         return .F13
    case .F14:         return .F14
    case .F15:         return .F15
    case .Pause:       return .Pause
    case:              return .None
    }
}
