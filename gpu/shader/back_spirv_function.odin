package shader
import "core:fmt"
import "core:strings"

/*
SPIR-V function, statement and expression emission.

This file owns the function-level half of the SPIR-V back end: module
assembly (function id pre-assignment, constants, globals and entry point
ordering), function and entry point emission (parameters, locals, interface
variables, decorations and execution modes), statement lowering (structured
control flow, calls with buffer-view and pointer specialization, atomics,
barriers), expression lowering (constants, pointers, loads, matrix handling,
conversions) and the helpers that move values between the plain and the
uniform/storage-buffer layouts.

Values are SSA ids handed out by `spirv_new_id`. Instruction lists are built
in the `Spirv_Func_Ctx` body and local-declaration buffers and spliced into the
function section by `spirv_finish_function`. Every allocation uses the module
allocator, which owns the scratch buffers until the module is destroyed.
*/

/*
Sentinel `Ir_Type_Handle` meaning "no result type".

The value is used for the entry point function type, which takes no parameters
and returns void.
*/
NO_TYPE :: Ir_Type_Handle(0xFFFF_FFFF)

/*
Classification of an IR type for SPIR-V code generation.
*/
Spirv_Type_Shape_Kind :: enum u8 {
    // One component.
    Scalar,
    // Up to four components of one scalar kind.
    Vector,
    // Column-major matrix with columns and rows.
    Matrix,
    // Structs, arrays, buffers and opaque types.
    Other,
}

/*
Flattened description of a scalar, vector or matrix IR type.
*/
Spirv_Type_Shape :: struct {
    // Which shape this describes.
    kind:    Spirv_Type_Shape_Kind,
    // Component kind used to pick the SPIR-V type.
    scalar:  Ir_Scalar_Kind,
    // Lane count, valid for .Vector.
    size:    u8,
    // Column count, valid for .Matrix.
    columns: u8,
    // Row count and lanes per column, valid for .Matrix.
    rows:    u8,
}

/*
Describe a scalar, vector or matrix type handle.

Inputs:

- `b`: Module.
- `ty`: IR type handle.

Returns:

- `shape`: Flattened description of the type.
- `ok`: `true` when the handle names a scalar, vector or matrix.
*/
spirv_get_type_shape :: proc(
    b: ^Spirv_Module,
    ty: Ir_Type_Handle,
) -> (
    shape: Spirv_Type_Shape,
    ok: bool,
) {
    // Aggregates and opaque types report ok = false with the zero shape.
    if int(ty) >= len(b.m.types) {
        return {}, false
    }
    // Scalars, vectors and matrices flatten to a shape; others report failure.
    #partial switch inner in ir_type_get(b.m, ty).inner {
    case Ir_Scalar_Type:
        return Spirv_Type_Shape{kind = .Scalar, scalar = inner.kind}, true
    case Ir_Vector_Type:
        return Spirv_Type_Shape{kind = .Vector, scalar = inner.scalar, size = inner.size}, true
    case Ir_Matrix_Type:
        return Spirv_Type_Shape {
                kind    = .Matrix,
                scalar  = inner.scalar,
                columns = inner.columns,
                rows    = inner.rows,
            }, true
    }
    return {}, false
}

/*
Loop or switch labels used to resolve break and continue statements.
*/
Spirv_Control_Target :: struct {
    // Merge block that a break branches to.
    break_label:    u32,
    // Continue block, or 0 for switch targets.
    continue_label: u32,
}

/*
One entry point output variable synthesized from the return type.
*/
Spirv_Output_Leaf :: struct {
    // IR type of the leaf value.
    ty:      Ir_Type_Handle,
    // Location or built-in binding of the leaf.
    binding: Ir_Io_Binding,
    // SPIR-V id of the module-scope output variable.
    var_id:  u32,
    // Debug name used by OpName.
    name:    string,
}

/*
How a pointer expression relates to a buffer binding.
*/
Spirv_Buffer_Ptr_Kind :: enum u8 {
    // Not a buffer pointer.
    None,
    // Pointer to buffer<N>/buffer.
    Root,
    // Typed pointer into a buffer.
    View,
}

/*
Metadata about the pointer emitted for one expression handle, including the buffer root/view
information used to lower buffer_view pointers as byte offsets into a canonical root buffer
pointer.
*/
Spirv_Ptr_Info :: struct {
    // Real pointer id (container for deferred matrices).
    ptr_id:          u32,
    // Actual pointee SPIR-V type id.
    base_spirv_id:   u32,
    // SPIR-V storage class of the pointer.
    class:           u32,
    // Pointer is an OpVariable or OpFunctionParameter.
    memory_object:   bool,
    // Uniform matrix kept as one member per column.
    deferred_matrix: bool,
    // IR type of the deferred matrix.
    mat_ty:          Ir_Type_Handle,
    // Index of the first column member.
    mat_first_col:   u32,
    // Column count of the deferred matrix.
    mat_columns:     u8,
    // Row count of the deferred matrix.
    mat_rows:        u8,
    // Component kind of the deferred matrix.
    mat_scalar:      Ir_Scalar_Kind,

    // Buffer pointer/view metadata. Buffer views are lowered as byte offsets
    // into a canonical root buffer pointer so arbitrary view types can be
    // loaded/stored without illegal SPIR-V pointer casts.
    // Root buffer or typed view.
    buffer_kind:            Spirv_Buffer_Ptr_Kind,
    // Pointer to the canonical root word array.
    buffer_root_ptr:        u32,
    // Storage class of the root pointer.
    buffer_root_class:      u32,
    // Root pointee is a struct/block wrapper.
    buffer_root_is_struct:  bool,
    // IR type of the root buffer value.
    buffer_root_ty:         Ir_Type_Handle,
    // Root element count in 32-bit words.
    buffer_root_len:        u32,
    // View offset inside the root buffer.
    buffer_offset:          u32,
    // Offset inside the view's own base.
    buffer_local_offset:    u32,
    // Element count of the view.
    buffer_view_size:       u32,
    // The view has a runtime size.
    buffer_has_size:        bool,
    // IR type the view points at.
    buffer_pointee_ty:      Ir_Type_Handle,
    // View resolves to a module-scope global.
    buffer_has_root_global: bool,
    // The resolved root global.
    buffer_root_global:     Ir_Global_Handle,
}

/*
A synthetic SPIR-V function parameter emitted for a function variant.
*/
Spirv_Active_Param :: struct {
    // SPIR-V type id of the parameter.
    ty_id: u32,
    // SSA id of the parameter.
    id:    u32,
}

/*
Per-function emission context: the module and function being compiled, the instruction buffers,
the memoization tables and the variant specialization state.
*/
Spirv_Func_Ctx :: struct {
    // Module under construction.
    b:                            ^Spirv_Module,
    // IR function being compiled.
    fn:                           ^Ir_Function,
    // Handle of that function.
    fn_handle:                    Ir_Function_Handle,
    // SPIR-V id of the function.
    fn_id:                        u32,
    // Compiling an entry point wrapper.
    is_entry:                     bool,
    // Entry point record if is_entry.
    ep:                           Ir_Entry_Point,
    // Emitted function body words.
    body:                         [dynamic]u32,
    // OpVariable declarations.
    local_decls:                  [dynamic]u32,
    // SSA id per expression.
    expr_cache:                   map[Ir_Expr_Handle]u32,
    // Pointer metadata.
    ptr_infos:                    map[Ir_Expr_Handle]Spirv_Ptr_Info,
    // SSA ids bound to each argument.
    arg_values:                   []u32,
    // OpVariable ids per module local.
    local_ptrs:                   []u32,
    // Entry point interface ids.
    interface_ids:                [dynamic]u32,
    // Synthesized outputs.
    output_leaves:                [dynamic]Spirv_Output_Leaf,
    // Label of the block being emitted.
    cur_label:                    u32,
    // Current block already terminated.
    terminated:                   bool,
    // Label emitted at the function start.
    first_label:                  u32,
    // Enclosing break and continue targets.
    targets:                      [dynamic]Spirv_Control_Target,
    // Cached local_invocation_index load.
    local_invocation_index_value: u32,
    // Loaded built-in inputs.
    cached_builtins:              map[u32]u32,
    // Ray query tracker state, keyed by local handle.
    ray_query_trackers:           map[Ir_Local_Handle]Spirv_Ray_Query_Tracker,

    // Variant specialization context for regular functions: compile as a
    // specialized variant.
    uses_variant:  bool,
    // Specialization keys per argument.
    variant_args:  []Spirv_Arg_Variant_Info,
    // View parameters, four u32 per argument.
    view_arg_ids:  [][4]u32,
    // Synthetic parameters in order.
    active_params: [dynamic]Spirv_Active_Param,
}

/*
Append an instruction with no result id to the function body.

Inputs:

- `ctx`: Function context.
- `opcode`: SPIR-V opcode.
- `operands`: Operand words in order.

Note:

- The first word packs the word count and the opcode, matching the SPIR-V binary layout.
*/
spirv_fctx_emit :: proc(ctx: ^Spirv_Func_Ctx, opcode: u32, operands: ..u32) {
    // Each operand adds one word to the opcode word.
    append(&ctx.body, (u32(len(operands) + 1) << 16) | opcode)
    // Append the operand words in order.
    for w in operands {
        append(&ctx.body, w)
    }
}

/*
Append an instruction whose first operand is a result id and that has no result type, such as
OpLabel or OpString.

Inputs:

- `ctx`: Function context.
- `opcode`: SPIR-V opcode.
- `id`: Result id.
- `operands`: Remaining operand words in order.
*/
spirv_fctx_emit_id :: proc(ctx: ^Spirv_Func_Ctx, opcode: u32, id: u32, operands: ..u32) {
    // The result id takes one word beyond the opcode and operands.
    append(&ctx.body, (u32(len(operands) + 2) << 16) | opcode)
    append(&ctx.body, id)
    // Append the remaining operand words in order.
    for w in operands {
        append(&ctx.body, w)
    }
}

/*
Append an instruction with a result type and a result id.

Inputs:

- `ctx`: Function context.
- `opcode`: SPIR-V opcode.
- `ty`: Result type id.
- `id`: Result id.
- `operands`: Remaining operand words in order.
*/
spirv_fctx_emit_typed :: proc(
    ctx: ^Spirv_Func_Ctx,
    opcode: u32,
    ty: u32,
    id: u32,
    operands: ..u32,
) {
    // Type and result id add two words to the opcode and operands.
    append(&ctx.body, (u32(len(operands) + 3) << 16) | opcode)
    // Write the result type and result id before the operands.
    append(&ctx.body, ty)
    append(&ctx.body, id)
    for w in operands {
        append(&ctx.body, w)
    }
}

/*
Allocate the next SSA id of the module.
*/
spirv_fctx_new_id :: proc(ctx: ^Spirv_Func_Ctx) -> u32 {
    // Delegate to the module-wide id allocator so variants and regular
    // functions draw from the same id stream.
    return spirv_new_id(ctx.b)
}

/*
Copy the expression cache so a branch can be compiled from the values computed before it.

Inputs:

- `ctx`: Function context.

Returns:

- A new map allocated from the module allocator.
*/
spirv_clone_expr_cache :: proc(ctx: ^Spirv_Func_Ctx) -> map[Ir_Expr_Handle]u32 {
    // Allocate a new map from the module allocator and copy the current cache.
    dst := make(map[Ir_Expr_Handle]u32, ctx.b.allocator)
    // Copy every cached expression id into the snapshot.
    for key, value in ctx.expr_cache {
        dst[key] = value
    }
    return dst
}

/*
Replace the expression cache with a previously cloned snapshot.

Inputs:

- `ctx`: Function context.
- `src`: Snapshot taken by spirv_clone_expr_cache.
*/
spirv_restore_expr_cache :: proc(ctx: ^Spirv_Func_Ctx, src: map[Ir_Expr_Handle]u32) {
    // Replace the current cache contents with the snapshot.
    clear(&ctx.expr_cache)
    // Repopulate the cache from the snapshot entries.
    for key, value in src {
        ctx.expr_cache[key] = value
    }
}

/*
Emit OpLabel for a new block and make it current.

Inputs:

- `ctx`: Function context.
- `label`: The block label id.

Note:

- Clears the terminated flag so subsequent instructions are emitted into the new block.
*/
spirv_begin_block :: proc(ctx: ^Spirv_Func_Ctx, label: u32) {
    // Emit the label and reset the terminator state for the new block.
    spirv_fctx_emit_id(ctx, Op_Label, label)
    // Make the new block current and mark it open.
    ctx.cur_label = label
    ctx.terminated = false
}

/*
Emit an unconditional branch and mark the current block as terminated.

Inputs:

- `ctx`: Function context.
- `target`: Label block id to branch to.
*/
spirv_emit_branch :: proc(ctx: ^Spirv_Func_Ctx, target: u32) {
    // Emit the branch and record that the current block ended.
    spirv_fctx_emit(ctx, Op_Branch, target)
    // The next statement has to open a new block.
    ctx.terminated = true
}

/*
Declare a function-scope temporary variable.

Inputs:

- `ctx`: Function context.
- `ty`: IR type of the stored value.
- `name`: Debug name for OpName.

Returns:

- The id of the OpVariable.

Note:

- The declaration is queued in ctx.local_decls, which spirv_finish_function emits before the body.
*/
spirv_temp_var :: proc(ctx: ^Spirv_Func_Ctx, ty: Ir_Type_Handle, name := "__tmp") -> u32 {
    // Emit the declaration immediately; spirv_finish_function splices the local
    // declarations ahead of the body.
    b := ctx.b
    ptr_ty := spirv_pointer_type_for(b, ty, SC_Function)
    var_id := spirv_new_id(b)
    spirv_fctx_emit_name(ctx, var_id, name)
    start := spirv_inst_begin(&ctx.local_decls, Op_Variable)
    spirv_inst_word(&ctx.local_decls, ptr_ty)
    spirv_inst_word(&ctx.local_decls, var_id)
    spirv_inst_word(&ctx.local_decls, SC_Function)
    spirv_inst_end(&ctx.local_decls, start)
    return var_id
}

/*
Emit an OpName debug decoration for an id.

Inputs:

- `ctx`: Function context.
- `id`: The decorated id.
- `name`: Debug name.
*/
spirv_fctx_emit_name :: proc(ctx: ^Spirv_Func_Ctx, id: u32, name: string) {
    // Forward the name to the module debug section; empty names are skipped
    // by spirv_emit_name.
    spirv_emit_name(ctx.b, id, name)
}

/*
Compile a whole IR module into SPIR-V.

Inputs:

- `b`: Module builder; results and diagnostics are recorded on b.

Note:

- Function ids are pre-assigned so calls can reference functions that are emitted later,
  constants and globals are materialized before any function is compiled, and each entry point
  drains the function variants it discovered.
*/
spirv_compile_module :: proc(b: ^Spirv_Module) {
    m := b.m

    // Pre-assign SPIR-V ids for all functions so calls can reference functions
    // compiled later.
    for i in 0 ..< len(m.functions) {
        b.function_ids[i] = spirv_new_id(b)
    }

    for i in 0 ..< len(m.overrides) {
        _ = spirv_override_value_id(b, Ir_Override_Handle(i))
        if b.failed {
            return
        }
    }
    for i in 0 ..< len(m.constants) {
        _ = spirv_module_constant_id(b, Ir_Const_Handle(i))
        if b.failed {
            return
        }
    }
    for i in 0 ..< len(m.globals) {
        _ = spirv_global_variable_id(b, Ir_Global_Handle(i))
        if b.failed {
            return
        }
    }
    if .Ray_Tracing_Invocation_Reorder in m.required_features {
        _ = spirv_get_hit_object_attribute_var(b)
    }

    // Entry point functions are compiled through their entry point record so
    // IO variables and execution modes can be synthesized; other functions are
    // emitted on demand as specialized variants.

    for ep in m.entry_points {
        spirv_compile_entry_point_function(b, ep)
        if b.failed {
            return
        }
        spirv_drain_function_variants(b)
        if b.failed {
            return
        }
    }
}

/*
Emit the function-scope OpVariable declarations for the function's locals.

Inputs:

- `ctx`: Function context.

Note:

- Locals are zero-initialised unless they are opaque ray query or hit object values. Ray query
  locals also get their tracking state variables, and hit object locals request the shader
  invocation reorder capability.
*/
spirv_prepare_locals :: proc(ctx: ^Spirv_Func_Ctx) {
    // Every local becomes a zero-initialised function variable except the
    // opaque ray query and hit object types.
    b := ctx.b
    for local in ctx.fn.locals {
        info := b.m.locals[int(local)]
        ptr_ty := spirv_pointer_type_for(b, info.ty, SC_Function)
        var_id := spirv_new_id(b)
        ctx.local_ptrs[local] = var_id
        start := spirv_inst_begin(&ctx.local_decls, Op_Variable)
        spirv_inst_word(&ctx.local_decls, ptr_ty)
        spirv_inst_word(&ctx.local_decls, var_id)
        spirv_inst_word(&ctx.local_decls, SC_Function)
        inner := ir_type_get(b.m, info.ty).inner
        _, is_ray_query := inner.(Ir_Ray_Query_Type)
        _, is_hit_object := inner.(Ir_Hit_Object_Type)
        if !is_ray_query && !is_hit_object {
            zero := spirv_constant_null(b, info.ty)
            spirv_inst_word(&ctx.local_decls, zero)
        }
        spirv_inst_end(&ctx.local_decls, start)
        spirv_emit_name(b, var_id, info.name)
        if is_hit_object {
            spirv_use_capability(b, Cap_ShaderInvocationReorderEXT)
            spirv_use_extension(b, "SPV_EXT_shader_invocation_reorder")
        }
        if is_ray_query {
            ctx.ray_query_trackers[local] = spirv_create_ray_query_trackers(b, &ctx.local_decls)
        }
    }
}

/*
Splice the compiled function into the module's function section.

Inputs:

- `ctx`: Compiled function context.
- `ret_ty_id`: Result type id or the void type id.
- `fn_type_id`: OpTypeFunction id of the signature.

Note:

- The header, parameters, first label, local declarations and body must be emitted in this
  order. Entry points take no parameters; variants emit their synthetic parameters from
  active_params.
*/
spirv_finish_function :: proc(ctx: ^Spirv_Func_Ctx, ret_ty_id: u32, fn_type_id: u32) {
    // Header, parameters, entry label, local declarations and body must be
    // emitted in this order inside the function section.
    b := ctx.b
    spirv_emit_typed(&b.functions, Op_Function, ret_ty_id, ctx.fn_id, FuncCtl_MaskNone, fn_type_id)
    if !ctx.is_entry {
        if ctx.uses_variant {
            for param in ctx.active_params {
                spirv_emit_typed(&b.functions, Op_FunctionParameter, param.ty_id, param.id)
            }
        } else {
            for arg, i in ctx.fn.arguments {
                param_id := ctx.arg_values[i]
                arg_ty_id := spirv_function_param_type_id(b, arg.ty)
                spirv_emit_typed(&b.functions, Op_FunctionParameter, arg_ty_id, param_id)
            }
        }
    }
    spirv_emit_id(&b.functions, Op_Label, ctx.first_label)
    for w in ctx.local_decls {
        append(&b.functions, w)
    }
    for w in ctx.body {
        append(&b.functions, w)
    }
    spirv_emit(&b.functions, Op_FunctionEnd)
}

