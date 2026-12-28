#+build windows, linux
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import gl "lib/gl"

/*
Native platform helpers shared by the WGL and EGL backends.

Implements the platform-independent half of the native hooks declared in
`gl_internal.odin`: capability probing for desktop OpenGL and OpenGL ES
contexts, adapter identification strings and the KHR_debug message callback.
*/

/*
Looks up one extension name in a probed extension set.

Inputs:

- `extensions`: Extension set reported by the GL context.
- `gl_name`: Extension name with its desktop `GL_` prefix.

Returns:

- `true` when the extension is present under either the `GL_`-prefixed desktop
  spelling or the unprefixed ES spelling.
*/
@(private = "file")
gl_native_has_ext :: proc "contextless" (extensions: gl.ExtensionSet, gl_name: string) -> bool {
    if _, ok := extensions[gl_name]; ok {
        return true
    }
    if len(gl_name) > 3 && gl_name[:3] == "GL_" {
        if _, ok := extensions[gl_name[3:]]; ok {
            return true
        }
    }
    return false
}

/*
Queries an integer GL parameter with a positive fallback.

Inputs:

- `param`: GL enum to query.
- `fallback`: Value used when the query returns zero or a negative value.

Returns:

- The positive queried value, or `fallback`.
*/
@(private = "file")
gl_native_query_i32 :: proc "contextless" (param: u32, fallback: i32) -> u32 {
    value := gl.get_parameter_i32(param)
    if value <= 0 {
        return u32(fallback)
    }
    return u32(value)
}

/*
Queries an indexed integer context parameter with a fallback value.
*/
@(private = "file")
gl_native_query_indexed_i32 :: proc "contextless" (param: u32, index: u32, fallback: i32) -> u32 {
    value := gl.get_parameter_indexed_i32(param, index)
    if value <= 0 {
        return u32(fallback)
    }
    return u32(value)
}

