#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import gl "lib/gl"

/*
WebGL2 platform layer for the GL backend.

Implements the platform hooks used by the shared GL backend files on the
browser target: creating and tearing down the WebGL2 context for an HTML
canvas, probing limits and extensions into `GL_Capabilities`, cloning adapter
info strings and resizing the canvas for surface configuration.
*/

/*
Platform context state for a WebGL2 instance.
*/
GL_Context :: struct {
    // Allocator owning the cloned canvas id.
    allocator: runtime.Allocator,
    // Trimmed canvas element id owning the WebGL2 context.
    canvas_id: string,
}

/*
Platform surface state for a WebGL2 surface.

WebGL surfaces do not carry native window state; the instance owns the canvas.
*/
GL_Platform_Surface :: struct {}

/*
Creates a WebGL2 context for the canvas identified by `descriptor.display`.

Inputs:

- `allocator`: Allocator owning the cloned canvas id.
- `descriptor`: Instance descriptor whose `display` must be an
  `HTML_Canvas_Handle` with a non-empty selector.
- `loc`: Caller location.

Returns:

- The created context state and `true`, or the zero value and `false` on
  failure.
*/
gl_platform_init_context :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor,
    loc := #caller_location,
) -> (
    ctx: GL_Context,
    ok: bool,
) {
    // Require an HTML canvas selector source for the WebGL2 context.
    display, display_ok := descriptor.display.(HTML_Canvas_Handle)
    if !display_ok || display.selector == "" {
        log.errorf(
            "GL: Instance_Descriptor.display must be an HTML_Canvas_Handle " +
            "with a non-empty selector",
            location = loc,
        )
        return
    }
    selector := strings.trim_space(display.selector)
    if selector == "" {
        log.errorf("GL: HTML canvas selector is empty", location = loc)
        return
    }
    // Request an opaque WebGL2 context without depth or antialiasing; the
    // backend owns its render targets explicitly and surfaces report only
    // opaque alpha mode, so cleared alpha must not reveal the page behind.
    DEFAULT_ATTRIBUTES :: gl.WebGLContextAttributes{
        .disableAlpha,
        .disableAntialias,
        .disableDepth,
    }
    if !gl.try_init_context(selector, DEFAULT_ATTRIBUTES) {
        log.errorf(
            "GL: failed to create a WebGL2 context for canvas selector %q " +
            "(canvas missing or not a <canvas>, WebGL2 unavailable, or context already in use)",
            selector,
            location = loc,
        )
        return
    }
    // A freshly created context can already be lost; clean it up in that case.
    if gl.is_context_lost() {
        gl.deinit_context()
        return
    }
    ctx = GL_Context {
        allocator = allocator,
        canvas_id = strings.clone(selector, allocator),
    }
    ok = true
    return
}

/*
Tears down a WebGL2 context created by `gl_platform_init_context`.

Inputs:

- `ctx`: Context state to release.
- `loc`: Caller location.

Note:

- Safe to call after `gl_platform_init_context` returned `false`.
*/
gl_platform_destroy_context :: proc(ctx: ^GL_Context, loc := #caller_location) {
    _ = loc
    if ctx.canvas_id != "" {
        delete(ctx.canvas_id, ctx.allocator)
        ctx.canvas_id = ""
    }
    gl.deinit_context()
}

/*
Locks and makes current the WebGL2 context.

Note:

- The browser target is single-threaded and the context is always current, so
  the guard is a no-op.
*/
@(deferred_out = gl_platform_context_unlock)
gl_platform_context_guard :: proc "contextless" (
    ctx: ^GL_Context,
    loc := #caller_location,
) -> ^GL_Context {
    _ = loc
    return ctx
}

/*
Locks and makes current the WebGL2 context for surface presentation.

Note:

- Same no-op as `gl_platform_context_guard` on the browser target.
*/
@(deferred_out = gl_platform_context_unlock)
gl_platform_context_guard_with_surface :: proc "contextless" (
    ctx: ^GL_Context,
    surface: ^GL_Platform_Surface,
    loc := #caller_location,
) -> ^GL_Context {
    _ = surface
    _ = loc
    return ctx
}

/*
Releases a guard taken with `gl_platform_context_guard` or
`gl_platform_context_guard_with_surface`.
*/
gl_platform_context_unlock :: proc "contextless" (ctx: ^GL_Context) {
    _ = ctx
}

/*
Reports whether the current WebGL2 context has been lost.

Returns:

- `true` when the context is lost and must be recreated.
*/
gl_platform_context_lost :: proc "contextless" () -> bool {
    return gl.is_context_lost()
}