/*
Return the id of the shared helper function that executes OpKill.

Inputs:

- `b`: Module.

Note:

- Discard statements call this helper instead of emitting OpKill inline, which keeps structured
  control flow valid when a discard ends a loop continuing block.
*/
spirv_ensure_kill_helper :: proc(b: ^Spirv_Module) -> u32 {
    // The helper is emitted once per module and reused by every discard.
    if b.kill_helper_id != 0 {
        return b.kill_helper_id
    }
    // Build a void function type and body containing only OpKill.
    fn_type_id := spirv_function_type_id(b, 0, nil, false)
    fn_id := spirv_new_id(b)
    label := spirv_new_id(b)
    spirv_emit_typed(
        &b.functions,
        Op_Function,
        spirv_void_type_id(b),
        fn_id,
        FuncCtl_MaskNone,
        fn_type_id,
    )
    spirv_emit_id(&b.functions, Op_Label, label)
    spirv_emit(&b.functions, Op_Kill)
    spirv_emit(&b.functions, Op_FunctionEnd)
    b.kill_helper_id = fn_id
    return fn_id
}

/*
Report whether a parameter type is a pointer to a buffer<N>/buffer value.

Inputs:

- `b`: Module.
- `ty`: IR type of the parameter.
*/
spirv_function_arg_is_buffer_root :: proc(b: ^Spirv_Module, ty: Ir_Type_Handle) -> bool {
    // Buffer parameters are specialized away, so this decides how a call
    // argument is encoded in the variant key.
    if int(ty) >= len(b.m.types) {
        return false
    }
    ptr_ty, is_ptr := ir_type_get(b.m, ty).inner.(Ir_Pointer_Type)
    if !is_ptr {
        return false
    }
    if int(ptr_ty.base) >= len(b.m.types) {
        return false
    }
    _, is_buf := ir_type_get(b.m, ptr_ty.base).inner.(Ir_Buffer_Type)
    return is_buf
}

/*
Compare two variant argument key lists.

Inputs:

- `a`, `c`: Argument specialization keys.

Returns:

- `true` when both lists have the same length and every entry has the same kind, root global and
  runtime-size flag.
*/
spirv_variant_args_equal :: proc(a, c: []Spirv_Arg_Variant_Info) -> bool {
    // Two calls share a variant when every argument has the same kind, root
    // global and runtime-size flag.
    if len(a) != len(c) {
        return false
    }
    for i in 0 ..< len(a) {
        if a[i].kind != c[i].kind ||
           a[i].root_global != c[i].root_global ||
           a[i].has_size != c[i].has_size {
            return false
        }
    }
    return true
}

/*
Find or create the specialization variant of a function for one call site.

Inputs:

- `b`: Module.
- `fi`: Handle of the called function.
- `args`: Specialization keys for the call's arguments.

Returns:

- Index into b.function_variants, or -1 on error.

Note:

- The first all-normal call reuses the function's pre-assigned id; every other specialization
  allocates a fresh id and is compiled by drain_function_variants.
*/
spirv_request_function_variant :: proc(
    b: ^Spirv_Module,
    fi: Ir_Function_Handle,
    args: []Spirv_Arg_Variant_Info,
) -> int {
    // Reuse an existing variant when the argument keys match, otherwise
    // allocate a specialization id and queue it for compilation.
    if int(fi) >= len(b.m.functions) {
        spirv_report_error(b, {}, "call to out-of-range function")
        return -1
    }
    copied := make([]Spirv_Arg_Variant_Info, len(args), b.allocator)
    copy(copied, args)
    for v, i in b.function_variants {
        if v.fn == fi && spirv_variant_args_equal(v.args, copied) {
            return i
        }
    }
    all_normal := true
    for a in copied {
        if a.kind != .Normal {
            all_normal = false
            break
        }
    }
    spv_id: u32
    if all_normal && !b.default_variant_used[fi] {
        b.default_variant_used[fi] = true
        spv_id = b.function_ids[fi]
    } else {
        spv_id = spirv_new_id(b)
    }
    append(&b.function_variants, Spirv_Function_Variant {
        fn       = fi,
        spv_id   = spv_id,
        args     = copied,
        compiled = false,
    })
    return len(b.function_variants) - 1
}

/*
Return the OpTypeFunction id for a return type and parameter type list.

Inputs:

- `b`: Module.
- `return_ty`: IR return type (ignored when !has_return).
- `arg_ty_ids`: SPIR-V type ids of the parameters.
- `has_return`: Whether the function returns a value.

Returns:

- The cached or newly emitted function type id.

Note:

- The cache key is built from the SPIR-V type ids and lives in the module allocator.
*/
spirv_function_type_id_spirv :: proc(
    b: ^Spirv_Module,
    return_ty: Ir_Type_Handle,
    arg_ty_ids: []u32,
    has_return: bool,
) -> u32 {
    // Resolve the return type and build the signature cache key.
    // The cache key is the result type followed by each parameter type id.
    ret_id := has_return ? spirv_type_id(b, return_ty) : spirv_void_type_id(b)
    sig := strings.builder_make(b.allocator)
    fmt.sbprintf(&sig, "%d", ret_id)
    for ty_id in arg_ty_ids {
        fmt.sbprintf(&sig, "/%d", ty_id)
    }
    key := strings.to_string(sig)
    if cached, ok := b.function_type_sig_cache[key]; ok {
        return cached
    }
    id := spirv_new_id(b)
    start := spirv_inst_begin(&b.globals, Op_TypeFunction)
    spirv_inst_word(&b.globals, id)
    spirv_inst_word(&b.globals, ret_id)
    for ty_id in arg_ty_ids {
        spirv_inst_word(&b.globals, ty_id)
    }
    spirv_inst_end(&b.globals, start)
    b.function_type_sig_cache[key] = id
    return id
}

/*
Compile one specialized variant of a regular function.

Inputs:

- `b`: Module.
- `variant_index`: Index into b.function_variants.

Note:

- Buffer roots are baked into the variant, buffer views become four u32 parameters (offset,
  local offset, size, root length), and pointer parameters request Capability VariablePointers.
*/
spirv_compile_regular_function_variant :: proc(b: ^Spirv_Module, variant_index: int) {
    m := b.m
    variant := b.function_variants[variant_index]
    fi := variant.fn
    fn := &m.functions[int(fi)]
    has_return := fn.result != nil
    ret_ty: Ir_Type_Handle
    if result, has_result := fn.result.?; has_result {
        ret_ty = result.ty
    }
    ret_ty_id := has_return ? spirv_type_id(b, ret_ty) : spirv_void_type_id(b)

    ctx: Spirv_Func_Ctx
    ctx.b = b
    ctx.fn = fn
    ctx.fn_handle = fi
    ctx.fn_id = variant.spv_id
    ctx.uses_variant = true
    ctx.variant_args = variant.args
    ctx.body.allocator = b.allocator
    ctx.local_decls.allocator = b.allocator
    ctx.interface_ids.allocator = b.allocator
    ctx.output_leaves.allocator = b.allocator
    ctx.targets.allocator = b.allocator
    // Set up the emission context for this specialized variant.
    ctx.active_params.allocator = b.allocator
    ctx.expr_cache = make(map[Ir_Expr_Handle]u32, b.allocator)
    ctx.ptr_infos = make(map[Ir_Expr_Handle]Spirv_Ptr_Info, b.allocator)
    ctx.first_label = spirv_new_id(b)
    ctx.cur_label = ctx.first_label
    ctx.arg_values = make([]u32, len(fn.arguments), b.allocator)
    ctx.view_arg_ids = make([][4]u32, len(fn.arguments), b.allocator)
    ctx.local_ptrs = make([]u32, len(m.locals), b.allocator)
    ctx.ray_query_trackers = make(map[Ir_Local_Handle]Spirv_Ray_Query_Tracker, b.allocator)
    ctx.cached_builtins = make(map[u32]u32, b.allocator)

    // Build the active parameter list: normal arguments keep their type and
    // views become four u32 parameters.
    active_ty_ids := make([dynamic]u32, 0, len(fn.arguments) + 4, b.allocator)
    u32_ty_id := spirv_scalar_type_id(b, .U32)
    for arg, i in fn.arguments {
        if i >= len(variant.args) {
            break
        }
        varg := variant.args[i]
        #partial switch varg.kind {
        case .Normal:
            id := spirv_new_id(b)
            ctx.arg_values[i] = id
            ty_id := spirv_function_param_type_id(b, arg.ty)
            append(&active_ty_ids, ty_id)
            append(&ctx.active_params, Spirv_Active_Param{ty_id = ty_id, id = id})
            if int(arg.ty) < len(b.m.types) {
                if _, is_ptr := ir_type_get(b.m, arg.ty).inner.(Ir_Pointer_Type); is_ptr {
                    spirv_use_capability(b, Cap_VariablePointers)
                }
            }
        case .Buffer_Root:
            // Root buffer binding is resolved at specialization time.
            ctx.arg_values[i] = 0
        case .View:
            #unroll for p in 0 ..< 4 {
                id := spirv_new_id(b)
                ctx.view_arg_ids[i][p] = id
                append(&active_ty_ids, u32_ty_id)
                append(&ctx.active_params, Spirv_Active_Param{ty_id = u32_ty_id, id = id})
            }
            ctx.arg_values[i] = 0
        }
    }
    fn_type_id := spirv_function_type_id_spirv(b, ret_ty, active_ty_ids[:], has_return)

    // Prepare locals and compile the function body into this variant.
    spirv_prepare_locals(&ctx)
    spirv_emit_hit_object_local_init(&ctx)
    ctx.terminated = false
    // Add a terminator when the body falls off the end.
    spirv_emit_name(b, ctx.fn_id, fn.name)
    spirv_compile_stmt_list(&ctx, fn.body)
    if !ctx.terminated {
        if has_return {
            spirv_fctx_emit(&ctx, Op_Unreachable)
        } else {
            spirv_fctx_emit(&ctx, Op_Return)
        }
    }
    spirv_finish_function(&ctx, ret_ty_id, fn_type_id)
}

/*
Compile every pending function variant, including variants requested while compiling earlier
ones.

Inputs:

- `b`: Module.
*/
spirv_drain_function_variants :: proc(b: ^Spirv_Module) {
    // Compiling a variant can request further variants, so keep going until
    // none are pending.
    for b.variants_compiled < len(b.function_variants) {
        idx := b.variants_compiled
        b.variants_compiled += 1
        spirv_compile_regular_function_variant(b, idx)
        if b.failed {
            return
        }
    }
}

/*
Compile a regular function body without specialization.

Inputs:

- `b`: Module.
- `fi`: Handle of the function to compile.

Note:

- Used by the task and mesh entry point paths, which compile the stage function as an ordinary
  function before emitting a wrapper entry point.
*/
spirv_compile_regular_function :: proc(b: ^Spirv_Module, fi: Ir_Function_Handle) {
    m := b.m
    fn := &m.functions[int(fi)]
    arg_types := make([]Ir_Type_Handle, len(fn.arguments), b.allocator)
    for arg, i in fn.arguments {
        arg_types[i] = arg.ty
    }
    for arg in fn.arguments {
        if int(arg.ty) < len(b.m.types) {
            if _, is_ptr := ir_type_get(b.m, arg.ty).inner.(Ir_Pointer_Type); is_ptr {
                spirv_use_capability(b, Cap_VariablePointers)
            }
        }
    }
    has_return := fn.result != nil
    ret_ty: Ir_Type_Handle
    if result, has_result := fn.result.?; has_result {
        ret_ty = result.ty
    }
    ret_ty_id := has_return ? spirv_type_id(b, ret_ty) : spirv_void_type_id(b)
    fn_type_id := spirv_function_type_id(b, ret_ty, arg_types, has_return)

    ctx: Spirv_Func_Ctx
    ctx.b = b
    ctx.fn = fn
    ctx.fn_handle = fi
    ctx.fn_id = b.function_ids[fi]
    ctx.body.allocator = b.allocator
    ctx.local_decls.allocator = b.allocator
    ctx.interface_ids.allocator = b.allocator
    ctx.output_leaves.allocator = b.allocator
    ctx.targets.allocator = b.allocator
    ctx.expr_cache = make(map[Ir_Expr_Handle]u32, b.allocator)
    ctx.ptr_infos = make(map[Ir_Expr_Handle]Spirv_Ptr_Info, b.allocator)
    ctx.first_label = spirv_new_id(b)
    ctx.cur_label = ctx.first_label
    ctx.arg_values = make([]u32, len(fn.arguments), b.allocator)
    ctx.local_ptrs = make([]u32, len(m.locals), b.allocator)
    ctx.ray_query_trackers = make(map[Ir_Local_Handle]Spirv_Ray_Query_Tracker, b.allocator)
    ctx.cached_builtins = make(map[u32]u32, b.allocator)
    for _, i in fn.arguments {
        ctx.arg_values[i] = spirv_new_id(b)
    }
    spirv_prepare_locals(&ctx)
    spirv_emit_hit_object_local_init(&ctx)

    // First block label is emitted in spirv_finish_function; branch/target state
    // starts as though the label has just been emitted.
    ctx.terminated = false

    spirv_emit_name(b, ctx.fn_id, fn.name)
    spirv_compile_stmt_list(&ctx, fn.body)

    if !ctx.terminated {
        if has_return {
            spirv_fctx_emit(&ctx, Op_Unreachable)
        } else {
            spirv_fctx_emit(&ctx, Op_Return)
        }
    }

    spirv_finish_function(&ctx, ret_ty_id, fn_type_id)
}

/*
Map a WGSL built-in value to its SPIR-V BuiltIn enumerant.

Inputs:

- `builtin`: WGSL built-in value.
- `stage`: Shader stage of the entry point.
- `is_output`: Whether the variable is an output.

Returns:

- The SPIR-V BuiltIn enumerant.

Note:

- `instance_index` maps to InstanceId in hit stages, position maps to FragCoord for fragment
  inputs and Position otherwise, and hit barycentrics have no BuiltIn value so they return 0 and
  use a location instead.
- Unmapped built-ins fall back to Position.
*/
spirv_builtin_to_spirv :: proc(
    builtin: Ir_Builtin,
    stage: Ir_Shader_Stage,
    is_output: bool,
) -> u32 {
    // Most built-ins map one to one; the few that depend on the stage or on
    // the direction are handled above.
    #partial switch builtin {
    case .Vertex_Index:
        return Bi_VertexIndex
    case .Instance_Index:
        if stage == .Any_Hit || stage == .Closest_Hit {
            return Bi_InstanceId
        }
        return Bi_InstanceIndex
    case .Position:
        return (stage == .Fragment && !is_output) ? Bi_FragCoord : Bi_Position
    case .Front_Facing:
        return Bi_FrontFacing
    case .Frag_Depth:
        return Bi_FragDepth
    case .Frag_Coord:
        return Bi_FragCoord
    case .Sample_Index:
        return Bi_SampleId
    case .Sample_Mask:
        return Bi_SampleMask
    case .Local_Invocation_Id:
        return Bi_LocalInvocationId
    case .Local_Invocation_Index:
        return Bi_LocalInvocationIndex
    case .Global_Invocation_Id:
        return Bi_GlobalInvocationId
    case .Workgroup_Id:
        return Bi_WorkgroupId
    case .Num_Workgroups:
        return Bi_NumWorkgroups
    case .Workgroup_Index:
        return Bi_WorkgroupId
    case .Global_Invocation_Index:
        return Bi_GlobalInvocationId
    case .Clip_Distances:
        return Bi_ClipDistance
    case .Primitive_Index:
        return Bi_PrimitiveId
    case .View_Index:
        return Bi_ViewIndex
    case .Point_Size:
        return Bi_PointSize
    case .Point_Coord:
        return Bi_PointCoord
    case .Subgroup_Size:
        return Bi_SubgroupSize
    case .Subgroup_Invocation_Id:
        return Bi_SubgroupLocalInvocationId
    case .Subgroup_Id:
        return Bi_SubgroupId
    case .Num_Subgroups:
        return Bi_NumSubgroups
    case .Draw_Index:
        return Bi_DrawIndex
    case .Ray_Invocation_Id:
        return Bi_LaunchIdKHR
    case .Num_Ray_Invocations:
        return Bi_LaunchSizeKHR
    case .Instance_Custom_Data:
        return Bi_InstanceCustomIndexKHR
    case .Geometry_Index:
        return Bi_RayGeometryIndexKHR
    case .World_Ray_Origin:
        return Bi_WorldRayOriginKHR
    case .World_Ray_Direction:
        return Bi_WorldRayDirectionKHR
    case .Object_Ray_Origin:
        return Bi_ObjectRayOriginKHR
    case .Object_Ray_Direction:
        return Bi_ObjectRayDirectionKHR
    case .Ray_T_Min:
        return Bi_RayTminKHR
    case .Ray_T_Current_Max:
        return Bi_RayTmaxKHR
    case .Object_To_World:
        return Bi_ObjectToWorldKHR
    case .World_To_Object:
        return Bi_WorldToObjectKHR
    case .Hit_Kind:
        return Bi_HitKindKHR
    case .Hit_Barycentrics:
        return 0
    }
    return Bi_Position
}

/*
Report whether an IO type must be decorated Flat.

Inputs:

- `b`: Module.
- `ty`: IR type of the variable.

Note:

- Integers and 64-bit floats cannot be interpolated in Vulkan.
*/
spirv_io_type_requires_flat :: proc(b: ^Spirv_Module, ty: Ir_Type_Handle) -> bool {
    // Inspect the flattened component kind of the IO type.
    shape, ok := spirv_get_type_shape(b, ty)
    if !ok {
        return false
    }
    kind := shape.scalar
    // Integer and 64-bit float IO values cannot be interpolated.
    return kind == .I32 || kind == .U32 || kind == .I64 || kind == .U64 || kind == .F64
}

/*
Report whether a binding is the sample_mask built-in.

Inputs:

- `binding`: IO binding of the variable.
*/
spirv_io_binding_is_sample_mask :: proc(binding: Ir_Io_Binding) -> bool {
    // Match only built-in bindings that name sample_mask; location bindings
    // never qualify.
    bi, is_builtin := binding.(Ir_Io_Builtin)
    return is_builtin && bi.builtin == .Sample_Mask
}

/*
Return the array<u32,1> type used for sample mask variables, creating it on first use.

Inputs:

- `b`: Module.
*/
spirv_sample_mask_array_type :: proc(b: ^Spirv_Module) -> u32 {
    // SPIR-V declares the sample mask input as a one-element array.
    if b.sample_mask_array_type_id != 0 {
        return b.sample_mask_array_type_id
    }
    // Create the array type once and cache its id.
    id := spirv_new_id(b)
    spirv_emit_id(
        &b.globals,
        Op_TypeArray,
        id,
        spirv_scalar_type_id(b, .U32),
        spirv_u32_constant(b, 1),
    )
    b.sample_mask_array_type_id = id
    return id
}

