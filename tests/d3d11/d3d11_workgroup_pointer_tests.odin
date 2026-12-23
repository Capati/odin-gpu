#+build windows
package d3d11_tests

import "core:testing"

import gpu "../../gpu"

WORKGROUP_POINTER_WGSL :: `
@group(0) @binding(0) var<storage, read_write> out: array<u32, 8>;
var<workgroup> wg_atoms: array<atomic<u32>, 4>;
var<workgroup> wg_values: array<u32, 4>;
var<workgroup> wg_imax: atomic<i32>;

fn atomic_bump(p: ptr<workgroup, atomic<u32>>, v: u32) -> u32 {
    return atomicAdd(p, v);
}
fn array_bump(p: ptr<workgroup, array<atomic<u32>, 4>>, i: u32, v: u32) -> u32 {
    return atomicAdd(&(*p)[i], v);
}
fn store_get(p: ptr<workgroup, array<u32, 4>>, i: u32, v: u32) -> u32 {
    var old: u32 = (*p)[i];
    (*p)[i] = v;
    return old;
}
fn signed_max(p: ptr<workgroup, atomic<i32>>, v: i32) -> i32 {
    return atomicMax(p, v);
}

@compute @workgroup_size(4)
fn cs_main(@builtin(local_invocation_index) lid: u32) {
    let old0 = atomic_bump(&wg_atoms[0], 1u);
    let old1 = array_bump(&wg_atoms, 1u, 2u);
    let prev = store_get(&wg_values, lid, 10u + lid);
    if (lid == 0u) {
        out[4] = u32(signed_max(&wg_imax, -5));
    }
    workgroupBarrier();
    if (lid == 0u) {
        out[5] = u32(signed_max(&wg_imax, -3));
    }
    let v = workgroupUniformLoad(&wg_values[0]);
    out[lid] = old0 + old1 + prev + v;
}
`

@(test)
test_d3d11_workgroup_pointer_atomics :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl workgroup pointer module",
        source = gpu.Shader_Source_WGSL{code = WORKGROUP_POINTER_WGSL},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    bgl := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            gpu.Bind_Group_Layout_Entry {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    testing.expect(t, bgl != {})
    defer gpu.bind_group_layout_release(bgl)
    layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = {bgl},
    })
    testing.expect(t, layout != {})
    defer gpu.pipeline_layout_release(layout)
    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        label       = "wgsl workgroup pointer pipeline",
        layout      = layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    testing.expect_value(t, g_d3d11_test_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    storage := gpu.device_create_buffer(fixture.device, {
        usage = {.Storage, .Copy_Src},
        size  = 64,
    })
    testing.expect(t, storage != {})
    defer gpu.buffer_destroy(storage)
    defer gpu.buffer_release(storage)
    readback := gpu.device_create_buffer(fixture.device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 64,
    })
    testing.expect(t, readback != {})
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)
    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bgl,
        entries = {
            gpu.Bind_Group_Entry {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = storage,
                    offset = 0,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expect(t, group != {})
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(fixture.device, {
        label = "wgsl workgroup pointer encoder",
    })
    pass := gpu.command_encoder_begin_compute_pass(encoder, {
        label = "wgsl workgroup pointer pass",
    })
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage, 0, readback, 0, 64)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 64)
    testing.expect(t, ptr != nil)
    if ptr != nil {
        values := (^[16]u32)(ptr)
        total := values[0] + values[1] + values[2] + values[3]
        testing.expect_value(t, total, u32(58))
        testing.expect_value(t, values[4], u32(0))
        testing.expect_value(t, values[5], u32(0))
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_d3d11_test_errors, 0)
}
