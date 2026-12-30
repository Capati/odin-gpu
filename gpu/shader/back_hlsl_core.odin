package shader
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"

import artifact "artifact"

/*
Public entry points and shared state of the HLSL backend.

`hlsl_compile` turns a lowered `Ir_Module` into one `Hlsl_Output` per entry point: the generated
HLSL source plus the binding sidecar the Direct3D backend reads to place resources. This file
holds the options, the result type that owns the generated text, the emitter state every other
HLSL file shares, and the diagnostic helpers that report unsupported features.

Note:

- Ownership is split between two allocators: the result owns everything it hands to the caller
  and frees it in `hlsl_result_destroy`, while all emitter scratch state lives in the temporary
  allocator of the `hlsl_compile` call.
*/

/*
HLSL shader model the generated source is written for.

Note:

- The model and the compiler family together decide which scalar types the target accepts:
  64-bit integers need a shader model of 6.0 or newer on DXC, 16-bit types need 6.2 or newer.
  The default is Shader Model 5.0 with FXC.
*/
Hlsl_Shader_Model :: enum u8 {
    // Shader Model 5.0: Direct3D 11 baseline and the default.
    V5_0,
    // Shader Model 5.1: Direct3D 11 feature level 12_0.
    V5_1,
    // Shader Model 6.0: first model with 64-bit integers (DXC only).
    V6_0,
    // Shader Model 6.1: no different lowering in this backend.
    V6_1,
    // Shader Model 6.2: first model with native 16-bit types.
    V6_2,
    // Shader Model 6.3: no different lowering in this backend.
    V6_3,
    // Shader Model 6.4: no different lowering in this backend.
    V6_4,
    // Shader Model 6.5: no different lowering in this backend.
    V6_5,
    // Shader Model 6.6: no different lowering in this backend.
    V6_6,
    // Shader Model 6.7: no different lowering in this backend.
    V6_7,
    // Shader Model 6.8: no different lowering in this backend.
    V6_8,
    // Shader Model 6.9: no different lowering in this backend.
    V6_9,
}

/*
HLSL compiler family the generated source is meant to be compiled with.

Note:

- Only the fact that the compiler is not FXC matters for code generation: it enables the shader
  model 6 features. The concrete value selects the profile and compiler lines of the binding
  sidecar.
*/
Hlsl_Compiler :: enum u8 {
    // Direct3D 11 compiler: shader model 5 only, no 64-bit integers.
    Fxc,
    // Direct3D 12 compiler, the 2018 release of the Shader Model 6 line.
    Dxc_2018,
    // Direct3D 12 compiler, the 2021 release of the Shader Model 6 line.
    Dxc_2021,
}

/*
Hlsl_Options controls HLSL generation.
*/
Hlsl_Options :: struct {
    // When non-empty, only the named entry point is compiled. Otherwise all
    // entry points of the module are compiled.
    entry_point:                  string,
    // Shader model and compiler family of the generated HLSL. Together they
    // decide which scalar types the target accepts and the sidecar profile line.
    shader_model:                 Hlsl_Shader_Model,
    // Compiler family the generated source is written for.
    compiler:                     Hlsl_Compiler,
    // When true, bindings use one register space per bind group (D3D12 style).
    // The default allocates flat registers in space 0 (D3D11).
    binding_spaces:               bool,
    // Highest UAV register count available to a stage; UAVs are allocated
    // from the top down so they do not overlap render target slots.
    uav_slot_count:               u32,
    // Number of WGSL bind groups. Used by the D3D12-style defaults for the
    // internal constants block (register space max_bind_groups + 4).
    max_bind_groups:              u32,
    // Placement of the internal constant buffer holding immediates and the
    // builtin offsets (first_vertex, first_instance, num_workgroups). Unset
    // means register b13 in space 0 for flat D3D11 shaders, or register b0 in
    // space max_bind_groups + 4 when binding_spaces is enabled.
    internal_space:               Maybe(u32),
    // Explicit register inside the internal constants block's space.
    internal_register:            Maybe(u32),
    // Optional explicit placement keyed by the WGSL (group, binding). Entries
    // override automatic allocation and reserve their register; unlisted
    // resources continue to be allocated deterministically. In flat D3D11 mode
    // targets must use space 0; enable binding_spaces for arbitrary spaces.
    binding_map:                  map[Ir_Resource_Binding]Hlsl_Binding_Target,
    // Explicit Naga-style placement for the three planes and parameters
    // cbuffer of each texture_external binding. Unlisted external textures
    // allocate three SRVs and one CBV automatically.
    external_texture_binding_map: map[Ir_Resource_Binding]Hlsl_External_Texture_Target,
    // Naga-style safety switches. force_loop_bounding injects a countdown
    // guard into every WGSL loop to defeat compiler infinite-loop reasoning;
    // restrict_indexing clamps dynamic vector/matrix/array indices to the
    // static bound (matching Naga's index checks).
    force_loop_bounding:          bool,
    // When true, dynamic indices into value memory are clamped to their bound.
    restrict_indexing:            bool,
}

