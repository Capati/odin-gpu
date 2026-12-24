package hlslgen

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"

import d "../../diag"
import ir "../../ir"

Shader_Model :: enum u8 {
    V5_0,
    V5_1,
    V6_0,
    V6_1,
    V6_2,
    V6_3,
    V6_4,
    V6_5,
    V6_6,
    V6_7,
    V6_8,
    V6_9,
}

Compiler :: enum u8 {
    Fxc,
    Dxc_2018,
    Dxc_2021,
}

// Options controls HLSL generation.
Options :: struct {
    // When non-empty, only the named entry point is compiled. Otherwise all
    // entry points of the module are compiled.
    entry_point:                  string,
    shader_model:                 Shader_Model,
    compiler:                     Compiler,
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
    internal_register:            Maybe(u32),
    // Optional explicit placement keyed by the WGSL (group, binding). Entries
    // override automatic allocation and reserve their register; unlisted
    // resources continue to be allocated deterministically. In flat D3D11 mode
    // targets must use space 0; enable binding_spaces for arbitrary spaces.
    binding_map:                  map[ir.Resource_Binding]Binding_Target,
    // Explicit Naga-style placement for the three planes and parameters
    // cbuffer of each texture_external binding. Unlisted external textures
    // allocate three SRVs and one CBV automatically.
    external_texture_binding_map: map[ir.Resource_Binding]External_Texture_Target,
    // Naga-style safety switches. force_loop_bounding injects a countdown
    // guard into every WGSL loop to defeat compiler infinite-loop reasoning;
    // restrict_indexing clamps dynamic vector/matrix/array indices to the
    // static bound (matching Naga's index checks).
    force_loop_bounding:          bool,
    restrict_indexing:            bool,
}

// Explicit HLSL register placement for one WGSL resource binding, mirroring
// Naga's BindTarget (space + register).
Binding_Target :: struct {
    space:             u32,
    register:          u32,
    // Per-binding hint (Naga BindTarget::restrict_indexing): clamp dynamic
    // indexing into this uniform buffer when Options.restrict_indexing is set.
    restrict_indexing: bool,
}

// Binding targets for one lowered external texture: three Texture2D planes and
// the parameters cbuffer, mirroring Naga's ExternalTextureBindTarget.
External_Texture_Target :: struct {
    planes: [3]Binding_Target,
    params: Binding_Target,
}

External_Texture_Info :: struct {
    global:  ir.Global_Handle,
    group:   u32,
    binding: u32,
    planes:  [3]Binding_Target,
    params:  Binding_Target,
}

Binding_Assign :: struct {
    global:   ir.Global_Handle,
    group:    u32,
    binding:  u32,
    class:    u8,
    space:    u32,
    register: u32,
}

Query_Helper_Key :: struct {
    image_ty:  ir.Type_Handle,
    kind:      ir.Image_Query_Kind,
    result_ty: ir.Type_Handle,
}

Query_Helper :: struct {
    key:  Query_Helper_Key,
    name: string,
}

// One HLSL shader variant (one entry point and one stage) together with the
// binding sidecar consumed by the Direct3D 11 backend.
Output :: struct {
    entry_point: string,
    stage:       ir.Shader_Stage,
    source:      string,
    bindings:    string,
}

// Result owns the generated GLSL sources, binding sidecars and diagnostics.
Result :: struct {
    outputs:     [dynamic]Output,
    diagnostics: [dynamic]d.Diagnostic,
    allocator:   mem.Allocator,
}

result_destroy :: proc(result: ^Result) {
    for output in result.outputs {
        delete(output.entry_point, result.allocator)
        delete(output.source, result.allocator)
        delete(output.bindings, result.allocator)
    }
    delete(result.outputs)
    for dg in result.diagnostics {
        delete(dg.message, result.allocator)
    }
    delete(result.diagnostics)
    result^ = {}
}

result_ok :: proc(result: ^Result) -> bool {
    for dg in result.diagnostics {
        if dg.severity == .Error {
            return false
        }
    }
    return true
}

HLSL_SIDECAR_HEADER :: "# oda hlsl bindings v1"

Temp_Output :: struct {
    entry_point: string,
    stage:       ir.Shader_Stage,
    source:      string,
    bindings:    string,
}

