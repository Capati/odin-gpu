#+build !js
package gl

// Core
import "base:runtime"
import "core:mem"
import "core:strings"

// Vendor
import gl "vendor:OpenGL"

Set_Proc_Address_Type :: gl.Set_Proc_Address_Type

// -----------------------------------------------------------------------------
// Missing functions
// -----------------------------------------------------------------------------

glGenQueriesEXT: proc "c" (n: i32, ids: [^]u32)
glDeleteQueriesEXT: proc "c" (n: i32, ids: [^]u32)
glBeginQueryEXT: proc "c" (target: u32, id: u32)
glEndQueryEXT: proc "c" (target: u32)
glGetQueryObjectuivEXT: proc "c" (id: u32, pname: u32, params: [^]u32)
glGetQueryObjectui64vEXT: proc "c" (id: u32, pname: u32, params: [^]u64)
glGenVertexArraysAPPLE: proc "c" (n: i32, arrays: [^]u32)
glGenVertexArraysOES: proc "c" (n: i32, arrays: [^]u32)
glBindVertexArrayAPPLE: proc "c" (array: u32)
glBindVertexArrayOES: proc "c" (array: u32)
glDeleteVertexArraysOES: proc "c" (n: i32, arrays: [^]u32)
glDeleteVertexArraysAPPLE: proc "c" (n: i32, arrays: [^]u32)

glObjectLabelKHR: proc "c" (identifier: u32, name: u32, length: i32, label: cstring)
glGetObjectLabelKHR: proc "c" (
    identifier: u32,
    name: u32,
    bufSize: i32,
    length: ^i32,
    label: [^]u8,
)
glObjectPtrLabelKHR: proc "c" (ptr: rawptr, length: i32, label: cstring)
glGetObjectPtrLabelKHR: proc "c" (ptr: rawptr, bufSize: i32, length: ^i32, label: [^]u8)
glDebugMessageCallbackKHR: proc "c" (callback: debug_proc_t, user_param: rawptr)
glDebugMessageControlKHR: proc "c" (
    source: u32,
    msg_type: u32,
    severity: u32,
    count: i32,
    ids: [^]u32,
    enabled: bool,
)
glDebugMessageInsertKHR: proc "c" (
    source: u32,
    msg_type: u32,
    id: u32,
    severity: u32,
    length: i32,
    message: cstring,
)
glGetDebugMessageLogKHR: proc "c" (
    count: u32,
    buf_size: i32,
    sources: [^]u32,
    types: [^]u32,
    ids: [^]u32,
    severities: [^]u32,
    lengths: [^]i32,
    message_log: [^]u8,
) -> u32
glPushDebugGroupKHR: proc "c" (source: u32, id: u32, length: i32, message: cstring)
glPopDebugGroupKHR: proc "c" ()

glBufferStorageEXT: proc "c" (target: u32, size: int, data: rawptr, flags: u32)

glFramebufferTexture2DMultisampleEXT: proc "c" (
    target: u32,
    attachment: u32,
    textarget: u32,
    texture: u32,
    level: i32,
    samples: i32,
)

glQueryCounterEXT: proc "c" (id: u32, target: u32)
glMaxShaderCompilerThreadsARB: proc "c" (count: u32)
glMaxShaderCompilerThreadsKHR: proc "c" (count: u32)
glPolygonOffsetClampEXT: proc "c" (factor, units, clamp: f32)
glFramebufferTextureMultiviewOVR: proc "c" (
    target: u32,
    attachment: u32,
    texture: u32,
    level: i32,
    base_view_index: i32,
    num_views: i32,
)
glTexStorage1D: proc "c" (
    target: u32,
    levels: i32,
    internal_format: u32,
    width: i32,
)
glTexStorage2D: proc "c" (
    target: u32,
    levels: i32,
    internal_format: u32,
    width: i32,
    height: i32,
)
glTexStorage3D: proc "c" (
    target: u32,
    levels: i32,
    internal_format: u32,
    width: i32,
    height: i32,
    depth: i32,
)

// Multi-draw entry points are resolved explicitly so they work both from core
// versions and from ARB extensions on older contexts.
Multi_Draw_Arrays_Indirect_Proc :: #type proc "c" (
    mode: u32,
    indirect: rawptr,
    drawcount: i32,
    stride: i32,
)
Multi_Draw_Elements_Indirect_Proc :: #type proc "c" (
    mode: u32,
    element_type: u32,
    indirect: rawptr,
    drawcount: i32,
    stride: i32,
)
Multi_Draw_Arrays_Indirect_Count_Proc :: #type proc "c" (
    mode: u32,
    indirect: rawptr,
    drawcount: int,
    maxdrawcount: i32,
    stride: i32,
)
Multi_Draw_Elements_Indirect_Count_Proc :: #type proc "c" (
    mode: u32,
    element_type: u32,
    indirect: rawptr,
    drawcount: int,
    maxdrawcount: i32,
    stride: i32,
)

@(private = "file")
impl_multi_draw_arrays_indirect: Multi_Draw_Arrays_Indirect_Proc
@(private = "file")
impl_multi_draw_elements_indirect: Multi_Draw_Elements_Indirect_Proc
@(private = "file")
impl_multi_draw_arrays_indirect_count: Multi_Draw_Arrays_Indirect_Count_Proc
@(private = "file")
impl_multi_draw_elements_indirect_count: Multi_Draw_Elements_Indirect_Count_Proc

// Load EXT and KHR function pointers missing from the bindings.
load_ext_khr_functions :: proc(set_proc_address: gl.Set_Proc_Address_Type) {
    set_proc_address(&glBeginQueryEXT, "glBeginQueryEXT")
    set_proc_address(&glEndQueryEXT, "glEndQueryEXT")
    set_proc_address(&glGetQueryObjectuivEXT, "glGetQueryObjectuivEXT")
    set_proc_address(&glGetQueryObjectui64vEXT, "glGetQueryObjectui64vEXT")
    set_proc_address(&glBindVertexArrayAPPLE, "glBindVertexArrayAPPLE")
    set_proc_address(&glBindVertexArrayOES, "glBindVertexArrayOES")
    set_proc_address(&glDebugMessageCallbackKHR, "glDebugMessageCallbackKHR")
    set_proc_address(&glDebugMessageControlKHR, "glDebugMessageControlKHR")
    set_proc_address(&glDebugMessageInsertKHR, "glDebugMessageInsertKHR")
    set_proc_address(&glGetDebugMessageLogKHR, "glGetDebugMessageLogKHR")
    set_proc_address(&glPushDebugGroupKHR, "glPushDebugGroupKHR")
    set_proc_address(&glPopDebugGroupKHR, "glPopDebugGroupKHR")
    set_proc_address(&glDeleteQueriesEXT, "glDeleteQueriesEXT")
    set_proc_address(&glDeleteVertexArraysAPPLE, "glDeleteVertexArraysAPPLE")
    set_proc_address(&glDeleteVertexArraysOES, "glDeleteVertexArraysOES")
    set_proc_address(&glFramebufferTexture2DMultisampleEXT, "glFramebufferTexture2DMultisampleEXT")
    set_proc_address(&glGenQueriesEXT, "glGenQueriesEXT")
    set_proc_address(&glGenVertexArraysAPPLE, "glGenVertexArraysAPPLE")
    set_proc_address(&glGenVertexArraysOES, "glGenVertexArraysOES")
    set_proc_address(&glObjectLabelKHR, "glObjectLabelKHR")
    set_proc_address(&glGetObjectLabelKHR, "glGetObjectLabelKHR")
    set_proc_address(&glObjectPtrLabelKHR, "glObjectPtrLabelKHR")
    set_proc_address(&glGetObjectPtrLabelKHR, "glGetObjectPtrLabelKHR")
    set_proc_address(&glQueryCounterEXT, "glQueryCounterEXT")
    set_proc_address(&glBufferStorageEXT, "glBufferStorageEXT")
    set_proc_address(&glMaxShaderCompilerThreadsARB, "glMaxShaderCompilerThreadsARB")
    set_proc_address(&glMaxShaderCompilerThreadsKHR, "glMaxShaderCompilerThreadsKHR")
    set_proc_address(&glPolygonOffsetClampEXT, "glPolygonOffsetClampEXT")
    set_proc_address(&glFramebufferTextureMultiviewOVR, "glFramebufferTextureMultiviewOVR")
    // `ARB_texture_storage` / OpenGL 4.2 entry points missing from a 3.3 load.
    set_proc_address(&glTexStorage1D, "glTexStorage1D")
    set_proc_address(&glTexStorage2D, "glTexStorage2D")
    set_proc_address(&glTexStorage3D, "glTexStorage3D")
    // Multi-draw indirect (4.3 / ARB_multi_draw_indirect) and counted variants
    // (4.6 / ARB_indirect_parameters); loaded regardless of context version.
    set_proc_address(&impl_multi_draw_arrays_indirect, "glMultiDrawArraysIndirect")
    set_proc_address(&impl_multi_draw_elements_indirect, "glMultiDrawElementsIndirect")
    set_proc_address(
        &impl_multi_draw_arrays_indirect_count,
        "glMultiDrawArraysIndirectCount",
    )
    set_proc_address(
        &impl_multi_draw_elements_indirect_count,
        "glMultiDrawElementsIndirectCount",
    )
    // Some drivers expose KHR_debug through the ARB entry points only.
    if glDebugMessageCallbackKHR == nil {
        set_proc_address(&glDebugMessageCallbackKHR, "glDebugMessageCallbackARB")
    }
}

// -----------------------------------------------------------------------------
// Context
// -----------------------------------------------------------------------------

init_context :: proc(
    major, minor: int,
    set_proc_address: gl.Set_Proc_Address_Type,
    loc := #caller_location,
    is_es := false,
) -> (
    ok: bool,
) {
    if set_proc_address == nil {
        return false
    }
    if is_es {
        gl.load_gles_up_to(major, minor, set_proc_address)
    } else {
        gl.load_up_to(major, minor, set_proc_address)
    }
    load_ext_khr_functions(set_proc_address)

    if gl.impl_GetString == nil {
        return false
    }

    ctx.allocator = runtime.default_allocator()

    version_cstr := gl.GetString(gl.VERSION)
    if version_cstr == nil {
        return false
    }
    ctx.version, _ = version_parse(string(version_cstr), ctx.allocator)
    if ctx.version.major == 0 {
        return false
    }

    // Initialize an arena allocator with enough space to clone the supported
    // extensions strings.
    ctx.arena_buf = make([]byte, 256 * mem.Kilobyte, ctx.allocator)
    defer if !ok {delete(ctx.arena_buf)}
    mem.arena_init(&ctx.arena, ctx.arena_buf)

    ctx.extensions = make(ExtensionSet, ctx.allocator)
    defer if !ok {delete(ctx.extensions)}

    buf_allocator := mem.arena_allocator(&ctx.arena)
    if version_at_least(ctx.version, 3, 0) && gl.impl_GetStringi != nil {
        num_extensions: i32
        gl.GetIntegerv(gl.NUM_EXTENSIONS, &num_extensions)
        for i in 0 ..< num_extensions {
            ext_cstr := gl.GetStringi(gl.EXTENSIONS, u32(i))
            if ext_cstr != nil {
                ext := strings.clone_from_cstring(ext_cstr, buf_allocator)
                ctx.extensions[ext] = {}
            }
        }
    } else {
        // GL < 3.0 / GLES 2.0 exposes a single space separated extension string.
        ext_cstr := gl.GetString(gl.EXTENSIONS)
        if ext_cstr != nil {
            for ext in strings.fields(string(ext_cstr), context.temp_allocator) {
                if len(ext) == 0 {
                    continue
                }
                ctx.extensions[strings.clone(ext, buf_allocator)] = {}
            }
        }
    }

    return true
}

deinit_context :: proc() {
    context.allocator = ctx.allocator
    delete(ctx.extensions)
    delete(ctx.arena_buf)
}

supports_vertex_attrib_binding :: proc "contextless" () -> bool {
    return gl.impl_BindVertexBuffer != nil &&
           gl.impl_VertexAttribFormat != nil &&
           gl.impl_VertexAttribIFormat != nil &&
           gl.impl_VertexAttribBinding != nil &&
           gl.impl_VertexBindingDivisor != nil
}

supports_debug :: proc "contextless" () -> bool {
    if "GL_KHR_debug" in ctx.extensions {
        return true
    } else if ctx.version.is_embedded {
        // GL ES >= 3.2
        return version_at_least(ctx.version, 3, 2)
    } else {
        // GL >= 4.3
        return version_at_least(ctx.version, 4, 3)
    }
}

compressed_texture_astc_supports_ldr_profile :: proc "contextless" () -> bool {
    return(
        "GL_KHR_texture_compression_astc_ldr" in ctx.extensions ||
        "GL_OES_texture_compression_astc" in ctx.extensions \
    )
}

compressed_texture_astc_supports_hdr_profile :: proc "contextless" () -> bool {
    return "GL_KHR_texture_compression_astc_hdr" in ctx.extensions
}

// -----------------------------------------------------------------------------
// API
// -----------------------------------------------------------------------------

create_framebuffer :: proc "contextless" () -> Framebuffer {
    name: u32 = 0
    gl.GenFramebuffers(1, &name)
    return Framebuffer(name)
}

create_named_framebuffer :: proc "contextless" () -> Framebuffer {
    name: u32 = 0
    if gl.impl_CreateFramebuffers != nil {
        gl.CreateFramebuffers(1, &name)
    } else {
        gl.GenFramebuffers(1, &name)
    }
    return Framebuffer(name)
}

is_framebuffer :: proc "contextless" (framebuffer: Framebuffer) -> bool {
    return gl.IsFramebuffer(u32(framebuffer))
}

create_query :: proc "contextless" () -> Query {
    name: u32 = 0
    if gl.impl_GenQueries != nil {
        gl.GenQueries(1, &name)
    } else if glGenQueriesEXT != nil {
        glGenQueriesEXT(1, &name)
    } else {
        unimplemented_contextless("Query objects are not supported by this GL context")
    }
    return Query(name)
}

create_renderbuffer :: proc "contextless" () -> Renderbuffer {
    name: u32 = 0
    gl.GenRenderbuffers(1, &name)
    return Renderbuffer(name)
}

is_renderbuffer :: proc "contextless" (renderbuffer: Renderbuffer) -> bool {
    return gl.IsRenderbuffer(u32(renderbuffer))
}

create_sampler :: proc "contextless" () -> Sampler {
    name: u32 = 0
    if gl.impl_GenSamplers != nil {
        gl.GenSamplers(1, &name)
    } else {
        unimplemented_contextless("Sampler objects are not supported by this GL context")
    }
    return Sampler(name)
}

create_shader :: proc "contextless" (shader_type: u32) -> Shader {
    return Shader(gl.CreateShader(shader_type))
}

is_shader :: proc "contextless" (shader: Shader) -> bool {
    return gl.IsShader(u32(shader))
}

create_texture :: proc "contextless" () -> Texture {
    name: u32 = 0
    gl.GenTextures(1, &name)
    return Texture(name)
}

create_named_texture :: proc "contextless" (target: u32) -> Texture {
    name: u32 = 0
    if gl.impl_CreateTextures != nil {
        gl.CreateTextures(target, 1, &name)
    } else {
        gl.GenTextures(1, &name)
    }
    return Texture(name)
}

is_texture :: proc "contextless" (texture: Texture) -> bool {
    return gl.IsTexture(u32(texture))
}

delete_shader :: proc "contextless" (shader: Shader) {
    gl.DeleteShader(u32(shader))
}

shader_source :: proc "contextless" (shader: Shader, source: string) {
    length := i32(len(source))
    shader_source := cstring(raw_data(source))
    gl.ShaderSource(u32(shader), 1, &shader_source, &length)
}

