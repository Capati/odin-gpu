#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import hm "core:container/handle_map"
import "core:strings"
import gl "lib/gl"

/*
WebGL2/GLES backend definitions shared by every file of the backend.

Holds the backend's fixed slot limits, the typed handle-map keys and resource
table aliases for every GLES object, the shader-binding metadata parsed from
`.glsl.bindings` sidecars, the context capability record probed at adapter
creation, and the small helpers used across the backend for extension lookup,
bit counting, canvas-selector comparison and owned label replacement.
*/

/*
Concrete `Backend_Type` registered for the GL backend on this target.

Native builds register the backend as desktop OpenGL and JS registers it as
OpenGL ES (WebGL2). Native EGL contexts may end up either desktop GL or ES, so
the concrete type of a live instance is reported through `gl_backend_type`.
*/
when ODIN_OS == .JS {
    GL_BACKEND_TYPE :: Backend_Type.OpenGLES
} else {
    GL_BACKEND_TYPE :: Backend_Type.OpenGL
}

/*
Returns the concrete `Backend_Type` matching a GL capability record's context.

Inputs:

- `caps`: Capability record probed from the GL context.

Returns:

- `.OpenGL` for desktop OpenGL contexts and `.OpenGLES` for OpenGL ES / WebGL2.
*/
gl_backend_type :: proc "contextless" (caps: ^GL_Capabilities) -> Backend_Type {
    if caps.version.is_embedded {
        return .OpenGLES
    }
    return .OpenGL
}

/*
Reports whether `backend` is one of the concrete types served by the GL backend.

Inputs:

- `backend`: Backend tag to test.

Returns:

- `true` for `.OpenGL` and `.OpenGLES`.
*/
gl_is_backend_type :: proc "contextless" (backend: Backend_Type) -> bool {
    return backend == .OpenGL || backend == .OpenGLES
}

/*
Reports whether a GL context meets a minimum version for its API.

Inputs:

- `version`: Context version reported by `gl.version()` / `caps.version`.
- `gl_min`: `{major, minor}` minimum for desktop OpenGL.
- `es_min`: `{major, minor}` minimum for OpenGL ES. Defaults to "never", for
  capabilities that are core only on desktop GL.

Returns:

- `true` when an ES context meets `es_min` or a desktop context meets `gl_min`,
  matching wgpu-hal's `supported((es), (desktop))` version gate.
*/
gl_version_at_least :: proc "contextless" (
    version: gl.Version,
    gl_min: [2]u32,
    es_min := [2]u32{max(u32), max(u32)},
) -> bool {
    minimum := es_min if version.is_embedded else gl_min
    return version.major > minimum[0] ||
           (version.major == minimum[0] && version.minor >= minimum[1])
}

/*
Reports whether an OpenGL ES context meets a minimum ES version.

Inputs:

- `version`: Context version reported by `gl.version()` / `caps.version`.
- `es_min`: `{major, minor}` minimum for OpenGL ES.

Returns:

- `true` for an ES context at or above `es_min`; desktop contexts always
  return `false`.
*/
gl_version_at_least_es :: proc "contextless" (version: gl.Version, es_min: [2]u32) -> bool {
    if !version.is_embedded {
        return false
    }
    return version.major > es_min[0] ||
           (version.major == es_min[0] && version.minor >= es_min[1])
}

/*
Reports whether a GL context supports compute shaders and shader storage.

Inputs:

- `caps`: Capability record probed from the GL context.

Returns:

- `true` for desktop OpenGL 4.3+ and OpenGL ES 3.1+ contexts.
*/
gl_caps_supports_compute :: proc "contextless" (caps: ^GL_Capabilities) -> bool {
    return gl_version_at_least(caps.version, {4, 3}, {3, 1})
}

