#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:slice"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan bind group layout creation, validation and lifetime.

`vk_create_bind_group_layout` normalizes the public descriptor (defaulting
view dimensions and resolving unbounded arrays), validates every entry against
the device limits and features, and builds the Vulkan descriptor set layout
once. The layout is registered with the descriptor allocator so bind groups
can find its pool bucket, and it stays alive while any bind group or pipeline
layout borrows it even after the public handle is released.
*/

/*
Generation-tagged handle identifying one entry in a device's bind group layout
table.
*/
VK_Bind_Group_Layout_Handle :: distinct hm.Handle64

/*
Mapping between a sorted position and the application's binding number.

The binding map is sorted by `key` so creation and recording paths can binary
search for a binding, while `binding` holds the Vulkan binding slot. For now
the two values match because the layout preserves the application's binding
numbers instead of remapping them to a dense range.
*/
VK_Binding_Info :: struct {
    // Application binding number used to sort the map.
    key:                u32,
    // Vulkan binding number written into the descriptor set layout.
    binding:            u32,
    // Number of descriptors the binding covers (at least one).
    binding_array_size: u32,
}

/*
Backend state for one live public `Bind_Group_Layout`.

The embedded `base` carries the device and the entries map keyed by
application binding number. The remaining fields hold the Vulkan descriptor
set layout, the descriptor counts used to select its pool bucket, the sorted
binding map, and the shared refcount plus the borrow count kept by bind groups
and pipeline layouts that name this layout.
*/
VK_Bind_Group_Layout_Impl :: struct {
    // Shared device and entries map.
    using base: _Bind_Group_Layout_Impl,

    // Vulkan descriptor set layout created once and queued for destruction on
    // release.
    raw:                     vk.DescriptorSetLayout,
    // Descriptor counts used to bucket descriptor pools and allocate sets.
    desc_count:              VK_Descriptor_Counts,
    // Binding map sorted by application binding number.
    binding_map:             []VK_Binding_Info,
    // Table handle for this entry, used for labels and map removal.
    handle:                  VK_Bind_Group_Layout_Handle,
    // Public reference count managed by add_ref/release.
    ref:                     Ref_Count_Type,
    // Live borrows held by bind groups and pipeline layouts.
    borrows:                 u32,
    // Whether any binding is an array, which enables update-after-bind flags
    // and pools.
    contains_binding_arrays: bool,
}

