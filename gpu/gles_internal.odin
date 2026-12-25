#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import hm "core:container/handle_map"
import "core:strings"
import gl "lib/gl"

// WebGL2 / GLES 3.0 backend limits. WebGL2 shares one set of texture units and
// uniform buffer bindings across all shader stages, so slots are linearized
// globally in the pipeline layout.
GLES_MAX_TEXTURE_SLOTS     :: 16
GLES_MAX_SAMPLER_SLOTS     :: 16
GLES_MAX_UBO_SLOTS         :: 16
GLES_MAX_VERTEX_BUFFERS    :: 8
GLES_MAX_VERTEX_ATTRIBUTES :: 16
GLES_MAX_COLOR_ATTACHMENTS :: 4
GLES_MAX_QUERY_SET_COUNT   :: QUERY_SET_MAX_QUERIES

Gles_Buffer_Handle                :: distinct hm.Handle64
Gles_Texture_Handle               :: distinct hm.Handle64
Gles_Texture_View_Handle          :: distinct hm.Handle64
Gles_Sampler_Handle               :: distinct hm.Handle64
Gles_Shader_Module_Handle         :: distinct hm.Handle64
Gles_Bind_Group_Layout_Handle     :: distinct hm.Handle64
Gles_Bind_Group_Handle            :: distinct hm.Handle64
Gles_Pipeline_Layout_Handle       :: distinct hm.Handle64
Gles_Render_Pipeline_Handle       :: distinct hm.Handle64
Gles_Compute_Pipeline_Handle      :: distinct hm.Handle64
Gles_Query_Set_Handle             :: distinct hm.Handle64
Gles_Command_Buffer_Handle        :: distinct hm.Handle64
Gles_Command_Encoder_Handle       :: distinct hm.Handle64
Gles_Render_Pass_Handle           :: distinct hm.Handle64
Gles_Compute_Pass_Handle          :: distinct hm.Handle64
Gles_Render_Bundle_Handle         :: distinct hm.Handle64
Gles_Render_Bundle_Encoder_Handle :: distinct hm.Handle64
Gles_Queue_Handle                 :: distinct hm.Handle64

Gles_DHM_Buffers                :: DHM_Resource(Gles_Buffer_Impl, Gles_Buffer_Handle)
Gles_DHM_Textures               :: DHM_Resource(Gles_Texture_Impl, Gles_Texture_Handle)
Gles_DHM_Texture_Views          :: DHM_Resource(Gles_Texture_View_Impl, Gles_Texture_View_Handle)
Gles_DHM_Samplers               :: DHM_Resource(Gles_Sampler_Impl, Gles_Sampler_Handle)
Gles_DHM_Shader_Modules         :: DHM_Resource(Gles_Shader_Module_Impl, Gles_Shader_Module_Handle)
Gles_DHM_Bind_Group_Layouts     :: DHM_Resource(
    Gles_Bind_Group_Layout_Impl,
    Gles_Bind_Group_Layout_Handle,
)
Gles_DHM_Bind_Groups            :: DHM_Resource(Gles_Bind_Group_Impl, Gles_Bind_Group_Handle)
Gles_DHM_Pipeline_Layouts       :: DHM_Resource(
    Gles_Pipeline_Layout_Impl,
    Gles_Pipeline_Layout_Handle,
)
Gles_DHM_Render_Pipelines       :: DHM_Resource(
    Gles_Render_Pipeline_Impl,
    Gles_Render_Pipeline_Handle,
)
Gles_DHM_Compute_Pipelines      :: DHM_Resource(
    Gles_Compute_Pipeline_Impl,
    Gles_Compute_Pipeline_Handle,
)
Gles_DHM_Query_Sets             :: DHM_Resource(Gles_Query_Set_Impl, Gles_Query_Set_Handle)
Gles_DHM_Command_Buffers        :: DHM_Resource(
    Gles_Command_Buffer_Impl,
    Gles_Command_Buffer_Handle,
)
Gles_DHM_Command_Encoders       :: DHM_Resource(
    Gles_Command_Encoder_Impl,
    Gles_Command_Encoder_Handle,
)
Gles_DHM_Render_Passes          :: DHM_Resource(Gles_Render_Pass_Impl, Gles_Render_Pass_Handle)
Gles_DHM_Compute_Passes         :: DHM_Resource(Gles_Compute_Pass_Impl, Gles_Compute_Pass_Handle)
Gles_DHM_Render_Bundles         :: DHM_Resource(Gles_Render_Bundle_Impl, Gles_Render_Bundle_Handle)
Gles_DHM_Render_Bundle_Encoders :: DHM_Resource(
    Gles_Render_Bundle_Encoder_Impl,
    Gles_Render_Bundle_Encoder_Handle,
)
Gles_DHM_Queues                 :: DHM_Resource(Gles_Queue_Impl, Gles_Queue_Handle)