/*
Create and decorate one module-scope IO variable for an entry point.

Inputs:

- `ctx`: Function context.
- `ep`: Entry point being compiled.
- `ty`: IR type of the variable.
- `binding`: Location or built-in.
- `is_output`: Input or output storage class.
- `name`: Debug name.

Returns:

- The id of the OpVariable, which is also added to the interface list.

Note:

- Location bindings receive location, index, invariant, per-primitive and interpolation
  decorations, and integer types are decorated Flat when no interpolation is given.
  Per-primitive bindings also request `Cap_MeshShadingEXT` and the
  `SPV_EXT_mesh_shader` extension. Built-ins receive their BuiltIn decoration plus
  the capabilities their use requires.
*/
spirv_create_io_variable :: proc(
    ctx: ^Spirv_Func_Ctx,
    ep: Ir_Entry_Point,
    ty: Ir_Type_Handle,
    binding: Ir_Io_Binding,
    is_output: bool,
    name: string,
) -> u32 {
    // Pick the storage class, create the variable and register it as an
    // entry point interface operand.
    // Location bindings carry interpolation, invariant, index and
    // per-primitive decorations; built-ins carry capability requirements.
    b := ctx.b
    class := is_output ? SC_Output : SC_Input
    if bi, is_builtin := binding.(Ir_Io_Builtin); is_builtin && bi.builtin == .Hit_Barycentrics {
        class = SC_HitAttributeKHR
    }
    ptr_ty: u32
    if spirv_io_binding_is_sample_mask(binding) {
        ptr_ty = spirv_pointer_type(b, spirv_sample_mask_array_type(b), class)
    } else {
        ptr_ty = spirv_pointer_type_for(b, ty, class)
    }
    var_id := spirv_new_id(b)
    spirv_emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, class)
    spirv_emit_name(b, var_id, name)
    append(&ctx.interface_ids, var_id)

    #partial switch binding in binding {
    case Ir_Io_Location:
        spirv_decorate(b, var_id, Dec_Location, binding.location)
        invariant_output := is_output && ep.stage == .Vertex
        if invariant_output && binding.invariant {
            spirv_decorate(b, var_id, Dec_Invariant)
        }
        if blend, has_blend := binding.blend_src.?; has_blend {
            spirv_decorate(b, var_id, Dec_Index, blend)
        }
        if binding.per_primitive {
            // PerPrimitiveEXT belongs to the mesh shader extension and needs
            // its capability on fragment inputs as well as mesh outputs.
            spirv_decorate(b, var_id, Dec_PerPrimitiveEXT)
            spirv_use_capability(b, Cap_MeshShadingEXT)
            spirv_use_extension(b, "SPV_EXT_mesh_shader")
        }
        is_interpolated :=
            (ep.stage == .Vertex && is_output) || (ep.stage == .Fragment && !is_output)
        has_flat := false
        if is_interpolated && binding.interpolation != nil {
            interp := binding.interpolation.?
            #partial switch interp.type {
            case .Flat:
                spirv_decorate(b, var_id, Dec_Flat)
                has_flat = true
            case .Linear:
                spirv_decorate(b, var_id, Dec_NoPerspective)
            case .Perspective:
            case .Per_Vertex:
                spirv_decorate(b, var_id, Dec_PerVertexKHR)
                spirv_use_capability(b, Cap_FragmentBarycentricKHR)
                spirv_use_extension(b, "SPV_KHR_fragment_shader_barycentric")
            }
            #partial switch interp.sampling {
            case .Centroid:
                spirv_decorate(b, var_id, Dec_Centroid)
            case .Sample:
                spirv_use_capability(b, Cap_SampleRateShading)
                spirv_decorate(b, var_id, Dec_Sample)
            case .Default, .Center, .First, .Either:
            }
        }
        if is_interpolated && !has_flat {
            if spirv_io_type_requires_flat(b, ty) {
                spirv_decorate(b, var_id, Dec_Flat)
            }
        }
    case Ir_Io_Builtin:
        if binding.builtin == .Hit_Barycentrics {
            spirv_use_capability(b, Cap_RayTracingKHR)
            spirv_use_extension(b, "SPV_KHR_ray_tracing")
        } else {
            spv_builtin := spirv_builtin_to_spirv(binding.builtin, ep.stage, is_output)
            spirv_decorate(b, var_id, Dec_BuiltIn, spv_builtin)
        }
        if binding.builtin != .Hit_Barycentrics &&
           !is_output &&
           ep.stage == .Fragment &&
           binding.builtin != .Sample_Mask &&
           spirv_io_type_requires_flat(b, ty) {
            spirv_decorate(b, var_id, Dec_Flat)
        }
        if binding.invariant && is_output && ep.stage == .Vertex {
            spirv_decorate(b, var_id, Dec_Invariant)
        }
        #partial switch binding.builtin {
        case .Sample_Index, .Sample_Mask:
            spirv_use_capability(b, Cap_SampleRateShading)
        case .Clip_Distances:
            spirv_use_capability(b, Cap_ClipDistance)
        case .Primitive_Index:
            spirv_use_capability(b, Cap_Geometry)
        case .View_Index:
            spirv_use_capability(b, Cap_MultiView)
        case .Draw_Index:
            spirv_use_capability(b, Cap_DrawParameters)
            spirv_use_extension(b, "SPV_KHR_shader_draw_parameters")
        case .Subgroup_Size, .Subgroup_Invocation_Id, .Subgroup_Id, .Num_Subgroups:
            spirv_use_capability(b, Cap_GroupNonUniform)
        }
    }
    return var_id
}

/*
Declare a built-in input variable and load its value.

Inputs:

- `ctx`: Function context.
- `spv_builtin`: BuiltIn enumerant.
- `spirv_ty_id`: SPIR-V type of the loaded value.
- `name`: Debug name.

Returns:

- The id of the loaded value.

Note:

- Both the variable and the loaded value are cached, so later requests reuse the first load and
  rely on it dominating its uses.
*/
spirv_load_spirv_input_builtin :: proc(
    ctx: ^Spirv_Func_Ctx,
    spv_builtin: u32,
    spirv_ty_id: u32,
    name: string,
) -> u32 {
    // Declare the input variable lazily and cache the loaded value so later
    // reads reuse the same SSA id.
    b := ctx.b
    if cached, ok := ctx.cached_builtins[spv_builtin]; ok {
        return cached
    }
    ptr_ty := spirv_pointer_type(b, spirv_ty_id, SC_Input)
    var_id := spirv_new_id(b)
    spirv_emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, SC_Input)
    spirv_emit_name(b, var_id, name)
    spirv_decorate(b, var_id, Dec_BuiltIn, spv_builtin)
    append(&ctx.interface_ids, var_id)
    val_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, spirv_ty_id, val_id, var_id)
    ctx.cached_builtins[spv_builtin] = val_id
    return val_id
}

/*
Extract one component of a u32 vector as a u32 scalar.

Inputs:

- `ctx`: Function context.
- `vec_id`: Vector value.
- `index`: Component.

Returns:

- The id of the extracted scalar.
*/
spirv_extract_u32 :: proc(ctx: ^Spirv_Func_Ctx, vec_id: u32, index: u32) -> u32 {
    b := ctx.b
    // Extract the requested component into a fresh u32 scalar id.
    res := spirv_new_id(b)
    // Emit a scalar composite extract at the given component index.
    spirv_fctx_emit_typed(
        ctx,
        Op_CompositeExtract,
        spirv_scalar_type_id(b, .U32),
        res,
        vec_id,
        index,
    )
    return res
}

/*
Emit a binary u32 instruction.

Inputs:

- `ctx`: Function context.
- `op`: SPIR-V opcode.
- `a`, `b_id_in`: Operand ids.

Returns:

- The id of the u32 result.
*/
spirv_binop_u32 :: proc(ctx: ^Spirv_Func_Ctx, op: u32, a: u32, b_id_in: u32) -> u32 {
    b := ctx.b
    // Emit the binary u32 instruction with a fresh result id.
    res := spirv_new_id(b)
    // Both operands and the result use the canonical u32 type.
    spirv_fctx_emit_typed(ctx, op, spirv_scalar_type_id(b, .U32), res, a, b_id_in)
    return res
}

/*
Synthesize workgroup_index or global_invocation_index from the workgroup and grid built-ins.

Inputs:

- `ctx`: Function context.
- `ep`: Entry point (for the workgroup size).
- `linear`: The WGSL built-in to produce.

Returns:

- The id of the linearised u32 index.

Note:

- `global_invocation_index` scales the global id by the dispatch sizes and the entry point
  workgroup size, folding constant workgroup size expressions.
*/
spirv_build_linear_index_builtin :: proc(
    ctx: ^Spirv_Func_Ctx,
    ep: Ir_Entry_Point,
    linear: Ir_Builtin,
) -> u32 {
    b := ctx.b
    vec3_ty := spirv_vector_type_id(b, 3, .U32)
    if linear == .Workgroup_Index {
        // Workgroup index linearizes the workgroup id using the dispatch size.
        wg_id := spirv_load_spirv_input_builtin(ctx, Bi_WorkgroupId, vec3_ty, "__wg_id")
        nw_id := spirv_load_spirv_input_builtin(ctx, Bi_NumWorkgroups, vec3_ty, "__num_wg")
        wg_x := spirv_extract_u32(ctx, wg_id, 0)
        wg_y := spirv_extract_u32(ctx, wg_id, 1)
        wg_z := spirv_extract_u32(ctx, wg_id, 2)
        nw_x := spirv_extract_u32(ctx, nw_id, 0)
        nw_y := spirv_extract_u32(ctx, nw_id, 1)
        y_part := spirv_binop_u32(ctx, Op_IMul, wg_y, nw_x)
        zw := spirv_binop_u32(ctx, Op_IMul, nw_x, nw_y)
        z_part := spirv_binop_u32(ctx, Op_IMul, wg_z, zw)
        sum := spirv_binop_u32(ctx, Op_IAdd, wg_x, y_part)
        return spirv_binop_u32(ctx, Op_IAdd, sum, z_part)
    }
    // Global invocation index scales the global id by the dispatch sizes and
    // the workgroup size.
    gid := spirv_load_spirv_input_builtin(ctx, Bi_GlobalInvocationId, vec3_ty, "__gid")
    nw := spirv_load_spirv_input_builtin(ctx, Bi_NumWorkgroups, vec3_ty, "__num_wg")
    size_x := ep.workgroup_size[0]
    size_y := ep.workgroup_size[1]
    #unroll for dim in 0 ..< 2 {
        if expr, has := ep.workgroup_size_exprs[dim].?; has {
            if cv, ok := spirv_eval_const_expr(b, expr); ok {
                if sc, is_sc := cv.(Ir_Const_Scalar); is_sc {
                    if v, vok := spirv_const_scalar_u32(sc.value); vok && v > 0 {
                        if dim == 0 {size_x = v} else {size_y = v}
                    }
                }
            }
        }
    }
    gx := spirv_extract_u32(ctx, gid, 0)
    gy := spirv_extract_u32(ctx, gid, 1)
    gz := spirv_extract_u32(ctx, gid, 2)
    nw_x := spirv_extract_u32(ctx, nw, 0)
    nw_y := spirv_extract_u32(ctx, nw, 1)
    x_size := spirv_binop_u32(ctx, Op_IMul, nw_x, spirv_u32_constant(b, size_x))
    y_size := spirv_binop_u32(ctx, Op_IMul, nw_y, spirv_u32_constant(b, size_y))
    xy := spirv_binop_u32(ctx, Op_IMul, x_size, y_size)
    z_part := spirv_binop_u32(ctx, Op_IMul, gz, xy)
    y_part := spirv_binop_u32(ctx, Op_IMul, gy, x_size)
    sum := spirv_binop_u32(ctx, Op_IAdd, gx, y_part)
    return spirv_binop_u32(ctx, Op_IAdd, sum, z_part)
}

/*
Materialize the value of one entry point input.

Inputs:

- `ctx`: Function context.
- `ep`: Entry point.
- `ty`: IR type of the input.
- `binding`: Optional location or built-in binding.
- `name`: Debug name for a synthesized variable.

Returns:

- The id of the input value.

Note:

- Linearised indices are synthesized, local_invocation_index is cached so later reads reuse one
  load, sample mask inputs are read from their array variable, and struct inputs are assembled
  from their members.
*/
spirv_build_entry_input_value :: proc(
    ctx: ^Spirv_Func_Ctx,
    ep: Ir_Entry_Point,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    name: string,
) -> u32 {
    // Built-ins that WGSL exposes but SPIR-V does not are synthesized; the
    // rest become IO variables and a load.
    // Aggregate inputs are assembled component by component.
    b := ctx.b
    if io_binding, has_binding := binding.?; has_binding {
        if bi, is_builtin := io_binding.(Ir_Io_Builtin); is_builtin {
            if bi.builtin == .Workgroup_Index || bi.builtin == .Global_Invocation_Index {
                return spirv_build_linear_index_builtin(ctx, ep, bi.builtin)
            }
            if bi.builtin == .Local_Invocation_Index && ctx.local_invocation_index_value != 0 {
                return ctx.local_invocation_index_value
            }
        }
        var_id := spirv_create_io_variable(ctx, ep, ty, io_binding, false, name)
        if spirv_io_binding_is_sample_mask(io_binding) {
            arr_ty := spirv_sample_mask_array_type(b)
            arr_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Load, arr_ty, arr_id, var_id)
            val_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_CompositeExtract, spirv_type_id(b, ty), val_id, arr_id, 0)
            return val_id
        }
        val_id := spirv_new_id(b)
        ty_id := spirv_type_id(b, ty)
        spirv_fctx_emit_typed(ctx, Op_Load, ty_id, val_id, var_id)
        if bi, is_builtin := io_binding.(Ir_Io_Builtin);
           is_builtin &&
           bi.builtin == .Local_Invocation_Index &&
           ctx.local_invocation_index_value == 0 {
            ctx.local_invocation_index_value = val_id
        }
        return val_id
    }
    if int(ty) >= len(b.m.types) {
        return spirv_constant_null(b, ty)
    }
    if st, is_struct := ir_type_get(b.m, ty).inner.(Ir_Struct_Type); is_struct {
        comps: [dynamic]u32
        comps.allocator = b.allocator
        for member in st.members {
            child_name := member.name
            child := spirv_build_entry_input_value(ctx, ep, member.ty, member.binding, child_name)
            append(&comps, child)
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, spirv_type_id(b, ty))
        spirv_inst_word(&ctx.body, id)
        for c in comps {
            spirv_inst_word(&ctx.body, c)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    spirv_report_error(b, {}, "entry point input '%s' has no IO binding", name)
    return spirv_constant_null(b, ty)
}

/*
Create output variables for every location or built-in leaf of the entry point result type.

Inputs:

- `ctx`: Function context.
- `ep`: Entry point.
- `ty`: IR result type.
- `binding`: Optional binding of the current level.
- `name`: Debug name.

Note:

- The traversal order matches spirv_store_entry_output_value, which consumes the leaves in the same
  order.
*/
spirv_collect_output_leaves :: proc(
    ctx: ^Spirv_Func_Ctx,
    ep: Ir_Entry_Point,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    name: string,
) {
    // The traversal order must match spirv_store_entry_output_value so returned
    // values land in the right variables.
    b := ctx.b
    if io_binding, has_binding := binding.?; has_binding {
        var_id := spirv_create_io_variable(ctx, ep, ty, io_binding, true, name)
        append(&ctx.output_leaves, Spirv_Output_Leaf {
            ty      = ty,
            binding = io_binding,
            var_id  = var_id,
            name    = name,
        })
        return
    }
    if int(ty) >= len(b.m.types) {
        spirv_report_error(b, {}, "invalid output type for entry point '%s'", ep.name)
        return
    }
    if st, is_struct := ir_type_get(b.m, ty).inner.(Ir_Struct_Type); is_struct {
        for member in st.members {
            spirv_collect_output_leaves(ctx, ep, member.ty, member.binding, member.name)
        }
        return
    }
    spirv_report_error(b, {}, "entry point output '%s' has no IO binding", name)
}

/*
Store a returned value into the next collected output leaves.

Inputs:

- `ctx`: Function context.
- `ty`: IR type of the value.
- `binding`: Optional binding of the current level.
- `value_id`: Value being returned.
- `cursor`: Next unused leaf index.

Note:

- Sample mask outputs are wrapped in an array to match the variable type, and struct values
  descend into their members.
*/
spirv_store_entry_output_value :: proc(
    ctx: ^Spirv_Func_Ctx,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    value_id: u32,
    cursor: ^int,
) {
    // Consume the next output leaf and store into it, descending into struct
    // members when the type is not itself a leaf.
    b := ctx.b
    if _, has_binding := binding.?; has_binding {
        if cursor^ >= len(ctx.output_leaves) {
            spirv_report_error(b, {}, "internal error: output leaf mismatch")
            return
        }
        leaf := ctx.output_leaves[cursor^]
        cursor^ += 1
        if spirv_io_binding_is_sample_mask(leaf.binding) {
            arr_ty := spirv_sample_mask_array_type(b)
            arr_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_CompositeConstruct, arr_ty, arr_id, value_id)
            spirv_fctx_emit(ctx, Op_Store, leaf.var_id, arr_id)
            return
        }
        spirv_fctx_emit(ctx, Op_Store, leaf.var_id, value_id)
        return
    }
    if int(ty) >= len(b.m.types) {
        return
    }
    if st, is_struct := ir_type_get(b.m, ty).inner.(Ir_Struct_Type); is_struct {
        for member, i in st.members {
            member_ty_id := spirv_type_id(b, member.ty)
            member_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                member_ty_id,
                member_id,
                value_id,
                u32(i),
            )
            spirv_store_entry_output_value(ctx, member.ty, member.binding, member_id, cursor)
        }
    }
}

/*
Apply the initialisers of private and workgroup module-scope variables at the
start of an entry point.

Inputs:

- `ctx`: Function context of the entry point.

Note:

- SPIR-V only allows `OpVariable` initialisers for some storage classes, so
  initialisers are applied with explicit stores; in valid WGSL only private
  variables carry them.
*/
spirv_emit_prologue_global_inits :: proc(ctx: ^Spirv_Func_Ctx) {
    // Workgroup and private initialisers are applied by the entry point, so
    // SPIR-V does not need OpVariable initialisers for those classes.
    b := ctx.b
    for g, i in b.m.globals {
        if g.address_space != .Private && g.address_space != .Work_Group {
            continue
        }
        expr, has_expr := g.init_expr.?
        if !has_expr {
            continue
        }
        var_id := spirv_global_variable_id(b, Ir_Global_Handle(i))
        value := spirv_compile_expr(ctx, expr)
        if b.failed {
            return
        }
        spirv_fctx_emit(ctx, Op_Store, var_id, value)
    }
}

/*
Zero the workgroup and task payload variables used by this entry point and publish the result
with a workgroup barrier.

Inputs:

- `ctx`: Function context of the entry point.

Note:

- Invocation 0 performs the stores, then OpControlBarrier makes the initialised state visible
  before the shader body runs. Only emitted when the module does not use native workgroup
  initialisation.
*/
spirv_emit_workgroup_zero_init :: proc(ctx: ^Spirv_Func_Ctx) {
    b := ctx.b
    m := b.m
    if int(ctx.fn_handle) >= len(m.functions) {
        return
    }

    // Collect the globals used by this entry point and the functions it calls.
    seen_functions := make(map[Ir_Function_Handle]bool, b.allocator)
    seen_globals := make(map[Ir_Global_Handle]bool, b.allocator)
    used_globals: [dynamic]Ir_Global_Handle
    used_globals.allocator = b.allocator
    fn := &m.functions[int(ctx.fn_handle)]
    seen_functions[ctx.fn_handle] = true
    for gh in fn.referenced_globals {
        if !seen_globals[gh] {
            seen_globals[gh] = true
            append(&used_globals, gh)
        }
    }
    for child in fn.body {
        spirv_collect_wrapper_globals_stmt(b, child, &seen_functions, &seen_globals, &used_globals)
    }

    // Every GPU entry stage zeroes its used workgroup globals. Task shaders
    // also zero the task payload because it is per-workgroup state.
    init_globals: [dynamic]Ir_Global_Handle
    init_globals.allocator = b.allocator
    for gh in used_globals {
        if int(gh) >= len(m.globals) {
            continue
        }
        g := m.globals[int(gh)]
        if g.address_space == .Work_Group ||
           (ctx.ep.stage == .Task && g.address_space == .Task_Payload) {
            append(&init_globals, gh)
        }
    }
    if len(init_globals) == 0 {
        return
    }

    // Invocation zero writes every variable, then a workgroup barrier makes
    // the initialized state visible before the shader body runs.
    index_value := spirv_ensure_local_invocation_index_value(ctx)
    zero := spirv_u32_constant(b, 0)
    cond := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_IEqual, spirv_scalar_type_id(b, .Bool), cond, index_value, zero)
    merge_label := spirv_new_id(b)
    init_label := spirv_new_id(b)
    spirv_fctx_emit(ctx, Op_SelectionMerge, merge_label, SelCtl_MaskNone)
    spirv_fctx_emit(ctx, Op_BranchConditional, cond, init_label, merge_label)
    ctx.terminated = true

    spirv_begin_block(ctx, init_label)
    for gh in init_globals {
        g := m.globals[int(gh)]
        var_id := spirv_global_variable_id(b, gh)
        if b.failed {
            return
        }
        null_value := spirv_constant_null(b, g.ty)
        spirv_fctx_emit(ctx, Op_Store, var_id, null_value)
    }
    spirv_emit_branch(ctx, merge_label)
    spirv_begin_block(ctx, merge_label)

    exec_scope := spirv_u32_constant(b, Scope_Workgroup)
    mem_scope := spirv_u32_constant(b, Scope_Workgroup)
    semantics := spirv_u32_constant(b, MemSem_AcquireReleaseMask | MemSem_WorkgroupMemoryMask)
    spirv_fctx_emit(ctx, Op_ControlBarrier, exec_scope, mem_scope, semantics)
}

