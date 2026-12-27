#+build !js
package imgui_app

// Vendor
import app ".."
import imglfw "../../../utils/imgui/backends/glfw"

init :: proc(ctx: ^app.Application) {
    imglfw.InitForOther(ctx.os.window, install_callbacks = true)
}

new_frame :: proc(ctx: ^app.Application, dt: f32) {
    imglfw.NewFrame()
}

shutdown :: proc() {
    imglfw.Shutdown()
}

handle_events :: proc(event: app.Event) {
    // The GLFW backend installs callbacks that feed ImGui IO directly.
}
