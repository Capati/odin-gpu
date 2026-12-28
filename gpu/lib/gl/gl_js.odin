#+build js
package gl

// Core
import "base:runtime"
import "core:mem"
import "core:strings"

// Vendor
import gl "webgl"

WebGLContextAttributes :: gl.ContextAttributes

// True when the active WebGL context was lost (or does not exist).
is_context_lost :: proc "contextless" () -> bool {
    return gl.IsContextLost()
}

// Resizes the canvas element that owns the current context and its drawing
// buffer to `width` x `height` pixels.
resize_current_canvas :: proc(width, height: u32) -> bool {
    return gl.ResizeCurrentCanvas(width, height)
}

// Initializes a WebGL 2 (GLES 3.0+) context for the canvas identified by
// `selector` (a CSS selector, `#id` or bare element id).
//
// Returns false instead of panicking when the canvas cannot be resolved, when
// the browser cannot create a WebGL2 context, or when the version string is
// not a WebGL2 / GLES 3.x context. There is deliberately no WebGL1 fallback.
try_init_context :: proc(
    selector: string,
    attributes := gl.DEFAULT_CONTEXT_ATTRIBUTES,
    loc := #caller_location,
) -> (
    ok: bool,
) {
    if !gl.CreateCurrentContextById(selector, attributes) {
        return false
    }
    if !gl.SetCurrentContextById(selector) {
        return false
    }

    major: i32
    minor: i32
    gl.GetWebGLVersion(&major, &minor)
    if major < 2 {
        return false
    }
    if gl.IsContextLost() {
        return false
    }

    if ctx.arena_buf != nil {
        // Re-initializing without a matching deinit: release the previous
        // extension arena first.
        delete(ctx.version.vendor_info, ctx.allocator)
        delete(ctx.extensions)
        delete(ctx.arena_buf)
        ctx.arena_buf = nil
        ctx.extensions = nil
    }

    ctx.allocator = runtime.default_allocator()

    version_str_buf: [128]u8
    version_str := get_parameter_string(VERSION, version_str_buf[:])
    version, version_ok := version_parse(version_str, ctx.allocator)
    if !version_ok {
        return false
    }
    ctx.version = version

    // Initialize an arena allocator with enough space to clone the supported
    // extensions strings.
    ctx.arena_buf = make([]byte, 256 * mem.Kilobyte, ctx.allocator)
    mem.arena_init(&ctx.arena, ctx.arena_buf)

    buf_allocator := mem.arena_allocator(&ctx.arena)
    ctx.extensions = make(ExtensionSet, ctx.allocator)

    ext_buf: [256]byte
    i := 0
    for ext in gl.IterateSupportedExtensions(&i, ext_buf[:]) {
        gl.GetExtension(ext)
        ctx.extensions[strings.clone(ext, buf_allocator)] = {}
    }

    return true
}

init_context :: proc(
    canvas_id: string,
    attributes := gl.DEFAULT_CONTEXT_ATTRIBUTES,
    loc := #caller_location,
) -> (
    ok: bool,
) {
    ensure(
        try_init_context(canvas_id, attributes, loc),
        "WebGL: failed to create a WebGL2 context for the canvas selector",
        loc,
    )
    return true
}

deinit_context :: proc() {
    if ctx.allocator.procedure == nil {
        return
    }
    context.allocator = ctx.allocator
    if ctx.extensions != nil {
        delete(ctx.extensions)
        ctx.extensions = nil
    }
    if ctx.arena_buf != nil {
        delete(ctx.arena_buf)
        ctx.arena_buf = nil
    }
    if ctx.version.vendor_info != "" {
        delete(ctx.version.vendor_info)
    }
    ctx.version = {}
    ctx.allocator = {}
}

// Returns true if the `WEBGL_compressed_texture_astc` extension is enabled and the
// "ldr" profile is supported.
compressed_texture_astc_supports_ldr_profile :: proc() -> bool {
    return gl.ASTCSupportLDRProfile()
}

// Returns true if the `WEBGL_compressed_texture_astc` extension is enabled and the
// "hdr" profile is supported.
compressed_texture_astc_supports_hdr_profile :: proc() -> bool {
    return gl.ASTCSupportHDRProfile()
}

supports_vertex_attrib_binding :: proc "contextless" () -> bool {
    return false
}

supports_debug :: proc "contextless" () -> bool {
    return false
}

create_framebuffer :: proc "contextless" () -> Framebuffer {
    return Framebuffer(gl.CreateFramebuffer())
}

create_named_framebuffer :: proc "contextless" () -> Framebuffer {
    return create_framebuffer()
}

is_framebuffer :: proc "contextless" (framebuffer: Framebuffer) -> bool {
    return gl.IsFramebuffer(u32(framebuffer))
}

create_query :: proc "contextless" () -> Query {
    return Query(gl.CreateQuery())
}

create_renderbuffer :: proc "contextless" () -> Renderbuffer {
    return Renderbuffer(gl.CreateRenderbuffer())
}

is_renderbuffer :: proc "contextless" (renderbuffer: Renderbuffer) -> bool {
    return gl.IsRenderbuffer(u32(renderbuffer))
}

create_sampler :: proc "contextless" () -> Sampler {
    return Sampler(gl.CreateSampler())
}

create_shader :: proc "contextless" (shader_type: u32) -> Shader {
    return Shader(gl.CreateShader(u32(shader_type)))
}

is_shader :: proc "contextless" (shader: Shader) -> bool {
    return gl.IsShader(u32(shader))
}

create_texture :: proc "contextless" () -> Texture {
    return Texture(gl.CreateTexture())
}

create_named_texture :: proc "contextless" (target: u32) -> Texture {
    return create_texture()
}

is_texture :: proc "contextless" (texture: Texture) -> bool {
    return gl.IsTexture(u32(texture))
}

delete_shader :: proc "contextless" (shader: Shader) {
    gl.DeleteShader(u32(shader))
}

shader_source :: proc "contextless" (shader: Shader, source: string) {
    gl.ShaderSource(u32(shader), {source})
}

compile_shader :: proc "contextless" (shader: Shader) {
    gl.CompileShader(u32(shader))
}

get_shader_completion_status :: proc "contextless" (shader: Shader) -> bool {
    status := gl.GetShaderiv(u32(shader), u32(COMPLETION_STATUS))
    return status == 1
}

get_shader_compile_status :: proc "contextless" (shader: Shader) -> bool {
    status := gl.GetShaderiv(u32(shader), u32(COMPILE_STATUS))
    return status == 1
}

get_shader_info_log :: proc "contextless" (shader: Shader, buf: []u8) -> string {
    return gl.GetShaderInfoLog(u32(shader), buf)
}

get_shader_precision_format :: proc "contextless" (
    shader_type: u32,
    precision_mode: u32,
) -> ShaderPrecisionFormat {
    range_min, range_max, precision: i32
    gl.GetShaderPrecisionFormat(shader_type, precision_mode, &range_min, &range_max, &precision)
    return {range_min, range_max, precision}
}

get_tex_image :: proc "contextless" (
    target: u32,
    level: i32,
    format: u32,
    type: u32,
    pixels: PixelPackData,
) {
    unimplemented_contextless("get_tex_image is not supported in WebGL")
}

create_program :: proc "contextless" () -> Program {
    return Program(gl.CreateProgram())
}

is_program :: proc "contextless" (program: Program) -> bool {
    return gl.IsProgram(u32(program))
}

delete_program :: proc "contextless" (program: Program) {
    gl.DeleteProgram(u32(program))
}

attach_shader :: proc "contextless" (program: Program, shader: Shader) {
    gl.AttachShader(u32(program), u32(shader))
}

detach_shader :: proc "contextless" (program: Program, shader: Shader) {
    gl.DetachShader(u32(program), u32(shader))
}

link_program :: proc "contextless" (program: Program) {
    gl.LinkProgram(u32(program))
}

validate_program :: proc "contextless" (program: Program) {
    gl.ValidateProgram(u32(program))
}

get_program_completion_status :: proc "contextless" (program: Program) -> bool {
    param := gl.GetProgramParameter(u32(program), COMPLETION_STATUS)
    return param == 1
}

get_program_link_status :: proc "contextless" (program: Program) -> bool {
    param := gl.GetProgramParameter(u32(program), LINK_STATUS)
    return param == 1
}

get_program_validate_status :: proc "contextless" (program: Program) -> bool {
    param := gl.GetProgramParameter(u32(program), VALIDATE_STATUS)
    return param == 1
}

get_program_parameter_i32 :: proc "contextless" (program: Program, parameter: u32) -> i32 {
    return gl.GetProgramParameter(u32(program), parameter)
}

get_program_info_log :: proc "contextless" (program: Program, buf: []u8) -> string {
    return gl.GetProgramInfoLog(u32(program), buf)
}

get_program_resource_i32_alloc :: proc(
    program: u32,
    interface: u32,
    index: u32,
    properties: []u32,
    allocator: runtime.Allocator,
) -> []i32 {
    unimplemented("glGetProgramResourceiv is not supported in WebGL")
}

get_program_resource_i32_buf :: proc "contextless" (
    program: u32,
    interface: u32,
    index: u32,
    properties: []u32,
    buf: []i32,
) -> []i32 {
    unimplemented_contextless("glGetProgramResourceiv is not supported in WebGL")
}

get_program_resource_i32 :: proc {
    get_program_resource_i32_alloc,
    get_program_resource_i32_buf,
}

program_uniform_1_i32 :: proc "contextless" (program: Program, location: i32, x: i32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_1_i32(location, x)
    use_program(Program(prev))
}

program_uniform_2_i32 :: proc "contextless" (program: Program, location: i32, x: i32, y: i32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_2_i32(location, x, y)
    use_program(Program(prev))
}

program_uniform_3_i32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: i32,
    y: i32,
    z: i32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_3_i32(location, x, y, z)
    use_program(Program(prev))
}

program_uniform_4_i32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: i32,
    y: i32,
    z: i32,
    w: i32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_4_i32(location, x, y, z, w)
    use_program(Program(prev))
}