/*
Compile one entry point: synthesize inputs and outputs, emit optional workgroup initialisation,
compile the body and record OpEntryPoint together with the execution modes.

Inputs:

- `b`: Module.
- `ep`: Entry point record to compile.

Note:

- Task and mesh stages are delegated to their own compile paths. Compute entry points get a
  static LocalSize from the folded workgroup size, and fragment entry points record
  OriginUpperLeft plus any depth or early fragment test modes.
*/
spirv_compile_entry_point_function :: proc(b: ^Spirv_Module, ep: Ir_Entry_Point) {
    if b == nil {
        return
    }
    m := b.m
    if ep.stage == .Task {
        spirv_compile_task_entry_point(b, ep)
        return
    }
    if ep.stage == .Mesh {
        spirv_compile_mesh_entry_point(b, ep)
        return
    }
    if ep.stage == .Ray_Generation ||
       ep.stage == .Miss ||
       ep.stage == .Any_Hit ||
       ep.stage == .Closest_Hit {
        spirv_use_capability(b, Cap_RayTracingKHR)
        spirv_use_extension(b, "SPV_KHR_ray_tracing")
    }
    if int(ep.function) >= len(m.functions) {
        return
    }
    fi := ep.function
    fn := &m.functions[int(fi)]
    fn_id := b.function_ids[fi]

    ctx: Spirv_Func_Ctx
    ctx.b = b
    ctx.fn = fn
    ctx.fn_handle = fi
    ctx.fn_id = fn_id
    ctx.is_entry = true
    ctx.ep = ep
    ctx.body.allocator = b.allocator
    ctx.local_decls.allocator = b.allocator
    ctx.interface_ids.allocator = b.allocator
    ctx.output_leaves.allocator = b.allocator
    ctx.targets.allocator = b.allocator
    ctx.expr_cache = make(map[Ir_Expr_Handle]u32, b.allocator)
    ctx.ptr_infos = make(map[Ir_Expr_Handle]Spirv_Ptr_Info, b.allocator)
    ctx.first_label = spirv_new_id(b)
    ctx.cur_label = ctx.first_label
    ctx.arg_values = make([]u32, len(fn.arguments), b.allocator)
    ctx.local_ptrs = make([]u32, len(m.locals), b.allocator)
    ctx.ray_query_trackers = make(map[Ir_Local_Handle]Spirv_Ray_Query_Tracker, b.allocator)
    ctx.cached_builtins = make(map[u32]u32, b.allocator)
    spirv_prepare_locals(&ctx)
    spirv_emit_hit_object_local_init(&ctx)

    // Synthesize entry point inputs.
    for arg, i in fn.arguments {
        ctx.arg_values[i] = spirv_build_entry_input_value(&ctx, ep, arg.ty, arg.binding, arg.name)
    }
    // Synthesize entry point outputs.
    if result, has_result := fn.result.?; has_result {
        spirv_collect_output_leaves(&ctx, ep, result.ty, result.binding, "result")
    }
    if b.failed {
        return
    }

    if ep.stage == .Compute && !b.native_workgroup_zero_init {
        spirv_emit_workgroup_zero_init(&ctx)
        if b.failed {
            return
        }
    }
    spirv_emit_prologue_global_inits(&ctx)
    if b.failed {
        return
    }

    spirv_emit_name(b, fn_id, len(fn.name) > 0 ? fn.name : ep.name)
    spirv_compile_stmt_list(&ctx, fn.body)
    if b.failed {
        return
    }
    if !ctx.terminated {
        spirv_fctx_emit(&ctx, Op_Return)
        ctx.terminated = true
    }

    fn_type_id := spirv_function_type_id(b, NO_TYPE, nil, false)
    spirv_finish_function(&ctx, spirv_void_type_id(b), fn_type_id)

    if .Mesh_Shader in m.required_features ||
       .Ray_Tracing_Pipeline in m.required_features ||
       .Ray_Tracing_Invocation_Reorder in m.required_features {
        spirv_append_entry_globals_to_interface(&ctx, fi)
        if b.hit_object_attribute_var != 0 &&
           (ep.stage == .Ray_Generation || ep.stage == .Closest_Hit || ep.stage == .Miss) {
            spirv_append_interface_id(&ctx, b.hit_object_attribute_var)
        }
    }

    // OpEntryPoint
    exec_model: u32
    #partial switch ep.stage {
    case .Vertex:
        exec_model = EM_Vertex
    case .Fragment:
        exec_model = EM_Fragment
    case .Compute:
        exec_model = EM_GLCompute
    case .Ray_Generation:
        exec_model = EM_RayGenerationKHR
    case .Miss:
        exec_model = EM_MissKHR
    case .Any_Hit:
        exec_model = EM_AnyHitKHR
    case .Closest_Hit:
        exec_model = EM_ClosestHitKHR
    }
    start := spirv_inst_begin(&b.entry_points, Op_EntryPoint)
    spirv_inst_word(&b.entry_points, exec_model)
    spirv_inst_word(&b.entry_points, fn_id)
    spirv_inst_string(&b.entry_points, ep.name)
    for id in ctx.interface_ids {
        spirv_inst_word(&b.entry_points, id)
    }
    spirv_inst_end(&b.entry_points, start)

    #partial switch ep.stage {
    case .Fragment:
        spirv_emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_OriginUpperLeft)
        has_frag_depth := false
        depth_mode := Ir_Builtin_Depth_Mode.None
        for leaf in ctx.output_leaves {
            if bi, is_builtin := leaf.binding.(Ir_Io_Builtin);
               is_builtin && bi.builtin == .Frag_Depth {
                has_frag_depth = true
                depth_mode = bi.depth_mode
            }
        }
        if has_frag_depth {
            spirv_emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_DepthReplacing)
            if depth_mode == .Greater {
                spirv_emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_DepthGreater)
            } else if depth_mode == .Less {
                spirv_emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_DepthLess)
            }
        }
        if edt, has_edt := ep.early_depth_test.?; has_edt {
            if edt.force {
                spirv_emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_EarlyFragmentTests)
            }
            if conservative, has_conservative := edt.conservative.?; has_conservative {
                mode: u32
                #partial switch conservative {
                case .Greater:
                    mode = EMode_DepthGreater
                case .Less:
                    mode = EMode_DepthLess
                case .Unchanged:
                    mode = EMode_DepthUnchanged
                }
                spirv_emit(&b.exec_modes, Op_ExecutionMode, fn_id, mode)
            }
        }
    case .Compute:
        // SPIR-V 1.3 / Vulkan 1.2 requires OpExecutionMode LocalSize with
        // static operands; LocalSizeId is only allowed with newer
        // environments/features. Use the overrides' default values.
        sizes := ep.workgroup_size
        #unroll for dim in 0 ..< 3 {
            if expr, has_expr := ep.workgroup_size_exprs[dim].?; has_expr {
                if cv, ok := spirv_eval_const_expr(b, expr); ok {
                    if scalar, is_scalar := cv.(Ir_Const_Scalar); is_scalar {
                        if value, vok := spirv_const_scalar_u32(scalar.value); vok && value > 0 {
                            sizes[dim] = value
                        }
                    }
                }
            }
        }
        spirv_emit(
            &b.exec_modes,
            Op_ExecutionMode,
            fn_id,
            EMode_LocalSize,
            sizes[0],
            sizes[1],
            sizes[2],
        )
    case .Vertex:
    }
}

/*
Compile a list of statements until it terminates or compilation fails.

Inputs:

- `ctx`: Function context.
- `stmts`: Statement handles in order.
*/
spirv_compile_stmt_list :: proc(ctx: ^Spirv_Func_Ctx, stmts: []Ir_Stmt_Handle) {
    for handle in stmts {
        if ctx.b.failed {
            return
        }
        // Stop emitting after a terminator; the rest of the block is
        // unreachable.
        if ctx.terminated {
            // Statements after an unconditional terminator are unreachable.
            return
        }
        spirv_compile_stmt(ctx, handle)
    }
}

/*
Dispatch one IR statement to the matching emitter.

Inputs:

- `ctx`: Function context.
- `handle`: Statement handle.

Note:

- Break and continue resolve against the innermost enclosing target, discard calls the shared
  OpKill helper, and stores into uniform pointers are rejected.
*/
spirv_compile_stmt :: proc(ctx: ^Spirv_Func_Ctx, handle: Ir_Stmt_Handle) {
    b := ctx.b
    if int(handle) >= len(b.m.statements) {
        return
    }
    stmt := ir_statement_get(b.m, handle)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Store:
        ptr := spirv_compile_expr(ctx, kind.pointer)
        value := spirv_compile_expr(ctx, kind.value)
        if b.failed {
            return
        }
        ptr_ty, is_ptr :=
            ir_type_get(b.m, b.m.expressions[int(kind.pointer)].ty).inner.(Ir_Pointer_Type)
        if is_ptr {
            info := spirv_ptr_info_for_expr(ctx, kind.pointer, ptr)
            if info.buffer_kind == .View {
                spirv_buffer_view_store(ctx, info, value, ptr_ty.base, stmt.span)
                return
            }
            if info.deferred_matrix || info.class == SC_Uniform {
                spirv_report_unsupported(
                    b,
                    stmt.span,
                    "writing to uniform address space is not supported",
                )
                return
            }
            if (info.class == SC_StorageBuffer || info.class == SC_PushConstant) &&
               info.base_spirv_id != spirv_type_id(b, ptr_ty.base) {
                value = spirv_convert_plain_to_layout(ctx, value, ptr_ty.base)
            }
        }
        spirv_fctx_emit(ctx, Op_Store, ptr, value)
    case Ir_Stmt_Block:
        spirv_compile_stmt_list(ctx, kind.stmts)
    case Ir_Stmt_If:
        spirv_compile_if_stmt(ctx, kind)
    case Ir_Stmt_Switch:
        spirv_compile_switch_stmt(ctx, kind, stmt.span)
    case Ir_Stmt_Loop:
        spirv_compile_loop_stmt(ctx, kind)
    case Ir_Stmt_Return:
        spirv_compile_return_stmt(ctx, kind)
    case Ir_Stmt_Call:
        spirv_compile_call_stmt(ctx, kind)
    case Ir_Stmt_Image_Store:
        spirv_compile_image_store_stmt(ctx, kind)
    case Ir_Stmt_Image_Atomic:
        spirv_compile_image_atomic_stmt(ctx, kind)
    case Ir_Stmt_Debug_Printf:
        spirv_compile_debug_printf_stmt(ctx, kind)
    case Ir_Stmt_Cooperative_Store:
        spirv_compile_cooperative_store_stmt(ctx, kind)
    case Ir_Stmt_Ray_Query:
        spirv_compile_ray_query_stmt(ctx, kind)
    case Ir_Stmt_Trace_Ray:
        spirv_compile_trace_ray_stmt(ctx, kind)
    case Ir_Stmt_Hit_Object:
        spirv_compile_hit_object_stmt(ctx, kind)
    case Ir_Stmt_Reorder_Thread:
        spirv_compile_reorder_thread_stmt(ctx, kind)
    case Ir_Stmt_Barrier:
        spirv_compile_barrier_stmt(ctx, kind)
    case Ir_Stmt_Atomic:
        spirv_compile_atomic_stmt(ctx, kind)
    case Ir_Stmt_Break:
        if len(ctx.targets) == 0 {
            spirv_report_error(b, stmt.span, "'break' outside of loop or switch")
            return
        }
        spirv_emit_branch(ctx, ctx.targets[len(ctx.targets) - 1].break_label)
    case Ir_Stmt_Continue:
        found := false
        for i := len(ctx.targets) - 1; i >= 0; i -= 1 {
            if ctx.targets[i].continue_label != 0 {
                spirv_emit_branch(ctx, ctx.targets[i].continue_label)
                found = true
                break
            }
        }
        if !found {
            spirv_report_error(b, stmt.span, "'continue' outside of loop")
        }
    case Ir_Stmt_Discard:
        // Call a helper containing OpKill instead of emitting OpKill directly:
        // this keeps structured control flow (e.g. loop back-edges) valid even
        // when discard is the last statement of a continuing block.
        kill_fn := spirv_ensure_kill_helper(b)
        call_id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_FunctionCall, spirv_void_type_id(b), call_id, kill_fn)
    case Ir_Stmt_Eval:
        _ = spirv_compile_expr(ctx, kind.expr)
    }
}

/*
Lower an if statement to OpSelectionMerge plus OpBranchConditional.

Inputs:

- `ctx`: Function context.
- `kind`: If statement node.

Note:

- Both arms start from the same expression cache snapshot so values computed before the branch
  can be reused inside either arm.
*/
spirv_compile_if_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_If) {
    // Both arms start from the same expression cache snapshot so values
    // computed before the branch are reusable inside either arm.
    b := ctx.b
    cond := spirv_compile_expr(ctx, kind.condition)
    if b.failed {
        return
    }
    merge_label := spirv_new_id(b)
    then_label := spirv_new_id(b)
    else_label := spirv_new_id(b)

    spirv_fctx_emit(ctx, Op_SelectionMerge, merge_label, SelCtl_MaskNone)
    spirv_fctx_emit(ctx, Op_BranchConditional, cond, then_label, else_label)
    ctx.terminated = true

    parent_cache := spirv_clone_expr_cache(ctx)

    spirv_begin_block(ctx, then_label)
    spirv_compile_stmt_list(ctx, kind.accept)
    if !ctx.terminated {
        spirv_emit_branch(ctx, merge_label)
    }

    spirv_restore_expr_cache(ctx, parent_cache)
    spirv_begin_block(ctx, else_label)
    spirv_compile_stmt_list(ctx, kind.reject)
    if !ctx.terminated {
        spirv_emit_branch(ctx, merge_label)
    }

    spirv_restore_expr_cache(ctx, parent_cache)
    spirv_begin_block(ctx, merge_label)
}

/*
Fold a switch case selector into the 32-bit literal used by OpSwitch.

Inputs:

- `b`: Module.
- `expr`: Selector expression handle.

Returns:

- The literal and true, or 0 and false when the selector is not a constant integer.

Note:

- Wider and signed payloads are truncated to their bit pattern.
*/
spirv_eval_switch_literal :: proc(
    b: ^Spirv_Module,
    expr: Ir_Expr_Handle,
) -> (
    value: u32,
    ok: bool,
) {
    // Selector literals are 32-bit words; wider and signed payloads are
    // truncated to their bit pattern.
    cv, cv_ok := spirv_eval_const_expr(b, expr)
    if !cv_ok {
        return 0, false
    }
    if scalar, is_scalar := cv.(Ir_Const_Scalar); is_scalar {
        #partial switch v in scalar.value {
        case i32:
            return u32(v), true
        case u32:
            return v, true
        case i64:
            return u32(v), true
        case u64:
            return u32(v), true
        }
    }
    return 0, false
}

/*
Lower a switch statement to OpSelectionMerge plus OpSwitch.

Inputs:

- `ctx`: Function context.
- `kind`: Switch statement node.
- `span`: Source span used for diagnostics.

Note:

- Cases without a default branch to the merge block, and every case body ends with a branch to
  the merge block unless it already terminated.
*/
spirv_compile_switch_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Switch, span: Diag_Span) {
    b := ctx.b
    selector := spirv_compile_expr(ctx, kind.selector)
    if b.failed {
        return
    }
    // Allocate the merge label and one label per case.
    merge_label := spirv_new_id(b)
    case_labels := make([]u32, len(kind.cases), b.allocator)
    default_label := merge_label
    for c, i in kind.cases {
        case_labels[i] = spirv_new_id(b)
        if c.is_default {
            default_label = case_labels[i]
        }
    }

    spirv_fctx_emit(ctx, Op_SelectionMerge, merge_label, SelCtl_MaskNone)

    // Build OpSwitch instruction.
    start := spirv_inst_begin(&ctx.body, Op_Switch)
    spirv_inst_word(&ctx.body, selector)
    spirv_inst_word(&ctx.body, default_label)
    for c, i in kind.cases {
        for sel in c.selectors {
            lit, ok := spirv_eval_switch_literal(b, sel.value)
            if !ok {
                spirv_report_unsupported(b, span, "switch selector is not a constant integer")
                return
            }
            spirv_inst_word(&ctx.body, lit)
            spirv_inst_word(&ctx.body, case_labels[i])
        }
    }
    spirv_inst_end(&ctx.body, start)
    ctx.terminated = true

    // Emit each case body from the same cache snapshot and branch to merge.
    parent_cache := spirv_clone_expr_cache(ctx)
    append(&ctx.targets, Spirv_Control_Target{break_label = merge_label, continue_label = 0})
    for c, i in kind.cases {
        spirv_restore_expr_cache(ctx, parent_cache)
        spirv_begin_block(ctx, case_labels[i])
        spirv_compile_stmt_list(ctx, c.body)
        if !ctx.terminated {
            spirv_emit_branch(ctx, merge_label)
        }
    }
    resize(&ctx.targets, len(ctx.targets) - 1)
    spirv_restore_expr_cache(ctx, parent_cache)
    spirv_begin_block(ctx, merge_label)
}

