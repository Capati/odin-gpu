#+build !js
package wgslgen

import "core:os"
import "core:strings"
import "core:testing"

import ir "../../ir"
import lower "../../lower"
import wgsl "../../wgsl"

@(private = "file")
check_roundtrip :: proc(t: ^testing.T, src: string, label: string) -> bool {
    p1 := wgsl.parse(src)
    defer wgsl.parse_result_destroy(&p1)
    if !wgsl.parse_ok(&p1) {
        testing.expectf(t, false, "%s: parse failed: %s", label, p1.diagnostics[0].message)
        return false
    }
    r1 := lower.lower(p1.unit, src)
    defer lower.result_destroy(&r1)
    if len(r1.diagnostics) > 0 {
        testing.expectf(t, false, "%s: lowering failed: %s", label, r1.diagnostics[0].message)
        return false
    }
    wgsl1 := write_module(r1.module)
    defer delete(wgsl1)
    p2 := wgsl.parse(wgsl1)
    defer wgsl.parse_result_destroy(&p2)
    if !wgsl.parse_ok(&p2) {
        testing.expectf(
            t,
            false,
            "%s: written WGSL failed to parse: %s\n--- written ---\n%s",
            label,
            p2.diagnostics[0].message,
            wgsl1,
        )
        return false
    }
    r2 := lower.lower(p2.unit, wgsl1)
    defer lower.result_destroy(&r2)
    if len(r2.diagnostics) > 0 {
        testing.expectf(
            t,
            false,
            "%s: lowering written WGSL failed: %s\n--- written ---\n%s",
            label,
            r2.diagnostics[0].message,
            wgsl1,
        )
        return false
    }
    if !ir.modules_equivalent(r1.module, r2.module) {
        d1 := ir.dump_module(r1.module)
        d2 := ir.dump_module(r2.module)
        testing.expectf(
            t,
            false,
            "%s: IR mismatch after roundtrip\n--- written ---\n%s\n--- before ---\n%s\n--- after ---\n%s",
            label,
            wgsl1,
            d1,
            d2,
        )
        return false
    }
    wgsl2 := write_module(r2.module)
    defer delete(wgsl2)
    if wgsl1 != wgsl2 {
        testing.expectf(
            t,
            false,
            "%s: written WGSL is not idempotent\n--- first ---\n%s\n--- second ---\n%s",
            label,
            wgsl1,
            wgsl2,
        )
        return false
    }
    return true
}

@(test)
test_wgsl_writer_roundtrip_basic :: proc(t: ^testing.T) {
    src := `
enable f16;

struct Uniforms {
    scale: f32,
    @align(16) offset: vec3<f32>,
    color: vec4<f32>,
}

const N = 4;
const F = 1.5 + 2.0;
const_assert N * 2 == 8;

@id(3) override factor: f32 = 2.0;

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read_write> data: array<f32>;
@group(0) @binding(2) var tex: texture_2d<f32>;
@group(0) @binding(3) var samp: sampler;
var<immediate> params: array<vec4<f32>, N>;
var<private> counter: i32 = 0;
var<workgroup> scratch: array<f32, 4>;

fn helper(x: f32) -> f32 {
    return x * x;
}

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    let p = vec4<f32>(f32(vid), 0.0, 0.0, 1.0);
    return p;
}

@fragment
fn fs_main(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
    var sum: f32 = 0.0;
    for (var i = 0; i < 4; i++) {
        sum += helper(f32(i));
    }
    while sum > 100.0 {
        sum *= 0.5;
    }
    let c = textureSample(tex, samp, uv);
    switch i32(sum) {
        case 0, 1: {
            sum = 1.0;
        }
        default: {
            sum = 2.0;
        }
    }
    if sum > 1.0 {
        return c * sum * u.scale;
    }
    return vec4<f32>(0.0);
}

@compute @workgroup_size(8, 1, 1)
fn cs_main(@builtin(global_invocation_id) id: vec3<u32>) {
    let i = id.x;
    data[i] = data[i] * factor + params[0].x + u.offset.y;
    scratch[i % 4u] = data[i];
    workgroupBarrier();
    let v = workgroupUniformLoad(&scratch[id.x % 4u]);
    counter += 1;
    _ = v;
}
`
    testing.expect(t, check_roundtrip(t, src, "basic"))
}

