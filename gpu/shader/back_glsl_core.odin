package shader
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"

import artifact "artifact"

/*
GLSL driver for the shader IR.

Compiles a typed `Ir_Module` into one GLSL vertex, fragment or compute shader
per entry point for the selected `Glsl_Target` (GLSL ES for WebGL2/OpenGL ES
and desktop GLSL for OpenGL 3.3+). Each variant is returned with a sidecar
describing the sampler/uniform bindings that the GL/WebGL2 runtime has to bind.
Features the selected target cannot express (for example compute on ES 3.00,
storage textures on ES 3.00, or 64-bit scalars) are rejected with
`glsl-unsupported` diagnostics instead of emitting broken code.

Entry point: `glsl_compile`, which walks `glsl_compile_entry_point` ->
`glsl_scan_and_validate` -> `glsl_emit_shader` ->
`glsl_build_binding_sidecar`. Ownership: everything reachable from
`Glsl_Result` is allocated with the caller allocator and released by
`glsl_result_destroy`; per-variant scratch memory uses the temp allocator and
dies with `glsl_compile`.
*/

/*
GLSL dialect `glsl_compile` emits for.

- `OpenGL_ES_3_0`, `OpenGL_ES_3_1`, `OpenGL_ES_3_2`: GLSL ES 3.00/3.10/3.20
  for WebGL2 and OpenGL ES 3.x contexts.
- `OpenGL_3_3` .. `OpenGL_4_5`: GLSL 3.30-4.50 core for desktop OpenGL 3.3+
  contexts (4.50 is also used for 4.6 contexts, matching naga's cap).
*/
Glsl_Target :: enum u8 {
    OpenGL_ES_3_0,
    OpenGL_ES_3_1,
    OpenGL_ES_3_2,
    OpenGL_3_3,
    OpenGL_4_0,
    OpenGL_4_1,
    OpenGL_4_2,
    OpenGL_4_3,
    OpenGL_4_4,
    OpenGL_4_5,
}

/*
Reports whether `target` is a GLSL ES dialect.
*/
glsl_target_is_es :: proc "contextless" (target: Glsl_Target) -> bool {
    return target == .OpenGL_ES_3_0 || target == .OpenGL_ES_3_1 || target == .OpenGL_ES_3_2
}

/*
Returns the numeric GLSL version emitted for `target`.
*/
glsl_target_version :: proc "contextless" (target: Glsl_Target) -> (major, minor: u32) {
    switch target {
    case .OpenGL_ES_3_0:
        return 3, 0
    case .OpenGL_ES_3_1:
        return 3, 1
    case .OpenGL_ES_3_2:
        return 3, 2
    case .OpenGL_3_3:
        return 3, 3
    case .OpenGL_4_0:
        return 4, 0
    case .OpenGL_4_1:
        return 4, 1
    case .OpenGL_4_2:
        return 4, 2
    case .OpenGL_4_3:
        return 4, 3
    case .OpenGL_4_4:
        return 4, 4
    case .OpenGL_4_5:
        return 4, 5
    }
    return 3, 0
}

/*
Reports whether `target` is at least the given version within its dialect.
*/
glsl_target_at_least :: proc "contextless" (target: Glsl_Target, major, minor: u32) -> bool {
    t_major, t_minor := glsl_target_version(target)
    return t_major > major || (t_major == major && t_minor >= minor)
}

/*
Reports whether `target` has multisampled sampler types (`sampler2DMS`).
*/
glsl_target_supports_multisampled_textures :: proc "contextless" (
    target: Glsl_Target,
) -> bool {
    return target == .OpenGL_ES_3_1 || target == .OpenGL_ES_3_2 || !glsl_target_is_es(target)
}

/*
Reports whether `target` has `textureSamples`.

Note:

- Desktop GLSL gets `textureSamples` from core 4.50 or from
  `GL_ARB_shader_texture_image_samples` on older desktop targets.
*/
glsl_target_supports_texture_samples :: proc "contextless" (target: Glsl_Target) -> bool {
    switch target {
    case .OpenGL_ES_3_0:
        return false
    case .OpenGL_ES_3_1, .OpenGL_ES_3_2, .OpenGL_3_3, .OpenGL_4_0, .OpenGL_4_1, .OpenGL_4_2,
         .OpenGL_4_3, .OpenGL_4_4, .OpenGL_4_5:
        return true
    }
    return false
}