compile_shader :: proc "contextless" (shader: Shader) {
    gl.CompileShader(u32(shader))
}

get_shader_completion_status :: proc "contextless" (shader: Shader) -> bool {
    status: i32
    gl.GetShaderiv(u32(shader), COMPLETION_STATUS, &status)
    return status == 1
}

get_shader_compile_status :: proc "contextless" (shader: Shader) -> bool {
    status: i32
    gl.GetShaderiv(u32(shader), COMPILE_STATUS, &status)
    return status == 1
}

get_shader_info_log :: proc "contextless" (shader: Shader, buf: []u8) -> string {
    if len(buf) == 0 {
        return ""
    }
    length: i32
    gl.GetShaderiv(u32(shader), INFO_LOG_LENGTH, &length)
    if length <= 0 {
        return ""
    }
    buf_size := length
    if buf_size > i32(len(buf)) {
        buf_size = i32(len(buf))
    }
    written: i32
    gl.GetShaderInfoLog(u32(shader), buf_size, &written, raw_data(buf))
    n := int(written)
    if n < 0 {n = 0}
    if n > len(buf) {n = len(buf)}
    for i in 0 ..< n {
        if buf[i] == 0 {
            n = i
            break
        }
    }
    return string(buf[:n])
}

get_shader_precision_format :: proc "contextless" (
    shader_type: u32,
    precision_mode: u32,
) -> ShaderPrecisionFormat {
    if gl.impl_GetShaderPrecisionFormat != nil {
        range: [2]i32
        precision: i32
        gl.GetShaderPrecisionFormat(shader_type, precision_mode, raw_data(range[:]), &precision)
        if range[1] != 0 {
            return {
                range_min = range[0],
                range_max = range[1],
                precision = precision,
            }
        }
    }
    return {}
}

get_tex_image :: proc "contextless" (
    target: u32,
    level: i32,
    format: u32,
    type: u32,
    pixels: PixelPackData,
) {
    if gl.impl_GetTexImage == nil {
        unimplemented_contextless("get_tex_image is not supported by this GL context")
    }
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.GetTexImage(target, level, format, type, ptr)
}

create_program :: proc() -> Program {
    return Program(gl.CreateProgram())
}

is_program :: proc(program: Program) -> bool {
    return gl.IsProgram(u32(program))
}

delete_program :: proc(program: Program) {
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
    status: i32
    gl.GetProgramiv(u32(program), COMPLETION_STATUS, &status)
    return status == 1
}

get_program_link_status :: proc "contextless" (program: Program) -> bool {
    status: i32
    gl.GetProgramiv(u32(program), LINK_STATUS, &status)
    return status == 1
}

get_program_validate_status :: proc "contextless" (program: Program) -> bool {
    status: i32
    gl.GetProgramiv(u32(program), VALIDATE_STATUS, &status)
    return status == 1
}

get_program_parameter_i32 :: proc "contextless" (program: Program, parameter: u32) -> i32 {
    value: i32
    gl.GetProgramiv(u32(program), parameter, &value)
    return value
}

get_program_info_log :: proc "contextless" (program: Program, buf: []u8) -> string {
    if len(buf) == 0 {
        return ""
    }
    length: i32
    gl.GetProgramiv(u32(program), INFO_LOG_LENGTH, &length)
    if length <= 0 {
        return ""
    }
    buf_size := length
    if buf_size > i32(len(buf)) {
        buf_size = i32(len(buf))
    }
    written: i32
    gl.GetProgramInfoLog(u32(program), buf_size, &written, raw_data(buf))
    n := int(written)
    if n < 0 {n = 0}
    if n > len(buf) {n = len(buf)}
    for i in 0 ..< n {
        if buf[i] == 0 {
            n = i
            break
        }
    }
    return string(buf[:n])
}

get_program_resource_i32_alloc :: proc(
    program: u32,
    interface: u32,
    index: u32,
    properties: []u32,
    allocator: runtime.Allocator,
) -> []i32 {
    if gl.impl_GetProgramResourceiv == nil || len(properties) == 0 {
        return nil
    }
    // query the number of output parameters first
    length: i32
    gl.GetProgramResourceiv(
        program,
        interface,
        index,
        i32(len(properties)),
        raw_data(properties),
        0,
        &length,
        nil,
    )
    if length <= 0 {
        return nil
    }
    // get the parameter values
    params := make([]i32, int(length), allocator)
    gl.GetProgramResourceiv(
        program,
        interface,
        index,
        i32(len(properties)),
        raw_data(properties),
        length,
        &length,
        raw_data(params),
    )
    n := int(length)
    if n < 0 {n = 0}
    if n > len(params) {n = len(params)}
    return params[:n]
}

get_program_resource_i32_buf :: proc "contextless" (
    program: u32,
    interface: u32,
    index: u32,
    properties: []u32,
    buf: []i32,
) -> []i32 {
    if gl.impl_GetProgramResourceiv == nil || len(properties) == 0 || len(buf) == 0 {
        return buf[:0]
    }
    length: i32
    gl.GetProgramResourceiv(
        program,
        interface,
        index,
        i32(len(properties)),
        raw_data(properties),
        0,
        &length,
        nil,
    )
    if length <= 0 {
        return buf[:0]
    }
    buf_size := i32(len(buf))
    gl.GetProgramResourceiv(
        program,
        interface,
        index,
        i32(len(properties)),
        raw_data(properties),
        buf_size,
        &length,
        raw_data(buf),
    )
    n := int(length)
    if n < 0 {n = 0}
    if n > len(buf) {n = len(buf)}
    return buf[:n]
}

get_program_resource_i32 :: proc {
    get_program_resource_i32_alloc,
    get_program_resource_i32_buf,
}

// Program-uniform entry points are DSA-style (GL 4.1 / GLES 3.1). Emulate them
// by temporarily switching the active program when they are unavailable.
@(private)
program_uniform_i32_scalar :: proc "contextless" (
    program: Program,
    location: i32,
    x, y, z, w: i32,
    dim: int,
) {
    if location < 0 {return}
    if dim == 1 && gl.impl_ProgramUniform1i != nil {
        gl.ProgramUniform1i(u32(program), location, x); return
    }
    if dim == 2 && gl.impl_ProgramUniform2i != nil {
        gl.ProgramUniform2i(u32(program), location, x, y); return
    }
    if dim == 3 && gl.impl_ProgramUniform3i != nil {
        gl.ProgramUniform3i(u32(program), location, x, y, z); return
    }
    if dim == 4 && gl.impl_ProgramUniform4i != nil {
        gl.ProgramUniform4i(u32(program), location, x, y, z, w); return
    }
    prev := current_program
    gl.UseProgram(u32(program))
    switch dim {
    case 1:
        gl.Uniform1i(location, x)
    case 2:
        gl.Uniform2i(location, x, y)
    case 3:
        gl.Uniform3i(location, x, y, z)
    case 4:
        gl.Uniform4i(location, x, y, z, w)
    }
    gl.UseProgram(prev)
}

@(private)
program_uniform_i32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    v: []i32,
    dim: int,
) {
    if location < 0 || len(v) < dim {return}
    count := i32(len(v) / dim)
    if dim == 1 && gl.impl_ProgramUniform1iv != nil {
        gl.ProgramUniform1iv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 2 && gl.impl_ProgramUniform2iv != nil {
        gl.ProgramUniform2iv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 3 && gl.impl_ProgramUniform3iv != nil {
        gl.ProgramUniform3iv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 4 && gl.impl_ProgramUniform4iv != nil {
        gl.ProgramUniform4iv(u32(program), location, count, raw_data(v)); return
    }
    prev := current_program
    gl.UseProgram(u32(program))
    switch dim {
    case 1:
        gl.Uniform1iv(location, count, raw_data(v))
    case 2:
        gl.Uniform2iv(location, count, raw_data(v))
    case 3:
        gl.Uniform3iv(location, count, raw_data(v))
    case 4:
        gl.Uniform4iv(location, count, raw_data(v))
    }
    gl.UseProgram(prev)
}

@(private)
program_uniform_u32_scalar :: proc "contextless" (
    program: Program,
    location: i32,
    x, y, z, w: u32,
    dim: int,
) {
    if location < 0 {return}
    if dim == 1 && gl.impl_ProgramUniform1ui != nil {
        gl.ProgramUniform1ui(u32(program), location, x); return
    }
    if dim == 2 && gl.impl_ProgramUniform2ui != nil {
        gl.ProgramUniform2ui(u32(program), location, x, y); return
    }
    if dim == 3 && gl.impl_ProgramUniform3ui != nil {
        gl.ProgramUniform3ui(u32(program), location, x, y, z); return
    }
    if dim == 4 && gl.impl_ProgramUniform4ui != nil {
        gl.ProgramUniform4ui(u32(program), location, x, y, z, w); return
    }
    prev := current_program
    gl.UseProgram(u32(program))
    switch dim {
    case 1:
        gl.Uniform1ui(location, x)
    case 2:
        gl.Uniform2ui(location, x, y)
    case 3:
        gl.Uniform3ui(location, x, y, z)
    case 4:
        gl.Uniform4ui(location, x, y, z, w)
    }
    gl.UseProgram(prev)
}

@(private)
program_uniform_u32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    v: []u32,
    dim: int,
) {
    if location < 0 || len(v) < dim {return}
    count := i32(len(v) / dim)
    if dim == 1 && gl.impl_ProgramUniform1uiv != nil {
        gl.ProgramUniform1uiv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 2 && gl.impl_ProgramUniform2uiv != nil {
        gl.ProgramUniform2uiv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 3 && gl.impl_ProgramUniform3uiv != nil {
        gl.ProgramUniform3uiv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 4 && gl.impl_ProgramUniform4uiv != nil {
        gl.ProgramUniform4uiv(u32(program), location, count, raw_data(v)); return
    }
    prev := current_program
    gl.UseProgram(u32(program))
    switch dim {
    case 1:
        gl.Uniform1uiv(location, count, raw_data(v))
    case 2:
        gl.Uniform2uiv(location, count, raw_data(v))
    case 3:
        gl.Uniform3uiv(location, count, raw_data(v))
    case 4:
        gl.Uniform4uiv(location, count, raw_data(v))
    }
    gl.UseProgram(prev)
}

@(private)
program_uniform_f32_scalar :: proc "contextless" (
    program: Program,
    location: i32,
    x, y, z, w: f32,
    dim: int,
) {
    if location < 0 {return}
    if dim == 1 && gl.impl_ProgramUniform1f != nil {
        gl.ProgramUniform1f(u32(program), location, x); return
    }
    if dim == 2 && gl.impl_ProgramUniform2f != nil {
        gl.ProgramUniform2f(u32(program), location, x, y); return
    }
    if dim == 3 && gl.impl_ProgramUniform3f != nil {
        gl.ProgramUniform3f(u32(program), location, x, y, z); return
    }
    if dim == 4 && gl.impl_ProgramUniform4f != nil {
        gl.ProgramUniform4f(u32(program), location, x, y, z, w); return
    }
    prev := current_program
    gl.UseProgram(u32(program))
    switch dim {
    case 1:
        gl.Uniform1f(location, x)
    case 2:
        gl.Uniform2f(location, x, y)
    case 3:
        gl.Uniform3f(location, x, y, z)
    case 4:
        gl.Uniform4f(location, x, y, z, w)
    }
    gl.UseProgram(prev)
}

@(private)
program_uniform_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    v: []f32,
    dim: int,
) {
    if location < 0 || len(v) < dim {return}
    count := i32(len(v) / dim)
    if dim == 1 && gl.impl_ProgramUniform1fv != nil {
        gl.ProgramUniform1fv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 2 && gl.impl_ProgramUniform2fv != nil {
        gl.ProgramUniform2fv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 3 && gl.impl_ProgramUniform3fv != nil {
        gl.ProgramUniform3fv(u32(program), location, count, raw_data(v)); return
    }
    if dim == 4 && gl.impl_ProgramUniform4fv != nil {
        gl.ProgramUniform4fv(u32(program), location, count, raw_data(v)); return
    }
    prev := current_program
    gl.UseProgram(u32(program))
    switch dim {
    case 1:
        gl.Uniform1fv(location, count, raw_data(v))
    case 2:
        gl.Uniform2fv(location, count, raw_data(v))
    case 3:
        gl.Uniform3fv(location, count, raw_data(v))
    case 4:
        gl.Uniform4fv(location, count, raw_data(v))
    }
    gl.UseProgram(prev)
}

program_uniform_1_i32 :: proc "contextless" (program: Program, location: i32, x: i32) {
    program_uniform_i32_scalar(program, location, x, 0, 0, 0, 1)
}

program_uniform_2_i32 :: proc "contextless" (program: Program, location: i32, x: i32, y: i32) {
    program_uniform_i32_scalar(program, location, x, y, 0, 0, 2)
}

program_uniform_3_i32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: i32,
    y: i32,
    z: i32,
) {
    program_uniform_i32_scalar(program, location, x, y, z, 0, 3)
}

program_uniform_4_i32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: i32,
    y: i32,
    z: i32,
    w: i32,
) {
    program_uniform_i32_scalar(program, location, x, y, z, w, 4)
}

program_uniform_1_i32_slice :: proc "contextless" (program: Program, location: i32, v: []i32) {
    program_uniform_i32_slice(program, location, v, 1)
}

program_uniform_2_i32_slice :: proc "contextless" (program: Program, location: i32, v: []i32) {
    program_uniform_i32_slice(program, location, v, 2)
}

program_uniform_3_i32_slice :: proc "contextless" (program: Program, location: i32, v: []i32) {
    program_uniform_i32_slice(program, location, v, 3)
}

program_uniform_4_i32_slice :: proc "contextless" (program: Program, location: i32, v: []i32) {
    program_uniform_i32_slice(program, location, v, 4)
}

program_uniform_1_u32 :: proc "contextless" (program: Program, location: i32, x: u32) {
    program_uniform_u32_scalar(program, location, x, 0, 0, 0, 1)
}

program_uniform_2_u32 :: proc "contextless" (program: Program, location: i32, x: u32, y: u32) {
    program_uniform_u32_scalar(program, location, x, y, 0, 0, 2)
}

program_uniform_3_u32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: u32,
    y: u32,
    z: u32,
) {
    program_uniform_u32_scalar(program, location, x, y, z, 0, 3)
}

program_uniform_4_u32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: u32,
    y: u32,
    z: u32,
    w: u32,
) {
    program_uniform_u32_scalar(program, location, x, y, z, w, 4)
}

program_uniform_1_u32_slice :: proc "contextless" (program: Program, location: i32, v: []u32) {
    program_uniform_u32_slice(program, location, v, 1)
}

program_uniform_2_u32_slice :: proc "contextless" (program: Program, location: i32, v: []u32) {
    program_uniform_u32_slice(program, location, v, 2)
}

program_uniform_3_u32_slice :: proc "contextless" (program: Program, location: i32, v: []u32) {
    program_uniform_u32_slice(program, location, v, 3)
}

program_uniform_4_u32_slice :: proc "contextless" (program: Program, location: i32, v: []u32) {
    program_uniform_u32_slice(program, location, v, 4)
}

program_uniform_1_f32 :: proc "contextless" (program: Program, location: i32, x: f32) {
    program_uniform_f32_scalar(program, location, x, 0, 0, 0, 1)
}

program_uniform_2_f32 :: proc "contextless" (program: Program, location: i32, x: f32, y: f32) {
    program_uniform_f32_scalar(program, location, x, y, 0, 0, 2)
}

program_uniform_3_f32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: f32,
    y: f32,
    z: f32,
) {
    program_uniform_f32_scalar(program, location, x, y, z, 0, 3)
}

program_uniform_4_f32 :: proc "contextless" (
    program: Program,
    location: i32,
    x: f32,
    y: f32,
    z: f32,
    w: f32,
) {
    program_uniform_f32_scalar(program, location, x, y, z, w, 4)
}

program_uniform_1_f32_slice :: proc "contextless" (program: Program, location: i32, v: []f32) {
    program_uniform_f32_slice(program, location, v, 1)
}

program_uniform_2_f32_slice :: proc "contextless" (program: Program, location: i32, v: []f32) {
    program_uniform_f32_slice(program, location, v, 2)
}

program_uniform_3_f32_slice :: proc "contextless" (program: Program, location: i32, v: []f32) {
    program_uniform_f32_slice(program, location, v, 3)
}

program_uniform_4_f32_slice :: proc "contextless" (program: Program, location: i32, v: []f32) {
    program_uniform_f32_slice(program, location, v, 4)
}

@(private)
program_uniform_matrix :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
    m, n: int,
) {
    if location < 0 || len(v) < m * n {return}
    count := i32(len(v) / (m * n))
    is_dsa := gl.impl_ProgramUniformMatrix2fv != nil
    prev := current_program
    if !is_dsa {
        gl.UseProgram(u32(program))
    }
    switch {
    case m == 2 && n == 2:
        if is_dsa {gl.ProgramUniformMatrix2fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix2fv(location, count, transpose, raw_data(v))}
    case m == 2 && n == 3:
        if is_dsa {gl.ProgramUniformMatrix2x3fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix2x3fv(location, count, transpose, raw_data(v))}
    case m == 2 && n == 4:
        if is_dsa {gl.ProgramUniformMatrix2x4fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix2x4fv(location, count, transpose, raw_data(v))}
    case m == 3 && n == 2:
        if is_dsa {gl.ProgramUniformMatrix3x2fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix3x2fv(location, count, transpose, raw_data(v))}
    case m == 3 && n == 3:
        if is_dsa {gl.ProgramUniformMatrix3fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix3fv(location, count, transpose, raw_data(v))}
    case m == 3 && n == 4:
        if is_dsa {gl.ProgramUniformMatrix3x4fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix3x4fv(location, count, transpose, raw_data(v))}
    case m == 4 && n == 2:
        if is_dsa {gl.ProgramUniformMatrix4x2fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix4x2fv(location, count, transpose, raw_data(v))}
    case m == 4 && n == 3:
        if is_dsa {gl.ProgramUniformMatrix4x3fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix4x3fv(location, count, transpose, raw_data(v))}
    case m == 4 && n == 4:
        if is_dsa {gl.ProgramUniformMatrix4fv(u32(program), location, count, transpose, raw_data(v))} else {gl.UniformMatrix4fv(location, count, transpose, raw_data(v))}
    }
    if !is_dsa {
        gl.UseProgram(prev)
    }
}

