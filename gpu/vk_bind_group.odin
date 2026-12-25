#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import hm "core:container/handle_map"
import "core:slice"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan bind group resolution, validation and lifetime.

A `Bind_Group` flattens the public `Bind_Group_Descriptor` into the resource
lists the backend consumes, allocates a descriptor set from the matching
layout bucket and writes every descriptor once at creation. Bind-time checks
share `vk_bind_group_offsets_validate` and
`vk_pipeline_bind_groups_validate`, which reuse cached layout impls and
memoize the per-slot layout verdict. Labels live in the device label store,
and releasing the last reference returns the descriptor set to its pool
through the deferred queue while dropping the references the group holds on
its resources.
*/

/*
A buffer slot in a resolved bind group: the segment to bind, and whether the
binding declared it as storage.
*/
Bind_Group_Impl_Buffer :: struct {
    binding:    Buffer_Binding,
    is_storage: bool,
}

/*
A texture view slot in a resolved bind group, and whether the binding declared
it as storage.
*/
Bind_Group_Impl_Texture_View :: struct {
    view:       Texture_View,
    is_storage: bool,
}

/*
One binding of a resolved bind group. `resource_index` is the offset of this
binding's first resource in the flattened list named by `type`; there is one
resource per descriptor, so a binding covers
`[resource_index, resource_index + binding_array_size)`.
*/
Bind_Group_Impl_Entry :: struct {
    binding:            u32,
    type:               Binding_Type,
    binding_array_size: u32,
    resource_index:     int,
}

/*
One buffer reference held by a live bind group.

`is_storage` selects the storage-barrier path when the group's usage is
merged, while `buffer` is the public handle the group holds a reference on.
*/
VK_Buffer_Access :: struct {
    // Public buffer handle referenced by the group.
    buffer:     Buffer,
    // Whether the binding layout declares the buffer as storage.
    is_storage: bool,
}

/*
One texture view reference held by a live bind group.

Besides the public view and its storage flag, the resolved impl is cached at
creation so recording paths can read the view's parent texture, selector or
aspect without probing the handle map on every bind.
*/
VK_Texture_View_Access :: struct {
    // Public texture view handle referenced by the group.
    texture_view: Texture_View,
    // Whether the binding layout declares the view as storage.
    is_storage:   bool,
    // Resolved impl cached at bind-group creation. The group holds a reference
    // on the view, so the impl outlives every use of this cache.
    view_impl:    ^VK_Texture_View_Impl,
}

/*
One dynamic-offset buffer binding of a bind group, sorted by binding number.

`key` and `type` come from the layout entry, and `binding` is the buffer
segment named by the bind group entry. Bind-time validation and the dynamic
offset list walk this slice in the same order.
*/
VK_Dynamic_Binding :: struct {
    // Application binding number used to sort dynamic bindings.
    key:     u32,
    // Buffer segment the dynamic offset is applied to.
    binding: Buffer_Binding,
    // Buffer binding type, selecting the offset alignment limit.
    type:    Buffer_Binding_Type,
}

/*
Generation-tagged handle identifying one entry in a device's bind group table.
*/
VK_Bind_Group_Handle :: distinct hm.Handle64

/*
Backend state for one live public `Bind_Group`.

The embedded `base` carries the device, layout handle, tracker usage and the
shared reference count. The remaining fields hold the Vulkan descriptor set,
the flattened resources the group references, the init actions recorded when
the group is bound, and the layout impl cached for draw-time checks.
*/
VK_Bind_Group_Impl :: struct {
    // Shared device/layout/usage state and the reference count.
    using base: _Bind_Group_Impl,

    // Descriptor set written at creation and returned to its pool on release.
    descriptor_set:          VK_Descriptor_Set,
    // Buffers the group holds references on, in descriptor order.
    buffers:                 []VK_Buffer_Access,
    // Samplers the group holds references on, in descriptor order.
    samplers:                []Sampler,
    // Texture views the group holds references on, in descriptor order.
    texture_views:           []VK_Texture_View_Access,
    // Acceleration structures the group holds references on.
    acceleration_structures: []Tlas,
    // Buffers and textures that need initialization when the group is bound.
    buffer_init_actions:     []Buffer_Init_Action,
    texture_init_actions:    []Texture_Init_Action,
    // Dynamic-offset buffer bindings sorted by application binding number.
    dynamic_bindings:        []VK_Dynamic_Binding,
    // Resolved impl of `base.layout`, cached at creation. The group borrows its
    // layout for its own lifetime and both are immutable afterwards, so the
    // draw-time equivalence check against the pipeline layout's children does
    // not need to re-probe the handle map per draw.
    layout_impl:             ^VK_Bind_Group_Layout_Impl,
    // Table handle for this entry, used for labels and map removal.
    handle:                  VK_Bind_Group_Handle,
}

/*
Collects the initialization actions for the resources a bind group exposes.

Buffers get a range covering the bound segment, and non-swapchain textures get
a mip/layer range matching the view selector and aspect. The actions are
recorded when the group is bound and applied at submit, so a group that is
created and never used costs nothing beyond these lists.

Inputs:

- `bind_buffers`: Resolved buffer slots in descriptor order.
- `bind_texture_views`: Resolved texture view slots in descriptor order.
- `allocator`: Allocator that owns the returned action slices.
- `loc`: Caller location forwarded to handle lookups.

Returns:

- Buffer and texture init action slices owned by `allocator`.
*/
@(private = "file")
vk_collect_bind_group_init_actions :: proc(
    bind_buffers: []Bind_Group_Impl_Buffer,
    bind_texture_views: []Bind_Group_Impl_Texture_View,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    buffer_actions: []Buffer_Init_Action,
    texture_actions: []Texture_Init_Action,
) {
    // Every slot contributes at most one action, so the slot counts are good
    // capacity hints.
    buffers := make([dynamic]Buffer_Init_Action, 0, len(bind_buffers), allocator)
    textures := make([dynamic]Texture_Init_Action, 0, len(bind_texture_views), allocator)

    for slot in bind_buffers {
        // Resolve the buffer and clamp the requested segment to its visible
        // size; an offset at or past the end has nothing left to initialize.
        buffer_impl := vk_buffer_get_impl(slot.binding.buffer, loc)
        start := slot.binding.offset
        if start >= buffer_impl.size {
            continue
        }
        end := buffer_impl.size
        if slot.binding.size != WHOLE_SIZE {
            end = start + min(slot.binding.size, buffer_impl.size - start)
        }
        // A zero-length range (offset at the end with `WHOLE_SIZE`) is skipped.
        if start >= end {
            continue
        }
        // Record the segment that must be initialized before the first read.
        append(&buffers, Buffer_Init_Action {
            buffer = slot.binding.buffer,
            range   = {
                start = start,
                end   = end,
            },
            kind    = .Needs_Initialized_Memory,
        })
    }

    for slot in bind_texture_views {
        // Resolve the view and its parent texture once for the swapchain and
        // selector checks below.
        view_impl := vk_texture_view_get_impl(slot.view, loc)
        texture_impl := vk_texture_get_impl(view_impl.texture, loc)
        // A swapchain image is defined by the presentation engine; clearing it
        // would fight the frame the surface already produced.
        if texture_impl.is_swapchain {
            continue
        }
        // The view's selector restricts clearing to the mips and layers it
        // exposes, and the aspect keeps depth/stencil planes independent.
        selector := view_impl.selector
        append(&textures, Texture_Init_Action {
            texture = view_impl.texture,
            range   = {
                mip_start   = selector.mip_start,
                mip_end     = selector.mip_start + selector.mip_count,
                layer_start = selector.layer_start,
                layer_end   = selector.layer_start + selector.layer_count,
            },
            kind    = .Needs_Initialized_Memory,
            aspect  = view_impl.aspect,
        })
    }

    return buffers[:], textures[:]
}

