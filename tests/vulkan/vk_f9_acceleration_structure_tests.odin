#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:testing"

@(private = "file")
F9_As_Tracer :: struct {
    module:   gpu.Shader_Module,
    pipeline: gpu.Compute_Pipeline,
    out:      gpu.Buffer,
    readback: gpu.Buffer,
}

@(private = "file")
f9_as_tracer_destroy :: proc(tracer: ^F9_As_Tracer) {
    if tracer.readback != {} {gpu.buffer_release(tracer.readback)}
    if tracer.out != {} {gpu.buffer_release(tracer.out)}
    if tracer.pipeline != {} {gpu.compute_pipeline_release(tracer.pipeline)}
    if tracer.module != {} {gpu.shader_module_release(tracer.module)}
    tracer^ = {}
}

@(private = "file")
f9_as_make_tracer :: proc(t: ^testing.T, device: gpu.Device) -> (tracer: F9_As_Tracer, ok: bool) {
    src := `
enable ray_query;

@group(0) @binding(0) var acc: acceleration_structure;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 2>;

@compute @workgroup_size(1)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let origin = vec3<f32>(10.0 * f32(gid.x), 0.0, 0.0);
    var rq: ray_query;
    rayQueryInitialize(
        &rq,
        acc,
        RayDesc(0u, 0xffu, 0.0, 1000.0, origin, vec3<f32>(0.0, 0.0, 1.0)),
    );
    while (rayQueryProceed(&rq)) {}
    let isect = rayQueryGetCommittedIntersection(&rq);
    out[gid.x] = isect.kind;
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        module != {} && wgsl_runtime_test_errors == 0,
        "updatable trace shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}

    pipeline := gpu.device_create_compute_pipeline(device, {
            module      = module,
            entry_point = "main",
        })
    tracer.module = module
    tracer.pipeline = pipeline
    if pipeline == {} {
        f9_as_tracer_destroy(&tracer)
        return
    }

    tracer.out = gpu.device_create_buffer(device, {
        size  = 8,
        usage = {.Storage, .Copy_Src},
    })
    tracer.readback = gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expectf(
        t,
        tracer.out != {} && tracer.readback != {} && wgsl_runtime_test_errors == 0,
        "updatable trace buffers error: %s",
        wgsl_runtime_error_text(),
    )
    if tracer.out == {} || tracer.readback == {} {
        f9_as_tracer_destroy(&tracer)
        return
    }
    ok = true
    return
}

@(private = "file")
f9_as_trace_kinds :: proc(
    t: ^testing.T,
    instance: gpu.Instance,
    device: gpu.Device,
    tracer: ^F9_As_Tracer,
    tlas: gpu.Tlas,
) -> (
    kinds: [2]u32,
    ok: bool,
) {
    layout := gpu.compute_pipeline_get_bind_group_layout(tracer.pipeline, 0)
    if layout == {} {return}
    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = {
            {binding = 0, resource = tlas},
            {
                binding = 1,
                resource = gpu.Buffer_Binding {
                    buffer = tracer.out,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expectf(
        t,
        group != {} && wgsl_runtime_test_errors == 0,
        "updatable trace bind group error: %s",
        wgsl_runtime_error_text(),
    )
    if group == {} {return}
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, tracer.pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 2, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, tracer.out, 0, tracer.readback, 0, 8)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "updatable trace submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(tracer.readback, .Read, 0, 16, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "updatable trace readback map failed")
    if status != .Success {return}
    ptr := gpu.buffer_get_const_mapped_range(tracer.readback, 0, 8)
    if ptr != nil {
        kinds = (cast(^[2]u32)ptr)^
        gpu.buffer_unmap(tracer.readback)
        ok = true
    }
    return
}

@(private = "file")
f9_as_expect_trace :: proc(
    t: ^testing.T,
    instance: gpu.Instance,
    device: gpu.Device,
    tracer: ^F9_As_Tracer,
    tlas: gpu.Tlas,
    expected: [2]u32,
    what: string,
) {
    kinds, ok := f9_as_trace_kinds(t, instance, device, tracer, tlas)
    if !ok {
        testing.expectf(t, false, "%s: trace failed", what)
        return
    }
    testing.expectf(
        t,
        kinds == expected,
        "%s: expected hits [%d, %d], got [%d, %d]",
        what,
        expected[0],
        expected[1],
        kinds[0],
        kinds[1],
    )
}

@(private = "file")
f9_as_finish_and_submit :: proc(
    t: ^testing.T,
    queue: gpu.Queue,
    encoder: gpu.Command_Encoder,
    what: string,
) -> bool {
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {
        testing.expectf(t, false, "%s: command encoder finish failed", what)
        return false
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(t, wgsl_runtime_test_errors == 0, "%s: %s", what, wgsl_runtime_error_text())
    return wgsl_runtime_test_errors == 0
}

@(private = "file")
f9_as_check_update :: proc(
    t: ^testing.T,
    encoder: gpu.Command_Encoder,
    blas_updates: []gpu.Blas_Build_Entry,
    tlas_updates: []gpu.Tlas_Build_Entry,
    should_fail: bool,
    what: string,
) {
    before := wgsl_runtime_test_errors
    gpu.command_encoder_update_acceleration_structures(encoder, blas_updates, tlas_updates)
    if should_fail {
        testing.expectf(t, wgsl_runtime_test_errors > before, "%s was not rejected", what)
    } else {
        testing.expectf(
            t,
            wgsl_runtime_test_errors == before,
            "%s was rejected: %s",
            what,
            wgsl_runtime_error_text(),
        )
    }
}

@(private = "file")
f9_as_trace_hit :: proc(
    t: ^testing.T,
    instance: gpu.Instance,
    device: gpu.Device,
    pipeline: gpu.Compute_Pipeline,
    layout: gpu.Bind_Group_Layout,
    tlas: gpu.Tlas,
    out_buffer: gpu.Buffer,
    readback: gpu.Buffer,
) -> bool {
    group := gpu.device_create_bind_group(device, {
            layout  = layout,
            entries = {
                {binding = 0, resource = tlas},
                {
                    binding = 1,
                    resource = gpu.Buffer_Binding {
                        buffer = out_buffer,
                        size   = gpu.WHOLE_SIZE,
                    },
                },
            },
        })
    testing.expectf(
        t,
        group != {} && wgsl_runtime_test_errors == 0,
        "copy/compact bind group error: %s",
        wgsl_runtime_error_text(),
    )
    if group == {} {return false}
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 2, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 0, 16)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return false}
    defer gpu.command_buffer_release(cmdbuf)

    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "copy/compact trace submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    if status != .Success {return false}
    hit := false
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 16)
    if ptr != nil {
        values := cast(^[4]u32)ptr
        hit = values[0] == u32(1)
        gpu.buffer_unmap(readback)
    }
    return hit
}

@(test)
test_vk_f9_acceleration_structure_copy_compact_query :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    src := `
enable ray_query;

@group(0) @binding(0) var acc: acceleration_structure;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    var rq: ray_query;
    rayQueryInitialize(
        &rq,
        acc,
        RayDesc(0u, 0xffu, 0.0, 2.0, vec3<f32>(0.25, 0.25, -1.0), vec3<f32>(0.0, 0.0, 1.0)),
    );
    while (rayQueryProceed(&rq)) {}
    let isect = rayQueryGetCommittedIntersection(&rq);
    out[gid.x * 2u] = isect.kind;
    if (isect.kind == 1u) {
        out[gid.x * 2u + 1u] = bitcast<u32>(isect.t);
    } else {
        out[gid.x * 2u + 1u] = 0u;
    }
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        module != {} && wgsl_runtime_test_errors == 0,
        "copy/compact ray query shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(device, {
        module      = module,
        entry_point = "main",
    })
    testing.expectf(
        t,
        pipeline != {} && wgsl_runtime_test_errors == 0,
        "copy/compact ray query pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "copy/compact ray query layout missing")
    if layout == {} {return}

    queue := gpu.device_get_queue(device)

    vertices := [3][3]f32{{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}}
    vertex_buffer := gpu.device_create_buffer(device, {
        size  = u64(size_of(vertices)),
        usage = {.Blas_Input, .Copy_Dst},
    })
    testing.expectf(
        t,
        vertex_buffer != {} && wgsl_runtime_test_errors == 0,
        "copy/compact vertex buffer creation error: %s",
        wgsl_runtime_error_text(),
    )
    if vertex_buffer == {} {return}
    defer gpu.buffer_release(vertex_buffer)
    gpu.queue_write_buffer(
        queue,
        vertex_buffer,
        0,
        rawptr(raw_data(vertices[:])),
        size_of(vertices),
    )

    blas := gpu.device_create_blas(device, {
            label    = "compactable triangle",
            flags    = {.Prefer_Fast_Trace, .Allow_Compaction},
            geometry = []gpu.Blas_Geometry_Size {
                gpu.Blas_Triangle_Geometry_Size {
                    vertex_format = .Float32x3,
                    vertex_count  = 3,
                    index_format  = .Undefined,
                    flags         = {.Opaque},
                },
            },
        })
    testing.expectf(
        t,
        blas != {} && wgsl_runtime_test_errors == 0,
        "compactable BLAS creation error: %s",
        wgsl_runtime_error_text(),
    )
    if blas == {} {return}
    defer gpu.blas_release(blas)

    tlas := gpu.device_create_tlas(device, {
        label         = "compactable scene",
        max_instances = 1,
        flags         = {.Prefer_Fast_Trace, .Allow_Compaction},
    })
    testing.expectf(
        t,
        tlas != {} && wgsl_runtime_test_errors == 0,
        "compactable TLAS creation error: %s",
        wgsl_runtime_error_text(),
    )
    if tlas == {} {return}
    defer gpu.tlas_release(tlas)

    update_blas := gpu.device_create_blas(device, {
        label       = "updatable triangle",
        flags       = {.Prefer_Fast_Trace, .Allow_Update},
        update_mode = .Prefer_Update,
        geometry    = []gpu.Blas_Geometry_Size {
            gpu.Blas_Triangle_Geometry_Size {
                vertex_format = .Float32x3,
                vertex_count  = 3,
                index_format  = .Undefined,
                flags         = {.Opaque},
            },
        },
    })
    update_tlas := gpu.device_create_tlas(device, {
        label         = "updatable scene",
        max_instances = 1,
        flags         = {.Prefer_Fast_Trace, .Allow_Update},
        update_mode   = .Prefer_Update,
    })
    testing.expectf(
        t,
        update_blas != {} && update_tlas != {} && wgsl_runtime_test_errors == 0,
        "updatable acceleration structure creation error: %s",
        wgsl_runtime_error_text(),
    )
    if update_blas == {} || update_tlas == {} {return}
    defer gpu.blas_release(update_blas)
    defer gpu.tlas_release(update_tlas)

    blas_geometry := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
            flags         = {.Opaque},
            vertex_buffer = vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 12,
        },
    }
    instances := []gpu.Tlas_Instance {
        {
            blas      = blas,
            transform = [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0},
            mask      = 0xff,
        },
    }
    update_instances := []gpu.Tlas_Instance {
        {
            blas      = update_blas,
            transform = [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0},
            mask      = 0xff,
        },
    }
    build_encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_build_acceleration_structures(build_encoder, []gpu.Blas_Build_Entry {
        {blas = blas, geometry = blas_geometry},
        {blas = update_blas, geometry = blas_geometry},
    }, []gpu.Tlas_Build_Entry {
        {tlas = tlas, instances = instances},
        {tlas = update_tlas, instances = update_instances},
    })
    build_cmdbuf := gpu.command_encoder_finish(build_encoder)
    gpu.command_encoder_release(build_encoder)
    if build_cmdbuf == {} {return}
    gpu.queue_submit(queue, []gpu.Command_Buffer{build_cmdbuf})
    gpu.command_buffer_release(build_cmdbuf)
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "compactable acceleration structure build error: %s",
        wgsl_runtime_error_text(),
    )

    query_set := gpu.device_create_query_set(device, {
            label = "acceleration structure sizes",
            type  = .Acceleration_Structure_Compacted_Size,
            count = 2,
        })
    testing.expectf(
        t,
        query_set != {} && wgsl_runtime_test_errors == 0,
        "compacted-size query set creation error: %s",
        wgsl_runtime_error_text(),
    )
    if query_set == {} {return}
    defer gpu.query_set_release(query_set)

    query_buffer := gpu.device_create_buffer(device, {
        size  = 256,
        usage = {.Query_Resolve, .Copy_Src},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 256,
        usage = {.Map_Read, .Copy_Dst},
    })
    out_buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    if query_buffer == {} || readback == {} || out_buffer == {} {return}
    defer gpu.buffer_release(query_buffer)
    defer gpu.buffer_release(readback)
    defer gpu.buffer_release(out_buffer)

    zeros: [16]u8
    gpu.queue_write_buffer(queue, out_buffer, 0, rawptr(&zeros[0]), len(zeros))

    query_encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_write_acceleration_structure_properties(
        query_encoder,
        query_set,
        0,
        []gpu.Acceleration_Structure{blas, tlas},
    )
    gpu.command_encoder_resolve_query_set(query_encoder, query_set, 0, 2, query_buffer, 0)
    gpu.command_encoder_copy_buffer_to_buffer(query_encoder, query_buffer, 0, readback, 0, 16)
    query_cmdbuf := gpu.command_encoder_finish(query_encoder)
    gpu.command_encoder_release(query_encoder)
    if query_cmdbuf == {} {return}
    gpu.queue_submit(queue, []gpu.Command_Buffer{query_cmdbuf})
    gpu.command_buffer_release(query_cmdbuf)
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "compacted-size query error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "compacted-size query readback map failed")
    if status != .Success {return}

    sizes: [2]u64
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 16)
    if ptr == nil {return}
    sizes = (cast(^[2]u64)ptr)^
    gpu.buffer_unmap(readback)

    original_blas_size := gpu.blas_get_storage_size(blas)
    original_tlas_size := gpu.tlas_get_storage_size(tlas)
    testing.expectf(
        t,
        original_blas_size > 0 && sizes[0] > 0 && sizes[0] <= original_blas_size,
        "unexpected BLAS compacted size %d (storage %d)",
        sizes[0],
        original_blas_size,
    )
    testing.expectf(
        t,
        original_tlas_size > 0 && sizes[1] > 0 && sizes[1] <= original_tlas_size,
        "unexpected TLAS compacted size %d (storage %d)",
        sizes[1],
        original_tlas_size,
    )
    if sizes[0] == 0 || sizes[1] == 0 {return}

    compact_blas := gpu.device_create_blas_copy(device, blas, {
            label        = "compacted triangle",
            storage_size = sizes[0],
        })
    verify_tlas := gpu.device_create_tlas(device, {
            label         = "compacted blas scene",
            max_instances = 1,
            flags         = {.Prefer_Fast_Trace},
        })
    clone_blas := gpu.device_create_blas_copy(device, blas, {
            label = "cloned triangle",
        })
    verify_clone_tlas := gpu.device_create_tlas(device, {
            label         = "cloned blas scene",
            max_instances = 1,
            flags         = {.Prefer_Fast_Trace},
        })
    compact_tlas := gpu.device_create_tlas_copy(device, tlas, {
            label        = "compacted scene",
            storage_size = sizes[1],
        })
    testing.expectf(
        t,
        compact_blas != {} &&
        verify_tlas != {} &&
        clone_blas != {} &&
        verify_clone_tlas != {} &&
        compact_tlas != {} &&
        wgsl_runtime_test_errors == 0,
        "copy destination creation error: %s",
        wgsl_runtime_error_text(),
    )
    defer if compact_blas != {} {gpu.blas_release(compact_blas)}
    defer if verify_tlas != {} {gpu.tlas_release(verify_tlas)}
    defer if clone_blas != {} {gpu.blas_release(clone_blas)}
    defer if verify_clone_tlas != {} {gpu.tlas_release(verify_clone_tlas)}
    defer if compact_tlas != {} {gpu.tlas_release(compact_tlas)}
    if compact_blas == {} ||
       verify_tlas == {} ||
       clone_blas == {} ||
       verify_clone_tlas == {} ||
       compact_tlas == {} {
        return
    }
    testing.expect_value(t, gpu.blas_get_storage_size(compact_blas), sizes[0])
    testing.expect_value(t, gpu.tlas_get_storage_size(compact_tlas), sizes[1])
    testing.expect_value(t, gpu.blas_get_storage_size(clone_blas), original_blas_size)

    copy_encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_acceleration_structure(copy_encoder, blas, compact_blas, .Compact)
    gpu.command_encoder_copy_acceleration_structure(copy_encoder, tlas, compact_tlas, .Compact)
    gpu.command_encoder_copy_acceleration_structure(copy_encoder, blas, clone_blas, .Clone)
    gpu.command_encoder_update_acceleration_structures(
        copy_encoder,
        []gpu.Blas_Build_Entry{{blas = update_blas, geometry = blas_geometry}},
        []gpu.Tlas_Build_Entry{{tlas = update_tlas, instances = update_instances}},
    )
    gpu.command_encoder_build_acceleration_structures(
        copy_encoder,
        tlas_builds = []gpu.Tlas_Build_Entry {
            {
                tlas      = verify_tlas,
                instances = []gpu.Tlas_Instance {
                    {
                        blas      = compact_blas,
                        transform = [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0},
                        mask      = 0xff,
                    },
                },
            },
            {
                tlas      = verify_clone_tlas,
                instances = []gpu.Tlas_Instance {
                    {
                        blas      = clone_blas,
                        transform = [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0},
                        mask      = 0xff,
                    },
                },
            },
        },
    )
    copy_cmdbuf := gpu.command_encoder_finish(copy_encoder)
    gpu.command_encoder_release(copy_encoder)
    if copy_cmdbuf == {} {return}
    gpu.queue_submit(queue, []gpu.Command_Buffer{copy_cmdbuf})
    gpu.command_buffer_release(copy_cmdbuf)
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "acceleration structure copy error: %s",
        wgsl_runtime_error_text(),
    )

    testing.expect(
        t,
        f9_as_trace_hit(t, instance, device, pipeline, layout, compact_tlas, out_buffer, readback),
        "compacted TLAS did not report a hit",
    )
    testing.expect(
        t,
        f9_as_trace_hit(t, instance, device, pipeline, layout, verify_tlas, out_buffer, readback),
        "compacted BLAS did not report a hit",
    )
    testing.expect(
        t,
        f9_as_trace_hit(
            t,
            instance,
            device,
            pipeline,
            layout,
            verify_clone_tlas,
            out_buffer,
            readback,
        ),
        "cloned BLAS did not report a hit",
    )
    testing.expect(
        t,
        f9_as_trace_hit(t, instance, device, pipeline, layout, update_tlas, out_buffer, readback),
        "updated TLAS did not report a hit",
    )
}