program_uniform_matrix_2_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 2, 2)
}

program_uniform_matrix_2x3_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 2, 3)
}

program_uniform_matrix_2x4_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 2, 4)
}

program_uniform_matrix_3x2_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 3, 2)
}

program_uniform_matrix_3_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 3, 3)
}

program_uniform_matrix_3x4_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 3, 4)
}

program_uniform_matrix_4x2_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 4, 2)
}

program_uniform_matrix_4x3_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 4, 3)
}

program_uniform_matrix_4_f32_slice :: proc "contextless" (
    program: Program,
    location: i32,
    transpose: bool,
    v: []f32,
) {
    program_uniform_matrix(program, location, transpose, v, 4, 4)
}

program_binary_retrievable_hint :: proc "contextless" (program: Program, value: bool) {
    gl.ProgramParameteri(u32(program), PROGRAM_BINARY_RETRIEVABLE_HINT, i32(value))
}

get_program_binary :: proc(program: Program, allocator: runtime.Allocator) -> ProgramBinary {
    if gl.impl_GetProgramBinary == nil {
        return {}
    }
    buf_len: i32
    gl.GetProgramiv(u32(program), PROGRAM_BINARY_LENGTH, &buf_len)
    if buf_len <= 0 {
        return {}
    }

    format: u32
    buffer := make([]u8, int(buf_len), allocator)
    written: i32 = buf_len

    gl.GetProgramBinary(u32(program), buf_len, &written, &format, raw_data(buffer))

    n := int(written)
    if n < 0 {n = 0}
    if n > len(buffer) {n = len(buffer)}
    return {buffer[:n], format}
}

program_binary :: proc "contextless" (program: Program, binary: ProgramBinary) {
    if gl.impl_ProgramBinary == nil || len(binary.buffer) == 0 {
        return
    }
    gl.ProgramBinary(u32(program), binary.format, raw_data(binary.buffer), i32(len(binary.buffer)))
}

get_active_uniforms :: proc "contextless" (program: Program) -> u32 {
    count: i32 = 0
    gl.GetProgramiv(u32(program), ACTIVE_UNIFORMS, &count)
    return u32(count)
}

get_active_uniforms_parameter :: proc "contextless" (
    program: Program,
    uniforms: []u32,
    pname: u32,
    out: []i32,
) -> []i32 {
    n := min(len(uniforms), len(out))
    if n == 0 || gl.impl_GetActiveUniformsiv == nil {
        return out[:0]
    }
    gl.GetActiveUniformsiv(u32(program), i32(n), raw_data(uniforms), pname, raw_data(out))
    return out[:n]
}

get_active_uniform :: proc "contextless" (
    program: Program,
    index: u32,
    name_buf: []u8,
) -> ActiveUniform {
    info: ActiveUniform
    max_len: i32
    gl.GetProgramiv(u32(program), ACTIVE_UNIFORM_MAX_LENGTH, &max_len)
    if max_len <= 0 || len(name_buf) == 0 {
        return info
    }
    buf_size := max_len
    if buf_size > i32(len(name_buf)) {
        buf_size = i32(len(name_buf))
    }
    length: i32
    gl.GetActiveUniform(
        u32(program),
        index,
        buf_size,
        &length,
        &info.size,
        &info.utype,
        raw_data(name_buf),
    )
    n := int(length)
    if n < 0 {n = 0}
    if n > len(name_buf) {n = len(name_buf)}
    for i in 0 ..< n {
        if name_buf[i] == 0 {
            n = i
            break
        }
    }
    info.name = string(name_buf[:n])
    return info
}

use_program :: proc "contextless" (program: Program) {
    current_program = u32(program)
    gl.UseProgram(u32(program))
}

create_buffer :: proc "contextless" () -> Buffer {
    buffer: u32 = 0
    gl.GenBuffers(1, &buffer)
    return Buffer(buffer)
}

create_named_buffer :: proc "contextless" () -> Buffer {
    buffer: u32 = 0
    if gl.impl_CreateBuffers != nil {
        gl.CreateBuffers(1, &buffer)
    } else {
        gl.GenBuffers(1, &buffer)
    }
    return Buffer(buffer)
}

is_buffer :: proc "contextless" (buffer: Buffer) -> bool {
    if gl.impl_IsBuffer == nil {
        return false
    }
    return gl.IsBuffer(u32(buffer))
}

bind_buffer :: proc "contextless" (target: u32, buffer: Buffer) {
    gl.BindBuffer(target, u32(buffer))
}

bind_buffer_base :: proc "contextless" (target: u32, index: u32, buffer: Buffer) {
    gl.BindBufferBase(target, index, u32(buffer))
}

bind_buffer_range :: proc "contextless" (
    target: u32,
    index: u32,
    buffer: Buffer,
    offset: i32,
    size: i32,
) {
    gl.BindBufferRange(target, index, u32(buffer), int(offset), int(size))
}

bind_vertex_buffer :: proc "contextless" (
    binding_index: u32,
    buffer: Buffer,
    offset: i32,
    stride: i32,
) {
    if gl.impl_BindVertexBuffer == nil {
        unimplemented_contextless(
            "bind_vertex_buffer requires OpenGL 4.3 / ARB_vertex_attrib_binding",
        )
    }
    gl.BindVertexBuffer(binding_index, u32(buffer), int(offset), stride)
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
    if gl.impl_BlitNamedFramebuffer != nil {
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
        return
    }
    prev_read, prev_draw: i32
    gl.GetIntegerv(READ_FRAMEBUFFER_BINDING, &prev_read)
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev_draw)
    gl.BindFramebuffer(READ_FRAMEBUFFER, u32(read_buffer))
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(draw_buffer))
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
    gl.BindFramebuffer(READ_FRAMEBUFFER, u32(prev_read))
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev_draw))
}

create_vertex_array :: proc "contextless" () -> VertexArray {
    vertex_array: u32 = 0
    if gl.impl_GenVertexArrays != nil {
        gl.GenVertexArrays(1, &vertex_array)
    } else {
        when ODIN_OS == .Darwin {
            if glGenVertexArraysAPPLE == nil {
                unimplemented_contextless(
                    "Vertex array objects are not supported by this GL context",
                )
            }
            glGenVertexArraysAPPLE(1, &vertex_array)
        } else {
            if glGenVertexArraysOES == nil {
                unimplemented_contextless(
                    "Vertex array objects are not supported by this GL context",
                )
            }
            glGenVertexArraysOES(1, &vertex_array)
        }
    }
    return VertexArray(vertex_array)
}

create_named_vertex_array :: proc "contextless" () -> VertexArray {
    if gl.impl_CreateVertexArrays != nil {
        vertex_array: u32 = 0
        gl.CreateVertexArrays(1, &vertex_array)
        return VertexArray(vertex_array)
    }
    return create_vertex_array()
}

delete_vertex_array :: proc "contextless" (vertex_array: VertexArray) {
    id := u32(vertex_array)
    if gl.impl_DeleteVertexArrays != nil {
        gl.DeleteVertexArrays(1, &id)
    } else {
        when ODIN_OS == .Darwin {
            if glDeleteVertexArraysAPPLE != nil {
                glDeleteVertexArraysAPPLE(1, &id)
            }
        } else {
            if glDeleteVertexArraysOES != nil {
                glDeleteVertexArraysOES(1, &id)
            }
        }
    }
}

bind_vertex_array :: proc "contextless" (vertex_array: VertexArray) {
    if gl.impl_BindVertexArray != nil {
        gl.BindVertexArray(u32(vertex_array))
    } else {
        when ODIN_OS == .Darwin {
            if glBindVertexArrayAPPLE == nil {
                unimplemented_contextless(
                    "Vertex array objects are not supported by this GL context",
                )
            }
            glBindVertexArrayAPPLE(u32(vertex_array))
        } else {
            if glBindVertexArrayOES == nil {
                unimplemented_contextless(
                    "Vertex array objects are not supported by this GL context",
                )
            }
            glBindVertexArrayOES(u32(vertex_array))
        }
    }
}

clear_color :: proc "contextless" (red: f32, green: f32, blue: f32, alpha: f32) {
    gl.ClearColor(red, green, blue, alpha)
}

supports_f64_precision :: proc "contextless" () -> bool {
    return !ctx.version.is_embedded
}

clear_depth_f64 :: proc "contextless" (depth: f64) {
    if ctx.version.is_embedded {
        if gl.impl_ClearDepthf != nil {
            gl.ClearDepthf(f32(depth))
        }
    } else {
        gl.ClearDepth(depth)
    }
}

clear_depth_f32 :: proc "contextless" (depth: f32) {
    if gl.impl_ClearDepthf != nil {
        gl.ClearDepthf(depth)
        return
    }
    if gl.impl_ClearDepth != nil {
        gl.ClearDepth(f64(depth))
        return
    }
    unimplemented_contextless("clear_depth requires OpenGL 1.0 / GLES 2.0")
}

clear_depth :: proc "contextless" (depth: f64) {
    if supports_f64_precision() {
        clear_depth_f64(depth)
    } else {
        clear_depth_f32(f32(depth))
    }
}

clear_stencil :: proc "contextless" (stencil: i32) {
    gl.ClearStencil(stencil)
}

clear :: proc "contextless" (mask: u32) {
    gl.Clear(mask)
}

patch_parameter_i32 :: proc "contextless" (parameter: u32, value: i32) {
    if gl.impl_PatchParameteri != nil {
        gl.PatchParameteri(parameter, value)
    }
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

get_frag_data_location :: proc(program: Program, name: string) -> i32 {
    if gl.impl_GetFragDataLocation == nil {
        return -1
    }
    name_c := temp_cstring(name)
    return gl.GetFragDataLocation(u32(program), name_c)
}

bind_frag_data_location :: proc(program: Program, color_number: u32, name: string) {
    if gl.impl_BindFragDataLocation == nil {
        unimplemented("bind_frag_data_location requires OpenGL 3.0")
    }
    name_c := temp_cstring(name)
    gl.BindFragDataLocation(u32(program), color_number, name_c)
}

buffer_data_size :: proc "contextless" (target: u32, size: i32, usage: u32) {
    gl.BufferData(target, int(size), nil, usage)
}

named_buffer_data_size :: proc "contextless" (buffer: Buffer, size: i32, usage: u32) {
    if gl.impl_NamedBufferData != nil {
        gl.NamedBufferData(u32(buffer), int(size), nil, usage)
        return
    }
    prev: i32
    gl.GetIntegerv(ARRAY_BUFFER_BINDING, &prev)
    gl.BindBuffer(ARRAY_BUFFER, u32(buffer))
    gl.BufferData(ARRAY_BUFFER, int(size), nil, usage)
    gl.BindBuffer(ARRAY_BUFFER, u32(prev))
}

buffer_data_u8_slice :: proc "contextless" (target: u32, data: []u8, usage: u32) {
    gl.BufferData(target, int(len(data)), raw_data(data), usage)
}

buffer_data :: proc {
    buffer_data_size,
    buffer_data_u8_slice,
}

named_buffer_data_u8_slice :: proc "contextless" (buffer: Buffer, data: []u8, usage: u32) {
    if gl.impl_NamedBufferData != nil {
        gl.NamedBufferData(u32(buffer), len(data), raw_data(data), usage)
        return
    }
    prev: i32
    gl.GetIntegerv(ARRAY_BUFFER_BINDING, &prev)
    gl.BindBuffer(ARRAY_BUFFER, u32(buffer))
    gl.BufferData(ARRAY_BUFFER, len(data), raw_data(data), usage)
    gl.BindBuffer(ARRAY_BUFFER, u32(prev))
}

buffer_sub_data_u8_slice :: proc "contextless" (target: u32, offset: i32, src_data: []u8) {
    gl.BufferSubData(target, int(offset), len(src_data), raw_data(src_data))
}

named_buffer_sub_data_u8_slice :: proc "contextless" (
    buffer: Buffer,
    offset: i32,
    src_data: []u8,
) {
    if gl.impl_NamedBufferSubData != nil {
        gl.NamedBufferSubData(u32(buffer), int(offset), len(src_data), raw_data(src_data))
        return
    }
    prev: i32
    gl.GetIntegerv(ARRAY_BUFFER_BINDING, &prev)
    gl.BindBuffer(ARRAY_BUFFER, u32(buffer))
    gl.BufferSubData(ARRAY_BUFFER, int(offset), len(src_data), raw_data(src_data))
    gl.BindBuffer(ARRAY_BUFFER, u32(prev))
}

has_get_buffer_sub_data :: proc "contextless" () -> bool {
    return gl.impl_GetBufferSubData != nil
}

get_buffer_binding :: proc "contextless" (target: u32) -> Buffer {
    pname: u32 = ARRAY_BUFFER_BINDING
    if target == ELEMENT_ARRAY_BUFFER {
        pname = ELEMENT_ARRAY_BUFFER_BINDING
    }
    prev: i32
    gl.GetIntegerv(pname, &prev)
    return Buffer(prev)
}

get_buffer_sub_data :: proc "contextless" (target: u32, offset: i32, dst_data: []u8) {
    if gl.impl_GetBufferSubData == nil {
        unimplemented_contextless("get_buffer_sub_data is not supported by this GL context")
    }
    gl.GetBufferSubData(target, int(offset), len(dst_data), raw_data(dst_data))
}

tex_buffer :: proc "contextless" (target: u32, internal_format: u32, buffer: Buffer) {
    if gl.impl_TexBuffer == nil {
        unimplemented_contextless("Texture buffers are not supported by this GL context")
    }
    gl.TexBuffer(target, internal_format, u32(buffer))
}

buffer_storage :: proc "contextless" (target: u32, size: i32, data: []u8, flags: u32) {
    if gl.impl_BufferStorage != nil {
        gl.BufferStorage(target, int(size), raw_data(data), flags)
    } else if glBufferStorageEXT != nil {
        glBufferStorageEXT(target, int(size), raw_data(data), flags)
    } else {
        unimplemented_contextless(
            "buffer_storage requires OpenGL 4.4 / ARB_buffer_storage or EXT_buffer_storage",
        )
    }
}

named_buffer_storage :: proc "contextless" (buffer: Buffer, size: i32, data: []u8, flags: u32) {
    if gl.impl_NamedBufferStorage != nil {
        gl.NamedBufferStorage(u32(buffer), int(size), raw_data(data), flags)
        return
    }
    prev: i32
    gl.GetIntegerv(ARRAY_BUFFER_BINDING, &prev)
    gl.BindBuffer(ARRAY_BUFFER, u32(buffer))
    if gl.impl_BufferStorage != nil {
        gl.BufferStorage(ARRAY_BUFFER, int(size), raw_data(data), flags)
    } else if glBufferStorageEXT != nil {
        glBufferStorageEXT(ARRAY_BUFFER, int(size), raw_data(data), flags)
    } else {
        gl.BindBuffer(ARRAY_BUFFER, u32(prev))
        unimplemented_contextless("named_buffer_storage requires buffer storage support")
    }
    gl.BindBuffer(ARRAY_BUFFER, u32(prev))
}

check_framebuffer_status :: proc "contextless" (target: u32) -> u32 {
    return gl.CheckFramebufferStatus(target)
}

check_named_framebuffer_status :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
) -> u32 {
    if gl.impl_CheckNamedFramebufferStatus != nil {
        return gl.CheckNamedFramebufferStatus(u32(framebuffer), target)
    }
    binding_pname: u32 = DRAW_FRAMEBUFFER_BINDING
    bind_target: u32 = DRAW_FRAMEBUFFER
    if target == READ_FRAMEBUFFER {
        binding_pname = READ_FRAMEBUFFER_BINDING
        bind_target = READ_FRAMEBUFFER
    }
    prev: i32
    gl.GetIntegerv(binding_pname, &prev)
    gl.BindFramebuffer(bind_target, u32(framebuffer))
    status := gl.CheckFramebufferStatus(bind_target)
    gl.BindFramebuffer(bind_target, u32(prev))
    return status
}

