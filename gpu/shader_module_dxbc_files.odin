#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:os"
import "core:strings"

// Loads a precompiled DXBC shader from disk together with its binding metadata.
//
// `dxbc_path` is the `.dxbc` artifact. When `bindings_path` is empty, the
// adjacent `<dxbc_path>.bindings` sidecar is loaded automatically. Both files
// are copied/parsed by module creation, so the temporary file buffers are
// released before returning.
device_create_shader_module_dxbc_from_file :: proc(
    device: Device,
    dxbc_path: string,
    stage: Shader_Stage,
    label := "",
    bindings_path := "",
    allocator := context.allocator,
    loc := #caller_location,
) -> Shader_Module {
    sidecar_path := bindings_path
    sidecar_owned := false
    if sidecar_path == "" {
        sidecar_path = strings.concatenate({dxbc_path, ".bindings"}, allocator)
        sidecar_owned = true
    }
    defer {
        if sidecar_owned {
            delete(sidecar_path, allocator)
        }
    }

    bytecode, bytecode_err := os.read_entire_file(dxbc_path, allocator)
    if bytecode_err != nil {
        gpu_report_validation_error(device, "failed to read DXBC shader file", loc)
        return {}
    }
    defer delete(bytecode, allocator)

    bindings, bindings_err := os.read_entire_file(sidecar_path, allocator)
    if bindings_err != nil {
        gpu_report_validation_error(device, "failed to read DXBC binding metadata file", loc)
        return {}
    }
    defer delete(bindings, allocator)

    return device_create_shader_module_dxbc(device, {
            label    = label,
            bytecode = bytecode,
            bindings = string(bindings),
            stage    = stage,
        }, loc)
}