program_uniform_1_i32_slice :: proc "contextless" (program: Program, location: i32, v: []i32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_1_i32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_2_i32_slice :: proc "contextless" (program: Program, location: i32, v: []i32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_2_i32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_3_i32_slice :: proc "contextless" (program: Program, location: i32, v: []i32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_3_i32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_4_i32_slice :: proc "contextless" (program: Program, location: i32, v: []i32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_4_i32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_1_u32 :: proc "contextless" (program: Program, location: i32, x: u32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_1_u32(location, x)
    use_program(Program(prev))
}

program_uniform_2_u32 :: proc "contextless" (program: Program, location: i32, x: u32, y: u32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_2_u32(location, x, y)
    use_program(Program(prev))
}

program_uniform_3_u32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: u32,
    y: u32,
    z: u32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_3_u32(location, x, y, z)
    use_program(Program(prev))
}

program_uniform_4_u32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: u32,
    y: u32,
    z: u32,
    w: u32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_4_u32(location, x, y, z, w)
    use_program(Program(prev))
}

program_uniform_1_u32_slice :: proc "contextless" (program: Program, location: i32, v: []u32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_1_u32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_2_u32_slice :: proc "contextless" (program: Program, location: i32, v: []u32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_2_u32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_3_u32_slice :: proc "contextless" (program: Program, location: i32, v: []u32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_3_u32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_4_u32_slice :: proc "contextless" (program: Program, location: i32, v: []u32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_4_u32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_1_f32 :: proc "contextless" (program: Program, location: i32, x: f32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_1_f32(location, x)
    use_program(Program(prev))
}

program_uniform_2_f32 :: proc "contextless" (program: Program, location: i32, x: f32, y: f32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_2_f32(location, x, y)
    use_program(Program(prev))
}

program_uniform_3_f32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: f32,
    y: f32,
    z: f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_3_f32(location, x, y, z)
    use_program(Program(prev))
}

program_uniform_4_f32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: f32,
    y: f32,
    z: f32,
    w: f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_4_f32(location, x, y, z, w)
    use_program(Program(prev))
}

program_uniform_1_f32_slice :: proc "contextless" (program: Program, location: i32, v: []f32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_1_f32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_2_f32_slice :: proc "contextless" (program: Program, location: i32, v: []f32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_2_f32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_3_f32_slice :: proc "contextless" (program: Program, location: i32, v: []f32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_3_f32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_4_f32_slice :: proc "contextless" (program: Program, location: i32, v: []f32) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_4_f32_slice(location, v)
    use_program(Program(prev))
}

program_uniform_matrix_2_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_2_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_uniform_matrix_2x3_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_2x3_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_uniform_matrix_2x4_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_2x4_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_uniform_matrix_3x2_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_3x2_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_uniform_matrix_3_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_3_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_uniform_matrix_3x4_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_3x4_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_uniform_matrix_4x2_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_4x2_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_uniform_matrix_4x3_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_4x3_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_uniform_matrix_4_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    if location < 0 {return}
    prev := current_program
    use_program(program)
    uniform_matrix_4_f32_slice(location, transpose, v)
    use_program(Program(prev))
}

program_binary_retrievable_hint :: proc "contextless" (_program: Program, _value: bool) {
    unimplemented_contextless("Program binaries are not supported in WebGL")
}

get_program_binary :: proc(program: Program, allocator: runtime.Allocator) -> ProgramBinary {
    unimplemented("Program binaries are not supported in WebGL")
}

program_binary :: proc "contextless" (program: Program, binary: ProgramBinary) {
    unimplemented_contextless("Program binaries are not supported in WebGL")
}

get_active_uniforms :: proc "contextless" (program: Program) -> u32 {
    return u32(gl.GetProgramParameter(u32(program), ACTIVE_UNIFORMS))
}

get_active_uniforms_parameter :: proc "contextless" (
    program: Program,
    uniforms: []u32,
    pname: u32,
    out: []i32,
) -> []i32 {
    n := min(len(uniforms), len(out))
    if n == 0 {return out[:0]}
    gl.GetActiveUniforms(u32(program), uniforms[:n], pname, out[:n])
    return out[:n]
}

get_active_uniform :: proc "contextless" (
    program: Program,
    index: u32,
    name_buf: []u8,
) -> ActiveUniform {
    info: ActiveUniform
    if len(name_buf) == 0 {return info}
    ginfo := gl.GetActiveUniformBuf(u32(program), index, name_buf)
    info.size = i32(ginfo.size)
    info.utype = ginfo.type
    info.name = ginfo.name
    return info
}

use_program :: proc "contextless" (program: Program) {
    current_program = u32(program)
    gl.UseProgram(u32(program))
}

create_buffer :: proc "contextless" () -> Buffer {
    return Buffer(gl.CreateBuffer())
}

create_named_buffer :: proc "contextless" () -> Buffer {
    return create_buffer()
}

is_buffer :: proc "contextless" (buffer: Buffer) -> bool {
    return gl.IsBuffer(u32(buffer))
}

bind_buffer :: proc "contextless" (target: u32, buffer: Buffer) {
    gl.BindBuffer(target, u32(buffer))
}

bind_buffer_base :: proc "contextless" (target: u32, index: u32, buffer: Buffer) {
    gl.BindBufferBase(target, i32(index), u32(buffer))
}

bind_buffer_range :: proc "contextless" (
    target: u32,
    index: u32,
    buffer: Buffer,
    offset: i32,
    size: i32,
) {
    gl.BindBufferRange(target, i32(index), u32(buffer), int(offset), int(size))
}

bind_vertex_buffer :: proc "contextless" (
    binding_index: u32,
    buffer: Buffer,
    offset: i32,
    stride: i32,
) {
    unimplemented_contextless("bind_vertex_buffer is not supported in WebGL")
}

bind_framebuffer :: proc "contextless" (target: u32, framebuffer: Framebuffer) {
    gl.BindFramebuffer(target, u32(framebuffer))
}

bind_renderbuffer :: proc "contextless" (target: u32, renderbuffer: Renderbuffer) {
    gl.BindRenderbuffer(target, u32(renderbuffer))
}

blit_framebuffer :: proc "contextless" (
    src_x0: i32,
    src_y0: i32,
    src_x1: i32,
    src_y1: i32,
    dst_x0: i32,
    dst_y0: i32,
    dst_x1: i32,
    dst_y1: i32,
    mask: u32,
    filter: u32,
) {
    gl.BlitFramebuffer(
        src_x0,
        src_y0,
        src_x1,
        src_y1,
        dst_x0,
        dst_y0,
        dst_x1,
        dst_y1,
        mask,
        filter,
    )
}

blit_named_framebuffer :: proc "contextless" (
    read_buffer: Framebuffer,
    draw_buffer: Framebuffer,
    src_x0: i32,
    src_y0: i32,
    src_x1: i32,
    src_y1: i32,
    dst_x0: i32,
    dst_y0: i32,
    dst_x1: i32,
    dst_y1: i32,
    mask: u32,
    filter: u32,
) {
    gl.BlitNamedFramebuffer(
        u32(read_buffer),
        u32(draw_buffer),
        src_x0,
        src_y0,
        src_x1,
        src_y1,
        dst_x0,
        dst_y0,
        dst_x1,
        dst_y1,
        mask,
        filter,
    )
}

create_vertex_array :: proc "contextless" () -> VertexArray {
    return VertexArray(gl.CreateVertexArray())
}

create_named_vertex_array :: proc "contextless" () -> VertexArray {
    return create_vertex_array()
}

delete_vertex_array :: proc "contextless" (vertex_array: VertexArray) {
    gl.DeleteVertexArray(u32(vertex_array))
}

bind_vertex_array :: proc "contextless" (vertex_array: VertexArray) {
    gl.BindVertexArray(u32(vertex_array))
}

clear_color :: proc "contextless" (red: f32, green: f32, blue: f32, alpha: f32) {
    gl.ClearColor(red, green, blue, alpha)
}

supports_f64_precision :: proc "contextless" () -> bool {
    return false
}

clear_depth_f64 :: proc "contextless" (depth: f64) {
    gl.ClearDepth(f32(depth))
}

clear_depth_f32 :: proc "contextless" (depth: f32) {
    gl.ClearDepth(depth)
}

clear_depth :: proc "contextless" (depth: f64) {
    clear_depth_f32(f32(depth))
}

clear_stencil :: proc "contextless" (stencil: i32) {
    gl.ClearStencil(stencil)
}

clear :: proc "contextless" (mask: u32) {
    gl.Clear(mask)
}

patch_parameter_i32 :: proc "contextless" (_parameter: u32, _value: i32) {
    unimplemented_contextless("Patch parameter is not supported in WebGL")
}

pixel_store_i32 :: proc "contextless" (parameter: u32, value: i32) {
    gl.PixelStorei(parameter, value)
}

pixel_store_bool :: proc "contextless" (parameter: u32, value: bool) {
    gl.PixelStorei(parameter, i32(value))
}

pixel_store :: proc {
    pixel_store_i32,
    pixel_store_bool,
}

get_frag_data_location :: proc "contextless" (program: Program, name: string) -> i32 {
    return gl.GetFragDataLocation(u32(program), name)
}

bind_frag_data_location :: proc "contextless" (program: Program, color_number: u32, name: string) {
    unimplemented_contextless("bind_frag_data_location is not supported in WebGL")
}

buffer_data_size :: proc "contextless" (target: u32, size: i32, usage: u32) {
    gl.BufferData(target, int(size), nil, usage)
}

named_buffer_data_size :: proc "contextless" (buffer: Buffer, size: i32, usage: u32) {
    gl.NamedBufferData(u32(buffer), int(size), nil, usage)
}

buffer_data_u8_slice :: proc "contextless" (target: u32, data: []u8, usage: u32) {
    gl.BufferData(target, int(len(data)), raw_data(data), usage)
}

named_buffer_data_u8_slice :: proc "contextless" (buffer: Buffer, data: []u8, usage: u32) {
    gl.NamedBufferData(u32(buffer), len(data), raw_data(data), usage)
}

buffer_sub_data_u8_slice :: proc "contextless" (target: u32, offset: i32, src_data: []u8) {
    gl.BufferSubData(target, uintptr(offset), len(src_data), raw_data(src_data))
}

named_buffer_sub_data_u8_slice :: proc "contextless" (
    buffer: Buffer,
    offset: i32,
    src_data: []u8,
) {
    gl.NamedBufferSubData(u32(buffer), int(offset), len(src_data), raw_data(src_data))
}

has_get_buffer_sub_data :: proc "contextless" () -> bool {
    return true
}

get_buffer_binding :: proc "contextless" (target: u32) -> Buffer {
    pname: u32 = ARRAY_BUFFER_BINDING
    if target == ELEMENT_ARRAY_BUFFER {
        pname = ELEMENT_ARRAY_BUFFER_BINDING
    }
    return Buffer(gl.GetParameter(pname))
}

get_buffer_sub_data :: proc "contextless" (target: u32, offset: i32, dst_data: []u8) {
    gl.GetBufferSubData(target, int(offset), dst_data)
}

// Uploads a browser image source into one 2D texture subresource.
external_image_upload_2d :: proc(
    target: u32,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    width: i32,
    height: i32,
    format: u32,
    data_type: u32,
    source_kind: u32,
    selector: string,
) -> bool {
    return gl.TexSubImage2DExternal(
        target,
        level,
        x_offset,
        y_offset,
        width,
        height,
        format,
        data_type,
        source_kind,
        selector,
    )
}

// Uploads a browser image source into one layer of a 2D array texture.
external_image_upload_3d :: proc(
    target: u32,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    z_offset: i32,
    width: i32,
    height: i32,
    depth: i32,
    format: u32,
    data_type: u32,
    source_kind: u32,
    selector: string,
) -> bool {
    return gl.TexSubImage3DExternal(
        target,
        level,
        x_offset,
        y_offset,
        z_offset,
        width,
        height,
        depth,
        format,
        data_type,
        source_kind,
        selector,
    )
}

tex_buffer :: proc "contextless" (target: u32, internal_format: u32, buffer: Buffer) {
    unimplemented_contextless("Texture buffers are not supported in WebGL")
}

buffer_storage :: proc "contextless" (target: u32, size: i32, data: []u8, flags: u32) {
    unimplemented_contextless("Buffer storage is not supported in WebGL")
}

named_buffer_storage :: proc "contextless" (buffer: Buffer, size: i32, data: []u8, flags: u32) {
    unimplemented_contextless("Named buffer storage is not supported in WebGL")
}

check_framebuffer_status :: proc "contextless" (target: u32) -> u32 {
    return gl.CheckFramebufferStatus(target)
}

check_named_framebuffer_status :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
) -> u32 {
    return gl.CheckNamedFramebufferStatus(u32(framebuffer), target)
}

clear_buffer_i32_slice :: proc "contextless" (target: u32, draw_buffer: u32, values: []i32) {
    gl.ClearBufferiv(target, i32(draw_buffer), values)
}

clear_buffer_u32_slice :: proc "contextless" (target: u32, draw_buffer: u32, values: []u32) {
    gl.ClearBufferuiv(target, i32(draw_buffer), values)
}

clear_buffer_f32_slice :: proc "contextless" (target: u32, draw_buffer: u32, values: []f32) {
    gl.ClearBufferfv(target, i32(draw_buffer), values)
}

clear_buffer :: proc {
    clear_buffer_i32_slice,
    clear_buffer_u32_slice,
    clear_buffer_f32_slice,
}

clear_buffer_depth_stencil :: proc "contextless" (
    target: u32,
    draw_buffer: u32,
    depth: f32,
    stencil: i32,
) {
    gl.ClearBufferfi(target, i32(draw_buffer), depth, stencil)
}

clear_named_framebuffer_i32_slice :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
    draw_buffer: u32,
    values: []i32,
) {
    if len(values) == 0 {return}
    gl.ClearNamedFramebufferiv(u32(framebuffer), target, i32(draw_buffer), values)
}

clear_named_framebuffer_u32_slice :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
    draw_buffer: u32,
    values: []u32,
) {
    if len(values) == 0 {return}
    gl.ClearNamedFramebufferuiv(u32(framebuffer), target, i32(draw_buffer), values)
}

clear_named_framebuffer_f32_slice :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
    draw_buffer: u32,
    values: []f32,
) {
    if len(values) == 0 {return}
    gl.ClearNamedFramebufferfv(u32(framebuffer), target, i32(draw_buffer), values)
}

clear_named_framebuffer_depth_stencil :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
    draw_buffer: u32,
    depth: f32,
    stencil: i32,
) {
    gl.ClearNamedFramebufferfi(u32(framebuffer), target, i32(draw_buffer), depth, stencil)
}

