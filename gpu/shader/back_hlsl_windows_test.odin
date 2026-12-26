#+build windows
package shader
import "core:fmt"
import "core:os"
import "core:strings"
import win32 "core:sys/windows"
import d3dcompiler "vendor:directx/d3d_compiler"

hlsl_validate_hlsl_available :: proc() -> bool {
    return true
}

hlsl_validate_hlsl_fxc :: proc(
    source: string,
    profile: string,
    entry: string,
) -> (
    ok: bool,
    detail: string,
) {
    ep_cstr := strings.clone_to_cstring(entry, context.temp_allocator)
    profile_cstr := strings.clone_to_cstring(profile, context.temp_allocator)
    src_bytes := transmute([]u8)source
    flags: u32 = u32(1) << uint(d3dcompiler.D3DCOMPILE_FLAG.ENABLE_STRICTNESS)
    code_blob: ^d3dcompiler.ID3DBlob
    error_blob: ^d3dcompiler.ID3DBlob
    hr := d3dcompiler.Compile(
        raw_data(src_bytes),
        len(source),
        nil,
        nil,
        nil,
        ep_cstr,
        profile_cstr,
        flags,
        0,
        &code_blob,
        &error_blob,
    )
    detail = ""
    if error_blob != nil {
        size := int(error_blob->GetBufferSize())
        ptr := error_blob->GetBufferPointer()
        if size > 0 && ptr != nil {
            detail = strings.clone(string(([^]u8)(ptr)[:size]), context.temp_allocator)
        }
        error_blob->Release()
    }
    if code_blob != nil {
        code_blob->Release()
    }
    if hr != win32.S_OK {
        return false, strings.trim_space(detail)
    }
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
    dir, dir_err := os.make_directory_temp("", "odin-hlsl-test-*", context.allocator)
    if dir_err != nil {
        return false, true, ""
    }
    defer {
        _ = os.remove_all(dir)
        delete(dir)
    }
    src_path := fmt.aprintf("%s/test.hlsl", dir, allocator = context.temp_allocator)
    out_path := fmt.aprintf("%s/test.out", dir, allocator = context.temp_allocator)
    if err := os.write_entire_file(src_path, transmute([]u8)source); err != nil {
        return false, true, ""
    }
    args: [dynamic]string
    args.allocator = context.temp_allocator
    append(&args, "dxc", "-T", profile, "-E", entry, "-Fo", out_path)
    if len(profile) >= 2 && profile[len(profile) - 2] == '_' && profile[len(profile) - 1] >= '2' {
        append(&args, "-enable-16bit-types")
    }
    append(&args, src_path)
    desc := os.Process_Desc {
        command = args[:],
    }
    state, stdout, stderr, err := os.process_exec(desc, context.allocator)
    defer delete(stdout)
    defer delete(stderr)
    if err != nil {
        return false, true, ""
    }
    if state.exit_code != 0 {
        detail = fmt.aprintf(
            "%s%s",
            string(stdout),
            string(stderr),
            allocator = context.temp_allocator,
        )
        return true, false, strings.trim_space(detail)
    }
    return true, true, ""
}
