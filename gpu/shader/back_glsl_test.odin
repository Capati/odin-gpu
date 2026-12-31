#+build !js
package shader
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import artifact "artifact"

@(private = "file")
glsl_Val_Context :: struct {
    available: bool,
    dir:       string,
    path:      string,
}

@(private = "file")
glsl_tool_available :: proc(name: string) -> bool {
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
glsl_val_context_init :: proc() -> glsl_Val_Context {
    ctx: glsl_Val_Context
    if !glsl_tool_available("glslangValidator") {
        return ctx
    }
    dir, err := os.make_directory_temp("", "odin-glsl-test-*", context.allocator)
    if err != nil {
        return ctx
    }
    ctx.available = true
    ctx.dir = dir
    ctx.path = strings.concatenate({dir, "/test.glsl"})
    return ctx
}

@(private = "file")
glsl_val_context_destroy :: proc(ctx: ^glsl_Val_Context) {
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
validate_glsl :: proc(t: ^testing.T, ctx: ^glsl_Val_Context, output: Glsl_Output, label: string) -> bool {
    if !ctx.available {
        return true
    }
    ext := "frag"
    #partial switch output.stage {
    case .Vertex:
        ext = "vert"
    case .Compute:
        ext = "comp"
    }
    path := fmt.aprintf("%s/test.%s", ctx.dir, ext, allocator = context.temp_allocator)
    if err := os.write_entire_file(path, transmute([]u8)output.source); err != nil {
        testing.expectf(t, false, "%s: failed to write GLSL", label)
        return false
    }
    desc := os.Process_Desc {
        command = {"glslangValidator", "-S", ext, path},
    }
    state, stdout, stderr, err := os.process_exec(desc, context.allocator)
    defer delete(stdout)
    defer delete(stderr)
    if err != nil {
        testing.expectf(t, false, "%s: failed to run glslangValidator: %v", label, err)
        return false
    }
    if state.exit_code != 0 {
        testing.expectf(
            t,
            false,
            "%s: glslangValidator failed (exit %d):\n%s\n--- source ---\n%s",
            label,
            state.exit_code,
            string(stdout),
            output.source,
        )
        return false
    }
    return true
}

@(private = "file")
glsl_features_from_unit :: proc(unit: ^Wgsl_Translation_Unit) -> valid_Features {
    return features_from_unit(unit)
}


@(private = "file")
glsl_compile_source :: proc(
    t: ^testing.T,
    src: string,
    label: string,
    options := Glsl_Options{},
) -> (
    result: Glsl_Result,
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
            features = glsl_features_from_unit(parsed.unit),
        })
    defer valid_result_destroy(&checked)
    if !valid_result_ok(&checked) {
        message := len(checked.diagnostics) > 0 ? checked.diagnostics[0].message : "unknown error"
        testing.expectf(t, false, "%s: validation failed: %s", label, message)
        return {}, false
    }
    result = glsl_compile(lowered.module, options)
    if !glsl_result_ok(&result) {
        message := len(result.diagnostics) > 0 ? result.diagnostics[0].message : "unknown error"
        testing.expectf(t, false, "%s: GLSL glsl_compile failed: %s", label, message)
        glsl_result_destroy(&result)
        return {}, false
    }
    return result, true
}

@(test)
test_glsl_basic_vertex_fragment :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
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
    result, ok := glsl_compile_source(t, src, "basic")
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 2)
    if len(result.outputs) != 2 {
        return
    }
    for output in result.outputs {
        testing.expect(t, strings.contains(output.source, "#version 300 es"))
        testing.expect(t, strings.contains(output.source, "void main()"))
        testing.expect(t, !strings.contains(output.source, "layout(binding"))
        meta := output.metadata
        testing.expect_value(t, len(meta.blocks), 1)
        if len(meta.blocks) == 1 {
            block := meta.blocks[0]
            testing.expect_value(t, block.group, u32(0))
            testing.expect_value(t, block.binding, u32(0))
            testing.expect_value(t, block.glsl_name, "oda_ubo_0_0")
            testing.expect_value(t, block.storage_writable, false)
        }
        if output.stage == .Fragment {
            testing.expect_value(t, len(meta.samplers), 1)
            if len(meta.samplers) == 1 {
                sampler := meta.samplers[0]
                testing.expect_value(t, sampler.texture_group, u32(1))
                testing.expect_value(t, sampler.texture_binding, u32(0))
                testing.expect_value(t, sampler.has_sampler, true)
                testing.expect_value(t, sampler.sampler_group, u32(1))
                testing.expect_value(t, sampler.sampler_binding, u32(1))
                testing.expect_value(t, sampler.glsl_name, "oda_tex_t1_0_s1_1")
                testing.expect_value(t, sampler.dimension, artifact.Image_Dimension.D2)
                testing.expect_value(t, sampler.sample_type, artifact.Texture_Sample_Type.Float)
                testing.expect_value(t, sampler.comparison, false)
            }
        } else {
            testing.expect_value(t, len(meta.samplers), 0)
        }
        if output.stage == .Vertex {
            testing.expect(t, strings.contains(output.source, "layout(location = 0) in vec3"))
            testing.expect(t, strings.contains(output.source, "oda_varying_0"))
            testing.expect(t, strings.contains(output.source, "gl_Position.y = -gl_Position.y;"))
            testing.expect(t, strings.contains(output.source, "gl_Position.z ="))
            testing.expect(t, !strings.contains(output.source, "layout(location = 0) out"))
        } else {
            testing.expect(t, strings.contains(output.source, "in vec2 oda_varying_0"))
            testing.expect(t, strings.contains(output.source, "layout(location = 0) out vec4"))
            testing.expect(t, strings.contains(output.source, "texture("))
        }
        testing.expect(t, validate_glsl(t, &vc, output, output.entry_point))
    }
    testing.expect_value(t, result.outputs[0].stage, .Vertex)
    testing.expect_value(t, result.outputs[0].entry_point, "vs_main")
    testing.expect_value(t, result.outputs[1].stage, .Fragment)
    testing.expect_value(t, result.outputs[1].entry_point, "fs_main")
}

