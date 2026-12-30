#+build !js
package shader
import "core:testing"


@(private = "file")
lower_source_for_validation :: proc(t: ^testing.T, src: string) -> Lower_Result {
    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    if !wgsl_parse_ok(&parsed) {
        testing.expectf(t, false, "parse failed: %s", parsed.diagnostics[0].message)
        return {}
    }
    result := lower_module(parsed.unit, src)
    if len(result.diagnostics) > 0 {
        testing.expectf(
            t,
            false,
            "unexpected lowering diagnostics: %s",
            result.diagnostics[0].message,
        )
    }
    return result
}

@(private = "file")
has_code :: proc(result: ^Valid_Result, code: string) -> bool {
    for dg in result.diagnostics {
        if dg.code == code {
            return true
        }
    }
    return false
}

@(private = "file")
expect_code :: proc(
    t: ^testing.T,
    src: string,
    options: Valid_Options,
    code: string,
    loc := #caller_location,
) {
    lowered := lower_source_for_validation(t, src)
    defer lower_result_destroy(&lowered)
    if lowered.module == nil {
        return
    }
    checked := valid_module(lowered.module, options)
    defer valid_result_destroy(&checked)
    if !has_code(&checked, code) {
        testing.expectf(
            t,
            false,
            "expected diagnostic %q, got %d diagnostics",
            code,
            len(checked.diagnostics),
            loc = loc,
        )
    }
}

@(private = "file")
expect_valid :: proc(t: ^testing.T, src: string, options: Valid_Options, loc := #caller_location) {
    lowered := lower_source_for_validation(t, src)
    defer lower_result_destroy(&lowered)
    if lowered.module == nil {
        return
    }
    checked := valid_module(lowered.module, options)
    defer valid_result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        testing.expectf(
            t,
            false,
            "expected module to validate, got: [%s] %s",
            checked.diagnostics[0].code,
            checked.diagnostics[0].message,
            loc = loc,
        )
    }
}

@(test)
test_valid_accepts_valid_module :: proc(t: ^testing.T) {
    src := `
enable f16;

struct Uniforms {
    scale: f32,
    @align(16) offset: vec3<f32>,
    color: vec4<f32>,
}

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(1) @binding(0) var<storage, read_write> out: array<vec4<f32>>;
var<immediate> params: vec4<f32>;
var<workgroup> scratch: array<f32, 4>;

fn helper(x: f32) -> f32 {
    return x * 2.0;
}

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(f32(vid), 0.0, 0.0, 1.0);
}

@fragment
fn fs_main(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
    return u.color * helper(uv.x) + params;
}

@compute @workgroup_size(8, 1, 1)
fn cs_main(@builtin(local_invocation_index) lid: u32) {
    scratch[lid % 4u] = out[0].x;
}
`
    options := Valid_Options {
        features = valid_Features {
            f16                     = true,
            immediates              = true,
            immediate_address_space = true,
        },
    }
    expect_valid(t, src, options)
}

@(test)
test_valid_feature_gating :: proc(t: ^testing.T) {
    f16_src := `
enable f16;
fn f(x: f16) -> f16 {
    return x;
}
`
    expect_code(t, f16_src, {}, "missing-feature")
    expect_valid(t, f16_src, Valid_Options{features = valid_Features{f16 = true}})

    immediate_src := `
var<immediate> params: vec4<f32>;
@compute @workgroup_size(1)
fn main() {
    let x = params;
}
`
    expect_code(t, immediate_src, {}, "missing-feature")
    expect_valid(t, immediate_src, Valid_Options {
        features = valid_Features {
            immediates              = true,
            immediate_address_space = true,
        },
    })
}

@(test)
test_valid_extension_feature_gating :: proc(t: ^testing.T) {
    packed_dot := `
@group(0) @binding(0) var<storage, read_write> out: u32;
@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    out = dot4U8Packed(lid, 3u);
}
`
    expect_code(t, packed_dot, {}, "missing-feature")
    expect_valid(t, packed_dot, Valid_Options {
        features = valid_Features {
            packed_4x8_integer_dot_product = true,
        },
    })

    packed_dot_enable := `
enable packed_4x8_integer_dot_product;
@group(0) @binding(0) var<storage, read_write> out: u32;
@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    out = u32(dot4I8Packed(lid, 3u));
}
`
    expect_valid(t, packed_dot_enable, Valid_Options {
        features = valid_Features {
            packed_4x8_integer_dot_product = true,
        },
    })

    subgroups := `
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: u32;
@compute @workgroup_size(1)
fn main(@builtin(subgroup_invocation_id) lane: u32) {
    out = subgroupAdd(lane) + subgroupShuffleXor(lane, 1u);
    subgroupBarrier();
}
`
    expect_code(t, subgroups, {}, "missing-feature")
    subgroups_options := Valid_Options {
        features = valid_Features{subgroups = true},
    }
    expect_valid(t, subgroups, subgroups_options)

    fragment_builtins := `
enable subgroups;
@fragment
fn fs(
    @builtin(position) pos: vec4<f32>,
    @builtin(subgroup_size) size: u32,
    @builtin(subgroup_invocation_id) lane: u32,
) -> @location(0) vec4<f32> {
    let v = subgroupBroadcastFirst(u32(pos.x) + lane + size);
    return vec4<f32>(f32(v));
}
`
    expect_valid(t, fragment_builtins, subgroups_options)

    compute_builtins := `
enable subgroups;
@compute @workgroup_size(4)
fn cs(
    @builtin(subgroup_id) subgroup_id: u32,
    @builtin(num_subgroups) num_subgroups: u32,
) {
    let total = subgroup_id + num_subgroups;
}
`
    expect_valid(
        t,
        compute_builtins,
        Valid_Options{features = valid_Features{subgroups = true, subgroup_id = true}},
    )

    vertex_subgroup_op := `
enable subgroups;
@vertex
fn vs(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    let sum = subgroupAdd(vid);
    return vec4<f32>(f32(sum));
}
`
    expect_code(t, vertex_subgroup_op, subgroups_options, "invalid-stage-usage")

    vertex_subgroup_builtin := `
enable subgroups;
@vertex
fn vs(@builtin(subgroup_size) size: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(f32(size));
}
`
    expect_code(t, vertex_subgroup_builtin, subgroups_options, "invalid-io-binding")

    fragment_subgroup_id := `
enable subgroups;
@fragment
fn fs(@builtin(subgroup_id) id: u32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(id));
}
`
    expect_code(t, fragment_subgroup_id, subgroups_options, "invalid-io-binding")

    nonuniform_subgroup_barrier := `
enable subgroups;
@compute @workgroup_size(4)
fn cs(@builtin(local_invocation_index) lid: u32) {
    if (lid == 0u) {
        subgroupBarrier();
    }
}
`
    expect_code(t, nonuniform_subgroup_barrier, subgroups_options, "non-uniform-control-flow")
}

