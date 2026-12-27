#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

/*
D3D11 bind group layouts.

Stores validated bind group layout entries in a refcounted device table,
supports structural equivalence checks and validates that bound bind groups
match the pipeline layouts used by D3D11 pipelines.
*/

/*
Handle identifying a bind group layout in the D3D11 device table.

The handle is distinct from other handle-map keys so it cannot be confused with
another resource.
*/
D3D11_Bind_Group_Layout_Handle :: distinct hm.Handle64

/*
Handle-to-implementation table for D3D11 bind group layouts.

Maps each public `Bind_Group_Layout` handle to its
`D3D11_Bind_Group_Layout_Impl` for the lifetime of the owning device.
*/
D3D11_DHM_Bind_Group_Layouts   :: DHM_Resource(
    D3D11_Bind_Group_Layout_Impl,
    D3D11_Bind_Group_Layout_Handle,
)

/*
Recorded state for one D3D11 bind group layout.

Combines the shared layout entries and device with a reference count and owned
debug label.
*/
D3D11_Bind_Group_Layout_Impl :: struct {
    // Shared layout fields: device, entries map and refcount helpers.
    using base: _Bind_Group_Layout_Impl,
    // Key of this layout in the device bind group layout table.
    handle:     D3D11_Bind_Group_Layout_Handle,
    // Reference count for layout ownership.
    ref:        Ref_Count_Type,
    // Owned debug label text.
    label:      string,
}