@(test)
test_glsl_packed_4x8_integer_dot_product :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
enable packed_4x8_integer_dot_product;

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let lane = u32(pos.x);
    let a = pack4xI8Clamp(vec4<i32>(i32(lane), -200, 200, 0));
    let ac = pack4xI8(vec4<i32>(i32(lane), -200, 200, 0));
    let b = pack4xU8Clamp(vec4<u32>(lane, 300u, 2u, 3u));
    let bc = pack4xU8(vec4<u32>(lane, 300u, 2u, 3u));
    let s = unpack4xI8(a);
    let u = unpack4xU8(b);
    let ds = dot4I8Packed(ac, bc);
    let du = dot4U8Packed(ac, bc);
    return vec4<f32>(
        f32(s.x + s.y + s.z + s.w),
        f32(u.x + u.y + u.z + u.w),
        f32(ds) + f32(du),
        1.0,
    );
}
`
    result, ok := glsl_compile_source(t, src, "packed 4x8")
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 1 {
        out := result.outputs[0]
        testing.expect(t, validate_glsl(t, &vc, out, "packed 4x8"))
    }
}

@(private = "file")
glsl_collect_wgsl_files :: proc(dir: string, out: ^[dynamic]string) {
    infos, err := os.read_all_directory_by_path(dir, context.allocator)
    if err != nil {
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)
    for info in infos {
        if info.type == .Directory {
            glsl_collect_wgsl_files(info.fullpath, out)
        } else if strings.has_suffix(info.name, ".wgsl") {
            append(out, strings.clone(info.fullpath))
        }
    }
}

@(test)
test_glsl_compile_examples :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)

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
    glsl_collect_wgsl_files(examples_dir, &files)
    if len(files) == 0 {
        testing.expect(t, false, "no example WGSL files found")
        return
    }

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
            features = glsl_features_from_unit(parsed.unit),
        })
        if !valid_result_ok(&checked) {
            valid_result_destroy(&checked)
            lower_result_destroy(&lowered)
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            continue
        }
        result := glsl_compile(lowered.module)
        if glsl_result_ok(&result) {
            compiled_files += 1
            for output in result.outputs {
                outputs += 1
                label := fmt.aprintf(
                    "%s:%s",
                    path,
                    output.entry_point,
                    allocator = context.temp_allocator,
                )
                if !validate_glsl(t, &vc, output, label) {
                    failures += 1
                }
            }
        } else {
            code := len(result.diagnostics) > 0 ? result.diagnostics[0].code : ""
            if code != "glsl-unsupported" {
                message :=
                    len(result.diagnostics) > 0 ? result.diagnostics[0].message : "unknown error"
                testing.expectf(t, false, "%s: unexpected GLSL ES error: %s", path, message)
                failures += 1
            } else {
                unsupported_files += 1
            }
        }
        glsl_result_destroy(&result)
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
        compiled_files >= 25,
        "expected at least 25 compatible example shaders, got %d",
        compiled_files,
    )
    testing.expectf(
        t,
        unsupported_files >= 1,
        "expected unsupported example shaders, got %d",
        unsupported_files,
    )
    testing.expectf(t, outputs >= 52, "expected at least 52 compiled entries, got %d", outputs)
    testing.expectf(t, failures == 0, "%d example compilation failures", failures)
}

@(test)
test_glsl_math_helpers_and_control_flow :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
struct Pair {
    a: f32,
    b: f32,
};

struct Uniforms {
    m: mat3x3<f32>,
    m2: mat2x2<f32>,
    v: vec4<f32>,
    arr: array<vec4<f32>, 2>,
};

@group(0) @binding(0) var<uniform> u: Uniforms;
var<private> counter: u32 = 3u;

fn bump(p: ptr<function, u32>, delta: u32) -> u32 {
    *p = *p + delta;
    return *p;
}

fn make_pair(x: f32, y: f32) -> Pair {
    var p: Pair;
    p.a = x;
    p.b = y;
    return p;
}

fn int_dot(a: vec2<i32>, b: vec2<i32>) -> i32 {
    return dot(a, b);
}

@fragment
fn fs_main(
    @builtin(position) pos: vec4<f32>,
    @builtin(front_facing) front: bool,
) -> @location(0) vec4<f32> {
    var total: f32 = 0.0;
    var i: i32 = 0;
    loop {
        total = total + f32(i);
        continuing {
            i = i + 1;
            break if i >= 4;
        }
    }

    var k: u32 = 0u;
    switch i {
        case 0, 1: {
            k = 1u;
        }
        case 4: {
            k = bump(&k, 2u);
            k = bump(&k, 1u);
        }
        default: {
            k = 7u;
        }
    }

    let pair = make_pair(u.v.x, u.v.y);
    let p3 = u.m * vec3<f32>(1.0, 2.0, 3.0);
    let p2 = u.m2 * vec2<f32>(1.0, 2.0);
    let p2b = u.m2[1];
    let sel_scalar: f32 = select(0.25, 0.75, front);
    let sel_vec = select(vec2<f32>(1.0, 2.0), vec2<f32>(3.0, 4.0), vec2<bool>(front, !front));
    let sel_int = select(vec2<i32>(1, 2), vec2<i32>(3, 4), vec2<bool>(front, false));
    let mod_f: f32 = 7.5 % 2.0;
    let mod_i: i32 = -7 % 3;
    let mod_u: u32 = 7u % 3u;
    let bits = countOneBits(0xF0F0u);
    let rev = reverseBits(0x12345678u);
    let ctz = countTrailingZeros(8u);
    let clz = countLeadingZeros(8u);
    let flb = firstLeadingBit(0u);
    let ftb = firstTrailingBit(0u);
    let ext = extractBits(0xABCDu, 4u, 8u);
    let ins = insertBits(0u, 0xFFu, 8u, 8u);
    let packed = pack4x8unorm(vec4<f32>(1.0, 0.5, 0.0, 1.0));
    let unpacked = unpack4x8unorm(packed);
    let packed_s = pack4x8snorm(vec4<f32>(-1.0, 0.0, 1.0, 0.5));
    let unpacked_s = unpack4x8snorm(packed_s);
    let sbits = countOneBits(-1i);
    let sctz = countTrailingZeros(-8i);
    let sclz = countLeadingZeros(-1i);
    let sflb = firstLeadingBit(-1i);
    let sftb = firstTrailingBit(-8i);
    let sext = extractBits(-1i, 4u, 4u);
    let sins = insertBits(0i, -1i, 8u, 4u);
    let vbits = countOneBits(vec2<u32>(1u, 3u));
    let vctz = countTrailingZeros(vec2<u32>(8u, 0u));
    let vclz = countLeadingZeros(vec2<i32>(-1, 1));
    let vflb = firstLeadingBit(vec2<i32>(-1, 0));
    let vftb = firstTrailingBit(vec2<i32>(0, 8));
    let vext = extractBits(vec2<u32>(0xABCDu, 0x1234u), 4u, 8u);
    let vins = insertBits(vec2<u32>(0u, 0u), vec2<u32>(0xFFu, 0x0Fu), 4u, 8u);
    let vrev = reverseBits(vec2<u32>(1u, 2u));
    let p16 = unpack2x16unorm(pack2x16unorm(vec2<f32>(0.25, 0.75)));
    let ph = unpack2x16float(pack2x16float(vec2<f32>(0.25, -0.75)));
    var fv: f32 = 0.375;
    let fr = frexp(fv);
    var mv: f32 = 2.75;
    let md = modf(mv);
    let q = quantizeToF16(vec3<f32>(0.1, 0.2, 0.3));
    let ld = ldexp(vec2<f32>(0.5, 0.25), vec2<i32>(2, 3));
    let fm = fma(vec2<f32>(2.0, 3.0), vec2<f32>(4.0, 5.0), vec2<f32>(1.0, 2.0));
    let shv = vec2<i32>(1, 2) << vec2<u32>(1u, 2u);
    let shs = vec2<u32>(8u, 16u) >> vec2<u32>(1u, 2u);
    let bvec_eq = vec2<f32>(1.0, 2.0) == vec2<f32>(1.0, 3.0);
    let mixed = dot(vec3<f32>(1.0, 2.0, 3.0), normalize(vec3<f32>(1.0, 0.0, 0.0)));
    let idot = int_dot(vec2<i32>(2, 3), vec2<i32>(4, 5));
    let bc = bitcast<vec2<u32>>(vec2<f32>(1.0, 2.0));
    let bf = bitcast<vec2<f32>>(bc);
    let bflag = bool(1) && !bool(0);
    let one: f32 = select(0.0, 1.0, bflag);
    let cond_value: f32 = select(0.0, 1.0, counter == 3u);
    var loop_j: i32 = 0;
    loop {
        loop_j = loop_j + 1;
        if loop_j == 2 {
            continue;
        }
        if loop_j >= 4 {
            break;
        }
    }
    var loop_m: i32 = 0;
    var loop_acc: i32 = 0;
    loop {
        loop_m = loop_m + 1;
        if loop_m == 1 {
            continue;
        }
        loop_acc = loop_acc + loop_m;
        continuing {
            break if loop_m >= 3;
        }
    }
    let str = smoothstep(0.0, 1.0, total * 0.125);
    let th = acosh(1.5) + asinh(0.5) + atanh(0.25) + cosh(0.5) + sinh(0.5) + tanh(0.5);
    let _ignored = bvec_eq;
    let out = vec4<f32>(
        total + pair.a + pair.b + p3.x + p2.x + p2b.y + sel_scalar + sel_vec.x + f32(sel_int.x)
            + mod_f + f32(mod_i) + f32(mod_u) + f32(bits + rev + ctz + clz + flb + ftb + ext + ins)
            + f32(sbits + sctz + sclz + sflb + sftb + sext + sins)
            + f32(vbits.x + vbits.y + vctz.x + vctz.y + vrev.x + vrev.y)
            + f32(vclz.x + vclz.y + vflb.x + vflb.y + vftb.x + vftb.y)
            + f32(vext.x + vext.y + vins.x + vins.y)
            + unpacked.x + unpacked_s.y + p16.x + ph.y + fr.fract + f32(fr.exp)
            + md.whole + md.fract + q.x + ld.x + fm.x + f32(shv.x) + f32(shs.y)
            + mixed + f32(idot) + bf.x + one + str + th + f32(k) + pos.x + f32(counter)
            + f32(loop_j + loop_acc),
        u.arr[0].y,
        cond_value,
        1.0,
    );
    return out;
}
`
    result, ok := glsl_compile_source(t, src, "math_helpers", Glsl_Options{entry_point = "fs_main"})
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    testing.expect(t, validate_glsl(t, &vc, result.outputs[0], "math_helpers"))
}

@(test)
test_glsl_texture_helper_argument :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@group(0) @binding(0) var Texture: texture_2d<f32>;
@group(0) @binding(1) var Sampler: sampler;

fn test(Passed_Texture: texture_2d<f32>, Passed_Sampler: sampler) -> vec4<f32> {
    return textureSample(Passed_Texture, Passed_Sampler, vec2<f32>(0.0, 0.0));
}

@fragment
fn main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    return test(Texture, Sampler) + vec4<f32>(pos.x);
}
`
    result, ok := glsl_compile_source(t, src, "texture_arg", Glsl_Options{entry_point = "main"})
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 1 {
        source := result.outputs[0].source
        testing.expect(t, strings.contains(source, "uniform highp sampler2D oda_tex_t0_0_s0_1;"))
        testing.expect(t, strings.contains(source, "vec4 u_fn_test()"))
        testing.expect(t, strings.contains(source, "texture(oda_tex_t0_0_s0_1,"))
        testing.expect(t, !strings.contains(source, "Passed_Sampler"))
        testing.expect(t, !strings.contains(source, "Passed_Texture"))
        testing.expect(t, validate_glsl(t, &vc, result.outputs[0], "texture_arg"))
    }
}

@(test)
test_glsl_texture_multiple_samplers :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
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
    let a = sample_with(tex, linear_samp, uv);
    let b = sample_with(tex, nearest_samp, uv);
    return a + b;
}
`
    result, ok := glsl_compile_source(t, src, "multiple samplers")
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(
        t,
        strings.contains(out.source, "uniform highp sampler2D oda_tex_t0_0_s0_1;"),
    )
    testing.expect(
        t,
        strings.contains(out.source, "uniform highp sampler2D oda_tex_t0_0_s0_2;"),
    )
    testing.expect(t, strings.contains(out.source, "texture(oda_tex_t0_0_s0_1,"))
    testing.expect(t, strings.contains(out.source, "texture(oda_tex_t0_0_s0_2,"))
    testing.expect(t, strings.contains(out.source, "u_fn_sample_with("))
    testing.expect(t, strings.contains(out.source, "u_fn_sample_with_1("))
    testing.expect_value(t, len(out.metadata.samplers), 2)
    found_linear, found_nearest := false, false
    for sampler in out.metadata.samplers {
        if sampler.texture_group != 0 || sampler.texture_binding != 0 ||
           !sampler.has_sampler || sampler.sampler_group != 0 {
            continue
        }
        if sampler.sampler_binding == 1 &&
           sampler.glsl_name == "oda_tex_t0_0_s0_1" {
            found_linear = true
            testing.expect_value(t, sampler.dimension, artifact.Image_Dimension.D2)
            testing.expect_value(t, sampler.sample_type, artifact.Texture_Sample_Type.Float)
            testing.expect_value(t, sampler.comparison, false)
        } else if sampler.sampler_binding == 2 &&
                  sampler.glsl_name == "oda_tex_t0_0_s0_2" {
            found_nearest = true
            testing.expect_value(t, sampler.dimension, artifact.Image_Dimension.D2)
            testing.expect_value(t, sampler.sample_type, artifact.Texture_Sample_Type.Float)
            testing.expect_value(t, sampler.comparison, false)
        }
    }
    testing.expect(t, found_linear)
    testing.expect(t, found_nearest)
    testing.expect(t, validate_glsl(t, &vc, out, "multiple samplers"))
}

@(test)
test_glsl_texture_helper_handle_specialization :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var linear_samp: sampler;
@group(0) @binding(2) var nearest_samp: sampler;

fn sample_both(t: texture_2d<f32>, a: sampler, b: sampler, uv: vec2<f32>) -> vec4<f32> {
    return textureSample(t, a, uv) + textureSample(t, b, uv);
}

fn sample_global_with_param(s: sampler, uv: vec2<f32>) -> vec4<f32> {
    return textureSample(tex, s, uv);
}