client_wait_sync :: proc "contextless" (fence: Fence, flags: u32, timeout: i32) -> u32 {
    return gl.ClientWaitSync(u32(uintptr(fence)), flags, u64(timeout))
}

get_sync_parameter_i32 :: proc "contextless" (fence: Fence, parameter: u32) -> i32 {
    return gl.GetSyncParameterI32(u32(uintptr(fence)), parameter)
}

wait_sync :: proc "contextless" (fence: Fence, flags: u32, timeout: u64) {
    gl.WaitSync(u32(uintptr(fence)), flags, i64(timeout))
}

copy_buffer_sub_data :: proc "contextless" (
    src_target: u32,
    dst_target: u32,
    src_offset: i32,
    dst_offset: i32,
    size: i32,
) {
    gl.CopyBufferSubData(src_target, dst_target, int(src_offset), int(dst_offset), int(size))
}

copy_image_sub_data :: proc "contextless" (
    src_name: Texture,
    src_target: u32,
    src_level: i32,
    src_x: i32,
    src_y: i32,
    src_z: i32,
    dst_name: Texture,
    dst_target: u32,
    dst_level: i32,
    dst_x: i32,
    dst_y: i32,
    dst_z: i32,
    src_width: i32,
    src_height: i32,
    src_depth: i32,
) {
    unimplemented_contextless("copy_image_sub_data is not supported in WebGL")
}

copy_tex_image_2d :: proc "contextless" (
    target: u32,
    level: i32,
    internal_format: u32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    border: i32,
) {
    gl.CopyTexImage2D(target, level, internal_format, x, y, width, height, border)
}

copy_tex_sub_image_1d :: proc "contextless" (
    _target: u32,
    _level: i32,
    _x_offset: i32,
    _x: i32,
    _y: i32,
    _width: i32,
) {
    unimplemented_contextless("1D textures are not supported in WebGL")
}

copy_tex_sub_image_2d :: proc "contextless" (
    target: u32,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) {
    gl.CopyTexSubImage2D(target, level, x_offset, y_offset, x, y, width, height)
}

copy_tex_sub_image_3d :: proc "contextless" (
    target: u32,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    z_offset: i32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) {
    gl.CopyTexSubImage3D(target, level, x_offset, y_offset, z_offset, x, y, width, height)
}

delete_buffer :: proc "contextless" (buffer: Buffer) {
    gl.DeleteBuffer(u32(buffer))
}

delete_framebuffer :: proc "contextless" (framebuffer: Framebuffer) {
    gl.DeleteFramebuffer(u32(framebuffer))
}

delete_query :: proc "contextless" (query: Query) {
    gl.DeleteQuery(u32(query))
}

delete_renderbuffer :: proc "contextless" (renderbuffer: Renderbuffer) {
    gl.DeleteRenderbuffer(u32(renderbuffer))
}

delete_sampler :: proc "contextless" (sampler: Sampler) {
    gl.DeleteSampler(u32(sampler))
}

delete_sync :: proc "contextless" (fence: Fence) {
    gl.DeleteSync(u32(uintptr(fence)))
}

delete_texture :: proc "contextless" (texture: Texture) {
    gl.DeleteTexture(u32(texture))
}

disable :: proc "contextless" (parameter: u32) {
    gl.Disable(parameter)
}

disable_draw_buffer :: proc "contextless" (parameter: u32, draw_buffer: u32) {
    gl.Disablei(parameter, draw_buffer)
}

disable_vertex_attrib_array :: proc "contextless" (index: u32) {
    gl.DisableVertexAttribArray(i32(index))
}

dispatch_compute :: proc "contextless" (groups_x: u32, groups_y: u32, groups_z: u32) {
    unimplemented_contextless("Compute shaders are not supported in WebGL")
}

dispatch_compute_indirect :: proc "contextless" (offset: i32) {
    unimplemented_contextless("Compute shaders are not supported in WebGL")
}

draw_arrays :: proc "contextless" (mode: u32, first: i32, count: i32) {
    gl.DrawArrays(mode, int(first), int(count))
}

draw_arrays_instanced :: proc "contextless" (
    mode: u32,
    first: i32,
    count: i32,
    instance_count: i32,
) {
    gl.DrawArraysInstanced(mode, int(first), int(count), int(instance_count))
}

draw_arrays_instanced_base_instance :: proc "contextless" (
    mode: u32,
    first: i32,
    count: i32,
    instance_count: i32,
    base_instance: u32,
) {
    unimplemented_contextless("draw_arrays_instanced_base_instance is not supported in WebGL")
}

draw_arrays_indirect_offset :: proc "contextless" (mode: u32, offset: i32) {
    unimplemented_contextless("Indirect draw calls are not supported in WebGL")
}

multi_draw_arrays_indirect_offset :: proc "contextless" (
    mode: u32,
    offset: u64,
    draw_count: i32,
) {
    unimplemented_contextless("Multi-draw indirect calls are not supported in WebGL")
}

multi_draw_arrays_indirect_count_offset :: proc "contextless" (
    mode: u32,
    offset: u64,
    count_offset: u64,
    max_count: i32,
) {
    unimplemented_contextless("Multi-draw indirect calls are not supported in WebGL")
}

draw_buffer :: proc "contextless" (draw_buffer: u32) {
    buf := [1]u32{draw_buffer}
    gl.DrawBuffers(buf[:])
}

named_framebuffer_draw_buffer :: proc "contextless" (framebuffer: Framebuffer, draw_buffer: u32) {
    gl.NamedFramebufferDrawBuffer(u32(framebuffer), draw_buffer)
}

draw_buffers :: proc "contextless" (buffers: []u32) {
    gl.DrawBuffers(buffers)
}

named_framebuffer_draw_buffers :: proc "contextless" (framebuffer: Framebuffer, buffers: []u32) {
    gl.NamedFramebufferDrawBuffers(u32(framebuffer), buffers)
}

draw_elements :: proc "contextless" (mode: u32, count: i32, element_type: u32, offset: i32) {
    gl.DrawElements(mode, int(count), element_type, rawptr(uintptr(offset)))
}

