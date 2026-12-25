#+build windows
#+vet explicit-allocators
package gpu

// Internal D3D11 helper shaders are authored in WGSL and compiled at runtime
// through the same WGSL -> HLSL -> D3DCompile path as user shaders. The
// generated HLSL uses flat D3D11 register allocation: binding 0 (uniform)
// lands in b0, the read resource in t0 and the written resource in u0 when
// `uav_slot_count` is 1.

import "core:fmt"
import "core:strings"

D3D11_CLEAR_VS_WGSL :: `
@vertex
fn main(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    let x = select(-1.0, 3.0, (vid & 1u) != 0u);
    let y = select(-1.0, 3.0, (vid & 2u) != 0u);
    return vec4<f32>(x, y, 0.0, 1.0);
}
`

D3D11_CLEAR_PS_UINT_WGSL :: `
struct ClearParams {
    value: vec4<u32>,
};
@group(0) @binding(0) var<uniform> params: ClearParams;
@fragment
fn main() -> @location(0) vec4<u32> {
    return params.value;
}
`

D3D11_CLEAR_PS_SINT_WGSL :: `
struct ClearParams {
    value: vec4<i32>,
};
@group(0) @binding(0) var<uniform> params: ClearParams;
@fragment
fn main() -> @location(0) vec4<i32> {
    return params.value;
}
`

d3d11_compile_internal_wgsl :: proc(
    impl: ^D3D11_Device_Impl,
    source: string,
    stage: Shader_Stage,
    loc := #caller_location,
) -> (
    dxbc: []u8,
    ok: bool,
) {
    allocator := context.allocator
    entries, err := wgsl_compile_to_hlsl_entries(source, 1, allocator)
    if len(err) > 0 {
        fmt.eprintf("D3D11 internal WGSL compilation failed: %s\n", err)
        delete(err, allocator)
        return nil, false
    }
    defer free_wgsl_hlsl_entries(entries, allocator)

    for entry in entries {
        if entry.stage != stage {
            continue
        }
        compiled, err_msg, compiled_ok := d3d11_compile_hlsl_to_dxbc(
            impl,
            entry.source,
            stage,
            entry.entry_point,
            loc,
        )
        if !compiled_ok {
            if len(err_msg) > 0 {
                fmt.eprintf("D3D11 internal HLSL compilation failed: %s\n", err_msg)
                delete(err_msg, impl.allocator)
            }
            return nil, false
        }
        return compiled, true
    }
    fmt.eprintf("D3D11 internal WGSL module has no %v entry point\n", stage)
    return nil, false
}

@(private = "file")
d3d11_blit_component_name :: proc "contextless" (ch: int) -> string {
    switch ch {
    case 0:
        return "x"
    case 1:
        return "y"
    case 2:
        return "z"
    case 3:
        return "w"
    }
    unreachable()
}

@(private = "file")
d3d11_blit_component_byte_offset :: proc "contextless" (
    key: D3D11_Blit_Shader_Key,
    ch: int,
) -> int {
    if key.bgra && key.bits == 8 && key.channels == 4 {
        switch ch {
        case 0:
            return 2
        case 1:
            return 1
        case 2:
            return 0
        case 3:
            return 3
        }
    }
    return ch * (int(key.bits) / 8)
}

@(private = "file")
d3d11_blit_wgsl_component_class :: proc "contextless" (key: D3D11_Blit_Shader_Key) -> string {
    switch key.component {
    case .Uint:
        return "u32"
    case .Sint, .Snorm:
        return "i32"
    case .Float, .Unorm:
        return "f32"
    }
    unreachable()
}

@(private = "file")
d3d11_blit_wgsl_storage_format :: proc "contextless" (key: D3D11_Blit_Shader_Key) -> string {
    switch key.component {
    case .Uint:
        switch key.bits {
        case 8:
            return "rgba8uint"
        case 16:
            return "rgba16uint"
        case 32:
            return "rgba32uint"
        }
    case .Sint, .Snorm:
        switch key.bits {
        case 8:
            return "rgba8sint"
        case 16:
            return "rgba16sint"
        case 32:
            return "rgba32sint"
        }
    case .Float, .Unorm:
        switch key.bits {
        case 8:
            return "rgba8unorm"
        case 16:
            return "rgba16float"
        case 32:
            return "rgba32float"
        }
    }
    unreachable()
}

