package artifact

import "core:mem"
import "core:strings"

/*
Wire codec for shader packages.

Little-endian encoding is explicit; no host struct is ever cast to wire bytes.
*/

PACKAGE_MAGIC :: [4]u8{'O', 'D', 'S', 'P'}
FORMAT_VERSION :: u16(1)
HEADER_SIZE :: 16
METADATA_HEADER_SIZE :: 36
TABLE_ENTRY_SIZE :: 16
SPIRV_MAGIC :: u32(0x07230203)

Encoder_Writer :: struct {
    buf:       [dynamic]u8,
    allocator: mem.Allocator,
}

Reader :: struct {
    data:      []u8,
    pos:       int,
    allocator: mem.Allocator,
}

// ---------------------------------------------------------------------------
// Low-level byte helpers
// ---------------------------------------------------------------------------

@(private = "file")
w_u8 :: proc(w: ^Encoder_Writer, v: u8) {
    append(&w.buf, v)
}

@(private = "file")
w_u16 :: proc(w: ^Encoder_Writer, v: u16) {
    append(&w.buf, u8(v), u8(v >> 8))
}

@(private = "file")
w_u32 :: proc(w: ^Encoder_Writer, v: u32) {
    append(&w.buf, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
}

@(private = "file")
w_u64 :: proc(w: ^Encoder_Writer, v: u64) {
    append(&w.buf, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24),
        u8(v >> 32), u8(v >> 40), u8(v >> 48), u8(v >> 56))
}

@(private = "file")
w_bool :: proc(w: ^Encoder_Writer, v: bool) {
    w_u8(w, 1 if v else 0)
}

@(private = "file")
w_string :: proc(w: ^Encoder_Writer, s: string) {
    w_u32(w, u32(len(s)))
    append(&w.buf, ..transmute([]u8)s)
}

@(private = "file")
get_u16 :: proc(data: []u8, off: int) -> (v: u16, ok: bool) {
    if off < 0 || off + 2 > len(data) {
        return 0, false
    }
    return u16(data[off]) | (u16(data[off + 1]) << 8), true
}

@(private = "file")
get_u32 :: proc(data: []u8, off: int) -> (v: u32, ok: bool) {
    if off < 0 || off + 4 > len(data) {
        return 0, false
    }
    return u32(data[off]) |
        (u32(data[off + 1]) << 8) |
        (u32(data[off + 2]) << 16) |
        (u32(data[off + 3]) << 24), true
}

@(private = "file")
get_u64 :: proc(data: []u8, off: int) -> (v: u64, ok: bool) {
    if off < 0 || off + 8 > len(data) {
        return 0, false
    }
    return u64(data[off]) |
        (u64(data[off + 1]) << 8) |
        (u64(data[off + 2]) << 16) |
        (u64(data[off + 3]) << 24) |
        (u64(data[off + 4]) << 32) |
        (u64(data[off + 5]) << 40) |
        (u64(data[off + 6]) << 48) |
        (u64(data[off + 7]) << 56), true
}

@(private = "file")
set_u16 :: proc(data: []u8, off: int, v: u16) {
    data[off] = u8(v)
    data[off + 1] = u8(v >> 8)
}

@(private = "file")
set_u32 :: proc(data: []u8, off: int, v: u32) {
    data[off] = u8(v)
    data[off + 1] = u8(v >> 8)
    data[off + 2] = u8(v >> 16)
    data[off + 3] = u8(v >> 24)
}

@(private = "file")
align8 :: proc(n: u64) -> u64 {
    return (n + 7) & ~u64(7)
}

// ---------------------------------------------------------------------------
// Reader helpers
// ---------------------------------------------------------------------------

@(private = "file")
r_remaining :: proc(r: ^Reader) -> int {
    return len(r.data) - r.pos
}

@(private = "file")
r_bytes :: proc(r: ^Reader, n: int) -> (out: []u8, ok: bool) {
    if n < 0 || n > r_remaining(r) {
        return nil, false
    }
    out = r.data[r.pos:r.pos + n]
    r.pos += n
    return out, true
}

@(private = "file")
r_u8 :: proc(r: ^Reader) -> (v: u8, ok: bool) {
    if r.pos >= len(r.data) {
        return 0, false
    }
    v = r.data[r.pos]
    r.pos += 1
    return v, true
}

@(private = "file")
r_u16 :: proc(r: ^Reader) -> (v: u16, ok: bool) {
    b, bok := r_bytes(r, 2)
    if !bok {
        return 0, false
    }
    return u16(b[0]) | (u16(b[1]) << 8), true
}

@(private = "file")
r_u32 :: proc(r: ^Reader) -> (v: u32, ok: bool) {
    b, bok := r_bytes(r, 4)
    if !bok {
        return 0, false
    }
    return u32(b[0]) | (u32(b[1]) << 8) | (u32(b[2]) << 16) | (u32(b[3]) << 24), true
}

@(private = "file")
r_u64 :: proc(r: ^Reader) -> (v: u64, ok: bool) {
    b, bok := r_bytes(r, 8)
    if !bok {
        return 0, false
    }
    return u64(b[0]) | (u64(b[1]) << 8) | (u64(b[2]) << 16) | (u64(b[3]) << 24) |
        (u64(b[4]) << 32) | (u64(b[5]) << 40) | (u64(b[6]) << 48) | (u64(b[7]) << 56), true
}

@(private = "file")
r_bool :: proc(r: ^Reader) -> (v: bool, ok: bool) {
    b, bok := r_u8(r)
    if !bok || b > 1 {
        return false, false
    }
    return b == 1, true
}

@(private = "file")
r_enum :: proc(r: ^Reader, min_value: u8, max_value: u8) -> (v: u8, ok: bool) {
    b, bok := r_u8(r)
    if !bok || b < min_value || b > max_value {
        return 0, false
    }
    return b, true
}

@(private = "file")
r_string :: proc(r: ^Reader) -> (s: string, ok: bool) {
    n, nok := r_u32(r)
    if !nok || int(n) > r_remaining(r) {
        return "", false
    }
    bytes, bok := r_bytes(r, int(n))
    if !bok {
        return "", false
    }
    for b in bytes {
        if b == 0 {
            return "", false
        }
    }
    return strings.clone(string(bytes), r.allocator), true
}

@(private = "file")
r_count :: proc(r: ^Reader) -> (count: u32, ok: bool) {
    count, ok = r_u32(r)
    if !ok {
        return 0, false
    }
    if int(count) > r_remaining(r) {
        return 0, false
    }
    return count, true
}

// ---------------------------------------------------------------------------
// Encoder: metadata body
// ---------------------------------------------------------------------------

@(private = "file")
write_const_value :: proc(w: ^Encoder_Writer, value: Const_Value, depth: int) -> bool {
    if depth > 8 {
        return false
    }
    w_u8(w, u8(value.kind))
    switch value.kind {
    case .Zero:
        return true
    case .Scalar:
        w_u8(w, u8(value.scalar_kind))
        switch value.scalar_kind {
        case .Bool:
            v, ok := value.scalar.(bool)
            if !ok { return false }
            w_bool(w, v)
        case .I32:
            v, ok := value.scalar.(i32)
            if !ok { return false }
            w_u32(w, u32(v))
        case .U32:
            v, ok := value.scalar.(u32)
            if !ok { return false }
            w_u32(w, v)
        case .F32:
            v, ok := value.scalar.(f32)
            if !ok { return false }
            w_u32(w, transmute(u32)v)
        case .F16:
            v, ok := value.scalar.(f16)
            if !ok { return false }
            w_u16(w, transmute(u16)v)
        case .I64:
            v, ok := value.scalar.(i64)
            if !ok { return false }
            w_u64(w, u64(v))
        case .U64:
            v, ok := value.scalar.(u64)
            if !ok { return false }
            w_u64(w, v)
        case .F64:
            v, ok := value.scalar.(f64)
            if !ok { return false }
            w_u64(w, transmute(u64)v)
        }
        return true
    case .Composite:
        w_u8(w, u8(value.scalar_kind))
        w_u32(w, u32(len(value.components)))
        for child in value.components {
            if !write_const_value(w, child, depth + 1) {
                return false
            }
        }
        return true
    }
    return false
}

