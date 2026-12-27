#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import gl "lib/gl"

Gles_Surface_Impl :: struct {
    using base:        _Surface_Impl,
    label:             string,
    configured:        bool,
    acquired:          bool,
    gl_texture:        gl.Texture,
    gl_framebuffer:    gl.Framebuffer,
    swapchain_texture: Texture,
    present_program:   gl.Program,
    format_desc:       Gles_Texture_Format_Desc,
    is_srgb:           bool,
}

@(require_results)
gles_surface_get_impl :: #force_inline proc "contextless" (
    surface: Surface,
) -> ^Gles_Surface_Impl {
    return cast(^Gles_Surface_Impl)surface
}

@(require_results)
gles_surface_get_internal_impl :: proc "contextless" (
    surface: Surface,
    loc := #caller_location,
) -> ^_Surface_Impl {
    return &gles_surface_get_impl(surface).base
}

gles_instance_create_surface :: proc(
    instance: Instance,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> Surface {
    inst_impl := gles_instance_get_impl(instance, loc)
    source, ok := descriptor.source.(Surface_Source_Canvas_HTML_Selector)
    if !ok {
        log.errorf(
            "GLES: WebGL surface source must be Surface_Source_Canvas_HTML_Selector",
            location = loc,
        )
        return nil
    }
    if source.selector != "" && !gles_selectors_match(source.selector, inst_impl.selector) {
        log.errorf(
            "GLES: surface selector %q does not match the instance canvas selector %q",
            source.selector,
            inst_impl.selector,
            location = loc,
        )
        return nil
    }
    impl := new_clone(Gles_Surface_Impl {
            base = _Surface_Impl {
                instance  = instance,
                allocator = inst_impl.allocator,
            },
            label = strings.clone(descriptor.label, inst_impl.allocator),
        }, inst_impl.allocator)
    if impl == nil {
        return nil
    }
    init_ref(impl)
    gles_instance_add_ref(instance, loc)
    return Surface(impl)
}

@(private = "file")
gles_surface_compile_program :: proc(
    device: Device,
    vertex_source: string,
    fragment_source: string,
    loc := #caller_location,
) -> gl.Program {
    vs := gl.create_shader(gl.VERTEX_SHADER)
    fs := gl.create_shader(gl.FRAGMENT_SHADER)
    if vs == 0 || fs == 0 {
        gpu_report_validation_error(device, "failed to create present shader objects", loc)
        return 0
    }
    defer gl.delete_shader(vs)
    defer gl.delete_shader(fs)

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

@(private = "file")
strings_clone_temp_shader_log :: proc(msg, fallback: string) -> string {
    if strings.trim_space(msg) == "" {
        return fallback
    }
    return msg
}

@(private = "file")
gles_surface_unconfigure_internal :: proc(impl: ^Gles_Surface_Impl, loc := #caller_location) {
    device := impl.base.device
    if impl.swapchain_texture != {} {
        gles_texture_release_internal(impl.swapchain_texture, loc)
        impl.swapchain_texture = {}
    }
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
    impl.configured = false
    impl.acquired = false
    impl.base.device = nil
    impl.base.config = {}
    _ = device
}

gles_surface_capabilities_free_members :: proc(
    caps: Surface_Capabilities,
    allocator := context.allocator,
    loc := #caller_location,
) {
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

gles_surface_get_capabilities :: proc(
    surface: Surface,
    adapter: Adapter,
    allocator := context.allocator,
    loc := #caller_location,
) -> Surface_Capabilities {
    impl := gles_surface_get_impl(surface)
    if adapter == nil {
        return {}
    }
    adapter_impl := gles_adapter_get_impl(adapter, loc)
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

gles_surface_configure :: proc(
    surface: Surface,
    config: Surface_Configuration,
    backend_options := Surface_Backend_Options{},
    loc := #caller_location,
) {
    impl := gles_surface_get_impl(surface)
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
    device_impl := gles_device_get_impl(device, loc)
    inst_impl := gles_instance_get_impl(impl.base.instance, loc)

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
    format_desc, format_ok := gles_texture_format_desc(config.format, &device_impl.caps, loc)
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

    // Drop the previous swapchain before building the replacement.
    if impl.configured {
        gles_surface_unconfigure_internal(impl, loc)
    }

    if !gles_web_resize_canvas(config.width, config.height) {
        gpu_report_validation_error(device, "failed to resize the HTML canvas", loc)
        return
    }

    // Allocate the offscreen swapchain texture with an explicit storage size.
    gl_texture := gl.create_texture()
    if gl_texture == 0 {
        gpu_report_validation_error(device, "failed to create swapchain texture", loc)
        return
    }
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
    status := gl.get_parameter_i32(gl.FRAMEBUFFER_BINDING) // keep FBO bound briefly
    _ = status
    gl.bind_framebuffer(gl.FRAMEBUFFER, {})

    surface_texture := gles_create_swapchain_texture(
        device,
        surface,
        gl_texture,
        gl.TEXTURE_2D,
        config.format,
        Extent_3D{width = config.width, height = config.height, depth_or_array_layers = 1},
        loc,
    )

    is_srgb := texture_format_is_srgb(config.format)
    present_program: gl.Program
    if is_srgb {
        SRGB_PRESENT_VERT :: `#version 300 es
precision mediump float;
const vec2[3] TRIANGLE_POS = vec2[](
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
        SRGB_PRESENT_FRAG :: `#version 300 es
precision mediump float;
in vec2 uv;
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
  frag = linear_to_srgb(texture(present_texture, uv));
}
`
        present_program = gles_surface_compile_program(
            device,
            SRGB_PRESENT_VERT,
            SRGB_PRESENT_FRAG,
            loc,
        )
        if present_program == 0 {
            if surface_texture != {} {
                gles_texture_release_internal(surface_texture, loc)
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

gles_surface_unconfigure :: proc(surface: Surface, loc := #caller_location) {
    impl := gles_surface_get_impl(surface)
    gles_surface_unconfigure_internal(impl, loc)
}

gles_surface_get_configuration :: proc(
    surface: Surface,
    loc := #caller_location,
) -> (
    Surface_Configuration,
    bool,
) {
    impl := gles_surface_get_impl(surface)
    if !impl.configured {
        return {}, false
    }
    return impl.base.config, true
}

gles_surface_get_current_texture :: proc(
    surface: Surface,
    loc := #caller_location,
) -> Surface_Texture {
    impl := gles_surface_get_impl(surface)
    if !impl.configured || impl.swapchain_texture == {} {
        return Surface_Texture{surface = surface, status = .Lost}
    }
    if impl.acquired {
        return Surface_Texture{surface = surface, status = .Lost}
    }
    impl.acquired = true
    return Surface_Texture {
        surface = surface,
        texture = impl.swapchain_texture,
        status  = .Success,
    }
}

gles_surface_present :: proc(surface: Surface, loc := #caller_location) -> Status {
    impl := gles_surface_get_impl(surface)
    if !impl.configured || impl.gl_texture == 0 {
        return .Error
    }
    if gl.is_context_lost() {
        return .Error
    }
    config := impl.base.config
    if impl.is_srgb && impl.present_program != 0 {
        gl.viewport(0, 0, i32(config.width), i32(config.height))
        gl.bind_framebuffer(gl.DRAW_FRAMEBUFFER, {})
        gl.bind_sampler(0, {})
        gl.active_texture(gl.TEXTURE0)
        gl.bind_texture(gl.TEXTURE_2D, impl.gl_texture)
        gl.use_program(impl.present_program)
        gl.disable(gl.DEPTH_TEST)
        gl.disable(gl.STENCIL_TEST)
        gl.disable(gl.SCISSOR_TEST)
        gl.disable(gl.BLEND)
        gl.disable(gl.CULL_FACE)
        gl.draw_buffers({gl.BACK})
        gl.draw_arrays(gl.TRIANGLES, 0, 3)
    } else {
        gl.bind_framebuffer(gl.READ_FRAMEBUFFER, impl.gl_framebuffer)
        gl.bind_framebuffer(gl.DRAW_FRAMEBUFFER, {})
        // The compiled GLSL does not invert clip-space Y, so the offscreen
        // texture is already stored in the same orientation as the WebGPU
        // surface; copy it straight into the default framebuffer.
        gl.blit_framebuffer(
            0,
            0,
            i32(config.width),
            i32(config.height),
            0,
            0,
            i32(config.width),
            i32(config.height),
            gl.COLOR_BUFFER_BIT,
            gl.NEAREST,
        )
    }
    gl.flush()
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
gles_surface_texture_present :: proc(texture: Surface_Texture, loc := #caller_location) -> Status {
    if texture.surface == {} {
        return .Error
    }
    return gles_surface_present(texture.surface, loc)
}

gles_surface_set_label :: proc(surface: Surface, label: string, loc := #caller_location) {
    impl := gles_surface_get_impl(surface)
    gles_replace_label(&impl.label, label, impl.base.allocator)
}

gles_surface_get_label :: proc(surface: Surface, loc := #caller_location) -> string {
    return gles_surface_get_impl(surface).label
}

gles_surface_add_ref :: proc(surface: Surface, loc := #caller_location) {
    impl := gles_surface_get_impl(surface)
    add_ref(impl, loc)
}

gles_surface_release :: proc(surface: Surface, loc := #caller_location) {
    if surface == nil {
        return
    }
    impl := gles_surface_get_impl(surface)
    if release_ref(impl, loc) {
        context.allocator = impl.base.allocator
        gles_surface_unconfigure_internal(impl, loc)
        instance := impl.base.instance
        if impl.label != "" {
            delete(impl.label, impl.base.allocator)
        }
        free(impl, impl.base.allocator)
        gles_instance_release(instance, loc)
    }
}
