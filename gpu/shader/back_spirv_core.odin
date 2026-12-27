package shader
import "base:runtime"
import "core:fmt"
import "core:mem"

/*
SPIR-V module state, ids, section streams and the public compile entry point.

This file owns the shared state of the SPIR-V backend: `Spirv_Options` and
`Spirv_Result` for callers, `Spirv_Module` for everything the generators need
while emitting, and the helpers that allocate ids, request capabilities and
extensions, append instructions to the per-section word streams and report
diagnostics. `spirv_compile` drives a validated IR module through the rest of
the `back_spirv_*` files and assembles the sections into one SPIR-V module.
*/

/*
Spirv_Options controls SPIR-V generation.

The zero value is a valid option set: an all-zero version selects SPIR-V 1.3
and both feature toggles stay off.
*/
Spirv_Options :: struct {
    // SPIR-V version emitted. Defaults to 1.3 (Vulkan 1.1+).
    version_major: u8,
    version_minor: u8,
    // Emit `OpSDot`/`OpUDot` for packed integer dot products when the device
    // supports `VK_KHR_shader_integer_dot_product`. Otherwise the backend emits
    // the scalar polyfill.
    integer_dot_product: bool,
    // Use `OpConstantNull` initializers for workgroup globals when the device
    // supports `VK_KHR_zero_initialize_workgroup_memory` or Vulkan 1.3.
    // Modules with task or mesh entry points use the explicit zeroing polyfill
    // instead, matching the safe path for drivers that reject native
    // initializers in those stages.
    zero_initialize_workgroup_memory: bool,
}

/*
Spirv_Result owns the generated SPIR-V binary words and diagnostics.

Release it with `spirv_result_destroy`. A failed compilation still reports its
diagnostics and returns an empty word stream.
*/
Spirv_Result :: struct {
    // Generated SPIR-V words, including the five-word header.
    words:       []u32,
    // Errors reported while compiling; empty on success.
    diagnostics: [dynamic]Diag_Diagnostic,
    // Allocator that owns `words` and every diagnostic message.
    allocator:   mem.Allocator,
}

/*
Releases the SPIR-V words and diagnostic messages owned by a result.

Inputs:

- `result`: Result to release. The struct is reset to its zero value, so it can
  be destroyed again safely.
*/
spirv_result_destroy :: proc(result: ^Spirv_Result) {
    // Diagnostic messages are owned individually, so free each before the array.
    for dg in result.diagnostics {
        delete(dg.message, result.allocator)
    }
    delete(result.diagnostics)
    // `words` is a plain slice, so the allocator that produced it must be named
    // explicitly; the current context allocator may be a different one.
    delete(result.words, result.allocator)
    result^ = {}
}

/*
Reports whether a compiled result is usable.

Inputs:

- `result`: Result to inspect.

Returns:

- `true` when the result carries no error diagnostic.
*/
spirv_result_ok :: proc(result: ^Spirv_Result) -> bool {
    // Any error diagnostic makes the whole result unusable.
    for dg in result.diagnostics {
        if dg.severity == .Error {
            return false
        }
    }
    return true
}

/*
First word of every SPIR-V module: the magic number `0x07230203`.

The value is fixed by the SPIR-V binary format, so it is a plain constant
rather than a field of `Spirv_Module`.
*/
SPIRV_MAGIC :: u32(0x07230203)

/*
Spirv_Arg_Variant_Kind classifies one function argument in a function variant.

A variant is a private copy of a regular function specialized for the buffer
binding that reaches it, so the same WGSL helper can be called with different
root buffers.
*/
Spirv_Arg_Variant_Kind :: enum u8 {
    // Ordinary argument; its SPIR-V type is unchanged.
    Normal,
    // Pointer to a root buffer binding, passed as the SPIR-V pointer of that
    // buffer's global variable.
    Buffer_Root,
    // Typed pointer into a root buffer, passed as the root pointer plus the
    // byte offset, local offset and optional size of the view.
    View,
}

/*
Arg_Variant_Info describes how one argument of a function variant is passed.

`root_global` is only meaningful for `.Buffer_Root` and `.View`, where it names
the global whose pointer the variant receives.
*/
Spirv_Arg_Variant_Info :: struct {
    // Structural kind of this argument in the variant signature.
    kind:        Spirv_Arg_Variant_Kind,
    // Global variable backing the argument, for buffer roots and views.
    root_global: Ir_Global_Handle,
    // Whether the view carries a size operand (`bufferArrayView`).
    has_size:    bool,
}

