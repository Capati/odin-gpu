package spirvgen

import "base:runtime"
import "core:fmt"
import "core:mem"

import d "../../diag"
import ir "../../ir"

// Options controls SPIR-V generation.
Options :: struct {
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

// Result owns the generated SPIR-V binary words and diagnostics.
Result :: struct {
    words:       []u32,
    diagnostics: [dynamic]d.Diagnostic,
    allocator:   mem.Allocator,
}

result_destroy :: proc(result: ^Result) {
    for dg in result.diagnostics {
        delete(dg.message, result.allocator)
    }
    delete(result.diagnostics)
    delete(result.words)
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

SPIRV_MAGIC :: u32(0x07230203)

Arg_Variant_Kind :: enum u8 {
    Normal,
    Buffer_Root,
    View,
}

Arg_Variant_Info :: struct {
    kind:        Arg_Variant_Kind,
    root_global: ir.Global_Handle,
    has_size:    bool,
}

Function_Variant :: struct {
    fn:       ir.Function_Handle,
    spv_id:   u32,
    args:     []Arg_Variant_Info,
    compiled: bool,
}

Module :: struct {
    m:         ^ir.Module,
    result:    ^Result,
    allocator: mem.Allocator,
    options:   Options,
    next_id:   u32,
    failed:    bool,

    // Native workgroup initialization is limited to modules without task or
    // mesh entry points; other modules get the explicit polyfill.
    native_workgroup_zero_init: bool,

    caps_used:      map[u32]bool,
    caps:           [dynamic]u32,
    extensions:     [dynamic]string,
    extension_seen: map[string]bool,

    ext_import_id:          u32, // GLSL.std.450 import id, 0 if unused
    debug_printf_import_id: u32, // NonSemantic.DebugPrintf import id, 0 if unused

    imports:       [dynamic]u32,
    entry_points:  [dynamic]u32,
    debug_strings: [dynamic]u32,
    exec_modes:    [dynamic]u32,
    debug:         [dynamic]u32,
    decorations:   [dynamic]u32,
    globals:       [dynamic]u32, // types, constants, module variables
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
    prologue_globals: [dynamic]ir.Global_Handle,
    used_spec_ids:    map[u32]bool,
    next_spec_id:     u32,

    // Scalar/vector/index constant caches.
    int_consts:    map[Int_Const_Key]u32,
    scalar_consts: map[Scalar_Const_Key]u32,
    null_types:    map[ir.Type_Handle]u32,
    u32_consts:    map[u32]u32,
    f32_consts:    map[u32]u32,
    i32_consts:    map[i32]u32,
    bool_consts:   [2]u32,

    // Canonical non-aggregate type caches (SPIR-V type ids are global).
    scalar_type_ids:      [ir.Scalar_Kind]u32,
    vector_type_ids:      map[Vector_Key]u32,
    matrix_type_ids:      map[Matrix_Key]u32,
    coop_matrix_type_ids: map[Coop_Matrix_Key]u32,
    image_type_ids:       map[Image_Key]u32,
    sampler_type_ids:     [2]u32,

    pointer_types:           map[Pointer_Key]u32,
    sampled_image_types:     map[u32]u32, // image type id -> sampled image type id
    function_type_sig_cache: map[string]u32,

    void_type_id:              u32,
    bool_type_id:              u32,
    hit_object_attribute_var:  u32,
    kill_helper_id:            u32,
    sample_mask_array_type_id: u32,

    // Block decoration tracking by SPIR-V type id.
    decorated_blocks: map[u32]bool,

    // Synthetic block wrapper structs: global handle -> wrapper type id.
    global_wrapper_type: map[ir.Global_Handle]u32,

    // Canonical buffer representation shared by storage/uniform globals and
    // pointer parameters (unsized runtime array of 32-bit words, stride 4).
    buffer_runtime_array_id: u32,
    buffer_block_type_id:    u32,
    u16_type_id:             u32,

    // Regular function variants. Functions taking buffer pointers or buffer
    // views are specialized per root global binding and receive view offsets
    // as scalar parameters.
    function_variants:    [dynamic]Function_Variant,
    variants_compiled:    int,
    default_variant_used: []bool,
}

Int_Const_Key :: struct {
    ty:   ir.Type_Handle,
    bits: u64,
}

Scalar_Const_Key :: struct {
    kind: ir.Scalar_Kind,
    bits: u64,
}

Vector_Key :: struct {
    size:   u8,
    scalar: ir.Scalar_Kind,
}

Matrix_Key :: struct {
    columns: u8,
    rows:    u8,
    scalar:  ir.Scalar_Kind,
}

Coop_Matrix_Key :: struct {
    columns: u8,
    rows:    u8,
    scalar:  ir.Scalar_Kind,
    role:    ir.Cooperative_Role,
}

Image_Key :: struct {
    class:     ir.Image_Class,
    dimension: ir.Image_Dimension,
    scalar:    ir.Scalar_Kind,
    format:    ir.Texel_Format,
}

Pointer_Key :: struct {
    base:  u32,
    class: u32,
}


new_id :: proc(b: ^Module) -> u32 {
    b.next_id += 1
    return b.next_id
}

use_capability :: proc(b: ^Module, cap: u32) {
    if !b.caps_used[cap] {
        b.caps_used[cap] = true
        append(&b.caps, cap)
    }
}

use_extension :: proc(b: ^Module, name: string) {
    if !b.extension_seen[name] {
        b.extension_seen[name] = true
        append(&b.extensions, name)
    }
}

inst_begin :: proc(sec: ^[dynamic]u32, opcode: u32) -> int {
    start := len(sec^)
    append(sec, opcode)
    return start
}

inst_word :: proc(sec: ^[dynamic]u32, w: u32) {
    append(sec, w)
}

inst_string :: proc(sec: ^[dynamic]u32, s: string) {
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

inst_end :: proc(sec: ^[dynamic]u32, start: int) {
    count := u32(len(sec^) - start)
    sec^[start] |= count << 16
}

emit :: proc(sec: ^[dynamic]u32, opcode: u32, operands: ..u32) {
    append(sec, (u32(len(operands) + 1) << 16) | opcode)
    for w in operands {
        append(sec, w)
    }
}

emit_id :: proc(sec: ^[dynamic]u32, opcode: u32, id: u32, operands: ..u32) {
    append(sec, (u32(len(operands) + 2) << 16) | opcode)
    append(sec, id)
    for w in operands {
        append(sec, w)
    }
}

emit_typed :: proc(sec: ^[dynamic]u32, opcode: u32, type_id: u32, id: u32, operands: ..u32) {
    append(sec, (u32(len(operands) + 3) << 16) | opcode)
    append(sec, type_id)
    append(sec, id)
    for w in operands {
        append(sec, w)
    }
}

emit_name :: proc(b: ^Module, id: u32, name: string) {
    if len(name) == 0 {
        return
    }
    start := inst_begin(&b.debug, Op_Name)
    inst_word(&b.debug, id)
    inst_string(&b.debug, name)
    inst_end(&b.debug, start)
}

emit_member_name :: proc(b: ^Module, id: u32, member: u32, name: string) {
    if len(name) == 0 {
        return
    }
    start := inst_begin(&b.debug, Op_MemberName)
    inst_word(&b.debug, id)
    inst_word(&b.debug, member)
    inst_string(&b.debug, name)
    inst_end(&b.debug, start)
}

decorate :: proc(b: ^Module, id: u32, dec: u32, args: ..u32) {
    start := inst_begin(&b.decorations, Op_Decorate)
    inst_word(&b.decorations, id)
    inst_word(&b.decorations, dec)
    for a in args {
        inst_word(&b.decorations, a)
    }
    inst_end(&b.decorations, start)
}

member_decorate :: proc(b: ^Module, id: u32, member: u32, dec: u32, args: ..u32) {
    start := inst_begin(&b.decorations, Op_MemberDecorate)
    inst_word(&b.decorations, id)
    inst_word(&b.decorations, member)
    inst_word(&b.decorations, dec)
    for a in args {
        inst_word(&b.decorations, a)
    }
    inst_end(&b.decorations, start)
}

glsl_import :: proc(b: ^Module) -> u32 {
    if b.ext_import_id != 0 {
        return b.ext_import_id
    }
    id := new_id(b)
    start := inst_begin(&b.imports, Op_ExtInstImport)
    inst_word(&b.imports, id)
    inst_string(&b.imports, "GLSL.std.450")
    inst_end(&b.imports, start)
    b.ext_import_id = id
    return id
}

report_unsupported :: proc(b: ^Module, span: d.Span, format: string, args: ..any) {
    if b.failed {
        return
    }
    b.failed = true
    message := fmt.aprintf(format, ..args, allocator = b.result.allocator)
    append(&b.result.diagnostics, d.Diagnostic {
        severity = .Error,
        code     = "spirv-unsupported",
        span     = span,
        message  = message,
    })
}

report_error :: proc(b: ^Module, span: d.Span, format: string, args: ..any) {
    if b.failed {
        return
    }
    b.failed = true
    message := fmt.aprintf(format, ..args, allocator = b.result.allocator)
    append(&b.result.diagnostics, d.Diagnostic {
        severity = .Error,
        code     = "spirv-error",
        span     = span,
        message  = message,
    })
}

// Compiles a validated IR module to a SPIR-V binary (word stream).
compile :: proc(m: ^ir.Module, options := Options{}) -> Result {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    result: Result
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

    b: Module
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
    b.int_consts = make(map[Int_Const_Key]u32, b.allocator)
    b.scalar_consts = make(map[Scalar_Const_Key]u32, b.allocator)
    b.null_types = make(map[ir.Type_Handle]u32, b.allocator)
    b.u32_consts = make(map[u32]u32, b.allocator)
    b.f32_consts = make(map[u32]u32, b.allocator)
    b.i32_consts = make(map[i32]u32, b.allocator)
    b.vector_type_ids = make(map[Vector_Key]u32, b.allocator)
    b.matrix_type_ids = make(map[Matrix_Key]u32, b.allocator)
    b.coop_matrix_type_ids = make(map[Coop_Matrix_Key]u32, b.allocator)
    b.image_type_ids = make(map[Image_Key]u32, b.allocator)
    b.pointer_types = make(map[Pointer_Key]u32, b.allocator)
    b.sampled_image_types = make(map[u32]u32, b.allocator)
    b.function_type_sig_cache = make(map[string]u32, b.allocator)
    b.used_spec_ids = make(map[u32]bool, b.allocator)
    b.decorated_blocks = make(map[u32]bool, b.allocator)
    b.global_wrapper_type = make(map[ir.Global_Handle]u32, b.allocator)
    b.function_variants = make([dynamic]Function_Variant, 0, 16, b.allocator)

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

    use_capability(&b, Cap_Shader)
    compile_module(&b)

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
        emit(&final, Op_Capability, cap)
    }
    for ext in b.extensions {
        start := inst_begin(&final, Op_Extension)
        inst_string(&final, ext)
        inst_end(&final, start)
    }
    append_section(&final, &b.imports)
    memory_model := u32(MemoryModel_GLSL450)
    if b.caps_used[Cap_VulkanMemoryModel] {
        memory_model = MemoryModel_Vulkan
    }
    emit(&final, Op_MemoryModel, 0, memory_model) // Logical addressing
    append_section(&final, &b.entry_points)
    append_section(&final, &b.exec_modes)
    append_section(&final, &b.debug_strings)
    append_section(&final, &b.debug)
    append_section(&final, &b.decorations)
    append_section(&final, &b.globals)
    append_section(&final, &b.functions)

    result.words = make([]u32, len(final), context.allocator)
    copy(result.words, final[:])
    return result
}

append_section :: proc(dst: ^[dynamic]u32, src: ^[dynamic]u32) {
    for w in src^ {
        append(dst, w)
    }
}
