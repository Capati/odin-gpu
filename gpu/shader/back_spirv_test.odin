#+build !js
package shader
import "core:os"
import "core:strings"
import "core:testing"


@(private = "file")
spirv_Val_Context :: struct {
    available: bool,
    dir:       string,
    path:      string,
}

@(private = "file")
spirv_tool_available :: proc(name: string) -> bool {
    desc := os.Process_Desc {
        command = {name, "--version"},
    }
    state, stdout, stderr, err := os.process_exec(desc, context.allocator)
    _ = state
    delete(stdout)
    delete(stderr)
    return err == nil
}

@(private = "file")
spirv_val_context_init :: proc() -> spirv_Val_Context {
    ctx: spirv_Val_Context
    if !spirv_tool_available("spirv-val") {
        return ctx
    }
    dir, err := os.make_directory_temp("", "odin-spirv-test-*", context.allocator)
    if err != nil {
        return ctx
    }
    ctx.available = true
    ctx.dir = dir
    ctx.path = strings.concatenate({dir, "/test.spv"})
    return ctx
}

@(private = "file")
spirv_val_context_destroy :: proc(ctx: ^spirv_Val_Context) {
    if len(ctx.path) > 0 {
        delete(ctx.path)
    }
    if len(ctx.dir) > 0 {
        _ = os.remove_all(ctx.dir)
        delete(ctx.dir)
    }
    ctx^ = {}
}

@(private = "file")
validate_words :: proc(t: ^testing.T, ctx: ^spirv_Val_Context, words: []u32, label: string) -> bool {
    if !ctx.available || len(ctx.path) == 0 {
        return true
    }
    bytes := make([]u8, len(words) * 4, context.allocator)
    defer delete(bytes)
    for w, i in words {
        bytes[i * 4 + 0] = u8(w)
        bytes[i * 4 + 1] = u8(w >> 8)
        bytes[i * 4 + 2] = u8(w >> 16)
        bytes[i * 4 + 3] = u8(w >> 24)
    }
    if err := os.write_entire_file(ctx.path, bytes); err != nil {
        testing.expectf(t, false, "%s: failed to write SPIR-V for validation", label)
        return false
    }
    desc := os.Process_Desc {
        command = {
            "spirv-val",
            "--target-env",
            "vulkan1.2",
            "--uniform-buffer-standard-layout",
            ctx.path,
        },
    }
    state, stdout, stderr, err := os.process_exec(desc, context.allocator)
    defer delete(stdout)
    defer delete(stderr)
    if err != nil {
        testing.expectf(t, false, "%s: failed to run spirv-val: %v", label, err)
        return false
    }
    if state.exit_code != 0 {
        testing.expectf(
            t,
            false,
            "%s: spirv-val failed (exit %d): %s",
            label,
            state.exit_code,
            string(stderr),
        )
        return false
    }
    return true
}

@(private = "file")
check_header :: proc(t: ^testing.T, words: []u32, label: string) -> bool {
    if len(words) < 5 {
        testing.expectf(t, false, "%s: SPIR-V output is too short (%d words)", label, len(words))
        return false
    }
    if words[0] != SPIRV_MAGIC {
        testing.expectf(t, false, "%s: bad SPIR-V magic 0x%08x", label, words[0])
        return false
    }
    if words[1] != 0x00010300 && words[1] != 0x00010400 {
        testing.expectf(t, false, "%s: unexpected SPIR-V version 0x%08x", label, words[1])
        return false
    }
    if words[4] != 0 {
        testing.expectf(t, false, "%s: non-zero SPIR-V schema", label)
        return false
    }
    return true
}

@(private = "file")
has_opcode :: proc(words: []u32, opcode: u32) -> bool {
    if len(words) < 5 {
        return false
    }
    i := 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return false
        }
        if op == opcode {
            return true
        }
        i += wc
    }
    return false
}

@(private = "file")
loop_merges_are_reachable :: proc(words: []u32) -> (loops: int, ok: bool) {
    if len(words) < 5 {
        return 0, false
    }
    pending := make(map[u32]bool, context.allocator)
    defer delete(pending)
    i := 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return 0, false
        }
        if op == Op_LoopMerge && i + 2 < len(words) {
            pending[words[i + 1]] = true
            loops += 1
        }
        i += wc
    }
    i = 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return loops, false
        }
        if op == Op_BranchConditional && i + 3 < len(words) {
            true_label := words[i + 2]
            false_label := words[i + 3]
            if true_label in pending {
                delete_key(&pending, true_label)
            }
            if false_label in pending {
                delete_key(&pending, false_label)
            }
        }
        i += wc
    }
    return loops, len(pending) == 0
}

@(private = "file")
storage_variable_has_initializer :: proc(words: []u32, storage_class: u32) -> bool {
    if len(words) < 5 {
        return false
    }
    i := 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return false
        }
        if op == Op_Variable && wc >= 5 && words[i + 3] == storage_class {
            return true
        }
        i += wc
    }
    return false
}

@(private = "file")
workgroup_variable_has_initializer :: proc(words: []u32) -> bool {
    return storage_variable_has_initializer(words, SC_Workgroup)
}

@(private = "file")
has_capability :: proc(words: []u32, capability: u32) -> bool {
    if len(words) < 5 {
        return false
    }
    i := 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return false
        }
        if op == Op_Capability && i + 1 < len(words) && words[i + 1] == capability {
            return true
        }
        i += wc
    }
    return false
}

@(private = "file")
has_static_local_size :: proc(words: []u32, x, y, z: u32) -> bool {
    if len(words) < 5 {
        return false
    }
    i := 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return false
        }
        if op == Op_ExecutionMode && i + 5 < len(words) {
            if words[i + 2] == EMode_LocalSize &&
               words[i + 3] == x &&
               words[i + 4] == y &&
               words[i + 5] == z {
                return true
            }
        }
        i += wc
    }
    return false
}

@(private = "file")
count_decorations :: proc(words: []u32, decoration: u32) -> int {
    if len(words) < 5 {
        return 0
    }
    count := 0
    i := 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return count
        }
        if op == Op_Decorate && wc >= 3 && i + 2 < len(words) && words[i + 2] == decoration {
            count += 1
        }
        i += wc
    }
    return count
}

@(private = "file")
has_spirv_builtin :: proc(words: []u32, builtin: u32) -> bool {
    if len(words) < 5 {
        return false
    }
    i := 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return false
        }
        if op == Op_Decorate &&
           wc >= 4 &&
           i + 3 < len(words) &&
           words[i + 2] == Dec_BuiltIn &&
           words[i + 3] == builtin {
            return true
        }
        i += wc
    }
    return false
}

@(private = "file")
has_execution_mode :: proc(words: []u32, mode: u32) -> bool {
    if len(words) < 5 {
        return false
    }
    i := 5
    for i < len(words) {
        word := words[i]
        wc := int(word >> 16)
        op := word & 0xffff
        if wc == 0 {
            return false
        }
        if op == Op_ExecutionMode && i + 2 < len(words) && words[i + 2] == mode {
            return true
        }
        i += wc
    }
    return false
}

@(private = "file")
compile_source_owned :: proc(
    t: ^testing.T,
    src: string,
    label: string,
    options := Spirv_Options{},
) -> (
    words: []u32,
    ok: bool,
) {
    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    if !wgsl_parse_ok(&parsed) {
        testing.expectf(t, false, "%s: parse failed: %s", label, parsed.diagnostics[0].message)
        return nil, false
    }
    lowered := lower_module(parsed.unit, src)
    defer lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        testing.expectf(t, false, "%s: lower failed: %s", label, lowered.diagnostics[0].message)
        return nil, false
    }
    result := spirv_compile(lowered.module, options)
    defer spirv_result_destroy(&result)
    if !spirv_result_ok(&result) {
        message := len(result.diagnostics) > 0 ? result.diagnostics[0].message : "unknown error"
        testing.expectf(t, false, "%s: SPIR-V spirv_compile failed: %s", label, message)
        return nil, false
    }
    words = make([]u32, len(result.words), context.allocator)
    copy(words, result.words)
    return words, true
}