@(private = "file")
d3d11_blit_wgsl_byte_mask :: proc "contextless" (bits: u8) -> string {
    switch bits {
    case 8:
        return "0xffu"
    case 16:
        return "0xffffu"
    case 32:
        return "0xffffffffu"
    }
    unreachable()
}

@(private = "file")
d3d11_blit_write_wgsl_srgb_to_linear :: proc(bldr: ^strings.Builder) {
    strings.write_string(
        bldr,
        `fn srgb_comp_to_linear(s: f32) -> f32 {
    return select(pow((s + 0.055) / 1.055, 2.4), s / 12.92, s <= 0.04045);
}
`,
    )
}

@(private = "file")
d3d11_blit_write_wgsl_srgb_from_linear :: proc(bldr: ^strings.Builder) {
    strings.write_string(
        bldr,
        `fn srgb_comp_from_linear(l: f32) -> f32 {
    let c = clamp(l, 0.0, 1.0);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}
`,
    )
}

d3d11_blit_build_wgsl :: proc(key: D3D11_Blit_Shader_Key) -> string {
    bldr := strings.builder_make(0, 4096, context.allocator)
    texel_size := int(key.channels) * (int(key.bits) / 8)
    loop_ty := d3d11_blit_wgsl_component_class(key)

    strings.write_string(
        &bldr,
        `struct Params {
    copy_size: vec4<u32>,
    tex_origin: vec4<u32>,
    buf_layout: vec4<u32>,
};
@group(0) @binding(0) var<uniform> params: Params;
`,
    )
    fmt.sbprintf(&bldr, "const TEXEL_SIZE: u32 = %du;\n", texel_size)

    switch key.direction {
    case .Buffer_To_Texture:
        tex_dim := key.dimension == .D3 ? "3d" : "2d_array"
        fmt.sbprintf(
            &bldr,
            "@group(0) @binding(1) var<storage, read> src_buf: array<u32>;\n" +
            "@group(0) @binding(2) var dst_tex: texture_storage_%s<%s, write>;\n",
            tex_dim,
            d3d11_blit_wgsl_storage_format(key),
        )
        strings.write_string(
            &bldr,
            `fn load8(off: u32) -> u32 {
    let w = src_buf[off >> 2u];
    return (w >> ((off & 3u) * 8u)) & 0xffu;
}
fn load16(off: u32) -> u32 {
    let w = src_buf[off >> 2u];
    return (w >> ((off & 3u) * 8u)) & 0xffffu;
}
fn load32(off: u32) -> u32 {
    let aligned = off >> 2u;
    let shift = (off & 3u) * 8u;
    let a = src_buf[aligned];
    if (shift == 0u) {
        return a;
    }
    let b = src_buf[aligned + 1u];
    return (a >> shift) | (b << (32u - shift));
}
`,
        )
        if key.srgb {
            d3d11_blit_write_wgsl_srgb_to_linear(&bldr)
        }
        strings.write_string(
            &bldr,
            `@compute @workgroup_size(8, 8, 1)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x >= params.copy_size.x || id.y >= params.copy_size.y ||
        id.z >= params.copy_size.z) {
        return;
    }
    let row_byte = params.buf_layout.x +
        (id.z * params.buf_layout.z + id.y) * params.buf_layout.y +
        id.x * TEXEL_SIZE;
`,
        )
        zero_literal := "0u"
        switch key.component {
        case .Sint, .Snorm:
            zero_literal = "0"
        case .Float, .Unorm:
            zero_literal = "0.0"
        case .Uint:
            zero_literal = "0u"
        }
        fmt.sbprintf(&bldr, "    var v = vec4<%s>(%s);\n", loop_ty, zero_literal)
        for ch in 0 ..< int(key.channels) {
            off := d3d11_blit_component_byte_offset(key, ch)
            load_fn: string
            switch key.bits {
            case 8:
                load_fn = "load8"
            case 16:
                load_fn = "load16"
            case 32:
                load_fn = "load32"
            }
            fmt.sbprintf(&bldr, "    let raw%d = %s(row_byte + %du);\n", ch, load_fn, off)
            cname := d3d11_blit_component_name(ch)
            switch key.component {
            case .Uint:
                fmt.sbprintf(&bldr, "    v.%s = raw%d;\n", cname, ch)
            case .Sint, .Snorm:
                switch key.bits {
                case 8:
                    fmt.sbprintf(
                        &bldr,
                        "    v.%s = i32(raw%d) - select(0, 256, raw%d >= 128u);\n",
                        cname,
                        ch,
                        ch,
                    )
                case 16:
                    fmt.sbprintf(
                        &bldr,
                        "    v.%s = i32(raw%d) - select(0, 65536, raw%d >= 32768u);\n",
                        cname,
                        ch,
                        ch,
                    )
                case 32:
                    fmt.sbprintf(&bldr, "    v.%s = bitcast<i32>(raw%d);\n", cname, ch)
                }
            case .Unorm:
                max_value := key.bits == 8 ? "255.0" : "65535.0"
                if key.srgb && ch < 3 {
                    fmt.sbprintf(
                        &bldr,
                        "    v.%s = srgb_comp_to_linear(f32(raw%d) * (1.0 / %s));\n",
                        cname,
                        ch,
                        max_value,
                    )
                } else {
                    fmt.sbprintf(
                        &bldr,
                        "    v.%s = f32(raw%d) * (1.0 / %s);\n",
                        cname,
                        ch,
                        max_value,
                    )
                }
            case .Float:
                if key.bits == 32 {
                    fmt.sbprintf(&bldr, "    v.%s = bitcast<f32>(raw%d);\n", cname, ch)
                } else {
                    fmt.sbprintf(&bldr, "    v.%s = unpack2x16float(raw%d).x;\n", cname, ch)
                }
            }
        }
        if key.dimension == .D3 {
            strings.write_string(
                &bldr,
                "    textureStore(dst_tex, vec3<i32>(" +
                "i32(params.tex_origin.x + id.x), " +
                "i32(params.tex_origin.y + id.y), " +
                "i32(params.tex_origin.z + id.z)), v);\n}\n",
            )
        } else {
            strings.write_string(
                &bldr,
                "    textureStore(dst_tex, vec2<i32>(" +
                "i32(params.tex_origin.x + id.x), " +
                "i32(params.tex_origin.y + id.y)), 0, v);\n}\n",
            )
        }

    case .Texture_To_Buffer:
        if key.dimension == .D3 {
            fmt.sbprintf(&bldr, "@group(0) @binding(1) var src_tex: texture_3d<%s>;\n", loop_ty)
        } else {
            fmt.sbprintf(
                &bldr,
                "@group(0) @binding(1) var src_tex: texture_2d_array<%s>;\n",
                loop_ty,
            )
        }
        strings.write_string(
            &bldr,
            "@group(0) @binding(2) var<storage, read_write> dst_buf: array<u32>;\n",
        )
        if key.srgb {
            d3d11_blit_write_wgsl_srgb_from_linear(&bldr)
        }
        strings.write_string(&bldr, "fn texel_byte_at(x: u32, y: u32, z: u32, b: u32) -> u32 {\n")
        if key.dimension == .D3 {
            strings.write_string(
                &bldr,
                "    let v = textureLoad(src_tex, vec3<i32>(i32(x), i32(y), i32(z)), 0);\n",
            )
        } else {
            strings.write_string(
                &bldr,
                "    let v = textureLoad(src_tex, vec2<i32>(i32(x), i32(y)), 0, 0);\n",
            )
        }
        mask := d3d11_blit_wgsl_byte_mask(key.bits)
        for ch in 0 ..< int(key.channels) {
            cname := d3d11_blit_component_name(ch)
            switch key.component {
            case .Uint:
                fmt.sbprintf(&bldr, "    let raw%d = v.%s & %s;\n", ch, cname, mask)
            case .Sint, .Snorm:
                fmt.sbprintf(&bldr, "    let raw%d = bitcast<u32>(v.%s) & %s;\n", ch, cname, mask)
            case .Unorm:
                max_value := key.bits == 8 ? "255.0" : "65535.0"
                if key.srgb && ch < 3 {
                    fmt.sbprintf(
                        &bldr,
                        "    let raw%d = u32(floor(clamp(srgb_comp_from_linear(v.%s), 0.0, 1.0) * %s + 0.5));\n",
                        ch,
                        cname,
                        max_value,
                    )
                } else {
                    fmt.sbprintf(
                        &bldr,
                        "    let raw%d = u32(floor(clamp(v.%s, 0.0, 1.0) * %s + 0.5));\n",
                        ch,
                        cname,
                        max_value,
                    )
                }
            case .Float:
                if key.bits == 32 {
                    fmt.sbprintf(&bldr, "    let raw%d = bitcast<u32>(v.%s);\n", ch, cname)
                } else {
                    fmt.sbprintf(
                        &bldr,
                        "    let raw%d = pack2x16float(vec2<f32>(v.%s, 0.0)) & 0xffffu;\n",
                        ch,
                        cname,
                    )
                }
            }
        }
        for bi in 0 ..< texel_size {
            ch: int
            byte_shift: int
            if key.bgra && key.bits == 8 && key.channels == 4 {
                switch bi {
                case 0:
                    ch = 2
                case 1:
                    ch = 1
                case 2:
                    ch = 0
                case 3:
                    ch = 3
                }
                byte_shift = 0
            } else {
                comp_bytes := int(key.bits) / 8
                ch = bi / comp_bytes
                byte_shift = (bi % comp_bytes) * 8
            }
            strings.write_string(&bldr, "    if (b == ")
            fmt.sbprintf(&bldr, "%du", bi)
            strings.write_string(&bldr, ") { return (raw")
            fmt.sbprintf(&bldr, "%d", ch)
            strings.write_string(&bldr, " >> ")
            fmt.sbprintf(&bldr, "%du", byte_shift)
            strings.write_string(&bldr, ") & 0xffu; }\n")
        }
        strings.write_string(&bldr, "    return 0u;\n}\n")
        strings.write_string(
            &bldr,
            `@compute @workgroup_size(8, 8, 1)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    let row_bytes = params.copy_size.x * TEXEL_SIZE;
    let words_per_row = (row_bytes + 3u) >> 2u;
    if (id.x >= words_per_row || id.y >= params.copy_size.y ||
        id.z >= params.copy_size.z) {
        return;
    }
    let word_addr = params.buf_layout.x +
        (id.z * params.buf_layout.z + id.y) * params.buf_layout.y +
        id.x * 4u;
    var out_word = 0u;
    var mask = 0u;
    for (var lane = 0u; lane < 4u; lane += 1u) {
        let byte_in_row = id.x * 4u + lane;
        if (byte_in_row < row_bytes) {
            let texel_x = byte_in_row / TEXEL_SIZE;
            let byte_in_texel = byte_in_row - texel_x * TEXEL_SIZE;
            let gx = params.tex_origin.x + texel_x;
            let gy = params.tex_origin.y + id.y;
            let gz = `,
        )
        if key.dimension == .D3 {
            strings.write_string(&bldr, "params.tex_origin.z + id.z")
        } else {
            strings.write_string(&bldr, "0u")
        }
        strings.write_string(
            &bldr,
            `;
            let b = texel_byte_at(gx, gy, gz, byte_in_texel);
            out_word |= b << (lane * 8u);
            mask |= 0xffu << (lane * 8u);
        }
    }
    if (mask != 0xffffffffu) {
        let original = dst_buf[word_addr >> 2u];
        out_word = (out_word & mask) | (original & ~mask);
    }
    dst_buf[word_addr >> 2u] = out_word;
}
`,
        )
    }
    return strings.to_string(bldr)
}
