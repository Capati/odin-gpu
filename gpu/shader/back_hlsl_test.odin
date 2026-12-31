#+build !js
#+feature dynamic-literals
package shader
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import artifact "artifact"


@(private = "file")
hlsl_features_from_unit :: proc(unit: ^Wgsl_Translation_Unit) -> valid_Features {
    return features_from_unit(unit)
}


@(private = "file")
hlsl_compile_source :: proc(
    t: ^testing.T,
    src: string,
    label: string,
    options := Hlsl_Options{},
) -> (
    result: Hlsl_Result,
    ok: bool,
) {
    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    if !wgsl_parse_ok(&parsed) {
        testing.expectf(t, false, "%s: parse failed: %s", label, parsed.diagnostics[0].message)
        return {}, false
    }
    lowered := lower_module(parsed.unit, src)
    defer lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        testing.expectf(
            t,
            false,
            "%s: lower failed at %d: %s",
            label,
            lowered.diagnostics[0].span.offset,
            lowered.diagnostics[0].message,
        )
        return {}, false
    }
    checked := valid_module(lowered.module, Valid_Options {
            features = hlsl_features_from_unit(parsed.unit),
        })
    defer valid_result_destroy(&checked)
    if !valid_result_ok(&checked) {
        message := len(checked.diagnostics) > 0 ? checked.diagnostics[0].message : "unknown error"
        testing.expectf(t, false, "%s: validation failed: %s", label, message)
        return {}, false
    }
    result = hlsl_compile(lowered.module, options)
    if !hlsl_result_ok(&result) {
        message := len(result.diagnostics) > 0 ? result.diagnostics[0].message : "unknown error"
        testing.expectf(t, false, "%s: HLSL hlsl_compile failed: %s", label, message)
        hlsl_result_destroy(&result)
        return {}, false
    }
    return result, true
}

@(private = "file")
validate_output :: proc(t: ^testing.T, out: Hlsl_Output, options: Hlsl_Options, label: string) -> bool {
    profile := hlsl_profile_name(out.stage, options.shader_model)
    if options.shader_model <= .V5_1 {
        ok, detail := hlsl_validate_hlsl_fxc(out.source, profile, "oda_main")
        testing.expectf(
            t,
            ok,
            "%s: FXC (%s) failed: %s\n--- source ---\n%s",
            label,
            profile,
            detail,
            out.source,
        )
        return ok
    }
    available, ok, detail := hlsl_validate_hlsl_dxc(out.source, profile, "oda_main")
    if !available {
        return true
    }
    testing.expectf(
        t,
        ok,
        "%s: DXC (%s) failed: %s\n--- source ---\n%s",
        label,
        profile,
        detail,
        out.source,
    )
    return ok
}

@(private = "file")
hlsl_expect_unsupported :: proc(
    t: ^testing.T,
    src: string,
    label: string,
    substring: string,
    options := Hlsl_Options{},
) {
    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    if !testing.expectf(t, wgsl_parse_ok(&parsed), "%s: parse failed", label) {
        return
    }
    lowered := lower_module(parsed.unit, src)
    defer lower_result_destroy(&lowered)
    if !testing.expectf(
        t,
        len(lowered.diagnostics) == 0,
        "%s: lower failed: %s",
        label,
        len(lowered.diagnostics) > 0 ? lowered.diagnostics[0].message : "",
    ) {
        return
    }
    checked := valid_module(lowered.module, Valid_Options {
        features = hlsl_features_from_unit(parsed.unit),
    })
    defer valid_result_destroy(&checked)
    if !testing.expectf(
        t,
        valid_result_ok(&checked),
        "%s: validation failed: %s",
        label,
        len(checked.diagnostics) > 0 ? checked.diagnostics[0].message : "",
    ) {
        return
    }
    result := hlsl_compile(lowered.module, options)
    defer hlsl_result_destroy(&result)
    testing.expectf(t, !hlsl_result_ok(&result), "%s: expected HLSL hlsl_compile failure", label)
    if len(result.diagnostics) == 0 {
        return
    }
    diag := result.diagnostics[0]
    testing.expectf(
        t,
        diag.code == "hlsl-unsupported",
        "%s: expected hlsl-unsupported, got '%s': %s",
        label,
        diag.code,
        diag.message,
    )
    testing.expectf(
        t,
        strings.contains(diag.message, substring),
        "%s: expected diagnostic containing '%s', got '%s'",
        label,
        substring,
        diag.message,
    )
}

@(test)
test_hlsl_basic_vertex_fragment :: proc(t: ^testing.T) {
    src := `
struct Uniforms {
    mvp: mat4x4<f32>,
    tint: vec4<f32>,
};

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(1) @binding(0) var tex: texture_2d<f32>;
@group(1) @binding(1) var samp: sampler;

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) uv: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

struct FragmentInput {
    @location(0) uv: vec2<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.position = u.mvp * vec4<f32>(input.position, 1.0);
    output.uv = input.uv;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    var output: FragmentOutput;
    output.color = textureSample(tex, samp, input.uv) * u.tint;
    return output;
}
`
    options := Hlsl_Options{}
    result, ok := hlsl_compile_source(t, src, "basic", options)
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 2)
    if len(result.outputs) != 2 {
        return
    }
    vs := result.outputs[0]
    ps := result.outputs[1]
    testing.expect_value(t, vs.stage, .Vertex)
    testing.expect_value(t, vs.entry_point, "vs_main")
    testing.expect_value(t, ps.stage, .Fragment)
    testing.expect_value(t, ps.entry_point, "fs_main")

    testing.expect(t, strings.contains(vs.source, "cbuffer oda_ubo_0_0 : register(b0)"))
    testing.expect(t, strings.contains(vs.source, "row_major float4x4"))
    testing.expect(t, strings.contains(vs.source, "mul("))
    testing.expect(t, strings.contains(ps.source, "Texture2D<float4>"))
    testing.expect(t, strings.contains(ps.source, "register(t0)"))
    testing.expect(t, strings.contains(ps.source, "SamplerState"))
    testing.expect(t, strings.contains(ps.source, "register(s0)"))
    testing.expect(t, strings.contains(vs.source, "SV_Position"))
    testing.expect(t, strings.contains(vs.source, "TEXCOORD0"))
    testing.expect(t, strings.contains(ps.source, "SV_Target0"))
    testing.expect(t, !strings.contains(vs.source, ", space"))
    testing.expect(t, !strings.contains(ps.source, ", space"))
    vs_meta := vs.metadata
    ps_meta := ps.metadata
    testing.expect_value(t, vs_meta.internal_space, u32(0))
    testing.expect_value(t, vs_meta.internal_register, u32(13))
    testing.expect_value(t, len(vs_meta.bindings), 1)
    if len(vs_meta.bindings) == 1 {
        binding := vs_meta.bindings[0]
        testing.expect_value(t, binding.group, u32(0))
        testing.expect_value(t, binding.binding, u32(0))
        testing.expect_value(t, binding.class, artifact.D3D11_Register_Class.Cbv)
        testing.expect_value(t, binding.space, u32(0))
        testing.expect_value(t, binding.register, u32(0))
        testing.expect_value(t, binding.role, artifact.D3D11_Binding_Role.Default)
    }
    testing.expect_value(t, len(ps_meta.bindings), 3)
    found_ubo, found_tex, found_samp := false, false, false
    for binding in ps_meta.bindings {
        if binding.group == 0 && binding.binding == 0 &&
           binding.class == .Cbv && binding.space == 0 &&
           binding.register == 0 && binding.role == .Default {
            found_ubo = true
        }
        if binding.group == 1 && binding.binding == 0 &&
           binding.class == .Srv && binding.space == 0 &&
           binding.register == 0 && binding.role == .Default {
            found_tex = true
        }
        if binding.group == 1 && binding.binding == 1 &&
           binding.class == .Sampler && binding.space == 0 &&
           binding.register == 0 && binding.role == .Default {
            found_samp = true
        }
    }
    testing.expect(t, found_ubo)
    testing.expect(t, found_tex)
    testing.expect(t, found_samp)
    testing.expect_value(t, len(vs_meta.inputs), 2)
    if len(vs_meta.inputs) == 2 {
        first := vs_meta.inputs[0]
        testing.expect_value(t, first.semantic_name, "TEXCOORD")
        testing.expect_value(t, first.semantic_index, u32(0))
        testing.expect_value(t, first.component_type, artifact.D3D11_Component_Type.Float32)
        testing.expect_value(t, first.mask, u8(7))
        testing.expect_value(t, first.shader_location, u32(0))
        testing.expect_value(t, first.has_shader_location, true)
        second := vs_meta.inputs[1]
        testing.expect_value(t, second.semantic_name, "TEXCOORD")
        testing.expect_value(t, second.semantic_index, u32(1))
        testing.expect_value(t, second.component_type, artifact.D3D11_Component_Type.Float32)
        testing.expect_value(t, second.mask, u8(3))
        testing.expect_value(t, second.shader_location, u32(1))
        testing.expect_value(t, second.has_shader_location, true)
    }
    testing.expect(t, validate_output(t, vs, options, "basic vs"))
    testing.expect(t, validate_output(t, ps, options, "basic ps"))

    single, single_ok := hlsl_compile_source(t, src, "basic fs only", Hlsl_Options{entry_point = "fs_main"})
    if !single_ok {
        return
    }
    defer hlsl_result_destroy(&single)
    testing.expect_value(t, len(single.outputs), 1)
    if len(single.outputs) == 1 {
        testing.expect_value(t, single.outputs[0].stage, .Fragment)
    }
}