@(private = "file")
spirv_collect_wgsl_files :: proc(dir: string, out: ^[dynamic]string) {
    infos, err := os.read_all_directory_by_path(dir, context.allocator)
    if err != nil {
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)
    for info in infos {
        if info.type == .Directory {
            spirv_collect_wgsl_files(info.fullpath, out)
        } else if strings.has_suffix(info.name, ".wgsl") {
            append(out, strings.clone(info.fullpath))
        }
    }
}

@(test)
test_spirv_compile_compute_features :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
enable f16;

override width = 8u;
override height = 2u;

struct Uniforms {
    m: mat2x2<f32>,
    v: vec2<f32>,
}

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read_write> out: array<vec4<f32>>;
@group(0) @binding(2) var<storage, read_write> counter: atomic<u32>;
var<workgroup> scratch: array<f32, 8>;

fn bump(p: ptr<function, i32>) {
    _ = p;
}

fn add_mat(a: mat2x2<f16>, b: mat2x2<f16>) -> mat2x2<f16> {
    return a + b;
}

@compute @workgroup_size(width, height, 1)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    var values = array(1, 2, 3, 4);
    bump(&values[gid.x & 3u]);
    let col = u.m * u.v + u.m[0];
    let idx = gid.x & 7u;
    scratch[idx] = col.x + f32(values[0]) + max(f32(values[0]), 0.0);
    workgroupBarrier();
    let loaded = workgroupUniformLoad(&scratch[0]);
    let old = atomicAdd(&counter, 1u);
    let f = add_mat(mat2x2<f16>(vec2(1h), vec2(2h)), mat2x2<f16>(vec2(3h), vec2(4h)));
    out[gid.x] = vec4<f32>(loaded + f32(f[0][0]), f32(old), 0.0, 1.0);
}
`
    words, ok := compile_source_owned(t, src, "compute_features")
    if !ok {
        return
    }
    defer delete(words)
    if !check_header(t, words, "compute_features") {
        return
    }
    testing.expect(t, has_opcode(words, Op_EntryPoint))
    testing.expect(t, has_opcode(words, Op_ExecutionMode))
    testing.expect(t, has_opcode(words, Op_ExtInst), "GLSL.std.450 extension instruction missing")
    testing.expect(t, !has_opcode(words, Op_ExecutionModeId), "unexpected LocalSizeId")
    testing.expect(t, has_static_local_size(words, 8, 2, 1), "missing default LocalSize")
    testing.expect(t, has_opcode(words, Op_AtomicIAdd))
    testing.expect(t, has_opcode(words, Op_ControlBarrier))
    testing.expect(t, has_opcode(words, Op_FConvert))
    testing.expect(t, validate_words(t, &vc, words, "compute_features"))
}

@(test)
test_spirv_compile_subgroups :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
enable subgroups;

struct Info {
    @builtin(num_subgroups) count: u32,
    @builtin(subgroup_size) size: u32,
};

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(4)
fn main(
    info: Info,
    @builtin(subgroup_id) group_id: u32,
    @builtin(subgroup_invocation_id) lane: u32,
) {
    let ballot = subgroupBallot(lane == 0u);
    let empty = subgroupBallot();
    let allv = subgroupAll(lane != 0u);
    let anyv = subgroupAny(lane == 0u);
    let sum = subgroupAdd(lane);
    let fsum = subgroupAdd(f32(lane));
    let vsum = subgroupAdd(vec2<f32>(f32(lane), 1.0));
    let product = subgroupMul(lane);
    let lo = subgroupMin(lane);
    let hi = subgroupMax(lane);
    let aand = subgroupAnd(lane);
    let oor = subgroupOr(lane);
    let xx = subgroupXor(lane);
    let ex = subgroupExclusiveAdd(lane);
    let im = subgroupInclusiveMul(lane);
    let bf = subgroupBroadcastFirst(lane);
    let bb = subgroupBroadcast(lane, 0u);
    let sh = subgroupShuffle(lane, lane);
    let sh_i32 = subgroupShuffle(lane, 0);
    let bb_i32 = subgroupBroadcast(lane, 0);
    let down = subgroupShuffleDown(lane, 1u);
    let up = subgroupShuffleUp(lane, 1u);
    let xor = subgroupShuffleXor(lane, 1u);
    let qb = quadBroadcast(lane, 1u);
    let qx = quadSwapX(lane);
    let qy = quadSwapY(lane);
    let qd = quadSwapDiagonal(lane);
    let elected = subgroupElect();
    let packed_s = pack4xI8Clamp(vec4<i32>(i32(lane) - 200, -200, 200, 0));
    let unpacked_s = unpack4xI8(packed_s);
    let packed_u = pack4xU8Clamp(vec4<u32>(lane, 300u, 2u, 3u));
    let unpacked_u = unpack4xU8(packed_u);
    out[0] = ballot.x + empty.y + u32(allv) + u32(anyv) + sum + product + lo + hi + aand + oor + xx + ex + im + bf + bb + bb_i32 + sh + sh_i32 + down + up + xor + qb + qx + qy + qd + u32(elected) + info.count + info.size + group_id + u32(unpacked_s.x) + unpacked_u.y;
    out[1] = u32(fsum) + u32(vsum.x) + u32(unpacked_s.y) + unpacked_u.x;
    subgroupBarrier();
}
`
    words, ok := compile_source_owned(t, src, "subgroups")
    if !ok {
        return
    }
    defer delete(words)
    if !check_header(t, words, "subgroups") {
        return
    }
    testing.expect(t, has_opcode(words, Op_EntryPoint))
    testing.expect(t, has_opcode(words, Op_ExecutionMode))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformBallot))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformAll))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformAny))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformIAdd))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformFAdd))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformIMul))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformUMin))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformUMax))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformBitwiseAnd))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformBitwiseOr))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformBitwiseXor))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformBroadcastFirst))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformShuffle))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformShuffleDown))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformShuffleUp))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformShuffleXor))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformQuadBroadcast))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformQuadSwap))
    testing.expect(t, has_opcode(words, Op_GroupNonUniformElect))
    testing.expect(t, has_opcode(words, Op_ControlBarrier))
    testing.expect(t, has_capability(words, Cap_GroupNonUniform))
    testing.expect(t, has_capability(words, Cap_GroupNonUniformVote))
    testing.expect(t, has_capability(words, Cap_GroupNonUniformArithmetic))
    testing.expect(t, has_capability(words, Cap_GroupNonUniformBallot))
    testing.expect(t, has_capability(words, Cap_GroupNonUniformShuffle))
    testing.expect(t, has_capability(words, Cap_GroupNonUniformShuffleRelative))
    testing.expect(t, has_capability(words, Cap_GroupNonUniformQuad))
    testing.expect(t, validate_words(t, &vc, words, "subgroups"))
}

@(test)
test_spirv_compile_atomic_textures :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
enable int64;

@group(0) @binding(0) var image_u: texture_storage_2d<r32uint, atomic>;
@group(0) @binding(1) var image_s: texture_storage_2d<r32sint, atomic>;
@group(0) @binding(2) var image_64: texture_storage_2d<r64uint, atomic>;