/*
Probes the active native GL context into a capability record.

Returns:

- Limits, extension flags and feature booleans reported by the context.

Note:

- Desktop OpenGL 3.3+ and OpenGL ES 3.0+ contexts are distinguished through
  `caps.version.is_embedded`; capabilities that are core on desktop GL are
  reported directly and everything else is probed through `GL_`-prefixed
  extension names.
*/
gl_platform_probe_capabilities :: proc() -> GL_Capabilities {
    caps: GL_Capabilities
    // Capture the context version and extension set first.
    caps.version = gl.version()
    caps.extensions = gl.supported_extensions()
    exts := caps.extensions

    // Query the context limits with per-parameter fallback values.
    caps.max_texture_size = gl_native_query_i32(gl.MAX_TEXTURE_SIZE, 2048)
    caps.max_3d_texture_size = gl_native_query_i32(gl.MAX_3D_TEXTURE_SIZE, 256)
    caps.max_array_texture_layers = gl_native_query_i32(gl.MAX_ARRAY_TEXTURE_LAYERS, 256)
    caps.max_color_attachments = gl_native_query_i32(gl.MAX_COLOR_ATTACHMENTS, 4)
    caps.max_draw_buffers = gl_native_query_i32(gl.MAX_DRAW_BUFFERS, 4)
    caps.max_samples = gl_native_query_i32(gl.MAX_SAMPLES, 4)
    caps.max_vertex_attribs = gl_native_query_i32(gl.MAX_VERTEX_ATTRIBS, 16)
    caps.max_texture_image_units = gl_native_query_i32(gl.MAX_TEXTURE_IMAGE_UNITS, 16)
    caps.max_combined_texture_units = gl_native_query_i32(gl.MAX_COMBINED_TEXTURE_IMAGE_UNITS, 32)
    caps.max_uniform_buffer_bindings = gl_native_query_i32(gl.MAX_UNIFORM_BUFFER_BINDINGS, 24)
    caps.max_uniform_block_size = gl_native_query_i32(gl.MAX_UNIFORM_BLOCK_SIZE, 16384)
    caps.uniform_buffer_offset_alignment = gl_native_query_i32(
        gl.UNIFORM_BUFFER_OFFSET_ALIGNMENT,
        256,
    )
    caps.max_vertex_uniform_blocks = gl_native_query_i32(gl.MAX_VERTEX_UNIFORM_BLOCKS, 12)
    caps.max_fragment_uniform_blocks = gl_native_query_i32(gl.MAX_FRAGMENT_UNIFORM_BLOCKS, 12)

    // Compute and shader-storage limits exist only on GL 4.3+ / ES 3.1+.
    if gl_caps_supports_compute(&caps) {
        caps.max_shader_storage_buffer_bindings = gl_native_query_i32(
            gl.MAX_SHADER_STORAGE_BUFFER_BINDINGS,
            4,
        )
        caps.max_shader_storage_block_size = gl_native_query_i32(
            gl.MAX_SHADER_STORAGE_BLOCK_SIZE,
            16384,
        )
        caps.shader_storage_buffer_offset_alignment = gl_native_query_i32(
            gl.SHADER_STORAGE_BUFFER_OFFSET_ALIGNMENT,
            256,
        )
        caps.max_image_units = gl_native_query_i32(gl.MAX_IMAGE_UNITS, 4)
        caps.max_compute_workgroup_count_x = gl_native_query_indexed_i32(
            gl.MAX_COMPUTE_WORK_GROUP_COUNT,
            0,
            65535,
        )
        caps.max_compute_workgroup_count_y = gl_native_query_indexed_i32(
            gl.MAX_COMPUTE_WORK_GROUP_COUNT,
            1,
            65535,
        )
        caps.max_compute_workgroup_count_z = gl_native_query_indexed_i32(
            gl.MAX_COMPUTE_WORK_GROUP_COUNT,
            2,
            65535,
        )
        caps.max_compute_workgroup_size_x = gl_native_query_indexed_i32(
            gl.MAX_COMPUTE_WORK_GROUP_SIZE,
            0,
            256,
        )
        caps.max_compute_workgroup_size_y = gl_native_query_indexed_i32(
            gl.MAX_COMPUTE_WORK_GROUP_SIZE,
            1,
            256,
        )
        caps.max_compute_workgroup_size_z = gl_native_query_indexed_i32(
            gl.MAX_COMPUTE_WORK_GROUP_SIZE,
            2,
            64,
        )
        caps.max_compute_workgroup_invocations = gl_native_query_i32(
            gl.MAX_COMPUTE_WORK_GROUP_INVOCATIONS,
            256,
        )
        caps.max_compute_shared_memory_size = gl_native_query_i32(
            gl.MAX_COMPUTE_SHARED_MEMORY_SIZE,
            16352,
        )
    }

    caps.has_debug_renderer_info = false

    if caps.version.is_embedded {
        // OpenGL ES 3.0+ extension-backed capabilities.
        caps.has_float_color = gl_native_has_ext(exts, "GL_EXT_color_buffer_float")
        caps.has_half_float_color =
            gl_native_has_ext(exts, "GL_EXT_color_buffer_half_float") || caps.has_float_color
        caps.has_float_linear = gl_native_has_ext(exts, "GL_OES_texture_float_linear")
        caps.has_float_blend = gl_native_has_ext(exts, "GL_EXT_float_blend")
        caps.has_norm16 = gl_native_has_ext(exts, "GL_EXT_texture_norm16")
        caps.has_render_snorm = gl_native_has_ext(exts, "GL_EXT_render_snorm")
        caps.has_border_clamp = gl_native_has_ext(exts, "GL_EXT_texture_border_clamp")
        caps.has_anisotropic = gl_native_has_ext(exts, "GL_EXT_texture_filter_anisotropic")
        caps.has_s3tc = gl_native_has_ext(exts, "GL_EXT_texture_compression_s3tc")
        caps.has_s3tc_srgb =
            gl_native_has_ext(exts, "GL_EXT_texture_compression_s3tc_srgb") ||
            gl_native_has_ext(exts, "GL_NV_sRGB_formats")
        caps.has_rgtc = gl_native_has_ext(exts, "GL_EXT_texture_compression_rgtc")
        caps.has_bptc = gl_native_has_ext(exts, "GL_EXT_texture_compression_bptc")
        // ETC2 is mandatory in OpenGL ES 3.0.
        caps.has_etc = true
        caps.has_astc =
            gl_native_has_ext(exts, "GL_OES_texture_compression_astc") ||
            gl_native_has_ext(exts, "GL_KHR_texture_compression_astc_ldr")
        if caps.has_astc {
            caps.has_astc_ldr = gl.compressed_texture_astc_supports_ldr_profile()
            caps.has_astc_hdr = gl.compressed_texture_astc_supports_hdr_profile()
        }
        caps.has_bgra8888 = gl_native_has_ext(exts, "GL_EXT_texture_format_BGRA8888")
        caps.has_depth_clamp = gl_native_has_ext(exts, "GL_EXT_depth_clamp")
        caps.has_draw_buffers_indexed =
            gl_native_has_ext(exts, "GL_OES_draw_buffers_indexed") ||
            gl_version_at_least_es(caps.version, {3, 2})
        caps.has_clip_cull_distance = gl_native_has_ext(exts, "GL_EXT_clip_cull_distance")
        caps.has_blend_func_extended = gl_native_has_ext(exts, "GL_EXT_blend_func_extended")
        caps.has_timer_query = gl_native_has_ext(exts, "GL_EXT_disjoint_timer_query")
        if caps.has_timer_query {
            caps.timestamp_query_bits = gl.get_query(gl.TIMESTAMP, gl.QUERY_COUNTER_BITS)
        }
        caps.has_sample_variables =
            gl_native_has_ext(exts, "GL_OES_sample_variables") ||
            gl_version_at_least_es(caps.version, {3, 2})
        caps.has_shader_multisample_interpolation =
            gl_native_has_ext(exts, "GL_OES_shader_multisample_interpolation") ||
            gl_version_at_least_es(caps.version, {3, 2})
        caps.has_noperspective_interpolation = gl_native_has_ext(
            exts,
            "GL_NV_shader_noperspective_interpolation",
        )
        caps.has_multiview = gl_native_has_ext(exts, "GL_OVR_multiview2")
        if caps.has_multiview {
            // Multiview exposes its layer limit through MAX_VIEWS_OVR.
            views := gl.get_parameter_i32(0x9631)
            if views > 0 {
                caps.max_multiview_views = u32(views)
            }
        }
        caps.has_conservative_depth = gl_native_has_ext(exts, "GL_EXT_conservative_depth")
        caps.has_polygon_offset_clamp = gl_native_has_ext(exts, "GL_EXT_polygon_offset_clamp")
        caps.has_provoking_vertex = gl_native_has_ext(exts, "GL_EXT_provoking_vertex")
        caps.has_stencil_texturing = gl_native_has_ext(exts, "GL_EXT_stencil_texturing")
        caps.has_vertex_attrib_binding = gl.supports_vertex_attrib_binding()
        caps.has_cube_map_array =
            gl_version_at_least_es(caps.version, {3, 2}) ||
            (gl_version_at_least_es(caps.version, {3, 1}) &&
                gl_native_has_ext(exts, "GL_EXT_texture_cube_map_array"))
        caps.srgb_capable = true
    } else {
        // Desktop OpenGL 3.3+ core capabilities.
        caps.has_float_color = true
        caps.has_half_float_color = true
        caps.has_float_linear = true
        caps.has_float_blend = true
        caps.has_norm16 = true
        caps.has_render_snorm =
            gl_version_at_least(caps.version, {4, 4}) ||
            gl_native_has_ext(exts, "GL_ARB_render_snorm") ||
            gl_native_has_ext(exts, "GL_EXT_render_snorm")
        caps.has_border_clamp = true
        caps.has_anisotropic =
            gl_native_has_ext(exts, "GL_EXT_texture_filter_anisotropic") ||
            gl_native_has_ext(exts, "GL_ARB_texture_filter_anisotropic")
        caps.has_s3tc =
            gl_native_has_ext(exts, "GL_EXT_texture_compression_s3tc") ||
            gl_native_has_ext(exts, "GL_ARB_texture_compression_s3tc") ||
            (gl_native_has_ext(exts, "GL_EXT_texture_compression_dxt1") &&
                gl_native_has_ext(exts, "GL_ANGLE_texture_compression_dxt3") &&
                gl_native_has_ext(exts, "GL_ANGLE_texture_compression_dxt5"))
        // Desktop sRGB compressed formats come from `EXT_texture_sRGB` (core
        // since OpenGL 3.0) or `NV_sRGB_formats`; `EXT_texture_compression_srgb`
        // is the ES spelling.
        caps.has_s3tc_srgb =
            gl_native_has_ext(exts, "GL_EXT_texture_compression_s3tc_srgb") ||
            gl_native_has_ext(exts, "GL_NV_sRGB_formats") ||
            (caps.has_s3tc && gl_version_at_least(caps.version, {3, 0}))
        // RGTC is core since OpenGL 3.0.
        caps.has_rgtc =
            gl_version_at_least(caps.version, {3, 0}) ||
            gl_native_has_ext(exts, "GL_ARB_texture_compression_rgtc") ||
            gl_native_has_ext(exts, "GL_EXT_texture_compression_rgtc")
        // BPTC is core since OpenGL 4.2.
        caps.has_bptc =
            gl_version_at_least(caps.version, {4, 2}) ||
            gl_native_has_ext(exts, "GL_ARB_texture_compression_bptc") ||
            gl_native_has_ext(exts, "GL_EXT_texture_compression_bptc")
        // ETC2 is core since OpenGL 4.3 (`ARB_ES3_compatibility`) and in ES 3.0.
        caps.has_etc =
            gl_version_at_least(caps.version, {4, 3}, {3, 0}) ||
            gl_native_has_ext(exts, "GL_ARB_ES3_compatibility")
        caps.has_astc =
            gl_native_has_ext(exts, "GL_KHR_texture_compression_astc_ldr") ||
            gl_native_has_ext(exts, "GL_OES_texture_compression_astc")
        if caps.has_astc {
            caps.has_astc_ldr = gl.compressed_texture_astc_supports_ldr_profile()
            caps.has_astc_hdr = gl.compressed_texture_astc_supports_hdr_profile()
        }
        caps.has_bgra8888 = true
        // Depth clamp and provoking vertex are core since OpenGL 3.2.
        caps.has_depth_clamp = true
        caps.has_draw_buffers_indexed = true
        caps.has_clip_cull_distance =
            gl_version_at_least(caps.version, {4, 3}) ||
            gl_native_has_ext(exts, "GL_EXT_clip_cull_distance") ||
            gl_native_has_ext(exts, "GL_ARB_cull_distance")
        // Dual-source blending is core since OpenGL 3.3.
        caps.has_blend_func_extended = true
        // Query objects and timestamp queries are core since OpenGL 3.3.
        caps.has_timer_query = true
        if caps.has_timer_query {
            caps.timestamp_query_bits = gl.get_query(gl.TIMESTAMP, gl.QUERY_COUNTER_BITS)
        }
        caps.has_sample_variables =
            gl_version_at_least(caps.version, {4, 0}) ||
            gl_native_has_ext(exts, "GL_ARB_gpu_shader5")
        caps.has_shader_multisample_interpolation =
            gl_version_at_least(caps.version, {4, 0}) ||
            gl_native_has_ext(exts, "GL_ARB_gpu_shader5")
        // `noperspective` is core GLSL since 1.30.
        caps.has_noperspective_interpolation = true
        caps.has_multiview = gl_native_has_ext(exts, "GL_OVR_multiview2")
        if caps.has_multiview {
            views := gl.get_parameter_i32(0x9631)
            if views > 0 {
                caps.max_multiview_views = u32(views)
            }
        }
        caps.has_conservative_depth =
            gl_version_at_least(caps.version, {4, 2}) ||
            gl_native_has_ext(exts, "GL_ARB_conservative_depth") ||
            gl_native_has_ext(exts, "GL_EXT_conservative_depth")
        caps.has_polygon_offset_clamp =
            gl_version_at_least(caps.version, {4, 6}) ||
            gl_native_has_ext(exts, "GL_ARB_polygon_offset_clamp") ||
            gl_native_has_ext(exts, "GL_EXT_polygon_offset_clamp")
        // Provoking vertex is core since OpenGL 3.2.
        caps.has_provoking_vertex = true
        caps.has_stencil_texturing =
            gl_version_at_least(caps.version, {4, 3}) ||
            gl_native_has_ext(exts, "GL_ARB_stencil_texturing")
        caps.has_vertex_attrib_binding = gl.supports_vertex_attrib_binding()
        caps.has_cube_map_array =
            gl_version_at_least(caps.version, {4, 0}) ||
            gl_native_has_ext(exts, "GL_ARB_texture_cube_map_array")
        // sRGB conversions must be enabled explicitly on desktop GL.
        caps.srgb_capable =
            gl_version_at_least(caps.version, {3, 0}) ||
            gl_native_has_ext(exts, "GL_ARB_framebuffer_sRGB") ||
            gl_native_has_ext(exts, "GL_EXT_framebuffer_sRGB")
    }

    // Anisotropic filtering defaults to one sample when the extension is absent.
    caps.max_anisotropy = 1.0
    if caps.has_anisotropic {
        max_aniso := gl.get_parameter_i32(gl.MAX_TEXTURE_MAX_ANISOTROPY)
        if max_aniso > 1 {
            caps.max_anisotropy = f32(max_aniso)
        }
    }
    return caps
}

