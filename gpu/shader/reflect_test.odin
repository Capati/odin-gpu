#+build !js
package shader
import "core:testing"


@(private = "file")
lower_for_reflection :: proc(t: ^testing.T, src: string) -> Lower_Result {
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
find_binding :: proc(r: ^Reflect_Reflection, name: string) -> ^Reflect_Binding_Info {
    for i in 0 ..< len(r.bindings) {
        if r.bindings[i].name == name {
            return &r.bindings[i]
        }
    }
    return nil
}

@(private = "file")
reflect_find_entry_point :: proc(r: ^Reflect_Reflection, name: string) -> ^Reflect_Entry_Point_Info {
    for i in 0 ..< len(r.entry_points) {
        if r.entry_points[i].name == name {
            return &r.entry_points[i]
        }
    }
    return nil
}

@(test)
test_reflect_module :: proc(t: ^testing.T) {
    src := `
struct Uniforms {
    scale: f32,
    @align(16) offset: vec3<f32>,
    color: vec4<f32>,
}

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<uniform> arr: array<vec4<f32>, 2>;
@group(0) @binding(2) var tex: texture_2d<f32>;
@group(0) @binding(3) var dtex: texture_depth_2d;
@group(0) @binding(4) var stex: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(5) var ext: texture_external;
@group(0) @binding(6) var samp: sampler;
@group(0) @binding(7) var csamp: sampler_comparison;
@group(1) @binding(2) var<storage, read_write> data: array<vec4<f32>>;

var<immediate> params: vec4<f32>;
@id(7) override factor: f32 = 2.0;
override gain: u32;

struct VOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) uv: vec2<f32>,
}

@vertex
fn vs(@builtin(vertex_index) vid: u32) -> VOut {
    var out: VOut;
    out.pos = vec4<f32>(f32(vid), 0.0, 0.0, 1.0);
    out.uv = vec2<f32>(0.0, 0.0);
    return out;
}

@fragment
fn fs(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
    return u.color * factor * uv.x;
}

@compute @workgroup_size(8, 2)
fn cs(@builtin(local_invocation_index) lid: u32) {
    data[0] = vec4<f32>(f32(lid));
}
`
    lowered := lower_for_reflection(t, src)
    defer lower_result_destroy(&lowered)
    if lowered.module == nil {
        return
    }
    r := reflect_module(lowered.module, context.allocator)
    defer reflect_destroy(r)

    testing.expect_value(t, len(r.bindings), 9)
    // Bindings are sorted by (group, binding).
    testing.expect_value(t, r.bindings[0].name, "u")
    testing.expect_value(t, r.bindings[0].group, u32(0))
    testing.expect_value(t, r.bindings[0].binding, u32(0))
    testing.expect_value(t, r.bindings[0].kind, Reflect_Binding_Kind.Uniform_Buffer)
    testing.expect_value(t, r.bindings[0].layout.size, u32(48))
    testing.expect_value(t, r.bindings[0].layout.align, u32(16))
    min_size, has_min := r.bindings[0].min_binding_size.?
    testing.expect(t, has_min)
    testing.expect_value(t, min_size, u32(48))

    testing.expect_value(t, r.bindings[1].name, "arr")
    testing.expect_value(t, r.bindings[1].layout.size, u32(32))

    data := find_binding(r, "data")
    testing.expect(t, data != nil)
    if data != nil {
        testing.expect_value(t, data.group, u32(1))
        testing.expect_value(t, data.binding, u32(2))
        testing.expect_value(t, data.kind, Reflect_Binding_Kind.Storage_Buffer)
        _, data_has_min := data.min_binding_size.?
        testing.expect(t, !data_has_min)
    }

    tex := find_binding(r, "tex")
    testing.expect(t, tex != nil && tex.kind == .Sampled_Texture)
    dtex := find_binding(r, "dtex")
    testing.expect(t, dtex != nil && dtex.kind == .Depth_Texture)
    stex := find_binding(r, "stex")
    testing.expect(t, stex != nil && stex.kind == .Storage_Texture)
    ext := find_binding(r, "ext")
    testing.expect(t, ext != nil && ext.kind == .External_Texture)
    samp := find_binding(r, "samp")
    testing.expect(t, samp != nil && samp.kind == .Sampler)
    csamp := find_binding(r, "csamp")
    testing.expect(t, csamp != nil && csamp.kind == .Comparison_Sampler)

    testing.expect_value(t, len(r.immediates), 1)
    testing.expect_value(t, r.immediates[0].name, "params")
    testing.expect_value(t, r.immediates[0].layout.size, u32(16))
    testing.expect_value(t, r.immediates[0].layout.align, u32(16))

    testing.expect_value(t, len(r.overrides), 2)
    testing.expect_value(t, r.overrides[0].name, "factor")
    id, has_id := r.overrides[0].id.?
    testing.expect(t, has_id)
    testing.expect_value(t, id, u32(7))
    testing.expect(t, r.overrides[0].has_default)
    _, has_default_const := r.overrides[0].default_const.?
    testing.expect(t, has_default_const)
    testing.expect_value(t, r.overrides[1].name, "gain")
    testing.expect(t, !r.overrides[1].has_default)

    testing.expect_value(t, len(r.entry_points), 3)

    vs := reflect_find_entry_point(r, "vs")
    testing.expect(t, vs != nil)
    if vs != nil {
        testing.expect_value(t, vs.stage, Ir_Shader_Stage.Vertex)
        testing.expect_value(t, len(vs.inputs), 1)
        testing.expect_value(t, vs.inputs[0].name, "vid")
        _, is_builtin := vs.inputs[0].binding.(Ir_Io_Builtin)
        testing.expect(t, is_builtin)
        testing.expect_value(t, len(vs.outputs), 2)
        if len(vs.outputs) == 2 {
            testing.expect_value(t, vs.outputs[0].name, "result.pos")
            testing.expect_value(t, vs.outputs[1].name, "result.uv")
            _, uv_is_location := vs.outputs[1].binding.(Ir_Io_Location)
            testing.expect(t, uv_is_location)
        }
    }

    fs := reflect_find_entry_point(r, "fs")
    testing.expect(t, fs != nil)
    if fs != nil {
        testing.expect_value(t, fs.stage, Ir_Shader_Stage.Fragment)
        testing.expect_value(t, len(fs.inputs), 1)
        testing.expect_value(t, len(fs.outputs), 1)
        testing.expect_value(t, fs.outputs[0].name, "result")
    }

    cs := reflect_find_entry_point(r, "cs")
    testing.expect(t, cs != nil)
    if cs != nil {
        testing.expect_value(t, cs.stage, Ir_Shader_Stage.Compute)
        testing.expect_value(t, cs.workgroup_size[0], u32(8))
        testing.expect_value(t, cs.workgroup_size[1], u32(2))
        testing.expect_value(t, cs.workgroup_size[2], u32(1))
        testing.expect_value(t, len(cs.inputs), 1)
        testing.expect_value(t, len(cs.outputs), 0)
    }

    // Layout helper on a member type: vec3<f32> has size 12 and align 16.
    uniforms_ty := lowered.module.globals[0].ty
    st := ir_type_get(lowered.module, uniforms_ty).inner.(Ir_Struct_Type)
    vec3_layout := reflect_layout_of_type(lowered.module, st.members[1].ty)
    testing.expect_value(t, vec3_layout.size, u32(12))
    testing.expect_value(t, vec3_layout.align, u32(16))
}


@(test)
test_reflect_f8_extensions :: proc(t: ^testing.T) {
    src := `
enable subgroups;
enable subgroup_id;
enable subgroup_size_control;
enable atomic_vec2u_min_max;
requires buffer_view;
requires fragment_depth;
requires readonly_and_readwrite_storage_textures;
requires texture_formats_tier1;
requires uniform_buffer_standard_layout;

@group(0) @binding(0) var<storage> unsized_buf: buffer;
@group(0) @binding(1) var<storage, read_write> sized_buf: buffer<64>;
@group(0) @binding(2) var<uniform> uniform_buf: buffer<32>;
@group(0) @binding(3) var<storage, read_write> atom_vec: atomic<vec2<u32>>;
@group(0) @binding(4) var ro_tex: texture_storage_2d<r8unorm, read>;
@group(0) @binding(5) var rw_tex: texture_storage_2d<rg16float, read_write>;

@compute @workgroup_size(16) @subgroup_size(8)
fn cs(
    @builtin(workgroup_index) wi: u32,
    @builtin(global_invocation_index) gi: u32,
    @builtin(subgroup_id) sid: u32,
    @builtin(num_subgroups) nsg: u32,
) {
    let p = bufferView<u32>(&sized_buf, 0);
    let len = bufferLength(&sized_buf);
    atomicStoreMin(&atom_vec, vec2<u32>(wi, gi));
    atomicStoreMax(&atom_vec, vec2<u32>(sid, nsg));
    let x = textureLoad(ro_tex, vec2<i32>(0));
    textureStore(rw_tex, vec2<i32>(0), x);
    _ = p;
    _ = len;
}

@fragment
fn fs() -> @builtin(frag_depth, greater) f32 {
    return 0.5;
}
`
    lowered := lower_for_reflection(t, src)
    defer lower_result_destroy(&lowered)
    if lowered.module == nil {
        return
    }
    r := reflect_module(lowered.module, context.allocator)
    defer reflect_destroy(r)

    unsized := find_binding(r, "unsized_buf")
    testing.expect(t, unsized != nil)
    if unsized != nil {
        testing.expect_value(t, unsized.layout.size, u32(0))
        _, has_min := unsized.min_binding_size.?
        testing.expect(t, !has_min)
    }
    sized := find_binding(r, "sized_buf")
    testing.expect(t, sized != nil)
    if sized != nil {
        testing.expect_value(t, sized.layout.size, u32(64))
        min_size, has_min := sized.min_binding_size.?
        testing.expect(t, has_min)
        testing.expect_value(t, min_size, u32(64))
    }
    ubuf := find_binding(r, "uniform_buf")
    testing.expect(t, ubuf != nil && ubuf.kind == .Uniform_Buffer)
    if ubuf != nil {
        testing.expect_value(t, ubuf.layout.size, u32(32))
    }
    atom := find_binding(r, "atom_vec")
    testing.expect(t, atom != nil)
    if atom != nil {
        testing.expect_value(t, atom.layout.size, u32(8))
        testing.expect_value(t, atom.layout.align, u32(8))
    }
    ro := find_binding(r, "ro_tex")
    testing.expect(t, ro != nil && ro.kind == .Storage_Texture)
    if ro != nil {
        img, has_img := ro.image.?
        testing.expect(t, has_img)
        testing.expect_value(t, img.access, Ir_Access_Mode.Read)
        testing.expect_value(t, img.format, Ir_Texel_Format.R8_Unorm)
    }
    rw := find_binding(r, "rw_tex")
    testing.expect(t, rw != nil && rw.kind == .Storage_Texture)
    if rw != nil {
        img, has_img := rw.image.?
        testing.expect(t, has_img)
        testing.expect_value(t, img.access, Ir_Access_Mode.Read_Write)
        testing.expect_value(t, img.format, Ir_Texel_Format.Rg16_Float)
    }

    cs := reflect_find_entry_point(r, "cs")
    testing.expect(t, cs != nil)
    if cs != nil {
        testing.expect_value(t, cs.stage, Ir_Shader_Stage.Compute)
        sg, has_sg := cs.subgroup_size.?
        testing.expect(t, has_sg)
        testing.expect_value(t, sg, u32(8))
        testing.expect_value(t, len(cs.inputs), 4)
    }
    fs := reflect_find_entry_point(r, "fs")
    testing.expect(t, fs != nil)
    if fs != nil {
        testing.expect_value(t, len(fs.outputs), 1)
        if len(fs.outputs) == 1 {
            bi, is_bi := fs.outputs[0].binding.(Ir_Io_Builtin)
            testing.expect(t, is_bi)
            testing.expect_value(t, bi.builtin, Ir_Builtin.Frag_Depth)
            testing.expect_value(t, bi.depth_mode, Ir_Builtin_Depth_Mode.Greater)
        }
    }
}