/*
Reports whether `target` has `textureQueryLevels` for texture queries.

Note:

- Desktop GLSL gets `textureQueryLevels` from core 4.30 or from
  `GL_ARB_texture_query_levels` on older desktop targets; GLSL ES has no
  equivalent function.
*/
glsl_target_supports_texture_levels :: proc "contextless" (target: Glsl_Target) -> bool {
    return !glsl_target_is_es(target)
}

/*
Reports whether `target` has cube-array sampler types (`samplerCubeArray`).

Note:

- Desktop GLSL gets cube arrays from core 4.00 or from
  `GL_ARB_texture_cube_map_array` on 3.30.
- GLSL ES 3.10/3.20 get them through `GL_EXT_texture_cube_map_array`; GLSL ES
  3.00 (WebGL2) cannot express cube arrays.
- `GL_ARB_texture_cube_map_array` only works on 3.3/4.0, not ES 3.0. Keep the ES
  3.1 minimum so WebGL2 (ES 3.00) rejects cube arrays instead of emitting
  unparseable GLSL.
*/
glsl_target_supports_cube_array :: proc "contextless" (target: Glsl_Target) -> bool {
    if glsl_target_is_es(target) {
        return target == .OpenGL_ES_3_1 || target == .OpenGL_ES_3_2
    }
    return true
}

/*
Reports whether `target` supports compute shaders.
*/
glsl_target_supports_compute :: proc "contextless" (target: Glsl_Target) -> bool {
    switch target {
    case .OpenGL_ES_3_0, .OpenGL_3_3, .OpenGL_4_0, .OpenGL_4_1, .OpenGL_4_2:
        return false
    case .OpenGL_ES_3_1, .OpenGL_ES_3_2, .OpenGL_4_3, .OpenGL_4_4, .OpenGL_4_5:
        return true
    }
    return false
}

/*
Returns the `#version` directive body for `target`, for example `300 es` or
`330 core`.
*/
glsl_target_version_string :: proc "contextless" (target: Glsl_Target) -> string {
    switch target {
    case .OpenGL_ES_3_0:
        return "300 es"
    case .OpenGL_ES_3_1:
        return "310 es"
    case .OpenGL_ES_3_2:
        return "320 es"
    case .OpenGL_3_3:
        return "330 core"
    case .OpenGL_4_0:
        return "400 core"
    case .OpenGL_4_1:
        return "410 core"
    case .OpenGL_4_2:
        return "420 core"
    case .OpenGL_4_3:
        return "430 core"
    case .OpenGL_4_4:
        return "440 core"
    case .OpenGL_4_5:
        return "450 core"
    }
    return "300 es"
}

/*
`Glsl_Options` controls GLSL generation.
*/
Glsl_Options :: struct {
    // When non-empty, only the named entry point is compiled. Otherwise all
    // render entry points of the module are compiled. Compute entry points are
    // rejected explicitly.
    entry_point: string,
    // Dialect and version emitted. Defaults to GLSL ES 3.00 (`OpenGL_ES_3_0`).
    target:      Glsl_Target,
}

/*
Default options for `glsl_compile`: compile every render entry point.
*/
GLSL_OPTIONS_DEFAULT :: Glsl_Options{}

/*
One GLSL shader variant (one entry point and one stage) together with the
binding sidecar consumed by the GL/WebGL2 backend.
*/
Glsl_Output :: struct {
    // Name of the compiled entry point.
    entry_point: string,
    // Pipeline stage the variant was compiled for.
    stage:       Ir_Shader_Stage,
    // Generated GLSL source text.
    source:      string,
    // Binding sidecar text; starts with `GLSL_SIDECAR_HEADER`.
    bindings:    string,
    // Structured binding metadata for package emission.
    metadata:    artifact.GL_Entry_Metadata,
}

