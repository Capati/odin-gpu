#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:testing"

f9_rt_make_device :: proc(
    t: ^testing.T,
    required: []gpu.Feature_Name,
) -> (
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    ok: bool,
) {
    instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {return}
    adapter = gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        return
    }
    if !gpu.adapter_has_features(adapter, required) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    device = gpu.adapter_create_device(adapter, {
        required_features = required,
        required_limits = gpu.adapter_get_limits(adapter),
        uncaptured_error_callback_info = {callback = wgsl_runtime_error_cb},
    })
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    wgsl_runtime_test_errors = 0
    wgsl_runtime_test_error_len = 0
    ok = true
    return
}

f9_rt_destroy_device :: proc(instance: gpu.Instance, adapter: gpu.Adapter, device: gpu.Device) {
    if device != nil {gpu.device_release(device)}
    if adapter != {} {gpu.adapter_release(adapter)}
    if instance != nil {gpu.instance_release(instance)}
}

@(test)
test_vk_f9_blas_tlas_ray_query :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    src := `
enable ray_query;

@group(0) @binding(0) var acc: acceleration_structure;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    var dir = vec3<f32>(0.0, 0.0, 1.0);
    if (gid.x == 1u) {
        dir = vec3<f32>(0.0, 1.0, 0.0);
    }
    var rq: ray_query;
    rayQueryInitialize(
        &rq,
        acc,
        RayDesc(0u, 0xffu, 0.0, 2.0, vec3<f32>(0.25, 0.25, -1.0), dir),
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
        wgsl_runtime_test_errors == 0,
        "ray query shader error: %s",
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
        wgsl_runtime_test_errors == 0,
        "ray query pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "ray query default layout missing")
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
        "vertex buffer creation error: %s",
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
            label    = "ray query triangle",
            flags    = {.Prefer_Fast_Trace},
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
        "BLAS creation error: %s",
        wgsl_runtime_error_text(),
    )
    if blas == {} {return}
    defer gpu.blas_release(blas)

    tlas := gpu.device_create_tlas(device, {
        label         = "ray query scene",
        max_instances = 1,
        flags         = {.Prefer_Fast_Trace},
    })
    testing.expectf(
        t,
        tlas != {} && wgsl_runtime_test_errors == 0,
        "TLAS creation error: %s",
        wgsl_runtime_error_text(),
    )
    if tlas == {} {return}
    defer gpu.tlas_release(tlas)

    out_buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 256,
        usage = {.Map_Read, .Copy_Dst},
    })
    if out_buffer == {} || readback == {} {return}
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)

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
        "ray query bind group error: %s",
        wgsl_runtime_error_text(),
    )
    if group == {} {return}
    defer gpu.bind_group_release(group)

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
    blas_builds := []gpu.Blas_Build_Entry{{blas = blas, geometry = blas_geometry}}
    instances := []gpu.Tlas_Instance {
        {
            blas      = blas,
            transform = [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0},
            mask      = 0xff,
        },
    }
    tlas_builds := []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances}}

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_build_acceleration_structures(encoder, blas_builds, tlas_builds)
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "acceleration structure build error: %s",
        wgsl_runtime_error_text(),
    )
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 2, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 0, 16)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "ray query submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "ray query readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 16)
    if ptr != nil {
        values := cast(^[4]u32)ptr
        testing.expect_value(t, values[0], u32(1))
        hit_t := transmute(f32)values[1]
        testing.expectf(t, hit_t > 0.99 && hit_t < 1.01, "expected hit t near 1.0, got %v", hit_t)
        testing.expect_value(t, values[2], u32(0))
        testing.expect_value(t, values[3], u32(0))
        gpu.buffer_unmap(readback)
    }
}