@(test)
test_hlsl_compute_atomics_and_workgroup :: proc(t: ^testing.T) {
    src := `
struct Counters {
    add: atomic<u32>,
    max: atomic<u32>,
};

@group(0) @binding(0) var<storage, read_write> counters: Counters;
@group(0) @binding(1) var<storage, read_write> out: array<u32>;
var<workgroup> shared_counter: atomic<u32>;
var<workgroup> values: array<u32, 4>;

@compute @workgroup_size(4)
fn cs_main(@builtin(local_invocation_index) lid: u32) {
    let old = atomicAdd(&counters.add, 1u);
    let mx = atomicMax(&counters.max, old);
    let cx = atomicCompareExchangeWeak(&counters.max, 1u, 2u);
    atomicStore(
        &counters.max,
        cx.old_value + select(0u, 1u, cx.exchanged),
    );
    let loaded = atomicLoad(&counters.add);
    atomicAdd(&shared_counter, 1u);
    values[lid] = loaded + mx;
    workgroupBarrier();
    let v = workgroupUniformLoad(&values[0]);
    let uniform_counter = workgroupUniformLoad(&shared_counter);
    out[lid] = v + uniform_counter + old;
}
`
    options := Hlsl_Options {
        entry_point = "cs_main",
    }
    result, ok := hlsl_compile_source(t, src, "compute atomics", options)
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect_value(t, out.stage, .Compute)
    testing.expect(t, strings.contains(out.source, "[numthreads(4, 1, 1)]"))
    testing.expect(t, strings.contains(out.source, ".InterlockedAdd("))
    testing.expect(t, strings.contains(out.source, ".InterlockedMax("))
    testing.expect(t, strings.contains(out.source, ".InterlockedCompareExchange("))
    testing.expect(t, strings.contains(out.source, ".InterlockedOr("))
    testing.expect(t, strings.contains(out.source, "InterlockedAdd(u_shared_counter"))
    testing.expect(t, strings.contains(out.source, "oda_atomic_"))
    testing.expect(t, strings.contains(out.source, "f_exchanged ="))
    testing.expect(t, strings.contains(out.source, "GroupMemoryBarrierWithGroupSync();"))
    testing.expect(t, strings.contains(out.source, "if (oda_in.oda_in_0 == 0u)"))
    testing.expect(t, strings.contains(out.source, "[loop]\n"))
    testing.expect(t, strings.contains(out.source, "for (uint oda_zero_flat_"))
    testing.expect(t, strings.contains(out.source, "u_values[oda_zero_i_"))
    testing.expect(t, !strings.contains(out.source, "u_values = oda_zero_"))
    testing.expect(t, validate_output(t, out, options, "compute atomics"))

    no_index_src := `
@group(0) @binding(0) var<storage, read_write> out: array<atomic<u32>>;
var<workgroup> counter: atomic<u32>;

@compute @workgroup_size(4)
fn cs_main() {
    let old = atomicAdd(&counter, 1u);
    atomicAdd(&out[0], old);
}
`
    no_index, no_index_ok := hlsl_compile_source(
        t,
        no_index_src,
        "compute synthetic group index",
        Hlsl_Options{entry_point = "cs_main"},
    )
    if !no_index_ok {
        return
    }
    defer hlsl_result_destroy(&no_index)
    testing.expect_value(t, len(no_index.outputs), 1)
    if len(no_index.outputs) == 1 {
        out2 := no_index.outputs[0]
        testing.expect(t, strings.contains(out2.source, "SV_GroupIndex"))
        testing.expect(t, strings.contains(out2.source, "oda_in_group_index"))
        testing.expect(t, strings.contains(out2.source, "oda_in.oda_in_group_index == 0u"))
        testing.expect(
            t,
            validate_output(t, out2, Hlsl_Options{entry_point = "cs_main"}, "compute no index"),
        )
    }
}

@(test)
test_hlsl_immediates :: proc(t: ^testing.T) {
    src := `
enable immediates;

struct Params {
    a: f32,
    c: vec2<f32>,
    m: mat2x2<f32>,
    d: vec4<f32>,
};

var<immediate> params: Params;

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let i = u32(pos.x) % 4u;
    let v = params.a + params.d[i] + params.c.x + params.m[1][0];
    return vec4<f32>(v, params.c.y, params.m[0][1], 1.0);
}
`
    options := Hlsl_Options{}
    result, ok := hlsl_compile_source(t, src, "immediates", options)
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(t, strings.contains(out.source, "uint4 oda_immediate_data[4];"))
    testing.expect(t, strings.contains(out.source, "uint oda_imm_word(uint off)"))
    testing.expect(t, strings.contains(out.source, "oda_imm_word("))
    meta := out.metadata
    testing.expect_value(t, meta.internal_space, u32(0))
    testing.expect_value(t, meta.internal_register, u32(13))
    testing.expect_value(t, meta.has_immediate, true)
    testing.expect_value(t, meta.immediate_space, u32(0))
    testing.expect_value(t, meta.immediate_register, u32(13))
    testing.expect_value(t, meta.immediate_size, u32(48))
    testing.expect(t, validate_output(t, out, options, "immediates"))
}

@(test)
test_hlsl_texture_multiple_samplers :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var linear_samp: sampler;
@group(0) @binding(2) var nearest_samp: sampler;

fn sample_with(t: texture_2d<f32>, s: sampler, uv: vec2<f32>) -> vec4<f32> {
    return textureSample(t, s, uv);
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let uv = pos.xy * 0.001;
    let direct = textureSample(tex, linear_samp, uv);
    return direct + sample_with(tex, nearest_samp, uv);
}
`
    options := Hlsl_Options{}
    result, ok := hlsl_compile_source(t, src, "multiple samplers", options)
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(t, strings.contains(out.source, "Texture2D<float4> u_tex : register(t0)"))
    testing.expect(t, strings.contains(out.source, "SamplerState u_linear_samp : register(s0)"))
    testing.expect(t, strings.contains(out.source, "SamplerState u_nearest_samp : register(s1)"))
    testing.expect(t, strings.contains(out.source, "u_tex.Sample(u_linear_samp,"))
    testing.expect(t, strings.contains(out.source, "u_fn_sample_with(u_tex, u_nearest_samp,"))
    testing.expect(t, validate_output(t, out, options, "multiple samplers"))
}

@(test)
test_hlsl_binding_spaces_and_profiles :: proc(t: ^testing.T) {
    src := `
enable immediates;