/*
Spirv_Function_Variant is one specialization of a regular function.

`args` holds one entry per function argument and is compared as a key so that
calls with the same bindings reuse the same variant. `spv_id` is the SPIR-V id
of the variant function, and `compiled` marks variants whose body has already
been emitted into the module's function section.
*/
Spirv_Function_Variant :: struct {
    // IR function this variant specializes.
    fn:       Ir_Function_Handle,
    // SPIR-V id reserved for the variant function declaration.
    spv_id:   u32,
    // Per-argument specialization info, used as the deduplication key.
    args:     []Spirv_Arg_Variant_Info,
    // Whether the variant body has been emitted already.
    compiled: bool,
}

/*
Spirv_Module is the working state of one SPIR-V compilation.

The module owns the IR module being compiled, the result that receives the
generated words and diagnostics, and the per-section word streams that are
assembled into the final binary. Every id is allocated from `next_id`, and all
caches are keyed so a repeated request for a type, constant or global returns
the id allocated the first time.
*/
Spirv_Module :: struct {
    // IR module being compiled.
    m:         ^Ir_Module,
    // Result receiving the generated words and any diagnostics.
    result:    ^Spirv_Result,
    // Allocator for all scratch state; always the temp allocator.
    allocator: mem.Allocator,
    // Generation options (version, feature toggles).
    options:   Spirv_Options,
    // Last allocated SPIR-V id (0 means none allocated yet).
    next_id:   u32,
    // Set once a diagnostic has been reported; stops further code generation.
    failed:    bool,

    // Native workgroup initialization is limited to modules without task or
    // mesh entry points; other modules get the explicit polyfill.
    native_workgroup_zero_init: bool,

    // Capabilities requested so far, in declaration order, plus a lookup set.
    caps_used:      map[u32]bool,
    caps:           [dynamic]u32,
    // Extensions requested so far, in declaration order, plus a lookup set.
    extensions:     [dynamic]string,
    extension_seen: map[string]bool,

    // GLSL.std.450 import id, 0 if unused
    ext_import_id:          u32,
    // NonSemantic.DebugPrintf import id, 0 if unused
    debug_printf_import_id: u32,

    // Section streams, emitted in SPIR-V logical layout order.
    imports:       [dynamic]u32,
    entry_points:  [dynamic]u32,
    debug_strings: [dynamic]u32,
    exec_modes:    [dynamic]u32,
    debug:         [dynamic]u32,
    decorations:   [dynamic]u32,
    // types, constants, module variables
    globals:       [dynamic]u32,
    functions:     [dynamic]u32,

    // Caches indexed by IR handles (0 means not emitted).
    type_ids:         []u32,
    layout_type_ids:  []u32,
    uniform_type_ids: []u32,
    const_ids:        []u32,
    override_ids:     []u32,
    global_ids:       []u32,
    global_wrapped:   []bool,
    function_ids:     []u32,
    prologue_globals: [dynamic]Ir_Global_Handle,
    used_spec_ids:    map[u32]bool,
    next_spec_id:     u32,

    // Scalar/vector/index constant caches.
    int_consts:    map[Spirv_Int_Const_Key]u32,
    scalar_consts: map[Spirv_Scalar_Const_Key]u32,
    null_types:    map[Ir_Type_Handle]u32,
    u32_consts:    map[u32]u32,
    f32_consts:    map[u32]u32,
    i32_consts:    map[i32]u32,
    // [0] OpConstantFalse, [1] OpConstantTrue
    bool_consts:   [2]u32,

    // Canonical non-aggregate type caches (SPIR-V type ids are global).
    scalar_type_ids:      [Ir_Scalar_Kind]u32,
    vector_type_ids:      map[Spirv_Vector_Key]u32,
    matrix_type_ids:      map[Spirv_Matrix_Key]u32,
    coop_matrix_type_ids: map[Spirv_Coop_Matrix_Key]u32,
    image_type_ids:       map[Spirv_Image_Key]u32,
    // one sampler type shared by both slots
    sampler_type_ids:     [2]u32,

    pointer_types:           map[Spirv_Pointer_Key]u32,
    // image type id -> sampled image type id
    sampled_image_types:     map[u32]u32,
    function_type_sig_cache: map[string]u32,

    spirv_void_type_id:              u32,
    bool_type_id:              u32,
    // HitObjectAttributeEXT scratch variable
    hit_object_attribute_var:  u32,
    // id of the synthesized discard helper
    kill_helper_id:            u32,
    // array<u32, 1> used for SampleMask
    sample_mask_array_type_id: u32,

    // Block decoration tracking by SPIR-V type id.
    decorated_blocks: map[u32]bool,

    // Synthetic block wrapper structs: global handle -> wrapper type id.
    // Written when a wrapper is created; the pointer type is rebuilt on demand.
    global_wrapper_type: map[Ir_Global_Handle]u32,

    // Canonical buffer representation shared by storage/uniform globals and
    // pointer parameters (unsized runtime array of 32-bit words, stride 4).
    buffer_runtime_array_id: u32,
    spirv_buffer_block_type_id:    u32,
    spirv_u16_type_id:             u32,

    // Regular function variants. Functions taking buffer pointers or buffer
    // views are specialized per root global binding and receive view offsets
    // as scalar parameters.
    function_variants:    [dynamic]Spirv_Function_Variant,
    // cursor into function_variants while draining
    variants_compiled:    int,
    // per function: default id already claimed
    default_variant_used: []bool,
}