/*
`Glsl_Result` owns the generated GLSL sources, binding sidecars and diagnostics.
*/
Glsl_Result :: struct {
    // Compiled variants, one per selected entry point.
    outputs:     [dynamic]Glsl_Output,
    // Diagnostics collected while compiling all variants.
    diagnostics: [dynamic]Diag_Diagnostic,
    // Allocator that owns `outputs`, `diagnostics` and their strings.
    allocator:   mem.Allocator,
}

/*
Frees every owned string in `result` and resets it to the zero value.

Inputs:

- `result`: result returned by `glsl_compile` (not nil-checked here).

Note:

- Frees with `result.allocator`, so the result must still carry the allocator
  it was created with. Safe to call twice.
*/
glsl_result_destroy :: proc(result: ^Glsl_Result) {
    // Release the cloned strings of every variant.
    for output in result.outputs {
        delete(output.entry_point, result.allocator)
        delete(output.source, result.allocator)
        delete(output.bindings, result.allocator)
        glsl_metadata_destroy(output.metadata, result.allocator)
    }
    delete(result.outputs)
    // Release the diagnostic messages.
    for dg in result.diagnostics {
        delete(dg.message, result.allocator)
    }
    delete(result.diagnostics)
    // Leave the result empty so a second destroy is a no-op.
    result^ = {}
}

/*
Reports whether a compile result carries no error diagnostic.

Returns:

- False when any diagnostic has severity `.Error`, true otherwise.
*/
glsl_result_ok :: proc(result: ^Glsl_Result) -> bool {
    // One error diagnostic makes the whole result unusable.
    for dg in result.diagnostics {
        if dg.severity == .Error {
            return false
        }
    }
    return true
}

/*
Magic first line of the binding sidecar produced by
`glsl_build_binding_sidecar`; the GL/WebGL2 runtime uses it to reject
sidecars written by an incompatible emitter version.

Sidecar v2 adds trailing metadata tokens to `sampler`, `image` and `ssbo`
records describing the shader-visible texture/sampler shape and storage
access; the runtime uses them to validate pipeline layouts against the shader.
*/
GLSL_SIDECAR_HEADER :: "# oda glsl bindings v2"

/*
Name of the internal uniform carrying the draw's `first_instance` value.

The GLSL emitter declares it in vertex variants that read
`@builtin(instance_index)` and the GL runtime sets it before direct draws, so
`gl_InstanceID` (which never includes `first_instance` in GL) matches WebGPU
semantics.
*/
GLSL_FIRST_INSTANCE_UNIFORM :: "oda_first_instance"

/*
Result of compiling a single entry point. Its strings are backed by the
caller-owned `strings.Builder` and by temp allocations, so `glsl_compile`
clones them into the caller allocator before returning them to the user.
*/
Glsl_Temp_Output :: struct {
    entry_point: string,
    stage:       Ir_Shader_Stage,
    source:      string,
    bindings:    string,
    metadata:    artifact.GL_Entry_Metadata,
}

/*
Sentinel stored in `Glsl_Function_Variant.bindings` for parameters that are not
handle resources and therefore stay in the GLSL function signature.
*/
GLSL_NO_BINDING :: Ir_Global_Handle(0xFFFF_FFFF)

/*
One emitted helper function variant.

GLSL ES 3.00 has no separate sampler values and cannot pass textures and
samplers independently. Each helper is therefore specialized per combination
of module-scope handle globals bound to its image and sampler parameters, like
Tint's handle specialization. `bindings` is parallel to the IR parameters.
*/
Glsl_Function_Variant :: struct {
    // IR function this variant specializes.
    fn:       Ir_Function_Handle,
    // Bound global for each handle parameter, or `GLSL_NO_BINDING`.
    bindings: []Ir_Global_Handle,
    // Variant indices of callees in first-seen order.
    callees:  [dynamic]int,
    // Emitted GLSL function name, empty until names are prepared.
    name:     string,
}

