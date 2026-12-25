#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

D3D11_Render_Pass_Handle :: distinct hm.Handle64
D3D11_DHM_Render_Passes  :: DHM_Resource(D3D11_Render_Pass_Impl, D3D11_Render_Pass_Handle)

D3D11_Render_Pass_Impl :: struct {
    using base:              _Render_Pass_Impl,
    handle:                  D3D11_Render_Pass_Handle,
    label:                   string,
    is_invalid:              bool,
    debug_group_depth:       u32,
    cmdbuf:                  ^D3D11_Command_Buffer_Impl,
    width:                   u32,
    height:                  u32,
    timestamp_writes:        Render_Pass_Timestamp_Writes,
    has_timestamp_writes:    bool,
    occlusion_query_set:     Query_Set,
    depth_texture:           Texture,
    depth_selector:          Texture_Selector,
    depth_uses:              Texture_Uses,
    active_pipeline:         Render_Pipeline,
    active_pipeline_impl:    ^D3D11_Render_Pipeline_Impl,
    active_layout_impl:      ^D3D11_Pipeline_Layout_Impl,
    bound_groups:            [MAX_BIND_GROUPS]Bind_Group,
    index_buffer:            Buffer,
    index_format:            Index_Format,
    has_index_buffer:        bool,
    index_buffer_size:       u64,
    vertex_buffers:          [MAX_VERTEX_BUFFERS]Buffer,
    vertex_offsets:          [MAX_VERTEX_BUFFERS]u64,
    vertex_sizes:            [MAX_VERTEX_BUFFERS]u64,
    has_vertex_buffer:       [MAX_VERTEX_BUFFERS]bool,
    active_occlusion_index:  u32,
    has_occlusion_query:     bool,
    occlusion_used_inline:   [16]u32,
    occlusion_used_count:    u32,
    occlusion_used_overflow: [dynamic]u32,
    active_statistics_index: u32,
    has_statistics_query:    bool,
}

d3d11_render_pass_get_impl :: #force_inline proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^D3D11_Render_Pass_Impl {
    device_impl := d3d11_device_get_impl(render_pass.device, loc)
    return get_handle_impl(&device_impl.render_passes, render_pass.handle, loc)
}

// Reports an error tied to one color attachment index, or a plain error when
// the attachment is not a color one (depth/stencil).
@(private = "file")
d3d11_report_attachment_error :: proc(
    device: Device,
    color_index: int,
    message: string,
    loc := #caller_location,
) {
    if color_index >= 0 {
        gpu_report_color_attachment_error(device, color_index, message, loc)
    } else {
        gpu_report_validation_error(device, message, loc)
    }
}