/*
Returns the GLSL version and precision header matching a GL context version.

Inputs:

- `version`: Context version reported by `gl.version()` / `caps.version`.

Returns:

- `#version` directive plus ES default precision statement (ES only), matching
  the dialect selected by `gl_glsl_target_for_version`.
*/
gl_shader_header_for_version :: proc "contextless" (version: gl.Version) -> string {
    if version.is_embedded {
        if version.major > 3 || (version.major == 3 && version.minor >= 2) {
            return "#version 320 es\nprecision mediump float;\n"
        }
        if version.major == 3 && version.minor >= 1 {
            return "#version 310 es\nprecision mediump float;\n"
        }
        return "#version 300 es\nprecision mediump float;\n"
    }
    if version.major >= 4 {
        if version.major > 4 || version.minor >= 5 {
            return "#version 450 core\n"
        }
        switch version.minor {
        case 4:
            return "#version 440 core\n"
        case 3:
            return "#version 430 core\n"
        case 2:
            return "#version 420 core\n"
        case 1:
            return "#version 410 core\n"
        case 0:
            return "#version 400 core\n"
        }
    }
    return "#version 330 core\n"
}

/*
Returns the GL instance payload regardless of the concrete backend type it was
registered under.

Inputs:

- `instance`: Instance handle to resolve.
- `loc`: Caller location.

Returns:

- The backend-owned instance payload pointer (`^GL_Instance_Impl`).
*/
@(require_results)
gl_instance_payload :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> rawptr {
    impl := _instance_get_internal_impl(instance, loc)
    if native := impl.backends[.OpenGL].native; native != nil {
        return native
    }
    return impl.backends[.OpenGLES].native
}

/*
Returns the GL surface payload stored on a core surface regardless of the
concrete backend type it was registered under.

Inputs:

- `core`: Core surface header to inspect.

Returns:

- The backend-owned surface payload pointer (`^GL_Surface_Impl`), or `nil`.
*/
@(require_results)
gl_surface_payload :: #force_inline proc "contextless" (core: ^_Surface_Impl) -> rawptr {
    if native := core.backends[.OpenGL].native; native != nil {
        return native
    }
    return core.backends[.OpenGLES].native
}

/*
Maximum number of texture units the backend linearizes into shader bindings.

WebGL2 shares a single texture-unit namespace across all shader stages, so
pipeline layouts assign global slots bounded by this limit.
*/
GL_MAX_TEXTURE_SLOTS     :: 16
/*
Texture unit used by uploads, copies and other out-of-band binds.

Shader bindings only address units below `GL_MAX_TEXTURE_SLOTS`, and GLES3 /
WebGL2 expose at least 32 combined texture units, so scratch binds here can
never collide with a sampler of the active program.
*/
GL_TEXTURE_SCRATCH_UNIT :: u32(GL_MAX_TEXTURE_SLOTS)
/*
Maximum number of sampler slots bound for a single draw call.

Sampler slots are linearized globally for the same reason as texture units.
*/
GL_MAX_SAMPLER_SLOTS     :: 16
/*
Maximum number of uniform-buffer binding slots used by one draw.

WebGL2 exposes one uniform-buffer binding namespace shared by all stages.
*/
GL_MAX_UBO_SLOTS         :: 16
/*
Maximum number of shader-storage-buffer binding slots used by one dispatch.
*/
GL_MAX_STORAGE_SLOTS     :: 16
/*
Maximum number of image slots bound for a single dispatch.
*/
GL_MAX_IMAGE_SLOTS       :: 16
/*
Maximum number of vertex buffers bound to the vertex array at once.
*/
GL_MAX_VERTEX_BUFFERS    :: 8
/*
Maximum number of vertex attributes the pipeline layout may address.
*/
GL_MAX_VERTEX_ATTRIBUTES :: 16
/*
Maximum number of color attachments a render pass may declare.

Mirrors `MAX_COLOR_ATTACHMENTS`; `GL_MAX_COLOR_ATTACHMENTS` and
`GL_MAX_DRAW_BUFFERS` are probed into `GL_Capabilities` for cross-checking.
*/
GL_MAX_COLOR_ATTACHMENTS :: 4
/*
Maximum number of queries a WebGL2 query set can hold.

WebGL2 resolves one query per submit slot, so the backend reuses the shared
`QUERY_SET_MAX_QUERIES` ceiling.
*/
GL_MAX_QUERY_SET_COUNT   :: QUERY_SET_MAX_QUERIES