/*
`Glsl_Emitter` state for one shader variant. Most scratch memory is allocated
with the temporary allocator by `glsl_compile`.
*/
Glsl_Emitter :: struct {
    m:           ^Ir_Module,
    result:      ^Glsl_Result,
    ep:          ^Ir_Entry_Point,
    entry_fn_id: Ir_Function_Handle,
    entry_fn:    ^Ir_Function,
    sb:          ^strings.Builder,
    failed:      bool,
    // GLSL dialect and version emitted for this variant.
    target:      Glsl_Target,

    // Reachability and scan results.
    reachable:         []bool,
    is_entry_fn:       []bool,
    reachable_order:   [dynamic]Ir_Function_Handle,
    function_variants: [dynamic]Glsl_Function_Variant,
    used_globals:      map[Ir_Global_Handle]bool,
    used_constants:  map[Ir_Const_Handle]bool,
    used_overrides:  map[Ir_Override_Handle]bool,
    required_types:  [dynamic]Ir_Type_Handle,
    marked_types:    map[Ir_Type_Handle]bool,

    // Names.
    module_names:   map[string]bool,
    global_names:   map[Ir_Global_Handle]string,
    constant_names: map[Ir_Const_Handle]string,
    override_names: map[Ir_Override_Handle]string,
    struct_names:   map[Ir_Type_Handle]string,
    struct_fields:  map[Ir_Type_Handle][]string,
    local_names:    map[Ir_Local_Handle]string,

    // Current function emission context.
    cur_fn:         ^Ir_Function,
    cur_fn_id:      Ir_Function_Handle,
    cur_variant:    int,
    cur_bindings:   []Ir_Global_Handle,
    cur_is_entry:   bool,
    cur_arg_names:  []string,
    cur_has_return: bool,
    cur_ret_ty:     Ir_Type_Handle,
    call_results:   map[Ir_Expr_Handle]string,

    // Helper demand.
    need_bit_count:       bool,
    need_reverse_bits:    bool,
    need_find_lsb:        bool,
    need_find_msb:        bool,
    need_bfe:             bool,
    need_bfi:             bool,
    need_pack4x8:         bool,
    need_unpack4x8:       bool,
    need_dot4_i8_packed:  bool,
    need_dot4_u8_packed:  bool,
    frexp_types:          [dynamic]Ir_Type_Handle,
    modf_types:           [dynamic]Ir_Type_Handle,
    frexp_seen:           map[Ir_Type_Handle]bool,
    modf_seen:            map[Ir_Type_Handle]bool,

    // Combined samplers.
    sampler_pairs:           [dynamic]Glsl_Sampler_Pair,
    sampler_pair_seen:       map[Glsl_Sampler_Pair_Key]bool,
    sampler_pair_names:      map[Glsl_Sampler_Pair_Key]string,
    sampler_uniforms:        [dynamic]Glsl_Sampler_Uniform,
    texture_standalone:      map[Ir_Global_Handle]bool,
    texture_load_standalone: map[Ir_Global_Handle]bool,
    texture_sampler:         map[Ir_Global_Handle]map[Ir_Global_Handle]bool,
    texture_sampler_name:    map[Ir_Global_Handle]string,

    // Uniform buffers.
    ubos:          [dynamic]Glsl_Ubo_Info,
    ubo_by_global: map[Ir_Global_Handle]int,

    // Immediate-data uniform leaves exposed through the binding sidecar.
    immediates:     [dynamic]Glsl_Immediate_Item,
    // Total size in bytes of the shader's immediate data block.
    immediate_size: u32,

    // Storage buffers and storage images.
    ssbos:          [dynamic]Glsl_Ssbo_Info,
    ssbo_by_global: map[Ir_Global_Handle]int,
    images:         [dynamic]Glsl_Image_Info,
    image_by_global: map[Ir_Global_Handle]int,

    // Entry point IO state.
    io_has_position_out:   bool,
    io_has_point_size_out: bool,
    io_builtin_seen:       [Ir_Builtin]bool,

    // WebGL2 GLSL ES extension directives required by this variant.
    need_sample_variables:            bool,
    need_sample_interpolation:        bool,
    need_noperspective_interpolation: bool,
    need_multiview:                   bool,

    // Target feature demand recorded by the scan/expression passes.
    need_first_instance:   bool,
    need_cube_array:       bool,
    need_packing:          bool,
    need_texture_samples:  bool,
    need_texture_levels:   bool,

    // Temporary names inside generated code.
    temp_counter: int,
    loop_counter: int,
    pad_counter:  int,
}

