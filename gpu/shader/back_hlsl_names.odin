package shader
import "core:fmt"
import "core:strings"

/*
Identifier mangling and module-scope naming for the HLSL backend.

Every name that reaches the generated HLSL is sanitized and prefixed, so a WGSL identifier can
never collide with an HLSL keyword, with a name the backend generates itself, or with another
WGSL declaration of a different kind. Names are cached on the emitter per handle, and the
temporary allocator owns every string returned here.
*/

/*
Turns an arbitrary WGSL identifier into an HLSL-safe identifier fragment.

Inputs:

- `name`: the source identifier; may be empty or contain any byte.

Returns:

- The sanitized fragment: bytes that are not ASCII alphanumerics or '_' become '_', runs of '_'
  collapse to one, leading '_' are stripped, and an empty result becomes "x".

Note:

- The result is allocated with the temporary allocator. Digits are kept, so the caller is
  responsible for rejecting a leading digit.
*/
hlsl_sanitize_ident_part :: proc(name: string) -> string {
    // Bytes that cannot appear in an HLSL identifier fold to '_', and
    // consecutive underscores collapse so different names cannot collide.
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
    result := strings.to_string(sb)
    for len(result) > 0 && result[0] == '_' {
        result = result[1:]
    }
    if len(result) == 0 {
        return "x"
    }
    return result
}

/*
Builds a prefixed HLSL identifier out of an arbitrary WGSL name.

Inputs:

- `prefix`: fixed prefix that marks the kind of declaration, for example "u_".
- `name`: the WGSL name to sanitize and place after the prefix.

Returns:

- The prefixed identifier, with an "n_" separator inserted for a leading digit so the result is
  a valid HLSL identifier.

Note:

- The result is allocated with the temporary allocator.
*/
hlsl_mangle_ident :: proc(prefix, name: string) -> string {
    // Sanitize first, then insert the separator for a leading digit.
    part := hlsl_sanitize_ident_part(name)
    if len(part) > 0 && part[0] >= '0' && part[0] <= '9' {
        return strings.concatenate({prefix, "n_", part}, context.temp_allocator)
    }
    return strings.concatenate({prefix, part}, context.temp_allocator)
}

/*
Allocates a module-unique HLSL name for one declaration.

Inputs:

- `e`: emitter whose `module_names` set records every name handed out so far.
- `prefix`: kind prefix for the mangled name.
- `name`: the WGSL name of the declaration.

Returns:

- A unique name; a collision with an earlier name gets a "_1", "_2", ... suffix.

Note:

- The returned name stays owned by the temporary allocator and is registered in `e.module_names`
  before it is returned.
*/
hlsl_alloc_module_name :: proc(e: ^Hlsl_Emitter, prefix, name: string) -> string {
    // Bump the suffix until the name is free across the whole module.
    base := hlsl_mangle_ident(prefix, name)
    candidate := base
    suffix := 1
    for e.module_names[candidate] {
        candidate = fmt.aprintf("%s_%d", base, suffix, allocator = context.temp_allocator)
        suffix += 1
    }
    e.module_names[candidate] = true
    return candidate
}

/*
Returns the HLSL name of a WGSL global, allocating it on first use.

Inputs:

- `e`: HLSL emitter.
- `gh`: global handle.

Returns:

- The cached "u_" prefixed name; an unnamed global falls back to "u_global".
*/
hlsl_ensure_global_name :: proc(e: ^Hlsl_Emitter, gh: Ir_Global_Handle) -> string {
    // Named after the WGSL global, with a fallback for anonymous globals.
    if name, ok := e.global_names[gh]; ok {
        return name
    }
    g := e.m.globals[int(gh)]
    name := hlsl_alloc_module_name(e, "u_", len(g.name) > 0 ? g.name : "global")
    e.global_names[gh] = name
    return name
}