@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    textureAtomicAdd(image_u, vec2<i32>(0), lid);
    textureAtomicMin(image_u, vec2<i32>(0), 1u);
    textureAtomicMax(image_u, vec2<i32>(0), 1u);
    textureAtomicAnd(image_u, vec2<i32>(0), 1u);
    textureAtomicOr(image_u, vec2<i32>(0), 1u);
    textureAtomicXor(image_u, vec2<i32>(0), 1u);
    textureAtomicMin(image_s, vec2<i32>(0), -1i);
    textureAtomicMax(image_s, vec2<i32>(0), 1i);
    textureAtomicAdd(image_64, vec2<i32>(0), u64(lid));
}
`
    words, ok := compile_source_owned(t, src, "atomic_textures")
    if !ok {
        return
    }
    defer delete(words)
    if !check_header(t, words, "atomic_textures") {
        return
    }
    testing.expect(t, has_opcode(words, Op_ImageTexelPointer))
    testing.expect(t, has_opcode(words, Op_AtomicIAdd))
    testing.expect(t, has_opcode(words, Op_AtomicUMin))
    testing.expect(t, has_opcode(words, Op_AtomicUMax))
    testing.expect(t, has_opcode(words, Op_AtomicAnd))
    testing.expect(t, has_opcode(words, Op_AtomicOr))
    testing.expect(t, has_opcode(words, Op_AtomicXor))
    testing.expect(t, has_opcode(words, Op_AtomicSMin))
    testing.expect(t, has_opcode(words, Op_AtomicSMax))
    testing.expect(t, has_capability(words, Cap_Int64Atomics))
    testing.expect(t, has_capability(words, Cap_Int64ImageEXT))
    testing.expect(t, validate_words(t, &vc, words, "atomic_textures"))
}

@(test)
test_spirv_compile_vertex_fragment_io :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
struct VertexOutput {
    @builtin(position) @invariant position: vec4<f32>,
    @location(0) id: u32,
    @location(1) uv: vec2<f32>,
}

@vertex
fn vs(
    @builtin(vertex_index) vertex_index: u32,
    @location(0) instance_id: u32,
) -> VertexOutput {
    let id = vertex_index + instance_id;
    return VertexOutput(vec4<f32>(f32(vertex_index), 0.0, 0.0, 1.0), id, vec2<f32>(0.25, 0.75));
}

struct FragmentOutput {
    @builtin(frag_depth) depth: f32,
    @builtin(sample_mask) sample_mask: u32,
    @location(0) color: vec4<f32>,
}

@fragment
fn fs(
    in: VertexOutput,
    @builtin(front_facing) front_facing: bool,
    @builtin(sample_index) sample_index: u32,
    @builtin(sample_mask) sample_mask: u32,
) -> FragmentOutput {
    let mask = sample_mask | (1u << sample_index);
    let shade = select(0.25, 0.75, front_facing);
    return FragmentOutput(0.5, mask, vec4<f32>(in.uv, f32(in.id + mask), shade));
}
`
    words, ok := compile_source_owned(t, src, "vertex_fragment_io")
    if !ok {
        return
    }
    defer delete(words)
    if !check_header(t, words, "vertex_fragment_io") {
        return
    }
    testing.expect(t, has_opcode(words, Op_EntryPoint))
    testing.expect(t, has_opcode(words, Op_Decorate))
    testing.expect(t, has_opcode(words, Op_ExecutionMode))
    testing.expect(t, validate_words(t, &vc, words, "vertex_fragment_io"))
}

@(test)
test_spirv_compile_corpus_examples :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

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
    spirv_collect_wgsl_files(examples_dir, &files)
    if len(files) == 0 {
        testing.expect(t, false, "no example WGSL files found")
        return
    }

    checked := 0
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
            testing.expectf(t, false, "%s: parse failed", path)
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            failures += 1
            continue
        }
        lowered := lower_module(parsed.unit, src)
        if len(lowered.diagnostics) > 0 {
            testing.expectf(t, false, "%s: lower failed: %s", path, lowered.diagnostics[0].message)
            lower_result_destroy(&lowered)
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            failures += 1
            continue
        }
        result := spirv_compile(lowered.module)
        ok := spirv_result_ok(&result) && len(result.words) > 0
        if !ok {
            message :=
                len(result.diagnostics) > 0 ? result.diagnostics[0].message : "unknown error"
            testing.expectf(t, false, "%s: SPIR-V spirv_compile failed: %s", path, message)
        } else if !check_header(t, result.words, path) {
            ok = false
        } else if !validate_words(t, &vc, result.words, path) {
            ok = false
        }
        if !ok {
            failures += 1
        } else {
            checked += 1
        }
        spirv_result_destroy(&result)
        lower_result_destroy(&lowered)
        wgsl_parse_result_destroy(&parsed)
        delete(data)
        if failures >= 5 {
            break
        }
    }
    testing.expectf(t, checked >= 30, "expected at least 30 compiled examples, got %d", checked)
    testing.expectf(t, failures == 0, "%d example compilation failures", failures)
}

@(private = "file")
cts_features_from_unit :: proc(
    unit: ^Wgsl_Translation_Unit,
    all_language_features := false,
) -> valid_Features {
    if all_language_features {
        return features_from_unit(unit, true)
    }
    f := features_from_unit(unit, false)
    f.packed_4x8_integer_dot_product = true
    f.unrestricted_pointer_parameters = true
    f.readonly_and_readwrite_storage_textures = true
    return f
}


@(private = "file")
check_webgpu_cts_case :: proc(
    t: ^testing.T,
    vc: ^spirv_Val_Context,
    root: string,
    rel_path: string,
    expected_valid: bool,
    label: string,
    all_language_features := false,
) -> bool {
    path := strings.concatenate({root, "/", rel_path})
    defer delete(path)
    data, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        testing.expectf(t, false, "%s: failed to read %s", label, path)
        return false
    }
    defer delete(data)
    src := string(data)

    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    if !wgsl_parse_ok(&parsed) {
        if expected_valid {
            message := len(parsed.diagnostics) > 0 ? parsed.diagnostics[0].message : "parse error"
            testing.expectf(t, false, "%s: expected valid, parse failed: %s", label, message)
            return false
        }
        return true
    }

    lowered := lower_module(parsed.unit, src)
    defer lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        if expected_valid {
            testing.expectf(
                t,
                false,
                "%s: expected valid, lower failed: %s",
                label,
                lowered.diagnostics[0].message,
            )
            return false
        }
        return true
    }

    checked := valid_module(lowered.module, Valid_Options {
            features = cts_features_from_unit(parsed.unit, all_language_features),
            limits = Valid_Limits {
                max_compute_workgroup_size_x          = max(u32),
                max_compute_workgroup_size_y          = max(u32),
                max_compute_workgroup_size_z          = max(u32),
                max_compute_invocations_per_workgroup = max(u32),
                max_bind_groups                       = max(u32),
                max_bindings_per_bind_group           = max(u32),
            },
        })
    defer valid_result_destroy(&checked)
    if !valid_result_ok(&checked) {
        if expected_valid {
            message :=
                len(checked.diagnostics) > 0 ? checked.diagnostics[0].message : "validation error"
            testing.expectf(t, false, "%s: expected valid, validation failed: %s", label, message)
            return false
        }
        return true
    }

    if !expected_valid {
        testing.expectf(t, false, "%s: expected invalid but was accepted", label)
        return false
    }

    compiled := spirv_compile(lowered.module)
    defer spirv_result_destroy(&compiled)
    if !spirv_result_ok(&compiled) || len(compiled.words) == 0 {
        message :=
            len(compiled.diagnostics) > 0 ? compiled.diagnostics[0].message : "unknown error"
        testing.expectf(t, false, "%s: SPIR-V spirv_compile failed: %s", label, message)
        return false
    }
    if !check_header(t, compiled.words, label) {
        return false
    }
    if len(lowered.module.entry_points) > 0 {
        if !validate_words(t, vc, compiled.words, label) {
            return false
        }
    }
    return true
}

