#+build !js
package imgui_app

// Vendor
import im "../../../utils/imgui"
import imglfw "../../../utils/imgui/backends/glfw"

// Local packages
import app ".."

init :: proc(ctx: ^app.Application) {
    imglfw.InitForOther(ctx.os.window, install_callbacks = true)
}

new_frame :: proc(ctx: ^app.Application, dt: f32) {
    imglfw.NewFrame()
    if app.capture_active() && im.GetCurrentContext() != nil {
        // Keep Dear ImGui's frame clock deterministic in capture runs; the
        // native backend otherwise derives DeltaTime/Framerate from GLFW wall time.
        io := im.GetIO()
        io.DeltaTime = dt
    }
}

shutdown :: proc() {
    imglfw.Shutdown()
}

handle_events :: proc(event: app.Event) {
    // The GLFW backend installs callbacks that feed ImGui IO directly.
}