/*
Zero value of `Hlsl_Options`, used as the default for the public entry points.
*/
HLSL_OPTIONS_DEFAULT :: Hlsl_Options{}

/*
Explicit HLSL register placement for one WGSL resource binding, mirroring Naga's BindTarget
(space + register).
*/
Hlsl_Binding_Target :: struct {
    // Register space the binding lives in.
    space:             u32,
    // Register number inside that space.
    register:          u32,
    // Per-binding hint (Naga BindTarget::restrict_indexing): clamp dynamic
    // indexing into this uniform buffer when Hlsl_Options.restrict_indexing is set.
    restrict_indexing: bool,
}

/*
Binding targets for one lowered external texture: three Texture2D planes and the parameters
cbuffer, mirroring Naga's ExternalTextureBindTarget.
*/
Hlsl_External_Texture_Target :: struct {
    // Explicit placement of the three plane SRVs, in plane order.
    planes: [3]Hlsl_Binding_Target,
    // Explicit placement of the parameters cbuffer.
    params: Hlsl_Binding_Target,
}

/*
Resolved binding placement of one `texture_external` global.

Note:

- The three planes and the parameters cbuffer are allocated by the binder and read again when
  the plane declarations, the operators and the helper calls of that global are emitted.
*/
Hlsl_External_Texture_Info :: struct {
    // Global handle of the texture_external variable.
    global:  Ir_Global_Handle,
    // Bind group the external texture was declared in.
    group:   u32,
    // Binding number inside that group.
    binding: u32,
    // Placement of the three plane SRVs, in order.
    planes:  [3]Hlsl_Binding_Target,
    // Placement of the parameters cbuffer.
    params:  Hlsl_Binding_Target,
}

/*
One allocated resource binding, in bind-group order.

Note:

- The binder appends one entry per resource while it walks the globals, and the sidecar writer
  emits them in that same order.
*/
Hlsl_Binding_Assign :: struct {
    // Global the resource belongs to.
    global:   Ir_Global_Handle,
    // Bind group of the resource in WGSL.
    group:    u32,
    // Binding number inside the group.
    binding:  u32,
    // HLSL register class letter: 'b', 't', 's' or 'u'.
    class:    u8,
    // Register space the resource was placed in.
    space:    u32,
    // Register number inside that space.
    register: u32,
}

/*
Key that identifies one generated texture-query helper.

Note:

- Two queries share a helper only when they agree on the image type, the query kind and the
  result type, because all three appear in the helper signature.
*/
Hlsl_Query_Helper_Key :: struct {
    // Type handle of the queried image.
    image_ty:  Ir_Type_Handle,
    // Which query the helper answers.
    kind:      Ir_Image_Query_Kind,
    // Type handle the helper returns.
    result_ty: Ir_Type_Handle,
}

/*
A generated texture-query helper: the key it serves and the name to call.
*/
Hlsl_Query_Helper :: struct {
    // Query this helper is generated for.
    key:  Hlsl_Query_Helper_Key,
    // HLSL name of the generated helper function.
    name: string,
}

/*
One HLSL shader variant (one entry point and one stage) together with the binding sidecar
consumed by the Direct3D 11 backend.
*/
Hlsl_Output :: struct {
    // Name of the WGSL entry point this variant was built for.
    entry_point: string,
    // Shader stage of that entry point.
    stage:       Ir_Shader_Stage,
    // Generated HLSL source for the entry point.
    source:      string,
    // Binding sidecar consumed by the Direct3D backend.
    bindings:    string,
    // Structured binding metadata for package emission.
    metadata:    artifact.D3D11_Entry_Metadata,
}

/*
Hlsl_Result owns the generated HLSL sources, binding sidecars and diagnostics.
*/
Hlsl_Result :: struct {
    // One variant per compiled entry point.
    outputs:     [dynamic]Hlsl_Output,
    // Errors reported while compiling.
    diagnostics: [dynamic]Diag_Diagnostic,
    // Allocator that owns every string in the result.
    allocator:   mem.Allocator,
}