/*
Reads and clones the adapter identification strings from the native GL context.

Inputs:

- `allocator`: Allocator used for the cloned result strings.
- `loc`: Caller location.

Returns:

- `name`: Display name, currently copied from the renderer string.
- `vendor`: Vendor string.
- `renderer`: Renderer string.
- `version`: GL version string.

Note:

- Every returned string is allocated with `allocator` and owned by the caller.
*/
gl_platform_adapter_info_strings :: proc(
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    name: string,
    vendor: string,
    renderer: string,
    version: string,
) {
    _ = loc
    buf: [512]u8

    v_str := gl.get_parameter_string(gl.VENDOR, buf[:])
    vendor = strings.clone(v_str, allocator)
    r_str := gl.get_parameter_string(gl.RENDERER, buf[:])
    renderer = strings.clone(r_str, allocator)
    ver_str := gl.get_parameter_string(gl.VERSION, buf[:])
    version = strings.clone(ver_str, allocator)
    name = strings.clone(renderer, allocator)
    return
}

/*
Installs the GL debug message callback when the context supports KHR_debug.

Inputs:

- `user_param`: Pointer passed back to the callback (`^GL_Instance_Impl`).
- `loc`: Caller location.
*/
gl_platform_install_debug_callback :: proc(user_param: rawptr, loc := #caller_location) {
    _ = loc
    if !gl.supports_debug() {
        return
    }
    gl.enable(gl.DEBUG_OUTPUT)
    gl.enable(gl.DEBUG_OUTPUT_SYNCHRONOUS)
    // Driver notifications and performance advisories are not validation
    // errors; keep error and high-severity diagnostics only.
    gl.debug_message_control(
        gl.DONT_CARE,
        gl.DONT_CARE,
        gl.DEBUG_SEVERITY_NOTIFICATION,
        []u32{},
        false,
    )
    gl.debug_message_control(
        gl.DONT_CARE,
        gl.DEBUG_TYPE_PERFORMANCE,
        gl.DONT_CARE,
        []u32{},
        false,
    )
    gl.debug_message_callback(gl_native_debug_message_callback, user_param)
}

