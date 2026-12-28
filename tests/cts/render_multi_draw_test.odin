package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Multi-draw coverage: packed indirect draw arguments, counted variants and
// validation. WebGL2/GLES has no multi-draw path, so positive coverage skips
// there; counted tests require the public feature and skip when unavailable.

MULTI_DRAW_WGSL :: `
struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32) -> Vertex_Output {
    var local = vertex_index;
    if (local >= 3u) {
        local = local - 3u;
    }
    var position = vec2<f32>(-1.0, -1.0);
    if (local == 1u) {
        position = vec2<f32>(3.0, -1.0);
    }
    if (local == 2u) {
        position = vec2<f32>(-1.0, 3.0);
    }
    var output: Vertex_Output;
    output.position = vec4<f32>(position, 0.0, 1.0);
    output.color = vec4<f32>(1.0, 0.0, 0.0, 1.0);
    if (vertex_index >= 3u) {
        output.color = vec4<f32>(0.0, 1.0, 0.0, 1.0);
    }
    return output;
}

@fragment
fn fs_main(input: Vertex_Output) -> @location(0) vec4<f32> {
    return input.color;
}
`

Cts_Multi_Draw :: struct {
    vertex_count:   u32,
    instance_count: u32,
    first_vertex:   u32,
    first_instance: u32,
}

Cts_Multi_Draw_Indexed :: struct {
    index_count:    u32,
    instance_count: u32,
    first_index:    u32,
    base_vertex:    i32,
    first_instance: u32,
}

#assert(size_of(Cts_Multi_Draw) == 16)
#assert(size_of(Cts_Multi_Draw_Indexed) == 20)

CTS_COLOR_RED   :: [4]u8{255, 0, 0, 255}
CTS_COLOR_GREEN :: [4]u8{0, 255, 0, 255}
CTS_COLOR_BLACK :: [4]u8{0, 0, 0, 255}