/*
Frees everything a result owns and empties it.

Inputs:

- `result`: the result to destroy; destroying an already empty result is a no-op.

Note:

- All allocations are freed with `result.allocator`, the allocator the result was created with.
*/
hlsl_result_destroy :: proc(result: ^Hlsl_Result) {
    // Every string in the result was cloned with result.allocator, so it is
    // freed with the same allocator here.
    for output in result.outputs {
        delete(output.entry_point, result.allocator)
        delete(output.source, result.allocator)
        delete(output.bindings, result.allocator)
        hlsl_metadata_destroy(output.metadata, result.allocator)
    }
    delete(result.outputs)
    for dg in result.diagnostics {
        delete(dg.message, result.allocator)
    }
    delete(result.diagnostics)
    result^ = {}
}

/*
Reports whether a result compiled without errors.

Inputs:

- `result`: the result to test.

Returns:

- true when no diagnostic has severity .Error; warnings do not fail the result.
*/
hlsl_result_ok :: proc(result: ^Hlsl_Result) -> bool {
    // Any error diagnostic fails the result; warnings are ignored.
    for dg in result.diagnostics {
        if dg.severity == .Error {
            return false
        }
    }
    return true
}

/*
Header line of the D3D12-style binding sidecar, which carries register spaces. The flat D3D11
sidecar starts with "# oda dxbc bindings v2" instead.
*/
HLSL_SIDECAR_HEADER :: "# oda hlsl bindings v1"

/*
One finished variant before it is copied into the result's allocator.

Note:

- The strings point into the temporary builder and the temporary allocator, so `hlsl_compile`
  clones them before it returns.
*/
Hlsl_Temp_Output :: struct {
    // Name of the WGSL entry point this variant was built for.
    entry_point: string,
    // Stage of that entry point.
    stage:       Ir_Shader_Stage,
    // Generated HLSL source.
    source:      string,
    // Binding sidecar for the Direct3D backend.
    bindings:    string,
    // Structured binding metadata for package emission.
    metadata:    artifact.D3D11_Entry_Metadata,
}