/*
Lower a loop statement to a header, body and continuing block structure.

Inputs:

- `ctx`: Function context.
- `kind`: Loop statement node.

Note:

- The header emits OpLoopMerge with the merge and continue targets, and break-if is evaluated in
  the continuing block as WGSL requires.
*/
spirv_compile_loop_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Loop) {
    // A loop is header (OpLoopMerge), body and continuing block, with break
    // targeting the merge block.
    // break-if is resolved in the continuing block, as WGSL requires.
    b := ctx.b
    header_label := spirv_new_id(b)
    body_label := spirv_new_id(b)
    continue_label := spirv_new_id(b)
    merge_label := spirv_new_id(b)

    spirv_emit_branch(ctx, header_label)

    spirv_begin_block(ctx, header_label)
    spirv_fctx_emit(ctx, Op_LoopMerge, merge_label, continue_label, LoopCtl_MaskNone)
    spirv_emit_branch(ctx, body_label)

    parent_cache := spirv_clone_expr_cache(ctx)
    append(
        &ctx.targets,
        Spirv_Control_Target{break_label = merge_label, continue_label = continue_label},
    )

    spirv_restore_expr_cache(ctx, parent_cache)
    spirv_begin_block(ctx, body_label)
    spirv_compile_stmt_list(ctx, kind.body)
    body_cache := spirv_clone_expr_cache(ctx)
    if !ctx.terminated {
        spirv_emit_branch(ctx, continue_label)
    }

    spirv_restore_expr_cache(ctx, body_cache)
    spirv_begin_block(ctx, continue_label)
    spirv_compile_stmt_list(ctx, kind.continuing)
    if !ctx.terminated {
        if break_if, has_break_if := kind.break_if.?; has_break_if {
            cond := spirv_compile_expr(ctx, break_if)
            if b.failed {
                return
            }
            spirv_fctx_emit(ctx, Op_BranchConditional, cond, merge_label, header_label)
            ctx.terminated = true
        } else {
            spirv_emit_branch(ctx, header_label)
        }
    }

    resize(&ctx.targets, len(ctx.targets) - 1)
    spirv_restore_expr_cache(ctx, parent_cache)
    spirv_begin_block(ctx, merge_label)
}

/*
Lower a return statement.

Inputs:

- `ctx`: Function context.
- `kind`: Return statement node.

Note:

- An entry point return stores the value into the synthesized output variables before emitting
  OpReturn; regular functions use OpReturnValue.
*/
spirv_compile_return_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Return) {
    // Entry point returns store into the synthesized outputs; regular
    // functions use OpReturnValue.
    b := ctx.b
    if ctx.is_entry {
        if value, has_value := kind.value.?; has_value {
            value_id := spirv_compile_expr(ctx, value)
            if b.failed {
                return
            }
            if result, has_result := ctx.fn.result.?; has_result {
                cursor := 0
                spirv_store_entry_output_value(ctx, result.ty, result.binding, value_id, &cursor)
                if b.failed {
                    return
                }
            }
        }
        spirv_fctx_emit(ctx, Op_Return)
        ctx.terminated = true
        return
    }
    if value, has_value := kind.value.?; has_value {
        value_id := spirv_compile_expr(ctx, value)
        if b.failed {
            return
        }
        spirv_fctx_emit(ctx, Op_ReturnValue, value_id)
    } else {
        spirv_fctx_emit(ctx, Op_Return)
    }
    ctx.terminated = true
}

/*
Bookkeeping for a pointer argument that is passed by copy-in/copy-out.
*/
Spirv_Call_Pointer_Copy :: struct {
    // Original pointer argument id.
    orig: u32,
    // Temporary variable passed to the callee.
    temp: u32,
    // IR type of the pointee.
    ty:   Ir_Type_Handle,
}

/*
Lower a function call, including argument specialization and pointer copies.

Inputs:

- `ctx`: Function context.
- `kind`: Call statement node.

Note:

- Buffer roots and buffer views are encoded in the callee variant key; uniform and push-constant
  pointer arguments are copied into function temporaries because Vulkan does not allow those
  storage classes as function parameters; other pointers to subobjects are copied in and copied
  back after the call.
*/
spirv_compile_call_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Call) {
    b := ctx.b
    if int(kind.function) >= len(b.m.functions) {
        spirv_report_error(b, {}, "call to out-of-range function")
        return
    }
    fn := b.m.functions[int(kind.function)]
    arg_count := len(kind.args)
    arg_ids := make([]u32, arg_count, b.allocator)
    for arg, i in kind.args {
        arg_ids[i] = spirv_compile_expr(ctx, arg)
        if b.failed {
            return
        }
    }

    // Resolve the callee specialization from the argument roots/kinds.
    variant_args := make([]Spirv_Arg_Variant_Info, len(fn.arguments), b.allocator)
    for i in 0 ..< len(fn.arguments) {
        if i >= arg_count {
            break
        }
        arg_ty := fn.arguments[i].ty
        if int(arg_ty) >= len(b.m.types) {
            continue
        }
        ptr_ty, is_ptr := ir_type_get(b.m, arg_ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            continue
        }
        info := spirv_ptr_info_for_expr(ctx, kind.args[i], arg_ids[i])
        if spirv_function_arg_is_buffer_root(b, arg_ty) {
            if info.buffer_kind != .Root || !info.buffer_has_root_global {
                spirv_report_unsupported(
                    b,
                    b.m.expressions[int(kind.args[i])].span,
                    "buffer pointer argument does not resolve to a root buffer binding",
                )
                return
            }
            variant_args[i] = Spirv_Arg_Variant_Info {
                kind        = .Buffer_Root,
                root_global = info.buffer_root_global,
            }
            continue
        }
        if info.buffer_kind == .View {
            if !info.buffer_has_root_global {
                spirv_report_unsupported(
                    b,
                    b.m.expressions[int(kind.args[i])].span,
                    "buffer view argument does not resolve to a root buffer binding",
                )
                return
            }
            variant_args[i] = Spirv_Arg_Variant_Info {
                kind        = .View,
                root_global = info.buffer_root_global,
                has_size    = info.buffer_has_size,
            }
            continue
        }
        variant_args[i].kind = .Normal
        _ = ptr_ty
    }
    vi := spirv_request_function_variant(b, kind.function, variant_args)
    if b.failed || vi < 0 {
        return
    }
    variant := b.function_variants[vi]
    call_args := make([dynamic]u32, 0, arg_count + 4, b.allocator)
    pointer_copies := make([dynamic]Spirv_Call_Pointer_Copy, 0, arg_count, b.allocator)

    for arg, i in kind.args {
        arg_id := arg_ids[i]
        vkind := Spirv_Arg_Variant_Kind.Normal
        if i < len(variant.args) {
            vkind = variant.args[i].kind
        }
        switch vkind {
        case .Buffer_Root:
            // Root binding is baked into the variant; no call operand.
            continue
        case .View:
            info := spirv_ptr_info_for_expr(ctx, arg, arg_id)
            if info.buffer_root_len == 0 {
                spirv_report_error(
                    b,
                    b.m.expressions[int(arg)].span,
                    "buffer view argument has no root length",
                )
                return
            }
            append(&call_args, info.buffer_offset)
            append(&call_args, info.buffer_local_offset)
            size_id := info.buffer_has_size ? info.buffer_view_size : spirv_u32_constant(b, 0)
            append(&call_args, size_id)
            append(&call_args, info.buffer_root_len)
            continue
        case .Normal:
        }

        if i >= len(fn.arguments) {
            append(&call_args, arg_id)
            continue
        }
        ptr_ty, is_ptr := ir_type_get(b.m, fn.arguments[i].ty).inner.(Ir_Pointer_Type)
        if !is_ptr {
            append(&call_args, arg_id)
            continue
        }
        param_kind := spirv_pointer_param_kind(b, ptr_ty)
        #partial switch param_kind {
        case .Copy_In_Function:
            // Vulkan SPIR-V does not allow Uniform or PushConstant pointers as
            // function parameters. Copy the value into a Function temporary.
            // Both address spaces are read-only in WGSL, so no copy-out is needed.
            info := spirv_ptr_info_for_expr(ctx, arg, arg_id)
            plain_ty_id := spirv_type_id(b, ptr_ty.base)
            value_id: u32
            if info.deferred_matrix {
                value_id = spirv_load_uniform_matrix_value(ctx, info)
            } else {
                raw_id := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, Op_Load, info.base_spirv_id, raw_id, arg_id)
                if info.class == SC_Uniform {
                    if info.base_spirv_id != plain_ty_id {
                        value_id = spirv_convert_uniform_to_plain(ctx, raw_id, ptr_ty.base)
                    } else {
                        value_id = raw_id
                    }
                } else if info.class == SC_StorageBuffer || info.class == SC_PushConstant {
                    if info.base_spirv_id != plain_ty_id {
                        value_id = spirv_convert_layout_to_plain(ctx, raw_id, ptr_ty.base)
                    } else {
                        value_id = raw_id
                    }
                } else {
                    value_id = raw_id
                }
            }
            temp := spirv_temp_var(ctx, ptr_ty.base, "__arg_ptr_in")
            spirv_fctx_emit(ctx, Op_Store, temp, value_id)
            append(&call_args, temp)
            continue
        case .Normal:
        }
        info := spirv_ptr_info_for_expr(ctx, arg, arg_id)
        if info.memory_object {
            append(&call_args, arg_id)
            continue
        }
        if ptr_ty.address_space != .Ir_Function && !info.deferred_matrix {
            spirv_use_capability(b, Cap_VariablePointers)
            append(&call_args, arg_id)
            continue
        }
        if info.deferred_matrix {
            spirv_report_unsupported(
                b,
                {},
                "pointer argument requires a memory object declaration in SPIR-V",
            )
            return
        }
        // SPIR-V logical addressing only permits OpVariable/OpFunctionParameter
        // pointers as call arguments. Pass a temporary by copy-in/copy-out to
        // preserve updates through pointers to subobjects.
        value_id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Load, spirv_type_id(b, ptr_ty.base), value_id, arg_id)
        temp := spirv_temp_var(ctx, ptr_ty.base, "__arg_ptr")
        spirv_fctx_emit(ctx, Op_Store, temp, value_id)
        append(&call_args, temp)
        append(&pointer_copies, Spirv_Call_Pointer_Copy {
            orig = arg_id,
            temp = temp,
            ty   = ptr_ty.base,
        })
    }
    if b.failed {
        return
    }
    for arg in fn.arguments {
        if int(arg.ty) < len(b.m.types) {
            if _, is_ptr := ir_type_get(b.m, arg.ty).inner.(Ir_Pointer_Type); is_ptr {
                spirv_use_capability(b, Cap_VariablePointers)
            }
        }
    }
    has_return := fn.result != nil
    ret_ty: Ir_Type_Handle
    if result, has_result := fn.result.?; has_result {
        ret_ty = result.ty
    }
    ret_ty_id := has_return ? spirv_type_id(b, ret_ty) : spirv_void_type_id(b)
    call_id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_FunctionCall)
    spirv_inst_word(&ctx.body, ret_ty_id)
    spirv_inst_word(&ctx.body, call_id)
    spirv_inst_word(&ctx.body, variant.spv_id)
    for id in call_args {
        spirv_inst_word(&ctx.body, id)
    }
    spirv_inst_end(&ctx.body, start)
    for copy in pointer_copies {
        value_id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Load, spirv_type_id(b, copy.ty), value_id, copy.temp)
        spirv_fctx_emit(ctx, Op_Store, copy.orig, value_id)
    }
    if result_handle, has_result := kind.result.?; has_result {
        ctx.expr_cache[result_handle] = call_id
    }
}

/*
Report whether a scalar kind is an integer type (i32, u32, i64 or u64).
*/
spirv_scalar_kind_for_int_binop :: proc(kind: Ir_Scalar_Kind) -> bool {
    // Integer binary ops accept both signednesses and widths; floats and bools
    // do not use this helper.
    return kind == .I32 || kind == .U32 || kind == .I64 || kind == .U64
}

/*
Build a Scalar_Value of the given kind from an integer payload.

Inputs:

- `kind`: Target component kind.
- `value`: Payload bits.

Returns:

- The typed literal, used for bool conversions.
*/
spirv_scalar_literal_from_int :: proc(kind: Ir_Scalar_Kind, value: u64) -> Ir_Scalar_Value {
    // Used to build typed one and zero constants when converting from bool.
    // The payload is converted numerically, not reinterpreted as bits.
    #partial switch kind {
    case .Bool:
        return value != 0
    case .I32:
        return i32(value)
    case .U32:
        return u32(value)
    case .F32:
        return f32(value)
    case .F16:
        return f16(value)
    case .I64:
        return i64(value)
    case .U64:
        return u64(value)
    case .F64:
        return f64(value)
    }
    return i32(value)
}

/*
Convert a value between scalar kinds, including booleans.

Inputs:

- `ctx`: Function context.
- `value_id`: Source value.
- `src_kind`, `dst_kind`: Component kinds.
- `shape`: Result shape.
- `result_type_id`: SPIR-V result type id.

Returns:

- The id of the converted value.

Note:

- Bool <- numeric compares against zero, numeric <- bool selects between the one and zero
  constants of the destination kind, and other pairs map onto a single SPIR-V conversion
  instruction.
*/
spirv_emit_conversion_value :: proc(
    ctx: ^Spirv_Func_Ctx,
    value_id: u32,
    src_kind: Ir_Scalar_Kind,
    dst_kind: Ir_Scalar_Kind,
    shape: Spirv_Type_Shape,
    result_type_id: u32,
) -> u32 {
    // bool <- numeric compares against zero; numeric <- bool selects between
    // the one and zero constants of the destination kind.
    // Remaining numeric pairs map onto one SPIR-V conversion instruction.
    b := ctx.b
    if src_kind == dst_kind || src_kind == .Bool && dst_kind == .Bool {
        return value_id
    }
    if dst_kind == .Bool {
        zero := spirv_splat_const_zero(b, shape, src_kind)
        op := spirv_scalar_kind_is_float(src_kind) ? Op_FUnordNotEqual : Op_INotEqual
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, op, result_type_id, id, value_id, zero)
        return id
    }
    if src_kind == .Bool {
        true_id := spirv_splat_const_id(
            b,
            shape,
            dst_kind,
            spirv_scalar_literal_from_int(dst_kind, 1),
        )
        false_id := spirv_splat_const_id(
            b,
            shape,
            dst_kind,
            spirv_scalar_literal_from_int(dst_kind, 0),
        )
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Select, result_type_id, id, value_id, true_id, false_id)
        return id
    }
    op := spirv_scalar_conversion_op(src_kind, dst_kind)
    if op == 0 {
        return value_id
    }
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, op, result_type_id, id, value_id)
    return id
}

/*
Narrow a constant scalar payload to a u32 bit pattern.

Inputs:

- `value`: The constant payload.

Returns:

- The narrowed value and true, or 0 and false for non-integer payloads.
*/
@(private = "file")
spirv_const_scalar_u32 :: proc(value: Ir_Scalar_Value) -> (u32, bool) {
    // Accepts every integer payload and narrows it to the u32 bit pattern.
    // Float, bool and unsupported payloads report failure.
    #partial switch v in value {
    case u32:
        return v, true
    case i32:
        return u32(v), true
    case u64:
        return u32(v), true
    case i64:
        return u32(v), true
    }
    return 0, false
}

/*
Return the element count of a statically sized array type.

Inputs:

- `b`: Module.
- `ty`: IR type handle.

Returns:

- The element count and true, or 0 and false for runtime-sized or non-array types.

Note:

- Override-sized arrays are resolved through the override initialiser, which may be a constant
  or a constant expression.
*/
spirv_array_static_count :: proc(b: ^Spirv_Module, ty: Ir_Type_Handle) -> (count: u32, ok: bool) {
    // Override-sized arrays resolve through the override initialiser, which
    // is either a constant or a constant expression.
    if int(ty) >= len(b.m.types) {
        return 0, false
    }
    arr, is_arr := ir_type_get(b.m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return 0, false
    }
    if c, is_const := arr.size.(Ir_Array_Const); is_const {
        return c.count, true
    }
    if o, is_override := arr.size.(Ir_Array_Override); is_override {
        if int(o.handle) < len(b.m.overrides) {
            ov := b.m.overrides[int(o.handle)]
            if cv, has := ov.init_const.?; has {
                if scalar, is_scalar := cv.(Ir_Const_Scalar); is_scalar {
                    if v, vok := spirv_const_scalar_u32(scalar.value); vok {
                        return v, true
                    }
                }
            }
            if expr, has := ov.init_expr.?; has {
                if cv, cvok := spirv_eval_const_expr(b, expr); cvok {
                    if scalar, is_scalar := cv.(Ir_Const_Scalar); is_scalar {
                        if v, vok := spirv_const_scalar_u32(scalar.value); vok {
                            return v, true
                        }
                    }
                }
            }
        }
    }
    return 0, false
}

/*
Report whether an address space uses an explicit block layout.
*/
@(private = "file")
spirv_is_layout_space :: proc(space: Ir_Address_Space) -> bool {
    // Uniform, storage and push-constant spaces use explicit block layouts;
    // other spaces use undecorated plain types.
    return space == .Uniform || space == .Storage || space == .Immediate
}

/*
Describe the pointer emitted for an expression handle.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle.
- `ptr_id`: Its id.

Returns:

- Pointer metadata, with deferred matrix fields filled in for uniform matrix pointers.
*/
spirv_derive_ptr_info :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    ptr_id: u32,
) -> Spirv_Ptr_Info {
    // Classify the pointer by address space and record the type actually
    // stored in the module for its pointee.
    b := ctx.b
    info: Spirv_Ptr_Info
    if int(handle) >= len(b.m.expressions) {
        return info
    }
    ptr_ty, is_ptr := ir_type_get(b.m, b.m.expressions[int(handle)].ty).inner.(Ir_Pointer_Type)
    if !is_ptr {
        return info
    }
    class := spirv_storage_class_for(ptr_ty.address_space)
    info.ptr_id = ptr_id
    info.class = class
    info.base_spirv_id = spirv_pointer_base_for_class(b, ptr_ty.base, class)
    if class == SC_Uniform {
        if mat, is_mat := ir_type_get(b.m, ptr_ty.base).inner.(Ir_Matrix_Type); is_mat {
            info.deferred_matrix = true
            info.mat_ty = ptr_ty.base
            info.mat_first_col = 0
            info.mat_columns = mat.columns
            info.mat_rows = mat.rows
            info.mat_scalar = mat.scalar
            info.base_spirv_id = spirv_uniform_type_id(b, ptr_ty.base)
        }
    }
    return info
}

/*
Return the cached pointer metadata for an expression, deriving it when the expression has not
been recorded yet.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle.
- `ptr_id`: Its id.
*/
spirv_ptr_info_for_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    ptr_id: u32,
) -> Spirv_Ptr_Info {
    // Return cached metadata or derive it from the pointer expression.
    if info, ok := ctx.ptr_infos[handle]; ok {
        return info
    }
    // Derive metadata when no cache entry exists yet.
    return spirv_derive_ptr_info(ctx, handle, ptr_id)
}

/*
Load a deferred uniform matrix by reading one member per column and rebuilding the matrix value.

Inputs:

- `ctx`: Function context.
- `info`: Pointer metadata of the matrix.

Returns:

- The id of the matrix value.
*/
spirv_load_uniform_matrix_value :: proc(ctx: ^Spirv_Func_Ctx, info: Spirv_Ptr_Info) -> u32 {
    // Uniform matrices are stored as one struct member per column, so the
    // value is rebuilt from per-column access chains and loads.
    b := ctx.b
    mat, is_mat := ir_type_get(b.m, info.mat_ty).inner.(Ir_Matrix_Type)
    if !is_mat {
        spirv_report_error(b, {}, "internal error: invalid deferred uniform matrix")
        return spirv_constant_null(b, info.mat_ty)
    }
    col_ty := spirv_vector_type_id(b, mat.rows, mat.scalar)
    cols := make([dynamic]u32, 0, int(mat.columns), b.allocator)
    for col in 0 ..< int(mat.columns) {
        ptr_ty := spirv_pointer_type(b, col_ty, info.class)
        ptr_id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            ptr_id,
            info.ptr_id,
            spirv_u32_constant(b, info.mat_first_col + u32(col)),
        )
        col_id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Load, col_ty, col_id, ptr_id)
        append(&cols, col_id)
    }
    id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
    spirv_inst_word(&ctx.body, spirv_type_id(b, info.mat_ty))
    spirv_inst_word(&ctx.body, id)
    for col in cols {
        spirv_inst_word(&ctx.body, col)
    }
    spirv_inst_end(&ctx.body, start)
    return id
}

