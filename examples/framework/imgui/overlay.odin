/*
Optional Dear ImGui overlay lifecycle helper.

This wraps the boilerplate repeated by every ImGui example: create the ImGui
context, initialize the framework platform backend and GPU renderer, own the
camera input queue, begin/end an ImGui frame, forward events, draw the overlay
into a render pass and tear everything down.

Usage:

	overlay: im_app.Overlay

	if !im_app.overlay_init(&overlay, ctx, {
		allocator = ctx.allocator,
		depth_stencil_format = .Undefined,
	}) {
		return false
	}
	defer im_app.overlay_shutdown(&overlay)

	// Once per frame: begin_frame calls im.NewFrame(); build UI, then end_frame.
	im_app.overlay_begin_frame(&overlay, ctx, dt)
	// ... build Dear ImGui windows ...
	im_app.overlay_end_frame(&overlay)
	im_app.overlay_apply_camera_input(&overlay, &camera)

	// In the render pass:
	im_app.overlay_draw(&overlay, render_pass)

The helper deliberately leaves UI window creation to the example so each
sample can mirror its reference overlay while sharing the lifecycle code.
*/
package imgui_app

// Core
import "core:mem"

// Vendor
import im "../../../utils/imgui"
import imr "../../../utils/imgui/renderer"

// Local packages
import app ".."
import gpu "../../../gpu"

/*
Options for `overlay_init`.

`allocator` is explicit and is used by the ImGui GPU renderer for its
persistent device resources. `render_target_format` defaults to
`ctx.render_format` when zero. `depth_stencil_format` is `.Undefined` for
depth-less passes. `num_frames_in_flight` defaults to 2 when zero, and
`multisample_state` defaults to one sample/all samples enabled when its count
is zero.
*/
Overlay_Options :: struct {
    allocator:             mem.Allocator,
    render_target_format:  gpu.Texture_Format,
    depth_stencil_format:  gpu.Texture_Format,
    num_frames_in_flight:  u32,
    multisample_state:     gpu.Multisample_State,
}

/*
ImGui overlay state owned by an example: the camera input queue plus the
ImGui context/renderer resources initialized by `overlay_init`.
*/
Overlay :: struct {
    input: Input_Queue,
}

/*
Initializes Dear ImGui, the platform backend, the GPU renderer and the input
queue.

Returns false if the renderer fails to initialize; on failure the context and
platform backend are torn down before returning.
*/
overlay_init :: proc(
    self: ^Overlay,
    ctx: ^app.Application,
    options: Overlay_Options,
) -> bool {
    assert(self != nil)
    assert(options.allocator.procedure != nil, "overlay allocator must be explicit")

    render_format := options.render_target_format
    if render_format == .Undefined {
        render_format = ctx.render_format
    }
    frames_in_flight := options.num_frames_in_flight
    if frames_in_flight == 0 {
        frames_in_flight = 2
    }
    multisample := options.multisample_state
    if multisample.count == 0 {
        multisample = {count = 1, mask = max(u32)}
    }

    im.CHECKVERSION()
    im.CreateContext()
    io := im.GetIO()
    io.ConfigFlags |= {.NavEnableKeyboard}

    init(ctx)
    im.StyleColorsDark()
    input_queue_init(&self.input)

    if !imr.init(
        {
            device = ctx.device,
            num_frames_in_flight = frames_in_flight,
            render_target_format = render_format,
            depth_stencil_format = options.depth_stencil_format,
            pipeline_multisample_state = multisample,
        },
        options.allocator,
    ) {
        shutdown()
        im.DestroyContext()
        self^ = {}
        return false
    }

    return true
}

// Releases the renderer, platform backend and ImGui context and zeroes the
// overlay state.
overlay_shutdown :: proc(self: ^Overlay) {
    if self == nil {
        return
    }
    imr.shutdown()
    shutdown()
    im.DestroyContext()
    self^ = {}
}

// Starts one ImGui frame: prepares the renderer, updates the platform backend
// and calls `im.NewFrame()`. Call the example's UI-building code after this.
overlay_begin_frame :: proc(self: ^Overlay, ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    new_frame(ctx, dt)
    im.NewFrame()
}

// Finishes the current ImGui frame (`im.Render()`), making the draw data
// available to `overlay_draw`.
overlay_end_frame :: proc(self: ^Overlay) {
    im.Render()
}

// Forwards an application event to ImGui and queues framework input events for
// the camera replay in `overlay_apply_camera_input`.
overlay_handle_event :: proc(self: ^Overlay, event: app.Event) {
    handle_events(event)
    input_queue_push(&self.input, event)
}

// Replays queued camera input after `im.NewFrame()` so ImGui capture flags are
// current for this frame.
overlay_apply_camera_input :: proc(self: ^Overlay, camera: ^app.Camera) {
    input_queue_apply_camera(&self.input, camera)
}

// Draws the current ImGui draw data into `render_pass` (after
// `overlay_end_frame`).
overlay_draw :: proc(self: ^Overlay, render_pass: gpu.Render_Pass) {
    imr.render_draw_data(im.GetDrawData(), render_pass)
}