@(require_results)
d3d11_render_pass_descriptor_validate :: proc(
    device: Device,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> bool {
    valid := true

    view_valid :: proc(
        device: Device,
        view: Texture_View,
        color_index: int,
        loc := #caller_location,
    ) -> bool {
        if view == {} {
            d3d11_report_attachment_error(
                device,
                color_index,
                "attachment view is not a live view",
                loc,
            )
            return false
        }
        view_device := d3d11_device_get_impl(view.device, loc)
        view_impl := dhm_get_if_valid(
            &view_device.texture_views,
            unpack_handle(D3D11_Texture_View_Handle, view.handle),
        )
        if view_impl == nil {
            d3d11_report_attachment_error(
                device,
                color_index,
                "attachment view is not a live view",
                loc,
            )
            return false
        }
        if view_impl.device != device {
            d3d11_report_attachment_error(
                device,
                color_index,
                "attachment view belongs to another device",
                loc,
            )
            return false
        }
        if d3d11_texture_get_impl(view_impl.texture, loc).destroyed {
            d3d11_report_attachment_error(
                device,
                color_index,
                "attachment texture has been destroyed",
                loc,
            )
            return false
        }
        if .Render_Attachment not_in view_impl.public_usage {
            d3d11_report_attachment_error(
                device,
                color_index,
                "attachment view is missing the [Render_Attachment] usage",
                loc,
            )
            return false
        }
        features, ok := device_describe_format_features(device, view_impl.format, loc)
        if !ok || .Render_Attachment not_in features.allowed_usages {
            d3d11_report_attachment_error(
                device,
                color_index,
                "attachment format cannot be used as a render attachment",
                loc,
            )
            return false
        }
        return true
    }

    for color, color_index in descriptor.color_attachments {
        valid &= view_valid(device, color.view, color_index, loc)
        if color.resolve_target != {} {
            valid &= view_valid(device, color.resolve_target, color_index, loc)
        }
    }
    if descriptor.depth_stencil_attachment != nil {
        valid &= view_valid(device, descriptor.depth_stencil_attachment.view, -1, loc)
    }

    if descriptor.occlusion_query_set != {} {
        set_impl, ok := d3d11_lookup_query_set(
            device,
            descriptor.occlusion_query_set,
            .Occlusion,
            loc,
        )
        _ = set_impl
        valid &= ok
    }
    if descriptor.timestamp_writes != nil {
        valid &= d3d11_validate_timestamp_writes(device, descriptor.timestamp_writes^, loc)
    }

    if len(descriptor.color_attachments) == 0 && descriptor.depth_stencil_attachment == nil {
        gpu_report_validation_error(device, "render pass has no attachments", loc)
        return false
    }

    limits := _device_get_internal_impl(device, loc).limits
    valid &= gpu_validate(
        device,
        u32(len(descriptor.color_attachments)) <= limits.max_color_attachments,
        "render pass declares too many color attachments",
        loc,
    )

    width, height: u32
    have_size := false
    color_samples: u32
    color_attachment_bytes: u32

    for color, color_index in descriptor.color_attachments {
        view_impl := d3d11_texture_view_get_impl(color.view, loc)
        texture_impl := d3d11_texture_get_impl(view_impl.texture, loc)
        if texture_impl.destroyed {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "color attachment texture has been destroyed",
                loc,
            )
            valid = false
        }
        if .Transient_Attachment in texture_impl.desc_impl.desc.usage &&
           (color.ops.load != .Clear || color.ops.store != .Discard) {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "a transient color attachment must clear on load and discard on store",
                loc,
            )
            valid = false
        }
        alignment := texture_format_target_component_alignment(view_impl.format, loc)
        cost := texture_format_target_pixel_byte_cost(view_impl.format, loc)
        if alignment > 0 {
            color_attachment_bytes =
                (color_attachment_bytes + alignment - 1) / alignment * alignment + cost
        }
        if texture_format_is_depth_stencil_format(view_impl.format) {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "depth/stencil format cannot be a color attachment",
                loc,
            )
            valid = false
        }
        if view_impl.selector.mip_count != 1 {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "color attachment view must cover one mip level",
                loc,
            )
            valid = false
        }
        if view_impl.selector.layer_count != 1 {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "color attachment view must cover one array layer",
                loc,
            )
            valid = false
        }
        attachment_width := max(
            u32(1),
            texture_impl.desc.size.width >> view_impl.selector.mip_start,
        )
        attachment_height := max(
            u32(1),
            texture_impl.desc.size.height >> view_impl.selector.mip_start,
        )
        if !have_size {
            width, height, have_size = attachment_width, attachment_height, true
        } else if attachment_width != width || attachment_height != height {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "render pass attachments must have the same size",
                loc,
            )
            valid = false
        }
        if color_samples == 0 {
            color_samples = texture_impl.desc.sample_count
        } else if texture_impl.desc.sample_count != color_samples {
            gpu_report_color_attachment_error(
                device,
                color_index,
                "render pass color attachments must have the same sample count",
                loc,
            )
            valid = false
        }
        if color.resolve_target != {} {
            resolve_impl := d3d11_texture_view_get_impl(color.resolve_target, loc)
            resolve_texture := d3d11_texture_get_impl(resolve_impl.texture, loc)
            if resolve_texture.destroyed {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target texture has been destroyed",
                    loc,
                )
                valid = false
            }
            if texture_impl.desc.sample_count == 1 {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "a single-sampled attachment cannot have a resolve target",
                    loc,
                )
                valid = false
            }
            if resolve_texture.desc.sample_count != 1 {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target must be single-sampled",
                    loc,
                )
                valid = false
            }
            if resolve_impl.selector.mip_count != 1 || resolve_impl.selector.layer_count != 1 {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target must cover one mip level and one layer",
                    loc,
                )
                valid = false
            }
            resolve_width := max(
                u32(1),
                resolve_texture.desc.size.width >> resolve_impl.selector.mip_start,
            )
            resolve_height := max(
                u32(1),
                resolve_texture.desc.size.height >> resolve_impl.selector.mip_start,
            )
            if resolve_width != attachment_width || resolve_height != attachment_height {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target must match the attachment size",
                    loc,
                )
                valid = false
            }
            if resolve_impl.format != view_impl.format {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target format must match the attachment format",
                    loc,
                )
                valid = false
            }
            if .Render_Attachment not_in resolve_texture.desc_impl.desc.usage {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target requires the [Render_Attachment] usage",
                    loc,
                )
                valid = false
            }
            if .Transient_Attachment in resolve_texture.desc_impl.desc.usage {
                gpu_report_color_attachment_error(
                    device,
                    color_index,
                    "resolve target cannot have the [Transient_Attachment] usage",
                    loc,
                )
                valid = false
            }
        }
    }

    valid &= gpu_validate(
        device,
        color_attachment_bytes <= limits.max_color_attachment_bytes_per_sample,
        "render pass color attachments exceed the bytes-per-sample budget",
        loc,
    )

    if descriptor.depth_stencil_attachment != nil {
        ds := descriptor.depth_stencil_attachment^
        view_impl := d3d11_texture_view_get_impl(ds.view, loc)
        texture_impl := d3d11_texture_get_impl(view_impl.texture, loc)
        if texture_impl.destroyed {
            gpu_report_validation_error(
                device,
                "depth/stencil attachment texture has been destroyed",
                loc,
            )
            valid = false
        }
        if .Transient_Attachment in texture_impl.desc_impl.desc.usage {
            aspects := texture_format_aspects_from(view_impl.format)
            if .Depth in aspects &&
               (ds.depth_ops.load != .Clear || ds.depth_ops.store != .Discard) {
                gpu_report_validation_error(
                    device,
                    "a transient depth attachment must clear and discard",
                    loc,
                )
                valid = false
            }
            if .Stencil in aspects &&
               (ds.stencil_ops.load != .Clear || ds.stencil_ops.store != .Discard) {
                gpu_report_validation_error(
                    device,
                    "a transient stencil attachment must clear and discard",
                    loc,
                )
                valid = false
            }
        }
        if !texture_format_is_depth_stencil_format(view_impl.format) {
            gpu_report_validation_error(
                device,
                "depth/stencil attachment must use a depth/stencil format",
                loc,
            )
            valid = false
        }
        if view_impl.selector.mip_count != 1 {
            gpu_report_validation_error(
                device,
                "depth/stencil attachment view must cover one mip level",
                loc,
            )
            valid = false
        }
        if view_impl.selector.layer_count != 1 {
            gpu_report_validation_error(
                device,
                "depth/stencil attachment view must cover one array layer",
                loc,
            )
            valid = false
        }
        depth_width := max(u32(1), texture_impl.desc.size.width >> view_impl.selector.mip_start)
        depth_height := max(u32(1), texture_impl.desc.size.height >> view_impl.selector.mip_start)
        if have_size && (depth_width != width || depth_height != height) {
            gpu_report_validation_error(
                device,
                "depth/stencil attachment must match the color attachment size",
                loc,
            )
            valid = false
        }
        if have_size && color_samples != 0 && texture_impl.desc.sample_count != color_samples {
            gpu_report_validation_error(
                device,
                "depth/stencil attachment sample count must match the color attachments",
                loc,
            )
            valid = false
        }
        aspects := texture_format_aspects_from(view_impl.format)
        if .Depth in aspects {
            if ds.depth_read_only {
                if ds.depth_ops.load != .Undefined || ds.depth_ops.store != .Undefined {
                    gpu_report_validation_error(
                        device,
                        "a read-only depth aspect cannot carry depth ops",
                        loc,
                    )
                    valid = false
                }
            } else {
                if ds.depth_ops.load == .Undefined || ds.depth_ops.store == .Undefined {
                    gpu_report_validation_error(
                        device,
                        "depth load and store ops are required for a writable depth aspect",
                        loc,
                    )
                    valid = false
                }
                if ds.depth_ops.load == .Clear &&
                   !(ds.depth_ops.clear_value >= 0 && ds.depth_ops.clear_value <= 1) {
                    gpu_report_validation_error(
                        device,
                        "depth clear value must be between 0 and 1",
                        loc,
                    )
                    valid = false
                }
            }
        }
        if .Stencil in aspects {
            if ds.stencil_read_only {
                if ds.stencil_ops.load != .Undefined || ds.stencil_ops.store != .Undefined {
                    gpu_report_validation_error(
                        device,
                        "a read-only stencil aspect cannot carry stencil ops",
                        loc,
                    )
                    valid = false
                }
            } else if ds.stencil_ops.load == .Undefined || ds.stencil_ops.store == .Undefined {
                gpu_report_validation_error(
                    device,
                    "stencil load and store ops are required for a writable stencil aspect",
                    loc,
                )
                valid = false
            }
        }
    }

    return valid
}