@(test)
test_wgsl_writer_roundtrip_advanced :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var<storage, read_write> counter: atomic<u32>;
@group(0) @binding(1) var<storage, read_write> out: array<vec4<f32>, 4>;
@group(0) @binding(2) var tex: texture_2d<f32>;
@group(0) @binding(3) var samp: sampler;
@group(0) @binding(4) var dtex: texture_depth_2d;
@group(0) @binding(5) var csamp: sampler_comparison;

fn make_vec(x: f32) -> vec3<f32> {
    return vec3<f32>(x, x * 2.0, x * 3.0);
}

@compute @workgroup_size(1)
fn main() {
    let old = atomicAdd(&counter, 1u);
    atomicStore(&counter, 5u);
    let loaded = atomicLoad(&counter);
    let res = atomicCompareExchangeWeak(&counter, 5u, 6u);
    let g = textureGather(1, tex, samp, vec2<f32>(0.5, 0.5));
    let gc = textureGatherCompare(dtex, csamp, vec2<f32>(0.5, 0.5), 0.5);
    let dims = textureDimensions(tex);
    let tl = textureLoad(tex, vec2<i32>(0, 0), 0);
    let sampled = textureSampleLevel(tex, samp, vec2<f32>(0.25, 0.25), 1.0);
    let v = make_vec(f32(old + loaded + select(0u, 1u, res.exchanged) + u32(res.old_value)));
    let m = mat2x2<f32>(vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0));
    let mv = m * v.xy;
    let sw = v.zyx;
    let r = frexp(v.x);
    let w = modf(v.x);
    out[0] = vec4<f32>(sw, f32(r.exp) + w.whole + mv.x) + tl + sampled + g + gc;
    out[1] = vec4<f32>(f32(dims.x), 0.0, 0.0, 1.0);
}
`
    testing.expect(t, check_roundtrip(t, src, "advanced"))
}

@(test)
test_wgsl_writer_roundtrip_core_extra :: proc(t: ^testing.T) {
    src := `
enable f16;

const A = array(0, 0);
const R2 = sqrt(2.0);
const BS = bitcast<u32>(1.0);
const BF = bitcast<f32>(BS);
const_assert sqrt(4.0) == 2.0;
const_assert BF == 1.0;
const_assert all(select(vec2(2f), vec2(), true) == vec2(0));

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

fn matconv(m: mat2x2<f16>) -> mat2x2<f32> {
    return mat2x2f(m);
}

fn flag_to_u32(b: bool) -> u32 {
    return u32(b);
}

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
    let n = u32(flag) + lid;
    let bf = bitcast<f32>(n);
    var i = 0;
    loop {
        let cmp_loop = i < 4;
        continuing {
            break if cmp_loop;
        }
    }
    outv[0] = base + loaded_ext + smp + vec4<f32>(
        cmp + cmp_level + f32(w) + f32(flag_to_u32(flag)) + f32(n) + f32(dims.x) +
        arr_f[0] + bf + scaled + f32(workgroup_width) + f32(i),
        0.0, 0.0, 0.0,
    );
}
`
    testing.expect(t, check_roundtrip(t, src, "core_extra"))
}

@(test)
test_wgsl_writer_roundtrip_subgroups_and_packed_dot :: proc(t: ^testing.T) {
    src := `
enable subgroups;
enable packed_4x8_integer_dot_product;

struct Info {
    @builtin(num_subgroups) count: u32,
    @builtin(subgroup_size) size: u32,
};

@group(0) @binding(0) var<storage, read_write> out: vec4<u32>;