/*
Convert a value loaded from the uniform block layout into the plain IR layout.

Inputs:

- `ctx`: Function context.
- `value_id`: Value in uniform layout.
- `ty`: IR type of the value.

Returns:

- The id of the plain value.

Note:

- Uniform blocks split matrices into one struct member per column, so structs and arrays are
  walked member by member with a flattened member cursor that counts matrix columns as separate
  members.
*/
spirv_convert_uniform_to_plain :: proc(
    ctx: ^Spirv_Func_Ctx,
    value_id: u32,
    ty: Ir_Type_Handle,
) -> u32 {
    // Uniform blocks split matrices into per-column members, so structs and
    // arrays are walked with a flattened member cursor.
    b := ctx.b
    if int(ty) >= len(b.m.types) {
        return value_id
    }
    if spirv_uniform_type_id(b, ty) == spirv_type_id(b, ty) {
        return value_id
    }
    #partial switch inner in ir_type_get(b.m, ty).inner {
    case Ir_Matrix_Type:
        col_ty := spirv_vector_type_id(b, inner.rows, inner.scalar)
        cols := make([dynamic]u32, 0, int(inner.columns), b.allocator)
        for col in 0 ..< int(inner.columns) {
            col_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, col_id, value_id, u32(col))
            append(&cols, col_id)
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, spirv_type_id(b, ty))
        spirv_inst_word(&ctx.body, id)
        for col in cols {
            spirv_inst_word(&ctx.body, col)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    case Ir_Struct_Type:
        comps := make([dynamic]u32, 0, len(inner.members), b.allocator)
        cursor: u32 = 0
        for member in inner.members {
            if mat, is_mat := ir_type_get(b.m, member.ty).inner.(Ir_Matrix_Type); is_mat {
                col_ty := spirv_vector_type_id(b, mat.rows, mat.scalar)
                col_ids := make([dynamic]u32, 0, int(mat.columns), b.allocator)
                for _ in 0 ..< int(mat.columns) {
                    col_id := spirv_new_id(b)
                    spirv_fctx_emit_typed(
                        ctx,
                        Op_CompositeExtract,
                        col_ty,
                        col_id,
                        value_id,
                        cursor,
                    )
                    cursor += 1
                    append(&col_ids, col_id)
                }
                mat_id := spirv_new_id(b)
                start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
                spirv_inst_word(&ctx.body, spirv_type_id(b, member.ty))
                spirv_inst_word(&ctx.body, mat_id)
                for col in col_ids {
                    spirv_inst_word(&ctx.body, col)
                }
                spirv_inst_end(&ctx.body, start)
                append(&comps, mat_id)
            } else {
                member_layout_ty := spirv_uniform_type_id(b, member.ty)
                member_id := spirv_new_id(b)
                spirv_fctx_emit_typed(
                    ctx,
                    Op_CompositeExtract,
                    member_layout_ty,
                    member_id,
                    value_id,
                    cursor,
                )
                cursor += 1
                append(&comps, spirv_convert_uniform_to_plain(ctx, member_id, member.ty))
            }
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, spirv_type_id(b, ty))
        spirv_inst_word(&ctx.body, id)
        for comp in comps {
            spirv_inst_word(&ctx.body, comp)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    case Ir_Array_Type:
        count, count_ok := spirv_array_static_count(b, ty)
        if !count_ok {
            spirv_report_unsupported(b, {}, "cannot load runtime-sized uniform array")
            return value_id
        }
        elem_layout_ty := spirv_uniform_type_id(b, inner.base)
        comps := make([dynamic]u32, 0, int(count), b.allocator)
        for i in 0 ..< int(count) {
            elem_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                elem_layout_ty,
                elem_id,
                value_id,
                u32(i),
            )
            append(&comps, spirv_convert_uniform_to_plain(ctx, elem_id, inner.base))
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, spirv_type_id(b, ty))
        spirv_inst_word(&ctx.body, id)
        for comp in comps {
            spirv_inst_word(&ctx.body, comp)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    return value_id
}

/*
Report whether an expression is a literal, a constant or a zero value.

Inputs:

- `b`: Module.
- `handle`: Expression handle.

Note:

- Constant indexes do not need the NonUniform decoration.
*/
spirv_expr_handle_is_constant :: proc(b: ^Spirv_Module, handle: Ir_Expr_Handle) -> bool {
    // Constant indexes do not need the NonUniform decoration.
    if int(handle) >= len(b.m.expressions) {
        return false
    }
    // Only literals, constants and zero values count as constant indexes.
    #partial switch _ in b.m.expressions[int(handle)].kind {
    case Ir_Expr_Literal, Ir_Expr_Constant, Ir_Expr_Zero_Value:
        return true
    }
    return false
}

/*
Lower an Access or Access_Index pointer expression to OpAccessChain.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle being compiled.
- `base_handle`: Base pointer expression.
- `has_const`, `const_index`: Constant member index of an Access.
- `index_expr`: Dynamic index expression of an Access_Index.

Returns:

- The id of the resulting pointer, or 0 on error.

Note:

- Buffer views and deferred uniform matrices are handled before the generic struct, array,
  binding array, matrix and vector cases, and the pointee type is mapped to the uniform or
  storage-buffer layout for those classes.
*/
spirv_compile_ptr_access :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    base_handle: Ir_Expr_Handle,
    has_const: bool,
    const_index: int,
    index_expr: Ir_Expr_Handle,
) -> u32 {
    b := ctx.b
    // Compile the base pointer and classify its pointer metadata.
    base_id := spirv_compile_expr(ctx, base_handle)
    if b.failed {
        return 0
    }
    base_type_expr := &b.m.expressions[int(base_handle)]
    ptr_ty, is_ptr := ir_type_get(b.m, base_type_expr.ty).inner.(Ir_Pointer_Type)
    if !is_ptr {
        spirv_report_error(b, {}, "internal error: pointer access on non-pointer expression")
        return 0
    }
    base_ir_ty := ptr_ty.base
    base_info := spirv_ptr_info_for_expr(ctx, base_handle, base_id)
    if base_info.buffer_kind == .View {
        // Buffer views lower through the view helper using byte offsets.
        return spirv_compile_buffer_view_ptr_access(
            ctx,
            handle,
            base_info,
            base_ir_ty,
            has_const,
            const_index,
            index_expr,
            b.m.expressions[int(handle)].span,
        )
    }

    // Deferred uniform matrices: accessing a column of a decomposed matrix.
    if base_info.deferred_matrix {
        mat, is_mat := ir_type_get(b.m, base_ir_ty).inner.(Ir_Matrix_Type)
        if !is_mat {
            spirv_report_error(b, {}, "internal error: deferred matrix access on non-matrix")
            return 0
        }
        col_ty := spirv_vector_type_id(b, mat.rows, mat.scalar)
        if has_const {
            col_index := u32(const_index)
            ptr_ty_id := spirv_pointer_type(b, col_ty, base_info.class)
            out := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_AccessChain,
                ptr_ty_id,
                out,
                base_info.ptr_id,
                spirv_u32_constant(b, base_info.mat_first_col + col_index),
            )
            ctx.ptr_infos[handle] = Spirv_Ptr_Info {
                ptr_id        = out,
                base_spirv_id = col_ty,
                class         = base_info.class,
            }
            return out
        }
        index_id := spirv_compile_expr(ctx, index_expr)
        if b.failed {
            return 0
        }
        mat_value := spirv_load_uniform_matrix_value(ctx, base_info)
        tmp := spirv_temp_var(ctx, base_ir_ty, "__mat_col")
        spirv_fctx_emit(ctx, Op_Store, tmp, mat_value)
        ptr_ty_id := spirv_pointer_type(b, col_ty, SC_Function)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, tmp, index_id)
        ctx.ptr_infos[handle] = Spirv_Ptr_Info {
            ptr_id        = out,
            base_spirv_id = col_ty,
            class         = SC_Function,
        }
        return out
    }

    // Materialize the constant or runtime index, then dispatch on the pointee.
    index_id: u32
    if has_const {
        index_id = spirv_u32_constant(b, u32(const_index))
    } else {
        index_id = spirv_compile_expr(ctx, index_expr)
        if b.failed {
            return 0
        }
    }

    #partial switch base_inner in ir_type_get(b.m, base_ir_ty).inner {
    case Ir_Struct_Type:
        // Struct member access needs a constant member index.
        if !has_const {
            spirv_report_unsupported(
                b,
                {},
                "dynamic struct member access is not supported in SPIR-V",
            )
            return 0
        }
        member_index := const_index
        if member_index < 0 || member_index >= len(base_inner.members) {
            spirv_report_error(b, {}, "struct member index out of range")
            return 0
        }
        member := base_inner.members[member_index]
        if base_info.class == SC_Uniform {
            if mat, is_mat := ir_type_get(b.m, member.ty).inner.(Ir_Matrix_Type); is_mat {
                col_start, _, col_ok := spirv_uniform_struct_member_column_start(
                    b,
                    base_ir_ty,
                    member_index,
                )
                if !col_ok {
                    spirv_report_error(
                        b,
                        {},
                        "internal error: uniform matrix member mapping failed",
                    )
                    return 0
                }
                ctx.ptr_infos[handle] = Spirv_Ptr_Info {
                    ptr_id          = base_info.ptr_id,
                    base_spirv_id   = base_info.base_spirv_id,
                    class           = base_info.class,
                    deferred_matrix = true,
                    mat_ty          = member.ty,
                    mat_first_col   = col_start,
                    mat_columns     = mat.columns,
                    mat_rows        = mat.rows,
                    mat_scalar      = mat.scalar,
                }
                return base_info.ptr_id
            }
        }
        mapped_index := u32(member_index)
        actual_member_ty: u32
        if base_info.class == SC_Uniform {
            mapped_index, _ = spirv_uniform_struct_member_index(b, base_ir_ty, member_index)
            actual_member_ty = spirv_uniform_type_id(b, member.ty)
        } else if base_info.class == SC_StorageBuffer || base_info.class == SC_PushConstant {
            actual_member_ty = spirv_layout_type_id(b, member.ty)
        } else {
            actual_member_ty = spirv_type_id(b, member.ty)
        }
        ptr_ty_id := spirv_pointer_type(b, actual_member_ty, base_info.class)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty_id,
            out,
            base_info.ptr_id,
            spirv_u32_constant(b, mapped_index),
        )
        ctx.ptr_infos[handle] = Spirv_Ptr_Info {
            ptr_id        = out,
            base_spirv_id = actual_member_ty,
            class         = base_info.class,
        }
        return out
    case Ir_Array_Type:
        elem_ty := base_inner.base
        actual_elem_ty: u32
        if base_info.class == SC_Uniform {
            actual_elem_ty = spirv_uniform_type_id(b, elem_ty)
        } else if base_info.class == SC_StorageBuffer || base_info.class == SC_PushConstant {
            actual_elem_ty = spirv_layout_type_id(b, elem_ty)
        } else {
            actual_elem_ty = spirv_type_id(b, elem_ty)
        }
        ptr_ty_id := spirv_pointer_type(b, actual_elem_ty, base_info.class)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, base_info.ptr_id, index_id)
        elem_info := Spirv_Ptr_Info {
            ptr_id        = out,
            base_spirv_id = actual_elem_ty,
            class         = base_info.class,
        }
        if base_info.class == SC_Uniform {
            if mat, is_mat := ir_type_get(b.m, elem_ty).inner.(Ir_Matrix_Type); is_mat {
                elem_info.deferred_matrix = true
                elem_info.mat_ty = elem_ty
                elem_info.mat_first_col = 0
                elem_info.mat_columns = mat.columns
                elem_info.mat_rows = mat.rows
                elem_info.mat_scalar = mat.scalar
            }
        }
        ctx.ptr_infos[handle] = elem_info
        return out
    case Ir_Binding_Array_Type:
        elem_ty := base_inner.base
        actual_elem_ty := spirv_layout_type_id(b, elem_ty)
        ptr_ty_id := spirv_pointer_type(b, actual_elem_ty, base_info.class)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, base_info.ptr_id, index_id)
        ctx.ptr_infos[handle] = Spirv_Ptr_Info {
            ptr_id        = out,
            base_spirv_id = actual_elem_ty,
            class         = base_info.class,
        }
        if !has_const && !spirv_expr_handle_is_constant(b, index_expr) {
            spirv_decorate(b, out, Dec_NonUniform)
        }
        return out
    case Ir_Matrix_Type:
        col_ty := spirv_vector_type_id(b, base_inner.rows, base_inner.scalar)
        ptr_ty_id := spirv_pointer_type(b, col_ty, base_info.class)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, base_info.ptr_id, index_id)
        ctx.ptr_infos[handle] = Spirv_Ptr_Info {
            ptr_id        = out,
            base_spirv_id = col_ty,
            class         = base_info.class,
        }
        return out
    case Ir_Vector_Type:
        scalar_id := spirv_scalar_type_id(b, base_inner.scalar)
        ptr_ty_id := spirv_pointer_type(b, scalar_id, base_info.class)
        out := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, base_info.ptr_id, index_id)
        ctx.ptr_infos[handle] = Spirv_Ptr_Info {
            ptr_id        = out,
            base_spirv_id = scalar_id,
            class         = base_info.class,
        }
        return out
    }
    // Any other pointee type cannot be addressed in logical SPIR-V.
    spirv_report_unsupported(b, {}, "unsupported pointer access in SPIR-V backend")
    return 0
}

/*
Convert a value from the storage-buffer layout into the plain IR layout.

Inputs:

- `ctx`: Function context.
- `value_id`: Value in buffer layout.
- `ty`: IR type of the value.

Returns:

- The id of the plain value.

Note:

- Only aggregates differ between the two layouts; matrices and scalars share one SPIR-V type and
  pass through unchanged.
*/
spirv_convert_layout_to_plain :: proc(
    ctx: ^Spirv_Func_Ctx,
    value_id: u32,
    ty: Ir_Type_Handle,
) -> u32 {
    // Only aggregates change SPIR-V type between the layouts, so matrices and
    // scalars pass through untouched.
    b := ctx.b
    layout_id := spirv_layout_type_id(b, ty)
    plain_id := spirv_type_id(b, ty)
    if layout_id == plain_id {
        return value_id
    }
    #partial switch inner in ir_type_get(b.m, ty).inner {
    case Ir_Struct_Type:
        comps := make([dynamic]u32, 0, len(inner.members), b.allocator)
        for member, i in inner.members {
            layout_member_ty := spirv_layout_type_id(b, member.ty)
            extract_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                layout_member_ty,
                extract_id,
                value_id,
                u32(i),
            )
            append(&comps, spirv_convert_layout_to_plain(ctx, extract_id, member.ty))
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, plain_id)
        spirv_inst_word(&ctx.body, id)
        for c in comps {
            spirv_inst_word(&ctx.body, c)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    case Ir_Array_Type:
        count, count_ok := spirv_array_static_count(b, ty)
        if !count_ok {
            spirv_report_unsupported(b, {}, "cannot convert runtime-sized array from buffer layout")
            return value_id
        }
        layout_elem_ty := spirv_layout_type_id(b, inner.base)
        comps := make([dynamic]u32, 0, int(count), b.allocator)
        for i in 0 ..< int(count) {
            extract_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                layout_elem_ty,
                extract_id,
                value_id,
                u32(i),
            )
            append(&comps, spirv_convert_layout_to_plain(ctx, extract_id, inner.base))
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, plain_id)
        spirv_inst_word(&ctx.body, id)
        for c in comps {
            spirv_inst_word(&ctx.body, c)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    return value_id
}

/*
Convert a plain value into the storage-buffer layout.

Inputs:

- `ctx`: Function context.
- `value_id`: Plain value.
- `ty`: IR type of the value.

Returns:

- The id of the value in buffer layout.
- The mirror of spirv_convert_layout_to_plain.
*/
spirv_convert_plain_to_layout :: proc(
    ctx: ^Spirv_Func_Ctx,
    value_id: u32,
    ty: Ir_Type_Handle,
) -> u32 {
    // Mirror of spirv_convert_layout_to_plain: aggregates are re-wrapped in the
    // storage-buffer layout types.
    b := ctx.b
    layout_id := spirv_layout_type_id(b, ty)
    plain_id := spirv_type_id(b, ty)
    if layout_id == plain_id {
        return value_id
    }
    #partial switch inner in ir_type_get(b.m, ty).inner {
    case Ir_Struct_Type:
        comps := make([dynamic]u32, 0, len(inner.members), b.allocator)
        for member, i in inner.members {
            plain_member_ty := spirv_type_id(b, member.ty)
            extract_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                plain_member_ty,
                extract_id,
                value_id,
                u32(i),
            )
            append(&comps, spirv_convert_plain_to_layout(ctx, extract_id, member.ty))
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, layout_id)
        spirv_inst_word(&ctx.body, id)
        for c in comps {
            spirv_inst_word(&ctx.body, c)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    case Ir_Array_Type:
        count, count_ok := spirv_array_static_count(b, ty)
        if !count_ok {
            spirv_report_unsupported(b, {}, "cannot convert runtime-sized array to buffer layout")
            return value_id
        }
        plain_elem_ty := spirv_type_id(b, inner.base)
        comps := make([dynamic]u32, 0, int(count), b.allocator)
        for i in 0 ..< int(count) {
            extract_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                plain_elem_ty,
                extract_id,
                value_id,
                u32(i),
            )
            append(&comps, spirv_convert_plain_to_layout(ctx, extract_id, inner.base))
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, layout_id)
        spirv_inst_word(&ctx.body, id)
        for c in comps {
            spirv_inst_word(&ctx.body, c)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    return value_id
}