/*
Reports whether `visibility` includes the shader stage at `stage`.

The stage index walks the three WebGPU-visible stages used by the limit
counters: `0` is vertex, `1` is fragment and `2` is compute. Any other index
reports `false`.
*/
@(require_results)
vk_stage_visible :: proc "contextless" (visibility: Shader_Stages, stage: int) -> bool {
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
Creates a Vulkan descriptor set layout from `descriptor`.

The public layer hands over raw entries, so creation first normalizes a copy
of them: a view dimension left `.Undefined` defaults to 2D, and
`BINDING_ARRAY_UNBOUNDED` resolves to the device's binding-array element limit
capped at `BINDING_ARRAY_UNBOUNDED_CAP`. Validation then checks binding
numbers, visibility, feature gates and per-stage or per-layout budgets before
any Vulkan object exists. A valid descriptor becomes a descriptor set layout
that keeps the application's binding numbers, is registered with the
descriptor allocator for pool bucketing, and is published in the device table.

Inputs:

- `device`: Device that owns the new layout.
- `descriptor`: Public layout description to normalize and validate.
- `loc`: Caller location forwarded to lookups and validation errors.

Returns:

- A new `Bind_Group_Layout` handle, or `{}` when validation or creation fails.
*/
@(require_results)
vk_create_bind_group_layout :: proc(
    device: Device,
    descriptor: Bind_Group_Layout_Descriptor,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := vk_device_get_impl(device, loc)

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Format for the device-derived maximum of an unbounded binding array.
    // Kept finite because descriptor sets are currently allocated with a fixed
    // layout capacity rather than VK_DESCRIPTOR_BINDING_VARIABLE_DESCRIPTOR_COUNT_BIT.
    BINDING_ARRAY_UNBOUNDED_CAP :: 4096

    // Validation accumulates failures instead of returning early so every
    // problem in one descriptor is reported in a single pass.
    valid := true
    limits := _device_get_internal_impl(device, loc).limits
    entries := descriptor.entries

    // Normalize the entries into a temp-allocator copy; a layout that already
    // uses explicit values is validated straight from the caller's slice.
    for entry, index in descriptor.entries {
        normalized := entry

        // A texture binding without an explicit dimension binds 2D views.
        #partial switch &t in normalized.type {
        case Texture_Binding_Layout:
            if t.view_dimension == .Undefined {
                t.view_dimension = .D2
                normalized.type = t
            }
        case Storage_Texture_Binding_Layout:
            if t.view_dimension == .Undefined {
                t.view_dimension = .D2
                normalized.type = t
            }
        }

        // An unbounded array asks for the device's element limit, capped at a
        // fixed capacity that descriptor pools can hold.
        if normalized.count == BINDING_ARRAY_UNBOUNDED {
            valid &= gpu_validate(
                device,
                device_has_feature(device, .Partially_Bound_Binding_Array),
                "unbounded binding arrays require Partially_Bound_Binding_Array",
                loc,
            )
            max_count := limits.max_binding_array_elements_per_shader_stage
            if _, is_sampler := normalized.type.(Sampler_Binding_Layout); is_sampler {
                max_count = limits.max_binding_array_sampler_elements_per_shader_stage
            }
            max_count = min(max_count, BINDING_ARRAY_UNBOUNDED_CAP)
            if !gpu_validate(
                device,
                max_count > 0 && max_count != BINDING_ARRAY_UNBOUNDED,
                "device does not expose a usable binding-array element limit",
                loc,
            ) {
                max_count = 1
            }
            normalized.count = max_count
        }

        // Copy the caller slice lazily on the first entry that needs a change.
        if normalized.type != entry.type || normalized.count != entry.count {
            if raw_data(entries) == raw_data(descriptor.entries) {
                copied_entries := make([]Bind_Group_Layout_Entry, len(descriptor.entries), ta)
                copy(copied_entries, descriptor.entries)
                entries = copied_entries
            }
            entries[index] = normalized
        }
    }

    // The descriptor set layout binding array is sized by the entry count.
    valid &= gpu_validate(
        device,
        u64(len(entries)) <= u64(limits.max_bindings_per_bind_group),
        "bind group layout has more entries than max_bindings_per_bind_group",
        loc,
    )

    // A layout that contains any array binding gets update-after-bind flags
    // and pools, and cannot mix arrays with dynamic offsets or uniform buffers.
    has_binding_array: bool
    for entry in entries {
        if entry.count != 0 {
            has_binding_array = true
            break
        }
    }

    seen := make([dynamic]u32, 0, len(entries), ta)

    // Counters are 64-bit so two large array counts cannot wrap past the
    // per-stage limit checks below.
    uniform_counts: [3]u64
    storage_counts: [3]u64
    sampled_counts: [3]u64
    sampler_counts: [3]u64
    storage_texture_counts: [3]u64
    array_elements: [3]u64
    array_sampler_elements: [3]u64
    dynamic_uniform: u64
    dynamic_storage: u64

    // Validate each entry and roll its resources into the stage budgets.
    for entry in entries {
        array_count := u64(entry.count == 0 ? 1 : entry.count)

        // Duplicate binding numbers make the entry/layout mapping ambiguous.
        for previous in seen {
            if previous == entry.binding {
                gpu_report_validation_error(
                    device,
                    "bind group layout declares a binding twice",
                    loc,
                )
                valid = false
            }
        }
        append(&seen, entry.binding)

        // Binding numbers must fit the device limit, and every entry must be
        // visible from at least one shader stage.
        valid &= gpu_validate(
            device,
            entry.binding < limits.max_bindings_per_bind_group,
            "binding index exceeds max_bindings_per_bind_group",
            loc,
        )
        valid &= gpu_validate(
            device,
            entry.visibility != {},
            "bind group layout entry is not visible from any stage",
            loc,
        )

        // Task and mesh stages need mesh shader support, and ray tracing
        // stages need the ray tracing pipeline feature.
        if .Task in entry.visibility || .Mesh in entry.visibility {
            valid &= gpu_validate(
                device,
                device_has_feature(device, .Mesh_Shader),
                "task and mesh shader visibility requires the [Mesh_Shader] feature",
                loc,
            )
        }
        if .Ray_Generation in entry.visibility ||
           .Ray_Miss in entry.visibility ||
           .Ray_Any_Hit in entry.visibility ||
           .Ray_Closest_Hit in entry.visibility {
            valid &= gpu_validate(
                device,
                device_has_feature(device, .Ray_Tracing_Pipelines),
                "ray tracing shader visibility requires the [Ray_Tracing_Pipelines] feature",
                loc,
            )
        }

        // Each binding class has its own feature gates and budget counters.
        #partial switch t in entry.type {
        case Storage_Texture_Binding_Layout:
            // Access defaults match the public layout contract: write-only on
            // an `RGBA8_Unorm` target.
            format := t.format
            if format == .Undefined {
                format = .RGBA8_Unorm
            }
            access := t.access
            if access == .Undefined {
                access = .Write_Only
            }

            // The format/access pair must be supported by the device, and the
            // view dimension cannot be a cube map.
            features, ok := device_describe_format_features(device, format, loc)
            supported := ok && .Storage_Binding in features.allowed_usages
            #partial switch access {
            case .Read_Only:
                supported = supported && .Storage_Read_Only in features.flags
            case .Write_Only:
                supported = supported && .Storage_Write_Only in features.flags
            case .Read_Write:
                supported = supported && .Storage_Read_Write in features.flags
            case .Atomic:
                supported =
                    supported &&
                    .Storage_Atomic in features.flags &&
                    device_has_feature(device, .Texture_Atomic)
            case:
                supported = false
            }
            valid &= gpu_validate(
                device,
                supported,
                "storage texture format/access is not supported by this device",
                loc,
            )
            valid &= gpu_validate(
                device,
                t.view_dimension != .Cube && t.view_dimension != .Cube_Array,
                "a cube view cannot be a storage texture",
                loc,
            )

            // Writable storage visible from the vertex stage needs the
            // vertex-writable storage feature.
            if .Vertex in entry.visibility && access != .Read_Only {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Vertex_Writable_Storage),
                    "a writable storage texture visible from the vertex stage requires Vertex_Writable_Storage",
                    loc,
                )
            }

            // Storage texture arrays need both array features.
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "storage texture arrays require the Texture_Binding_Array feature",
                    loc,
                )
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Storage_Resource_Binding_Array),
                    "storage texture arrays require the Storage_Resource_Binding_Array feature",
                    loc,
                )
            }

            // Count the binding against every stage that can see it.
            for stage in 0 ..< 3 {
                if vk_stage_visible(entry.visibility, stage) {
                    storage_texture_counts[stage] += array_count
                    if entry.count != 0 {
                        array_elements[stage] += array_count
                    }
                }
            }

        case Texture_Binding_Layout:
            // Multisampled bindings are 2D and cannot be filterable floats.
            if t.multisampled {
                valid &= gpu_validate(
                    device,
                    t.view_dimension == .D2,
                    "a multisampled texture binding must be 2D",
                    loc,
                )
                valid &= gpu_validate(
                    device,
                    t.sample_type != .Float,
                    "a multisampled texture binding cannot be filtered float",
                    loc,
                )
            }
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "texture binding arrays require the Texture_Binding_Array feature",
                    loc,
                )
            }

            // Count the sampled texture against every visible stage.
            for stage in 0 ..< 3 {
                if vk_stage_visible(entry.visibility, stage) {
                    sampled_counts[stage] += array_count
                    if entry.count != 0 {
                        array_elements[stage] += array_count
                    }
                }
            }

        case Sampler_Binding_Layout:
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Texture_Binding_Array),
                    "sampler binding arrays require the Texture_Binding_Array feature",
                    loc,
                )
            }

            // Samplers have their own array element budget.
            for stage in 0 ..< 3 {
                if vk_stage_visible(entry.visibility, stage) {
                    sampler_counts[stage] += array_count
                    if entry.count != 0 {
                        array_sampler_elements[stage] += array_count
                    }
                }
            }

        case Buffer_Binding_Layout:
            // Buffers must name a concrete type, never the unset sentinel.
            valid &= gpu_validate(
                device,
                t.type != .Undefined && t.type != .Binding_Not_Used,
                "buffer binding layout must name a buffer type",
                loc,
            )

            // Writable storage visible from the vertex stage needs the
            // vertex-writable storage feature.
            if .Vertex in entry.visibility && t.type == .Storage {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Vertex_Writable_Storage),
                    "a writable storage buffer visible from the vertex stage requires Vertex_Writable_Storage",
                    loc,
                )
            }

            // Buffer arrays need the buffer array feature, and storage arrays
            // also need the storage-resource array feature.
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Buffer_Binding_Array),
                    "buffer binding arrays require the Buffer_Binding_Array feature",
                    loc,
                )
                if t.type == .Storage || t.type == .Read_Only_Storage {
                    valid &= gpu_validate(
                        device,
                        device_has_feature(device, .Storage_Resource_Binding_Array),
                        "storage buffer arrays require the Storage_Resource_Binding_Array feature",
                        loc,
                    )
                }
            }

            // Update-after-bind cannot cover dynamic offsets, and non-array
            // uniform buffers cannot share a layout with an array binding.
            // Uniform buffer arrays are allowed.
            if has_binding_array {
                valid &= gpu_validate(
                    device,
                    !t.has_dynamic_offset,
                    "a layout with a binding array cannot use dynamic offsets",
                    loc,
                )
                if entry.count == 0 {
                    valid &= gpu_validate(
                        device,
                        t.type != .Uniform,
                        "a layout with a binding array cannot use uniform buffers",
                        loc,
                    )
                }
            }

            // Dynamic offsets count toward the pipeline-layout-wide budgets.
            if t.has_dynamic_offset {
                if t.type == .Uniform {
                    dynamic_uniform += array_count
                } else {
                    dynamic_storage += array_count
                }
            }

            // Count the buffer against every stage that can see it.
            for stage in 0 ..< 3 {
                if vk_stage_visible(entry.visibility, stage) {
                    if t.type == .Uniform {
                        uniform_counts[stage] += array_count
                    } else {
                        storage_counts[stage] += array_count
                    }
                    if entry.count != 0 {
                        array_elements[stage] += array_count
                    }
                }
            }

        case External_Texture_Binding_Layout:
            // External textures are unsupported by this backend; reject the
            // layout with a dedicated message instead of a generic one.
            valid &= gpu_validate(
                device,
                entry.count == 0,
                "external texture bindings cannot be arrays",
                loc,
            )
            gpu_report_validation_error(
                device,
                "external texture bindings are not supported by the Vulkan backend",
                loc,
            )
            valid = false

        case Acceleration_Structure_Binding_Layout:
            // Acceleration structures need ray query or ray tracing pipelines
            // enabled, and arrays need their own feature.
            valid &= gpu_validate(
                device,
                device_supports_acceleration_structures(device),
                "acceleration structure bindings require [Ray_Query] or [Ray_Tracing_Pipelines]",
                loc,
            )
            if entry.count != 0 {
                valid &= gpu_validate(
                    device,
                    device_has_feature(device, .Acceleration_Structure_Binding_Array),
                    "acceleration structure binding arrays require Acceleration_Structure_Binding_Array",
                    loc,
                )

                // Only array bindings count toward the binding-array budget.
                for stage in 0 ..< 3 {
                    if vk_stage_visible(entry.visibility, stage) {
                        array_elements[stage] += array_count
                    }
                }
            }

        case:
            gpu_report_validation_error(device, "bind group layout entry has no binding type", loc)
            valid = false
        }
    }

    // Array element budgets are checked per stage for general and sampler
    // arrays.
    for stage in 0 ..< 3 {
        valid &= gpu_validate(
            device,
            array_elements[stage] <= u64(limits.max_binding_array_elements_per_shader_stage),
            "too many binding array elements for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            array_sampler_elements[stage] <=
            u64(limits.max_binding_array_sampler_elements_per_shader_stage),
            "too many sampler binding array elements for a shader stage",
            loc,
        )
    }

    // Per-stage resource budgets for each binding class.
    for stage in 0 ..< 3 {
        valid &= gpu_validate(
            device,
            uniform_counts[stage] <= u64(limits.max_uniform_buffers_per_shader_stage),
            "too many uniform buffers for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            storage_counts[stage] <= u64(limits.max_storage_buffers_per_shader_stage),
            "too many storage buffers for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampled_counts[stage] <= u64(limits.max_sampled_textures_per_shader_stage),
            "too many sampled textures for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampler_counts[stage] <= u64(limits.max_samplers_per_shader_stage),
            "too many samplers for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            storage_texture_counts[stage] <= u64(limits.max_storage_textures_per_shader_stage),
            "too many storage textures for a shader stage",
            loc,
        )
    }

    // Dynamic offsets have pipeline-layout-wide budgets per buffer class.
    valid &= gpu_validate(
        device,
        dynamic_uniform <= u64(limits.max_dynamic_uniform_buffers_per_pipeline_layout),
        "too many dynamic uniform buffers",
        loc,
    )
    valid &= gpu_validate(
        device,
        dynamic_storage <= u64(limits.max_dynamic_storage_buffers_per_pipeline_layout),
        "too many dynamic storage buffers",
        loc,
    )
    if !valid {
        return {}
    }

    // Temp-allocator scratch for the Vulkan binding list and its flag list;
    // only the copied binding map becomes part of the published layout.
    vk_bindings := make([dynamic]vk.DescriptorSetLayoutBinding, ta)
    vk_binding_flags := make([dynamic]vk.DescriptorBindingFlags, ta)

    // The binding map is owned by the layout and freed with the device
    // allocator when the layout is destroyed.
    binding_map := make([dynamic]VK_Binding_Info, impl.allocator)

    contains_binding_arrays := false
    desc_count: VK_Descriptor_Counts

    for &entry in entries {
        if entry.count != 0 {
            contains_binding_arrays = true
        }

        flags: vk.DescriptorBindingFlags
        if entry.count != 0 {
            // Vulkan has no separate sampler update-after-bind feature:
            // standalone SAMPLER bindings are covered by
            // descriptorBindingSampledImageUpdateAfterBind (VUID 03006).
            // The adapter requires that feature and the device enables it.
            flags += {.UPDATE_AFTER_BIND}
            if device_has_feature(device, .Partially_Bound_Binding_Array) {
                flags += {.PARTIALLY_BOUND}
            }
        }

        count := max(1, entry.count)

        // Preserve the application's binding numbers: SPIR-V decorations use
        // the WGSL `@binding` values directly, so remapping to a dense range
        // would only work for contiguous bindings and breaks sparse layouts.
        append(&vk_bindings, vk.DescriptorSetLayoutBinding {
            binding            = entry.binding,
            descriptorType     = vk_conv_to_descriptor_type(entry),
            descriptorCount    = count,
            stageFlags         = vk_conv_to_shader_stage_flags(entry.visibility),
            pImmutableSamplers = nil,
        })
        append(&vk_binding_flags, flags)
        append(&binding_map, VK_Binding_Info {
            key                = entry.binding,
            binding            = entry.binding,
            binding_array_size = count,
        })

        // Accumulate the descriptor counts so the allocator picks the right
        // pool bucket for bind groups built from this layout.
        switch t in entry.type {
        case Buffer_Binding_Layout:
            #partial switch t.type {
            case .Uniform:
                if t.has_dynamic_offset {
                    desc_count.uniform_buffer_dynamic += count
                } else {
                    desc_count.uniform_buffer += count
                }
            case .Storage, .Read_Only_Storage:
                if t.has_dynamic_offset {
                    desc_count.storage_buffer_dynamic += count
                } else {
                    desc_count.storage_buffer += count
                }
            case .Undefined:
                panic("Invalid buffer binding layout", loc)
            }
        case Sampler_Binding_Layout:
            desc_count.sampler += count
        case Texture_Binding_Layout:
            desc_count.sampled_image += count
        case Storage_Texture_Binding_Layout:
            desc_count.storage_image += count
        case Acceleration_Structure_Binding_Layout:
            desc_count.acceleration_structure += count
        case External_Texture_Binding_Layout:
            // External textures were rejected during validation.
            return {}
        case:
            panic("Invalid bind group layout entry", loc)
        }
    }

    // Update-after-bind descriptor sets must come from a pool created with the
    // matching pool flag.
    layout_flags: vk.DescriptorSetLayoutCreateFlags
    if contains_binding_arrays {
        layout_flags = {.UPDATE_AFTER_BIND_POOL}
    }

    // The binding flags create info chains the per-binding flags used by the
    // update-after-bind and partially-bound paths.
    binding_flag_info := vk.DescriptorSetLayoutBindingFlagsCreateInfo {
        sType         = .DESCRIPTOR_SET_LAYOUT_BINDING_FLAGS_CREATE_INFO,
        bindingCount  = u32(len(vk_binding_flags)),
        pBindingFlags = raw_data(vk_binding_flags),
    }

    vk_info := vk.DescriptorSetLayoutCreateInfo {
        sType        = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        pNext        = &binding_flag_info,
        flags        = layout_flags,
        bindingCount = u32(len(vk_bindings)),
        pBindings    = raw_data(vk_bindings),
    }

    // Create the Vulkan layout; on failure report through the device error
    // callback and free the binding map allocated above.
    vk_layout: vk.DescriptorSetLayout
    if res := impl.fp.CreateDescriptorSetLayout(impl.vk_device, &vk_info, nil, &vk_layout);
       res != .SUCCESS {
        delete(binding_map)
        vk_try(device, res, "vkCreateDescriptorSetLayout", loc)
        return {}
    }

    // Publish the layout in the device table with its own entries map and the
    // binding map that was built above.
    bgl_impl, bgl_handle := add_impl(&impl.bind_group_layouts, VK_Bind_Group_Layout_Impl {
        base                    = _Bind_Group_Layout_Impl {
            device  = device,
            entries = make(map[u32]Bind_Group_Layout_Entry, impl.allocator),
        },
        raw                     = vk_layout,
        desc_count              = desc_count,
        contains_binding_arrays = contains_binding_arrays,
        binding_map             = binding_map[:],
    })

    // Keyed by the binding number the application wrote, so the public layer can
    // resolve a `Bind_Group_Entry.binding` without knowing about the backend.
    for &entry in entries {
        bgl_impl.entries[entry.binding] = entry
    }
    slice.sort_by(bgl_impl.binding_map[:], proc(a, b: VK_Binding_Info) -> bool {
        return a.key < b.key
    })

    // Register with the descriptor allocator so allocation can find the bucket
    // for this layout's descriptor counts and binding-array flag.
    vk_descriptor_allocator_register_layout(&impl.descriptor, VK_Descriptor_Layout_Info {
        raw                     = bgl_impl.raw,
        desc_count              = bgl_impl.desc_count,
        contains_binding_arrays = bgl_impl.contains_binding_arrays,
    })

    // Store the public label and wrap the table handle for the caller.
    vk_label_set(&impl.labels, .Bind_Group_Layout, pack_handle(bgl_handle), descriptor.label)
    return new_handle(Bind_Group_Layout, device, bgl_handle)
}