fn sample_forward(t: texture_2d<f32>, s: sampler, uv: vec2<f32>) -> vec4<f32> {
    return sample_both(t, s, s, uv);
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let uv = pos.xy * 0.001;
    let a = sample_both(tex, linear_samp, nearest_samp, uv);
    let b = sample_global_with_param(linear_samp, uv);
    let c = sample_global_with_param(nearest_samp, uv);
    let d = sample_forward(tex, nearest_samp, uv);
    return a + b + c + d;
}
`
    result, ok := glsl_compile_source(t, src, "helper specialization")
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(t, strings.contains(out.source, "uniform highp sampler2D oda_tex_t0_0_s0_1;"))
    testing.expect(t, strings.contains(out.source, "uniform highp sampler2D oda_tex_t0_0_s0_2;"))
    testing.expect(t, strings.contains(out.source, "vec4 u_fn_sample_both(vec2"))
    testing.expect(t, strings.contains(out.source, "vec4 u_fn_sample_both_1(vec2"))
    testing.expect(t, strings.contains(out.source, "vec4 u_fn_sample_forward(vec2"))
    testing.expect(t, !strings.contains(out.source, "a_0_t"))
    testing.expect(t, !strings.contains(out.source, "a_1_s"))
    testing.expect(t, validate_glsl(t, &vc, out, "helper specialization"))
}

@(test)
test_glsl_uniform_layout :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
struct Inner {
    a: vec2<f32>,
    b: vec2<f32>,
};

struct Uniforms {
    head: vec3<f32>,
    tail: f32,
    inner: Inner,
    m3: mat3x3<f32>,
    m2: mat2x2<f32>,
    scale: f32,
    data: array<vec4<f32>, 2>,
};

@group(0) @binding(0) var<uniform> u: Uniforms;

fn read_scale(p: ptr<uniform, Uniforms>) -> f32 {
    return (*p).scale;
}

fn read_col(p: ptr<uniform, vec2<f32>>) -> vec2<f32> {
    return *p;
}

fn read_matrix(p: ptr<uniform, mat2x2<f32>>) -> vec2<f32> {
    return (*p)[1];
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let c = u.m2[0];
    let d = u.m2[1];
    let whole = u;
    let from_helper = read_scale(&u) + read_col(&u.m2[0]).x + read_matrix(&u.m2).y;
    return vec4<f32>(
        u.head.x + u.tail + c.x + d.y + u.inner.a.x + u.inner.b.y + u.m3[1].y
            + whole.scale + u.data[1].z + pos.w + from_helper,
        whole.m2[1].x,
        whole.inner.b.x,
        1.0,
    );
}
`
    result, ok := glsl_compile_source(t, src, "uniform_layout", Glsl_Options{entry_point = "fs_main"})
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(t, strings.contains(out.source, "oda_pad_100"))
    testing.expect(t, strings.contains(out.source, "oda_pad_108"))
    testing.expect(t, strings.contains(out.source, "oda_col_4_0"))
    testing.expect(t, strings.contains(out.source, "oda_col_4_1"))
    testing.expect(t, strings.contains(out.source, "u_struct_Inner"))
    testing.expect(t, strings.contains(out.source, "u_fn_read_scale(u_struct_Uniforms("))
    testing.expect(t, strings.contains(out.source, "u_fn_read_matrix(mat2x2("))
    testing.expect(t, validate_glsl(t, &vc, out, "uniform_layout"))
}

@(test)
test_glsl_constants_overrides_private_globals :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
override scale: f32 = 2.0;
override offset_vec: vec2<f32> = vec2<f32>(1.0, 2.0);
override doubled: f32 = scale * 2.0;

struct Pair {
    a: f32,
    b: vec2<f32>,
};

const mat_t: mat2x2<f32> = mat2x2<f32>(1.0, 2.0, 3.0, 4.0);
const pair_val: Pair = Pair(3.0, vec2<f32>(4.0, 5.0));
const arr_val: array<f32, 2> = array<f32, 2>(6.0, 7.0);
const vec_val: vec4<f32> = vec4<f32>(1.0, 2.0, 3.0, 4.0);

var<private> priv_const: f32 = 5.0;
var<private> priv_expr: f32 = doubled;
var<private> priv_arr: array<f32, 2> = array<f32, 2>(1.0, 2.0);
var<private> priv_struct: Pair = Pair(8.0, vec2<f32>(9.0, 10.0));

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let m = mat_t * vec2<f32>(1.0, 2.0);
    return vec4<f32>(
        pair_val.a + pair_val.b.x + arr_val[1] + vec_val.z + m.x
            + priv_const + priv_expr + priv_arr[0] + priv_struct.b.y
            + scale + doubled + offset_vec.x + pos.x,
        1.0,
        1.0,
        1.0,
    );
}
`
    result, ok := glsl_compile_source(t, src, "constants_overrides", Glsl_Options{entry_point = "fs_main"})
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(t, strings.contains(out.source, "const float u_override_scale"))
    testing.expect(t, strings.contains(out.source, "const vec2 u_override_offset_vec"))
    testing.expect(t, strings.contains(out.source, "const float u_override_doubled = 4.0"))
    testing.expect(t, strings.contains(out.source, "u_priv_struct = u_struct_Pair("))
    testing.expect(t, strings.contains(out.source, "u_priv_arr[2] = float[2]("))
    testing.expect(t, strings.contains(out.source, "u_priv_expr = "))
    testing.expect(t, validate_glsl(t, &vc, out, "constants_overrides"))
}

@(test)
test_glsl_aggregate_values :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
struct Pair {
    a: f32,
    b: vec2<f32>,
};

struct Uniforms {
    p: Pair,
    m: mat2x2<f32>,
};

@group(0) @binding(0) var<uniform> u: Uniforms;

fn make_pair(x: f32) -> Pair {
    var p: Pair;
    p.a = x;
    p.b = vec2<f32>(x + 1.0, x + 2.0);
    return p;
}

fn make_arr(x: f32) -> array<f32, 2> {
    var a: array<f32, 2>;
    a[0] = x;
    a[1] = x + 1.0;
    return a;
}

fn add_arrays(a: array<f32, 2>, b: array<f32, 2>) -> array<f32, 2> {
    return array<f32, 2>(a[0] + b[0], a[1] + b[1]);
}

fn bump_vec(p: ptr<function, vec2<f32>>, d: vec2<f32>) {
    *p = *p + d;
}

fn bump_arr(p: ptr<function, array<f32, 2>>) {
    (*p)[1] = (*p)[1] + 1.0;
}

fn write_struct(p: ptr<function, Pair>, v: f32) {
    (*p).a = v;
    (*p).b = vec2<f32>(v, v + 1.0);
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    var arr = make_arr(1.0);
    bump_arr(&arr);
    let arr2 = add_arrays(arr, make_arr(2.0));

    var pair = make_pair(3.0);
    write_struct(&pair, 4.0);

    var v = vec2<f32>(1.0, 2.0);
    bump_vec(&v, vec2<f32>(3.0, 4.0));

    let whole = u;
    let m = whole.m;
    var selected = pair;
    if (pos.x > 0.5) {
        selected = make_pair(5.0);
    }

    return vec4<f32>(
        arr2[0] + arr[1] + pair.a + pair.b.x + v.x + v.y + m[0].x
            + selected.b.y + whole.p.a,
        1.0,
        1.0,
        1.0,
    );
}
`
    result, ok := glsl_compile_source(t, src, "aggregate_values", Glsl_Options{entry_point = "fs_main"})
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(t, strings.contains(out.source, "inout float a_0_p[2]"))
    testing.expect(t, strings.contains(out.source, "inout u_struct_Pair"))
    testing.expect(t, strings.contains(out.source, "float[2]"))
    testing.expect(t, validate_glsl(t, &vc, out, "aggregate_values"))
}

@(test)
test_glsl_entry_points_and_io :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
struct VSIn {
    @location(0) position: vec3<f32>,
    @location(1) color: vec4<f32>,
    @location(2) material: u32,
};

struct VSOut {
    @builtin(position) @invariant position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) @interpolate(flat) material: u32,
    @location(2) @interpolate(perspective, centroid) color: vec4<f32>,
};

@vertex
fn vs_main(
    input: VSIn,
    @builtin(vertex_index) vertex_index: u32,
    @builtin(instance_index) instance_index: u32,
) -> VSOut {
    var out: VSOut;
    out.position = vec4<f32>(
        input.position + vec3<f32>(f32(vertex_index), f32(instance_index), 0.0),
        1.0,
    );
    out.uv = input.position.xy;
    out.material = input.material;
    out.color = input.color;
    return out;
}

@vertex
fn vs_plain(@location(0) position: vec2<f32>) -> @builtin(position) vec4<f32> {
    return vec4<f32>(position, 0.0, 1.0);
}

struct FSIn {
    @location(0) uv: vec2<f32>,
    @location(1) @interpolate(flat) material: u32,
    @location(2) @interpolate(perspective, centroid) color: vec4<f32>,
    @builtin(position) position: vec4<f32>,
    @builtin(front_facing) front: bool,
};

struct FSOut {
    @builtin(frag_depth) depth: f32,
    @location(0) color: vec4<f32>,
};