@(private = "file")
write_io_type :: proc(w: ^Encoder_Writer, t: Io_Type) {
    w_u8(w, u8(t.dimension))
    w_u8(w, u8(t.scalar))
    w_u8(w, t.columns)
    w_u8(w, t.rows)
}

@(private = "file")
write_io_var :: proc(w: ^Encoder_Writer, v: Io_Var) {
    w_string(w, v.name)
    write_io_type(w, v.io_type)
    w_u32(w, v.array_size)
    w_bool(w, v.is_builtin)
    w_u8(w, u8(v.builtin))
    w_u32(w, v.location)
    w_bool(w, v.invariant)
    w_bool(w, v.per_primitive)
    w_bool(w, v.has_blend_src)
    if v.has_blend_src {
        w_u32(w, v.blend_src)
    }
    w_bool(w, v.has_interpolation)
    if v.has_interpolation {
        w_u8(w, u8(v.interpolation.type))
        w_u8(w, u8(v.interpolation.sampling))
    }
    w_u8(w, u8(v.depth_mode))
}

@(private = "file")
write_io_vars :: proc(w: ^Encoder_Writer, vars: []Io_Var) {
    w_u32(w, u32(len(vars)))
    for v in vars {
        write_io_var(w, v)
    }
}

@(private = "file")
write_binding :: proc(w: ^Encoder_Writer, b: Binding_Metadata) {
    w_string(w, b.name)
    w_u32(w, b.group)
    w_u32(w, b.binding)
    w_u8(w, u8(b.kind))
    w_u8(w, u8(b.address_space))
    w_u8(w, u8(b.access))
    w_u32(w, b.layout.size)
    w_u32(w, b.layout.align)
    w_bool(w, b.has_min_binding_size)
    if b.has_min_binding_size {
        w_u32(w, b.min_binding_size)
    }
    w_bool(w, b.is_binding_array)
    w_bool(w, b.has_binding_array_size)
    if b.has_binding_array_size {
        w_u32(w, b.binding_array_size)
    }
    w_bool(w, b.has_image)
    if b.has_image {
        w_u8(w, u8(b.image.class))
        w_u8(w, u8(b.image.dimension))
        w_u8(w, u8(b.image.scalar))
        w_u8(w, u8(b.image.format))
        w_u8(w, u8(b.image.access))
    }
    w_bool(w, b.has_storage_texture)
    if b.has_storage_texture {
        w_u8(w, u8(b.storage_texture.access))
        w_u8(w, u8(b.storage_texture.format))
        w_u8(w, u8(b.storage_texture.dimension))
    }
    w_bool(w, b.has_sampler)
    if b.has_sampler {
        w_bool(w, b.sampler_comparison)
    }
}

@(private = "file")
write_immediate :: proc(w: ^Encoder_Writer, m: Immediate_Metadata) {
    w_string(w, m.name)
    w_u32(w, m.layout.size)
    w_u32(w, m.layout.align)
}

@(private = "file")
write_override :: proc(w: ^Encoder_Writer, o: Override_Metadata) -> bool {
    w_string(w, o.name)
    w_bool(w, o.has_id)
    if o.has_id {
        w_u32(w, o.id)
    }
    w_u32(w, o.layout.size)
    w_u32(w, o.layout.align)
    w_u8(w, u8(o.scalar_kind))
    w_u8(w, o.vector_size)
    w_bool(w, o.has_default)
    w_bool(w, o.has_const_default)
    if o.has_const_default {
        if !write_const_value(w, o.default_value, 0) {
            return false
        }
    }
    w_u32(w, u32(len(o.spec_ids)))
    for id in o.spec_ids {
        w_u32(w, id)
    }
    return true
}

@(private = "file")
write_d3d11_entry :: proc(w: ^Encoder_Writer, d: D3D11_Entry_Metadata) {
    w_u32(w, u32(len(d.bindings)))
    for b in d.bindings {
        w_u32(w, b.group)
        w_u32(w, b.binding)
        w_u8(w, u8(b.class))
        w_u32(w, b.space)
        w_u32(w, b.register)
        w_u8(w, u8(b.role))
    }
    w_u32(w, u32(len(d.resources)))
    for r in d.resources {
        w_u8(w, u8(r.class))
        w_u32(w, r.space)
        w_u32(w, r.register)
    }
    w_u32(w, u32(len(d.inputs)))
    for i in d.inputs {
        w_string(w, i.semantic_name)
        w_u32(w, i.semantic_index)
        w_u8(w, u8(i.component_type))
        w_u8(w, i.mask)
        w_u32(w, i.shader_location)
        w_bool(w, i.has_shader_location)
    }
    w_bool(w, d.builtins.uses_vertex_id)
    w_bool(w, d.builtins.uses_instance_id)
    w_bool(w, d.builtins.has_offset_contract)
    w_u32(w, d.internal_space)
    w_u32(w, d.internal_register)
    w_bool(w, d.has_immediate)
    if d.has_immediate {
        w_u32(w, d.immediate_space)
        w_u32(w, d.immediate_register)
        w_u32(w, d.immediate_size)
    }
    w_u32(w, u32(len(d.external_textures)))
    for e in d.external_textures {
        w_u32(w, e.group)
        w_u32(w, e.binding)
        for target in e.planes {
            w_u32(w, target.space)
            w_u32(w, target.register)
        }
        w_u32(w, e.params.space)
        w_u32(w, e.params.register)
    }
}

@(private = "file")
write_gl_entry :: proc(w: ^Encoder_Writer, g: GL_Entry_Metadata) {
    w_u32(w, u32(len(g.blocks)))
    for b in g.blocks {
        w_u32(w, b.group)
        w_u32(w, b.binding)
        w_string(w, b.glsl_name)
        w_bool(w, b.storage_writable)
    }
    w_u32(w, u32(len(g.ssbos)))
    for b in g.ssbos {
        w_u32(w, b.group)
        w_u32(w, b.binding)
        w_string(w, b.glsl_name)
        w_bool(w, b.storage_writable)
    }
    w_u32(w, u32(len(g.images)))
    for img in g.images {
        w_u32(w, img.group)
        w_u32(w, img.binding)
        w_string(w, img.glsl_name)
        w_u8(w, u8(img.dimension))
        w_u8(w, u8(img.format))
        w_u8(w, u8(img.access))
    }
    w_u32(w, u32(len(g.samplers)))
    for s in g.samplers {
        w_u32(w, s.texture_group)
        w_u32(w, s.texture_binding)
        w_bool(w, s.has_sampler)
        if s.has_sampler {
            w_u32(w, s.sampler_group)
            w_u32(w, s.sampler_binding)
        }
        w_string(w, s.glsl_name)
        w_u8(w, u8(s.dimension))
        w_u8(w, u8(s.sample_type))
        w_bool(w, s.comparison)
    }
    w_u32(w, u32(len(g.immediates)))
    for im in g.immediates {
        w_u32(w, im.offset)
        w_u32(w, im.size_bytes)
        w_u8(w, u8(im.kind))
        w_string(w, im.glsl_name)
    }
    w_u32(w, g.immediate_size)
}

@(private = "file")
write_entry :: proc(w: ^Encoder_Writer, e: Entry_Metadata) {
    w_string(w, e.name)
    w_u8(w, u8(e.stage))
    w_u32(w, e.workgroup_size[0])
    w_u32(w, e.workgroup_size[1])
    w_u32(w, e.workgroup_size[2])
    w_bool(w, e.has_subgroup_size)
    if e.has_subgroup_size {
        w_u32(w, e.subgroup_size)
    }
    w_bool(w, e.has_early_depth_test)
    if e.has_early_depth_test {
        w_bool(w, e.early_depth_test.force)
        w_bool(w, e.early_depth_test.has_conservative)
        if e.early_depth_test.has_conservative {
            w_u8(w, u8(e.early_depth_test.conservative))
        }
    }
    write_io_vars(w, e.inputs)
    write_io_vars(w, e.outputs)
    w_u32(w, u32(len(e.used_bindings)))
    for b in e.used_bindings { w_u32(w, b) }
    w_u32(w, u32(len(e.used_immediates)))
    for im in e.used_immediates { w_u32(w, im) }
    w_bool(w, e.has_d3d11)
    if e.has_d3d11 {
        write_d3d11_entry(w, e.d3d11)
    }
    w_bool(w, e.has_gl)
    if e.has_gl {
        write_gl_entry(w, e.gl)
    }
    w_bool(w, e.has_mesh_output)
    if e.has_mesh_output {
        w_string(w, e.mesh_output.name)
        w_u32(w, e.mesh_output.max_vertices)
        w_u32(w, e.mesh_output.max_primitives)
        w_bool(w, e.mesh_output.has_point_index)
    }
    w_bool(w, e.has_task_payload)
    if e.has_task_payload {
        w_string(w, e.task_payload_name)
    }
    w_bool(w, e.has_incoming_payload)
    if e.has_incoming_payload {
        w_string(w, e.incoming_payload_name)
    }
}

