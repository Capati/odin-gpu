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
*/
package imgui_app

// Vendor
import im "../../../utils/imgui"

// Returns true when Dear ImGui owns the mouse this frame. Gate application
// mouse input (e.g. camera drags) on this.
wants_mouse :: #force_inline proc "contextless" () -> bool {
    io := im.GetIO() if im.GetCurrentContext() != nil else nil
    return io != nil && io.WantCaptureMouse
}

// Returns true when Dear ImGui owns the keyboard this frame.
wants_keyboard :: #force_inline proc "contextless" () -> bool {
    io := im.GetIO() if im.GetCurrentContext() != nil else nil
    return io != nil && io.WantCaptureKeyboard
}

// Returns true when Dear ImGui owns either the mouse or the keyboard.
wants_input :: #force_inline proc "contextless" () -> bool {
    return wants_mouse() || wants_keyboard()
}