/*
Spirv_Int_Const_Key keys the typed integer constant cache.

`bits` holds the constant bit pattern, so signed and unsigned values of the
same width must not collide; `ty` keeps the cache keyed per IR type.
*/
Spirv_Int_Const_Key :: struct {
    // IR integer type of the constant.
    ty:   Ir_Type_Handle,
    // Raw constant bits.
    bits: u64,
}

/*
Spirv_Scalar_Const_Key keys the per-kind scalar constant cache.

The key is the canonical SPIR-V (kind, bits) pair, which is what decides
whether a new `OpConstant` is needed.
*/
Spirv_Scalar_Const_Key :: struct {
    // Scalar kind determining the SPIR-V type of the constant.
    kind: Ir_Scalar_Kind,
    // Raw bit pattern in the low bits of the kind's width.
    bits: u64,
}

/*
Spirv_Vector_Key keys the canonical vector type cache.

SPIR-V vector types are identified by component type and component count, so
all IR vector types with the same shape share one `OpTypeVector`.
*/
Spirv_Vector_Key :: struct {
    // Component count (2, 3 or 4).
    size:   u8,
    // Component scalar kind.
    scalar: Ir_Scalar_Kind,
}

/*
Spirv_Matrix_Key keys the canonical matrix type cache.

Column count comes first, matching the `OpTypeMatrix` operand order.
*/
Spirv_Matrix_Key :: struct {
    // Number of columns (the matrix's WGSL first dimension).
    columns: u8,
    // Components per column vector.
    rows:    u8,
    // Column component scalar kind.
    scalar:  Ir_Scalar_Kind,
}

/*
Spirv_Coop_Matrix_Key keys the cooperative matrix type cache.

The role participates in the key because the same shape can appear with
different matrix use operands (`OpTypeCooperativeMatrixKHR`).
*/
Spirv_Coop_Matrix_Key :: struct {
    // Number of columns (8 or 16).
    columns: u8,
    // Row count (8 or 16).
    rows:    u8,
    // Component scalar kind.
    scalar:  Ir_Scalar_Kind,
    // Matrix role (A, B or accumulator) selecting the matrix-use operand.
    role:    Ir_Cooperative_Role,
}

/*
Spirv_Image_Key keys the image type cache.

The class participates because sampled, depth, storage and external images with
the same shape and format are distinct SPIR-V `OpTypeImage` types.
*/
Spirv_Image_Key :: struct {
    // Image class (sampled, depth, storage or external).
    class:     Ir_Image_Class,
    // Image dimension, arrayedness and multisample shape.
    dimension: Ir_Image_Dimension,
    // Sampled or texel scalar kind.
    scalar:    Ir_Scalar_Kind,
    // Texel format, used for storage images.
    format:    Ir_Texel_Format,
}

/*
Spirv_Pointer_Key keys the pointer type cache.

SPIR-V pointer types are identified by pointee type id and storage class, both
already lowered to SPIR-V ids.
*/
Spirv_Pointer_Key :: struct {
    // SPIR-V id of the pointee type.
    base:  u32,
    // SPIR-V storage class (one of the `SC_*` constants).
    class: u32,
}

