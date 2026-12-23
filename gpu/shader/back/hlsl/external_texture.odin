package hlslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

EXTERNAL_TEXTURE_PARAMS_TYPE :: "oda_external_texture_params"

external_global_is_image :: proc(e: ^Emitter, gh: ir.Global_Handle) -> bool {
    if int(gh) >= len(e.m.globals) {
        return false
    }
    g := &e.m.globals[int(gh)]
    if g.address_space != .Handle {
        return false
    }
    image, is_image := ir.type_get(e.m, g.ty).inner.(ir.Image_Type)
    return is_image && image.class == .External
}

external_texture_plane_name :: proc(e: ^Emitter, gh: ir.Global_Handle, plane: int) -> string {
    name := e.global_names[gh]
    return fmt.aprintf("%s_plane%d", name, plane, allocator = context.temp_allocator)
}

external_texture_params_name :: proc(e: ^Emitter, gh: ir.Global_Handle) -> string {
    name := e.global_names[gh]
    return fmt.aprintf("%s_params", name, allocator = context.temp_allocator)
}

external_texture_arg_plane_name :: proc(base: string, plane: int) -> string {
    return fmt.aprintf("%s_plane%d", base, plane, allocator = context.temp_allocator)
}

external_texture_arg_params_name :: proc(base: string) -> string {
    return fmt.aprintf("%s_params", base, allocator = context.temp_allocator)
}

write_binding_target_suffix :: proc(sb: ^strings.Builder, class: u8, target: Binding_Target) {
    fmt.sbprintf(sb, " : register(%c%d", class, target.register)
    if target.space != 0 {
        fmt.sbprintf(sb, ", space%d", target.space)
    }
    strings.write_byte(sb, ')')
}

emit_external_texture_declarations :: proc(e: ^Emitter) {
    if len(e.external_textures) == 0 {
        return
    }
    strings.write_string(
        e.sb,
        `struct oda_external_texture_transfer_fn {
    float a;
    float b;
    float g;
    float k;
};

struct oda_external_texture_params {
    row_major float4x4 yuv_conversion_matrix;
    row_major float3x3 gamut_conversion_matrix;
    oda_external_texture_transfer_fn src_tf;
    oda_external_texture_transfer_fn dst_tf;
    float2 sample_transform_0;
    float2 sample_transform_1;
    float2 sample_transform_2;
    float2 load_transform_0;
    float2 load_transform_1;
    float2 load_transform_2;
    uint2 size;
    uint num_planes;
};

`,
    )
}

emit_external_texture_global :: proc(e: ^Emitter, gh: ir.Global_Handle) -> bool {
    idx, ok := e.external_by_global[gh]
    if !ok || idx < 0 || idx >= len(e.external_textures) {
        emit_error(
            e,
            e.m.globals[int(gh)].span,
            "internal error: missing external texture binding info",
        )
        return false
    }
    info := e.external_textures[idx]
    sb := e.sb
    for plane in 0 ..< 3 {
        fmt.sbprintf(sb, "Texture2D<float4> %s", external_texture_plane_name(e, gh, plane))
        write_binding_target_suffix(sb, 't', info.planes[plane])
        strings.write_string(sb, ";\n")
    }
    params_name := external_texture_params_name(e, gh)
    fmt.sbprintf(sb, "cbuffer oda_ext_%s_cb", params_name)
    write_binding_target_suffix(sb, 'b', info.params)
    strings.write_string(sb, " {\n")
    fmt.sbprintf(sb, "    %s %s;\n", EXTERNAL_TEXTURE_PARAMS_TYPE, params_name)
    strings.write_string(sb, "};\n")
    return true
}

