#+build js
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
Maximum number of texture units the backend linearizes into shader bindings.

WebGL2 shares a single texture-unit namespace across all shader stages, so
pipeline layouts assign global slots bounded by this limit.
*/
GLES_MAX_TEXTURE_SLOTS     :: 16
/*
Maximum number of sampler slots bound for a single draw call.

Sampler slots are linearized globally for the same reason as texture units.
*/
GLES_MAX_SAMPLER_SLOTS     :: 16
/*
Maximum number of uniform-buffer binding slots used by one draw.

WebGL2 exposes one uniform-buffer binding namespace shared by all stages.
*/
GLES_MAX_UBO_SLOTS         :: 16
/*
Maximum number of vertex buffers bound to the vertex array at once.
*/
GLES_MAX_VERTEX_BUFFERS    :: 8
/*
Maximum number of vertex attributes the pipeline layout may address.
*/
GLES_MAX_VERTEX_ATTRIBUTES :: 16
/*
Maximum number of color attachments a render pass may declare.

Mirrors `MAX_COLOR_ATTACHMENTS`; `GL_MAX_COLOR_ATTACHMENTS` and
`GL_MAX_DRAW_BUFFERS` are probed into `Gles_Capabilities` for cross-checking.
*/
GLES_MAX_COLOR_ATTACHMENTS :: 4
/*
Maximum number of queries a WebGL2 query set can hold.

WebGL2 resolves one query per submit slot, so the backend reuses the shared
`QUERY_SET_MAX_QUERIES` ceiling.
*/
GLES_MAX_QUERY_SET_COUNT   :: QUERY_SET_MAX_QUERIES

/*
Key of a GLES buffer in the device buffer table.
*/
Gles_Buffer_Handle                :: distinct hm.Handle64
/*
Key of a GLES texture in the device texture table.
*/
Gles_Texture_Handle               :: distinct hm.Handle64
/*
Key of a GLES texture view in the device texture-view table.
*/
Gles_Texture_View_Handle          :: distinct hm.Handle64
/*
Key of a GLES sampler in the device sampler table.
*/
Gles_Sampler_Handle               :: distinct hm.Handle64
/*
Key of a GLES shader module in the device shader-module table.
*/
Gles_Shader_Module_Handle         :: distinct hm.Handle64
/*
Key of a GLES bind group layout in the device bind-group-layout table.
*/
Gles_Bind_Group_Layout_Handle     :: distinct hm.Handle64
/*
Key of a GLES bind group in the device bind-group table.
*/
Gles_Bind_Group_Handle            :: distinct hm.Handle64
/*
Key of a GLES pipeline layout in the device pipeline-layout table.
*/
Gles_Pipeline_Layout_Handle       :: distinct hm.Handle64
/*
Key of a GLES render pipeline in the device render-pipeline table.
*/
Gles_Render_Pipeline_Handle       :: distinct hm.Handle64
/*
Key of a GLES compute pipeline in the device compute-pipeline table.
*/
Gles_Compute_Pipeline_Handle      :: distinct hm.Handle64
/*
Key of a GLES query set in the device query-set table.
*/
Gles_Query_Set_Handle             :: distinct hm.Handle64
/*
Key of a GLES command buffer in the device command-buffer table.
*/
Gles_Command_Buffer_Handle        :: distinct hm.Handle64
/*
Key of a GLES command encoder in the device command-encoder table.
*/
Gles_Command_Encoder_Handle       :: distinct hm.Handle64
/*
Key of a GLES render pass in the device render-pass table.
*/
Gles_Render_Pass_Handle           :: distinct hm.Handle64
/*
Key of a GLES compute pass in the device compute-pass table.
*/
Gles_Compute_Pass_Handle          :: distinct hm.Handle64
/*
Key of a GLES render bundle in the device render-bundle table.
*/
Gles_Render_Bundle_Handle         :: distinct hm.Handle64
/*
Key of a GLES render bundle encoder in the device bundle-encoder table.
*/
Gles_Render_Bundle_Encoder_Handle :: distinct hm.Handle64
/*
Key of a GLES queue in the device queue table.
*/
Gles_Queue_Handle                 :: distinct hm.Handle64