draw_elements_base_vertex :: proc "contextless" (
    _mode: u32,
    _count: i32,
    _element_type: u32,
    _offset: i32,
    _base_vertex: i32,
) {
    unimplemented_contextless("draw_elements_base_vertex is not supported in WebGL")
}

draw_elements_instanced :: proc "contextless" (
    mode: u32,
    count: i32,
    element_type: u32,
    offset: i32,
    instance_count: i32,
) {
    gl.DrawElementsInstanced(mode, int(count), element_type, int(offset), int(instance_count))
}

draw_elements_instanced_base_vertex :: proc "contextless" (
    mode: u32,
    count: i32,
    element_type: u32,
    offset: i32,
    instance_count: i32,
    base_vertex: i32,
) {
    unimplemented_contextless("draw_elements_instanced_base_vertex is not supported in WebGL")
}

draw_elements_instanced_base_vertex_base_instance :: proc "contextless" (
    mode: u32,
    count: i32,
    element_type: u32,
    offset: i32,
    instance_count: i32,
    base_vertex: i32,
    base_instance: u32,
) {
    unimplemented_contextless(
        "draw_elements_instanced_base_vertex_base_instance is not supported in WebGL",
    )
}

draw_elements_indirect_offset :: proc "contextless" (mode: u32, element_type: u32, offset: i32) {
    unimplemented_contextless("Indirect draw calls are not supported in WebGL")
}

multi_draw_elements_indirect_offset :: proc "contextless" (
    mode: u32,
    element_type: u32,
    offset: u64,
    draw_count: i32,
) {
    unimplemented_contextless("Multi-draw indirect calls are not supported in WebGL")
}

multi_draw_elements_indirect_count_offset :: proc "contextless" (
    mode: u32,
    element_type: u32,
    offset: u64,
    count_offset: u64,
    max_count: i32,
) {
    unimplemented_contextless("Multi-draw indirect calls are not supported in WebGL")
}

enable :: proc "contextless" (parameter: u32) {
    gl.Enable(parameter)
}

is_enabled :: proc "contextless" (parameter: u32) -> bool {
    return gl.IsEnabled(parameter)
}

enable_draw_buffer :: proc "contextless" (parameter: u32, draw_buffer: u32) {
    gl.Enablei(parameter, draw_buffer)
}

enable_vertex_array_attrib :: proc "contextless" (vao: VertexArray, index: u32) {
    gl.EnableVertexArrayAttrib(u32(vao), index)
}

enable_vertex_attrib_array :: proc "contextless" (index: u32) {
    gl.EnableVertexAttribArray(i32(index))
}

flush :: proc "contextless" () {
    gl.Flush()
}

framebuffer_renderbuffer :: proc "contextless" (
    target: u32,
    attachment: u32,
    renderbuffer_target: u32,
    renderbuffer: Renderbuffer,
) {
    gl.FramebufferRenderbuffer(target, attachment, renderbuffer_target, u32(renderbuffer))
}

framebuffer_texture :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture: Texture,
    level: i32,
) {
    gl.FramebufferTexture2D(target, attachment, TEXTURE_2D, u32(texture), level)
}

framebuffer_texture_1d :: proc "contextless" (
    _target: u32,
    _attachment: u32,
    _texture_target: u32,
    _texture: Texture,
    _level: i32,
) {
    unimplemented_contextless("1D textures are not supported in WebGL")
}

framebuffer_texture_2d :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture_target: u32,
    texture: Texture,
    level: i32,
) {
    gl.FramebufferTexture2D(target, attachment, texture_target, u32(texture), level)
}

framebuffer_texture_2d_multisample :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture_target: u32,
    texture: Texture,
    level: i32,
    samples: i32,
) {
    unimplemented_contextless("Multisample textures are not supported in WebGL")
}

framebuffer_texture_multiview_ovr :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture: Texture,
    level: i32,
    base_view_index: i32,
    num_views: i32,
) {
    gl.FramebufferTextureMultiviewOVR(
        target,
        attachment,
        u32(texture),
        level,
        base_view_index,
        num_views,
    )
}

provoking_vertex :: proc "contextless" (mode: u32) {
    gl.ProvokingVertexWEBGL(mode)
}

framebuffer_texture_3d :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture_target: u32,
    texture: Texture,
    level: i32,
    layer: i32,
) {
    gl.FramebufferTextureLayer(target, attachment, u32(texture), level, layer)
}

framebuffer_texture_layer :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture: Texture,
    level: i32,
    layer: i32,
) {
    gl.FramebufferTextureLayer(target, attachment, u32(texture), level, layer)
}

named_framebuffer_renderbuffer :: proc "contextless" (
    framebuffer: Framebuffer,
    attachment: u32,
    renderbuffer_target: u32,
    renderbuffer: Renderbuffer,
) {
    gl.NamedFramebufferRenderbuffer(
        u32(framebuffer),
        attachment,
        renderbuffer_target,
        u32(renderbuffer),
    )
}

named_framebuffer_texture :: proc "contextless" (
    framebuffer: Framebuffer,
    attachment: u32,
    texture: Texture,
    level: i32,
) {
    gl.NamedFramebufferTexture(u32(framebuffer), attachment, u32(texture), level)
}

named_framebuffer_texture_layer :: proc "contextless" (
    framebuffer: Framebuffer,
    attachment: u32,
    texture: Texture,
    level: i32,
    layer: i32,
) {
    gl.NamedFramebufferTextureLayer(u32(framebuffer), attachment, u32(texture), level, layer)
}

front_face :: proc "contextless" (value: u32) {
    gl.FrontFace(value)
}

get_error :: proc "contextless" () -> u32 {
    return gl.GetError()
}

get_tex_parameter_i32 :: proc "contextless" (target: u32, parameter: u32) -> i32 {
    return gl.GetTexParameterI32(target, parameter)
}

get_tex_parameter_f32 :: proc "contextless" (target: u32, parameter: u32) -> f32 {
    return gl.GetTexParameterF32(target, parameter)
}

get_texture_level_parameter_i32 :: proc "contextless" (
    _texture: Texture,
    _level: i32,
    _parameter: u32,
) -> i32 {
    unimplemented_contextless("Texture level parameters are not supported in WebGL")
}

get_texture_level_parameter_f32 :: proc "contextless" (
    _texture: Texture,
    _level: i32,
    _parameter: u32,
) -> f32 {
    unimplemented_contextless("Texture level parameters are not supported in WebGL")
}

get_tex_level_parameter_i32 :: proc "contextless" (
    _target: u32,
    _level: i32,
    _parameter: u32,
) -> i32 {
    unimplemented_contextless("Texture level parameters are not supported in WebGL")
}

get_tex_level_parameter_f32 :: proc "contextless" (
    _target: u32,
    _level: i32,
    _parameter: u32,
) -> f32 {
    unimplemented_contextless("Texture level parameters are not supported in WebGL")
}

get_buffer_parameter_i32 :: proc "contextless" (target: u32, parameter: u32) -> i32 {
    return i32(gl.GetBufferParameter(target, parameter))
}

get_parameter_bool :: proc "contextless" (parameter: u32) -> bool {
    return gl.GetParameterBool(parameter)
}

get_parameter_bool_array :: proc "contextless" (parameter: u32, out: []bool) {
    gl.GetParameterBoolArray(parameter, out)
}

get_parameter_i32 :: proc "contextless" (parameter: u32) -> i32 {
    return gl.GetParameter(parameter)
}

get_parameter_i32_slice :: proc "contextless" (parameter: u32, out: []i32) {
    gl.GetParameterI32Array(parameter, out)
}

get_parameter_i64 :: proc "contextless" (parameter: u32) -> i64 {
    return i64(gl.GetParameterF64(parameter))
}

get_parameter_i64_slice :: proc "contextless" (parameter: u32, out: []i64) {
    gl.GetParameterI64Array(parameter, out)
}

get_parameter_indexed_i64 :: proc "contextless" (parameter: u32, index: u32) -> i64 {
    return i64(gl.GetIndexedParameterF64(parameter, index))
}

get_parameter_f32 :: proc "contextless" (parameter: u32) -> f32 {
    return gl.GetParameterF32(parameter)
}

get_parameter_f32_slice :: proc "contextless" (parameter: u32, out: []f32) {
    gl.GetParameterF32Array(parameter, out)
}

get_parameter_indexed_i32 :: proc "contextless" (target: u32, index: u32) -> i32 {
    value: i32 = 0
    gl.GetIndexedParameter(target, index, &value)
    return value
}

get_parameter_indexed_string :: proc "contextless" (
    parameter: u32,
    index: u32,
    buf: []u8,
) -> string {
    return gl.GetParameterIndexedString(parameter, index, buf)
}

get_parameter_string :: proc "contextless" (parameter: u32, buf: []u8) -> string {
    return gl.GetParameterString(parameter, buf)
}

get_parameter_buffer :: proc "contextless" (parameter: u32) -> Buffer {
    return Buffer(gl.GetParameterBuffer(parameter))
}

get_parameter_framebuffer :: proc "contextless" (parameter: u32) -> Framebuffer {
    return Framebuffer(gl.GetParameterFramebuffer(parameter))
}

get_parameter_program :: proc "contextless" (parameter: u32) -> Program {
    return Program(gl.GetParameterProgram(parameter))
}

get_parameter_renderbuffer :: proc "contextless" (parameter: u32) -> Renderbuffer {
    return Renderbuffer(gl.GetParameterRenderbuffer(parameter))
}

get_parameter_sampler :: proc "contextless" (parameter: u32) -> Sampler {
    return Sampler(gl.GetParameterSampler(parameter))
}

get_parameter_texture :: proc "contextless" (parameter: u32) -> Texture {
    return Texture(gl.GetParameterTexture(parameter))
}

get_parameter_transform_feedback :: proc "contextless" (parameter: u32) -> TransformFeedback {
    return TransformFeedback(gl.GetParameterTransformFeedback(parameter))
}

get_parameter_vertex_array :: proc "contextless" (parameter: u32) -> VertexArray {
    return VertexArray(gl.GetParameterVertexArray(parameter))
}

get_framebuffer_parameter_i32 :: proc "contextless" (_target: u32, _parameter: u32) -> i32 {
    unimplemented_contextless("Get framebuffer parameter is not supported in WebGL")
}