/*
Allocates the next SPIR-V id for this module.

Returns:

- `id`: Fresh id, always greater than zero.

Note:

- Ids are handed out in emission order, so the module header bound is
  `next_id + 1`.
*/
spirv_new_id :: proc(b: ^Spirv_Module) -> u32 {
    // Ids start at one; zero means "no id" everywhere in the backend.
    b.next_id += 1
    return b.next_id
}

/*
Declares that the module requires a SPIR-V capability.

Inputs:

- `cap`: Capability enumerant (`Cap_*` constant).

Note:

- The first request for a capability is recorded once, keeping the capability
  list free of duplicates and in first-use order.
*/
spirv_use_capability :: proc(b: ^Spirv_Module, cap: u32) {
    // Record the capability once, in first-use order.
    if !b.caps_used[cap] {
        b.caps_used[cap] = true
        append(&b.caps, cap)
    }
}

/*
Declares that the module requires a SPIR-V extension.

Inputs:

- `name`: Extension name, written verbatim as the `OpExtension` string.
*/
spirv_use_extension :: proc(b: ^Spirv_Module, name: string) {
    // Record the extension name once, in first-use order.
    if !b.extension_seen[name] {
        b.extension_seen[name] = true
        append(&b.extensions, name)
    }
}

/*
Starts an instruction whose operands are appended one word at a time.

Inputs:

- `sec`: Section stream receiving the instruction.
- `opcode`: Instruction opcode.

Returns:

- `start`: Index of the instruction's opcode word, passed to `spirv_inst_end`.
*/
spirv_inst_begin :: proc(sec: ^[dynamic]u32, opcode: u32) -> int {
    // Remember the opcode word so `spirv_inst_end` can patch its word count.
    start := len(sec^)
    append(sec, opcode)
    return start
}

/*
Appends one operand word to a section stream.

Inputs:

- `sec`: Section stream.
- `w`: Operand word (id, literal or enumerant).
*/
spirv_inst_word :: proc(sec: ^[dynamic]u32, w: u32) {
    // Operand words are appended in instruction order.
    append(sec, w)
}

/*
Appends a SPIR-V literal string, padded and null terminated.

Inputs:

- `sec`: Section stream.
- `s`: String to encode.

Note:

- SPIR-V strings are little-endian byte sequences padded with zeros to a whole
  number of words, always ending in a null byte.
*/
spirv_inst_string :: proc(sec: ^[dynamic]u32, s: string) {
    // Encode the string four bytes per word, padding the tail with zeros so the
    // implicit null terminator fits.
    byte_count := len(s) + 1
    word_count := (byte_count + 3) / 4
    for i in 0 ..< word_count {
        word: u32 = 0
        for j in 0 ..< 4 {
            idx := i * 4 + j
            if idx < len(s) {
                word |= u32(s[idx]) << u32(j * 8)
            }
        }
        append(sec, word)
    }
}

/*
Finishes an instruction started with `spirv_inst_begin`.

Inputs:

- `sec`: Section stream holding the instruction.
- `start`: Index returned by `spirv_inst_begin`.

Note:

- The word count is stored in the high 16 bits of the opcode word.
*/
spirv_inst_end :: proc(sec: ^[dynamic]u32, start: int) {
    // Back-patch the word count into the opcode word now that operands are in.
    count := u32(len(sec^) - start)
    sec^[start] |= count << 16
}

/*
Appends a complete instruction that has no result id.

Inputs:

- `sec`: Section stream.
- `opcode`: Instruction opcode.
- `operands`: Operands in instruction order.
*/
spirv_emit :: proc(sec: ^[dynamic]u32, opcode: u32, operands: ..u32) {
    // Word count covers the opcode plus every operand.
    append(sec, (u32(len(operands) + 1) << 16) | opcode)
    for w in operands {
        append(sec, w)
    }
}

/*
Appends a complete instruction with a result id but no result type.

Inputs:

- `sec`: Section stream.
- `opcode`: Instruction opcode.
- `id`: Result id.
- `operands`: Operands following the result id.
*/
spirv_emit_id :: proc(sec: ^[dynamic]u32, opcode: u32, id: u32, operands: ..u32) {
    // Word count covers the opcode, the result id and every operand.
    append(sec, (u32(len(operands) + 2) << 16) | opcode)
    append(sec, id)
    for w in operands {
        append(sec, w)
    }
}