/*
Key of a GLES buffer in the device buffer table.
*/
GL_Buffer_Handle                :: distinct hm.Handle64
/*
Key of a GLES texture in the device texture table.
*/
GL_Texture_Handle               :: distinct hm.Handle64
/*
Key of a GLES texture view in the device texture-view table.
*/
GL_Texture_View_Handle          :: distinct hm.Handle64
/*
Key of a GLES sampler in the device sampler table.
*/
GL_Sampler_Handle               :: distinct hm.Handle64
/*
Key of a GLES shader module in the device shader-module table.
*/
GL_Shader_Module_Handle         :: distinct hm.Handle64
/*
Key of a GLES bind group layout in the device bind-group-layout table.
*/
GL_Bind_Group_Layout_Handle     :: distinct hm.Handle64
/*
Key of a GLES bind group in the device bind-group table.
*/
GL_Bind_Group_Handle            :: distinct hm.Handle64
/*
Key of a GLES pipeline layout in the device pipeline-layout table.
*/
GL_Pipeline_Layout_Handle       :: distinct hm.Handle64
/*
Key of a GLES render pipeline in the device render-pipeline table.
*/
GL_Render_Pipeline_Handle       :: distinct hm.Handle64
/*
Key of a GLES compute pipeline in the device compute-pipeline table.
*/
GL_Compute_Pipeline_Handle      :: distinct hm.Handle64
/*
Key of a GLES query set in the device query-set table.
*/
GL_Query_Set_Handle             :: distinct hm.Handle64
/*
Key of a GLES command buffer in the device command-buffer table.
*/
GL_Command_Buffer_Handle        :: distinct hm.Handle64
/*
Key of a GLES command encoder in the device command-encoder table.
*/
GL_Command_Encoder_Handle       :: distinct hm.Handle64
/*
Key of a GLES render pass in the device render-pass table.
*/
GL_Render_Pass_Handle           :: distinct hm.Handle64
/*
Key of a GLES compute pass in the device compute-pass table.
*/
GL_Compute_Pass_Handle          :: distinct hm.Handle64
/*
Key of a GLES render bundle in the device render-bundle table.
*/
GL_Render_Bundle_Handle         :: distinct hm.Handle64
/*
Key of a GLES render bundle encoder in the device bundle-encoder table.
*/
GL_Render_Bundle_Encoder_Handle :: distinct hm.Handle64
/*
Key of a GLES queue in the device queue table.
*/
GL_Queue_Handle                 :: distinct hm.Handle64

/*
Handle-to-implementation table for GLES buffers.
*/
GL_DHM_Buffers                :: DHM_Resource(GL_Buffer_Impl, GL_Buffer_Handle)
/*
Handle-to-implementation table for GLES textures.
*/
GL_DHM_Textures               :: DHM_Resource(GL_Texture_Impl, GL_Texture_Handle)
/*
Handle-to-implementation table for GLES texture views.
*/
GL_DHM_Texture_Views          :: DHM_Resource(GL_Texture_View_Impl, GL_Texture_View_Handle)
/*
Handle-to-implementation table for GLES samplers.
*/
GL_DHM_Samplers               :: DHM_Resource(GL_Sampler_Impl, GL_Sampler_Handle)
/*
Handle-to-implementation table for GLES shader modules.
*/
GL_DHM_Shader_Modules         :: DHM_Resource(GL_Shader_Module_Impl, GL_Shader_Module_Handle)
/*
Handle-to-implementation table for GLES bind group layouts.
*/
GL_DHM_Bind_Group_Layouts     :: DHM_Resource(
    GL_Bind_Group_Layout_Impl,
    GL_Bind_Group_Layout_Handle,
)
/*
Handle-to-implementation table for GLES bind groups.
*/
GL_DHM_Bind_Groups            :: DHM_Resource(GL_Bind_Group_Impl, GL_Bind_Group_Handle)
/*
Handle-to-implementation table for GLES pipeline layouts.
*/
GL_DHM_Pipeline_Layouts       :: DHM_Resource(
    GL_Pipeline_Layout_Impl,
    GL_Pipeline_Layout_Handle,
)
/*
Handle-to-implementation table for GLES render pipelines.
*/
GL_DHM_Render_Pipelines       :: DHM_Resource(
    GL_Render_Pipeline_Impl,
    GL_Render_Pipeline_Handle,
)
/*
Handle-to-implementation table for GLES compute pipelines.
*/
GL_DHM_Compute_Pipelines      :: DHM_Resource(
    GL_Compute_Pipeline_Impl,
    GL_Compute_Pipeline_Handle,
)
/*
Handle-to-implementation table for GLES query sets.
*/
GL_DHM_Query_Sets             :: DHM_Resource(GL_Query_Set_Impl, GL_Query_Set_Handle)
/*
Handle-to-implementation table for GLES command buffers.
*/
GL_DHM_Command_Buffers        :: DHM_Resource(
    GL_Command_Buffer_Impl,
    GL_Command_Buffer_Handle,
)
/*
Handle-to-implementation table for GLES command encoders.
*/
GL_DHM_Command_Encoders       :: DHM_Resource(
    GL_Command_Encoder_Impl,
    GL_Command_Encoder_Handle,
)
/*
Handle-to-implementation table for GLES render passes.
*/
GL_DHM_Render_Passes          :: DHM_Resource(GL_Render_Pass_Impl, GL_Render_Pass_Handle)
/*
Handle-to-implementation table for GLES compute passes.
*/
GL_DHM_Compute_Passes         :: DHM_Resource(GL_Compute_Pass_Impl, GL_Compute_Pass_Handle)
/*
Handle-to-implementation table for GLES render bundles.
*/
GL_DHM_Render_Bundles         :: DHM_Resource(GL_Render_Bundle_Impl, GL_Render_Bundle_Handle)
/*
Handle-to-implementation table for GLES render bundle encoders.
*/
GL_DHM_Render_Bundle_Encoders :: DHM_Resource(
    GL_Render_Bundle_Encoder_Impl,
    GL_Render_Bundle_Encoder_Handle,
)
/*
Handle-to-implementation table for GLES queues.
*/
GL_DHM_Queues                 :: DHM_Resource(GL_Queue_Impl, GL_Queue_Handle)