get_renderbuffer_parameter_i32 :: proc "contextless" (target: u32, parameter: u32) -> i32 {
    return gl.GetRenderbufferParameterI32(target, parameter)
}

get_named_framebuffer_parameter_i32 :: proc "contextless" (
    _framebuffer: Framebuffer,
    _parameter: u32,
) -> i32 {
    unimplemented_contextless("Named framebuffer parameter queries are not supported in WebGL")
}

get_framebuffer_attachment_parameter_i32 :: proc "contextless" (
    target: u32,
    attachment: u32,
    parameter: u32,
) -> i32 {
    return gl.GetFramebufferAttachmentParameterI32(target, attachment, parameter)
}

get_named_framebuffer_attachment_parameter_i32 :: proc "contextless" (
    framebuffer: Framebuffer,
    attachment: u32,
    parameter: u32,
) -> i32 {
    return gl.GetNamedFramebufferAttachmentParameterI32(u32(framebuffer), attachment, parameter)
}

get_uniform_location :: proc "contextless" (program: Program, name: string) -> i32 {
    return gl.GetUniformLocation(u32(program), name)
}

get_attrib_location :: proc "contextless" (program: Program, name: string) -> i32 {
    return gl.GetAttribLocation(u32(program), name)
}

bind_attrib_location :: proc "contextless" (program: Program, index: u32, name: string) {
    gl.BindAttribLocation(u32(program), i32(index), name)
}

get_active_attributes :: proc "contextless" (program: Program) -> u32 {
    count := gl.GetProgramParameter(u32(program), ACTIVE_ATTRIBUTES)
    if count < 0 {return 0}
    return u32(count)
}

get_active_attribute :: proc "contextless" (
    program: Program,
    index: u32,
    name_buf: []u8,
) -> ActiveAttribute {
    info: ActiveAttribute
    if len(name_buf) == 0 {return info}
    ginfo := gl.GetActiveAttribBuf(u32(program), index, name_buf)
    info.size = i32(ginfo.size)
    info.atype = ginfo.type
    info.name = ginfo.name
    return info
}

get_sync_status :: proc "contextless" (fence: Fence) -> u32 {
    return u32(gl.GetSyncParameterI32(u32(uintptr(fence)), SYNC_STATUS))
}

is_sync :: proc "contextless" (fence: Fence) -> bool {
    return gl.IsSync(u32(uintptr(fence)))
}

renderbuffer_storage :: proc "contextless" (
    target: u32,
    internal_format: u32,
    width: i32,
    height: i32,
) {
    gl.RenderbufferStorage(target, internal_format, width, height)
}

renderbuffer_storage_multisample :: proc "contextless" (
    target: u32,
    samples: i32,
    internal_format: u32,
    width: i32,
    height: i32,
) {
    gl.RenderbufferStorageMultisample(target, samples, internal_format, width, height)
}

sampler_parameter_f32 :: proc "contextless" (sampler: Sampler, name: u32, value: f32) {
    gl.SamplerParameterf(u32(sampler), name, value)
}

sampler_parameter_f32_slice :: proc "contextless" (sampler: Sampler, name: u32, value: []f32) {
    if len(value) == 0 {return}
    gl.SamplerParameterfv(u32(sampler), name, value)
}

sampler_parameter_i32 :: proc "contextless" (sampler: Sampler, name: u32, value: i32) {
    gl.SamplerParameteri(u32(sampler), name, value)
}

get_sampler_parameter_i32 :: proc "contextless" (sampler: Sampler, name: u32) -> i32 {
    return gl.GetSamplerParameterI32(u32(sampler), name)
}

get_sampler_parameter_f32 :: proc "contextless" (sampler: Sampler, name: u32) -> f32 {
    return gl.GetSamplerParameterF32(u32(sampler), name)
}

get_sampler_parameter_f32_slice :: proc "contextless" (sampler: Sampler, name: u32, out: []f32) {
    if len(out) == 0 {return}
    gl.GetSamplerParameterF32Array(u32(sampler), name, out)
}

generate_mipmap :: proc "contextless" (target: u32) {
    gl.GenerateMipmap(target)
}

generate_texture_mipmap :: proc "contextless" (texture: Texture) {
    unimplemented_contextless("generate_texture_mipmap is not supported in WebGL")
}

tex_image_1d :: proc "contextless" (
    _target: u32,
    _level: i32,
    _internal_format: i32,
    _width: i32,
    _border: i32,
    _format: u32,
    _type: u32,
    _pixels: PixelUnpackData,
) {
    unimplemented_contextless("1D textures are not supported in WebGL")
}

compressed_tex_image_1d :: proc "contextless" (
    _target: u32,
    _level: i32,
    _internal_format: i32,
    _width: i32,
    _border: i32,
    _image_size: i32,
    _pixels: []u8,
) {
    unimplemented_contextless("1D textures are not supported in WebGL")
}

tex_image_2d :: proc "contextless" (
    target: u32,
    level: i32,
    internal_format: i32,
    width: i32,
    height: i32,
    border: i32,
    format: u32,
    type: u32,
    pixels: PixelUnpackData,
) {
    size: int
    ptr: rawptr
    switch p in pixels {
    case []u8:
        size = len(p)
        ptr = raw_data(p)
    case BufferOffset:
        size = int(p)
        ptr = nil
    }
    gl.TexImage2D(
        target,
        level,
        u32(internal_format),
        width,
        height,
        border,
        format,
        type,
        size,
        ptr,
    )
}

tex_image_2d_multisample :: proc "contextless" (
    _target: u32,
    _samples: i32,
    _internal_format: i32,
    _width: i32,
    _height: i32,
    _fixed_sample_locations: bool,
) {
    unimplemented_contextless("Multisample textures are not supported in WebGL")
}

compressed_tex_image_2d :: proc "contextless" (
    target: u32,
    level: i32,
    internal_format: i32,
    width: i32,
    height: i32,
    border: i32,
    image_size: i32,
    pixels: []u8,
) {
    gl.CompressedTexImage2D(
        target,
        level,
        u32(internal_format),
        width,
        height,
        border,
        int(image_size),
        raw_data(pixels),
    )
}

tex_image_3d :: proc "contextless" (
    target: u32,
    level: i32,
    internal_format: i32,
    width: i32,
    height: i32,
    depth: i32,
    border: i32,
    format: u32,
    type: u32,
    pixels: PixelUnpackData,
) {
    size: int
    ptr: rawptr
    switch p in pixels {
    case []u8:
        size = len(p)
        ptr = raw_data(p)
    case BufferOffset:
        size = int(p)
        ptr = nil
    }
    gl.TexImage3D(
        target,
        level,
        u32(internal_format),
        width,
        height,
        depth,
        border,
        format,
        type,
        size,
        ptr,
    )
}

compressed_tex_image_3d :: proc "contextless" (
    target: u32,
    level: i32,
    internal_format: i32,
    width: i32,
    height: i32,
    depth: i32,
    border: i32,
    image_size: i32,
    pixels: []u8,
) {
    gl.CompressedTexImage3D(
        target,
        level,
        u32(internal_format),
        width,
        height,
        depth,
        border,
        int(image_size),
        raw_data(pixels),
    )
}

tex_storage_1d :: proc "contextless" (
    _target: u32,
    _levels: i32,
    _internal_format: u32,
    _width: i32,
) {
    unimplemented_contextless("1D textures are not supported in WebGL")
}

tex_storage_2d :: proc "contextless" (
    target: u32,
    levels: i32,
    internal_format: u32,
    width: i32,
    height: i32,
) {
    gl.TexStorage2D(target, levels, internal_format, width, height)
}

texture_storage_2d :: proc "contextless" (
    _texture: Texture,
    _levels: i32,
    _internal_format: u32,
    _width: i32,
    _height: i32,
) {
    unimplemented_contextless("texture_storage_2d is not supported in WebGL")
}

tex_storage_2d_multisample :: proc "contextless" (
    _target: u32,
    _samples: i32,
    _internal_format: u32,
    _width: i32,
    _height: i32,
    _fixed_sample_locations: bool,
) {
    unimplemented_contextless("Multisample textures are not supported in WebGL")
}

tex_storage_3d :: proc "contextless" (
    target: u32,
    levels: i32,
    internal_format: u32,
    width: i32,
    height: i32,
    depth: i32,
) {
    gl.TexStorage3D(target, levels, internal_format, width, height, depth)
}

get_uniform_i32 :: proc "contextless" (program: Program, location: i32, v: []i32) {
    if location < 0 || len(v) == 0 {return}
    gl.GetUniformI32(u32(program), location, v)
}

get_uniform_u32 :: proc "contextless" (program: Program, location: i32, v: []u32) {
    if location < 0 || len(v) == 0 {return}
    gl.GetUniformU32(u32(program), location, v)
}

get_uniform_f32 :: proc "contextless" (program: Program, location: i32, v: []f32) {
    if location < 0 || len(v) == 0 {return}
    gl.GetUniformF32(u32(program), location, v)
}

uniform_1_i32 :: proc "contextless" (location: i32, x: i32) {
    if location < 0 {return}
    gl.Uniform1i(location, x)
}

uniform_2_i32 :: proc "contextless" (location: i32, x: i32, y: i32) {
    if location < 0 {return}
    gl.Uniform2i(location, x, y)
}

uniform_3_i32 :: proc "contextless" (location: i32, x: i32, y: i32, z: i32) {
    if location < 0 {return}
    gl.Uniform3i(location, x, y, z)
}

uniform_4_i32 :: proc "contextless" (location: i32, x: i32, y: i32, z: i32, w: i32) {
    if location < 0 {return}
    gl.Uniform4i(location, x, y, z, w)
}

uniform_1_i32_slice :: proc "contextless" (location: i32, v: []i32) {
    if location < 0 || len(v) < 1 {return}
    gl.Uniform1iv_raw(location, i32(len(v)), raw_data(v))
}

uniform_2_i32_slice :: proc "contextless" (location: i32, v: []i32) {
    if location < 0 || len(v) < 2 {return}
    gl.Uniform2iv_raw(location, i32(len(v) / 2), raw_data(v))
}

uniform_3_i32_slice :: proc "contextless" (location: i32, v: []i32) {
    if location < 0 || len(v) < 3 {return}
    gl.Uniform3iv_raw(location, i32(len(v) / 3), raw_data(v))
}

