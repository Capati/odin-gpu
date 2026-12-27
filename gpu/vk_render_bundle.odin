#+build !js
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"

/*
Vulkan render bundles.

A render bundle stores an immutable replay stream of normalized render commands
plus the resources those commands reference. Replay appends the stored commands
through the same interpreter a render pass uses and merges the bundle's usage
scope in one step, so per-frame replay does not re-derive usage per command.
*/

/*
Handle identifying a render bundle in the device table.

The handle is distinct from other handle-map keys so it cannot be confused with
another Vulkan resource.
*/
VK_Render_Bundle_Handle :: distinct hm.Handle64

/*
A finished, immutable list of normalized render commands.

Replay appends the same commands a pass would record directly, keeping one
interpreter for both. `scope` is the usage tallied at encode, merged into the
pass in one step so replay does not re-derive it per command.
*/
VK_Render_Bundle_Impl :: struct {
    // Shared bundle fields: device, allocator, retained resource lists and refcount.
    using base:        _Render_Bundle_Impl,
    // Key of this bundle in the device's render bundle table.
    handle:            VK_Render_Bundle_Handle,
    // The compact replay stream (see `vk_bundle_commands.odin`). Backend-agnostic
    // bundles do not carry one: it is a Vulkan replay detail, not part of the
    // public bundle shape.
    commands:          Bundle_Command_Allocator,
    // Usage tallied at encode time and merged into the pass scope on replay.
    scope:             Render_Bundle_Scope,
    // Whether the recorded commands satisfy their pipeline layouts. Immutable
    // once finished and checked once at finish; `execute_bundles` reads it
    // instead of re-walking the command list every frame.
    bind_groups_valid: bool,
}

/*
Resolves a render bundle handle to its Vulkan implementation.

Inputs:

- `render_bundle`: Render bundle handle to look up in its device table.

Returns:

- Pointer to the live `VK_Render_Bundle_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
vk_render_bundle_get_impl :: #force_inline proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^VK_Render_Bundle_Impl {
    // Resolve through the owning device's render bundle table.
    device_impl := vk_device_get_impl(render_bundle.device, loc)
    return get_handle_impl(&device_impl.render_bundles, render_bundle.handle, loc)
}

/*
Returns the generic `_Render_Bundle_Impl` portion of a render bundle.

Inputs:

- `render_bundle`: Render bundle handle to resolve.

Returns:

- Pointer to the shared metadata header.

Note:

- Panics through `vk_render_bundle_get_impl` when the handle is invalid.
*/
@(require_results)
vk_render_bundle_get_internal_impl :: #force_inline proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // The shared base header is embedded in the Vulkan implementation.
    return vk_render_bundle_get_impl(render_bundle, loc)
}

/*
Returns Vulkan render-bundle metadata when the handle is still live.

Inputs:

- `render_bundle`: Public render-bundle handle.

Returns:

- Shared metadata header, or `nil` for a stale handle.
*/
@(require_results)
vk_render_bundle_get_internal_impl_if_valid :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // Empty handles and handles without a device cannot name a live bundle.
    if render_bundle == {} || render_bundle.device == nil {
        return nil
    }
    device_impl := vk_device_get_impl(render_bundle.device, loc)
    // Probe once without panicking so a retired handle reports as stale.
    impl := dhm_get_if_valid(
        &device_impl.render_bundles,
        unpack_handle(VK_Render_Bundle_Handle, render_bundle.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Returns the render bundle's debug label.

Inputs:

- `render_bundle`: Render bundle whose label is queried.

Returns:

- The stored label string from the device label store.
*/
vk_render_bundle_get_label :: proc(
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> string {
    impl := vk_render_bundle_get_impl(render_bundle, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Labels live in the device label store keyed by the bundle handle.
    return vk_label_get(&device_impl.labels, .Render_Bundle, pack_handle(impl.handle))
}

/*
Replaces the render bundle's debug label.

Inputs:

- `render_bundle`: Render bundle whose label is updated.
- `label`: New label text.
*/
vk_render_bundle_set_label :: proc(
    render_bundle: Render_Bundle,
    label: string,
    loc := #caller_location,
) {
    impl := vk_render_bundle_get_impl(render_bundle, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // A bundle is a recorded command list; it has no Vulkan object to name.
    vk_label_set(&device_impl.labels, .Render_Bundle, pack_handle(impl.handle), label)
}

/*
Increments the render bundle's reference count.

Inputs:

- `render_bundle`: Render bundle to retain.

Note:

- Balance with `vk_render_bundle_release`.
*/
vk_render_bundle_add_ref :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    impl := vk_render_bundle_get_impl(render_bundle, loc)
    // Retain the bundle implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a render bundle.

Inputs:

- `render_bundle`: Render bundle handle whose reference is dropped.

Note:

- The last reference destroys the replay command allocator, releases every
  retained pipeline, bind group and buffer, frees the usage scope and retires
  the label and device table entry.
*/
vk_render_bundle_release :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    impl := vk_render_bundle_get_impl(render_bundle, loc)
    if release_ref(impl) {
        device_impl := vk_device_get_impl(impl.device, loc)
        // Free the replay stream and immediate-data storage owned by the bundle.
        bundle_command_allocator_destroy(&impl.commands, loc)
        delete(impl.immediate_data)
        // Drop every retained resource reference before freeing the arrays.
        for pipeline in impl.pipelines {
            vk_render_pipeline_release(pipeline, loc)
        }
        for bind_group in impl.bind_groups {
            vk_bind_group_release(bind_group, loc)
        }
        for buffer in impl.buffers {
            vk_buffer_release(buffer, loc)
        }
        delete(impl.pipelines)
        delete(impl.bind_groups)
        delete(impl.buffers)
        // Free the usage scope and retire its label and table entry.
        render_bundle_scope_free(&impl.scope)
        vk_label_remove(&device_impl.labels, .Render_Bundle, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.render_bundles, impl.handle)
    }
}
