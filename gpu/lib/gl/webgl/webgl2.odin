package webgl

foreign import "webgl2"

import "base:intrinsics"
import "base:runtime"
import glm "core:math/linalg/glsl"

IsWebGL2Supported :: proc "contextless" () -> bool {
    major, minor: i32
    GetWebGLVersion(&major, &minor)
    return major >= 2
}

@(default_calling_convention = "contextless")
foreign webgl2 {
    /* u32 objects */
    CopyBufferSubData :: proc(readTarget, writeTarget: u32, readOffset, writeOffset: int, size: int) ---
    GetBufferSubData  :: proc(target: u32, srcByteOffset: int, dst_buffer: []byte, dstOffset: int = 0, length: int = 0) ---

    /* Framebuffer objects */
    BlitFramebuffer                :: proc(srcX0, srcY0, srcX1, srcY1, dstX0, dstY0, dstX1, dstY1: i32, mask: u32, filter: u32) ---
    FramebufferTextureLayer        :: proc(target: u32, attachment: u32, texture: u32, level: i32, layer: i32) ---
    FramebufferTextureMultiviewOVR :: proc(target: u32, attachment: u32, texture: u32, level: i32, baseViewIndex: i32, numViews: i32) ---
    ProvokingVertexWEBGL           :: proc(mode: u32) ---
    InvalidateFramebuffer          :: proc(target: u32, attachments: []u32) ---
    InvalidateSubFramebuffer       :: proc(target: u32, attachments: []u32, x, y, width, height: i32) ---
    ReadBuffer                     :: proc(src: u32) ---

    /* Renderbuffer objects */
    RenderbufferStorageMultisample :: proc(target: u32, samples: i32, internalformat: u32, width, height: i32) ---

    /* u32 objects */
    TexStorage2D            :: proc(target: u32, levels: i32, internalformat: u32, width, height: i32) ---
    TexStorage3D            :: proc(target: u32, levels: i32, internalformat: u32, width, height, depth: i32) ---
    TexImage3D              :: proc(target: u32, level: i32, internalformat: u32, width, height, depth: i32, border: i32, format, type: u32, size: int, data: rawptr) ---
    TexSubImage3D           :: proc(target: u32, level: i32, xoffset, yoffset, zoffset, width, height, depth: i32, format, type: u32, size: int, data: rawptr) ---
    TexSubImage2DExternal   :: proc(target: u32, level: i32, xoffset, yoffset, width, height: i32, format, type, sourceKind: u32, sourceSelector: string) -> bool ---
    TexSubImage3DExternal   :: proc(target: u32, level: i32, xoffset, yoffset, zoffset, width, height, depth: i32, format, type, sourceKind: u32, sourceSelector: string) -> bool ---
    CompressedTexImage3D    :: proc(target: u32, level: i32, internalformat: u32, width, height, depth: i32, border: i32, imageSize: int, data: rawptr) ---
    CompressedTexSubImage3D :: proc(target: u32, level: i32, xoffset, yoffset, zoffset: i32, width, height, depth: i32, format: u32, imageSize: int, data: rawptr) ---
    CopyTexSubImage3D       :: proc(target: u32, level: i32, xoffset, yoffset, zoffset: i32, x, y, width, height: i32) ---

    /* Programs and shaders */
    GetFragDataLocation :: proc(program: u32, name: string) -> i32 ---

    /* Uniforms */
    Uniform1ui :: proc(location: i32, v0: u32) ---
    Uniform2ui :: proc(location: i32, v0: u32, v1: u32) ---
    Uniform3ui :: proc(location: i32, v0: u32, v1: u32, v2: u32) ---
    Uniform4ui :: proc(location: i32, v0: u32, v1: u32, v2: u32, v3: u32) ---

    /* Vertex attribs */
    VertexAttribI4i      :: proc(index: i32, x, y, z, w: i32) ---
    VertexAttribI4ui     :: proc(index: i32, x, y, z, w: u32) ---
    VertexAttribIPointer :: proc(index: i32, size: int, type: u32, stride: int, offset: uintptr) ---

    /* Writing to the drawing buffer */
    VertexAttribDivisor   :: proc(index: u32, divisor: u32) ---
    DrawArraysInstanced   :: proc(mode: u32, first, count: int, instanceCount: int) ---
    DrawElementsInstanced :: proc(mode: u32, count: int, type: u32, offset: int, instanceCount: int) ---
    DrawRangeElements     :: proc(mode: u32, start, end, count: int, type: u32, offset: int) ---

    /* Multiple Render Targets */
    DrawBuffers    :: proc(buffers: []u32) ---
    ClearBufferfv  :: proc(buffer: u32, drawbuffer: i32, values: []f32) ---
    ClearBufferiv  :: proc(buffer: u32, drawbuffer: i32, values: []i32) ---
    ClearBufferuiv :: proc(buffer: u32, drawbuffer: i32, values: []u32) ---
    ClearBufferfi  :: proc(buffer: u32, drawbuffer: i32, depth: f32, stencil: i32) ---

    CreateQuery :: proc() -> u32 ---
    DeleteQuery :: proc(query: u32) ---
    IsQuery     :: proc(query: u32) -> bool ---
    BeginQuery  :: proc(target: u32, query: u32) ---
    EndQuery    :: proc(target: u32) ---
    GetQuery    :: proc(target, pname: u32) -> u32 ---

    CreateSampler     :: proc() -> u32 ---
    DeleteSampler     :: proc(sampler: u32) ---
    IsSampler         :: proc(sampler: u32) -> bool ---
    BindSampler       :: proc(unit: u32, sampler: u32) ---
    SamplerParameteri :: proc(sampler: u32, pname: u32, param: i32) ---
    SamplerParameterf :: proc(sampler: u32, pname: u32, param: f32) ---

    FenceSync      :: proc(condition: u32, flags: u32) -> u32 ---
    IsSync         :: proc(sync: u32) -> bool ---
    DeleteSync     :: proc(sync: u32) ---
    ClientWaitSync :: proc(sync: u32, flags: u32, timeout: u64) -> u32 ---
    WaitSync       :: proc(sync: u32, flags: u32, timeout: i64) ---

    CreateTransformFeedback   :: proc() -> u32 ---
    DeleteTransformFeedback   :: proc(tf: u32) ---
    IsTransformFeedback       :: proc(tf: u32) -> bool ---
    BindTransformFeedback     :: proc(target: u32, tf: u32) ---
    BeginTransformFeedback    :: proc(primitiveMode: u32) ---
    EndTransformFeedback      :: proc() ---
    TransformFeedbackVaryings :: proc(program: u32, varyings: []string, bufferMode: u32) ---
    PauseTransformFeedback    :: proc() ---
    ResumeTransformFeedback   :: proc() ---

    BindBufferBase       :: proc(target: u32, index: i32, buffer: u32) ---
    BindBufferRange      :: proc(target: u32, index: i32, buffer: u32, offset: int, size: int) ---
    GetUniformBlockIndex :: proc(program: u32, uniformBlockName: string) -> i32 ---
    UniformBlockBinding  :: proc(program: u32, uniformBlockIndex: i32, uniformBlockBinding: i32) ---

    // if `pname` is `UNIFORM_BLOCK_ACTIVE_UNIFORM_INDICES` then an array will be written at
    // `params`, in that case the length `params` need to have is given first querying using `pname`
    // `UNIFORM_BLOCK_ACTIVE_UNIFORMS`.
    GetActiveUniformBlockParameter :: proc(program: u32, uniformBlockIndex: i32, pname: u32, params: []i32) ---
    GetActiveUniforms              :: proc(program: u32, uniformIndices: []u32, pname: u32, res: []i32) ---

    CreateVertexArray :: proc() -> u32 ---
    DeleteVertexArray :: proc(vertexArray: u32) ---
    IsVertexArray     :: proc(vertexArray: u32) -> bool ---
    BindVertexArray   :: proc(vertexArray: u32) ---

    GetIndexedParameter :: proc(target: u32, index: u32, data: ^i32) ---
    GetQueryParameter   :: proc(query: u32, name: u32) -> f64 ---

    /* Extended WebGL2 Bridge */
    GetIndexedParameterF64      :: proc(target: u32, index: u32) -> f64 ---
    GetSamplerParameterI32      :: proc(sampler: u32, pname: u32) -> i32 ---
    GetSamplerParameterF32      :: proc(sampler: u32, pname: u32) -> f32 ---
    GetSamplerParameterF32Array :: proc(sampler: u32, pname: u32, out: []f32) ---
    SamplerParameterfv          :: proc(sampler: u32, pname: u32, values: []f32) ---
    SamplerParameteriv          :: proc(sampler: u32, pname: u32, values: []i32) ---
    GetSyncParameterI32         :: proc(sync: u32, pname: u32) -> i32 ---
    QueryCounter                :: proc(query: u32, target: u32) -> bool ---
    GetUniformIndices           :: proc(program: u32, names: []string, out: []u32) ---
    GetInternalFormatParameter  :: proc(target: u32, internalformat: u32, pname: u32, out: []i32) ---

    ColorMaski             :: proc(index: u32, r, g, b, a: bool) ---
    Enablei                :: proc(cap: u32, index: u32) ---
    Disablei               :: proc(cap: u32, index: u32) ---
    BlendFunci             :: proc(draw_buffer, src, dst: u32) ---
    BlendEquationi         :: proc(draw_buffer, mode: u32) ---
    BlendEquationSeparatei :: proc(draw_buffer, mode_rgb, mode_alpha: u32) ---
    BlendFuncSeparatei     :: proc(draw_buffer, src_rgb, dst_rgb, src_alpha, dst_alpha: u32) ---
    PolygonOffsetClampEXT  :: proc(factor, units, clamp: f32) ---

    @(link_name = "Uniform1uivSlice")
    Uniform1uiv_raw :: proc(location: i32, count: i32, value: [^]u32) ---
    @(link_name = "Uniform2uivSlice")
    Uniform2uiv_raw :: proc(location: i32, count: i32, value: [^]u32) ---
    @(link_name = "Uniform3uivSlice")
    Uniform3uiv_raw :: proc(location: i32, count: i32, value: [^]u32) ---
    @(link_name = "Uniform4uivSlice")
    Uniform4uiv_raw :: proc(location: i32, count: i32, value: [^]u32) ---

    @(link_name = "UniformMatrix2x3fvSlice")
    UniformMatrix2x3fv_raw :: proc(location: i32, transpose: bool, value: [^]f32, count: i32) ---
    @(link_name = "UniformMatrix2x4fvSlice")
    UniformMatrix2x4fv_raw :: proc(location: i32, transpose: bool, value: [^]f32, count: i32) ---
    @(link_name = "UniformMatrix3x2fvSlice")
    UniformMatrix3x2fv_raw :: proc(location: i32, transpose: bool, value: [^]f32, count: i32) ---
    @(link_name = "UniformMatrix3x4fvSlice")
    UniformMatrix3x4fv_raw :: proc(location: i32, transpose: bool, value: [^]f32, count: i32) ---
    @(link_name = "UniformMatrix4x2fvSlice")
    UniformMatrix4x2fv_raw :: proc(location: i32, transpose: bool, value: [^]f32, count: i32) ---
    @(link_name = "UniformMatrix4x3fvSlice")
    UniformMatrix4x3fv_raw :: proc(location: i32, transpose: bool, value: [^]f32, count: i32) ---

    /* Named (DSA) emulation helpers */
    NamedBufferData                           :: proc(buffer: u32, size: int, data: rawptr, usage: u32) ---
    NamedBufferSubData                        :: proc(buffer: u32, offset: int, size: int, data: rawptr) ---
    BlitNamedFramebuffer                      :: proc(readFb, drawFb: u32, srcX0, srcY0, srcX1, srcY1, dstX0, dstY0, dstX1, dstY1: i32, mask, filter: u32) ---
    NamedFramebufferRenderbuffer              :: proc(framebuffer: u32, attachment: u32, renderbufferTarget: u32, renderbuffer: u32) ---
    NamedFramebufferTexture                   :: proc(framebuffer: u32, attachment: u32, texture: u32, level: i32) ---
    NamedFramebufferTextureLayer              :: proc(framebuffer: u32, attachment: u32, texture: u32, level: i32, layer: i32) ---
    NamedFramebufferDrawBuffer                :: proc(framebuffer: u32, drawBuffer: u32) ---
    NamedFramebufferDrawBuffers               :: proc(framebuffer: u32, buffers: []u32) ---
    NamedFramebufferReadBuffer                :: proc(framebuffer: u32, src: u32) ---
    CheckNamedFramebufferStatus               :: proc(framebuffer: u32, target: u32) -> u32 ---
    ClearNamedFramebufferiv                   :: proc(framebuffer: u32, target: u32, drawBuffer: i32, values: []i32) ---
    ClearNamedFramebufferuiv                  :: proc(framebuffer: u32, target: u32, drawBuffer: i32, values: []u32) ---
    ClearNamedFramebufferfv                   :: proc(framebuffer: u32, target: u32, drawBuffer: i32, values: []f32) ---
    ClearNamedFramebufferfi                   :: proc(framebuffer: u32, target: u32, drawBuffer: i32, depth: f32, stencil: i32) ---
    GetNamedFramebufferAttachmentParameterI32 :: proc(framebuffer: u32, attachment: u32, pname: u32) -> i32 ---
    EnableVertexArrayAttrib                   :: proc(vao: u32, index: u32) ---
}