uniform_4_i32_slice :: proc "contextless" (location: i32, v: []i32) {
    if location < 0 || len(v) < 4 {return}
    gl.Uniform4iv_raw(location, i32(len(v) / 4), raw_data(v))
}

uniform_1_u32 :: proc "contextless" (location: i32, x: u32) {
    if location < 0 {return}
    gl.Uniform1ui(location, x)
}

uniform_2_u32 :: proc "contextless" (location: i32, x: u32, y: u32) {
    if location < 0 {return}
    gl.Uniform2ui(location, x, y)
}

uniform_3_u32 :: proc "contextless" (location: i32, x: u32, y: u32, z: u32) {
    if location < 0 {return}
    gl.Uniform3ui(location, x, y, z)
}

uniform_4_u32 :: proc "contextless" (location: i32, x: u32, y: u32, z: u32, w: u32) {
    if location < 0 {return}
    gl.Uniform4ui(location, x, y, z, w)
}

uniform_1_u32_slice :: proc "contextless" (location: i32, v: []u32) {
    if location < 0 || len(v) < 1 {return}
    gl.Uniform1uiv_raw(location, i32(len(v)), raw_data(v))
}

uniform_2_u32_slice :: proc "contextless" (location: i32, v: []u32) {
    if location < 0 || len(v) < 2 {return}
    gl.Uniform2uiv_raw(location, i32(len(v) / 2), raw_data(v))
}

uniform_3_u32_slice :: proc "contextless" (location: i32, v: []u32) {
    if location < 0 || len(v) < 3 {return}
    gl.Uniform3uiv_raw(location, i32(len(v) / 3), raw_data(v))
}

uniform_4_u32_slice :: proc "contextless" (location: i32, v: []u32) {
    if location < 0 || len(v) < 4 {return}
    gl.Uniform4uiv_raw(location, i32(len(v) / 4), raw_data(v))
}

uniform_1_f32 :: proc "contextless" (location: i32, x: f32) {
    if location < 0 {return}
    gl.Uniform1f(location, x)
}

uniform_2_f32 :: proc "contextless" (location: i32, x: f32, y: f32) {
    if location < 0 {return}
    gl.Uniform2f(location, x, y)
}

uniform_3_f32 :: proc "contextless" (location: i32, x: f32, y: f32, z: f32) {
    if location < 0 {return}
    gl.Uniform3f(location, x, y, z)
}

uniform_4_f32 :: proc "contextless" (location: i32, x: f32, y: f32, z: f32, w: f32) {
    if location < 0 {return}
    gl.Uniform4f(location, x, y, z, w)
}

uniform_1_f32_slice :: proc "contextless" (location: i32, v: []f32) {
    if location < 0 || len(v) < 1 {return}
    gl.Uniform1fv_raw(location, i32(len(v)), raw_data(v))
}

uniform_2_f32_slice :: proc "contextless" (location: i32, v: []f32) {
    if location < 0 || len(v) < 2 {return}
    gl.Uniform2fv_raw(location, i32(len(v) / 2), raw_data(v))
}

uniform_3_f32_slice :: proc "contextless" (location: i32, v: []f32) {
    if location < 0 || len(v) < 3 {return}
    gl.Uniform3fv_raw(location, i32(len(v) / 3), raw_data(v))
}

uniform_4_f32_slice :: proc "contextless" (location: i32, v: []f32) {
    if location < 0 || len(v) < 4 {return}
    gl.Uniform4fv_raw(location, i32(len(v) / 4), raw_data(v))
}

uniform_matrix_2_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 4 {return}
    gl.UniformMatrix2fv_raw(location, transpose, raw_data(v), i32(len(v) / 4))
}

uniform_matrix_2x3_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 6 {return}
    gl.UniformMatrix2x3fv_raw(location, transpose, raw_data(v), i32(len(v) / 6))
}

uniform_matrix_2x4_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 8 {return}
    gl.UniformMatrix2x4fv_raw(location, transpose, raw_data(v), i32(len(v) / 8))
}

uniform_matrix_3x2_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 6 {return}
    gl.UniformMatrix3x2fv_raw(location, transpose, raw_data(v), i32(len(v) / 6))
}

uniform_matrix_3_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 9 {return}
    gl.UniformMatrix3fv_raw(location, transpose, raw_data(v), i32(len(v) / 9))
}

uniform_matrix_3x4_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 12 {return}
    gl.UniformMatrix3x4fv_raw(location, transpose, raw_data(v), i32(len(v) / 12))
}

uniform_matrix_4x2_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 8 {return}
    gl.UniformMatrix4x2fv_raw(location, transpose, raw_data(v), i32(len(v) / 8))
}

uniform_matrix_4x3_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 12 {return}
    gl.UniformMatrix4x3fv_raw(location, transpose, raw_data(v), i32(len(v) / 12))
}

uniform_matrix_4_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 16 {return}
    gl.UniformMatrix4fv_raw(location, transpose, raw_data(v), i32(len(v) / 16))
}

unmap_buffer :: proc "contextless" (_target: u32) {
    unimplemented_contextless("Buffer mapping is not supported in WebGL")
}

cull_face :: proc "contextless" (value: u32) {
    gl.CullFace(value)
}

color_mask :: proc "contextless" (red: bool, green: bool, blue: bool, alpha: bool) {
    gl.ColorMask(red, green, blue, alpha)
}

color_mask_draw_buffer :: proc "contextless" (
    draw_buffer: u32,
    red: bool,
    green: bool,
    blue: bool,
    alpha: bool,
) {
    gl.ColorMaski(draw_buffer, red, green, blue, alpha)
}

depth_mask :: proc "contextless" (value: bool) {
    gl.DepthMask(value)
}

blend_color :: proc "contextless" (red: f32, green: f32, blue: f32, alpha: f32) {
    gl.BlendColor(red, green, blue, alpha)
}

line_width :: proc "contextless" (width: f32) {
    gl.LineWidth(width)
}

map_buffer_range :: proc "contextless" (
    target: u32,
    offset: i32,
    length: i32,
    access: u32,
) -> rawptr {
    unimplemented_contextless("Buffer mapping is not supported in WebGL")
}

flush_mapped_buffer_range :: proc "contextless" (target: u32, offset: i32, length: i32) {
    unimplemented_contextless("Buffer mapping is not supported in WebGL")
}

invalidate_buffer_sub_data :: proc "contextless" (_target: u32, _offset: i32, _length: i32) {
    unimplemented_contextless("invalidate_buffer_sub_data is not supported in WebGL")
}

invalidate_framebuffer :: proc "contextless" (target: u32, attachments: []u32) {
    gl.InvalidateFramebuffer(target, attachments)
}

invalidate_sub_framebuffer :: proc "contextless" (
    target: u32,
    attachments: []u32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) {
    gl.InvalidateSubFramebuffer(target, attachments, x, y, width, height)
}

polygon_offset :: proc "contextless" (factor: f32, units: f32) {
    gl.PolygonOffset(factor, units)
}

polygon_offset_clamp :: proc "contextless" (factor: f32, units: f32, clamp: f32) {
    gl.PolygonOffsetClampEXT(factor, units, clamp)
}

polygon_mode :: proc "contextless" (face: u32, mode: u32) {
    if mode != FILL {
        unimplemented_contextless("Polygon mode other than FILL is not supported in WebGL")
    }
}

finish :: proc "contextless" () {
    gl.Finish()
}

bind_texture :: proc "contextless" (target: u32, texture: Texture) {
    gl.BindTexture(target, u32(texture))
}

bind_texture_unit :: proc "contextless" (unit: u32, texture: Texture) {
    unimplemented_contextless("bind_texture_unit is not supported in WebGL")
}

bind_sampler :: proc "contextless" (unit: u32, sampler: Sampler) {
    gl.BindSampler(unit, u32(sampler))
}

active_texture :: proc "contextless" (unit: u32) {
    gl.ActiveTexture(unit)
}

fence_sync :: proc "contextless" (condition: u32, flags: u32) -> Fence {
    return Fence(uintptr(gl.FenceSync(condition, flags)))
}

tex_parameter_f32 :: proc "contextless" (target: u32, parameter: u32, value: f32) {
    gl.TexParameterf(target, parameter, value)
}

tex_parameter_i32 :: proc "contextless" (target: u32, parameter: u32, value: i32) {
    gl.TexParameteri(target, parameter, value)
}

texture_parameter_i32 :: proc "contextless" (_texture: Texture, _parameter: u32, _value: i32) {
    unimplemented_contextless("texture_parameter_i32 is not supported in WebGL")
}

tex_parameter_f32_slice :: proc "contextless" (target: u32, parameter: u32, values: []f32) {
    gl.TexParameterfv(target, parameter, values)
}

tex_parameter_i32_slice :: proc "contextless" (target: u32, parameter: u32, values: []i32) {
    gl.TexParameteriv(target, parameter, values)
}

tex_sub_image_1d :: proc "contextless" (
    _target: u32,
    _level: i32,
    _x_offset: i32,
    _width: i32,
    _format: u32,
    _type: u32,
    _pixels: PixelUnpackData,
) {
    unimplemented_contextless("1D textures are not supported in WebGL")
}

tex_sub_image_2d :: proc "contextless" (
    target: u32,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    width: i32,
    height: i32,
    format: u32,
    type: u32,
    pixels: PixelUnpackData,
) {
    size: int
    ptr: rawptr
    switch p in pixels {
    case []u8:
        size = len(p)
        ptr = raw_data(p)
    case BufferOffset:
        size = int(p)
        ptr = nil
    }
    gl.TexSubImage2D(target, level, x_offset, y_offset, width, height, format, type, size, ptr)
}

texture_sub_image_2d :: proc "contextless" (
    _texture: Texture,
    _level: i32,
    _x_offset: i32,
    _y_offset: i32,
    _width: i32,
    _height: i32,
    _format: u32,
    _type: u32,
    _pixels: PixelUnpackData,
) {
    unimplemented_contextless("texture_sub_image_2d is not supported in WebGL")
}