struct Uniforms {
    scale: vec4<f32>,
    mvp: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(1) @binding(0) var<storage, read> data: array<vec4<f32>>;
@group(2) @binding(0) var tex: texture_2d<f32>;
@group(2) @binding(1) var samp: sampler;
var<immediate> params: vec4<f32>;

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let sample = textureSample(tex, samp, pos.xy * 0.01);
    let stored = data[u32(pos.x) % 4u];
    return sample + stored + u.scale + params;
}
`
    options := Hlsl_Options {
        binding_spaces = true,
        shader_model   = .V5_1,
        compiler       = .Dxc_2021,
    }
    result, ok := hlsl_compile_source(t, src, "binding spaces", options)
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(t, strings.contains(out.source, "cbuffer oda_ubo_0_0 : register(b0)"))
    testing.expect(
        t,
        strings.contains(out.source, "ByteAddressBuffer u_data : register(t0, space1)"),
    )
    testing.expect(
        t,
        strings.contains(out.source, "Texture2D<float4> u_tex : register(t0, space2)"),
    )
    testing.expect(t, strings.contains(out.source, "SamplerState u_samp : register(s0, space2)"))
    testing.expect(t, strings.contains(out.source, "cbuffer oda_internal : register(b0, space8)"))
    meta := out.metadata
    testing.expect_value(t, meta.internal_space, u32(8))
    testing.expect_value(t, meta.internal_register, u32(0))
    testing.expect_value(t, meta.has_immediate, true)
    testing.expect_value(t, meta.immediate_space, u32(8))
    testing.expect_value(t, meta.immediate_register, u32(0))
    testing.expect_value(t, meta.immediate_size, u32(16))
    testing.expect_value(t, len(meta.resources), 4)
    if len(meta.resources) == 4 {
        found_b, found_t1, found_t2, found_s := false, false, false, false
        for resource in meta.resources {
            if resource.class == .Cbv && resource.space == 0 &&
               resource.register == 0 {
                found_b = true
            } else if resource.class == .Srv && resource.space == 1 &&
                      resource.register == 0 {
                found_t1 = true
            } else if resource.class == .Srv && resource.space == 2 &&
                      resource.register == 0 {
                found_t2 = true
            } else if resource.class == .Sampler && resource.space == 2 &&
                      resource.register == 0 {
                found_s = true
            }
        }
        testing.expect(t, found_b)
        testing.expect(t, found_t1)
        testing.expect(t, found_t2)
        testing.expect(t, found_s)
    }
    testing.expect_value(t, len(meta.bindings), 4)
    if len(meta.bindings) == 4 {
        found_b, found_t1, found_t2, found_s := false, false, false, false
        for binding in meta.bindings {
            if binding.group == 0 && binding.binding == 0 &&
               binding.class == .Cbv && binding.space == 0 &&
               binding.register == 0 && binding.role == .Default {
                found_b = true
            } else if binding.group == 1 && binding.binding == 0 &&
                      binding.class == .Srv && binding.space == 1 &&
                      binding.register == 0 && binding.role == .Default {
                found_t1 = true
            } else if binding.group == 2 && binding.binding == 0 &&
                      binding.class == .Srv && binding.space == 2 &&
                      binding.register == 0 && binding.role == .Default {
                found_t2 = true
            } else if binding.group == 2 && binding.binding == 1 &&
                      binding.class == .Sampler && binding.space == 2 &&
                      binding.register == 0 && binding.role == .Default {
                found_s = true
            }
        }
        testing.expect(t, found_b)
        testing.expect(t, found_t1)
        testing.expect(t, found_t2)
        testing.expect(t, found_s)
    }
    testing.expect(t, validate_output(t, out, options, "binding spaces"))

    custom := Hlsl_Options {
        binding_spaces    = true,
        shader_model      = .V6_0,
        compiler          = .Dxc_2021,
        max_bind_groups   = 5,
        internal_space    = 12,
        internal_register = 3,
    }
    custom_result, custom_ok := hlsl_compile_source(t, src, "binding spaces custom", custom)
    if !custom_ok {
        return
    }
    defer hlsl_result_destroy(&custom_result)
    if len(custom_result.outputs) == 1 {
        out2 := custom_result.outputs[0]
        testing.expect(t, strings.contains(out2.source, "register(b3, space12)"))
        meta2 := out2.metadata
        testing.expect_value(t, meta2.internal_space, u32(12))
        testing.expect_value(t, meta2.internal_register, u32(3))
        testing.expect_value(t, meta2.has_immediate, true)
        testing.expect_value(t, meta2.immediate_space, u32(12))
        testing.expect_value(t, meta2.immediate_register, u32(3))
        testing.expect_value(t, meta2.immediate_size, u32(16))
        testing.expect(t, validate_output(t, out2, custom, "binding spaces custom"))
    }
}

@(test)
test_hlsl_explicit_binding_map :: proc(t: ^testing.T) {
    src := `
struct Uniforms { scale: vec4<f32> };
@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read_write> data: array<f32>;
@compute @workgroup_size(1)
fn cs_main() {
    data[0] = u.scale.x;
}
`
    mapping := map[Ir_Resource_Binding]Hlsl_Binding_Target {
        {group = 0, binding = 0} = {space = 2, register = 5},
        {group = 0, binding = 1} = {space = 3, register = 1},
    }
    defer delete(mapping)
    options := Hlsl_Options {
        binding_spaces = true,
        shader_model   = .V6_0,
        compiler       = .Dxc_2021,
        binding_map    = mapping,
    }
    result, ok := hlsl_compile_source(t, src, "binding map spaced", options)
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 1 {
        out := result.outputs[0]
        testing.expect(t, strings.contains(out.source, "register(b5, space2)"))
        testing.expect(t, strings.contains(out.source, "register(u1, space3)"))
        meta := out.metadata
        testing.expect_value(t, len(meta.resources), 2)
        if len(meta.resources) == 2 {
            found_b, found_u := false, false
            for resource in meta.resources {
                if resource.class == .Cbv && resource.space == 2 &&
                   resource.register == 5 {
                    found_b = true
                } else if resource.class == .Uav && resource.space == 3 &&
                          resource.register == 1 {
                    found_u = true
                }
            }
            testing.expect(t, found_b)
            testing.expect(t, found_u)
        }
        testing.expect_value(t, len(meta.bindings), 2)
        if len(meta.bindings) == 2 {
            found_b, found_u := false, false
            for binding in meta.bindings {
                if binding.group == 0 && binding.binding == 0 &&
                   binding.class == .Cbv && binding.space == 2 &&
                   binding.register == 5 && binding.role == .Default {
                    found_b = true
                } else if binding.group == 0 && binding.binding == 1 &&
                          binding.class == .Uav && binding.space == 3 &&
                          binding.register == 1 && binding.role == .Default {
                    found_u = true
                }
            }
            testing.expect(t, found_b)
            testing.expect(t, found_u)
        }
        testing.expect(t, validate_output(t, out, options, "binding map spaced"))
    }

    flat_src := `
struct A { x: f32 };
@group(0) @binding(0) var<uniform> a: A;
@group(0) @binding(1) var<uniform> b: A;
@group(0) @binding(2) var<storage, read_write> out: array<f32>;
@compute @workgroup_size(1)
fn cs_main() {
    out[0] = a.x + b.x;
}
`
    flat_mapping := map[Ir_Resource_Binding]Hlsl_Binding_Target {
        {group = 0, binding = 0} = {space = 0, register = 5},
    }
    defer delete(flat_mapping)
    flat_options := Hlsl_Options {
        shader_model = .V5_0,
        compiler     = .Fxc,
        binding_map  = flat_mapping,
    }
    flat_result, flat_ok := hlsl_compile_source(t, flat_src, "binding map flat", flat_options)
    if !flat_ok {
        return
    }
    defer hlsl_result_destroy(&flat_result)
    if len(flat_result.outputs) == 1 {
        out := flat_result.outputs[0]
        testing.expect(t, strings.contains(out.source, "register(b5)"))
        testing.expect(t, strings.contains(out.source, "register(b0)"))
        meta := out.metadata
        testing.expect_value(t, len(meta.bindings), 3)
        if len(meta.bindings) == 3 {
            found_first, found_second, found_storage := false, false, false
            for binding in meta.bindings {
                if binding.group == 0 && binding.binding == 0 &&
                   binding.class == .Cbv && binding.space == 0 &&
                   binding.register == 5 && binding.role == .Default {
                    found_first = true
                } else if binding.group == 0 && binding.binding == 1 &&
                          binding.class == .Cbv && binding.space == 0 &&
                          binding.register == 0 && binding.role == .Default {
                    found_second = true
                } else if binding.group == 0 && binding.binding == 2 &&
                          binding.class == .Uav && binding.space == 0 &&
                          binding.role == .Default {
                    found_storage = true
                }
            }
            testing.expect(t, found_first)
            testing.expect(t, found_second)
            testing.expect(t, found_storage)
        }
        testing.expect(t, validate_output(t, out, flat_options, "binding map flat"))
    }

    collision := map[Ir_Resource_Binding]Hlsl_Binding_Target {
        {group = 0, binding = 0} = {space = 2, register = 5},
        {group = 0, binding = 1} = {space = 2, register = 5},
    }
    defer delete(collision)
    hlsl_expect_unsupported(t, flat_src, "binding map collision", "binding map", Hlsl_Options {
        binding_spaces = true,
        shader_model   = .V6_0,
        compiler       = .Dxc_2021,
        binding_map    = collision,
    })
}

@(test)
test_hlsl_packed_4x8_integer_dot_product :: proc(t: ^testing.T) {
    src := `
enable packed_4x8_integer_dot_product;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn cs_main(@builtin(local_invocation_index) lid: u32) {
    let a = pack4xI8(vec4<i32>(i32(lid), -200, 200, 0));
    let ac = pack4xI8Clamp(vec4<i32>(i32(lid), -200, 200, 0));
    let b = pack4xU8(vec4<u32>(lid, 300u, 2u, 3u));
    let bc = pack4xU8Clamp(vec4<u32>(lid, 300u, 2u, 3u));
    let s = unpack4xI8(a);
    let u = unpack4xU8(bc);
    out[0] = dot4U8Packed(a, b);
    out[1] = u32(dot4I8Packed(ac, b));
    out[2] = u32(s.x) + u32(s.y) + u.x + u.y;
    out[3] = u.z + u.w;
}
`
    result, ok := hlsl_compile_source(t, src, "packed 4x8", Hlsl_Options{})
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 1 {
        out := result.outputs[0]
        testing.expect(t, validate_output(t, out, Hlsl_Options{}, "packed 4x8"))
    }
}

@(test)
test_hlsl_rejects_unsupported_features :: proc(t: ^testing.T) {
    hlsl_expect_unsupported(
        t,
        `
enable f16;
var<private> h: f16;
@fragment fn fs_main() -> @location(0) vec4<f32> { return vec4<f32>(f32(h)); }
`,
        "f16",
        "f16",
    )
    hlsl_expect_unsupported(
        t,
        `
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: u32;
@compute @workgroup_size(1)
fn cs_main() {
    out = subgroupAdd(1u) + subgroupBroadcastFirst(1u);
}
`,
        "subgroup operations",
        "subgroup operations",
    )
    hlsl_expect_unsupported(
        t,
        `
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: vec4<u32>;
@compute @workgroup_size(1)
fn cs_main() {
    out = subgroupBallot(true);
}
`,
        "subgroup ballot",
        "subgroup operations",
    )
    hlsl_expect_unsupported(
        t,
        `
