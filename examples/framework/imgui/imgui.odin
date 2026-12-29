/*
Platform integration between the example framework and Dear ImGui.

Examples opt in by importing this package and forwarding their lifecycle:

	import imgui_app "../framework/imgui"

	imgui_app.init(ctx)                 // after im.CreateContext()
	imgui_app.new_frame(ctx, dt)        // before im.NewFrame()
	imgui_app.handle_events(event)      // from the application event callback
	imgui_app.shutdown()                // before im.DestroyContext()

Native builds delegate to the Dear ImGui GLFW backend (which also provides
multi-viewport support). Browser builds translate framework events into
ImGui IO.

Examples that share input between ImGui and a camera queue the input events from
the event callback with `input_queue_push` and replay them after the ImGui frame
has begun with `input_queue_apply_camera`; see `Input_Queue` for why.
*/
package imgui_app

// Vendor
import im "../../../utils/imgui"

// Core
import queue "core:container/queue"

// Local packages
import app ".."

// Returns true when Dear ImGui owns the mouse this frame. Gate application
// mouse input (e.g. camera drags) on this, but only after `im.NewFrame()`: the
// flag updates there, so checking it from the event callback sees the previous
// frame's state and drops the first click after leaving an ImGui window.
wants_mouse :: #force_inline proc "contextless" () -> bool {
    io := im.GetIO() if im.GetCurrentContext() != nil else nil
    return io != nil && io.WantCaptureMouse
}

// Returns true when Dear ImGui owns the keyboard this frame. Same
// `im.NewFrame()` timing caveat as `wants_mouse`.
wants_keyboard :: #force_inline proc "contextless" () -> bool {
    io := im.GetIO() if im.GetCurrentContext() != nil else nil
    return io != nil && io.WantCaptureKeyboard
}

// Returns true when Dear ImGui owns either the mouse or the keyboard. Same
// `im.NewFrame()` timing caveat as `wants_mouse`.
//
// Gate mouse events on `wants_mouse` and key events on `wants_keyboard`
// separately: with keyboard navigation enabled, a focused ImGui window keeps
// `WantCaptureKeyboard` set even when the mouse is over the scene, so using
// `wants_input()` for mouse input would drop the first click out of the window.
wants_input :: #force_inline proc "contextless" () -> bool {
    return wants_mouse() || wants_keyboard()
}

// Events kept between two frames. The OS/browser coalesces motion, so this only
// fills on a burst (e.g. a long frame); consecutive motion events are merged
// first, then the oldest event is dropped. Inline storage keeps the queue
// allocation-free, so it is safe to push from an input callback.
INPUT_QUEUE_CAPACITY :: 64

/*
Queues scene input so it can be replayed after ImGui's `NewFrame`.

ImGui only refreshes `WantCaptureMouse` and `WantCaptureKeyboard` inside
`NewFrame`, so an example that checks them from its event callback tests the
previous frame's flags and swallows the first click after leaving an ImGui
window. Queuing the events in the callback and replaying them once the ImGui
frame has begun checks the current frame's flags instead. Mouse and keyboard are
gated separately so a focused ImGui window's keyboard capture does not block
mouse input over the scene.

Must be initialized with `input_queue_init` before use and must not be copied
afterwards: the queue points into its own inline backing array.
*/
Input_Queue :: struct {
    events:  queue.Queue(app.Event),
    backing: [INPUT_QUEUE_CAPACITY]app.Event,
}

// Sets up the queue over its inline storage. No heap allocation is used.
input_queue_init :: proc(self: ^Input_Queue) {
    self^ = {}
    queue.init_from_slice(&self.events, self.backing[:])
}

// Queues `event` for later replay. Returns true when the event is scene input
// (key, mouse button, mouse motion, wheel or touch); other events are ignored.
input_queue_push :: proc(self: ^Input_Queue, event: app.Event) -> bool {
    #partial switch ev in event {
    case app.Key_Event,
         app.Mouse_Button_Event,
         app.Mouse_Motion_Event,
         app.Mouse_Wheel_Event,
         app.Touch_Event:
    case:
        return false
    }

    if queue.len(self.events) >= INPUT_QUEUE_CAPACITY {
        // Motion deltas are additive, so replacing the newest motion event with
        // this one preserves the net camera rotation.
        if _can_coalesce_motion(queue.back(&self.events), event) {
            queue.set(&self.events, queue.len(self.events) - 1, event)
            return true
        }
        queue.pop_front(&self.events)
    }
    queue.push_back(&self.events, event)
    return true
}

// Replays the queued events to `camera` and drains the queue. Call after
// `im.NewFrame()` so the capture flags are current.
//
// An in-progress camera drag keeps receiving mouse/touch events (and held
// movement keys keep receiving key events) even if ImGui captures input
// mid-gesture, so releases are not lost.
input_queue_apply_camera :: proc(self: ^Input_Queue, camera: ^app.Camera) {
    for {
        pending, ok := queue.pop_front_safe(&self.events)
        if !ok {
            break
        }
        #partial switch ev in pending {
        case app.Key_Event:
            if !wants_keyboard() || _camera_keys_held(camera) {
                app.camera_on_input_event(camera, pending)
            }
        case app.Mouse_Button_Event,
             app.Mouse_Motion_Event,
             app.Mouse_Wheel_Event,
             app.Touch_Event:
            if !wants_mouse() || _camera_dragging(camera) {
                app.camera_on_input_event(camera, pending)
            }
        }
    }
}

@(private = "file")
_can_coalesce_motion :: proc(previous, next: app.Event) -> bool {
    #partial switch prev in previous {
    case app.Mouse_Motion_Event:
        #partial switch n in next {
        case app.Mouse_Motion_Event:
            return true
        }
    case app.Touch_Event:
        #partial switch n in next {
        case app.Touch_Event:
            return prev.phase == .Move && n.phase == .Move && prev.id == n.id
        }
    }
    return false
}

@(private = "file")
_camera_dragging :: proc(camera: ^app.Camera) -> bool {
    buttons := camera.mouse_buttons
    return (
        buttons.left ||
        buttons.middle ||
        buttons.right ||
        app.camera_touch_active(camera)
    )
}

@(private = "file")
_camera_keys_held :: proc(camera: ^app.Camera) -> bool {
    keys := camera.keys
    return keys.left || keys.right || keys.up || keys.down
}
