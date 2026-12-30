#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"

/*
Loads the Vulkan view of a shader package for a shader module.

The package bytes are copied into module-owned storage before decoding, the
SPIR-V payload is copied into aligned word storage, and the metadata is
validated against the device before conversion to runtime reflection.
*/

/*
Copies little-endian SPIR-V payload bytes into 32-bit word storage.
*/
@(private = "file")
shader_package_copy_spirv_words :: proc(
    data: []u8,
    allocator: runtime.Allocator,
) -> []u32 {
    words := make([]u32, len(data) / 4, allocator)
    for i in 0 ..< len(words) {
        offset := i * 4
        words[i] =
            u32(data[offset]) |
            (u32(data[offset + 1]) << 8) |
            (u32(data[offset + 2]) << 16) |
            (u32(data[offset + 3]) << 24)
    }
    return words
}

/*
Prepares a package for a Vulkan shader module.

Inputs:

- `device`: Device that will own the module and receive validation errors.
- `data`: Caller-owned package bytes, copied before decoding.
- `allocator`: Device allocator owning every returned allocation.
- `loc`: Caller location forwarded to validation reporting.

Returns:

- `package`: Heap-owned decoded package copy, or `nil` on failure.
- `words`: Aligned SPIR-V words copied from the Vulkan payload.
- `reflection_state`: Synthetic module and reflection view over the package.
- `ok`: `true` when the package decoded, had a Vulkan SPIR-V payload, and passed
  device feature and limit validation.
*/
@(require_results)
vk_shader_package_prepare :: proc(
    device: Device,
    data: []u8,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    pkg: ^Shader_Package,
    words: []u32,
    reflection_state: Shader_Package_Reflection,
    ok: bool,
) {
    pkg = new(Shader_Package, allocator)
    pkg^ = {}

    defer if !ok {
        if reflection_state.reflection != nil || reflection_state.module != nil {
            shader_package_reflection_destroy(&reflection_state)
        }
        if words != nil {
            delete(words, allocator)
        }
        if pkg != nil {
            shader_package_destroy(pkg)
            free(pkg, allocator)
            pkg = nil
        }
    }

    decode_err := shader_package_decode(data, allocator, pkg)
    if len(decode_err) > 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf("invalid shader package: %s", decode_err),
            loc,
        )
        return
    }

    section, _, found := shader_package_find_payload(
        pkg,
        .Vulkan,
        .Spirv,
    )
    if !found {
        gpu_report_validation_error(
            device,
            "shader package has no SPIR-V payload for the Vulkan backend",
            loc,
        )
        return
    }

    if !shader_package_validate_device(device, pkg.decoded.metadata, loc) {
        return
    }

    words = shader_package_copy_spirv_words(section.data, allocator)
    reflection_ok: bool
    reflection_state, reflection_ok = shader_package_build_reflection(
        pkg.decoded.metadata,
        allocator,
    )
    if !reflection_ok {
        gpu_report_validation_error(
            device,
            "shader package metadata cannot be converted to runtime reflection",
            loc,
        )
        return
    }

    ok = true
    return
}