enable subgroups;
@fragment
fn fs_main(@builtin(subgroup_size) size: u32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(size));
}
`,
        "subgroup builtin",
        "subgroup builtins",
    )
    hlsl_expect_unsupported(
        t,
        `
enable subgroups;
@compute @workgroup_size(1)
fn cs_main() {
    subgroupBarrier();
}
`,
        "subgroup barrier",
        "subgroup barriers",
    )
    hlsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var image: texture_storage_2d<r32uint, atomic>;
@compute @workgroup_size(1)
fn cs_main() {
    textureAtomicAdd(image, vec2<i32>(0), 1u);
}
`,
        "atomic texture",
        "atomic textures",
    )
}

@(private = "file")
hlsl_collect_wgsl_files :: proc(dir: string, out: ^[dynamic]string) {
    infos, err := os.read_all_directory_by_path(dir, context.allocator)
    if err != nil {
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)
    for info in infos {
        if info.type == .Directory {
            hlsl_collect_wgsl_files(info.fullpath, out)
        } else if strings.has_suffix(info.name, ".wgsl") {
            append(out, strings.clone(info.fullpath))
        }
    }
}

@(test)
test_hlsl_nested_arrays :: proc(t: ^testing.T) {
    src := `
struct Uniforms {
    a: array<array<vec4<f32>, 2>, 2>,
    m: array<array<mat4x4<f32>, 2>, 2>,
};
@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read_write> s: array<array<f32, 2>, 3>;
var<workgroup> w: array<array<u32, 2>, 2>;
const C: array<array<f32, 2>, 2> = array<array<f32, 2>, 2>(
    array<f32, 2>(1.0, 2.0),
    array<f32, 2>(3.0, 4.0),
);

@fragment
fn fs_main(@builtin(position) p: vec4<f32>) -> @location(0) vec4<f32> {
    var local = C;
    let arr = array<array<f32, 2>, 2>(
        array<f32, 2>(5.0, 6.0),
        array<f32, 2>(7.0, 8.0),
    );
    return vec4<f32>(
        u.a[1][0].x + arr[0][1] + local[1][0] + s[2][1] + u.m[1][0][2][3],
        p.x,
        0.0,
        1.0,
    );
}

@compute @workgroup_size(1)
fn cs_main() {
    w[1][0] = 3u;
    s[0][1] = f32(w[1][0]);
}
`
    result, ok := hlsl_compile_source(t, src, "nested arrays", Hlsl_Options{})
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 2)
    for out in result.outputs {
        testing.expect(t, strings.contains(out.source, "typedef"))
        testing.expect(t, validate_output(t, out, Hlsl_Options{}, "nested arrays"))
    }
}

@(test)
test_hlsl_scalar_widths :: proc(t: ^testing.T) {
    dxc60 := Hlsl_Options {
        shader_model = .V6_0,
        compiler     = .Dxc_2021,
    }
    dxc62 := Hlsl_Options {
        shader_model = .V6_2,
        compiler     = .Dxc_2021,
    }

    f64_src := `
enable float64;
enable int64;
enable immediates;
struct Params { a: f64, b: f64 };
var<immediate> params: Params;
@group(0) @binding(0) var<storage, read_write> buf: array<f64, 4>;
@compute @workgroup_size(1)
fn cs_main() {
    var x: f64 = buf[0] + 1.5 + params.a + params.b;
    x = x * 2.0;
    buf[1] = x;
    var v = vec2<f64>(x, buf[2]);
    buf[3] = v.x + v.y;
    let bits = bitcast<u64>(x);
    let back = bitcast<f64>(bits);
    buf[0] = back;
}
`
    f64_result, f64_ok := hlsl_compile_source(t, f64_src, "f64", dxc60)
    if !f64_ok {
        return
    }
    defer hlsl_result_destroy(&f64_result)
    testing.expect_value(t, len(f64_result.outputs), 1)
    if len(f64_result.outputs) == 1 {
        out := f64_result.outputs[0]
        testing.expect(t, strings.contains(out.source, "double"))
        testing.expect(t, strings.contains(out.source, "asdouble("))
        testing.expect(t, strings.contains(out.source, "oda_bitcast_f64_u64"))
        testing.expect(t, validate_output(t, out, dxc60, "f64"))
    }

    f64_fxc_src := `
enable float64;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    var x: f64 = 1.5;
    x = x + 2.0;
    return vec4<f32>(f32(x), 0.0, 0.0, 1.0);
}
`
    f64_fxc_result, f64_fxc_ok := hlsl_compile_source(t, f64_fxc_src, "f64 fxc", Hlsl_Options{})
    if !f64_fxc_ok {
        return
    }
    defer hlsl_result_destroy(&f64_fxc_result)
    if len(f64_fxc_result.outputs) == 1 {
        testing.expect(t, validate_output(t, f64_fxc_result.outputs[0], Hlsl_Options{}, "f64 fxc"))
    }

    f64_fxc_storage_src := `
enable float64;
@group(0) @binding(0) var<storage, read_write> buf: array<f64, 4>;
@compute @workgroup_size(1)
fn cs_main() {
    buf[0] = buf[1] + 1.5;
    buf[2] = -buf[3];
}
`
    f64_fxc_storage_result, f64_fxc_storage_ok := hlsl_compile_source(
        t,
        f64_fxc_storage_src,
        "f64 fxc storage",
        Hlsl_Options{},
    )
    if f64_fxc_storage_ok {
        defer hlsl_result_destroy(&f64_fxc_storage_result)
        if len(f64_fxc_storage_result.outputs) == 1 {
            out := f64_fxc_storage_result.outputs[0]
            testing.expect(t, strings.contains(out.source, "asdouble("))
            testing.expect(t, strings.contains(out.source, "asuint("))
            testing.expect(t, validate_output(t, out, Hlsl_Options{}, "f64 fxc storage"))
        }
    }

    f64_wg_ptr_src := `
enable float64;
var<workgroup> wg: array<f64, 4>;
fn swap(p: ptr<workgroup, f64>, v: f64) -> f64 {
    let old = *p;
    *p = v;
    return old;
}
@group(0) @binding(0) var<storage, read_write> out: array<f64, 2>;
@compute @workgroup_size(1)
fn cs_main() {
    out[0] = swap(&wg[1], 2.5) + 1.0;
}
`
    f64_wg_ptr_result, f64_wg_ptr_ok := hlsl_compile_source(
        t,
        f64_wg_ptr_src,
        "f64 workgroup pointer",
        Hlsl_Options{},
    )
    if f64_wg_ptr_ok {
        defer hlsl_result_destroy(&f64_wg_ptr_result)
        testing.expect_value(t, len(f64_wg_ptr_result.outputs), 1)
        if len(f64_wg_ptr_result.outputs) == 1 {
            out := f64_wg_ptr_result.outputs[0]
            testing.expect(t, strings.contains(out.source, "groupshared uint oda_wg_mem["))
            testing.expect(t, strings.contains(out.source, "asdouble(oda_wg_mem["))
            testing.expect(t, validate_output(t, out, Hlsl_Options{}, "f64 workgroup pointer"))
        }
    }

    i64_src := `
enable int64;
@group(0) @binding(0) var<storage, read_write> ibuf: array<i64, 4>;
@group(0) @binding(1) var<storage, read_write> ubuf: array<u64, 4>;
@compute @workgroup_size(1)
fn cs_main() {
    var a: i64 = ibuf[0] + 2;
    var b: u64 = ubuf[1] + 3;
    ibuf[1] = a;
    ubuf[0] = b;
    ubuf[2] = bitcast<u64>(ibuf[2]);
    ibuf[3] = bitcast<i64>(ubuf[3]);
}
`
    i64_result, i64_ok := hlsl_compile_source(t, i64_src, "i64/u64", dxc60)
    if !i64_ok {
        return
    }
    defer hlsl_result_destroy(&i64_result)
    testing.expect_value(t, len(i64_result.outputs), 1)
    if len(i64_result.outputs) == 1 {
        out := i64_result.outputs[0]
        testing.expect(t, strings.contains(out.source, "int64_t"))
        testing.expect(t, strings.contains(out.source, "uint64_t"))
        testing.expect(t, validate_output(t, out, dxc60, "i64/u64"))
    }

    f16_src := `
enable f16;
enable immediates;
struct Params { a: vec2<f16>, b: vec2<f16> };
var<immediate> params: Params;
@group(0) @binding(0) var<storage, read_write> buf: array<f16, 8>;
@compute @workgroup_size(1)
fn cs_main() {
    var h: f16 = buf[0] + f16(1.5) + params.a.x + params.b.y;
    var v = vec2<f16>(h, f16(2.0));
    buf[1] = v.x + v.y;
}
`
    f16_result, f16_ok := hlsl_compile_source(t, f16_src, "f16", dxc62)
    if !f16_ok {
        return
    }
    defer hlsl_result_destroy(&f16_result)
    testing.expect_value(t, len(f16_result.outputs), 1)
    if len(f16_result.outputs) == 1 {
        out := f16_result.outputs[0]
        testing.expect(t, strings.contains(out.source, "half"))
        testing.expect(t, strings.contains(out.source, "asfloat16("))
        testing.expect(t, validate_output(t, out, dxc62, "f16"))
    }

    f16_uniform_src := `
enable f16;
struct Inner {
    a: f16,
    b: vec2<f16>,
    c: f32,
    e: f16,
};
struct U {
    x: f16,
    y: f32,
    @align(16) inner: Inner,
    @align(16) arr: array<Inner, 2>,
    m: mat2x3<f16>,
    m2: mat3x2<f16>,
    tail: f16,
};
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var<uniform> gm: mat2x3<f16>;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(
        f32(u.x) + u.y + f32(u.inner.a) + f32(u.inner.b.x) + u.inner.c + f32(u.inner.e)
        + f32(u.arr[0].a) + f32(u.arr[0].b.y) + u.arr[0].c + f32(u.arr[0].e)
        + f32(u.arr[1].a) + f32(u.arr[1].b.x) + u.arr[1].c + f32(u.arr[1].e)
        + f32(u.m[0][0]) + f32(u.m[1][2]) + f32(u.m2[0][0]) + f32(u.m2[2][1])
        + f32(u.tail) + f32(gm[0][0]) + f32(gm[1][2]),
        0.0, 0.0, 1.0);
}
`
    f16_uniform_result, f16_uniform_ok := hlsl_compile_source(t, f16_uniform_src, "f16 uniform", dxc62)
    if f16_uniform_ok {
        defer hlsl_result_destroy(&f16_uniform_result)
        testing.expect_value(t, len(f16_uniform_result.outputs), 1)
        if len(f16_uniform_result.outputs) == 1 {
            out := f16_uniform_result.outputs[0]
            testing.expect(t, strings.contains(out.source, "half oda_pad_"))
            testing.expect(t, strings.contains(out.source, "oda_blk_mat_f16_"))
            testing.expect(t, strings.contains(out.source, "oda_ublk_from_"))
            testing.expect(t, validate_output(t, out, dxc62, "f16 uniform"))
        }
    }

    f16_wg_ptr_src := `
enable f16;
var<workgroup> wg: array<vec2<f16>, 4>;
fn swap(p: ptr<workgroup, array<vec2<f16>, 4>>, i: u32, v: vec2<f16>) -> vec2<f16> {
    let old = (*p)[i];
    (*p)[i] = v;
    return old;
}
@group(0) @binding(0) var<storage, read_write> out: array<vec2<f16>, 2>;
@compute @workgroup_size(1)
fn cs_main() {
    out[0] = swap(&wg, 1u, vec2<f16>(1.0h, 2.0h));
}
`
    f16_wg_ptr_result, f16_wg_ptr_ok := hlsl_compile_source(
        t,
        f16_wg_ptr_src,
        "f16 workgroup pointer",
        dxc62,
    )
    if f16_wg_ptr_ok {
        defer hlsl_result_destroy(&f16_wg_ptr_result)
        testing.expect_value(t, len(f16_wg_ptr_result.outputs), 1)
        if len(f16_wg_ptr_result.outputs) == 1 {
            out := f16_wg_ptr_result.outputs[0]
            testing.expect(t, strings.contains(out.source, "asfloat16("))
            testing.expect(t, strings.contains(out.source, "asuint16("))
            testing.expect(t, validate_output(t, out, dxc62, "f16 workgroup pointer"))
        }
    }
}