/*
Hlsl_Emitter state for one shader variant. Most scratch memory is allocated with the temporary
allocator by `hlsl_compile`.
*/
Hlsl_Emitter :: struct {
    // Module being compiled, the result that owns the diagnostics and the
    // options this variant was requested with.
    m:           ^Ir_Module,
    // Result that owns the diagnostics of the variant being emitted.
    result:      ^Hlsl_Result,
    // Options this variant was requested with.
    options:     Hlsl_Options,
    // Entry point being compiled and the function it refers to.
    ep:          ^Ir_Entry_Point,
    // Handle of the entry point's function.
    entry_fn_id: Ir_Function_Handle,
    // Pointer to the entry point's function, when the handle is in range.
    entry_fn:    ^Ir_Function,
    // Builder that receives the generated source, and the sticky failure flag
    // that makes later diagnostic calls no-ops.
    sb:          ^strings.Builder,
    // Sticky failure flag; set by the first reported diagnostic.
    failed:      bool,

    // Reachability and scan results.
    reachable:       []bool,
    // Flags marking every module entry point function.
    is_entry_fn:     []bool,
    // Reachable functions in the order the scan found them.
    reachable_order: [dynamic]Ir_Function_Handle,
    // Function handles called by each reachable function.
    callees:         map[Ir_Function_Handle][dynamic]Ir_Function_Handle,
    // Globals referenced by the variant.
    used_globals:    map[Ir_Global_Handle]bool,
    // Module constants referenced by the variant.
    used_constants:  map[Ir_Const_Handle]bool,
    // Pipeline overrides referenced by the variant.
    used_overrides:  map[Ir_Override_Handle]bool,
    // Aggregate types that need generated constructors or typedefs.
    required_types:  [dynamic]Ir_Type_Handle,
    // Types marked for naming and emission during the scan.
    marked_types:    map[Ir_Type_Handle]bool,

    // Names.
    module_names:   map[string]bool,
    // HLSL names assigned to globals, cached per handle.
    global_names:   map[Ir_Global_Handle]string,
    // HLSL names assigned to non-entry functions.
    function_names: map[Ir_Function_Handle]string,
    // HLSL names assigned to module constants.
    constant_names: map[Ir_Const_Handle]string,
    // HLSL names assigned to pipeline overrides.
    override_names: map[Ir_Override_Handle]string,
    // HLSL names assigned to struct types.
    struct_names:   map[Ir_Type_Handle]string,
    // Mangled member names for each struct type.
    struct_fields:  map[Ir_Type_Handle][]string,
    // HLSL names assigned to function-local variables.
    local_names:    map[Ir_Local_Handle]string,

    // Current function emission context.
    cur_fn:                  ^Ir_Function,
    // Handle of the function currently being emitted.
    cur_fn_id:               Ir_Function_Handle,
    // Whether the current function is an entry point.
    cur_is_entry:            bool,
    // HLSL names of the current function's arguments.
    cur_arg_names:           []string,
    // Whether the current function's result is used.
    cur_has_return:          bool,
    // Type handle of the current function's return value.
    cur_ret_ty:              Ir_Type_Handle,
    // Temporary names for call and atomic results, keyed by expression.
    call_results:            map[Ir_Expr_Handle]string,
    // Storage pointer parameters are lowered to (buffer, uint offset) pairs.
    // Current function variant names/classes are indexed by original arg.
    cur_storage_buf_names:   []string,
    // Offset variable names of the current storage pointer parameters.
    cur_storage_off_names:   []string,
    // Read/write classes of the current storage pointer parameters.
    cur_storage_arg_classes: []u8,
    // Flat workgroup memory: workgroup pointer parameters become uint byte
    // offsets into the groupshared `oda_wg_mem` array.
    cur_workgroup_off_names: []string,
    // Whether the current function uses flat workgroup memory.
    workgroup_flat:          bool,
    // Flat byte offset assigned to each workgroup global.
    workgroup_offsets:       map[Ir_Global_Handle]u32,
    // Total size in bytes of the flat workgroup memory block.
    workgroup_total_size:    u32,
    // Call sites that pass pointers to storage parameters.
    storage_param_calls:     [dynamic]Hlsl_Storage_Param_Call,
    // Propagated access masks for storage parameter call sites.
    storage_param_masks:     map[u64]u8,
    // Struct types that need a block representation helper.
    block_required:          map[Ir_Type_Handle]bool,
    // External textures used by the variant, in binding order.
    external_textures:       [dynamic]Hlsl_External_Texture_Info,
    // Index of each external texture in `external_textures`.
    external_by_global:      map[Ir_Global_Handle]int,

    // Helper demand.
    need_bit_count:       bool,
    // Whether the reverse-bits helper is needed.
    need_reverse_bits:    bool,
    // Whether the find-lsb helper is needed.
    need_find_lsb:        bool,
    // Whether the find-msb helper is needed.
    need_find_msb:        bool,
    // Whether the bitfield-extract helper is needed.
    need_bfe:             bool,
    // Whether the bitfield-insert helper is needed.
    need_bfi:             bool,
    // Whether the 4x8 pack helpers are needed.
    need_pack4x8:         bool,
    // Whether the 4x8 unpack helpers are needed.
    need_unpack4x8:       bool,
    // Whether the packed signed dot product helper is needed.
    need_dot4_i8_packed:  bool,
    // Whether the packed unsigned dot product helper is needed.
    need_dot4_u8_packed:  bool,
    // Whether the f64-to-i64 bitcast helper is needed.
    need_bitcast_f64_i64: bool,
    // Whether the f64-to-u64 bitcast helper is needed.
    need_bitcast_f64_u64: bool,
    // Whether the i64-to-f64 bitcast helper is needed.
    need_bitcast_i64_f64: bool,
    // Whether the u64-to-f64 bitcast helper is needed.
    need_bitcast_u64_f64: bool,
    // Result structs that need a frexp wrapper, in first-seen order.
    frexp_types:          [dynamic]Ir_Type_Handle,
    // Result structs that need a modf wrapper, in first-seen order.
    modf_types:           [dynamic]Ir_Type_Handle,
    // Deduplication set for `frexp_types`.
    frexp_seen:           map[Ir_Type_Handle]bool,
    // Deduplication set for `modf_types`.
    modf_seen:            map[Ir_Type_Handle]bool,

    // Combined samplers.
    sampler_pairs:           [dynamic]Hlsl_Sampler_Pair,
    // Deduplication set for `sampler_pairs`.
    sampler_pair_seen:       map[Hlsl_Sampler_Pair_Key]bool,
    // HLSL names assigned to each recorded texture/sampler pair.
    sampler_pair_names:      map[Hlsl_Sampler_Pair_Key]string,
    // Sampler metadata emitted into the binding sidecar.
    sampler_uniforms:        [dynamic]Hlsl_Sampler_Uniform,
    // Textures used without a paired sampler.
    texture_standalone:      map[Ir_Global_Handle]bool,
    // Textures used by load-only standalone accesses.
    texture_load_standalone: map[Ir_Global_Handle]bool,
    // Samplers each texture is sampled with.
    texture_sampler:         map[Ir_Global_Handle]map[Ir_Global_Handle]bool,
    // Name of the last recorded sampler pair for a texture.
    texture_sampler_name:    map[Ir_Global_Handle]string,
    // Resolved sampler origin of each texture parameter.
    image_param_source:      map[Hlsl_Param_Key]Hlsl_Sampler_Source,
    // Whether a texture parameter is also used by a load-only access.
    image_param_load:        map[Hlsl_Param_Key]bool,

    // Uniform buffers.
    ubos:          [dynamic]Hlsl_Ubo_Info,
    // Index of each uniform buffer global in `ubos`.
    ubo_by_global: map[Ir_Global_Handle]int,

    // Entry point IO state.
    io_has_position_out:         bool,
    // Whether the entry point writes SV_PointSize.
    io_has_point_size_out:       bool,
    // Builtins seen while emitting the entry point signature.
    io_builtin_seen:             [Ir_Builtin]bool,
    // HLSL field expression for SV_GroupIndex used to guard workgroup zero-init.
    workgroup_index_field:       string,
    // Linear indexing builtins are synthesized from their constituent builtins.
    need_linear_workgroup_index: bool,
    // Whether linear global invocation index needs to be synthesized.
    need_linear_global_index:    bool,

    // WebGL2 HLSL extension directives required by this variant.
    need_sample_variables:            bool,
    // Whether the sample interpolation directive is needed.
    need_sample_interpolation:        bool,
    // Whether the noperspective interpolation directive is needed.
    need_noperspective_interpolation: bool,
    // Whether the multiview extension directive is needed.
    need_multiview:                   bool,

    // Temporary names inside generated code.
    temp_counter: int,
    // Counter for generated loop temporaries.
    loop_counter: int,
    // Counter for generated padding temporaries.
    pad_counter:  int,

    // Statement-level hoisting for expressions that must emit statements
    // (for example workgroupUniformLoad barriers). `cur_indent` tracks the
    // indentation of the statement being emitted.
    hoist:      ^strings.Builder,
    // Indentation of the statement currently being emitted.
    cur_indent: int,

    // Binding allocation and entry point metadata.
    bindings:            [dynamic]Hlsl_Binding_Assign,
    // Index of each global's binding in `bindings`.
    binding_by_global:   map[Ir_Global_Handle]int,
    // Next free constant buffer register.
    next_cbv:            u32,
    // Next free shader resource register.
    next_srv:            u32,
    // Next free sampler register.
    next_sampler:        u32,
    // Next free unordered access register, allocated downwards.
    next_uav:            u32,
    // Whether the entry point reads SV_VertexID.
    uses_vertex_id:      bool,
    // Whether the entry point reads SV_InstanceID.
    uses_instance_id:    bool,
    // Whether the entry point follows the first-instance offset contract.
    has_offset_contract: bool,

    // Resolved internal constants block placement and immediate metadata.
    internal_space:    u32,
    // Register of the internal constants block inside its space.
    internal_register: u32,
    // Global handle backing the immediate data block.
    immediate_global:  Ir_Global_Handle,
    // Whether the variant has an immediate data block.
    has_immediate:     bool,
    // Size in bytes of the immediate data block.
    immediate_size:    u32,

    // Texture query helpers, one per distinct (image type, query, result type)
    // triple, and the index of each in `query_helpers`.
    query_helpers:       [dynamic]Hlsl_Query_Helper,
    // Index of each query helper key in `query_helpers`.
    query_helper_by_key: map[Hlsl_Query_Helper_Key]int,
}

