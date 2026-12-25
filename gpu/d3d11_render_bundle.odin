#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

D3D11_Render_Bundle_Handle :: distinct hm.Handle64
D3D11_DHM_Render_Bundles   :: DHM_Resource(D3D11_Render_Bundle_Impl, D3D11_Render_Bundle_Handle)

D3D11_Render_Bundle_Impl :: struct {
    using base: _Render_Bundle_Impl,
    handle:     D3D11_Render_Bundle_Handle,
    label:      string,
    commands:   Command_Allocator,
    scope:      Render_Bundle_Scope,
}

D3D11_Render_Bundle_Encoder_Handle :: distinct hm.Handle64
D3D11_DHM_Render_Bundle_Encoders   :: DHM_Resource(
    D3D11_Render_Bundle_Encoder_Impl,
    D3D11_Render_Bundle_Encoder_Handle,
)

D3D11_Render_Bundle_Encoder_Impl :: struct {
    using base:     _Render_Bundle_Encoder_Impl,
    handle:         D3D11_Render_Bundle_Encoder_Handle,
    label:          string,
    commands:       Command_Allocator,
    active_layout:  ^D3D11_Pipeline_Layout_Impl,
    vertex_buffers: [MAX_VERTEX_BUFFERS]bool,
    vertex_sizes:   [MAX_VERTEX_BUFFERS]u64,
    bound_groups:   [MAX_BIND_GROUPS]Bind_Group,
    scope:          Render_Bundle_Scope,
    scope_moved:    bool,
}

d3d11_render_bundle_get_impl :: #force_inline proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^D3D11_Render_Bundle_Impl {
    device_impl := d3d11_device_get_impl(render_bundle.device, loc)
    return get_handle_impl(&device_impl.render_bundles, render_bundle.handle, loc)
}

d3d11_render_bundle_get_internal_impl :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    return &d3d11_render_bundle_get_impl(render_bundle, loc).base
}

d3d11_render_bundle_encoder_get_impl :: #force_inline proc "contextless" (
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^D3D11_Render_Bundle_Encoder_Impl {
    device_impl := d3d11_device_get_impl(encoder.device, loc)
    return get_handle_impl(&device_impl.render_bundle_encoders, encoder.handle, loc)
}

d3d11_render_bundle_encoder_get_internal_impl :: proc "contextless" (
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> ^_Render_Bundle_Encoder_Impl {
    return &d3d11_render_bundle_encoder_get_impl(encoder, loc).base
}

d3d11_create_render_bundle_encoder :: proc(
    device: Device,
    descriptor: Render_Bundle_Encoder_Descriptor,
    loc := #caller_location,
) -> Render_Bundle_Encoder {
    device_impl := d3d11_device_get_impl(device, loc)
    limits := device_impl.limits
    valid := true
    valid &= gpu_validate(
        device,
        u32(len(descriptor.color_formats)) <= limits.max_color_attachments,
        "bundle declares too many color attachments",
        loc,
    )
    valid &= gpu_validate(
        device,
        len(descriptor.color_formats) > 0 || descriptor.depth_stencil != nil,
        "bundle requires at least one attachment",
        loc,
    )
    sample_count := max(u32(1), descriptor.sample_count)
    valid &= gpu_validate(
        device,
        sample_count == 1 || sample_count == 4,
        "bundle sample count must be 1 or 4",
        loc,
    )
    attachment_bytes: u32
    for format in descriptor.color_formats {
        features, ok := device_describe_format_features(device, format, loc)
        valid &= gpu_validate(
            device,
            ok &&
            .Render_Attachment in features.allowed_usages &&
            !texture_format_is_depth_stencil_format(format),
            "bundle color format cannot be used as a render attachment",
            loc,
        )
        alignment := texture_format_target_component_alignment(format, loc)
        cost := texture_format_target_pixel_byte_cost(format, loc)
        if alignment > 0 {
            attachment_bytes = (attachment_bytes + alignment - 1) / alignment * alignment + cost
        }
    }
    valid &= gpu_validate(
        device,
        attachment_bytes <= limits.max_color_attachment_bytes_per_sample,
        "bundle color attachments exceed the bytes-per-sample budget",
        loc,
    )
    if descriptor.depth_stencil != nil {
        format := descriptor.depth_stencil.depth_stencil_format
        features, ok := device_describe_format_features(device, format, loc)
        valid &= gpu_validate(
            device,
            ok &&
            texture_format_is_depth_stencil_format(format) &&
            .Render_Attachment in features.allowed_usages,
            "bundle depth/stencil format is not renderable",
            loc,
        )
    }
    impl_ptr, encoder_handle := add_impl(
        &device_impl.render_bundle_encoders,
        D3D11_Render_Bundle_Encoder_Impl {
            base = _Render_Bundle_Encoder_Impl {
                device       = device,
                is_encoding  = true,
                failed       = !valid,
                sample_count = sample_count,
            },
        },
    )
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    if valid {
        impl_ptr.base.color_count = min(
            u32(len(descriptor.color_formats)),
            u32(MAX_COLOR_ATTACHMENTS),
        )
        for format, i in descriptor.color_formats[:impl_ptr.base.color_count] {
            impl_ptr.base.color_formats[i] = format
        }
        if descriptor.depth_stencil != nil {
            impl_ptr.base.has_depth_stencil = true
            impl_ptr.base.depth_stencil = descriptor.depth_stencil^
        }
    }
    command_allocator_init(&impl_ptr.commands, device_impl.allocator, loc)
    render_bundle_scope_init(&impl_ptr.scope, device_impl.allocator)
    return new_handle(Render_Bundle_Encoder, device, encoder_handle)
}

@(require_results)
d3d11_rel_bundle_check_open :: proc(
    impl: ^D3D11_Render_Bundle_Encoder_Impl,
    loc := #caller_location,
) -> bool {
    if impl.failed {
        return false
    }
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return false
    }
    return true
}