@(test)
test_hlsl_loop_bounding_and_restrict_indexing :: proc(t: ^testing.T) {
    src := `
struct U { a: array<vec4<f32>, 4> };
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var<storage, read_write> out: array<f32>;
var<workgroup> w: array<f32, 4>;

@compute @workgroup_size(1)
fn cs_main(@builtin(global_invocation_id) id: vec3<u32>) {
    var a: array<f32, 4> = array<f32, 4>(1.0, 2.0, 3.0, 4.0);
    var v = vec4<f32>(1.0, 2.0, 3.0, 4.0);
    let i = id.x;
    a[i] = v[i];
    w[i] = a[i] + v[i] + u.a[i].x;
    var n = 0;
    loop {
        n = n + 1;
        if (n >= 3) { break; }
    }
    loop {
        n = n - 1;
        continuing {
            break if n == 0;
        }
    }
    out[0] = f32(n);
}
`
    mapping := map[Ir_Resource_Binding]Hlsl_Binding_Target {
        {group = 0, binding = 0} = {space = 0, register = 0, restrict_indexing = true},
    }
    defer delete(mapping)
    options := Hlsl_Options {
        force_loop_bounding = true,
        restrict_indexing   = true,
        binding_map         = mapping,
    }
    result, ok := hlsl_compile_source(t, src, "loop bounding and restrict", options)
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 1 {
        out := result.outputs[0]
        testing.expect(t, strings.contains(out.source, "uint2 oda_lb_"))
        testing.expect(t, strings.contains(out.source, "all(oda_lb_"))
        testing.expect(t, strings.contains(out.source, "min(uint("))
        testing.expect(t, validate_output(t, out, options, "loop bounding and restrict"))
    }
}

@(test)
test_hlsl_pointer_parameters :: proc(t: ^testing.T) {
    src := `
enable immediates;
struct Imm { p: u32, q: vec2<u32> };
struct U { a: array<vec4<f32>, 2> };
var<immediate> imm: Imm;
@group(0) @binding(0) var<storage, read_write> sbuf: array<u32>;
@group(0) @binding(1) var<storage, read> rbuf: array<u32>;
@group(0) @binding(2) var<storage, read_write> outs: array<u32>;
@group(0) @binding(3) var<storage, read_write> asbuf: array<atomic<u32>>;
@group(0) @binding(4) var<uniform> u: U;
var<workgroup> wg: array<u32, 4>;
var<workgroup> wg_atoms: array<atomic<u32>, 4>;
var<workgroup> wg_imax: atomic<i32>;
var<private> pval: u32;

fn bump(p: ptr<storage, u32, read_write>) {
    *p = *p + 1u;
}
fn fwd(p: ptr<storage, u32, read_write>) {
    bump(p);
}
fn first(p: ptr<storage, u32, read>) -> u32 {
    return *p;
}
fn inc(p: ptr<storage, atomic<u32>, read_write>) -> u32 {
    return atomicAdd(p, 1u);
}
fn wg_read(p: ptr<workgroup, array<u32, 4>>, i: u32) -> u32 {
    return (*p)[i];
}
fn wg_store(p: ptr<workgroup, u32>, v: u32) {
    *p = v;
}
fn wg_atomic_add(p: ptr<workgroup, atomic<u32>>, v: u32) -> u32 {
    return atomicAdd(p, v);
}
fn wg_atomic_loop(p: ptr<workgroup, array<atomic<u32>, 4>>, i: u32) -> u32 {
    return atomicAdd(&(*p)[i], 1u);
}
fn wg_atomic_max(p: ptr<workgroup, atomic<i32>>, v: i32) -> i32 {
    return atomicMax(p, v);
}
fn priv_add(p: ptr<private, u32>) {
    *p = *p + 1u;
}
fn imm_sum(p: ptr<immediate, u32>, q: ptr<immediate, vec2<u32>>) -> u32 {
    return *p + (*q)[0] + (*q)[1];
}
fn ubo_sum(p: ptr<uniform, U>) -> vec4<f32> {
    return (*p).a[0] + (*p).a[1];
}

@compute @workgroup_size(1)
fn cs_main() {
    bump(&sbuf[1]);
    fwd(&sbuf[2]);
    let a = first(&rbuf[0]);
    let b = inc(&asbuf[0]);
    wg_store(&wg[0], a);
    let c = wg_read(&wg, 0u);
    let c1 = wg_atomic_add(&wg_atoms[0], 2u);
    let c2 = wg_atomic_loop(&wg_atoms, 1u);
    let c3 = workgroupUniformLoad(&wg[2]);
    let c4 = wg_atomic_max(&wg_imax, -5);
    priv_add(&pval);
    let d = imm_sum(&imm.p, &imm.q);
    let uv = ubo_sum(&u);
    outs[0] = a + b + c + pval + d + u32(uv.x) + c1 + c2 + c3 + u32(c4);
}
`
    result, ok := hlsl_compile_source(t, src, "pointer parameters", Hlsl_Options{})
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 1 {
        out := result.outputs[0]
        testing.expect(
            t,
            strings.contains(out.source, "RWByteAddressBuffer a_0_p_buf, uint a_0_p_off"),
        )
        testing.expect(
            t,
            strings.contains(out.source, "ByteAddressBuffer a_0_p_buf, uint a_0_p_off"),
        )
        testing.expect(t, strings.contains(out.source, "inout "))
        testing.expect(t, strings.contains(out.source, "in u_struct_U a_0_p"))
        testing.expect(t, strings.contains(out.source, "groupshared uint oda_wg_mem["))
        testing.expect(t, strings.contains(out.source, "InterlockedAdd(oda_wg_mem["))
        testing.expect(t, strings.contains(out.source, "uint a_0_p_off"))
        testing.expect(t, validate_output(t, out, Hlsl_Options{}, "pointer parameters"))
    }
}