@compute @workgroup_size(4)
fn main(
    info: Info,
    @builtin(subgroup_id) group_id: u32,
    @builtin(subgroup_invocation_id) lane: u32,
) {
    let ballot = subgroupBallot(lane == 0u);
    let empty = subgroupBallot();
    let gathered =
        subgroupBroadcastFirst(lane) +
        subgroupBroadcast(lane, 0u) +
        subgroupShuffle(lane, lane) +
        subgroupShuffleDown(lane, 1u) +
        subgroupShuffleUp(lane, 1u) +
        subgroupShuffleXor(lane, 1u);
    let quad =
        quadBroadcast(lane, 1u) +
        quadSwapX(lane) +
        quadSwapY(lane) +
        quadSwapDiagonal(lane);
    let collective =
        subgroupAdd(lane) +
        subgroupMul(lane) +
        subgroupMin(lane) +
        subgroupMax(lane) +
        subgroupAnd(lane) +
        subgroupOr(lane) +
        subgroupXor(lane);
    let scans =
        subgroupExclusiveAdd(lane) +
        subgroupExclusiveMul(lane) +
        subgroupInclusiveAdd(lane) +
        subgroupInclusiveMul(lane);
    let vote = subgroupAll(lane != 0u) && subgroupAny(lane == 0u);
    let elected = subgroupElect();
    let packed = dot4U8Packed(lane, lane);
    let packed_s = pack4xI8Clamp(vec4<i32>(i32(lane), -200, 200, 0));
    let unpacked_s = unpack4xI8(packed_s);
    let packed_u = pack4xU8Clamp(vec4<u32>(lane, 300u, 2u, 3u));
    let unpacked_u = unpack4xU8(packed_u);
    out = vec4<u32>(
        ballot.x + empty.y + gathered + quad,
        collective + scans + u32(vote) + u32(elected) + u32(unpacked_s.x),
        info.count + info.size + group_id + packed + u32(unpacked_s.y) + unpacked_u.y,
        lane + unpacked_u.x + unpacked_u.z,
    );
    subgroupBarrier();
}
`
    testing.expect(t, check_roundtrip(t, src, "subgroups"))
}

@(test)
test_wgsl_writer_roundtrip_atomic_textures :: proc(t: ^testing.T) {
    src := `
@group(0) @binding(0) var image_u: texture_storage_2d<r32uint, atomic>;
@group(0) @binding(1) var image_s: texture_storage_2d_array<r32sint, atomic>;

@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    textureAtomicAdd(image_u, vec2<i32>(0, 0), lid);
    textureAtomicMin(image_u, vec2<i32>(0), 1u);
    textureAtomicMax(image_u, vec2<i32>(0), 1u);
    textureAtomicAnd(image_u, vec2<i32>(0), 1u);
    textureAtomicOr(image_u, vec2<i32>(0), 1u);
    textureAtomicXor(image_u, vec2<i32>(0), 1u);
    textureAtomicAdd(image_s, vec2<i32>(0), 0u, 1i);
}
`
    testing.expect(t, check_roundtrip(t, src, "atomic textures"))
}

@(test)
test_wgsl_writer_roundtrip_f8_extensions :: proc(t: ^testing.T) {
    src := `
enable subgroups;
enable subgroup_id;
enable subgroup_size_control;
enable atomic_vec2u_min_max;
requires fragment_depth;
requires linear_indexing;
requires readonly_and_readwrite_storage_textures;
requires texture_formats_tier1;
requires uniform_buffer_standard_layout;
requires texture_and_sampler_let;
requires pointer_composite_access;
requires swizzle_assignment;
requires unrestricted_pointer_parameters;
requires unrestricted_aliasing;
requires buffer_view;
requires subgroup_uniformity;

@group(0) @binding(0) var<storage, read_write> raw: buffer<64>;
@group(0) @binding(1) var<storage, read_write> vals: array<u32, 4>;
@group(0) @binding(2) var<storage, read_write> atom: atomic<vec2<u32>>;
@group(0) @binding(3) var ro_tex: texture_storage_2d<r8unorm, read>;
@group(0) @binding(4) var rw_tex: texture_storage_2d<rg16float, read_write>;
@group(0) @binding(5) var sampled_tex: texture_2d<f32>;
@group(0) @binding(6) var samp: sampler;
var<workgroup> wg: array<vec4<f32>, 2>;
var<workgroup> wv: vec4<u32>;

struct U {
    a: vec3<f32>,
    b: f32,
}
@group(1) @binding(0) var<uniform> u: U;

fn bump(p: ptr<workgroup, array<vec4<f32>, 2>>, i: u32) {
    (*p)[i].x = 1.0;
    p[i].yw = vec2<f32>(2.0, 3.0);
}