@(private = "file")
write_payload_config :: proc(w: ^Encoder_Writer, kind: Section_Kind, cfg: Payload_Config) -> bool {
    switch kind {
    case .Spirv:
        c, ok := cfg.(Spirv_Config)
        if !ok { return false }
        w_u8(w, c.version_major)
        w_u8(w, c.version_minor)
        w_bool(w, c.integer_dot_product)
        w_bool(w, c.zero_initialize_workgroup_memory)
        return true
    case .Dxbc, .Hlsl:
        c, ok := cfg.(D3D_Compiler_Config)
        if !ok { return false }
        w_u8(w, u8(c.shader_model))
        w_u8(w, u8(c.compiler))
        w_string(w, c.compiler_version)
        w_u32(w, u32(len(c.compiler_flags)))
        for f in c.compiler_flags {
            w_string(w, f)
        }
        w_string(w, c.hlsl_entry)
        w_string(w, c.profile)
        w_string(w, c.source_hash)
        return true
    case .Glsl:
        c, ok := cfg.(Glsl_Config)
        if !ok { return false }
        w_u8(w, u8(c.target))
        return true
    case .Wgsl:
        _, ok := cfg.(Wgsl_Config)
        return ok
    case .Metadata:
    }
    return false
}

@(private = "file")
write_payload_metadata :: proc(
    w: ^Encoder_Writer,
    p: Payload_Metadata,
    payloads: []Section_View,
) -> bool {
    if int(p.section_index) == 0 || int(p.section_index) > len(payloads) {
        return false
    }
    kind := payloads[int(p.section_index) - 1].kind
    w_u32(w, p.section_index)
    w_u8(w, u8(p.backend))
    w_u32(w, p.entry_index)
    w_u8(w, u8(p.stage))
    return write_payload_config(w, kind, p.config)
}

@(private = "file")
encode_metadata_body :: proc(
    meta: Metadata,
    payloads: []Section_View,
    allocator: mem.Allocator,
) -> (bytes: []u8, err: string) {
    w := Encoder_Writer {
        allocator = allocator,
    }
    w.buf.allocator = allocator
    // Fixed metadata header.
    w_u64(&w, transmute(u64)meta.required_language_features)
    w_u32(&w, 0) // metadata_size patched below
    w_u32(&w, meta.validation_limits.max_compute_workgroup_size_x)
    w_u32(&w, meta.validation_limits.max_compute_workgroup_size_y)
    w_u32(&w, meta.validation_limits.max_compute_workgroup_size_z)
    w_u32(&w, meta.validation_limits.max_compute_invocations_per_workgroup)
    w_u32(&w, meta.validation_limits.max_bind_groups)
    w_u32(&w, meta.validation_limits.max_bindings_per_bind_group)

    w_u32(&w, u32(len(meta.entries)))
    for e in meta.entries { write_entry(&w, e) }
    w_u32(&w, u32(len(meta.bindings)))
    for b in meta.bindings { write_binding(&w, b) }
    w_u32(&w, u32(len(meta.immediates)))
    for m in meta.immediates { write_immediate(&w, m) }
    w_u32(&w, u32(len(meta.overrides)))
    for o in meta.overrides {
        if !write_override(&w, o) {
            delete(w.buf)
            return nil, "invalid override metadata"
        }
    }
    w_u32(&w, u32(len(meta.payloads)))
    for p in meta.payloads {
        if !write_payload_metadata(&w, p, payloads) {
            delete(w.buf)
            return nil, "invalid payload configuration"
        }
    }
    if u64(len(w.buf)) > u64(max(u32)) {
        delete(w.buf)
        return nil, "metadata section too large"
    }
    set_u32(w.buf[:], 8, u32(len(w.buf)))
    return w.buf[:], ""
}

// ---------------------------------------------------------------------------
// Validation shared by encoder and decoder
// ---------------------------------------------------------------------------

@(private = "file")
payload_config_matches :: proc(kind: Section_Kind, backend: Backend_Kind, cfg: Payload_Config) -> bool {
    switch kind {
    case .Spirv:
        _, ok := cfg.(Spirv_Config)
        return ok && backend == .Vulkan
    case .Dxbc, .Hlsl:
        _, ok := cfg.(D3D_Compiler_Config)
        return ok && backend == .D3D11
    case .Glsl:
        _, ok := cfg.(Glsl_Config)
        return ok && backend == .GL
    case .Wgsl:
        _, ok := cfg.(Wgsl_Config)
        return ok && backend == .WebGPU
    case .Metadata:
    }
    return false
}

@(private = "file")
validate_payload_bytes :: proc(kind: Section_Kind, data: []u8) -> string {
    switch kind {
    case .Spirv:
        if len(data) < 20 || len(data) % 4 != 0 {
            return "SPIR-V payload has an invalid length"
        }
        magic, ok := get_u32(data, 0)
        if !ok || magic != SPIRV_MAGIC {
            return "SPIR-V payload has an invalid magic number"
        }
    case .Dxbc:
        if len(data) < 4 || string(data[:4]) != "DXBC" {
            return "DXBC payload has an invalid magic number"
        }
    case .Hlsl, .Glsl, .Wgsl:
        if len(data) == 0 {
            return "shader text payload is empty"
        }
    case .Metadata:
        return "metadata is not a payload"
    }
    return ""
}

@(private = "file")
spirv_payload_version :: proc(data: []u8) -> (major, minor: u8, ok: bool) {
    if len(data) < 8 {
        return 0, 0, false
    }
    version, version_ok := get_u32(data, 4)
    if !version_ok {
        return 0, 0, false
    }
    return u8((version >> 16) & 0xFF), u8((version >> 8) & 0xFF), true
}

@(private = "file")
const_value_valid :: proc(value: Const_Value, depth: int) -> bool {
    if depth > 8 {
        return false
    }
    switch value.kind {
    case .Zero:
        return true
    case .Scalar:
        switch value.scalar_kind {
        case .Bool:
            v, ok := value.scalar.(bool)
            _, _ = v, ok
            return ok
        case .I32:
            _, ok := value.scalar.(i32)
            return ok
        case .U32:
            _, ok := value.scalar.(u32)
            return ok
        case .F32:
            _, ok := value.scalar.(f32)
            return ok
        case .F16:
            _, ok := value.scalar.(f16)
            return ok
        case .I64:
            _, ok := value.scalar.(i64)
            return ok
        case .U64:
            _, ok := value.scalar.(u64)
            return ok
        case .F64:
            _, ok := value.scalar.(f64)
            return ok
        }
    case .Composite:
        if int(value.scalar_kind) < int(Scalar_Kind.Bool) ||
           int(value.scalar_kind) > int(Scalar_Kind.F64) {
            return false
        }
        for child in value.components {
            if !const_value_valid(child, depth + 1) {
                return false
            }
        }
        return true
    }
    return false
}

@(private = "file")
stage_valid_entry :: proc(stage: Stage) -> bool {
    return stage == .Vertex || stage == .Fragment || stage == .Compute ||
           stage == .Task || stage == .Mesh || stage == .Ray_Generation ||
           stage == .Miss || stage == .Any_Hit || stage == .Closest_Hit
}

