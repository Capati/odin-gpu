package shader

import "core:fmt"

/*
Pipeline-overridable constant values supplied at pipeline creation.

Each entry maps a WGSL `override` declaration to the value it should take for
one pipeline stage. The key is the declaration's `@id` rendered as a decimal
string when present, or the declaration name otherwise. Duplicate keys are
rejected with a validation error.
*/
Pipeline_Constant :: struct {
    // Override name or decimal `@id`.
    key:   string,
    // Requested value; converted to the override's scalar type.
    value: f64,
}

/*
Reports whether an `f64` is neither NaN nor infinity.

Inputs:

- `value`: value to test.

Returns:

- True when the exponent field is not all ones.
*/
@(private = "file")
pipeline_constant_f64_is_finite :: proc(value: f64) -> bool {
    bits := transmute(u64)value
    return bits & 0x7FF0_0000_0000_0000 != 0x7FF0_0000_0000_0000
}

/*
Converts one requested constant value to an IR scalar of the override's kind.

Inputs:

- `kind`: scalar type of the override declaration.
- `value`: numeric value supplied by the application.

Returns:

- The converted scalar value and `true`, or a zero value and `false` when the
  number is non-finite or outside the destination type's range.

Note:

- Mirrors the reference behaviour of wgpu 31.0.1 (`naga` pipeline constants)
  and Dawn main (`IsDoubleValueRepresentable`): NaN and infinity are rejected
  for every numeric kind, integer targets truncate fractional values and check
  the type range, floating targets require a finite result, and boolean targets
  convert any finite value with `value != 0`.
*/
pipeline_constant_scalar_value :: proc(
    kind: Ir_Scalar_Kind,
    value: f64,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    if !pipeline_constant_f64_is_finite(value) {
        return i32(0), false
    }
    switch kind {
    case .Bool:
        return value != 0, true
    case .I32:
        if value < f64(min(i32)) || value > f64(max(i32)) {
            return i32(0), false
        }
        return i32(value), true
    case .U32:
        if value < 0 || value > f64(max(u32)) {
            return i32(0), false
        }
        return u32(value), true
    case .F32:
        converted := f32(value)
        bits := transmute(u32)converted
        if bits & 0x7F80_0000 == 0x7F80_0000 {
            return i32(0), false
        }
        return converted, true
    case .F16:
        if value < -65504.0 || value > 65504.0 {
            return i32(0), false
        }
        return f16(value), true
    case .I64:
        if value < -9223372036854775808.0 || value >= 9223372036854775808.0 {
            return i32(0), false
        }
        return i64(value), true
    case .U64:
        if value < 0 || value >= 18446744073709551616.0 {
            return i32(0), false
        }
        return u64(value), true
    case .F64:
        return value, true
    }
    return i32(0), false
}

/*
Returns the placeholder scalar for an override without a declared default.

Placeholder values are only used to compile a module's default variant; any
pipeline that omits a required override is rejected before that variant can be
used. Numeric placeholders use one instead of zero so they remain valid as
array sizes and divisors. Known limitation: placeholder value 1 can still fail
for expressions such as `value - 1` when used as an array size; such shaders
must supply the override for the placeholder variant to compile.
*/
@(private = "file")
pipeline_override_placeholder_scalar :: proc(kind: Ir_Scalar_Kind) -> Ir_Scalar_Value {
    switch kind {
    case .Bool:
        return false
    case .I32:
        return i32(1)
    case .U32:
        return u32(1)
    case .F32:
        return f32(1)
    case .F16:
        return f16(1)
    case .I64:
        return i64(1)
    case .U64:
        return u64(1)
    case .F64:
        return f64(1)
    }
    return i32(1)
}

