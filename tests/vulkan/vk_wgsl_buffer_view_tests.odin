#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:testing"

@(thread_local)
wgsl_bv_test_errors: int
@(thread_local)
wgsl_bv_test_error_buf: [256]u8
@(thread_local)
wgsl_bv_test_error_len: int
wgsl_bv_test_error_cb :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    u1, u2: rawptr,
) {
    wgsl_bv_test_errors += 1
    n := min(len(message), len(wgsl_bv_test_error_buf))
    for i in 0 ..< n {wgsl_bv_test_error_buf[i] = message[i]}
    wgsl_bv_test_error_len = n
}

@(test)
test_vk_wgsl_buffer_view_semantics :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {return}
    defer gpu.instance_release(instance)
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {return}
    defer gpu.adapter_release(adapter)
    device := gpu.adapter_create_device(adapter, {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = wgsl_bv_test_error_cb},
    })
    if device == nil {return}
    defer gpu.device_release(device)
    wgsl_bv_test_errors = 0

    src := `
requires buffer_view;

struct S {
    a: vec4<u32>,
    b: array<u32, 2>,
}
struct R {
    a: u32,
    b: array<u32>,
}

@group(0) @binding(0) var<storage, read_write> raw: buffer<128>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 24>;
@group(0) @binding(2) var<uniform> ub: buffer<64>;
@group(0) @binding(3) var<storage> dyn_raw: buffer;
var<workgroup> wg: buffer<64>;

fn read_len(p: ptr<storage, buffer, read_write>) -> u32 {
    return bufferLength(p);
}
fn read_sized_len(p: ptr<storage, buffer<128>, read_write>) -> u32 {
    return bufferLength(p);
}
fn wg_len(p: ptr<workgroup, buffer<64>>) -> u32 {
    return bufferLength(p);
}
fn view_len(p: ptr<storage, array<u32>, read_write>) -> u32 {
    return arrayLength(p);
}
fn add_ten(p: ptr<storage, u32, read_write>) {
    *p = *p + 10u;
}
fn sum_word(p: ptr<storage, array<u32>, read_write>, i: u32) -> u32 {
    return p[i];
}
fn uniform_sum(p: ptr<uniform, buffer<64>>) -> u32 {
    let v = bufferView<vec4<u32>>(p, 16);
    let x = *v;
    return x.x + x.y + x.z + x.w + bufferLength(p);
}
fn uniform_len_unsized(p: ptr<uniform, buffer>) -> u32 {
    return bufferLength(p);
}
fn dyn_len(p: ptr<storage, buffer, read>) -> u32 {
    return bufferLength(p);
}

@compute @workgroup_size(1)
fn main() {
    let w1 = bufferView<u32>(&raw, 4);
    *w1 = 7u;
    let v2 = bufferView<vec2<u32>>(&raw, 8);
    *v2 = vec2<u32>(11u, 13u);
    let words = bufferArrayView<array<u32>>(&raw, 16, 32);
    words[0] = 17u;
    words[1] = 47u;
    words[3] = 19u;
    words[7] = 23u;
    let vecs = bufferArrayView<array<vec4<u32>>>(&raw, 48, 32);
    vecs[1] = vec4<u32>(2u, 3u, 5u, 7u);
    let m = bufferView<mat2x2<f32>>(&raw, 80);
    *m = mat2x2<f32>(vec2<f32>(1.0, 2.0), vec2<f32>(3.0, 4.0));
    let sv = bufferView<S>(&raw, 96);
    sv.a = vec4<u32>(1u, 2u, 3u, 4u);
    sv.b[0] = 5u;
    sv.b[1] = 6u;

    let wg1 = bufferView<u32>(&wg, 12);
    *wg1 = 31u;

    out[0] = bufferLength(&raw);
    out[1] = read_len(&raw) + read_sized_len(&raw);
    out[2] = bufferLength(&wg) + wg_len(&wg);
    out[4] = view_len(words);
    add_ten(w1);
    out[5] = *w1;
    let v2val = *v2;
    out[6] = v2val.x + v2val.y;
    out[7] = words[3] + words[7];
    let vv = vecs[1];
    out[8] = vv.x + vv.y + vv.z + vv.w;
    let m2 = *m;
    out[9] = u32(m2[0][0] + m2[0][1] + m2[1][0] + m2[1][1]);
    out[10] = sv.a.x + sv.a.w + sv.b[0] + sv.b[1];
    out[11] = *wg1;
    let elem = &words[2];
    *elem = 29u;
    out[12] = *elem;
    let open_words = bufferView<array<u32>>(&raw, 32);
    out[13] = view_len(open_words);
    out[14] = uniform_sum(&ub);
    out[15] = uniform_len_unsized(&ub);
    out[16] = sum_word(words, 1u);
    let rv = bufferArrayView<R>(&raw, 0, 128);
    out[17] = arrayLength(&rv.b);
    let dyn_off = 4u + 24u;
    let dw = bufferView<u32>(&raw, dyn_off);
    *dw = 41u;
    out[18] = *dw;
    let dyn_index = 2u;
    let di = &words[dyn_index];
    *di = 43u;
    out[19] = words[dyn_index];
    out[20] = bufferLength(&dyn_raw);
    out[21] = dyn_len(&dyn_raw);
    let dv = bufferView<array<u32>>(&dyn_raw, 8);
    out[22] = arrayLength(dv);
}
`
    words, err := gpu.compile_wgsl_to_spirv(src, context.allocator)
    if len(err) > 0 {
        testing.expectf(t, false, "WGSL compile failed: %s", err)
        return
    }
    defer delete(words, context.allocator)

    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_SPIRV{code = words},
    })
    testing.expectf(t, wgsl_bv_test_errors == 0, "after module errs=%d", wgsl_bv_test_errors)
    testing.expect(t, module != {}, "shader module creation failed")
    if module == {} {return}
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_bind_group_layout(device, {
        entries = {
            {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage, min_binding_size = 128},
            },
            {
                binding = 1,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Storage, min_binding_size = 96},
            },
            {
                binding = 2,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Uniform, min_binding_size = 64},
            },
            {
                binding = 3,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Read_Only_Storage, min_binding_size = 4},
            },
        },
    })
    testing.expect(t, layout != {}, "bind group layout creation failed")
    if layout == {} {return}
    defer gpu.bind_group_layout_release(layout)

    pipeline_layout := gpu.device_create_pipeline_layout(device, {
        bind_group_layouts = []gpu.Bind_Group_Layout{layout},
    })
    testing.expectf(t, wgsl_bv_test_errors == 0, "after layout errs=%d", wgsl_bv_test_errors)
    testing.expect(t, pipeline_layout != {}, "pipeline layout creation failed")
    if pipeline_layout == {} {return}
    defer gpu.pipeline_layout_release(pipeline_layout)

    pipeline := gpu.device_create_compute_pipeline(device, {
        layout      = pipeline_layout,
        module      = module,
        entry_point = "main",
    })
    testing.expectf(
        t,
        wgsl_bv_test_errors == 0,
        "after pipeline errs=%d msg=%s",
        wgsl_bv_test_errors,
        string(wgsl_bv_test_error_buf[:wgsl_bv_test_error_len]),
    )
    testing.expect(t, pipeline != {}, "compute pipeline creation failed")
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    raw := gpu.device_create_buffer(device, {
        size  = 128,
        usage = {.Storage, .Copy_Dst, .Copy_Src},
    })
    out := gpu.device_create_buffer(device, {
        size  = 96,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 96,
        usage = {.Map_Read, .Copy_Dst},
    })
    ub := gpu.device_create_buffer(device, {
        size  = 64,
        usage = {.Uniform, .Copy_Dst},
    })
    dyn_buf := gpu.device_create_buffer(device, {
        size  = 128,
        usage = {.Storage, .Copy_Dst},
    })
    if raw == {} || out == {} || readback == {} || ub == {} || dyn_buf == {} {
        testing.expect(t, false, "buffer creation failed")
        return
    }
    defer gpu.buffer_release(raw)
    defer gpu.buffer_release(out)
    defer gpu.buffer_release(readback)
    defer gpu.buffer_release(ub)
    defer gpu.buffer_release(dyn_buf)

    raw_zeros: [128]u8
    out_zeros: [96]u8
    gpu.queue_write_buffer_raw(
        gpu.device_get_queue(device),
        raw,
        0,
        rawptr(&raw_zeros[0]),
        len(raw_zeros),
    )
    gpu.queue_write_buffer_raw(
        gpu.device_get_queue(device),
        out,
        0,
        rawptr(&out_zeros[0]),
        len(out_zeros),
    )
    gpu.queue_write_buffer_raw(
        gpu.device_get_queue(device),
        dyn_buf,
        0,
        rawptr(&raw_zeros[0]),
        len(raw_zeros),
    )
    ub_data := [16]u32{0, 0, 0, 0, 100, 200, 300, 400, 0, 0, 0, 0, 0, 0, 0, 0}
    gpu.queue_write_buffer_raw(
        gpu.device_get_queue(device),
        ub,
        0,
        rawptr(&ub_data[0]),
        uint(size_of(ub_data)),
    )

    bind_group := gpu.device_create_bind_group(device, {
            layout  = layout,
            entries = {
                {binding = 0, resource = gpu.Buffer_Binding{buffer = raw, size = gpu.WHOLE_SIZE}},
                {binding = 1, resource = gpu.Buffer_Binding{buffer = out, size = gpu.WHOLE_SIZE}},
                {binding = 2, resource = gpu.Buffer_Binding{buffer = ub, size = gpu.WHOLE_SIZE}},
                {
                    binding = 3,
                    resource = gpu.Buffer_Binding{buffer = dyn_buf, size = gpu.WHOLE_SIZE},
                },
            },
        })
    testing.expectf(
        t,
        wgsl_bv_test_errors == 0,
        "after bindgroup errs=%d msg=%s",
        wgsl_bv_test_errors,
        string(wgsl_bv_test_error_buf[:wgsl_bv_test_error_len]),
    )
    testing.expect(t, bind_group != {}, "bind group creation failed")
    if bind_group == {} {return}
    defer gpu.bind_group_release(bind_group)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, bind_group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out, 0, readback, 0, 96)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {
        testing.expect(t, false, "command buffer finish failed")
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(gpu.device_get_queue(device), []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_bv_test_errors == 0,
        "after submit errs=%d msg=%s",
        wgsl_bv_test_errors,
        string(wgsl_bv_test_error_buf[:wgsl_bv_test_error_len]),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 96, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 96)
    testing.expect(t, ptr != nil, "readback ptr nil")
    if ptr == nil {return}
    got := cast([^]u32)ptr
    expect := [24]u32 {
        128,
        256,
        128,
        0,
        8,
        17,
        24,
        42,
        17,
        10,
        16,
        31,
        29,
        24,
        1064,
        64,
        47,
        31,
        41,
        43,
        128,
        128,
        30,
        0,
    }
    for want, i in expect {
        testing.expectf(t, got[i] == want, "out[%d] = %d, want %d", i, got[i], want)
    }
}