/*
Returns the HLSL name of a non-entry WGSL function, allocating it on first use.

Inputs:

- `e`: HLSL emitter.
- `fh`: function handle.

Returns:

- The cached "u_fn_" prefixed name; an unnamed function falls back to "u_fn_func".
*/
hlsl_ensure_function_name :: proc(e: ^Hlsl_Emitter, fh: Ir_Function_Handle) -> string {
    // Named after the WGSL function, with a fallback for anonymous functions.
    if name, ok := e.function_names[fh]; ok {
        return name
    }
    fn := e.m.functions[int(fh)]
    name := hlsl_alloc_module_name(e, "u_fn_", len(fn.name) > 0 ? fn.name : "func")
    e.function_names[fh] = name
    return name
}

/*
Returns the HLSL name of a module-scope constant, allocating it on first use.

Inputs:

- `e`: HLSL emitter.
- `ch`: constant handle.

Returns:

- The cached "u_const_" prefixed name; an unnamed constant falls back to "u_const_const".
*/
hlsl_ensure_constant_name :: proc(e: ^Hlsl_Emitter, ch: Ir_Const_Handle) -> string {
    // Named after the WGSL constant, with a fallback for anonymous constants.
    if name, ok := e.constant_names[ch]; ok {
        return name
    }
    c := e.m.constants[int(ch)]
    name := hlsl_alloc_module_name(e, "u_const_", len(c.name) > 0 ? c.name : "const")
    e.constant_names[ch] = name
    return name
}

/*
Returns the HLSL name of a pipeline-overridable constant, allocating it on first use.

Inputs:

- `e`: HLSL emitter.
- `oh`: override handle.

Returns:

- The cached "u_override_" prefixed name; an unnamed override falls back to
  "u_override_override".

Note:

- Overrides are emitted as `static const` globals, so they share the module namespace with the
  other declarations named here.
*/
hlsl_ensure_override_name :: proc(e: ^Hlsl_Emitter, oh: Ir_Override_Handle) -> string {
    // Named after the WGSL override, with a fallback for anonymous overrides.
    if name, ok := e.override_names[oh]; ok {
        return name
    }
    o := e.m.overrides[int(oh)]
    name := hlsl_alloc_module_name(e, "u_override_", len(o.name) > 0 ? o.name : "override")
    e.override_names[oh] = name
    return name
}

/*
Mangles the HLSL type name and member names of one struct type.

Inputs:

- `e`: HLSL emitter; the type name is cached in `e.struct_names` and the member names in
  `e.struct_fields`.
- `ty`: type handle of the struct to name.

Note:

- Handles that are not structs are ignored, so callers may pass any type handle. Member names
  get an "f_" prefix and are made unique inside the struct, so two WGSL members that mangle to
  the same fragment cannot merge.
*/
hlsl_ensure_struct_names :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle) {
    if ty in e.struct_names {
        return
    }
    t := ir_type_get(e.m, ty)
    st, ok := t.inner.(Ir_Struct_Type)
    if !ok {
        return
    }
    name := hlsl_alloc_module_name(e, "u_struct_", len(st.name) > 0 ? st.name : "s")
    e.struct_names[ty] = name

    used := make(map[string]bool, context.temp_allocator)
    defer delete(used)
    fields := make([]string, len(st.members), context.temp_allocator)
    // Members are named after their WGSL names and deduplicated in order.
    for member, i in st.members {
        base := hlsl_mangle_ident("f_", len(member.name) > 0 ? member.name : "m")
        candidate := base
        suffix := 1
        for used[candidate] {
            candidate = fmt.aprintf("%s_%d", base, suffix, allocator = context.temp_allocator)
            suffix += 1
        }
        used[candidate] = true
        fields[i] = candidate
    }
    e.struct_fields[ty] = fields
}

/*
Returns the mangled HLSL field name for one struct member.

Inputs:

- `e`: HLSL emitter.
- `ty`: type handle of the struct.
- `index`: member index inside the struct.

Returns:

- The field name, or a "f_bad_<index>" placeholder when the member does not exist, so emission
  can continue and report the real problem later.
*/
hlsl_struct_field_name :: proc(e: ^Hlsl_Emitter, ty: Ir_Type_Handle, index: int) -> string {
    // Resolve struct names lazily in case the type was not named yet.
    hlsl_ensure_struct_names(e, ty)
    fields, ok := e.struct_fields[ty]
    if !ok || index < 0 || index >= len(fields) {
        return fmt.aprintf("f_bad_%d", index, allocator = context.temp_allocator)
    }
    return fields[index]
}