@(test)
test_valid_atomic_textures :: proc(t: ^testing.T) {
    valid_src := `
@group(0) @binding(0) var image_u: texture_storage_2d<r32uint, atomic>;
@group(0) @binding(1) var image_s: texture_storage_2d<r32sint, atomic>;
@compute @workgroup_size(1)
fn main() {
    textureAtomicAdd(image_u, vec2<i32>(0), 1u);
    textureAtomicXor(image_s, vec2<i32>(0), 1i);
}
`
    expect_valid(t, valid_src, {})

    bad_format := `
@group(0) @binding(0) var image: texture_storage_2d<rgba8unorm, atomic>;
@compute @workgroup_size(1)
fn main() {
    textureAtomicAdd(image, vec2<i32>(0), 1u);
}
`
    parsed_bad_format := wgsl_parse(bad_format)
    defer wgsl_parse_result_destroy(&parsed_bad_format)
    testing.expect(t, wgsl_parse_ok(&parsed_bad_format))
    lowered_bad_format := lower_module(parsed_bad_format.unit, bad_format)
    defer lower_result_destroy(&lowered_bad_format)
    found_bad_format := false
    for dg in lowered_bad_format.diagnostics {
        if dg.code == "invalid-type" {
            found_bad_format = true
        }
    }
    testing.expect(t, found_bad_format)

    bad_access := `
@group(0) @binding(0) var image: texture_storage_2d<r32uint, write>;
@compute @workgroup_size(1)
fn main() {
    textureAtomicAdd(image, vec2<i32>(0), 1u);
}
`
    parsed := wgsl_parse(bad_access)
    defer wgsl_parse_result_destroy(&parsed)
    testing.expect(t, wgsl_parse_ok(&parsed))
    lowered := lower_module(parsed.unit, bad_access)
    defer lower_result_destroy(&lowered)
    found := false
    for dg in lowered.diagnostics {
        if dg.code == "invalid-argument" {
            found = true
        }
    }
    testing.expect(t, found)

    vertex_atomic := `
@group(0) @binding(0) var image: texture_storage_2d<r32uint, atomic>;
@vertex
fn vs(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    textureAtomicAdd(image, vec2<i32>(0), vid);
    return vec4<f32>(1.0);
}
`
    expect_code(t, vertex_atomic, {}, "invalid-stage-usage")
}

@(test)
test_valid_globals_and_layout :: proc(t: ^testing.T) {
    duplicate_binding := `
@group(0) @binding(0) var<uniform> a: vec4<f32>;
@group(0) @binding(0) var<uniform> b: vec4<f32>;
@fragment
fn main() -> @location(0) vec4<f32> {
    return a + b;
}
`
    expect_code(t, duplicate_binding, {}, "duplicate-binding")

    separate_stages := `
@group(0) @binding(0) var<uniform> a: vec4<f32>;
@group(0) @binding(0) var<uniform> b: vec4<f32>;
@fragment fn fa() -> @location(0) vec4<f32> { return a; }
@fragment fn fb() -> @location(0) vec4<f32> { return b; }
`
    expect_valid(t, separate_stages, {})

    separate_stages_different_types := `
@group(0) @binding(0) var<uniform> a: vec4<f32>;
@group(0) @binding(0) var t: texture_2d<f32>;
@fragment fn fa() -> @location(0) vec4<f32> { return a; }
@fragment fn fb() -> @location(0) vec4<f32> {
    return textureLoad(t, vec2<i32>(0), 0);
}
`
    expect_valid(t, separate_stages_different_types, {})

    bad_array := `
@group(0) @binding(0) var<uniform> u: array<f32, 4>;
`
    expect_code(t, bad_array, {}, "uniform-layout")

    good_array := `
@group(0) @binding(0) var<uniform> u: array<vec4<f32>, 2>;
@compute @workgroup_size(1)
fn main() {
    let x = u[0];
}
`
    expect_valid(t, good_array, {})

    uniform_runtime := `
@group(0) @binding(0) var<uniform> u: array<f32>;
`
    expect_code(t, uniform_runtime, {}, "runtime-array")

    storage_runtime := `
@group(0) @binding(0) var<storage, read_write> s: array<vec4<f32>>;
@compute @workgroup_size(1)
fn main() {
    let x = s[0];
}
`
    expect_valid(t, storage_runtime, {})

    private_atomic := `
var<private> a: atomic<u32>;
`
    expect_code(t, private_atomic, {}, "invalid-address-space")

    workgroup_atomic := `
var<workgroup> a: atomic<u32>;
@compute @workgroup_size(1)
fn main() {
    atomicAdd(&a, 1u);
}
`
    expect_valid(t, workgroup_atomic, {})
}

@(test)
test_valid_overrides_and_limits :: proc(t: ^testing.T) {
    duplicate_id := `
@id(1) override a: f32 = 1.0;
@id(1) override b: f32 = 2.0;
`
    expect_code(t, duplicate_id, {}, "duplicate-override-id")

    huge_id := `
@id(70000) override a: f32 = 1.0;
`
    expect_code(t, huge_id, {}, "override-id-range")

    bad_override_type := `
override a: array<f32, 2>;
`
    expect_code(t, bad_override_type, {}, "invalid-override-type")

    too_large_x := `
@compute @workgroup_size(512)
fn main() {}
`
    expect_code(t, too_large_x, {}, "limit-exceeded")

    too_many_invocations := `
@compute @workgroup_size(16, 16, 2)
fn main() {}
`
    expect_code(t, too_many_invocations, {}, "limit-exceeded")

    small_limit := Valid_Options {
        limits = Valid_Limits {
            max_compute_workgroup_size_x = 8,
        },
    }
    expect_code(t, `
@compute @workgroup_size(16)
fn main() {}
`, small_limit, "limit-exceeded")
}

@(test)
test_valid_entry_points :: proc(t: ^testing.T) {
    duplicate_location := `
@fragment
fn fs_main(@location(0) a: vec4<f32>, @location(0) b: vec4<f32>) -> @location(0) vec4<f32> {
    return a + b;
}
`
    expect_code(t, duplicate_location, {}, "duplicate-io-location")

    compute_location := `
@compute @workgroup_size(1)
fn cs_main(@location(0) x: u32) {}
`
    expect_code(t, compute_location, {}, "invalid-io-binding")

    missing_position := `
@vertex
fn vs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0);
}
`
    expect_code(t, missing_position, {}, "missing-position")

    bad_builtin_type := `
@vertex
fn vs_main(@builtin(vertex_index) vid: i32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(0.0);
}
`
    expect_code(t, bad_builtin_type, {}, "invalid-io-type")

    vertex_early_depth := `
@vertex @early_depth_test(force)
fn vs_main() -> @builtin(position) vec4<f32> {
    return vec4<f32>(0.0);
}
`
    expect_code(t, vertex_early_depth, {}, "invalid-attribute")

    vertex_discard := `
fn helper() {
    discard;
}
@vertex
fn vs_main() -> @builtin(position) vec4<f32> {
    helper();
    return vec4<f32>(0.0);
}
`
    expect_code(t, vertex_discard, {}, "invalid-stage-usage")

    compute_derivative := `
@compute @workgroup_size(1)
fn cs_main(@builtin(local_invocation_index) lid: u32) {
    var x = dpdx(f32(lid));
}
`
    expect_code(t, compute_derivative, {}, "invalid-stage-usage")

    valid_io := `
@fragment
fn fs(@location(0) uv: vec2<f32>, @builtin(front_facing) ff: bool) -> @location(0) vec4<f32> {
    return vec4<f32>(uv, select(0.0, 1.0, ff), 1.0);
}
`
    expect_valid(t, valid_io, {})
}