/*
Binding info parsed from the `.glsl.bindings` sidecar of a GLSL ES shader.

Describes one uniform block and the interface it binds to.
*/
GL_Shader_Binding_Block :: struct {
    // Bind group index the block belongs to.
    group:     u32,
    // Binding index of the block inside its bind group.
    binding:   u32,
    // GLSL ES block/instance name used when patching the shader source.
    glsl_name: string,
    // Whether a storage block is writable (`read_write`); false for read-only
    // storage blocks and uniform buffers.
    storage_writable: bool,
}

/*
Binding info parsed from the `.glsl.bindings` sidecar of a GLSL ES shader.

Describes one storage image binding and the shader-visible shape the pipeline
layout must match.
*/
GL_Shader_Binding_Image :: struct {
    // Bind group index of the storage image.
    group:          u32,
    // Binding index of the storage image inside its bind group.
    binding:        u32,
    // GLSL ES image uniform name used when patching the shader source.
    glsl_name:      string,
    // Texture dimension declared by the shader image type.
    view_dimension: Texture_View_Dimension,
    // Storage texel format declared by the shader image layout qualifier.
    format:         Texture_Format,
    // Access mode declared by the shader image qualifier.
    access:         Storage_Texture_Access,
}

/*
Binding info parsed from the `.glsl.bindings` sidecar of a GLSL ES shader.

Describes one texture binding and its optional paired sampler binding.
*/
GL_Shader_Binding_Sampler :: struct {
    // Bind group index of the sampled texture.
    texture_group:   u32,
    // Binding index of the sampled texture inside its bind group.
    texture_binding: u32,
    // Whether a separate sampler binding is paired with the texture.
    has_sampler:     bool,
    // Bind group index of the paired sampler, when `has_sampler` is set.
    sampler_group:   u32,
    // Binding index of the paired sampler, when `has_sampler` is set.
    sampler_binding: u32,
    // GLSL ES sampler name used when patching the shader source.
    glsl_name:       string,
    // Texture view dimension declared by the combined sampler type.
    view_dimension:  Texture_View_Dimension,
    // Whether the sampler reads a multisampled texture.
    multisampled:    bool,
    // Sample type declared by the combined sampler type.
    sample_type:     Texture_Sample_Type,
    // Whether the paired sampler is a comparison sampler.
    comparison:      bool,
}

/*
Layout source of one texture unit bound by a linked shader program.

The unit is fed by the texture binding at `group`/`binding`. Multiple units can
share one texture binding when the shader samples that texture with different
samplers, because OpenGL pairs a sampler object with each texture unit.
*/
GL_Texture_Unit_Source :: struct {
    // Whether this texture unit is used by the linked program.
    valid:   bool,
    // Bind group index of the texture binding feeding the unit.
    group:   u32,
    // Binding index of the texture binding inside its group.
    binding: u32,
}