@(require_results)
d3d11_render_pass_timestamp_index_ok :: proc(
    device: Device,
    writes: Render_Pass_Timestamp_Writes,
    loc := #caller_location,
) -> bool {
    return d3d11_validate_timestamp_writes(device, writes, loc)
}

d3d11_usage_add_view :: proc(
    scope: ^Usage_Scope,
    device: Device,
    view: Texture_View,
    uses: Texture_Uses,
    loc := #caller_location,
) -> bool {
    if view == {} {
        return true
    }
    view_impl := d3d11_texture_view_get_impl(view, loc)
    tex_impl := d3d11_texture_get_impl(view_impl.texture, loc)
    conflict: Usage_Conflict
    if !usage_scope_add_texture(
        scope,
        d3d11_texture_tracked(view_impl.texture, tex_impl),
        view_impl.selector,
        uses,
        &conflict,
    ) {
        gpu_report_validation_error(
            device,
            "conflicting buffer or texture usages in a render pass",
            loc,
        )
        return false
    }
    return true
}

d3d11_usage_add_buffer :: proc(
    scope: ^Usage_Scope,
    device: Device,
    buffer_impl: ^D3D11_Buffer_Impl,
    buffer: Buffer,
    uses: Buffer_Uses,
    loc := #caller_location,
) -> bool {
    conflict: Usage_Conflict
    if !usage_scope_add_buffer(scope, buffer_impl.tracker_index, buffer, uses, &conflict) {
        gpu_report_validation_error(
            device,
            "conflicting buffer or texture usages in a render pass",
            loc,
        )
        return false
    }
    return true
}

d3d11_render_pass_begin_impl :: proc(
    encoder_impl: ^D3D11_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    desc: _Render_Pass_Descriptor_Impl,
    label: string,
    loc := #caller_location,
) -> Render_Pass {
    device_impl := d3d11_device_get_impl(encoder_impl.device, loc)
    pass_impl, pass_handle := add_impl(&device_impl.render_passes, D3D11_Render_Pass_Impl {
            base = _Render_Pass_Impl {
                device            = encoder_impl.device,
                encoder           = command_encoder,
                color_formats     = desc.color_formats,
                depth_stencil     = desc.depth_stencil,
                has_depth_stencil = desc.has_depth_stencil,
                sample_count      = desc.sample_count,
                is_rendering      = true,
            },
            cmdbuf = encoder_impl.cmdbuf,
            width = desc.width,
            height = desc.height,
            occlusion_query_set = desc.occlusion_query_set,
        })
    pass_impl.occlusion_used_overflow.allocator = device_impl.allocator
    pass_impl.label = strings.clone(label, device_impl.allocator)
    {
        scope := &encoder_impl.cmdbuf.pass_scope
        attached: [MAX_COLOR_ATTACHMENTS * 2 + 1]Texture_View
        attached_count := 0
        check_duplicate :: proc(
            device: Device,
            attached: []Texture_View,
            view: Texture_View,
            loc := #caller_location,
        ) {
            view_impl := d3d11_texture_view_get_impl(view, loc)
            for prev in attached {
                prev_impl := d3d11_texture_view_get_impl(prev, loc)
                if prev_impl.texture == view_impl.texture &&
                   texture_selector_overlaps(prev_impl.selector, view_impl.selector) {
                    gpu_report_validation_error(
                        device,
                        "one texture subresource is attached more than once",
                        loc,
                    )
                    return
                }
            }
        }
        add_attached    :: proc(attached: []Texture_View, count: ^int, view: Texture_View) {
            if count^ < len(attached) {
                attached[count^] = view
                count^ += 1
            }
        }
        for color in desc.color_attachments {
            check_duplicate(encoder_impl.device, attached[:attached_count], color.view, loc)
            d3d11_usage_add_view(scope, encoder_impl.device, color.view, {.Color_Target}, loc)
            add_attached(attached[:], &attached_count, color.view)
            if color.resolve_target != {} {
                check_duplicate(
                    encoder_impl.device,
                    attached[:attached_count],
                    color.resolve_target,
                    loc,
                )
                d3d11_usage_add_view(
                    scope,
                    encoder_impl.device,
                    color.resolve_target,
                    {.Color_Target},
                    loc,
                )
                add_attached(attached[:], &attached_count, color.resolve_target)
            }
        }
        if ds, has_ds := desc.depth_stencil_attachment.?; has_ds {
            check_duplicate(encoder_impl.device, attached[:attached_count], ds.view, loc)
            ds_view_impl := d3d11_texture_view_get_impl(ds.view, loc)
            pass_impl.depth_texture = ds_view_impl.texture
            pass_impl.depth_selector = ds_view_impl.selector
            pass_impl.depth_uses = desc.ds_uses
            d3d11_usage_add_view(scope, encoder_impl.device, ds.view, desc.ds_uses, loc)
        }
    }
    if timestamp_writes, has_timestamps := desc.timestamp_writes.?; has_timestamps {
        pass_impl.timestamp_writes = timestamp_writes
        pass_impl.has_timestamp_writes = true
        if timestamp_writes.beginning_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
            cmd := command_allocator_allocate(&pass_impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
            cmd.query_set = timestamp_writes.query_set
            cmd.query_index = timestamp_writes.beginning_of_pass_write_index
        }
    }
    encoder_impl.is_rendering = true
    return new_handle(Render_Pass, encoder_impl.device, pass_handle)
}