/*
Fills compile-time placeholders for overrides that have no default.

Backends that bake overrides into source must still produce a module variant
when a required override has no default. Call this after reflection has
recorded which overrides are required and before emitting backend source.
*/
pipeline_fill_missing_override_placeholders :: proc(m: ^Ir_Module) {
    for &o in m.overrides {
        if o.init_const != nil || o.init_expr != nil {
            continue
        }
        ty := ir_type_get(m, o.ty)
        #partial switch inner in ty.inner {
        case Ir_Scalar_Type:
            o.init_const = Ir_Const_Scalar {
                value = pipeline_override_placeholder_scalar(inner.kind),
            }
        case Ir_Vector_Type:
            components := make([]Ir_Const_Value, int(inner.size), m.allocator)
            value := Ir_Const_Scalar {
                value = pipeline_override_placeholder_scalar(inner.scalar),
            }
            for i in 0 ..< len(components) {
                components[i] = value
            }
            o.init_const = Ir_Const_Composite{components = components}
        }
    }
}

/*
Applies requested pipeline-overridable constants to a lowered module.

Every matched override has its default replaced by the requested value, so back
ends that have no native pipeline-overridable constants (GLSL and HLSL) bake the
per-pipeline value into their generated source. Overrides that are not listed
keep their declared default.

Inputs:

- `m`: lowered IR module whose overrides are updated in place.
- `constants`: requested constant values; keys match `@id` (decimal) or name.

Returns:

- `err`: empty on success, or a temporary-allocator error message.
- `ok`: `true` when every requested constant matched a scalar override and
  converted to its type.
*/
apply_pipeline_constants :: proc(
    m: ^Ir_Module,
    constants: []Pipeline_Constant,
) -> (
    err: string,
    ok: bool,
) {
    if len(constants) == 0 {
        return "", true
    }

    // Index every override by the key applications use to address it.
    override_by_key := make(map[string]int, context.temp_allocator)
    for o, i in m.overrides {
        if id, has_id := o.id.?; has_id {
            override_by_key[fmt.tprintf("%d", id)] = i
        } else {
            override_by_key[o.name] = i
        }
    }

    // Reject duplicate keys before mutating any override initializer.
    requested := make(map[string]f64, context.temp_allocator)
    for constant in constants {
        if _, exists := requested[constant.key]; exists {
            return fmt.tprintf("pipeline constant '%s' is specified more than once", constant.key),
                false
        }
        requested[constant.key] = constant.value
    }

    for key, value in requested {
        override_index, found := override_by_key[key]
        if !found {
            return fmt.tprintf(
                "pipeline constant '%s' does not match any override in the shader module",
                key,
            ), false
        }
        o := &m.overrides[override_index]
        ty := ir_type_get(m, o.ty)
        scalar, is_scalar := ty.inner.(Ir_Scalar_Type)
        if !is_scalar {
            return fmt.tprintf(
                "pipeline constant '%s' refers to an override that is not a scalar",
                key,
            ), false
        }
        converted, converted_ok := pipeline_constant_scalar_value(scalar.kind, value)
        if !converted_ok {
            return fmt.tprintf(
                "pipeline constant '%s' with value (%f) is not representable in its type",
                key,
                value,
            ), false
        }
        o.init_const = Ir_Const_Scalar{value = converted}
        o.init_expr = nil
    }
    return "", true
}