/*
Shape and scalar type of one immediate-data uniform leaf.
*/
GL_Immediate_Kind :: enum u8 {
    F32,
    I32,
    U32,
    F32x2,
    F32x3,
    F32x4,
    I32x2,
    I32x3,
    I32x4,
    U32x2,
    U32x3,
    U32x4,
    Mat2x2,
    Mat2x3,
    Mat2x4,
    Mat3x2,
    Mat3x3,
    Mat3x4,
    Mat4x2,
    Mat4x3,
    Mat4x4,
}

/*
One immediate-data leaf parsed from the `.glsl.bindings` sidecar.
*/
GL_Shader_Immediate :: struct {
    // Byte offset inside the immediate data block.
    offset:     u32,
    // Bytes covered by this leaf in the WGSL immediate layout.
    size_bytes: u32,
    // Shape and scalar type of the uniform leaf.
    kind:       GL_Immediate_Kind,
    // GLSL uniform variable path used to resolve its location.
    glsl_name:  string,
}

/*
One resolved immediate uniform location of a linked GL program.
*/
GL_Immediate_Desc :: struct {
    // Uniform location in the linked program, or -1 when optimized out.
    location:   i32,
    // Byte offset inside the immediate data block.
    offset:     u32,
    // Bytes covered by this leaf in the WGSL immediate layout.
    size_bytes: u32,
    // Shape and scalar type of the uniform leaf.
    kind:       GL_Immediate_Kind,
}

/*
Parsed `.glsl.bindings` (v2) sidecar metadata for one GLSL ES shader stage.

The WebGL2 backend has no reflection, so the compiler reads the binding table
from this metadata instead; v2 records also carry the shader-visible sampler
and storage shape used to validate pipeline layouts.
*/
GL_Shader_Bindings :: struct {
    // Whether a sidecar was present and parsed for the shader.
    has_metadata: bool,
    // Shader stage the metadata describes.
    stage:        Shader_Stage,
    // GLSL ES entry-point name used by the shader.
    entry_point:  string,
    // Uniform blocks declared by the shader.
    blocks:       []GL_Shader_Binding_Block,
    // Shader storage blocks declared by the shader.
    ssbos:        []GL_Shader_Binding_Block,
    // Storage image uniforms declared by the shader.
    images:       []GL_Shader_Binding_Image,
    // Texture/sampler pairs declared by the shader.
    samplers:       []GL_Shader_Binding_Sampler,
    // Immediate-data uniform leaves declared by the shader.
    immediates:     []GL_Shader_Immediate,
    // Total size in bytes of the shader's immediate data block.
    immediate_size: u32,
}

