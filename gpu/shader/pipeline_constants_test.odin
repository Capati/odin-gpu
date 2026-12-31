#+build !js
package shader

import "core:testing"

@(private = "file")
pipeline_constants_lower :: proc(t: ^testing.T, src: string) -> Lower_Result {
    parsed := wgsl_parse(src)
    defer wgsl_parse_result_destroy(&parsed)
    if !wgsl_parse_ok(&parsed) {
        testing.expectf(t, false, "parse failed: %s", parsed.diagnostics[0].message)
        return {}
    }
    result := lower_module(parsed.unit, src)
    if len(result.diagnostics) > 0 {
        testing.expectf(
            t,
            false,
            "unexpected lowering diagnostics: %s",
            result.diagnostics[0].message,
        )
    }
    return result
}

@(private = "file")
pipeline_constants_scalar :: proc(value: Ir_Const_Value) -> (Ir_Scalar_Value, bool) {
    if scalar, is_scalar := value.(Ir_Const_Scalar); is_scalar {
        return scalar.value, true
    }
    return i32(0), false
}

@(test)
test_pipeline_constant_scalar_conversion :: proc(t: ^testing.T) {
    // Booleans accept any finite value as value != 0.
    value, ok := pipeline_constant_scalar_value(.Bool, 0.0)
    testing.expect(t, ok && value == false)
    value, ok = pipeline_constant_scalar_value(.Bool, -0.0)
    testing.expect(t, ok && value == false)
    value, ok = pipeline_constant_scalar_value(.Bool, 2.5)
    testing.expect(t, ok && value == true)

    // Integers truncate toward zero and check their range.
    int_value, int_ok := pipeline_constant_scalar_value(.I32, 3.9)
    testing.expect(t, int_ok && int_value == i32(3))
    int_value, int_ok = pipeline_constant_scalar_value(.I32, -3.9)
    testing.expect(t, int_ok && int_value == i32(-3))
    _, int_ok = pipeline_constant_scalar_value(.I32, 2147483648.0)
    testing.expect(t, !int_ok)
    uint_value, uint_ok := pipeline_constant_scalar_value(.U32, 7.9)
    testing.expect(t, uint_ok && uint_value == u32(7))
    _, uint_ok = pipeline_constant_scalar_value(.U32, -1.0)
    testing.expect(t, !uint_ok)
    _, uint_ok = pipeline_constant_scalar_value(.U32, 4294967296.0)
    testing.expect(t, !uint_ok)

    // Floats require a finite value that stays representable.
    float_value, float_ok := pipeline_constant_scalar_value(.F32, 0.5)
    testing.expect(t, float_ok && float_value == f32(0.5))
    _, float_ok = pipeline_constant_scalar_value(.F32, 1.0e39)
    testing.expect(t, !float_ok)
    half_value, half_ok := pipeline_constant_scalar_value(.F16, 1.5)
    testing.expect(t, half_ok && half_value == f16(1.5))
    _, half_ok = pipeline_constant_scalar_value(.F16, 70000.0)
    testing.expect(t, !half_ok)

    // NaN and infinity are rejected for every numeric kind.
    nan := transmute(f64)u64(0x7FF8_0000_0000_0000)
    inf := transmute(f64)u64(0x7FF0_0000_0000_0000)
    for kind in ([]Ir_Scalar_Kind{.Bool, .I32, .U32, .F32, .F16, .I64, .U64, .F64}) {
        _, nan_ok := pipeline_constant_scalar_value(kind, nan)
        testing.expect(t, !nan_ok)
        _, inf_ok := pipeline_constant_scalar_value(kind, inf)
        testing.expect(t, !inf_ok)
    }
}

@(test)
test_apply_pipeline_constants :: proc(t: ^testing.T) {
    src := `
@id(2) override gain: f32 = 1.0;
override factor: i32 = 0;
override enabled: bool = false;
override size: u32 = 4u;
override retained: f32 = 0.75;

@compute @workgroup_size(1)
fn main() {
    _ = factor;
    _ = enabled;
    _ = size;
    _ = retained;
}
`
    lowered := pipeline_constants_lower(t, src)
    defer lower_result_destroy(&lowered)
    if !testing.expect_value(t, len(lowered.module.overrides), 5) {
        return
    }

    constants := []Pipeline_Constant {
        {key = "2", value = 2.5},
        {key = "factor", value = 2.0},
        {key = "enabled", value = 1.0},
        {key = "size", value = 8.0},
    }
    err, applied := apply_pipeline_constants(lowered.module, constants)
    testing.expectf(t, applied, "apply failed: %s", err)

    gain_scalar, gain_ok := pipeline_constants_scalar(lowered.module.overrides[0].init_const.?)
    testing.expect(t, gain_ok && gain_scalar.(f32) == f32(2.5))
    // Integer targets truncate fractional values.
    factor, factor_ok := pipeline_constants_scalar(lowered.module.overrides[1].init_const.?)
    testing.expect(t, factor_ok && factor.(i32) == i32(2))
    bool_scalar, bool_ok := pipeline_constants_scalar(lowered.module.overrides[2].init_const.?)
    testing.expect(t, bool_ok && bool_scalar.(bool) == true)
    size_scalar, size_ok := pipeline_constants_scalar(lowered.module.overrides[3].init_const.?)
    testing.expect(t, size_ok && size_scalar.(u32) == u32(8))
    // Overrides not listed keep their declared default.
    retained, retained_ok := pipeline_constants_scalar(lowered.module.overrides[4].init_const.?)
    testing.expect(t, retained_ok && retained.(f32) == f32(0.75))

    unknown_err, unknown_ok := apply_pipeline_constants(
        lowered.module,
        []Pipeline_Constant{{key = "missing", value = 1.0}},
    )
    testing.expect(t, !unknown_ok)
    testing.expect(t, len(unknown_err) > 0)
}

@(test)
test_apply_pipeline_constants_rejects_duplicate_keys :: proc(t: ^testing.T) {
    src := `
override factor: i32 = 0;

@compute @workgroup_size(1)
fn main() {
    _ = factor;
}
`
    lowered := pipeline_constants_lower(t, src)
    defer lower_result_destroy(&lowered)
    err, ok := apply_pipeline_constants(
        lowered.module,
        []Pipeline_Constant{
            {key = "factor", value = 1.0},
            {key = "factor", value = 2.0},
        },
    )
    testing.expect(t, !ok)
    testing.expect(t, len(err) > 0)
    testing.expect(t, lowered.module.overrides[0].init_const.?.(Ir_Const_Scalar).value.(i32) == 0)
}

@(test)
test_apply_pipeline_constants_rejects_non_scalar :: proc(t: ^testing.T) {
    src := `
override dir: vec2<f32> = vec2<f32>(1.0, 2.0);

@compute @workgroup_size(1)
fn main() {
    _ = dir;
}
`
    lowered := pipeline_constants_lower(t, src)
    defer lower_result_destroy(&lowered)
    if len(lowered.module.overrides) != 1 {
        return
    }

    err, ok := apply_pipeline_constants(
        lowered.module,
        []Pipeline_Constant{{key = "dir", value = 3.0}},
    )
    testing.expect(t, !ok)
    testing.expect(t, len(err) > 0)
}