d3d11_render_bundle_encoder_set_pipeline :: proc(
    encoder: Render_Bundle_Encoder,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    if pipeline == {} {
        gpu_report_validation_error(impl.device, "render pipeline is not live", loc)
        impl.failed = true
        return
    }
    if pipeline.device != impl.device {
        gpu_report_validation_error(impl.device, "render pipeline belongs to another device", loc)
        impl.failed = true
        return
    }
    pipeline_impl := dhm_get_if_valid(
        &d3d11_device_get_impl(pipeline.device, loc).render_pipelines,
        unpack_handle(D3D11_Render_Pipeline_Handle, pipeline.handle),
    )
    if pipeline_impl == nil {
        gpu_report_validation_error(impl.device, "render pipeline is not live", loc)
        impl.failed = true
        return
    }
    if pipeline_impl.device != impl.device {
        gpu_report_validation_error(impl.device, "render pipeline belongs to another device", loc)
        impl.failed = true
        return
    }
    compat_ok := true
    if pipeline_impl.sample_count != impl.sample_count {
        gpu_report_validation_error(
            impl.device,
            "pipeline sample count does not match the bundle",
            loc,
        )
        compat_ok = false
    }
    if pipeline_impl.color_count != impl.color_count {
        gpu_report_validation_error(
            impl.device,
            "pipeline color target count does not match the bundle",
            loc,
        )
        compat_ok = false
    } else {
        for i in 0 ..< pipeline_impl.color_count {
            if pipeline_impl.color_formats[i] != impl.color_formats[i] {
                gpu_report_validation_error(
                    impl.device,
                    "pipeline color target format does not match the bundle",
                    loc,
                )
                compat_ok = false
                break
            }
        }
    }
    if pipeline_impl.has_depth_stencil != impl.has_depth_stencil {
        gpu_report_validation_error(
            impl.device,
            "pipeline depth/stencil compatibility does not match the bundle",
            loc,
        )
        compat_ok = false
    } else if pipeline_impl.has_depth_stencil {
        if pipeline_impl.depth_format != impl.depth_stencil.depth_stencil_format {
            gpu_report_validation_error(
                impl.device,
                "pipeline depth/stencil format does not match the bundle",
                loc,
            )
            compat_ok = false
        }
        if impl.depth_stencil.depth_read_only && pipeline_impl.depth_write_enabled {
            gpu_report_validation_error(
                impl.device,
                "pipeline writes depth while the bundle is read-only",
                loc,
            )
            compat_ok = false
        }
        if impl.depth_stencil.stencil_read_only && pipeline_impl.stencil_write_enabled {
            gpu_report_validation_error(
                impl.device,
                "pipeline writes stencil while the bundle is read-only",
                loc,
            )
            compat_ok = false
        }
    }
    if !compat_ok {
        impl.failed = true
        return
    }
    d3d11_render_pipeline_add_ref(pipeline, loc)
    impl.active_pipeline = pipeline
    impl.active_layout = pipeline_impl.layout_impl
    cmd := command_allocator_allocate(&impl.commands, Set_Render_Pipeline_Cmd, loc)
    cmd.pipeline = pipeline
}