/*
Returns the shared `_Bind_Group_Layout_Impl` portion of a bind group layout.

This is the hook wired into the generic instance dispatch, giving core code
access to the device and entries map without exposing Vulkan-specific fields.
Returns `nil` for empty, stale, or publicly released handles so generic
validation can reject them without panicking.
*/
@(require_results)
vk_bind_group_layout_get_internal_impl :: proc "contextless" (
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^_Bind_Group_Layout_Impl {
    if bind_group_layout == {} || bind_group_layout.device == nil {
        return nil
    }
    device_impl := vk_device_get_impl(bind_group_layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.bind_group_layouts,
        unpack_handle(VK_Bind_Group_Layout_Handle, bind_group_layout.handle),
    )
    if impl == nil || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Resolves a public `Bind_Group_Layout` to its backend implementation.

The handle table lookup panics with `loc` for an unknown or released handle;
callers must hold a live reference to the layout or one of its borrows.
*/
@(require_results)
vk_bind_group_layout_get_impl :: #force_inline proc "contextless" (
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^VK_Bind_Group_Layout_Impl {
    device_impl := vk_device_get_impl(bind_group_layout.device, loc)
    return get_handle_impl(&device_impl.bind_group_layouts, bind_group_layout.handle, loc)
}

/*
Returns the layout's debug label.

Labels are stored in the device label store keyed by the layout handle, so the
returned string stays valid until the next `vk_bind_group_layout_set_label` on
this layout or until the layout is released. A layout kept alive only by
borrows has no label once its public handle is released.
*/
vk_bind_group_layout_get_label :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> string {
    impl := vk_bind_group_layout_get_impl(bind_group_layout, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    // Look up the borrowed label stored for this layout table handle.
    return vk_label_get(&device_impl.labels, .Bind_Group_Layout, pack_handle(impl.handle))
}

/*
Replaces the layout's debug label.

The label store clones the new text, and the same name is mirrored onto the
Vulkan descriptor set layout for debug utils when the extension is available.
*/
vk_bind_group_layout_set_label :: proc(
    bind_group_layout: Bind_Group_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := vk_bind_group_layout_get_impl(bind_group_layout, loc)
    device_impl := vk_device_get_impl(impl.device, loc)

    // Update the host-side label store, then apply the Vulkan debug name.
    vk_label_set(&device_impl.labels, .Bind_Group_Layout, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .DESCRIPTOR_SET_LAYOUT, impl.raw, label, loc)
}

/*
Increments the layout's shared reference count.
*/
vk_bind_group_layout_add_ref :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    impl := vk_bind_group_layout_get_impl(bind_group_layout, loc)

    // The shared refcount keeps the handle table entry alive.
    add_ref(impl, loc)
}

/*
Adds one live borrow to the layout.

A bind group or pipeline layout names this layout without owning a public
handle. A borrow keeps the Vulkan object alive but not a public handle, so a
released layout stays alive while any borrow remains.
*/
vk_bind_group_layout_borrow :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    if bind_group_layout == {} {
        return
    }
    impl := vk_bind_group_layout_get_impl(bind_group_layout, loc)

    // Borrows are counted separately from the public reference count.
    impl.borrows += 1
}

/*
Destroys the layout when no public reference or borrow remains.

The descriptor set layout is handed to the deferred queue along with its pool
bucket registration so in-flight command buffers finish first. The entries
map, binding map, label and handle table entry are removed immediately.
*/
vk_bind_group_layout_destroy_if_unused :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    impl := vk_bind_group_layout_get_impl(bind_group_layout, loc)

    // A public handle or any live borrow keeps the layout alive.
    if intr.atomic_load_explicit(&impl.ref, .Relaxed) > 0 || impl.borrows > 0 {
        return
    }
    device_impl := vk_device_get_impl(impl.device, loc)

    // Queue the descriptor set layout for deferred destruction and pool
    // unregistration once the submitter retires pending work.
    resource: VK_Deferred_Resource = VK_Deferred_Bind_Group_Layout {
        allocator = &device_impl.descriptor,
        layout    = VK_Descriptor_Layout_Info {
            raw                     = impl.raw,
            desc_count              = impl.desc_count,
            contains_binding_arrays = impl.contains_binding_arrays,
        },
    }
    vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)

    // Free the owned tables and retire the label and table entry.
    delete(impl.entries)
    delete(impl.binding_map, device_impl.allocator)
    vk_label_remove(&device_impl.labels, .Bind_Group_Layout, pack_handle(impl.handle))
    remove_handle_impl(&device_impl.bind_group_layouts, impl.handle)
}