/*
Lower one IR expression to a value id.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle.

Returns:

- The id of the produced value.

Note:

- Results are memoized in `ctx.expr_cache` so an expression is compiled once per
  branch attempt, and pointer expressions also record their `Spirv_Ptr_Info`.
  Entry point arguments, locals and globals resolve to pointers or values
  depending on their address space, with uniform matrices decomposed into
  columns and buffer bindings tracked as roots or views.
*/
spirv_compile_expr :: proc(ctx: ^Spirv_Func_Ctx, handle: Ir_Expr_Handle) -> u32 {
    b := ctx.b
    if int(handle) >= len(b.m.expressions) {
        spirv_report_error(b, {}, "expression handle out of range in SPIR-V backend")
        return spirv_u32_constant(b, 0)
    }
    if id, ok := ctx.expr_cache[handle]; ok {
        return id
    }
    e := &b.m.expressions[int(handle)]
    id: u32
    #partial switch kind in e.kind {
    case Ir_Expr_Literal:
        id = spirv_literal_constant_id(b, e.ty, kind.value)
    case Ir_Expr_Zero_Value:
        id = spirv_constant_null(b, e.ty)
    case Ir_Expr_Constant:
        id = spirv_module_constant_id(b, kind.constant)
    case Ir_Expr_Override:
        id = spirv_override_value_id(b, kind.handle)
    case Ir_Expr_Global_Reference:
        g := b.m.globals[int(kind.global)]
        if g.address_space == .Handle {
            if int(g.ty) < len(b.m.types) {
                if _, is_binding_array := ir_type_get(b.m, g.ty).inner.(Ir_Binding_Array_Type);
                   is_binding_array {
                    spirv_report_unsupported(
                        b,
                        e.span,
                        "binding array must be indexed before use in SPIR-V",
                    )
                    return 0
                }
            }
            var_id := spirv_global_variable_id(b, kind.global)
            id = spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Load, spirv_type_id(b, e.ty), id, var_id)
        } else {
            id = spirv_global_pointer_id(b, ctx, handle, kind.global)
            class := spirv_storage_class_for(g.address_space)
            is_buffer := false
            if int(g.ty) < len(b.m.types) {
                _, is_buffer = ir_type_get(b.m, g.ty).inner.(Ir_Buffer_Type)
            }
            actual_base: u32
            if is_buffer && (g.address_space == .Uniform || g.address_space == .Storage) {
                actual_base = spirv_buffer_block_type_id(b)
            } else {
                #partial switch g.address_space {
                case .Uniform:
                    actual_base = spirv_uniform_type_id(b, g.ty)
                case .Storage, .Immediate:
                    actual_base = spirv_layout_type_id(b, g.ty)
                case:
                    actual_base = spirv_type_id(b, g.ty)
                }
            }
            info := Spirv_Ptr_Info {
                ptr_id        = id,
                base_spirv_id = actual_base,
                class         = class,
                memory_object = !b.global_wrapped[kind.global],
            }
            if is_buffer &&
               (g.address_space == .Uniform ||
                       g.address_space == .Storage ||
                       g.address_space == .Work_Group) {
                info.buffer_kind = .Root
                info.buffer_root_ptr = id
                info.buffer_root_class = class
                info.buffer_root_is_struct =
                    g.address_space == .Uniform || g.address_space == .Storage
                info.buffer_root_ty = g.ty
                info.buffer_pointee_ty = g.ty
                info.buffer_has_root_global = true
                info.buffer_root_global = kind.global
            }
            if g.address_space == .Uniform && !is_buffer {
                if mat, is_mat := ir_type_get(b.m, g.ty).inner.(Ir_Matrix_Type); is_mat {
                    info.deferred_matrix = true
                    info.memory_object = false
                    info.mat_ty = g.ty
                    info.mat_first_col = 0
                    info.mat_columns = mat.columns
                    info.mat_rows = mat.rows
                    info.mat_scalar = mat.scalar
                }
            }
            ctx.ptr_infos[handle] = info
        }
    case Ir_Expr_Local_Variable:
        if int(kind.local) < len(ctx.local_ptrs) {
            id = ctx.local_ptrs[kind.local]
            if int(kind.local) < len(b.m.locals) {
                local_info := b.m.locals[int(kind.local)]
                ctx.ptr_infos[handle] = Spirv_Ptr_Info {
                    ptr_id        = id,
                    base_spirv_id = spirv_type_id(b, local_info.ty),
                    class         = SC_Function,
                    memory_object = true,
                }
            }
        } else {
            spirv_report_error(b, e.span, "invalid local variable handle")
            id = spirv_u32_constant(b, 0)
        }
    case Ir_Expr_Function_Argument:
        if int(kind.index) < len(ctx.arg_values) {
            id = ctx.arg_values[int(kind.index)]
            if !ctx.is_entry && int(kind.index) < len(ctx.fn.arguments) {
                arg := ctx.fn.arguments[int(kind.index)]
                handled := false
                if ctx.uses_variant && int(kind.index) < len(ctx.variant_args) {
                    varg := ctx.variant_args[int(kind.index)]
                    if ptr_ty, is_ptr := ir_type_get(b.m, arg.ty).inner.(Ir_Pointer_Type); is_ptr {
                        class := spirv_storage_class_for(ptr_ty.address_space)
                        switch varg.kind {
                        case .Buffer_Root:
                            root_var := spirv_global_variable_id(b, varg.root_global)
                            base_id := spirv_pointer_base_for_class(b, ptr_ty.base, class)
                            root_ty := ptr_ty.base
                            if int(varg.root_global) < len(b.m.globals) {
                                g_ty := b.m.globals[int(varg.root_global)].ty
                                if int(g_ty) < len(b.m.types) {
                                    if _, is_buf := ir_type_get(b.m, g_ty).inner.(Ir_Buffer_Type);
                                       is_buf {
                                        root_ty = g_ty
                                    }
                                }
                            }
                            info := Spirv_Ptr_Info {
                                ptr_id                 = root_var,
                                base_spirv_id          = base_id,
                                class                  = class,
                                memory_object          = true,
                                buffer_kind            = .Root,
                                buffer_root_ptr        = root_var,
                                buffer_root_class      = class,
                                buffer_root_is_struct  = class ==
                                    SC_StorageBuffer || class == SC_Uniform,
                                buffer_root_ty         = root_ty,
                                buffer_pointee_ty      = ptr_ty.base,
                                buffer_has_root_global = true,
                                buffer_root_global     = varg.root_global,
                            }
                            ctx.ptr_infos[handle] = info
                            id = root_var
                            handled = true
                        case .View:
                            ids := ctx.view_arg_ids[int(kind.index)]
                            root_var := spirv_global_variable_id(b, varg.root_global)
                            info := Spirv_Ptr_Info {
                                ptr_id                 = 0,
                                base_spirv_id          = 0,
                                class                  = class,
                                memory_object          = false,
                                buffer_kind            = .View,
                                buffer_root_ptr        = root_var,
                                buffer_root_class      = class,
                                buffer_root_is_struct  = class ==
                                    SC_StorageBuffer || class == SC_Uniform,
                                buffer_root_len        = ids[3],
                                buffer_offset          = ids[0],
                                buffer_local_offset    = ids[1],
                                buffer_view_size       = ids[2],
                                buffer_has_size        = varg.has_size,
                                buffer_pointee_ty      = ptr_ty.base,
                                buffer_has_root_global = true,
                                buffer_root_global     = varg.root_global,
                            }
                            ctx.ptr_infos[handle] = info
                            id = 0
                            handled = true
                        case .Normal:
                        }
                    }
                }
                if !handled {
                    if ptr_ty, is_ptr := ir_type_get(b.m, arg.ty).inner.(Ir_Pointer_Type); is_ptr {
                        param_kind := spirv_pointer_param_kind(b, ptr_ty)
                        class: u32
                        base_id: u32
                        switch param_kind {
                        case .Copy_In_Function:
                            class = SC_Function
                            base_id = spirv_type_id(b, ptr_ty.base)
                        case .Normal:
                            class = spirv_storage_class_for(ptr_ty.address_space)
                            base_id = spirv_pointer_base_for_class(b, ptr_ty.base, class)
                        }
                        info := Spirv_Ptr_Info {
                            ptr_id        = id,
                            base_spirv_id = base_id,
                            class         = class,
                            memory_object = true,
                        }
                        if class == SC_Uniform {
                            if mat, is_mat := ir_type_get(b.m, ptr_ty.base).inner.(Ir_Matrix_Type);
                               is_mat {
                                info.deferred_matrix = true
                                info.mat_ty = ptr_ty.base
                                info.mat_first_col = 0
                                info.mat_columns = mat.columns
                                info.mat_rows = mat.rows
                                info.mat_scalar = mat.scalar
                            }
                        }
                        ctx.ptr_infos[handle] = info
                    }
                }
            }
        } else {
            spirv_report_error(b, e.span, "invalid function argument index")
            id = spirv_u32_constant(b, 0)
        }
    case Ir_Expr_Load:
        ptr_id := spirv_compile_expr(ctx, kind.pointer)
        if b.failed {
            return 0
        }
        info := spirv_ptr_info_for_expr(ctx, kind.pointer, ptr_id)
        loaded_ty := e.ty
        if info.buffer_kind == .View {
            id = spirv_buffer_view_load(ctx, info, loaded_ty, e.span)
        } else if info.deferred_matrix {
            id = spirv_load_uniform_matrix_value(ctx, info)
        } else {
            raw_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Load, info.base_spirv_id, raw_id, ptr_id)
            if info.class == SC_Uniform {
                if info.base_spirv_id != spirv_type_id(b, loaded_ty) {
                    id = spirv_convert_uniform_to_plain(ctx, raw_id, loaded_ty)
                } else {
                    id = raw_id
                }
            } else if info.class == SC_StorageBuffer || info.class == SC_PushConstant {
                if info.base_spirv_id != spirv_type_id(b, loaded_ty) {
                    id = spirv_convert_layout_to_plain(ctx, raw_id, loaded_ty)
                } else {
                    id = raw_id
                }
            } else {
                id = raw_id
            }
        }
    case Ir_Expr_Access:
        id = spirv_compile_ptr_access(ctx, handle, kind.base, true, int(kind.index), 0)
    case Ir_Expr_Access_Index:
        id = spirv_compile_ptr_access(ctx, handle, kind.base, false, 0, kind.index)
    case Ir_Expr_Access_Value:
        base_id := spirv_compile_expr(ctx, kind.base)
        id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_CompositeExtract,
            spirv_type_id(b, e.ty),
            id,
            base_id,
            kind.index,
        )
    case Ir_Expr_Access_Index_Value:
        base_expr := &b.m.expressions[int(kind.base)]
        if int(base_expr.ty) < len(b.m.types) {
            if _, is_binding_array := ir_type_get(b.m, base_expr.ty).inner.(Ir_Binding_Array_Type);
               is_binding_array {
                id = spirv_compile_binding_array_index_value_expr(ctx, handle, kind, e.ty)
                break
            }
        }
        base_id := spirv_compile_expr(ctx, kind.base)
        idx_id := spirv_compile_expr(ctx, kind.index)
        base := &b.m.expressions[int(kind.base)]
        base_shape, shape_ok := spirv_get_type_shape(b, base.ty)
        if shape_ok && base_shape.kind == .Vector {
            id = spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_VectorExtractDynamic,
                spirv_type_id(b, e.ty),
                id,
                base_id,
                idx_id,
            )
        } else {
            // Dynamic indexing of arrays/matrices by value: spill to a
            // temporary function variable, then access-chain and load.
            tmp := spirv_temp_var(ctx, base.ty)
            spirv_fctx_emit(ctx, Op_Store, tmp, base_id)
            ptr_ty_id := spirv_pointer_type_for(b, e.ty, SC_Function)
            ptr_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, ptr_id, tmp, idx_id)
            id = spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_Load, spirv_type_id(b, e.ty), id, ptr_id)
        }
    case Ir_Expr_Swizzle:
        base_id := spirv_compile_expr(ctx, kind.base)
        if kind.size == 1 {
            id = spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                spirv_type_id(b, e.ty),
                id,
                base_id,
                u32(kind.components[0]),
            )
        } else {
            id = spirv_new_id(b)
            start := spirv_inst_begin(&ctx.body, Op_VectorShuffle)
            spirv_inst_word(&ctx.body, spirv_type_id(b, e.ty))
            spirv_inst_word(&ctx.body, id)
            spirv_inst_word(&ctx.body, base_id)
            spirv_inst_word(&ctx.body, base_id)
            for i in 0 ..< int(kind.size) {
                spirv_inst_word(&ctx.body, u32(kind.components[i]))
            }
            spirv_inst_end(&ctx.body, start)
        }
    case Ir_Expr_Splat:
        value_id := spirv_compile_expr(ctx, kind.value)
        id = spirv_new_id(b)
        result_shape, shape_ok := spirv_get_type_shape(b, e.ty)
        if shape_ok && result_shape.kind == .Vector {
            ty_id := spirv_type_id(b, e.ty)
            start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
            spirv_inst_word(&ctx.body, ty_id)
            spirv_inst_word(&ctx.body, id)
            for _ in 0 ..< int(result_shape.size) {
                spirv_inst_word(&ctx.body, value_id)
            }
            spirv_inst_end(&ctx.body, start)
        } else {
            id = value_id
        }
    case Ir_Expr_Compose:
        id = spirv_compile_compose_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Unary:
        operand_id := spirv_compile_expr(ctx, kind.operand)
        shape, shape_ok := spirv_get_type_shape(b, e.ty)
        if kind.op == .Negate && shape_ok && shape.kind == .Matrix {
            col_ty := spirv_vector_type_id(b, shape.rows, shape.scalar)
            op := spirv_scalar_kind_is_float(shape.scalar) ? Op_FNegate : Op_SNegate
            cols := make([dynamic]u32, 0, int(shape.columns), b.allocator)
            for c in 0 ..< int(shape.columns) {
                col_id := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, col_id, operand_id, u32(c))
                neg_id := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, op, col_ty, neg_id, col_id)
                append(&cols, neg_id)
            }
            id = spirv_new_id(b)
            start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
            spirv_inst_word(&ctx.body, spirv_type_id(b, e.ty))
            spirv_inst_word(&ctx.body, id)
            for c in cols {
                spirv_inst_word(&ctx.body, c)
            }
            spirv_inst_end(&ctx.body, start)
        } else {
            op: u32
            #partial switch kind.op {
            case .Negate:
                if shape_ok && spirv_scalar_kind_is_float(shape.scalar) {
                    op = Op_FNegate
                } else {
                    op = Op_SNegate
                }
            case .Logical_Not:
                op = Op_LogicalNot
            case .Bitwise_Not:
                op = Op_Not
            }
            id = spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, op, spirv_type_id(b, e.ty), id, operand_id)
        }
    case Ir_Expr_Binary:
        id = spirv_compile_binary_expr(ctx, handle, kind)
    case Ir_Expr_Select:
        cond_expr := &b.m.expressions[int(kind.condition)]
        cond_shape, cond_shape_ok := spirv_get_type_shape(b, cond_expr.ty)
        result_shape, result_shape_ok := spirv_get_type_shape(b, e.ty)
        cond_id := spirv_compile_expr(ctx, kind.condition)
        accept_id := spirv_compile_expr(ctx, kind.accept)
        reject_id := spirv_compile_expr(ctx, kind.reject)
        if result_shape_ok &&
           result_shape.kind == .Vector &&
           cond_shape_ok &&
           cond_shape.kind == .Scalar {
            // SPIR-V requires the condition vector size to match the result
            // vector; splat a scalar condition.
            cond_ty := spirv_vector_type_id(b, result_shape.size, .Bool)
            splat_id := spirv_new_id(b)
            start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
            spirv_inst_word(&ctx.body, cond_ty)
            spirv_inst_word(&ctx.body, splat_id)
            for _ in 0 ..< int(result_shape.size) {
                spirv_inst_word(&ctx.body, cond_id)
            }
            spirv_inst_end(&ctx.body, start)
            cond_id = splat_id
        }
        id = spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_Select,
            spirv_type_id(b, e.ty),
            id,
            cond_id,
            accept_id,
            reject_id,
        )
    case Ir_Expr_Call_Result:
        if cached, ok := ctx.expr_cache[handle]; ok {
            id = cached
        } else {
            spirv_report_error(b, e.span, "call result used before call statement")
            id = spirv_constant_null(b, e.ty)
        }
    case Ir_Expr_Math:
        id = spirv_compile_math_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Relational:
        arg_id := spirv_compile_expr(ctx, kind.argument)
        id = spirv_new_id(b)
        op := kind.fun == .All ? Op_All : Op_Any
        spirv_fctx_emit_typed(ctx, op, spirv_type_id(b, e.ty), id, arg_id)
    case Ir_Expr_Derivative:
        arg_id := spirv_compile_expr(ctx, kind.expr)
        op: u32
        #partial switch kind.axis {
        case .X:
            #partial switch kind.control {
            case .Fine:
                op = Op_DPdxFine
                spirv_use_capability(b, Cap_DerivativeControl)
            case .Coarse:
                op = Op_DPdxCoarse
                spirv_use_capability(b, Cap_DerivativeControl)
            case .None:
                op = Op_DPdx
            }
        case .Y:
            #partial switch kind.control {
            case .Fine:
                op = Op_DPdyFine
                spirv_use_capability(b, Cap_DerivativeControl)
            case .Coarse:
                op = Op_DPdyCoarse
                spirv_use_capability(b, Cap_DerivativeControl)
            case .None:
                op = Op_DPdy
            }
        case .Width:
            #partial switch kind.control {
            case .Fine:
                op = Op_FwidthFine
                spirv_use_capability(b, Cap_DerivativeControl)
            case .Coarse:
                op = Op_FwidthCoarse
                spirv_use_capability(b, Cap_DerivativeControl)
            case .None:
                op = Op_Fwidth
            }
        }
        id = spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, op, spirv_type_id(b, e.ty), id, arg_id)
    case Ir_Expr_As:
        id = spirv_compile_as_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Bitcast:
        arg_id := spirv_compile_expr(ctx, kind.expr)
        id = spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Bitcast, spirv_type_id(b, e.ty), id, arg_id)
    case Ir_Expr_Array_Length:
        id = spirv_compile_array_length_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Image_Sample:
        id = spirv_compile_image_sample_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Image_Load:
        id = spirv_compile_image_load_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Image_Query:
        id = spirv_compile_image_query_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Atomic_Result:
        if cached, ok := ctx.expr_cache[handle]; ok {
            id = cached
        } else {
            spirv_report_error(b, e.span, "atomic result used before atomic statement")
            id = spirv_constant_null(b, e.ty)
        }
    case Ir_Expr_Workgroup_Uniform_Load:
        id = spirv_compile_workgroup_uniform_load_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Image_Gather:
        id = spirv_compile_image_gather_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Subgroup_Collective:
        id = spirv_compile_subgroup_collective_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Subgroup_Ballot:
        id = spirv_compile_subgroup_ballot_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Subgroup_Elect:
        id = spirv_compile_subgroup_elect_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Subgroup_Gather:
        id = spirv_compile_subgroup_gather_expr(ctx, handle, kind, e.ty)
    case Ir_Expr_Cooperative_Load:
        id = spirv_compile_cooperative_load_expr(ctx, kind, e.ty)
    case Ir_Expr_Cooperative_Multiply_Add:
        id = spirv_compile_cooperative_multiply_add_expr(ctx, kind, e.ty)
    case Ir_Expr_Ray_Query_Result:
        if cached, ok := ctx.expr_cache[handle]; ok {
            id = cached
        } else {
            spirv_report_error(b, e.span, "ray query result used before proceed statement")
            id = spirv_constant_null(b, e.ty)
        }
    case Ir_Expr_Ray_Query_Get_Intersection:
        id = spirv_compile_ray_query_get_intersection_expr(ctx, kind, e.ty)
    case Ir_Expr_Hit_Object_Query:
        id = spirv_compile_hit_object_query_expr(ctx, kind, e.ty)
    case Ir_Expr_Buffer_View:
        id = spirv_compile_buffer_view_expr(ctx, handle, kind.buffer, kind.offset, 0, false, e.ty)
    case Ir_Expr_Buffer_Array_View:
        id = spirv_compile_buffer_view_expr(
            ctx,
            handle,
            kind.buffer,
            kind.offset,
            kind.size,
            true,
            e.ty,
        )
    case Ir_Expr_Buffer_Length:
        id = spirv_compile_buffer_length_expr(ctx, kind.buffer, e.ty)
    }
    if !b.failed {
        ctx.expr_cache[handle] = id
    }
    return id
}

/*
Lower a dynamic index into a module-scope binding array.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Index value node.
- `result_ty`: IR type of the element.

Returns:

- The id of the loaded element, or 0 when the base is not a binding array.

Note:

- The load is decorated NonUniform unless the index is a constant expression.
*/
spirv_compile_binding_array_index_value_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Access_Index_Value,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // Binding arrays are only indexable at module scope; the element is
    // loaded through a UniformConstant pointer.
    b := ctx.b
    base_expr := &b.m.expressions[int(kind.base)]
    gref, is_global := base_expr.kind.(Ir_Expr_Global_Reference)
    if !is_global {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "binding array indexing requires a module-scope binding array",
        )
        return 0
    }
    g := b.m.globals[int(gref.global)]
    ba, is_ba := ir_type_get(b.m, g.ty).inner.(Ir_Binding_Array_Type)
    if !is_ba {
        spirv_report_unsupported(b, b.m.expressions[int(handle)].span, "invalid binding array base")
        return 0
    }
    _ = ba
    base_id := spirv_type_id(b, result_ty)
    var_id := spirv_global_variable_id(b, gref.global)
    index_id := spirv_compile_expr(ctx, kind.index)
    if b.failed {
        return 0
    }
    ptr_ty_id := spirv_pointer_type(b, base_id, SC_UniformConstant)
    ptr_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, ptr_id, var_id, index_id)
    loaded := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, base_id, loaded, ptr_id)
    if !spirv_expr_handle_is_constant(b, kind.index) {
        spirv_decorate(b, loaded, Dec_NonUniform)
    }
    return loaded
}

