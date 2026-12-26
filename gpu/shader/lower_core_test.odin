#+build !js
package shader
import "core:strings"
import "core:testing"


lower_source :: proc(t: ^testing.T, src: string, loc := #caller_location) -> (Lower_Result, bool) {
    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    if !wgsl_parse_ok(&parsed) {
        sb := strings.builder_make()
        defer strings.builder_destroy(&sb)
        for dg in parsed.diagnostics {
            diag_write_diagnostic(&sb, src, "test.wgsl", dg)
        }
        testing.expectf(t, false, "parse failed:\n%s", strings.to_string(sb), loc = loc)
        return {}, false
    }
    result := lower_module(parsed.unit, src)
    for dg in result.diagnostics {
        sb := strings.builder_make()
        defer strings.builder_destroy(&sb)
        diag_write_diagnostic(&sb, src, "test.wgsl", dg)
        testing.expectf(
            t,
            false,
            "lowering produced diagnostics:\n%s",
            strings.to_string(sb),
            loc = loc,
        )
    }
    return result, len(result.diagnostics) == 0
}

@(test)
test_lower_simple_compute :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var<storage, read_write> data: array<f32>;

@compute @workgroup_size(8, 1, 1)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    let i = id.x;
    data[i] = data[i] * 2.0 + 1.0;
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module

    testing.expect_value(t, len(m.globals), 1)
    g := m.globals[0]
    testing.expect_value(t, g.address_space, Ir_Address_Space.Storage)
    testing.expect_value(t, g.access, Ir_Access_Mode.Read_Write)
    binding, has_binding := g.binding.?
    testing.expect(t, has_binding)
    testing.expect_value(t, binding.group, u32(0))
    testing.expect_value(t, binding.binding, u32(0))
    array_ty, is_array := ir_type_get(m, g.ty).inner.(Ir_Array_Type)
    testing.expect(t, is_array)
    _, dyn := array_ty.size.(Ir_Array_Dynamic)
    testing.expect(t, dyn)
    testing.expect_value(t, array_ty.stride, u32(4))

    testing.expect_value(t, len(m.entry_points), 1)
    ep := m.entry_points[0]
    testing.expect_value(t, ep.stage, Ir_Shader_Stage.Compute)
    testing.expect_value(t, ep.workgroup_size, [3]u32{8, 1, 1})
    f := m.functions[int(ep.function)]
    testing.expect_value(t, len(f.arguments), 1)
    arg_binding, has_arg_binding := f.arguments[0].binding.?
    testing.expect(t, has_arg_binding)
    builtin, is_builtin := arg_binding.(Ir_Io_Builtin)
    testing.expect(t, is_builtin)
    testing.expect_value(t, builtin.builtin, Ir_Builtin.Global_Invocation_Id)
    testing.expect(t, len(f.body) >= 1)

    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "array<f32>"))
    testing.expect(t, strings.contains(dump, "*"))
}

@(test)
test_lower_struct_layout_and_vertex :: proc(t: ^testing.T) {
    src := `
struct Uniforms {
    scale: f32,
    @align(16) offset: vec3<f32>,
    color: vec4<f32>,
}

@group(0) @binding(0) var<uniform> u: Uniforms;

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    let x = f32(vid) * u.scale;
    return vec4<f32>(x, u.offset.y, color_value(), 1.0);
}

fn color_value() -> f32 {
    return u.color.x;
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module

    testing.expect_value(t, len(m.globals), 1)
    st, is_struct := ir_type_get(m, m.globals[0].ty).inner.(Ir_Struct_Type)
    testing.expect(t, is_struct)
    testing.expect_value(t, len(st.members), 3)
    testing.expect_value(t, st.members[0].offset, u32(0))
    testing.expect_value(t, st.members[1].offset, u32(16))
    testing.expect_value(t, st.members[2].offset, u32(32))
    testing.expect_value(t, st.size, u32(48))
    testing.expect_value(t, st.alignment, u32(16))

    testing.expect_value(t, len(m.entry_points), 1)
    ep := m.entry_points[0]
    testing.expect_value(t, ep.stage, Ir_Shader_Stage.Vertex)
    f := m.functions[int(ep.function)]
    testing.expect(t, f.result != nil)
    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "f32(arg0)"))
    testing.expect(t, strings.contains(dump, "return vec4<f32>"))
}

@(test)
test_lower_constants_overrides_immediates :: proc(t: ^testing.T) {
    src := `
const N = 4;
const F = 1.5 + 2.0;
const_assert N * 2 == 8;

@id(3) override factor: f32 = 2.0;

var<immediate> params: array<vec4<f32>, N>;

@compute @workgroup_size(1)
fn main() {
    let x = params[0].x * factor;
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module

    testing.expect_value(t, len(m.constants), 2)
    n_const := m.constants[0]
    testing.expect_value(t, n_const.name, "N")
    scalar_n := n_const.value.(Ir_Const_Scalar)
    testing.expect_value(t, scalar_n.value.(i32), i32(4))
    f_const := m.constants[1]
    scalar_f := f_const.value.(Ir_Const_Scalar)
    testing.expect_value(t, scalar_f.value.(f32), f32(3.5))

    testing.expect_value(t, len(m.overrides), 1)
    o := m.overrides[0]
    testing.expect_value(t, o.name, "factor")
    id, has_id := o.id.?
    testing.expect(t, has_id)
    testing.expect_value(t, id, u32(3))
    init_const, is_const_init := o.init_const.?
    testing.expect(t, is_const_init)
    testing.expect_value(t, init_const.(Ir_Const_Scalar).value.(f32), f32(2.0))

    testing.expect_value(t, len(m.globals), 1)
    g := m.globals[0]
    testing.expect_value(t, g.address_space, Ir_Address_Space.Immediate)
    arr, is_arr := ir_type_get(m, g.ty).inner.(Ir_Array_Type)
    testing.expect(t, is_arr)
    count := arr.size.(Ir_Array_Const)
    testing.expect_value(t, count.count, u32(4))
    testing.expect_value(t, arr.stride, u32(16))

    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "params"))
}