@(test)
test_spirv_webgpu_cts_validation :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

    root := strings.concatenate({#directory, "/../../tests/testdata/corpus/webgpu-cts"})
    defer delete(root)
    manifest_path := strings.concatenate({root, "/cases.tsv"})
    defer delete(manifest_path)
    data, err := os.read_entire_file(manifest_path, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read WebGPU CTS manifest: %v", err)
        return
    }
    defer delete(data)
    lines := strings.split_lines(string(data))
    defer delete(lines)

    checked := 0
    failures := 0
    valid_count := 0
    invalid_count := 0
    for line, line_index in lines {
        if line_index == 0 || len(strings.trim_space(line)) == 0 {
            continue
        }
        fields := strings.split(line, "\t")
        defer delete(fields)
        if len(fields) < 4 {
            continue
        }
        expected_valid := fields[0] == "1"
        label := strings.concatenate({
            "webgpu-cts/",
            fields[1],
            " (",
            fields[2],
            " ",
            fields[3],
            ")",
        })
        ok := check_webgpu_cts_case(t, &vc, root, fields[1], expected_valid, label)
        delete(label)
        if ok {
            checked += 1
            if expected_valid {
                valid_count += 1
            } else {
                invalid_count += 1
            }
        } else {
            failures += 1
            if failures >= 10 {
                break
            }
        }
    }
    testing.expectf(t, checked >= 6000, "expected at least 6000 WebGPU CTS cases, got %d", checked)
    testing.expectf(
        t,
        valid_count > 0 && invalid_count > 0,
        "expected valid and invalid CTS cases",
    )
    testing.expectf(t, failures == 0, "%d WebGPU CTS case failures", failures)
}

@(test)
test_spirv_webgpu_cts_extensions_validation :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

    root := strings.concatenate({#directory, "/../../tests/testdata/corpus/webgpu-cts-extensions"})
    defer delete(root)
    manifest_path := strings.concatenate({root, "/cases.tsv"})
    defer delete(manifest_path)
    data, err := os.read_entire_file(manifest_path, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read WebGPU CTS extensions manifest: %v", err)
        return
    }
    defer delete(data)
    lines := strings.split_lines(string(data))
    defer delete(lines)

    checked := 0
    failures := 0
    valid_count := 0
    invalid_count := 0
    for line, line_index in lines {
        if line_index == 0 || len(strings.trim_space(line)) == 0 {
            continue
        }
        fields := strings.split(line, "\t")
        defer delete(fields)
        if len(fields) < 4 {
            continue
        }
        expected_valid := fields[0] == "1"
        label := strings.concatenate({
            "webgpu-cts-extensions/",
            fields[1],
            " (",
            fields[2],
            " ",
            fields[3],
            ")",
        })
        ok := check_webgpu_cts_case(t, &vc, root, fields[1], expected_valid, label, true)
        delete(label)
        if ok {
            checked += 1
            if expected_valid {
                valid_count += 1
            } else {
                invalid_count += 1
            }
        } else {
            failures += 1
            if failures >= 10 {
                break
            }
        }
    }
    testing.expectf(
        t,
        checked >= 4900,
        "expected at least 2500 WebGPU CTS extension cases, got %d",
        checked,
    )
    testing.expectf(
        t,
        valid_count > 0 && invalid_count > 0,
        "expected valid and invalid CTS extension cases",
    )
    testing.expectf(t, failures == 0, "%d WebGPU CTS extension case failures", failures)
}

@(test)
test_spirv_compile_naga_corpus_core :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

    root := strings.concatenate({#directory, "/../../tests/testdata/corpus/naga/"})
    defer delete(root)
    infos, err := os.read_all_directory_by_path(root, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read Naga corpus directory: %v", err)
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
        result := spirv_compile(lowered.module)
        ok := spirv_result_ok(&result) && len(result.words) > 0
        if !ok {
            message :=
                len(result.diagnostics) > 0 ? result.diagnostics[0].message : "unknown error"
            testing.expectf(t, false, "%s: SPIR-V spirv_compile failed: %s", info.name, message)
        } else if !check_header(t, result.words, info.name) {
            ok = false
        } else if len(lowered.module.entry_points) > 0 {
            // A module with no entry points cannot satisfy the Vulkan
            // environment's entry-point requirement, so only validate modules
            // that actually define one.
            if !validate_words(t, &vc, result.words, info.name) {
                ok = false
            }
        }
        if !ok {
            failures += 1
            if failures >= 5 {
                spirv_result_destroy(&result)
                lower_result_destroy(&lowered)
                wgsl_parse_result_destroy(&parsed)
                delete(data)
                break
            }
        } else {
            checked += 1
        }
        spirv_result_destroy(&result)
        lower_result_destroy(&lowered)
        wgsl_parse_result_destroy(&parsed)
        delete(data)
    }
    // Core validation now rejects additional feature-gated corpus files
    // (pointer composite access, atomic workgroupUniformLoad, etc.).
    testing.expectf(
        t,
        checked >= 145,
        "expected at least 145 compiled corpus files, got %d",
        checked,
    )
    testing.expectf(t, failures == 0, "%d corpus compilation failures", failures)
}

@(test)
test_spirv_compile_f7_mesh_shaders :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@task @workgroup_size(1)
fn ts() -> @builtin(mesh_task_size) vec3<u32> {
    return vec3<u32>(1u, 1u, 1u);
}

@mesh(mesh_out) @workgroup_size(1)
fn ms() {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.vertices[0].pos = vec4<f32>(0.0);
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
}
`
    words, ok := compile_source_owned(t, src, "f7_mesh")
    if !ok {
        return
    }
    defer delete(words)
    if !check_header(t, words, "f7_mesh") {
        return
    }
    testing.expect_value(t, words[1], 0x00010400)
    testing.expect(t, has_capability(words, Cap_MeshShadingEXT))
    testing.expect(t, has_opcode(words, Op_EmitMeshTasksEXT))
    testing.expect(t, has_opcode(words, Op_SetMeshOutputsEXT))
    loops, loops_ok := loop_merges_are_reachable(words)
    testing.expectf(t, loops >= 2, "expected mesh output copy loops, got %d", loops)
    testing.expect(t, loops_ok, "mesh copy loop merge must be reachable by a branch")
    testing.expect(t, validate_words(t, &vc, words, "f7_mesh"))
}

@(test)
test_spirv_compile_f97_mesh_multiview_and_points :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

    multiview_src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main(@builtin(view_index) view: u32) {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
    if (view == 0u) {
        mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
        mesh_out.vertices[1].pos = vec4<f32>(3.0, -1.0, 0.0, 1.0);
        mesh_out.vertices[2].pos = vec4<f32>(-1.0, 3.0, 0.0, 1.0);
    } else {
        mesh_out.vertices[0].pos = vec4<f32>(-0.5, -0.5, 0.0, 1.0);
        mesh_out.vertices[1].pos = vec4<f32>(0.5, -0.5, 0.0, 1.0);
        mesh_out.vertices[2].pos = vec4<f32>(0.0, 0.5, 0.0, 1.0);
    }
}

@fragment
fn frag_main(@builtin(view_index) view: u32) -> @location(0) vec4<f32> {
    if (view == 0u) {
        return vec4<f32>(1.0, 0.0, 0.0, 1.0);
    }
    return vec4<f32>(0.0, 0.0, 1.0, 1.0);
}
`
    multiview_words, multiview_ok := compile_source_owned(t, multiview_src, "f97_mesh_multiview")
    if !multiview_ok {
        return
    }
    defer delete(multiview_words)
    if check_header(t, multiview_words, "f97_mesh_multiview") {
        testing.expect(t, has_capability(multiview_words, Cap_MeshShadingEXT))
        testing.expect(t, has_capability(multiview_words, Cap_MultiView))
        testing.expect(t, has_spirv_builtin(multiview_words, Bi_ViewIndex))
        testing.expect(t, validate_words(t, &vc, multiview_words, "f97_mesh_multiview"))
    }

    points_src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(point_index) index: u32,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 1>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main() {
    mesh_out.vertex_count = 1u;
    mesh_out.primitive_count = 1u;
    mesh_out.vertices[0].pos = vec4<f32>(-0.375, 0.125, 0.0, 1.0);
    mesh_out.primitives[0].index = 0u;
}

@fragment
fn frag_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`
    points_words, points_ok := compile_source_owned(t, points_src, "f97_mesh_points")
    if !points_ok {
        return
    }
    defer delete(points_words)
    if check_header(t, points_words, "f97_mesh_points") {
        testing.expect(t, has_capability(points_words, Cap_MeshShadingEXT))
        testing.expect(t, has_execution_mode(points_words, EMode_OutputPoints))
        testing.expect(t, has_spirv_builtin(points_words, Bi_PrimitivePointIndicesEXT))
        testing.expect(t, validate_words(t, &vc, points_words, "f97_mesh_points"))
    }

    per_primitive_src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
    @per_primitive @location(1) colorMask: vec4<f32>,
}
struct PrimIn {
    @per_primitive @location(1) colorMask: vec4<f32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main() {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[1].pos = vec4<f32>(3.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[2].pos = vec4<f32>(-1.0, 3.0, 0.0, 1.0);
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
    mesh_out.primitives[0].colorMask = vec4<f32>(1.0, 0.0, 1.0, 1.0);
}

@fragment
fn frag_main(prim: PrimIn) -> @location(0) vec4<f32> {
    return prim.colorMask;
}
`
    per_primitive_words, per_primitive_ok := compile_source_owned(
        t,
        per_primitive_src,
        "f97_mesh_per_primitive",
    )
    if !per_primitive_ok {
        return
    }
    defer delete(per_primitive_words)
    if check_header(t, per_primitive_words, "f97_mesh_per_primitive") {
        testing.expect(t, has_capability(per_primitive_words, Cap_MeshShadingEXT))
        // Both the mesh primitive output and the matching fragment input must
        // carry PerPrimitiveEXT for cross-stage interface matching.
        testing.expectf(
            t,
            count_decorations(per_primitive_words, Dec_PerPrimitiveEXT) >= 2,
            "expected PerPrimitiveEXT decorations on mesh output and fragment input",
        )
        testing.expect(t, validate_words(t, &vc, per_primitive_words, "f97_mesh_per_primitive"))
    }
}

@(test)
test_spirv_compile_f7_ray_tracing :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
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
    words, ok := compile_source_owned(t, src, "f7_ray_pipeline")
    if !ok {
        return
    }
    defer delete(words)
    if !check_header(t, words, "f7_ray_pipeline") {
        return
    }
    testing.expect_value(t, words[1], 0x00010400)
    testing.expect(t, has_capability(words, Cap_RayTracingKHR))
    testing.expect(t, has_opcode(words, Op_TypeAccelerationStructureKHR))
    testing.expect(t, has_opcode(words, Op_TraceRayKHR))
    testing.expect(t, validate_words(t, &vc, words, "f7_ray_pipeline"))
}

@(test)
test_spirv_compile_f7_invocation_reorder :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
enable ray_tracing_pipeline;
enable ray_tracing_invocation_reorder;
enable ray_query;

@group(0) @binding(0) var acc: acceleration_structure;
var<ray_payload> payload: vec4<f32>;

@ray_generation
fn rg() {
    var ho: hit_object;
    let desc = RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0));
    hitObjectTraceRay(&ho, acc, desc, &payload);
    reorderThread(&ho);
    if hitObjectIsHit(&ho) {
        let isect = hitObjectGetIntersection(&ho);
        payload = vec4<f32>(f32(isect.t));
    }
    hitObjectExecuteShader(&ho, &payload);

    var rq: ray_query;
    rayQueryInitialize(&rq, acc, desc);
    while (rayQueryProceed(&rq)) {}
    hitObjectRecordFromQuery(&ho, &rq);
    hitObjectRecordMiss(&ho, desc);
    hitObjectRecordEmpty(&ho);
}
`
    words, ok := compile_source_owned(t, src, "f7_invocation_reorder")
    if !ok {
        return
    }
    defer delete(words)
    if !check_header(t, words, "f7_invocation_reorder") {
        return
    }
    testing.expect_value(t, words[1], 0x00010400)
    testing.expect(t, has_capability(words, Cap_ShaderInvocationReorderEXT))
    testing.expect(t, has_capability(words, Cap_RayTracingKHR))
    testing.expect(t, has_capability(words, Cap_RayQueryKHR))
    testing.expect(t, has_opcode(words, Op_TypeHitObjectEXT))
    testing.expect(t, has_opcode(words, Op_HitObjectTraceRayEXT))
    testing.expect(t, has_opcode(words, Op_ReorderThreadWithHitObjectEXT))
    testing.expect(t, has_opcode(words, Op_HitObjectIsHitEXT))
    testing.expect(t, has_opcode(words, Op_HitObjectGetHitKindEXT))
    testing.expect(t, has_opcode(words, Op_HitObjectGetAttributesEXT))
    testing.expect(t, has_opcode(words, Op_HitObjectExecuteShaderEXT))
    testing.expect(t, has_opcode(words, Op_HitObjectRecordFromQueryEXT))
    testing.expect(t, has_opcode(words, Op_HitObjectRecordMissEXT))
    testing.expect(t, has_opcode(words, Op_HitObjectRecordEmptyEXT))
    testing.expect(t, validate_words(t, &vc, words, "f7_invocation_reorder"))
}

@(test)
test_spirv_compile_f7_binding_arrays_and_cooperative :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

    binding_src := `