/*
One texture/sampler combination recorded while scanning.

Note:

- HLSL samples textures and samplers as separate objects, so the pair list only
  records which sampler globals were used with each texture global.
*/
Hlsl_Sampler_Pair :: struct {
    // Global handle of the sampled texture.
    texture: Ir_Global_Handle,
    // Global handle of the sampler it is sampled with.
    sampler: Ir_Global_Handle,
}

/*
Map key that deduplicates recorded texture/sampler pairs.
*/
Hlsl_Sampler_Pair_Key :: struct {
    // Global handle of the sampled texture.
    texture: Ir_Global_Handle,
    // Global handle of the sampler it is sampled with.
    sampler: Ir_Global_Handle,
}

/*
Binding placement and HLSL names of one texture/sampler pair.

Note:

- Carries the WGSL group and binding of the texture and, when present, the
  sampler, together with the generated names.
*/
Hlsl_Sampler_Uniform :: struct {
    // Bind group the texture was declared in.
    texture_group:   u32,
    // Binding number of the texture inside its group.
    texture_binding: u32,
    // False when the texture is used without a sampler.
    has_sampler:     bool,
    // Bind group of the sampler, when there is one.
    sampler_group:   u32,
    // Binding number of the sampler inside its group.
    sampler_binding: u32,
    // HLSL name of the combined sampler or texture.
    name:            string,
    // Sampler type text carried over from the GLSL emitter; never set or read
    // by this backend.
    glsl_type:       string,
}

/*
Key that identifies one parameter of one function.

Note:

- Used to remember which sampler a texture parameter is sampled with, per callee and parameter
  index.
*/
Hlsl_Param_Key :: struct {
    // Function the parameter belongs to.
    fn:  Ir_Function_Handle,
    // Parameter index inside that function.
    arg: u32,
}