@(test)
test_lower_control_flow_and_textures :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;

fn helper(x: f32) -> f32 {
    return x * x;
}

@fragment
fn fs(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
    var sum = 0.0;
    for (var i = 0; i < 4; i++) {
        sum += helper(f32(i));
    }
    let c = textureSample(tex, samp, uv);
    if (sum > 1.0) {
        return c * sum;
    }
    return vec4<f32>(0.0);
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module

    testing.expect_value(t, len(m.globals), 2)
    testing.expect_value(t, m.globals[0].address_space, Ir_Address_Space.Handle)
    testing.expect_value(t, m.globals[1].address_space, Ir_Address_Space.Handle)

    testing.expect_value(t, len(m.functions), 2)
    testing.expect_value(t, len(m.entry_points), 1)
    ep := m.entry_points[0]
    testing.expect_value(t, ep.stage, Ir_Shader_Stage.Fragment)
    f := m.functions[int(ep.function)]
    testing.expect(t, f.result != nil)
    res, has_res := f.result.?
    if has_res {
        if res_binding, has_res_binding := res.binding.?; has_res_binding {
            loc, is_loc := res_binding.(Ir_Io_Location)
            testing.expect(t, is_loc)
            testing.expect_value(t, loc.location, u32(0))
        } else {
            testing.expect(t, false)
        }
    } else {
        testing.expect(t, false)
    }

    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "textureSample("))
    testing.expect(t, strings.contains(dump, "loop {"))
    testing.expect(t, strings.contains(dump, "continuing {"))
    testing.expect(t, strings.contains(dump, "call f0("))
}


