package glslgen

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"

import d "../../diag"
import ir "../../ir"

// Options controls GLSL ES 3.00 generation.
Options :: struct {
    // When non-empty, only the named entry point is compiled. Otherwise all
    // render entry points of the module are compiled. Compute entry points are
    // rejected explicitly.
    entry_point: string,
}

// One GLSL ES shader variant (one entry point and one stage) together with the
// binding sidecar consumed by the GLES/WebGL2 backend.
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

GLSL_ES_SIDECAR_HEADER :: "# oda glsl bindings v1"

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
    cur_fn:         ^ir.Function,
    cur_fn_id:      ir.Function_Handle,
    cur_is_entry:   bool,
    cur_arg_names:  []string,
    cur_has_return: bool,
    cur_ret_ty:     ir.Type_Handle,
    call_results:   map[ir.Expr_Handle]string,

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
    io_has_position_out:   bool,
    io_has_point_size_out: bool,
    io_builtin_seen:       [ir.Builtin]bool,

    // WebGL2 GLSL ES extension directives required by this variant.
    need_sample_variables:            bool,
    need_sample_interpolation:        bool,
    need_noperspective_interpolation: bool,
    need_multiview:                   bool,

    // Temporary names inside generated code.
    temp_counter: int,
    loop_counter: int,
    pad_counter:  int,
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
}

emit_unsupported :: proc(e: ^Emitter, span: d.Span, format: string, args: ..any) {
    if e.failed {
        return
    }
    e.failed = true
    message := fmt.aprintf(format, ..args, allocator = e.result.allocator)
    append(&e.result.diagnostics, d.Diagnostic {
        severity = .Error,
        code     = "glsl-es-unsupported",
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
        code     = "glsl-es-error",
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
            code     = "glsl-es-error",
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
                code     = "glsl-es-error",
                message  = message,
            })
            return result
        }
    } else {
        if len(m.entry_points) == 0 {
            message := fmt.aprintf(
                "module has no entry points to compile to GLSL ES",
                allocator = context.allocator,
            )
            append(&result.diagnostics, d.Diagnostic {
                severity = .Error,
                code     = "glsl-es-error",
                message  = message,
            })
            return result
        }
        for ep, i in m.entry_points {
            if ep.stage == .Compute {
                message := fmt.aprintf(
                    "GLSL ES 3.00 (WebGL2) does not support compute shaders (entry point '%s')",
                    ep.name,
                    allocator = context.allocator,
                )
                append(&result.diagnostics, d.Diagnostic {
                    severity = .Error,
                    code     = "glsl-es-unsupported",
                    span     = ep.span,
                    message  = message,
                })
                return result
            }
            append(&entry_indices, i)
        }
    }

    temp_outputs: [dynamic]Temp_Output
    temp_outputs.allocator = context.temp_allocator

    for entry_index in entry_indices {
        ep := &m.entry_points[entry_index]
        if ep.stage == .Compute {
            message := fmt.aprintf(
                "GLSL ES 3.00 (WebGL2) does not support compute shaders (entry point '%s')",
                ep.name,
                allocator = result.allocator,
            )
            append(&result.diagnostics, d.Diagnostic {
                severity = .Error,
                code     = "glsl-es-unsupported",
                span     = ep.span,
                message  = message,
            })
            return result
        }

        source_sb := strings.builder_make(context.temp_allocator)
        output, ok := compile_entry_point(m, &result, ep, &source_sb)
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
) -> (
    output: Temp_Output,
    ok: bool,
) {
    e: Emitter
    init_emitter(&e, m, result, ep, sb)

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
) {
    ta := context.temp_allocator
    e.m = m
    e.result = result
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
}