@(require_results)
d3d11_command_encoder_fail_render_pass :: proc(
    impl: ^D3D11_Command_Encoder_Impl,
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> Render_Pass {
    impl.invalid = true
    device_impl := d3d11_device_get_impl(impl.device, loc)
    pass_impl, pass_handle := add_impl(&device_impl.render_passes, D3D11_Render_Pass_Impl {
        base = _Render_Pass_Impl{device = impl.device, encoder = command_encoder},
        is_invalid = true,
        cmdbuf = impl.cmdbuf,
    })
    _ = pass_impl
    return new_handle(Render_Pass, impl.device, pass_handle)
}

@(require_results)
d3d11_render_pass_check_open :: proc(
    impl: ^D3D11_Render_Pass_Impl,
    loc := #caller_location,
) -> bool {
    if !impl.is_rendering || impl.is_invalid {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return false
    }
    return true
}

d3d11_render_pass_set_pipeline :: proc(
    render_pass: Render_Pass,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if pipeline == {} {
        gpu_report_validation_error(impl.device, "render pipeline is not live", loc)
        return
    }
    pipeline_impl := dhm_get_if_valid(
        &d3d11_device_get_impl(pipeline.device, loc).render_pipelines,
        unpack_handle(D3D11_Render_Pipeline_Handle, pipeline.handle),
    )
    if pipeline_impl == nil {
        gpu_report_validation_error(impl.device, "render pipeline is not live", loc)
        return
    }
    if pipeline_impl.device != impl.device {
        gpu_report_validation_error(impl.device, "render pipeline belongs to another device", loc)
        return
    }
    d3d11_render_pipeline_add_ref(pipeline, loc)
    impl.active_pipeline = pipeline
    impl.active_pipeline_impl = pipeline_impl
    impl.active_layout_impl = pipeline_impl.layout_impl
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Render_Pipeline_Cmd, loc)
    cmd.pipeline = pipeline
}

d3d11_render_pass_set_bind_group :: proc(
    render_pass: Render_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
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
        return
    }
    if group_impl != nil {
        if impl.depth_texture != {} {
            for _, entry in group_impl.entries {
                if entry.kind != .Texture_View {
                    continue
                }
                view_impl := entry.texture_view_impl
                if view_impl.texture != impl.depth_texture ||
                   !texture_selector_overlaps(view_impl.selector, impl.depth_selector) {
                    continue
                }
                view_depth := view_impl.aspect == .All || view_impl.aspect == .Depth_Only
                view_stencil := view_impl.aspect == .All || view_impl.aspect == .Stencil_Only
                if (.Depth_Write in impl.depth_uses && view_depth) ||
                   (.Stencil_Write in impl.depth_uses && view_stencil) {
                    gpu_report_validation_error(
                        impl.device,
                        "a written depth/stencil aspect is bound in this render pass",
                        loc,
                    )
                    return
                }
            }
        }
        conflict: Usage_Conflict
        if !usage_scope_merge_bind_group(&impl.cmdbuf.pass_scope, &group_impl.used, &conflict) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages in a render pass",
                loc,
            )
            return
        }
    }
    if group != {} {
        d3d11_bind_group_add_ref(group, loc)
    }
    if group_index < MAX_BIND_GROUPS {
        impl.bound_groups[group_index] = group
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Bind_Group_Cmd, loc)
    cmd.index = group_index
    cmd.bind_group = group
    cmd.dynamic_offsets = d3d11_cmdbuf_dup_u32(impl.cmdbuf, dynamic_offsets)
}

d3d11_render_pass_set_vertex_buffer :: proc(
    render_pass: Render_Pass,
    slot: u32,
    buffer: Buffer,
    offset: u64 = 0,
    size: u64 = WHOLE_SIZE,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if slot >= MAX_VERTEX_BUFFERS ||
       slot >= _device_get_internal_impl(impl.device, loc).limits.max_vertex_buffers {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer slot exceeds the vertex buffer limit",
            loc,
        )
        return
    }
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        return
    }
    if .Vertex not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer is missing the [Vertex] usage",
            loc,
        )
        return
    }
    if offset % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer offset must be a multiple of 4",
            loc,
        )
        return
    }
    visible := buffer_impl.visible_size
    resolved_size := visible - offset
    if offset > visible {
        gpu_report_validation_error(
            impl.device,
            "vertex buffer offset exceeds the buffer size",
            loc,
        )
        return
    }
    if size != WHOLE_SIZE {
        if size > visible - offset {
            gpu_report_validation_error(
                impl.device,
                "vertex buffer range exceeds the buffer size",
                loc,
            )
            return
        }
        resolved_size = size
    }
    if !d3d11_usage_add_buffer(
        &impl.cmdbuf.pass_scope,
        impl.device,
        buffer_impl,
        buffer,
        {.Vertex},
        loc,
    ) {
        return
    }
    d3d11_buffer_add_ref(buffer, loc)
    impl.vertex_buffers[slot] = buffer
    impl.vertex_offsets[slot] = offset
    impl.vertex_sizes[slot] = resolved_size
    impl.has_vertex_buffer[slot] = true
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Vertex_Buffer_Cmd, loc)
    cmd.slot = slot
    cmd.buffer = buffer
    cmd.offset = offset
    cmd.size = resolved_size
}

