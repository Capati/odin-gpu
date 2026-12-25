#+build js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"
import gl "lib/gl"

gles_web_init_context :: proc(selector: string, attributes: gl.WebGLContextAttributes) -> bool {
    if !gl.try_init_context(selector, attributes) {
        return false
    }
    if gl.is_context_lost() {
        gl.deinit_context()
        return false
    }
    return true
}

gles_web_deinit_context :: proc() {
    gl.deinit_context()
}

gles_web_resize_canvas :: proc(width, height: u32) -> bool {
    return gl.resize_current_canvas(width, height)
}

gles_web_is_context_lost :: proc() -> bool {
    return gl.is_context_lost()
}

@(private = "file")
gles_web_has_ext :: proc(extensions: gl.ExtensionSet, name: string) -> bool {
    _, ok := extensions[name]
    return ok
}

@(private = "file")
gles_web_query_i32 :: proc(param: u32, fallback: i32) -> u32 {
    value := gl.get_parameter_i32(param)
    if value <= 0 {
        return u32(fallback)
    }
    return u32(value)
}

gles_web_probe_capabilities :: proc() -> Gles_Capabilities {
    caps: Gles_Capabilities
    caps.version = gl.version()
    caps.extensions = gl.supported_extensions()

    caps.max_texture_size = gles_web_query_i32(gl.MAX_TEXTURE_SIZE, 2048)
    caps.max_3d_texture_size = gles_web_query_i32(gl.MAX_3D_TEXTURE_SIZE, 256)
    caps.max_array_texture_layers = gles_web_query_i32(gl.MAX_ARRAY_TEXTURE_LAYERS, 256)
    caps.max_color_attachments = gles_web_query_i32(gl.MAX_COLOR_ATTACHMENTS, 4)
    caps.max_draw_buffers = gles_web_query_i32(gl.MAX_DRAW_BUFFERS, 4)
    caps.max_samples = gles_web_query_i32(gl.MAX_SAMPLES, 4)
    caps.max_vertex_attribs = gles_web_query_i32(gl.MAX_VERTEX_ATTRIBS, 16)
    caps.max_texture_image_units = gles_web_query_i32(gl.MAX_TEXTURE_IMAGE_UNITS, 16)
    caps.max_combined_texture_units = gles_web_query_i32(gl.MAX_COMBINED_TEXTURE_IMAGE_UNITS, 32)
    caps.max_uniform_buffer_bindings = gles_web_query_i32(gl.MAX_UNIFORM_BUFFER_BINDINGS, 24)
    caps.max_uniform_block_size = gles_web_query_i32(gl.MAX_UNIFORM_BLOCK_SIZE, 16384)
    caps.uniform_buffer_offset_alignment = gles_web_query_i32(
        gl.UNIFORM_BUFFER_OFFSET_ALIGNMENT,
        256,
    )
    caps.max_vertex_uniform_blocks = gles_web_query_i32(gl.MAX_VERTEX_UNIFORM_BLOCKS, 12)
    caps.max_fragment_uniform_blocks = gles_web_query_i32(gl.MAX_FRAGMENT_UNIFORM_BLOCKS, 12)

    exts := caps.extensions
    caps.has_debug_renderer_info = gles_web_has_ext(exts, "WEBGL_debug_renderer_info")
    caps.has_float_color =
        gles_web_has_ext(exts, "EXT_color_buffer_float") ||
        gles_web_has_ext(exts, "GL_EXT_color_buffer_float")
    caps.has_half_float_color =
        gles_web_has_ext(exts, "EXT_color_buffer_half_float") ||
        gles_web_has_ext(exts, "GL_EXT_color_buffer_half_float") ||
        caps.has_float_color
    caps.has_float_linear =
        gles_web_has_ext(exts, "OES_texture_float_linear") ||
        gles_web_has_ext(exts, "GL_OES_texture_float_linear")
    caps.has_float_blend =
        gles_web_has_ext(exts, "EXT_float_blend") || gles_web_has_ext(exts, "GL_EXT_float_blend")
    caps.has_norm16 =
        gles_web_has_ext(exts, "EXT_texture_norm16") ||
        gles_web_has_ext(exts, "GL_EXT_texture_norm16")
    caps.has_render_snorm =
        gles_web_has_ext(exts, "EXT_render_snorm") || gles_web_has_ext(exts, "GL_EXT_render_snorm")
    caps.has_border_clamp =
        gles_web_has_ext(exts, "EXT_texture_border_clamp") ||
        gles_web_has_ext(exts, "GL_EXT_texture_border_clamp")
    caps.has_anisotropic =
        gles_web_has_ext(exts, "EXT_texture_filter_anisotropic") ||
        gles_web_has_ext(exts, "GL_EXT_texture_filter_anisotropic")
    caps.has_s3tc = gles_web_has_ext(exts, "WEBGL_compressed_texture_s3tc")
    caps.has_s3tc_srgb = gles_web_has_ext(exts, "WEBGL_compressed_texture_s3tc_srgb")
    caps.has_rgtc =
        gles_web_has_ext(exts, "EXT_texture_compression_rgtc") ||
        gles_web_has_ext(exts, "GL_EXT_texture_compression_rgtc")
    caps.has_bptc =
        gles_web_has_ext(exts, "EXT_texture_compression_bptc") ||
        gles_web_has_ext(exts, "GL_EXT_texture_compression_bptc")
    caps.has_etc = gles_web_has_ext(exts, "WEBGL_compressed_texture_etc")
    caps.has_astc = gles_web_has_ext(exts, "WEBGL_compressed_texture_astc")
    if caps.has_astc {
        caps.has_astc_ldr = gl.compressed_texture_astc_supports_ldr_profile()
        caps.has_astc_hdr = gl.compressed_texture_astc_supports_hdr_profile()
    }
    caps.has_bgra8888 =
        gles_web_has_ext(exts, "EXT_texture_format_BGRA8888") ||
        gles_web_has_ext(exts, "GL_EXT_texture_format_BGRA8888")
    caps.has_depth_clamp =
        gles_web_has_ext(exts, "EXT_depth_clamp") || gles_web_has_ext(exts, "GL_EXT_depth_clamp")
    caps.has_draw_buffers_indexed =
        gles_web_has_ext(exts, "OES_draw_buffers_indexed") ||
        gles_web_has_ext(exts, "GL_OES_draw_buffers_indexed")
    caps.has_clip_cull_distance =
        gles_web_has_ext(exts, "WEBGL_clip_cull_distance") ||
        gles_web_has_ext(exts, "EXT_clip_cull_distance") ||
        gles_web_has_ext(exts, "GL_EXT_clip_cull_distance")
    caps.has_blend_func_extended =
        gles_web_has_ext(exts, "WEBGL_blend_func_extended") ||
        gles_web_has_ext(exts, "EXT_blend_func_extended") ||
        gles_web_has_ext(exts, "GL_EXT_blend_func_extended")
    caps.has_timer_query =
        gles_web_has_ext(exts, "EXT_disjoint_timer_query_webgl2") ||
        gles_web_has_ext(exts, "EXT_disjoint_timer_query")
    if caps.has_timer_query {
        // Chrome historically reports 0 bits and returns 0 for TIMESTAMP_EXT
        // queries; only expose timestamp features when the browser provides a
        // real counter. WebGL does not expose timestamp queries.
        caps.timestamp_query_bits = gl.get_query(gl.TIMESTAMP, gl.QUERY_COUNTER_BITS)
    }
    caps.has_sample_variables =
        gles_web_has_ext(exts, "OES_sample_variables") ||
        gles_web_has_ext(exts, "GL_OES_sample_variables")
    caps.has_shader_multisample_interpolation =
        gles_web_has_ext(exts, "OES_shader_multisample_interpolation") ||
        gles_web_has_ext(exts, "GL_OES_shader_multisample_interpolation")
    caps.has_noperspective_interpolation =
        gles_web_has_ext(exts, "NV_shader_noperspective_interpolation") ||
        gles_web_has_ext(exts, "GL_NV_shader_noperspective_interpolation")
    caps.has_multiview =
        gles_web_has_ext(exts, "OVR_multiview2") || gles_web_has_ext(exts, "GL_OVR_multiview2")
    if caps.has_multiview {
        views := gl.get_parameter_i32(
            0x9631,
            /* MAX_VIEWS_OVR */
        )
        if views > 0 {
            caps.max_multiview_views = u32(views)
        }
    }
    caps.has_conservative_depth =
        gles_web_has_ext(exts, "EXT_conservative_depth") ||
        gles_web_has_ext(exts, "GL_EXT_conservative_depth")
    caps.has_polygon_offset_clamp =
        gles_web_has_ext(exts, "EXT_polygon_offset_clamp") ||
        gles_web_has_ext(exts, "GL_EXT_polygon_offset_clamp")
    caps.has_provoking_vertex = gles_web_has_ext(exts, "WEBGL_provoking_vertex")
    caps.has_stencil_texturing = gles_web_has_ext(exts, "WEBGL_stencil_texturing")

    caps.max_anisotropy = 1.0
    if caps.has_anisotropic {
        max_aniso := gl.get_parameter_i32(gl.MAX_TEXTURE_MAX_ANISOTROPY)
        if max_aniso > 1 {
            caps.max_anisotropy = f32(max_aniso)
        }
    }
    return caps
}

gles_web_adapter_info_strings :: proc(
    allocator := context.allocator,
    loc := #caller_location,
) -> (
    name: string,
    vendor: string,
    renderer: string,
    version: string,
) {
    _ = loc
    buf: [512]u8
    exts := gl.supported_extensions()

    vendor_const: u32 = u32(gl.VENDOR)
    renderer_const: u32 = u32(gl.RENDERER)
    if _, ok := exts["WEBGL_debug_renderer_info"]; ok {
        vendor_const = 0x9245 // UNMASKED_VENDOR_WEBGL
        renderer_const = 0x9246 // UNMASKED_RENDERER_WEBGL
    }

    v_str := gl.get_parameter_string(vendor_const, buf[:])
    vendor = strings.clone(v_str, allocator)
    r_str := gl.get_parameter_string(renderer_const, buf[:])
    renderer = strings.clone(r_str, allocator)
    ver_str := gl.get_parameter_string(gl.VERSION, buf[:])
    version = strings.clone(ver_str, allocator)
    name = strings.clone(renderer, allocator)
    return
}