enable binding_array;
@group(0) @binding(0) var texs: binding_array<texture_2d<f32>>;
@fragment
fn fs(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    return textureLoad(texs[0], vec2<i32>(0, 0), 0);
}
`
    words, ok := compile_source_owned(t, binding_src, "f7_binding_array")
    if !ok {
        return
    }
    defer delete(words)
    if check_header(t, words, "f7_binding_array") {
        testing.expect(t, has_capability(words, Cap_RuntimeDescriptorArray))
        testing.expect(t, has_capability(words, Cap_SampledImageArrayDynamicIndexing))
        testing.expect(t, has_capability(words, Cap_SampledImageArrayNonUniformIndexing))
        testing.expect(t, validate_words(t, &vc, words, "f7_binding_array"))
    }

    coop_src := `
enable cooperative_matrix;
var<private> a: coop_mat8x8<f32, A>;
var<private> b: coop_mat8x8<f32, B>;
@group(0) @binding(0) var<storage, read_write> mem: array<f32>;
@compute @workgroup_size(8, 8, 1)
fn cs() {
    var c = coopLoad<coop_mat8x8<f32, C>>(&mem[0]);
    let d = coopMultiplyAdd(a, b, c);
    coopStore(d, &mem[0]);
}
`
    coop_words, coop_ok := compile_source_owned(t, coop_src, "f7_cooperative_matrix")
    if !coop_ok {
        return
    }
    defer delete(coop_words)
    if check_header(t, coop_words, "f7_cooperative_matrix") {
        testing.expect(t, has_capability(coop_words, Cap_CooperativeMatrixKHR))
        testing.expect(t, has_opcode(coop_words, Op_TypeCooperativeMatrixKHR))
        testing.expect(t, has_opcode(coop_words, Op_CooperativeMatrixLoadKHR))
        testing.expect(t, has_opcode(coop_words, Op_CooperativeMatrixStoreKHR))
        testing.expect(t, has_opcode(coop_words, Op_CooperativeMatrixMulAddKHR))
        testing.expect(t, validate_words(t, &vc, coop_words, "f7_cooperative_matrix"))
    }
}

@(test)
test_spirv_compile_f7_quick_wins :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

    debug_src := `
