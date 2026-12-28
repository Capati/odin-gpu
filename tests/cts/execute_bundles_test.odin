package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Ported from the CTS rule that executing render bundles clears the current
// render-pass pipeline and resource bindings, even when the bundle list is
// empty.

@(test)
cts_execute_bundles_resets_pipeline_state :: proc(t: ^testing.T) {
    // Only the Vulkan backend clears render-pass state on executeBundles.
    when ODIN_OS == .JS || CTS_USE_D3D11 || CTS_USE_GL {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    texture := cts_rp_texture(f.device, .RGBA8_Unorm)
    defer gpu.texture_release(texture)
    view := cts_rp_view(texture)
    defer gpu.texture_view_release(view)
    targets := cts_plain_target(.RGBA8_Unorm)
    pipeline := cts_make_render_pipeline_full(f.device, targets[:], nil, 1)
    defer gpu.render_pipeline_release(pipeline)
    testing.expect(t, pipeline != {}, "failed to create the render pipeline")

    empty_formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
    bundle_encoder := gpu.device_create_render_bundle_encoder(f.device, {
        color_formats = empty_formats[:],
        sample_count  = 1,
    })
    testing.expect(t, bundle_encoder != {}, "failed to create the bundle encoder")
    empty_bundle := gpu.render_bundle_encoder_finish(bundle_encoder)
    gpu.render_bundle_encoder_release(bundle_encoder)
    defer gpu.render_bundle_release(empty_bundle)

    for with_bundle in ([2]bool{false, true}) {
        for rebind in ([2]bool{false, true}) {
            before := cts_errors()
            encoder := gpu.device_create_command_encoder(f.device)
            testing.expect(t, encoder != {}, "failed to create the command encoder")
            pass := gpu.command_encoder_begin_render_pass(encoder, {
                color_attachments = []gpu.Render_Pass_Color_Attachment {
                    cts_rp_color(view),
                },
            })
            gpu.render_pass_set_pipeline(pass, pipeline)
            if with_bundle {
                gpu.render_pass_execute_bundles(pass, []gpu.Render_Bundle{empty_bundle})
            } else {
                gpu.render_pass_execute_bundles(pass, nil)
            }
            if rebind {
                gpu.render_pass_set_pipeline(pass, pipeline)
            }
            gpu.render_pass_draw(pass, 3, 1, 0, 0)
            gpu.render_pass_end(pass)
            gpu.render_pass_release(pass)
            cb := gpu.command_encoder_finish(encoder)
            if cb != {} {
                gpu.command_buffer_release(cb)
            }
            gpu.command_encoder_release(encoder)
            expect_error := !rebind
            what := "draw after execute_bundles without pipeline rebound"
            if rebind {
                what = "draw after execute_bundles with pipeline rebound"
            }
            cts_expect_outcome(t, cts_errors() - before, expect_error, what)
        }
    }
}
