package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// CPU indirect-argument validation: invalid draw records become no-ops while
// valid records in the same batch still execute.

@(private = "file")
cts_indirect_validation_fixture :: proc() -> (f: CTS_Fixture, ok: bool) {
    when ODIN_OS == .JS {
        return
    }
    descriptor := gpu.Instance_Descriptor {
        backends = cts_backends(),
        flags    = {.Validation_Indirect_Call},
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
    device := cts_make_device(adapter)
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

@(private = "file")
cts_indirect_validation_single_read :: proc(
    t: ^testing.T,
    f: CTS_Fixture,
    target: gpu.Texture,
    view: gpu.Texture_View,
    pipeline: gpu.Render_Pipeline,
    index_buffer: gpu.Buffer,
    indirect_buffer: gpu.Buffer,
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
    gpu.render_pass_set_index_buffer(pass, index_buffer, .Uint32, 0, 24)
    gpu.render_pass_draw_indexed_indirect(pass, indirect_buffer, 0)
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
        testing.expect(t, false, "indirect validation readback mapping did not complete")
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
cts_render_indirect_draw_argument_validation :: proc(t: ^testing.T) {
    f, ok := cts_indirect_validation_fixture()
    if !ok {
        return
    }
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
    indirect_buffer := gpu.device_create_buffer(f.device, {
        size  = 20,
        usage = {.Indirect, .Copy_Dst},
    })
    defer gpu.buffer_release(indirect_buffer)
    if target == {} ||
       view == {} ||
       pipeline == {} ||
       index_buffer == {} ||
       indirect_buffer == {} {
        testing.expect(t, false, "failed to create indirect-validation resources")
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

    // Out-of-range index arguments become a no-op.
    invalid := Cts_Multi_Draw_Indexed {
        index_count    = 3,
        instance_count = 1,
        first_index    = 20,
        base_vertex    = 0,
        first_instance = 0,
    }
    gpu.queue_write_buffer(
        queue,
        indirect_buffer,
        0,
        rawptr(&invalid),
        uint(size_of(invalid)),
    )
    before := cts_errors()
    pixel := cts_indirect_validation_single_read(
        t,
        f,
        target,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
    )
    testing.expectf(
        t,
        cts_errors() == before,
        "invalid indirect draw reported an error: %s",
        g_cts_last_error,
    )
    testing.expectf(t, pixel == CTS_COLOR_BLACK, "invalid indirect draw was not a no-op: %v", pixel)

    // The same record with a valid index range still renders.
    valid := Cts_Multi_Draw_Indexed {
        index_count    = 3,
        instance_count = 1,
        first_index    = 3,
        base_vertex    = 0,
        first_instance = 0,
    }
    gpu.queue_write_buffer(
        queue,
        indirect_buffer,
        0,
        rawptr(&valid),
        uint(size_of(valid)),
    )
    before = cts_errors()
    pixel = cts_indirect_validation_single_read(
        t,
        f,
        target,
        view,
        pipeline,
        index_buffer,
        indirect_buffer,
    )
    testing.expectf(
        t,
        cts_errors() == before,
        "valid indirect draw reported an error: %s",
        g_cts_last_error,
    )
    testing.expectf(t, pixel == CTS_COLOR_GREEN, "valid indirect draw did not render: %v", pixel)
}

@(test)
cts_compute_dispatch_indirect_argument_validation :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f, ok := cts_indirect_validation_fixture()
    if !ok {
        return
    }
    defer cts_destroy_fixture(f)

    source := `
@group(0) @binding(0) var<storage, read_write> data: array<u32>;

@compute @workgroup_size(1)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x == 0u && id.y == 0u && id.z == 0u) {
        data[0] = 7u;
    }
}
`
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    if module == {} {
        testing.expect(t, false, "failed to compile compute indirect shader")
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_bind_group_layout(f.device, {
        entries = {
            {
                binding    = 0,
                visibility = {.Compute},
                type       = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    defer gpu.bind_group_layout_release(layout)
    pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = {layout},
    })
    defer gpu.pipeline_layout_release(pipeline_layout)
    pipeline := gpu.device_create_compute_pipeline(f.device, {
        layout      = pipeline_layout,
        module      = module,
        entry_point = "main",
    })
    if pipeline == {} {
        testing.expect(t, false, "failed to create compute indirect pipeline")
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    max_workgroups := gpu.device_get_limits(f.device).max_compute_workgroups_per_dimension
    rows := [2]struct {
        args:    [3]u32,
        dispatch: bool,
    } {
        {{max_workgroups + 1, 1, 1}, false},
        {{1, 1, 1}, true},
    }
    for row in rows {
        data := gpu.device_create_buffer(f.device, {
            size  = 16,
            usage = {.Storage, .Copy_Src},
        })
        readback := gpu.device_create_buffer(f.device, {
            size  = 16,
            usage = {.Copy_Dst, .Map_Read},
        })
        indirect := gpu.device_create_buffer(f.device, {
            size  = 12,
            usage = {.Indirect, .Copy_Dst},
        })
        group := gpu.device_create_bind_group(f.device, {
            layout  = layout,
            entries = {
                {
                    binding  = 0,
                    resource = gpu.Buffer_Binding{buffer = data, offset = 0, size = 16},
                },
            },
        })
        if data == {} || readback == {} || indirect == {} || group == {} {
            testing.expect(t, false, "failed to create compute indirect resources")
            if data != {} {gpu.buffer_release(data)}
            if readback != {} {gpu.buffer_release(readback)}
            if indirect != {} {gpu.buffer_release(indirect)}
            if group != {} {gpu.bind_group_release(group)}
            return
        }

        queue := gpu.device_get_queue(f.device)
        args := row.args
        gpu.queue_write_buffer(
            queue,
            indirect,
            0,
            rawptr(raw_data(args[:])),
            uint(size_of(args)),
        )
        before := cts_errors()
        encoder := gpu.device_create_command_encoder(f.device)
        pass := gpu.command_encoder_begin_compute_pass(encoder)
        gpu.compute_pass_set_pipeline(pass, pipeline)
        gpu.compute_pass_set_bind_group(pass, 0, group)
        gpu.compute_pass_dispatch_workgroups_indirect(pass, indirect, 0)
        gpu.compute_pass_end(pass)
        gpu.command_encoder_copy_buffer_to_buffer(encoder, data, 0, readback, 0, 16)
        command_buffer := gpu.command_encoder_finish(encoder)
        gpu.queue_submit(queue, {command_buffer})
        gpu.queue_release(queue)
        if command_buffer != {} {
            gpu.command_buffer_release(command_buffer)
        }
        gpu.command_encoder_release(encoder)
        testing.expectf(
            t,
            cts_errors() == before,
            "indirect dispatch validation reported an error: %s",
            g_cts_last_error,
        )
        values := cts_compute_readback(t, f, readback, 16)
        defer delete(values)
        if len(values) > 0 {
            expected := u32(0) if !row.dispatch else u32(7)
            testing.expectf(
                t,
                values[0] == expected,
                "indirect dispatch (dispatch=%v) wrote %d, expected %d",
                row.dispatch,
                values[0],
                expected,
            )
        }
        gpu.bind_group_release(group)
        gpu.buffer_release(indirect)
        gpu.buffer_release(readback)
        gpu.buffer_release(data)
    }
}

@(test)
cts_render_multi_draw_indirect_argument_validation :: proc(t: ^testing.T) {
    f, ok := cts_indirect_validation_fixture()
    if !ok {
        return
    }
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
    indirect_buffer := gpu.device_create_buffer(f.device, {
        size  = 40,
        usage = {.Indirect, .Copy_Dst},
    })
    defer gpu.buffer_release(indirect_buffer)
    if target == {} ||
       view == {} ||
       pipeline == {} ||
       index_buffer == {} ||
       indirect_buffer == {} {
        testing.expect(t, false, "failed to create multi-draw validation resources")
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
    args := [2]Cts_Multi_Draw_Indexed {
        {
            index_count    = 3,
            instance_count = 1,
            first_index    = 20,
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
        true,
        false,
        0,
        2,
        0,
    )
    testing.expectf(
        t,
        cts_errors() == before,
        "multi-draw indirect validation reported an error: %s",
        g_cts_last_error,
    )
    testing.expectf(
        t,
        pixel == CTS_COLOR_GREEN,
        "valid records in a validated multi-draw should render green, got %v",
        pixel,
    )
}