@(test)
test_vk_f9_acceleration_structure_update_refit :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    tracer, tracer_ok := f9_as_make_tracer(t, device)
    if !tracer_ok {return}
    defer f9_as_tracer_destroy(&tracer)

    vertices_origin := [3][3]f32{{-1, -1, 1}, {1, -1, 1}, {0, 1, 1}}
    vertices_moved := [3][3]f32{{9, -1, 1}, {11, -1, 1}, {10, 1, 1}}
    buffer_a := gpu.device_create_buffer(device, {
        label = "updatable vertices a",
        size  = u64(size_of(vertices_origin)),
        usage = {.Blas_Input, .Copy_Dst},
    })
    buffer_b := gpu.device_create_buffer(device, {
        label = "updatable vertices b",
        size  = u64(size_of(vertices_origin)),
        usage = {.Blas_Input, .Copy_Dst},
    })
    defer if buffer_a != {} {gpu.buffer_release(buffer_a)}
    defer if buffer_b != {} {gpu.buffer_release(buffer_b)}
    testing.expectf(
        t,
        buffer_a != {} && buffer_b != {} && wgsl_runtime_test_errors == 0,
        "updatable vertex buffer creation error: %s",
        wgsl_runtime_error_text(),
    )
    if buffer_a == {} || buffer_b == {} {return}

    gpu.queue_write_buffer(
        queue,
        buffer_a,
        0,
        rawptr(raw_data(vertices_origin[:])),
        size_of(vertices_origin),
    )
    gpu.queue_write_buffer(
        queue,
        buffer_b,
        0,
        rawptr(raw_data(vertices_origin[:])),
        size_of(vertices_origin),
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "updatable vertex upload error: %s",
        wgsl_runtime_error_text(),
    )

    blas := gpu.device_create_blas(device, {
            label       = "updatable triangle",
            flags       = {.Prefer_Fast_Trace, .Allow_Update},
            update_mode = .Prefer_Update,
            geometry    = []gpu.Blas_Geometry_Size {
                gpu.Blas_Triangle_Geometry_Size {
                    vertex_format = .Float32x3,
                    vertex_count  = 3,
                    index_format  = .Undefined,
                    flags         = {.Opaque},
                },
            },
        })
    tlas := gpu.device_create_tlas(device, {
            label         = "updatable scene",
            max_instances = 1,
            flags         = {.Prefer_Fast_Trace, .Allow_Update},
            update_mode   = .Prefer_Update,
        })
    defer if blas != {} {gpu.blas_release(blas)}
    defer if tlas != {} {gpu.tlas_release(tlas)}
    testing.expectf(
        t,
        blas != {} && tlas != {} && wgsl_runtime_test_errors == 0,
        "updatable acceleration structure creation error: %s",
        wgsl_runtime_error_text(),
    )
    if blas == {} || tlas == {} {return}

    identity_transform := [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0}
    geometry_a := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
            flags         = {.Opaque},
            vertex_buffer = buffer_a,
            first_vertex  = 0,
            vertex_stride = 12,
        },
    }
    geometry_b := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
            flags         = {.Opaque},
            vertex_buffer = buffer_b,
            first_vertex  = 0,
            vertex_stride = 12,
        },
    }
    instances_identity := []gpu.Tlas_Instance {
        {
            blas      = blas,
            transform = identity_transform,
            mask      = 0xff,
        },
    }

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_build_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas, geometry = geometry_a}},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances_identity}},
    )
    if !f9_as_finish_and_submit(t, queue, encoder, "initial updatable build") {return}
    f9_as_expect_trace(t, instance, device, &tracer, tlas, [2]u32{1, 0}, "initial trace")

    gpu.queue_write_buffer(
        queue,
        buffer_a,
        0,
        rawptr(raw_data(vertices_moved[:])),
        size_of(vertices_moved),
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "updatable vertex rewrite error: %s",
        wgsl_runtime_error_text(),
    )

    encoder = gpu.device_create_command_encoder(device)
    gpu.command_encoder_build_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas, geometry = geometry_a}},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances_identity}},
    )
    if !f9_as_finish_and_submit(t, queue, encoder, "Prefer_Update refit build") {return}
    f9_as_expect_trace(
        t,
        instance,
        device,
        &tracer,
        tlas,
        [2]u32{0, 1},
        "Prefer_Update refit trace",
    )

    shifted_transform := [12]f32{1, 0, 0, 10, 0, 1, 0, 0, 0, 0, 1, 0}
    instances_shifted := []gpu.Tlas_Instance {
        {
            blas      = blas,
            transform = shifted_transform,
            mask      = 0xff,
        },
    }
    encoder = gpu.device_create_command_encoder(device)
    gpu.command_encoder_update_acceleration_structures(
        encoder,
        tlas_updates = []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances_shifted}},
    )
    if !f9_as_finish_and_submit(t, queue, encoder, "TLAS transform update") {return}
    f9_as_expect_trace(
        t,
        instance,
        device,
        &tracer,
        tlas,
        [2]u32{0, 0},
        "TLAS transform refit trace",
    )

    encoder = gpu.device_create_command_encoder(device)
    gpu.command_encoder_update_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas, geometry = geometry_b}},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances_shifted}},
    )
    if !f9_as_finish_and_submit(t, queue, encoder, "BLAS alternate-buffer update") {return}
    f9_as_expect_trace(
        t,
        instance,
        device,
        &tracer,
        tlas,
        [2]u32{0, 1},
        "BLAS alternate-buffer refit trace",
    )
}