d3d11_render_bundle_encoder_set_bind_group :: proc(
    encoder: Render_Bundle_Encoder,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    group_impl, ok := d3d11_validate_bind_group_set(
        impl.device,
        device_impl,
        group,
        group_index,
        dynamic_offsets,
        loc,
    )
    if !ok {
        impl.failed = true
        return
    }
    if group_impl != nil {
        conflict: Usage_Conflict
        if !render_bundle_scope_merge_bind_group(&impl.scope, &group_impl.used, &conflict) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages in a render bundle",
                loc,
            )
            impl.failed = true
            return
        }
    }
    if group != {} {
        d3d11_bind_group_add_ref(group, loc)
    }
    if group_index < MAX_BIND_GROUPS {
        impl.bound_groups[group_index] = group
    }
    cmd := command_allocator_allocate(&impl.commands, Set_Bind_Group_Cmd, loc)
    cmd.index = group_index
    cmd.bind_group = group
    cmd.dynamic_offsets = d3d11_cmdbuf_dup_u32(cast(^D3D11_Command_Buffer_Impl)nil, nil)
    if len(dynamic_offsets) > 0 {
        dst := make([]u32, len(dynamic_offsets), device_impl.allocator)
        copy(dst, dynamic_offsets)
        cmd.dynamic_offsets = dst
    }
}

d3d11_render_bundle_encoder_set_vertex_buffer :: proc(
    encoder: Render_Bundle_Encoder,
    slot: u32,
    buffer: Buffer,
    offset: u64 = 0,
    size: u64 = WHOLE_SIZE,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    if slot >= MAX_VERTEX_BUFFERS ||
       slot >= _device_get_internal_impl(impl.device, loc).limits.max_vertex_buffers {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer slot exceeds the vertex buffer limit",
            loc,
        )
        impl.failed = true
        return
    }
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        impl.failed = true
        return
    }
    if .Vertex not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer is missing the [Vertex] usage",
            loc,
        )
        impl.failed = true
        return
    }
    if offset % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer offset must be a multiple of 4",
            loc,
        )
        impl.failed = true
        return
    }
    visible := buffer_impl.visible_size
    if offset > visible {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer offset exceeds the buffer size",
            loc,
        )
        impl.failed = true
        return
    }
    resolved_size := visible - offset
    if size != WHOLE_SIZE {
        if size > visible - offset {
            gpu_report_validation_error(
                impl.device,
                "vertex buffer range exceeds the buffer size",
                loc,
            )
            impl.failed = true
            return
        }
        resolved_size = size
    }
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &impl.scope.usage,
        buffer_impl.tracker_index,
        buffer,
        {.Vertex},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer or texture usages in a render bundle",
            loc,
        )
        impl.failed = true
        return
    }
    d3d11_buffer_add_ref(buffer, loc)
    impl.vertex_buffers[slot] = true
    impl.vertex_sizes[slot] = resolved_size
    cmd := command_allocator_allocate(&impl.commands, Set_Vertex_Buffer_Cmd, loc)
    cmd.slot = slot
    cmd.buffer = buffer
    cmd.offset = offset
    cmd.size = resolved_size
}