/*
Appends a complete instruction with a result type and result id.

Inputs:

- `sec`: Section stream.
- `opcode`: Instruction opcode.
- `spirv_type_id`: Result type id.
- `id`: Result id.
- `operands`: Operands following the result id.
*/
spirv_emit_typed :: proc(
    sec: ^[dynamic]u32,
    opcode: u32,
    spirv_type_id: u32,
    id: u32,
    operands: ..u32,
) {
    // Word count covers the opcode, type, result id and every operand.
    append(sec, (u32(len(operands) + 3) << 16) | opcode)
    append(sec, spirv_type_id)
    append(sec, id)
    for w in operands {
        append(sec, w)
    }
}

/*
Emits an `OpName` debug instruction for one id.

Inputs:

- `b`: Module being generated.
- `id`: Value, type or function id being named.
- `name`: Debug name; empty names are skipped.

Note:

- Names only land in the debug section, so they never affect validation.
*/
spirv_emit_name :: proc(b: ^Spirv_Module, id: u32, name: string) {
    // Skip empty names so unnamed values stay out of the debug section.
    if len(name) == 0 {
        return
    }
    start := spirv_inst_begin(&b.debug, Op_Name)
    spirv_inst_word(&b.debug, id)
    spirv_inst_string(&b.debug, name)
    spirv_inst_end(&b.debug, start)
}

/*
Emits an `OpMemberName` debug instruction for one struct member.

Inputs:

- `b`: Module being generated.
- `id`: Struct type id.
- `member`: Member index inside the struct.
- `name`: Debug name; empty names are skipped.
*/
spirv_emit_member_name :: proc(b: ^Spirv_Module, id: u32, member: u32, name: string) {
    // Skip empty names, matching `spirv_emit_name`.
    if len(name) == 0 {
        return
    }
    start := spirv_inst_begin(&b.debug, Op_MemberName)
    spirv_inst_word(&b.debug, id)
    spirv_inst_word(&b.debug, member)
    spirv_inst_string(&b.debug, name)
    spirv_inst_end(&b.debug, start)
}

/*
Emits an `OpDecorate` annotation for one id.

Inputs:

- `b`: Module being generated.
- `id`: Id being decorated.
- `dec`: Decoration enumerant (`Dec_*` constant).
- `args`: Operands of the decoration, such as a location or binding number.
*/
spirv_decorate :: proc(b: ^Spirv_Module, id: u32, dec: u32, args: ..u32) {
    // OpDecorate is: opcode, target id, decoration, extra operands.
    start := spirv_inst_begin(&b.decorations, Op_Decorate)
    spirv_inst_word(&b.decorations, id)
    spirv_inst_word(&b.decorations, dec)
    for a in args {
        spirv_inst_word(&b.decorations, a)
    }
    spirv_inst_end(&b.decorations, start)
}

/*
Emits an `OpMemberDecorate` annotation for one struct member.

Inputs:

- `b`: Module being generated.
- `id`: Struct type id.
- `member`: Member index inside the struct.
- `dec`: Decoration enumerant (`Dec_*` constant).
- `args`: Operands of the decoration, such as an offset or a built-in.
*/
spirv_member_decorate :: proc(b: ^Spirv_Module, id: u32, member: u32, dec: u32, args: ..u32) {
    // OpMemberDecorate is: opcode, struct id, member index, decoration, operands.
    start := spirv_inst_begin(&b.decorations, Op_MemberDecorate)
    spirv_inst_word(&b.decorations, id)
    spirv_inst_word(&b.decorations, member)
    spirv_inst_word(&b.decorations, dec)
    for a in args {
        spirv_inst_word(&b.decorations, a)
    }
    spirv_inst_end(&b.decorations, start)
}

/*
Returns the id of the shared `GLSL.std.450` extended instruction import.

Inputs:

- `b`: Module being generated.

Returns:

- `import_id`: Import id used as the set operand of `OpExtInst`.

Note:

- The import is emitted into the imports section the first time it is needed.
*/
spirv_glsl_import :: proc(b: ^Spirv_Module) -> u32 {
    // Emit the import instruction on first use and reuse the id afterwards.
    if b.ext_import_id != 0 {
        return b.ext_import_id
    }
    id := spirv_new_id(b)
    start := spirv_inst_begin(&b.imports, Op_ExtInstImport)
    spirv_inst_word(&b.imports, id)
    spirv_inst_string(&b.imports, "GLSL.std.450")
    spirv_inst_end(&b.imports, start)
    b.ext_import_id = id
    return id
}