@(private = "file")
validate_metadata_payloads :: proc(meta: Metadata, payloads: []Section_View) -> string {
    if transmute(u64)meta.required_language_features & ~LANGUAGE_FEATURE_KNOWN_MASK != 0 {
        return "unknown language feature bit"
    }
    for &entry in meta.entries {
        if !stage_valid_entry(entry.stage) {
            return "entry point has an unsupported stage"
        }
        if entry.has_mesh_output {
            if entry.stage != .Mesh {
                return "mesh output metadata requires a mesh entry point"
            }
            if len(entry.mesh_output.name) == 0 {
                return "mesh output metadata requires a variable name"
            }
        } else if entry.stage == .Mesh {
            return "mesh entry point requires mesh output metadata"
        }
        if entry.has_task_payload {
            if entry.stage != .Task && entry.stage != .Mesh {
                return "task payload metadata requires a task or mesh entry point"
            }
            if len(entry.task_payload_name) == 0 {
                return "task payload metadata requires a variable name"
            }
        }
        if entry.has_incoming_payload {
            if entry.stage != .Miss && entry.stage != .Any_Hit &&
               entry.stage != .Closest_Hit {
                return "incoming payload metadata requires a miss, any-hit or closest-hit entry point"
            }
            if len(entry.incoming_payload_name) == 0 {
                return "incoming payload metadata requires a variable name"
            }
        }
        for idx in entry.used_bindings {
            if int(idx) >= len(meta.bindings) {
                return "entry point used_bindings index out of range"
            }
        }
        for idx in entry.used_immediates {
            if int(idx) >= len(meta.immediates) {
                return "entry point used_immediates index out of range"
            }
        }
    }
    for override in meta.overrides {
        if int(override.scalar_kind) < int(Scalar_Kind.Bool) ||
           int(override.scalar_kind) > int(Scalar_Kind.F64) {
            return "override has an invalid scalar kind"
        }
        if override.vector_size != 0 &&
           (override.vector_size < 2 || override.vector_size > 4) {
            return "override has an invalid vector size"
        }
        if override.has_const_default {
            if !override.has_default {
                return "override default value has no initializer"
            }
            if !const_value_valid(override.default_value, 0) {
                return "override has an invalid default value"
            }
        }
    }

    known_payloads := 0
    for &section in payloads {
        if section.kind == .Metadata {
            return "payload sections cannot have kind Metadata"
        }
        if section.flags & ~SECTION_FLAG_OPTIONAL != 0 {
            return "unknown section flag bits"
        }
        switch section.kind {
        case .Spirv, .Dxbc, .Hlsl, .Glsl, .Wgsl:
            if section.flags != 0 {
                return "known payload sections must have zero flags"
            }
            known_payloads += 1
            if len(section.data) == 0 {
                return "payload section is empty"
            }
            if err := validate_payload_bytes(section.kind, section.data); err != "" {
                return err
            }
        case .Metadata:
            unreachable()
        case:
            if section.flags & SECTION_FLAG_OPTIONAL == 0 {
                return "unknown section kind requires the optional flag"
            }
        }
    }

    if len(meta.payloads) != known_payloads {
        return "payload metadata records must match known payload sections one-to-one"
    }
    seen := make([]bool, len(payloads), context.temp_allocator)
    defer delete(seen, context.temp_allocator)
    identity_seen: u64 = 0
    _ = identity_seen
    glsl_target_seen := false
    glsl_target: GLSL_Target

    for p in meta.payloads {
        if int(p.section_index) == 0 || int(p.section_index) > len(payloads) {
            return "payload metadata section_index out of range"
        }
        idx := int(p.section_index) - 1
        if seen[idx] {
            return "duplicate payload metadata record"
        }
        seen[idx] = true
        view := payloads[idx]
        kind := view.kind
        if !payload_config_matches(kind, p.backend, p.config) {
            return "payload kind, backend and config do not match"
        }
        switch kind {
        case .Spirv:
            if p.entry_index != NO_ENTRY || p.stage != .None {
                return "module-wide payload must use NO_ENTRY and Stage.None"
            }
            cfg, cfg_ok := p.config.(Spirv_Config)
            if !cfg_ok {
                return "SPIR-V payload metadata is not a SPIR-V config"
            }
            major, minor, version_ok := spirv_payload_version(view.data)
            if !version_ok || major != cfg.version_major || minor != cfg.version_minor {
                return "SPIR-V payload header version does not match metadata"
            }
        case .Wgsl:
            if p.entry_index != NO_ENTRY || p.stage != .None {
                return "module-wide payload must use NO_ENTRY and Stage.None"
            }
        case .Dxbc, .Hlsl:
            if int(p.entry_index) >= len(meta.entries) {
                return "payload entry_index out of range"
            }
            entry := meta.entries[int(p.entry_index)]
            if p.stage != entry.stage {
                return "payload stage does not match its entry point"
            }
            if !entry.has_d3d11 {
                return "DXBC/HLSL payload requires D3D11 metadata on its entry point"
            }
        case .Glsl:
            if int(p.entry_index) >= len(meta.entries) {
                return "payload entry_index out of range"
            }
            entry := meta.entries[int(p.entry_index)]
            if p.stage != entry.stage {
                return "payload stage does not match its entry point"
            }
            if !entry.has_gl {
                return "GLSL payload requires GL metadata on its entry point"
            }
            cfg, _ := p.config.(Glsl_Config)
            if !glsl_target_seen {
                glsl_target_seen = true
                glsl_target = cfg.target
            } else if cfg.target != glsl_target {
                return "a package may contain only one GLSL target"
            }
        case .Metadata:
        }
    }
    for &set, idx in seen {
        if known_kind(payloads[idx].kind) && !set {
            return "known payload section has no metadata record"
        }
        if !known_kind(payloads[idx].kind) && set {
            return "unknown optional section must not have a metadata record"
        }
    }
    // Duplicate identity check, excluding the record itself.
    for p, i in meta.payloads {
        for q, j in meta.payloads {
            if i >= j {
                continue
            }
            if p.backend == q.backend &&
               p.entry_index == q.entry_index &&
               p.stage == q.stage &&
               payloads[int(p.section_index) - 1].kind == payloads[int(q.section_index) - 1].kind {
                return "duplicate payload identity"
            }
        }
    }
    return ""
}

@(private = "file")
known_kind :: proc(kind: Section_Kind) -> bool {
    switch kind {
    case .Spirv, .Dxbc, .Hlsl, .Glsl, .Wgsl:
        return true
    case .Metadata:
    }
    return false
}

// ---------------------------------------------------------------------------
// Decoder
// ---------------------------------------------------------------------------

@(private = "file")
decode_const_value :: proc(r: ^Reader, depth: int) -> (value: Const_Value, ok: bool) {
    if depth > 8 {
        return {}, false
    }
    k, kok := r_enum(r, 1, 3)
    if !kok {
        return {}, false
    }
    value.kind = Const_Kind(k)
    switch value.kind {
    case .Zero:
        return value, true
    case .Scalar:
        sk, skok := r_enum(r, u8(Scalar_Kind.Bool), u8(Scalar_Kind.F64))
        if !skok {
            return {}, false
        }
        value.scalar_kind = Scalar_Kind(sk)
        switch value.scalar_kind {
        case .Bool:
            v, bok := r_bool(r)
            if !bok { return {}, false }
            value.scalar = v
        case .I32:
            v, bok := r_u32(r)
            if !bok { return {}, false }
            value.scalar = i32(v)
        case .U32:
            v, bok := r_u32(r)
            if !bok { return {}, false }
            value.scalar = v
        case .F32:
            v, bok := r_u32(r)
            if !bok { return {}, false }
            value.scalar = transmute(f32)v
        case .F16:
            v, bok := r_u16(r)
            if !bok { return {}, false }
            value.scalar = transmute(f16)v
        case .I64:
            v, bok := r_u64(r)
            if !bok { return {}, false }
            value.scalar = i64(v)
        case .U64:
            v, bok := r_u64(r)
            if !bok { return {}, false }
            value.scalar = v
        case .F64:
            v, bok := r_u64(r)
            if !bok { return {}, false }
            value.scalar = transmute(f64)v
        }
        return value, true
    case .Composite:
        sk, skok := r_enum(r, u8(Scalar_Kind.Bool), u8(Scalar_Kind.F64))
        if !skok {
            return {}, false
        }
        value.scalar_kind = Scalar_Kind(sk)
        count, cok := r_count(r)
        if !cok {
            return {}, false
        }
        components := make([dynamic]Const_Value, 0, min(int(count), 64), r.allocator)
        for _ in 0 ..< count {
            child, child_ok := decode_const_value(r, depth + 1)
            if !child_ok {
                return {}, false
            }
            append(&components, child)
        }
        value.components = components[:]
        return value, true
    }
    return {}, false
}