d3d11_render_bundle_encoder_set_index_buffer :: proc(
    encoder: Render_Bundle_Encoder,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    if format != .Uint16 && format != .Uint32 {
        gpu_report_validation_error(impl.device, "index format must be Uint16 or Uint32", loc)
        impl.failed = true
        return
    }
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        impl.failed = true
        return
    }
    if .Index not_in buffer_impl.public_usage {
        gpu_report_validation_error(impl.device, "index buffer is missing the [Index] usage", loc)
        impl.failed = true
        return
    }
    index_size := u64(format == .Uint16 ? 2 : 4)
    if offset % index_size != 0 {
        gpu_report_validation_error(impl.device, "index buffer offset is misaligned", loc)
        impl.failed = true
        return
    }
    visible := buffer_impl.visible_size
    if offset > visible {
        gpu_report_validation_error(
            impl.device,
            "index buffer offset exceeds the buffer size",
            loc,
        )
        impl.failed = true
        return
    }
    resolved_size := visible - offset
    if size != WHOLE_SIZE {
        if size > visible - offset {
            gpu_report_validation_error(
                impl.device,
                "index buffer range exceeds the buffer size",
                loc,
            )
            impl.failed = true
            return
        }
        resolved_size = size
    }
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &impl.scope.usage,
        buffer_impl.tracker_index,
        buffer,
        {.Index},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer or texture usages in a render bundle",
            loc,
        )
        impl.failed = true
        return
    }
    d3d11_buffer_add_ref(buffer, loc)
    impl.has_index_buffer = true
    impl.index_format = format
    impl.index_buffer_size = resolved_size
    cmd := command_allocator_allocate(&impl.commands, Set_Index_Buffer_Cmd, loc)
    cmd.buffer = buffer
    cmd.index_format = format
    cmd.offset = offset
    cmd.size = resolved_size
}

d3d11_render_bundle_encoder_set_immediates :: proc(
    encoder: Render_Bundle_Encoder,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    if impl.active_pipeline == {} || impl.active_layout == nil {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        impl.failed = true
        return
    }
    if offset % 4 != 0 || size % 4 != 0 {
        gpu_report_validation_error(impl.device, "immediate data must be 4-byte aligned", loc)
        impl.failed = true
        return
    }
    if u64(offset) + u64(size) > u64(impl.active_layout.immediate_size) {
        gpu_report_validation_error(
            impl.device,
            "immediate data exceeds the pipeline layout size",
            loc,
        )
        impl.failed = true
        return
    }
    cmd := command_allocator_allocate(&impl.commands, Set_Immediate_Cmd, loc)
    cmd.offset = offset
    if size > 0 && data != nil {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        src := cast([^]u8)data
        dst := make([]u8, int(size), device_impl.allocator)
        copy(dst, src[:size])
        cmd.data = dst
    }
}

d3d11_render_bundle_encoder_insert_debug_marker :: proc(
    encoder: Render_Bundle_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    cmd := command_allocator_allocate(&impl.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = strings.clone(marker_label, device_impl.allocator)
}

d3d11_render_bundle_encoder_push_debug_group :: proc(
    encoder: Render_Bundle_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    impl.debug_group_depth += 1
    device_impl := d3d11_device_get_impl(impl.device, loc)
    cmd := command_allocator_allocate(&impl.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = strings.clone(group_label, device_impl.allocator)
}

d3d11_render_bundle_encoder_pop_debug_group :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) {
        return
    }
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.failed = true
        return
    }
    impl.debug_group_depth -= 1
    _ = command_allocator_allocate(&impl.commands, Pop_Debug_Group_Cmd, loc)
}