/*
Compares two resolved bind group layouts without probing the handle map.

Identity short-circuits the walk, and otherwise each entry must exist at the
same binding with the same visibility and resource type. Layouts are
immutable, so the verdict stays stable for the lifetime of both impls.
*/
@(require_results)
@(private = "file")
vk_bind_group_layout_equivalent_impls :: proc(a_impl, b_impl: ^VK_Bind_Group_Layout_Impl) -> bool {
    // Layouts are immutable, and the common case is the exact object the
    // pipeline layout was built from; identity avoids the per-binding walk.
    // Distinct but structurally equal layouts still take it.
    if a_impl == b_impl {
        return true
    }
    // Different entry counts already guarantee a missing or extra binding.
    if len(a_impl.entries) != len(b_impl.entries) {
        return false
    }
    // Every entry must exist at the same binding and compare equal by
    // visibility and concrete layout type.
    for binding, a_entry in a_impl.entries {
        b_entry, found := b_impl.entries[binding]
        if !found || a_entry.visibility != b_entry.visibility {
            return false
        }
        #partial switch a_type in a_entry.type {
        case Buffer_Binding_Layout:
            b_type, ok := b_entry.type.(Buffer_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case Sampler_Binding_Layout:
            b_type, ok := b_entry.type.(Sampler_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case Texture_Binding_Layout:
            b_type, ok := b_entry.type.(Texture_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case Storage_Texture_Binding_Layout:
            b_type, ok := b_entry.type.(Storage_Texture_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case Acceleration_Structure_Binding_Layout:
            b_type, ok := b_entry.type.(Acceleration_Structure_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case External_Texture_Binding_Layout:
            b_type, ok := b_entry.type.(External_Texture_Binding_Layout)
            if !ok || a_type != b_type {
                return false
            }
        case:
            // An unknown layout variant cannot be equivalent to anything.
            return false
        }
    }
    return true
}

/*
Validates the bound groups in `slots` against the pipeline layout's children.

Empty child layouts impose nothing, and a bound group outside the layout is
ignored. Child impls are cached on `layout_impl`, while
`slot.validated_layout` memoizes the immutable group/layout verdict and is
reset when the slot's group changes.

Inputs:

- `device`: Device reporting validation errors.
- `pipeline_layout`: Public layout handle; zero skips the check.
- `layout_impl`: Resolved impl of `pipeline_layout`.
- `slots`: Bind group slots in group-index order.
- `loc`: Caller location forwarded to error reports.

Returns:

- `true` when every declared child layout has a compatible bound group.
*/
@(require_results)
vk_pipeline_bind_groups_validate :: proc(
    device: Device,
    pipeline_layout: Pipeline_Layout,
    layout_impl: ^VK_Pipeline_Layout_Impl,
    slots: []VK_Bind_Group_Slot,
    loc := #caller_location,
) -> bool {
    if pipeline_layout == {} {
        return true
    }
    // Walk only the child layouts this pipeline layout declares; slot state
    // beyond that count belongs to other pipelines or stays untouched.
    for child, index in layout_impl.bind_group_layouts[:layout_impl.bind_group_layout_count] {
        if child == {} {
            continue
        }
        // A layout with more children than slots has nowhere to bind the group.
        if int(index) >= len(slots) {
            gpu_report_validation_error(
                device,
                "pipeline layout requires a bind group in this slot",
                loc,
            )
            return false
        }
        slot := &slots[index]
        // The memoized verdict is only valid for this exact pipeline layout.
        if slot.validated_layout == pipeline_layout {
            continue
        }
        child_impl := layout_impl.bind_group_layout_impls[index]
        if len(child_impl.entries) == 0 {
            // An empty child layout imposes no requirement; memoize it too.
            slot.validated_layout = pipeline_layout
            continue
        }
        if !slot.assigned {
            gpu_report_validation_error(
                device,
                "pipeline layout requires a bind group in this slot",
                loc,
            )
            return false
        }
        group_impl := slot.group_impl
        if group_impl == nil {
            // Slots constructed without the cache (the bundle-encode walk
            // builds synthetic slots): resolve once here.
            group_impl = vk_bind_group_get_impl(slot.group, loc)
        }
        // Distinct handles still pass when their entries are structurally equal.
        if !vk_bind_group_layout_equivalent_impls(group_impl.layout_impl, child_impl) {
            gpu_report_validation_error(
                device,
                "bound bind group is incompatible with the pipeline layout",
                loc,
            )
            return false
        }
        slot.validated_layout = pipeline_layout
    }
    return true
}

/*
Validates a bind group assignment and returns the resolved group impl.

The index must fit both `MAX_BIND_GROUPS` and the device limit. A null group
clears the slot and must not carry dynamic offsets; otherwise the group must
be live on `device`, its resources cannot be destroyed, and every dynamic
offset must match its binding's alignment and keep the binding inside the
buffer. Returning the impl lets the caller skip a second handle lookup for
the usage merge and descriptor set.

Inputs:

- `device`: Device reporting validation errors and owning the bind slot.
- `device_impl`: Resolved impl of `device`, used for the destroyed-resource
  fast path.
- `group`: Public bind group handle to bind, or zero to clear the slot.
- `group_index`: Bind group index in the pipeline layout.
- `offsets`: Dynamic offsets in binding order.
- `loc`: Caller location forwarded to lookups and error reports.

Returns:

- The resolved group impl (nil for a null group) and whether the bind is valid.
*/
@(require_results)
vk_bind_group_offsets_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    group: Bind_Group,
    group_index: u32,
    offsets: []u32,
    loc := #caller_location,
) -> (
    group_impl: ^VK_Bind_Group_Impl,
    ok: bool,
) {
    // The slot must exist both in the fixed slot array and in the device limit.
    limits := _device_get_internal_impl(device, loc).limits
    if group_index >= MAX_BIND_GROUPS || group_index >= limits.max_bind_groups {
        gpu_report_validation_error(device, "bind group index exceeds max_bind_groups", loc)
        return nil, false
    }
    if group == {} {
        // A cleared slot carries no dynamic offsets; anything else is a caller error.
        if len(offsets) != 0 {
            gpu_report_validation_error(
                device,
                "a null bind group cannot have dynamic offsets",
                loc,
            )
            return nil, false
        }
        return nil, true
    }
    // Resolve the group on the device that owns it so a foreign handle fails the
    // device check below instead of a handle-map panic, and use a single probe so
    // a stale handle reports validation instead of panicking.
    group_device := vk_device_get_impl(group.device, loc)
    group_impl = dhm_get_if_valid(
        &group_device.bind_groups,
        unpack_handle(VK_Bind_Group_Handle, group.handle),
    )
    if group_impl == nil {
        gpu_report_validation_error(device, "bind group is not a live bind group", loc)
        return nil, false
    }
    if group_impl.device != device {
        gpu_report_validation_error(device, "bind group belongs to another device", loc)
        return nil, false
    }
    // One dynamic offset per dynamic binding, in binding order.
    if len(offsets) != len(group_impl.dynamic_bindings) {
        gpu_report_validation_error(
            device,
            "dynamic offset count does not match the bind group",
            loc,
        )
        return nil, false
    }
    // A bind group's resources cannot become live again once destroyed, and an
    // application only destroys resources after it stops using them, so the scan
    // below is pure repeated work while nothing has ever been destroyed. The
    // counter only increases, so a non-zero reading always takes the full path.
    if intr.atomic_load_explicit(&device_impl.destroyed_resources, .Relaxed) != 0 {
        // A destroyed buffer backing a binding is a validation error.
        for buffer_access in group_impl.buffers {
            if vk_buffer_get_impl(buffer_access.buffer, loc).destroyed {
                gpu_report_validation_error(
                    device,
                    "bind group references a destroyed buffer",
                    loc,
                )
                return nil, false
            }
        }
        // The view stays alive through the group's reference, so its parent
        // texture's destroyed flag is the one that matters.
        for view_access in group_impl.texture_views {
            view_impl := vk_texture_view_get_impl(view_access.texture_view, loc)
            if vk_texture_get_impl(view_impl.texture, loc).destroyed {
                gpu_report_validation_error(
                    device,
                    "bind group references a destroyed texture",
                    loc,
                )
                return nil, false
            }
        }
    }
    // Dynamic offsets stay aligned to the binding's required offset alignment and
    // cannot push the segment past the end of the buffer.
    for binding, i in group_impl.dynamic_bindings {
        buffer_impl := vk_buffer_get_impl(binding.binding.buffer, loc)
        // Uniform buffers use the uniform offset alignment; storage buffers use
        // the storage offset alignment.
        alignment := u64(limits.min_uniform_buffer_offset_alignment)
        if binding.type != .Uniform {
            alignment = u64(limits.min_storage_buffer_offset_alignment)
        }
        if alignment > 0 && u64(offsets[i]) % alignment != 0 {
            gpu_report_validation_error(device, "dynamic offset is not aligned", loc)
            return nil, false
        }
        // Compute the bound size the same way creation validated it: `WHOLE_SIZE`
        // means the rest of the buffer from the segment offset.
        visible := buffer_impl.visible_size
        bound_size := visible - min(binding.binding.offset, visible)
        if binding.binding.size != WHOLE_SIZE {
            bound_size = binding.binding.size
        }
        // Use 128-bit math so a huge offset or size cannot wrap past the check.
        end := u128(binding.binding.offset) + u128(offsets[i]) + u128(bound_size)
        if end > u128(visible) {
            gpu_report_validation_error(
                device,
                "dynamic offset pushes the binding past the buffer",
                loc,
            )
            return nil, false
        }
    }
    return group_impl, true
}

/*
Checks how many resources a bind group entry provides for its layout count.

A non-array layout (`count == 0`) must receive a single resource, and an array
layout needs at least one resource unless `Partially_Bound_Binding_Array` lets
the caller leave the array empty. Without that feature the provided count must
match the layout exactly; with it, up to `count` resources are allowed.

Inputs:

- `device`: Device reporting validation errors and feature support.
- `count`: Layout entry's non-zero array count, or zero for a non-array binding.
- `provided`: Number of resources supplied by the bind group entry.
- `is_array_resource`: Whether the entry used the slice form of the resource.
- `loc`: Caller location forwarded to error reports.

Returns:

- `true` when the provided resource count matches the layout rules.
*/
@(require_results)
@(private = "file")
vk_bind_group_validate_array_length :: proc(
    device: Device,
    count: u32,
    provided: int,
    is_array_resource: bool,
    loc := #caller_location,
) -> bool {
    if count == 0 {
        // A single non-array resource is the only valid form for this layout.
        if is_array_resource {
            gpu_report_validation_error(
                device,
                "bind group entry kind does not match the layout",
                loc,
            )
            return false
        }
        return true
    }
    if provided == 0 {
        // With PARTIALLY_BOUND_BINDING_ARRAY every element of an array binding
        // may be left unbound, including binding no elements at all.
        if device_has_feature(device, .Partially_Bound_Binding_Array) {
            return true
        }
        gpu_report_validation_error(
            device,
            "a binding array must provide at least one resource",
            loc,
        )
        return false
    }
    // Arrays cannot exceed the descriptor count the layout declared.
    if provided > int(count) {
        gpu_report_validation_error(
            device,
            "binding array has more resources than the layout declares",
            loc,
        )
        return false
    }
    // A shorter array requires the partially-bound feature.
    if provided != int(count) && !device_has_feature(device, .Partially_Bound_Binding_Array) {
        gpu_report_validation_error(device, "binding array size does not match the layout", loc)
        return false
    }
    return true
}

/*
Validates a bind group descriptor against its layout without touching Vulkan.

Checks the layout handle, entry count, duplicate and undeclared bindings, and
every resource's kind, device ownership, liveness, public usage, alignment,
size and format rules. Resource validation reports through the device error
path and returns `false` instead of dereferencing a foreign or stale handle.

Inputs:

- `device`: Device reporting validation errors.
- `device_impl`: Resolved impl of `device`, used for its limits and sampler
  table.
- `descriptor`: Public bind group description to validate.
- `loc`: Caller location forwarded to error reports.

Returns:

- `true` when the descriptor can be resolved into a bind group.
*/
@(require_results)
@(private = "file")
vk_bind_group_validate :: proc(
    device: Device,
    device_impl: ^VK_Device_Impl,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> bool {
    valid := true
    limits := _device_get_internal_impl(device, loc).limits

    // Validation collects seen binding numbers on the temp allocator so a
    // failed create does not need to free anything explicitly.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Resolve the layout on the device that owns it so a foreign handle fails
    // the device check below instead of a handle-map panic.
    layout_impl: ^VK_Bind_Group_Layout_Impl
    if descriptor.layout != {} {
        layout_device := vk_device_get_impl(descriptor.layout.device, loc)
        layout_impl = dhm_get_if_valid(
            &layout_device.bind_group_layouts,
            unpack_handle(VK_Bind_Group_Layout_Handle, descriptor.layout.handle),
        )
    }
    if layout_impl == nil {
        gpu_report_validation_error(device, "bind group layout is not a live layout", loc)
        return false
    }
    // A layout kept alive only by borrows has no public reference left.
    if intr.atomic_load_explicit(&layout_impl.ref, .Relaxed) == 0 {
        gpu_report_validation_error(device, "bind group layout has been released", loc)
        return false
    }
    if layout_impl.device != device {
        gpu_report_validation_error(device, "bind group layout belongs to another device", loc)
        return false
    }
    // The bind group must provide one entry per layout binding, so a count
    // mismatch is reported but validation continues to list entry problems.
    if len(descriptor.entries) != len(layout_impl.entries) {
        gpu_report_validation_error(
            device,
            "bind group entry count does not match the layout",
            loc,
        )
        valid = false
    }

    features := device_get_features(device, loc)
    // Track seen binding numbers inline; descriptors are small and this avoids
    // a map allocation per create.
    seen_bindings := make([dynamic]u32, 0, len(descriptor.entries), ta)

    for entry in descriptor.entries {
        // Duplicate binding numbers make the entry/layout mapping ambiguous.
        for previous in seen_bindings {
            if previous == entry.binding {
                gpu_report_validation_error(device, "bind group entry names a binding twice", loc)
                valid = false
            }
        }
        append(&seen_bindings, entry.binding)

        // Undeclared bindings are reported and skipped; the final scan below
        // catches the layout binding left without an entry.
        layout_entry, found := layout_impl.entries[entry.binding]
        if !found {
            gpu_report_validation_error(
                device,
                "bind group entry names a binding the layout does not declare",
                loc,
            )
            valid = false
            continue
        }

        #partial switch resource in entry.resource {
        case Buffer_Binding, []Buffer_Binding:
            // Buffer entries may be a single resource or an array; both must
            // match a buffer layout entry.
            layout, is_buffer := layout_entry.type.(Buffer_Binding_Layout)
            if !is_buffer {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                break
            }
            // Normalize both resource forms to a slice and remember whether the
            // caller used the array form for the layout shape check.
            bindings: []Buffer_Binding
            is_array_resource: bool
            #partial switch v in resource {
            case Buffer_Binding:
                bindings = []Buffer_Binding{v}
            case []Buffer_Binding:
                bindings = v
                is_array_resource = true
            case:
            }
            if !vk_bind_group_validate_array_length(
                device,
                layout_entry.count,
                len(bindings),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            // The required public usage follows the layout's buffer type; the
            // undefined type is rejected as a defensive fallback.
            required_usage: Buffer_Usages
            #partial switch layout.type {
            case .Uniform:
                required_usage = {.Uniform}
            case .Storage, .Read_Only_Storage:
                required_usage = {.Storage}
            case .Undefined:
                gpu_report_validation_error(device, "invalid buffer binding layout", loc)
                valid = false
            }
            for binding in bindings {
                // Look up the buffer without panicking so a released, foreign
                // or destroyed handle reports validation instead.
                buffer_impl: ^VK_Buffer_Impl
                if binding.buffer != {} {
                    buffer_device := vk_device_get_impl(binding.buffer.device, loc)
                    buffer_impl = dhm_get_if_valid(
                        &buffer_device.buffers,
                        unpack_handle(VK_Buffer_Handle, binding.buffer.handle),
                    )
                }
                if buffer_impl == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer is not a live buffer",
                        loc,
                    )
                    valid = false
                    continue
                }
                if buffer_impl.destroyed {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer has been destroyed",
                        loc,
                    )
                    valid = false
                    continue
                }
                if buffer_impl.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
                // The buffer must be usable from its declared public usage.
                if (buffer_impl.public_usage & required_usage) != required_usage {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer is missing the required usage",
                        loc,
                    )
                    valid = false
                }
                // Offsets use the alignment limit for the buffer type, matching
                // Vulkan's minimum offset alignment requirements.
                alignment := u64(limits.min_uniform_buffer_offset_alignment)
                if layout.type == .Storage || layout.type == .Read_Only_Storage {
                    alignment = u64(limits.min_storage_buffer_offset_alignment)
                }
                if alignment > 0 && binding.offset % alignment != 0 {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer offset is not aligned",
                        loc,
                    )
                    valid = false
                }
                // The bound range is clamped to the buffer's visible size and
                // must fit inside it; `WHOLE_SIZE` selects the rest of the buffer.
                visible := buffer_impl.visible_size
                if binding.offset > visible {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer offset is outside the buffer",
                        loc,
                    )
                    valid = false
                    continue
                }
                bound_size := visible - binding.offset
                if binding.size == 0 {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer size must not be zero",
                        loc,
                    )
                    valid = false
                } else if binding.size != WHOLE_SIZE {
                    if binding.size > bound_size {
                        gpu_report_validation_error(
                            device,
                            "bind group buffer range is outside the buffer",
                            loc,
                        )
                        valid = false
                        continue
                    }
                    bound_size = binding.size
                }
                // Storage buffer bindings must cover a whole number of 4-byte words.
                if (layout.type == .Storage || layout.type == .Read_Only_Storage) &&
                   bound_size % u64(STORAGE_BINDING_SIZE_ALIGNMENT) != 0 {
                    gpu_report_validation_error(
                        device,
                        "storage buffer binding size must be a multiple of 4",
                        loc,
                    )
                    valid = false
                }
                // Layout minimum and device maximum limits apply to the effective
                // bound size.
                if layout.min_binding_size != 0 && bound_size < layout.min_binding_size {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer range is under min_binding_size",
                        loc,
                    )
                    valid = false
                }
                max_binding_size := limits.max_storage_buffer_binding_size
                if layout.type == .Uniform {
                    max_binding_size = limits.max_uniform_buffer_binding_size
                }
                if max_binding_size != 0 && bound_size > max_binding_size {
                    gpu_report_validation_error(
                        device,
                        "bind group buffer range exceeds the binding-size limit",
                        loc,
                    )
                    valid = false
                }
            }

        case Sampler, []Sampler:
            // Sampler entries mirror the buffer array rules, then check the
            // sampler's comparison/filtering mode against the layout type.
            layout, is_sampler := layout_entry.type.(Sampler_Binding_Layout)
            if !is_sampler {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                break
            }
            samplers: []Sampler
            is_array_resource: bool
            #partial switch v in resource {
            case Sampler:
                samplers = []Sampler{v}
            case []Sampler:
                samplers = v
                is_array_resource = true
            case:
            }
            if !vk_bind_group_validate_array_length(
                device,
                layout_entry.count,
                len(samplers),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            for sampler in samplers {
                // A sampler binding needs a live sampler on this device; the
                // sampler table itself is keyed by the public handle.
                if sampler == {} {
                    gpu_report_validation_error(
                        device,
                        "bind group sampler is not a live sampler",
                        loc,
                    )
                    valid = false
                    continue
                }
                if sampler.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group sampler belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
                vk_sampler_impl := dhm_get_if_valid(
                    &device_impl.samplers,
                    unpack_handle(VK_Sampler_Handle, sampler.handle),
                )
                if vk_sampler_impl == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group sampler is not a live sampler",
                        loc,
                    )
                    valid = false
                    continue
                }
                // Filtering is any linear filter in the sampler create info; the
                // layout type decides which combinations are legal.
                info := vk_sampler_impl.create_info
                comparison := info.compareEnable
                filtering :=
                    info.magFilter == .LINEAR ||
                    info.minFilter == .LINEAR ||
                    info.mipmapMode == .LINEAR
                // `.Comparison` requires comparison enabled, `.Non_Filtering`
                // rejects both comparison and filtering, and other layouts reject
                // comparison.
                #partial switch layout.type {
                case .Comparison:
                    if !comparison {
                        gpu_report_validation_error(
                            device,
                            "comparison sampler layout requires a comparison sampler",
                            loc,
                        )
                        valid = false
                    }
                case .Non_Filtering:
                    if comparison {
                        gpu_report_validation_error(
                            device,
                            "a non-filtering sampler layout cannot use a comparison sampler",
                            loc,
                        )
                        valid = false
                    } else if filtering {
                        gpu_report_validation_error(
                            device,
                            "a non-filtering sampler layout cannot use a filtering sampler",
                            loc,
                        )
                        valid = false
                    }
                case:
                    if comparison {
                        gpu_report_validation_error(
                            device,
                            "a sampler with comparison enabled requires a comparison layout",
                            loc,
                        )
                        valid = false
                    }
                }
            }

        case Texture_View, []Texture_View:
            // Texture view entries cover both sampled and storage texture layouts;
            // the layout type is checked once the view's own state is known.
            views: []Texture_View
            is_array_resource: bool
            #partial switch v in resource {
            case Texture_View:
                views = []Texture_View{v}
            case []Texture_View:
                views = v
                is_array_resource = true
            case:
            }
            if !vk_bind_group_validate_array_length(
                device,
                layout_entry.count,
                len(views),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            for view in views {
                // Resolve the view without panicking, then its parent texture for
                // the ownership and destroyed checks.
                view_impl: ^VK_Texture_View_Impl
                if view != {} {
                    view_device := vk_device_get_impl(view.device, loc)
                    view_impl = dhm_get_if_valid(
                        &view_device.texture_views,
                        unpack_handle(VK_Texture_View_Handle, view.handle),
                    )
                }
                if view_impl == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group texture view is not a live view",
                        loc,
                    )
                    valid = false
                    continue
                }
                texture_impl := vk_texture_get_impl(view_impl.texture, loc)
                // The view and its texture must both belong to this device.
                if view_impl.device != device || texture_impl.base.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group texture belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
                if texture_impl.destroyed {
                    gpu_report_validation_error(
                        device,
                        "bind group texture has been destroyed",
                        loc,
                    )
                    valid = false
                    continue
                }
                // A combined depth-stencil view cannot be bound: WebGPU requires
                // the caller to pick a single aspect.
                aspects := texture_format_aspects_from(view_impl.format)
                if view_impl.aspect == .All && .Depth in aspects && .Stencil in aspects {
                    gpu_report_validation_error(
                        device,
                        "a combined depth-stencil aspect cannot be bound",
                        loc,
                    )
                    valid = false
                    continue
                }
                // Sampled layouts validate usage, dimension and sample count/type;
                // storage layouts validate format, selector and swizzle instead.
                #partial switch layout in layout_entry.type {
                case Texture_Binding_Layout:
                    // Both the view and its parent texture must be usable as a
                    // sampled texture binding.
                    if .Texture_Binding not_in view_impl.public_usage {
                        gpu_report_validation_error(
                            device,
                            "texture view is missing the [Texture_Binding] usage",
                            loc,
                        )
                        valid = false
                    }
                    if .Texture_Binding not_in texture_impl.public_usage {
                        gpu_report_validation_error(
                            device,
                            "texture is missing the [Texture_Binding] usage",
                            loc,
                        )
                        valid = false
                    }
                    if view_impl.dimension != layout.view_dimension {
                        gpu_report_validation_error(
                            device,
                            "texture view dimension does not match the layout",
                            loc,
                        )
                        valid = false
                    }
                    // Multisampled layouts must match the texture's sample count.
                    if (texture_impl.sample_count > 1) != layout.multisampled {
                        gpu_report_validation_error(
                            device,
                            "texture multisampling does not match the layout",
                            loc,
                        )
                        valid = false
                    }
                    // Sample type matching follows the WebGPU rules: `.Float` only
                    // accepts filterable floating-point views, `.Unfilterable_Float`
                    // also allows unfilterable floats and depth, integer/depth layouts
                    // need an exact match, and other sample types accept anything.
                    actual := texture_format_sample_type(
                        view_impl.format,
                        view_impl.aspect,
                        features[:],
                    )
                    sample_ok := false
                    #partial switch layout.sample_type {
                    case .Float:
                        sample_ok = actual == .Float
                    case .Unfilterable_Float:
                        sample_ok =
                            actual == .Float || actual == .Unfilterable_Float || actual == .Depth
                    case .Sint, .Uint, .Depth:
                        sample_ok = actual == layout.sample_type
                    case:
                        sample_ok = true
                    }
                    if !sample_ok {
                        gpu_report_validation_error(
                            device,
                            "texture sample type does not match the layout",
                            loc,
                        )
                        valid = false
                    }

                case Storage_Texture_Binding_Layout:
                    // Storage bindings need storage usage on both view and texture,
                    // the exact format the layout declares, a single mip level, no
                    // component swizzle and a matching view dimension.
                    if .Storage_Binding not_in view_impl.public_usage {
                        gpu_report_validation_error(
                            device,
                            "texture view is missing the [Storage_Binding] usage",
                            loc,
                        )
                        valid = false
                    }
                    if .Storage_Binding not_in texture_impl.public_usage {
                        gpu_report_validation_error(
                            device,
                            "texture is missing the [Storage_Binding] usage",
                            loc,
                        )
                        valid = false
                    }
                    if view_impl.format != layout.format {
                        gpu_report_validation_error(
                            device,
                            "storage texture format does not match the layout",
                            loc,
                        )
                        valid = false
                    }
                    if view_impl.selector.mip_count != 1 {
                        gpu_report_validation_error(
                            device,
                            "storage texture binding must cover one mip level",
                            loc,
                        )
                        valid = false
                    }
                    if view_impl.swizzle != {} {
                        gpu_report_validation_error(
                            device,
                            "storage texture binding cannot use a component swizzle",
                            loc,
                        )
                        valid = false
                    }
                    if view_impl.dimension != layout.view_dimension {
                        gpu_report_validation_error(
                            device,
                            "storage texture dimension does not match the layout",
                            loc,
                        )
                        valid = false
                    }

                case:
                    gpu_report_validation_error(
                        device,
                        "bind group entry kind does not match the layout",
                        loc,
                    )
                    valid = false
                }
            }

        case Tlas, []Tlas:
            // Acceleration structure entries follow the shared array rules and
            // must refer to a live, non-destroyed TLAS on this device.
            _, is_acceleration := layout_entry.type.(Acceleration_Structure_Binding_Layout)
            if !is_acceleration {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                break
            }
            tlases: []Tlas
            is_array_resource: bool
            #partial switch v in resource {
            case Tlas:
                tlases = []Tlas{v}
            case []Tlas:
                tlases = v
                is_array_resource = true
            case:
            }
            if !vk_bind_group_validate_array_length(
                device,
                layout_entry.count,
                len(tlases),
                is_array_resource,
                loc,
            ) {
                valid = false
            }
            for tlas in tlases {
                // Single probe; a released or stale TLAS handle reports validation.
                tlas_impl: ^VK_Tlas_Impl
                if tlas != {} {
                    tlas_device := vk_device_get_impl(tlas.device, loc)
                    tlas_impl = dhm_get_if_valid(
                        &tlas_device.tlas_s,
                        unpack_handle(VK_Tlas_Handle, tlas.handle),
                    )
                }
                if tlas_impl == nil {
                    gpu_report_validation_error(
                        device,
                        "bind group TLAS is not a live acceleration structure",
                        loc,
                    )
                    valid = false
                    continue
                }
                if tlas_impl.destroyed {
                    gpu_report_validation_error(device, "bind group TLAS has been destroyed", loc)
                    valid = false
                    continue
                }
                if tlas_impl.device != device {
                    gpu_report_validation_error(
                        device,
                        "bind group TLAS belongs to another device",
                        loc,
                    )
                    valid = false
                    continue
                }
            }

        case:
            // A resource union variant outside the cases above is invalid.
            gpu_report_validation_error(device, "bind group entry has no resource", loc)
            valid = false
        }
    }

    // The entry count matched above, but a duplicate or undeclared binding can
    // still leave a layout binding unprovided; make sure every declared binding
    // was named.
    for binding, _ in layout_impl.entries {
        if !slice.contains(seen_bindings[:], binding) {
            gpu_report_validation_error(
                device,
                "bind group does not provide an entry for every layout binding",
                loc,
            )
            valid = false
        }
    }

    return valid
}