/*
Reports a valid WGSL construct this backend cannot express in SPIR-V.

Inputs:

- `b`: Module being generated.
- `span`: Source span of the construct, for the diagnostic.
- `format`: `printf`-style message format.
- `args`: Format arguments.

Note:

- The first diagnostic ends code generation: `failed` is set so the caller can
  bail out, and later reports are ignored.
*/
spirv_report_unsupported :: proc(b: ^Spirv_Module, span: Diag_Span, format: string, args: ..any) {
    // Only the first diagnostic is kept; the message is owned by the result.
    if b.failed {
        return
    }
    b.failed = true
    message := fmt.aprintf(format, ..args, allocator = b.result.allocator)
    append(&b.result.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = "spirv-unsupported",
        span     = span,
        message  = message,
    })
}

/*
Reports an internal or malformed-IR error while generating SPIR-V.

Inputs:

- `b`: Module being generated.
- `span`: Source span to attach to the diagnostic.
- `format`: `printf`-style message format.
- `args`: Format arguments.

Note:

- Like `spirv_report_unsupported`, only the first diagnostic is kept.
*/
spirv_report_error :: proc(b: ^Spirv_Module, span: Diag_Span, format: string, args: ..any) {
    // Only the first diagnostic is kept; the message is owned by the result.
    if b.failed {
        return
    }
    b.failed = true
    message := fmt.aprintf(format, ..args, allocator = b.result.allocator)
    append(&b.result.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = "spirv-error",
        span     = span,
        message  = message,
    })
}

/*
Default generation options: an all-zero version (SPIR-V 1.3) with both feature
toggles off.

Held as a named constant so `spirv_compile` can take it as its default argument.
*/
@(private = "file")
SPIRV_OPTIONS_DEFAULT :: Spirv_Options{}