@(test)
test_valid_interpolation_and_blend :: proc(t: ^testing.T) {
    integral_missing_flat := `
@fragment
fn fs(@location(0) x: i32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(x));
}
`
    expect_code(t, integral_missing_flat, {}, "invalid-io-binding")

    integral_wrong_interp := `
@fragment
fn fs(@location(0) @interpolate(perspective) x: u32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(x));
}
`
    expect_code(t, integral_wrong_interp, {}, "invalid-io-binding")

    integral_flat := `
@fragment
fn fs(@location(0) @interpolate(flat) x: u32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(x));
}
`
    expect_valid(t, integral_flat, {})

    flat_bad_sampling := `
@fragment
fn fs(@location(0) @interpolate(flat, centroid) x: f32) -> @location(0) vec4<f32> {
    return vec4<f32>(x);
}
`
    expect_code(t, flat_bad_sampling, {}, "invalid-io-binding")

    linear_bad_sampling := `
@fragment
fn fs(@location(0) @interpolate(linear, first) x: f32) -> @location(0) vec4<f32> {
    return vec4<f32>(x);
}
`
    expect_code(t, linear_bad_sampling, {}, "invalid-io-binding")

    vertex_integral_output := `
@vertex
fn vs() -> @location(0) u32 {
    return 0u;
}
`
    expect_code(t, vertex_integral_output, {}, "invalid-io-binding")

    bool_location := `
@fragment
fn fs(@location(0) x: bool) -> @location(0) vec4<f32> {
    return vec4<f32>(select(0.0, 1.0, x));
}
`
    expect_code(t, bool_location, {}, "invalid-io-type")

    blend_bad_location := `
@fragment
fn fs() -> @location(1) @blend_src(0) vec4<f32> {
    return vec4<f32>(1.0);
}
`
    expect_code(t, blend_bad_location, {}, "invalid-io-binding")

    blend_bad_index := `
@fragment
fn fs() -> @location(0) @blend_src(2) vec4<f32> {
    return vec4<f32>(1.0);
}
`
    expect_code(t, blend_bad_index, {}, "invalid-io-binding")
}

@(test)
test_valid_stage_usage :: proc(t: ^testing.T) {
    vertex_barrier := `
@vertex
fn vs() -> @builtin(position) vec4<f32> {
    workgroupBarrier();
    return vec4<f32>(0.0);
}
`
    expect_code(t, vertex_barrier, {}, "invalid-stage-usage")

    vertex_atomic := `
@group(0) @binding(0) var<storage, read_write> counter: atomic<u32>;
@vertex
fn vs() -> @builtin(position) vec4<f32> {
    atomicAdd(&counter, 1u);
    return vec4<f32>(0.0);
}
`
    expect_code(t, vertex_atomic, {}, "invalid-stage-usage")

    fragment_uniform_load := `
var<workgroup> data: array<u32, 4>;
@fragment
fn fs() -> @location(0) vec4<f32> {
    let x = workgroupUniformLoad(&data[0]);
    return vec4<f32>(f32(x));
}
`
    expect_code(t, fragment_uniform_load, {}, "invalid-stage-usage")

    vertex_texture_store := `
@group(0) @binding(0) var tex: texture_storage_2d<rgba8unorm, write>;
@vertex
fn vs() -> @builtin(position) vec4<f32> {
    textureStore(tex, vec2<i32>(0, 0), vec4<f32>(1.0));
    return vec4<f32>(0.0);
}
`
    expect_code(t, vertex_texture_store, {}, "invalid-stage-usage")

    vertex_workgroup_access := `
var<workgroup> data: array<f32, 4>;
@vertex
fn vs() -> @builtin(position) vec4<f32> {
    data[0] = 1.0;
    return vec4<f32>(0.0);
}
`
    expect_code(t, vertex_workgroup_access, {}, "invalid-stage-usage")

    vertex_storage_read_write := `
@group(0) @binding(0) var<storage, read_write> buf: array<vec4<f32>>;
@vertex
fn vs() -> @builtin(position) vec4<f32> {
    return buf[0];
}
`
    expect_code(t, vertex_storage_read_write, {}, "invalid-stage-usage")

    read_only_storage_in_vertex := `
@group(0) @binding(0) var<storage, read> buf: array<vec4<f32>>;
@vertex
fn vs() -> @builtin(position) vec4<f32> {
    return buf[0];
}
`
    expect_valid(t, read_only_storage_in_vertex, {})
}

@(test)
test_valid_dropped_expressions :: proc(t: ^testing.T) {
    unused_duplicate_binding := `
@group(0) @binding(0) var<uniform> a: vec4<f32>;
@group(0) @binding(0) var<uniform> b: vec4<f32>;
@fragment
fn fs() -> @location(0) vec4<f32> {
    let unused = a + b;
    return vec4<f32>(1.0);
}
`
    expect_code(t, unused_duplicate_binding, {}, "duplicate-binding")

    unused_derivative_in_compute := `
@compute @workgroup_size(1)
fn cs() {
    let unused = dpdx(1.0);
}
`
    expect_code(t, unused_derivative_in_compute, {}, "invalid-stage-usage")

    unused_workgroup_in_vertex := `
var<workgroup> data: array<f32, 4>;
@vertex
fn vs() -> @builtin(position) vec4<f32> {
    let unused = data[0];
    return vec4<f32>(0.0);
}
`
    expect_code(t, unused_workgroup_in_vertex, {}, "invalid-stage-usage")

    unused_expression_statement := `
var<workgroup> data: array<u32, 4>;
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    if (idx == 0u) {
        _ = workgroupUniformLoad(&data[0]);
    }
}
`
    expect_code(t, unused_expression_statement, {}, "non-uniform-control-flow")

    unused_nonuniform_barrier := `
var<workgroup> data: array<u32, 4>;
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    if (idx == 0u) {
        let unused = workgroupUniformLoad(&data[0]);
    }
}
`
    expect_code(t, unused_nonuniform_barrier, {}, "non-uniform-control-flow")

    unused_nonuniform_derivative := `
@fragment
fn fs(@builtin(sample_index) idx: u32) -> @location(0) vec4<f32> {
    if (idx == 0u) {
        let unused = dpdx(1.0);
    }
    return vec4<f32>(1.0);
}
`
    expect_code(t, unused_nonuniform_derivative, {}, "non-uniform-control-flow")

    unused_nonuniform_image_sample := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@fragment
fn fs(@builtin(sample_index) idx: u32) -> @location(0) vec4<f32> {
    if (idx == 0u) {
        let unused = textureSample(tex, samp, vec2<f32>(0.5));
    }
    return vec4<f32>(1.0);
}
`
    expect_code(t, unused_nonuniform_image_sample, {}, "non-uniform-control-flow")

    options := Valid_Options {
        features = valid_Features {
            immediates              = true,
            immediate_address_space = true,
        },
    }
    unused_two_immediates := `
var<immediate> a: vec4<f32>;
var<immediate> b: vec4<f32>;
@compute @workgroup_size(1)
fn main() {
    let unused = a + b;
}
`
    expect_code(t, unused_two_immediates, options, "invalid-entry-point")
}

@(test)
test_valid_multiple_immediates :: proc(t: ^testing.T) {
    options := Valid_Options {
        features = valid_Features {
            immediates              = true,
            immediate_address_space = true,
        },
    }
    two_immediates := `
var<immediate> a: vec4<f32>;
var<immediate> b: vec4<f32>;
@group(0) @binding(0) var<storage, read_write> out: vec4<f32>;
@compute @workgroup_size(1)
fn main() {
    out = a + b;
}
`
    expect_code(t, two_immediates, options, "invalid-entry-point")

    separate_immediates := `
var<immediate> a: vec4<f32>;
var<immediate> b: vec4<f32>;
@group(0) @binding(0) var<storage, read_write> out: vec4<f32>;
@compute @workgroup_size(1)
fn ca() {
    out = a;
}
@compute @workgroup_size(1)
fn cb() {
    out = b;
}
`
    expect_valid(t, separate_immediates, options)
}

@(test)
test_valid_uniformity :: proc(t: ^testing.T) {
    uniform_barrier := `
@compute @workgroup_size(4)
fn main(@builtin(workgroup_id) gid: vec3<u32>) {
    if (gid.x == 0u) {
        workgroupBarrier();
    }
}
`
    expect_valid(t, uniform_barrier, {})

    nonuniform_barrier := `
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    if (idx < 2u) {
        workgroupBarrier();
    }
}
`
    expect_code(t, nonuniform_barrier, {}, "non-uniform-control-flow")

    helper_barrier_nonuniform := `