GetActiveUniformBlockNameBuf :: proc "contextless" (
    program: u32,
    uniformBlockIndex: i32,
    buf: []byte,
) -> string {
    foreign webgl2 {
        @(link_name = "GetActiveUniformBlockName")
        _GetActiveUniformBlockName :: proc "contextless" (program: u32, uniformBlockIndex: i32, buf: []byte, length: ^int) ---
    }
    n: int
    _GetActiveUniformBlockName(program, uniformBlockIndex, buf, &n)
    if n < 0 {n = 0}
    if n > len(buf) {n = len(buf)}
    return string(buf[:n])
}

GetActiveUniformBlockNameAlloc :: proc(
    program: u32,
    uniformBlockIndex: i32,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> string {
    foreign webgl2 {
        @(link_name = "GetActiveUniformBlockName")
        _GetActiveUniformBlockName :: proc "contextless" (program: u32, uniformBlockIndex: i32, buf: []byte, length: ^int) ---
    }
    n: int
    _GetActiveUniformBlockName(program, uniformBlockIndex, {}, &n)

    if n > 0 {
        buf := make([]byte, n, allocator, loc)
        _GetActiveUniformBlockName(program, uniformBlockIndex, buf, &n)
        assert(n == len(buf))
        return string(buf[:n])
    }

    return ""
}

GetActiveUniformBlockName :: proc {
    GetActiveUniformBlockNameBuf,
    GetActiveUniformBlockNameAlloc,
}

Uniform1uiv :: proc "contextless" (location: i32, v: u32) {
    Uniform1ui(location, v)
}

Uniform2uiv :: proc "contextless" (location: i32, v: glm.uvec2) {
    Uniform2ui(location, v.x, v.y)
}

Uniform3uiv :: proc "contextless" (location: i32, v: glm.uvec3) {
    Uniform3ui(location, v.x, v.y, v.z)
}

Uniform4uiv :: proc "contextless" (location: i32, v: glm.uvec4) {
    Uniform4ui(location, v.x, v.y, v.z, v.w)
}

UniformMatrix3x2fv :: proc "contextless" (location: i32, m: glm.mat3x2) {
    foreign webgl2 {
        @(link_name = "UniformMatrix3x2fv")
        _UniformMatrix3x2fv :: proc "contextless" (location: i32, addr: [^]f32) ---
    }
    array := intrinsics.matrix_flatten(m)
    _UniformMatrix3x2fv(location, &array[0])
}

UniformMatrix4x2fv :: proc "contextless" (location: i32, m: glm.mat4x2) {
    foreign webgl2 {
        @(link_name = "UniformMatrix4x2fv")
        _UniformMatrix4x2fv :: proc "contextless" (location: i32, addr: [^]f32) ---
    }
    array := intrinsics.matrix_flatten(m)
    _UniformMatrix4x2fv(location, &array[0])
}

UniformMatrix2x3fv :: proc "contextless" (location: i32, m: glm.mat2x3) {
    foreign webgl2 {
        @(link_name = "UniformMatrix2x3fv")
        _UniformMatrix2x3fv :: proc "contextless" (location: i32, addr: [^]f32) ---
    }
    array := intrinsics.matrix_flatten(m)
    _UniformMatrix2x3fv(location, &array[0])
}

UniformMatrix4x3fv :: proc "contextless" (location: i32, m: glm.mat4x3) {
    foreign webgl2 {
        @(link_name = "UniformMatrix4x3fv")
        _UniformMatrix4x3fv :: proc "contextless" (location: i32, addr: [^]f32) ---
    }
    array := intrinsics.matrix_flatten(m)
    _UniformMatrix4x3fv(location, &array[0])
}

UniformMatrix2x4fv :: proc "contextless" (location: i32, m: glm.mat2x4) {
    foreign webgl2 {
        @(link_name = "UniformMatrix2x4fv")
        _UniformMatrix2x4fv :: proc "contextless" (location: i32, addr: [^]f32) ---
    }
    array := intrinsics.matrix_flatten(m)
    _UniformMatrix2x4fv(location, &array[0])
}

UniformMatrix3x4fv :: proc "contextless" (location: i32, m: glm.mat3x4) {
    foreign webgl2 {
        @(link_name = "UniformMatrix3x4fv")
        _UniformMatrix3x4fv :: proc "contextless" (location: i32, addr: [^]f32) ---
    }
    array := intrinsics.matrix_flatten(m)
    _UniformMatrix3x4fv(location, &array[0])
}

VertexAttribI4iv :: proc "contextless" (index: i32, v: glm.ivec4) {
    VertexAttribI4i(index, v.x, v.y, v.z, v.w)
}

VertexAttribI4uiv :: proc "contextless" (index: i32, v: glm.uvec4) {
    VertexAttribI4ui(index, v.x, v.y, v.z, v.w)
}

GetTransformFeedbackVaryingBuf :: proc "contextless" (
    program: u32,
    index: u32,
    name_buf: []byte,
    size: ^i32 = nil,
    tftype: ^u32 = nil,
) -> string {
    foreign webgl2 {
        @(link_name = "GetTransformFeedbackVarying")
        _GetTransformFeedbackVarying :: proc "contextless" (program: u32, index: u32, size: ^i32, type: ^u32, name_buf: []byte, name_len: ^int) ---
    }
    n: int
    _GetTransformFeedbackVarying(program, index, size, tftype, name_buf, &n)
    if n < 0 {n = 0}
    if n > len(name_buf) {n = len(name_buf)}
    return string(name_buf[:n])
}
