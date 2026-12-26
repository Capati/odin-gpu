#+build !js
package shader
import "core:strings"
import "core:testing"


@(test)
test_lower_abstract_and_constructors :: proc(t: ^testing.T) {
    src := `
const V = vec3<f32>(1.0, 2, 3.0);
const M = mat2x2<f32>(1.0, 2.0, 3.0, 4.0);
const A = array<f32, 3>(1.0, 2.0, 3.0);

struct Pair {
    a: f32,
    b: vec2<f32>,
}
const P = Pair(1.0, vec2<f32>(2.0, 3.0));

@compute @workgroup_size(1)
fn main() {
    let a = 1;
    let b = 1.0;
    let c: u32 = 2;
    let v = vec2(1, 2);
    let w = vec3(1.0, 2.0, 3.0);
    var x: f32 = 0.0;
    let y = f32(a) + b * f32(c);
    let sw = w.zyx;
    let idx = sw[1];
    var arr: array<f32, 2> = array<f32, 2>(1.0, 2.0);
    arr[0] = idx;
    let m = mat2x2<f32>(vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0));
    let mv = m * vec2<f32>(x, y);
    var p: Pair = P;
    p.b.x = mv.x;
    let mixv = vec2(1, 2.0);
    let ip = 1 + 2 * 3;
    let fv = 1.5 * 2.0 + 1.0;
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module
    testing.expect(t, len(m.constants) >= 4)
    testing.expect_value(t, m.constants[0].name, "V")
    testing.expect_value(t, m.constants[1].name, "M")
    testing.expect_value(t, m.constants[2].name, "A")
    testing.expect_value(t, m.constants[3].name, "P")
    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "vec3<f32>"))
    testing.expect(t, strings.contains(dump, "mat2x2<f32>"))
    testing.expect(t, strings.contains(dump, "array<f32, 3>"))
    testing.expect(t, strings.contains(dump, "<field 1>[0u]"))
}

@(test)
test_lower_control_flow_more :: proc(t: ^testing.T) {
    src := `
@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) idx: u32) {
    var sum = 0u;
    var i = 0u;
    while i < 4u {
        i = i + 1u;
        if i == 2u { continue; }
        sum = sum + i;
    }
    loop {
        sum = sum + 1u;
        continuing {
            sum = sum + 2u;
            break if sum > 10u;
        }
    }
    switch sum {
        case 0u, 1u: { sum = 2u; }
        case default: { sum = 3u; }
    }
    var x = 1i;
    switch x {
        case 0i { x = 1i; }
        default { x = 2i; }
    }
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module
    f := m.functions[int(m.entry_points[0].function)]
    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "switch"))
    testing.expect(t, strings.contains(dump, "continuing {"))
    testing.expect(t, strings.contains(dump, "default:"))
    testing.expect(t, len(f.body) >= 4)
}