/*
Installs the GL debug message callback.

Note:

- No-op on WebGL2; the bridge has no KHR_debug equivalent.
*/
gl_platform_install_debug_callback :: proc(user_param: rawptr, loc := #caller_location) {
    _ = user_param
    _ = loc
}

/*
Looks up one extension name in a probed extension set.

Inputs:

- `extensions`: Extension set reported by the WebGL context.
- `name`: Extension name to test.

Returns:

- `true` when the extension is present.
*/
@(private = "file")
gl_web_has_ext :: proc(extensions: gl.ExtensionSet, name: string) -> bool {
    _, ok := extensions[name]
    return ok
}

/*
Queries an integer GL parameter with a positive fallback.

Inputs:

- `param`: GL enum to query.
- `fallback`: Value used when the query fails or returns zero/negative.

Returns:

- The positive queried value, or `fallback`.
*/
@(private = "file")
gl_web_query_i32 :: proc(param: u32, fallback: i32) -> u32 {
    value := gl.get_parameter_i32(param)
    // Browsers may return zero or a negative sentinel for unsupported parameters.
    if value <= 0 {
        return u32(fallback)
    }
    return u32(value)
}

/*
Probes the active WebGL2 context into a capability record.

Returns:

- Limits, extension flags and feature booleans reported by the context.

Note:

- Numeric limits fall back to conservative WebGL2 minimums when the browser
  reports zero or a negative value.
- Extension support is tested under both WebGL and desktop GL prefix names.
*/
gl_platform_probe_capabilities :: proc() -> GL_Capabilities {
    caps: GL_Capabilities
    // Capture the context version and extension set first.
    caps.version = gl.version()
    caps.extensions = gl.supported_extensions()

    // Query the context limits with per-parameter fallback values.
    caps.max_texture_size = gl_web_query_i32(gl.MAX_TEXTURE_SIZE, 2048)
    caps.max_3d_texture_size = gl_web_query_i32(gl.MAX_3D_TEXTURE_SIZE, 256)
    caps.max_array_texture_layers = gl_web_query_i32(gl.MAX_ARRAY_TEXTURE_LAYERS, 256)
    caps.max_color_attachments = gl_web_query_i32(gl.MAX_COLOR_ATTACHMENTS, 4)
    caps.max_draw_buffers = gl_web_query_i32(gl.MAX_DRAW_BUFFERS, 4)
    caps.max_samples = gl_web_query_i32(gl.MAX_SAMPLES, 4)
    caps.max_vertex_attribs = gl_web_query_i32(gl.MAX_VERTEX_ATTRIBS, 16)
    caps.max_texture_image_units = gl_web_query_i32(gl.MAX_TEXTURE_IMAGE_UNITS, 16)
    caps.max_combined_texture_units = gl_web_query_i32(gl.MAX_COMBINED_TEXTURE_IMAGE_UNITS, 32)
    caps.max_uniform_buffer_bindings = gl_web_query_i32(gl.MAX_UNIFORM_BUFFER_BINDINGS, 24)
    caps.max_uniform_block_size = gl_web_query_i32(gl.MAX_UNIFORM_BLOCK_SIZE, 16384)
    caps.uniform_buffer_offset_alignment = gl_web_query_i32(
        gl.UNIFORM_BUFFER_OFFSET_ALIGNMENT,
        256,
    )
    caps.max_vertex_uniform_blocks = gl_web_query_i32(gl.MAX_VERTEX_UNIFORM_BLOCKS, 12)
    caps.max_fragment_uniform_blocks = gl_web_query_i32(gl.MAX_FRAGMENT_UNIFORM_BLOCKS, 12)

    // Probe extension-backed capabilities under both WebGL and desktop GL names.
    exts := caps.extensions
    caps.has_debug_renderer_info = gl_web_has_ext(exts, "WEBGL_debug_renderer_info")
    caps.has_float_color =
        gl_web_has_ext(exts, "EXT_color_buffer_float") ||
        gl_web_has_ext(exts, "GL_EXT_color_buffer_float")
    caps.has_half_float_color =
        gl_web_has_ext(exts, "EXT_color_buffer_half_float") ||
        gl_web_has_ext(exts, "GL_EXT_color_buffer_half_float") ||
        caps.has_float_color
    caps.has_float_linear =
        gl_web_has_ext(exts, "OES_texture_float_linear") ||
        gl_web_has_ext(exts, "GL_OES_texture_float_linear")
    caps.has_float_blend =
        gl_web_has_ext(exts, "EXT_float_blend") || gl_web_has_ext(exts, "GL_EXT_float_blend")
    caps.has_norm16 =
        gl_web_has_ext(exts, "EXT_texture_norm16") ||
        gl_web_has_ext(exts, "GL_EXT_texture_norm16")
    caps.has_render_snorm =
        gl_web_has_ext(exts, "EXT_render_snorm") || gl_web_has_ext(exts, "GL_EXT_render_snorm")
    caps.has_border_clamp =
        gl_web_has_ext(exts, "EXT_texture_border_clamp") ||
        gl_web_has_ext(exts, "GL_EXT_texture_border_clamp")
    caps.has_anisotropic =
        gl_web_has_ext(exts, "EXT_texture_filter_anisotropic") ||
        gl_web_has_ext(exts, "GL_EXT_texture_filter_anisotropic")
    caps.has_s3tc = gl_web_has_ext(exts, "WEBGL_compressed_texture_s3tc")
    caps.has_s3tc_srgb = gl_web_has_ext(exts, "WEBGL_compressed_texture_s3tc_srgb")
    caps.has_rgtc =
        gl_web_has_ext(exts, "EXT_texture_compression_rgtc") ||
        gl_web_has_ext(exts, "GL_EXT_texture_compression_rgtc")
    caps.has_bptc =
        gl_web_has_ext(exts, "EXT_texture_compression_bptc") ||
        gl_web_has_ext(exts, "GL_EXT_texture_compression_bptc")
    caps.has_etc = gl_web_has_ext(exts, "WEBGL_compressed_texture_etc")
    caps.has_astc = gl_web_has_ext(exts, "WEBGL_compressed_texture_astc")
    // ASTC profiles can only be queried after the extension is present.
    if caps.has_astc {
        caps.has_astc_ldr = gl.compressed_texture_astc_supports_ldr_profile()
        caps.has_astc_hdr = gl.compressed_texture_astc_supports_hdr_profile()
    }
    caps.has_bgra8888 =
        gl_web_has_ext(exts, "EXT_texture_format_BGRA8888") ||
        gl_web_has_ext(exts, "GL_EXT_texture_format_BGRA8888")
    caps.has_depth_clamp =
        gl_web_has_ext(exts, "EXT_depth_clamp") || gl_web_has_ext(exts, "GL_EXT_depth_clamp")
    caps.has_draw_buffers_indexed =
        gl_web_has_ext(exts, "OES_draw_buffers_indexed") ||
        gl_web_has_ext(exts, "GL_OES_draw_buffers_indexed")
    caps.has_clip_cull_distance =
        gl_web_has_ext(exts, "WEBGL_clip_cull_distance") ||
        gl_web_has_ext(exts, "EXT_clip_cull_distance") ||
        gl_web_has_ext(exts, "GL_EXT_clip_cull_distance")
    caps.has_blend_func_extended =
        gl_web_has_ext(exts, "WEBGL_blend_func_extended") ||
        gl_web_has_ext(exts, "EXT_blend_func_extended") ||
        gl_web_has_ext(exts, "GL_EXT_blend_func_extended")
    caps.has_timer_query =
        gl_web_has_ext(exts, "EXT_disjoint_timer_query_webgl2") ||
        gl_web_has_ext(exts, "EXT_disjoint_timer_query")
    // Query timestamp counter width only when the timer extension exists.
    if caps.has_timer_query {
        // Chrome historically reports 0 bits and returns 0 for TIMESTAMP_EXT
        // queries; only expose timestamp features when the browser provides a
        // real counter. WebGL does not expose timestamp queries.
        caps.timestamp_query_bits = gl.get_query(gl.TIMESTAMP, gl.QUERY_COUNTER_BITS)
    }
    caps.has_sample_variables =
        gl_web_has_ext(exts, "OES_sample_variables") ||
        gl_web_has_ext(exts, "GL_OES_sample_variables")
    caps.has_shader_multisample_interpolation =
        gl_web_has_ext(exts, "OES_shader_multisample_interpolation") ||
        gl_web_has_ext(exts, "GL_OES_shader_multisample_interpolation")
    caps.has_noperspective_interpolation =
        gl_web_has_ext(exts, "NV_shader_noperspective_interpolation") ||
        gl_web_has_ext(exts, "GL_NV_shader_noperspective_interpolation")
    caps.has_multiview =
        gl_web_has_ext(exts, "OVR_multiview2") || gl_web_has_ext(exts, "GL_OVR_multiview2")
    // Multiview exposes its layer limit through MAX_VIEWS_OVR.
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
        gl_web_has_ext(exts, "EXT_conservative_depth") ||
        gl_web_has_ext(exts, "GL_EXT_conservative_depth")
    caps.has_polygon_offset_clamp =
        gl_web_has_ext(exts, "EXT_polygon_offset_clamp") ||
        gl_web_has_ext(exts, "GL_EXT_polygon_offset_clamp")
    caps.has_provoking_vertex = gl_web_has_ext(exts, "WEBGL_provoking_vertex")
    caps.has_stencil_texturing = gl_web_has_ext(exts, "WEBGL_stencil_texturing")
    caps.has_vertex_attrib_binding = false
    // WebGL2 targets GLSL ES 3.00, which cannot declare cube-array samplers
    // even when the browser exposes `EXT_texture_cube_map_array`.
    caps.has_cube_map_array = false
    caps.srgb_capable = true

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
Reads and clones the adapter identification strings from the WebGL context.

Inputs:

- `allocator`: Allocator used for the cloned result strings.
- `loc`: Caller location.

Returns:

- `name`: Display name, currently copied from the renderer string.
- `vendor`: Vendor string, unmasked when debug renderer info is available.
- `renderer`: Renderer string, unmasked when debug renderer info is available.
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
    exts := gl.supported_extensions()

    // Prefer unmasked vendor/renderer constants when the debug info extension exists.
    vendor_const: u32 = u32(gl.VENDOR)
    renderer_const: u32 = u32(gl.RENDERER)
    if _, ok := exts["WEBGL_debug_renderer_info"]; ok {
        vendor_const = 0x9245 // UNMASKED_VENDOR_WEBGL
        renderer_const = 0x9246 // UNMASKED_RENDERER_WEBGL
    }

    // Clone each queried string because the bridge buffer is reused per call.
    v_str := gl.get_parameter_string(vendor_const, buf[:])
    vendor = strings.clone(v_str, allocator)
    r_str := gl.get_parameter_string(renderer_const, buf[:])
    renderer = strings.clone(r_str, allocator)
    ver_str := gl.get_parameter_string(gl.VERSION, buf[:])
    version = strings.clone(ver_str, allocator)
    name = strings.clone(renderer, allocator)
    return
}