/*
Lower a WGSL value constructor (compose) for vectors, matrices and aggregates.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Compose node with its components.
- `result_ty`: Result type.

Returns:

- The id of the constructed value.

Note:

- Vector components may themselves be vectors, in which case their lanes are extracted; matrix
  components may be flattened scalars or column vectors, and any other component count is
  rejected as unsupported.
*/
spirv_compile_compose_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Compose,
    result_ty: Ir_Type_Handle,
) -> u32 {
    b := ctx.b
    if b.failed {
        return 0
    }
    shape, shape_ok := spirv_get_type_shape(b, result_ty)
    if !shape_ok {
        // Struct/array/other aggregate. Compile all operands before starting
        // the instruction so emitted sub-instructions are not interleaved.
        comp_ids := make([dynamic]u32, 0, len(kind.components), b.allocator)
        for comp in kind.components {
            append(&comp_ids, spirv_compile_expr(ctx, comp))
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, spirv_type_id(b, result_ty))
        spirv_inst_word(&ctx.body, id)
        for comp_id in comp_ids {
            spirv_inst_word(&ctx.body, comp_id)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    if shape.kind == .Vector {
        lanes := make([dynamic]u32, 0, int(shape.size), b.allocator)
        if len(kind.components) == int(shape.size) {
            for comp in kind.components {
                append(&lanes, spirv_compile_expr(ctx, comp))
            }
        } else {
            // Components may themselves be vectors; collect their lanes.
            for comp in kind.components {
                comp_expr := &b.m.expressions[int(comp)]
                comp_shape, comp_ok := spirv_get_type_shape(b, comp_expr.ty)
                comp_id := spirv_compile_expr(ctx, comp)
                if comp_ok && comp_shape.kind == .Vector {
                    for lane in 0 ..< int(comp_shape.size) {
                        lane_id := spirv_new_id(b)
                        lane_ty := spirv_scalar_type_id(b, comp_shape.scalar)
                        spirv_fctx_emit_typed(
                            ctx,
                            Op_CompositeExtract,
                            lane_ty,
                            lane_id,
                            comp_id,
                            u32(lane),
                        )
                        append(&lanes, lane_id)
                    }
                } else {
                    append(&lanes, comp_id)
                }
            }
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, spirv_type_id(b, result_ty))
        spirv_inst_word(&ctx.body, id)
        for lane_id in lanes {
            spirv_inst_word(&ctx.body, lane_id)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    if shape.kind == .Matrix {
        col_ty := spirv_vector_type_id(b, shape.rows, shape.scalar)
        cols := make([dynamic]u32, 0, int(shape.columns), b.allocator)
        if len(kind.components) == int(shape.columns) * int(shape.rows) {
            // Flattened scalar components: spirv_compile all scalars first.
            scalar_ids := make([dynamic]u32, 0, len(kind.components), b.allocator)
            for comp in kind.components {
                append(&scalar_ids, spirv_compile_expr(ctx, comp))
            }
            for c in 0 ..< int(shape.columns) {
                col_id := spirv_new_id(b)
                start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
                spirv_inst_word(&ctx.body, col_ty)
                spirv_inst_word(&ctx.body, col_id)
                for r in 0 ..< int(shape.rows) {
                    spirv_inst_word(&ctx.body, scalar_ids[c * int(shape.rows) + r])
                }
                spirv_inst_end(&ctx.body, start)
                append(&cols, col_id)
            }
        } else if len(kind.components) == int(shape.columns) {
            for comp in kind.components {
                append(&cols, spirv_compile_expr(ctx, comp))
            }
        } else {
            spirv_report_unsupported(
                b,
                b.m.expressions[int(handle)].span,
                "invalid matrix compose in SPIR-V backend",
            )
            return spirv_constant_null(b, result_ty)
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, spirv_type_id(b, result_ty))
        spirv_inst_word(&ctx.body, id)
        for c in cols {
            spirv_inst_word(&ctx.body, c)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    return spirv_constant_null(b, result_ty)
}

/*
Lower an 'as' conversion expression.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle (unused).
- `kind`: Conversion node.
- `result_ty`: IR type of the result.

Returns:

- The id of the converted value.

Note:

- Identity conversions return the operand unchanged; scalars, vectors and matrices of matching
  shape are converted element-wise by spirv_emit_conversion_value.
*/
spirv_compile_as_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_As,
    result_ty: Ir_Type_Handle,
) -> u32 {
    b := ctx.b
    if b.failed {
        return 0
    }
    operand := &b.m.expressions[int(kind.expr)]
    operand_id := spirv_compile_expr(ctx, kind.expr)
    src_shape, src_ok := spirv_get_type_shape(b, operand.ty)
    dst_shape, dst_ok := spirv_get_type_shape(b, result_ty)
    if !src_ok || !dst_ok {
        // Composite conversions are either identity or elementwise handled
        // below.
        return operand_id
    }
    if src_shape.scalar == dst_shape.scalar &&
       src_shape.kind == dst_shape.kind &&
       src_shape.size == dst_shape.size &&
       src_shape.columns == dst_shape.columns &&
       src_shape.rows == dst_shape.rows {
        return operand_id
    }
    if src_shape.kind == .Scalar && dst_shape.kind == .Scalar {
        return spirv_emit_conversion_value(
            ctx,
            operand_id,
            src_shape.scalar,
            dst_shape.scalar,
            dst_shape,
            spirv_type_id(b, result_ty),
        )
    }
    if src_shape.kind == .Vector && dst_shape.kind == .Vector && src_shape.size == dst_shape.size {
        return spirv_emit_conversion_value(
            ctx,
            operand_id,
            src_shape.scalar,
            dst_shape.scalar,
            dst_shape,
            spirv_type_id(b, result_ty),
        )
    }
    if src_shape.kind == .Matrix &&
       dst_shape.kind == .Matrix &&
       src_shape.columns == dst_shape.columns &&
       src_shape.rows == dst_shape.rows {
        // Convert each column vector and rebuild the matrix.
        col_ty_src := spirv_vector_type_id(b, src_shape.rows, src_shape.scalar)
        col_ty_dst := spirv_vector_type_id(b, dst_shape.rows, dst_shape.scalar)
        col_shape := Spirv_Type_Shape {
            kind   = .Vector,
            scalar = dst_shape.scalar,
            size   = dst_shape.rows,
        }
        cols := make([dynamic]u32, 0, int(dst_shape.columns), b.allocator)
        for c in 0 ..< int(src_shape.columns) {
            col_id := spirv_new_id(b)
            spirv_fctx_emit_typed(ctx, Op_CompositeExtract, col_ty_src, col_id, operand_id, u32(c))
            conv_id := spirv_emit_conversion_value(
                ctx,
                col_id,
                src_shape.scalar,
                dst_shape.scalar,
                col_shape,
                col_ty_dst,
            )
            append(&cols, conv_id)
        }
        id := spirv_new_id(b)
        start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
        spirv_inst_word(&ctx.body, spirv_type_id(b, result_ty))
        spirv_inst_word(&ctx.body, id)
        for c in cols {
            spirv_inst_word(&ctx.body, c)
        }
        spirv_inst_end(&ctx.body, start)
        return id
    }
    return operand_id
}

/*
Lower a binary operator to SPIR-V instructions.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle of the result.
- `kind`: Binary node with its operands and operator.

Returns:

- The id of the result value, or 0 on error.

Note:

- Scalar operands of vector operations are splatted, matrices use the dedicated multiply
  instructions and a per-column fallback for add/subtract, and comparisons and bitwise operators
  pick their opcode from the component kind.
*/
spirv_compile_binary_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Binary,
) -> u32 {
    b := ctx.b
    if b.failed {
        return 0
    }
    left_expr := &b.m.expressions[int(kind.left)]
    right_expr := &b.m.expressions[int(kind.right)]
    left_id := spirv_compile_expr(ctx, kind.left)
    right_id := spirv_compile_expr(ctx, kind.right)
    left_shape, left_ok := spirv_get_type_shape(b, left_expr.ty)
    right_shape, right_ok := spirv_get_type_shape(b, right_expr.ty)
    _, result_ok := spirv_get_type_shape(b, b.m.expressions[int(handle)].ty)
    if !left_ok || !right_ok || !result_ok {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "binary operation on unsupported aggregate type",
        )
        return 0
    }
    // Splat scalar operands for vector/scalar operations where SPIR-V
    // requires both operands to have the vector type. Matrix-scalar multiply
    // is handled separately below.
    if left_shape.kind == .Vector && right_shape.kind == .Scalar && kind.op != .Multiply {
        right_id = spirv_fctx_splat_scalar(ctx, right_id, left_shape.size, right_shape.scalar)
        right_shape = left_shape
    } else if left_shape.kind == .Vector && right_shape.kind == .Scalar && kind.op == .Multiply {
        right_id = spirv_fctx_splat_scalar(ctx, right_id, left_shape.size, right_shape.scalar)
        right_shape = left_shape
    } else if right_shape.kind == .Vector && left_shape.kind == .Scalar {
        left_id = spirv_fctx_splat_scalar(ctx, left_id, right_shape.size, left_shape.scalar)
        left_shape = right_shape
    }
    kind_scalar := left_shape.scalar
    if !right_ok {
        kind_scalar = left_shape.scalar
    }

    // Comparisons.
    #partial switch kind.op {
    case .Equal, .Not_Equal, .Less, .Less_Equal, .Greater, .Greater_Equal:
        op: u32
        is_float := kind_scalar == .F32 || kind_scalar == .F16 || kind_scalar == .F64
        signed := kind_scalar == .I32 || kind_scalar == .I64
        #partial switch kind.op {
        case .Equal:
            op = is_float ? Op_FOrdEqual : kind_scalar == .Bool ? Op_LogicalEqual : Op_IEqual
        case .Not_Equal:
            op = is_float ? Op_FUnordNotEqual : Op_INotEqual
            if kind_scalar == .Bool {
                op = Op_LogicalNotEqual
            }
        case .Less:
            op = is_float ? Op_FOrdLessThan : signed ? Op_SLessThan : Op_ULessThan
        case .Less_Equal:
            op = is_float ? Op_FOrdLessThanEqual : signed ? Op_SLessThanEqual : Op_ULessThanEqual
        case .Greater:
            op = is_float ? Op_FOrdGreaterThan : signed ? Op_SGreaterThan : Op_UGreaterThan
        case .Greater_Equal:
            if is_float {
                op = Op_FOrdGreaterThanEqual
            } else {
                op = signed ? Op_SGreaterThanEqual : Op_UGreaterThanEqual
            }
        }
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            op,
            spirv_type_id(b, b.m.expressions[int(handle)].ty),
            id,
            left_id,
            right_id,
        )
        return id
    case .Logical_And:
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_LogicalAnd,
            spirv_type_id(b, b.m.expressions[int(handle)].ty),
            id,
            left_id,
            right_id,
        )
        return id
    case .Logical_Or:
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_LogicalOr,
            spirv_type_id(b, b.m.expressions[int(handle)].ty),
            id,
            left_id,
            right_id,
        )
        return id
    }

    // Matrix multiplication variants.
    if kind.op == .Multiply {
        if left_shape.kind == .Matrix && right_shape.kind == .Matrix {
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_MatrixTimesMatrix,
                spirv_type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Matrix && right_shape.kind == .Vector {
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_MatrixTimesVector,
                spirv_type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Vector && right_shape.kind == .Matrix {
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_VectorTimesMatrix,
                spirv_type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Matrix && right_shape.kind == .Scalar {
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_MatrixTimesScalar,
                spirv_type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Scalar && right_shape.kind == .Matrix {
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_MatrixTimesScalar,
                spirv_type_id(b, b.m.expressions[int(handle)].ty),
                id,
                right_id,
                left_id,
            )
            return id
        }
        if left_shape.kind == .Vector && right_shape.kind == .Scalar {
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_VectorTimesScalar,
                spirv_type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Scalar && right_shape.kind == .Vector {
            id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_VectorTimesScalar,
                spirv_type_id(b, b.m.expressions[int(handle)].ty),
                id,
                right_id,
                left_id,
            )
            return id
        }
    }

    // Component-wise matrix arithmetic (matrix + / - matrix).
    if left_shape.kind == .Matrix && right_shape.kind == .Matrix {
        if kind.op == .Add || kind.op == .Subtract {
            col_ty := spirv_vector_type_id(b, left_shape.rows, left_shape.scalar)
            op: u32
            if kind.op == .Add {
                op = spirv_scalar_kind_is_float(left_shape.scalar) ? Op_FAdd : Op_IAdd
            } else {
                op = spirv_scalar_kind_is_float(left_shape.scalar) ? Op_FSub : Op_ISub
            }
            cols := make([dynamic]u32, 0, int(left_shape.columns), b.allocator)
            for c in 0 ..< int(left_shape.columns) {
                left_col := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, left_col, left_id, u32(c))
                right_col := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, right_col, right_id, u32(c))
                col_id := spirv_new_id(b)
                spirv_fctx_emit_typed(ctx, op, col_ty, col_id, left_col, right_col)
                append(&cols, col_id)
            }
            id := spirv_new_id(b)
            start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
            spirv_inst_word(&ctx.body, spirv_type_id(b, b.m.expressions[int(handle)].ty))
            spirv_inst_word(&ctx.body, id)
            for c in cols {
                spirv_inst_word(&ctx.body, c)
            }
            spirv_inst_end(&ctx.body, start)
            return id
        }
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "unsupported matrix binary operation in SPIR-V backend",
        )
        return 0
    }

    is_float := kind_scalar == .F32 || kind_scalar == .F16 || kind_scalar == .F64
    signed := kind_scalar == .I32 || kind_scalar == .I64
    is_bool := kind_scalar == .Bool
    op: u32
    #partial switch kind.op {
    case .Add:
        op = is_float ? Op_FAdd : is_bool ? Op_LogicalOr : Op_IAdd
    case .Subtract:
        op = is_float ? Op_FSub : Op_ISub
    case .Multiply:
        op = is_float ? Op_FMul : is_bool ? Op_LogicalAnd : Op_IMul
    case .Divide:
        op = is_float ? Op_FDiv : signed ? Op_SDiv : Op_UDiv
    case .Modulo:
        op = is_float ? Op_FRem : signed ? Op_SRem : Op_UMod
    case .And:
        op = is_bool ? Op_LogicalAnd : Op_BitwiseAnd
    case .Or:
        op = is_bool ? Op_LogicalOr : Op_BitwiseOr
    case .Xor:
        op = is_bool ? Op_LogicalNotEqual : Op_BitwiseXor
    case .Shift_Left:
        op = Op_ShiftLeftLogical
    case .Shift_Right:
        op = signed ? Op_ShiftRightArithmetic : Op_ShiftRightLogical
    case:
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "unsupported binary operator in SPIR-V backend",
        )
        return 0
    }
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        op,
        spirv_type_id(b, b.m.expressions[int(handle)].ty),
        id,
        left_id,
        right_id,
    )
    return id
}

/*
Lower arrayLength for runtime-sized arrays.

Inputs:

- `ctx`: Function context.
- `handle`: Expression handle for diagnostics.
- `kind`: Array length node.
- `result_ty`: IR type of the result.

Returns:

- The id of the length value.

Note:

- Buffer views compute the length from the view size and element stride; wrapped globals use
  OpArrayLength on the enclosing struct member.
*/
spirv_compile_array_length_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    handle: Ir_Expr_Handle,
    kind: Ir_Expr_Array_Length,
    result_ty: Ir_Type_Handle,
) -> u32 {
    b := ctx.b
    ptr_expr := &b.m.expressions[int(kind.array)]
    ptr_id := spirv_compile_expr(ctx, kind.array)
    if b.failed {
        return 0
    }
    ptr_info := spirv_ptr_info_for_expr(ctx, kind.array, ptr_id)
    if ptr_info.buffer_kind == .View {
        if ptr_ty, is_ptr := ir_type_get(b.m, ptr_expr.ty).inner.(Ir_Pointer_Type); is_ptr {
            if arr, is_arr := ir_type_get(b.m, ptr_ty.base).inner.(Ir_Array_Type); is_arr {
                if _, is_dyn := arr.size.(Ir_Array_Dynamic); is_dyn {
                    stride := spirv_buffer_array_stride(b, arr)
                    return spirv_compile_buffer_view_array_length(
                        ctx,
                        ptr_info,
                        stride,
                        ptr_expr.span,
                    )
                }
            }
        }
        spirv_report_error(
            b,
            ptr_expr.span,
            "arrayLength on buffer view requires a runtime-sized array pointer",
        )
        return spirv_u32_constant(b, 0)
    }
    struct_ptr := u32(0)
    member_index: u32 = 0
    found := false

    // Unwrap the pointer expression to find the enclosing struct pointer.
    if int(kind.array) < len(b.m.expressions) {
        #partial switch pk in ptr_expr.kind {
        case Ir_Expr_Access:
            base := &b.m.expressions[int(pk.base)]
            if base_ptr, is_ptr := ir_type_get(b.m, base.ty).inner.(Ir_Pointer_Type); is_ptr {
                if _, base_is_struct := ir_type_get(b.m, base_ptr.base).inner.(Ir_Struct_Type);
                   base_is_struct {
                    struct_ptr = spirv_compile_expr(ctx, pk.base)
                    member_index = pk.index
                    found = true
                }
            }
        case Ir_Expr_Global_Reference:
            gh := pk.global
            if b.global_wrapped[gh] {
                struct_ptr = spirv_global_variable_id(b, gh)
                member_index = 0
                found = true
            }
        }
    }
    if !found {
        // Fallback: check if the pointer points directly into a wrapped global
        // through a chain of access operations.
        cur := kind.array
        for _ in 0 ..< 8 {
            if int(cur) >= len(b.m.expressions) {
                break
            }
            ce := &b.m.expressions[int(cur)]
            #partial switch ce_kind in ce.kind {
            case Ir_Expr_Access:
                base := &b.m.expressions[int(ce_kind.base)]
                if base_ptr, is_ptr := ir_type_get(b.m, base.ty).inner.(Ir_Pointer_Type); is_ptr {
                    if _, is_struct := ir_type_get(b.m, base_ptr.base).inner.(Ir_Struct_Type);
                       is_struct {
                        struct_ptr = spirv_compile_expr(ctx, ce_kind.base)
                        member_index = ce_kind.index
                        found = true
                        break
                    }
                }
                cur = ce_kind.base
            case Ir_Expr_Global_Reference:
                if b.global_wrapped[ce_kind.global] {
                    struct_ptr = spirv_global_variable_id(b, ce_kind.global)
                    member_index = 0
                    found = true
                    break
                }
                break
            case:
                break
            }
        }
    }
    if !found {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "arrayLength operand does not reference a runtime array member",
        )
        return spirv_u32_constant(b, 0)
    }
    id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_ArrayLength,
        spirv_type_id(b, result_ty),
        id,
        struct_ptr,
        member_index,
    )
    return id
}