// Emitter state for one shader variant. Most scratch memory is allocated with
// the temporary allocator by `compile`.
Emitter :: struct {
    m:           ^ir.Module,
    result:      ^Result,
    options:     Options,
    ep:          ^ir.Entry_Point,
    entry_fn_id: ir.Function_Handle,
    entry_fn:    ^ir.Function,
    sb:          ^strings.Builder,
    failed:      bool,

    // Reachability and scan results.
    reachable:       []bool,
    is_entry_fn:     []bool,
    reachable_order: [dynamic]ir.Function_Handle,
    callees:         map[ir.Function_Handle][dynamic]ir.Function_Handle,
    used_globals:    map[ir.Global_Handle]bool,
    used_constants:  map[ir.Const_Handle]bool,
    used_overrides:  map[ir.Override_Handle]bool,
    required_types:  [dynamic]ir.Type_Handle,
    marked_types:    map[ir.Type_Handle]bool,

    // Names.
    module_names:   map[string]bool,
    global_names:   map[ir.Global_Handle]string,
    function_names: map[ir.Function_Handle]string,
    constant_names: map[ir.Const_Handle]string,
    override_names: map[ir.Override_Handle]string,
    struct_names:   map[ir.Type_Handle]string,
    struct_fields:  map[ir.Type_Handle][]string,
    local_names:    map[ir.Local_Handle]string,

    // Current function emission context.
    cur_fn:                  ^ir.Function,
    cur_fn_id:               ir.Function_Handle,
    cur_is_entry:            bool,
    cur_arg_names:           []string,
    cur_has_return:          bool,
    cur_ret_ty:              ir.Type_Handle,
    call_results:            map[ir.Expr_Handle]string,
    // Storage pointer parameters are lowered to (buffer, uint offset) pairs.
    // Current function variant names/classes are indexed by original arg.
    cur_storage_buf_names:   []string,
    cur_storage_off_names:   []string,
    cur_storage_arg_classes: []u8,
    // Flat workgroup memory: workgroup pointer parameters become uint byte
    // offsets into the groupshared `oda_wg_mem` array.
    cur_workgroup_off_names: []string,
    workgroup_flat:          bool,
    workgroup_offsets:       map[ir.Global_Handle]u32,
    workgroup_total_size:    u32,
    storage_param_calls:     [dynamic]Storage_Param_Call,
    storage_param_masks:     map[u64]u8,
    block_required:          map[ir.Type_Handle]bool,
    external_textures:       [dynamic]External_Texture_Info,
    external_by_global:      map[ir.Global_Handle]int,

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
    need_bitcast_f64_i64: bool,
    need_bitcast_f64_u64: bool,
    need_bitcast_i64_f64: bool,
    need_bitcast_u64_f64: bool,
    frexp_types:          [dynamic]ir.Type_Handle,
    modf_types:           [dynamic]ir.Type_Handle,
    frexp_seen:           map[ir.Type_Handle]bool,
    modf_seen:            map[ir.Type_Handle]bool,

    // Combined samplers.
    sampler_pairs:           [dynamic]Sampler_Pair,
    sampler_pair_seen:       map[Sampler_Pair_Key]bool,
    sampler_pair_names:      map[Sampler_Pair_Key]string,
    sampler_uniforms:        [dynamic]Sampler_Uniform,
    texture_standalone:      map[ir.Global_Handle]bool,
    texture_load_standalone: map[ir.Global_Handle]bool,
    texture_sampler:         map[ir.Global_Handle]map[ir.Global_Handle]bool,
    texture_sampler_name:    map[ir.Global_Handle]string,
    image_param_source:      map[Param_Key]Sampler_Source,
    image_param_load:        map[Param_Key]bool,

    // Uniform buffers.
    ubos:          [dynamic]Ubo_Info,
    ubo_by_global: map[ir.Global_Handle]int,

    // Entry point IO state.
    io_has_position_out:         bool,
    io_has_point_size_out:       bool,
    io_builtin_seen:             [ir.Builtin]bool,
    // HLSL field expression for SV_GroupIndex used to guard workgroup zero-init.
    workgroup_index_field:       string,
    // Linear indexing builtins are synthesized from their constituent builtins.
    need_linear_workgroup_index: bool,
    need_linear_global_index:    bool,

    // WebGL2 HLSL extension directives required by this variant.
    need_sample_variables:            bool,
    need_sample_interpolation:        bool,
    need_noperspective_interpolation: bool,
    need_multiview:                   bool,

    // Temporary names inside generated code.
    temp_counter: int,
    loop_counter: int,
    pad_counter:  int,

    // Statement-level hoisting for expressions that must emit statements
    // (for example workgroupUniformLoad barriers). `cur_indent` tracks the
    // indentation of the statement being emitted.
    hoist:      ^strings.Builder,
    cur_indent: int,

    // Binding allocation and entry point metadata.
    bindings:            [dynamic]Binding_Assign,
    binding_by_global:   map[ir.Global_Handle]int,
    next_cbv:            u32,
    next_srv:            u32,
    next_sampler:        u32,
    next_uav:            u32,
    uses_vertex_id:      bool,
    uses_instance_id:    bool,
    has_offset_contract: bool,

    // Resolved internal constants block placement and immediate metadata.
    internal_space:    u32,
    internal_register: u32,
    immediate_global:  ir.Global_Handle,
    has_immediate:     bool,
    immediate_size:    u32,

    query_helpers:       [dynamic]Query_Helper,
    query_helper_by_key: map[Query_Helper_Key]int,
}

