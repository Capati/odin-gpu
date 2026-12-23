package hlslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

sanitize_ident_part :: proc(name: string) -> string {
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

mangle_ident :: proc(prefix, name: string) -> string {
    part := sanitize_ident_part(name)
    if len(part) > 0 && part[0] >= '0' && part[0] <= '9' {
        return strings.concatenate({prefix, "n_", part}, context.temp_allocator)
    }
    return strings.concatenate({prefix, part}, context.temp_allocator)
}

alloc_module_name :: proc(e: ^Emitter, prefix, name: string) -> string {
    base := mangle_ident(prefix, name)
    candidate := base
    suffix := 1
    for e.module_names[candidate] {
        candidate = fmt.aprintf("%s_%d", base, suffix, allocator = context.temp_allocator)
        suffix += 1
    }
    e.module_names[candidate] = true
    return candidate
}

ensure_global_name :: proc(e: ^Emitter, gh: ir.Global_Handle) -> string {
    if name, ok := e.global_names[gh]; ok {
        return name
    }
    g := e.m.globals[int(gh)]
    name := alloc_module_name(e, "u_", len(g.name) > 0 ? g.name : "global")
    e.global_names[gh] = name
    return name
}

ensure_function_name :: proc(e: ^Emitter, fh: ir.Function_Handle) -> string {
    if name, ok := e.function_names[fh]; ok {
        return name
    }
    fn := e.m.functions[int(fh)]
    name := alloc_module_name(e, "u_fn_", len(fn.name) > 0 ? fn.name : "func")
    e.function_names[fh] = name
    return name
}

ensure_constant_name :: proc(e: ^Emitter, ch: ir.Const_Handle) -> string {
    if name, ok := e.constant_names[ch]; ok {
        return name
    }
    c := e.m.constants[int(ch)]
    name := alloc_module_name(e, "u_const_", len(c.name) > 0 ? c.name : "const")
    e.constant_names[ch] = name
    return name
}

ensure_override_name :: proc(e: ^Emitter, oh: ir.Override_Handle) -> string {
    if name, ok := e.override_names[oh]; ok {
        return name
    }
    o := e.m.overrides[int(oh)]
    name := alloc_module_name(e, "u_override_", len(o.name) > 0 ? o.name : "override")
    e.override_names[oh] = name
    return name
}

ensure_struct_names :: proc(e: ^Emitter, ty: ir.Type_Handle) {
    if ty in e.struct_names {
        return
    }
    t := ir.type_get(e.m, ty)
    st, ok := t.inner.(ir.Struct_Type)
    if !ok {
        return
    }
    name := alloc_module_name(e, "u_struct_", len(st.name) > 0 ? st.name : "s")
    e.struct_names[ty] = name

    used := make(map[string]bool, context.temp_allocator)
    defer delete(used)
    fields := make([]string, len(st.members), context.temp_allocator)
    for member, i in st.members {
        base := mangle_ident("f_", len(member.name) > 0 ? member.name : "m")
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

struct_field_name :: proc(e: ^Emitter, ty: ir.Type_Handle, index: int) -> string {
    ensure_struct_names(e, ty)
    fields, ok := e.struct_fields[ty]
    if !ok || index < 0 || index >= len(fields) {
        return fmt.aprintf("f_bad_%d", index, allocator = context.temp_allocator)
    }
    return fields[index]
}

local_name :: proc(e: ^Emitter, lh: ir.Local_Handle) -> string {
    if name, ok := e.local_names[lh]; ok {
        return name
    }
    info := e.m.locals[int(lh)]
    part := sanitize_ident_part(len(info.name) > 0 ? info.name : "local")
    name := fmt.aprintf("l_%d_%s", u32(lh), part, allocator = context.temp_allocator)
    e.local_names[lh] = name
    return name
}

arg_name :: proc(index: int, name: string) -> string {
    part := sanitize_ident_part(len(name) > 0 ? name : "arg")
    return fmt.aprintf("a_%d_%s", index, part, allocator = context.temp_allocator)
}

fresh_temp :: proc(e: ^Emitter, prefix: string) -> string {
    name := fmt.aprintf("%s%d", prefix, e.temp_counter, allocator = context.temp_allocator)
    e.temp_counter += 1
    return name
}

prepare_module_names :: proc(e: ^Emitter) {
    for i in 0 ..< len(e.m.types) {
        ty := ir.Type_Handle(i)
        if !e.marked_types[ty] {
            continue
        }
        if _, ok := ir.type_get(e.m, ty).inner.(ir.Struct_Type); ok {
            ensure_struct_names(e, ty)
        }
    }
    for i in 0 ..< len(e.m.globals) {
        gh := ir.Global_Handle(i)
        if e.used_globals[gh] {
            ensure_global_name(e, gh)
        }
    }
    for i in 0 ..< len(e.m.functions) {
        fh := ir.Function_Handle(i)
        if e.reachable[i] && !e.is_entry_fn[fh] {
            ensure_function_name(e, fh)
        }
    }
    for i in 0 ..< len(e.m.constants) {
        ch := ir.Const_Handle(i)
        if e.used_constants[ch] {
            ensure_constant_name(e, ch)
        }
    }
    for i in 0 ..< len(e.m.overrides) {
        oh := ir.Override_Handle(i)
        if e.used_overrides[oh] {
            ensure_override_name(e, oh)
        }
    }
}