@(private = "file")
read_io_type :: proc(r: ^Reader) -> (t: Io_Type, ok: bool) {
    d, dok := r_enum(r, 1, 3)
    if !dok { return {}, false }
    s, sok := r_enum(r, u8(Scalar_Kind.Bool), u8(Scalar_Kind.F64))
    if !sok { return {}, false }
    columns, cok := r_u8(r)
    if !cok { return {}, false }
    rows, rok := r_u8(r)
    if !rok { return {}, false }
    return Io_Type{dimension = Io_Dimension(d), scalar = Scalar_Kind(s), columns = columns, rows = rows}, true
}

@(private = "file")
read_io_var :: proc(r: ^Reader) -> (v: Io_Var, ok: bool) {
    name, nok := r_string(r)
    if !nok { return {}, false }
    v.name = name
    io_type, iok := read_io_type(r)
    if !iok { return {}, false }
    v.io_type = io_type
    if v.array_size, ok = r_u32(r); !ok { return {}, false }
    if v.is_builtin, ok = r_bool(r); !ok { return {}, false }
    b, bok := r_enum(r, 0, u8(Builtin.Hit_Barycentrics))
    if !bok { return {}, false }
    v.builtin = Builtin(b)
    if v.location, ok = r_u32(r); !ok { return {}, false }
    if v.invariant, ok = r_bool(r); !ok { return {}, false }
    if v.per_primitive, ok = r_bool(r); !ok { return {}, false }
    if v.has_blend_src, ok = r_bool(r); !ok { return {}, false }
    if v.has_blend_src {
        if v.blend_src, ok = r_u32(r); !ok { return {}, false }
    }
    if v.has_interpolation, ok = r_bool(r); !ok { return {}, false }
    if v.has_interpolation {
        it, itok := r_enum(r, 1, 4)
        if !itok { return {}, false }
        isamp, isok := r_enum(r, 0, 5)
        if !isok { return {}, false }
        v.interpolation = Interpolation{type = Interpolation_Type(it), sampling = Interpolation_Sampling(isamp)}
    }
    dm, dmok := r_enum(r, 0, 2)
    if !dmok { return {}, false }
    v.depth_mode = Builtin_Depth_Mode(dm)
    return v, true
}

@(private = "file")
read_io_vars :: proc(r: ^Reader) -> (out: []Io_Var, ok: bool) {
    count, cok := r_count(r)
    if !cok { return nil, false }
    arr := make([dynamic]Io_Var, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        v, vok := read_io_var(r)
        if !vok { return nil, false }
        append(&arr, v)
    }
    return arr[:], true
}

@(private = "file")
read_binding :: proc(r: ^Reader) -> (b: Binding_Metadata, ok: bool) {
    if b.name, ok = r_string(r); !ok { return {}, false }
    if b.group, ok = r_u32(r); !ok { return {}, false }
    if b.binding, ok = r_u32(r); !ok { return {}, false }
    kind, kind_ok := r_enum(r, 1, u8(Resource_Kind.Acceleration_Structure))
    if !kind_ok { return {}, false }
    b.kind = Resource_Kind(kind)
    space, space_ok := r_enum(r, 1, 7)
    if !space_ok { return {}, false }
    b.address_space = Address_Space(space)
    access, access_ok := r_enum(r, 1, 4)
    if !access_ok { return {}, false }
    b.access = Access_Mode(access)
    if b.layout.size, ok = r_u32(r); !ok { return {}, false }
    if b.layout.align, ok = r_u32(r); !ok { return {}, false }
    if b.has_min_binding_size, ok = r_bool(r); !ok { return {}, false }
    if b.has_min_binding_size {
        if b.min_binding_size, ok = r_u32(r); !ok { return {}, false }
    }
    if b.is_binding_array, ok = r_bool(r); !ok { return {}, false }
    if b.has_binding_array_size, ok = r_bool(r); !ok { return {}, false }
    if b.has_binding_array_size {
        if b.binding_array_size, ok = r_u32(r); !ok { return {}, false }
    }
    if b.has_image, ok = r_bool(r); !ok { return {}, false }
    if b.has_image {
        cl, clok := r_enum(r, 1, 4); if !clok { return {}, false }
        dim, dimok := r_enum(r, 1, 7); if !dimok { return {}, false }
        sk, skok := r_enum(r, u8(Scalar_Kind.Bool), u8(Scalar_Kind.F64)); if !skok { return {}, false }
        fmtv, fmtok := r_enum(r, 1, u8(Texel_Format.Bgra8_Unorm)); if !fmtok { return {}, false }
        acc, accok := r_enum(r, 1, 4); if !accok { return {}, false }
        b.image = Image_Info{
            class = Image_Class(cl), dimension = Image_Dimension(dim),
            scalar = Scalar_Kind(sk), format = Texel_Format(fmtv), access = Access_Mode(acc),
        }
    }
    if b.has_storage_texture, ok = r_bool(r); !ok { return {}, false }
    if b.has_storage_texture {
        acc, accok := r_enum(r, 1, 4); if !accok { return {}, false }
        fmtv, fmtok := r_enum(r, 1, u8(Texel_Format.Bgra8_Unorm)); if !fmtok { return {}, false }
        dim, dimok := r_enum(r, 1, 7); if !dimok { return {}, false }
        b.storage_texture = Storage_Texture_Info{access = Access_Mode(acc), format = Texel_Format(fmtv), dimension = Image_Dimension(dim)}
    }
    if b.has_sampler, ok = r_bool(r); !ok { return {}, false }
    if b.has_sampler {
        if b.sampler_comparison, ok = r_bool(r); !ok { return {}, false }
    }
    return b, true
}

@(private = "file")
read_immediate :: proc(r: ^Reader) -> (m: Immediate_Metadata, ok: bool) {
    if m.name, ok = r_string(r); !ok { return {}, false }
    if m.layout.size, ok = r_u32(r); !ok { return {}, false }
    if m.layout.align, ok = r_u32(r); !ok { return {}, false }
    return m, true
}

@(private = "file")
read_override :: proc(r: ^Reader) -> (o: Override_Metadata, ok: bool) {
    if o.name, ok = r_string(r); !ok { return {}, false }
    if o.has_id, ok = r_bool(r); !ok { return {}, false }
    if o.has_id {
        if o.id, ok = r_u32(r); !ok { return {}, false }
    }
    if o.layout.size, ok = r_u32(r); !ok { return {}, false }
    if o.layout.align, ok = r_u32(r); !ok { return {}, false }
    sk, skok := r_enum(r, u8(Scalar_Kind.Bool), u8(Scalar_Kind.F64))
    if !skok { return {}, false }
    o.scalar_kind = Scalar_Kind(sk)
    if o.vector_size, ok = r_u8(r); !ok { return {}, false }
    if o.has_default, ok = r_bool(r); !ok { return {}, false }
    if o.has_const_default, ok = r_bool(r); !ok { return {}, false }
    if o.has_const_default {
        cv, cvok := decode_const_value(r, 0)
        if !cvok { return {}, false }
        o.default_value = cv
    }
    count, cok := r_count(r)
    if !cok { return {}, false }
    ids := make([dynamic]u32, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        id, idok := r_u32(r)
        if !idok { return {}, false }
        append(&ids, id)
    }
    o.spec_ids = ids[:]
    return o, true
}