@fragment
fn fs_main(input: FSIn) -> FSOut {
    var out: FSOut;
    out.depth = input.position.z;
    let tint = select(0.5, 1.0, input.front);
    out.color = input.color
        * vec4<f32>(input.uv, f32(input.material), tint);
    if (input.position.x < 0.0) {
        discard;
    }
    return out;
}
`
    result, ok := glsl_compile_source(t, src, "entry_io")
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 3)
    if len(result.outputs) != 3 {
        return
    }
    found_vs := false
    found_plain := false
    found_fs := false
    for output in result.outputs {
        testing.expectf(
            t,
            validate_glsl(t, &vc, output, output.entry_point),
            "entry point %s",
            output.entry_point,
        )
        switch output.entry_point {
        case "vs_main":
            found_vs = true
            testing.expect(
                t,
                strings.contains(output.source, "layout(location = 0) in vec3 oda_input_0"),
            )
            testing.expect(
                t,
                strings.contains(output.source, "layout(location = 2) in uint oda_input_2"),
            )
            testing.expect(t, strings.contains(output.source, "invariant gl_Position;"))
            testing.expect(t, strings.contains(output.source, "out vec2 oda_varying_0"))
            testing.expect(t, strings.contains(output.source, "flat out uint oda_varying_1"))
            testing.expect(t, strings.contains(output.source, "centroid out vec4 oda_varying_2"))
            testing.expect(t, strings.contains(output.source, "gl_PointSize = 1.0;"))
            testing.expect(
                t,
                strings.contains(output.source, "gl_Position.y = -gl_Position.y;"),
            )
            testing.expect(
                t,
                strings.contains(
                    output.source,
                    "gl_Position.z = gl_Position.z * 2.0 - gl_Position.w;",
                ),
            )
        case "vs_plain":
            found_plain = true
            testing.expect(
                t,
                strings.contains(output.source, "layout(location = 0) in vec2 oda_input_0"),
            )
            testing.expect(t, strings.contains(output.source, "gl_PointSize = 1.0;"))
            testing.expect(t, strings.contains(output.source, "gl_Position.z ="))
        case "fs_main":
            found_fs = true
            testing.expect(t, strings.contains(output.source, "in vec2 oda_varying_0"))
            testing.expect(t, strings.contains(output.source, "flat in uint oda_varying_1"))
            testing.expect(t, strings.contains(output.source, "centroid in vec4 oda_varying_2"))
            testing.expect(
                t,
                strings.contains(output.source, "layout(location = 0) out vec4 oda_output_0"),
            )
            testing.expect(t, strings.contains(output.source, "gl_FragDepth = "))
            testing.expect(t, strings.contains(output.source, "gl_FragCoord"))
            testing.expect(t, strings.contains(output.source, "gl_FrontFacing"))
            testing.expect(t, strings.contains(output.source, "discard;"))
        case:
            testing.expectf(t, false, "unexpected entry point '%s'", output.entry_point)
        }
    }
    testing.expect(t, found_vs && found_plain && found_fs)

    single, single_ok := glsl_compile_source(t, src, "entry_select", Glsl_Options{entry_point = "vs_plain"})
    if !single_ok {
        return
    }
    defer glsl_result_destroy(&single)
    testing.expect_value(t, len(single.outputs), 1)
    if len(single.outputs) == 1 {
        testing.expect_value(t, single.outputs[0].entry_point, "vs_plain")
    }

    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    lowered := lower_module(parsed.unit, src)
    defer lower_result_destroy(&lowered)
    missing := glsl_compile(lowered.module, Glsl_Options{entry_point = "does_not_exist"})
    defer glsl_result_destroy(&missing)
    testing.expect(t, !glsl_result_ok(&missing))
    if len(missing.diagnostics) > 0 {
        testing.expect_value(t, missing.diagnostics[0].code, "glsl-error")
        testing.expect(t, strings.contains(missing.diagnostics[0].message, "not found"))
    }
}

@(test)
test_glsl_naga_corpus :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    root := strings.concatenate({#directory, "/../../tests/testdata/corpus/naga/"})
    defer delete(root)
    infos, err := os.read_all_directory_by_path(root, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read Naga corpus directory %s: %v", root, err)
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)

    compiled := 0
    unsupported := 0
    skipped := 0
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
            skipped += 1
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            continue
        }
        lowered := lower_module(parsed.unit, src)
        if len(lowered.diagnostics) > 0 {
            skipped += 1
            lower_result_destroy(&lowered)
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            continue
        }
        checked := valid_module(lowered.module, Valid_Options {
            features = glsl_features_from_unit(parsed.unit),
        })
        if !valid_result_ok(&checked) {
            skipped += 1
            valid_result_destroy(&checked)
            lower_result_destroy(&lowered)
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            continue
        }
        if len(lowered.module.entry_points) == 0 {
            skipped += 1
            valid_result_destroy(&checked)
            lower_result_destroy(&lowered)
            wgsl_parse_result_destroy(&parsed)
            delete(data)
            continue
        }
        result := glsl_compile(lowered.module)
        if glsl_result_ok(&result) {
            compiled += 1
            for output in result.outputs {
                if !validate_glsl(
                    t,
                    &vc,
                    output,
                    fmt.aprintf(
                        "%s:%s",
                        info.name,
                        output.entry_point,
                        allocator = context.temp_allocator,
                    ),
                ) {
                    failures += 1
                }
            }
        } else {
            code := len(result.diagnostics) > 0 ? result.diagnostics[0].code : ""
            if code == "glsl-unsupported" {
                unsupported += 1
            } else {
                message :=
                    len(result.diagnostics) > 0 ? result.diagnostics[0].message : "unknown error"
                testing.expectf(t, false, "%s: unexpected GLSL ES error: %s", info.name, message)
                failures += 1
            }
        }
        glsl_result_destroy(&result)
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
        compiled >= 25,
        "expected at least 25 compiled Naga corpus files, got %d (unsupported %d, skipped %d)",
        compiled,
        unsupported,
        skipped,
    )
    testing.expectf(t, failures == 0, "%d Naga corpus compilation failures", failures)
    _ = unsupported
    _ = skipped
}

@(test)
test_glsl_math_builtins :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@fragment
fn fs_main(
    @builtin(position) pos: vec4<f32>,
    @builtin(front_facing) front: bool,
) -> @location(0) vec4<f32> {
    let f: f32 = pos.x * 0.001;
    let v: vec3<f32> = vec3<f32>(pos.x * 0.001, pos.y * 0.001, 1.0);
    let m3: mat3x3<f32> = mat3x3<f32>(
        vec3<f32>(1.0, 0.0, 0.0),
        vec3<f32>(0.0, 1.0, 0.0),
        vec3<f32>(0.0, 0.0, 1.0),
    );
    let a = acos(clamp(f, 0.0, 1.0)) + asin(clamp(f, 0.0, 1.0)) + atan(f) + atan2(f, 1.0);
    let b = ceil(f) + floor(f) + round(f) + trunc(f) + fract(f);
    let c = exp(f) + exp2(f) + log(abs(f) + 1.0) + log2(abs(f) + 1.0) + sqrt(abs(f))
        + inverseSqrt(abs(f) + 1.0);
    let d = sin(f) + cos(f) + tan(f) + sinh(f) + cosh(f) + tanh(f) + asinh(f)
        + acosh(abs(f) + 1.0) + atanh(clamp(f, 0.0, 0.9999));
    let e = degrees(f) + radians(f) + pow(abs(f) + 1.0, 2.0) + step(0.5, f)
        + smoothstep(0.0, 1.0, f);
    let g = max(f, 0.0) + min(f, 1.0) + clamp(f, 0.0, 1.0) + saturate(f) + abs(-f) + sign(f);
    let h = length(v) + distance(v, vec3<f32>(0.0)) + dot(v, vec3<f32>(0.0, 0.0, 1.0));
    let n = normalize(v);
    let r = reflect(v, n) + refract(v, n, 0.5) + faceForward(v, n, v);
    let cr = cross(vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(0.0, 1.0, 0.0));
    let det = determinant(m3);
    let tr = transpose(m3) * v;
    let mixv = mix(vec3<f32>(0.0), v, 0.5) + mix(v, vec3<f32>(1.0), vec3<f32>(0.2, 0.3, 0.4));
    let uval = abs(3u) + min(2u, 3u) + max(1u, 2u) + clamp(3u, 0u, 2u);
    let ival = abs(vec2<i32>(-1, 2)) + sign(vec2<i32>(-3, 0));
    let sel = select(vec2<i32>(1, 2), vec2<i32>(3, 4), vec2<bool>(front, !front));
    let bv_eq = vec2<bool>(front, !front) == vec2<bool>(false, false);
    let bv_ne = vec2<bool>(front, !front) != vec2<bool>(false, true);
    let any_v = any(bv_eq);
    let all_v = all(bv_eq);
    let deriv = dpdx(f) + dpdxFine(f) + dpdxCoarse(f) + dpdy(f) + dpdyFine(f)
        + dpdyCoarse(f) + fwidth(f) + fwidthFine(f) + fwidthCoarse(f);
    var sel_u: u32 = 1u;
    switch sel_u {
        case 0u: {
            sel_u = 2u;
        }
        case 1u: {
            sel_u = 3u;
        }
        default: {
            sel_u = 4u;
        }
    }
    let total = a + b + c + d + e + g + h + n.x + r.x + cr.x + det + tr.x + mixv.x + deriv
        + f32(uval) + f32(ival.x + sel.x + ival.y) + f32(sel_u)
        + select(0.0, 1.0, any_v) + select(0.0, 1.0, all_v) + select(0.0, 1.0, bv_ne.x);
    return vec4<f32>(total, 1.0, 1.0, 1.0);
}
`
    result, ok := glsl_compile_source(t, src, "math_builtins", Glsl_Options{entry_point = "fs_main"})
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 1 {
        testing.expect(t, validate_glsl(t, &vc, result.outputs[0], "math_builtins"))
    }
}

@(test)
test_glsl_textures_and_queries :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@group(0) @binding(0) var tex2: texture_2d<f32>;
@group(0) @binding(1) var tex2a: texture_2d_array<f32>;
@group(0) @binding(2) var tex3: texture_3d<f32>;
@group(0) @binding(3) var texc: texture_cube<f32>;
@group(0) @binding(4) var dtex: texture_depth_2d;
@group(0) @binding(5) var dtexa: texture_depth_2d_array;
@group(0) @binding(6) var dtex2: texture_depth_2d;
@group(0) @binding(7) var tex2i: texture_2d<i32>;
@group(0) @binding(8) var dtex_cube: texture_depth_cube;
@group(0) @binding(9) var dtex_load: texture_depth_2d;
@group(0) @binding(10) var dtex_array_load: texture_depth_2d_array;
@group(1) @binding(0) var samp: sampler;
@group(1) @binding(1) var csamp: sampler_comparison;

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let uv = pos.xy * vec2<f32>(0.001);
    let lvl = 1.0;
    let n = 2.0;
    var acc = vec4<f32>(0.0);
    acc += textureSample(tex2, samp, uv);
    acc += textureSample(tex2, samp, uv, vec2<i32>(1, 0));
    acc += textureSampleBias(tex2, samp, uv, 0.5);
    acc += textureSampleBias(tex2, samp, uv, 0.5, vec2<i32>(1, 0));
    acc += textureSampleLevel(tex2, samp, uv, lvl);
    acc += textureSampleLevel(tex2, samp, uv, lvl, vec2<i32>(1, 0));
    acc += textureSampleGrad(tex2, samp, uv, vec2<f32>(0.01, 0.0), vec2<f32>(0.0, 0.01));
    acc += textureSampleGrad(tex2, samp, uv, vec2<f32>(0.01, 0.0), vec2<f32>(0.0, 0.01), vec2<i32>(1, 0));
    acc += textureSample(tex2a, samp, uv, 1);
    acc += textureSample(tex2a, samp, uv, 1, vec2<i32>(1, 0));
    acc += textureSampleLevel(tex2a, samp, uv, 1, lvl);
    acc += textureSampleLevel(tex2a, samp, uv, 1, lvl, vec2<i32>(1, 0));
    acc += textureSample(tex3, samp, vec3<f32>(uv, 0.5));
    acc += textureSample(tex3, samp, vec3<f32>(uv, 0.5), vec3<i32>(1, 0, 0));
    acc += textureSample(texc, samp, vec3<f32>(uv, 1.0));
    acc += vec4<f32>(textureSampleCompare(dtex, csamp, uv, 0.5));
    acc += vec4<f32>(textureSampleCompare(dtex, csamp, uv, 0.5, vec2<i32>(1, 0)));
    acc += vec4<f32>(textureSampleCompareLevel(dtex, csamp, uv, 0.5));
    acc += vec4<f32>(textureSampleCompareLevel(dtexa, csamp, uv, 0, 0.5));
    acc += vec4<f32>(textureSampleCompare(dtex_cube, csamp, vec3<f32>(uv, 1.0), 0.5));
    acc += vec4<f32>(textureSampleCompareLevel(dtex_cube, csamp, vec3<f32>(uv, 1.0), 0.5));
    acc += vec4<f32>(textureSample(dtex2, samp, uv));
    acc += vec4<f32>(textureSampleLevel(dtex_load, samp, uv, 1));
    acc += vec4<f32>(textureSampleLevel(dtex_load, samp, uv, 1, vec2<i32>(1, 0)));
    acc += vec4<f32>(textureSampleBias(dtex_load, samp, uv, 0.5));
    acc += vec4<f32>(textureSampleGrad(dtex_load, samp, uv, vec2<f32>(0.01, 0.0), vec2<f32>(0.0, 0.01)));
    acc += vec4<f32>(textureLoad(dtex_load, vec2<i32>(0, 0), 0));
    acc += vec4<f32>(textureSampleLevel(dtex_array_load, samp, uv, 0, 1));
    acc += vec4<f32>(textureLoad(dtex_array_load, vec2<i32>(0, 0), 0, 0));
    acc += vec4<f32>(
        f32(textureDimensions(tex2).x + textureDimensions(tex2, 1).x + textureDimensions(tex2a).y)
            + f32(textureDimensions(dtex_load).x + textureNumLayers(tex2a)),
    );
    acc += vec4<f32>(textureDimensions(texc).x + textureDimensions(dtex_cube).x);
    acc += vec4<f32>(f32(textureNumLayers(dtex_array_load)));
    acc += vec4<f32>(f32(textureLoad(tex2, vec2<i32>(0, 0), 0).x));
    acc += vec4<f32>(f32(textureLoad(tex2a, vec2<i32>(0, 0), 0, 0).y));
    acc += vec4<f32>(f32(textureLoad(tex3, vec3<i32>(0, 0, 0), 0).z));
    acc += vec4<f32>(vec4<i32>(0));
    let iv = textureLoad(tex2i, vec2<i32>(0, 0), 0);
    acc += vec4<f32>(f32(iv.x));
    return acc + vec4<f32>(n);
}
`
    result, ok := glsl_compile_source(t, src, "textures", Glsl_Options{entry_point = "fs_main"})
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 {
        return
    }
    out := result.outputs[0]
    testing.expect(t, strings.contains(out.source, "sampler2DShadow"))
    testing.expect(t, strings.contains(out.source, "sampler2DArrayShadow"))
    testing.expect(t, strings.contains(out.source, "samplerCubeShadow"))
    testing.expect(t, strings.contains(out.source, "samplerCube"))
    testing.expect(t, strings.contains(out.source, "texelFetch("))
    testing.expect(t, strings.contains(out.source, "textureSize("))
    testing.expect(t, strings.contains(out.source, "textureOffset("))
    testing.expect(t, strings.contains(out.source, "textureLodOffset("))
    testing.expect(t, strings.contains(out.source, "textureGradOffset("))
    testing.expect(t, strings.contains(out.source, "textureGrad("))
    found_plain, found_paired := false, false
    for sampler in out.metadata.samplers {
        if sampler.texture_group == 0 && sampler.texture_binding == 7 &&
           !sampler.has_sampler {
            found_plain = true
        }
        if sampler.texture_group == 0 && sampler.texture_binding == 9 &&
           sampler.has_sampler && sampler.sampler_group == 1 &&
           sampler.sampler_binding == 0 {
            found_paired = true
        }
    }
    testing.expect(t, found_plain)
    testing.expect(t, found_paired)
    testing.expect(t, validate_glsl(t, &vc, out, "textures"))
}

@(private = "file")
glsl_expect_unsupported :: proc(
    t: ^testing.T,
    src: string,
    label: string,
    substring: string,
    options := Glsl_Options{},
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
        features = glsl_features_from_unit(parsed.unit),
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
    if !testing.expectf(
        t,
        valid_result_ok(&checked),
        "%s: validation failed: %s",
        label,
        len(checked.diagnostics) > 0 ? checked.diagnostics[0].message : "",
    ) {
        return
    }
    result := glsl_compile(lowered.module, options)
    defer glsl_result_destroy(&result)
    testing.expectf(t, !glsl_result_ok(&result), "%s: expected GLSL glsl_compile failure", label)
    if len(result.diagnostics) == 0 {
        return
    }
    diag := result.diagnostics[0]
    testing.expectf(
        t,
        diag.code == "glsl-unsupported",
        "%s: expected unsupported diagnostic, got '%s': %s",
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
test_glsl_webgl2_sample_and_interpolation_extensions :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)

    src := `