enable debug_printf;
@compute @workgroup_size(1)
fn cs(@builtin(global_invocation_id) id: vec3<u32>) {
    debugPrintf("id: %u", id.x);
}
`
    debug_words, debug_ok := compile_source_owned(t, debug_src, "f7_debug_printf")
    if !debug_ok {
        return
    }
    defer delete(debug_words)
    if check_header(t, debug_words, "f7_debug_printf") {
        testing.expect(t, has_opcode(debug_words, Op_String))
        testing.expect(t, has_opcode(debug_words, Op_ExtInst))
        testing.expect(t, validate_words(t, &vc, debug_words, "f7_debug_printf"))
    }

    clip_src := `
enable clip_distances;
struct VertexOut {
    @builtin(position) position: vec4<f32>,
    @builtin(clip_distances) distances: array<f32, 1>,
}
@vertex
fn vs() -> VertexOut {
    var out: VertexOut;
    out.position = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    out.distances[0] = 0.5;
    return out;
}
`
    clip_words, clip_ok := compile_source_owned(t, clip_src, "f7_clip_distances")
    if !clip_ok {
        return
    }
    defer delete(clip_words)
    if check_header(t, clip_words, "f7_clip_distances") {
        testing.expect(t, has_capability(clip_words, Cap_ClipDistance))
        testing.expect(t, validate_words(t, &vc, clip_words, "f7_clip_distances"))
    }

    per_vertex_src := `
enable per_vertex;
@fragment
fn fs(@location(0) @interpolate(per_vertex) v: array<f32, 3>) -> @location(0) vec4<f32> {
    return vec4<f32>(v[0], v[1], v[2], 1.0);
}
`
    per_vertex_words, per_vertex_ok := compile_source_owned(t, per_vertex_src, "f7_per_vertex")
    if !per_vertex_ok {
        return
    }
    defer delete(per_vertex_words)
    if check_header(t, per_vertex_words, "f7_per_vertex") {
        testing.expect(t, has_capability(per_vertex_words, Cap_FragmentBarycentricKHR))
        testing.expect(t, validate_words(t, &vc, per_vertex_words, "f7_per_vertex"))
    }

    draw_src := `
enable draw_index;
@vertex
fn vs(@builtin(draw_index) index: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(f32(index), 0.0, 0.0, 1.0);
}
`
    draw_words, draw_ok := compile_source_owned(t, draw_src, "f7_draw_index")
    if !draw_ok {
        return
    }
    defer delete(draw_words)
    if check_header(t, draw_words, "f7_draw_index") {
        testing.expect(t, has_capability(draw_words, Cap_DrawParameters))
        testing.expect(t, validate_words(t, &vc, draw_words, "f7_draw_index"))
    }
}


@(test)
test_spirv_compile_f8_extensions :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

    check_words :: proc(t: ^testing.T, vc: ^spirv_Val_Context, words: []u32, label: string) {
        if check_header(t, words, label) {
            testing.expectf(
                t,
                validate_words(t, vc, words, label),
                "%s: SPIR-V validation failed",
                label,
            )
        }
    }

    depth_less_src := `
@fragment
fn main() -> @builtin(frag_depth, less) f32 {
    return 0.25;
}
`
    depth_less_words, depth_less_ok := compile_source_owned(
        t,
        depth_less_src,
        "f8_frag_depth_less",
    )
    if depth_less_ok {
        defer delete(depth_less_words)
        if check_header(t, depth_less_words, "f8_frag_depth_less") {
            testing.expect(t, has_execution_mode(depth_less_words, EMode_DepthReplacing))
            testing.expect(t, has_execution_mode(depth_less_words, EMode_DepthLess))
            testing.expect(t, validate_words(t, &vc, depth_less_words, "f8_frag_depth_less"))
        }
    }

    depth_greater_src := `
@fragment
fn main() -> @builtin(frag_depth, greater) f32 {
    return 0.25;
}
`
    depth_greater_words, depth_greater_ok := compile_source_owned(
        t,
        depth_greater_src,
        "f8_frag_depth_greater",
    )
    if depth_greater_ok {
        defer delete(depth_greater_words)
        if check_header(t, depth_greater_words, "f8_frag_depth_greater") {
            testing.expect(t, has_execution_mode(depth_greater_words, EMode_DepthGreater))
            testing.expect(t, validate_words(t, &vc, depth_greater_words, "f8_frag_depth_greater"))
        }
    }

    linear_src := `
@group(0) @binding(0) var<storage, read_write> out: array<u32, 64>;
@compute @workgroup_size(4, 2, 1)
fn main(@builtin(workgroup_index) wi: u32, @builtin(global_invocation_index) gi: u32) {
    out[wi] = gi;
}
`
    linear_words, linear_ok := compile_source_owned(t, linear_src, "f8_linear_indexing")
    if linear_ok {
        defer delete(linear_words)
        if check_header(t, linear_words, "f8_linear_indexing") {
            testing.expect(t, validate_words(t, &vc, linear_words, "f8_linear_indexing"))
        }
    }

    subgroup_src := `
enable subgroups;
enable subgroup_id;
enable subgroup_size_control;
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;
@compute @workgroup_size(16) @subgroup_size(8)
fn main(@builtin(subgroup_id) sid: u32, @builtin(num_subgroups) nsg: u32) {
    out[0] = subgroupAdd(sid) + nsg;
}
`
    subgroup_words, subgroup_ok := compile_source_owned(t, subgroup_src, "f8_subgroups")
    if subgroup_ok {
        defer delete(subgroup_words)
        if check_header(t, subgroup_words, "f8_subgroups") {
            testing.expect(t, has_capability(subgroup_words, Cap_GroupNonUniform))
            testing.expect(t, has_opcode(subgroup_words, Op_GroupNonUniformIAdd))
            testing.expect(t, !has_opcode(subgroup_words, Op_ExecutionModeId))
            testing.expect(t, validate_words(t, &vc, subgroup_words, "f8_subgroups"))
        }
    }

    atomic_vec_src := `