write_external_texture_parts :: proc(e: ^Emitter, image_handle: ir.Expr_Handle) -> bool {
    if int(image_handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(image_handle)]
    sb := e.sb
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        if !external_global_is_image(e, kind.global) {
            emit_error(
                e,
                expr.span,
                "internal error: external texture operand is not an external image",
            )
            return false
        }
        if _, ok := e.external_by_global[kind.global]; !ok {
            emit_error(e, expr.span, "internal error: missing external texture binding info")
            return false
        }
        for plane in 0 ..< 3 {
            if plane > 0 {
                strings.write_string(sb, ", ")
            }
            strings.write_string(sb, external_texture_plane_name(e, kind.global, plane))
        }
        strings.write_string(sb, ", ")
        strings.write_string(sb, external_texture_params_name(e, kind.global))
        return true
    case ir.Expr_Function_Argument:
        image, is_image := ir.type_get(e.m, expr.ty).inner.(ir.Image_Type)
        if !is_image || image.class != .External {
            emit_error(
                e,
                expr.span,
                "internal error: external texture argument has non-external type",
            )
            return false
        }
        if int(kind.index) >= len(e.cur_arg_names) || len(e.cur_arg_names[int(kind.index)]) == 0 {
            emit_error(e, expr.span, "invalid external texture function argument")
            return false
        }
        base := e.cur_arg_names[int(kind.index)]
        for plane in 0 ..< 3 {
            if plane > 0 {
                strings.write_string(sb, ", ")
            }
            strings.write_string(sb, external_texture_arg_plane_name(base, plane))
        }
        strings.write_string(sb, ", ")
        strings.write_string(sb, external_texture_arg_params_name(base))
        return true
    case ir.Expr_Load:
        return write_external_texture_parts(e, kind.pointer)
    }
    emit_unsupported(
        e,
        expr.span,
        "HLSL external texture operands must be module-scope variables or function parameters",
    )
    return false
}