/*
Forwards a GL debug message to the package logger.

Inputs:

- `source`, `msg_type`, `id`, `severity`, `length`, `message`: GL debug
  message fields.
- `user_param`: `^GL_Instance_Impl` passed at install time.
*/
@(private = "file")
gl_native_debug_message_callback :: proc "c" (
    source: u32,
    msg_type: u32,
    id: u32,
    severity: u32,
    length: i32,
    message: cstring,
    user_param: rawptr,
) {
    _ = source
    _ = length
    // Notifications and driver performance advisories are filtered even when
    // a driver ignores the control calls; errors and high-severity messages
    // still reach the logger.
    if msg_type == gl.DEBUG_TYPE_PERFORMANCE || severity == gl.DEBUG_SEVERITY_NOTIFICATION {
        return
    }
    text := ""
    if message != nil {
        text = string(message)
    }
    impl := cast(^GL_Instance_Impl)user_param
    gl_native_log_debug_message(
        impl,
        msg_type == gl.DEBUG_TYPE_ERROR || severity == gl.DEBUG_SEVERITY_HIGH,
        id,
        msg_type,
        severity,
        text,
    )
}

/*
Logs a GL debug message using the instance's captured runtime context.

Note:

- `proc "system"` gives this helper a local context so it can be called from
  the C-convention GL debug callback.
*/
@(private = "file")
gl_native_log_debug_message :: proc "system" (
    impl: ^GL_Instance_Impl,
    is_error: bool,
    id: u32,
    msg_type: u32,
    severity: u32,
    text: string,
) {
    ctx: runtime.Context = runtime.default_context()
    if impl != nil {
        ctx = impl.runtime_context
    }
    context = ctx
    if is_error {
        log.errorf("GL debug [%d] (type %d, severity %d): %s", id, msg_type, severity, text)
    } else {
        log.debugf("GL debug [%d] (type %d, severity %d): %s", id, msg_type, severity, text)
    }
}