struct VSOut {
    @builtin(position) position: vec4<f32>,
    @location(0) @interpolate(linear) linear_uv: vec2<f32>,
    @location(1) @interpolate(perspective, sample) sample_color: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32, @builtin(view_index) view_index: u32) -> VSOut {
    var out: VSOut;
    out.position = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    out.linear_uv = vec2<f32>(f32(vertex_index), f32(view_index));
    out.sample_color = vec4<f32>(1.0);
    return out;
}

struct FSOut {
    @builtin(sample_mask) sample_mask: u32,
    @location(0) color: vec4<f32>,
};

@fragment
fn fs_main(
    @builtin(sample_index) sample_index: u32,
    @builtin(sample_mask) sample_mask_in: u32,
    @builtin(view_index) view_index: u32,
    @location(0) @interpolate(linear) linear_uv: vec2<f32>,
    @location(1) @interpolate(perspective, sample) sample_color: vec4<f32>,
) -> FSOut {
    var out: FSOut;
    let mask = sample_mask_in & (1u << sample_index);
    out.sample_mask = mask;
    out.color = sample_color + vec4<f32>(linear_uv, f32(view_index), 0.0);
    return out;
}
`
    result, ok := glsl_compile_source(t, src, "webgl2 sample/interpolation extensions")
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)

    found_vs := false
    found_fs := false
    for output in result.outputs {
        switch output.entry_point {
        case "vs_main":
            found_vs = true
            testing.expect(
                t,
                strings.contains(output.source, "#extension GL_OVR_multiview2 : require"),
            )
            testing.expect(
                t,
                strings.contains(
                    output.source,
                    "layout(num_views = ODA_MULTIVIEW_VIEW_COUNT) in;",
                ),
            )
            testing.expect(
                t,
                strings.contains(
                    output.source,
                    "#extension GL_NV_shader_noperspective_interpolation : require",
                ),
            )
            testing.expect(
                t,
                strings.contains(
                    output.source,
                    "#extension GL_OES_shader_multisample_interpolation : require",
                ),
            )
            testing.expect(
                t,
                strings.contains(output.source, "noperspective out vec2 oda_varying_0"),
            )
            testing.expect(t, strings.contains(output.source, "sample out vec4 oda_varying_1"))
        case "fs_main":
            found_fs = true
            testing.expect(
                t,
                strings.contains(output.source, "#extension GL_OES_sample_variables : require"),
            )
            testing.expect(t, strings.contains(output.source, "uint(gl_SampleID)"))
            testing.expect(t, strings.contains(output.source, "uint(gl_SampleMaskIn[0])"))
            testing.expect(t, strings.contains(output.source, "gl_SampleMask[0] = int("))
            testing.expect(
                t,
                strings.contains(output.source, "noperspective in vec2 oda_varying_0"),
            )
            testing.expect(t, strings.contains(output.source, "sample in vec4 oda_varying_1"))
        }
        // glslangValidator does not implement the WebGL2 GLSL ES extension
        // directives used here (GL_OES_sample_variables, NV noperspective, ...);
        // the generated shaders are compiled by the browser/ANGLE probe.
    }
    testing.expect(t, found_vs)
    testing.expect(t, found_fs)
}

@(test)
test_glsl_rejects_unsupported_features :: proc(t: ^testing.T) {
    glsl_expect_unsupported(t, `@compute @workgroup_size(1) fn cs_main() {}`, "compute", "compute")
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var<storage, read> data: array<f32>;
@fragment fn fs_main() -> @location(0) vec4<f32> { return vec4<f32>(data[0]); }
`,
        "storage buffer",
        "storage buffers",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var img: texture_storage_2d<rgba8unorm, write>;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    textureStore(img, vec2<i32>(0, 0), vec4<f32>(1.0));
    return vec4<f32>(0.5);
}
`,
        "storage texture",
        "storage textures",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var ext: texture_external;
@group(0) @binding(1) var samp: sampler;
@fragment fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    return textureSampleBaseClampToEdge(ext, samp, pos.xy * 0.001);
}
`,
        "external texture",
        "external textures",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var t: texture_1d<f32>;
@fragment fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    return textureLoad(t, i32(pos.x), 0);
}
`,
        "1d texture",
        "1D textures",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    return textureGather(0, t, s, pos.xy);
}
`,
        "textureGather",
        "textureGather",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var t: texture_2d<f32>;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    let l = textureNumLevels(t);
    return vec4<f32>(f32(l));
}
`,
        "textureNumLevels",
        "textureNumLevels",
    )
    glsl_expect_unsupported(
        t,
        `
enable f16;
var<private> h: f16;
@fragment fn fs_main() -> @location(0) vec4<f32> { return vec4<f32>(f32(h)); }
`,
        "f16",
        "f16",
    )
    glsl_expect_unsupported(
        t,
        `
enable subgroups;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    let sum = subgroupAdd(1u);
    return vec4<f32>(f32(sum));
}
`,
        "subgroup operations",
        "subgroup operations",
    )
    glsl_expect_unsupported(
        t,
        `
enable subgroups;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    let b = subgroupBallot(true);
    return vec4<f32>(f32(b.x));
}
`,
        "subgroup ballot",
        "subgroup operations",
    )
    glsl_expect_unsupported(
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
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var image: texture_storage_2d<r32uint, atomic>;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    textureAtomicAdd(image, vec2<i32>(0), 1u);
    return vec4<f32>(1.0);
}
`,
        "atomic texture",
        "atomic textures",
    )
    glsl_expect_unsupported(
        t,
        `
fn ret_array() -> array<f32, 2> { return array<f32, 2>(1.0, 2.0); }
@fragment fn fs_main() -> @location(0) vec4<f32> {
    let a = array<array<f32, 2>, 2>(ret_array(), ret_array());
    return vec4<f32>(a[0][0]);
}
`,
        "arrays of arrays",
        "arrays of arrays",
    )
    glsl_expect_unsupported(
        t,
        `
enable int64;
var<private> value: i64 = 1;
@fragment fn fs_main() -> @location(0) vec4<f32> { return vec4<f32>(f32(value)); }
`,
        "i64",
        "i64",
    )
    glsl_expect_unsupported(
        t,
        `
enable float64;
var<private> value: f64 = 1.0;
@fragment fn fs_main() -> @location(0) vec4<f32> { return vec4<f32>(f32(value)); }
`,
        "f64",
        "f64",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var t: texture_cube_array<f32>;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    let d = textureDimensions(t);
    return vec4<f32>(f32(d.x));
}
`,
        "cube array texture (ES 3.00)",
        "cube array textures",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var t: texture_multisampled_2d<f32>;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    return textureLoad(t, vec2<i32>(0, 0), 0);
}
`,
        "multisampled texture",
        "multisampled textures",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var t: texture_multisampled_2d<f32>;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(f32(textureNumSamples(t)));
}
`,
        "textureNumSamples",
        "textureNumSamples",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var<storage, read> data: array<f32>;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(f32(arrayLength(&data)));
}
`,
        "arrayLength",
        "runtime-sized arrays",
    )
    glsl_expect_unsupported(
        t,
        `
enable clip_distances;
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @builtin(clip_distances) clip_distances: array<f32, 1>,
}
@vertex fn vs_main() -> VertexOutput {
    var out: VertexOutput;
    out.clip_distances[0] = 0.5;
    return out;
}
`,
        "clip distances",
        "clip distances",
    )
    glsl_expect_unsupported(
        t,
        `
enable primitive_index;
@fragment fn fs_main(@builtin(primitive_index) index: u32) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(index));
}
`,
        "primitive index",
        "builtin 'primitive_index'",
    )
    glsl_expect_unsupported(
        t,
        `
enable dual_source_blending;
struct FragmentOutput {
    @location(0) @blend_src(0) output0: vec4<f32>,
    @location(0) @blend_src(1) output1: vec4<f32>,
}
@fragment fn fs_main() -> FragmentOutput {
    return FragmentOutput(vec4(0.4, 0.3, 0.2, 0.1), vec4(0.9, 0.8, 0.7, 0.6));
}
`,
        "dual-source blending",
        "blend_src",
    )
    glsl_expect_unsupported(
        t,
        `
@fragment
@early_depth_test(force)
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.4, 0.3, 0.2, 0.1);
}
`,
        "early depth test",
        "early depth test",
    )
    glsl_expect_unsupported(
        t,
        `
struct Inner { m: mat2x2<f32> };
struct Outer { inner: Inner };
@group(0) @binding(0) var<uniform> u: Outer;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    let c = u.inner.m[0];
    return vec4<f32>(c.x, c.y, 0.0, 1.0);
}
`,
        "nested matCx2",
        "nested",
    )
    glsl_expect_unsupported(
        t,
        `
struct Uniforms { data: array<mat2x2<f32>, 2> };
@group(0) @binding(0) var<uniform> u: Uniforms;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    let c = u.data[0][0];
    return vec4<f32>(c.x, c.y, 0.0, 1.0);
}
`,
        "array of matCx2",
        "matCx2",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var depth: texture_depth_2d;
@group(0) @binding(1) var compare: sampler_comparison;
@fragment fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let a = textureSampleCompare(depth, compare, pos.xy * 0.001, 0.5);
    let b = textureLoad(depth, vec2<i32>(0, 0), 0);
    return vec4<f32>(a + b);
}
`,
        "depth compare and load",
        "comparison sampler and textureLoad",
    )
    glsl_expect_unsupported(
        t,
        `