/*
Drops one borrow and destroys the layout if nothing else keeps it alive.

A zero handle is ignored, and an unmatched drop does not underflow the borrow
count; both cases are treated as no-ops.
*/
vk_bind_group_layout_drop_borrow :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    if bind_group_layout == {} {
        return
    }
    impl := vk_bind_group_layout_get_impl(bind_group_layout, loc)

    // Only a live borrow is decremented, then teardown runs if unused.
    if impl.borrows > 0 {
        impl.borrows -= 1
    }
    vk_bind_group_layout_destroy_if_unused(bind_group_layout, loc)
}

/*
Drops one public reference and destroys the layout at zero.

The label is removed once the public reference reaches zero. The Vulkan
object itself stays alive while any bind group or pipeline layout still holds
a borrow, and the deferred path finishes the teardown when the last borrow is
dropped.
*/
vk_bind_group_layout_release :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    impl := vk_bind_group_layout_get_impl(bind_group_layout, loc)

    // Drop the shared reference; only the last release retires the label.
    if release_ref(impl) {
        device_impl := vk_device_get_impl(impl.device, loc)
        vk_label_remove(&device_impl.labels, .Bind_Group_Layout, pack_handle(impl.handle))
        vk_bind_group_layout_destroy_if_unused(bind_group_layout, loc)
    }
}