@(require_results)
d3d11_rel_bundle_validate_draw :: proc(
    impl: ^D3D11_Render_Bundle_Encoder_Impl,
    indexed: bool,
    loc := #caller_location,
) -> bool {
    if impl.active_pipeline == {} {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        impl.failed = true
        return false
    }
    pipeline_impl := d3d11_render_pipeline_get_impl(impl.active_pipeline, loc)
    if indexed && !impl.has_index_buffer {
        gpu_report_validation_error(impl.device, "no index buffer is set", loc)
        impl.failed = true
        return false
    }
    for slot in 0 ..< MAX_VERTEX_BUFFERS {
        if (pipeline_impl.vertex_mask & (1 << u32(slot))) == 0 {
            continue
        }
        if !impl.vertex_buffers[slot] {
            gpu_report_validation_error(impl.device, "vertex buffer is not set", loc)
            impl.failed = true
            return false
        }
    }
    if pipeline_impl.layout_impl != nil {
        if !d3d11_pipeline_bind_groups_validate(
            impl.device,
            pipeline_impl.layout_impl,
            impl.bound_groups,
            loc,
        ) {
            impl.failed = true
            return false
        }
    }
    return true
}

d3d11_render_bundle_vertex_ranges_ok :: proc(
    impl: ^D3D11_Render_Bundle_Encoder_Impl,
    pipeline_impl: ^D3D11_Render_Pipeline_Impl,
    first_vertex, vertex_count, first_instance, instance_count: u32,
    check_vertex: bool,
    loc := #caller_location,
) -> bool {
    for slot in 0 ..< MAX_VERTEX_BUFFERS {
        if (pipeline_impl.vertex_mask & (u32(1) << u32(slot))) == 0 {
            continue
        }
        count: u64
        if pipeline_impl.vertex_step[slot] == .Vertex {
            if !check_vertex {
                continue
            }
            count = u64(first_vertex) + u64(vertex_count)
        } else {
            count = u64(first_instance) + u64(instance_count)
        }
        if !d3d11_vertex_range_fits(
            pipeline_impl.vertex_stride[slot],
            pipeline_impl.vertex_last[slot],
            count,
            impl.vertex_sizes[slot],
        ) {
            gpu_report_validation_error(
                impl.device,
                "draw reads past the bound vertex buffer",
                loc,
            )
            impl.failed = true
            return false
        }
    }
    return true
}

d3d11_render_bundle_strip_ok :: proc(
    impl: ^D3D11_Render_Bundle_Encoder_Impl,
    loc := #caller_location,
) -> bool {
    if impl.active_pipeline == {} || !impl.has_index_buffer {
        return true
    }
    pipeline_impl := d3d11_render_pipeline_get_impl(impl.active_pipeline, loc)
    is_strip := pipeline_impl.topology == .Triangle_Strip || pipeline_impl.topology == .Line_Strip
    if is_strip &&
       (pipeline_impl.strip_index_format == .Undefined ||
               pipeline_impl.strip_index_format != impl.index_format) {
        gpu_report_validation_error(
            impl.device,
            "index format does not match the pipeline's strip index format",
            loc,
        )
        impl.failed = true
        return false
    }
    return true
}

d3d11_render_bundle_encoder_draw :: proc(
    encoder: Render_Bundle_Encoder,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) ||
       !d3d11_rel_bundle_validate_draw(impl, false, loc) {
        return
    }
    pipeline_impl := d3d11_render_pipeline_get_impl(impl.active_pipeline, loc)
    if !d3d11_render_bundle_vertex_ranges_ok(
        impl,
        pipeline_impl,
        first_vertex,
        vertex_count,
        first_instance,
        instance_count,
        true,
        loc,
    ) {
        return
    }
    cmd := command_allocator_allocate(&impl.commands, Draw_Cmd, loc)
    cmd.vertex_count = vertex_count
    cmd.instance_count = instance_count
    cmd.first_vertex = first_vertex
    cmd.first_instance = first_instance
}

d3d11_render_bundle_encoder_draw_indexed :: proc(
    encoder: Render_Bundle_Encoder,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) ||
       !d3d11_rel_bundle_validate_draw(impl, true, loc) {
        return
    }
    pipeline_impl := d3d11_render_pipeline_get_impl(impl.active_pipeline, loc)
    if !d3d11_render_bundle_strip_ok(impl, loc) {
        return
    }
    if !d3d11_render_bundle_vertex_ranges_ok(
        impl,
        pipeline_impl,
        0,
        0,
        first_instance,
        instance_count,
        false,
        loc,
    ) {
        return
    }
    if impl.has_index_buffer {
        index_size := u64(2 if impl.index_format == .Uint16 else 4)
        if u64(index_count) + u64(first_index) > impl.index_buffer_size / index_size {
            gpu_report_validation_error(
                impl.device,
                "drawIndexed index range is out of bounds",
                loc,
            )
            impl.failed = true
            return
        }
    }
    cmd := command_allocator_allocate(&impl.commands, Draw_Indexed_Cmd, loc)
    cmd.index_count = index_count
    cmd.instance_count = instance_count
    cmd.first_index = first_index
    cmd.base_vertex = base_vertex
    cmd.first_instance = first_instance
}