@(test)
test_lower_io_structs_and_globals :: proc(t: ^testing.T) {
    src := `
struct VSOut {
    @builtin(position) pos: vec4<f32>,
    @location(0) uv: vec2<f32>,
}

struct FSIn {
    @location(0) uv: vec2<f32>,
}

@group(0) @binding(0) var<uniform> transform: mat4x4<f32>;
@group(1) @binding(0) var<storage, read> src: array<f32>;

@vertex
fn vs(@builtin(vertex_index) vid: u32) -> VSOut {
    var out: VSOut;
    let pos = transform * vec4<f32>(f32(vid), 0.0, 0.0, 1.0);
    out.pos = pos;
    out.uv = pos.xy;
    return out;
}

@fragment
fn fs(in: FSIn) -> @location(0) vec4<f32> {
    let r = src[0];
    return vec4<f32>(in.uv * r, 0.0, 1.0);
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module
    testing.expect_value(t, len(m.entry_points), 2)
    vs := m.entry_points[0]
    testing.expect_value(t, vs.stage, Ir_Shader_Stage.Vertex)
    vs_fn := m.functions[int(vs.function)]
    vs_res, has_res := vs_fn.result.?
    testing.expect(t, has_res)
    st, is_struct := ir_type_get(m, vs_res.ty).inner.(Ir_Struct_Type)
    testing.expect(t, is_struct)
    testing.expect_value(t, len(st.members), 2)
    pos_binding, has_pos_binding := st.members[0].binding.?
    testing.expect(t, has_pos_binding)
    pos_builtin, is_builtin := pos_binding.(Ir_Io_Builtin)
    testing.expect(t, is_builtin)
    testing.expect_value(t, pos_builtin.builtin, Ir_Builtin.Position)
    uv_binding, has_uv_binding := st.members[1].binding.?
    testing.expect(t, has_uv_binding)
    uv_loc, is_loc := uv_binding.(Ir_Io_Location)
    testing.expect(t, is_loc)
    testing.expect_value(t, uv_loc.location, u32(0))

    testing.expect_value(t, m.globals[0].address_space, Ir_Address_Space.Uniform)
    g1 := m.globals[1]
    testing.expect_value(t, g1.address_space, Ir_Address_Space.Storage)
    testing.expect_value(t, g1.access, Ir_Access_Mode.Read)
    g1_binding, has_g1_binding := g1.binding.?
    testing.expect(t, has_g1_binding)
    testing.expect_value(t, g1_binding.group, u32(1))

    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "swizzle") == false)
    testing.expect(t, strings.contains(dump, ".*.xy") || strings.contains(dump, ".xy"))
    testing.expect(t, strings.contains(dump, ".xy"))
}

@(test)
test_lower_texture_builtins :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var img: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(3) var dims_tex: texture_2d_array<f32>;
@group(1) @binding(0) var<storage, read_write> out: vec4<f32>;

@compute @workgroup_size(1)
fn main() {
    let dims = textureDimensions(tex);
    let dims2 = textureDimensions(dims_tex, 0);
    let layers = textureNumLayers(dims_tex);
    let values = textureLoad(tex, vec2<i32>(0, 0), 0);
    let gid = textureLoad(dims_tex, vec2<i32>(0, 0), 1i, 0);
    textureStore(img, vec2<i32>(0, 0), values);
    let sampled = textureSampleLevel(tex, samp, vec2<f32>(0.5, 0.5), 0.0);
    let sum = sampled + values + gid + vec4<f32>(f32(layers), f32(dims.x + dims2.x), 0.0, 0.0);
    out = sum;
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    dump := ir_dump_module(result.module)
    testing.expect(t, strings.contains(dump, "textureLoad("))
    testing.expect(t, strings.contains(dump, "textureStore("))
    testing.expect(t, strings.contains(dump, "textureSample("))
    testing.expect(t, strings.contains(dump, "textureQuery("))
}

@(test)
test_lower_builtins_misc :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var<storage, read_write> buf: array<f32>;

@compute @workgroup_size(1)
fn main() {
    let len = arrayLength(&buf);
    let x = select(1.0, 2.0, len > 0u);
    let v = vec3<f32>(buf[0], buf[1], buf[2]);
    let n = normalize(v);
    let d = dot(v, n);
    let c = cross(v, n);
    let l = length(v);
    let b = bitcast<u32>(buf[0]);
    let bits = all(vec2<bool>(true, false)) || any(vec2<bool>(false, true));
    let packed = pack4x8unorm(vec4<f32>(1.0));
    let unpacked = unpack4x8unorm(packed);
    let z = extractBits(7u, 1u, 2u);
    let ins = insertBits(0u, 3u, 1u, 2u);
    let f = fma(d, l, d);
    let cl = clamp(d, 0.0, 1.0);
    let mx = max(1u, 2u);
    let sh = 1u << 3u;
    let neg = -d;
    let nb = !bits;
    let bw = ~7u;
    let tr = transpose(mat2x2<f32>(v.xy, v.yz));
    let det = determinant(mat2x2<f32>(v.xy, v.yz));
    let dp = dpdx(v);
    buf[0] = f + cl + c.x + unpacked.x + f32(ins) + tr[0][0] + det + dp.x + x + f32(len) + f32(b);
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    dump := ir_dump_module(result.module)
    testing.expect(t, strings.contains(dump, "arrayLength("))
    testing.expect(t, strings.contains(dump, "normalize("))
    testing.expect(t, strings.contains(dump, "bitcast<u32>("))
    testing.expect(t, strings.contains(dump, "dpdx("))
}

@(test)
test_lower_atomics_and_misc_builtins :: proc(t: ^testing.T) {
    src := `
enable f16;

@group(0) @binding(0) var<storage, read_write> counter: atomic<u32>;
@group(0) @binding(1) var<storage, read_write> values: array<atomic<i32>, 4>;
var<workgroup> scratch: array<f32, 4>;
var<workgroup> published: u32;

@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) lid: u32) {
    let old = atomicAdd(&counter, 1u);
    atomicStore(&counter, 5u);
    let loaded = atomicLoad(&counter);
    let exchanged = atomicExchange(&values[0], 2i);
    atomicMax(&values[1], 3i);
    atomicMin(&values[2], 4i);
    atomicSub(&values[3], 1i);
    atomicAnd(&counter, 0xffu);
    atomicOr(&counter, 1u);
    atomicXor(&counter, 2u);
    let res = atomicCompareExchangeWeak(&counter, 5u, 6u);
    let old_value = res.old_value;
    let ok = res.exchanged;
    scratch[lid] = f32(old + loaded + u32(exchanged) + u32(old_value) + select(0u, 1u, ok));
    workgroupBarrier();
    let v = workgroupUniformLoad(&scratch[lid]);
    storageBarrier();
    let r = frexp(v);
    let frac = r.fract;
    let e = r.exp;
    let w = modf(v);
    let whole = w.whole;
    published = u32(frac + whole + f32(e));
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module
    found_atomic_store := false
    found_atomic_result := false
    found_uniform_load := false
    found_frexp := false
    found_modf := false
    for s in m.statements {
        if stmt, is_atomic := s.kind.(Ir_Stmt_Atomic); is_atomic && stmt.fun == .Store {
            found_atomic_store = true
        }
    }
    for e in m.expressions {
        #partial switch _ in e.kind {
        case Ir_Expr_Atomic_Result:
            found_atomic_result = true
        case Ir_Expr_Workgroup_Uniform_Load:
            found_uniform_load = true
        case Ir_Expr_Math:
            fun := e.kind.(Ir_Expr_Math).fun
            if fun == .Frexp {
                found_frexp = true
            } else if fun == .Modf {
                found_modf = true
            }
        }
    }
    testing.expect(t, found_atomic_store)
    testing.expect(t, found_atomic_result)
    testing.expect(t, found_uniform_load)
    testing.expect(t, found_frexp)
    testing.expect(t, found_modf)
    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "atomicCompareExchangeWeak(&g0, 5u, 6u)"))
}