Sampler_Pair :: struct {
    texture: ir.Global_Handle,
    sampler: ir.Global_Handle,
}

Sampler_Pair_Key :: struct {
    texture: ir.Global_Handle,
    sampler: ir.Global_Handle,
}

Sampler_Uniform :: struct {
    texture_group:   u32,
    texture_binding: u32,
    has_sampler:     bool,
    sampler_group:   u32,
    sampler_binding: u32,
    name:            string,
    glsl_type:       string,
}

Param_Key :: struct {
    fn:  ir.Function_Handle,
    arg: u32,
}

Storage_Param_Call :: struct {
    caller:     ir.Function_Handle,
    callee:     ir.Function_Handle,
    callee_arg: u32,
    arg:        ir.Expr_Handle,
    span:       d.Span,
}

storage_param_key :: proc(fh: ir.Function_Handle, arg: u32) -> u64 {
    return (u64(u32(fh)) << 32) | u64(arg)
}

Sampler_Source_Kind :: enum u8 {
    None,
    Global,
    Param,
}

Sampler_Source :: struct {
    kind:   Sampler_Source_Kind,
    global: ir.Global_Handle,
    param:  u32,
}

Ubo_Info :: struct {
    global:          ir.Global_Handle,
    block_name:      string,
    instance_name:   string,
    has_instance:    bool,
    is_struct:       bool,
    is_tight_matrix: bool,
    uses_block_repr: bool,
}

emit_unsupported :: proc(e: ^Emitter, span: d.Span, format: string, args: ..any) {
    if e.failed {
        return
    }
    e.failed = true
    message := fmt.aprintf(format, ..args, allocator = e.result.allocator)
    append(&e.result.diagnostics, d.Diagnostic {
        severity = .Error,
        code     = "hlsl-unsupported",
        span     = span,
        message  = message,
    })
}

emit_error :: proc(e: ^Emitter, span: d.Span, format: string, args: ..any) {
    if e.failed {
        return
    }
    e.failed = true
    message := fmt.aprintf(format, ..args, allocator = e.result.allocator)
    append(&e.result.diagnostics, d.Diagnostic {
        severity = .Error,
        code     = "hlsl-error",
        span     = span,
        message  = message,
    })
}