/*
Resolves a bind group descriptor into the flattened resource lists the backend
consumes.

Every binding is matched to its layout entry, the internal tracker usage of
each resource is derived, and the lists are built in descriptor order. The
returned `used` states are initialized with the device allocator and transfer
ownership to the bind group; the flattened lists are allocated with the temp
allocator.

Inputs:

- `device`: Device that owns the resources and the returned tracker state.
- `descriptor`: Public bind group description already validated by
  `vk_bind_group_validate`.
- `loc`: Caller location forwarded to lookups and assertions.

Returns:

- The per-binding entries, flattened buffer/sampler/view/acceleration lists,
  and the combined tracker usage state.
*/
@(require_results)
vk_resolve_bind_group :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> (
    entries: []Bind_Group_Impl_Entry,
    buffers: []Bind_Group_Impl_Buffer,
    samplers: []Sampler,
    texture_views: []Bind_Group_Impl_Texture_View,
    acceleration_structures: []Tlas,
    used: Bind_Group_States,
) {
    // The public layer validated the descriptor before calling this, so the
    // asserts below mark invariants rather than expected failures.
    assert(device != {}, "Invalid device", loc)
    assert(descriptor.layout != {}, "Invalid bind group layout", loc)

    // Resolve the device and layout once; both are consulted per binding below.
    device_impl := vk_device_get_impl(device, loc)
    layout_impl := vk_bind_group_layout_get_impl(descriptor.layout, loc)
    partially_bound := device_has_feature(device, .Partially_Bound_Binding_Array)

    assert(len(descriptor.entries) == len(layout_impl.entries), "Bindings number mismatch", loc)

    ta := default_temp_allocator()

    // Capacity hint only: every binding contributes at most one of each kind.
    entry_capacity := len(descriptor.entries)

    // Ownership of `used` passes to the bind group. The flattened resource
    // lists are only read by the backend, so they are freed here.
    entry_list := make([dynamic]Bind_Group_Impl_Entry, 0, entry_capacity, ta)
    buffer_list := make([dynamic]Bind_Group_Impl_Buffer, 0, entry_capacity, ta)
    sampler_list := make([dynamic]Sampler, 0, entry_capacity, ta)
    texture_view_list := make([dynamic]Bind_Group_Impl_Texture_View, 0, entry_capacity, ta)
    acceleration_structure_list := make([dynamic]Tlas, 0, entry_capacity, ta)

    // Tracker usage starts empty and accumulates each bound resource below.
    bind_group_states_init(&used, device_impl.allocator)

    for entry in descriptor.entries {
        // Each entry must name a layout binding; validation already proved it.
        layout_entry, declared := layout_impl.entries[entry.binding]
        assert(declared, "Bind group entry has no matching layout entry", loc)

        // Default to a single descriptor; array cases overwrite the size with
        // the actual number of resources provided.
        resolved := Bind_Group_Impl_Entry {
            binding            = entry.binding,
            type               = layout_entry.type,
            binding_array_size = max(1, layout_entry.count),
        }
        expected_count := int(resolved.binding_array_size)

        switch r in entry.resource {
        case Buffer_Binding:
            // A single resource satisfies a single-element layout (and partially
            // bound layouts that allow a short array).
            assert(r.buffer != {}, "invalid buffer", loc)
            assert(
                expected_count == 1 || partially_bound,
                "buffer binding expects a single resource",
                loc,
            )
            resolved.binding_array_size = 1
            uses, is_storage := bind_group_buffer_internal_use(layout_entry, loc)
            resolved.resource_index = len(buffer_list)
            append(&buffer_list, Bind_Group_Impl_Buffer{binding = r, is_storage = is_storage})
            buffer_bind_group_state_insert_single(
                &used.buffers,
                _buffer_tracker_index(r.buffer),
                r.buffer,
                uses,
            )

        case []Buffer_Binding:
            // Buffer arrays keep the provided count and append every segment with
            // the same layout-derived usage.
            assert(
                len(r) > 0 || (partially_bound && expected_count > 0),
                "buffer binding array must not be empty",
                loc,
            )
            assert(len(r) <= expected_count, "buffer binding array is too long", loc)
            assert(
                partially_bound || len(r) == expected_count,
                "buffer binding array size does not match layout",
                loc,
            )
            resolved.binding_array_size = u32(len(r))
            uses, is_storage := bind_group_buffer_internal_use(layout_entry, loc)
            resolved.resource_index = len(buffer_list)
            for bb in r {
                assert(bb.buffer != {}, "invalid buffer", loc)
                append(&buffer_list, Bind_Group_Impl_Buffer{binding = bb, is_storage = is_storage})
                buffer_bind_group_state_insert_single(
                    &used.buffers,
                    _buffer_tracker_index(bb.buffer),
                    bb.buffer,
                    uses,
                )
            }

        case Sampler:
            // Samplers need no tracker usage, only the list of handles to reference.
            assert(r != {}, "invalid sampler", loc)
            assert(
                expected_count == 1 || partially_bound,
                "sampler binding expects a single resource",
                loc,
            )
            resolved.binding_array_size = 1
            resolved.resource_index = len(sampler_list)
            append(&sampler_list, r)

        case []Sampler:
            assert(
                len(r) > 0 || (partially_bound && expected_count > 0),
                "sampler binding array must not be empty",
                loc,
            )
            assert(len(r) <= expected_count, "sampler binding array is too long", loc)
            assert(
                partially_bound || len(r) == expected_count,
                "sampler binding array size does not match layout",
                loc,
            )
            resolved.binding_array_size = u32(len(r))
            resolved.resource_index = len(sampler_list)
            for smp in r {
                assert(smp != {}, "invalid sampler", loc)
                append(&sampler_list, smp)
            }

        case Texture_View:
            // Texture views record their parent texture and selector in the usage
            // tracker alongside the view handle itself.
            assert(r != {}, "invalid texture view", loc)
            assert(
                expected_count == 1 || partially_bound,
                "texture view binding expects a single resource",
                loc,
            )
            resolved.binding_array_size = 1
            uses, is_storage := bind_group_view_internal_use(layout_entry, loc)
            resolved.resource_index = len(texture_view_list)
            append(
                &texture_view_list,
                Bind_Group_Impl_Texture_View{view = r, is_storage = is_storage},
            )
            view_impl := vk_texture_view_get_impl(r, loc)
            texture_view_bind_group_state_insert_single(
                &used.views,
                r,
                vk_tracked_texture(view_impl.texture, vk_texture_get_impl(view_impl.texture, loc)),
                view_impl.selector,
                uses,
            )

        case []Texture_View:
            assert(
                len(r) > 0 || (partially_bound && expected_count > 0),
                "texture view binding array must not be empty",
                loc,
            )
            assert(len(r) <= expected_count, "texture view binding array is too long", loc)
            assert(
                partially_bound || len(r) == expected_count,
                "texture view binding array size does not match layout",
                loc,
            )
            resolved.binding_array_size = u32(len(r))
            uses, is_storage := bind_group_view_internal_use(layout_entry, loc)
            resolved.resource_index = len(texture_view_list)
            for tv in r {
                assert(tv != {}, "invalid texture view", loc)
                append(
                    &texture_view_list,
                    Bind_Group_Impl_Texture_View{view = tv, is_storage = is_storage},
                )
                view_impl := vk_texture_view_get_impl(tv, loc)
                texture_view_bind_group_state_insert_single(
                    &used.views,
                    tv,
                    vk_tracked_texture(
                        view_impl.texture,
                        vk_texture_get_impl(view_impl.texture, loc),
                    ),
                    view_impl.selector,
                    uses,
                )
            }
        case Tlas:
            // Acceleration structures are only referenced by the group; their usage
            // lives in the referenced list rather than Bind_Group_States.
            assert(r != {}, "invalid TLAS", loc)
            assert(
                expected_count == 1 || partially_bound,
                "acceleration structure binding expects a single resource",
                loc,
            )
            resolved.binding_array_size = 1
            resolved.resource_index = len(acceleration_structure_list)
            append(&acceleration_structure_list, r)
        case []Tlas:
            assert(
                len(r) > 0 || (partially_bound && expected_count > 0),
                "acceleration structure binding array must not be empty",
                loc,
            )
            assert(
                len(r) <= expected_count,
                "acceleration structure binding array is too long",
                loc,
            )
            assert(
                partially_bound || len(r) == expected_count,
                "acceleration structure binding array size does not match layout",
                loc,
            )
            resolved.binding_array_size = u32(len(r))
            resolved.resource_index = len(acceleration_structure_list)
            for tlas in r {
                assert(tlas != {}, "invalid TLAS", loc)
                append(&acceleration_structure_list, tlas)
            }
        case External_Texture:
            // Validation rejects external textures for this backend.
            panic("external textures are not supported by the Vulkan backend", loc)
        case:
            // Every resource union variant is handled above.
            panic("Unsupported bind group entry resource", loc)
        }

        // Keep the binding order so `resource_index` offsets stay valid.
        append(&entry_list, resolved)
    }

    entries = entry_list[:]
    buffers = buffer_list[:]
    samplers = sampler_list[:]
    texture_views = texture_view_list[:]
    acceleration_structures = acceleration_structure_list[:]

    // Merge per-resource usages into the optimized summary the draw-time path
    // reads.
    bind_group_states_optimize(&used)

    return
}