/*
One combined sampler uniform: a texture and the sampler that is sampled with
it, each identifying its original group/binding metadata.
*/
Glsl_Sampler_Pair :: struct {
    texture: Ir_Global_Handle,
    sampler: Ir_Global_Handle,
}

/*
Map key identifying a texture/sampler pairing (GLSL ES has no separate
texture objects, so each pair becomes one combined sampler uniform).
*/
Glsl_Sampler_Pair_Key :: struct {
    texture: Ir_Global_Handle,
    sampler: Ir_Global_Handle,
}

/*
One emitted combined-sampler uniform together with the texture and sampler
binding metadata recorded in the sidecar. `has_sampler` is false for
standalone texel-fetch textures that have no sampler state.
*/
Glsl_Sampler_Uniform :: struct {
    // Group and binding of the texture global.
    texture_group:   u32,
    texture_binding: u32,
    // False for standalone texel-fetch textures without sampler state.
    has_sampler:     bool,
    // Group and binding of the paired sampler global (valid when `has_sampler`).
    sampler_group:   u32,
    sampler_binding: u32,
    // Mangled name of the emitted combined sampler uniform.
    name:            string,
    // GLSL sampler type text, e.g. `sampler2DShadow`.
    glsl_type:       string,
    // Shader texture dimension the sampler is declared with.
    dimension:       Ir_Image_Dimension,
    // True for depth textures.
    is_depth:        bool,
    // Element scalar kind for sampled textures.
    scalar:          Ir_Scalar_Kind,
    // True when the uniform uses the paired comparison sampler.
    comparison:      bool,
}

/*
Tells where an image/texture value passed to a call comes from.
*/
Glsl_Sampler_Source_Kind :: enum u8 {
    // No source recorded yet.
    None,
    // Sourced from a module-level texture/sampler global.
    Global,
    // Sourced from a parameter of the calling function.
    Wgsl_Param,
}

/*
Resolved origin of a sampler-valued argument: nothing, a module global, or a
parameter of the current function.
*/
Glsl_Sampler_Source :: struct {
    kind:   Glsl_Sampler_Source_Kind,
    global: Ir_Global_Handle,
    param:  u32,
}

/*
One emitted uniform block, matching a uniform-buffer global of the module.
`has_instance` is false when the block is emitted without an instance name and
is addressed as an anonymous interface block; `is_tight_matrix` marks blocks
whose only member is a 2-row matrix rewritten for std140 correctness.
*/
Glsl_Ubo_Info :: struct {
    // Global handle of the uniform-buffer variable.
    global:          Ir_Global_Handle,
    // Name of the emitted uniform block.
    block_name:      string,
    // Name of the block instance (only used when `has_instance`).
    instance_name:   string,
    // True when the block is addressed through `instance_name`.
    has_instance:    bool,
    // True when the block content is a struct type of the module.
    is_struct:       bool,
    // True for the single-matrix block that needs std140 row padding.
    is_tight_matrix: bool,
}

/*
One emitted storage buffer block, matching a `var<storage>` global.

Every block exposes a single member path used by lvalues: a struct block
declares its fields inline and uses the block instance name, while other
storage globals declare one anonymous member named after the global.
*/
Glsl_Ssbo_Info :: struct {
    // Global handle of the storage-buffer variable.
    global:           Ir_Global_Handle,
    // Name of the emitted buffer block.
    block_name:       string,
    // Instance or member name used to address the storage global.
    instance_name:    string,
    // True when the block ends with an instance name.
    has_instance:     bool,
    // True when the block content is a struct emitted field by field.
    is_struct:        bool,
    // True when the block ends with a runtime-sized array.
    has_runtime_array: bool,
}