/*
One call site that passes a pointer to a storage parameter.

Note:

- The scan records these so access bits can be propagated from the caller's argument to the
  callee's parameter, which decides whether the lowered buffer parameter is read-only.
*/
Hlsl_Storage_Param_Call :: struct {
    // Function that makes the call.
    caller:     Ir_Function_Handle,
    // Function whose storage parameter is passed.
    callee:     Ir_Function_Handle,
    // Parameter index inside the callee.
    callee_arg: u32,
    // Expression the caller passes at that position.
    arg:        Ir_Expr_Handle,
    // Source span of the call, used for diagnostics.
    span:       Diag_Span,
}

/*
Packs a function handle and a parameter index into one map key.

Inputs:

- `fh`: callee handle.
- `arg`: parameter index inside the callee.

Returns:

- The handle in the high 32 bits and the index in the low 32 bits.
*/
hlsl_storage_param_key :: proc(fh: Ir_Function_Handle, arg: u32) -> u64 {
    // Pack callee handle and argument index into one 64-bit key.
    return (u64(u32(fh)) << 32) | u64(arg)
}

/*
Where the sampler of a texture parameter comes from.
*/
Hlsl_Sampler_Source_Kind :: enum u8 {
    // Not resolved yet; the parameter has not been sampled.
    None,
    // The sampler is a module-scope variable.
    Global,
    // The sampler is another parameter of the same function.
    Wgsl_Param,
}

/*
Resolved origin of the first sampler a texture parameter is sampled with.

Note:

- HLSL keeps texture and sampler parameters separate, so later samplers for
  the same texture parameter remain valid; this records the first one only for
  the helper argument path.
*/
Hlsl_Sampler_Source :: struct {
    // Which of the two fields below is meaningful.
    kind:   Hlsl_Sampler_Source_Kind,
    // Sampler global, when kind is .Global.
    global: Ir_Global_Handle,
    // Sampler parameter index, when kind is .Param.
    param:  u32,
}

/*
How one uniform buffer global is represented in the generated HLSL.

Note:

- A uniform struct becomes a cbuffer block plus an instance name, unless the block has to be
  addressed as a value (`uses_block_repr`). A `matCx2` uniform is split into one column variable
  per column (`is_tight_matrix`), which is why the tight matrix paths in the expression writer
  exist.
*/
Hlsl_Ubo_Info :: struct {
    // Global handle of the uniform variable.
    global:          Ir_Global_Handle,
    // Name of the emitted cbuffer block.
    block_name:      string,
    // Name of the variable inside that block.
    instance_name:   string,
    // True when members are reached through instance_name.
    has_instance:    bool,
    // True when the uniform's type is a struct.
    is_struct:       bool,
    // True when the uniform is a matCx2 split into columns.
    is_tight_matrix: bool,
    // True when the block cannot be represented by plain members (nested matCx2
    // or an f16 aggregate) and needs a wrapper struct for the block value.
    uses_block_repr: bool,
}

/*
Reports that the module uses a WGSL feature this backend cannot express.

Inputs:

- `e`: HLSL emitter; the failure is recorded on it.
- `span`: source span of the offending construct.
- `format`: printf-style message.
- `args`: message arguments; the message is formatted with the result allocator.

Note:

- Only the first failure is reported. Later calls are ignored so one unsupported construct does
  not bury the first diagnostic in noise.
*/
hlsl_emit_unsupported :: proc(e: ^Hlsl_Emitter, span: Diag_Span, format: string, args: ..any) {
    // Keep the first failure: later ones would only hide the real cause.
    if e.failed {
        return
    }
    e.failed = true
    message := fmt.aprintf(format, ..args, allocator = e.result.allocator)
    append(&e.result.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = "hlsl-unsupported",
        span     = span,
        message  = message,
    })
}

/*
Reports an internal backend error.

Inputs:

- `e`: HLSL emitter; the failure is recorded on it.
- `span`: source span of the offending construct.
- `format`: printf-style message.
- `args`: message arguments; the message is formatted with the result allocator.

Note:

- Errors are for invariants of this backend ("internal error: ..."), while
  `hlsl_emit_unsupported` is for features that are valid WGSL but not lowered here. Only the
  first failure is recorded.
*/
hlsl_emit_error :: proc(e: ^Hlsl_Emitter, span: Diag_Span, format: string, args: ..any) {
    // Only the first failure is recorded, as in hlsl_emit_unsupported.
    if e.failed {
        return
    }
    e.failed = true
    message := fmt.aprintf(format, ..args, allocator = e.result.allocator)
    append(&e.result.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = "hlsl-error",
        span     = span,
        message  = message,
    })
}