d3d11_render_bundle_encoder_draw_indirect :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    indexed: bool,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !d3d11_rel_bundle_check_open(impl, loc) ||
       !d3d11_rel_bundle_validate_draw(impl, indexed, loc) {
        return
    }
    if indexed && !d3d11_render_bundle_strip_ok(impl, loc) {
        return
    }
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, indirect_buffer, loc)
    if !ok {
        impl.failed = true
        return
    }
    if .Indirect not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "indirect buffer is missing the [Indirect] usage",
            loc,
        )
        impl.failed = true
        return
    }
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(
        &impl.scope.usage,
        buffer_impl.tracker_index,
        indirect_buffer,
        {.Indirect},
        &conflict,
    ) {
        gpu_report_validation_error(
            impl.device,
            "conflicting buffer or texture usages in a render bundle",
            loc,
        )
        impl.failed = true
        return
    }
    arg_size := u64(indexed ? 20 : 16)
    if indirect_offset % 4 != 0 ||
       indirect_offset > buffer_impl.visible_size ||
       arg_size > buffer_impl.visible_size - indirect_offset {
        gpu_report_validation_error(impl.device, "indirect buffer range is invalid", loc)
        impl.failed = true
        return
    }
    cmd := command_allocator_allocate(&impl.commands, Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.count = 1
    cmd.family = indexed ? .Draw_Indexed : .Draw
}

d3d11_render_bundle_encoder_get_label :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> string {
    return d3d11_render_bundle_encoder_get_impl(encoder, loc).label
}

d3d11_render_bundle_encoder_set_label :: proc(
    encoder: Render_Bundle_Encoder,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_render_bundle_encoder_add_ref :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    add_ref(impl, loc)
}

d3d11_render_bundle_encoder_release :: proc(
    encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    if encoder == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(encoder.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.render_bundle_encoders,
        unpack_handle(D3D11_Render_Bundle_Encoder_Handle, encoder.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        impl.is_encoding = false
        if !impl.scope_moved {
            render_bundle_scope_free(&impl.scope)
        }
        d3d11_command_allocator_release_retained(impl.device, &impl.commands, true, loc)
        command_allocator_destroy(&impl.commands, loc)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.render_bundle_encoders, impl.handle)
    }
}

d3d11_render_bundle_encoder_finish :: proc(
    encoder: Render_Bundle_Encoder,
    descriptor: Render_Bundle_Descriptor = {},
    loc := #caller_location,
) -> Render_Bundle {
    impl := d3d11_render_bundle_encoder_get_impl(encoder, loc)
    if !impl.is_encoding {
        gpu_report_validation_error(impl.device, "render bundle encoder has finished", loc)
        return {}
    }
    if impl.failed {
        impl.is_encoding = false
        return {}
    }
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the bundle ended",
            loc,
        )
        impl.debug_group_depth = 0
        impl.failed = true
        impl.is_encoding = false
        return {}
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    bundle_impl, bundle_handle := add_impl(&device_impl.render_bundles, D3D11_Render_Bundle_Impl {
            base = _Render_Bundle_Impl {
                device            = impl.device,
                color_formats     = impl.color_formats,
                color_count       = impl.color_count,
                depth_stencil     = impl.depth_stencil,
                has_depth_stencil = impl.has_depth_stencil,
                sample_count      = impl.sample_count,
            },
        })
    bundle_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    bundle_impl.commands = impl.commands
    impl.commands = {}
    bundle_impl.scope = impl.scope
    impl.scope = {}
    impl.scope_moved = true
    impl.is_encoding = false
    return new_handle(Render_Bundle, impl.device, bundle_handle)
}

