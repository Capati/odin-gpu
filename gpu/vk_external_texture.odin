#+build !js
#+vet explicit-allocators
package gpu

/*
External-texture entry points for the Vulkan backend.

The Vulkan backend does not implement external textures: creation always
reports a validation error and returns an empty handle, so the label and
reference-count entry points below can never be reached with a live handle and
are left as `unimplemented` traps.
*/

/*
Rejects external-texture creation on the Vulkan backend.

External textures are unsupported here, so every call reports a validation
error through the device callback and returns `{}`; `descriptor` is not used.
*/
vk_device_create_external_texture :: proc(
    device: Device,
    descriptor: External_Texture_Descriptor,
    loc := #caller_location,
) -> External_Texture {
    _ = descriptor
    gpu_report_validation_error(
        device,
        "external textures are not supported by the Vulkan backend",
        loc,
    )
    return {}
}

/*
Rejects setting a label on an external texture.

Unreachable on this backend because external-texture creation always fails.
*/
vk_external_texture_set_label :: proc(
    external_texture: External_Texture,
    label: string,
    loc := #caller_location,
) {
    unimplemented(loc = loc)
}

/*
Rejects adding a reference to an external texture.

Unreachable on this backend because external-texture creation always fails.
*/
vk_external_texture_add_ref :: proc(external_texture: External_Texture, loc := #caller_location) {
    unimplemented(loc = loc)
}

/*
Rejects releasing an external texture.

Unreachable on this backend because external-texture creation always fails.
*/
vk_external_texture_release :: proc(external_texture: External_Texture, loc := #caller_location) {
    unimplemented(loc = loc)
}