@(private = "file")
read_d3d11_entry :: proc(r: ^Reader) -> (d: D3D11_Entry_Metadata, ok: bool) {
    count, cok := r_count(r)
    if !cok { return {}, false }
    bindings := make([dynamic]D3D11_Binding, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        group, gok := r_u32(r); if !gok { return {}, false }
        binding, bok := r_u32(r); if !bok { return {}, false }
        class, clok := r_enum(r, 1, 4); if !clok { return {}, false }
        space, spok := r_u32(r); if !spok { return {}, false }
        reg, rok := r_u32(r); if !rok { return {}, false }
        role, rlok := r_enum(r, 1, 5); if !rlok { return {}, false }
        append(&bindings, D3D11_Binding{group=group, binding=binding, class=D3D11_Register_Class(class), space=space, register=reg, role=D3D11_Binding_Role(role)})
    }
    d.bindings = bindings[:]
    count, cok = r_count(r); if !cok { return {}, false }
    resources := make([dynamic]D3D11_Resource, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        class, clok := r_enum(r, 1, 4); if !clok { return {}, false }
        space, spok := r_u32(r); if !spok { return {}, false }
        reg, rok := r_u32(r); if !rok { return {}, false }
        append(&resources, D3D11_Resource{class=D3D11_Register_Class(class), space=space, register=reg})
    }
    d.resources = resources[:]
    count, cok = r_count(r); if !cok { return {}, false }
    inputs := make([dynamic]D3D11_Vertex_Input, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        name, nok := r_string(r); if !nok { return {}, false }
        index, iok := r_u32(r); if !iok { return {}, false }
        comp, compok := r_enum(r, 1, 4); if !compok { return {}, false }
        mask, mok := r_u8(r); if !mok { return {}, false }
        loc, lok := r_u32(r); if !lok { return {}, false }
        has_loc, hlok := r_bool(r); if !hlok { return {}, false }
        append(&inputs, D3D11_Vertex_Input{semantic_name=name, semantic_index=index, component_type=D3D11_Component_Type(comp), mask=mask, shader_location=loc, has_shader_location=has_loc})
    }
    d.inputs = inputs[:]
    if d.builtins.uses_vertex_id, ok = r_bool(r); !ok { return {}, false }
    if d.builtins.uses_instance_id, ok = r_bool(r); !ok { return {}, false }
    if d.builtins.has_offset_contract, ok = r_bool(r); !ok { return {}, false }
    if d.internal_space, ok = r_u32(r); !ok { return {}, false }
    if d.internal_register, ok = r_u32(r); !ok { return {}, false }
    if d.has_immediate, ok = r_bool(r); !ok { return {}, false }
    if d.has_immediate {
        if d.immediate_space, ok = r_u32(r); !ok { return {}, false }
        if d.immediate_register, ok = r_u32(r); !ok { return {}, false }
        if d.immediate_size, ok = r_u32(r); !ok { return {}, false }
    }
    count, cok = r_count(r); if !cok { return {}, false }
    exts := make([dynamic]D3D11_External_Texture, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        group, gok := r_u32(r); if !gok { return {}, false }
        binding, bok := r_u32(r); if !bok { return {}, false }
        ex: D3D11_External_Texture
        ex.group = group; ex.binding = binding
        for p in 0 ..< 3 {
            if ex.planes[p].space, ok = r_u32(r); !ok { return {}, false }
            if ex.planes[p].register, ok = r_u32(r); !ok { return {}, false }
        }
        if ex.params.space, ok = r_u32(r); !ok { return {}, false }
        if ex.params.register, ok = r_u32(r); !ok { return {}, false }
        append(&exts, ex)
    }
    d.external_textures = exts[:]
    return d, true
}

@(private = "file")
read_gl_entry :: proc(r: ^Reader) -> (g: GL_Entry_Metadata, ok: bool) {
    read_blocks :: proc(r: ^Reader) -> (out: []GL_Block, ok: bool) {
        count, cok := r_count(r)
        if !cok { return nil, false }
        arr := make([dynamic]GL_Block, 0, min(int(count), 64), r.allocator)
        for _ in 0 ..< count {
            group, gok := r_u32(r); if !gok { return nil, false }
            binding, bok := r_u32(r); if !bok { return nil, false }
            name, nok := r_string(r); if !nok { return nil, false }
            w, wok := r_bool(r); if !wok { return nil, false }
            append(&arr, GL_Block{group=group, binding=binding, glsl_name=name, storage_writable=w})
        }
        return arr[:], true
    }
    if g.blocks, ok = read_blocks(r); !ok { return {}, false }
    if g.ssbos, ok = read_blocks(r); !ok { return {}, false }
    count, cok := r_count(r)
    if !cok { return {}, false }
    images := make([dynamic]GL_Image, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        group, gok := r_u32(r); if !gok { return {}, false }
        binding, bok := r_u32(r); if !bok { return {}, false }
        name, nok := r_string(r); if !nok { return {}, false }
        dim, dimok := r_enum(r, 1, 7); if !dimok { return {}, false }
        fmtv, fmtok := r_enum(r, 1, u8(Texel_Format.Bgra8_Unorm)); if !fmtok { return {}, false }
        acc, accok := r_enum(r, 1, 4); if !accok { return {}, false }
        append(&images, GL_Image{group=group, binding=binding, glsl_name=name, dimension=Image_Dimension(dim), format=Texel_Format(fmtv), access=Access_Mode(acc)})
    }
    g.images = images[:]
    count, cok = r_count(r)
    if !cok { return {}, false }
    samplers := make([dynamic]GL_Sampler, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        s: GL_Sampler
        if s.texture_group, ok = r_u32(r); !ok { return {}, false }
        if s.texture_binding, ok = r_u32(r); !ok { return {}, false }
        if s.has_sampler, ok = r_bool(r); !ok { return {}, false }
        if s.has_sampler {
            if s.sampler_group, ok = r_u32(r); !ok { return {}, false }
            if s.sampler_binding, ok = r_u32(r); !ok { return {}, false }
        }
        if s.glsl_name, ok = r_string(r); !ok { return {}, false }
        dim, dimok := r_enum(r, 1, 7); if !dimok { return {}, false }
        s.dimension = Image_Dimension(dim)
        st, stok := r_enum(r, 0, 5); if !stok { return {}, false }
        s.sample_type = Texture_Sample_Type(st)
        if s.comparison, ok = r_bool(r); !ok { return {}, false }
        append(&samplers, s)
    }
    g.samplers = samplers[:]
    count, cok = r_count(r)
    if !cok { return {}, false }
    immediates := make([dynamic]GL_Immediate, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        offset, ook := r_u32(r); if !ook { return {}, false }
        size, sok := r_u32(r); if !sok { return {}, false }
        kind, kok := r_enum(r, 1, u8(Immediate_Kind.Mat4x4)); if !kok { return {}, false }
        name, nok := r_string(r); if !nok { return {}, false }
        append(&immediates, GL_Immediate{offset=offset, size_bytes=size, kind=Immediate_Kind(kind), glsl_name=name})
    }
    g.immediates = immediates[:]
    if g.immediate_size, ok = r_u32(r); !ok { return {}, false }
    return g, true
}

@(private = "file")
read_entry :: proc(r: ^Reader) -> (e: Entry_Metadata, ok: bool) {
    if e.name, ok = r_string(r); !ok { return {}, false }
    st, stok := r_enum(r, 0, u8(Stage.Closest_Hit)); if !stok { return {}, false }
    e.stage = Stage(st)
    for i in 0 ..< 3 {
        if e.workgroup_size[i], ok = r_u32(r); !ok { return {}, false }
    }
    if e.has_subgroup_size, ok = r_bool(r); !ok { return {}, false }
    if e.has_subgroup_size {
        if e.subgroup_size, ok = r_u32(r); !ok { return {}, false }
    }
    if e.has_early_depth_test, ok = r_bool(r); !ok { return {}, false }
    if e.has_early_depth_test {
        if e.early_depth_test.force, ok = r_bool(r); !ok { return {}, false }
        if e.early_depth_test.has_conservative, ok = r_bool(r); !ok { return {}, false }
        if e.early_depth_test.has_conservative {
            cd, cdok := r_enum(r, 1, 3); if !cdok { return {}, false }
            e.early_depth_test.conservative = Conservative_Depth(cd)
        }
    }
    if e.inputs, ok = read_io_vars(r); !ok { return {}, false }
    if e.outputs, ok = read_io_vars(r); !ok { return {}, false }
    count, cok := r_count(r); if !cok { return {}, false }
    used_b := make([dynamic]u32, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        v, vok := r_u32(r); if !vok { return {}, false }
        append(&used_b, v)
    }
    e.used_bindings = used_b[:]
    count, cok = r_count(r); if !cok { return {}, false }
    used_i := make([dynamic]u32, 0, min(int(count), 64), r.allocator)
    for _ in 0 ..< count {
        v, vok := r_u32(r); if !vok { return {}, false }
        append(&used_i, v)
    }
    e.used_immediates = used_i[:]
    if e.has_d3d11, ok = r_bool(r); !ok { return {}, false }
    if e.has_d3d11 {
        d, dok := read_d3d11_entry(r)
        if !dok { return {}, false }
        e.d3d11 = d
    }
    if e.has_gl, ok = r_bool(r); !ok { return {}, false }
    if e.has_gl {
        g, gok := read_gl_entry(r)
        if !gok { return {}, false }
        e.gl = g
    }
    if e.has_mesh_output, ok = r_bool(r); !ok { return {}, false }
    if e.has_mesh_output {
        name, name_ok := r_string(r); if !name_ok { return {}, false }
        max_vertices, vok := r_u32(r); if !vok { return {}, false }
        max_primitives, pok := r_u32(r); if !pok { return {}, false }
        has_point_index, point_ok := r_bool(r); if !point_ok { return {}, false }
        e.mesh_output = Mesh_Output_Metadata {
            name           = name,
            max_vertices   = max_vertices,
            max_primitives = max_primitives,
            has_point_index = has_point_index,
        }
    }
    if e.has_task_payload, ok = r_bool(r); !ok { return {}, false }
    if e.has_task_payload {
        if e.task_payload_name, ok = r_string(r); !ok { return {}, false }
    }
    if e.has_incoming_payload, ok = r_bool(r); !ok { return {}, false }
    if e.has_incoming_payload {
        if e.incoming_payload_name, ok = r_string(r); !ok { return {}, false }
    }
    return e, true
}