d3d11_render_pass_set_index_buffer :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if format != .Uint16 && format != .Uint32 {
        gpu_report_validation_error(impl.device, "index format must be Uint16 or Uint32", loc)
        return
    }
    buffer_impl, ok := d3d11_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        return
    }
    if .Index not_in buffer_impl.public_usage {
        gpu_report_validation_error(impl.device, "index buffer is missing the [Index] usage", loc)
        return
    }
    index_size := u64(format == .Uint16 ? 2 : 4)
    if offset % index_size != 0 {
        gpu_report_validation_error(impl.device, "index buffer offset is misaligned", loc)
        return
    }
    visible := buffer_impl.visible_size
    if offset > visible {
        gpu_report_validation_error(
            impl.device,
            "index buffer offset exceeds the buffer size",
            loc,
        )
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
            return
        }
        resolved_size = size
    }
    if !d3d11_usage_add_buffer(
        &impl.cmdbuf.pass_scope,
        impl.device,
        buffer_impl,
        buffer,
        {.Index},
        loc,
    ) {
        return
    }
    d3d11_buffer_add_ref(buffer, loc)
    impl.index_buffer = buffer
    impl.index_format = format
    impl.has_index_buffer = true
    impl.index_buffer_size = resolved_size
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Index_Buffer_Cmd, loc)
    cmd.buffer = buffer
    cmd.index_format = format
    cmd.offset = offset
    cmd.size = resolved_size
}

d3d11_render_pass_set_viewport :: proc(
    render_pass: Render_Pass,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    valid := true
    if width < 0 || height < 0 {
        gpu_report_validation_error(
            impl.device,
            "viewport width and height must be non-negative",
            loc,
        )
        valid = false
    }
    if min_depth < 0 || min_depth > 1 || max_depth < 0 || max_depth > 1 || min_depth > max_depth {
        gpu_report_validation_error(impl.device, "viewport depth range is invalid", loc)
        valid = false
    }
    if valid {
        limits := _device_get_internal_impl(impl.device, loc).limits
        bound := f32(limits.max_texture_dimension_2d)
        if x < -2 * bound ||
           y < -2 * bound ||
           width > bound ||
           height > bound ||
           x + width > 2 * bound - 1 ||
           y + height > 2 * bound - 1 {
            gpu_report_validation_error(
                impl.device,
                "viewport rectangle is outside the allowed bounds",
                loc,
            )
            valid = false
        }
    }
    if !valid {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Viewport_Cmd, loc)
    cmd.x = x
    cmd.y = y
    cmd.width = width
    cmd.height = height
    cmd.min_depth = min_depth
    cmd.max_depth = max_depth
}

d3d11_render_pass_set_scissor_rect :: proc(
    render_pass: Render_Pass,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if u64(x) + u64(width) > u64(impl.width) || u64(y) + u64(height) > u64(impl.height) {
        gpu_report_validation_error(
            impl.device,
            "scissor rectangle is outside the attachment",
            loc,
        )
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Scissor_Cmd, loc)
    cmd.x = x
    cmd.y = y
    cmd.width = width
    cmd.height = height
}

d3d11_render_pass_set_blend_constant :: proc(
    render_pass: Render_Pass,
    color: Color,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Blend_Constant_Cmd, loc)
    cmd.color = color
}

d3d11_render_pass_set_stencil_reference :: proc(
    render_pass: Render_Pass,
    reference: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Stencil_Reference_Cmd, loc)
    cmd.reference = reference
}

d3d11_render_pass_set_immediates :: proc(
    render_pass: Render_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if impl.active_pipeline == {} || impl.active_layout_impl == nil {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        return
    }
    if offset % 4 != 0 || size % 4 != 0 {
        gpu_report_validation_error(impl.device, "immediate data must be 4-byte aligned", loc)
        return
    }
    if u64(offset) + u64(size) > u64(impl.active_layout_impl.immediate_size) {
        gpu_report_validation_error(
            impl.device,
            "immediate data exceeds the pipeline layout size",
            loc,
        )
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Set_Immediate_Cmd, loc)
    cmd.offset = offset
    if size > 0 && data != nil {
        src := cast([^]u8)data
        cmd.data = d3d11_cmdbuf_dup_bytes(impl.cmdbuf, src[:size])
    }
}