@(test)
test_lower_texture_gather_and_hints :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var dtex: texture_depth_2d;
@group(0) @binding(3) var csamp: sampler_comparison;
@group(0) @binding(4) var<storage, read_write> out: array<vec4<f32>, 2>;

@compute @workgroup_size(1)
fn main() {
    let g = textureGather(1, tex, samp, vec2<f32>(0.5, 0.5));
    let gc = textureGatherCompare(dtex, csamp, vec2<f32>(0.5, 0.5), 0.5);
    out[0] = g;
    out[1] = gc;

    let v: vec3<f32> = vec3();
    let m: mat2x2<f32> = mat2x2(vec2(), vec2());
    var w: vec4<f32> = vec4(vec2(), 1.0, 2.0);
    const c: vec2<u32> = vec2();
    var arr: array<vec2<f32>, 2> = array(vec2(), vec2());
    let mi = mat2x2(vec2(0.), vec2(0.));
    out[0] = vec4<f32>(v, 1.0);
    out[1] = vec4<f32>(vec4<f32>(c, 0u, 0u).xyxy * 0.0 + vec4<f32>(f32(m[0][0]), f32(w.x), f32(arr[0].x), f32(mi[1][1])));
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    dump := ir_dump_module(result.module)
    testing.expect(t, strings.contains(dump, "textureGather(1,"))
    testing.expect(t, strings.contains(dump, "textureGatherCompare("))
}