/*
One immediate-data leaf uniform, emitted as a plain GLSL uniform variable.

The runtime resolves its location and updates it with the matching
`glUniform*` call from the command's immediate bytes.
*/
Glsl_Immediate_Item :: struct {
    // Byte offset inside the immediate data block.
    offset:     u32,
    // Bytes covered by this leaf in the WGSL immediate layout.
    size_bytes: u32,
    // Sidecar type token such as `f32x4` or `mat4x4`.
    kind:       string,
    // GLSL access path, e.g. `u_params.f_color`.
    path:       string,
}

/*
One emitted storage image uniform, matching a `texture_storage_*` global.
*/
Glsl_Image_Info :: struct {
    // Global handle of the storage texture.
    global:          Ir_Global_Handle,
    // Group and binding of the storage texture.
    group:           u32,
    binding:         u32,
    // Mangled GLSL image uniform name.
    name:            string,
    // GLSL image type, e.g. `image2D`.
    glsl_type:       string,
    // GLSL image format layout qualifier, e.g. `rgba8`.
    glsl_format:     string,
    // GLSL access qualifier (`readonly`, `writeonly` or empty).
    access_qualifier: string,
    // Storage texture dimension.
    dimension:        Ir_Image_Dimension,
    // Storage texture format.
    format:           Ir_Texel_Format,
    // Storage texture access mode.
    access:           Ir_Access_Mode,
}

/*
Records the first "feature not supported by the GLSL target" error and marks the
emitter as failed.

Inputs:

- `e`: emitter.
- `span`: source location; `format`/`args` - printf-style message.

Note:

- Only the first failure is recorded; later diagnostics are dropped so the
  emitter never reports cascading errors.
*/
glsl_emit_unsupported :: proc(e: ^Glsl_Emitter, span: Diag_Span, format: string, args: ..any) {
    if e.failed {
        return
    }
    // Latch the failure: later diagnostics are dropped.
    e.failed = true
    message := fmt.aprintf(format, ..args, allocator = e.result.allocator)
    append(&e.result.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = "glsl-unsupported",
        span     = span,
        message  = message,
    })
}

/*
Records the first internal/validation error (code `glsl-error`) and marks
the emitter as failed.

Inputs:

- `e`: emitter.
- `span`: source location; `format`/`args` - printf-style message.
*/
glsl_emit_error :: proc(e: ^Glsl_Emitter, span: Diag_Span, format: string, args: ..any) {
    if e.failed {
        return
    }
    // Latch the failure: later diagnostics are dropped.
    e.failed = true
    message := fmt.aprintf(format, ..args, allocator = e.result.allocator)
    append(&e.result.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = "glsl-error",
        span     = span,
        message  = message,
    })
}