// Binding info parsed from the `.glsl.bindings` sidecar of a GLSL ES shader.
Gles_Shader_Binding_Block :: struct {
    group:     u32,
    binding:   u32,
    glsl_name: string,
}

Gles_Shader_Binding_Sampler :: struct {
    texture_group:   u32,
    texture_binding: u32,
    has_sampler:     bool,
    sampler_group:   u32,
    sampler_binding: u32,
    glsl_name:       string,
}

Gles_Shader_Bindings :: struct {
    has_metadata: bool,
    stage:        Shader_Stage,
    entry_point:  string,
    blocks:       []Gles_Shader_Binding_Block,
    samplers:     []Gles_Shader_Binding_Sampler,
}

// Context-wide capabilities queried from the WebGL2 context in the adapter.
Gles_Capabilities :: struct {
    version:                              gl.Version,
    extensions:                           gl.ExtensionSet,
    max_texture_size:                     u32,
    max_3d_texture_size:                  u32,
    max_array_texture_layers:             u32,
    max_color_attachments:                u32,
    max_draw_buffers:                     u32,
    max_samples:                          u32,
    max_vertex_attribs:                   u32,
    max_texture_image_units:              u32,
    max_combined_texture_units:           u32,
    max_uniform_buffer_bindings:          u32,
    max_uniform_block_size:               u32,
    uniform_buffer_offset_alignment:      u32,
    max_vertex_uniform_blocks:            u32,
    max_fragment_uniform_blocks:          u32,
    has_debug_renderer_info:              bool,
    has_float_color:                      bool,
    has_half_float_color:                 bool,
    has_float_linear:                     bool,
    has_float_blend:                      bool,
    has_norm16:                           bool,
    has_render_snorm:                     bool,
    has_border_clamp:                     bool,
    has_anisotropic:                      bool,
    has_s3tc:                             bool,
    has_s3tc_srgb:                        bool,
    has_rgtc:                             bool,
    has_bptc:                             bool,
    has_etc:                              bool,
    has_astc:                             bool,
    has_astc_ldr:                         bool,
    has_astc_hdr:                         bool,
    has_bgra8888:                         bool,
    has_depth_clamp:                      bool,
    has_draw_buffers_indexed:             bool,
    has_clip_cull_distance:               bool,
    has_blend_func_extended:              bool,
    has_timer_query:                      bool,
    has_sample_variables:                 bool,
    has_shader_multisample_interpolation: bool,
    has_noperspective_interpolation:      bool,
    has_multiview:                        bool,
    max_multiview_views:                  u32,
    timestamp_query_bits:                 u32,
    has_conservative_depth:               bool,
    has_polygon_offset_clamp:             bool,
    has_provoking_vertex:                 bool,
    has_stencil_texturing:                bool,
    max_anisotropy:                       f32,
}

Gles_Feature_Set :: struct {
    features:     Features,
    dl_features:  Downlevel_Features,
    capabilities: Gles_Capabilities,
}

Gles_Error_Scope :: struct {
    filter:    Error_Filter,
    error:     Error_Type,
    message:   string,
    has_error: bool,
}

gles_has_extension :: proc "contextless" (caps: ^Gles_Capabilities, name: string) -> bool {
    _, ok := caps.extensions[name]
    return ok
}

gles_popcount_u32 :: proc "contextless" (value: u32) -> u32 {
    v := value
    v = v - ((v >> 1) & 0x55555555)
    v = (v & 0x33333333) + ((v >> 2) & 0x33333333)
    return (((v + (v >> 4)) & 0x0F0F0F0F) * 0x01010101) >> 24
}

// Selector normalization used to compare the instance display selector with a
// surface source selector. Both `#canvas` and `canvas` identify the same id.
gles_selector_trim :: proc(s: string) -> string {
    trimmed := strings.trim_space(s)
    if strings.has_prefix(trimmed, "#") && len(trimmed) > 1 {
        rest := trimmed[1:]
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

gles_selectors_match :: proc(a, b: string) -> bool {
    return gles_selector_trim(a) == gles_selector_trim(b)
}

@(private = "file")
gles_clone_string :: proc(s: string, allocator: runtime.Allocator) -> string {
    if len(s) == 0 {
        return ""
    }
    return strings.clone(s, allocator)
}

gles_replace_label :: proc(current: ^string, label: string, allocator: runtime.Allocator) {
    if current^ != "" {
        delete(current^, allocator)
    }
    current^ = ""
    if label != "" {
        current^ = strings.clone(label, allocator)
    }
}
