#+build !js
/*
Example - Mesh Shader

Renders a triangle with a task + mesh shader pipeline, showcasing task
payloads, per-primitive data, primitive culling output and a fragment stage.

Ref:

- https://github.com/gfx-rs/wgpu/tree/trunk/examples/features/src/mesh_shader
*/
package mesh_shader

// Local packages
import "../../gpu"
import app "../framework"

TITLE :: "Mesh Shader"

State :: struct {
    render_pipeline: gpu.Render_Pipeline,

    // Cache the render pass descriptor
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

init_pipeline :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "mesh_shader")
    defer gpu.shader_module_release(shader_module)

    state.render_pipeline = gpu.device_create_render_pipeline(
    ctx.device,
    {
        label = TITLE + " Render Pipeline",
        task = gpu.Task_State{module = shader_module, entry_point = "ts_main"},
        mesh = gpu.Mesh_State{module = shader_module, entry_point = "ms_main"},
        fragment = &gpu.Fragment_State {
            module      = shader_module,
            entry_point = "fs_main",
            targets     = {
                {
                    format     = ctx.render_format,
                    write_mask = gpu.COLOR_WRITES_ALL,
                },
            },
        },
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .Back,
        },
        multisample = {
            count = 1, // 1 means no sampling
            mask  = max(u32),
        },
    },
    )
}

init :: proc(ctx: ^app.Application) -> (ok: bool) {
    init_pipeline(ctx)

    // Cache render pass descriptor
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = gpu.Color{0.1, 0.2, 0.3, 1.0},
    }

    state.rpass.descriptor = {
        label             = TITLE + " Render pass descriptor",
        color_attachments = state.rpass.colors[:],
    }

    return true
}

iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    frame := app.get_current_frame()
    if frame.skip {return true}
    defer app.release_current_frame(&frame)

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    state.rpass.colors[0].view = frame.view
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.render_pipeline)
    gpu.render_pass_draw_mesh_tasks(rpass, 1, 1, 1)

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

event :: proc(ctx: ^app.Application, event: app.Event) {
}

quit :: proc(ctx: ^app.Application) {
    gpu.render_pipeline_release(state.render_pipeline)
}

main :: proc() {
    app.run(app.Application_Descriptor {
        title              = TITLE,
        required_features  = []gpu.Feature_Name{.Mesh_Shader},
        backends           = {.Vulkan},
        use_adapter_limits = true,
        init_cb            = init,
        iterate_cb         = iterate,
        quit_cb            = quit,
        event_cb           = event,
    })
}