fn maybe_sync(idx: u32) {
    if (idx < 2u) {
        workgroupBarrier();
    }
}
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    maybe_sync(idx);
}
`
    expect_code(t, helper_barrier_nonuniform, {}, "non-uniform-control-flow")

    helper_barrier_uniform := `
fn sync_group(gid: vec3<u32>) {
    if (gid.x == 0u) {
        workgroupBarrier();
    }
}
@compute @workgroup_size(4)
fn main(@builtin(workgroup_id) gid: vec3<u32>) {
    sync_group(gid);
}
`
    expect_valid(t, helper_barrier_uniform, {})

    derivative_uniform_buffer := `
@group(0) @binding(0) var<uniform> params: vec4<f32>;
@fragment
fn fs() -> @location(0) vec4<f32> {
    var result = 0.0;
    if (params.x > 0.0) {
        result = dpdx(1.0);
    }
    return vec4<f32>(result);
}
`
    expect_valid(t, derivative_uniform_buffer, {})

    derivative_storage_rw := `
@group(0) @binding(0) var<storage, read_write> buf: vec4<f32>;
@fragment
fn fs() -> @location(0) vec4<f32> {
    var result = 0.0;
    if (buf.x > 0.0) {
        result = dpdx(1.0);
    }
    return vec4<f32>(result);
}
`
    expect_code(t, derivative_storage_rw, {}, "non-uniform-control-flow")

    implicit_sample_nonuniform := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@fragment
fn fs(@builtin(sample_index) sample_idx: u32) -> @location(0) vec4<f32> {
    var color = vec4<f32>(0.0);
    if (sample_idx == 0u) {
        color = textureSample(tex, samp, vec2<f32>(0.5));
    }
    return color;
}
`
    expect_code(t, implicit_sample_nonuniform, {}, "non-uniform-control-flow")

    explicit_sample_nonuniform := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@fragment
fn fs(@builtin(sample_index) sample_idx: u32) -> @location(0) vec4<f32> {
    var color = vec4<f32>(0.0);
    if (sample_idx == 0u) {
        color = textureSampleLevel(tex, samp, vec2<f32>(0.5), 0.0);
    }
    return color;
}
`
    expect_valid(t, explicit_sample_nonuniform, {})

    nonuniform_break_if := `
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    loop {
        workgroupBarrier();
        continuing {
            break if idx > 1u;
        }
    }
}
`
    expect_code(t, nonuniform_break_if, {}, "non-uniform-control-flow")

    nonuniform_while := `
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    while (idx > 0u) {
        workgroupBarrier();
        break;
    }
}
`
    expect_code(t, nonuniform_while, {}, "non-uniform-control-flow")

    uniform_uniform_load := `
var<workgroup> data: array<u32, 4>;
@compute @workgroup_size(4)
fn main(@builtin(workgroup_id) gid: vec3<u32>) {
    if (gid.x == 0u) {
        data[1] = workgroupUniformLoad(&data[0]);
    }
}
`
    expect_valid(t, uniform_uniform_load, {})

    nonuniform_uniform_load := `
var<workgroup> data: array<u32, 4>;
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    if (idx == 0u) {
        data[1] = workgroupUniformLoad(&data[0]);
    }
}
`
    expect_code(t, nonuniform_uniform_load, {}, "non-uniform-control-flow")
}

@(test)
test_valid_uniformity_dataflow :: proc(t: ^testing.T) {
    derivative_nonuniform_branch := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@fragment
fn fs(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
    let d = dpdx(uv.x);
    var color = vec4<f32>(0.0);
    if (d > 0.0) {
        color = textureSample(tex, samp, uv);
    }
    return color;
}
`
    expect_code(t, derivative_nonuniform_branch, {}, "non-uniform-control-flow")

    local_var_nonuniform := `
@compute @workgroup_size(4)
fn main(
    @builtin(workgroup_id) gid: vec3<u32>,
    @builtin(local_invocation_index) idx: u32,
) {
    var flag = true;
    flag = idx < 2u;
    if (flag) {
        workgroupBarrier();
    }
}
`
    expect_code(t, local_var_nonuniform, {}, "non-uniform-control-flow")

    local_var_uniform := `
@compute @workgroup_size(4)
fn main(
    @builtin(workgroup_id) gid: vec3<u32>,
    @builtin(local_invocation_index) idx: u32,
) {
    var flag = idx < 2u;
    flag = gid.x == 0u;
    if (flag) {
        workgroupBarrier();
    }
}
`
    expect_valid(t, local_var_uniform, {})

    helper_return_nonuniform := `
fn is_zero(x: u32) -> bool {
    return x == 0u;
}
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    if (is_zero(idx)) {
        workgroupBarrier();
    }
}
`
    expect_code(t, helper_return_nonuniform, {}, "non-uniform-control-flow")

    early_return_nonuniform := `
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    if (idx == 0u) {
        return;
    }
    workgroupBarrier();
}
`
    expect_code(t, early_return_nonuniform, {}, "non-uniform-control-flow")

    helper_discard_nonuniform := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
fn maybe_kill(k: u32) {
    if (k == 0u) {
        discard;
    }
}
@fragment
fn fs(@builtin(sample_index) idx: u32) -> @location(0) vec4<f32> {
    maybe_kill(idx);
    return textureSample(tex, samp, vec2<f32>(0.5));
}
`
    expect_code(t, helper_discard_nonuniform, {}, "non-uniform-control-flow")

    switch_nonuniform_selector := `
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    switch (idx) {
        case 0u: {
            workgroupBarrier();
        }
        default: {
        }
    }
}
`
    expect_code(t, switch_nonuniform_selector, {}, "non-uniform-control-flow")

    if_variable_merge := `
@compute @workgroup_size(4)
fn main(@builtin(workgroup_id) gid: vec3<u32>) {
    var flag = false;
    if (gid.x == 0u) {
        flag = true;
    } else {
        flag = true;
    }
    if (flag) {
        workgroupBarrier();
    }
}
`
    expect_valid(t, if_variable_merge, {})

    switch_variable_merge := `
@compute @workgroup_size(4)
fn main(@builtin(workgroup_id) gid: vec3<u32>) {
    var flag = false;
    switch (gid.x) {
        case 0u: {
            flag = true;
        }
        default: {
            flag = true;
        }
    }
    if (flag) {
        workgroupBarrier();
    }
}
`
    expect_valid(t, switch_variable_merge, {})

    uniform_load_result_is_uniform := `
var<workgroup> data: array<u32, 4>;
@compute @workgroup_size(4)
fn main(@builtin(workgroup_id) gid: vec3<u32>) {
    let x = workgroupUniformLoad(&data[0]);
    if (x == 0u) {
        workgroupBarrier();
    }
}
`
    expect_valid(t, uniform_load_result_is_uniform, {})

    uniform_break_if := `