/*
Creates a bind group from a validated descriptor.

Validation runs first so invalid entries report through the device error path
and return a null handle. The descriptor set is allocated from the layout's
bucket, descriptors are written once, and the resolved resources are
referenced for the lifetime of the group. On a descriptor allocation failure
the layout borrow and the tracker state built for the group are rolled back.

Inputs:

- `device`: Device that owns the new bind group.
- `descriptor`: Public bind group description to validate and resolve.
- `loc`: Caller location forwarded to lookups, Vulkan helpers and errors.

Returns:

- A new `Bind_Group` handle, or `{}` when validation or allocation fails.
*/
@(require_results)
vk_create_bind_group :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    impl := vk_device_get_impl(device, loc)

    // Reject the descriptor before allocating anything; validation reports the
    // first invalid entry through the device error callback.
    if !vk_bind_group_validate(device, impl, descriptor, loc) {
        return {}
    }
    layout_impl := vk_bind_group_layout_get_impl(descriptor.layout, loc)

    // Collect dynamic-offset buffer bindings in binding order; Vulkan expects
    // dynamic offsets in ascending set/binding order at bind time.
    dynamic_bindings := make(
        [dynamic]VK_Dynamic_Binding,
        0,
        len(descriptor.entries),
        impl.allocator,
    )
    for entry in descriptor.entries {
        layout_entry, found := layout_impl.entries[entry.binding]
        if !found {
            continue
        }
        layout, is_buffer := layout_entry.type.(Buffer_Binding_Layout)
        if !is_buffer || !layout.has_dynamic_offset {
            continue
        }
        #partial switch v in entry.resource {
        case Buffer_Binding:
            append(
                &dynamic_bindings,
                VK_Dynamic_Binding{key = entry.binding, binding = v, type = layout.type},
            )
        case []Buffer_Binding:
            for binding in v {
                append(
                    &dynamic_bindings,
                    VK_Dynamic_Binding{key = entry.binding, binding = binding, type = layout.type},
                )
            }
        case:
        }
    }
    // Sort by the application binding number so bind-time validation and the
    // offset list agree on order.
    slice.sort_by(dynamic_bindings[:], proc(a, b: VK_Dynamic_Binding) -> bool {
        return a.key < b.key
    })

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Resolve the flattened resource lists and tracker usage on the temp
    // allocator; ownership of `used` moves into the bind group below.
    res_entries, res_buffers, res_samplers, res_views, res_accels, used :=
        vk_resolve_bind_group(device, descriptor, loc)

    // Borrow the layout for the group's lifetime so a public release of the
    // layout keeps the descriptors and cached impl alive while the group exists.
    vk_bind_group_layout_borrow(descriptor.layout)

    vk_descriptor_set := vk_descriptor_allocator_alloc(
        &impl.descriptor,
        VK_Descriptor_Layout_Info {
            raw                     = layout_impl.raw,
            desc_count              = layout_impl.desc_count,
            contains_binding_arrays = layout_impl.contains_binding_arrays,
        },
    )
    if vk_descriptor_set.raw == {} {
        // The allocator already reported the reason. Undo the borrow and the
        // state built above so a failed create leaves nothing behind.
        vk_bind_group_layout_drop_borrow(descriptor.layout, loc)
        bind_group_states_free(&used)
        delete(dynamic_bindings)
        return {}
    }

    // Reserve descriptor storage up front: one write per non-empty binding, one
    // buffer info per buffer, one image info per sampler or view, and one
    // acceleration-structure write and handle per acceleration structure.
    buffer_desc_count := len(res_buffers)
    image_desc_count := len(res_samplers) + len(res_views)
    acceleration_structure_count := len(res_accels)

    writes := make([]vk.WriteDescriptorSet, len(res_entries), ta)
    buffer_infos := make([]vk.DescriptorBufferInfo, buffer_desc_count, ta)
    image_infos := make([]vk.DescriptorImageInfo, image_desc_count, ta)
    acceleration_structure_writes := make(
        []vk.WriteDescriptorSetAccelerationStructureKHR,
        acceleration_structure_count,
        ta,
    )
    acceleration_structure_handles := make(
        []vk.AccelerationStructureKHR,
        acceleration_structure_count,
        ta,
    )

    // Access lists owned by the group: they keep references and cached impls
    // for the resources actually written to the descriptor set.
    buffers := make([dynamic]VK_Buffer_Access, 0, buffer_desc_count, impl.allocator)
    texture_views := make(
        [dynamic]VK_Texture_View_Access,
        0,
        len(res_views),
        impl.allocator,
    )
    samplers := make([dynamic]Sampler, 0, len(res_samplers), impl.allocator)
    acceleration_structures := make([dynamic]Tlas, 0, acceleration_structure_count, impl.allocator)

    // Running indices into the write and descriptor-info arrays.
    write_idx, buffer_idx, image_idx, acceleration_idx: int

    for entry in res_entries {
        // Application binding numbers are mapped to Vulkan binding numbers when the
        // layout is created; only the lookup is a backend concern.
        layout_index, layout_found := slice.binary_search_by(
            layout_impl.binding_map,
            entry.binding,
            proc(layout_entry: VK_Binding_Info, binding: u32) -> slice.Ordering {
                return slice.cmp(layout_entry.key, binding)
            },
        )
        assert(layout_found, "Failed to find bind group layout entry for binding", loc)
        layout_binding := layout_impl.binding_map[layout_index]

        layout_entry := layout_impl.entries[layout_binding.key]

        // An empty partially-bound array has no descriptors to write and is
        // skipped entirely.
        if entry.binding_array_size == 0 {
            continue
        }
        // Without partially-bound arrays the provided count must equal the layout;
        // with the feature it must not exceed it.
        if device_has_feature(device, .Partially_Bound_Binding_Array) {
            assert(
                entry.binding_array_size <= layout_binding.binding_array_size,
                "Descriptor count exceeds the layout",
                loc,
            )
        } else {
            assert(
                entry.binding_array_size == layout_binding.binding_array_size,
                "Descriptor count mismatch for binding (provided != layout expected)",
                loc,
            )
        }

        // The resolved resource lists are flat; this binding's resources occupy
        // `[resource_index, end)`.
        end := entry.resource_index + int(entry.binding_array_size)

        // Fill the common descriptor write fields; the type-specific payload is
        // attached in the switch below.
        writes[write_idx] = vk.WriteDescriptorSet {
            sType           = .WRITE_DESCRIPTOR_SET,
            dstSet          = vk_descriptor_set.raw,
            dstBinding      = layout_binding.binding,
            dstArrayElement = 0,
            descriptorCount = entry.binding_array_size,
            descriptorType  = vk_conv_to_descriptor_type(layout_entry),
        }

        #partial switch t in entry.type {
        case Buffer_Binding_Layout:
            writes[write_idx].pBufferInfo = &buffer_infos[buffer_idx]

            // Write each buffer info and record the access for the group's lifetime.
            for slot in res_buffers[entry.resource_index:end] {
                buffer_impl := vk_buffer_get_impl(slot.binding.buffer, loc)
                buffer_infos[buffer_idx] = vk.DescriptorBufferInfo {
                    buffer = buffer_impl.vk_buffer,
                    offset = vk.DeviceSize(slot.binding.offset),
                    range  = vk.DeviceSize(slot.binding.size),
                }
                append(&buffers, VK_Buffer_Access {
                    buffer     = slot.binding.buffer,
                    is_storage = slot.is_storage,
                })
                vk_buffer_add_ref(slot.binding.buffer)
                buffer_idx += 1
            }

        case Sampler_Binding_Layout:
            writes[write_idx].pImageInfo = &image_infos[image_idx]

            // Each sampler write points at the cached Vulkan sampler handle.
            for smp in res_samplers[entry.resource_index:end] {
                sampler_impl := vk_sampler_get_impl(smp, loc)
                image_infos[image_idx] = vk.DescriptorImageInfo {
                    sampler = sampler_impl.vk_sampler,
                }
                append(&samplers, smp)
                vk_sampler_add_ref(smp)
                image_idx += 1
            }

        case Texture_Binding_Layout, Storage_Texture_Binding_Layout:
            writes[write_idx].pImageInfo = &image_infos[image_idx]

            // Sampled views are read-only in shaders, while storage views use the
            // general layout so shader writes are legal.
            for slot in res_views[entry.resource_index:end] {
                tv_impl := vk_texture_view_get_impl(slot.view, loc)
                image_infos[image_idx] = vk.DescriptorImageInfo {
                    imageView   = tv_impl.vk_image_view,
                    imageLayout =
                        vk.ImageLayout.GENERAL if slot.is_storage else .SHADER_READ_ONLY_OPTIMAL,
                }
                append(&texture_views, VK_Texture_View_Access {
                    texture_view = slot.view,
                    is_storage   = slot.is_storage,
                    view_impl    = tv_impl,
                })
                vk_texture_view_add_ref(slot.view)
                image_idx += 1
            }

        case Acceleration_Structure_Binding_Layout:
            assert(
                acceleration_structure_count > 0,
                "Missing acceleration structure resources",
                loc,
            )
            // Chain the acceleration-structure write through the write's `pNext`.
            acceleration_structure_writes[acceleration_idx] =
                vk.WriteDescriptorSetAccelerationStructureKHR {
                    sType                      = .WRITE_DESCRIPTOR_SET_ACCELERATION_STRUCTURE_KHR,
                    accelerationStructureCount = entry.binding_array_size,
                    pAccelerationStructures    = &acceleration_structure_handles[acceleration_idx],
                }
            writes[write_idx].pNext = &acceleration_structure_writes[acceleration_idx]
            // Record each TLAS handle and keep a reference on the acceleration
            // structure.
            for tlas in res_accels[entry.resource_index:end] {
                tlas_impl := vk_tlas_get_impl(tlas, loc)
                acceleration_structure_handles[acceleration_idx] = tlas_impl.vk_acceleration
                append(&acceleration_structures, tlas)
                add_ref(tlas_impl, loc)
                acceleration_idx += 1
            }

        case:
            // Every layout entry type was handled by the cases above.
            panic("Unsupported bind group entry resource", loc)
        }

        write_idx += 1
    }

    // A layout with only empty partially-bound arrays has no writes to submit.
    if write_idx > 0 {
        // One update call submits every descriptor write at once.
        vk.UpdateDescriptorSets(impl.vk_device, u32(write_idx), raw_data(writes), 0, nil)
    }

    // Resolve the ranges the bound resources read before recording the actions
    // the group will replay when bound.
    buffer_init_actions, texture_init_actions := vk_collect_bind_group_init_actions(
        res_buffers,
        res_views,
        impl.allocator,
        loc,
    )

    // Publish the group only after every field is populated; add_impl returns a
    // handle that becomes visible to other threads after insertion.
    _, handle := add_impl(&impl.bind_groups, VK_Bind_Group_Impl {
        base = _Bind_Group_Impl {
            device = device,
            layout = descriptor.layout,
            used   = used,
        },
        descriptor_set          = vk_descriptor_set,
        buffers                 = buffers[:],
        texture_views           = texture_views[:],
        samplers                = samplers[:],
        acceleration_structures = acceleration_structures[:],
        buffer_init_actions     = buffer_init_actions,
        texture_init_actions    = texture_init_actions,
        dynamic_bindings        = dynamic_bindings[:],
        layout_impl             = layout_impl,
    })

    // Mirror the descriptor label into the host label store.
    vk_label_set(&impl.labels, .Bind_Group, pack_handle(handle), descriptor.label)

    // Wrap the table handle in the public handle type.
    return new_handle(Bind_Group, device, handle)
}