@id(0) override missing: f32;
@fragment fn fs_main() -> @location(0) vec4<f32> { return vec4<f32>(missing); }
`,
        "override without default",
        "no default value",
    )
}

@(test)
test_glsl_rejects_compute :: proc(t: ^testing.T) {
    src := `
@compute @workgroup_size(1)
fn cs_main() {}
`
    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    if !testing.expect(t, wgsl_parse_ok(&parsed)) {
        return
    }
    lowered := lower_module(parsed.unit, src)
    defer lower_result_destroy(&lowered)
    if !testing.expect_value(t, len(lowered.diagnostics), 0) {
        return
    }
    result := glsl_compile(lowered.module)
    defer glsl_result_destroy(&result)
    testing.expect(t, !glsl_result_ok(&result))
    if len(result.diagnostics) > 0 {
        testing.expect_value(t, result.diagnostics[0].code, "glsl-unsupported")
        testing.expect(t, strings.contains(result.diagnostics[0].message, "compute"))
    }
}

@(private = "file")
expect_unsupported_compile_only :: proc(
    t: ^testing.T,
    src: string,
    label: string,
    substring: string,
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
    result := glsl_compile(lowered.module)
    defer glsl_result_destroy(&result)
    testing.expectf(t, !glsl_result_ok(&result), "%s: expected GLSL glsl_compile failure", label)
    if len(result.diagnostics) == 0 {
        return
    }
    diag := result.diagnostics[0]
    testing.expectf(
        t,
        diag.code == "glsl-unsupported",
        "%s: expected unsupported diagnostic, got '%s': %s",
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
test_glsl_rejects_f7_extensions :: proc(t: ^testing.T) {
    glsl_expect_unsupported(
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
    glsl_expect_unsupported(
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
    glsl_expect_unsupported(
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
    expect_unsupported_compile_only(
        t,
        `
enable cooperative_matrix;
@group(0) @binding(0) var<storage, read_write> mem: array<f32>;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    var c = coopLoad<coop_mat8x8<f32, C>>(&mem[0]);
    coopStore(c, &mem[0]);
    return vec4<f32>(0.0);
}
`,
        "cooperative matrix",
        "cooperative matrices",
    )
    expect_unsupported_compile_only(
        t,
        `
enable ray_query;
@group(0) @binding(0) var acc: acceleration_structure;
@fragment
fn fs_main() -> @location(0) vec4<f32> {
    var rq: ray_query;
    rayQueryInitialize(&rq, acc, RayDesc(0u, 0xffu, 0.0, 1.0, vec3<f32>(0.0), vec3<f32>(0.0, 1.0, 0.0)));
    while (rayQueryProceed(&rq)) {}
    return vec4<f32>(0.0);
}
`,
        "ray query",
        "ray queries",
    )
}


@(test)
test_glsl_f8_extensions :: proc(t: ^testing.T) {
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
    render_result, render_ok := glsl_compile_source(t, render_src, "f8 render features")
    if render_ok {
        defer glsl_result_destroy(&render_result)
        testing.expect_value(t, len(render_result.outputs), 1)
        if len(render_result.outputs) == 1 {
            out := render_result.outputs[0]
            testing.expect(t, strings.contains(out.source, "oda_tex_t0_1_s0_2"))
            testing.expect(t, strings.contains(out.source, "bump"))
        }
    }

    depth_plain := `
@fragment
fn fs() -> @builtin(frag_depth) f32 {
    return 0.5;
}
`
    plain_result, plain_ok := glsl_compile_source(t, depth_plain, "f8 plain frag depth")
    if plain_ok {
        defer glsl_result_destroy(&plain_result)
        if len(plain_result.outputs) == 1 {
            testing.expect(t, strings.contains(plain_result.outputs[0].source, "gl_FragDepth = "))
        }
    }

    glsl_expect_unsupported(
        t,
        `
@fragment
fn fs() -> @builtin(frag_depth, less) f32 {
    return 0.5;
}
`,
        "f8 frag depth mode",
        "frag_depth",
    )
    glsl_expect_unsupported(
        t,
        `
@group(0) @binding(0) var t: texture_storage_2d<r8unorm, read>;
@fragment
fn fs(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    return textureLoad(t, vec2<i32>(i32(pos.x), i32(pos.y)));
}
`,
        "f8 storage texture read",
        "storage textures",
    )
    expect_unsupported_compile_only(
        t,
        `
requires buffer_view;
@group(0) @binding(0) var<uniform> b: buffer<64>;
@fragment
fn fs() -> @location(0) vec4<f32> {
    let len = bufferLength(&b);
    return vec4<f32>(f32(len));
}
`,
        "f8 buffer view",
        "buffer views",
    )
    expect_unsupported_compile_only(
        t,
        `
enable atomic_vec2u_min_max;
@group(0) @binding(0) var<storage, read_write> a: atomic<vec2<u32>>;
@fragment
fn fs() -> @location(0) vec4<f32> {
    atomicStoreMin(&a, vec2<u32>(1u, 2u));
    return vec4<f32>(0.0);
}
`,
        "f8 atomic vec2u",
        "atomic",
    )
    glsl_expect_unsupported(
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
test_glsl_immediates :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
enable immediates;

struct PushConsts {
    color: vec4<f32>,
    position: vec4<f32>,
};

var<immediate> push_consts: PushConsts;

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> @builtin(position) vec4<f32> {
    return push_consts.position + push_consts.color * f32(index);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return push_consts.color;
}
`
    result, ok := glsl_compile_source(t, src, "immediates")
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 2)
    for output in result.outputs {
        testing.expect(t, strings.contains(output.source, "uniform "))
        testing.expect(t, strings.contains(output.source, "u_push_consts"))
        meta := output.metadata
        testing.expect_value(t, meta.immediate_size, u32(32))
        testing.expect_value(t, len(meta.immediates), 2)
        if len(meta.immediates) == 2 {
            first := meta.immediates[0]
            testing.expect_value(t, first.offset, u32(0))
            testing.expect_value(t, first.size_bytes, u32(16))
            testing.expect_value(t, first.kind, artifact.Immediate_Kind.F32x4)
            testing.expect(t, len(first.glsl_name) > 0)
            second := meta.immediates[1]
            testing.expect_value(t, second.offset, u32(16))
            testing.expect_value(t, second.size_bytes, u32(16))
            testing.expect_value(t, second.kind, artifact.Immediate_Kind.F32x4)
            testing.expect(t, len(second.glsl_name) > 0)
        }
        testing.expect(t, validate_glsl(t, &vc, output, output.entry_point))
    }

    layout_src := `
enable immediates;

struct Layout {
    scale: f32,
    offset: vec3<f32>,
    linear: mat2x3<f32>,
};

var<immediate> data: Layout;

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(data.offset, data.scale) +
        vec4<f32>(data.linear * vec2<f32>(data.scale, 1.0), 0.0);
}
`
    layout_result, layout_ok := glsl_compile_source(t, layout_src, "immediates layout")
    if !layout_ok {
        return
    }
    defer glsl_result_destroy(&layout_result)
    testing.expect_value(t, len(layout_result.outputs), 1)
    if len(layout_result.outputs) == 1 {
        output := layout_result.outputs[0]
        meta := output.metadata
        testing.expect_value(t, meta.immediate_size, u32(64))
        testing.expect_value(t, len(meta.immediates), 3)
        if len(meta.immediates) == 3 {
            first := meta.immediates[0]
            testing.expect_value(t, first.offset, u32(0))
            testing.expect_value(t, first.size_bytes, u32(4))
            testing.expect_value(t, first.kind, artifact.Immediate_Kind.F32)
            second := meta.immediates[1]
            testing.expect_value(t, second.offset, u32(16))
            testing.expect_value(t, second.size_bytes, u32(12))
            testing.expect_value(t, second.kind, artifact.Immediate_Kind.F32x3)
            third := meta.immediates[2]
            testing.expect_value(t, third.offset, u32(32))
            testing.expect_value(t, third.size_bytes, u32(32))
            testing.expect_value(t, third.kind, artifact.Immediate_Kind.Mat2x3)
        }
        testing.expect(t, validate_glsl(t, &vc, output, output.entry_point))
    }
}

@(test)
test_glsl_desktop_330_target :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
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
    result, ok := glsl_compile_source(t, src, "desktop330", Glsl_Options{target = .OpenGL_3_3})
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 2)
    for output in result.outputs {
        testing.expect(t, strings.contains(output.source, "#version 330 core"))
        testing.expect(t, !strings.contains(output.source, "#version 300 es"))
        testing.expect(t, !strings.contains(output.source, "precision highp"))
        testing.expect(t, !strings.contains(output.source, "uniform highp"))
        testing.expect(t, !strings.contains(output.source, "#extension GL_OES"))
        if output.stage == .Fragment {
            testing.expect(t, strings.contains(output.source, "uniform sampler2D"))
        } else {
            testing.expect(t, !strings.contains(output.source, "uniform sampler2D"))
        }
        testing.expect(t, validate_glsl(t, &vc, output, output.entry_point))
    }
}