@(test)
test_hlsl_nested_matcx2_uniform :: proc(t: ^testing.T) {
    src := `
struct Inner { m: mat2x2<f32>, x: f32, y: f32, z: f32 };
struct Uniforms {
    inner: Inner,
    arr: array<mat2x2<f32>, 2>,
    mats: array<mat4x2<f32>, 2>,
    tail: vec4<f32>,
};
@group(0) @binding(0) var<uniform> u: Uniforms;

fn read_m(p: ptr<uniform, Inner>) -> mat2x2<f32> {
    return (*p).m;
}

@fragment
fn fs_main(@builtin(position) p: vec4<f32>) -> @location(0) vec4<f32> {
    let i = u32(p.x) & 1u;
    let m = read_m(&u.inner);
    let a = m[0].x + m[1].y + u.inner.x;
    let b = u.arr[i][0].x + u.arr[1][1].y;
    let c = u.mats[i][3].x + u.mats[1][1].y;
    return vec4<f32>(a, b, c, u.tail.z);
}
`
    result, ok := hlsl_compile_source(t, src, "nested matCx2", Hlsl_Options{})
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 1 {
        out := result.outputs[0]
        testing.expect(t, strings.contains(out.source, "oda_blk_mat2x2"))
        testing.expect(t, strings.contains(out.source, "oda_ublk_from_"))
        testing.expect(t, validate_output(t, out, Hlsl_Options{}, "nested matCx2"))
    }

    root_array := `
@group(0) @binding(0) var<uniform> u: array<mat2x2<f32>, 2>;
@fragment
fn fs_main(@builtin(position) p: vec4<f32>) -> @location(0) vec4<f32> {
    let i = u32(p.x) & 1u;
    return vec4<f32>(u[i][0].x, u[1][1].y, 0.0, 1.0);
}
`
    root_result, root_ok := hlsl_compile_source(t, root_array, "root matCx2 array", Hlsl_Options{})
    if !root_ok {
        return
    }
    defer hlsl_result_destroy(&root_result)
    if len(root_result.outputs) == 1 {
        testing.expect(
            t,
            validate_output(t, root_result.outputs[0], Hlsl_Options{}, "root matCx2 array"),
        )
    }
}

@(test)
test_hlsl_external_textures :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var ext: texture_external;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var<storage, read_write> outv: array<vec4<f32>, 1>;

fn sample_ext(tex: texture_external, s: sampler, uv: vec2<f32>) -> vec4<f32> {
    return textureSampleBaseClampToEdge(tex, s, uv);
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let a = textureSampleBaseClampToEdge(ext, samp, pos.xy * 0.001);
    let b = sample_ext(ext, samp, pos.xy);
    let c = textureLoad(ext, vec2<i32>(1, 2));
    let sz = textureDimensions(ext);
    return a + b + c + vec4<f32>(f32(sz.x), f32(sz.y), 0.0, 0.0);
}

@compute @workgroup_size(1)
fn cs_main() {
    let c = textureLoad(ext, vec2<i32>(0, 0));
    let sz = textureDimensions(ext);
    outv[0] = c + vec4<f32>(f32(sz.x), 0.0, 0.0, 0.0);
}
`
    result, ok := hlsl_compile_source(t, src, "external textures", Hlsl_Options{})
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 2)
    if len(result.outputs) != 2 {
        return
    }
    fs_out := result.outputs[0]
    testing.expect(t, strings.contains(fs_out.source, "struct oda_external_texture_params"))
    testing.expect(
        t,
        strings.contains(fs_out.source, "Texture2D<float4> u_ext_plane0 : register(t0);"),
    )
    testing.expect(
        t,
        strings.contains(fs_out.source, "Texture2D<float4> u_ext_plane1 : register(t1);"),
    )
    testing.expect(
        t,
        strings.contains(fs_out.source, "Texture2D<float4> u_ext_plane2 : register(t2);"),
    )
    testing.expect(
        t,
        strings.contains(fs_out.source, "cbuffer oda_ext_u_ext_params_cb : register(b0)"),
    )
    testing.expect(t, strings.contains(fs_out.source, "oda_external_texture_sample("))
    testing.expect(t, strings.contains(fs_out.source, "oda_external_texture_load("))
    testing.expect(t, strings.contains(fs_out.source, "oda_external_texture_dimensions("))
    testing.expect(t, strings.contains(fs_out.source, "Texture2D<float4> a_0_tex_plane0"))
    testing.expect(
        t,
        strings.contains(fs_out.source, "oda_external_texture_params a_0_tex_params"),
    )
    fs_meta := fs_out.metadata
    testing.expect_value(t, len(fs_meta.external_textures), 1)
    if len(fs_meta.external_textures) == 1 {
        ext := fs_meta.external_textures[0]
        testing.expect_value(t, ext.group, u32(0))
        testing.expect_value(t, ext.binding, u32(0))
        testing.expect_value(t, ext.planes[0].space, u32(0))
        testing.expect_value(t, ext.planes[0].register, u32(0))
        testing.expect_value(t, ext.planes[1].space, u32(0))
        testing.expect_value(t, ext.planes[1].register, u32(1))
        testing.expect_value(t, ext.planes[2].space, u32(0))
        testing.expect_value(t, ext.planes[2].register, u32(2))
        testing.expect_value(t, ext.params.space, u32(0))
        testing.expect_value(t, ext.params.register, u32(0))
    }
    testing.expect(t, validate_output(t, fs_out, Hlsl_Options{}, "external textures fragment"))
    testing.expect(
        t,
        validate_output(t, result.outputs[1], Hlsl_Options{}, "external textures compute"),
    )

    mapping := map[Ir_Resource_Binding]Hlsl_External_Texture_Target {
        {group = 0, binding = 0} = {
            planes = {
                {space = 2, register = 5},
                {space = 2, register = 6},
                {space = 2, register = 7},
            },
            params = {space = 3, register = 1},
        },
    }
    defer delete(mapping)
    spaced_options := Hlsl_Options {
        entry_point                  = "fs_main",
        binding_spaces               = true,
        shader_model                 = .V6_0,
        compiler                     = .Dxc_2021,
        external_texture_binding_map = mapping,
    }
    spaced, spaced_ok := hlsl_compile_source(t, src, "external textures spaced", spaced_options)
    if !spaced_ok {
        return
    }
    defer hlsl_result_destroy(&spaced)
    if len(spaced.outputs) == 1 {
        out := spaced.outputs[0]
        testing.expect(
            t,
            strings.contains(out.source, "Texture2D<float4> u_ext_plane0 : register(t5, space2);"),
        )
        testing.expect(
            t,
            strings.contains(out.source, "Texture2D<float4> u_ext_plane2 : register(t7, space2);"),
        )
        testing.expect(
            t,
            strings.contains(out.source, "cbuffer oda_ext_u_ext_params_cb : register(b1, space3)"),
        )
        testing.expect_value(t, len(out.metadata.external_textures), 1)
        if len(out.metadata.external_textures) == 1 {
            ext := out.metadata.external_textures[0]
            testing.expect_value(t, ext.group, u32(0))
            testing.expect_value(t, ext.binding, u32(0))
            testing.expect_value(t, ext.planes[0].space, u32(2))
            testing.expect_value(t, ext.planes[0].register, u32(5))
            testing.expect_value(t, ext.planes[1].space, u32(2))
            testing.expect_value(t, ext.planes[1].register, u32(6))
            testing.expect_value(t, ext.planes[2].space, u32(2))
            testing.expect_value(t, ext.planes[2].register, u32(7))
            testing.expect_value(t, ext.params.space, u32(3))
            testing.expect_value(t, ext.params.register, u32(1))
        }
        testing.expect(t, validate_output(t, out, spaced_options, "external textures spaced"))
    }

    collision := map[Ir_Resource_Binding]Hlsl_External_Texture_Target {
        {group = 0, binding = 0} = {
            planes = {
                {space = 2, register = 5},
                {space = 2, register = 5},
                {space = 2, register = 7},
            },
            params = {space = 3, register = 1},
        },
    }
    defer delete(collision)
    hlsl_expect_unsupported(t, src, "external texture binding collision", "binding map", Hlsl_Options {
        entry_point                  = "fs_main",
        binding_spaces               = true,
        shader_model                 = .V6_0,
        compiler                     = .Dxc_2021,
        external_texture_binding_map = collision,
    })
}

@(test)
test_hlsl_compile_examples :: proc(t: ^testing.T) {
    root := strings.concatenate({#directory, "/../../"})
    defer delete(root)
    examples_dir := strings.concatenate({root, "examples"})
    defer delete(examples_dir)

    files: [dynamic]string
    files.allocator = context.allocator
    defer {
        for file in files {
            delete(file)
        }
        delete(files)
    }
    hlsl_collect_wgsl_files(examples_dir, &files)
    if len(files) == 0 {
        testing.expect(t, false, "no example WGSL files found")
        return
    }

    options := Hlsl_Options{}
    compiled_files := 0
    unsupported_files := 0
    outputs := 0
    failures := 0
    for path in files {
        data, err := os.read_entire_file(path, context.allocator)
        if err != nil {
            testing.expectf(t, false, "%s: failed to read", path)
            failures += 1
            continue
        }
        src := string(data)
        parsed := wgsl_parse(src)
        if !wgsl_parse_ok(&parsed) {
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            continue
        }
        lowered := lower_module(parsed.unit, src)
        if len(lowered.diagnostics) > 0 {
            lower_result_destroy(&lowered)
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            continue
        }
        checked := valid_module(lowered.module, Valid_Options {
            features = hlsl_features_from_unit(parsed.unit),
        })
        if !valid_result_ok(&checked) {
            valid_result_destroy(&checked)
            lower_result_destroy(&lowered)
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            continue
        }
        result := hlsl_compile(lowered.module, options)
        if hlsl_result_ok(&result) {
            compiled_files += 1
            for output in result.outputs {
                outputs += 1
                label := fmt.aprintf(
                    "%s:%s",
                    path,
                    output.entry_point,
                    allocator = context.temp_allocator,
                )
                testing.expectf(
                    t,
                    !strings.contains(output.source, ", space"),
                    "%s: flat SM 5.0 output contains a space qualifier",
                    label,
                )
                if !validate_output(t, output, options, label) {
                    failures += 1
                }
            }
        } else {
            code := len(result.diagnostics) > 0 ? result.diagnostics[0].code : ""
            if code != "hlsl-unsupported" {
                message :=
                    len(result.diagnostics) > 0 ? result.diagnostics[0].message : "unknown error"
                testing.expectf(t, false, "%s: unexpected HLSL error: %s", path, message)
                failures += 1
            } else {
                unsupported_files += 1
            }
        }
        hlsl_result_destroy(&result)
        valid_result_destroy(&checked)
        lower_result_destroy(&lowered)
        wgsl_parse_result_destroy(&parsed)
        delete(data)
        if failures >= 10 {
            break
        }
    }
    testing.expectf(
        t,
        compiled_files >= 28,
        "expected at least 28 compatible example shaders, got %d",
        compiled_files,
    )
    testing.expectf(
        t,
        unsupported_files >= 1,
        "expected unsupported example shaders, got %d",
        unsupported_files,
    )
    testing.expectf(t, outputs >= 60, "expected at least 60 compiled entries, got %d", outputs)
    testing.expectf(t, failures == 0, "%d example compilation failures", failures)
}

@(test)
test_hlsl_entry_select_and_memory_tracking :: proc(t: ^testing.T) {
    if !hlsl_validate_hlsl_available() {
        return
    }
    src := `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) color: vec4<f32>,
};
@vertex
fn vs_main(@builtin(vertex_index) vi: u32) -> VSOut {
    var out: VSOut;
    out.pos = vec4<f32>(f32(vi), 0.0, 0.0, 1.0);
    out.color = vec4<f32>(1.0, 0.0, 0.0, 1.0);
    return out;
}
@fragment
fn fs_main(@location(0) color: vec4<f32>) -> @location(0) vec4<f32> {
    return color;
}
`
    result, ok := hlsl_compile_source(t, src, "entry select", Hlsl_Options{})
    if !ok {
        return
    }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 2)
    if len(result.outputs) == 2 {
        testing.expect(t, validate_output(t, result.outputs[0], Hlsl_Options{}, "entry select vs"))
        testing.expect(t, validate_output(t, result.outputs[1], Hlsl_Options{}, "entry select ps"))
    }
    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    lowered := lower_module(parsed.unit, src)
    defer lower_result_destroy(&lowered)
    checked := valid_module(lowered.module, Valid_Options{})
    defer valid_result_destroy(&checked)
    missing := hlsl_compile(lowered.module, Hlsl_Options{entry_point = "nope"})
    defer hlsl_result_destroy(&missing)
    testing.expect(t, !hlsl_result_ok(&missing), "expected missing entry point to fail")
    if len(missing.diagnostics) > 0 {
        testing.expectf(
            t,
            missing.diagnostics[0].code == "hlsl-error",
            "expected hlsl-error for missing entry point, got %s",
            missing.diagnostics[0].code,
        )
    }
}

@(test)
test_hlsl_rejects_f7_extensions :: proc(t: ^testing.T) {
    hlsl_expect_unsupported(
        t,
        `