enable atomic_vec2u_min_max;
@group(0) @binding(0) var<storage, read_write> a: atomic<vec2<u32>>;
@compute @workgroup_size(1)
fn main() {
    atomicStoreMin(&a, vec2<u32>(1u, 2u));
    atomicStoreMax(&a, vec2<u32>(3u, 4u));
}
`
    atomic_vec_words, atomic_vec_ok := compile_source_owned(t, atomic_vec_src, "f8_atomic_vec2u")
    if atomic_vec_ok {
        defer delete(atomic_vec_words)
        if check_header(t, atomic_vec_words, "f8_atomic_vec2u") {
            testing.expect(t, has_capability(atomic_vec_words, Cap_Int64Atomics))
            testing.expect(t, has_opcode(atomic_vec_words, Op_AtomicUMax))
            testing.expect(t, has_opcode(atomic_vec_words, Op_AtomicUMin))
            testing.expect(t, validate_words(t, &vc, atomic_vec_words, "f8_atomic_vec2u"))
        }
    }

    texture_src := `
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
    texture_words, texture_ok := compile_source_owned(t, texture_src, "f8_storage_textures")
    if texture_ok {
        defer delete(texture_words)
        if check_header(t, texture_words, "f8_storage_textures") {
            testing.expect(t, has_opcode(texture_words, Op_ImageRead))
            testing.expect(t, has_opcode(texture_words, Op_ImageWrite))
            testing.expect(t, validate_words(t, &vc, texture_words, "f8_storage_textures"))
        }
    }

    pointers_src := `
requires buffer_view;
@group(0) @binding(0) var<storage> raw: buffer;
@group(0) @binding(1) var<storage, read_write> dst: buffer<64>;
@group(0) @binding(2) var<storage, read_write> out: array<u32, 4>;
@group(0) @binding(3) var tex: texture_2d<f32>;
@group(0) @binding(4) var samp: sampler;
var<workgroup> wg: array<vec4<f32>, 2>;
var<workgroup> wv: vec4<u32>;

fn bump(p: ptr<workgroup, array<vec4<f32>, 2>>, q: ptr<storage, u32, read_write>, i: u32) {
    (*p)[i].x = 1.0;
    p[i].yw = vec2<f32>(2.0, 3.0);
    *q = *q + 1u;
}

@compute @workgroup_size(1)
fn cs() {
    let view = bufferView<u32>(&raw, 0);
    let arr = bufferArrayView<array<u32>>(&dst, 0, 64);
    out[0] = *view + (*arr)[0] + bufferLength(&raw);
    bump(&wg, &out[1], 0u);
    let vp = &wv;
    vp.x = 1u;
    var v = vec4<u32>(1u, 2u, 3u, 4u);
    v.xz = vec2<u32>(5u, 6u);
    v.y += 1u;
    v = v.wzyx;
    out[3] = v.x;
    let t = tex;
    let s = samp;
    let c = textureSampleLevel(t, s, vec2<f32>(0.0), 0.0);
    out[3] = out[3] + u32(c.x);
}
`
    pointer_words, pointer_ok := compile_source_owned(
        t,
        pointers_src,
        "f8_pointers_and_buffer_view",
    )
    if pointer_ok {
        defer delete(pointer_words)
        if check_header(t, pointer_words, "f8_pointers_and_buffer_view") {
            testing.expect(t, has_capability(pointer_words, Cap_VariablePointers))
            testing.expect(t, validate_words(t, &vc, pointer_words, "f8_pointers_and_buffer_view"))
        }
    }

    std_layout_src := `
requires uniform_buffer_standard_layout;
struct U {
    a: array<f32, 4>,
    b: f32,
}
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var<storage, read_write> out: u32;
@compute @workgroup_size(1)
fn main() {
    out = bitcast<u32>(u.a[1] + u.b);
}
`
    std_words, std_ok := compile_source_owned(t, std_layout_src, "f8_uniform_standard_layout")
    if std_ok {
        defer delete(std_words)
        check_words(t, &vc, std_words, "f8_uniform_standard_layout")
    }
}


@(test)
test_spirv_compile_f86_buffer_views :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)

    storage_src := `
requires buffer_view;

struct S {
    a: vec4<u32>,
    b: array<u32, 2>,
}

@group(0) @binding(0) var<storage, read_write> raw: buffer<128>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 8>;
var<workgroup> wg: buffer<64>;

fn len_unsized(p: ptr<storage, buffer, read_write>) -> u32 {
    return bufferLength(p);
}
fn add_ten(p: ptr<storage, u32, read_write>) {
    *p = *p + 10u;
}
fn view_len(p: ptr<storage, array<u32>, read_write>) -> u32 {
    return arrayLength(p);
}

@compute @workgroup_size(1)
fn main() {
    let w1 = bufferView<u32>(&raw, 4);
    *w1 = 7u;
    add_ten(w1);
    let v2 = bufferView<vec2<u32>>(&raw, 8);
    *v2 = vec2<u32>(11u, 13u);
    let words = bufferArrayView<array<u32>>(&raw, 16, 32);
    words[3] = 19u;
    let m = bufferView<mat2x2<f32>>(&raw, 80);
    *m = mat2x2<f32>(vec2<f32>(1.0, 2.0), vec2<f32>(3.0, 4.0));
    let sv = bufferView<S>(&raw, 96);
    sv.b[1] = 6u;
    let wg1 = bufferView<u32>(&wg, 12);
    *wg1 = 31u;
    out[0] = *w1 + len_unsized(&raw) + bufferLength(&raw) + bufferLength(&wg);
    out[1] = view_len(words) + arrayLength(words);
}
`

    storage_words, storage_ok := compile_source_owned(t, storage_src, "f86_storage_views")
    if storage_ok {
        defer delete(storage_words)
        if check_header(t, storage_words, "f86_storage_views") {
            testing.expect(t, !has_opcode(storage_words, Op_Undef))
            testing.expect(t, !has_opcode(storage_words, Op_ArrayLength))
            testing.expect(t, has_opcode(storage_words, Op_ShiftRightLogical))
            testing.expect(t, has_opcode(storage_words, Op_AccessChain))
            testing.expect(t, has_opcode(storage_words, Op_Store))
            testing.expect(t, has_opcode(storage_words, Op_FunctionCall))
            testing.expect(t, validate_words(t, &vc, storage_words, "f86_storage_views"))
        }
    }

    unsized_src := `
requires buffer_view;
@group(0) @binding(0) var<storage, read_write> raw: buffer;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 4>;

fn dyn_len(p: ptr<storage, buffer, read_write>) -> u32 {
    return bufferLength(p);
}

@compute @workgroup_size(1)
fn main() {
    let v = bufferView<array<u32>>(&raw, 8);
    out[0] = bufferLength(&raw) + dyn_len(&raw) + arrayLength(v);
}
`
    unsized_words, unsized_ok := compile_source_owned(t, unsized_src, "f86_unsized_buffer")
    if unsized_ok {
        defer delete(unsized_words)
        if check_header(t, unsized_words, "f86_unsized_buffer") {
            testing.expect(t, has_opcode(unsized_words, Op_ArrayLength))
            testing.expect(t, has_opcode(unsized_words, Op_ISub))
            testing.expect(t, has_opcode(unsized_words, Op_UDiv))
            testing.expect(t, validate_words(t, &vc, unsized_words, "f86_unsized_buffer"))
        }
    }

    uniform_src := `
requires buffer_view;
@group(0) @binding(0) var<uniform> ub: buffer<64>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 4>;

fn usum(p: ptr<uniform, buffer<64>>, q: ptr<uniform, buffer>) -> u32 {
    let v = bufferView<vec4<u32>>(p, 16);
    let x = *v;
    return x.x + x.y + x.z + x.w + bufferLength(p) + bufferLength(q);
}

@compute @workgroup_size(1)
fn main() {
    out[0] = usum(&ub, &ub);
}
`
    uniform_words, uniform_ok := compile_source_owned(t, uniform_src, "f86_uniform_buffer")
    if uniform_ok {
        defer delete(uniform_words)
        if check_header(t, uniform_words, "f86_uniform_buffer") {
            testing.expect(t, !has_opcode(uniform_words, Op_ArrayLength))
            testing.expect(t, !has_opcode(uniform_words, Op_Undef))
            testing.expect(t, validate_words(t, &vc, uniform_words, "f86_uniform_buffer"))
        }
    }

    override_src := `
requires buffer_view;
override o: u32 = 64u;
var<workgroup> wg: buffer<o>;
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main() {
    let v = bufferView<u32>(&wg, 4);
    *v = 7u;
    out[0] = *v + bufferLength(&wg);
}
`
    override_words, override_ok := compile_source_owned(t, override_src, "f86_override_workgroup")
    if override_ok {
        defer delete(override_words)
        if check_header(t, override_words, "f86_override_workgroup") {
            testing.expect(t, !has_opcode(override_words, Op_Undef))
            testing.expect(t, validate_words(t, &vc, override_words, "f86_override_workgroup"))
        }
    }

    f16_src := `
enable f16;
requires buffer_view;
@group(0) @binding(0) var<storage, read_write> raw: buffer<64>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main() {
    let a = bufferView<f16>(&raw, 2);
    *a = f16(1.5);
    let v = bufferView<vec3<f16>>(&raw, 8);
    *v = vec3<f16>(f16(1.0), f16(2.0), f16(3.0));
    let arr = bufferArrayView<array<f16>>(&raw, 0, 16);
    out[0] = u32(*a) + arrayLength(arr);
}
`
    f16_words, f16_ok := compile_source_owned(t, f16_src, "f86_f16_buffer_view")
    if f16_ok {
        defer delete(f16_words)
        if check_header(t, f16_words, "f86_f16_buffer_view") {
            testing.expect(t, has_capability(f16_words, Cap_Float16))
            testing.expect(t, has_capability(f16_words, Cap_Int16))
            testing.expect(t, has_opcode(f16_words, Op_Bitcast))
            testing.expect(t, validate_words(t, &vc, f16_words, "f86_f16_buffer_view"))
        }
    }
}