@(test)
test_vk_f9_acceleration_structure_update_validation :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    vertex_data := [3][3]f32{{-1, -1, 1}, {1, -1, 1}, {0, 1, 1}}
    alt_vertex_data := [4][3]f32{{-1, -1, 1}, {1, -1, 1}, {0, 1, 1}, {2, 1, 1}}
    strided_vertex_data := [3][6]f32 {
        {-1, -1, 1, 0, 0, 0},
        {1, -1, 1, 0, 0, 0},
        {0, 1, 1, 0, 0, 0},
    }
    index_data := [3]u32{0, 1, 2}
    aabb_data := [2][6]f32 {
        {-1, -1, 1, 1, 1, 2},
        {9, -1, 1, 11, 1, 2},
    }
    validation_buffer_size :: 256

    vertex_buffer := gpu.device_create_buffer(device, {
        label = "validation vertices",
        size  = validation_buffer_size,
        usage = {.Blas_Input, .Copy_Dst},
    })
    alt_vertex_buffer := gpu.device_create_buffer(device, {
        label = "validation alt vertices",
        size  = validation_buffer_size,
        usage = {.Blas_Input, .Copy_Dst},
    })
    strided_vertex_buffer := gpu.device_create_buffer(device, {
        label = "validation strided vertices",
        size  = validation_buffer_size,
        usage = {.Blas_Input, .Copy_Dst},
    })
    index_buffer := gpu.device_create_buffer(device, {
        label = "validation indices",
        size  = validation_buffer_size,
        usage = {.Blas_Input, .Copy_Dst},
    })
    alt_index_buffer := gpu.device_create_buffer(device, {
        label = "validation alt indices",
        size  = validation_buffer_size,
        usage = {.Blas_Input, .Copy_Dst},
    })
    aabb_buffer := gpu.device_create_buffer(device, {
        label = "validation aabbs",
        size  = validation_buffer_size,
        usage = {.Blas_Input, .Copy_Dst},
    })
    alt_aabb_buffer := gpu.device_create_buffer(device, {
        label = "validation alt aabbs",
        size  = validation_buffer_size,
        usage = {.Blas_Input, .Copy_Dst},
    })
    defer if vertex_buffer != {} {gpu.buffer_release(vertex_buffer)}
    defer if alt_vertex_buffer != {} {gpu.buffer_release(alt_vertex_buffer)}
    defer if strided_vertex_buffer != {} {gpu.buffer_release(strided_vertex_buffer)}
    defer if index_buffer != {} {gpu.buffer_release(index_buffer)}
    defer if alt_index_buffer != {} {gpu.buffer_release(alt_index_buffer)}
    defer if aabb_buffer != {} {gpu.buffer_release(aabb_buffer)}
    defer if alt_aabb_buffer != {} {gpu.buffer_release(alt_aabb_buffer)}
    testing.expectf(
        t,
        vertex_buffer != {} &&
        alt_vertex_buffer != {} &&
        strided_vertex_buffer != {} &&
        index_buffer != {} &&
        alt_index_buffer != {} &&
        aabb_buffer != {} &&
        alt_aabb_buffer != {} &&
        wgsl_runtime_test_errors == 0,
        "validation acceleration buffers creation error: %s",
        wgsl_runtime_error_text(),
    )
    if vertex_buffer == {} ||
       alt_vertex_buffer == {} ||
       strided_vertex_buffer == {} ||
       index_buffer == {} ||
       alt_index_buffer == {} ||
       aabb_buffer == {} ||
       alt_aabb_buffer == {} {
        return
    }

    gpu.queue_write_buffer(
        queue,
        vertex_buffer,
        0,
        rawptr(raw_data(vertex_data[:])),
        size_of(vertex_data),
    )
    gpu.queue_write_buffer(
        queue,
        alt_vertex_buffer,
        0,
        rawptr(raw_data(alt_vertex_data[:])),
        size_of(alt_vertex_data),
    )
    gpu.queue_write_buffer(
        queue,
        strided_vertex_buffer,
        0,
        rawptr(raw_data(strided_vertex_data[:])),
        size_of(strided_vertex_data),
    )
    gpu.queue_write_buffer(
        queue,
        index_buffer,
        0,
        rawptr(raw_data(index_data[:])),
        size_of(index_data),
    )
    gpu.queue_write_buffer(
        queue,
        alt_index_buffer,
        0,
        rawptr(raw_data(index_data[:])),
        size_of(index_data),
    )
    gpu.queue_write_buffer(
        queue,
        aabb_buffer,
        0,
        rawptr(raw_data(aabb_data[:])),
        size_of(aabb_data),
    )
    gpu.queue_write_buffer(
        queue,
        alt_aabb_buffer,
        0,
        rawptr(raw_data(aabb_data[:])),
        size_of(aabb_data),
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "validation acceleration buffer upload error: %s",
        wgsl_runtime_error_text(),
    )

    tri_sizes := []gpu.Blas_Geometry_Size {
        gpu.Blas_Triangle_Geometry_Size {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
            flags         = {.Opaque},
        },
    }
    tri_blas := gpu.device_create_blas(device, {
            label       = "validation updatable triangle",
            flags       = {.Allow_Update},
            update_mode = .Prefer_Update,
            geometry    = tri_sizes,
        })
    pref_blas := gpu.device_create_blas(device, {
            label       = "validation prefer-update triangle",
            flags       = {.Allow_Update},
            update_mode = .Prefer_Update,
            geometry    = tri_sizes,
        })
    fixed_blas := gpu.device_create_blas(device, {
            label    = "validation fixed triangle",
            geometry = tri_sizes,
        })
    indexed_sizes := []gpu.Blas_Geometry_Size {
        gpu.Blas_Triangle_Geometry_Size {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Uint32,
            index_count   = 3,
            flags         = {.Opaque},
        },
    }
    indexed_blas := gpu.device_create_blas(device, {
            label       = "validation updatable indexed",
            flags       = {.Allow_Update},
            update_mode = .Prefer_Update,
            geometry    = indexed_sizes,
        })
    aabb_sizes := []gpu.Blas_Geometry_Size {
        gpu.Blas_Aabb_Geometry_Size {
            primitive_count = 2,
            flags           = {.Opaque},
        },
    }
    aabb_blas := gpu.device_create_blas(device, {
            label       = "validation updatable aabb",
            flags       = {.Allow_Update},
            update_mode = .Prefer_Update,
            geometry    = aabb_sizes,
        })
    defer if tri_blas != {} {gpu.blas_release(tri_blas)}
    defer if pref_blas != {} {gpu.blas_release(pref_blas)}
    defer if fixed_blas != {} {gpu.blas_release(fixed_blas)}
    defer if indexed_blas != {} {gpu.blas_release(indexed_blas)}
    defer if aabb_blas != {} {gpu.blas_release(aabb_blas)}
    testing.expectf(
        t,
        tri_blas != {} &&
        pref_blas != {} &&
        fixed_blas != {} &&
        indexed_blas != {} &&
        aabb_blas != {} &&
        wgsl_runtime_test_errors == 0,
        "validation BLAS creation error: %s",
        wgsl_runtime_error_text(),
    )
    if tri_blas == {} ||
       pref_blas == {} ||
       fixed_blas == {} ||
       indexed_blas == {} ||
       aabb_blas == {} {
        return
    }

    tlas := gpu.device_create_tlas(device, {
            label         = "validation updatable tlas",
            max_instances = 2,
            flags         = {.Allow_Update},
            update_mode   = .Prefer_Update,
        })
    fixed_tlas := gpu.device_create_tlas(device, {
            label         = "validation fixed tlas",
            max_instances = 2,
        })
    defer if tlas != {} {gpu.tlas_release(tlas)}
    defer if fixed_tlas != {} {gpu.tlas_release(fixed_tlas)}
    testing.expectf(
        t,
        tlas != {} && fixed_tlas != {} && wgsl_runtime_test_errors == 0,
        "validation TLAS creation error: %s",
        wgsl_runtime_error_text(),
    )
    if tlas == {} || fixed_tlas == {} {return}

    identity_transform := [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0}
    tri_geom := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
            flags         = {.Opaque},
            vertex_buffer = vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 12,
        },
    }
    indexed_geom := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Uint32,
            index_count   = 3,
            flags         = {.Opaque},
            vertex_buffer = vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 12,
            index_buffer  = index_buffer,
            first_index   = 0,
        },
    }
    aabb_geom := []gpu.Blas_Geometry {
        gpu.Blas_Aabb_Geometry {
            primitive_count  = 2,
            flags            = {.Opaque},
            stride           = 24,
            aabb_buffer      = aabb_buffer,
            primitive_offset = 0,
        },
    }
    instances_one := []gpu.Tlas_Instance {
        {
            blas      = tri_blas,
            transform = identity_transform,
            mask      = 0xff,
        },
    }
    fixed_instances := []gpu.Tlas_Instance {
        {
            blas      = fixed_blas,
            transform = identity_transform,
            mask      = 0xff,
        },
    }

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_build_acceleration_structures(encoder, []gpu.Blas_Build_Entry {
        {blas = tri_blas, geometry = tri_geom},
        {blas = pref_blas, geometry = tri_geom},
        {blas = fixed_blas, geometry = tri_geom},
        {blas = indexed_blas, geometry = indexed_geom},
        {blas = aabb_blas, geometry = aabb_geom},
    }, []gpu.Tlas_Build_Entry {
        {tlas = tlas, instances = instances_one},
        {tlas = fixed_tlas, instances = fixed_instances},
    })
    if !f9_as_finish_and_submit(t, queue, encoder, "validation base build") {return}

    encoder = gpu.device_create_command_encoder(device)
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = fixed_blas, geometry = tri_geom}},
        {},
        true,
        "updating a BLAS without Allow_Update",
    )
    f9_as_check_update(
        t,
        encoder,
        {},
        []gpu.Tlas_Build_Entry{{tlas = fixed_tlas, instances = fixed_instances}},
        true,
        "updating a TLAS without Allow_Update",
    )

    tri_geom_stride24 := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
            flags         = {.Opaque},
            vertex_buffer = strided_vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 24,
        },
    }
    tri_geom_v6 := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 6,
            index_format  = .Undefined,
            flags         = {.Opaque},
            vertex_buffer = vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 12,
        },
    }
    indexed_geom_count6 := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Uint32,
            index_count   = 6,
            flags         = {.Opaque},
            vertex_buffer = vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 12,
            index_buffer  = index_buffer,
            first_index   = 0,
        },
    }
    aabb_geom_count1 := []gpu.Blas_Geometry {
        gpu.Blas_Aabb_Geometry {
            primitive_count  = 1,
            flags            = {.Opaque},
            stride           = 24,
            aabb_buffer      = aabb_buffer,
            primitive_offset = 0,
        },
    }
    aabb_geom_stride32 := []gpu.Blas_Geometry {
        gpu.Blas_Aabb_Geometry {
            primitive_count  = 2,
            flags            = {.Opaque},
            stride           = 32,
            aabb_buffer      = aabb_buffer,
            primitive_offset = 0,
        },
    }
    instances_two := []gpu.Tlas_Instance {
        {
            blas      = tri_blas,
            transform = identity_transform,
            mask      = 0xff,
        },
        {
            blas      = tri_blas,
            transform = identity_transform,
            mask      = 0xff,
        },
    }
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = tri_blas, geometry = tri_geom_stride24}},
        {},
        true,
        "BLAS update with changed stride",
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = tri_blas, geometry = tri_geom_v6}},
        {},
        true,
        "BLAS update with changed vertex count",
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = tri_blas, geometry = []gpu.Blas_Geometry{}}},
        {},
        true,
        "BLAS update with changed geometry count",
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = indexed_blas, geometry = indexed_geom_count6}},
        {},
        true,
        "indexed BLAS update with changed index count",
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = aabb_blas, geometry = aabb_geom_count1}},
        {},
        true,
        "AABB BLAS update with changed primitive count",
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = aabb_blas, geometry = aabb_geom_stride32}},
        {},
        true,
        "AABB BLAS update with changed stride",
    )
    f9_as_check_update(
        t,
        encoder,
        {},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances_two}},
        true,
        "TLAS update with changed instance count",
    )

    tri_geom_alt := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
            flags         = {.Opaque},
            vertex_buffer = alt_vertex_buffer,
            first_vertex  = 1,
            vertex_stride = 12,
        },
    }
    indexed_geom_alt := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Uint32,
            index_count   = 3,
            flags         = {.Opaque},
            vertex_buffer = vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 12,
            index_buffer  = alt_index_buffer,
            first_index   = 0,
        },
    }
    aabb_geom_alt := []gpu.Blas_Geometry {
        gpu.Blas_Aabb_Geometry {
            primitive_count  = 2,
            flags            = {.Opaque},
            stride           = 24,
            aabb_buffer      = alt_aabb_buffer,
            primitive_offset = 0,
        },
    }
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = tri_blas, geometry = tri_geom_alt}},
        {},
        false,
        "BLAS update with another vertex buffer and offset",
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = indexed_blas, geometry = indexed_geom_alt}},
        {},
        false,
        "indexed BLAS update with another index buffer",
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = aabb_blas, geometry = aabb_geom_alt}},
        {},
        false,
        "AABB BLAS update with another buffer",
    )
    shifted_transform := [12]f32{1, 0, 0, 5, 0, 1, 0, 0, 0, 0, 1, 0}
    instances_switched := []gpu.Tlas_Instance {
        {
            blas      = fixed_blas,
            transform = shifted_transform,
            mask      = 0xff,
        },
    }
    f9_as_check_update(
        t,
        encoder,
        {},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances_switched}},
        false,
        "TLAS update switching BLAS and transform",
    )

    before := wgsl_runtime_test_errors
    gpu.command_encoder_build_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = pref_blas, geometry = tri_geom_stride24}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors == before,
        "Prefer_Update fallback build was rejected: %s",
        wgsl_runtime_error_text(),
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = pref_blas, geometry = tri_geom}},
        {},
        true,
        "update after Prefer_Update fallback with the old stride",
    )
    f9_as_check_update(
        t,
        encoder,
        []gpu.Blas_Build_Entry{{blas = pref_blas, geometry = tri_geom_stride24}},
        {},
        false,
        "update after Prefer_Update fallback with the new stride",
    )

    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)
    errors_before_submit := wgsl_runtime_test_errors
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == errors_before_submit,
        "valid acceleration update submission failed: %s",
        wgsl_runtime_error_text(),
    )
}

