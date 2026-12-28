#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import gl "lib/gl"

/*
WebGL2 surface configuration, swapchain objects and presentation.

The WebGL2 backend renders into an offscreen texture owned by the surface and
presents it to the default framebuffer either with a blit or, for sRGB formats,
with a small blit-equivalent shader that performs the linear-to-sRGB encode.
This file validates configuration, creates and destroys the GL texture,
framebuffer and present program, and tracks acquire/present state.
*/

/*
GLES surface payload linked to the core `_Surface_Impl` header.

The core surface owns the label, configuration, pinned device and reference
count; this payload keeps the WebGL swapchain objects and present state.
*/
GL_Surface_Impl :: struct {
    // Shared core surface header: device, config, label, refcount and backend
    // payloads.
    using base:        ^_Surface_Impl,
    // Whether a swapchain configuration is currently live.
    configured:        bool,
    // Whether the current frame's swapchain texture was acquired and not yet
    // presented.
    acquired:          bool,
    // GL texture backing the offscreen swapchain image.
    gl_texture:        gl.Texture,
    // GL framebuffer attaching `gl_texture` as color attachment zero.
    gl_framebuffer:    gl.Framebuffer,
    // Synthetic texture handle exposed to API consumers for `gl_texture`.
    swapchain_texture: Texture,
    // Blit program used to encode linear sRGB values for sRGB surfaces, or `0`
    // for non-sRGB surfaces.
    present_program:   gl.Program,
    // Resolved GL format description for the surface format.
    format_desc:       GL_Texture_Format_Desc,
    // Whether the configured surface format is an sRGB format.
    is_srgb:           bool,
    // Platform surface state (native window, EGL surface, ...).
    platform:          GL_Platform_Surface,
}

/*
Returns the GLES payload behind a core `Surface` handle.
*/
@(require_results)
gl_surface_get_impl :: #force_inline proc "contextless" (
    surface: Surface,
    loc := #caller_location,
) -> ^GL_Surface_Impl {
    // The core surface stores each backend payload inline in its backend table.
    core := _surface_get_internal_impl(surface, loc)
    native := gl_surface_payload(core)
    assert_contextless(native != nil, "invalid GL surface", loc)
    return cast(^GL_Surface_Impl)native
}