@(private = "file")
read_payload_config :: proc(r: ^Reader, kind: Section_Kind) -> (cfg: Payload_Config, ok: bool) {
    switch kind {
    case .Spirv:
        vmaj, mok := r_u8(r); if !mok { return nil, false }
        vmin, vnok := r_u8(r); if !vnok { return nil, false }
        idot, dotok := r_bool(r); if !dotok { return nil, false }
        zinit, zok := r_bool(r); if !zok { return nil, false }
        return Spirv_Config{version_major=vmaj, version_minor=vmin, integer_dot_product=idot, zero_initialize_workgroup_memory=zinit}, true
    case .Dxbc, .Hlsl:
        model, mok := r_enum(r, 1, u8(Hlsl_Shader_Model.V6_9)); if !mok { return nil, false }
        comp, cok := r_enum(r, 1, 3); if !cok { return nil, false }
        version, vok := r_string(r); if !vok { return nil, false }
        count, cntok := r_count(r); if !cntok { return nil, false }
        flags := make([dynamic]string, 0, min(int(count), 32), r.allocator)
        for _ in 0 ..< count {
            f, fok := r_string(r); if !fok { return nil, false }
            append(&flags, f)
        }
        entry, eok := r_string(r); if !eok { return nil, false }
        profile, pok := r_string(r); if !pok { return nil, false }
        source_hash, hok := r_string(r); if !hok { return nil, false }
        return D3D_Compiler_Config{shader_model=Hlsl_Shader_Model(model), compiler=Hlsl_Compiler(comp), compiler_version=version, compiler_flags=flags[:], hlsl_entry=entry, profile=profile, source_hash=source_hash}, true
    case .Glsl:
        target, tok := r_enum(r, 1, u8(GLSL_Target.Gl_4_5)); if !tok { return nil, false }
        return Glsl_Config{target=GLSL_Target(target)}, true
    case .Wgsl:
        return Wgsl_Config{}, true
    case .Metadata:
    }
    return nil, false
}

@(private = "file")
read_payload_metadata :: proc(r: ^Reader, sections: []Section_View) -> (p: Payload_Metadata, ok: bool) {
    if p.section_index, ok = r_u32(r); !ok { return {}, false }
    if int(p.section_index) == 0 || int(p.section_index) >= len(sections) {
        return {}, false
    }
    kind := sections[int(p.section_index)].kind
    if !known_kind(kind) {
        return {}, false
    }
    backend, bok := r_enum(r, 1, 4); if !bok { return {}, false }
    p.backend = Backend_Kind(backend)
    if p.entry_index, ok = r_u32(r); !ok { return {}, false }
    st, stok := r_enum(r, 0, u8(Stage.Closest_Hit)); if !stok { return {}, false }
    p.stage = Stage(st)
    cfg, cok := read_payload_config(r, kind)
    if !cok { return {}, false }
    p.config = cfg
    return p, true
}

@(private = "file")
decode_metadata_section :: proc(
    section: []u8,
    sections: []Section_View,
    allocator: mem.Allocator,
) -> (meta: Metadata, err: string) {
    if len(section) < METADATA_HEADER_SIZE {
        return {}, "metadata section is too small"
    }
    features, fok := get_u64(section, 0)
    if !fok { return {}, "truncated metadata header" }
    meta_size, mok := get_u32(section, 8)
    if !mok || int(meta_size) != len(section) {
        return {}, "metadata_size does not match section length"
    }
    if features & ~LANGUAGE_FEATURE_KNOWN_MASK != 0 {
        return {}, "unknown language feature bit"
    }
    meta.required_language_features = transmute(Language_Feature_Set)features
    meta.validation_limits.max_compute_workgroup_size_x, _ = get_u32(section, 12)
    meta.validation_limits.max_compute_workgroup_size_y, _ = get_u32(section, 16)
    meta.validation_limits.max_compute_workgroup_size_z, _ = get_u32(section, 20)
    meta.validation_limits.max_compute_invocations_per_workgroup, _ = get_u32(section, 24)
    meta.validation_limits.max_bind_groups, _ = get_u32(section, 28)
    meta.validation_limits.max_bindings_per_bind_group, _ = get_u32(section, 32)

    r := Reader{data = section, pos = METADATA_HEADER_SIZE, allocator = allocator}

    entries_count, ecok := r_count(&r)
    if !ecok { return {}, "invalid entry count" }
    entries := make([dynamic]Entry_Metadata, 0, min(int(entries_count), 64), allocator)
    for _ in 0 ..< entries_count {
        e, eok := read_entry(&r)
        if !eok { return {}, "invalid entry metadata" }
        append(&entries, e)
    }
    meta.entries = entries[:]

    bindings_count, bcok := r_count(&r)
    if !bcok { return {}, "invalid binding count" }
    bindings := make([dynamic]Binding_Metadata, 0, min(int(bindings_count), 64), allocator)
    for _ in 0 ..< bindings_count {
        b, bok := read_binding(&r)
        if !bok { return {}, "invalid binding metadata" }
        append(&bindings, b)
    }
    meta.bindings = bindings[:]

    immediates_count, ick := r_count(&r)
    if !ick { return {}, "invalid immediate count" }
    immediates := make([dynamic]Immediate_Metadata, 0, min(int(immediates_count), 64), allocator)
    for _ in 0 ..< immediates_count {
        m, iok := read_immediate(&r)
        if !iok { return {}, "invalid immediate metadata" }
        append(&immediates, m)
    }
    meta.immediates = immediates[:]

    overrides_count, ock := r_count(&r)
    if !ock { return {}, "invalid override count" }
    overrides := make([dynamic]Override_Metadata, 0, min(int(overrides_count), 64), allocator)
    for _ in 0 ..< overrides_count {
        o, ook := read_override(&r)
        if !ook { return {}, "invalid override metadata" }
        append(&overrides, o)
    }
    meta.overrides = overrides[:]

    payloads_count, pck := r_count(&r)
    if !pck { return {}, "invalid payload record count" }
    payloads := make([dynamic]Payload_Metadata, 0, min(int(payloads_count), 64), allocator)
    for _ in 0 ..< payloads_count {
        p, pok := read_payload_metadata(&r, sections)
        if !pok { return {}, "invalid payload metadata" }
        append(&payloads, p)
    }
    meta.payloads = payloads[:]

    if r.pos != len(section) {
        return {}, "metadata section has trailing bytes"
    }
    return meta, ""
}

// ---------------------------------------------------------------------------
// Public codec API
// ---------------------------------------------------------------------------

@(private = "file")
validate_payload_sections_encoder :: proc(
    meta: ^Metadata,
    payload_sections: []Payload_Section,
) -> string {
    views := make([]Section_View, len(payload_sections), context.temp_allocator)
    defer delete(views, context.temp_allocator)
    for s, i in payload_sections {
        views[i] = Section_View{kind = s.kind, flags = s.flags, data = s.data}
    }
    return validate_metadata_payloads(meta^, views)
}