@(require_results)
d3d11_render_pass_validate_draw_state :: proc(
    impl: ^D3D11_Render_Pass_Impl,
    indexed: bool,
    loc := #caller_location,
) -> (
    pipeline: ^D3D11_Render_Pipeline_Impl,
    ok: bool,
) {
    if impl.active_pipeline == {} || impl.active_pipeline_impl == nil {
        gpu_report_validation_error(impl.device, "no render pipeline is set", loc)
        return nil, false
    }
    pipeline = impl.active_pipeline_impl
    if pipeline.sample_count != impl.sample_count {
        gpu_report_validation_error(
            impl.device,
            "pipeline sample count does not match the render pass",
            loc,
        )
        return pipeline, false
    }
    if pipeline.color_count != u32(len(impl.color_formats)) {
        gpu_report_validation_error(
            impl.device,
            "pipeline color target count does not match the render pass",
            loc,
        )
        return pipeline, false
    }
    for i in 0 ..< pipeline.color_count {
        if pipeline.color_formats[i] != impl.color_formats[i] {
            gpu_report_validation_error(
                impl.device,
                "pipeline color target format does not match the render pass",
                loc,
            )
            return pipeline, false
        }
    }
    if pipeline.has_depth_stencil != impl.has_depth_stencil {
        gpu_report_validation_error(
            impl.device,
            "pipeline depth/stencil compatibility does not match the render pass",
            loc,
        )
        return pipeline, false
    }
    if pipeline.has_depth_stencil &&
       pipeline.depth_format != impl.depth_stencil.depth_stencil_format {
        gpu_report_validation_error(
            impl.device,
            "pipeline depth/stencil format does not match the render pass",
            loc,
        )
        return pipeline, false
    }
    if pipeline.has_depth_stencil && impl.has_depth_stencil {
        if impl.depth_stencil.depth_read_only && pipeline.depth_write_enabled {
            gpu_report_validation_error(
                impl.device,
                "pipeline writes depth while the attachment is read-only",
                loc,
            )
            return pipeline, false
        }
        if impl.depth_stencil.stencil_read_only && pipeline.stencil_write_enabled {
            gpu_report_validation_error(
                impl.device,
                "pipeline writes stencil while the attachment is read-only",
                loc,
            )
            return pipeline, false
        }
    }
    if indexed {
        if !impl.has_index_buffer {
            gpu_report_validation_error(impl.device, "no index buffer is set", loc)
            return pipeline, false
        }
    }
    for slot in 0 ..< MAX_VERTEX_BUFFERS {
        if (pipeline.vertex_mask & (1 << u32(slot))) == 0 {
            continue
        }
        if !impl.has_vertex_buffer[slot] {
            gpu_report_validation_error(impl.device, "vertex buffer is not set", loc)
            return pipeline, false
        }
    }
    if pipeline.layout_impl != nil {
        if !d3d11_pipeline_bind_groups_validate(
            pipeline.device,
            pipeline.layout_impl,
            impl.bound_groups,
            loc,
        ) {
            return pipeline, false
        }
    }
    return pipeline, true
}

@(require_results)
d3d11_vertex_range_fits :: proc "contextless" (stride, last, count, bound_size: u64) -> bool {
    if count == 0 {
        return true
    }
    return stride * (count - 1) + last <= bound_size
}

@(require_results)
d3d11_render_pass_vertex_ranges_ok :: proc(
    impl: ^D3D11_Render_Pass_Impl,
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
            return false
        }
    }
    return true
}

d3d11_render_pass_draw :: proc(
    render_pass: Render_Pass,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    pipeline, ok := d3d11_render_pass_validate_draw_state(impl, false, loc)
    if !ok {
        return
    }
    if !d3d11_render_pass_vertex_ranges_ok(
        impl,
        pipeline,
        first_vertex,
        vertex_count,
        first_instance,
        instance_count,
        true,
        loc,
    ) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Cmd, loc)
    cmd.vertex_count = vertex_count
    cmd.instance_count = instance_count
    cmd.first_vertex = first_vertex
    cmd.first_instance = first_instance
}

d3d11_render_pass_draw_indexed :: proc(
    render_pass: Render_Pass,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    pipeline, ok := d3d11_render_pass_validate_draw_state(impl, true, loc)
    if !ok {
        return
    }
    if !d3d11_render_pass_vertex_ranges_ok(
        impl,
        pipeline,
        0,
        0,
        first_instance,
        instance_count,
        false,
        loc,
    ) {
        return
    }
    if pipeline.topology == .Triangle_Strip || pipeline.topology == .Line_Strip {
        if pipeline.strip_index_format == .Undefined ||
           pipeline.strip_index_format != impl.index_format {
            gpu_report_validation_error(
                impl.device,
                "index format does not match the pipeline strip index format",
                loc,
            )
            return
        }
    }
    index_size := u64(2 if impl.index_format == .Uint16 else 4)
    available := impl.index_buffer_size / index_size
    if u64(index_count) + u64(first_index) > available {
        gpu_report_validation_error(impl.device, "drawIndexed index range is out of bounds", loc)
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Indexed_Cmd, loc)
    cmd.index_count = index_count
    cmd.instance_count = instance_count
    cmd.first_index = first_index
    cmd.base_vertex = base_vertex
    cmd.first_instance = first_instance
}

@(require_results)
d3d11_render_pass_validate_indirect :: proc(
    impl: ^D3D11_Render_Pass_Impl,
    buffer: Buffer,
    offset: u64,
    arg_size: u64,
    indexed: bool,
    loc := #caller_location,
) -> bool {
    pipeline, state_ok := d3d11_render_pass_validate_draw_state(impl, false, loc)
    if !state_ok {
        return false
    }
    if indexed &&
       impl.has_index_buffer &&
       (pipeline.topology == .Triangle_Strip || pipeline.topology == .Line_Strip) {
        if pipeline.strip_index_format == .Undefined ||
           pipeline.strip_index_format != impl.index_format {
            gpu_report_validation_error(
                impl.device,
                "index format does not match the pipeline strip index format",
                loc,
            )
            return false
        }
    }
    buffer_impl, buffer_ok := d3d11_lookup_buffer(impl.device, buffer, loc)
    if !buffer_ok {
        return false
    }
    if .Indirect not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "indirect buffer is missing the [Indirect] usage",
            loc,
        )
        return false
    }
    if offset % 4 != 0 {
        gpu_report_validation_error(impl.device, "indirect offset must be a multiple of 4", loc)
        return false
    }
    if offset > buffer_impl.visible_size || arg_size > buffer_impl.visible_size - offset {
        gpu_report_validation_error(
            impl.device,
            "indirect buffer range exceeds the buffer size",
            loc,
        )
        return false
    }
    return true
}

d3d11_render_pass_draw_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if !d3d11_render_pass_validate_indirect(
        impl,
        indirect_buffer,
        indirect_offset,
        16,
        false,
        loc,
    ) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.count = 1
    cmd.family = .Draw
}