/*
Compiles a module to HLSL, one variant per requested entry point.

Inputs:

- `m`: the lowered module; a nil module yields an error diagnostic.
- `options`: HLSL generation options; the zero value selects Shader Model 5.0 with FXC and flat
  D3D11 registers.

Returns:

- The result, which owns every generated string and diagnostic. The caller must release it with
  `hlsl_result_destroy`.

Note:

- Compilation stops at the first failing entry point: no output is reported for any entry point
  then, only the diagnostics collected so far. Callers should also test `hlsl_result_ok`, since
  a result may carry errors and no outputs.
*/
hlsl_compile :: proc(m: ^Ir_Module, options := HLSL_OPTIONS_DEFAULT) -> Hlsl_Result {
    // All per-variant scratch state lives in the temporary allocator, so a
    // failed variant cannot leak.
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == context.temp_allocator)

    result: Hlsl_Result
    result.allocator = context.allocator
    result.outputs.allocator = context.allocator
    result.diagnostics.allocator = context.allocator

    if m == nil {
        message := fmt.aprintf("%s", "module is null", allocator = result.allocator)
        append(&result.diagnostics, Diag_Diagnostic {
            severity = .Error,
            code     = "hlsl-error",
            message  = message,
        })
        return result
    }

    entry_indices: [dynamic]int
    entry_indices.allocator = context.temp_allocator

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
                code     = "hlsl-error",
                message  = message,
            })
            return result
        }
    } else {
        if len(m.entry_points) == 0 {
            message := fmt.aprintf(
                "module has no entry points to hlsl_compile to HLSL",
                allocator = context.allocator,
            )
            append(&result.diagnostics, Diag_Diagnostic {
                severity = .Error,
                code     = "hlsl-error",
                message  = message,
            })
            return result
        }
        for _, i in m.entry_points {
            append(&entry_indices, i)
        }
    }

    temp_outputs: [dynamic]Hlsl_Temp_Output
    temp_outputs.allocator = context.temp_allocator

    // Each entry point becomes an independent variant with its own emitter
    // and its own builder.
    for entry_index in entry_indices {
        ep := &m.entry_points[entry_index]
        source_sb := strings.builder_make(context.temp_allocator)
        output, ok := hlsl_compile_entry_point(m, &result, ep, &source_sb, options)
        if !ok {
            return result
        }
        append(&temp_outputs, output)
    }

    // Only the finished variants are copied into the result's allocator.
    for output in temp_outputs {
        append(&result.outputs, Hlsl_Output {
            entry_point = strings.clone(output.entry_point, result.allocator),
            stage       = output.stage,
            source      = strings.clone(output.source, result.allocator),
            bindings    = strings.clone(output.bindings, result.allocator),
            metadata    = hlsl_metadata_clone(output.metadata, result.allocator),
        })
    }
    return result
}

/*
Compiles one entry point of a module to HLSL.

Inputs:

- `m`: the module to compile from.
- `result`: result that owns the diagnostics of this variant.
- `ep`: entry point to compile.
- `sb`: builder that receives the generated source; owned by the caller and expected to be
  temporary.
- `options`: HLSL generation options.

Returns:

- The variant, with the source and sidecar borrowed from temporary memory, and true; or an empty
  variant and false after reporting a diagnostic.
*/
hlsl_compile_entry_point :: proc(
    m: ^Ir_Module,
    result: ^Hlsl_Result,
    ep: ^Ir_Entry_Point,
    sb: ^strings.Builder,
    options := HLSL_OPTIONS_DEFAULT,
) -> (
    output: Hlsl_Temp_Output,
    ok: bool,
) {
    e: Hlsl_Emitter
    hlsl_init_emitter(&e, m, result, ep, sb, options)

    // Scan first so unsupported features fail before any source is written.
    if !hlsl_scan_and_validate(&e) {
        return {}, false
    }
    hlsl_emit_shader(&e)
    if e.failed {
        return {}, false
    }

    // Hand back the finished variant while its strings still point at
    // temporary memory; the caller clones them.
    output = Hlsl_Temp_Output {
        entry_point = ep.name,
        stage       = ep.stage,
        source      = strings.to_string(sb^),
        bindings    = hlsl_build_binding_sidecar(&e),
        metadata    = hlsl_build_metadata(&e),
    }
    return output, true
}

