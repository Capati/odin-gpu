#+build !windows
package shader
hlsl_validate_hlsl_available :: proc() -> bool {
    return false
}

hlsl_validate_hlsl_fxc :: proc(
    source: string,
    profile: string,
    entry: string,
) -> (
    ok: bool,
    detail: string,
) {
    _ = source
    _ = profile
    _ = entry
    return true, ""
}

hlsl_validate_hlsl_dxc :: proc(
    source: string,
    profile: string,
    entry: string,
) -> (
    available: bool,
    ok: bool,
    detail: string,
) {
    _ = source
    _ = profile
    _ = entry
    return false, true, ""
}