/*
Validates a WebGL surface source against the instance canvas.

Inputs:

- `inst_impl`: Owning GL instance payload.
- `surf_impl`: GL surface payload receiving platform state (unused on web).
- `descriptor`: Surface descriptor whose source must be
  `Surface_Source_Canvas_HTML_Selector`.
- `loc`: Caller location.

Returns:

- `true` when the surface source matches the instance canvas.
*/
gl_platform_surface_init :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> bool {
    _ = surf_impl
    source, source_ok := descriptor.source.(Surface_Source_Canvas_HTML_Selector)
    if !source_ok {
        log.errorf(
            "GL: WebGL surface source must be Surface_Source_Canvas_HTML_Selector",
            location = loc,
        )
        return false
    }
    // An empty source selector inherits the instance canvas selector.
    if source.selector != "" &&
       !gl_selectors_match(source.selector, inst_impl.gl_context.canvas_id) {
        log.errorf(
            "GL: surface selector %q does not match the instance canvas selector %q",
            source.selector,
            inst_impl.gl_context.canvas_id,
            location = loc,
        )
        return false
    }
    return true
}

/*
Resizes the canvas backing store for a configured WebGL surface.

Inputs:

- `inst_impl`: Owning GL instance payload (unused).
- `surf_impl`: Surface payload (unused).
- `config`: Requested surface configuration.
- `loc`: Caller location.

Returns:

- `true` when the canvas resize succeeded.
*/
gl_platform_surface_configure :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    config: Surface_Configuration,
    loc := #caller_location,
) -> bool {
    _ = inst_impl
    _ = surf_impl
    _ = loc
    return gl.resize_current_canvas(config.width, config.height)
}

/*
Releases the platform resources of a WebGL surface configuration.

Note:

- No-op on WebGL; the canvas itself stays owned by the page.
*/
gl_platform_surface_unconfigure :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) {
    _ = inst_impl
    _ = surf_impl
    _ = loc
}

/*
Presents the frame to the WebGL canvas.

Returns:

- `.Success`; the browser presents the default framebuffer after the blit.
*/
gl_platform_surface_present :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) -> Status {
    _ = inst_impl
    _ = surf_impl
    _ = loc
    return .Success
}

/*
Destroys the platform resources owned by a WebGL surface.

Note:

- No-op on WebGL.
*/
gl_platform_surface_destroy :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) {
    _ = inst_impl
    _ = surf_impl
    _ = loc
}