/*
Context-wide capabilities queried from the WebGL2 context in the adapter.

Numeric limits fall back to conservative WebGL2 minimums when the browser
reports zero or a negative value, and the `has_*` flags record extension
support probed under both WebGL and desktop GL names.
*/
GL_Capabilities :: struct {
    // Context version reported by the GL bridge.
    version:                              gl.Version,
    // Extension set the context reported at probe time.
    extensions:                           gl.ExtensionSet,
    // `GL_MAX_TEXTURE_SIZE`; largest 2D texture dimension.
    max_texture_size:                     u32,
    // `GL_MAX_3D_TEXTURE_SIZE`; largest 3D texture dimension.
    max_3d_texture_size:                  u32,
    // `GL_MAX_ARRAY_TEXTURE_LAYERS`; largest texture array layer count.
    max_array_texture_layers:             u32,
    // `GL_MAX_COLOR_ATTACHMENTS`; color attachments per framebuffer.
    max_color_attachments:                u32,
    // `GL_MAX_DRAW_BUFFERS`; simultaneous draw buffers per framebuffer.
    max_draw_buffers:                     u32,
    // `GL_MAX_SAMPLES`; supported multisample count.
    max_samples:                          u32,
    // `GL_MAX_VERTEX_ATTRIBS`; vertex attribute slots per vertex array.
    max_vertex_attribs:                   u32,
    // `GL_MAX_TEXTURE_IMAGE_UNITS`; texture units per shader stage.
    max_texture_image_units:              u32,
    // `GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS`; texture units over all stages.
    max_combined_texture_units:           u32,
    // `GL_MAX_UNIFORM_BUFFER_BINDINGS`; uniform-buffer binding points.
    max_uniform_buffer_bindings:          u32,
    // `GL_MAX_UNIFORM_BLOCK_SIZE`; largest uniform block in bytes.
    max_uniform_block_size:               u32,
    // `GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT`; uniform offset alignment in bytes.
    uniform_buffer_offset_alignment:      u32,
    // `GL_MAX_VERTEX_UNIFORM_BLOCKS`; uniform blocks addressable by vertex code.
    max_vertex_uniform_blocks:            u32,
    // `GL_MAX_FRAGMENT_UNIFORM_BLOCKS`; uniform blocks addressable by fragment
    // code.
    max_fragment_uniform_blocks:          u32,
    // `GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS`; SSBO binding points.
    max_shader_storage_buffer_bindings:   u32,
    // `GL_MAX_SHADER_STORAGE_BLOCK_SIZE`; largest SSBO block in bytes.
    max_shader_storage_block_size:        u32,
    // `GL_SHADER_STORAGE_BUFFER_OFFSET_ALIGNMENT`; SSBO offset alignment.
    shader_storage_buffer_offset_alignment: u32,
    // `GL_MAX_IMAGE_UNITS`; image load/store units.
    max_image_units:                      u32,
    // `GL_MAX_COMPUTE_WORK_GROUP_COUNT` per dimension.
    max_compute_workgroup_count_x:        u32,
    max_compute_workgroup_count_y:        u32,
    max_compute_workgroup_count_z:        u32,
    // `GL_MAX_COMPUTE_WORK_GROUP_SIZE` per dimension.
    max_compute_workgroup_size_x:         u32,
    max_compute_workgroup_size_y:         u32,
    max_compute_workgroup_size_z:         u32,
    // `GL_MAX_COMPUTE_WORK_GROUP_INVOCATIONS`.
    max_compute_workgroup_invocations:    u32,
    // `GL_MAX_COMPUTE_SHARED_MEMORY_SIZE`; workgroup shared memory bytes.
    max_compute_shared_memory_size:       u32,
    // Whether `WEBGL_debug_renderer_info` is available for unmasked strings.
    has_debug_renderer_info:              bool,
    // Whether framebuffer sRGB conversions are supported.
    srgb_capable:                         bool,
    // Whether float color attachments are renderable.
    has_float_color:                      bool,
    // Whether half-float color attachments are renderable.
    has_half_float_color:                 bool,
    // Whether float textures support linear filtering.
    has_float_linear:                     bool,
    // Whether float render targets support blending.
    has_float_blend:                      bool,
    // Whether 16-bit normalized texture formats are supported.
    has_norm16:                           bool,
    // Whether signed-normalized render targets are supported.
    has_render_snorm:                     bool,
    // Whether sampler address mode clamp-to-border is supported.
    has_border_clamp:                     bool,
    // Whether anisotropic texture filtering is supported.
    has_anisotropic:                      bool,
    // Whether BC/S3TC block compression is supported.
    has_s3tc:                             bool,
    // Whether sRGB variants of the BC/S3TC formats are supported.
    has_s3tc_srgb:                        bool,
    // Whether RGTC block compression is supported.
    has_rgtc:                             bool,
    // Whether BPTC block compression is supported.
    has_bptc:                             bool,
    // Whether ETC2 block compression is supported.
    has_etc:                              bool,
    // Whether ASTC block compression is supported.
    has_astc:                             bool,
    // Whether the ASTC extension exposes the LDR profile.
    has_astc_ldr:                         bool,
    // Whether the ASTC extension exposes the HDR profile.
    has_astc_hdr:                         bool,
    // Whether the BGRA8888 texture format is supported.
    has_bgra8888:                         bool,
    // Whether the depth-clamp width extension is supported.
    has_depth_clamp:                      bool,
    // Whether indexed draw-buffer state (`OES_draw_buffers_indexed`) exists.
    has_draw_buffers_indexed:             bool,
    // Whether clip/cull distances are supported.
    has_clip_cull_distance:               bool,
    // Whether dual-source blending is supported.
    has_blend_func_extended:              bool,
    // Whether the disjoint timer-query extension exists.
    has_timer_query:                      bool,
    // Whether per-sample shading is supported.
    has_sample_variables:                 bool,
    // Whether sample-rate interpolation qualifiers are supported.
    has_shader_multisample_interpolation: bool,
    // Whether `noperspective` interpolation is supported.
    has_noperspective_interpolation:      bool,
    // Whether `OVR_multiview2` multiview rendering is supported.
    has_multiview:                        bool,
    // `MAX_VIEWS_OVR`; multiview views reported by the extension.
    max_multiview_views:                  u32,
    // Timestamp counter width in bits, or zero when unavailable.
    timestamp_query_bits:                 u32,
    // Whether `EXT_conservative_depth` is supported.
    has_conservative_depth:               bool,
    // Whether depth-bias clamping is supported.
    has_polygon_offset_clamp:             bool,
    // Whether provoking-vertex selection is supported.
    has_provoking_vertex:                 bool,
    // Whether stencil texturing is supported.
    has_stencil_texturing:                bool,
    // Whether separate vertex attribute formats/bindings are available.
    has_vertex_attrib_binding:            bool,
    // Whether cube-map-array textures and samplers are available.
    has_cube_map_array:                    bool,
    // `GL_MAX_TEXTURE_MAX_ANISOTROPY`; defaults to one when unavailable.
    max_anisotropy:                       f32,
}