/*
Encodes `meta` and the payload sections into a single package.

`payload_sections` become section indices 1..len(payload_sections) in order.
The returned bytes are owned by `allocator`.
*/
encode_package :: proc(
    meta: Metadata,
    payload_sections: []Payload_Section,
    allocator: mem.Allocator,
) -> (data: []u8, err: string) {
    views := make([]Section_View, len(payload_sections), context.temp_allocator)
    defer delete(views, context.temp_allocator)
    for s, i in payload_sections {
        views[i] = Section_View{kind = s.kind, flags = s.flags, data = s.data}
    }
    if verr := validate_metadata_payloads(meta, views); verr != "" {
        return nil, verr
    }
    meta_bytes, merr := encode_metadata_body(meta, views, allocator)
    if merr != "" {
        return nil, merr
    }
    defer delete(meta_bytes, allocator)

    section_count := u64(len(payload_sections)) + 1
    table_end := u64(HEADER_SIZE) + section_count * u64(TABLE_ENTRY_SIZE)
    meta_offset := table_end
    meta_end := meta_offset + u64(len(meta_bytes))
    cursor := meta_end
    payload_offsets := make([]u64, len(payload_sections), context.temp_allocator)
    defer delete(payload_offsets, context.temp_allocator)
    for section, i in payload_sections {
        off := align8(cursor)
        payload_offsets[i] = off
        cursor = off + u64(len(section.data))
    }
    total := cursor
    if total > u64(max(u32)) {
        return nil, "package exceeds the 32-bit size limit"
    }
    out := make([]u8, int(total), allocator)
    out[0] = PACKAGE_MAGIC[0]
    out[1] = PACKAGE_MAGIC[1]
    out[2] = PACKAGE_MAGIC[2]
    out[3] = PACKAGE_MAGIC[3]
    set_u16(out, 4, FORMAT_VERSION)
    set_u16(out, 6, HEADER_SIZE)
    set_u32(out, 8, 0)
    set_u32(out, 12, u32(section_count))

    // Metadata section entry.
    set_u16(out, HEADER_SIZE + 0, u16(Section_Kind.Metadata))
    set_u16(out, HEADER_SIZE + 2, 0)
    set_u32(out, HEADER_SIZE + 4, 0)
    set_u32(out, HEADER_SIZE + 8, u32(meta_offset))
    set_u32(out, HEADER_SIZE + 12, u32(len(meta_bytes)))

    for section, i in payload_sections {
        entry_off := int(HEADER_SIZE + (u64(i) + 1) * u64(TABLE_ENTRY_SIZE))
        set_u16(out, entry_off + 0, u16(section.kind))
        set_u16(out, entry_off + 2, 0)
        set_u32(out, entry_off + 4, section.flags)
        set_u32(out, entry_off + 8, u32(payload_offsets[i]))
        set_u32(out, entry_off + 12, u32(len(section.data)))
    }
    copy(out[int(meta_offset):int(meta_offset) + len(meta_bytes)], meta_bytes)
    for section, i in payload_sections {
        off := int(payload_offsets[i])
        copy(out[off:off + len(section.data)], section.data)
    }
    return out, ""
}

package_destroy :: proc(pkg: ^Decoded_Package) {
    if pkg == nil {
        return
    }
    if pkg.backing_allocator.procedure != nil {
        mem.dynamic_arena_destroy(&pkg.arena)
    }
    pkg^ = {}
}

/*
Decodes and validates a package. All allocations come from `backing_allocator`
and are owned by `pkg.arena`; release with `package_destroy`.
*/
decode_package :: proc(
    data: []u8,
    backing_allocator: mem.Allocator,
    out: ^Decoded_Package,
) -> (err: string) {
    out^ = {}
    out.backing_allocator = backing_allocator
    mem.dynamic_arena_init(&out.arena, backing_allocator, backing_allocator)
    out.allocator = mem.dynamic_arena_allocator(&out.arena)
    out.source = data

    fail :: proc(pkg: ^Decoded_Package, msg: string) -> string {
        package_destroy(pkg)
        return msg
    }

    if len(data) < HEADER_SIZE {
        return fail(out, "package is smaller than the header")
    }
    if data[0] != PACKAGE_MAGIC[0] || data[1] != PACKAGE_MAGIC[1] ||
       data[2] != PACKAGE_MAGIC[2] || data[3] != PACKAGE_MAGIC[3] {
        return fail(out, "invalid package magic")
    }
    version, vok := get_u16(data, 4)
    if !vok || version != FORMAT_VERSION {
        return fail(out, "unsupported package format version")
    }
    header_size, hok := get_u16(data, 6)
    if !hok || header_size != HEADER_SIZE {
        return fail(out, "invalid package header size")
    }
    flags, flok := get_u32(data, 8)
    if !flok || flags != 0 {
        return fail(out, "unsupported package header flags")
    }
    section_count, scok := get_u32(data, 12)
    if !scok || section_count == 0 {
        return fail(out, "package has no sections")
    }
    table_bytes := u64(section_count) * u64(TABLE_ENTRY_SIZE)
    table_end := u64(HEADER_SIZE) + table_bytes
    if table_end > u64(len(data)) {
        return fail(out, "section table exceeds package size")
    }
    sections := make([]Section_View, int(section_count), out.allocator)
    prev_end: u64 = table_end
    for i in 0 ..< int(section_count) {
        entry_off := HEADER_SIZE + i * TABLE_ENTRY_SIZE
        kind_raw, kok := get_u16(data, entry_off)
        if !kok { return fail(out, "truncated section table") }
        reserved, rok := get_u16(data, entry_off + 2)
        if !rok { return fail(out, "truncated section table") }
        if reserved != 0 {
            return fail(out, "section table reserved field is nonzero")
        }
        sec_flags, sfok := get_u32(data, entry_off + 4)
        if !sfok { return fail(out, "truncated section table") }
        if sec_flags & ~SECTION_FLAG_OPTIONAL != 0 {
            return fail(out, "unknown section flags")
        }
        offset, ook := get_u32(data, entry_off + 8)
        if !ook { return fail(out, "truncated section table") }
        length, lok := get_u32(data, entry_off + 12)
        if !lok { return fail(out, "truncated section table") }

        known := kind_raw >= 1 && kind_raw <= 6
        if known {
            if sec_flags != 0 {
                return fail(out, "known sections must have zero flags")
            }
        } else {
            if sec_flags & SECTION_FLAG_OPTIONAL == 0 {
                return fail(out, "unknown section kind requires the optional flag")
            }
        }
        if i == 0 && kind_raw != u16(Section_Kind.Metadata) {
            return fail(out, "first section must be metadata")
        }
        if i > 0 && kind_raw == u16(Section_Kind.Metadata) {
            return fail(out, "duplicate metadata section")
        }
        if length == 0 {
            return fail(out, "section has zero length")
        }
        if offset % 8 != 0 {
            return fail(out, "section offset is not 8-byte aligned")
        }
        end := u64(offset) + u64(length)
        if end > u64(len(data)) || end < u64(offset) {
            return fail(out, "section extends past package end")
        }
        if i == 0 {
            if u64(offset) != table_end {
                return fail(out, "metadata section does not follow the section table")
            }
        } else {
            if u64(offset) < prev_end {
                return fail(out, "sections overlap or are out of order")
            }
            expected := align8(prev_end)
            if u64(offset) != expected {
                return fail(out, "sections are not packed with canonical alignment")
            }
            for pad in int(prev_end) ..< int(offset) {
                if data[pad] != 0 {
                    return fail(out, "section alignment padding is nonzero")
                }
            }
        }
        kind_view := Section_Kind(0)
        if known {
            kind_view = Section_Kind(kind_raw)
        }
        sections[i] = Section_View{
            kind  = kind_view,
            flags = sec_flags,
            data  = data[int(offset):int(end)],
        }
        prev_end = end
    }
    if prev_end != u64(len(data)) {
        return fail(out, "package has trailing bytes")
    }
    out.sections = sections

    meta_section := sections[0].data
    // Decode payload metadata requires payload section kinds; unknown optional
    // sections use kind 0, so payload records cannot reference them.
    meta, merr := decode_metadata_section(meta_section, sections, out.allocator)
    if merr != "" {
        return fail(out, merr)
    }
    out.metadata = meta
    payload_views := sections[1:]
    if verr := validate_metadata_payloads(out.metadata, payload_views); verr != "" {
        return fail(out, verr)
    }
    return ""
}