d3d11_render_pass_draw_indexed_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if !d3d11_render_pass_validate_indirect(
        impl,
        indirect_buffer,
        indirect_offset,
        20,
        true,
        loc,
    ) {
        return
    }
    pipeline := impl.active_pipeline_impl
    if pipeline.strip_index_format != .Undefined &&
       pipeline.strip_index_format != impl.index_format {
        gpu_report_validation_error(
            impl.device,
            "index format does not match the pipeline strip index format",
            loc,
        )
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Indirect_Cmd, loc)
    cmd.buffer = indirect_buffer
    cmd.offset = indirect_offset
    cmd.count = 1
    cmd.family = .Draw_Indexed
}

d3d11_render_pass_multi_draw_indirect :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    indexed: bool,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if count == 0 {
        return
    }
    arg_size := u64(indexed ? 20 : 16)
    if !d3d11_render_pass_validate_indirect(
        impl,
        buffer,
        offset,
        arg_size * u64(count),
        indexed,
        loc,
    ) {
        return
    }
    if indexed {
        pipeline := impl.active_pipeline_impl
        if pipeline.strip_index_format != .Undefined &&
           pipeline.strip_index_format != impl.index_format {
            gpu_report_validation_error(
                impl.device,
                "index format does not match the pipeline strip index format",
                loc,
            )
            return
        }
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Draw_Indirect_Cmd, loc)
    cmd.buffer = buffer
    cmd.offset = offset
    cmd.count = count
    cmd.family = indexed ? .Draw_Indexed : .Draw
}

d3d11_render_pass_multi_draw_indirect_count :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    indexed: bool,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if !device_has_feature(impl.device, .Multi_Draw_Indirect_Count) {
        gpu_report_validation_error(
            impl.device,
            "multi-draw indirect count requires the Multi_Draw_Indirect_Count feature",
            loc,
        )
        return
    }
    arg_size := u64(indexed ? 20 : 16)
    if max_count > 0 &&
       !d3d11_render_pass_validate_indirect(
               impl,
               buffer,
               offset,
               arg_size * u64(max_count),
               indexed,
               loc,
           ) {
        return
    }
    count_impl, count_ok := d3d11_lookup_buffer(impl.device, count_buffer, loc)
    if !count_ok {
        return
    }
    if .Indirect not_in count_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "count buffer is missing the [Indirect] usage",
            loc,
        )
        return
    }
    if count_buffer_offset % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "count buffer offset must be a multiple of 4",
            loc,
        )
        return
    }
    if count_buffer_offset > count_impl.visible_size ||
       4 > count_impl.visible_size - count_buffer_offset {
        gpu_report_validation_error(impl.device, "count buffer range exceeds the buffer size", loc)
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Multi_Draw_Indirect_Count_Cmd, loc)
    cmd.buffer = buffer
    cmd.offset = offset
    cmd.count_buffer = count_buffer
    cmd.count_buffer_offset = count_buffer_offset
    cmd.max_count = max_count
    cmd.family = indexed ? .Draw_Indexed : .Draw
}

d3d11_render_pass_write_timestamp :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    set_impl, ok := d3d11_lookup_query_set(impl.device, query_set, .Timestamp, loc)
    if !ok {
        return
    }
    if query_index >= set_impl.count {
        gpu_report_validation_error(impl.device, "timestamp query index is out of range", loc)
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
    cmd.query_set = query_set
    cmd.query_index = query_index
}

d3d11_render_pass_begin_occlusion_query :: proc(
    render_pass: Render_Pass,
    query_index: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if impl.occlusion_query_set == {} {
        gpu_report_validation_error(impl.device, "render pass has no occlusion query set", loc)
        return
    }
    set_impl, ok := d3d11_lookup_query_set(impl.device, impl.occlusion_query_set, .Occlusion, loc)
    if !ok {
        return
    }
    if query_index >= set_impl.count {
        gpu_report_validation_error(impl.device, "occlusion query index is out of range", loc)
        return
    }
    if impl.has_occlusion_query {
        gpu_report_validation_error(impl.device, "an occlusion query is already active", loc)
        return
    }
    inline_count := min(impl.occlusion_used_count, u32(len(impl.occlusion_used_inline)))
    for i in 0 ..< inline_count {
        if impl.occlusion_used_inline[i] == query_index {
            gpu_report_validation_error(
                impl.device,
                "a query slot can only be used once per render pass",
                loc,
            )
            return
        }
    }
    for used_index in impl.occlusion_used_overflow {
        if used_index == query_index {
            gpu_report_validation_error(
                impl.device,
                "a query slot can only be used once per render pass",
                loc,
            )
            return
        }
    }
    if impl.occlusion_used_count < u32(len(impl.occlusion_used_inline)) {
        impl.occlusion_used_inline[impl.occlusion_used_count] = query_index
        impl.occlusion_used_count += 1
    } else {
        append(&impl.occlusion_used_overflow, query_index)
    }
    impl.has_occlusion_query = true
    impl.active_occlusion_index = query_index
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Begin_Occlusion_Query_Cmd, loc)
    cmd.query_index = query_index
}

d3d11_render_pass_end_occlusion_query :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if !impl.has_occlusion_query {
        gpu_report_validation_error(impl.device, "no occlusion query is active", loc)
        return
    }
    impl.has_occlusion_query = false
    _ = command_allocator_allocate(&impl.cmdbuf.commands, End_Occlusion_Query_Cmd, loc)
}

d3d11_render_pass_begin_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    set_impl, ok := d3d11_lookup_query_set(impl.device, query_set, .Pipeline_Statistics, loc)
    if !ok {
        return
    }
    if query_index >= set_impl.count {
        gpu_report_validation_error(impl.device, "query index is out of range", loc)
        return
    }
    if impl.has_statistics_query {
        gpu_report_validation_error(
            impl.device,
            "a pipeline statistics query is already active",
            loc,
        )
        return
    }
    impl.has_statistics_query = true
    impl.active_statistics_index = query_index
    cmd := command_allocator_allocate(
        &impl.cmdbuf.commands,
        Begin_Pipeline_Statistics_Query_Cmd,
        loc,
    )
    cmd.query_set = query_set
    cmd.query_index = query_index
}