/*
Resolves every override to an effective scalar value.

Supplied constants are applied first; remaining initializer expressions are
then evaluated in declaration/dependency order and folded into concrete
initializers. Overrides without a default and without a supplied value remain
uninitialized and contribute a zero entry.

Returns the effective values in override declaration order.
*/
resolve_pipeline_constants :: proc(
    m: ^Ir_Module,
    constants: []Pipeline_Constant,
) -> (
    values: []Ir_Const_Value,
    err: string,
    ok: bool,
) {
    if apply_err, applied := apply_pipeline_constants(m, constants); !applied {
        return nil, apply_err, false
    }
    values = make([]Ir_Const_Value, len(m.overrides), context.temp_allocator)
    // The SPIR-V constant evaluator only reads the module pointer.
    fake: Spirv_Module
    fake.m = m
    for &o, i in m.overrides {
        if c, has := o.init_const.?; has {
            values[i] = c
            continue
        }
        if expr, has := o.init_expr.?; has {
            evaluated, evaluated_ok := spirv_eval_const_expr(&fake, expr)
            if !evaluated_ok {
                return nil, fmt.tprintf(
                    "override '%s' has an initializer that cannot be evaluated",
                    o.name,
                ), false
            }
            o.init_const = evaluated
            o.init_expr = nil
            values[i] = evaluated
            continue
        }
        kind, kind_ok := spirv_scalar_kind_of_type(&fake, o.ty)
        if !kind_ok {
            return nil, fmt.tprintf("override '%s' has an unsupported type", o.name), false
        }
        values[i] = Ir_Const_Scalar{spirv_default_scalar_for_override(o, kind)}
    }
    // Resolve workgroup/subgroup size expressions now so validation can apply
    // device limits and the backend emits concrete execution modes.
    for &ep in m.entry_points {
        #unroll for dim in 0 ..< 3 {
            if expr, has := ep.workgroup_size_exprs[dim].?; has {
                result, result_ok := spirv_eval_const_expr(&fake, expr)
                if !result_ok {
                    return nil, fmt.tprintf(
                        "workgroup size expression of entry point '%s' cannot be evaluated",
                        ep.name,
                    ), false
                }
                scalar, is_scalar := result.(Ir_Const_Scalar)
                value: u32
                #partial switch v in scalar.value {
                case u32:
                    value = v
                case i32:
                    value = u32(v)
                }
                if !is_scalar || value == 0 {
                    return nil, fmt.tprintf(
                        "workgroup size expression of entry point '%s' is not positive",
                        ep.name,
                    ), false
                }
                ep.workgroup_size[dim] = value
                ep.workgroup_size_exprs[dim] = nil
            }
        }
        if expr, has := ep.subgroup_size_expr.?; has {
            result, result_ok := spirv_eval_const_expr(&fake, expr)
            if !result_ok {
                return nil, fmt.tprintf(
                    "subgroup size expression of entry point '%s' cannot be evaluated",
                    ep.name,
                ), false
            }
            if scalar, is_scalar := result.(Ir_Const_Scalar); is_scalar {
                #partial switch v in scalar.value {
                case u32:
                    ep.subgroup_size = v
                case i32:
                    ep.subgroup_size = u32(v)
                }
            }
            ep.subgroup_size_expr = nil
        }
    }
    return values, "", true
}

/*
Returns the application-facing key for one reflected override.

The key is the decimal `@id` when the declaration has one, and the declared
name otherwise.
*/
pipeline_constant_override_key :: proc(override: Reflect_Override_Info) -> string {
    if id, has_id := override.id.?; has_id {
        return fmt.tprintf("%d", id)
    }
    return override.name
}

/*
Finds a statically used override that has no default and was not supplied.

Inputs:

- `reflection`: Reflection for the shader module.
- `entry`: Entry point being compiled.
- `constants`: Requested pipeline constant values.

Returns:

- The missing override key and `true`, or an empty string and `false`.
*/
pipeline_constants_missing_default :: proc(
    reflection: ^Reflect_Reflection,
    entry: ^Reflect_Entry_Point_Info,
    constants: []Pipeline_Constant,
) -> (
    key: string,
    missing: bool,
) {
    supplied := make(map[string]bool, context.temp_allocator)
    for constant in constants {
        supplied[constant.key] = true
    }
    for override_index in entry.used_overrides {
        index := int(override_index)
        if index < 0 || index >= len(reflection.overrides) {
            continue
        }
        override := reflection.overrides[index]
        if override.has_default {
            continue
        }
        override_key := pipeline_constant_override_key(override)
        if !supplied[override_key] {
            return override_key, true
        }
    }
    return "", false
}