@compute @workgroup_size(4)
fn main(@builtin(workgroup_id) gid: vec3<u32>) {
    loop {
        workgroupBarrier();
        continuing {
            break if gid.x == 0u;
        }
    }
}
`
    expect_valid(t, uniform_break_if, {})

    let_value_reused_after_discard := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@fragment
fn fs(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
    let color = textureSample(tex, samp, uv);
    if (color.a == 0.0) {
        discard;
    }
    let premultiplied = color.a * color;
    return premultiplied;
}
`
    expect_valid(t, let_value_reused_after_discard, {})

    let_derivative_used_in_branch := `
@fragment
fn fs(
    @location(0) uv: vec2<f32>,
    @builtin(sample_index) idx: u32,
) -> @location(0) vec4<f32> {
    let d = dpdx(uv.x);
    var x = 0.0;
    if (idx == 0u) {
        x = d;
    }
    return vec4<f32>(x);
}
`
    expect_valid(t, let_derivative_used_in_branch, {})
}

@(test)
test_valid_uniform_layout_rules :: proc(t: ^testing.T) {
    nested_struct_gap := `
struct Inner {
    x: f32,
}
struct Outer {
    inner: Inner,
    after: f32,
}
@group(0) @binding(0) var<uniform> u: Outer;
`
    expect_code(t, nested_struct_gap, {}, "uniform-layout")

    nested_struct_padded := `
struct Inner {
    x: f32,
}
struct Outer {
    inner: Inner,
    @align(16) after: f32,
}
@group(0) @binding(0) var<uniform> u: Outer;
`
    expect_valid(t, nested_struct_padded, {})

    misaligned_array_member := `
struct Outer {
    before: f32,
    arr: array<mat4x2<f32>, 2>,
}
@group(0) @binding(0) var<uniform> u: Outer;
`
    expect_code(t, misaligned_array_member, {}, "uniform-layout")

    aligned_array_member := `
struct Outer {
    before: f32,
    @align(16) arr: array<mat4x2<f32>, 2>,
}
@group(0) @binding(0) var<uniform> u: Outer;
`
    expect_valid(t, aligned_array_member, {})
}

@(test)
test_valid_dual_source_and_io_rules :: proc(t: ^testing.T) {
    dual_source_options := Valid_Options {
        features = valid_Features{dual_source_blending = true},
    }
    valid_dual_source := `
enable dual_source_blending;
struct FragmentOutput {
    @location(0) @blend_src(0) output0: vec4<f32>,
    @location(0) @blend_src(1) output1: vec4<f32>,
}
@fragment
fn main() -> FragmentOutput {
    return FragmentOutput(vec4<f32>(0.4), vec4<f32>(0.9));
}
`
    expect_valid(t, valid_dual_source, dual_source_options)

    incomplete_blend_src := `
enable dual_source_blending;
@fragment
fn main() -> @location(0) @blend_src(0) vec4<f32> {
    return vec4<f32>(0.4);
}
`
    expect_code(t, incomplete_blend_src, {}, "invalid-io-binding")

    mismatched_blend_types := `
enable dual_source_blending;
struct FragmentOutput {
    @location(0) @blend_src(0) output0: vec4<f32>,
    @location(0) @blend_src(1) output1: vec4<u32>,
}
@fragment
fn main() -> FragmentOutput {
    return FragmentOutput(vec4<f32>(0.4), vec4<u32>(0u));
}
`
    expect_code(t, mismatched_blend_types, {}, "invalid-io-binding")

    blend_with_extra_location := `
enable dual_source_blending;
struct FragmentOutput {
    @location(0) @blend_src(0) output0: vec4<f32>,
    @location(0) @blend_src(1) output1: vec4<f32>,
    @location(1) extra: vec4<f32>,
}
@fragment
fn main() -> FragmentOutput {
    return FragmentOutput(vec4<f32>(0.4), vec4<f32>(0.9), vec4<f32>(1.0));
}
`
    expect_code(t, blend_with_extra_location, {}, "invalid-io-binding")

    duplicate_blend_src := `
enable dual_source_blending;
struct FragmentOutput {
    @location(0) @blend_src(0) output0: vec4<f32>,
    @location(0) @blend_src(0) output1: vec4<f32>,
}
@fragment
fn main() -> FragmentOutput {
    return FragmentOutput(vec4<f32>(0.4), vec4<f32>(0.9));
}
`
    expect_code(t, duplicate_blend_src, {}, "invalid-io-binding")

    invariant_fragment_input := `
@fragment
fn fs(@location(0) @invariant uv: vec2<f32>) -> @location(0) vec4<f32> {
    return vec4<f32>(uv, 0.0, 1.0);
}
`
    expect_code(t, invariant_fragment_input, {}, "invalid-io-binding")

    invariant_vertex_output := `
struct VertexOutput {
    @builtin(position) @invariant pos: vec4<f32>,
    @location(0) uv: vec2<f32>,
}
@vertex
fn vs(@builtin(vertex_index) vid: u32) -> VertexOutput {
    var out: VertexOutput;
    out.pos = vec4<f32>(f32(vid), 0.0, 0.0, 1.0);
    out.uv = vec2<f32>(0.0);
    return out;
}
`
    expect_valid(t, invariant_vertex_output, {})

    invariant_fragment_position := `
@fragment
fn fs(@builtin(position) @invariant pos: vec4<f32>) -> @location(0) vec4<f32> {
    return pos;
}
`
    expect_valid(t, invariant_fragment_position, {})

    invariant_vertex_input := `
@vertex
fn vs(
    @location(0) @invariant pos: vec4<f32>,
    @builtin(vertex_index) vid: u32,
) -> @builtin(position) vec4<f32> {
    return pos;
}
`
    expect_code(t, invariant_vertex_input, {}, "invalid-io-binding")

    duplicate_builtin := `
@fragment
fn fs(
    @builtin(position) a: vec4<f32>,
    @builtin(position) b: vec4<f32>,
) -> @location(0) vec4<f32> {
    return a + b;
}
`
    expect_code(t, duplicate_builtin, {}, "duplicate-io-builtin")

    wrong_stage_builtin := `
@compute @workgroup_size(1)
fn cs(@builtin(vertex_index) vid: u32) {}
`
    expect_code(t, wrong_stage_builtin, {}, "invalid-io-binding")
}

@(test)
test_valid_entry_point_called :: proc(t: ^testing.T) {
    called_entry := `
@fragment
fn helper() -> @location(0) vec4<f32> {
    return vec4<f32>(1.0);
}
@compute @workgroup_size(1)
fn main() {
    let value = helper();
}
`
    expect_code(t, called_entry, {}, "invalid-entry-point")
}

@(test)
test_valid_builtin_stage_rules :: proc(t: ^testing.T) {
    storage_atomic_read := `
@group(0) @binding(0) var<storage, read> counter: atomic<u32>;
`
    expect_code(t, storage_atomic_read, {}, "invalid-access-mode")

    fragment_atomic := `
@group(0) @binding(0) var<storage, read_write> counter: atomic<u32>;
@fragment
fn fs() -> @location(0) vec4<f32> {
    let old = atomicAdd(&counter, 1u);
    return vec4<f32>(f32(old));
}
`
    expect_valid(t, fragment_atomic, {})

    fragment_texture_store := `
@group(0) @binding(0) var tex: texture_storage_2d<rgba8unorm, write>;
@fragment
fn fs() -> @location(0) vec4<f32> {
    textureStore(tex, vec2<i32>(0, 0), vec4<f32>(1.0));
    return vec4<f32>(0.0);
}
`
    expect_valid(t, fragment_texture_store, {})

    compare_level_nonuniform := `
@group(0) @binding(0) var depth_tex: texture_depth_2d;
@group(0) @binding(1) var cmp_samp: sampler_comparison;
@fragment
fn fs(@builtin(sample_index) idx: u32) -> @location(0) vec4<f32> {
    var v = 0.0;
    if (idx == 0u) {
        v = textureSampleCompareLevel(depth_tex, cmp_samp, vec2<f32>(0.5), 0.5);
    }
    return vec4<f32>(v);
}
`
    expect_valid(t, compare_level_nonuniform, {})

    vertex_explicit_sample := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@vertex
fn vs(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    let color = textureSampleLevel(tex, samp, vec2<f32>(0.5), 0.0);
    return vec4<f32>(color.rgb, 1.0);
}
`
    expect_valid(t, vertex_explicit_sample, {})

    vertex_implicit_sample := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@vertex
fn vs(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    let color = textureSample(tex, samp, vec2<f32>(0.5));
    return vec4<f32>(color.rgb, 1.0);
}
`
    expect_code(t, vertex_implicit_sample, {}, "invalid-stage-usage")
}