enable mesh_shader;
@task @workgroup_size(1)
fn ts_main() -> @builtin(mesh_task_size) vec3<u32> {
    return vec3<u32>(1u);
}
`,
        "mesh shader",
        "mesh shaders",
    )
    hlsl_expect_unsupported(
        t,
        `
enable ray_tracing_pipeline;
@group(0) @binding(0) var acc: acceleration_structure;
var<ray_payload> payload: vec4<f32>;
@ray_generation
fn rg_main() {
    payload = vec4<f32>(0.0);
    traceRay(acc, RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)), &payload);
}
`,
        "ray tracing pipeline",
        "ray tracing shaders",
    )
    hlsl_expect_unsupported(
        t,
        `
enable binding_array;
@group(0) @binding(0) var texs: binding_array<texture_2d<f32>, 4>;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return textureLoad(texs[0], vec2<i32>(0, 0), 0);
}
`,
        "binding array",
        "binding arrays",
    )
    hlsl_expect_unsupported(
        t,
        `
enable cooperative_matrix;
@group(0) @binding(0) var<storage, read_write> mem: array<f32>;
@compute @workgroup_size(8, 8, 1)
fn cs_main() {
    var c = coopLoad<coop_mat8x8<f32, C>>(&mem[0]);
    coopStore(c, &mem[0]);
}
`,
        "cooperative matrix",
        "cooperative matrices",
    )
    hlsl_expect_unsupported(
        t,
        `
enable ray_query;
@group(0) @binding(0) var acc: acceleration_structure;
@compute @workgroup_size(1)
fn cs_main() {
    var rq: ray_query;
    rayQueryInitialize(&rq, acc, RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)));
    while (rayQueryProceed(&rq)) {}
}
`,
        "ray query",
        "ray queries",
    )
}


@(test)
test_hlsl_clip_distances_vertex_output :: proc(t: ^testing.T) {
    if !hlsl_validate_hlsl_available() {
        return
    }
    for count in 1 ..= 8 {
        count_text := fmt.aprintf("%d", count, allocator = context.temp_allocator)
        src := strings.concatenate(
            {
                "enable clip_distances;\n",
                "struct VSOut {\n",
                "    @builtin(position) pos: vec4<f32>,\n",
                "    @builtin(clip_distances) clip: array<f32, ",
                count_text,
                ">,\n",
                "};\n",
                "@vertex\n",
                "fn vs_main() -> VSOut {\n",
                "    var out: VSOut;\n",
                "    out.pos = vec4<f32>(0.0, 1.0, 0.0, 1.0);\n",
                "    out.clip[0] = 0.5;\n",
                "    return out;\n",
                "}\n",
            },
            context.temp_allocator,
        )
        label := fmt.aprintf(
            "hlsl clip distances %d",
            count,
            allocator = context.temp_allocator,
        )
        result, ok := hlsl_compile_source(t, src, label, Hlsl_Options{})
        if !ok {
            continue
        }
        defer hlsl_result_destroy(&result)
        testing.expect_value(t, len(result.outputs), 1)
        if len(result.outputs) != 1 {
            continue
        }
        out := result.outputs[0]
        testing.expectf(
            t,
            strings.contains(out.source, "SV_ClipDistance0"),
            "%s: missing SV_ClipDistance0\n%s",
            label,
            out.source,
        )
        testing.expectf(
            t,
            strings.contains(out.source, "oda_out_r_1_clip0 = "),
            "%s: missing clip0 assignment\n%s",
            label,
            out.source,
        )
        chunk0_size := min(count, 4)
        chunk1_size := max(count - 4, 0)
        if chunk0_size == 1 {
            testing.expect(
                t,
                strings.contains(
                    out.source,
                    "float oda_out_r_1_clip0 : SV_ClipDistance0;",
                ),
            )
        } else {
            field := fmt.aprintf(
                "float%d oda_out_r_1_clip0 : SV_ClipDistance0;",
                chunk0_size,
                allocator = context.temp_allocator,
            )
            testing.expectf(
                t,
                strings.contains(out.source, field),
                "%s: missing field '%s'\n%s",
                label,
                field,
                out.source,
            )
        }
        if chunk1_size > 0 {
            testing.expectf(
                t,
                strings.contains(out.source, "SV_ClipDistance1"),
                "%s: missing SV_ClipDistance1\n%s",
                label,
                out.source,
            )
            testing.expectf(
                t,
                strings.contains(out.source, "oda_out_r_1_clip1 = "),
                "%s: missing clip1 assignment\n%s",
                label,
                out.source,
            )
        } else {
            testing.expect(
                t,
                !strings.contains(out.source, "SV_ClipDistance1"),
                "counts <= 4 must not declare SV_ClipDistance1",
            )
        }
        if chunk1_size == 1 {
            testing.expect(
                t,
                strings.contains(
                    out.source,
                    "float oda_out_r_1_clip1 : SV_ClipDistance1;",
                ),
            )
        } else if chunk1_size > 1 {
            field := fmt.aprintf(
                "float%d oda_out_r_1_clip1 : SV_ClipDistance1;",
                chunk1_size,
                allocator = context.temp_allocator,
            )
            testing.expectf(
                t,
                strings.contains(out.source, field),
                "%s: missing field '%s'\n%s",
                label,
                field,
                out.source,
            )
        }
        testing.expect(t, validate_output(t, out, Hlsl_Options{}, label))
    }
}

@(test)
test_hlsl_f8_extensions :: proc(t: ^testing.T) {
    depth_src := `