@(test)
test_glsl_desktop_1d_multisample_target :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@group(0) @binding(0) var t1: texture_1d<f32>;
@group(0) @binding(1) var tms: texture_multisampled_2d<f32>;

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let a = textureLoad(t1, i32(pos.x), 0);
    let b = textureLoad(tms, vec2<i32>(i32(pos.x), i32(pos.y)), 0);
    let dims = textureDimensions(tms);
    let samples = textureNumSamples(tms);
    return a + b + vec4<f32>(f32(dims.x), f32(samples), 0.0, 0.0);
}
`
    result, ok := glsl_compile_source(
        t,
        src,
        "desktop450",
        Glsl_Options{target = .OpenGL_4_5},
    )
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 0 {
        return
    }
    output := result.outputs[0]
    testing.expect(t, strings.contains(output.source, "#version 450 core"))
    testing.expect(t, strings.contains(output.source, "uniform sampler1D "))
    testing.expect(t, strings.contains(output.source, "uniform sampler2DMS "))
    testing.expect(t, strings.contains(output.source, "texelFetch(oda_tex_t0_0, int("))
    testing.expect(t, strings.contains(output.source, "texelFetch(oda_tex_t0_1, ivec2("))
    testing.expect(t, strings.contains(output.source, "textureSize(oda_tex_t0_1)"))
    testing.expect(t, strings.contains(output.source, "textureSamples(oda_tex_t0_1)"))
    testing.expect(t, validate_glsl(t, &vc, output, output.entry_point))
}

@(test)
test_glsl_desktop_compute_storage_buffer :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
struct Params {
    count: u32,
    scale: f32,
};

@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@group(0) @binding(1) var<storage, read> params: Params;

@compute @workgroup_size(64)
fn cs_main(@builtin(global_invocation_id) id: vec3<u32>) {
    let i = id.x;
    if (i < params.count) {
        data[i] = data[i] + u32(params.scale);
    }
}
`
    result, ok := glsl_compile_source(
        t,
        src,
        "desktop_compute",
        Glsl_Options{target = .OpenGL_4_5},
    )
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 0 {
        return
    }
    output := result.outputs[0]
    testing.expect_value(t, output.stage, .Compute)
    testing.expect(t, strings.contains(output.source, "#version 450 core"))
    testing.expect(t, strings.contains(output.source, "layout(local_size_x = 64"))
    testing.expect(t, strings.contains(output.source, "layout(std430) buffer oda_ssbo_0_0"))
    testing.expect(t, strings.contains(output.source, "uint u_data[];"))
    testing.expect(t, strings.contains(output.source, "gl_GlobalInvocationID"))
    testing.expect_value(t, len(output.metadata.ssbos), 2)
    if len(output.metadata.ssbos) == 2 {
        first := output.metadata.ssbos[0]
        testing.expect_value(t, first.group, u32(0))
        testing.expect_value(t, first.binding, u32(0))
        testing.expect_value(t, first.glsl_name, "oda_ssbo_0_0")
        testing.expect_value(t, first.storage_writable, true)
        second := output.metadata.ssbos[1]
        testing.expect_value(t, second.group, u32(0))
        testing.expect_value(t, second.binding, u32(1))
        testing.expect_value(t, second.glsl_name, "oda_ssbo_0_1")
        testing.expect_value(t, second.storage_writable, false)
    }
    testing.expect(t, validate_glsl(t, &vc, output, output.entry_point))
}

@(test)
test_glsl_desktop_compute_workgroup_memory :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@group(0) @binding(0) var<storage, read_write> data: array<vec4<f32>>;

var<workgroup> shared_data: array<vec4<f32>, 4>;

@compute @workgroup_size(4)
fn cs_main(
    @builtin(global_invocation_id) global_id: vec3<u32>,
    @builtin(local_invocation_id) local_id: vec3<u32>,
) {
    shared_data[local_id.x] = vec4<f32>(f32(global_id.x));
    workgroupBarrier();
    let other = shared_data[(local_id.x + 1u) % 4u];
    data[global_id.x] = other;
}
`
    result, ok := glsl_compile_source(
        t,
        src,
        "desktop_compute_workgroup",
        Glsl_Options{target = .OpenGL_4_5},
    )
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 0 {
        return
    }
    output := result.outputs[0]
    testing.expect_value(t, output.stage, .Compute)
    testing.expect(t, strings.contains(output.source, "shared vec4 u_shared_data[4];"))
    testing.expect(t, strings.contains(output.source, "gl_LocalInvocationIndex"))
    testing.expect(t, strings.contains(output.source, "for (uint oda_zero_flat_"))
    testing.expect(t, strings.contains(output.source, "u_shared_data[oda_zero_i_"))
    testing.expect(t, strings.contains(output.source, "memoryBarrierShared();"))
    testing.expect(t, strings.contains(output.source, "barrier();"))
    testing.expect(t, validate_glsl(t, &vc, output, output.entry_point))
}

@(test)
test_glsl_desktop_compute_storage_texture :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@group(0) @binding(0) var dst: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(1) var src: texture_storage_2d<r32uint, read>;

@compute @workgroup_size(8, 8)
fn cs_main(@builtin(global_invocation_id) id: vec3<u32>) {
    let v = textureLoad(src, vec2<i32>(i32(id.x), i32(id.y)));
    let dims = textureDimensions(src);
    textureStore(dst, vec2<i32>(i32(id.x), i32(id.y)), vec4<f32>(f32(v.x + dims.x), 0.0, 0.0, 1.0));
}
`
    result, ok := glsl_compile_source(
        t,
        src,
        "desktop_compute_storage_texture",
        Glsl_Options{target = .OpenGL_4_5},
    )
    if !ok {
        return
    }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) == 0 {
        return
    }
    output := result.outputs[0]
    testing.expect_value(t, output.stage, .Compute)
    testing.expect(t, strings.contains(output.source, "layout(rgba8) uniform writeonly image2D"))
    testing.expect(t, strings.contains(output.source, "layout(r32ui) uniform readonly uimage2D"))
    testing.expect(t, strings.contains(output.source, "imageLoad("))
    testing.expect(t, strings.contains(output.source, "imageSize("))
    testing.expect(t, strings.contains(output.source, "imageStore("))
    testing.expect_value(t, len(output.metadata.images), 2)
    found_dst, found_src := false, false
    for image in output.metadata.images {
        if image.group != 0 || image.binding > 1 {
            continue
        }
        if image.binding == 0 {
            found_dst = true
            testing.expect_value(t, image.dimension, artifact.Image_Dimension.D2)
            testing.expect_value(t, image.format, artifact.Texel_Format.Rgba8_Unorm)
            testing.expect_value(t, image.access, artifact.Access_Mode.Write)
        } else {
            found_src = true
            testing.expect_value(t, image.dimension, artifact.Image_Dimension.D2)
            testing.expect_value(t, image.format, artifact.Texel_Format.R32_Uint)
            testing.expect_value(t, image.access, artifact.Access_Mode.Read)
        }
    }
    testing.expect(t, found_dst)
    testing.expect(t, found_src)
    testing.expect(t, validate_glsl(t, &vc, output, output.entry_point))
}

@(test)
test_glsl_first_instance_uniform :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
};

@vertex
fn vs_main(
    @builtin(vertex_index) vertex_index: u32,
    @builtin(instance_index) instance_index: u32,
) -> VertexOutput {
    var out: VertexOutput;
    out.position = vec4<f32>(f32(vertex_index + instance_index) * 0.001, 0.0, 0.0, 1.0);
    return out;
}
`
    es, es_ok := glsl_compile_source(t, src, "first_instance es")
    if es_ok {
        defer glsl_result_destroy(&es)
        if len(es.outputs) > 0 {
            out := es.outputs[0]
            testing.expect(
                t,
                strings.contains(out.source, "uniform highp uint oda_first_instance;"),
            )
            testing.expect(
                t,
                strings.contains(out.source, "(uint(gl_InstanceID) + oda_first_instance)"),
            )
            testing.expect(t, validate_glsl(t, &vc, out, "first_instance es"))
        }
    }
    desktop, desktop_ok := glsl_compile_source(
        t,
        src,
        "first_instance desktop",
        Glsl_Options{target = .OpenGL_4_5},
    )
    if !desktop_ok {
        return
    }
    defer glsl_result_destroy(&desktop)
    if len(desktop.outputs) == 0 {
        return
    }
    out := desktop.outputs[0]
    testing.expect(t, strings.contains(out.source, "uniform uint oda_first_instance;"))
    testing.expect(t, !strings.contains(out.source, "uniform highp uint oda_first_instance;"))
    testing.expect(
        t,
        strings.contains(out.source, "(uint(gl_InstanceID) + oda_first_instance)"),
    )
    testing.expect(t, validate_glsl(t, &vc, out, "first_instance desktop"))
}

@(test)
test_glsl_desktop_extension_gating :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    packing_src := `
@fragment
fn fs_main(@location(0) v: vec2<f32>) -> @location(0) vec4<f32> {
    let packed = pack2x16float(v);
    let unpacked = unpack2x16float(packed);
    let quantized = quantizeToF16(v.x);
    return vec4<f32>(unpacked, quantized, 1.0);
}
`
    packed330, ok330 := glsl_compile_source(
        t,
        packing_src,
        "packing 330",
        Glsl_Options{target = .OpenGL_3_3, entry_point = "fs_main"},
    )
    if ok330 {
        defer glsl_result_destroy(&packed330)
        if len(packed330.outputs) > 0 {
            out := packed330.outputs[0]
            testing.expect(
                t,
                strings.contains(out.source, "#extension GL_ARB_shading_language_packing : require"),
            )
            testing.expect(t, validate_glsl(t, &vc, out, "packing 330"))
        }
    }
    packed420, ok420 := glsl_compile_source(
        t,
        packing_src,
        "packing 420",
        Glsl_Options{target = .OpenGL_4_2, entry_point = "fs_main"},
    )
    if ok420 {
        defer glsl_result_destroy(&packed420)
        if len(packed420.outputs) > 0 {
            out := packed420.outputs[0]
            testing.expect(
                t,
                !strings.contains(out.source, "GL_ARB_shading_language_packing"),
            )
            testing.expect(t, validate_glsl(t, &vc, out, "packing 420"))
        }
    }

    sample_src := `
