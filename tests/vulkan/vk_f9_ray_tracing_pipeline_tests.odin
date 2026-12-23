#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:testing"

@(test)
test_vk_f9_ray_tracing_pipeline_sbt :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(
        t,
        []gpu.Feature_Name{.Ray_Tracing_Pipelines},
    )
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    src := `
enable ray_tracing_pipeline;

struct Payload {
    hit: u32,
    custom: u32,
    instance: u32,
}

var<ray_payload> payload: Payload;
var<incoming_ray_payload> incoming_payload: Payload;

@group(0) @binding(0) var acc: acceleration_structure;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 6>;

@ray_generation
fn ray_gen(@builtin(ray_invocation_id) id: vec3<u32>) {
    var dir = vec3<f32>(0.0, 0.0, 1.0);
    if (id.x == 1u) {
        dir = vec3<f32>(0.0, 1.0, 0.0);
    }
    payload = Payload(0u, 0u, 0u);
    traceRay(
        acc,
        RayDesc(0u, 0xffu, 0.0, 2.0, vec3<f32>(0.25, 0.25, -1.0), dir),
        &payload,
    );
    out[id.x * 3u] = payload.hit;
    out[id.x * 3u + 1u] = payload.custom;
    out[id.x * 3u + 2u] = payload.instance;
}

@miss
@incoming_payload(incoming_payload)
fn miss() {
    incoming_payload.hit = 0u;
    incoming_payload.custom = 0u;
    incoming_payload.instance = 0u;
}

@closest_hit
@incoming_payload(incoming_payload)
fn closest_hit(
    @builtin(instance_custom_data) custom: u32,
    @builtin(instance_index) instance_index: u32,
) {
    incoming_payload.hit = 1u;
    incoming_payload.custom = custom;
    incoming_payload.instance = instance_index;
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "ray tracing pipeline shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_ray_tracing_pipeline(device, {
        label = "ray tracing triangle",
        ray_generation = {module = module, entry_point = "ray_gen"},
        miss = {module = module, entry_point = "miss"},
        intersections = []gpu.Ray_Tracing_Intersection_Descriptor {
            {closest_hit = {module = module, entry_point = "closest_hit"}},
        },
        max_recursion_depth = 1,
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "ray tracing pipeline creation error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.ray_tracing_pipeline_release(pipeline)

    layout := gpu.ray_tracing_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "ray tracing default layout missing")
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
        size  = 24,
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
        "ray tracing bind group error: %s",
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
            blas        = blas,
            transform   = [12]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0},
            custom_data = 42,
            mask        = 0xff,
        },
    }
    tlas_builds := []gpu.Tlas_Build_Entry{{tlas = tlas, instances = instances}}

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_build_acceleration_structures(encoder, blas_builds, tlas_builds)
    pass := gpu.command_encoder_begin_ray_tracing_pass(encoder, {label = "trace"})
    gpu.ray_tracing_pass_set_pipeline(pass, pipeline)
    gpu.ray_tracing_pass_set_bind_group(pass, 0, group)
    gpu.ray_tracing_pass_trace_rays(pass, 2, 1, 1)
    gpu.ray_tracing_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 0, 24)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "ray tracing submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "ray tracing readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 24)
    if ptr != nil {
        values := cast(^[6]u32)ptr
        testing.expect_value(t, values[0], u32(1))
        testing.expect_value(t, values[1], u32(42))
        testing.expect_value(t, values[2], u32(0))
        testing.expect_value(t, values[3], u32(0))
        testing.expect_value(t, values[4], u32(0))
        testing.expect_value(t, values[5], u32(0))
        gpu.buffer_unmap(readback)
    }
}