/*
Returns the shared `_Bind_Group_Impl` fields for `bind_group`.

This is the backend hook behind the generic bind group lookup, so callers can
read the device, layout, usage state and reference count without knowing the
Vulkan implementation type.
*/
@(require_results)
vk_bind_group_get_internal_impl :: #force_inline proc "contextless" (
    bind_group: Bind_Group,
    loc := #caller_location,
) -> ^_Bind_Group_Impl {
    return &vk_bind_group_get_impl(bind_group, loc).base
}

/*
Resolves a public `Bind_Group` to its backend implementation.

The handle table lookup panics with `loc` for an unknown or released handle;
callers must hold a live reference to the bind group.
*/
@(require_results)
vk_bind_group_get_impl :: #force_inline proc "contextless" (
    bind_group: Bind_Group,
    loc := #caller_location,
) -> ^VK_Bind_Group_Impl {
    device_impl := vk_device_get_impl(bind_group.device, loc)
    return get_handle_impl(&device_impl.bind_groups, bind_group.handle, loc)
}

/*
Returns the bind group's debug label.

Labels are stored in the device label store keyed by the bind group handle, so
the returned string stays valid until the next `vk_bind_group_set_label` on
this group or until the group is released.
*/
vk_bind_group_get_label :: proc(bind_group: Bind_Group, loc := #caller_location) -> string {
    impl := vk_bind_group_get_impl(bind_group, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Look up the borrowed label stored for this bind group table handle.
    return vk_label_get(&device_impl.labels, .Bind_Group, pack_handle(impl.handle))
}

/*
Replaces the bind group's debug label.

The label store clones the new text, and the same name is mirrored onto the
Vulkan descriptor set for debug utils when the extension is available.
*/
vk_bind_group_set_label :: proc(bind_group: Bind_Group, label: string, loc := #caller_location) {
    impl := vk_bind_group_get_impl(bind_group, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update the host-side label store, then apply the Vulkan debug name.
    vk_label_set(&device_impl.labels, .Bind_Group, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(
        &device_impl.fp,
        .DESCRIPTOR_SET,
        impl.descriptor_set.raw,
        label,
        loc,
    )
}

/*
Increments the bind group's shared reference count.
*/
vk_bind_group_add_ref :: proc(bind_group: Bind_Group, loc := #caller_location) {
    impl := vk_bind_group_get_impl(bind_group, loc)
    // The shared refcount keeps the handle table entry alive.
    add_ref(impl, loc)
}

/*
Drops one reference to the bind group, deferring teardown at zero.

When the last reference goes away, a `VK_Deferred_Descriptor_Set` is queued so
the descriptor set returns to its pool after in-flight work retires. The
group's resource references and layout borrow are released, its owned lists
are freed, and the label and handle table entry are removed immediately.
*/
vk_bind_group_release :: proc(bind_group: Bind_Group, loc := #caller_location) {
    impl := vk_bind_group_get_impl(bind_group, loc)
    // Drop the shared reference; only the last release tears the group down.
    if release_ref(impl) {
        device_impl := vk_device_get_impl(impl.device, loc)

        // Hand the descriptor set back to the allocator's deferred queue so a
        // command buffer still using it can finish first.
        resource: VK_Deferred_Resource = VK_Deferred_Descriptor_Set {
            descriptor     = &device_impl.descriptor,
            descriptor_set = impl.descriptor_set,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)

        // Release every resource reference the group took at creation.
        for buffer_access in impl.buffers {
            vk_buffer_release(buffer_access.buffer, loc)
        }
        for texture_view_access in impl.texture_views {
            vk_texture_view_release(texture_view_access.texture_view, loc)
        }
        for sampler in impl.samplers {
            vk_sampler_release(sampler, loc)
        }
        for tlas in impl.acceleration_structures {
            vk_tlas_release(tlas, loc)
        }

        // Drop the borrow that kept the layout alive for this group.
        vk_bind_group_layout_drop_borrow(impl.layout, loc)

        // Free the arrays owned by the group with the device allocator.
        delete(impl.buffers, device_impl.allocator)
        delete(impl.texture_views, device_impl.allocator)
        delete(impl.samplers, device_impl.allocator)
        delete(impl.acceleration_structures, device_impl.allocator)
        delete(impl.buffer_init_actions, device_impl.allocator)
        delete(impl.texture_init_actions, device_impl.allocator)
        delete(impl.dynamic_bindings, device_impl.allocator)

        // Free the tracker usage maps built at creation.
        bind_group_states_free(&impl.used)

        // Remove the host label and retire the handle entry last.
        vk_label_remove(&device_impl.labels, .Bind_Group, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.bind_groups, impl.handle)
    }
}