@(require_results)
d3d11_render_bundle_compatible_with_pass :: proc(
    pass_impl: ^D3D11_Render_Pass_Impl,
    bundle: Render_Bundle,
    loc := #caller_location,
) -> bool {
    if bundle == {} {
        gpu_report_validation_error(pass_impl.device, "render bundle is not live", loc)
        return false
    }
    bundle_impl := dhm_get_if_valid(
        &d3d11_device_get_impl(bundle.device, loc).render_bundles,
        unpack_handle(D3D11_Render_Bundle_Handle, bundle.handle),
    )
    if bundle_impl == nil {
        gpu_report_validation_error(pass_impl.device, "render bundle is not live", loc)
        return false
    }
    if bundle_impl.device != pass_impl.device {
        gpu_report_validation_error(
            pass_impl.device,
            "render bundle belongs to another device",
            loc,
        )
        return false
    }
    if bundle_impl.sample_count != pass_impl.sample_count {
        gpu_report_validation_error(
            pass_impl.device,
            "render bundle sample count does not match the render pass",
            loc,
        )
        return false
    }
    if bundle_impl.color_count != u32(len(pass_impl.color_formats)) {
        gpu_report_validation_error(
            pass_impl.device,
            "render bundle color target count does not match the render pass",
            loc,
        )
        return false
    }
    for i in 0 ..< bundle_impl.color_count {
        if bundle_impl.color_formats[i] != pass_impl.color_formats[i] {
            gpu_report_validation_error(
                pass_impl.device,
                "render bundle color target format does not match the render pass",
                loc,
            )
            return false
        }
    }
    if bundle_impl.has_depth_stencil != pass_impl.has_depth_stencil {
        gpu_report_validation_error(
            pass_impl.device,
            "render bundle depth/stencil state does not match the render pass",
            loc,
        )
        return false
    }
    if bundle_impl.has_depth_stencil {
        if bundle_impl.depth_stencil.depth_stencil_format !=
           pass_impl.depth_stencil.depth_stencil_format {
            gpu_report_validation_error(
                pass_impl.device,
                "render bundle depth/stencil format does not match the render pass",
                loc,
            )
            return false
        }
        if pass_impl.depth_stencil.depth_read_only && !bundle_impl.depth_stencil.depth_read_only {
            gpu_report_validation_error(
                pass_impl.device,
                "render bundle writes depth while the render pass attachment is read-only",
                loc,
            )
            return false
        }
        if pass_impl.depth_stencil.stencil_read_only &&
           !bundle_impl.depth_stencil.stencil_read_only {
            gpu_report_validation_error(
                pass_impl.device,
                "render bundle writes stencil while the render pass attachment is read-only",
                loc,
            )
            return false
        }
    }
    return true
}

d3d11_render_bundle_get_label :: proc(
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> string {
    return d3d11_render_bundle_get_impl(render_bundle, loc).label
}

d3d11_render_bundle_set_label :: proc(
    render_bundle: Render_Bundle,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_bundle_get_impl(render_bundle, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_render_bundle_add_ref :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    impl := d3d11_render_bundle_get_impl(render_bundle, loc)
    add_ref(impl, loc)
}

d3d11_render_bundle_release :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    if render_bundle == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(render_bundle.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.render_bundles,
        unpack_handle(D3D11_Render_Bundle_Handle, render_bundle.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        d3d11_command_allocator_release_retained(impl.device, &impl.commands, true, loc)
        command_allocator_destroy(&impl.commands, loc)
        render_bundle_scope_free(&impl.scope)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.render_bundles, impl.handle)
    }
}

d3d11_render_bundle_encoder_draw_indirect_wrapper         :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    d3d11_render_bundle_encoder_draw_indirect(
        encoder,
        indirect_buffer,
        indirect_offset,
        false,
        loc,
    )
}
d3d11_render_bundle_encoder_draw_indirect_indexed_wrapper :: proc(
    encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    d3d11_render_bundle_encoder_draw_indirect(encoder, indirect_buffer, indirect_offset, true, loc)
}