d3d11_render_pass_end_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if !impl.has_statistics_query {
        gpu_report_validation_error(impl.device, "no pipeline statistics query is active", loc)
        return
    }
    impl.has_statistics_query = false
    _ = command_allocator_allocate(&impl.cmdbuf.commands, End_Pipeline_Statistics_Query_Cmd, loc)
}

d3d11_render_pass_execute_bundles :: proc(
    render_pass: Render_Pass,
    bundles: []Render_Bundle,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    for bundle in bundles {
        if !d3d11_render_bundle_compatible_with_pass(impl, bundle, loc) {
            return
        }
        bundle_impl := d3d11_render_bundle_get_impl(bundle, loc)
        conflict: Usage_Conflict
        if !usage_scope_merge_render_bundle(
            &impl.cmdbuf.pass_scope,
            &bundle_impl.scope,
            &conflict,
        ) {
            gpu_report_validation_error(
                impl.device,
                "conflicting buffer or texture usages between a render bundle and the pass",
                loc,
            )
            continue
        }
        d3d11_render_bundle_add_ref(bundle, loc)
        cmd := command_allocator_allocate(&impl.cmdbuf.commands, Execute_Bundle_Cmd, loc)
        cmd.bundle = bundle
    }
}

d3d11_render_pass_insert_debug_marker :: proc(
    render_pass: Render_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Insert_Debug_Marker_Cmd, loc)
    cmd.label = d3d11_cmdbuf_dup_string(impl.cmdbuf, marker_label)
}

d3d11_render_pass_push_debug_group :: proc(
    render_pass: Render_Pass,
    group_label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    impl.debug_group_depth += 1
    cmd := command_allocator_allocate(&impl.cmdbuf.commands, Push_Debug_Group_Cmd, loc)
    cmd.label = d3d11_cmdbuf_dup_string(impl.cmdbuf, group_label)
}

d3d11_render_pass_pop_debug_group :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !d3d11_render_pass_check_open(impl, loc) {
        return
    }
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.is_invalid = true
        return
    }
    impl.debug_group_depth -= 1
    _ = command_allocator_allocate(&impl.cmdbuf.commands, Pop_Debug_Group_Cmd, loc)
}

d3d11_render_pass_end :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    if !impl.is_rendering || impl.is_invalid {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.has_occlusion_query || impl.has_statistics_query {
        gpu_report_validation_error(impl.device, "render pass has an active query", loc)
    }
    if impl.debug_group_depth != 0 {
        gpu_report_validation_error(
            impl.device,
            "debug group stack was not popped before the pass ended",
            loc,
        )
        impl.debug_group_depth = 0
        impl.is_invalid = true
    }
    if impl.has_timestamp_writes &&
       impl.timestamp_writes.end_of_pass_write_index != QUERY_SET_INDEX_UNDEFINED {
        cmd := command_allocator_allocate(&impl.cmdbuf.commands, Write_Timestamp_Cmd, loc)
        cmd.query_set = impl.timestamp_writes.query_set
        cmd.query_index = impl.timestamp_writes.end_of_pass_write_index
    }
    _ = command_allocator_allocate(&impl.cmdbuf.commands, Render_Pass_End_Cmd, loc)
    impl.is_rendering = false
    encoder_impl := d3d11_command_encoder_get_impl(impl.encoder, loc)
    encoder_impl.is_rendering = false
    d3d11_command_buffer_fold_usage_scope(impl.cmdbuf, &impl.cmdbuf.pass_scope, loc)
}

d3d11_render_pass_get_label :: proc(render_pass: Render_Pass, loc := #caller_location) -> string {
    return d3d11_render_pass_get_impl(render_pass, loc).label
}

d3d11_render_pass_set_label :: proc(
    render_pass: Render_Pass,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_render_pass_add_ref :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := d3d11_render_pass_get_impl(render_pass, loc)
    add_ref(impl, loc)
}

d3d11_render_pass_release :: proc(render_pass: Render_Pass, loc := #caller_location) {
    if render_pass == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(render_pass.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.render_passes,
        unpack_handle(D3D11_Render_Pass_Handle, render_pass.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        if impl.is_rendering {
            encoder_impl := d3d11_command_encoder_get_impl(impl.encoder, loc)
            impl.is_rendering = false
            encoder_impl.is_rendering = false
            encoder_impl.is_encoding = false
        }
        device_impl := d3d11_device_get_impl(impl.device, loc)
        delete(impl.occlusion_used_overflow)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.render_passes, impl.handle)
    }
}

@(require_results)
d3d11_render_pass_get_internal_impl                         :: proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    return &d3d11_render_pass_get_impl(render_pass, loc).base
}
d3d11_render_pass_multi_draw_indirect_wrapper               :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    d3d11_render_pass_multi_draw_indirect(render_pass, buffer, offset, count, false, loc)
}
d3d11_render_pass_multi_draw_indirect_indexed_wrapper       :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    d3d11_render_pass_multi_draw_indirect(render_pass, buffer, offset, count, true, loc)
}
d3d11_render_pass_multi_draw_indirect_count_wrapper         :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    d3d11_render_pass_multi_draw_indirect_count(
        render_pass,
        buffer,
        offset,
        count_buffer,
        count_buffer_offset,
        max_count,
        false,
        loc,
    )
}
d3d11_render_pass_multi_draw_indirect_count_indexed_wrapper :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    d3d11_render_pass_multi_draw_indirect_count(
        render_pass,
        buffer,
        offset,
        count_buffer,
        count_buffer_offset,
        max_count,
        true,
        loc,
    )
}
