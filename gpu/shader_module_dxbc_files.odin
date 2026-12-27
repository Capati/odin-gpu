#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:os"
import "core:strings"

/*
Loader for precompiled DXBC shader artifacts and sidecar binding metadata.

The bytecode and metadata are read into temporary buffers owned by the caller's
allocator, handed to module creation, and released before this procedure
returns.
*/

/*
Loads a precompiled DXBC shader from disk together with its binding metadata.

`dxbc_path` is the `.dxbc` artifact. When `bindings_path` is empty, the
adjacent `<dxbc_path>.bindings` sidecar is loaded automatically. Both files are
copied/parsed by module creation, so the temporary file buffers are released
before returning.

Inputs:

- `device`: Device used to report file errors and create the module.
- `dxbc_path`: Path to the precompiled `.dxbc` bytecode file.
- `stage`: Shader stage the module will be used at.
- `allocator`: Allocator for the temporary file buffers and derived sidecar path.
- `label`: Optional debug label for the created module.
- `bindings_path`: Optional sidecar path; empty selects `<dxbc_path>.bindings`.

Returns:

- The created shader module, or a zero handle after reporting a read error.

Note:

- Both temporary file buffers are freed on every return path.
- A generated sidecar path is freed through the defer block below.
*/
device_create_shader_module_dxbc_from_file :: proc(
    device: Device,
    dxbc_path: string,
    stage: Shader_Stage,
    allocator: runtime.Allocator,
    label := "",
    bindings_path := "",
    loc := #caller_location,
) -> Shader_Module {
    // Derive the adjacent sidecar path unless the caller supplied one.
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

    // Load the DXBC bytecode and release its buffer on every exit path.
    bytecode, bytecode_err := os.read_entire_file(dxbc_path, allocator)
    if bytecode_err != nil {
        gpu_report_validation_error(device, "failed to read DXBC shader file", loc)
        return {}
    }
    defer delete(bytecode, allocator)

    // Load the binding metadata sidecar and release its buffer on exit.
    bindings, bindings_err := os.read_entire_file(sidecar_path, allocator)
    if bindings_err != nil {
        gpu_report_validation_error(device, "failed to read DXBC binding metadata file", loc)
        return {}
    }
    defer delete(bindings, allocator)

    // Module creation copies/parses the contents before the defers free them.
    return device_create_shader_module_dxbc(device, {
            label    = label,
            bytecode = bytecode,
            bindings = string(bindings),
            stage    = stage,
        }, loc)
}