@(test)
test_lower_core_extras :: proc(t: ^testing.T) {
    src := `
enable f16;

const A = array(0, 0);
const R2 = sqrt(2.0);
const BS = bitcast<u32>(1.0);
const BF = bitcast<f32>(BS);
const_assert sqrt(4.0) == 2.0;
const_assert BF == 1.0;
const_assert select(true, false, false);
const_assert all(select(vec2(2f), vec2(), true) == vec2(0));
const_assert dot(vec2<f32>(1.0, 2.0), vec2<f32>(3.0, 4.0)) == 11.0;
const_assert length(vec2<f32>(3.0, 4.0)) == 5.0;
const_assert mix(0.0, 2.0, 0.25) == 0.5;
const_assert ldexp(1.5, 2) == 6.0;
const_assert extractBits(0xFFu, 4u, 4u) == 0xFu;
const_assert insertBits(0u, 3u, 1u, 2u) == 6u;
const_assert pack4x8unorm(vec4<f32>(1.0)) == 0xFFFFFFFFu;
const_assert unpack4x8unorm(0xFFFFFFFFu).x == 1.0;
const_assert determinant(mat2x2<f32>(1.0, 2.0, 3.0, 4.0)) == -2.0;
const_assert transpose(mat2x3<f32>(1.0, 2.0, 3.0, 4.0, 5.0, 6.0))[2].y == 6.0;
const_assert refract(vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0), 0.5).x == 0.5;
const_assert frexp(8.0).exp == 4;
const_assert modf(-1.5).whole == -1.0;

override workgroup_width: u32 = 8u;
override workgroup_scale: f32 = 1.5;
var<private> scaled: f32 = workgroup_scale * 2.0;

@group(0) @binding(0) var ext: texture_external;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var tex: texture_2d<f32>;
@group(0) @binding(3) var dtex: texture_depth_2d;
@group(0) @binding(4) var csamp: sampler_comparison;
@group(0) @binding(5) var<storage, read_write> outv: array<vec4<f32>, 4>;
var<workgroup> counter: u32;

@compute @workgroup_size(workgroup_width, 2, 1)
fn main(@builtin(local_invocation_index) lid: u32) {
    let base = textureSampleBaseClampToEdge(ext, samp, vec2<f32>(0.25, 0.5));
    let loaded_ext = textureLoad(ext, vec2<i32>(1, 2));
    let dims = textureDimensions(ext);
    let cmp = textureSampleCompare(dtex, csamp, vec2<f32>(0.5), 0.25);
    let cmp_level = textureSampleCompareLevel(dtex, csamp, vec2<f32>(0.5), 0.25);
    let smp = textureSample(tex, samp, vec2<f32>(0.5));
    let w = workgroupUniformLoad(&counter);
    let arr_f: array<f32, 2> = A;
    var flag: bool = true;
    let n = u32(flag) + 1u;
    let h = mat2x2f(mat2x2h(mat2x2f(mat2x2<f32>(1.0, 0.0, 0.0, 1.0))));
    var i = 0;
    loop {
        let cmp_loop = i < 4;
        continuing {
            break if cmp_loop;
        }
    }
    outv[0] = base + loaded_ext + smp + vec4<f32>(
        cmp + cmp_level + f32(w) + f32(n) + f32(dims.x) + arr_f[0] + h[0].x + f32(i),
        0.0, 0.0, 0.0,
    );
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module
    found_base_clamp := false
    found_compare_level := false
    found_uniform_load_u32 := false
    for e in m.expressions {
        #partial switch kind in e.kind {
        case Ir_Expr_Image_Sample:
            if _, is_base := kind.level.(Ir_Sample_Base_Clamp); is_base {
                found_base_clamp = true
            }
            if _, is_zero := kind.level.(Ir_Sample_Zero); is_zero {
                if _, has_depth := kind.depth_ref.?; has_depth {
                    found_compare_level = true
                }
            }
        case Ir_Expr_Workgroup_Uniform_Load:
            if ir_type_name(m, e.ty) == "u32" {
                found_uniform_load_u32 = true
            }
        }
    }
    testing.expect(t, found_base_clamp)
    testing.expect(t, found_compare_level)
    testing.expect(t, found_uniform_load_u32)

    ep := m.entry_points[0]
    _, has_width_expr := ep.workgroup_size_exprs[0].?
    testing.expect(t, has_width_expr)
    testing.expect_value(t, ep.workgroup_size[1], u32(2))

    found_scaled_expr := false
    for g in m.globals {
        if g.name == "scaled" {
            _, has_expr := g.init_expr.?
            found_scaled_expr = has_expr
        }
    }
    testing.expect(t, found_scaled_expr)
}

@(test)
test_lower_subgroups_and_packed_dot_features :: proc(t: ^testing.T) {
    src := `
enable subgroups;

struct SubgroupInfo {
    @builtin(num_subgroups) num_subgroups: u32,
    @builtin(subgroup_size) subgroup_size: u32,
};

@group(0) @binding(0) var<storage, read_write> out: vec4<u32>;

@compute @workgroup_size(1)
fn main(
    info: SubgroupInfo,
    @builtin(subgroup_id) subgroup_id: u32,
    @builtin(subgroup_invocation_id) lane: u32,
) {
    let ballot = subgroupBallot(lane == 0u);
    let empty_ballot = subgroupBallot();
    let all = subgroupAll(lane != 0u);
    let any = subgroupAny(lane == 0u);
    let sum = subgroupAdd(lane);
    let prod = subgroupMul(lane);
    let lo = subgroupMin(lane);
    let hi = subgroupMax(lane);
    let aand = subgroupAnd(lane);
    let oor = subgroupOr(lane);
    let xored = subgroupXor(lane);
    let ex = subgroupExclusiveAdd(lane);
    let em = subgroupExclusiveMul(lane);
    let in_add = subgroupInclusiveAdd(lane);
    let in_mul = subgroupInclusiveMul(lane);
    let bf = subgroupBroadcastFirst(lane);
    let bb = subgroupBroadcast(lane, 0u);
    let sh = subgroupShuffle(lane, lane);
    let down = subgroupShuffleDown(lane, 1u);
    let up = subgroupShuffleUp(lane, 1u);
    let xorm = subgroupShuffleXor(lane, 1u);
    let qb = quadBroadcast(lane, 1u);
    let qx = quadSwapX(lane);
    let qy = quadSwapY(lane);
    let qd = quadSwapDiagonal(lane);
    let elected = subgroupElect();
    out = vec4<u32>(
        ballot.x ^ empty_ballot.y ^ u32(all) ^ u32(any) ^ sum ^ prod ^ lo ^ hi,
        aand ^ oor ^ xored ^ ex ^ em ^ in_add ^ in_mul,
        bf ^ bb ^ sh ^ down ^ up ^ xorm ^ qb,
        qx ^ qy ^ qd ^ u32(elected) ^ info.num_subgroups ^ info.subgroup_size ^ subgroup_id,
    );
    subgroupBarrier();
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module
    testing.expect(t, .Subgroups in m.required_features)
    found_collective := false
    found_ballot := false
    found_elect := false
    found_gather := false
    for e in m.expressions {
        #partial switch _ in e.kind {
        case Ir_Expr_Subgroup_Collective:
            found_collective = true
        case Ir_Expr_Subgroup_Ballot:
            found_ballot = true
        case Ir_Expr_Subgroup_Elect:
            found_elect = true
        case Ir_Expr_Subgroup_Gather:
            found_gather = true
        }
    }
    found_barrier := false
    for s in m.statements {
        if barrier, is_barrier := s.kind.(Ir_Stmt_Barrier);
           is_barrier && barrier.kind == .Subgroup {
            found_barrier = true
        }
    }
    testing.expect(t, found_collective)
    testing.expect(t, found_ballot)
    testing.expect(t, found_elect)
    testing.expect(t, found_gather)
    testing.expect(t, found_barrier)
    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "subgroupAdd("))
    testing.expect(t, strings.contains(dump, "subgroupBallot("))
    testing.expect(t, strings.contains(dump, "subgroupShuffleXor("))
    testing.expect(t, strings.contains(dump, "quadSwapDiagonal("))
    testing.expect(t, strings.contains(dump, "subgroupElect()"))
    testing.expect(t, strings.contains(dump, "subgroupBarrier()"))
    testing.expect(t, strings.contains(dump, "@builtin(subgroup_id)"))
    found_num_subgroups_binding := false
    found_subgroup_size_binding := false
    for ty in m.types {
        if st, is_struct := ty.inner.(Ir_Struct_Type); is_struct && st.name == "SubgroupInfo" {
            for member in st.members {
                if binding, has := member.binding.?; has {
                    if b, is_builtin := binding.(Ir_Io_Builtin); is_builtin {
                        if b.builtin == .Num_Subgroups {
                            found_num_subgroups_binding = true
                        } else if b.builtin == .Subgroup_Size {
                            found_subgroup_size_binding = true
                        }
                    }
                }
            }
        }
    }
    testing.expect(t, found_num_subgroups_binding)
    testing.expect(t, found_subgroup_size_binding)

    dot_src := `
@group(0) @binding(0) var<storage, read_write> out: u32;
@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    out = dot4U8Packed(lid, 3u) + u32(dot4I8Packed(lid, 3u));
}
`
    dot_result, dot_ok := lower_source(t, dot_src)
    defer lower_result_destroy(&dot_result)
    if !dot_ok {
        return
    }
    testing.expect(t, .Packed_4x8_Integer_Dot_Product in dot_result.module.required_features)
}