/*
Reports whether the context supports sampleable multisampled texture objects.

Inputs:

- `caps`: Probed GL capabilities whose version selects the desktop/ES gate.

Returns:

- `true` for desktop OpenGL 3.2+ and OpenGL ES 3.1+ contexts.
*/
gl_multisampled_texture_binding_supported :: proc "contextless" (
    caps: ^GL_Capabilities,
) -> bool {
    return gl_version_at_least(caps.version, {3, 2}, {3, 1})
}

/*
Reports whether the context supports cube-map-array textures and samplers.

Inputs:

- `caps`: Probed GL capabilities whose version/extension probe decides support.

Returns:

- `true` when the context can create and sample `TEXTURE_CUBE_MAP_ARRAY`
  textures.
*/
gl_cube_map_array_supported :: proc "contextless" (caps: ^GL_Capabilities) -> bool {
    return caps.has_cube_map_array
}

/*
Reports whether the context supports indirect draw entry points.

Inputs:

- `caps`: Probed GL capabilities whose version selects the desktop/ES gate.

Returns:

- `true` for desktop OpenGL 4.0+ and OpenGL ES 3.1+ contexts.
*/
gl_indirect_draw_supported :: proc "contextless" (caps: ^GL_Capabilities) -> bool {
    return gl_version_at_least(caps.version, {4, 0}, {3, 1})
}

/*
Reports whether the context supports multi-draw indirect draws.

Inputs:

- `caps`: Probed GL capabilities whose version and extensions select the gate.

Returns:

- `true` for desktop OpenGL 4.3+ or contexts exposing
  `GL_ARB_multi_draw_indirect` on top of single indirect draws.
*/
gl_multi_draw_indirect_supported :: proc "contextless" (caps: ^GL_Capabilities) -> bool {
    if caps.version.is_embedded || !gl_indirect_draw_supported(caps) {
        return false
    }
    return(
        gl_version_at_least(caps.version, {4, 3}, {3, 1}) ||
        gl_has_extension(caps, "GL_ARB_multi_draw_indirect") ||
        gl_has_extension(caps, "ARB_multi_draw_indirect") \
    )
}

/*
Reports whether the context supports counted multi-draw indirect draws.

Inputs:

- `caps`: Probed GL capabilities whose version and extensions select the gate.

Returns:

- `true` for desktop contexts that also support multi-draw indirect and expose
  OpenGL 4.6+ or `GL_ARB_indirect_parameters`.
*/
gl_multi_draw_indirect_count_supported :: proc "contextless" (
    caps: ^GL_Capabilities,
) -> bool {
    if !gl_multi_draw_indirect_supported(caps) {
        return false
    }
    return(
        gl_version_at_least(caps.version, {4, 6}, {3, 1}) ||
        gl_has_extension(caps, "GL_ARB_indirect_parameters") ||
        gl_has_extension(caps, "ARB_indirect_parameters") \
    )
}