/*
Compiles a module into GLSL variants, one per selected entry point.

Inputs:

- `m`: lowered shader module.
- `options`: entry point selection.

Returns:

- A `Glsl_Result` owning the generated sources, sidecars and diagnostics. Free
  it with `glsl_result_destroy`.

Note:

- Compute entry points are rejected anywhere in the module, matching the
  "no compute in WebGL2" limit of the target.
*/
glsl_compile :: proc(m: ^Ir_Module, options := GLSL_OPTIONS_DEFAULT) -> Glsl_Result {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == context.temp_allocator)

    result: Glsl_Result
    result.allocator = context.allocator
    result.outputs.allocator = context.allocator
    result.diagnostics.allocator = context.allocator

    // Reject a missing module before touching it.
    if m == nil {
        message := fmt.aprintf("%s", "module is null", allocator = result.allocator)
        append(&result.diagnostics, Diag_Diagnostic {
            severity = .Error,
            code     = "glsl-error",
            message  = message,
        })
        return result
    }

    // Resolve the set of entry points to compile.
    entry_indices: [dynamic]int
    entry_indices.allocator = context.temp_allocator

    // Explicit selection: the name must exist in the module.
    if len(options.entry_point) > 0 {
        found := false
        for ep, i in m.entry_points {
            if ep.name == options.entry_point {
                append(&entry_indices, i)
                found = true
                break
            }
        }
        if !found {
            message := fmt.aprintf(
                "entry point '%s' was not found",
                options.entry_point,
                allocator = context.allocator,
            )
            append(&result.diagnostics, Diag_Diagnostic {
                severity = .Error,
                code     = "glsl-error",
                message  = message,
            })
            return result
        }
    } else {
        // Without a selection every entry point is compiled.
        if len(m.entry_points) == 0 {
            message := fmt.aprintf(
                "module has no entry points to compile to GLSL",
                allocator = context.allocator,
            )
            append(&result.diagnostics, Diag_Diagnostic {
                severity = .Error,
                code     = "glsl-error",
                message  = message,
            })
            return result
        }
        for ep, i in m.entry_points {
            // Compute needs a target with compute shader support.
            if ep.stage == .Compute && !glsl_target_supports_compute(options.target) {
                message := fmt.aprintf(
                    "GLSL %s does not support compute shaders (entry point '%s')",
                    glsl_target_version_string(options.target),
                    ep.name,
                    allocator = context.allocator,
                )
                append(&result.diagnostics, Diag_Diagnostic {
                    severity = .Error,
                    code     = "glsl-unsupported",
                    span     = ep.span,
                    message  = message,
                })
                return result
            }
            append(&entry_indices, i)
        }
    }

    // Compile into temp memory first so a late failure can drop every variant.
    temp_outputs: [dynamic]Glsl_Temp_Output
    temp_outputs.allocator = context.temp_allocator

    for entry_index in entry_indices {
        ep := &m.entry_points[entry_index]
        // Same rejection for the explicitly selected entry point.
        if ep.stage == .Compute && !glsl_target_supports_compute(options.target) {
            message := fmt.aprintf(
                "GLSL %s does not support compute shaders (entry point '%s')",
                glsl_target_version_string(options.target),
                ep.name,
                allocator = result.allocator,
            )
            append(&result.diagnostics, Diag_Diagnostic {
                severity = .Error,
                code     = "glsl-unsupported",
                span     = ep.span,
                message  = message,
            })
            return result
        }

        source_sb := strings.builder_make(context.temp_allocator)
        output, ok := glsl_compile_entry_point(m, &result, ep, &source_sb, options.target)
        if !ok {
            return result
        }
        append(&temp_outputs, output)
    }

    // Success: clone the temp-backed strings into the caller allocator.
    for output in temp_outputs {
        append(&result.outputs, Glsl_Output {
            entry_point = strings.clone(output.entry_point, result.allocator),
            stage       = output.stage,
            source      = strings.clone(output.source, result.allocator),
            bindings    = strings.clone(output.bindings, result.allocator),
            metadata    = glsl_metadata_clone(output.metadata, result.allocator),
        })
    }
    return result
}

/*
Compiles one entry point and its reachable helpers into a GLSL variant.

Inputs:

- `m`: module.
- `result`: result receiving diagnostics.
- `ep`: entry point.
- `sb`: temp-allocated builder receiving the shader text.
- `target`: GLSL dialect and version to emit.

Returns:

- The variant (strings alias `sb` and temp memory) and whether the variant
  compiled without errors.
*/
glsl_compile_entry_point :: proc(
    m: ^Ir_Module,
    result: ^Glsl_Result,
    ep: ^Ir_Entry_Point,
    sb: ^strings.Builder,
    target: Glsl_Target,
) -> (
    output: Glsl_Temp_Output,
    ok: bool,
) {
    e: Glsl_Emitter
    glsl_init_emitter(&e, m, result, ep, sb)
    e.target = target

    // Scan and validate first: unsupported features stop before any emission.
    if !glsl_scan_and_validate(&e) {
        return {}, false
    }
    // Emit the shader text; a failure mid-emit aborts the variant.
    glsl_emit_shader(&e)
    if e.failed {
        return {}, false
    }

    // Capture the emitted source and its binding sidecar.
    output = Glsl_Temp_Output {
        entry_point = ep.name,
        stage       = ep.stage,
        source      = strings.to_string(sb^),
        bindings    = glsl_build_binding_sidecar(&e),
        metadata    = glsl_build_metadata(&e),
    }
    return output, true
}