@(test)
test_valid_nested_override_array :: proc(t: ^testing.T) {
    nested := `
override N: u32 = 4u;
var<workgroup> data: array<array<f32, N>, 2>;
@compute @workgroup_size(1)
fn main() {
    data[0][0] = 1.0;
}
`
    parsed := wgsl_parse(nested)
    defer wgsl_parse_result_destroy(&parsed)
    testing.expect(t, wgsl_parse_ok(&parsed))
    lowered := lower_module(parsed.unit, nested)
    defer lower_result_destroy(&lowered)
    found := false
    for dg in lowered.diagnostics {
        if dg.code == "invalid-type" {
            found = true
        }
    }
    testing.expect(t, found)
}

@(test)
test_valid_recursion_and_missing_return :: proc(t: ^testing.T) {
    recursive := `
fn f(x: i32) -> i32 {
    return f(x);
}
@compute @workgroup_size(1)
fn main() {
    let x = f(1);
}
`
    expect_code(t, recursive, {}, "recursion")

    missing_return := `
fn f(x: i32) -> i32 {
}
`
    expect_code(t, missing_return, {}, "missing-return")
}

@(test)
test_valid_f7_extensions :: proc(t: ^testing.T) {
    mesh_src := `
enable mesh_shader;
struct Payload { value: u32 }
var<task_payload> payload: Payload;
@task
@payload(payload)
@workgroup_size(1)
fn ts() -> @builtin(mesh_task_size) vec3<u32> {
    payload.value = 1u;
    return vec3<u32>(1u);
}
`
    expect_code(t, mesh_src, {}, "missing-feature")
    expect_valid(t, mesh_src, Valid_Options{features = valid_Features{mesh_shader = true}})

    ray_src := `
enable ray_tracing_pipeline;
@group(0) @binding(0) var acc: acceleration_structure;
var<ray_payload> payload: vec4<f32>;
@ray_generation
fn rg() {
    payload = vec4<f32>(0.0);
    traceRay(
        acc,
        RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)),
        &payload,
    );
}
`
    expect_code(t, ray_src, {}, "missing-feature")
    expect_valid(t, ray_src, Valid_Options{features = valid_Features{ray_tracing_pipeline = true}})

    reorder_src := `
enable ray_tracing_pipeline;
enable ray_tracing_invocation_reorder;
@group(0) @binding(0) var acc: acceleration_structure;
var<ray_payload> payload: vec4<f32>;
@ray_generation
fn rg() {
    var ho: hit_object;
    hitObjectTraceRay(
        &ho,
        acc,
        RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)),
        &payload,
    );
    reorderThread(&ho);
    hitObjectExecuteShader(&ho, &payload);
}
`
    expect_code(
        t,
        reorder_src,
        Valid_Options{features = valid_Features{ray_tracing_pipeline = true}},
        "missing-feature",
    )
    expect_valid(t, reorder_src, Valid_Options {
        features = valid_Features {
            ray_tracing_pipeline           = true,
            ray_tracing_invocation_reorder = true,
        },
    })

    binding_array_src := `
enable binding_array;
@group(0) @binding(0) var texs: binding_array<texture_2d<f32>, 4>;
@group(0) @binding(1) var samp: sampler;
@fragment
fn fs(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
    return textureSample(texs[0], samp, uv);
}
`
    expect_code(t, binding_array_src, {}, "missing-feature")
    expect_valid(t, binding_array_src, Valid_Options{features = valid_Features{binding_array = true}})

    coop_src := `
enable cooperative_matrix;
var<private> a: coop_mat8x8<f32, A>;
var<private> b: coop_mat8x8<f32, B>;
@group(0) @binding(0) var<storage, read_write> mem: array<f32>;
@compute @workgroup_size(8, 8, 1)
fn main() {
    var c = coopLoad<coop_mat8x8<f32, C>>(&mem[0]);
    let d = coopMultiplyAdd(a, b, c);
    coopStore(d, &mem[0]);
}
`
    expect_code(t, coop_src, {}, "missing-feature")
    expect_valid(t, coop_src, Valid_Options{features = valid_Features{cooperative_matrix = true}})

    coop_f16_src := `
enable cooperative_matrix;
var<private> a: coop_mat8x8<f16, A>;
@compute @workgroup_size(1)
fn main() {}
`
    expect_code(
        t,
        coop_f16_src,
        Valid_Options{features = valid_Features{cooperative_matrix = true}},
        "missing-feature",
    )
    expect_valid(
        t,
        coop_f16_src,
        Valid_Options{features = valid_Features{cooperative_matrix = true, f16 = true}},
    )

    ray_query_src := `
enable ray_query;
@group(0) @binding(0) var acc: acceleration_structure;
@compute @workgroup_size(1)
fn main() {
    var rq: ray_query;
    rayQueryInitialize(
        &rq,
        acc,
        RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)),
    );
    while (rayQueryProceed(&rq)) {}
    let isect = rayQueryGetCommittedIntersection(&rq);
    let value = isect.primitive_index;
}
`
    expect_code(t, ray_query_src, {}, "missing-feature")
    expect_valid(t, ray_query_src, Valid_Options{features = valid_Features{ray_query = true}})

    ho_global := `
enable ray_tracing_pipeline;
enable ray_tracing_invocation_reorder;
var<private> ho: hit_object;
@ray_generation
fn rg() {
    hitObjectRecordEmpty(&ho);
}
`
    expect_code(t, ho_global, Valid_Options {
            features = valid_Features {
                ray_tracing_pipeline           = true,
                ray_tracing_invocation_reorder = true,
            },
        }, "invalid-address-space")

    ho_in_fragment := `
enable ray_tracing_invocation_reorder;
@fragment
fn fs() -> @location(0) vec4<f32> {
    var ho: hit_object;
    hitObjectRecordEmpty(&ho);
    return vec4<f32>(0.0);
}
`
    expect_code(
        t,
        ho_in_fragment,
        Valid_Options{features = valid_Features{ray_tracing_invocation_reorder = true}},
        "invalid-stage-usage",
    )

    trace_in_compute := `
enable ray_tracing_pipeline;
@group(0) @binding(0) var acc: acceleration_structure;
var<ray_payload> payload: u32;
@compute @workgroup_size(1)
fn cs() {
    traceRay(
        acc,
        RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)),
        &payload,
    );
}
`
    expect_code(
        t,
        trace_in_compute,
        Valid_Options{features = valid_Features{ray_tracing_pipeline = true}},
        "invalid-stage-usage",
    )

    primitive_index_src := `
enable primitive_index;
@fragment
fn fs(@builtin(primitive_index) index: u32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(index));
}
`
    expect_code(t, primitive_index_src, {}, "missing-feature")
    expect_valid(t, primitive_index_src, Valid_Options{features = valid_Features{primitive_index = true}})

    draw_index_src := `
enable draw_index;
@vertex
fn vs(@builtin(draw_index) index: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(f32(index), 0.0, 0.0, 1.0);
}
`
    expect_code(t, draw_index_src, {}, "missing-feature")
    expect_valid(t, draw_index_src, Valid_Options{features = valid_Features{draw_index = true}})
}