texture_sub_image_3d :: proc "contextless" (
    _texture: Texture,
    _level: i32,
    _x_offset: i32,
    _y_offset: i32,
    _z_offset: i32,
    _width: i32,
    _height: i32,
    _depth: i32,
    _format: u32,
    _ty: u32,
    _pixels: PixelUnpackData,
) {
    unimplemented_contextless("texture_sub_image_3d is not supported in WebGL")
}

compressed_tex_sub_image_2d :: proc "contextless" (
    target: u32,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    width: i32,
    height: i32,
    format: u32,
    pixels: CompressedPixelUnpackData,
) {
    image_size: int
    ptr: rawptr
    switch p in pixels {
    case []u8:
        image_size = len(p)
        ptr = raw_data(p)
    case BufferRange:
        image_size = int(p.end - p.start)
        ptr = rawptr(uintptr(p.start))
    }
    gl.CompressedTexSubImage2D(
        target,
        level,
        x_offset,
        y_offset,
        width,
        height,
        format,
        image_size,
        ptr,
    )
}

tex_sub_image_3d :: proc "contextless" (
    target: u32,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    z_offset: i32,
    width: i32,
    height: i32,
    depth: i32,
    format: u32,
    type: u32,
    pixels: PixelUnpackData,
) {
    size: int
    ptr: rawptr
    switch p in pixels {
    case []u8:
        size = len(p)
        ptr = raw_data(p)
    case BufferOffset:
        size = int(p)
        ptr = nil
    }
    gl.TexSubImage3D(
        target,
        level,
        x_offset,
        y_offset,
        z_offset,
        width,
        height,
        depth,
        format,
        type,
        size,
        ptr,
    )
}

compressed_tex_sub_image_3d :: proc "contextless" (
    target: u32,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    z_offset: i32,
    width: i32,
    height: i32,
    depth: i32,
    format: u32,
    pixels: CompressedPixelUnpackData,
) {
    image_size: int
    ptr: rawptr
    switch p in pixels {
    case []u8:
        image_size = len(p)
        ptr = raw_data(p)
    case BufferRange:
        image_size = int(p.end - p.start)
        ptr = rawptr(uintptr(p.start))
    }
    gl.CompressedTexSubImage3D(
        target,
        level,
        x_offset,
        y_offset,
        z_offset,
        width,
        height,
        depth,
        format,
        image_size,
        ptr,
    )
}

depth_func :: proc "contextless" (func: u32) {
    gl.DepthFunc(func)
}

depth_range_f32 :: proc "contextless" (near: f32, far: f32) {
    gl.DepthRange(near, far)
}

depth_range_f64 :: proc "contextless" (near: f64, far: f64) {
    gl.DepthRange(f32(near), f32(far))
}

depth_range :: proc "contextless" (near: f64, far: f64) {
    depth_range_f32(f32(near), f32(far))
}

depth_range_f64_slice :: proc "contextless" (_first: u32, _count: i32, _values: [][2]f64) {
    unimplemented_contextless("depth_range_f64_slice is not supported in WebGL")
}

scissor :: proc "contextless" (x: i32, y: i32, width: i32, height: i32) {
    gl.Scissor(x, y, width, height)
}

scissor_slice :: proc "contextless" (_first: u32, _count: i32, _scissors: [][4]i32) {
    unimplemented_contextless("scissor_slice is not supported in WebGL")
}

vertex_array_attrib_binding_f32 :: proc "contextless" (
    _vao: VertexArray,
    _index: u32,
    _binding_index: u32,
) {
    unimplemented_contextless("vertex_array_attrib_binding_f32 is not supported in WebGL")
}

vertex_array_attrib_format_f32 :: proc "contextless" (
    _vao: VertexArray,
    _index: u32,
    _size: i32,
    _data_type: u32,
    _normalized: bool,
    _relative_offset: u32,
) {
    unimplemented_contextless("vertex_array_attrib_format_f32 is not supported in WebGL")
}

vertex_array_attrib_format_i32 :: proc "contextless" (
    _vao: VertexArray,
    _index: u32,
    _size: i32,
    _data_type: u32,
    _relative_offset: u32,
) {
    unimplemented_contextless("vertex_array_attrib_format_i32 is not supported in WebGL")
}

vertex_array_attrib_format_f64 :: proc "contextless" (
    _vao: VertexArray,
    _index: u32,
    _size: i32,
    _data_type: u32,
    _relative_offset: u32,
) {
    unimplemented_contextless("vertex_array_attrib_format_f64 is not supported in WebGL")
}

vertex_array_element_buffer :: proc "contextless" (_vao: VertexArray, _buffer: Buffer) {
    unimplemented_contextless("vertex_array_element_buffer is not supported in WebGL")
}

vertex_array_vertex_buffer :: proc "contextless" (
    _vao: VertexArray,
    _binding_index: u32,
    _buffer: Buffer,
    _offset: i32,
    _stride: i32,
) {
    unimplemented_contextless("vertex_array_vertex_buffer is not supported in WebGL")
}

vertex_attrib_divisor :: proc "contextless" (index: u32, divisor: u32) {
    gl.VertexAttribDivisor(index, divisor)
}

get_vertex_attrib_parameter_f32_slice :: proc "contextless" (
    index: u32,
    pname: u32,
    result: []f32,
) {
    gl.GetVertexAttribF32(i32(index), pname, result)
}

vertex_attrib_pointer :: proc "contextless" (
    index: u32,
    size: i32,
    data_type: u32,
    normalized: bool,
    stride: i32,
    offset: i32,
) {
    gl.VertexAttribPointer(
        i32(index),
        int(size),
        data_type,
        normalized,
        int(stride),
        uintptr(offset),
    )
}

vertex_attrib_pointer_i32 :: proc "contextless" (
    index: u32,
    size: i32,
    data_type: u32,
    stride: i32,
    offset: i32,
) {
    gl.VertexAttribIPointer(i32(index), int(size), data_type, int(stride), uintptr(offset))
}

vertex_attrib_pointer_f64 :: proc "contextless" (
    _index: u32,
    _size: i32,
    _data_type: u32,
    _stride: i32,
    _offset: i32,
) {
    unimplemented_contextless("64-bit vertex attributes are not supported in WebGL")
}

vertex_attrib_format_f32 :: proc "contextless" (
    _index: u32,
    _size: i32,
    _data_type: u32,
    _normalized: bool,
    _relative_offset: u32,
) {
    unimplemented_contextless("Vertex attrib format is not supported in WebGL")
}

vertex_attrib_format_i32 :: proc "contextless" (
    _index: u32,
    _size: i32,
    _data_type: u32,
    _relative_offset: u32,
) {
    unimplemented_contextless("Vertex attrib format is not supported in WebGL")
}

vertex_attrib_format_f64 :: proc "contextless" (
    _index: u32,
    _size: i32,
    _data_type: u32,
    _relative_offset: u32,
) {
    unimplemented_contextless("Vertex attrib format is not supported in WebGL")
}

vertex_attrib_1_f32 :: proc "contextless" (index: u32, x: f32) {
    gl.VertexAttrib1f(i32(index), x)
}

vertex_attrib_2_f32 :: proc "contextless" (index: u32, x: f32, y: f32) {
    gl.VertexAttrib2f(i32(index), x, y)
}

vertex_attrib_3_f32 :: proc "contextless" (index: u32, x: f32, y: f32, z: f32) {
    gl.VertexAttrib3f(i32(index), x, y, z)
}

vertex_attrib_4_f32 :: proc "contextless" (index: u32, x: f32, y: f32, z: f32, w: f32) {
    gl.VertexAttrib4f(i32(index), x, y, z, w)
}

vertex_attrib_4_i32 :: proc "contextless" (index: u32, x: i32, y: i32, z: i32, w: i32) {
    gl.VertexAttribI4i(i32(index), x, y, z, w)
}

vertex_attrib_4_u32 :: proc "contextless" (index: u32, x: u32, y: u32, z: u32, w: u32) {
    gl.VertexAttribI4ui(i32(index), x, y, z, w)
}

vertex_attrib_1_f32_slice :: proc "contextless" (index: u32, v: []f32) {
    if len(v) < 1 {return}
    gl.VertexAttrib1f(i32(index), v[0])
}

vertex_attrib_2_f32_slice :: proc "contextless" (index: u32, v: []f32) {
    if len(v) < 2 {return}
    gl.VertexAttrib2f(i32(index), v[0], v[1])
}

vertex_attrib_3_f32_slice :: proc "contextless" (index: u32, v: []f32) {
    if len(v) < 3 {return}
    gl.VertexAttrib3f(i32(index), v[0], v[1], v[2])
}

vertex_attrib_4_f32_slice :: proc "contextless" (index: u32, v: []f32) {
    if len(v) < 4 {return}
    gl.VertexAttrib4f(i32(index), v[0], v[1], v[2], v[3])
}

vertex_attrib_binding :: proc "contextless" (attrib_index: u32, binding_index: u32) {
    unimplemented_contextless("Vertex attrib binding is not supported in WebGL")
}

vertex_binding_divisor :: proc "contextless" (binding_index: u32, divisor: u32) {
    unimplemented_contextless("Vertex binding divisor is not supported in WebGL")
}

viewport :: proc "contextless" (x: i32, y: i32, width: i32, height: i32) {
    gl.Viewport(x, y, width, height)
}

viewport_f32_slice :: proc "contextless" (_first: u32, _count: i32, _values: [4]f32) {
    unimplemented_contextless("viewport_f32_slice is not supported in WebGL")
}

blend_func :: proc "contextless" (src: u32, dst: u32) {
    gl.BlendFunc(src, dst)
}

blend_func_draw_buffer :: proc "contextless" (draw_buffer: u32, src: u32, dst: u32) {
    gl.BlendFunci(draw_buffer, src, dst)
}

blend_func_separate :: proc "contextless" (
    src_rgb: u32,
    dst_rgb: u32,
    src_alpha: u32,
    dst_alpha: u32,
) {
    gl.BlendFuncSeparate(src_rgb, dst_rgb, src_alpha, dst_alpha)
}

blend_func_separate_draw_buffer :: proc "contextless" (
    draw_buffer: u32,
    src_rgb: u32,
    dst_rgb: u32,
    src_alpha: u32,
    dst_alpha: u32,
) {
    gl.BlendFuncSeparatei(draw_buffer, src_rgb, dst_rgb, src_alpha, dst_alpha)
}

blend_equation :: proc "contextless" (mode: u32) {
    gl.BlendEquation(mode)
}