@(test)
test_vk_f9_acceleration_structure_update_after_failed_submission :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    vertices := [3][3]f32{{-1, -1, 1}, {1, -1, 1}, {0, 1, 1}}
    vertex_buffer := gpu.device_create_buffer(device, {
        label = "failed-submit vertices",
        size  = u64(size_of(vertices)),
        usage = {.Blas_Input, .Copy_Dst},
    })
    copy_source := gpu.device_create_buffer(device, {
        label = "failed-submit copy source",
        size  = 4,
        usage = {.Copy_Src, .Copy_Dst},
    })
    copy_destination := gpu.device_create_buffer(device, {
        label = "failed-submit copy destination",
        size  = 4,
        usage = {.Copy_Dst},
    })
    defer if vertex_buffer != {} {gpu.buffer_release(vertex_buffer)}
    defer if copy_source != {} {gpu.buffer_release(copy_source)}
    defer if copy_destination != {} {gpu.buffer_release(copy_destination)}
    testing.expectf(
        t,
        vertex_buffer != {} &&
        copy_source != {} &&
        copy_destination != {} &&
        wgsl_runtime_test_errors == 0,
        "failed-submit buffer creation error: %s",
        wgsl_runtime_error_text(),
    )
    if vertex_buffer == {} || copy_source == {} || copy_destination == {} {
        return
    }

    gpu.queue_write_buffer(
        queue,
        vertex_buffer,
        0,
        rawptr(raw_data(vertices[:])),
        size_of(vertices),
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "failed-submit vertex upload error: %s",
        wgsl_runtime_error_text(),
    )

    blas := gpu.device_create_blas(device, {
            label    = "failed-submit updatable BLAS",
            flags    = {.Allow_Update},
            geometry = []gpu.Blas_Geometry_Size {
                gpu.Blas_Triangle_Geometry_Size {
                    vertex_format = .Float32x3,
                    vertex_count  = 3,
                    index_format  = .Undefined,
                    flags         = {.Opaque},
                },
            },
        })
    tlas := gpu.device_create_tlas(device, {
            label         = "failed-submit updatable TLAS",
            max_instances = 1,
            flags         = {.Allow_Update},
        })
    defer if blas != {} {gpu.blas_release(blas)}
    defer if tlas != {} {gpu.tlas_release(tlas)}
    testing.expectf(
        t,
        blas != {} && tlas != {} && wgsl_runtime_test_errors == 0,
        "failed-submit structure creation error: %s",
        wgsl_runtime_error_text(),
    )
    if blas == {} || tlas == {} {return}

    geometry := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
            flags         = {.Opaque},
            vertex_buffer = vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 12,
        },
    }
    instances := []gpu.Tlas_Instance {
        {
            blas      = blas,
            transform = [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0},
            mask      = 0xff,
        },
    }

    build_encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_build_acceleration_structures(
        build_encoder,
        []gpu.Blas_Build_Entry{{blas = blas, geometry = geometry}},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances}},
    )
    if !f9_as_finish_and_submit(t, queue, build_encoder, "failed-submit initial build") {return}

    update_encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_update_acceleration_structures(
        update_encoder,
        []gpu.Blas_Build_Entry{{blas = blas, geometry = geometry}},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "valid update encoding before failed submission error: %s",
        wgsl_runtime_error_text(),
    )
    update_cmdbuf := gpu.command_encoder_finish(update_encoder)
    gpu.command_encoder_release(update_encoder)
    if update_cmdbuf == {} {return}
    defer gpu.command_buffer_release(update_cmdbuf)

    invalid_encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_buffer_to_buffer(
        invalid_encoder,
        copy_source,
        0,
        copy_destination,
        0,
        4,
    )
    invalid_cmdbuf := gpu.command_encoder_finish(invalid_encoder)
    gpu.command_encoder_release(invalid_encoder)
    if invalid_cmdbuf == {} {return}
    defer gpu.command_buffer_release(invalid_cmdbuf)
    gpu.buffer_destroy(copy_destination)

    errors_before_submit := wgsl_runtime_test_errors
    gpu.queue_submit(queue, []gpu.Command_Buffer{update_cmdbuf, invalid_cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors > errors_before_submit,
        "submission using a destroyed buffer was not rejected",
    )

    encoder := gpu.device_create_command_encoder(device)
    before := wgsl_runtime_test_errors
    gpu.command_encoder_update_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas, geometry = geometry}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "BLAS update after a failed submission was not rejected",
    )
    before = wgsl_runtime_test_errors
    gpu.command_encoder_update_acceleration_structures(
        encoder,
        tlas_updates = []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "TLAS update after a failed submission was not rejected",
    )

    before = wgsl_runtime_test_errors
    gpu.command_encoder_build_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas, geometry = geometry}},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors == before,
        "full rebuild after a failed submission was rejected: %s",
        wgsl_runtime_error_text(),
    )
    before = wgsl_runtime_test_errors
    gpu.command_encoder_update_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas, geometry = geometry}},
        []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors == before,
        "update after full rebuild was rejected: %s",
        wgsl_runtime_error_text(),
    )

    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)
    errors_before_submit = wgsl_runtime_test_errors
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == errors_before_submit,
        "recovery submission failed: %s",
        wgsl_runtime_error_text(),
    )
}