@(test)
test_valid_extension_validation_rules :: proc(t: ^testing.T) {
    subgroups_options := Valid_Options {
        features = valid_Features{subgroups = true},
    }

    nonuniform_subgroup := `
enable subgroups;
@compute @workgroup_size(16)
fn main(@builtin(local_invocation_index) idx: u32) {
    if (idx < 2u) {
        _ = subgroupAdd(1u);
    }
}
`
    expect_code(t, nonuniform_subgroup, subgroups_options, "non-uniform-control-flow")

    uniform_subgroup := `
enable subgroups;
@compute @workgroup_size(16)
fn main(@builtin(workgroup_id) gid: vec3<u32>) {
    if (gid.x == 0u) {
        _ = subgroupAdd(1u);
    }
}
`
    expect_valid(t, uniform_subgroup, subgroups_options)

    nonuniform_shuffle := `
enable subgroups;
var<private> offset: u32;
@compute @workgroup_size(16)
fn main() {
    _ = subgroupShuffleUp(1u, offset);
}
`
    expect_code(t, nonuniform_shuffle, subgroups_options, "non-uniform-control-flow")

    clip_distances_fragment_input := `
enable clip_distances;
@fragment
fn fs(@builtin(clip_distances) distances: array<f32, 4>) {}
`
    expect_code(
        t,
        clip_distances_fragment_input,
        Valid_Options{features = valid_Features{clip_distances = true}},
        "invalid-io-binding",
    )

    clip_distances_too_large := `
enable clip_distances;
struct Output {
    @builtin(clip_distances) distances: array<f32, 9>,
    @builtin(position) position: vec4<f32>,
}
@vertex
fn vs() -> Output {
    return Output();
}
`
    expect_code(
        t,
        clip_distances_too_large,
        Valid_Options{features = valid_Features{clip_distances = true}},
        "invalid-io-type",
    )

    unused_duplicate_blend_src := `
enable dual_source_blending;
struct BlendOutput {
    @location(0) @blend_src(0) first: vec4<f32>,
    @location(0) @blend_src(0) second: vec4<f32>,
}
@fragment
fn main() -> @location(0) vec4<f32> {
    return vec4<f32>();
}
`
    expect_code(
        t,
        unused_duplicate_blend_src,
        Valid_Options{features = valid_Features{dual_source_blending = true}},
        "invalid-io-binding",
    )

    immediate_options := Valid_Options {
        features = valid_Features {
            immediates              = true,
            immediate_address_space = true,
        },
    }
    immediate_array := `
requires immediate_address_space;
var<immediate> data: array<u32, 4>;
`
    expect_code(t, immediate_array, immediate_options, "invalid-type")

    immediate_pointer_parameter := `
requires immediate_address_space;
var<immediate> data: u32;
fn read(p: ptr<immediate, u32>) -> u32 {
    return *p;
}
`
    expect_code(t, immediate_pointer_parameter, immediate_options, "invalid-parameter")

    immediate_bad_pointer_alias := `
requires immediate_address_space;
alias P = ptr<immediate, array<u32, 4>>;
`
    expect_code(t, immediate_bad_pointer_alias, immediate_options, "invalid-type")
}


@(private = "file")
f8_all_features :: proc() -> valid_Features {
    return valid_Features {
        fragment_depth                          = true,
        linear_indexing                         = true,
        subgroup_id                             = true,
        subgroups                               = true,
        subgroup_size_control                   = true,
        atomic_vec2u_min_max                    = true,
        readonly_and_readwrite_storage_textures = true,
        texture_formats_tier1                   = true,
        uniform_buffer_standard_layout          = true,
        texture_and_sampler_let                 = true,
        pointer_composite_access                = true,
        swizzle_assignment                      = true,
        unrestricted_pointer_parameters         = true,
        unrestricted_aliasing                   = true,
        buffer_view                             = true,
        subgroup_uniformity                     = true,
    }
}

@(test)
test_valid_f8_extensions :: proc(t: ^testing.T) {
    all := Valid_Options {
        features = f8_all_features(),
    }

    depth_src := `
@fragment
fn main() -> @builtin(frag_depth, greater) f32 {
    return 0.25;
}
`
    expect_code(t, depth_src, {}, "missing-feature")
    expect_valid(t, depth_src, all)

    linear_src := `
@group(0) @binding(0) var<storage, read_write> out: array<u32, 8>;
@compute @workgroup_size(4, 2, 1)
fn main(@builtin(workgroup_index) wi: u32, @builtin(global_invocation_index) gi: u32) {
    out[wi] = gi;
}
`
    expect_code(t, linear_src, {}, "missing-feature")
    expect_valid(t, linear_src, Valid_Options{features = valid_Features{linear_indexing = true}})

    subgroup_src := `
enable subgroups;
enable subgroup_id;
@compute @workgroup_size(16)
fn main(@builtin(subgroup_id) sid: u32, @builtin(num_subgroups) nsg: u32) {
    let x = subgroupAdd(sid);
    let y = subgroupBroadcastFirst(nsg);
    _ = x + y;
}
`
    subgroup_opts := Valid_Options {
        features = valid_Features{subgroups = true, subgroup_id = true},
    }
    expect_valid(t, subgroup_src, subgroup_opts)
    no_subgroup_id := Valid_Options {
        features = valid_Features{subgroups = true},
    }
    expect_code(t, subgroup_src, no_subgroup_id, "missing-feature")

    subgroup_size_src := `
enable subgroup_size_control;
@compute @workgroup_size(16, 2, 1) @subgroup_size(8)
fn main(@builtin(local_invocation_id) lid: vec3<u32>) {
    _ = lid;
}
`
    size_opts := Valid_Options {
        features = valid_Features{subgroups = true, subgroup_size_control = true},
    }
    expect_valid(t, subgroup_size_src, size_opts)
    expect_code(
        t,
        subgroup_size_src,
        Valid_Options{features = valid_Features{subgroups = true}},
        "missing-feature",
    )

    atomic_vec_src := `
enable atomic_vec2u_min_max;
@group(0) @binding(0) var<storage, read_write> a: array<atomic<vec2<u32>>, 2>;
@compute @workgroup_size(1)
fn main() {
    atomicStoreMin(&a[0], vec2<u32>(1u, 2u));
    atomicStoreMax(&a[1], vec2<u32>(3u, 4u));
}
`
    atomic_vec_opts := Valid_Options {
        features = valid_Features{atomic_vec2u_min_max = true},
    }
    expect_valid(t, atomic_vec_src, atomic_vec_opts)
    expect_code(t, atomic_vec_src, {}, "missing-feature")

    storage_src := `
@group(0) @binding(0) var ro: texture_storage_2d<r8unorm, read>;
@group(0) @binding(1) var rw: texture_storage_2d<rg16float, read_write>;
@compute @workgroup_size(1)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let c = vec2<i32>(i32(gid.x), i32(gid.y));
    let v = textureLoad(ro, c);
    let w = textureLoad(rw, c);
    textureStore(rw, c, v + w);
    textureBarrier();
}
`
    expect_valid(t, storage_src, all)
    only_tier1 := f8_all_features()
    only_tier1.readonly_and_readwrite_storage_textures = false
    expect_code(t, storage_src, Valid_Options{features = only_tier1}, "missing-feature")
    only_readwrite := f8_all_features()
    only_readwrite.texture_formats_tier1 = false
    expect_code(t, storage_src, Valid_Options{features = only_readwrite}, "missing-feature")

    std_layout_src := `
requires uniform_buffer_standard_layout;
struct U { a: vec3<f32>, b: f32 }
@group(0) @binding(0) var<uniform> u: U;
@fragment
fn main() -> @location(0) vec4<f32> {
    return vec4<f32>(u.a.x + u.b);
}
`
    expect_valid(t, std_layout_src, all)
    expect_code(t, std_layout_src, Valid_Options{}, "missing-feature")
    uniform_array_src := `
requires uniform_buffer_standard_layout;
struct U { a: array<f32, 4>, b: f32 }
@group(0) @binding(0) var<uniform> u: U;
@fragment
fn main() -> @location(0) vec4<f32> {
    return vec4<f32>(u.a[1] + u.b);
}
`
    expect_valid(t, uniform_array_src, all)
    uniform_array_no_directive := `
struct U { a: array<f32, 4>, b: f32 }
@group(0) @binding(0) var<uniform> u: U;
@fragment
fn main() -> @location(0) vec4<f32> {
    return vec4<f32>(u.a[1] + u.b);
}
`
    no_std_layout := f8_all_features()
    no_std_layout.uniform_buffer_standard_layout = false
    expect_code(t, uniform_array_no_directive, Valid_Options{features = no_std_layout}, "uniform-layout")

    handles_src := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
fn shade(t: texture_2d<f32>, s: sampler, uv: vec2<f32>) -> vec4<f32> {
    return textureSample(t, s, uv);
}
@fragment
fn main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let t = tex;
    let s = samp;
    return shade(t, s, pos.xy);
}
`
    expect_valid(t, handles_src, all)
    no_handles_let := f8_all_features()
    no_handles_let.texture_and_sampler_let = false
    expect_code(t, handles_src, Valid_Options{features = no_handles_let}, "missing-feature")

    pointer_composite_src := `