@fragment
fn fs_main(
    @builtin(sample_index) sample_index: u32,
    @builtin(position) position: vec4<f32>,
) -> @location(0) vec4<f32> {
    return vec4<f32>(f32(sample_index), position.x, 0.0, 1.0);
}
`
    samples330, samples_ok := glsl_compile_source(
        t,
        sample_src,
        "sample variables 330",
        Glsl_Options{target = .OpenGL_3_3, entry_point = "fs_main"},
    )
    if samples_ok {
        defer glsl_result_destroy(&samples330)
        if len(samples330.outputs) > 0 {
            out := samples330.outputs[0]
            testing.expect(
                t,
                strings.contains(out.source, "#extension GL_ARB_sample_shading : require"),
            )
            testing.expect(
                t,
                strings.contains(out.source, "#extension GL_ARB_gpu_shader5 : require"),
            )
            testing.expect(t, validate_glsl(t, &vc, out, "sample variables 330"))
        }
    }
    samples400, samples400_ok := glsl_compile_source(
        t,
        sample_src,
        "sample variables 400",
        Glsl_Options{target = .OpenGL_4_0, entry_point = "fs_main"},
    )
    if samples400_ok {
        defer glsl_result_destroy(&samples400)
        if len(samples400.outputs) > 0 {
            out := samples400.outputs[0]
            testing.expect(t, !strings.contains(out.source, "GL_ARB_sample_shading"))
            testing.expect(t, !strings.contains(out.source, "GL_ARB_gpu_shader5"))
            testing.expect(t, validate_glsl(t, &vc, out, "sample variables 400"))
        }
    }
}

@(test)
test_glsl_cube_array_targets :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@group(0) @binding(0) var cube_tex: texture_cube_array<f32>;
@group(0) @binding(1) var samp: sampler;
@group(1) @binding(0) var depth_cube_tex: texture_depth_cube_array;
@group(1) @binding(1) var cmp: sampler_comparison;

@fragment
fn fs_main(
    @location(0) dir: vec3<f32>,
    @location(1) @interpolate(flat) layer: i32,
    @builtin(position) position: vec4<f32>,
) -> @location(0) vec4<f32> {
    let color = textureSample(cube_tex, samp, dir, layer);
    let depth = textureSampleCompare(depth_cube_tex, cmp, dir, layer, 0.5);
    return color + vec4<f32>(depth, position.x, 0.0, 0.0);
}
`
    desktop330, ok330 := glsl_compile_source(
        t,
        src,
        "cube array 330",
        Glsl_Options{target = .OpenGL_3_3, entry_point = "fs_main"},
    )
    if ok330 {
        defer glsl_result_destroy(&desktop330)
        if len(desktop330.outputs) > 0 {
            out := desktop330.outputs[0]
            testing.expect(
                t,
                strings.contains(out.source, "#extension GL_ARB_texture_cube_map_array : require"),
            )
            testing.expect(t, strings.contains(out.source, "uniform samplerCubeArray "))
            testing.expect(t, strings.contains(out.source, "uniform samplerCubeArrayShadow "))
            testing.expect(t, validate_glsl(t, &vc, out, "cube array 330"))
        }
    }
    desktop450, ok450 := glsl_compile_source(
        t,
        src,
        "cube array 450",
        Glsl_Options{target = .OpenGL_4_5, entry_point = "fs_main"},
    )
    if ok450 {
        defer glsl_result_destroy(&desktop450)
        if len(desktop450.outputs) > 0 {
            out := desktop450.outputs[0]
            testing.expect(t, !strings.contains(out.source, "GL_ARB_texture_cube_map_array"))
            testing.expect(t, strings.contains(out.source, "uniform samplerCubeArray "))
            testing.expect(t, validate_glsl(t, &vc, out, "cube array 450"))
        }
    }
    es310, es_ok := glsl_compile_source(
        t,
        src,
        "cube array es 310",
        Glsl_Options{target = .OpenGL_ES_3_1, entry_point = "fs_main"},
    )
    if es_ok {
        defer glsl_result_destroy(&es310)
        if len(es310.outputs) > 0 {
            out := es310.outputs[0]
            testing.expect(
                t,
                strings.contains(out.source, "#extension GL_EXT_texture_cube_map_array : require"),
            )
            testing.expect(t, strings.contains(out.source, "uniform highp samplerCubeArray "))
            testing.expect(t, validate_glsl(t, &vc, out, "cube array es 310"))
        }
    }
}

@(test)
test_glsl_desktop_texture_query_gating :: proc(t: ^testing.T) {
    vc := glsl_val_context_init()
    defer glsl_val_context_destroy(&vc)
    src := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var sample_tex: texture_multisampled_2d<f32>;

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(
        f32(textureNumLevels(tex)),
        f32(textureNumSamples(sample_tex)),
        0.0,
        1.0,
    );
}
`
    desktop430, ok430 := glsl_compile_source(
        t,
        src,
        "texture query 430",
        Glsl_Options{target = .OpenGL_4_3, entry_point = "fs_main"},
    )
    if ok430 {
        defer glsl_result_destroy(&desktop430)
        if len(desktop430.outputs) > 0 {
            out := desktop430.outputs[0]
            testing.expect(
                t,
                strings.contains(out.source, "#extension GL_ARB_shader_texture_image_samples : require"),
            )
            testing.expect(t, !strings.contains(out.source, "GL_ARB_texture_query_levels"))
            testing.expect(t, strings.contains(out.source, "uint(textureQueryLevels("))
            testing.expect(t, strings.contains(out.source, "uint(textureSamples("))
            testing.expect(t, validate_glsl(t, &vc, out, "texture query 430"))
        }
    }
    desktop450, ok450 := glsl_compile_source(
        t,
        src,
        "texture query 450",
        Glsl_Options{target = .OpenGL_4_5, entry_point = "fs_main"},
    )
    if ok450 {
        defer glsl_result_destroy(&desktop450)
        if len(desktop450.outputs) > 0 {
            out := desktop450.outputs[0]
            testing.expect(
                t,
                !strings.contains(out.source, "GL_ARB_shader_texture_image_samples"),
            )
            testing.expect(t, validate_glsl(t, &vc, out, "texture query 450"))
        }
    }
}

@(test)
test_glsl_structured_metadata :: proc(t: ^testing.T) {
    src := `
struct U { c: vec4<f32> };
@group(0) @binding(0) var<uniform> u: U;
@fragment fn fs_main() -> @location(0) vec4<f32> {
    return u.c;
}
`
    result, ok := glsl_compile_source(t, src, "structured metadata", Glsl_Options{target = .OpenGL_4_5})
    if !ok { return }
    defer glsl_result_destroy(&result)
    testing.expect_value(t, len(result.outputs), 1)
    if len(result.outputs) != 1 { return }
    meta := result.outputs[0].metadata
    testing.expect_value(t, len(meta.blocks), 1)
    if len(meta.blocks) == 1 {
        testing.expect_value(t, meta.blocks[0].group, u32(0))
        testing.expect_value(t, meta.blocks[0].binding, u32(0))
        testing.expect_value(t, meta.blocks[0].glsl_name, "oda_ubo_0_0")
        testing.expect_value(t, meta.blocks[0].storage_writable, false)
    }
    testing.expect_value(t, meta.immediate_size, u32(0))

    sampler_src := `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var depth_tex: texture_depth_2d;
@group(0) @binding(3) var cmp: sampler_comparison;

@fragment
fn fs_main(@builtin(position) position: vec4<f32>) -> @location(0) vec4<f32> {
    let color = textureSample(tex, samp, position.xy);
    let depth = textureSampleCompare(depth_tex, cmp, position.xy, 0.5);
    return color + vec4<f32>(depth, 1.0, 1.0, 1.0);
}
`
    sampler_result, sampler_ok := glsl_compile_source(
        t,
        sampler_src,
        "structured metadata samplers",
        Glsl_Options{entry_point = "fs_main"},
    )
    if !sampler_ok {
        return
    }
    defer glsl_result_destroy(&sampler_result)
    if len(sampler_result.outputs) == 0 {
        return
    }
    sampler_out := sampler_result.outputs[0]
    testing.expect_value(t, len(sampler_out.metadata.samplers), 2)
    found_color, found_depth := false, false
    for sampler in sampler_out.metadata.samplers {
        if sampler.texture_group == 0 && sampler.texture_binding == 0 {
            found_color = true
            testing.expect_value(t, sampler.has_sampler, true)
            testing.expect_value(t, sampler.sampler_group, u32(0))
            testing.expect_value(t, sampler.sampler_binding, u32(1))
            testing.expect_value(t, sampler.glsl_name, "oda_tex_t0_0_s0_1")
            testing.expect_value(t, sampler.dimension, artifact.Image_Dimension.D2)
            testing.expect_value(t, sampler.sample_type, artifact.Texture_Sample_Type.Float)
            testing.expect_value(t, sampler.comparison, false)
        } else if sampler.texture_group == 0 && sampler.texture_binding == 2 {
            found_depth = true
            testing.expect_value(t, sampler.has_sampler, true)
            testing.expect_value(t, sampler.sampler_group, u32(0))
            testing.expect_value(t, sampler.sampler_binding, u32(3))
            testing.expect_value(t, sampler.glsl_name, "oda_tex_t0_2_s0_3")
            testing.expect_value(t, sampler.dimension, artifact.Image_Dimension.D2)
            testing.expect_value(t, sampler.sample_type, artifact.Texture_Sample_Type.Depth)
            testing.expect_value(t, sampler.comparison, true)
        }
    }
    testing.expect(t, found_color)
    testing.expect(t, found_depth)

    storage_src := `
@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@group(0) @binding(1) var<storage, read> source: array<u32>;
@group(0) @binding(2) var image: texture_storage_2d<rgba8unorm, write>;

@compute @workgroup_size(1)
fn cs_main() {
    data[0] = source[0];
    textureStore(image, vec2<i32>(0, 0), vec4<f32>(1.0));
}
`
    storage_result, storage_ok := glsl_compile_source(
        t,
        storage_src,
        "structured metadata storage",
        Glsl_Options{target = .OpenGL_4_5},
    )
    if !storage_ok {
        return
    }
    defer glsl_result_destroy(&storage_result)
    if len(storage_result.outputs) == 0 {
        return
    }
    storage_meta := storage_result.outputs[0].metadata
    testing.expect_value(t, len(storage_meta.ssbos), 2)
    if len(storage_meta.ssbos) == 2 {
        first := storage_meta.ssbos[0]
        testing.expect_value(t, first.group, u32(0))
        testing.expect_value(t, first.binding, u32(0))
        testing.expect_value(t, first.glsl_name, "oda_ssbo_0_0")
        testing.expect_value(t, first.storage_writable, true)
        second := storage_meta.ssbos[1]
        testing.expect_value(t, second.group, u32(0))
        testing.expect_value(t, second.binding, u32(1))
        testing.expect_value(t, second.glsl_name, "oda_ssbo_0_1")
        testing.expect_value(t, second.storage_writable, false)
    }
    testing.expect_value(t, len(storage_meta.images), 1)
    if len(storage_meta.images) == 1 {
        image := storage_meta.images[0]
        testing.expect_value(t, image.group, u32(0))
        testing.expect_value(t, image.binding, u32(2))
        testing.expect_value(t, image.dimension, artifact.Image_Dimension.D2)
        testing.expect_value(t, image.format, artifact.Texel_Format.Rgba8_Unorm)
        testing.expect_value(t, image.access, artifact.Access_Mode.Write)
    }
}