/*
Handle-to-implementation table for GLES buffers.
*/
Gles_DHM_Buffers                :: DHM_Resource(Gles_Buffer_Impl, Gles_Buffer_Handle)
/*
Handle-to-implementation table for GLES textures.
*/
Gles_DHM_Textures               :: DHM_Resource(Gles_Texture_Impl, Gles_Texture_Handle)
/*
Handle-to-implementation table for GLES texture views.
*/
Gles_DHM_Texture_Views          :: DHM_Resource(Gles_Texture_View_Impl, Gles_Texture_View_Handle)
/*
Handle-to-implementation table for GLES samplers.
*/
Gles_DHM_Samplers               :: DHM_Resource(Gles_Sampler_Impl, Gles_Sampler_Handle)
/*
Handle-to-implementation table for GLES shader modules.
*/
Gles_DHM_Shader_Modules         :: DHM_Resource(Gles_Shader_Module_Impl, Gles_Shader_Module_Handle)
/*
Handle-to-implementation table for GLES bind group layouts.
*/
Gles_DHM_Bind_Group_Layouts     :: DHM_Resource(
    Gles_Bind_Group_Layout_Impl,
    Gles_Bind_Group_Layout_Handle,
)
/*
Handle-to-implementation table for GLES bind groups.
*/
Gles_DHM_Bind_Groups            :: DHM_Resource(Gles_Bind_Group_Impl, Gles_Bind_Group_Handle)
/*
Handle-to-implementation table for GLES pipeline layouts.
*/
Gles_DHM_Pipeline_Layouts       :: DHM_Resource(
    Gles_Pipeline_Layout_Impl,
    Gles_Pipeline_Layout_Handle,
)
/*
Handle-to-implementation table for GLES render pipelines.
*/
Gles_DHM_Render_Pipelines       :: DHM_Resource(
    Gles_Render_Pipeline_Impl,
    Gles_Render_Pipeline_Handle,
)
/*
Handle-to-implementation table for GLES compute pipelines.
*/
Gles_DHM_Compute_Pipelines      :: DHM_Resource(
    Gles_Compute_Pipeline_Impl,
    Gles_Compute_Pipeline_Handle,
)
/*
Handle-to-implementation table for GLES query sets.
*/
Gles_DHM_Query_Sets             :: DHM_Resource(Gles_Query_Set_Impl, Gles_Query_Set_Handle)
/*
Handle-to-implementation table for GLES command buffers.
*/
Gles_DHM_Command_Buffers        :: DHM_Resource(
    Gles_Command_Buffer_Impl,
    Gles_Command_Buffer_Handle,
)
/*
Handle-to-implementation table for GLES command encoders.
*/
Gles_DHM_Command_Encoders       :: DHM_Resource(
    Gles_Command_Encoder_Impl,
    Gles_Command_Encoder_Handle,
)
/*
Handle-to-implementation table for GLES render passes.
*/
Gles_DHM_Render_Passes          :: DHM_Resource(Gles_Render_Pass_Impl, Gles_Render_Pass_Handle)
/*
Handle-to-implementation table for GLES compute passes.
*/
Gles_DHM_Compute_Passes         :: DHM_Resource(Gles_Compute_Pass_Impl, Gles_Compute_Pass_Handle)
/*
Handle-to-implementation table for GLES render bundles.
*/
Gles_DHM_Render_Bundles         :: DHM_Resource(Gles_Render_Bundle_Impl, Gles_Render_Bundle_Handle)
/*
Handle-to-implementation table for GLES render bundle encoders.
*/
Gles_DHM_Render_Bundle_Encoders :: DHM_Resource(
    Gles_Render_Bundle_Encoder_Impl,
    Gles_Render_Bundle_Encoder_Handle,
)
/*
Handle-to-implementation table for GLES queues.
*/
Gles_DHM_Queues                 :: DHM_Resource(Gles_Queue_Impl, Gles_Queue_Handle)

/*
Binding info parsed from the `.glsl.bindings` sidecar of a GLSL ES shader.

Describes one uniform block and the interface it binds to.
*/
Gles_Shader_Binding_Block :: struct {
    // Bind group index the block belongs to.
    group:     u32,
    // Binding index of the block inside its bind group.
    binding:   u32,
    // GLSL ES block/instance name used when patching the shader source.
    glsl_name: string,
}

/*
Binding info parsed from the `.glsl.bindings` sidecar of a GLSL ES shader.

Describes one texture binding and its optional paired sampler binding.
*/
Gles_Shader_Binding_Sampler :: struct {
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
}

/*
Parsed `.glsl.bindings` sidecar metadata for one GLSL ES shader stage.

The WebGL2 backend has no reflection, so the compiler reads the binding table
from this metadata instead.
*/
Gles_Shader_Bindings :: struct {
    // Whether a sidecar was present and parsed for the shader.
    has_metadata: bool,
    // Shader stage the metadata describes.
    stage:        Shader_Stage,
    // GLSL ES entry-point name used by the shader.
    entry_point:  string,
    // Uniform blocks declared by the shader.
    blocks:       []Gles_Shader_Binding_Block,
    // Texture/sampler pairs declared by the shader.
    samplers:     []Gles_Shader_Binding_Sampler,
}

/*
Context-wide capabilities queried from the WebGL2 context in the adapter.

Numeric limits fall back to conservative WebGL2 minimums when the browser
reports zero or a negative value, and the `has_*` flags record extension
support probed under both WebGL and desktop GL names.
*/
Gles_Capabilities :: struct {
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
    // Whether `WEBGL_debug_renderer_info` is available for unmasked strings.
    has_debug_renderer_info:              bool,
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
    // `GL_MAX_TEXTURE_MAX_ANISOTROPY`; defaults to one when unavailable.
    max_anisotropy:                       f32,
}

/*
Feature sets derived from `Gles_Capabilities` for one adapter.

Bundles the public and downlevel feature lists with the raw capability record,
which the device and texture code keep probing after adapter creation.
*/
Gles_Feature_Set :: struct {
    // Public feature names advertised by the adapter.
    features:     Features,
    // Downlevel feature bits derived from the same capabilities.
    dl_features:  Downlevel_Features,
    // Capability record the features were derived from.
    capabilities: Gles_Capabilities,
}

/*
Reports whether the context reported an extension.

Inputs:

- `caps`: Capability record holding the probed extension set.
- `name`: Extension name to test.

Returns:

- `true` when `name` is present in the probed extension set.
*/
gles_has_extension :: proc "contextless" (caps: ^Gles_Capabilities, name: string) -> bool {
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
gles_popcount_u32 :: proc "contextless" (value: u32) -> u32 {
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
gles_selector_trim :: proc(s: string) -> string {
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
gles_selectors_match :: proc(a, b: string) -> bool {
    return gles_selector_trim(a) == gles_selector_trim(b)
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
gles_replace_label :: proc(current: ^string, label: string, allocator: runtime.Allocator) {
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