@(test)
test_lower_packed_4x8_helpers :: proc(t: ^testing.T) {
    src := `
enable packed_4x8_integer_dot_product;

const A = pack4xI8(vec4<i32>(-1, -128, 127, 300));
const_assert A == 0x2C7F80FFu;
const B = pack4xI8Clamp(vec4<i32>(-200, 0, 100, 300));
const_assert B == 0x7F640080u;
const C = pack4xU8(vec4<u32>(0x1FF, 2, 3, 4));
const_assert C == 0x040302FFu;
const D = pack4xU8Clamp(vec4<u32>(0, 300, 2, 3));
const_assert D == 0x0302FF00u;
const E = unpack4xI8(0x80FF7F01u);
const_assert E.x == 1i;
const_assert E.y == 127i;
const_assert E.z == -1i;
const_assert E.w == -128i;
const F = unpack4xU8(0x040302FFu);
const_assert F.x == 255u;
const_assert F.y == 2u;
const_assert F.z == 3u;
const_assert F.w == 4u;

@group(0) @binding(0) var<storage, read_write> out: array<vec4<u32>, 3>;

@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    let v = vec4<i32>(i32(lid), -1, 200, -200);
    let p = pack4xI8(v);
    let pc = pack4xI8Clamp(v);
    let u = unpack4xI8(p);
    let uv = vec4<u32>(i32(lid), 300u, 2u, 3u);
    let pu = pack4xU8(uv);
    let puc = pack4xU8Clamp(uv);
    let uu = unpack4xU8(puc);
    out[0] = uu;
    out[1] = vec4<u32>(u32(u.x), u32(u.y), u32(u.z), u32(u.w));
    out[2] = vec4<u32>(p, pc, pu, puc);
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    testing.expect(t, .Packed_4x8_Integer_Dot_Product in result.module.required_features)
    dump := ir_dump_module(result.module)
    testing.expect(t, strings.contains(dump, "vec4<u32>"))
}

@(test)
test_lower_atomic_textures :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var image_u: texture_storage_2d<r32uint, atomic>;
@group(0) @binding(1) var image_s: texture_storage_2d_array<r32sint, atomic>;
@group(0) @binding(2) var image_64: texture_storage_2d<r64uint, atomic>;

@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    textureAtomicMax(image_u, vec2<i32>(0, 0), lid);
    textureAtomicMin(image_u, vec2<i32>(0), 1u);
    textureAtomicAdd(image_u, vec2<i32>(0), 1u);
    textureAtomicAnd(image_u, vec2<i32>(0), 1u);
    textureAtomicOr(image_u, vec2<i32>(0), 1u);
    textureAtomicXor(image_u, vec2<i32>(0), 1u);
    textureAtomicAdd(image_s, vec2<i32>(0), 0u, 1i);
    textureAtomicMax(image_64, vec2<i32>(0), u64(lid));
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    count := 0
    arrayed := false
    for s in result.module.statements {
        if stmt, is_atomic := s.kind.(Ir_Stmt_Image_Atomic); is_atomic {
            count += 1
            if _, has_array := stmt.array_index.?; has_array {
                arrayed = true
            }
        }
    }
    testing.expect_value(t, count, 8)
    testing.expect(t, arrayed)
    testing.expect(t, strings.contains(ir_dump_module(result.module), "textureAtomicAdd("))
}

@(test)
test_lower_diagnostics :: proc(t: ^testing.T) {
    Case :: struct {
        src:  string,
        code: string,
    }
    cases := [?]Case {
        {"fn f() { let x: u32 = 1.0; }", "invalid-conversion"},
        {"@group(0) @binding(0) var<uniform> u: f32;\nfn f() { u = 1.0; }", "read-only"},
        {"fn f() { let x = unknown_name; }", "unknown-identifier"},
        {"const K = 1;\nconst_assert K == 2;", "const-assert"},
        {
            "@compute @workgroup_size(1) fn f() { let x = textureDimensions(1); }",
            "invalid-argument",
        },
        {"fn f() { let x: missing_type = 1; }", "unknown-type"},
        {"@compute fn f() { }", "missing-attribute"},
        {"struct S { a: f32 }\nfn f() { let s: S = S(1.0, 2.0); }", "invalid-constructor"},
        {"fn f() { var x: array<f32, 0>; }", "invalid-array-size"},
        {"fn f() { return 1; }", "invalid-return"},
        {
            "@vertex @workgroup_size(1) fn f() -> @builtin(position) vec4<f32> { return vec4<f32>(0.0); }",
            "invalid-attribute",
        },
        {
            "@fragment fn f() -> @location(0) vec4<f32> { var v = vec2<i32>(0); let d = dpdx(v); return vec4<f32>(0.0); }",
            "invalid-argument",
        },
        {
            "@fragment fn f() -> @location(0) vec4<f32> { var v = vec2<u32>(0); let d = fwidth(v); return vec4<f32>(0.0); }",
            "invalid-argument",
        },
    }
    for tc in cases {
        parsed := wgsl_parse(tc.src)
        defer wgsl_parse_result_destroy(&parsed)
        result := lower_module(parsed.unit, tc.src)
        defer lower_result_destroy(&result)
        found := false
        for dg in result.diagnostics {
            if dg.code == tc.code {
                found = true
                break
            }
        }
        if !found {
            sb := strings.builder_make()
            for dg in result.diagnostics {
                diag_write_diagnostic(&sb, tc.src, "test.wgsl", dg)
            }
            testing.expectf(
                t,
                false,
                "expected diagnostic %q for %q, got:\n%s",
                tc.code,
                tc.src,
                strings.to_string(sb),
            )
            strings.builder_destroy(&sb)
        }
    }
}

@(test)
test_lower_f7_extensions :: proc(t: ^testing.T) {
    src := `
enable mesh_shader;
enable ray_tracing_pipeline;
enable ray_tracing_invocation_reorder;
enable ray_query;
enable binding_array;
enable cooperative_matrix;

struct Payload {
    hit: u32,
}
struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
    @per_primitive @location(0) id: u32,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<task_payload> task_payload: Payload;
var<workgroup> mesh_out: MeshOut;
@group(0) @binding(0) var acc: acceleration_structure;
@group(0) @binding(1) var texs: binding_array<texture_2d<f32>, 4>;
@group(0) @binding(2) var<storage, read_write> mem: array<f32>;
var<ray_payload> payload: Payload;
var<incoming_ray_payload> incoming: Payload;
var<private> coop_a: coop_mat8x8<f32, A>;
var<private> coop_b: coop_mat8x8<f32, B>;

@task
@payload(task_payload)
@workgroup_size(1)
fn ts() -> @builtin(mesh_task_size) vec3<u32> {
    task_payload.hit = 1u;
    return vec3<u32>(1u);
}

@mesh(mesh_out)
@payload(task_payload)
@workgroup_size(1)
fn ms() {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.vertices[0].pos = vec4<f32>(0.0);
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
    mesh_out.primitives[0].id = task_payload.hit;
}

@ray_generation
fn rg() {
    payload.hit = 0u;
    traceRay(acc, RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)), &payload);
    var ho: hit_object;
    hitObjectTraceRay(&ho, acc, RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)), &payload);
    reorderThread(&ho);
    reorderThread(1u, 2u);
    hitObjectExecuteShader(&ho, &payload);
}