/*
Reports whether the context supports base-vertex indexed draws.

Inputs:

- `caps`: Probed GL capabilities whose version selects the desktop/ES gate.

Returns:

- `true` for desktop OpenGL 3.2+ and OpenGL ES 3.2+ contexts.
*/
gl_indexed_base_vertex_supported :: proc "contextless" (caps: ^GL_Capabilities) -> bool {
    return gl_version_at_least(caps.version, {3, 2}, {3, 2})
}

/*
Feature sets derived from `GL_Capabilities` for one adapter.

Bundles the public and downlevel feature lists with the raw capability record,
which the device and texture code keep probing after adapter creation.
*/
GL_Feature_Set :: struct {
    // Public feature names advertised by the adapter.
    features:     Features,
    // Downlevel feature bits derived from the same capabilities.
    dl_features:  Downlevel_Features,
    // Capability record the features were derived from.
    capabilities: GL_Capabilities,
}

/*
Reports whether the context reported an extension.

Inputs:

- `caps`: Capability record holding the probed extension set.
- `name`: Extension name to test.

Returns:

- `true` when `name` is present in the probed extension set.
*/
gl_has_extension :: proc "contextless" (caps: ^GL_Capabilities, name: string) -> bool {
    _, ok := caps.extensions[name]
    return ok
}

/*
Counts the set bits of a 32-bit value with a SWAR popcount.

Inputs:

- `value`: Value whose set bits are counted.

Returns:

- Number of set bits in `value`.

Note:

- Implemented as portable bit arithmetic instead of a target intrinsic so the
  count behaves identically on every WebAssembly target.
*/
gl_popcount_u32 :: proc "contextless" (value: u32) -> u32 {
    v := value
    // Fold each byte's bits into its high nibble, then sum them pairwise.
    v = v - ((v >> 1) & 0x55555555)
    v = (v & 0x33333333) + ((v >> 2) & 0x33333333)
    return (((v + (v >> 4)) & 0x0F0F0F0F) * 0x01010101) >> 24
}

/*
Normalizes a canvas display or surface source selector for comparison.

Inputs:

- `s`: Selector text such as `#canvas` or `canvas`.

Returns:

- The selector without surrounding whitespace, dropping a leading `#` when the
  remainder is a simple id.

Note:

- Both `#canvas` and `canvas` identify the same canvas id, so the hash is
  dropped only when the rest is an id and not a richer CSS selector.
*/
gl_selector_trim :: proc(s: string) -> string {
    trimmed := strings.trim_space(s)
    // A leading hash is only part of an id selector, never of a richer query.
    if strings.has_prefix(trimmed, "#") && len(trimmed) > 1 {
        rest := trimmed[1:]
        // Accept only characters that can appear in a plain element id.
        simple := true
        for i in 0 ..< len(rest) {
            c := rest[i]
            if !(c == '_' ||
                   c == '-' ||
                   c == ':' ||
                   c == '.' ||
                   (c >= 'a' && c <= 'z') ||
                   (c >= 'A' && c <= 'Z') ||
                   (c >= '0' && c <= '9')) {
                simple = false
                break
            }
        }
        if simple {
            return rest
        }
    }
    return trimmed
}

/*
Reports whether two canvas selectors name the same canvas.

Inputs:

- `a`: First selector, usually the instance display selector.
- `b`: Second selector, usually a surface source selector.

Returns:

- `true` when both selectors normalize to the same text.
*/
gl_selectors_match :: proc(a, b: string) -> bool {
    return gl_selector_trim(a) == gl_selector_trim(b)
}

/*
Replaces an owned label string, freeing the previous value.

Inputs:

- `current`: Field holding the owned label.
- `label`: New label text; an empty string clears the stored label.
- `allocator`: Allocator that owns the label.

Note:

- The replacement is cloned before the old label is freed, so passing the
  current label back in is safe.
*/
gl_replace_label :: proc(current: ^string, label: string, allocator: runtime.Allocator) {
    // Clone first: `label` may alias the value about to be freed.
    replacement := ""
    if label != "" {
        replacement = strings.clone(label, allocator)
    }
    if current^ != "" {
        delete(current^, allocator)
    }
    current^ = replacement
}
