#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"
import gl "lib/gl"

Gles_Binding_Kind :: enum u8 {
    Uniform_Buffer,
    Texture,
    Sampler,
}

Gles_Layout_Entry_Info :: struct {
    binding:            u32,
    kind:               Gles_Binding_Kind,
    slot:               u32,
    visibility:         Shader_Stages,
    has_dynamic_offset: bool,
}

Gles_Group_Info :: struct {
    entries: []Gles_Layout_Entry_Info,
}

Gles_Bind_Group_Layout_Impl :: struct {
    using base: _Bind_Group_Layout_Impl,
    handle:     Gles_Bind_Group_Layout_Handle,
    label:      string,
    ref:        Ref_Count_Type,
}

Gles_Pipeline_Layout_Impl :: struct {
    using base:              _Pipeline_Layout_Impl,
    handle:                  Gles_Pipeline_Layout_Handle,
    label:                   string,
    group_infos:             []Gles_Group_Info,
    bind_group_layouts:      [MAX_BIND_GROUPS]Bind_Group_Layout,
    bind_group_layout_count: u32,
    immediate_size:          u32,
    uniform_slots:           u32,
    texture_slots:           u32,
    sampler_slots:           u32,
}

Gles_Raw_Buffer_Binding :: struct {
    buffer:      Buffer,
    buffer_impl: ^Gles_Buffer_Impl,
    gl_buffer:   gl.Buffer,
    offset:      u64,
    size:        u64,
    is_dynamic:  bool,
    alignment:   u64,
}

Gles_Raw_Texture_Binding :: struct {
    view:         Texture_View,
    view_impl:    ^Gles_Texture_View_Impl,
    texture:      Texture,
    texture_impl: ^Gles_Texture_Impl,
}

Gles_Raw_Sampler_Binding :: struct {
    sampler:      Sampler,
    sampler_impl: ^Gles_Sampler_Impl,
    gl_sampler:   gl.Sampler,
}

Gles_Raw_Binding :: union {
    Gles_Raw_Buffer_Binding,
    Gles_Raw_Texture_Binding,
    Gles_Raw_Sampler_Binding,
}

Gles_Bind_Group_Entry :: struct {
    binding: u32,
    kind:    Gles_Binding_Kind,
    raw:     Gles_Raw_Binding,
}

Gles_Bind_Group_Impl :: struct {
    using base:            _Bind_Group_Impl,
    handle:                Gles_Bind_Group_Handle,
    label:                 string,
    entries:               []Gles_Bind_Group_Entry,
    layout_impl:           ^Gles_Bind_Group_Layout_Impl,
    dynamic_binding_count: u32,
}

@(require_results)
gles_bind_group_layout_get_impl :: #force_inline proc "contextless" (
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^Gles_Bind_Group_Layout_Impl {
    device_impl := gles_device_get_impl(layout.device, loc)
    return get_handle_impl(&device_impl.bind_group_layouts, layout.handle, loc)
}

@(require_results)
gles_bind_group_layout_get_internal_impl :: #force_inline proc "contextless" (
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^_Bind_Group_Layout_Impl {
    return &gles_bind_group_layout_get_impl(layout, loc).base
}