compile :: proc(m: ^ir.Module, options := Options{}) -> Result {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    result: Result
    result.allocator = context.allocator
    result.outputs.allocator = context.allocator
    result.diagnostics.allocator = context.allocator

    if m == nil {
        message := fmt.aprintf("%s", "module is null", allocator = result.allocator)
        append(&result.diagnostics, d.Diagnostic {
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
            append(&result.diagnostics, d.Diagnostic {
                severity = .Error,
                code     = "hlsl-error",
                message  = message,
            })
            return result
        }
    } else {
        if len(m.entry_points) == 0 {
            message := fmt.aprintf(
                "module has no entry points to compile to HLSL",
                allocator = context.allocator,
            )
            append(&result.diagnostics, d.Diagnostic {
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

    temp_outputs: [dynamic]Temp_Output
    temp_outputs.allocator = context.temp_allocator

    for entry_index in entry_indices {
        ep := &m.entry_points[entry_index]
        source_sb := strings.builder_make(context.temp_allocator)
        output, ok := compile_entry_point(m, &result, ep, &source_sb, options)
        if !ok {
            return result
        }
        append(&temp_outputs, output)
    }

    for output in temp_outputs {
        append(&result.outputs, Output {
            entry_point = strings.clone(output.entry_point, result.allocator),
            stage       = output.stage,
            source      = strings.clone(output.source, result.allocator),
            bindings    = strings.clone(output.bindings, result.allocator),
        })
    }
    return result
}

compile_entry_point :: proc(
    m: ^ir.Module,
    result: ^Result,
    ep: ^ir.Entry_Point,
    sb: ^strings.Builder,
    options := Options{},
) -> (
    output: Temp_Output,
    ok: bool,
) {
    e: Emitter
    init_emitter(&e, m, result, ep, sb, options)

    if !scan_and_validate(&e) {
        return {}, false
    }
    emit_shader(&e)
    if e.failed {
        return {}, false
    }

    output = Temp_Output {
        entry_point = ep.name,
        stage       = ep.stage,
        source      = strings.to_string(sb^),
        bindings    = build_binding_sidecar(&e),
    }
    return output, true
}

init_emitter :: proc(
    e: ^Emitter,
    m: ^ir.Module,
    result: ^Result,
    ep: ^ir.Entry_Point,
    sb: ^strings.Builder,
    options := Options{},
) {
    ta := context.temp_allocator
    e.m = m
    e.result = result
    e.options = options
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

    e.reachable_order.allocator = ta
    e.callees = make(map[ir.Function_Handle][dynamic]ir.Function_Handle, ta)
    e.used_globals = make(map[ir.Global_Handle]bool, ta)
    e.used_constants = make(map[ir.Const_Handle]bool, ta)
    e.used_overrides = make(map[ir.Override_Handle]bool, ta)
    e.required_types.allocator = ta
    e.marked_types = make(map[ir.Type_Handle]bool, ta)

    e.module_names = make(map[string]bool, ta)
    e.global_names = make(map[ir.Global_Handle]string, ta)
    e.function_names = make(map[ir.Function_Handle]string, ta)
    e.constant_names = make(map[ir.Const_Handle]string, ta)
    e.override_names = make(map[ir.Override_Handle]string, ta)
    e.struct_names = make(map[ir.Type_Handle]string, ta)
    e.struct_fields = make(map[ir.Type_Handle][]string, ta)
    e.local_names = make(map[ir.Local_Handle]string, ta)
    e.call_results = make(map[ir.Expr_Handle]string, ta)

    e.frexp_types.allocator = ta
    e.modf_types.allocator = ta
    e.frexp_seen = make(map[ir.Type_Handle]bool, ta)
    e.modf_seen = make(map[ir.Type_Handle]bool, ta)

    e.sampler_pairs.allocator = ta
    e.sampler_pair_seen = make(map[Sampler_Pair_Key]bool, ta)
    e.sampler_pair_names = make(map[Sampler_Pair_Key]string, ta)
    e.sampler_uniforms.allocator = ta
    e.texture_standalone = make(map[ir.Global_Handle]bool, ta)
    e.texture_load_standalone = make(map[ir.Global_Handle]bool, ta)
    e.texture_sampler = make(map[ir.Global_Handle]map[ir.Global_Handle]bool, ta)
    e.texture_sampler_name = make(map[ir.Global_Handle]string, ta)
    e.image_param_source = make(map[Param_Key]Sampler_Source, ta)
    e.image_param_load = make(map[Param_Key]bool, ta)

    e.ubos.allocator = ta
    e.ubo_by_global = make(map[ir.Global_Handle]int, ta)
    e.bindings.allocator = ta
    e.binding_by_global = make(map[ir.Global_Handle]int, ta)
    e.next_uav = e.options.uav_slot_count
    e.query_helpers.allocator = ta
    e.query_helper_by_key = make(map[Query_Helper_Key]int, ta)
    e.storage_param_calls.allocator = ta
    e.storage_param_masks = make(map[u64]u8, ta)
    e.workgroup_offsets = make(map[ir.Global_Handle]u32, ta)
    e.block_required = make(map[ir.Type_Handle]bool, ta)
    e.external_textures.allocator = ta
    e.external_by_global = make(map[ir.Global_Handle]int, ta)
}