/*
Returns the HLSL name of a function-local variable.

Inputs:

- `e`: HLSL emitter; the name is cached per local handle.
- `lh`: local variable handle.

Returns:

- An "l_<handle>_<name>" identifier. The handle keeps two locals that share a WGSL name distinct
  once inlined functions share one HLSL function body.
*/
hlsl_local_name :: proc(e: ^Hlsl_Emitter, lh: Ir_Local_Handle) -> string {
    // The handle in the name keeps same-named locals distinct after inlining.
    if name, ok := e.local_names[lh]; ok {
        return name
    }
    info := e.m.locals[int(lh)]
    part := hlsl_sanitize_ident_part(len(info.name) > 0 ? info.name : "local")
    name := fmt.aprintf("l_%d_%s", u32(lh), part, allocator = context.temp_allocator)
    e.local_names[lh] = name
    return name
}

/*
Builds the HLSL parameter name for one function argument.

Inputs:

- `index`: argument position, embedded in the name to keep parameters apart.
- `name`: the WGSL parameter name; may be empty.

Returns:

- An "a_<index>_<name>" identifier in the temporary allocator.
*/
hlsl_arg_name :: proc(index: int, name: string) -> string {
    // The argument position keeps same-named parameters distinct.
    part := hlsl_sanitize_ident_part(len(name) > 0 ? name : "arg")
    return fmt.aprintf("a_%d_%s", index, part, allocator = context.temp_allocator)
}

/*
Allocates a fresh temporary identifier for the generated function body.

Inputs:

- `e`: HLSL emitter holding the monotonically increasing `temp_counter`.
- `prefix`: fixed prefix that identifies the temporary's purpose.

Returns:

- "<prefix><counter>", unique within the current shader variant.
*/
hlsl_fresh_temp :: proc(e: ^Hlsl_Emitter, prefix: string) -> string {
    // Use and bump the per-variant temporary counter.
    name := fmt.aprintf("%s%d", prefix, e.temp_counter, allocator = context.temp_allocator)
    e.temp_counter += 1
    return name
}

/*
Pre-assigns HLSL names for every declaration the variant will reference.

The kinds are named in a fixed order -- structs, globals, functions, constants, overrides --
before any code is written, so the generated names do not depend on the order in which
expressions happen to be visited.

Inputs:

- `e`: HLSL emitter whose scan results drive the assignment: `marked_types`, `used_globals`,
  `reachable` (minus entry points), `used_constants` and `used_overrides`.
*/
hlsl_prepare_module_names :: proc(e: ^Hlsl_Emitter) {
    // One pass per declaration kind; only what the scan marked reachable.
    for i in 0 ..< len(e.m.types) {
        ty := Ir_Type_Handle(i)
        if !e.marked_types[ty] {
            continue
        }
        if _, ok := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); ok {
            hlsl_ensure_struct_names(e, ty)
        }
    }
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if e.used_globals[gh] {
            hlsl_ensure_global_name(e, gh)
        }
    }
    for i in 0 ..< len(e.m.functions) {
        fh := Ir_Function_Handle(i)
        if e.reachable[i] && !e.is_entry_fn[fh] {
            hlsl_ensure_function_name(e, fh)
        }
    }
    for i in 0 ..< len(e.m.constants) {
        ch := Ir_Const_Handle(i)
        if e.used_constants[ch] {
            hlsl_ensure_constant_name(e, ch)
        }
    }
    for i in 0 ..< len(e.m.overrides) {
        oh := Ir_Override_Handle(i)
        if e.used_overrides[oh] {
            hlsl_ensure_override_name(e, oh)
        }
    }
}