blend_equation_draw_buffer :: proc "contextless" (draw_buffer: u32, mode: u32) {
    gl.BlendEquationi(draw_buffer, mode)
}

blend_equation_separate :: proc "contextless" (mode_rgb: u32, mode_alpha: u32) {
    gl.BlendEquationSeparate(mode_rgb, mode_alpha)
}

blend_equation_separate_draw_buffer :: proc "contextless" (
    draw_buffer: u32,
    mode_rgb: u32,
    mode_alpha: u32,
) {
    gl.BlendEquationSeparatei(draw_buffer, mode_rgb, mode_alpha)
}

stencil_func :: proc "contextless" (func: u32, reference: i32, mask: u32) {
    gl.StencilFunc(func, reference, mask)
}

stencil_func_separate :: proc "contextless" (face: u32, func: u32, reference: i32, mask: u32) {
    gl.StencilFuncSeparate(face, func, reference, mask)
}

stencil_mask :: proc "contextless" (mask: u32) {
    gl.StencilMask(mask)
}

stencil_mask_separate :: proc "contextless" (face: u32, mask: u32) {
    gl.StencilMaskSeparate(face, mask)
}

stencil_op :: proc "contextless" (stencil_fail: u32, depth_fail: u32, pass: u32) {
    gl.StencilOp(stencil_fail, depth_fail, pass)
}

stencil_op_separate :: proc "contextless" (
    face: u32,
    stencil_fail: u32,
    depth_fail: u32,
    pass: u32,
) {
    gl.StencilOpSeparate(face, stencil_fail, depth_fail, pass)
}

debug_message_control :: proc "contextless" (
    _source: u32,
    _msg_type: u32,
    _severity: u32,
    _ids: []u32,
    _enabled: bool,
) {
    unimplemented_contextless("WebGL does not support the KHR_debug extension")
}

debug_message_insert :: proc "contextless" (
    _source: u32,
    _msg_type: u32,
    _id: u32,
    _severity: u32,
    _message: string,
) {
    unimplemented_contextless("WebGL does not support the KHR_debug extension")
}

debug_message_callback :: proc "contextless" (callback: debug_proc_t, userParam: rawptr) {
    unimplemented_contextless("WebGL does not support the KHR_debug extension")
}

get_debug_message_log :: proc(
    count: u32,
    allocator: runtime.Allocator,
) -> []DebugMessageLogEntry {
    unimplemented("WebGL does not support the KHR_debug extension")
}

push_debug_group :: proc "contextless" (_source: u32, _id: u32, _message: string) {
    unimplemented_contextless("WebGL does not support the KHR_debug extension")
}

pop_debug_group :: proc "contextless" () {
    unimplemented_contextless("WebGL does not support the KHR_debug extension")
}

object_label :: proc "contextless" (
    #any_int identifier: u32,
    name: u32,
    label: string,
    loc := #caller_location,
) {
    unimplemented_contextless("WebGL does not support the KHR_debug extension", loc = loc)
}

get_object_label :: proc "contextless" (_identifier: u32, _name: u32, _buf: []u8) -> string {
    unimplemented_contextless("WebGL does not support the KHR_debug extension")
}

object_ptr_label :: proc "contextless" (_sync: Fence, _label: string) {
    unimplemented_contextless("WebGL does not support the KHR_debug extension")
}

get_object_ptr_label :: proc "contextless" (_sync: Fence, _buf: []u8) -> string {
    unimplemented_contextless("WebGL does not support the KHR_debug extension")
}

get_uniform_block_index :: proc "contextless" (program: Program, name: string) -> u32 {
    idx := gl.GetUniformBlockIndex(u32(program), name)
    return u32(idx)
}

get_uniform_indices :: proc(program: Program, names: []string, out: []u32) -> []u32 {
    n := min(len(names), len(out))
    if n == 0 {return out[:0]}
    gl.GetUniformIndices(u32(program), names[:n], out[:n])
    return out[:n]
}

uniform_block_binding :: proc "contextless" (program: Program, index: u32, binding: u32) {
    gl.UniformBlockBinding(u32(program), i32(index), i32(binding))
}

get_shader_storage_block_index :: proc "contextless" (_program: Program, _name: string) -> u32 {
    unimplemented_contextless("Shader storage buffers are not supported in WebGL")
}

shader_storage_block_binding :: proc "contextless" (
    _program: Program,
    _index: u32,
    _binding: u32,
) {
    unimplemented_contextless("Shader storage buffers are not supported in WebGL")
}

read_buffer :: proc "contextless" (src: u32) {
    gl.ReadBuffer(src)
}

named_framebuffer_read_buffer :: proc "contextless" (framebuffer: Framebuffer, src: u32) {
    gl.NamedFramebufferReadBuffer(u32(framebuffer), src)
}

read_pixels :: proc "contextless" (
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    format: u32,
    gltype: u32,
    pixels: PixelPackData,
) {
    size: int
    ptr: rawptr
    switch p in pixels {
    case []u8:
        size = len(p)
        ptr = raw_data(p)
    case BufferOffset:
        size = int(p)
        ptr = nil
    }
    gl.ReadnPixels(x, y, width, height, format, gltype, size, ptr)
}

texture_storage_3d :: proc "contextless" (
    _texture: Texture,
    _levels: i32,
    _internal_format: u32,
    _width: i32,
    _height: i32,
    _depth: i32,
) {
    unimplemented_contextless("texture_storage_3d is not supported in WebGL")
}

begin_query :: proc "contextless" (target: u32, query: Query) {
    gl.BeginQuery(target, u32(query))
}

end_query :: proc "contextless" (target: u32) {
    gl.EndQuery(target)
}

get_query :: proc "contextless" (target: u32, pname: u32) -> u32 {
    return gl.GetQuery(target, pname)
}

query_counter :: proc "contextless" (query: Query, target: u32) {
    if !gl.QueryCounter(u32(query), target) {
        unimplemented_contextless("Timer queries require EXT_disjoint_timer_query_webgl2")
    }
}

get_query_parameter_u32 :: proc "contextless" (query: Query, parameter: u32) -> u32 {
    return u32(gl.GetQueryParameter(u32(query), parameter))
}

get_query_parameter_u64 :: proc "contextless" (query: Query, parameter: u32) -> u64 {
    return u64(gl.GetQueryParameter(u32(query), parameter))
}

get_query_parameter_u64_with_offset :: proc "contextless" (
    query: Query,
    parameter: u32,
    offset: u64,
) {
    unimplemented_contextless("Query buffers are not supported")
}

create_transform_feedback :: proc "contextless" () -> TransformFeedback {
    return TransformFeedback(gl.CreateTransformFeedback())
}

is_transform_feedback :: proc "contextless" (transform_feedback: TransformFeedback) -> bool {
    return gl.IsTransformFeedback(u32(transform_feedback))
}

delete_transform_feedback :: proc "contextless" (transform_feedback: TransformFeedback) {
    gl.DeleteTransformFeedback(u32(transform_feedback))
}

bind_transform_feedback :: proc "contextless" (
    target: u32,
    transform_feedback: TransformFeedback,
) {
    gl.BindTransformFeedback(target, u32(transform_feedback))
}

begin_transform_feedback :: proc "contextless" (primitive_mode: u32) {
    gl.BeginTransformFeedback(primitive_mode)
}

end_transform_feedback :: proc "contextless" () {
    gl.EndTransformFeedback()
}

pause_transform_feedback :: proc "contextless" () {
    gl.PauseTransformFeedback()
}

resume_transform_feedback :: proc "contextless" () {
    gl.ResumeTransformFeedback()
}

transform_feedback_varyings :: proc(program: Program, varyings: []string, buffer_mode: u32) {
    gl.TransformFeedbackVaryings(u32(program), varyings, buffer_mode)
}

get_transform_feedback_varying :: proc "contextless" (
    program: Program,
    index: u32,
    name_buf: []u8,
) -> ActiveTransformFeedback {
    info: ActiveTransformFeedback
    if len(name_buf) == 0 {return info}
    info.name = gl.GetTransformFeedbackVaryingBuf(
        u32(program),
        index,
        name_buf,
        &info.size,
        &info.tftype,
    )
    return info
}

memory_barrier :: proc "contextless" (_barriers: u32) {
    unimplemented_contextless("Memory barriers are not supported in WebGL")
}

memory_barrier_by_region :: proc "contextless" (_barriers: u32) {
    unimplemented_contextless("Memory barriers are not supported in WebGL")
}

bind_image_texture :: proc "contextless" (
    _unit: u32,
    _texture: Texture,
    _level: i32,
    _layered: bool,
    _layer: i32,
    _access: u32,
    _format: u32,
) {
    unimplemented_contextless("Image load/store is not supported in WebGL")
}

get_active_uniform_block_parameter_i32 :: proc "contextless" (
    program: Program,
    uniform_block_index: u32,
    parameter: u32,
) -> i32 {
    value: [1]i32
    gl.GetActiveUniformBlockParameter(u32(program), i32(uniform_block_index), parameter, value[:])
    return value[0]
}

get_active_uniform_block_parameter_i32_slice :: proc "contextless" (
    program: Program,
    uniform_block_index: u32,
    parameter: u32,
    out: []i32,
) {
    if len(out) == 0 {return}
    gl.GetActiveUniformBlockParameter(u32(program), i32(uniform_block_index), parameter, out)
}

get_active_uniform_block_name :: proc "contextless" (
    program: Program,
    uniform_block_index: u32,
    name_buf: []u8,
) -> string {
    if len(name_buf) == 0 {return ""}
    return gl.GetActiveUniformBlockNameBuf(u32(program), i32(uniform_block_index), name_buf)
}

max_shader_compiler_threads :: proc "contextless" (_count: u32) {
    // WebGL doesn't use this
}

hint :: proc "contextless" (target: u32, mode: u32) {
    gl.Hint(target, mode)
}

sample_coverage :: proc "contextless" (value: f32, invert: bool) {
    gl.SampleCoverage(value, invert)
}

get_internal_format_i32_slice :: proc "contextless" (
    target: u32,
    internal_format: u32,
    pname: u32,
    result: []i32,
) {
    if len(result) == 0 {return}
    gl.GetInternalFormatParameter(target, internal_format, pname, result)
}