cts_multi_draw_pipeline :: proc(device: gpu.Device) -> gpu.Render_Pipeline {
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = MULTI_DRAW_WGSL},
    })
    if module == {} {
        return {}
    }
    defer gpu.shader_module_release(module)

    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    return gpu.device_create_render_pipeline(device, {
        vertex = {
            module      = module,
            entry_point = "vs_main",
        },
        fragment = &fragment,
        primitive = {
            topology     = .Triangle_List,
            cull_mode    = .None,
            polygon_mode = .Fill,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
}

cts_multi_draw_target :: proc(device: gpu.Device) -> (gpu.Texture, gpu.Texture_View) {
    texture := gpu.device_create_texture(device, {
        usage           = {.Render_Attachment, .Copy_Src},
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        size            = {width = 4, height = 4, depth_or_array_layers = 1},
        mip_level_count = 1,
        sample_count    = 1,
    })
    return texture, gpu.texture_create_view(texture, {})
}

cts_multi_draw_skip_es :: proc(f: CTS_Fixture) -> bool {
    return gpu.instance_backend(f.instance) == .OpenGLES
}

cts_multi_draw_count_fixture :: proc() -> (f: CTS_Fixture, ok: bool) {
    when ODIN_OS == .JS {
        return
    }
    descriptor := gpu.Instance_Descriptor {
        backends = cts_backends(),
    }
    instance := gpu.create_instance(context.allocator, descriptor)
    if instance == nil {
        return
    }
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        return
    }
    if !gpu.adapter_has_feature(adapter, .Multi_Draw_Indirect_Count) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    features := [1]gpu.Feature_Name{.Multi_Draw_Indirect_Count}
    device := cts_make_device(adapter, {
        required_features = features[:],
    })
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    g_cts_errors = 0
    f = {
        instance = instance,
        adapter  = adapter,
        device   = device,
    }
    ok = true
    return
}

cts_multi_draw_record :: proc(
    f: CTS_Fixture,
    view: gpu.Texture_View,
    pipeline: gpu.Render_Pipeline,
    index_buffer: gpu.Buffer,
    indirect_buffer: gpu.Buffer,
    count_buffer: gpu.Buffer,
    indexed: bool,
    counted: bool,
    offset: u64,
    count_or_max: u32,
    count_offset: u64,
) -> int {
    before := cts_errors()
    encoder := gpu.device_create_command_encoder(f.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view        = view,
            depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
            ops         = {.Load, .Store, gpu.COLOR_BLACK},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    if indexed && index_buffer != {} {
        gpu.render_pass_set_index_buffer(pass, index_buffer, .Uint32, 0, 24)
    }
    if counted {
        if indexed {
            gpu.render_pass_multi_draw_indexed_indirect_count(
                pass,
                indirect_buffer,
                offset,
                count_buffer,
                count_offset,
                count_or_max,
            )
        } else {
            gpu.render_pass_multi_draw_indirect_count(
                pass,
                indirect_buffer,
                offset,
                count_buffer,
                count_offset,
                count_or_max,
            )
        }
    } else {
        if indexed {
            gpu.render_pass_multi_draw_indexed_indirect(
                pass,
                indirect_buffer,
                offset,
                count_or_max,
            )
        } else {
            gpu.render_pass_multi_draw_indirect(
                pass,
                indirect_buffer,
                offset,
                count_or_max,
            )
        }
    }
    gpu.render_pass_end(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
    gpu.command_encoder_release(encoder)
    return cts_errors() - before
}

cts_multi_draw_render_and_read :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    target: gpu.Texture,
    view: gpu.Texture_View,
    pipeline: gpu.Render_Pipeline,
    index_buffer: gpu.Buffer,
    indirect_buffer: gpu.Buffer,
    count_buffer: gpu.Buffer,
    indexed: bool,
    counted: bool,
    offset: u64,
    count_or_max: u32,
    count_offset: u64,
) -> [4]u8 {
    readback := gpu.device_create_buffer(f.device, {
        size  = 1024,
        usage = {.Copy_Dst, .Map_Read},
    })
    if readback == {} {
        testing.expect(t, false, "failed to create readback buffer")
        return {}
    }
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(f.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view        = view,
            depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
            ops         = {.Clear, .Store, gpu.COLOR_BLACK},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    if indexed {
        gpu.render_pass_set_index_buffer(pass, index_buffer, .Uint32, 0, 24)
    }
    if counted {
        if indexed {
            gpu.render_pass_multi_draw_indexed_indirect_count(
                pass,
                indirect_buffer,
                offset,
                count_buffer,
                count_offset,
                count_or_max,
            )
        } else {
            gpu.render_pass_multi_draw_indirect_count(
                pass,
                indirect_buffer,
                offset,
                count_buffer,
                count_offset,
                count_or_max,
            )
        }
    } else {
        if indexed {
            gpu.render_pass_multi_draw_indexed_indirect(
                pass,
                indirect_buffer,
                offset,
                count_or_max,
            )
        } else {
            gpu.render_pass_multi_draw_indirect(
                pass,
                indirect_buffer,
                offset,
                count_or_max,
            )
        }
    }
    gpu.render_pass_end(pass)
    gpu.command_encoder_copy_texture_to_buffer(
        encoder,
        gpu.Texel_Copy_Texture_Info{texture = target},
        gpu.Texel_Copy_Buffer_Info {
            buffer = readback,
            layout = {
                bytes_per_row  = 256,
                rows_per_image = 4,
            },
        },
        {width = 4, height = 4, depth_or_array_layers = 1},
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    queue := gpu.device_get_queue(f.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.queue_release(queue)
    if command_buffer != {} {
        gpu.command_buffer_release(command_buffer)
    }
    gpu.command_encoder_release(encoder)

    future := gpu.buffer_map_async(readback, .Read, 0, 4, {})
    info := gpu.Future_Wait_Info{future = future}
    status := gpu.instance_wait_any(f.instance, []^gpu.Future_Wait_Info{&info})
    pixel: [4]u8
    if status != .Success {
        testing.expect(t, false, "multi-draw readback mapping did not complete")
        return pixel
    }
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 4)
    if ptr != nil {
        copy(pixel[:], (cast([^]u8)ptr)[:4])
    }
    gpu.buffer_unmap(readback)
    return pixel
}

@(test)
cts_render_multi_draw_indirect :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    if cts_multi_draw_skip_es(f) {
        return
    }

    target, view := cts_multi_draw_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(view)
    pipeline := cts_multi_draw_pipeline(f.device)
    defer gpu.render_pipeline_release(pipeline)
    index_buffer := gpu.device_create_buffer(f.device, {
        size  = 24,
        usage = {.Index, .Copy_Dst},
    })
    defer gpu.buffer_release(index_buffer)
    if target == {} || view == {} || pipeline == {} || index_buffer == {} {
        testing.expect(t, false, "failed to create multi-draw resources")
        return
    }

    queue := gpu.device_get_queue(f.device)
    defer gpu.queue_release(queue)
    indices := [6]u32{0, 1, 2, 3, 4, 5}
    gpu.queue_write_buffer(
        queue,
        index_buffer,
        0,
        rawptr(&indices[0]),
        uint(size_of(indices)),
    )

    for indexed in 0 ..< 2 {
        indirect_buffer := gpu.device_create_buffer(f.device, {
            size  = indexed != 0 ? 40 : 32,
            usage = {.Indirect, .Copy_Dst},
        })
        if indirect_buffer == {} {
            testing.expect(t, false, "failed to create indirect buffer")
            return
        }
        if indexed != 0 {
            args := [2]Cts_Multi_Draw_Indexed {
                {
                    index_count    = 3,
                    instance_count = 1,
                    first_index    = 0,
                    base_vertex    = 0,
                    first_instance = 0,
                },
                {
                    index_count    = 3,
                    instance_count = 1,
                    first_index    = 3,
                    base_vertex    = 0,
                    first_instance = 0,
                },
            }
            gpu.queue_write_buffer(
                queue,
                indirect_buffer,
                0,
                rawptr(&args[0]),
                uint(size_of(args)),
            )
        } else {
            args := [2]Cts_Multi_Draw {
                {
                    vertex_count   = 3,
                    instance_count = 1,
                    first_vertex   = 0,
                    first_instance = 0,
                },
                {
                    vertex_count   = 3,
                    instance_count = 1,
                    first_vertex   = 3,
                    first_instance = 0,
                },
            }
            gpu.queue_write_buffer(
                queue,
                indirect_buffer,
                0,
                rawptr(&args[0]),
                uint(size_of(args)),
            )
        }

        before := cts_errors()
        pixel := cts_multi_draw_render_and_read(
            t,
            f,
            target,
            view,
            pipeline,
            index_buffer,
            indirect_buffer,
            {},
            indexed != 0,
            false,
            0,
            2,
            0,
        )
        testing.expectf(
            t,
            cts_errors() == before,
            "multi-draw (indexed=%v) reported an error: %s",
            indexed != 0,
            g_cts_last_error,
        )
        testing.expectf(
            t,
            pixel == CTS_COLOR_GREEN,
            "multi-draw (indexed=%v) expected green, got %v",
            indexed != 0,
            pixel,
        )
        gpu.buffer_release(indirect_buffer)
    }
}

@(test)
cts_render_multi_draw_indirect_count :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f, ok := cts_multi_draw_count_fixture()
    if !ok {
        return
    }
    defer cts_destroy_fixture(f)

    target, view := cts_multi_draw_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(view)
    pipeline := cts_multi_draw_pipeline(f.device)
    defer gpu.render_pipeline_release(pipeline)
    index_buffer := gpu.device_create_buffer(f.device, {
        size  = 24,
        usage = {.Index, .Copy_Dst},
    })
    defer gpu.buffer_release(index_buffer)
    count_buffer := gpu.device_create_buffer(f.device, {
        size  = 8,
        usage = {.Indirect, .Copy_Dst},
    })
    defer gpu.buffer_release(count_buffer)
    if target == {} || view == {} || pipeline == {} || index_buffer == {} || count_buffer == {} {
        testing.expect(t, false, "failed to create counted multi-draw resources")
        return
    }

    queue := gpu.device_get_queue(f.device)
    defer gpu.queue_release(queue)
    indices := [6]u32{0, 1, 2, 3, 4, 5}
    gpu.queue_write_buffer(
        queue,
        index_buffer,
        0,
        rawptr(&indices[0]),
        uint(size_of(indices)),
    )

    two := u32(2)
    one := u32(1)
    zero := u32(0)

    for indexed in 0 ..< 2 {
        indirect_buffer := gpu.device_create_buffer(f.device, {
            size  = indexed != 0 ? 40 : 32,
            usage = {.Indirect, .Copy_Dst},
        })
        if indirect_buffer == {} {
            testing.expect(t, false, "failed to create indirect buffer")
            return
        }
        if indexed != 0 {
            args := [2]Cts_Multi_Draw_Indexed {
                {
                    index_count    = 3,
                    instance_count = 1,
                    first_index    = 0,
                    base_vertex    = 0,
                    first_instance = 0,
                },
                {
                    index_count    = 3,
                    instance_count = 1,
                    first_index    = 3,
                    base_vertex    = 0,
                    first_instance = 0,
                },
            }
            gpu.queue_write_buffer(
                queue,
                indirect_buffer,
                0,
                rawptr(&args[0]),
                uint(size_of(args)),
            )
        } else {
            args := [2]Cts_Multi_Draw {
                {
                    vertex_count   = 3,
                    instance_count = 1,
                    first_vertex   = 0,
                    first_instance = 0,
                },
                {
                    vertex_count   = 3,
                    instance_count = 1,
                    first_vertex   = 3,
                    first_instance = 0,
                },
            }
            gpu.queue_write_buffer(
                queue,
                indirect_buffer,
                0,
                rawptr(&args[0]),
                uint(size_of(args)),
            )
        }

        // Count read from a non-zero count-buffer offset.
        gpu.queue_write_buffer(queue, count_buffer, 4, &two, 4)
        pixel := cts_multi_draw_render_and_read(
            t,
            f,
            target,
            view,
            pipeline,
            index_buffer,
            indirect_buffer,
            count_buffer,
            indexed != 0,
            true,
            0,
            2,
            4,
        )
        testing.expectf(
            t,
            pixel == CTS_COLOR_GREEN,
            "counted multi-draw (indexed=%v) expected green, got %v",
            indexed != 0,
            pixel,
        )

        // max_count clamps the GPU read count to one draw (red only).
        gpu.queue_write_buffer(queue, count_buffer, 0, &two, 4)
        pixel = cts_multi_draw_render_and_read(
            t,
            f,
            target,
            view,
            pipeline,
            index_buffer,
            indirect_buffer,
            count_buffer,
            indexed != 0,
            true,
            0,
            1,
            0,
        )
        testing.expectf(
            t,
            pixel == CTS_COLOR_RED,
            "counted multi-draw clamp (indexed=%v) expected red, got %v",
            indexed != 0,
            pixel,
        )

        // A zero draw count leaves the cleared target untouched.
        gpu.queue_write_buffer(queue, count_buffer, 0, &zero, 4)
        pixel = cts_multi_draw_render_and_read(
            t,
            f,
            target,
            view,
            pipeline,
            index_buffer,
            indirect_buffer,
            count_buffer,
            indexed != 0,
            true,
            0,
            2,
            0,
        )
        testing.expectf(
            t,
            pixel == CTS_COLOR_BLACK,
            "counted multi-draw zero (indexed=%v) expected black, got %v",
            indexed != 0,
            pixel,
        )

        _ = one
        gpu.buffer_release(indirect_buffer)
    }
}

@(test)
cts_render_multi_draw_validation :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    if cts_multi_draw_skip_es(f) {
        return
    }

    target, view := cts_multi_draw_target(f.device)
    defer gpu.texture_release(target)
    defer gpu.texture_view_release(view)
    pipeline := cts_multi_draw_pipeline(f.device)
    defer gpu.render_pipeline_release(pipeline)
    index_buffer := gpu.device_create_buffer(f.device, {
        size  = 24,
        usage = {.Index},
    })
    defer gpu.buffer_release(index_buffer)
    valid_indirect := gpu.device_create_buffer(f.device, {
        size  = 64,
        usage = {.Indirect},
    })
    defer gpu.buffer_release(valid_indirect)
    small_indirect := gpu.device_create_buffer(f.device, {
        size  = 16,
        usage = {.Indirect},
    })
    defer gpu.buffer_release(small_indirect)
    wrong_usage := gpu.device_create_buffer(f.device, {
        size  = 64,
        usage = {.Copy_Dst},
    })
    defer gpu.buffer_release(wrong_usage)
    count_buffer := gpu.device_create_buffer(f.device, {
        size  = 8,
        usage = {.Indirect},
    })
    defer gpu.buffer_release(count_buffer)
    small_count_buffer := gpu.device_create_buffer(f.device, {
        size  = 3,
        usage = {.Indirect},
    })
    defer gpu.buffer_release(small_count_buffer)
    wrong_count_usage := gpu.device_create_buffer(f.device, {
        size  = 8,
        usage = {.Copy_Dst},
    })
    defer gpu.buffer_release(wrong_count_usage)

    // Base multi-draw: valid, zero count, bad alignment/range/usage.
    testing.expect_value(
        t,
        cts_multi_draw_record(
            f, view, pipeline, index_buffer, valid_indirect, {},
            false, false, 0, 2, 0,
        ),
        0,
    )
    testing.expect_value(
        t,
        cts_multi_draw_record(
            f, view, pipeline, index_buffer, valid_indirect, {},
            false, false, 0, 0, 0,
        ),
        0,
    )
    testing.expect(
        t,
        cts_multi_draw_record(
            f, view, pipeline, index_buffer, valid_indirect, {},
            false, false, 2, 1, 0,
        ) > 0,
        "unaligned multi-draw offset must be rejected",
    )
    testing.expect(
        t,
        cts_multi_draw_record(
            f, view, pipeline, index_buffer, small_indirect, {},
            false, false, 0, 2, 0,
        ) > 0,
        "multi-draw range past the buffer must be rejected",
    )
    testing.expect(
        t,
        cts_multi_draw_record(
            f, view, pipeline, index_buffer, wrong_usage, {},
            false, false, 0, 1, 0,
        ) > 0,
        "multi-draw buffer without Indirect usage must be rejected",
    )

    // The default fixture device does not enable Multi_Draw_Indirect_Count.
    testing.expect(
        t,
        cts_multi_draw_record(
            f, view, pipeline, index_buffer, valid_indirect, count_buffer,
            false, true, 0, 2, 0,
        ) > 0,
        "counted multi-draw without the feature must be rejected",
    )

    f2, ok := cts_multi_draw_count_fixture()
    if !ok {
        return
    }
    defer cts_destroy_fixture(f2)
    target2, view2 := cts_multi_draw_target(f2.device)
    defer gpu.texture_release(target2)
    defer gpu.texture_view_release(view2)
    pipeline2 := cts_multi_draw_pipeline(f2.device)
    defer gpu.render_pipeline_release(pipeline2)
    index2 := gpu.device_create_buffer(f2.device, {size = 24, usage = {.Index}})
    defer gpu.buffer_release(index2)
    indirect2 := gpu.device_create_buffer(f2.device, {size = 64, usage = {.Indirect}})
    defer gpu.buffer_release(indirect2)
    count2 := gpu.device_create_buffer(f2.device, {size = 8, usage = {.Indirect}})
    defer gpu.buffer_release(count2)
    count3 := gpu.device_create_buffer(f2.device, {size = 3, usage = {.Indirect}})
    defer gpu.buffer_release(count3)
    count_wrong := gpu.device_create_buffer(f2.device, {size = 8, usage = {.Copy_Dst}})
    defer gpu.buffer_release(count_wrong)

    testing.expect_value(
        t,
        cts_multi_draw_record(
            f2, view2, pipeline2, index2, indirect2, count2,
            false, true, 0, 2, 0,
        ),
        0,
    )
    testing.expect(
        t,
        cts_multi_draw_record(
            f2, view2, pipeline2, index2, indirect2, count2,
            false, true, 0, 2, 2,
        ) > 0,
        "unaligned count-buffer offset must be rejected",
    )
    testing.expect(
        t,
        cts_multi_draw_record(
            f2, view2, pipeline2, index2, indirect2, count3,
            false, true, 0, 2, 0,
        ) > 0,
        "count buffer without four bytes must be rejected",
    )
    testing.expect(
        t,
        cts_multi_draw_record(
            f2, view2, pipeline2, index2, indirect2, count_wrong,
            false, true, 0, 2, 0,
        ) > 0,
        "count buffer without Indirect usage must be rejected",
    )
}