/*
Compiles a validated IR module to a SPIR-V binary word stream.

A temporary allocator guard covers all scratch state, so only `result.words`
and the diagnostic messages outlive the call. The emitted module is assembled
in SPIR-V logical layout order: header, capabilities, extensions, imports,
memory model, entry points, execution modes, debug instructions, decorations,
types and constants, then functions.

Inputs:

- `m`: Validated IR module, or `nil` for an empty result.
- `options`: Generation options; an all-zero version selects SPIR-V 1.3.

Returns:

- `result`: Generated words and diagnostics. Release it with
  `spirv_result_destroy`. On failure `words` is empty.

Note:

- Modules using mesh shaders, ray tracing pipelines or invocation reordering are
  bumped to SPIR-V 1.4, where the entry point interface must list every global
  variable the stage uses.
- `zero_initialize_workgroup_memory` is dropped for modules with task or mesh
  entry points, which get the explicit zeroing polyfill instead.
*/
spirv_compile :: proc(m: ^Ir_Module, options := SPIRV_OPTIONS_DEFAULT) -> Spirv_Result {
    // Everything below lives in the temporary allocator guard, so only the
    // returned words and diagnostics need explicit cleanup.
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == context.temp_allocator)
    result: Spirv_Result
    result.allocator = context.allocator
    result.diagnostics.allocator = context.allocator

    if m == nil {
        result.words = make([]u32, 0, context.allocator)
        return result
    }

    opts := options
    if opts.version_major == 0 && opts.version_minor == 0 {
        opts.version_major = 1
        opts.version_minor = 3
    }
    if opts.version_major == 0 {
        opts.version_major = 1
    }

    b: Spirv_Module
    b.m = m
    b.result = &result
    b.allocator = context.temp_allocator
    b.options = opts
    b.native_workgroup_zero_init = opts.zero_initialize_workgroup_memory
    for ep in m.entry_points {
        if ep.stage == .Mesh || ep.stage == .Task {
            b.native_workgroup_zero_init = false
            break
        }
    }
    b.caps_used = make(map[u32]bool, b.allocator)
    b.extension_seen = make(map[string]bool, b.allocator)
    b.int_consts = make(map[Spirv_Int_Const_Key]u32, b.allocator)
    b.scalar_consts = make(map[Spirv_Scalar_Const_Key]u32, b.allocator)
    b.null_types = make(map[Ir_Type_Handle]u32, b.allocator)
    b.u32_consts = make(map[u32]u32, b.allocator)
    b.f32_consts = make(map[u32]u32, b.allocator)
    b.i32_consts = make(map[i32]u32, b.allocator)
    b.vector_type_ids = make(map[Spirv_Vector_Key]u32, b.allocator)
    b.matrix_type_ids = make(map[Spirv_Matrix_Key]u32, b.allocator)
    b.coop_matrix_type_ids = make(map[Spirv_Coop_Matrix_Key]u32, b.allocator)
    b.image_type_ids = make(map[Spirv_Image_Key]u32, b.allocator)
    b.pointer_types = make(map[Spirv_Pointer_Key]u32, b.allocator)
    b.sampled_image_types = make(map[u32]u32, b.allocator)
    b.function_type_sig_cache = make(map[string]u32, b.allocator)
    b.used_spec_ids = make(map[u32]bool, b.allocator)
    b.decorated_blocks = make(map[u32]bool, b.allocator)
    b.global_wrapper_type = make(map[Ir_Global_Handle]u32, b.allocator)
    b.function_variants = make([dynamic]Spirv_Function_Variant, 0, 16, b.allocator)

    b.caps.allocator = b.allocator
    b.extensions.allocator = b.allocator
    b.imports.allocator = b.allocator
    b.entry_points.allocator = b.allocator
    b.debug_strings.allocator = b.allocator
    b.exec_modes.allocator = b.allocator
    b.debug.allocator = b.allocator
    b.decorations.allocator = b.allocator
    b.globals.allocator = b.allocator
    b.functions.allocator = b.allocator

    b.type_ids = make([]u32, len(m.types), b.allocator)
    b.layout_type_ids = make([]u32, len(m.types), b.allocator)
    b.uniform_type_ids = make([]u32, len(m.types), b.allocator)
    b.const_ids = make([]u32, len(m.constants), b.allocator)
    b.override_ids = make([]u32, len(m.overrides), b.allocator)
    b.global_ids = make([]u32, len(m.globals), b.allocator)
    b.global_wrapped = make([]bool, len(m.globals), b.allocator)
    b.function_ids = make([]u32, len(m.functions), b.allocator)
    b.default_variant_used = make([]bool, len(m.functions), b.allocator)
    b.prologue_globals.allocator = b.allocator

    spirv_use_capability(&b, Cap_Shader)
    spirv_compile_module(&b)

    if b.failed {
        result.words = make([]u32, 0, context.allocator)
        return result
    }

    final: [dynamic]u32
    final.allocator = b.allocator

    version_major := opts.version_major
    version_minor := opts.version_minor
    if .Mesh_Shader in m.required_features ||
       .Ray_Tracing_Pipeline in m.required_features ||
       .Ray_Tracing_Invocation_Reorder in m.required_features {
        if version_major == 1 && version_minor < 4 {
            version_minor = 4
        }
    }

    append(&final, SPIRV_MAGIC)
    append(&final, u32(version_major) << 16 | u32(version_minor) << 8)
    append(&final, 0) // generator
    append(&final, b.next_id + 1)
    append(&final, 0) // schema

    for cap in b.caps {
        spirv_emit(&final, Op_Capability, cap)
    }
    for ext in b.extensions {
        start := spirv_inst_begin(&final, Op_Extension)
        spirv_inst_string(&final, ext)
        spirv_inst_end(&final, start)
    }
    spirv_append_section(&final, &b.imports)
    memory_model := u32(MemoryModel_GLSL450)
    if b.caps_used[Cap_VulkanMemoryModel] {
        memory_model = MemoryModel_Vulkan
    }
    spirv_emit(&final, Op_MemoryModel, 0, memory_model) // Logical addressing
    spirv_append_section(&final, &b.entry_points)
    spirv_append_section(&final, &b.exec_modes)
    spirv_append_section(&final, &b.debug_strings)
    spirv_append_section(&final, &b.debug)
    spirv_append_section(&final, &b.decorations)
    spirv_append_section(&final, &b.globals)
    spirv_append_section(&final, &b.functions)

    result.words = make([]u32, len(final), context.allocator)
    copy(result.words, final[:])
    return result
}

/*
Appends one section stream to the final module word list.

Inputs:

- `dst`: Destination word list.
- `src`: Section stream, copied in order.
*/
spirv_append_section :: proc(dst: ^[dynamic]u32, src: ^[dynamic]u32) {
    // Sections are self-contained word streams, so a plain append preserves them.
    for w in src^ {
        append(dst, w)
    }
}