/*
Returns the shared bind-group-layout state when the handle is live.

Inputs:

- `bind_group_layout`: Public bind group layout handle.

Returns:

- Shared `_Bind_Group_Layout_Impl`, or `nil` when the handle is empty, stale,
  cross-device or publicly released.

Note:

- Probes the device table without panicking, checking the layout's reference
  count before returning its base pointer.
*/
@(require_results)
d3d11_bind_group_layout_get_internal_impl :: proc "contextless" (
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^_Bind_Group_Layout_Impl {
    // Empty and device-less handles cannot name a live layout.
    if bind_group_layout == {} || bind_group_layout.device == nil {
        return nil
    }
    device_impl := d3d11_device_get_impl(bind_group_layout.device, loc)
    // Probe without panicking and reject released layouts.
    impl := dhm_get_if_valid(
        &device_impl.bind_group_layouts,
        unpack_handle(D3D11_Bind_Group_Layout_Handle, bind_group_layout.handle),
    )
    if impl == nil || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Reports whether a layout visibility set includes one shader stage index.

Inputs:

- `visibility`: Shader stage visibility mask.
- `stage`: Stage index (0 vertex, 1 fragment, 2 compute).

Returns:

- `true` when the stage bit is present; `false` otherwise, including unknown
  stage indices.

Note:

- The index mapping matches the fixed D3D11 stage binding order.
*/
d3d11_stage_visible :: proc "contextless" (visibility: Shader_Stages, stage: int) -> bool {
    // Map the fixed D3D11 stage index order to public stage bits.
    switch stage {
    case 0:
        return .Vertex in visibility
    case 1:
        return .Fragment in visibility
    case 2:
        return .Compute in visibility
    }
    return false
}

/*
Resolves a bind group layout handle to its D3D11 implementation.

Inputs:

- `bind_group_layout`: Layout handle to look up in its device table.

Returns:

- Pointer to the live `D3D11_Bind_Group_Layout_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
d3d11_bind_group_layout_get_impl :: #force_inline proc "contextless" (
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^D3D11_Bind_Group_Layout_Impl {
    // Resolve through the owning device's bind group layout table.
    device_impl := d3d11_device_get_impl(bind_group_layout.device, loc)
    return get_handle_impl(&device_impl.bind_group_layouts, bind_group_layout.handle, loc)
}

/*
Creates a D3D11 bind group layout from normalized entries.

Inputs:

- `device`: Device that will own the layout.
- `descriptor`: Layout descriptor providing the debug label.
- `entries`: Validated bind group layout entries to copy.

Returns:

- A new `Bind_Group_Layout` handle.

Note:

- The label is cloned with the device allocator.
- Entries are indexed by binding number in the shared layout map.
*/
@(require_results)
d3d11_create_bind_group_layout :: proc(
    device: Device,
    descriptor: Bind_Group_Layout_Descriptor,
    entries: []Bind_Group_Layout_Entry,
    loc := #caller_location,
) -> Bind_Group_Layout {
    device_impl := d3d11_device_get_impl(device, loc)

    // Publish the layout in the device table.
    impl_ptr, layout_handle := add_impl(
        &device_impl.bind_group_layouts,
        D3D11_Bind_Group_Layout_Impl {
            base = _Bind_Group_Layout_Impl{device = device},
        },
    )
    // Own the label and index normalized entries by binding number.
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    for entry in entries {
        impl_ptr.entries[entry.binding] = entry
    }
    return new_handle(Bind_Group_Layout, device, layout_handle)
}

/*
Returns the layout's debug label.

Inputs:

- `bind_group_layout`: Layout whose label is queried.

Returns:

- The stored label string.
*/
d3d11_bind_group_layout_get_label :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> string {
    // Return the owned label text stored on the implementation.
    return d3d11_bind_group_layout_get_impl(bind_group_layout, loc).label
}

/*
Replaces the layout's debug label.

Inputs:

- `bind_group_layout`: Layout whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed, so passing the
  current label back in is safe.
*/
d3d11_bind_group_layout_set_label :: proc(
    bind_group_layout: Bind_Group_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_bind_group_layout_get_impl(bind_group_layout, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the bind group layout's reference count.

Inputs:

- `bind_group_layout`: Layout to retain.

Note:

- Balance with `d3d11_bind_group_layout_release`.
*/
d3d11_bind_group_layout_add_ref :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    impl := d3d11_bind_group_layout_get_impl(bind_group_layout, loc)
    // Retain the bind group layout implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 bind group layout.

Inputs:

- `bind_group_layout`: Layout handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference deletes the entries map and label and retires the device
  table entry.
*/
d3d11_bind_group_layout_release :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    if bind_group_layout == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(bind_group_layout.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.bind_group_layouts,
        unpack_handle(D3D11_Bind_Group_Layout_Handle, bind_group_layout.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Free owned layout storage and retire the table entry.
        delete(impl.entries)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.bind_group_layouts, impl.handle)
    }
}

/*
Reports whether two D3D11 bind group layout implementations are equivalent.

Inputs:

- `a`: First layout implementation pointer, or `nil`.
- `b`: Second layout implementation pointer, or `nil`.

Returns:

- `true` when both pointers are `nil`, or both are non-nil and the shared
  layout-equivalence check succeeds.
- `false` when only one pointer is `nil` or the layouts differ.

Note:

- Delegates structural comparison to `_bind_group_layout_equivalent`.
*/
@(require_results)
d3d11_bind_group_layout_equivalent_impls :: proc(a, b: ^D3D11_Bind_Group_Layout_Impl) -> bool {
    // Missing layouts are equivalent only when both are nil.
    if a == nil || b == nil {
        return a == b
    }
    // Compare shared entries and visibility constraints.
    return _bind_group_layout_equivalent(&a.base, &b.base)
}

/*
Validates that bound bind groups satisfy a D3D11 pipeline layout.

Inputs:

- `device`: Device used for validation errors and table lookups.
- `layout`: Pipeline layout implementation, or `nil` for an unbound layout.
- `bound_groups`: Bind group handles assigned to pipeline slots.

Returns:

- `true` when every required child layout has a compatible bound group.
- `false` when a slot is missing or a group is stale, cross-device or
  incompatible; the first failure is reported through validation.

Note:

- A `nil` layout is accepted.
- Empty child layouts are skipped; non-empty children delegate to the shared
  pipeline slot validator.
- Rejects bind groups that are not live or belong to another device before
  comparing layout equivalence.
*/
@(require_results)
d3d11_pipeline_bind_groups_validate :: proc(
    device: Device,
    layout: ^D3D11_Pipeline_Layout_Impl,
    bound_groups: [MAX_BIND_GROUPS]Bind_Group,
    loc := #caller_location,
) -> bool {
    // No pipeline layout means no bind group requirements.
    if layout == nil {
        return true
    }
    for index in 0 ..< layout.bind_group_layout_count {
        child := layout.bind_group_layouts[index]
        if child == {} {
            continue
        }
        child_impl := d3d11_bind_group_layout_get_impl(child, loc)
        // Empty layouts impose no slot requirement.
        if len(child_impl.entries) == 0 {
            continue
        }
        group := bound_groups[index]
        // A missing group is reported through the shared slot validator.
        if group == {} {
            return _pipeline_bind_group_slot_validate(
                device,
                &child_impl.base,
                group,
                nil,
                loc,
            )
        }
        // Probe the bound group without panicking and reject cross-device groups.
        group_device := d3d11_device_get_impl(group.device, loc)
        group_impl := dhm_get_if_valid(
            &group_device.bind_groups,
            unpack_handle(D3D11_Bind_Group_Handle, group.handle),
        )
        if group_impl == nil {
            gpu_report_validation_error(device, "bind group is not a live bind group", loc)
            return false
        }
        if group_impl.device != device {
            gpu_report_validation_error(device, "bind group belongs to another device", loc)
            return false
        }
        // Check slot compatibility and layout equivalence via the shared helper.
        if !_pipeline_bind_group_slot_validate(
            device,
            &child_impl.base,
            group,
            &group_impl.layout_impl.base,
            loc,
        ) {
            return false
        }
    }
    return true
}