@(private = "file")
gles_stage_visible :: proc "contextless" (visibility: Shader_Stages, stage: int) -> bool {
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

@(require_results)
gles_create_bind_group_layout :: proc(
    device: Device,
    descriptor: Bind_Group_Layout_Descriptor,
    loc := #caller_location,
) -> Bind_Group_Layout {
    device_impl := gles_device_get_impl(device, loc)
    limits := device_impl.limits

    valid := true
    valid &= gpu_validate(
        device,
        u64(len(descriptor.entries)) <= u64(limits.max_bindings_per_bind_group),
        "bind group layout has more entries than max_bindings_per_bind_group",
        loc,
    )

    normalized := make([]Bind_Group_Layout_Entry, len(descriptor.entries), device_impl.allocator)
    defer delete(normalized, device_impl.allocator)
    seen := make([dynamic]u32, 0, len(descriptor.entries), context.temp_allocator)
    uniform_counts: [3]u32
    sampled_counts: [3]u32
    sampler_counts: [3]u32
    dynamic_uniform: u32

    for entry, index in descriptor.entries {
        normalized[index] = entry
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
        if entry.count != 0 {
            gpu_report_validation_error(
                device,
                "binding arrays are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
        }

        #partial switch &t in normalized[index].type {
        case Buffer_Binding_Layout:
            if t.type == .Undefined || t.type == .Binding_Not_Used {
                gpu_report_validation_error(
                    device,
                    "buffer binding layout must name a buffer type",
                    loc,
                )
                valid = false
            } else if t.type == .Storage || t.type == .Read_Only_Storage {
                gpu_report_validation_error(
                    device,
                    "storage buffers are not supported by the WebGL2 backend",
                    loc,
                )
                valid = false
            } else {
                if t.has_dynamic_offset {
                    dynamic_uniform += 1
                }
                for stage in 0 ..< 3 {
                    if gles_stage_visible(entry.visibility, stage) {
                        uniform_counts[stage] += 1
                    }
                }
            }
        case Texture_Binding_Layout:
            if t.view_dimension == .Undefined {
                t.view_dimension = .D2
                normalized[index].type = t
            }
            if t.view_dimension == .D1 || t.view_dimension == .Cube_Array {
                gpu_report_validation_error(
                    device,
                    "texture binding dimension is not supported by the WebGL2 backend",
                    loc,
                )
                valid = false
            }
            if t.multisampled {
                gpu_report_validation_error(
                    device,
                    "multisampled texture bindings are not supported by the WebGL2 backend",
                    loc,
                )
                valid = false
            }
            for stage in 0 ..< 3 {
                if gles_stage_visible(entry.visibility, stage) {
                    sampled_counts[stage] += 1
                }
            }
        case Sampler_Binding_Layout:
            for stage in 0 ..< 3 {
                if gles_stage_visible(entry.visibility, stage) {
                    sampler_counts[stage] += 1
                }
            }
        case Storage_Texture_Binding_Layout:
            gpu_report_validation_error(
                device,
                "storage textures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
        case External_Texture_Binding_Layout:
            gpu_report_validation_error(
                device,
                "external textures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
        case Acceleration_Structure_Binding_Layout:
            gpu_report_validation_error(
                device,
                "acceleration structures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
        case:
            gpu_report_validation_error(device, "bind group layout entry has no binding type", loc)
            valid = false
        }
    }

    for stage in 0 ..< 3 {
        valid &= gpu_validate(
            device,
            uniform_counts[stage] <= limits.max_uniform_buffers_per_shader_stage,
            "too many uniform buffers for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampled_counts[stage] <= limits.max_sampled_textures_per_shader_stage,
            "too many sampled textures for a shader stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            sampler_counts[stage] <= limits.max_samplers_per_shader_stage,
            "too many samplers for a shader stage",
            loc,
        )
    }
    valid &= gpu_validate(
        device,
        dynamic_uniform <= limits.max_dynamic_uniform_buffers_per_pipeline_layout,
        "too many dynamic uniform buffers",
        loc,
    )
    if !valid {
        return {}
    }

    impl, handle := add_impl(&device_impl.bind_group_layouts, Gles_Bind_Group_Layout_Impl {
            base = _Bind_Group_Layout_Impl{device = device},
            handle = {},
        })
    if impl == nil {
        return {}
    }
    impl.handle = handle
    impl.entries = make(map[u32]Bind_Group_Layout_Entry, len(normalized), device_impl.allocator)
    for entry in normalized {
        impl.entries[entry.binding] = entry
    }
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Bind_Group_Layout, device, handle)
}

gles_bind_group_layout_get_label :: proc(
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> string {
    return gles_bind_group_layout_get_impl(layout, loc).label
}

gles_bind_group_layout_set_label :: proc(
    layout: Bind_Group_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := gles_bind_group_layout_get_impl(layout, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_bind_group_layout_add_ref :: proc(layout: Bind_Group_Layout, loc := #caller_location) {
    impl := gles_bind_group_layout_get_impl(layout, loc)
    add_ref(impl, loc)
}

gles_bind_group_layout_release :: proc(layout: Bind_Group_Layout, loc := #caller_location) {
    if layout == {} {
        return
    }
    device_impl := gles_device_get_impl(layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.bind_group_layouts,
        unpack_handle(Gles_Bind_Group_Layout_Handle, layout.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        delete(impl.entries)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.bind_group_layouts, impl.handle)
    }
}

// -----------------------------------------------------------------------------
// Pipeline layout
// -----------------------------------------------------------------------------

@(require_results)
gles_pipeline_layout_get_impl :: #force_inline proc "contextless" (
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^Gles_Pipeline_Layout_Impl {
    device_impl := gles_device_get_impl(layout.device, loc)
    return get_handle_impl(&device_impl.pipeline_layouts, layout.handle, loc)
}

@(require_results)
gles_pipeline_layout_get_internal_impl :: #force_inline proc "contextless" (
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^_Pipeline_Layout_Impl {
    return &gles_pipeline_layout_get_impl(layout, loc).base
}

@(private = "file")
gles_create_pipeline_layout_impl :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    device_impl := gles_device_get_impl(device, loc)
    limits := device_impl.limits

    valid := true
    valid &= gpu_validate(
        device,
        u32(len(descriptor.bind_group_layouts)) <= limits.max_bind_groups,
        "pipeline layout exceeds max_bind_groups",
        loc,
    )
    if descriptor.immediate_size != 0 {
        gpu_report_validation_error(
            device,
            "push constants (immediates) are not supported by the WebGL2 backend",
            loc,
        )
        valid = false
    }
    if len(descriptor.bind_group_layouts) > MAX_BIND_GROUPS {
        valid = false
    }
    if !valid {
        return {}
    }

    group_infos := make(
        []Gles_Group_Info,
        len(descriptor.bind_group_layouts),
        device_impl.allocator,
    )
    cleanup_infos :: proc(group_infos: []Gles_Group_Info, allocator: runtime.Allocator) {
        for info in group_infos {
            if info.entries != nil {
                delete(info.entries, allocator)
            }
        }
        delete(group_infos, allocator)
    }
    ok := true

    uniform_slot: u32
    texture_slot: u32
    sampler_slot: u32
    uniform_counts: [3]u32
    sampled_counts: [3]u32
    sampler_counts: [3]u32
    dynamic_uniform: u32

    for bgl, group in descriptor.bind_group_layouts {
        // A null layout slot is legal and simply has no resource entries.
        if bgl == {} {
            continue
        }
        bgl_impl, bgl_ok := gles_lookup_bind_group_layout(device, bgl, loc)
        if !bgl_ok {
            ok = false
            break
        }
        entries := make(
            [dynamic]Gles_Layout_Entry_Info,
            0,
            len(bgl_impl.entries),
            device_impl.allocator,
        )
        for binding, entry in bgl_impl.entries {
            info := Gles_Layout_Entry_Info {
                binding    = binding,
                visibility = entry.visibility,
            }
            switch t in entry.type {
            case Buffer_Binding_Layout:
                if t.type != .Uniform {
                    gpu_report_validation_error(
                        device,
                        "storage buffers are not supported by the WebGL2 backend",
                        loc,
                    )
                    ok = false
                    break
                }
                info.kind = .Uniform_Buffer
                info.slot = uniform_slot
                uniform_slot += 1
                info.has_dynamic_offset = t.has_dynamic_offset
                if t.has_dynamic_offset {
                    dynamic_uniform += 1
                }
                for stage in 0 ..< 3 {
                    if gles_stage_visible(entry.visibility, stage) {
                        uniform_counts[stage] += 1
                    }
                }
            case Texture_Binding_Layout:
                info.kind = .Texture
                info.slot = texture_slot
                texture_slot += 1
                for stage in 0 ..< 3 {
                    if gles_stage_visible(entry.visibility, stage) {
                        sampled_counts[stage] += 1
                    }
                }
            case Sampler_Binding_Layout:
                info.kind = .Sampler
                info.slot = sampler_slot
                sampler_slot += 1
                for stage in 0 ..< 3 {
                    if gles_stage_visible(entry.visibility, stage) {
                        sampler_counts[stage] += 1
                    }
                }
            case Storage_Texture_Binding_Layout,
                 External_Texture_Binding_Layout,
                 Acceleration_Structure_Binding_Layout:
                gpu_report_validation_error(
                    device,
                    "binding type is not supported by the WebGL2 backend",
                    loc,
                )
                ok = false
            }
            if !ok {
                break
            }
            append(&entries, info)
        }
        if !ok {
            delete(entries)
            break
        }
        // Sort entries by binding index so dynamic offsets and replay are
        // deterministic.
        for i in 1 ..< len(entries) {
            value := entries[i]
            j := i
            for j > 0 && entries[j - 1].binding > value.binding {
                entries[j] = entries[j - 1]
                j -= 1
            }
            entries[j] = value
        }
        group_infos[group] = Gles_Group_Info {
            entries = entries[:],
        }
    }

    if ok {
        ok = gpu_validate(
            device,
            uniform_slot <= GLES_MAX_UBO_SLOTS,
            "pipeline layout uses too many uniform buffer slots",
            loc,
        )
        ok =
            gpu_validate(
                device,
                texture_slot <= GLES_MAX_TEXTURE_SLOTS,
                "pipeline layout uses too many texture units",
                loc,
            ) &&
            ok
        ok =
            gpu_validate(
                device,
                sampler_slot <= GLES_MAX_SAMPLER_SLOTS,
                "pipeline layout uses too many sampler slots",
                loc,
            ) &&
            ok
        for stage in 0 ..< 3 {
            ok =
                gpu_validate(
                    device,
                    uniform_counts[stage] <= limits.max_uniform_buffers_per_shader_stage,
                    "too many uniform buffers for a shader stage",
                    loc,
                ) &&
                ok
            ok =
                gpu_validate(
                    device,
                    sampled_counts[stage] <= limits.max_sampled_textures_per_shader_stage,
                    "too many sampled textures for a shader stage",
                    loc,
                ) &&
                ok
            ok =
                gpu_validate(
                    device,
                    sampler_counts[stage] <= limits.max_samplers_per_shader_stage,
                    "too many samplers for a shader stage",
                    loc,
                ) &&
                ok
        }
        ok =
            gpu_validate(
                device,
                dynamic_uniform <= limits.max_dynamic_uniform_buffers_per_pipeline_layout,
                "too many dynamic uniform buffers",
                loc,
            ) &&
            ok
    }
    if !ok {
        cleanup_infos(group_infos, device_impl.allocator)
        return {}
    }

    impl, handle := add_impl(&device_impl.pipeline_layouts, Gles_Pipeline_Layout_Impl {
        base = _Pipeline_Layout_Impl{device = device},
        handle = {},
    })
    if impl == nil {
        cleanup_infos(group_infos, device_impl.allocator)
        return {}
    }
    impl.handle = handle
    impl.group_infos = group_infos
    impl.bind_group_layout_count = u32(len(descriptor.bind_group_layouts))
    impl.immediate_size = descriptor.immediate_size
    impl.uniform_slots = uniform_slot
    impl.texture_slots = texture_slot
    impl.sampler_slots = sampler_slot
    for bgl, group in descriptor.bind_group_layouts {
        impl.bind_group_layouts[group] = bgl
        if bgl != {} {
            gles_bind_group_layout_add_ref(bgl, loc)
        }
    }
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Pipeline_Layout, device, handle)
}

gles_create_pipeline_layout :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    return gles_create_pipeline_layout_impl(device, descriptor, loc)
}

gles_pipeline_layout_get_label :: proc(
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> string {
    return gles_pipeline_layout_get_impl(layout, loc).label
}

gles_pipeline_layout_set_label :: proc(
    layout: Pipeline_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := gles_pipeline_layout_get_impl(layout, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_pipeline_layout_add_ref :: proc(layout: Pipeline_Layout, loc := #caller_location) {
    impl := gles_pipeline_layout_get_impl(layout, loc)
    add_ref(impl, loc)
}

gles_pipeline_layout_release :: proc(layout: Pipeline_Layout, loc := #caller_location) {
    if layout == {} {
        return
    }
    device_impl := gles_device_get_impl(layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.pipeline_layouts,
        unpack_handle(Gles_Pipeline_Layout_Handle, layout.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        for i in 0 ..< impl.bind_group_layout_count {
            bgl := impl.bind_group_layouts[i]
            if bgl != {} {
                gles_bind_group_layout_release(bgl, loc)
            }
        }
        for info in impl.group_infos {
            if info.entries != nil {
                delete(info.entries, device_impl.allocator)
            }
        }
        if impl.group_infos != nil {
            delete(impl.group_infos, device_impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.pipeline_layouts, impl.handle)
    }
}

// -----------------------------------------------------------------------------
// Bind group
// -----------------------------------------------------------------------------

@(require_results)
gles_bind_group_get_impl :: #force_inline proc "contextless" (
    group: Bind_Group,
    loc := #caller_location,
) -> ^Gles_Bind_Group_Impl {
    device_impl := gles_device_get_impl(group.device, loc)
    return get_handle_impl(&device_impl.bind_groups, group.handle, loc)
}

@(require_results)
gles_bind_group_get_internal_impl :: #force_inline proc "contextless" (
    group: Bind_Group,
    loc := #caller_location,
) -> ^_Bind_Group_Impl {
    return &gles_bind_group_get_impl(group, loc).base
}

@(private = "file")
gles_bind_group_release_resources :: proc(
    device_impl: ^Gles_Device_Impl,
    entries: []Gles_Bind_Group_Entry,
    loc := #caller_location,
) {
    for entry in entries {
        switch raw in entry.raw {
        case Gles_Raw_Buffer_Binding:
            if raw.buffer != {} {
                gles_buffer_release(raw.buffer, loc)
            }
        case Gles_Raw_Texture_Binding:
            if raw.view != {} {
                gles_texture_view_release(raw.view, loc)
            }
        case Gles_Raw_Sampler_Binding:
            if raw.sampler != {} {
                gles_sampler_release(raw.sampler, loc)
            }
        }
    }
    _ = device_impl
}

@(private = "file")
gles_sample_type_matches_layout :: proc(
    actual: Texture_Sample_Type,
    layout: Texture_Sample_Type,
) -> bool {
    switch layout {
    case .Float:
        return actual == .Float
    case .Unfilterable_Float:
        return actual == .Float || actual == .Unfilterable_Float
    case .Depth:
        return actual == .Depth || actual == .Undefined
    case .Sint:
        return actual == .Sint
    case .Uint:
        return actual == .Uint
    case .Undefined, .Binding_Not_Used:
        return true
    }
    return false
}

@(private = "file")
gles_create_bind_group_impl :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    device_impl := gles_device_get_impl(device, loc)
    limits := device_impl.limits

    layout_impl, layout_ok := gles_lookup_bind_group_layout(device, descriptor.layout, loc)
    if !layout_ok {
        return {}
    }
    if len(descriptor.entries) != len(layout_impl.entries) {
        gpu_report_validation_error(
            device,
            "bind group entry count does not match the layout",
            loc,
        )
        return {}
    }

    used: Bind_Group_States
    bind_group_states_init(&used, device_impl.allocator)
    used_transferred := false
    defer if !used_transferred {
        bind_group_states_free(&used)
    }

    entries := make(
        [dynamic]Gles_Bind_Group_Entry,
        0,
        len(descriptor.entries),
        device_impl.allocator,
    )
    transferred := false
    defer if !transferred {
        gles_bind_group_release_resources(device_impl, entries[:], loc)
        delete(entries)
    }
    seen := make([dynamic]u32, 0, len(descriptor.entries), context.temp_allocator)
    valid := true
    dynamic_count: u32

    for group_entry in descriptor.entries {
        for previous in seen {
            if previous == group_entry.binding {
                gpu_report_validation_error(device, "bind group entry names a binding twice", loc)
                valid = false
            }
        }
        append(&seen, group_entry.binding)

        layout_entry, found := layout_impl.entries[group_entry.binding]
        if !found {
            gpu_report_validation_error(
                device,
                "bind group entry names a binding the layout does not declare",
                loc,
            )
            valid = false
            continue
        }

        switch resource in group_entry.resource {
        case Buffer_Binding:
            layout, is_buffer := layout_entry.type.(Buffer_Binding_Layout)
            if !is_buffer || layout.type != .Uniform {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            buffer_impl, buffer_ok := gles_lookup_buffer(device, resource.buffer, loc)
            if !buffer_ok {
                valid = false
                continue
            }
            if .Uniform not_in buffer_impl.public_usage {
                gpu_report_validation_error(device, "buffer is missing the required usage", loc)
                valid = false
                continue
            }
            if layout.has_dynamic_offset ||
               resource.offset % u64(limits.min_uniform_buffer_offset_alignment) == 0 {
                // fixed offsets must be aligned; dynamic offsets are checked at bind time
                if !layout.has_dynamic_offset &&
                   resource.offset % u64(limits.min_uniform_buffer_offset_alignment) != 0 {
                    gpu_report_validation_error(
                        device,
                        "uniform buffer offset is not aligned",
                        loc,
                    )
                    valid = false
                    continue
                }
            }
            if resource.offset % u64(limits.min_uniform_buffer_offset_alignment) != 0 {
                gpu_report_validation_error(device, "uniform buffer offset is not aligned", loc)
                valid = false
                continue
            }
            if resource.size == 0 {
                gpu_report_validation_error(device, "buffer binding size is zero", loc)
                valid = false
                continue
            }
            visible := buffer_impl.visible_size
            if resource.offset > visible {
                gpu_report_validation_error(
                    device,
                    "buffer binding offset is past the end of the buffer",
                    loc,
                )
                valid = false
                continue
            }
            effective_size := visible - resource.offset
            if resource.size != WHOLE_SIZE {
                if resource.size > effective_size {
                    gpu_report_validation_error(
                        device,
                        "buffer binding range exceeds the buffer size",
                        loc,
                    )
                    valid = false
                    continue
                }
                effective_size = resource.size
            }
            if layout.min_binding_size != 0 && effective_size < layout.min_binding_size {
                gpu_report_validation_error(
                    device,
                    "buffer binding size is smaller than the layout minimum",
                    loc,
                )
                valid = false
                continue
            }
            if effective_size > limits.max_uniform_buffer_binding_size {
                gpu_report_validation_error(
                    device,
                    "buffer binding size exceeds max_uniform_buffer_binding_size",
                    loc,
                )
                valid = false
                continue
            }
            buffer_uses, _ := bind_group_buffer_internal_use(layout_entry, loc)
            buffer_bind_group_state_insert_single(
                &used.buffers,
                buffer_impl.tracker_index,
                resource.buffer,
                buffer_uses,
            )
            gles_buffer_add_ref(resource.buffer, loc)
            if layout.has_dynamic_offset {
                dynamic_count += 1
            }
            append(&entries, Gles_Bind_Group_Entry {
                binding = group_entry.binding,
                kind = .Uniform_Buffer,
                raw = Gles_Raw_Buffer_Binding {
                    buffer      = resource.buffer,
                    buffer_impl = buffer_impl,
                    gl_buffer   = buffer_impl.gl_buffer,
                    offset      = resource.offset,
                    size        = effective_size,
                    is_dynamic  = layout.has_dynamic_offset,
                    alignment   = u64(limits.min_uniform_buffer_offset_alignment),
                },
            })

        case Sampler:
            layout, is_sampler := layout_entry.type.(Sampler_Binding_Layout)
            if !is_sampler {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            sampler_impl, sampler_ok := gles_lookup_sampler(device, resource, loc)
            if !sampler_ok {
                valid = false
                continue
            }
            switch layout.type {
            case .Comparison:
                if !sampler_impl.comparison {
                    gpu_report_validation_error(device, "sampler is not a comparison sampler", loc)
                    valid = false
                    continue
                }
            case .Filtering:
                if sampler_impl.comparison {
                    gpu_report_validation_error(
                        device,
                        "comparison sampler does not match the filtering binding layout",
                        loc,
                    )
                    valid = false
                    continue
                }
            case .Non_Filtering:
                if sampler_impl.filtering || sampler_impl.comparison {
                    gpu_report_validation_error(
                        device,
                        "sampler does not match the non-filtering binding layout",
                        loc,
                    )
                    valid = false
                    continue
                }
            case .Undefined, .Binding_Not_Used:
                if sampler_impl.comparison {
                    gpu_report_validation_error(
                        device,
                        "sampler is a comparison sampler but layout is not comparison",
                        loc,
                    )
                    valid = false
                    continue
                }
            }
            gles_sampler_add_ref(resource, loc)
            append(&entries, Gles_Bind_Group_Entry {
                binding = group_entry.binding,
                kind = .Sampler,
                raw = Gles_Raw_Sampler_Binding {
                    sampler      = resource,
                    sampler_impl = sampler_impl,
                    gl_sampler   = sampler_impl.gl_sampler,
                },
            })

        case Texture_View:
            layout, is_texture := layout_entry.type.(Texture_Binding_Layout)
            if !is_texture {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            view_impl, view_ok := gles_lookup_texture_view(device, resource, loc)
            if !view_ok {
                valid = false
                continue
            }
            texture_impl, texture_ok := gles_lookup_texture(device, view_impl.texture, loc)
            if !texture_ok {
                valid = false
                continue
            }
            if .Texture_Binding not_in view_impl.public_usage ||
               .Texture_Binding not_in texture_impl.desc.usage {
                gpu_report_validation_error(
                    device,
                    "texture is missing the [Texture_Binding] usage",
                    loc,
                )
                valid = false
                continue
            }
            if texture_impl.is_renderbuffer {
                gpu_report_validation_error(
                    device,
                    "renderbuffer-backed textures cannot be sampled",
                    loc,
                )
                valid = false
                continue
            }
            if view_impl.dimension != layout.view_dimension {
                gpu_report_validation_error(
                    device,
                    "texture view dimension does not match the binding layout",
                    loc,
                )
                valid = false
                continue
            }
            if layout.multisampled || texture_impl.sample_count > 1 {
                gpu_report_validation_error(
                    device,
                    "multisampled texture bindings are not supported by the WebGL2 backend",
                    loc,
                )
                valid = false
                continue
            }
            if view_impl.aspect == .Stencil_Only && !device_impl.caps.has_stencil_texturing {
                gpu_report_validation_error(
                    device,
                    "stencil texture views require the WEBGL_stencil_texturing extension",
                    loc,
                )
                valid = false
                continue
            }
            actual_type := texture_format_sample_type(
                view_impl.format,
                view_impl.aspect,
                device_impl.features[:],
                loc,
            )
            if !gles_sample_type_matches_layout(actual_type, layout.sample_type) {
                gpu_report_validation_error(
                    device,
                    "texture view sample type does not match the binding layout",
                    loc,
                )
                valid = false
                continue
            }
            view_uses, _ := bind_group_view_internal_use(layout_entry, loc)
            texture_view_bind_group_state_insert_single(
                &used.views,
                resource,
                gles_texture_tracked(view_impl.texture, texture_impl),
                view_impl.selector,
                view_uses,
            )
            gles_texture_view_add_ref(resource, loc)
            append(&entries, Gles_Bind_Group_Entry {
                binding = group_entry.binding,
                kind = .Texture,
                raw = Gles_Raw_Texture_Binding {
                    view         = resource,
                    view_impl    = view_impl,
                    texture      = view_impl.texture,
                    texture_impl = texture_impl,
                },
            })

        case []Buffer_Binding, []Sampler, []Texture_View:
            gpu_report_validation_error(
                device,
                "binding arrays are not supported by the WebGL2 backend",
                loc,
            )
            valid = false

        case Tlas, []Tlas:
            gpu_report_validation_error(
                device,
                "acceleration structures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
            continue
        case External_Texture:
            gpu_report_validation_error(
                device,
                "external textures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false

        case:
            gpu_report_validation_error(device, "bind group entry has no valid resource", loc)
            valid = false
        }
        if !valid {
            break
        }
    }

    if !valid {
        return {}
    }
    // Sort by binding index for deterministic replay and dynamic offset order.
    for i in 1 ..< len(entries) {
        value := entries[i]
        j := i
        for j > 0 && entries[j - 1].binding > value.binding {
            entries[j] = entries[j - 1]
            j -= 1
        }
        entries[j] = value
    }

    bind_group_states_optimize(&used)
    impl, handle := add_impl(&device_impl.bind_groups, Gles_Bind_Group_Impl {
        base = _Bind_Group_Impl {
            device = device,
            layout = descriptor.layout,
            used   = used,
        },
        handle = {},
        entries = entries[:],
        layout_impl = layout_impl,
        dynamic_binding_count = dynamic_count,
    })
    if impl == nil {
        return {}
    }
    used_transferred = true
    impl.handle = handle
    transferred = true // ownership transferred to impl.entries
    gles_bind_group_layout_add_ref(descriptor.layout, loc)
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Bind_Group, device, handle)
}

gles_create_bind_group :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    return gles_create_bind_group_impl(device, descriptor, loc)
}

gles_bind_group_get_label :: proc(group: Bind_Group, loc := #caller_location) -> string {
    return gles_bind_group_get_impl(group, loc).label
}

gles_bind_group_set_label :: proc(group: Bind_Group, label: string, loc := #caller_location) {
    impl := gles_bind_group_get_impl(group, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_bind_group_add_ref :: proc(group: Bind_Group, loc := #caller_location) {
    impl := gles_bind_group_get_impl(group, loc)
    add_ref(impl, loc)
}

gles_bind_group_release :: proc(group: Bind_Group, loc := #caller_location) {
    if group == {} {
        return
    }
    device_impl := gles_device_get_impl(group.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.bind_groups,
        unpack_handle(Gles_Bind_Group_Handle, group.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        bind_group_states_free(&impl.used)
        if impl.entries != nil {
            gles_bind_group_release_resources(device_impl, impl.entries, loc)
            delete(impl.entries, device_impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.bind_groups, impl.handle)
    }
}