@closest_hit
@incoming_payload(incoming)
fn ch(@builtin(hit_barycentrics) bary: vec2<f32>) {
    incoming.hit = u32(bary.x);
    var rq: ray_query;
    rayQueryInitialize(&rq, acc, RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)));
    while (rayQueryProceed(&rq)) {}
    let isect = rayQueryGetCommittedIntersection(&rq);
    incoming.hit = isect.primitive_index;
}

@fragment
fn fs(@location(0) @interpolate(flat) idx: u32) -> @location(0) vec4<f32> {
    return textureLoad(texs[idx & 3u], vec2<i32>(0), 0);
}

@compute @workgroup_size(8, 8, 1)
fn cs() {
    var c = coopLoad<coop_mat8x8<f32, C>>(&mem[0]);
    let d = coopMultiplyAdd(coop_a, coop_b, c);
    coopStore(d, &mem[0]);
}
`
    result, ok := lower_source(t, src)
    defer lower_result_destroy(&result)
    if !ok {
        return
    }
    m := result.module
    for feature in ([?]Ir_Extension_Feature {
            .Mesh_Shader,
            .Ray_Tracing_Pipeline,
            .Ray_Tracing_Invocation_Reorder,
            .Ray_Query,
            .Binding_Array,
            .Cooperative_Matrix,
        }) {
        if feature not_in m.required_features {
            testing.expectf(t, false, "missing required feature %v", feature)
        }
    }
    found_hit_object := false
    found_binding_array := false
    found_coop := false
    for ty in m.types {
        #partial switch _ in ty.inner {
        case Ir_Hit_Object_Type:
            found_hit_object = true
        case Ir_Binding_Array_Type:
            found_binding_array = true
        case Ir_Cooperative_Matrix_Type:
            found_coop = true
        }
    }
    found_trace := false
    found_hit_stmt := false
    found_reorder := false
    found_ray_query := false
    for st in m.statements {
        #partial switch _ in st.kind {
        case Ir_Stmt_Trace_Ray:
            found_trace = true
        case Ir_Stmt_Hit_Object:
            found_hit_stmt = true
        case Ir_Stmt_Reorder_Thread:
            found_reorder = true
        case Ir_Stmt_Ray_Query:
            found_ray_query = true
        }
    }
    testing.expect(t, found_hit_object)
    testing.expect(t, found_binding_array)
    testing.expect(t, found_coop)
    testing.expect(t, found_trace)
    testing.expect(t, found_hit_stmt)
    testing.expect(t, found_reorder)
    testing.expect(t, found_ray_query)
    testing.expect_value(t, len(m.entry_points), 6)
    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "hit_object"))
    testing.expect(t, strings.contains(dump, "binding_array<texture_2d<f32>, 4>"))
    testing.expect(t, strings.contains(dump, "coop_mat8x8<f32, A>"))
    testing.expect(t, strings.contains(dump, "traceRay("))
    testing.expect(t, strings.contains(dump, "hitObjectTraceRay("))
    testing.expect(t, strings.contains(dump, "reorderThread("))
    testing.expect(t, strings.contains(dump, "rayQueryInitialize("))
}