/*
Creates the GLES surface payload for the core surface `core`.
*/
@(require_results)
gl_instance_create_surface :: proc(
    instance: Instance,
    core: ^_Surface_Impl,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> (
    native: rawptr,
    ok: bool,
) {
    // Resolve the owning instance payload and initialize platform surface state.
    inst_impl := gl_instance_get_impl(instance, loc)
    // Clone the payload and link it to the shared core surface header.
    impl := new_clone(GL_Surface_Impl {
            base = core,
        }, core.allocator)
    if impl == nil {
        return nil, false
    }
    if !gl_platform_surface_init(inst_impl, impl, descriptor, loc) {
        free(impl, core.allocator)
        return nil, false
    }
    return rawptr(impl), true
}

/*
Compiles and links the present shader program from GLSL ES 3.0 sources.

Inputs:

- `device`: Device used to report validation errors.
- `vertex_source`: GLSL vertex shader source.
- `fragment_source`: GLSL fragment shader source.
- `loc`: Caller location.

Returns:

- The linked GL program, or `0` when shader creation, compilation or linking
  fails.

Note:

- Shader objects are deleted before returning; a failed link deletes the
  program, and only the returned program is owned by the caller.
*/
@(private = "file")
gl_surface_compile_program :: proc(
    device: Device,
    vertex_source: string,
    fragment_source: string,
    loc := #caller_location,
) -> gl.Program {
    // Create both shader objects up front so a failure can be cleaned up.
    vs := gl.create_shader(gl.VERTEX_SHADER)
    fs := gl.create_shader(gl.FRAGMENT_SHADER)
    if vs == 0 || fs == 0 {
        // Delete whichever shader object was created before failing.
        if vs != 0 {
            gl.delete_shader(vs)
        }
        if fs != 0 {
            gl.delete_shader(fs)
        }
        gpu_report_validation_error(device, "failed to create present shader objects", loc)
        return 0
    }
    defer gl.delete_shader(vs)
    defer gl.delete_shader(fs)

    // Compile the vertex shader and surface its info log on failure.
    gl.shader_source(vs, vertex_source)
    gl.compile_shader(vs)
    if !gl.get_shader_compile_status(vs) {
        buf: [2048]u8
        msg := gl.get_shader_info_log(vs, buf[:])
        gpu_report_validation_error(
            device,
            strings_clone_temp_shader_log(msg, "present vertex shader compile failed"),
            loc,
        )
        return 0
    }
    // Compile the fragment shader and surface its info log on failure.
    gl.shader_source(fs, fragment_source)
    gl.compile_shader(fs)
    if !gl.get_shader_compile_status(fs) {
        buf: [2048]u8
        msg := gl.get_shader_info_log(fs, buf[:])
        gpu_report_validation_error(
            device,
            strings_clone_temp_shader_log(msg, "present fragment shader compile failed"),
            loc,
        )
        return 0
    }
    // Link both stages and detach them before checking the link status.
    program := gl.create_program()
    gl.attach_shader(program, vs)
    gl.attach_shader(program, fs)
    gl.link_program(program)
    gl.detach_shader(program, vs)
    gl.detach_shader(program, fs)
    if !gl.get_program_link_status(program) {
        buf: [2048]u8
        msg := gl.get_program_info_log(program, buf[:])
        gpu_report_validation_error(
            device,
            strings_clone_temp_shader_log(msg, "present program link failed"),
            loc,
        )
        gl.delete_program(program)
        return 0
    }
    return program
}

/*
Picks the shader info log text, falling back when the driver returned an empty
or whitespace-only message.

Inputs:

- `msg`: Raw shader or program info log slice.
- `fallback`: Message used when `msg` is blank.

Returns:

- A borrowed string valid while `msg` (or `fallback`) stays alive.
*/
@(private = "file")
strings_clone_temp_shader_log :: proc(msg, fallback: string) -> string {
    // Prefer the driver log only when it carries real text.
    if strings.trim_space(msg) == "" {
        return fallback
    }
    return msg
}

/*
Destroys the swapchain texture handle, GL framebuffer, GL texture and present
program of `impl` and clears its configured state.

Inputs:

- `impl`: Surface payload to tear down.
- `loc`: Caller location.

Note:

- Idempotent; missing GL objects and an empty texture handle are ignored.
- Clears the core surface device and config because the backend payload is
  being detached.
*/
@(private = "file")
gl_surface_unconfigure_internal :: proc(impl: ^GL_Surface_Impl, loc := #caller_location) {
    // Release the synthetic swapchain texture handle first.
    if impl.swapchain_texture != {} {
        gl_texture_release_internal(impl.swapchain_texture, loc)
        impl.swapchain_texture = {}
    }
    // Delete the GL framebuffer, backing texture and present program.
    if impl.gl_framebuffer != 0 {
        gl.delete_framebuffer(impl.gl_framebuffer)
        impl.gl_framebuffer = 0
    }
    if impl.gl_texture != 0 {
        gl.delete_texture(impl.gl_texture)
        impl.gl_texture = 0
    }
    if impl.present_program != 0 {
        gl.delete_program(impl.present_program)
        impl.present_program = 0
    }
    // Release platform surface resources before clearing configured state.
    if impl.base.instance != nil {
        inst_impl := gl_instance_get_impl(impl.base.instance, loc)
        gl_platform_surface_unconfigure(inst_impl, impl, loc)
    }
    // Clear configured state and detach the core surface from the device.
    impl.configured = false
    impl.acquired = false
    impl.base.device = nil
    impl.base.config = {}
}

/*
Frees the slices returned by `gl_surface_get_capabilities`.

Inputs:

- `caps`: Capability struct whose owned slices are freed.
- `allocator`: Allocator passed to `gl_surface_get_capabilities`.
- `loc`: Caller location.
*/
gl_surface_capabilities_free_members :: proc(
    caps: Surface_Capabilities,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Free each owned capability slice with the matching allocator.
    if caps.formats != nil {
        delete(caps.formats, allocator)
    }
    if caps.format_capabilities != nil {
        delete(caps.format_capabilities, allocator)
    }
    if caps.present_modes != nil {
        delete(caps.present_modes, allocator)
    }
    if caps.alpha_modes != nil {
        delete(caps.alpha_modes, allocator)
    }
}

/*
Returns the formats, present modes and alpha modes supported by a WebGL2
surface.

Inputs:

- `surface`: Surface being queried.
- `adapter`: Adapter that will be used to configure the surface.
- `allocator`: Allocator for the returned capability slices.
- `loc`: Caller location.

Returns:

- Capability slices allocated with `allocator`, or empty capabilities when
  `adapter` is nil or belongs to another instance.

Note:

- The WebGL2 backend exposes RGBA8 UNORM/sRGB formats, FIFO presentation and
  opaque alpha only.
*/
gl_surface_get_capabilities :: proc(
    surface: Surface,
    adapter: Adapter,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Surface_Capabilities {
    impl := gl_surface_get_impl(surface, loc)
    // Nil or foreign adapters cannot serve this surface.
    if adapter == nil {
        return {}
    }
    adapter_impl := gl_adapter_get_impl(adapter, loc)
    if adapter_impl.instance != impl.base.instance {
        return {}
    }
    // Advertise the fixed WebGL2 format set and its sRGB color space.
    formats := make([]Texture_Format, 2, allocator)
    formats[0] = .RGBA8_Unorm
    formats[1] = .RGBA8_Unorm_Srgb
    format_caps := make([]Surface_Format_Capabilities, 2, allocator)
    format_caps[0] = Surface_Format_Capabilities {
        format       = .RGBA8_Unorm,
        color_spaces = {.Srgb},
    }
    format_caps[1] = Surface_Format_Capabilities {
        format       = .RGBA8_Unorm_Srgb,
        color_spaces = {.Srgb},
    }
    // FIFO presentation and opaque composition are the only supported modes.
    present_modes := make([]Present_Mode, 1, allocator)
    present_modes[0] = .Fifo
    alpha_modes := make([]Composite_Alpha_Mode, 1, allocator)
    alpha_modes[0] = .Opaque
    return Surface_Capabilities {
        formats             = formats,
        format_capabilities = format_caps,
        present_modes       = present_modes,
        alpha_modes         = alpha_modes,
        usages              = {.Render_Attachment, .Texture_Binding, .Copy_Src, .Copy_Dst},
    }
}

/*
Configures the WebGL2 swapchain for `config.device`.

Inputs:

- `surface`: Surface being configured.
- `config`: Requested format, usage, color space, size and present settings.
- `backend_options`: Optional backend options; must be empty for WebGL2.
- `loc`: Caller location.

Note:

- Invalid configurations report a validation error and leave the previous
  configuration untouched until validation passes.
- Reconfiguring first tears down the previous GL texture, framebuffer, present
  program and swapchain texture handle.
*/
gl_surface_configure :: proc(
    surface: Surface,
    config: Surface_Configuration,
    backend_options := Surface_Backend_Options{},
    loc := #caller_location,
) {
    impl := gl_surface_get_impl(surface, loc)
    device := config.device
    if device == nil {
        log.error("GLES: surface configuration has no device", location = loc)
        return
    }
    if !surface_backend_options_is_empty(backend_options) {
        gpu_report_validation_error(
            device,
            "surface backend options are not supported by the GLES backend",
            loc,
        )
        return
    }
    device_impl := gl_device_get_impl(device, loc)
    inst_impl := gl_instance_get_impl(impl.base.instance, loc)

    // Validate the device, size, format, color space, alpha, usage and present
    // mode before touching any existing swapchain state.
    valid := true
    if device_impl.instance != impl.base.instance {
        gpu_report_validation_error(device, "surface device belongs to another instance", loc)
        valid = false
    }
    if config.width == 0 || config.height == 0 {
        gpu_report_validation_error(
            device,
            "surface configuration width and height must be non-zero",
            loc,
        )
        valid = false
    }
    format_desc, format_ok := gl_texture_format_desc(config.format, &device_impl.caps, loc)
    if !format_ok || (config.format != .RGBA8_Unorm && config.format != .RGBA8_Unorm_Srgb) {
        gpu_report_validation_error(device, "surface format is not supported", loc)
        valid = false
    }
    if config.color_space != .Srgb {
        gpu_report_validation_error(device, "surface color space is not supported", loc)
        valid = false
    }
    if config.alpha_mode != .Opaque {
        gpu_report_validation_error(device, "surface alpha mode is not supported", loc)
        valid = false
    }
    if .Render_Attachment not_in config.usage ||
       (config.usage &~ {.Render_Attachment, .Texture_Binding, .Copy_Src, .Copy_Dst}) != {} {
        gpu_report_validation_error(device, "surface usage is not supported", loc)
        valid = false
    }
    if config.present_mode != .Fifo {
        gpu_report_validation_error(device, "surface present mode is not supported", loc)
        valid = false
    }
    if config.view_formats != nil && len(config.view_formats) > 0 {
        gpu_report_validation_error(
            device,
            "surface view formats are not supported by the WebGL2 backend",
            loc,
        )
        valid = false
    }
    if !valid {
        return
    }

    // Configure the swapchain with the instance's GL context current.
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Drop the previous swapchain before building the replacement.
    if impl.configured {
        gl_surface_unconfigure_internal(impl, loc)
    }

    if !gl_platform_surface_configure(inst_impl, impl, config, loc) {
        gpu_report_validation_error(device, "failed to configure the native surface", loc)
        return
    }

    // Allocate the offscreen swapchain texture with an explicit storage size.
    gl_texture := gl.create_texture()
    if gl_texture == 0 {
        gpu_report_validation_error(device, "failed to create swapchain texture", loc)
        return
    }
    gl.active_texture(gl.TEXTURE0 + GL_TEXTURE_SCRATCH_UNIT)
    gl.bind_texture(gl.TEXTURE_2D, gl_texture)
    gl.tex_parameter_i32(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, i32(gl.NEAREST))
    gl.tex_parameter_i32(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, i32(gl.NEAREST))
    gl.tex_storage_2d(
        gl.TEXTURE_2D,
        1,
        format_desc.internal,
        i32(config.width),
        i32(config.height),
    )
    gl.bind_texture(gl.TEXTURE_2D, {})

    // Attach the texture as color attachment zero of an offscreen framebuffer.
    framebuffer := gl.create_framebuffer()
    if framebuffer == 0 {
        gl.delete_texture(gl_texture)
        gpu_report_validation_error(device, "failed to create swapchain framebuffer", loc)
        return
    }
    gl.bind_framebuffer(gl.FRAMEBUFFER, framebuffer)
    gl.framebuffer_texture_2d(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, gl_texture, 0)
    if !gl_check_framebuffer_complete(device, gl.FRAMEBUFFER, "swapchain", loc) {
        gl.bind_framebuffer(gl.FRAMEBUFFER, {})
        gl.delete_framebuffer(framebuffer)
        gl.delete_texture(gl_texture)
        return
    }
    gl.bind_framebuffer(gl.FRAMEBUFFER, {})

    // Wrap the GL texture in a synthetic Texture handle for API consumers.
    surface_texture := gl_create_swapchain_texture(
        device,
        surface,
        gl_texture,
        gl.TEXTURE_2D,
        config.format,
        Extent_3D{width = config.width, height = config.height, depth_or_array_layers = 1},
        loc,
    )
    if surface_texture == {} {
        // Roll back the GL objects when the texture handle cannot be created.
        gl.delete_framebuffer(framebuffer)
        gl.delete_texture(gl_texture)
        gpu_report_validation_error(device, "failed to create swapchain texture handle", loc)
        return
    }

    // sRGB surfaces need an explicit encode pass when presenting to the
    // non-sRGB default framebuffer.
    is_srgb := texture_format_is_srgb(config.format)
    present_program: gl.Program
    if is_srgb {
        DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
        SRGB_PRESENT_VERT_BODY :: `const vec2[3] TRIANGLE_POS = vec2[](
  vec2(-1.0, -1.0),
  vec2( 3.0, -1.0),
  vec2(-1.0,  3.0)
);
const vec2[3] TRIANGLE_UV = vec2[](
  vec2(0.0, 0.0),
  vec2(2.0, 0.0),
  vec2(0.0, 2.0)
);
out vec2 uv;
void main() {
  uv = TRIANGLE_UV[gl_VertexID];
  gl_Position = vec4(TRIANGLE_POS[gl_VertexID], 0.0, 1.0);
}
`
        SRGB_PRESENT_FRAG_BODY :: `in vec2 uv;
uniform sampler2D present_texture;
out vec4 frag;
vec4 linear_to_srgb(vec4 linear) {
    vec3 color_linear = linear.rgb;
    vec3 selector = ceil(color_linear - 0.0031308);
    vec3 under = 12.92 * color_linear;
    vec3 over = 1.055 * pow(color_linear, vec3(0.41666)) - 0.055;
    vec3 result = mix(under, over, selector);
    return vec4(result, linear.a);
}
void main() {
  // Offscreen attachments store WebGPU row 0 at GL texture row 0; flip V while
  // copying to GL's bottom-left default framebuffer.
  frag = linear_to_srgb(texture(present_texture, vec2(uv.x, 1.0 - uv.y)));
}
`
        header := gl_shader_header_for_version(inst_impl.caps.version)
        vertex_source := strings.concatenate(
            {header, SRGB_PRESENT_VERT_BODY},
            default_temp_allocator(),
        )
        fragment_source := strings.concatenate(
            {header, SRGB_PRESENT_FRAG_BODY},
            default_temp_allocator(),
        )
        present_program = gl_surface_compile_program(
            device,
            vertex_source,
            fragment_source,
            loc,
        )
        if present_program == 0 {
            if surface_texture != {} {
                gl_texture_release_internal(surface_texture, loc)
            }
            gl.delete_framebuffer(framebuffer)
            gl.delete_texture(gl_texture)
            return
        }
    }

    // Publish all swapchain state only after every step succeeded.
    impl.gl_texture = gl_texture
    impl.gl_framebuffer = framebuffer
    impl.swapchain_texture = surface_texture
    impl.present_program = present_program
    impl.format_desc = format_desc
    impl.is_srgb = is_srgb
    impl.base.device = device
    impl.base.config = config
    impl.configured = true
    impl.acquired = false
}

/*
Releases the WebGL2 swapchain configuration.

Inputs:

- `surface`: Surface to unconfigure.
- `loc`: Caller location.

Note:

- Existing `Surface_Texture` values from this surface become invalid.
*/
gl_surface_unconfigure :: proc(surface: Surface, loc := #caller_location) {
    impl := gl_surface_get_impl(surface, loc)
    if impl.base.instance == nil {
        gl_surface_unconfigure_internal(impl, loc)
        return
    }
    inst_impl := gl_instance_get_impl(impl.base.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Tear down GL objects and clear configured state.
    gl_surface_unconfigure_internal(impl, loc)
}

/*
Returns the active WebGL2 surface configuration.

Inputs:

- `surface`: Surface whose configuration is queried.
- `loc`: Caller location.

Returns:

- The stored configuration and `true`, or a zero configuration and `false`
  when the surface is unconfigured.
*/
gl_surface_get_configuration :: proc(
    surface: Surface,
    loc := #caller_location,
) -> (
    Surface_Configuration,
    bool,
) {
    impl := gl_surface_get_impl(surface, loc)
    // Return the live configuration only while the surface is configured.
    if !impl.configured {
        return {}, false
    }
    return impl.base.config, true
}

/*
Acquires the WebGL2 swapchain texture for the current frame.

Inputs:

- `surface`: Configured surface to acquire from.
- `loc`: Caller location.

Returns:

- The acquired `Surface_Texture` with `.Success`, or a `.Lost` result when the
  surface is unconfigured or a texture is already acquired.
*/
gl_surface_get_current_texture :: proc(
    surface: Surface,
    loc := #caller_location,
) -> Surface_Texture {
    impl := gl_surface_get_impl(surface, loc)
    // Unconfigured or texture-less surfaces report Lost.
    if !impl.configured || impl.swapchain_texture == {} {
        return Surface_Texture{surface = surface, status = .Lost}
    }
    // Repeated mid-frame acquires return the outstanding texture.
    if impl.acquired {
        return Surface_Texture {
            surface = surface,
            texture = impl.swapchain_texture,
            status  = .Success,
        }
    }
    impl.acquired = true
    return Surface_Texture {
        surface = surface,
        texture = impl.swapchain_texture,
        status  = .Success,
    }
}

/*
Presents the WebGL2 swapchain texture to the default framebuffer.

Inputs:

- `surface`: Configured surface to present.
- `loc`: Caller location.

Returns:

- `.Success` when the present commands were issued, or `.Error` when the
  surface is unconfigured or the WebGL context is lost.

Note:

- sRGB surfaces encode linear values through the cached present program;
  non-sRGB surfaces copy the offscreen framebuffer with a blit.
- Clears the acquired flag after presenting.
*/
gl_surface_present :: proc(surface: Surface, loc := #caller_location) -> Status {
    impl := gl_surface_get_impl(surface, loc)
    // Reject unconfigured surfaces, missing frames and lost contexts before
    // touching GL state.
    if !impl.configured || impl.gl_texture == 0 || !impl.acquired {
        return .Error
    }
    if gl_platform_context_lost() {
        return .Error
    }
    inst_impl := gl_instance_get_impl(impl.base.instance, loc)
    gl_platform_context_guard_with_surface(&inst_impl.gl_context, &impl.platform, loc)
    config := impl.base.config
    // Desktop GL enables sRGB conversions explicitly. The present shader and
    // blit path already handle the color encoding, and the default framebuffer
    // may itself be sRGB-capable, so suppress automatic conversions around the
    // copy to avoid encoding twice.
    srgb_conversion := !inst_impl.caps.version.is_embedded && inst_impl.caps.srgb_capable
    if impl.is_srgb && impl.present_program != 0 {
        // Encode linear sRGB values into the default framebuffer with a
        // full-screen triangle.
        gl.viewport(0, 0, i32(config.width), i32(config.height))
        gl.bind_framebuffer(gl.DRAW_FRAMEBUFFER, {})
        // Reset pipeline state a previous render pass may have left behind.
        gl.disable(gl.DEPTH_TEST)
        gl.disable(gl.STENCIL_TEST)
        gl.disable(gl.SCISSOR_TEST)
        gl.disable(gl.BLEND)
        gl.disable(gl.CULL_FACE)
        gl.disable(gl.POLYGON_OFFSET_FILL)
        gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE)
        gl.color_mask(true, true, true, true)
        gl.bind_sampler(0, {})
        gl.active_texture(gl.TEXTURE0)
        gl.bind_texture(gl.TEXTURE_2D, impl.gl_texture)
        gl.use_program(impl.present_program)
        gl.draw_buffers({gl.BACK})
        if srgb_conversion {
            gl.disable(gl.FRAMEBUFFER_SRGB)
        }
        gl.draw_arrays(gl.TRIANGLES, 0, 3)
        if srgb_conversion {
            gl.enable(gl.FRAMEBUFFER_SRGB)
        }
    } else {
        // Blits are affected by the scissor state and color mask, so reset both
        // before copying the offscreen framebuffer into the default framebuffer.
        gl.disable(gl.SCISSOR_TEST)
        gl.color_mask(true, true, true, true)
        gl.bind_framebuffer(gl.READ_FRAMEBUFFER, impl.gl_framebuffer)
        gl.bind_framebuffer(gl.DRAW_FRAMEBUFFER, {})
        // Drivers disagree on sRGB-read conversion during blits, so turn it
        // off around the copy.
        if srgb_conversion {
            gl.disable(gl.FRAMEBUFFER_SRGB)
        }
        // The shader writer flips clip-space Y, storing WebGPU row 0 at GL
        // texture row 0. Flip Y in the blit to present it right-side up in
        // GL's bottom-left default framebuffer.
        gl.blit_framebuffer(
            0,
            0,
            i32(config.width),
            i32(config.height),
            0,
            i32(config.height),
            i32(config.width),
            0,
            gl.COLOR_BUFFER_BIT,
            gl.NEAREST,
        )
        if srgb_conversion {
            gl.enable(gl.FRAMEBUFFER_SRGB)
        }
    }
    gl.flush()
    impl.acquired = false
    return gl_platform_surface_present(inst_impl, impl, loc)
}

/*
Retires the acquired swapchain texture without presenting it.

Inputs:

- `surface`: Configured surface with an acquired frame.

Returns:

- `.Success` when the outstanding frame is released, `.Error` otherwise.
*/
gl_surface_discard :: proc(surface: Surface, loc := #caller_location) -> Status {
    impl := gl_surface_get_impl(surface, loc)
    if !impl.configured || !impl.acquired {
        return .Error
    }
    impl.acquired = false
    return .Success
}

/*
Presents the surface associated with an acquired `Surface_Texture`.

Inputs:

- `texture`: Acquired surface texture to present.
- `loc`: Caller location.

Returns:

- `.Error` when the texture has no surface; otherwise the present status.
*/
gl_surface_texture_present :: proc(texture: Surface_Texture, loc := #caller_location) -> Status {
    if texture.surface == {} {
        return .Error
    }
    return gl_surface_present(texture.surface, loc)
}

/*
Replaces the stored surface label with a copy owned by the core surface.
*/
gl_surface_set_label :: proc(surface: Surface, label: string, loc := #caller_location) {
    impl := gl_surface_get_impl(surface)
    gl_replace_label(&impl.label, label, impl.base.allocator)
}

/*
Returns the core-owned surface debug label.
*/
gl_surface_get_label :: proc(surface: Surface, loc := #caller_location) -> string {
    return gl_surface_get_impl(surface).label
}

/*
Adds one reference to the core surface header.
*/
gl_surface_add_ref :: proc(surface: Surface, loc := #caller_location) {
    impl := _surface_get_internal_impl(surface, loc)
    add_ref(impl, loc)
}

/*
Destroys the GLES surface payload owned by a core surface.
*/
gl_surface_release :: proc(surface: Surface, loc := #caller_location) {
    if surface == nil {
        return
    }
    impl := gl_surface_get_impl(surface, loc)
    context.allocator = impl.base.allocator
    if impl.base.instance != nil {
        inst_impl := gl_instance_get_impl(impl.base.instance, loc)
        gl_platform_context_guard(&inst_impl.gl_context, loc)
        // Tear down swapchain objects before freeing the backend payload; the
        // core surface header, label and instance reference stay core-owned.
        gl_surface_unconfigure_internal(impl, loc)
        gl_platform_surface_destroy(inst_impl, impl, loc)
    } else {
        gl_surface_unconfigure_internal(impl, loc)
    }
    free(impl, impl.base.allocator)
}