@fragment
fn fs_less() -> @builtin(frag_depth, less) f32 {
    return 0.25;
}
@fragment
fn fs_greater() -> @builtin(frag_depth, greater) f32 {
    return 0.75;
}
`
    depth_result, depth_ok := hlsl_compile_source(t, depth_src, "f8 fragment depth", Hlsl_Options{})
    if depth_ok {
        defer hlsl_result_destroy(&depth_result)
        testing.expect_value(t, len(depth_result.outputs), 2)
        for out in depth_result.outputs {
            if out.entry_point == "fs_less" {
                testing.expect(t, strings.contains(out.source, "SV_DepthLessEqual"))
            } else {
                testing.expect(t, strings.contains(out.source, "SV_DepthGreaterEqual"))
            }
            testing.expect(t, validate_output(t, out, Hlsl_Options{}, "f8 fragment depth"))
        }
    }

    compute_src := `
@group(0) @binding(0) var<storage, read_write> out: array<u32, 64>;
@group(0) @binding(1) var ro: texture_storage_2d<r8unorm, read>;
@group(0) @binding(2) var rw: texture_storage_2d<rg16float, read_write>;
@compute @workgroup_size(4, 2, 1)
fn cs(
    @builtin(workgroup_index) wi: u32,
    @builtin(global_invocation_index) gi: u32,
) {
    out[gi & 63u] = wi;
    let c = vec2<i32>(i32(wi), i32(gi & 1u));
    let v = textureLoad(ro, c);
    let w = textureLoad(rw, c);
    if gi == 0u {
        textureStore(rw, c, v + w);
    }
    textureBarrier();
}
`
    compute_result, compute_ok := hlsl_compile_source(t, compute_src, "f8 compute features", Hlsl_Options{})
    if compute_ok {
        defer hlsl_result_destroy(&compute_result)
        testing.expect_value(t, len(compute_result.outputs), 1)
        if len(compute_result.outputs) == 1 {
            out := compute_result.outputs[0]
            testing.expect(t, strings.contains(out.source, "SV_GroupID"))
            testing.expect(t, strings.contains(out.source, "SV_GroupIndex"))
            testing.expect(t, strings.contains(out.source, "Texture2D<float> u_ro"))
            testing.expect(t, strings.contains(out.source, "RWTexture2D<float2> u_rw"))
            testing.expect(t, strings.contains(out.source, "DeviceMemoryBarrierWithGroupSync"))
            testing.expect(t, validate_output(t, out, Hlsl_Options{}, "f8 compute features"))
        }
    }

    render_src := `
requires uniform_buffer_standard_layout;
requires texture_and_sampler_let;
requires pointer_composite_access;
requires swizzle_assignment;
requires unrestricted_pointer_parameters;
requires unrestricted_aliasing;
struct U { a: vec3<f32>, b: f32 }
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var tex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
var<private> pg: vec4<f32>;
fn bump(p: ptr<private, vec4<f32>>, q: ptr<function, vec4<f32>>) {
    p.xz = vec2<f32>(1.0, 2.0);
    q.y += 3.0;
}
@fragment
fn fs(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    var v = vec4<f32>(0.0);
    bump(&pg, &v);
    let t = tex;
    let s = samp;
    let c = textureSample(t, s, pos.xy * 0.01);
    return c + v + pg + vec4<f32>(u.a.x + u.b);
}
`
    render_result, render_ok := hlsl_compile_source(t, render_src, "f8 render features", Hlsl_Options{})
    if render_ok {
        defer hlsl_result_destroy(&render_result)
        testing.expect_value(t, len(render_result.outputs), 1)
        if len(render_result.outputs) == 1 {
            out := render_result.outputs[0]
            testing.expect(t, strings.contains(out.source, "bump"))
            testing.expect(t, validate_output(t, out, Hlsl_Options{}, "f8 render features"))
        }
    }

    hlsl_expect_unsupported(
        t,
        `
enable subgroup_size_control;
@compute @workgroup_size(16) @subgroup_size(8)
fn cs() {}
`,
        "f8 subgroup_size_control",
        "subgroup_size",
    )
    hlsl_expect_unsupported(
        t,
        `
enable atomic_vec2u_min_max;
@group(0) @binding(0) var<storage, read_write> a: atomic<vec2<u32>>;
@compute @workgroup_size(1)
fn cs() {
    atomicStoreMin(&a, vec2<u32>(1u, 2u));
}
`,
        "f8 atomic vec2u",
        "atomicStoreMin",
    )
    hlsl_expect_unsupported(
        t,
        `
requires buffer_view;
@group(0) @binding(0) var<storage> b: buffer;
@group(0) @binding(1) var<storage, read_write> out: u32;
@compute @workgroup_size(1)
fn cs() {
    out = *bufferView<u32>(&b, 0);
}
`,
        "f8 buffer view",
        "buffer view",
    )
    hlsl_expect_unsupported(
        t,
        `
enable subgroups;
enable subgroup_id;
@compute @workgroup_size(16)
fn cs(@builtin(subgroup_id) sid: u32) {
    _ = subgroupAdd(sid);
}
`,
        "f8 subgroup id",
        "subgroup",
    )
    hlsl_expect_unsupported(
        t,
        `
requires uniform_buffer_standard_layout;
struct U { a: array<f32, 4>, b: f32 }
@group(0) @binding(0) var<uniform> u: U;
@fragment
fn fs() -> @location(0) vec4<f32> {
    return vec4<f32>(u.a[1] + u.b);
}
`,
        "f8 uniform standard layout",
        "uniform layout mismatch",
    )
}

@(test)
test_hlsl_structured_metadata :: proc(t: ^testing.T) {
    src := `
struct U { c: vec4<f32> };
@group(0) @binding(0) var<uniform> u: U;
struct Out {
    @builtin(position) p: vec4<f32>,
    @location(0) c: vec4<f32>,
};
@vertex fn vs_main(@location(0) pos: vec4<f32>) -> Out {
    var o: Out;
    o.p = pos;
    o.c = u.c;
    return o;
}
`
    result, ok := hlsl_compile_source(t, src, "structured metadata")
    if !ok { return }
    defer hlsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 { return }
    meta := result.outputs[0].metadata
    testing.expect_value(t, len(meta.bindings), 1)
    if len(meta.bindings) == 1 {
        b := meta.bindings[0]
        testing.expect_value(t, b.group, u32(0))
        testing.expect_value(t, b.binding, u32(0))
        testing.expect_value(t, b.class, artifact.D3D11_Register_Class.Cbv)
        testing.expect_value(t, b.space, u32(0))
        testing.expect_value(t, b.register, u32(0))
        testing.expect_value(t, b.role, artifact.D3D11_Binding_Role.Default)
    }
    testing.expect_value(t, len(meta.resources), 1)
    if len(meta.resources) == 1 {
        r := meta.resources[0]
        testing.expect_value(t, r.class, artifact.D3D11_Register_Class.Cbv)
        testing.expect_value(t, r.space, u32(0))
        testing.expect_value(t, r.register, u32(0))
    }
    testing.expect_value(t, len(meta.inputs), 1)
    if len(meta.inputs) == 1 {
        testing.expect_value(t, meta.inputs[0].semantic_name, "TEXCOORD")
        testing.expect_value(t, meta.inputs[0].semantic_index, u32(0))
        testing.expect_value(t, meta.inputs[0].component_type, artifact.D3D11_Component_Type.Float32)
        testing.expect_value(t, meta.inputs[0].mask, u8(0xF))
        testing.expect_value(t, meta.inputs[0].shader_location, u32(0))
        testing.expect_value(t, meta.inputs[0].has_shader_location, true)
    }
    testing.expect_value(t, meta.builtins.uses_vertex_id, false)
    testing.expect_value(t, meta.builtins.uses_instance_id, false)
    testing.expect_value(t, meta.builtins.has_offset_contract, false)
    testing.expect_value(t, meta.internal_space, u32(0))
    testing.expect_value(t, meta.internal_register, u32(13))
    testing.expect_value(t, meta.has_immediate, false)
    testing.expect_value(t, meta.immediate_space, u32(0))
    testing.expect_value(t, meta.immediate_register, u32(0))
    testing.expect_value(t, meta.immediate_size, u32(0))
    testing.expect_value(t, len(meta.external_textures), 0)
}
