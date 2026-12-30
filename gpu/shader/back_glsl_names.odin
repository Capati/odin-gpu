package shader
import "core:fmt"
import "core:strings"

/*
Identifier mangling for the GLSL ES 3.00 backend.

WGSL names are arbitrary Unicode identifiers, while GLSL ES 3.00 only accepts
`[A-Za-z0-9_]`, forbids a leading digit, forbids leading underscores
(reserved) and forbids `__` (reserved). Every emitted module-scope name
therefore goes through a fixed prefix (`u_`, `u_fn_`, `u_const_`,
`u_override_`, `u_struct_`, `f_`, `l_`, `a_`) plus `glsl_sanitize_ident_part`;
the reserved set is tracked in `e.module_names` so two different IR entities
never collide.

All returned strings are temp allocated and only live for one variant.
*/

/*
Turns an arbitrary IR name into the body of a GLSL identifier.

Inputs:

- `name`: raw IR name, possibly empty or containing illegal characters.

Returns:

- A temp-allocated string over `[A-Za-z0-9_]` with illegal bytes replaced by
  `_`, runs of `_` collapsed, and leading `_` stripped (leading underscores
  are reserved in GLSL). Never empty: falls back to `"x"`.

Note:

- The result may start with a digit; callers add a prefix via
  `glsl_mangle_ident`.
*/
glsl_sanitize_ident_part :: proc(name: string) -> string {
    // Build the sanitized copy byte by byte.
    sb := strings.builder_make(context.temp_allocator)
    prev_underscore := false
    for i in 0 ..< len(name) {
        c := name[i]
        valid :=
            (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
        if !valid {
            c = '_'
        }
        if c == '_' {
            if prev_underscore {
                continue
            }
            prev_underscore = true
        } else {
            prev_underscore = false
        }
        strings.write_byte(&sb, c)
    }
    // Drop leading underscores: GLSL reserves identifiers starting with `_`.
    result := strings.to_string(sb)
    for len(result) > 0 && result[0] == '_' {
        result = result[1:]
    }
    // Never hand back an empty identifier.
    if len(result) == 0 {
        return "x"
    }
    return result
}

/*
Prefixes a sanitized IR name so it is a legal GLSL identifier.

Inputs:

- `prefix`: reserved prefix such as `"u_"`.
- `name`: raw IR name.

Returns:

- Temp-allocated identifier `prefix + "n_" + part` when the sanitized part
  starts with a digit, `prefix + part` otherwise.
*/
glsl_mangle_ident :: proc(prefix, name: string) -> string {
    // A leading digit is illegal, so insert `n_` after the prefix.
    part := glsl_sanitize_ident_part(name)
    if len(part) > 0 && part[0] >= '0' && part[0] <= '9' {
        return strings.concatenate({prefix, "n_", part}, context.temp_allocator)
    }
    return strings.concatenate({prefix, part}, context.temp_allocator)
}

/*
Allocates a unique module-scope identifier.

Inputs:

- `e`: emitter owning the reserved-name set.
- `prefix`: name prefix.
- `name`: raw IR name.

Returns:

- A temp-allocated identifier not previously handed out by this emitter;
  collisions are resolved with a `_N` suffix.

Note:

- The name is recorded in `e.module_names`, so a second call with the same
  arguments yields a different identifier. Callers that need a stable name for
  one entity must cache it (see `glsl_ensure_*_name`).
*/
glsl_alloc_module_name :: proc(e: ^Glsl_Emitter, prefix, name: string) -> string {
    base := glsl_mangle_ident(prefix, name)
    candidate := base
    // Resolve collisions with another entity of the same sanitized name.
    suffix := 1
    for e.module_names[candidate] {
        candidate = fmt.aprintf("%s_%d", base, suffix, allocator = context.temp_allocator)
        suffix += 1
    }
    // Reserve the name for this variant.
    e.module_names[candidate] = true
    return candidate
}

/*
Returns (and on first use allocates) the GLSL name of a module global.

Inputs:

- `e`: emitter.
- `gh`: global handle.

Returns:

- Cached `u_<name>` identifier for the global.
*/
glsl_ensure_global_name :: proc(e: ^Glsl_Emitter, gh: Ir_Global_Handle) -> string {
    if name, ok := e.global_names[gh]; ok {
        return name
    }
    // First request for this global decides its name.
    g := e.m.globals[int(gh)]
    name := glsl_alloc_module_name(e, "u_", len(g.name) > 0 ? g.name : "global")
    e.global_names[gh] = name
    return name
}

/*
Returns (and on first use allocates) the GLSL name of a helper variant.

Inputs:

- `e`: emitter.
- `variant`: index into `e.function_variants`.

Returns:

- Cached `u_fn_<name>` identifier. Entry points are not renamed this way; they
  are emitted as `main`. Multiple specializations of one IR function receive
  distinct suffixed names.
*/
glsl_ensure_variant_name :: proc(e: ^Glsl_Emitter, variant: int) -> string {
    v := &e.function_variants[variant]
    if len(v.name) > 0 {
        return v.name
    }
    fn := e.m.functions[int(v.fn)]
    v.name = glsl_alloc_module_name(e, "u_fn_", len(fn.name) > 0 ? fn.name : "func")
    return v.name
}

/*
Returns (and on first use allocates) the GLSL name of a module constant.

Inputs:

- `e`: emitter.
- `ch`: constant handle.

Returns:

- Cached `u_const_<name>` identifier.
*/
glsl_ensure_constant_name :: proc(e: ^Glsl_Emitter, ch: Ir_Const_Handle) -> string {
    if name, ok := e.constant_names[ch]; ok {
        return name
    }
    // First request for this constant decides its name.
    c := e.m.constants[int(ch)]
    name := glsl_alloc_module_name(e, "u_const_", len(c.name) > 0 ? c.name : "const")
    e.constant_names[ch] = name
    return name
}

/*
Returns (and on first use allocates) the GLSL name of an override constant.

Inputs:

- `e`: emitter.
- `oh`: override handle.

Returns:

- Cached `u_override_<name>` identifier.
*/
glsl_ensure_override_name :: proc(e: ^Glsl_Emitter, oh: Ir_Override_Handle) -> string {
    if name, ok := e.override_names[oh]; ok {
        return name
    }
    // First request for this override decides its name.
    o := e.m.overrides[int(oh)]
    name := glsl_alloc_module_name(e, "u_override_", len(o.name) > 0 ? o.name : "override")
    e.override_names[oh] = name
    return name
}

/*
Allocates the struct type name and the field names of one IR struct type.

Inputs:

- `e`: emitter.
- `ty`: type handle (non-struct handles are ignored).

Note:

- Field names are deduplicated within the struct (`f_<name>`, then
  `f_<name>_N`), which matters because sanitizing can merge distinct WGSL
  member names. Idempotent: repeated calls keep the first allocation.
*/
glsl_ensure_struct_names :: proc(e: ^Glsl_Emitter, ty: Ir_Type_Handle) {
    if ty in e.struct_names {
        return
    }
    // Only struct types carry a type name worth emitting.
    t := ir_type_get(e.m, ty)
    st, ok := t.inner.(Ir_Struct_Type)
    if !ok {
        return
    }
    name := glsl_alloc_module_name(e, "u_struct_", len(st.name) > 0 ? st.name : "s")
    e.struct_names[ty] = name

    // Dedup field names inside this struct.
    used := make(map[string]bool, context.temp_allocator)
    defer delete(used)
    // One name per member.
    fields := make([]string, len(st.members), context.temp_allocator)
    for member, i in st.members {
        base := glsl_mangle_ident("f_", len(member.name) > 0 ? member.name : "m")
        candidate := base
        suffix := 1
        for used[candidate] {
            candidate = fmt.aprintf("%s_%d", base, suffix, allocator = context.temp_allocator)
            suffix += 1
        }
        used[candidate] = true
        fields[i] = candidate
    }
    // Cache the finished field list on the emitter.
    e.struct_fields[ty] = fields
}

/*
Returns the GLSL field name for member `index` of a struct type.

Inputs:

- `e`: emitter.
- `ty`: struct type handle.
- `index`: member index.

Returns:

- The mangled field name, or a unique `f_bad_<index>` placeholder when the
  type has no recorded field list or the index is out of range.
*/
glsl_struct_field_name :: proc(e: ^Glsl_Emitter, ty: Ir_Type_Handle, index: int) -> string {
    glsl_ensure_struct_names(e, ty)
    // Make sure the struct was named before looking the field up.
    fields, ok := e.struct_fields[ty]
    if !ok || index < 0 || index >= len(fields) {
        return fmt.aprintf("f_bad_%d", index, allocator = context.temp_allocator)
    }
    return fields[index]
}

/*
Returns (and on first use allocates) the GLSL name of a local variable.

Inputs:

- `e`: emitter.
- `lh`: local handle.

Returns:

- Cached `l_<handle>_<name>` identifier. The handle prefix keeps shadowed WGSL
  locals with the same name distinct in GLSL.
*/
glsl_local_name :: proc(e: ^Glsl_Emitter, lh: Ir_Local_Handle) -> string {
    if name, ok := e.local_names[lh]; ok {
        return name
    }
    // Include the handle so shadowed names stay distinct.
    info := e.m.locals[int(lh)]
    part := glsl_sanitize_ident_part(len(info.name) > 0 ? info.name : "local")
    // `l_<handle>_<name>` is unique across the whole variant.
    name := fmt.aprintf("l_%d_%s", u32(lh), part, allocator = context.temp_allocator)
    e.local_names[lh] = name
    return name
}

/*
Builds the GLSL name of a function parameter.

Inputs:

- `index`: parameter index.
- `name`: raw IR parameter name.

Returns:

- Temp-allocated `a_<index>_<name>`; unique per parameter position even when
  the IR leaves parameter names empty.
*/
glsl_arg_name :: proc(index: int, name: string) -> string {
    // The index keeps parameters with equal or empty names distinct.
    part := glsl_sanitize_ident_part(len(name) > 0 ? name : "arg")
    return fmt.aprintf("a_%d_%s", index, part, allocator = context.temp_allocator)
}

/*
Hands out a fresh temporary variable name.

Inputs:

- `e`: emitter owning the counter.
- `prefix`: caller-chosen prefix such as `"t"`.

Returns:

- Temp-allocated `<prefix><n>` with a monotonically increasing `n`, so
  temporaries never shadow each other inside a variant.
*/
glsl_fresh_temp :: proc(e: ^Glsl_Emitter, prefix: string) -> string {
    // Monotonic counter: no temporary can shadow another.
    name := fmt.aprintf("%s%d", prefix, e.temp_counter, allocator = context.temp_allocator)
    // Advance past the name just handed out.
    e.temp_counter += 1
    return name
}

/*
Assigns every module-scope name up front, before any emission.

Inputs:

- `e`: emitter whose scan results (`marked_types`, `used_globals`,
  `reachable`, `used_constants`, `used_overrides`) are already known.

Note:

- Allocating names before emission makes the mapping independent of emission
  order, so the generated text is deterministic and the binding sidecar can
  list globals in a stable order.
*/
glsl_prepare_module_names :: proc(e: ^Glsl_Emitter) {
    // Struct type names, in type index order.
    for i in 0 ..< len(e.m.types) {
        ty := Ir_Type_Handle(i)
        if !e.marked_types[ty] {
            continue
        }
        if _, ok := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); ok {
            glsl_ensure_struct_names(e, ty)
        }
    }
    // Global variable names.
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if e.used_globals[gh] {
            glsl_ensure_global_name(e, gh)
        }
    }
    // Helper function variant names (entry points are emitted as `main`).
    for vi in 0 ..< len(e.function_variants) {
        variant := &e.function_variants[vi]
        if !e.is_entry_fn[variant.fn] {
            glsl_ensure_variant_name(e, vi)
        }
    }
    // Named constant names.
    for i in 0 ..< len(e.m.constants) {
        ch := Ir_Const_Handle(i)
        if e.used_constants[ch] {
            glsl_ensure_constant_name(e, ch)
        }
    }
    // Override constant names.
    for i in 0 ..< len(e.m.overrides) {
        oh := Ir_Override_Handle(i)
        if e.used_overrides[oh] {
            glsl_ensure_override_name(e, oh)
        }
    }
}