clear_buffer_i32_slice :: proc "contextless" (target: u32, draw_buffer: u32, values: []i32) {
    gl.ClearBufferiv(target, i32(draw_buffer), raw_data(values))
}

clear_buffer_u32_slice :: proc "contextless" (target: u32, draw_buffer: u32, values: []u32) {
    gl.ClearBufferuiv(target, i32(draw_buffer), raw_data(values))
}

clear_buffer_f32_slice :: proc "contextless" (target: u32, draw_buffer: u32, values: []f32) {
    gl.ClearBufferfv(target, i32(draw_buffer), raw_data(values))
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
    if gl.impl_ClearNamedFramebufferiv != nil {
        gl.ClearNamedFramebufferiv(u32(framebuffer), target, i32(draw_buffer), raw_data(values))
        return
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    gl.ClearBufferiv(target, i32(draw_buffer), raw_data(values))
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

clear_named_framebuffer_u32_slice :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
    draw_buffer: u32,
    values: []u32,
) {
    if len(values) == 0 {return}
    if gl.impl_ClearNamedFramebufferuiv != nil {
        gl.ClearNamedFramebufferuiv(u32(framebuffer), target, i32(draw_buffer), raw_data(values))
        return
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    gl.ClearBufferuiv(target, i32(draw_buffer), raw_data(values))
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

clear_named_framebuffer_f32_slice :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
    draw_buffer: u32,
    values: []f32,
) {
    if len(values) == 0 {return}
    if gl.impl_ClearNamedFramebufferfv != nil {
        gl.ClearNamedFramebufferfv(u32(framebuffer), target, i32(draw_buffer), raw_data(values))
        return
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    gl.ClearBufferfv(target, i32(draw_buffer), raw_data(values))
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

clear_named_framebuffer_depth_stencil :: proc "contextless" (
    framebuffer: Framebuffer,
    target: u32,
    draw_buffer: u32,
    depth: f32,
    stencil: i32,
) {
    if gl.impl_ClearNamedFramebufferfi != nil {
        gl.ClearNamedFramebufferfi(u32(framebuffer), target, i32(draw_buffer), depth, stencil)
        return
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    gl.ClearBufferfi(target, i32(draw_buffer), depth, stencil)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

client_wait_sync :: proc "contextless" (fence: Fence, flags: u32, timeout: i32) -> u32 {
    if gl.impl_ClientWaitSync == nil {
        unimplemented_contextless("Sync objects are not supported by this GL context")
    }
    return gl.ClientWaitSync(gl.sync_t(fence), flags, u64(timeout))
}

get_sync_parameter_i32 :: proc "contextless" (fence: Fence, parameter: u32) -> i32 {
    if gl.impl_GetSynciv == nil {
        return 0
    }
    value: i32
    gl.GetSynciv(gl.sync_t(fence), parameter, 1, nil, &value)
    return value
}

wait_sync :: proc "contextless" (fence: Fence, flags: u32, timeout: u64) {
    if gl.impl_WaitSync == nil {
        unimplemented_contextless("Sync objects are not supported by this GL context")
    }
    gl.WaitSync(gl.sync_t(fence), flags, timeout)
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
    if gl.impl_CopyImageSubData == nil {
        unimplemented_contextless("copy_image_sub_data requires OpenGL 4.3 / GLES 3.2")
    }
    gl.CopyImageSubData(
        u32(src_name),
        src_target,
        src_level,
        src_x,
        src_y,
        src_z,
        u32(dst_name),
        dst_target,
        dst_level,
        dst_x,
        dst_y,
        dst_z,
        src_width,
        src_height,
        src_depth,
    )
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
    buffer := u32(buffer)
    gl.DeleteBuffers(1, &buffer)
}

delete_framebuffer :: proc "contextless" (framebuffer: Framebuffer) {
    framebuffer := u32(framebuffer)
    gl.DeleteFramebuffers(1, &framebuffer)
}

delete_query :: proc "contextless" (query: Query) {
    id := u32(query)
    if gl.impl_DeleteQueries != nil {
        gl.DeleteQueries(1, &id)
    } else if glDeleteQueriesEXT != nil {
        glDeleteQueriesEXT(1, &id)
    }
}

delete_renderbuffer :: proc "contextless" (renderbuffer: Renderbuffer) {
    renderbuffer := u32(renderbuffer)
    gl.DeleteRenderbuffers(1, &renderbuffer)
}

delete_sampler :: proc "contextless" (sampler: Sampler) {
    sampler := u32(sampler)
    gl.DeleteSamplers(1, &sampler)
}

delete_sync :: proc "contextless" (fence: Fence) {
    gl.DeleteSync(auto_cast fence)
}

delete_texture :: proc "contextless" (texture: Texture) {
    texture := u32(texture)
    gl.DeleteTextures(1, &texture)
}

disable :: proc "contextless" (parameter: u32) {
    gl.Disable(parameter)
}

disable_draw_buffer :: proc "contextless" (parameter: u32, draw_buffer: u32) {
    if gl.impl_Disablei == nil {
        unimplemented_contextless("disable_draw_buffer requires OpenGL 3.0 / GLES 3.2")
    }
    gl.Disablei(parameter, draw_buffer)
}

disable_vertex_attrib_array :: proc "contextless" (index: u32) {
    gl.DisableVertexAttribArray(index)
}

dispatch_compute :: proc "contextless" (groups_x: u32, groups_y: u32, groups_z: u32) {
    if gl.impl_DispatchCompute == nil {
        unimplemented_contextless("Compute shaders require OpenGL 4.3 / GLES 3.1")
    }
    gl.DispatchCompute(groups_x, groups_y, groups_z)
}

dispatch_compute_indirect :: proc "contextless" (offset: i32) {
    if gl.impl_DispatchComputeIndirect == nil {
        unimplemented_contextless("Compute shaders require OpenGL 4.3 / GLES 3.1")
    }
    gl.DispatchComputeIndirect(cast(^gl.DispatchIndirectCommand)uintptr(offset))
}

draw_arrays :: proc "contextless" (mode: u32, first: i32, count: i32) {
    gl.DrawArrays(mode, first, count)
}

draw_arrays_instanced :: proc "contextless" (
    mode: u32,
    first: i32,
    count: i32,
    instance_count: i32,
) {
    gl.DrawArraysInstanced(mode, first, count, instance_count)
}

draw_arrays_instanced_base_instance :: proc "contextless" (
    mode: u32,
    first: i32,
    count: i32,
    instance_count: i32,
    base_instance: u32,
) {
    if gl.impl_DrawArraysInstancedBaseInstance == nil {
        unimplemented_contextless("draw_arrays_instanced_base_instance requires OpenGL 4.2")
    }
    gl.DrawArraysInstancedBaseInstance(mode, first, count, instance_count, base_instance)
}

draw_arrays_indirect_offset :: proc "contextless" (mode: u32, offset: i32) {
    if gl.impl_DrawArraysIndirect == nil {
        unimplemented_contextless("Indirect draw calls require OpenGL 4.0 / GLES 3.1")
    }
    gl.DrawArraysIndirect(mode, cast(^gl.DrawArraysIndirectCommand)uintptr(offset))
}

multi_draw_arrays_indirect_offset :: proc "contextless" (
    mode: u32,
    offset: u64,
    draw_count: i32,
) {
    if impl_multi_draw_arrays_indirect == nil {
        unimplemented_contextless(
            "Multi-draw indirect calls require OpenGL 4.3 or GL_ARB_multi_draw_indirect",
        )
    }
    impl_multi_draw_arrays_indirect(mode, rawptr(uintptr(offset)), draw_count, 0)
}

multi_draw_arrays_indirect_count_offset :: proc "contextless" (
    mode: u32,
    offset: u64,
    count_offset: u64,
    max_count: i32,
) {
    if impl_multi_draw_arrays_indirect_count == nil {
        unimplemented_contextless(
            "Multi-draw indirect count requires OpenGL 4.6 or GL_ARB_indirect_parameters",
        )
    }
    impl_multi_draw_arrays_indirect_count(
        mode,
        rawptr(uintptr(offset)),
        int(count_offset),
        max_count,
        0,
    )
}

draw_buffer :: proc "contextless" (draw_buffer: u32) {
    if gl.impl_DrawBuffer != nil {
        gl.DrawBuffer(draw_buffer)
    } else {
        draw_id := draw_buffer
        gl.DrawBuffers(1, &draw_id)
    }
}

named_framebuffer_draw_buffer :: proc "contextless" (framebuffer: Framebuffer, draw_buffer: u32) {
    if gl.impl_NamedFramebufferDrawBuffer != nil {
        gl.NamedFramebufferDrawBuffer(u32(framebuffer), draw_buffer)
        return
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    draw_id := draw_buffer
    gl.DrawBuffers(1, &draw_id)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

draw_buffers :: proc "contextless" (buffers: []u32) {
    gl.DrawBuffers(i32(len(buffers)), raw_data(buffers))
}

provoking_vertex :: proc "contextless" (mode: u32) {
    if gl.impl_ProvokingVertex == nil {
        unimplemented_contextless("provoking_vertex requires OpenGL 3.2")
    }
    gl.ProvokingVertex(mode)
}

named_framebuffer_draw_buffers :: proc "contextless" (framebuffer: Framebuffer, buffers: []u32) {
    if gl.impl_NamedFramebufferDrawBuffers != nil {
        gl.NamedFramebufferDrawBuffers(u32(framebuffer), i32(len(buffers)), raw_data(buffers))
        return
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    gl.DrawBuffers(i32(len(buffers)), raw_data(buffers))
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

draw_elements :: proc "contextless" (mode: u32, count: i32, element_type: u32, offset: i32) {
    gl.DrawElements(mode, count, element_type, rawptr(uintptr(offset)))
}

draw_elements_base_vertex :: proc "contextless" (
    mode: u32,
    count: i32,
    element_type: u32,
    offset: i32,
    base_vertex: i32,
) {
    if gl.impl_DrawElementsBaseVertex == nil {
        unimplemented_contextless("draw_elements_base_vertex requires OpenGL 3.2 / GLES 3.2")
    }
    gl.DrawElementsBaseVertex(mode, count, element_type, rawptr(uintptr(offset)), base_vertex)
}

draw_elements_instanced :: proc "contextless" (
    mode: u32,
    count: i32,
    element_type: u32,
    offset: i32,
    instance_count: i32,
) {
    gl.DrawElementsInstanced(mode, count, element_type, rawptr(uintptr(offset)), instance_count)
}

draw_elements_instanced_base_vertex :: proc "contextless" (
    mode: u32,
    count: i32,
    element_type: u32,
    offset: i32,
    instance_count: i32,
    base_vertex: i32,
) {
    if gl.impl_DrawElementsInstancedBaseVertex == nil {
        unimplemented_contextless("draw_elements_instanced_base_vertex requires OpenGL 3.2")
    }
    gl.DrawElementsInstancedBaseVertex(
        mode,
        count,
        element_type,
        rawptr(uintptr(offset)),
        instance_count,
        base_vertex,
    )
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
    if gl.impl_DrawElementsInstancedBaseVertexBaseInstance == nil {
        unimplemented_contextless(
            "draw_elements_instanced_base_vertex_base_instance requires OpenGL 4.2",
        )
    }
    gl.DrawElementsInstancedBaseVertexBaseInstance(
        mode,
        count,
        element_type,
        rawptr(uintptr(offset)),
        instance_count,
        base_vertex,
        base_instance,
    )
}

draw_elements_indirect_offset :: proc "contextless" (mode: u32, element_type: u32, offset: i32) {
    if gl.impl_DrawElementsIndirect == nil {
        unimplemented_contextless("Indirect draw calls require OpenGL 4.0 / GLES 3.1")
    }
    gl.DrawElementsIndirect(
        mode,
        element_type,
        cast(^gl.DrawElementsIndirectCommand)uintptr(offset),
    )
}

multi_draw_elements_indirect_offset :: proc "contextless" (
    mode: u32,
    element_type: u32,
    offset: u64,
    draw_count: i32,
) {
    if impl_multi_draw_elements_indirect == nil {
        unimplemented_contextless(
            "Multi-draw indirect calls require OpenGL 4.3 or GL_ARB_multi_draw_indirect",
        )
    }
    impl_multi_draw_elements_indirect(
        mode,
        element_type,
        rawptr(uintptr(offset)),
        draw_count,
        0,
    )
}

multi_draw_elements_indirect_count_offset :: proc "contextless" (
    mode: u32,
    element_type: u32,
    offset: u64,
    count_offset: u64,
    max_count: i32,
) {
    if impl_multi_draw_elements_indirect_count == nil {
        unimplemented_contextless(
            "Multi-draw indirect count requires OpenGL 4.6 or GL_ARB_indirect_parameters",
        )
    }
    impl_multi_draw_elements_indirect_count(
        mode,
        element_type,
        rawptr(uintptr(offset)),
        int(count_offset),
        max_count,
        0,
    )
}

enable :: proc "contextless" (parameter: u32) {
    gl.Enable(parameter)
}

is_enabled :: proc "contextless" (parameter: u32) -> bool {
    if gl.impl_IsEnabled == nil {
        return false
    }
    return gl.IsEnabled(parameter)
}

enable_draw_buffer :: proc "contextless" (parameter: u32, draw_buffer: u32) {
    if gl.impl_Enablei == nil {
        unimplemented_contextless("enable_draw_buffer requires OpenGL 3.0 / GLES 3.2")
    }
    gl.Enablei(parameter, draw_buffer)
}

enable_vertex_array_attrib :: proc "contextless" (vao: VertexArray, index: u32) {
    if gl.impl_EnableVertexArrayAttrib == nil {
        unimplemented_contextless(
            "enable_vertex_array_attrib requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.EnableVertexArrayAttrib(u32(vao), index)
}

enable_vertex_attrib_array :: proc "contextless" (index: u32) {
    gl.EnableVertexAttribArray(index)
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
    if gl.impl_FramebufferTexture == nil {
        unimplemented_contextless("framebuffer_texture requires OpenGL 3.2 / GLES 3.2")
    }
    gl.FramebufferTexture(target, attachment, u32(texture), level)
}

framebuffer_texture_1d :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture_target: u32,
    texture: Texture,
    level: i32,
) {
    if gl.impl_FramebufferTexture1D == nil {
        unimplemented_contextless("framebuffer_texture_1d is not supported by this GL context")
    }
    gl.FramebufferTexture1D(target, attachment, texture_target, u32(texture), level)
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
    if glFramebufferTexture2DMultisampleEXT == nil {
        unimplemented_contextless(
            "FramebufferTexture2DMultisampleEXT is not supported by this GL context",
        )
    }
    glFramebufferTexture2DMultisampleEXT(
        target,
        attachment,
        texture_target,
        u32(texture),
        level,
        samples,
    )
}

framebuffer_texture_3d :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture_target: u32,
    texture: Texture,
    level: i32,
    layer: i32,
) {
    if gl.impl_FramebufferTexture3D != nil {
        gl.FramebufferTexture3D(target, attachment, texture_target, u32(texture), level, layer)
    } else if gl.impl_FramebufferTextureLayer != nil {
        gl.FramebufferTextureLayer(target, attachment, u32(texture), level, layer)
    } else {
        unimplemented_contextless("framebuffer_texture_3d is not supported by this GL context")
    }
}

framebuffer_texture_multiview_ovr :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture: Texture,
    level: i32,
    base_view_index: i32,
    num_views: i32,
) {
    if glFramebufferTextureMultiviewOVR == nil {
        unimplemented_contextless(
            "framebuffer_texture_multiview_ovr requires OVR_multiview2",
        )
    }
    glFramebufferTextureMultiviewOVR(
        target,
        attachment,
        u32(texture),
        level,
        base_view_index,
        num_views,
    )
}

framebuffer_texture_layer :: proc "contextless" (
    target: u32,
    attachment: u32,
    texture: Texture,
    level: i32,
    layer: i32,
) {
    if gl.impl_FramebufferTextureLayer == nil {
        unimplemented_contextless("framebuffer_texture_layer is not supported by this GL context")
    }
    gl.FramebufferTextureLayer(target, attachment, u32(texture), level, layer)
}

named_framebuffer_renderbuffer :: proc "contextless" (
    framebuffer: Framebuffer,
    attachment: u32,
    renderbuffer_target: u32,
    renderbuffer: Renderbuffer,
) {
    if gl.impl_NamedFramebufferRenderbuffer != nil {
        gl.NamedFramebufferRenderbuffer(
            u32(framebuffer),
            attachment,
            renderbuffer_target,
            u32(renderbuffer),
        )
        return
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    gl.FramebufferRenderbuffer(
        DRAW_FRAMEBUFFER,
        attachment,
        renderbuffer_target,
        u32(renderbuffer),
    )
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

named_framebuffer_texture :: proc "contextless" (
    framebuffer: Framebuffer,
    attachment: u32,
    texture: Texture,
    level: i32,
) {
    if gl.impl_NamedFramebufferTexture != nil {
        gl.NamedFramebufferTexture(u32(framebuffer), attachment, u32(texture), level)
        return
    }
    if gl.impl_FramebufferTexture == nil {
        unimplemented_contextless("named_framebuffer_texture requires DSA or OpenGL 3.2")
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    gl.FramebufferTexture(DRAW_FRAMEBUFFER, attachment, u32(texture), level)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

named_framebuffer_texture_layer :: proc "contextless" (
    framebuffer: Framebuffer,
    attachment: u32,
    texture: Texture,
    level: i32,
    layer: i32,
) {
    if gl.impl_NamedFramebufferTextureLayer != nil {
        gl.NamedFramebufferTextureLayer(u32(framebuffer), attachment, u32(texture), level, layer)
        return
    }
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    gl.FramebufferTextureLayer(DRAW_FRAMEBUFFER, attachment, u32(texture), level, layer)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
}

front_face :: proc "contextless" (value: u32) {
    gl.FrontFace(value)
}

get_error :: proc "contextless" () -> u32 {
    return gl.GetError()
}

get_tex_parameter_i32 :: proc "contextless" (target: u32, parameter: u32) -> i32 {
    if gl.impl_GetTexParameteriv == nil {return 0}
    value: i32
    gl.GetTexParameteriv(target, parameter, &value)
    return value
}

get_tex_parameter_f32 :: proc "contextless" (target: u32, parameter: u32) -> f32 {
    if gl.impl_GetTexParameterfv == nil {return 0}
    value: f32
    gl.GetTexParameterfv(target, parameter, &value)
    return value
}

get_texture_level_parameter_i32 :: proc "contextless" (
    texture: Texture,
    level: i32,
    parameter: u32,
) -> i32 {
    if gl.impl_GetTextureLevelParameteriv == nil {
        return 0
    }
    value: i32
    gl.GetTextureLevelParameteriv(u32(texture), level, parameter, &value)
    return value
}

get_texture_level_parameter_f32 :: proc "contextless" (
    texture: Texture,
    level: i32,
    parameter: u32,
) -> f32 {
    if gl.impl_GetTextureLevelParameterfv == nil {
        return 0
    }
    value: f32
    gl.GetTextureLevelParameterfv(u32(texture), level, parameter, &value)
    return value
}

get_tex_level_parameter_i32 :: proc "contextless" (
    target: u32,
    level: i32,
    parameter: u32,
) -> i32 {
    if gl.impl_GetTexLevelParameteriv == nil {return 0}
    value: i32
    gl.GetTexLevelParameteriv(target, level, parameter, &value)
    return value
}

get_tex_level_parameter_f32 :: proc "contextless" (
    target: u32,
    level: i32,
    parameter: u32,
) -> f32 {
    if gl.impl_GetTexLevelParameterfv == nil {return 0}
    value: f32
    gl.GetTexLevelParameterfv(target, level, parameter, &value)
    return value
}

get_buffer_parameter_i32 :: proc "contextless" (target: u32, parameter: u32) -> i32 {
    if gl.impl_GetBufferParameteriv == nil {return 0}
    value: i32
    gl.GetBufferParameteriv(target, parameter, &value)
    return value
}

get_parameter_bool :: proc "contextless" (parameter: u32) -> bool {
    value: bool
    gl.GetBooleanv(parameter, &value)
    return value
}

get_parameter_bool_array :: proc "contextless" (parameter: u32, out: []bool) {
    if len(out) == 0 {return}
    gl.GetBooleanv(parameter, &out[0])
}

get_parameter_i32 :: proc "contextless" (parameter: u32) -> i32 {
    value: i32 = 0
    gl.GetIntegerv(parameter, &value)
    return value
}

get_parameter_i32_slice :: proc "contextless" (parameter: u32, out: []i32) {
    if len(out) == 0 {return}
    gl.GetIntegerv(parameter, &out[0])
}

get_parameter_i64 :: proc "contextless" (parameter: u32) -> i64 {
    if gl.impl_GetInteger64v == nil {return 0}
    value: i64
    gl.GetInteger64v(parameter, &value)
    return value
}

get_parameter_i64_slice :: proc "contextless" (parameter: u32, out: []i64) {
    if len(out) == 0 || gl.impl_GetInteger64v == nil {return}
    gl.GetInteger64v(parameter, &out[0])
}

get_parameter_indexed_i64 :: proc "contextless" (parameter: u32, index: u32) -> i64 {
    if gl.impl_GetInteger64i_v == nil {return 0}
    value: i64
    gl.GetInteger64i_v(parameter, index, &value)
    return value
}

get_parameter_f32 :: proc "contextless" (parameter: u32) -> f32 {
    value: f32
    gl.GetFloatv(parameter, &value)
    return value
}

get_parameter_f32_slice :: proc "contextless" (parameter: u32, out: []f32) {
    if len(out) == 0 {return}
    gl.GetFloatv(parameter, &out[0])
}

get_parameter_indexed_i32 :: proc "contextless" (parameter: u32, index: u32) -> i32 {
    value: i32 = 0
    gl.GetIntegeri_v(parameter, index, &value)
    return value
}

get_parameter_indexed_string :: proc "contextless" (
    parameter: u32,
    index: u32,
    buf: []u8,
) -> string {
    if gl.impl_GetStringi == nil {return ""}
    return copy_cstring_to_buf(gl.GetStringi(parameter, index), buf)
}

get_parameter_string :: proc "contextless" (parameter: u32, buf: []u8) -> string {
    if gl.impl_GetString == nil {return ""}
    return copy_cstring_to_buf(gl.GetString(parameter), buf)
}

get_parameter_buffer :: proc "contextless" (parameter: u32) -> Buffer {
    return Buffer(u32(get_parameter_i32(parameter)))
}

get_parameter_framebuffer :: proc "contextless" (parameter: u32) -> Framebuffer {
    return Framebuffer(u32(get_parameter_i32(parameter)))
}

get_parameter_program :: proc "contextless" (parameter: u32) -> Program {
    return Program(u32(get_parameter_i32(parameter)))
}

get_parameter_renderbuffer :: proc "contextless" (parameter: u32) -> Renderbuffer {
    return Renderbuffer(u32(get_parameter_i32(parameter)))
}

get_parameter_sampler :: proc "contextless" (parameter: u32) -> Sampler {
    return Sampler(u32(get_parameter_i32(parameter)))
}

get_parameter_texture :: proc "contextless" (parameter: u32) -> Texture {
    return Texture(u32(get_parameter_i32(parameter)))
}

get_parameter_transform_feedback :: proc "contextless" (parameter: u32) -> TransformFeedback {
    return TransformFeedback(u32(get_parameter_i32(parameter)))
}

get_parameter_vertex_array :: proc "contextless" (parameter: u32) -> VertexArray {
    return VertexArray(u32(get_parameter_i32(parameter)))
}

get_renderbuffer_parameter_i32 :: proc "contextless" (target: u32, parameter: u32) -> i32 {
    if gl.impl_GetRenderbufferParameteriv == nil {return 0}
    value: i32
    gl.GetRenderbufferParameteriv(target, parameter, &value)
    return value
}

get_framebuffer_parameter_i32 :: proc "contextless" (target: u32, parameter: u32) -> i32 {
    if gl.impl_GetFramebufferParameteriv == nil {return 0}
    value: i32
    gl.GetFramebufferParameteriv(target, parameter, &value)
    return value
}

get_named_framebuffer_parameter_i32 :: proc "contextless" (
    framebuffer: Framebuffer,
    parameter: u32,
) -> i32 {
    if gl.impl_GetNamedFramebufferParameteriv != nil {
        value: i32
        gl.GetNamedFramebufferParameteriv(u32(framebuffer), parameter, &value)
        return value
    }
    if gl.impl_GetFramebufferParameteriv == nil {return 0}
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    value: i32
    gl.GetFramebufferParameteriv(DRAW_FRAMEBUFFER, parameter, &value)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
    return value
}

get_framebuffer_attachment_parameter_i32 :: proc "contextless" (
    target: u32,
    attachment: u32,
    parameter: u32,
) -> i32 {
    if gl.impl_GetFramebufferAttachmentParameteriv == nil {return 0}
    value: i32
    gl.GetFramebufferAttachmentParameteriv(target, attachment, parameter, &value)
    return value
}

get_named_framebuffer_attachment_parameter_i32 :: proc "contextless" (
    framebuffer: Framebuffer,
    attachment: u32,
    parameter: u32,
) -> i32 {
    if gl.impl_GetNamedFramebufferAttachmentParameteriv != nil {
        value: i32
        gl.GetNamedFramebufferAttachmentParameteriv(
            u32(framebuffer),
            attachment,
            parameter,
            &value,
        )
        return value
    }
    if gl.impl_GetFramebufferAttachmentParameteriv == nil {return 0}
    prev: i32
    gl.GetIntegerv(DRAW_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(framebuffer))
    value: i32
    gl.GetFramebufferAttachmentParameteriv(DRAW_FRAMEBUFFER, attachment, parameter, &value)
    gl.BindFramebuffer(DRAW_FRAMEBUFFER, u32(prev))
    return value
}

get_uniform_location :: proc(program: Program, name: string) -> i32 {
    if gl.impl_GetUniformLocation == nil {return -1}
    name_c := temp_cstring(name)
    return gl.GetUniformLocation(u32(program), name_c)
}

get_attrib_location :: proc(program: Program, name: string) -> i32 {
    if gl.impl_GetAttribLocation == nil {return -1}
    name_c := temp_cstring(name)
    return gl.GetAttribLocation(u32(program), name_c)
}

bind_attrib_location :: proc(program: Program, index: u32, name: string) {
    if gl.impl_BindAttribLocation == nil {return}
    name_c := temp_cstring(name)
    gl.BindAttribLocation(u32(program), index, name_c)
}

get_active_attributes :: proc "contextless" (program: Program) -> u32 {
    count: i32
    gl.GetProgramiv(u32(program), ACTIVE_ATTRIBUTES, &count)
    if count < 0 {return 0}
    return u32(count)
}

get_active_attribute :: proc "contextless" (
    program: Program,
    index: u32,
    name_buf: []u8,
) -> ActiveAttribute {
    info: ActiveAttribute
    max_len: i32
    gl.GetProgramiv(u32(program), ACTIVE_ATTRIBUTE_MAX_LENGTH, &max_len)
    if max_len <= 0 || len(name_buf) == 0 {
        return info
    }
    buf_size := max_len
    if buf_size > i32(len(name_buf)) {
        buf_size = i32(len(name_buf))
    }
    length: i32
    gl.GetActiveAttrib(
        u32(program),
        index,
        buf_size,
        &length,
        &info.size,
        &info.atype,
        raw_data(name_buf),
    )
    n := int(length)
    if n < 0 {n = 0}
    if n > len(name_buf) {n = len(name_buf)}
    for i in 0 ..< n {
        if name_buf[i] == 0 {
            n = i
            break
        }
    }
    info.name = string(name_buf[:n])
    return info
}

get_sync_status :: proc "contextless" (fence: Fence) -> u32 {
    if gl.impl_GetSynciv == nil {return UNSIGNALED}
    value: i32 = UNSIGNALED
    gl.GetSynciv(gl.sync_t(fence), SYNC_STATUS, 1, nil, &value)
    if value < 0 {return 0}
    return u32(value)
}

is_sync :: proc "contextless" (fence: Fence) -> bool {
    if gl.impl_IsSync == nil {return false}
    return gl.IsSync(gl.sync_t(fence))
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
    gl.SamplerParameterfv(u32(sampler), name, raw_data(value))
}

sampler_parameter_i32 :: proc "contextless" (sampler: Sampler, name: u32, value: i32) {
    gl.SamplerParameteri(u32(sampler), name, value)
}

get_sampler_parameter_i32 :: proc "contextless" (sampler: Sampler, name: u32) -> i32 {
    if gl.impl_GetSamplerParameteriv == nil {return 0}
    value: i32
    gl.GetSamplerParameteriv(u32(sampler), name, &value)
    return value
}

get_sampler_parameter_f32 :: proc "contextless" (sampler: Sampler, name: u32) -> f32 {
    if gl.impl_GetSamplerParameterfv == nil {return 0}
    value: f32
    gl.GetSamplerParameterfv(u32(sampler), name, &value)
    return value
}

get_sampler_parameter_f32_slice :: proc "contextless" (sampler: Sampler, name: u32, out: []f32) {
    if len(out) == 0 || gl.impl_GetSamplerParameterfv == nil {return}
    gl.GetSamplerParameterfv(u32(sampler), name, raw_data(out))
}

generate_mipmap :: proc "contextless" (target: u32) {
    if gl.impl_GenerateMipmap != nil {
        gl.GenerateMipmap(target)
    }
}

generate_texture_mipmap :: proc "contextless" (texture: Texture) {
    if gl.impl_GenerateTextureMipmap == nil {
        unimplemented_contextless(
            "generate_texture_mipmap requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.GenerateTextureMipmap(u32(texture))
}

tex_image_1d :: proc "contextless" (
    target: u32,
    level: i32,
    internal_format: i32,
    width: i32,
    border: i32,
    format: u32,
    type: u32,
    pixels: PixelUnpackData,
) {
    if gl.impl_TexImage1D == nil {
        unimplemented_contextless("1D textures are not supported by this GL context")
    }
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.TexImage1D(target, level, internal_format, width, border, format, type, ptr)
}

compressed_tex_image_1d :: proc "contextless" (
    target: u32,
    level: i32,
    internal_format: i32,
    width: i32,
    border: i32,
    image_size: i32,
    pixels: []u8,
) {
    if gl.impl_CompressedTexImage1D == nil {
        unimplemented_contextless("compressed_tex_image_1d is not supported by this GL context")
    }
    gl.CompressedTexImage1D(
        target,
        level,
        u32(internal_format),
        width,
        border,
        image_size,
        raw_data(pixels),
    )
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
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.TexImage2D(target, level, internal_format, width, height, border, format, type, ptr)
}

tex_image_2d_multisample :: proc "contextless" (
    target: u32,
    samples: i32,
    internal_format: i32,
    width: i32,
    height: i32,
    fixed_sample_locations: bool,
) {
    if gl.impl_TexImage2DMultisample == nil {
        unimplemented_contextless("tex_image_2d_multisample requires OpenGL 3.2 / GLES 3.1")
    }
    gl.TexImage2DMultisample(
        target,
        samples,
        u32(internal_format),
        width,
        height,
        fixed_sample_locations,
    )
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
        image_size,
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
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.TexImage3D(target, level, internal_format, width, height, depth, border, format, type, ptr)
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
    if gl.impl_CompressedTexImage3D == nil {
        unimplemented_contextless("compressed_tex_image_3d requires OpenGL 3.3 / GLES 3.0")
    }
    gl.CompressedTexImage3D(
        target,
        level,
        u32(internal_format),
        width,
        height,
        depth,
        border,
        image_size,
        raw_data(pixels),
    )
}

tex_storage_1d :: proc "contextless" (target: u32, levels: i32, internal_format: u32, width: i32) {
    if gl.impl_TexStorage1D != nil {
        gl.TexStorage1D(target, levels, internal_format, width)
        return
    }
    if glTexStorage1D != nil {
        glTexStorage1D(target, levels, internal_format, width)
        return
    }
    unimplemented_contextless("tex_storage_1d requires OpenGL 4.2 / ARB_texture_storage")
}

tex_storage_2d :: proc "contextless" (
    target: u32,
    levels: i32,
    internal_format: u32,
    width: i32,
    height: i32,
) {
    if gl.impl_TexStorage2D != nil {
        gl.TexStorage2D(target, levels, internal_format, width, height)
        return
    }
    if glTexStorage2D != nil {
        glTexStorage2D(target, levels, internal_format, width, height)
        return
    }
    unimplemented_contextless(
        "tex_storage_2d requires OpenGL 4.2 / ARB_texture_storage or GLES 3.0",
    )
}

texture_storage_2d :: proc "contextless" (
    texture: Texture,
    levels: i32,
    internal_format: u32,
    width: i32,
    height: i32,
) {
    if gl.impl_TextureStorage2D == nil {
        unimplemented_contextless(
            "texture_storage_2d requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.TextureStorage2D(u32(texture), levels, internal_format, width, height)
}

tex_storage_2d_multisample :: proc "contextless" (
    target: u32,
    samples: i32,
    internal_format: u32,
    width: i32,
    height: i32,
    fixed_sample_locations: bool,
) {
    if gl.impl_TexStorage2DMultisample == nil {
        unimplemented_contextless("tex_storage_2d_multisample requires OpenGL 4.3 / GLES 3.1")
    }
    gl.TexStorage2DMultisample(
        target,
        samples,
        internal_format,
        width,
        height,
        fixed_sample_locations,
    )
}

tex_storage_3d :: proc "contextless" (
    target: u32,
    levels: i32,
    internal_format: u32,
    width: i32,
    height: i32,
    depth: i32,
) {
    if gl.impl_TexStorage3D != nil {
        gl.TexStorage3D(target, levels, internal_format, width, height, depth)
        return
    }
    if glTexStorage3D != nil {
        glTexStorage3D(target, levels, internal_format, width, height, depth)
        return
    }
    unimplemented_contextless(
        "tex_storage_3d requires OpenGL 4.2 / ARB_texture_storage or GLES 3.0",
    )
}

texture_storage_3d :: proc "contextless" (
    texture: Texture,
    levels: i32,
    internal_format: u32,
    width: i32,
    height: i32,
    depth: i32,
) {
    if gl.impl_TextureStorage3D == nil {
        unimplemented_contextless(
            "texture_storage_3d requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.TextureStorage3D(u32(texture), levels, internal_format, width, height, depth)
}

get_uniform_i32 :: proc "contextless" (program: Program, location: i32, v: []i32) {
    if location < 0 || len(v) == 0 || gl.impl_GetUniformiv == nil {return}
    gl.GetUniformiv(u32(program), location, raw_data(v))
}

get_uniform_u32 :: proc "contextless" (program: Program, location: i32, v: []u32) {
    if location < 0 || len(v) == 0 || gl.impl_GetUniformuiv == nil {return}
    gl.GetUniformuiv(u32(program), location, raw_data(v))
}

get_uniform_f32 :: proc "contextless" (program: Program, location: i32, v: []f32) {
    if location < 0 || len(v) == 0 || gl.impl_GetUniformfv == nil {return}
    gl.GetUniformfv(u32(program), location, raw_data(v))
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
    gl.Uniform1iv(location, i32(len(v)), raw_data(v))
}

uniform_2_i32_slice :: proc "contextless" (location: i32, v: []i32) {
    if location < 0 || len(v) < 2 {return}
    gl.Uniform2iv(location, i32(len(v) / 2), raw_data(v))
}

uniform_3_i32_slice :: proc "contextless" (location: i32, v: []i32) {
    if location < 0 || len(v) < 3 {return}
    gl.Uniform3iv(location, i32(len(v) / 3), raw_data(v))
}

uniform_4_i32_slice :: proc "contextless" (location: i32, v: []i32) {
    if location < 0 || len(v) < 4 {return}
    gl.Uniform4iv(location, i32(len(v) / 4), raw_data(v))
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
    gl.Uniform1uiv(location, i32(len(v)), raw_data(v))
}

uniform_2_u32_slice :: proc "contextless" (location: i32, v: []u32) {
    if location < 0 || len(v) < 2 {return}
    gl.Uniform2uiv(location, i32(len(v) / 2), raw_data(v))
}

uniform_3_u32_slice :: proc "contextless" (location: i32, v: []u32) {
    if location < 0 || len(v) < 3 {return}
    gl.Uniform3uiv(location, i32(len(v) / 3), raw_data(v))
}

uniform_4_u32_slice :: proc "contextless" (location: i32, v: []u32) {
    if location < 0 || len(v) < 4 {return}
    gl.Uniform4uiv(location, i32(len(v) / 4), raw_data(v))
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
    gl.Uniform1fv(location, i32(len(v)), raw_data(v))
}

uniform_2_f32_slice :: proc "contextless" (location: i32, v: []f32) {
    if location < 0 || len(v) < 2 {return}
    gl.Uniform2fv(location, i32(len(v) / 2), raw_data(v))
}

uniform_3_f32_slice :: proc "contextless" (location: i32, v: []f32) {
    if location < 0 || len(v) < 3 {return}
    gl.Uniform3fv(location, i32(len(v) / 3), raw_data(v))
}

uniform_4_f32_slice :: proc "contextless" (location: i32, v: []f32) {
    if location < 0 || len(v) < 4 {return}
    gl.Uniform4fv(location, i32(len(v) / 4), raw_data(v))
}

uniform_matrix_2_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 4 {return}
    gl.UniformMatrix2fv(location, i32(len(v) / 4), transpose, raw_data(v))
}

uniform_matrix_2x3_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 6 {return}
    gl.UniformMatrix2x3fv(location, i32(len(v) / 6), transpose, raw_data(v))
}

uniform_matrix_2x4_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 8 {return}
    gl.UniformMatrix2x4fv(location, i32(len(v) / 8), transpose, raw_data(v))
}

uniform_matrix_3x2_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 6 {return}
    gl.UniformMatrix3x2fv(location, i32(len(v) / 6), transpose, raw_data(v))
}

uniform_matrix_3_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 9 {return}
    gl.UniformMatrix3fv(location, i32(len(v) / 9), transpose, raw_data(v))
}

uniform_matrix_3x4_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 12 {return}
    gl.UniformMatrix3x4fv(location, i32(len(v) / 12), transpose, raw_data(v))
}

uniform_matrix_4x2_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 8 {return}
    gl.UniformMatrix4x2fv(location, i32(len(v) / 8), transpose, raw_data(v))
}

uniform_matrix_4x3_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 12 {return}
    gl.UniformMatrix4x3fv(location, i32(len(v) / 12), transpose, raw_data(v))
}

uniform_matrix_4_f32_slice :: proc "contextless" (location: i32, transpose: bool, v: []f32) {
    if location < 0 || len(v) < 16 {return}
    gl.UniformMatrix4fv(location, i32(len(v) / 16), transpose, raw_data(v))
}

unmap_buffer :: proc "contextless" (target: u32) {
    gl.UnmapBuffer(target)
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
    if gl.impl_ColorMaski == nil {
        unimplemented_contextless("color_mask_draw_buffer requires OpenGL 3.0 / GLES 3.2")
    }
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
    return gl.MapBufferRange(target, int(offset), int(length), access)
}

flush_mapped_buffer_range :: proc "contextless" (target: u32, offset: i32, length: i32) {
    gl.FlushMappedBufferRange(target, int(offset), int(length))
}

invalidate_buffer_sub_data :: proc "contextless" (target: u32, offset: i32, length: i32) {
    if gl.impl_InvalidateBufferSubData == nil {
        unimplemented_contextless(
            "invalidate_buffer_sub_data requires OpenGL 4.3 / ARB_invalidate_subdata",
        )
    }
    gl.InvalidateBufferSubData(target, int(offset), int(length))
}

invalidate_framebuffer :: proc "contextless" (target: u32, attachments: []u32) {
    if gl.impl_InvalidateFramebuffer == nil {
        unimplemented_contextless("invalidate_framebuffer requires OpenGL 4.3 / GLES 3.0")
    }
    gl.InvalidateFramebuffer(target, i32(len(attachments)), raw_data(attachments))
}

invalidate_sub_framebuffer :: proc "contextless" (
    target: u32,
    attachments: []u32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) {
    if gl.impl_InvalidateSubFramebuffer == nil {
        unimplemented_contextless("invalidate_sub_framebuffer requires OpenGL 4.3 / GLES 3.0")
    }
    gl.InvalidateSubFramebuffer(
        target,
        i32(len(attachments)),
        raw_data(attachments),
        x,
        y,
        width,
        height,
    )
}

polygon_offset :: proc "contextless" (factor: f32, units: f32) {
    gl.PolygonOffset(factor, units)
}

polygon_offset_clamp :: proc "contextless" (factor: f32, units: f32, clamp: f32) {
    if gl.impl_PolygonOffsetClamp != nil {
        gl.PolygonOffsetClamp(factor, units, clamp)
    } else if glPolygonOffsetClampEXT != nil {
        glPolygonOffsetClampEXT(factor, units, clamp)
    }
}

polygon_mode :: proc "contextless" (face: u32, mode: u32) {
    if gl.impl_PolygonMode == nil {
        unimplemented_contextless("polygon_mode is not supported by this GL context")
    }
    gl.PolygonMode(face, mode)
}

finish :: proc "contextless" () {
    gl.Finish()
}

bind_texture :: proc "contextless" (target: u32, texture: Texture) {
    gl.BindTexture(target, u32(texture))
}

bind_texture_unit :: proc "contextless" (unit: u32, texture: Texture) {
    if gl.impl_BindTextureUnit == nil {
        unimplemented_contextless(
            "bind_texture_unit requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.BindTextureUnit(unit, u32(texture))
}

bind_sampler :: proc "contextless" (unit: u32, sampler: Sampler) {
    gl.BindSampler(unit, u32(sampler))
}

active_texture :: proc "contextless" (unit: u32) {
    gl.ActiveTexture(unit)
}

fence_sync :: proc "contextless" (condition: u32, flags: u32) -> Fence {
    if gl.impl_FenceSync == nil {
        unimplemented_contextless("Fence sync objects are not supported by this GL context")
    }
    return Fence(gl.FenceSync(condition, flags))
}

tex_parameter_f32 :: proc "contextless" (target: u32, parameter: u32, value: f32) {
    gl.TexParameterf(target, parameter, value)
}

tex_parameter_i32 :: proc "contextless" (target: u32, parameter: u32, value: i32) {
    gl.TexParameteri(target, parameter, value)
}

texture_parameter_i32 :: proc "contextless" (texture: Texture, parameter: u32, value: i32) {
    if gl.impl_TextureParameteri == nil {
        unimplemented_contextless(
            "texture_parameter_i32 requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.TextureParameteri(u32(texture), parameter, value)
}

tex_parameter_f32_slice :: proc "contextless" (target: u32, parameter: u32, values: []f32) {
    if len(values) == 0 {return}
    gl.TexParameterfv(target, parameter, raw_data(values))
}

tex_parameter_i32_slice :: proc "contextless" (target: u32, parameter: u32, values: []i32) {
    if len(values) == 0 {return}
    gl.TexParameteriv(target, parameter, raw_data(values))
}

tex_sub_image_1d :: proc "contextless" (
    target: u32,
    level: i32,
    x_offset: i32,
    width: i32,
    format: u32,
    type: u32,
    pixels: PixelUnpackData,
) {
    if gl.impl_TexSubImage1D == nil {
        unimplemented_contextless("tex_sub_image_1d is not supported by this GL context")
    }
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.TexSubImage1D(target, level, x_offset, width, format, type, ptr)
}

copy_tex_sub_image_1d :: proc "contextless" (
    target: u32,
    level: i32,
    x_offset: i32,
    x: i32,
    y: i32,
    width: i32,
) {
    if gl.impl_CopyTexSubImage1D == nil {
        unimplemented_contextless("copy_tex_sub_image_1d is not supported by this GL context")
    }
    gl.CopyTexSubImage1D(target, level, x_offset, x, y, width)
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
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.TexSubImage2D(target, level, x_offset, y_offset, width, height, format, type, ptr)
}

texture_sub_image_2d :: proc "contextless" (
    texture: Texture,
    level: i32,
    x_offset: i32,
    y_offset: i32,
    width: i32,
    height: i32,
    format: u32,
    type: u32,
    pixels: PixelUnpackData,
) {
    if gl.impl_TextureSubImage2D == nil {
        unimplemented_contextless(
            "texture_sub_image_2d requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.TextureSubImage2D(u32(texture), level, x_offset, y_offset, width, height, format, type, ptr)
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
    image_size: i32
    ptr: rawptr
    switch p in pixels {
    case []u8:
        image_size = i32(len(p))
        ptr = raw_data(p)
    case BufferRange:
        image_size = i32(p.end - p.start)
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
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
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
        ptr,
    )
}

texture_sub_image_3d :: proc "contextless" (
    texture: Texture,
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
    if gl.impl_TextureSubImage3D == nil {
        unimplemented_contextless(
            "texture_sub_image_3d requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.TextureSubImage3D(
        u32(texture),
        level,
        x_offset,
        y_offset,
        z_offset,
        width,
        height,
        depth,
        format,
        type,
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
    image_size: i32
    ptr: rawptr
    switch p in pixels {
    case []u8:
        image_size = i32(len(p))
        ptr = raw_data(p)
    case BufferRange:
        image_size = i32(p.end - p.start)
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
    if gl.impl_DepthRangef != nil {
        gl.DepthRangef(near, far)
        return
    }
    if gl.impl_DepthRange != nil {
        gl.DepthRange(f64(near), f64(far))
        return
    }
    unimplemented_contextless("depth_range requires OpenGL 1.0 / GLES 2.0")
}

depth_range_f64 :: proc "contextless" (near: f64, far: f64) {
    if supports_f64_precision() {
        gl.DepthRange(near, far)
    } else if gl.impl_DepthRangef != nil {
        gl.DepthRangef(f32(near), f32(far))
    }
}

depth_range :: proc "contextless" (near: f64, far: f64) {
    if supports_f64_precision() {
        depth_range_f64(near, far)
    } else {
        depth_range_f32(f32(near), f32(far))
    }
}

depth_range_f64_slice :: proc "contextless" (first: u32, count: i32, values: [][2]f64) {
    if len(values) == 0 || gl.impl_DepthRangeArrayv == nil {return}
    gl.DepthRangeArrayv(first, count, cast([^]f64)raw_data(values))
}

scissor :: proc "contextless" (x: i32, y: i32, width: i32, height: i32) {
    gl.Scissor(x, y, width, height)
}

scissor_slice :: proc "contextless" (first: u32, count: i32, scissors: [][4]i32) {
    if len(scissors) == 0 || gl.impl_ScissorArrayv == nil {return}
    gl.ScissorArrayv(first, count, cast([^]i32)raw_data(scissors))
}

vertex_array_attrib_binding_f32 :: proc "contextless" (
    vao: VertexArray,
    index: u32,
    binding_index: u32,
) {
    if gl.impl_VertexArrayAttribBinding == nil {
        unimplemented_contextless(
            "vertex_array_attrib_binding_f32 requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.VertexArrayAttribBinding(u32(vao), index, binding_index)
}

vertex_array_attrib_format_f32 :: proc "contextless" (
    vao: VertexArray,
    index: u32,
    size: i32,
    data_type: u32,
    normalized: bool,
    relative_offset: u32,
) {
    if gl.impl_VertexArrayAttribFormat == nil {
        unimplemented_contextless(
            "vertex_array_attrib_format_f32 requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.VertexArrayAttribFormat(u32(vao), index, size, data_type, normalized, relative_offset)
}

vertex_array_attrib_format_i32 :: proc "contextless" (
    vao: VertexArray,
    index: u32,
    size: i32,
    data_type: u32,
    relative_offset: u32,
) {
    if gl.impl_VertexArrayAttribIFormat == nil {
        unimplemented_contextless(
            "vertex_array_attrib_format_i32 requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.VertexArrayAttribIFormat(u32(vao), index, size, data_type, relative_offset)
}

vertex_array_attrib_format_f64 :: proc "contextless" (
    vao: VertexArray,
    index: u32,
    size: i32,
    data_type: u32,
    relative_offset: u32,
) {
    if gl.impl_VertexArrayAttribLFormat == nil {
        unimplemented_contextless(
            "vertex_array_attrib_format_f64 requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.VertexArrayAttribLFormat(u32(vao), index, size, data_type, relative_offset)
}

vertex_array_element_buffer :: proc "contextless" (vao: VertexArray, buffer: Buffer) {
    if gl.impl_VertexArrayElementBuffer == nil {
        unimplemented_contextless(
            "vertex_array_element_buffer requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.VertexArrayElementBuffer(u32(vao), u32(buffer))
}

vertex_array_vertex_buffer :: proc "contextless" (
    vao: VertexArray,
    binding_index: u32,
    buffer: Buffer,
    offset: i32,
    stride: i32,
) {
    if gl.impl_VertexArrayVertexBuffer == nil {
        unimplemented_contextless(
            "vertex_array_vertex_buffer requires OpenGL 4.5 / ARB_direct_state_access",
        )
    }
    gl.VertexArrayVertexBuffer(u32(vao), binding_index, u32(buffer), int(offset), stride)
}

vertex_attrib_divisor :: proc "contextless" (index: u32, divisor: u32) {
    gl.VertexAttribDivisor(index, divisor)
}

get_vertex_attrib_parameter_f32_slice :: proc "contextless" (
    index: u32,
    pname: u32,
    result: []f32,
) {
    if len(result) == 0 || gl.impl_GetVertexAttribfv == nil {return}
    gl.GetVertexAttribfv(index, pname, raw_data(result))
}

vertex_attrib_pointer :: proc "contextless" (
    index: u32,
    size: i32,
    data_type: u32,
    normalized: bool,
    stride: i32,
    offset: i32,
) {
    gl.VertexAttribPointer(index, size, data_type, normalized, stride, uintptr(offset))
}

vertex_attrib_pointer_i32 :: proc "contextless" (
    index: u32,
    size: i32,
    data_type: u32,
    stride: i32,
    offset: i32,
) {
    gl.VertexAttribIPointer(index, size, data_type, stride, uintptr(offset))
}

vertex_attrib_pointer_f64 :: proc "contextless" (
    index: u32,
    size: i32,
    data_type: u32,
    stride: i32,
    offset: i32,
) {
    if gl.impl_VertexAttribLPointer == nil {
        unimplemented_contextless(
            "vertex_attrib_pointer_f64 requires OpenGL 4.1 / ARB_vertex_attrib_64bit",
        )
    }
    gl.VertexAttribLPointer(index, size, data_type, stride, uintptr(offset))
}

vertex_attrib_format_f32 :: proc "contextless" (
    index: u32,
    size: i32,
    data_type: u32,
    normalized: bool,
    relative_offset: u32,
) {
    if gl.impl_VertexAttribFormat == nil {
        unimplemented_contextless(
            "vertex_attrib_format_f32 requires OpenGL 4.3 / ARB_vertex_attrib_binding",
        )
    }
    gl.VertexAttribFormat(index, size, data_type, normalized, relative_offset)
}

vertex_attrib_format_i32 :: proc "contextless" (
    index: u32,
    size: i32,
    data_type: u32,
    relative_offset: u32,
) {
    if gl.impl_VertexAttribIFormat == nil {
        unimplemented_contextless(
            "vertex_attrib_format_i32 requires OpenGL 4.3 / ARB_vertex_attrib_binding",
        )
    }
    gl.VertexAttribIFormat(index, size, data_type, relative_offset)
}

vertex_attrib_format_f64 :: proc "contextless" (
    index: u32,
    size: i32,
    data_type: u32,
    relative_offset: u32,
) {
    if gl.impl_VertexAttribLFormat == nil {
        unimplemented_contextless(
            "vertex_attrib_format_f64 requires OpenGL 4.1 / ARB_vertex_attrib_64bit",
        )
    }
    gl.VertexAttribLFormat(index, size, data_type, relative_offset)
}

vertex_attrib_1_f32 :: proc "contextless" (index: u32, x: f32) {
    gl.VertexAttrib1f(index, x)
}

vertex_attrib_2_f32 :: proc "contextless" (index: u32, x: f32, y: f32) {
    gl.VertexAttrib2f(index, x, y)
}

vertex_attrib_3_f32 :: proc "contextless" (index: u32, x: f32, y: f32, z: f32) {
    gl.VertexAttrib3f(index, x, y, z)
}

vertex_attrib_4_f32 :: proc "contextless" (index: u32, x: f32, y: f32, z: f32, w: f32) {
    gl.VertexAttrib4f(index, x, y, z, w)
}

vertex_attrib_4_i32 :: proc "contextless" (index: u32, x: i32, y: i32, z: i32, w: i32) {
    gl.VertexAttribI4i(index, x, y, z, w)
}

vertex_attrib_4_u32 :: proc "contextless" (index: u32, x: u32, y: u32, z: u32, w: u32) {
    gl.VertexAttribI4ui(index, x, y, z, w)
}

vertex_attrib_1_f32_slice :: proc "contextless" (index: u32, v: []f32) {
    if len(v) < 1 {return}
    gl.VertexAttrib1fv(index, raw_data(v))
}

vertex_attrib_2_f32_slice :: proc "contextless" (index: u32, v: []f32) {
    if len(v) < 2 {return}
    gl.VertexAttrib2fv(index, cast(^[2]f32)raw_data(v))
}

vertex_attrib_3_f32_slice :: proc "contextless" (index: u32, v: []f32) {
    if len(v) < 3 {return}
    gl.VertexAttrib3fv(index, cast(^[3]f32)raw_data(v))
}

vertex_attrib_4_f32_slice :: proc "contextless" (index: u32, v: []f32) {
    if len(v) < 4 {return}
    gl.VertexAttrib4fv(index, cast(^[4]f32)raw_data(v))
}

vertex_attrib_binding :: proc "contextless" (attrib_index: u32, binding_index: u32) {
    if gl.impl_VertexAttribBinding == nil {
        unimplemented_contextless(
            "vertex_attrib_binding requires OpenGL 4.3 / ARB_vertex_attrib_binding",
        )
    }
    gl.VertexAttribBinding(attrib_index, binding_index)
}

vertex_binding_divisor :: proc "contextless" (binding_index: u32, divisor: u32) {
    if gl.impl_VertexBindingDivisor == nil {
        unimplemented_contextless(
            "vertex_binding_divisor requires OpenGL 4.3 / ARB_vertex_attrib_binding",
        )
    }
    gl.VertexBindingDivisor(binding_index, divisor)
}

viewport :: proc "contextless" (x: i32, y: i32, width: i32, height: i32) {
    gl.Viewport(x, y, width, height)
}

viewport_f32_slice :: proc "contextless" (first: u32, count: i32, values: [4]f32) {
    if gl.impl_ViewportArrayv == nil {
        unimplemented_contextless("viewport_f32_slice requires OpenGL 4.1 / ARB_viewport_array")
    }
    values := values
    gl.ViewportArrayv(first, count, &values[0])
}

blend_equation :: proc "contextless" (mode: u32) {
    gl.BlendEquation(mode)
}

blend_equation_draw_buffer :: proc "contextless" (draw_buffer: u32, mode: u32) {
    if gl.impl_BlendEquationi == nil {
        unimplemented_contextless("blend_equation_draw_buffer requires OpenGL 2.0 / GLES 3.2")
    }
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
    if gl.impl_BlendEquationSeparatei == nil {
        unimplemented_contextless(
            "blend_equation_separate_draw_buffer requires OpenGL 2.0 / GLES 3.2",
        )
    }
    gl.BlendEquationSeparatei(draw_buffer, mode_rgb, mode_alpha)
}

blend_func :: proc "contextless" (src: u32, dst: u32) {
    gl.BlendFunc(src, dst)
}

blend_func_draw_buffer :: proc "contextless" (draw_buffer: u32, src: u32, dst: u32) {
    if gl.impl_BlendFunci == nil {
        unimplemented_contextless("blend_func_draw_buffer requires OpenGL 2.0 / GLES 3.2")
    }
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
    if gl.impl_BlendFuncSeparatei == nil {
        unimplemented_contextless("blend_func_separate_draw_buffer requires OpenGL 2.0 / GLES 3.2")
    }
    gl.BlendFuncSeparatei(draw_buffer, src_rgb, dst_rgb, src_alpha, dst_alpha)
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
    source: u32,
    msg_type: u32,
    severity: u32,
    ids: []u32,
    enabled: bool,
) {
    if gl.impl_DebugMessageControl != nil {
        gl.DebugMessageControl(source, msg_type, severity, i32(len(ids)), raw_data(ids), enabled)
    } else if glDebugMessageControlKHR != nil {
        glDebugMessageControlKHR(source, msg_type, severity, i32(len(ids)), raw_data(ids), enabled)
    }
}

debug_message_insert :: proc "contextless" (
    source: u32,
    msg_type: u32,
    id: u32,
    severity: u32,
    message: string,
) {
    if gl.impl_DebugMessageInsert != nil {
        gl.DebugMessageInsert(
            source,
            msg_type,
            id,
            severity,
            i32(len(message)),
            cstring(raw_data(message)),
        )
    } else if glDebugMessageInsertKHR != nil {
        glDebugMessageInsertKHR(
            source,
            msg_type,
            id,
            severity,
            i32(len(message)),
            cstring(raw_data(message)),
        )
    }
}

debug_message_callback :: proc "contextless" (callback: debug_proc_t, userParam: rawptr) {
    if gl.impl_DebugMessageCallback != nil {
        gl.DebugMessageCallback(callback, userParam)
    } else if glDebugMessageCallbackKHR != nil {
        glDebugMessageCallbackKHR(callback, userParam)
    }
}

get_debug_message_log :: proc(
    count: u32,
    allocator: runtime.Allocator,
) -> []DebugMessageLogEntry {
    if count == 0 {return nil}
    if gl.impl_GetDebugMessageLog == nil && glGetDebugMessageLogKHR == nil {
        return nil
    }
    max_len := get_parameter_i32(MAX_DEBUG_MESSAGE_LENGTH)
    if max_len <= 0 {
        max_len = 1024
    }
    ct := int(count)
    buf_size_u := ct * int(max_len)
    if buf_size_u > int(max(i32)) {
        buf_size_u = int(max(i32))
    }
    sources := make([]u32, ct, allocator)
    types := make([]u32, ct, allocator)
    ids := make([]u32, ct, allocator)
    severities := make([]u32, ct, allocator)
    lengths := make([]i32, ct, allocator)
    message_log := make([]u8, buf_size_u, allocator)
    defer delete(sources, allocator)
    defer delete(types, allocator)
    defer delete(ids, allocator)
    defer delete(severities, allocator)
    defer delete(lengths, allocator)
    defer delete(message_log, allocator)

    received: u32
    if gl.impl_GetDebugMessageLog != nil {
        received = gl.GetDebugMessageLog(
            count,
            i32(buf_size_u),
            raw_data(sources),
            raw_data(types),
            raw_data(ids),
            raw_data(severities),
            raw_data(lengths),
            raw_data(message_log),
        )
    } else {
        received = glGetDebugMessageLogKHR(
            count,
            i32(buf_size_u),
            raw_data(sources),
            raw_data(types),
            raw_data(ids),
            raw_data(severities),
            raw_data(lengths),
            raw_data(message_log),
        )
    }
    n := int(received)
    if n > ct {n = ct}
    entries := make([]DebugMessageLogEntry, n, allocator)
    offset := 0
    for i in 0 ..< n {
        entry := DebugMessageLogEntry {
            source   = sources[i],
            msg_type = types[i],
            id       = ids[i],
            severity = severities[i],
        }
        msg_len := 0
        for offset + msg_len < len(message_log) && message_log[offset + msg_len] != 0 {
            msg_len += 1
        }
        if msg_len > 0 {
            entry.message = strings.clone(string(message_log[offset:offset + msg_len]), allocator)
        }
        entries[i] = entry
        step := int(lengths[i])
        if step <= 0 {
            step = msg_len + 1
        }
        offset += step
        if offset >= len(message_log) {
            offset = len(message_log)
        }
    }
    return entries
}

push_debug_group :: proc "contextless" (source: u32, id: u32, message: string) {
    if gl.impl_PushDebugGroup != nil {
        gl.PushDebugGroup(source, id, i32(len(message)), cstring(raw_data(message)))
    } else if glPushDebugGroupKHR != nil {
        glPushDebugGroupKHR(source, id, i32(len(message)), cstring(raw_data(message)))
    }
}

pop_debug_group :: proc "contextless" () {
    if gl.impl_PopDebugGroup != nil {
        gl.PopDebugGroup()
    } else if glPopDebugGroupKHR != nil {
        glPopDebugGroupKHR()
    }
}

object_label :: proc "contextless" (
    #any_int identifier: u32,
    name: u32,
    label: string,
    loc := #caller_location,
) {
    length := i32(len(label))
    if gl.impl_ObjectLabel != nil {
        gl.ObjectLabel(identifier, name, length, cstring(raw_data(label)))
    } else if glObjectLabelKHR != nil {
        glObjectLabelKHR(identifier, name, length, cstring(raw_data(label)))
    }
}

get_object_label :: proc "contextless" (identifier: u32, name: u32, buf: []u8) -> string {
    if len(buf) == 0 {
        return ""
    }
    length: i32
    if gl.impl_GetObjectLabel != nil {
        gl.GetObjectLabel(identifier, name, i32(len(buf)), &length, raw_data(buf))
    } else if glGetObjectLabelKHR != nil {
        glGetObjectLabelKHR(identifier, name, i32(len(buf)), &length, raw_data(buf))
    } else {
        return ""
    }
    n := int(length)
    if n < 0 {n = 0}
    if n > len(buf) {n = len(buf)}
    for i in 0 ..< n {
        if buf[i] == 0 {
            n = i
            break
        }
    }
    return string(buf[:n])
}

object_ptr_label :: proc "contextless" (sync: Fence, label: string) {
    ptr := rawptr(sync)
    length := i32(len(label))
    if gl.impl_ObjectPtrLabel != nil {
        gl.ObjectPtrLabel(ptr, length, cstring(raw_data(label)))
    } else if glObjectPtrLabelKHR != nil {
        glObjectPtrLabelKHR(ptr, length, cstring(raw_data(label)))
    }
}

get_object_ptr_label :: proc "contextless" (sync: Fence, buf: []u8) -> string {
    if len(buf) == 0 {
        return ""
    }
    ptr := rawptr(sync)
    length: i32
    if gl.impl_GetObjectPtrLabel != nil {
        gl.GetObjectPtrLabel(ptr, i32(len(buf)), &length, raw_data(buf))
    } else if glGetObjectPtrLabelKHR != nil {
        glGetObjectPtrLabelKHR(ptr, i32(len(buf)), &length, raw_data(buf))
    } else {
        return ""
    }
    n := int(length)
    if n < 0 {n = 0}
    if n > len(buf) {n = len(buf)}
    for i in 0 ..< n {
        if buf[i] == 0 {
            n = i
            break
        }
    }
    return string(buf[:n])
}

get_uniform_block_index :: proc(program: Program, name: string) -> u32 {
    if gl.impl_GetUniformBlockIndex == nil {
        return INVALID_INDEX
    }
    return gl.GetUniformBlockIndex(u32(program), temp_cstring(name))
}

get_uniform_indices :: proc(program: Program, names: []string, out: []u32) -> []u32 {
    if gl.impl_GetUniformIndices == nil {
        return out[:0]
    }
    n := min(len(names), len(out))
    if n == 0 {
        return out[:0]
    }
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    c_names := make([]cstring, n, context.temp_allocator)
    for i in 0 ..< n {
        c_names[i] = strings.clone_to_cstring(names[i], context.temp_allocator)
    }
    gl.GetUniformIndices(u32(program), i32(n), raw_data(c_names), raw_data(out))
    return out[:n]
}

uniform_block_binding :: proc "contextless" (program: Program, index: u32, binding: u32) {
    if gl.impl_UniformBlockBinding == nil {
        unimplemented_contextless("Uniform blocks are not supported by this GL context")
    }
    gl.UniformBlockBinding(u32(program), index, binding)
}

get_shader_storage_block_index :: proc(program: Program, name: string) -> u32 {
    if gl.impl_GetProgramResourceIndex == nil {
        return INVALID_INDEX
    }
    return gl.GetProgramResourceIndex(u32(program), SHADER_STORAGE_BLOCK, temp_cstring(name))
}

shader_storage_block_binding :: proc "contextless" (program: Program, index: u32, binding: u32) {
    if gl.impl_ShaderStorageBlockBinding == nil {
        unimplemented_contextless("Shader storage blocks are not supported by this GL context")
    }
    gl.ShaderStorageBlockBinding(u32(program), index, binding)
}

read_buffer :: proc "contextless" (src: u32) {
    gl.ReadBuffer(src)
}

named_framebuffer_read_buffer :: proc "contextless" (framebuffer: Framebuffer, src: u32) {
    if gl.impl_NamedFramebufferReadBuffer != nil {
        gl.NamedFramebufferReadBuffer(u32(framebuffer), src)
        return
    }
    prev: i32
    gl.GetIntegerv(READ_FRAMEBUFFER_BINDING, &prev)
    gl.BindFramebuffer(READ_FRAMEBUFFER, u32(framebuffer))
    gl.ReadBuffer(src)
    gl.BindFramebuffer(READ_FRAMEBUFFER, u32(prev))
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
    ptr: rawptr
    switch p in pixels {
    case []u8:
        ptr = raw_data(p)
    case BufferOffset:
        ptr = rawptr(uintptr(p))
    }
    gl.ReadPixels(x, y, width, height, format, gltype, ptr)
}

get_query :: proc "contextless" (target: u32, pname: u32) -> u32 {
    value: i32 = 0
    if gl.impl_GetQueryiv != nil {
        gl.GetQueryiv(target, pname, &value)
    }
    return u32(value)
}

begin_query :: proc "contextless" (target: u32, query: Query) {
    if gl.impl_BeginQuery != nil {
        gl.BeginQuery(target, u32(query))
    } else if glBeginQueryEXT != nil {
        glBeginQueryEXT(target, u32(query))
    } else {
        unimplemented_contextless("Query objects are not supported by this GL context")
    }
}

end_query :: proc "contextless" (target: u32) {
    if gl.impl_EndQuery != nil {
        gl.EndQuery(target)
    } else if glEndQueryEXT != nil {
        glEndQueryEXT(target)
    }
}

query_counter :: proc "contextless" (query: Query, target: u32) {
    if gl.impl_QueryCounter != nil {
        gl.QueryCounter(u32(query), target)
    } else if glQueryCounterEXT != nil {
        glQueryCounterEXT(u32(query), target)
    } else {
        unimplemented_contextless("Timer queries are not supported by this GL context")
    }
}

get_query_parameter_u32 :: proc "contextless" (query: Query, parameter: u32) -> u32 {
    value: u32 = 0
    if gl.impl_GetQueryObjectuiv != nil {
        gl.GetQueryObjectuiv(u32(query), parameter, &value)
    } else if glGetQueryObjectuivEXT != nil {
        glGetQueryObjectuivEXT(u32(query), parameter, &value)
    }
    return value
}

get_query_parameter_u64 :: proc "contextless" (query: Query, parameter: u32) -> u64 {
    value: u64 = 0
    if gl.impl_GetQueryObjectui64v != nil {
        gl.GetQueryObjectui64v(u32(query), parameter, &value)
    } else if glGetQueryObjectui64vEXT != nil {
        glGetQueryObjectui64vEXT(u32(query), parameter, &value)
    }
    return value
}

get_query_parameter_u64_with_offset :: proc "contextless" (
    query: Query,
    parameter: u32,
    offset: u64,
) {
    if offset == 0 {return}
    dest := cast(^u64)uintptr(offset)
    if gl.impl_GetQueryObjectui64v != nil {
        gl.GetQueryObjectui64v(u32(query), parameter, dest)
    } else if glGetQueryObjectui64vEXT != nil {
        glGetQueryObjectui64vEXT(u32(query), parameter, dest)
    }
}

create_transform_feedback :: proc "contextless" () -> TransformFeedback {
    name: u32 = 0
    if gl.impl_GenTransformFeedbacks != nil {
        gl.GenTransformFeedbacks(1, &name)
    } else if gl.impl_CreateTransformFeedbacks != nil {
        gl.CreateTransformFeedbacks(1, &name)
    } else {
        unimplemented_contextless(
            "Transform feedback objects are not supported by this GL context",
        )
    }
    return TransformFeedback(name)
}

is_transform_feedback :: proc "contextless" (transform_feedback: TransformFeedback) -> bool {
    if gl.impl_IsTransformFeedback == nil {return false}
    return gl.IsTransformFeedback(u32(transform_feedback))
}

delete_transform_feedback :: proc "contextless" (transform_feedback: TransformFeedback) {
    if gl.impl_DeleteTransformFeedbacks == nil {return}
    id := u32(transform_feedback)
    gl.DeleteTransformFeedbacks(1, &id)
}

bind_transform_feedback :: proc "contextless" (
    target: u32,
    transform_feedback: TransformFeedback,
) {
    if gl.impl_BindTransformFeedback == nil {
        unimplemented_contextless(
            "Transform feedback objects are not supported by this GL context",
        )
    }
    gl.BindTransformFeedback(target, u32(transform_feedback))
}

begin_transform_feedback :: proc "contextless" (primitive_mode: u32) {
    if gl.impl_BeginTransformFeedback == nil {
        unimplemented_contextless("Transform feedback is not supported by this GL context")
    }
    gl.BeginTransformFeedback(primitive_mode)
}

end_transform_feedback :: proc "contextless" () {
    if gl.impl_EndTransformFeedback != nil {
        gl.EndTransformFeedback()
    }
}

pause_transform_feedback :: proc "contextless" () {
    if gl.impl_PauseTransformFeedback != nil {
        gl.PauseTransformFeedback()
    }
}

resume_transform_feedback :: proc "contextless" () {
    if gl.impl_ResumeTransformFeedback != nil {
        gl.ResumeTransformFeedback()
    }
}

transform_feedback_varyings :: proc(program: Program, varyings: []string, buffer_mode: u32) {
    if gl.impl_TransformFeedbackVaryings == nil {
        unimplemented("Transform feedback is not supported by this GL context")
    }
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    c_varyings := make([]cstring, len(varyings), context.temp_allocator)
    for i in 0 ..< len(varyings) {
        c_varyings[i] = strings.clone_to_cstring(varyings[i], context.temp_allocator)
    }
    gl.TransformFeedbackVaryings(
        u32(program),
        i32(len(c_varyings)),
        raw_data(c_varyings),
        buffer_mode,
    )
}

get_transform_feedback_varying :: proc "contextless" (
    program: Program,
    index: u32,
    name_buf: []u8,
) -> ActiveTransformFeedback {
    info: ActiveTransformFeedback
    if len(name_buf) == 0 || gl.impl_GetTransformFeedbackVarying == nil {
        return info
    }
    gl.GetTransformFeedbackVarying(
        u32(program),
        index,
        i32(len(name_buf)),
        nil,
        &info.size,
        &info.tftype,
        raw_data(name_buf),
    )
    n := 0
    for n < len(name_buf) && name_buf[n] != 0 {
        n += 1
    }
    info.name = string(name_buf[:n])
    return info
}

memory_barrier :: proc "contextless" (barriers: u32) {
    if gl.impl_MemoryBarrier == nil {
        unimplemented_contextless("Memory barriers require OpenGL 4.2 / GLES 3.1")
    }
    gl.MemoryBarrier(barriers)
}

memory_barrier_by_region :: proc "contextless" (barriers: u32) {
    if gl.impl_MemoryBarrierByRegion == nil {
        unimplemented_contextless("Memory barriers require OpenGL 4.5 / GLES 3.1")
    }
    gl.MemoryBarrierByRegion(barriers)
}

bind_image_texture :: proc "contextless" (
    unit: u32,
    texture: Texture,
    level: i32,
    layered: bool,
    layer: i32,
    access: u32,
    format: u32,
) {
    if gl.impl_BindImageTexture == nil {
        unimplemented_contextless("Image load/store requires OpenGL 4.2 / GLES 3.1")
    }
    gl.BindImageTexture(unit, u32(texture), level, layered, layer, access, format)
}

get_active_uniform_block_parameter_i32 :: proc "contextless" (
    program: Program,
    uniform_block_index: u32,
    parameter: u32,
) -> i32 {
    if gl.impl_GetActiveUniformBlockiv == nil {return 0}
    value: i32
    gl.GetActiveUniformBlockiv(u32(program), uniform_block_index, parameter, &value)
    return value
}

get_active_uniform_block_parameter_i32_slice :: proc "contextless" (
    program: Program,
    uniform_block_index: u32,
    parameter: u32,
    out: []i32,
) {
    if len(out) == 0 || gl.impl_GetActiveUniformBlockiv == nil {return}
    gl.GetActiveUniformBlockiv(u32(program), uniform_block_index, parameter, raw_data(out))
}

get_active_uniform_block_name :: proc "contextless" (
    program: Program,
    uniform_block_index: u32,
    name_buf: []u8,
) -> string {
    if len(name_buf) == 0 || gl.impl_GetActiveUniformBlockName == nil {
        return ""
    }
    length: i32
    gl.GetActiveUniformBlockName(
        u32(program),
        uniform_block_index,
        i32(len(name_buf)),
        &length,
        raw_data(name_buf),
    )
    n := int(length)
    if n < 0 {n = 0}
    if n > len(name_buf) {n = len(name_buf)}
    for i in 0 ..< n {
        if name_buf[i] == 0 {
            n = i
            break
        }
    }
    return string(name_buf[:n])
}

max_shader_compiler_threads :: proc "contextless" (count: u32) {
    if glMaxShaderCompilerThreadsKHR != nil {
        glMaxShaderCompilerThreadsKHR(count)
    } else if glMaxShaderCompilerThreadsARB != nil {
        glMaxShaderCompilerThreadsARB(count)
    }
}

hint :: proc "contextless" (target: u32, mode: u32) {
    if gl.impl_Hint != nil {
        gl.Hint(target, mode)
    }
}

sample_coverage :: proc "contextless" (value: f32, invert: bool) {
    if gl.impl_SampleCoverage != nil {
        gl.SampleCoverage(value, invert)
    }
}

get_internal_format_i32_slice :: proc "contextless" (
    target: u32,
    internal_format: u32,
    pname: u32,
    result: []i32,
) {
    if len(result) == 0 || gl.impl_GetInternalformativ == nil {return}
    gl.GetInternalformativ(target, internal_format, pname, i32(len(result)), raw_data(result))
}