@(test)
test_lower_f8_extensions :: proc(t: ^testing.T) {
    // fragment_depth preserves the optional depth mode and feature.
    depth_src := `
@fragment
fn main() -> @builtin(frag_depth, less) f32 {
    return 0.5;
}
`
    depth, depth_ok := lower_source(t, depth_src)
    defer lower_result_destroy(&depth)
    if depth_ok {
        m := depth.module
        testing.expect(t, Ir_Extension_Feature.Fragment_Depth in m.required_features)
        ep := m.entry_points[0]
        result, has_result := m.functions[int(ep.function)].result.?
        testing.expect(t, has_result)
        binding, has_binding := result.binding.?
        testing.expect(t, has_binding)
        bi, is_bi := binding.(Ir_Io_Builtin)
        testing.expect(t, is_bi)
        testing.expect_value(t, bi.depth_mode, Ir_Builtin_Depth_Mode.Less)
    }

    // linear_indexing, subgroup_id, subgroup_size_control, buffer_view,
    // unrestricted pointer parameters, atomic vec2u and storage textures.
    src := `
enable subgroups;
enable subgroup_id;
enable subgroup_size_control;
enable atomic_vec2u_min_max;
requires linear_indexing;
requires buffer_view;
requires readonly_and_readwrite_storage_textures;
requires texture_formats_tier1;
requires texture_and_sampler_let;
requires pointer_composite_access;
requires swizzle_assignment;
requires unrestricted_pointer_parameters;
requires unrestricted_aliasing;
requires subgroup_uniformity;

@group(0) @binding(0) var<storage, read_write> buf: buffer<64>;
@group(0) @binding(1) var<storage, read_write> vals: array<u32, 4>;
@group(0) @binding(2) var<storage, read_write> avec: atomic<vec2<u32>>;
@group(0) @binding(3) var ro: texture_storage_2d<r8unorm, read>;
@group(0) @binding(4) var rw: texture_storage_2d<rg16float, read_write>;
@group(0) @binding(5) var tex: texture_2d<f32>;
@group(0) @binding(6) var samp: sampler;
var<workgroup> wg: array<u32, 2>;
var<workgroup> wv: vec4<u32>;

fn helper(p: ptr<workgroup, array<u32, 2>>, out_idx: u32) {
    (*p)[out_idx] = 1u;
}

@compute @workgroup_size(16) @subgroup_size(8)
fn main(
    @builtin(workgroup_index) wi: u32,
    @builtin(global_invocation_index) gi: u32,
    @builtin(subgroup_id) sid: u32,
    @builtin(num_subgroups) nsg: u32,
) {
    atomicStoreMin(&avec, vec2<u32>(1u, 2u));
    atomicStoreMax(&avec, vec2<u32>(3u, 4u));
    let p = bufferView<u32>(&buf, 0);
    let q = bufferArrayView<array<u32>>(&buf, 0, 64);
    let len = bufferLength(&buf);
    *p = wi + gi + sid + nsg + len + (*q)[0] + vals[0];
    vals[0] = vals[0] + 1u;
    vals[1u] = vals[2u];
    let tv = textureLoad(ro, vec2<i32>(0));
    let tw = textureLoad(rw, vec2<i32>(0));
    textureStore(rw, vec2<i32>(0), tv + tw);
    textureBarrier();
    let t = tex;
    let s = samp;
    let sampled = textureSample(t, s, vec2<f32>(0.0));
    vals[3] = u32(sampled.x);
    helper(&wg, 0u);
    let vp = &wv;
    vp.x = 1u;
    var w = vec4<u32>(1u, 2u, 3u, 4u);
    w.xz = vec2<u32>(1u, 2u);
    vals[2] = w.y;
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module
    for feature in ([?]Ir_Extension_Feature {
            .Subgroups,
            .Subgroup_Id,
            .Subgroup_Size_Control,
            .Atomic_Vec2u_Min_Max,
            .Linear_Indexing,
            .Buffer_View,
            .Readonly_Readwrite_Storage_Textures,
            .Texture_Formats_Tier1,
            .Texture_And_Sampler_Let,
            .Pointer_Composite_Access,
            .Swizzle_Assignment,
            .Unrestricted_Pointer_Parameters,
            .Unrestricted_Aliasing,
            .Subgroup_Uniformity,
        }) {
        testing.expectf(t, feature in m.required_features, "missing required feature %v", feature)
    }
    testing.expect_value(t, len(m.entry_points), 1)
    ep := m.entry_points[0]
    subgroup, has_subgroup := ep.subgroup_size.?
    testing.expect(t, has_subgroup)
    testing.expect_value(t, subgroup, u32(8))

    found_buffer_view := false
    found_array_view := false
    found_buffer_length := false
    found_atomic_vec2 := false
    for e in m.expressions {
        #partial switch kind in e.kind {
        case Ir_Expr_Buffer_View:
            found_buffer_view = true
        case Ir_Expr_Buffer_Array_View:
            found_array_view = true
        case Ir_Expr_Buffer_Length:
            found_buffer_length = true
        }
    }
    for ty in m.types {
        if atom, is_atom := ty.inner.(Ir_Atomic_Type); is_atom && atom.vector_size == 2 {
            found_atomic_vec2 = true
        }
    }
    testing.expect(t, found_buffer_view)
    testing.expect(t, found_array_view)
    testing.expect(t, found_buffer_length)
    testing.expect(t, found_atomic_vec2)
    for g in m.globals {
        if g.name == "buf" {
            _, is_buf := ir_type_get(m, g.ty).inner.(Ir_Buffer_Type)
            testing.expect(t, is_buf)
        }
        if g.name == "ro" || g.name == "rw" {
            img, is_img := ir_type_get(m, g.ty).inner.(Ir_Image_Type)
            testing.expect(t, is_img)
            if g.name == "ro" {
                testing.expect_value(t, img.access, Ir_Access_Mode.Read)
            } else {
                testing.expect_value(t, img.access, Ir_Access_Mode.Read_Write)
            }
        }
    }

    // Invalid F8 language constructs are rejected during lowering.
    invalid_sources := [?]string {
        `fn f() -> atomic<u32> { var x: atomic<u32>; return x; }`,
        `var<workgroup> x: u32 = 1u;`,
        `@group(0) @binding(0) var<storage> b: buffer; fn f() { let x: buffer = b; }`,
        `@group(0) @binding(0) var<storage> b: buffer<8>; fn f() { let p = bufferView<vec4<u32>>(&b, 0); }`,
        `fn f(p: ptr<private, array<u32>>) { _ = p; }`,
        `enable subgroup_size_control; @compute @workgroup_size(8) @subgroup_size(7) fn f() {}`,
        `enable atomic_vec2u_min_max; var<workgroup> a: atomic<vec2<u32>>; fn f() { atomicStoreMin(&a, vec2<u32>(0u)); }`,
        `@fragment fn f() -> @location(0) vec4<f32> { var v = vec4<f32>(0.0); v.xx = vec2<f32>(1.0); return v; }`,
        `enable unknown_extension;`,
    }
    for source, i in invalid_sources {
        parsed := wgsl_parse(source)
        defer wgsl_parse_result_destroy(&parsed)
        if !wgsl_parse_ok(&parsed) {
            continue
        }
        lowered := lower_module(parsed.unit, source)
        defer lower_result_destroy(&lowered)
        testing.expectf(t, len(lowered.diagnostics) > 0, "case %d should fail lowering", i)
    }
}
