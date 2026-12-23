#+build windows
package d3d11_bench

// Direct3D 11 replay-path benchmark.
//
// Build and run with:
//   odin run tests/d3d11_bench
//
// Measures the CPU-side submit/replay cost of the paths hardened for the
// D3D11 backend: multi-draw indirect (fixed and count-buffer variants),
// strip-restart splitting (cache hit and index-rewrite miss), and deferred
// queue_write_buffer_raw uploads.

import "core:fmt"
import "core:time"

import gpu "../../gpu"

BENCH_WGSL_FULLSCREEN_VS :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
};
@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VSOut {
    var corners = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    var out: VSOut;
    out.pos = vec4<f32>(corners[vid], 0.0, 1.0);
    return out;
}
`

BENCH_WGSL_STRIP_RESTART_VS :: `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
};
@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VSOut {
    var corners = array<vec2<f32>, 6>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(-0.5, -1.0),
        vec2<f32>(-1.0, -0.5),
    );
    var out: VSOut;
    out.pos = vec4<f32>(corners[vid % 6u], 0.0, 1.0);
    return out;
}
`

BENCH_WGSL_COLOR_FRAG :: `
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.25, 0.5, 0.75, 1.0);
}
`

BENCH_WGSL_PRNG_FRAG :: `
struct PrngParams {
    seed: vec4<u32>,
};
@group(0) @binding(0) var<uniform> prng: PrngParams;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    let x = prng.seed.x * 1664525u + 1013904223u;
    let r = f32((x >> 16u) & 255u) / 255.0;
    let g = f32((x >> 8u) & 255u) / 255.0;
    let b = f32(x & 255u) / 255.0;
    return vec4<f32>(r, g, b, 1.0);
}
`

Bench_State :: struct {
    device:         gpu.Device,
    queue:          gpu.Queue,
    texture:        gpu.Texture,
    view:           gpu.Texture_View,
    list_pipeline:  gpu.Render_Pipeline,
    strip_pipeline: gpu.Render_Pipeline,
}

bench_make_pipeline :: proc(
    device: gpu.Device,
    vs_source: string,
    ps_source: string,
    topology: gpu.Primitive_Topology,
    strip_index_format: gpu.Index_Format,
) -> gpu.Render_Pipeline {
    vs_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = vs_source},
    })
    if vs_module == {} {
        return {}
    }
    defer gpu.shader_module_release(vs_module)
    ps_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = ps_source},
    })
    if ps_module == {} {
        return {}
    }
    defer gpu.shader_module_release(ps_module)
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = ps_module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    return gpu.device_create_render_pipeline(device, {
        vertex = {module = vs_module, entry_point = "vs_main"},
        fragment = &fragment,
        primitive = {
            topology           = topology,
            strip_index_format = strip_index_format,
            front_face         = .CCW,
            cull_mode          = .None,
            polygon_mode       = .Fill,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
}

bench_encode_indirect :: proc(
    state: ^Bench_State,
    indirect: gpu.Buffer,
    count_buffer: gpu.Buffer,
    count: u32,
    indexed_count: bool,
) -> gpu.Command_Buffer {
    encoder := gpu.device_create_command_encoder(state.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = state.view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, state.list_pipeline)
    if indexed_count {
        gpu.render_pass_multi_draw_indirect_count(pass, indirect, 0, count_buffer, 0, count)
    } else {
        gpu.render_pass_multi_draw_indirect(pass, indirect, 0, count)
    }
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    return cb
}

Uniform_Draw_Mode :: enum {
    Static,
    Same,
    Switch,
    Dynamic,
}

bench_encode_uniform_draws :: proc(
    state: ^Bench_State,
    pipeline: gpu.Render_Pipeline,
    group_a, group_b: gpu.Bind_Group,
    offsets: []u32,
    mode: Uniform_Draw_Mode,
    count: int,
) -> gpu.Command_Buffer {
    encoder := gpu.device_create_command_encoder(state.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = state.view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    if mode == .Static {
        gpu.render_pass_set_bind_group(pass, 0, group_a)
    }
    for i in 0 ..< count {
        switch mode {
        case .Static:
        case .Same:
            gpu.render_pass_set_bind_group(pass, 0, group_a)
        case .Switch:
            group := (i & 1) == 0 ? group_a : group_b
            gpu.render_pass_set_bind_group(pass, 0, group)
        case .Dynamic:
            offset_slice: [1]u32 = {offsets[i % len(offsets)]}
            gpu.render_pass_set_bind_group(pass, 0, group_a, offset_slice[:])
        }
        gpu.render_pass_draw(pass, 3, 1, 0, 0)
    }
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    return cb
}

bench_encode_direct_draws :: proc(state: ^Bench_State, count: int) -> gpu.Command_Buffer {
    encoder := gpu.device_create_command_encoder(state.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = state.view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, state.list_pipeline)
    for _ in 0 ..< count {
        gpu.render_pass_draw(pass, 3, 1, 0, 0)
    }
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    return cb
}

bench_run_uniform_draws :: proc(
    state: ^Bench_State,
    pipeline: gpu.Render_Pipeline,
    group_a, group_b: gpu.Bind_Group,
    offsets: []u32,
    mode: Uniform_Draw_Mode,
    count: int,
    frames: int,
) -> (
    avg_us: f64,
) {
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        cb := bench_encode_uniform_draws(state, pipeline, group_a, group_b, offsets, mode, count)
        start := time.tick_now()
        gpu.queue_submit(state.queue, {cb})
        dt := time.tick_since(start)
        gpu.command_buffer_release(cb)
        gpu.device_poll(state.device, true, nil)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_run_direct_draws :: proc(state: ^Bench_State, count: int, frames: int) -> (avg_us: f64) {
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        cb := bench_encode_direct_draws(state, count)
        start := time.tick_now()
        gpu.queue_submit(state.queue, {cb})
        dt := time.tick_since(start)
        gpu.command_buffer_release(cb)
        gpu.device_poll(state.device, true, nil)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_encode_strip :: proc(
    state: ^Bench_State,
    index_buffer: gpu.Buffer,
    index_count: u32,
) -> gpu.Command_Buffer {
    encoder := gpu.device_create_command_encoder(state.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {
            view = state.view,
            ops = {load = .Clear, store = .Store, clear_value = {0, 0, 0, 1}},
        },
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, state.strip_pipeline)
    gpu.render_pass_set_index_buffer(pass, index_buffer, .Uint16, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw_indexed(pass, index_count, 1, 0, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    return cb
}

bench_encode_clear_passes :: proc(
    device: gpu.Device,
    view: gpu.Texture_View,
    pass_count: int,
    store: gpu.Store_Op,
) -> gpu.Command_Buffer {
    encoder := gpu.device_create_command_encoder(device)
    for _ in 0 ..< pass_count {
        attachments := [1]gpu.Render_Pass_Color_Attachment {
            {
                view = view,
                ops = {load = .Clear, store = store, clear_value = {0, 0, 0, 1}},
            },
        }
        pass := gpu.command_encoder_begin_render_pass(encoder, {
            color_attachments = attachments[:],
        })
        gpu.render_pass_end(pass)
        gpu.render_pass_release(pass)
    }
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    return cb
}

bench_run_discard_passes :: proc(
    state: ^Bench_State,
    store: gpu.Store_Op,
    pass_count: int,
    frames: int,
) -> (
    avg_us: f64,
) {
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        cb := bench_encode_clear_passes(state.device, state.view, pass_count, store)
        start := time.tick_now()
        gpu.queue_submit(state.queue, {cb})
        gpu.command_buffer_release(cb)
        gpu.device_poll(state.device, true, nil)
        dt := time.tick_since(start)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_run_buffer_writes :: proc(
    state: ^Bench_State,
    data: []u8,
    dst: gpu.Buffer,
    frames: int,
) -> f64 {
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        start := time.tick_now()
        gpu.queue_write_buffer_bytes(state.queue, dst, 0, data)
        gpu.queue_submit(state.queue, nil)
        gpu.device_poll(state.device, true, nil)
        dt := time.tick_since(start)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_run_texture_writes :: proc(
    state: ^Bench_State,
    tex: gpu.Texture,
    data: []u8,
    width, height: u32,
    frames: int,
) -> f64 {
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        start := time.tick_now()
        gpu.queue_write_texture(
            state.queue,
            {texture = tex},
            data,
            {bytes_per_row = width * 4, rows_per_image = height},
            {width = width, height = height, depth_or_array_layers = 1},
        )
        gpu.queue_submit(state.queue, nil)
        gpu.device_poll(state.device, true, nil)
        dt := time.tick_since(start)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_encode_clear_buffer :: proc(
    device: gpu.Device,
    buffer: gpu.Buffer,
    offset, size: u64,
) -> gpu.Command_Buffer {
    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_clear_buffer(encoder, buffer, offset, size)
    cb := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    return cb
}

bench_run_texture_readback :: proc(
    state: ^Bench_State,
    src: gpu.Texture,
    dst: gpu.Buffer,
    width, height: u32,
    frames: int,
) -> f64 {
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        encoder := gpu.device_create_command_encoder(state.device)
        gpu.command_encoder_copy_texture_to_buffer(
            encoder,
            gpu.Texel_Copy_Texture_Info{texture = src, aspect = .All},
            gpu.Texel_Copy_Buffer_Info {
                buffer = dst,
                layout = {bytes_per_row = width * 4, rows_per_image = height},
            },
            gpu.Extent_3D{width = width, height = height, depth_or_array_layers = 1},
        )
        cb := gpu.command_encoder_finish(encoder)
        gpu.command_encoder_release(encoder)
        start := time.tick_now()
        gpu.queue_submit(state.queue, {cb})
        gpu.command_buffer_release(cb)
        gpu.device_poll(state.device, true, nil)
        dt := time.tick_since(start)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_run_poll_overhead :: proc(dev: gpu.Device, iterations: int) -> f64 {
    for _ in 0 ..< 64 {
        gpu.device_poll(dev, false, nil)
    }
    start := time.tick_now()
    for _ in 0 ..< iterations {
        gpu.device_poll(dev, false, nil)
    }
    return f64(time.tick_since(start)) / f64(time.Microsecond) / f64(iterations)
}

bench_run_clear_buffer :: proc(
    state: ^Bench_State,
    buffer: gpu.Buffer,
    size: u64,
    frames: int,
) -> f64 {
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        cb := bench_encode_clear_buffer(state.device, buffer, 0, size)
        start := time.tick_now()
        gpu.queue_submit(state.queue, {cb})
        gpu.command_buffer_release(cb)
        gpu.device_poll(state.device, true, nil)
        dt := time.tick_since(start)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_run_map_readback :: proc(
    state: ^Bench_State,
    src, readback: gpu.Buffer,
    size: uint,
    frames: int,
) -> f64 {
    warmup := 4
    total := time.Duration(0)
    sink: u8
    for frame in 0 ..< warmup + frames {
        encoder := gpu.device_create_command_encoder(state.device)
        gpu.command_encoder_copy_buffer_to_buffer(encoder, src, 0, readback, 0, u64(size))
        cb := gpu.command_encoder_finish(encoder)
        gpu.command_encoder_release(encoder)
        start := time.tick_now()
        gpu.queue_submit(state.queue, {cb})
        gpu.command_buffer_release(cb)
        ptr := gpu.buffer_map_sync(readback, .Read, 0, size)
        if ptr != nil {
            bytes := ([^]u8)(ptr)
            sink ~= bytes[0] ~ bytes[size - 1]
            gpu.buffer_unmap(readback)
        }
        dt := time.tick_since(start)
        if frame >= warmup {
            total += dt
        }
    }
    if sink == 0xff {
        fmt.println("unreachable sink value")
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_run_map_write_storage :: proc(
    state: ^Bench_State,
    mapped, dst: gpu.Buffer,
    size: uint,
    frames: int,
) -> f64 {
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        encoder := gpu.device_create_command_encoder(state.device)
        gpu.command_encoder_copy_buffer_to_buffer(encoder, mapped, 0, dst, 0, u64(size))
        cb := gpu.command_encoder_finish(encoder)
        gpu.command_encoder_release(encoder)
        start := time.tick_now()
        ptr := gpu.buffer_map_sync(mapped, .Write, 0, size)
        if ptr != nil {
            bytes := ([^]u8)(ptr)
            bytes[0] = u8(frame)
            bytes[size - 1] = u8(frame * 3)
            gpu.buffer_unmap(mapped)
        }
        gpu.queue_submit(state.queue, {cb})
        gpu.command_buffer_release(cb)
        gpu.device_poll(state.device, true, nil)
        dt := time.tick_since(start)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_run_sync_roundtrip :: proc(dev: gpu.Device, frames: int) -> f64 {
    queue := gpu.device_get_queue(dev)
    defer gpu.queue_release(queue)
    write_buf := gpu.device_create_buffer(dev, {
        usage = {.Copy_Dst},
        size  = 256,
    })
    defer gpu.buffer_destroy(write_buf)
    defer gpu.buffer_release(write_buf)
    data: [256]u8
    warmup := 4
    total := time.Duration(0)
    for frame in 0 ..< warmup + frames {
        start := time.tick_now()
        gpu.queue_write_buffer_bytes(queue, write_buf, 0, data[:])
        gpu.queue_submit(queue, nil)
        gpu.device_poll(dev, true, nil)
        dt := time.tick_since(start)
        if frame >= warmup {
            total += dt
        }
    }
    return f64(total) / f64(time.Microsecond) / f64(frames)
}

bench_maybe_poll :: proc(state: ^Bench_State, wait: bool) {
    if wait {
        gpu.device_poll(state.device, true, nil)
    }
}

main :: proc() {
    instance := gpu.create_instance(context.allocator, {backends = {.DX11}})
    if instance == nil {
        fmt.println("no D3D11 instance available")
        return
    }
    defer gpu.instance_release(instance)
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        fmt.println("no D3D11 adapter available")
        return
    }
    defer gpu.adapter_release(adapter)
    has_mappable_primary := gpu.adapter_has_feature(adapter, .Mappable_Primary_Buffers)
    required_features: [2]gpu.Feature_Name
    required_feature_count := 0
    required_features[required_feature_count] = .Multi_Draw_Indirect_Count
    required_feature_count += 1
    if has_mappable_primary {
        required_features[required_feature_count] = .Mappable_Primary_Buffers
        required_feature_count += 1
    }
    device := gpu.adapter_create_device(adapter, {
        required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        required_features = required_features[:required_feature_count],
    })
    if device == nil {
        fmt.println("failed to create D3D11 device")
        return
    }
    defer gpu.device_release(device)

    state: Bench_State
    state.device = device
    state.queue = gpu.device_get_queue(device)
    defer gpu.queue_release(state.queue)
    state.texture = gpu.device_create_texture(device, {
        size   = {64, 64, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment},
    })
    defer gpu.texture_destroy(state.texture)
    defer gpu.texture_release(state.texture)
    state.view = gpu.texture_create_view(state.texture)
    defer gpu.texture_view_release(state.view)

    state.list_pipeline = bench_make_pipeline(
        device,
        BENCH_WGSL_FULLSCREEN_VS,
        BENCH_WGSL_COLOR_FRAG,
        .Triangle_List,
        .Undefined,
    )
    defer gpu.render_pipeline_release(state.list_pipeline)
    state.strip_pipeline = bench_make_pipeline(
        device,
        BENCH_WGSL_STRIP_RESTART_VS,
        BENCH_WGSL_COLOR_FRAG,
        .Triangle_Strip,
        .Uint16,
    )
    defer gpu.render_pipeline_release(state.strip_pipeline)
    if state.list_pipeline == {} || state.strip_pipeline == {} {
        fmt.println("failed to create benchmark pipelines")
        return
    }

    // --- Multi-draw indirect -------------------------------------------------
    DRAW_COUNT :: 256
    args := make([][4]u32, DRAW_COUNT, context.allocator)
    defer delete(args)
    for i in 0 ..< DRAW_COUNT {
        args[i] = {3, 1, 0, 0}
    }
    indirect := gpu.device_create_buffer(device, {
        usage = {.Indirect, .Copy_Dst},
        size  = u64(DRAW_COUNT) * 16,
    })
    defer gpu.buffer_destroy(indirect)
    defer gpu.buffer_release(indirect)
    gpu.queue_write_buffer_bytes(
        state.queue,
        indirect,
        0,
        (cast([^]u8)raw_data(args))[:DRAW_COUNT * 16],
    )
    count_buffer := gpu.device_create_buffer(device, {
            usage = {.Indirect, .Copy_Dst},
            size  = 4,
        })
    defer gpu.buffer_destroy(count_buffer)
    defer gpu.buffer_release(count_buffer)
    count_value := u32(DRAW_COUNT)
    gpu.queue_write_buffer(
        state.queue,
        count_buffer,
        0,
        rawptr(&count_value),
        uint(size_of(count_value)),
    )

    run_indirect :: proc(
        state: ^Bench_State,
        indirect, count_buffer: gpu.Buffer,
        count: u32,
        indexed_count: bool,
        frames: int,
    ) -> (
        avg_us: f64,
    ) {
        warmup := 4
        total := time.Duration(0)
        for frame in 0 ..< warmup + frames {
            cb := bench_encode_indirect(state, indirect, count_buffer, count, indexed_count)
            start := time.tick_now()
            gpu.queue_submit(state.queue, {cb})
            dt := time.tick_since(start)
            gpu.command_buffer_release(cb)
            bench_maybe_poll(state, true)
            if frame >= warmup {
                total += dt
            }
        }
        return f64(total) / f64(time.Microsecond) / f64(frames)
    }

    multi_us := run_indirect(&state, indirect, count_buffer, DRAW_COUNT, false, 32)
    fmt.printfln("multi_draw_indirect (%d draws): %.1f us/submit", DRAW_COUNT, multi_us)
    if gpu.device_has_feature(device, .Multi_Draw_Indirect_Count) {
        count_us := run_indirect(&state, indirect, count_buffer, DRAW_COUNT, true, 32)
        fmt.printfln("multi_draw_indirect_count (%d draws): %.1f us/submit", DRAW_COUNT, count_us)
    }

    // --- Direct draws and uniform bind groups --------------------------------
    {
        direct_us := bench_run_direct_draws(&state, DRAW_COUNT, 32)
        fmt.printfln("direct_draws (%d draws): %.1f us/submit", DRAW_COUNT, direct_us)

        prng_frag := gpu.device_create_shader_module(device, {
            source = gpu.Shader_Source_WGSL{code = BENCH_WGSL_PRNG_FRAG},
        })
        defer if prng_frag != {} {gpu.shader_module_release(prng_frag)}

        make_uniform_scene :: proc(
            dev: gpu.Device,
            prng_frag: gpu.Shader_Module,
            use_dynamic: bool,
            buffer_size: u64,
        ) -> (
            pipeline: gpu.Render_Pipeline,
            bgl: gpu.Bind_Group_Layout,
            layout: gpu.Pipeline_Layout,
            buffers: [2]gpu.Buffer,
            groups: [2]gpu.Bind_Group,
        ) {
            if prng_frag == {} {
                return
            }
            bgl = gpu.device_create_bind_group_layout(dev, {
                entries = {
                    gpu.Bind_Group_Layout_Entry {
                        binding = 0,
                        visibility = {.Fragment},
                        type = gpu.Buffer_Binding_Layout {
                            type               = .Uniform,
                            has_dynamic_offset = use_dynamic,
                            min_binding_size   = 16,
                        },
                    },
                },
            })
            if bgl == {} {
                return
            }
            layout = gpu.device_create_pipeline_layout(dev, {
                bind_group_layouts = {bgl},
            })
            if layout == {} {
                return
            }
            vs_module := gpu.device_create_shader_module(dev, {
                source = gpu.Shader_Source_WGSL{code = BENCH_WGSL_FULLSCREEN_VS},
            })
            defer if vs_module != {} {gpu.shader_module_release(vs_module)}
            if vs_module == {} {
                return
            }
            targets := [1]gpu.Color_Target_State {
                {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
            }
            fragment := gpu.Fragment_State {
                module      = prng_frag,
                entry_point = "fs_main",
                targets     = targets[:],
            }
            pipeline = gpu.device_create_render_pipeline(dev, {
                layout = layout,
                vertex = {module = vs_module, entry_point = "vs_main"},
                fragment = &fragment,
                multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
            })
            if pipeline == {} {
                return
            }
            for i in 0 ..< 2 {
                buffers[i] = gpu.device_create_buffer(dev, {
                    usage = {.Uniform, .Copy_Dst},
                    size  = buffer_size,
                })
                if buffers[i] == {} {
                    return
                }
                groups[i] = gpu.device_create_bind_group(dev, {
                    layout  = bgl,
                    entries = {
                        gpu.Bind_Group_Entry {
                            binding = 0,
                            resource = gpu.Buffer_Binding {
                                buffer = buffers[i],
                                offset = 0,
                                size   = 16,
                            },
                        },
                    },
                })
                if groups[i] == {} {
                    return
                }
            }
            return
        }

        static_pipeline, static_bgl, static_layout, static_buffers, static_groups :=
            make_uniform_scene(device, prng_frag, false, 256)
        defer {
            if static_pipeline != {} {gpu.render_pipeline_release(static_pipeline)}
            if static_layout != {} {gpu.pipeline_layout_release(static_layout)}
            if static_bgl != {} {gpu.bind_group_layout_release(static_bgl)}
            for grp in static_groups {
                if grp != {} {gpu.bind_group_release(grp)}
            }
            for buf in static_buffers {
                if buf != {} {
                    gpu.buffer_destroy(buf)
                    gpu.buffer_release(buf)
                }
            }
        }
        if static_pipeline != {} && static_groups[0] != {} && static_groups[1] != {} {
            uniform_static_us := bench_run_uniform_draws(
                &state,
                static_pipeline,
                static_groups[0],
                static_groups[1],
                nil,
                .Static,
                DRAW_COUNT,
                32,
            )
            uniform_same_us := bench_run_uniform_draws(
                &state,
                static_pipeline,
                static_groups[0],
                static_groups[1],
                nil,
                .Same,
                DRAW_COUNT,
                32,
            )
            uniform_switch_us := bench_run_uniform_draws(
                &state,
                static_pipeline,
                static_groups[0],
                static_groups[1],
                nil,
                .Switch,
                DRAW_COUNT,
                32,
            )
            fmt.printfln(
                "uniform_draws (%d draws): static=%.1f us/submit, same_bind_group_each_draw=%.1f us/submit, switch_bind_group_each_draw=%.1f us/submit",
                DRAW_COUNT,
                uniform_static_us,
                uniform_same_us,
                uniform_switch_us,
            )
        }

        dynamic_pipeline, dynamic_bgl, dynamic_layout, dynamic_buffers, dynamic_groups :=
            make_uniform_scene(device, prng_frag, true, 256 * 16)
        defer {
            if dynamic_pipeline != {} {gpu.render_pipeline_release(dynamic_pipeline)}
            if dynamic_layout != {} {gpu.pipeline_layout_release(dynamic_layout)}
            if dynamic_bgl != {} {gpu.bind_group_layout_release(dynamic_bgl)}
            for grp in dynamic_groups {
                if grp != {} {gpu.bind_group_release(grp)}
            }
            for buf in dynamic_buffers {
                if buf != {} {
                    gpu.buffer_destroy(buf)
                    gpu.buffer_release(buf)
                }
            }
        }
        if dynamic_pipeline != {} && dynamic_groups[0] != {} {
            offsets := [16]u32{}
            for i in 0 ..< len(offsets) {
                offsets[i] = u32(i) * 256
            }
            uniform_dynamic_us := bench_run_uniform_draws(
                &state,
                dynamic_pipeline,
                dynamic_groups[0],
                dynamic_groups[1],
                offsets[:],
                .Dynamic,
                DRAW_COUNT,
                32,
            )
            fmt.printfln(
                "uniform_draws dynamic offset (%d draws): switch_offset_each_draw=%.1f us/submit",
                DRAW_COUNT,
                uniform_dynamic_us,
            )
        }
    }

    // --- Strip restart splitting --------------------------------------------
    SEGMENTS      :: 64
    STRIP_INDICES :: SEGMENTS * 4
    pattern := [8]u16{0, 1, 2, 0xffff, 3, 4, 5, 0xffff}
    indices := make([]u16, STRIP_INDICES, context.allocator)
    defer delete(indices)
    for i in 0 ..< STRIP_INDICES {
        indices[i] = pattern[i % 8]
    }
    index_buffer := gpu.device_create_buffer(device, {
        usage = {.Index, .Copy_Dst},
        size  = u64(len(indices) * size_of(u16)),
    })
    defer gpu.buffer_destroy(index_buffer)
    defer gpu.buffer_release(index_buffer)
    index_bytes := (cast([^]u8)raw_data(indices))[:len(indices) * size_of(u16)]
    gpu.queue_write_buffer_bytes(state.queue, index_buffer, 0, index_bytes)
    gpu.queue_submit(state.queue, nil)
    gpu.device_poll(device, true, nil)

    strip_frames := 64
    strip_total := time.Duration(0)
    for frame in 0 ..< 4 + strip_frames {
        cb := bench_encode_strip(&state, index_buffer, u32(STRIP_INDICES))
        start := time.tick_now()
        gpu.queue_submit(state.queue, {cb})
        dt := time.tick_since(start)
        gpu.command_buffer_release(cb)
        bench_maybe_poll(&state, true)
        if frame >= 4 {
            strip_total += dt
        }
    }
    fmt.printfln(
        "strip_restart cached (%d segments): %.1f us/submit",
        SEGMENTS,
        f64(strip_total) / f64(time.Microsecond) / f64(strip_frames),
    )

    rewrite_frames := 32
    rewrite_total := time.Duration(0)
    for frame in 0 ..< 4 + rewrite_frames {
        cb := bench_encode_strip(&state, index_buffer, u32(STRIP_INDICES))
        start := time.tick_now()
        gpu.queue_write_buffer_bytes(state.queue, index_buffer, 0, index_bytes)
        gpu.queue_submit(state.queue, {cb})
        dt := time.tick_since(start)
        gpu.command_buffer_release(cb)
        bench_maybe_poll(&state, true)
        if frame >= 4 {
            rewrite_total += dt
        }
    }
    fmt.printfln(
        "strip_restart rewritten (%d segments): %.1f us/frame",
        SEGMENTS,
        f64(rewrite_total) / f64(time.Microsecond) / f64(rewrite_frames),
    )

    // --- Deferred host buffer write -----------------------------------------
    WRITE_BYTES :: 1024 * 1024
    write_data := make([]u8, WRITE_BYTES, context.allocator)
    defer delete(write_data)
    dst := gpu.device_create_buffer(device, {
        usage = {.Copy_Dst, .Copy_Src},
        size  = WRITE_BYTES,
    })
    defer gpu.buffer_destroy(dst)
    defer gpu.buffer_release(dst)
    write_frames := 16
    write_total := time.Duration(0)
    for frame in 0 ..< 4 + write_frames {
        start := time.tick_now()
        gpu.queue_write_buffer_bytes(state.queue, dst, 0, write_data)
        gpu.queue_submit(state.queue, nil)
        dt := time.tick_since(start)
        bench_maybe_poll(&state, true)
        if frame >= 4 {
            write_total += dt
        }
    }
    write_avg_ns := f64(write_total) / f64(write_frames)
    write_avg_us := write_avg_ns / f64(time.Microsecond)
    fmt.printfln(
        "queue_write_buffer (1 MiB): %.1f us/frame, %.2f GiB/s",
        write_avg_us,
        f64(WRITE_BYTES) / (write_avg_ns / 1e9) / (1024 * 1024 * 1024),
    )

    // --- D3D11.1 optional paths ----------------------------------------------
    impl := gpu.d3d11_device_get_impl(device)

    // DiscardView for Store_Op.Discard: compare clear passes with the path
    // off/on on a 1024x1024 attachment, measuring submit+poll frame latency.
    {
        PASSES :: 16
        original := impl.paths.use_discard_view
        defer impl.paths.use_discard_view = original

        discard_tex := gpu.device_create_texture(device, {
                size   = {1024, 1024, 1},
                format = .RGBA8_Unorm,
                usage  = {.Render_Attachment},
            })
        defer gpu.texture_destroy(discard_tex)
        defer gpu.texture_release(discard_tex)
        discard_view := gpu.texture_create_view(discard_tex)
        defer gpu.texture_view_release(discard_view)

        discard_state := state
        discard_state.view = discard_view
        impl.paths.use_discard_view = false
        store_us := bench_run_discard_passes(&discard_state, .Store, PASSES, 16)
        impl.paths.use_discard_view = true
        discard_us := bench_run_discard_passes(&discard_state, .Discard, PASSES, 16)
        fmt.printfln(
            "render_pass_clear_discard (%d passes, 1024x1024): store=%.1f us/frame, discard=%.1f us/frame",
            PASSES,
            store_us,
            discard_us,
        )
    }

    // UpdateSubresource1(D3D11_COPY_DISCARD) on full buffer uploads.
    {
        original := impl.paths.use_update_subresource1_discard
        defer impl.paths.use_update_subresource1_discard = original

        impl.paths.use_update_subresource1_discard = false
        off_us := bench_run_buffer_writes(&state, write_data, dst, 16)
        impl.paths.use_update_subresource1_discard = true
        on_us := bench_run_buffer_writes(&state, write_data, dst, 16)
        fmt.printfln(
            "update_subresource1_discard full buffer (1 MiB): off=%.1f us/frame, on=%.1f us/frame",
            off_us,
            on_us,
        )
    }

    // UpdateSubresource1(D3D11_COPY_DISCARD) on full texture writes.
    {
        original := impl.paths.use_update_subresource1_discard
        defer impl.paths.use_update_subresource1_discard = original

        TEX_W     :: 256
        TEX_H     :: 256
        TEX_PITCH :: TEX_W * 4
        tex_data := make([]u8, TEX_PITCH * TEX_H, context.allocator)
        defer delete(tex_data)
        for i in 0 ..< len(tex_data) {
            tex_data[i] = u8(i * 13)
        }
        upload_tex := gpu.device_create_texture(device, {
            size   = {TEX_W, TEX_H, 1},
            format = .RGBA8_Unorm,
            usage  = {.Copy_Dst, .Render_Attachment},
        })
        defer gpu.texture_destroy(upload_tex)
        defer gpu.texture_release(upload_tex)

        impl.paths.use_update_subresource1_discard = false
        off_us := bench_run_texture_writes(&state, upload_tex, tex_data, TEX_W, TEX_H, 16)
        impl.paths.use_update_subresource1_discard = true
        on_us := bench_run_texture_writes(&state, upload_tex, tex_data, TEX_W, TEX_H, 16)
        fmt.printfln(
            "update_subresource1_discard full texture (256x256 RGBA8): off=%.1f us/frame, on=%.1f us/frame",
            off_us,
            on_us,
        )
    }

    // MapOnDefaultBuffers: unified CPU-mappable + GPU-bindable DEFAULT storage.
    {
        adapter_impl := gpu.d3d11_adapter_get_impl(adapter)
        if adapter_impl.caps.supports_map_on_default_buffer {
            original_paths := impl.paths
            defer impl.paths = original_paths

            READBACK_BYTES :: 1024 * 1024
            map_src := gpu.device_create_buffer(device, {
                    usage = {.Copy_Src, .Copy_Dst},
                    size  = READBACK_BYTES,
                })
            defer gpu.buffer_destroy(map_src)
            defer gpu.buffer_release(map_src)

            impl.paths.use_map_on_default_buffers = false
            impl.paths.mappable_default_map_write = false
            readback_off := gpu.device_create_buffer(device, {
                usage = {.Map_Read, .Copy_Dst},
                size  = READBACK_BYTES,
            })
            impl.paths.use_map_on_default_buffers = true
            impl.paths.mappable_default_map_write = adapter_impl.caps.is_uma
            readback_on := gpu.device_create_buffer(device, {
                usage = {.Map_Read, .Copy_Dst},
                size  = READBACK_BYTES,
            })
            if readback_off != {} && readback_on != {} {
                off_us := bench_run_map_readback(&state, map_src, readback_off, READBACK_BYTES, 16)
                on_us := bench_run_map_readback(&state, map_src, readback_on, READBACK_BYTES, 16)
                fmt.printfln(
                    "map_on_default_buffers readback (1 MiB): off=%.1f us/frame, on=%.1f us/frame",
                    off_us,
                    on_us,
                )
            }
            if readback_off != {} {
                gpu.buffer_destroy(readback_off)
                gpu.buffer_release(readback_off)
            }
            if readback_on != {} {
                gpu.buffer_destroy(readback_on)
                gpu.buffer_release(readback_on)
            }

            if has_mappable_primary {
                WRITE_BYTES :: 256 * 1024
                impl.paths.use_map_on_default_buffers = false
                impl.paths.mappable_default_map_write = false
                write_off := gpu.device_create_buffer(device, {
                    usage = {.Map_Write, .Storage, .Copy_Src},
                    size  = WRITE_BYTES,
                })
                impl.paths.use_map_on_default_buffers = true
                impl.paths.mappable_default_map_write = true
                write_on := gpu.device_create_buffer(device, {
                    usage = {.Map_Write, .Storage, .Copy_Src},
                    size  = WRITE_BYTES,
                })
                write_dst := gpu.device_create_buffer(device, {
                    usage = {.Copy_Dst, .Copy_Src},
                    size  = WRITE_BYTES,
                })
                if write_off != {} && write_on != {} && write_dst != {} {
                    off_us := bench_run_map_write_storage(
                        &state,
                        write_off,
                        write_dst,
                        WRITE_BYTES,
                        16,
                    )
                    on_us := bench_run_map_write_storage(
                        &state,
                        write_on,
                        write_dst,
                        WRITE_BYTES,
                        16,
                    )
                    fmt.printfln(
                        "map_on_default_buffers map_write+storage (256 KiB): off=%.1f us/frame, on=%.1f us/frame",
                        off_us,
                        on_us,
                    )
                }
                if write_off != {} {
                    gpu.buffer_destroy(write_off)
                    gpu.buffer_release(write_off)
                }
                if write_on != {} {
                    gpu.buffer_destroy(write_on)
                    gpu.buffer_release(write_on)
                }
                if write_dst != {} {
                    gpu.buffer_destroy(write_dst)
                    gpu.buffer_release(write_dst)
                }
            }
        }
    }

    // ClearView: RTV render-pass clears and raw-UAV buffer range clears.
    {
        adapter_impl := gpu.d3d11_adapter_get_impl(adapter)
        if adapter_impl.caps.supports_clear_view {
            original_clear := impl.paths.use_clear_view
            original_discard := impl.paths.use_discard_view
            defer {
                impl.paths.use_clear_view = original_clear
                impl.paths.use_discard_view = original_discard
            }

            clear_tex := gpu.device_create_texture(device, {
                size   = {1024, 1024, 1},
                format = .RGBA8_Unorm,
                usage  = {.Render_Attachment},
            })
            clear_view := gpu.texture_create_view(clear_tex)
            if clear_view != {} {
                clear_state := state
                clear_state.view = clear_view
                impl.paths.use_discard_view = false
                impl.paths.use_clear_view = false
                off_us := bench_run_discard_passes(&clear_state, .Store, 16, 16)
                impl.paths.use_clear_view = true
                on_us := bench_run_discard_passes(&clear_state, .Store, 16, 16)
                fmt.printfln(
                    "render_pass_clear_view (16 passes, 1024x1024): off=%.1f us/frame, on=%.1f us/frame",
                    off_us,
                    on_us,
                )
            }
            gpu.texture_view_release(clear_view)
            gpu.texture_destroy(clear_tex)
            gpu.texture_release(clear_tex)

            CLEAR_BYTES :: 1024 * 1024
            clear_buf := gpu.device_create_buffer(device, {
                usage = {.Copy_Dst, .Copy_Src},
                size  = CLEAR_BYTES,
            })
            if clear_buf != {} {
                impl.paths.use_clear_view = false
                buf_off_us := bench_run_clear_buffer(&state, clear_buf, CLEAR_BYTES, 16)
                impl.paths.use_clear_view = true
                buf_on_us := bench_run_clear_buffer(&state, clear_buf, CLEAR_BYTES, 16)
                fmt.printfln(
                    "clear_buffer (1 MiB): off=%.1f us/frame, on=%.1f us/frame",
                    buf_off_us,
                    buf_on_us,
                )
            }
            gpu.buffer_destroy(clear_buf)
            gpu.buffer_release(clear_buf)
        }
    }

    // ReadFromSubresource / WriteToSubresource on copy-only textures.
    {
        adapter_impl := gpu.d3d11_adapter_get_impl(adapter)
        if adapter_impl.caps.supports_map_on_default_texture && impl.d3d_device3 != nil {
            original := impl.paths.use_rw_subresource
            defer impl.paths.use_rw_subresource = original

            TEX_W     :: 256
            TEX_H     :: 256
            TEX_PITCH :: TEX_W * 4
            rw_data := make([]u8, TEX_PITCH * TEX_H, context.allocator)
            defer delete(rw_data)
            for i in 0 ..< len(rw_data) {
                rw_data[i] = u8(i * 17 + 5)
            }

            impl.paths.use_rw_subresource = false
            tex_off := gpu.device_create_texture(device, {
                size   = {TEX_W, TEX_H, 1},
                format = .RGBA8_Unorm,
                usage  = {.Copy_Dst, .Copy_Src},
            })
            impl.paths.use_rw_subresource = true
            tex_on := gpu.device_create_texture(device, {
                size   = {TEX_W, TEX_H, 1},
                format = .RGBA8_Unorm,
                usage  = {.Copy_Dst, .Copy_Src},
            })
            if tex_off != {} && tex_on != {} {
                impl.paths.use_rw_subresource = false
                upload_off_us := bench_run_texture_writes(
                    &state,
                    tex_off,
                    rw_data,
                    TEX_W,
                    TEX_H,
                    16,
                )
                impl.paths.use_rw_subresource = true
                upload_on_us := bench_run_texture_writes(&state, tex_on, rw_data, TEX_W, TEX_H, 16)
                fmt.printfln(
                    "rw_subresource texture upload (256x256 RGBA8): off=%.1f us/frame, on=%.1f us/frame",
                    upload_off_us,
                    upload_on_us,
                )

                read_buf := gpu.device_create_buffer(device, {
                        usage = {.Copy_Dst, .Copy_Src},
                        size  = TEX_PITCH * TEX_H,
                    })
                if read_buf != {} {
                    impl.paths.use_rw_subresource = false
                    read_off_us := bench_run_texture_readback(
                        &state,
                        tex_off,
                        read_buf,
                        TEX_W,
                        TEX_H,
                        16,
                    )
                    impl.paths.use_rw_subresource = true
                    read_on_us := bench_run_texture_readback(
                        &state,
                        tex_on,
                        read_buf,
                        TEX_W,
                        TEX_H,
                        16,
                    )
                    fmt.printfln(
                        "rw_subresource texture readback (256x256 RGBA8): off=%.1f us/frame, on=%.1f us/frame",
                        read_off_us,
                        read_on_us,
                    )
                }
                gpu.buffer_destroy(read_buf)
                gpu.buffer_release(read_buf)
            }
            gpu.texture_destroy(tex_off)
            gpu.texture_release(tex_off)
            gpu.texture_destroy(tex_on)
            gpu.texture_release(tex_on)
        }
    }

    // RegisterDeviceRemovedEvent poll overhead (Win32 event check per poll).
    {
        if impl.d3d_device4 != nil && impl.paths.use_device_removed_event {
            gpu.d3d11_set_path_overrides({device_removed_event = .Force_Off})
            no_event_dev := gpu.adapter_create_device(adapter, {
                required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
            })
            gpu.d3d11_set_path_overrides({})
            defer if no_event_dev != nil {gpu.device_release(no_event_dev)}
            if no_event_dev != nil {
                off_us := bench_run_poll_overhead(no_event_dev, 4096)
                on_us := bench_run_poll_overhead(state.device, 4096)
                fmt.printfln(
                    "device_poll_overhead (RegisterDeviceRemovedEvent): off=%.3f us/poll, on=%.3f us/poll",
                    off_us,
                    on_us,
                )
            }
        }
    }

    // Queue sync mode: monitored fence vs D3D11_QUERY_EVENT roundtrip latency.
    {
        adapter_impl := gpu.d3d11_adapter_get_impl(adapter)
        if adapter_impl.caps.supports_monitored_fence {
            gpu.d3d11_set_path_overrides({sync_mode = .Event_Query})
            event_dev := gpu.adapter_create_device(adapter, {
                required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
            })
            gpu.d3d11_set_path_overrides({sync_mode = .Monitored_Fence})
            fence_dev := gpu.adapter_create_device(adapter, {
                required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
            })
            gpu.d3d11_set_path_overrides({sync_mode = .System_Event})
            system_dev := gpu.adapter_create_device(adapter, {
                required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
            })
            gpu.d3d11_set_path_overrides({})
            defer if event_dev != nil {gpu.device_release(event_dev)}
            defer if fence_dev != nil {gpu.device_release(fence_dev)}
            defer if system_dev != nil {gpu.device_release(system_dev)}
            if event_dev != nil && fence_dev != nil {
                event_impl := gpu.d3d11_device_get_impl(event_dev)
                fence_impl := gpu.d3d11_device_get_impl(fence_dev)
                system_ok := false
                if system_dev != nil {
                    system_impl := gpu.d3d11_device_get_impl(system_dev)
                    system_ok = system_impl.paths.sync_mode == .System_Event
                }
                if event_impl.paths.sync_mode == .Event_Query &&
                   fence_impl.paths.sync_mode == .Monitored_Fence {
                    event_us := bench_run_sync_roundtrip(event_dev, 64)
                    fence_us := bench_run_sync_roundtrip(fence_dev, 64)
                    if system_ok {
                        system_us := bench_run_sync_roundtrip(system_dev, 64)
                        fmt.printfln(
                            "queue_sync_roundtrip: event_query=%.1f us, flush_event=%.1f us, monitored_fence=%.1f us",
                            event_us,
                            system_us,
                            fence_us,
                        )
                    } else {
                        fmt.printfln(
                            "queue_sync_roundtrip: event_query=%.1f us, monitored_fence=%.1f us",
                            event_us,
                            fence_us,
                        )
                    }
                }
            }
        }
    }
}