/*
Initialises an emitter with temp-allocated scratch state for one variant.

Inputs:

- `e`: emitter to initialise.
- `m`: module.
- `result`: diagnostic sink.
- `ep`: entry point being compiled.
- `sb`: output builder.

Note:

- The transient string maps (names, call results, sampler state) live in the
  temp allocator; `glsl_compile` guards it with a temp guard.
*/
glsl_init_emitter :: proc(
    e: ^Glsl_Emitter,
    m: ^Ir_Module,
    result: ^Glsl_Result,
    ep: ^Ir_Entry_Point,
    sb: ^strings.Builder,
) {
    ta := context.temp_allocator
    // Bind module, diagnostics and output builder.
    e.m = m
    e.result = result
    e.ep = ep
    e.entry_fn_id = ep.function
    e.sb = sb
    // Per-function reachability and entry-point marker tables.
    e.reachable = make([]bool, len(m.functions), ta)
    e.is_entry_fn = make([]bool, len(m.functions), ta)
    for entry in m.entry_points {
        if int(entry.function) < len(e.is_entry_fn) {
            e.is_entry_fn[entry.function] = true
        }
    }
    if int(ep.function) < len(m.functions) {
        e.entry_fn = &m.functions[int(ep.function)]
    }

    // Scan result containers.
    e.reachable_order.allocator = ta
    e.function_variants.allocator = ta
    e.used_globals = make(map[Ir_Global_Handle]bool, ta)
    e.used_constants = make(map[Ir_Const_Handle]bool, ta)
    e.used_overrides = make(map[Ir_Override_Handle]bool, ta)
    e.required_types.allocator = ta
    e.marked_types = make(map[Ir_Type_Handle]bool, ta)

    // Name lookup maps (see back_glsl_names.odin).
    e.module_names = make(map[string]bool, ta)
    e.global_names = make(map[Ir_Global_Handle]string, ta)
    e.constant_names = make(map[Ir_Const_Handle]string, ta)
    e.override_names = make(map[Ir_Override_Handle]string, ta)
    e.struct_names = make(map[Ir_Type_Handle]string, ta)
    e.struct_fields = make(map[Ir_Type_Handle][]string, ta)
    e.local_names = make(map[Ir_Local_Handle]string, ta)
    e.call_results = make(map[Ir_Expr_Handle]string, ta)

    // Helper function demand tracking.
    e.frexp_types.allocator = ta
    e.modf_types.allocator = ta
    e.frexp_seen = make(map[Ir_Type_Handle]bool, ta)
    e.modf_seen = make(map[Ir_Type_Handle]bool, ta)

    // Combined sampler state.
    e.sampler_pairs.allocator = ta
    e.sampler_pair_seen = make(map[Glsl_Sampler_Pair_Key]bool, ta)
    e.sampler_pair_names = make(map[Glsl_Sampler_Pair_Key]string, ta)
    e.sampler_uniforms.allocator = ta
    e.texture_standalone = make(map[Ir_Global_Handle]bool, ta)
    e.texture_load_standalone = make(map[Ir_Global_Handle]bool, ta)
    e.texture_sampler = make(map[Ir_Global_Handle]map[Ir_Global_Handle]bool, ta)
    e.texture_sampler_name = make(map[Ir_Global_Handle]string, ta)

    // Uniform block state.
    e.ubos.allocator = ta
    e.ubo_by_global = make(map[Ir_Global_Handle]int, ta)
    e.immediates.allocator = ta

    // Storage buffer and storage image state.
    e.ssbos.allocator = ta
    e.ssbo_by_global = make(map[Ir_Global_Handle]int, ta)
    e.images.allocator = ta
    e.image_by_global = make(map[Ir_Global_Handle]int, ta)
}