emit_external_texture_helpers :: proc(e: ^Emitter) {
    if len(e.external_textures) == 0 {
        return
    }
    sb := e.sb
    strings.write_string(
        sb,
        `float oda_external_src_tf_channel(float c, oda_external_texture_transfer_fn tf) {
    return (c < tf.k * tf.b) ? c / tf.k : pow((c + tf.a - 1.0) / tf.a, tf.g);
}

float3 oda_external_src_tf(float3 c, oda_external_texture_transfer_fn tf) {
    return float3(
        oda_external_src_tf_channel(c.x, tf),
        oda_external_src_tf_channel(c.y, tf),
        oda_external_src_tf_channel(c.z, tf)
    );
}

float oda_external_dst_tf_channel(float c, oda_external_texture_transfer_fn tf) {
    return (c < tf.b) ? tf.k * c : tf.a * pow(c, 1.0 / tf.g) - (tf.a - 1.0);
}

float3 oda_external_dst_tf(float3 c, oda_external_texture_transfer_fn tf) {
    return float3(
        oda_external_dst_tf_channel(c.x, tf),
        oda_external_dst_tf_channel(c.y, tf),
        oda_external_dst_tf_channel(c.z, tf)
    );
}

float4 oda_external_yuv_to_rgb(float y, float2 uv, oda_external_texture_params params) {
    float3 srcGammaRgb = mul(float4(y, uv, 1.0), params.yuv_conversion_matrix).rgb;
    float3 srcLinearRgb = oda_external_src_tf(srcGammaRgb, params.src_tf);
    float3 dstLinearRgb = mul(srcLinearRgb, params.gamut_conversion_matrix);
    float3 dstGammaRgb = oda_external_dst_tf(dstLinearRgb, params.dst_tf);
    return float4(dstGammaRgb, 1.0);
}

uint2 oda_external_texture_dimensions(Texture2D<float4> plane0, Texture2D<float4> plane1, Texture2D<float4> plane2, oda_external_texture_params params) {
    if (params.size.x != 0u || params.size.y != 0u) { return params.size; }
    uint2 result;
    plane0.GetDimensions(result.x, result.y);
    return result;
}

float4 oda_external_texture_load(Texture2D<float4> plane0, Texture2D<float4> plane1, Texture2D<float4> plane2, oda_external_texture_params params, uint2 coords) {
    uint2 plane0_size;
    plane0.GetDimensions(plane0_size.x, plane0_size.y);
    uint2 cropped_size = (params.size.x != 0u || params.size.y != 0u) ? params.size : plane0_size;
    coords = min(coords, cropped_size - uint2(1u, 1u));
    float3x2 load_transform = float3x2(params.load_transform_0, params.load_transform_1, params.load_transform_2);
    uint2 plane0_coords = uint2(round(mul(float3(coords, 1.0), load_transform)));
    if (params.num_planes == 1u) {
        return plane0.Load(uint3(plane0_coords, 0u));
    }
    uint2 plane1_size;
    plane1.GetDimensions(plane1_size.x, plane1_size.y);
    uint2 plane1_coords = uint2(floor(float2(plane0_coords) * float2(plane1_size) / float2(plane0_size)));
    float y = plane0.Load(uint3(plane0_coords, 0u)).x;
    float2 uv;
    if (params.num_planes == 2u) {
        uv = plane1.Load(uint3(plane1_coords, 0u)).xy;
    } else {
        uint2 plane2_size;
        plane2.GetDimensions(plane2_size.x, plane2_size.y);
        uint2 plane2_coords = uint2(floor(float2(plane0_coords) * float2(plane2_size) / float2(plane0_size)));
        uv = float2(plane1.Load(uint3(plane1_coords, 0u)).x, plane2.Load(uint3(plane2_coords, 0u)).x);
    }
    return oda_external_yuv_to_rgb(y, uv, params);
}

float4 oda_external_texture_sample(Texture2D<float4> plane0, Texture2D<float4> plane1, Texture2D<float4> plane2, oda_external_texture_params params, SamplerState samp, float2 coords) {
    float2 plane0_size;
    plane0.GetDimensions(plane0_size.x, plane0_size.y);
    float3x2 sample_transform = float3x2(params.sample_transform_0, params.sample_transform_1, params.sample_transform_2);
    coords = mul(float3(coords, 1.0), sample_transform);
    float2 bounds_min = mul(float3(0.0, 0.0, 1.0), sample_transform);
    float2 bounds_max = mul(float3(1.0, 1.0, 1.0), sample_transform);
    float4 bounds = float4(min(bounds_min, bounds_max), max(bounds_min, bounds_max));
    float2 plane0_half_texel = float2(0.5, 0.5) / plane0_size;
    float2 plane0_coords = clamp(coords, bounds.xy + plane0_half_texel, bounds.zw - plane0_half_texel);
    if (params.num_planes == 1u) {
        return plane0.SampleLevel(samp, plane0_coords, 0.0);
    }
    float2 plane1_size;
    plane1.GetDimensions(plane1_size.x, plane1_size.y);
    float2 plane1_half_texel = float2(0.5, 0.5) / plane1_size;
    float2 plane1_coords = clamp(coords, bounds.xy + plane1_half_texel, bounds.zw - plane1_half_texel);
    float y = plane0.SampleLevel(samp, plane0_coords, 0.0).x;
    float2 uv;
    if (params.num_planes == 2u) {
        uv = plane1.SampleLevel(samp, plane1_coords, 0.0).xy;
    } else {
        float2 plane2_size;
        plane2.GetDimensions(plane2_size.x, plane2_size.y);
        float2 plane2_half_texel = float2(0.5, 0.5) / plane2_size;
        float2 plane2_coords = clamp(coords, bounds.xy + plane2_half_texel, bounds.zw - plane2_half_texel);
        uv = float2(plane1.SampleLevel(samp, plane1_coords, 0.0).x, plane2.SampleLevel(samp, plane2_coords, 0.0).x);
    }
    return oda_external_yuv_to_rgb(y, uv, params);
}

`,
    )
}