/*
Fills in the emitter state for one variant.

Inputs:

- `e`: emitter to initialise; it is expected to be zeroed, since only the fields that have a
  non-zero default are assigned here.
- `m`: the module being compiled.
- `result`: result that owns the diagnostics of this variant.
- `ep`: entry point being compiled.
- `sb`: builder that receives the generated source.
- `options`: HLSL generation options.

Note:

- Every map, slice and dynamic array the emitter uses is created here with the temporary
  allocator, so nothing needs to be freed after a variant is emitted.
*/
hlsl_init_emitter :: proc(
    e: ^Hlsl_Emitter,
    m: ^Ir_Module,
    result: ^Hlsl_Result,
    ep: ^Ir_Entry_Point,
    sb: ^strings.Builder,
    options := HLSL_OPTIONS_DEFAULT,
) {
    ta := context.temp_allocator
    e.m = m
    e.result = result
    e.options = options
    // Apply the option defaults, then resolve the internal constants block
    // placement from binding_spaces and the explicit overrides.
    if e.options.uav_slot_count == 0 {
        e.options.uav_slot_count = 8
    }
    if e.options.max_bind_groups == 0 {
        e.options.max_bind_groups = 4
    }
    e.internal_space = 0
    e.internal_register = 13
    if e.options.binding_spaces {
        e.internal_space = e.options.max_bind_groups + 4
        e.internal_register = 0
    }
    if space, has := e.options.internal_space.?; has {
        e.internal_space = space
    }
    if register, has := e.options.internal_register.?; has {
        e.internal_register = register
    }
    e.ep = ep
    e.entry_fn_id = ep.function
    e.sb = sb
    // Reachability tables are sized to the module function list; every entry
    // point is recorded so the scan never emits it as a helper.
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

    // Scan result containers all live in the temporary allocator.
    e.reachable_order.allocator = ta
    e.callees = make(map[Ir_Function_Handle][dynamic]Ir_Function_Handle, ta)
    e.used_globals = make(map[Ir_Global_Handle]bool, ta)
    e.used_constants = make(map[Ir_Const_Handle]bool, ta)
    e.used_overrides = make(map[Ir_Override_Handle]bool, ta)
    e.required_types.allocator = ta
    e.marked_types = make(map[Ir_Type_Handle]bool, ta)

    // Naming maps: one cache per declaration kind plus the module-wide set.
    e.module_names = make(map[string]bool, ta)
    e.global_names = make(map[Ir_Global_Handle]string, ta)
    e.function_names = make(map[Ir_Function_Handle]string, ta)
    e.constant_names = make(map[Ir_Const_Handle]string, ta)
    e.override_names = make(map[Ir_Override_Handle]string, ta)
    e.struct_names = make(map[Ir_Type_Handle]string, ta)
    e.struct_fields = make(map[Ir_Type_Handle][]string, ta)
    e.local_names = make(map[Ir_Local_Handle]string, ta)
    e.call_results = make(map[Ir_Expr_Handle]string, ta)

    // Helper demand lists and their deduplication sets.
    e.frexp_types.allocator = ta
    e.modf_types.allocator = ta
    e.frexp_seen = make(map[Ir_Type_Handle]bool, ta)
    e.modf_seen = make(map[Ir_Type_Handle]bool, ta)

    // Combined sampler tables and per-parameter sampler origins.
    e.sampler_pairs.allocator = ta
    e.sampler_pair_seen = make(map[Hlsl_Sampler_Pair_Key]bool, ta)
    e.sampler_pair_names = make(map[Hlsl_Sampler_Pair_Key]string, ta)
    e.sampler_uniforms.allocator = ta
    e.texture_standalone = make(map[Ir_Global_Handle]bool, ta)
    e.texture_load_standalone = make(map[Ir_Global_Handle]bool, ta)
    e.texture_sampler = make(map[Ir_Global_Handle]map[Ir_Global_Handle]bool, ta)
    e.texture_sampler_name = make(map[Ir_Global_Handle]string, ta)
    e.image_param_source = make(map[Hlsl_Param_Key]Hlsl_Sampler_Source, ta)
    e.image_param_load = make(map[Hlsl_Param_Key]bool, ta)

    e.ubos.allocator = ta
    e.ubo_by_global = make(map[Ir_Global_Handle]int, ta)
    e.bindings.allocator = ta
    e.binding_by_global = make(map[Ir_Global_Handle]int, ta)
    e.next_uav = e.options.uav_slot_count
    e.query_helpers.allocator = ta
    e.query_helper_by_key = make(map[Hlsl_Query_Helper_Key]int, ta)
    e.storage_param_calls.allocator = ta
    e.storage_param_masks = make(map[u64]u8, ta)
    e.workgroup_offsets = make(map[Ir_Global_Handle]u32, ta)
    e.block_required = make(map[Ir_Type_Handle]bool, ta)
    e.external_textures.allocator = ta
    e.external_by_global = make(map[Ir_Global_Handle]int, ta)
}