@compute @workgroup_size(16, 2, 1) @subgroup_size(8)
fn cs(
    @builtin(workgroup_index) wi: u32,
    @builtin(global_invocation_index) gi: u32,
    @builtin(subgroup_id) sid: u32,
    @builtin(num_subgroups) nsg: u32,
) {
    atomicStoreMin(&atom, vec2<u32>(wi, gi));
    atomicStoreMax(&atom, vec2<u32>(sid, nsg));
    let view = bufferView<u32>(&raw, 0);
    let arr_view = bufferArrayView<array<u32>>(&raw, 0, 64);
    *view = bufferLength(&raw) + (*arr_view)[0];
    let r = textureLoad(ro_tex, vec2<i32>(0));
    let w = textureLoad(rw_tex, vec2<i32>(0));
    textureStore(rw_tex, vec2<i32>(0), r + w);
    textureBarrier();
    let vp = &wv;
    vp.x = 1u;
    var v = vec4<u32>(1u, 2u, 3u, 4u);
    v.xz = vec2<u32>(5u, 6u);
    v.y += 1u;
    v = v.wzyx;
    vals[1] = v.x;
    let t = sampled_tex;
    let s = samp;
    let c = textureSample(t, s, vec2<f32>(0.0));
    vals[2] = u32(c.x);
    let blocked = subgroupAdd(wi);
    vals[3] = blocked;
    bump(&wg, 1u);
}

@fragment
fn fs() -> @builtin(frag_depth, less) f32 {
    return u.a.x + u.b;
}
`
    testing.expect(t, check_roundtrip(t, src, "f8_extensions"))
}

@(private = "file")
collect_wgsl_files :: proc(dir: string, out: ^[dynamic]string) {
    infos, err := os.read_all_directory_by_path(dir, context.allocator)
    if err != nil {
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)
    for info in infos {
        if info.type == .Directory {
            collect_wgsl_files(info.fullpath, out)
        } else if strings.has_suffix(info.name, ".wgsl") {
            append(out, strings.clone(info.fullpath))
        }
    }
}

@(test)
test_wgsl_writer_roundtrip_examples :: proc(t: ^testing.T) {
    root := strings.concatenate({#directory, "/../../../../"})
    defer delete(root)
    examples_dir := strings.concatenate({root, "examples"})
    defer delete(examples_dir)
    dirs := [?]string {
        examples_dir,
    }
    files: [dynamic]string
    files.allocator = context.allocator
    defer {
        for f in files {
            delete(f)
        }
        delete(files)
    }
    for dir in dirs {
        collect_wgsl_files(dir, &files)
    }
    if len(files) == 0 {
        return
    }
    failures := 0
    for path in files {
        data, err := os.read_entire_file(path, context.allocator)
        if err != nil {
            failures += 1
            testing.expectf(t, false, "failed to read %s", path)
            continue
        }
        src := string(data)
        if !check_roundtrip(t, src, path) {
            failures += 1
            if failures >= 5 {
                delete(data)
                break
            }
        }
        delete(data)
    }
}

@(test)
test_wgsl_writer_roundtrip_naga_corpus_core :: proc(t: ^testing.T) {
    root := strings.concatenate({#directory, "/../../../../tests/testdata/corpus/naga/"})
    defer delete(root)
    infos, err := os.read_all_directory_by_path(root, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read Naga corpus directory %s: %v", root, err)
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)
    checked := 0
    failures := 0
    for info in infos {
        if info.type != .Regular || !strings.has_suffix(info.name, ".wgsl") {
            continue
        }
        data, read_err := os.read_entire_file(info.fullpath, context.allocator)
        if read_err != nil {
            continue
        }
        src := string(data)
        // Only roundtrip files that the lowering accepts (extensions are not
        // implemented yet and are skipped here).
        p := wgsl.parse(src)
        if !wgsl.parse_ok(&p) {
            wgsl.parse_result_destroy(&p)
            delete(data)
            continue
        }
        r := lower.lower(p.unit, src)
        lower_clean := len(r.diagnostics) == 0
        lower.result_destroy(&r)
        wgsl.parse_result_destroy(&p)
        if !lower_clean {
            delete(data)
            continue
        }
        checked += 1
        if !check_roundtrip(t, src, info.name) {
            failures += 1
            if failures >= 5 {
                delete(data)
                break
            }
        }
        delete(data)
    }
    testing.expectf(
        t,
        checked >= 145,
        "expected to check at least 145 core corpus files, checked %d",
        checked,
    )
    testing.expectf(t, failures == 0, "%d corpus roundtrip failures", failures)
}