@(test)
test_spirv_workgroup_zero_initialize_mode :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
var<workgroup> scratch: array<u32, 4>;

@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    scratch[lid & 3u] = lid;
}
`
    polyfill_words, polyfill_ok := compile_source_owned(t, src, "workgroup_zero_init_polyfill")
    if polyfill_ok {
        defer delete(polyfill_words)
        if check_header(t, polyfill_words, "workgroup_zero_init_polyfill") {
            testing.expect(t, has_opcode(polyfill_words, Op_ControlBarrier))
            testing.expect(t, !workgroup_variable_has_initializer(polyfill_words))
            testing.expect(
                t,
                validate_words(t, &vc, polyfill_words, "workgroup_zero_init_polyfill"),
            )
        }
    }

    native_options := Spirv_Options {
        zero_initialize_workgroup_memory = true,
    }
    native_words, native_ok := compile_source_owned(
        t,
        src,
        "workgroup_zero_init_native",
        native_options,
    )
    if native_ok {
        defer delete(native_words)
        if check_header(t, native_words, "workgroup_zero_init_native") {
            testing.expect(t, !has_opcode(native_words, Op_ControlBarrier))
            testing.expect(t, workgroup_variable_has_initializer(native_words))
            testing.expect(
                t,
                validate_words(t, &vc, native_words, "workgroup_zero_init_native"),
            )
        }
    }
}

@(test)
test_spirv_packed_integer_dot_product :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
enable packed_4x8_integer_dot_product;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 2>;

@compute @workgroup_size(1)
fn main(@builtin(local_invocation_index) lid: u32) {
    let a = pack4xU8(vec4<u32>(lid, 2u, 3u, 4u));
    let b = pack4xI8(vec4<i32>(i32(lid), -2, 3, -4));
    out[0] = dot4U8Packed(a, a);
    out[1] = u32(dot4I8Packed(b, b));
}
`
    polyfill_words, polyfill_ok := compile_source_owned(t, src, "packed_dot_polyfill")
    if polyfill_ok {
        defer delete(polyfill_words)
        if check_header(t, polyfill_words, "packed_dot_polyfill") {
            testing.expect(t, !has_opcode(polyfill_words, Op_UDotKHR))
            testing.expect(t, !has_opcode(polyfill_words, Op_SDotKHR))
            testing.expect(t, has_opcode(polyfill_words, Op_IMul))
            testing.expect(
                t,
                validate_words(t, &vc, polyfill_words, "packed_dot_polyfill"),
            )
        }
    }

    native_options := Spirv_Options {
        integer_dot_product = true,
    }
    native_words, native_ok := compile_source_owned(
        t,
        src,
        "packed_dot_native",
        native_options,
    )
    if native_ok {
        defer delete(native_words)
        if check_header(t, native_words, "packed_dot_native") {
            testing.expect(t, has_capability(native_words, Cap_DotProduct))
            testing.expect(t, has_capability(native_words, Cap_DotProductInput4x8BitPacked))
            testing.expect(t, has_opcode(native_words, Op_UDotKHR))
            testing.expect(t, has_opcode(native_words, Op_SDotKHR))
            testing.expect(t, validate_words(t, &vc, native_words, "packed_dot_native"))
        }
    }
}

@(test)
test_spirv_mesh_workgroup_zero_init :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main() {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
    mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[1].pos = vec4<f32>(3.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[2].pos = vec4<f32>(-1.0, 3.0, 0.0, 1.0);
}
`
    options := Spirv_Options {
        zero_initialize_workgroup_memory = true,
    }
    words, ok := compile_source_owned(t, src, "mesh_workgroup_native", options)
    if !ok {
        return
    }
    defer delete(words)
    if check_header(t, words, "mesh_workgroup_native") {
        testing.expect(t, !workgroup_variable_has_initializer(words))
        testing.expect(t, has_opcode(words, Op_Store))
        testing.expect(t, has_opcode(words, Op_ControlBarrier))
        testing.expect(t, validate_words(t, &vc, words, "mesh_workgroup_native"))
    }
}

@(test)
test_spirv_task_workgroup_zero_init :: proc(t: ^testing.T) {
    vc := spirv_val_context_init()
    defer spirv_val_context_destroy(&vc)
    src := `
enable mesh_shader;

struct Payload {
    value: u32,
}
var<task_payload> payload: Payload;
var<workgroup> scratch: u32;

@task @payload(payload) @workgroup_size(1)
fn task_main(
    @builtin(local_invocation_index) lid: u32,
) -> @builtin(mesh_task_size) vec3<u32> {
    scratch = lid;
    payload.value = lid;
    return vec3<u32>(1u, 1u, 1u);
}
`
    options := Spirv_Options {
        zero_initialize_workgroup_memory = true,
    }
    words, ok := compile_source_owned(t, src, "task_workgroup_native", options)
    if !ok {
        return
    }
    defer delete(words)
    if check_header(t, words, "task_workgroup_native") {
        testing.expect(t, !storage_variable_has_initializer(words, SC_Workgroup))
        testing.expect(
            t,
            !storage_variable_has_initializer(words, SC_TaskPayloadWorkgroupEXT),
        )
        testing.expect(t, has_opcode(words, Op_Store))
        testing.expect(t, has_opcode(words, Op_ControlBarrier))
        testing.expect(t, validate_words(t, &vc, words, "task_workgroup_native"))
    }
}

@(test)
test_spirv_dependent_override_constant_operation :: proc(t: ^testing.T) {
    src := `
override base_value: u32 = 1u;
override derived_value: u32 = base_value * 2u + 1u;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main() {
    out[0] = derived_value;
}
`
    words, ok := compile_source_owned(t, src, "dependent_override")
    if !ok {
        return
    }
    defer delete(words)
    testing.expect(t, has_opcode(words, Op_SpecConstantOp), "dependent override did not emit OpSpecConstantOp")
}