@group(0) @binding(0) var<storage, read_write> out: array<vec4<f32>, 4>;
@group(1) @binding(0) var<storage, read_write> raw: buffer<64>;
var<workgroup> wg: array<vec4<f32>, 2>;
fn bump(p: ptr<workgroup, array<vec4<f32>, 2>>, i: u32) {
    (*p)[i].x = 1.0;
    p[i].yw = vec2<f32>(2.0, 3.0);
}
@compute @workgroup_size(1)
fn main() {
    let p = &out[0];
    p.z = 1.0;
    let q = &wg;
    q[1].w = 2.0;
    bump(&wg, 0u);
    let view = bufferView<vec4<f32>>(&raw, 0);
    view.x = 3.0;
    let arr_view = bufferView<array<vec4<f32>, 4>>(&raw, 0);
    arr_view[1].y = 2.0;
    var v = out[0];
    v.xz = vec2<f32>(1.0, 2.0);
    v.y += 3.0;
    v.wz = v.xy;
    v = v.wzyx;
    out[1] = v;
}
`
    expect_valid(t, pointer_composite_src, all)
    no_composite := f8_all_features()
    no_composite.pointer_composite_access = false
    expect_code(t, pointer_composite_src, Valid_Options{features = no_composite}, "missing-feature")
    no_swizzle := f8_all_features()
    no_swizzle.swizzle_assignment = false
    expect_code(t, pointer_composite_src, Valid_Options{features = no_swizzle}, "missing-feature")

    pointer_params_src := `
@group(0) @binding(0) var<storage, read_write> buf: array<u32, 4>;
var<workgroup> wg: u32;
fn bump(p: ptr<storage, u32, read_write>, q: ptr<workgroup, u32>) {
    *p = *p + 1u;
    *q = *q + 2u;
}
@compute @workgroup_size(1)
fn main() {
    bump(&buf[0], &wg);
}
`
    expect_valid(t, pointer_params_src, all)
    no_pointer_params := f8_all_features()
    no_pointer_params.unrestricted_pointer_parameters = false
    expect_code(t, pointer_params_src, Valid_Options{features = no_pointer_params}, "invalid-parameter")

    alias_src := `
requires unrestricted_aliasing;
fn callee(pa: ptr<function, u32>, pb: ptr<function, u32>) -> u32 {
    *pa = 1u;
    *pb = 2u;
    return *pa;
}
fn caller() {
    var x: u32;
    _ = callee(&x, &x);
}
`
    expect_valid(t, alias_src, all)
    no_alias := f8_all_features()
    no_alias.unrestricted_aliasing = false
    expect_code(t, alias_src, Valid_Options{features = no_alias}, "missing-feature")
    // Without the directive the alias restriction still applies.
    alias_no_directive := `
fn callee(pa: ptr<function, u32>, pb: ptr<function, u32>) -> u32 {
    *pa = 1u;
    *pb = 2u;
    return *pa;
}
fn caller() {
    var x: u32;
    _ = callee(&x, &x);
}
`
    alias_only_opts := f8_all_features()
    alias_only_opts.unrestricted_aliasing = false
    expect_code(t, alias_no_directive, Valid_Options{features = alias_only_opts}, "alias-analysis")

    buffer_view_src := `
requires buffer_view;
@group(0) @binding(0) var<storage> src: buffer;
@group(0) @binding(1) var<storage, read_write> dst: buffer<64>;
@group(0) @binding(2) var<storage, read_write> out: u32;
@compute @workgroup_size(1)
fn main() {
    let p = bufferView<u32>(&src, 0);
    let q = bufferArrayView<array<u32>>(&dst, 0, 64);
    out = *p + (*q)[0] + bufferLength(&src);
}
`
    expect_valid(t, buffer_view_src, all)
    expect_code(t, buffer_view_src, {}, "missing-feature")

    // subgroup_uniformity: subgroup-uniform operations may guard subgroup ops,
    // while barriers still require workgroup-uniform control flow.
    subgroup_uniform_src := `
enable subgroups;
@compute @workgroup_size(16)
fn main() {
    if subgroupAdd(1u) == 0u {
        _ = subgroupAny(true);
    }
}
`
    expect_valid(t, subgroup_uniform_src, all)
    subgroup_workgroup_barrier := `
enable subgroups;
@compute @workgroup_size(16)
fn main() {
    if subgroupAdd(1u) == 0u {
        workgroupBarrier();
    }
}
`
    expect_code(t, subgroup_workgroup_barrier, all, "non-uniform-control-flow")
    subgroup_builtin_src := `
enable subgroups;
@compute @workgroup_size(16)
fn main(@builtin(subgroup_id) sid: u32) {
    if sid == 0u {
        _ = subgroupAny(true);
    }
}
`
    expect_valid(t, subgroup_builtin_src, all)
    no_subgroup_uniformity := f8_all_features()
    no_subgroup_uniformity.subgroup_uniformity = false
    expect_code(
        t,
        subgroup_builtin_src,
        Valid_Options{features = no_subgroup_uniformity},
        "non-uniform-control-flow",
    )
    subgroup_off_src := `
enable subgroups;
diagnostic(off, subgroup_uniformity);
@compute @workgroup_size(16)
fn main(@builtin(subgroup_id) sid: u32) {
    if sid == 0u {
        _ = subgroupElect();
    }
}
`
    expect_valid(t, subgroup_off_src, all)
}
