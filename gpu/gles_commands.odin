#+build js
#+vet explicit-allocators
package gpu

// Core
import gl "lib/gl"

Gles_Replay_Vertex_Buffer :: struct {
    gl_buffer: gl.Buffer,
    offset:    u64,
    size:      u64,
    bound:     bool,
}

Gles_Replay_Index_Buffer :: struct {
    gl_buffer: gl.Buffer,
    offset:    u64,
    size:      u64,
    format:    Index_Format,
    bound:     bool,
}

Gles_Replay_Resolve_Attachment :: struct {
    attachment: u32,
    dst:        Texture_View,
}

Gles_Replay_State :: struct {
    device_impl:                ^Gles_Device_Impl,
    device:                     Device,
    pipeline:                   ^Gles_Render_Pipeline_Impl,
    pass_width:                 u32,
    pass_height:                u32,
    bound_groups:               [MAX_BIND_GROUPS]^Gles_Bind_Group_Impl,
    group_offsets:              [MAX_BIND_GROUPS][]u32,
    vertex_buffers:             [MAX_VERTEX_BUFFERS]Gles_Replay_Vertex_Buffer,
    index_buffer:               Gles_Replay_Index_Buffer,
    resolve_attachments:        [MAX_COLOR_ATTACHMENTS]Gles_Replay_Resolve_Attachment,
    resolve_count:              int,
    stencil_reference:          u32,
    blend_constant:             [4]f32,
    enabled_attribs:            u32,
    occlusion_query_set:        Query_Set,
    active_occlusion_query:     gl.Query,
    has_active_occlusion_query: bool,
}

@(private = "file")
gles_replay_reset_pass_state :: proc(state: ^Gles_Replay_State) {
    state.pipeline = nil
    state.pass_width = 0
    state.pass_height = 0
    state.bound_groups = {}
    state.group_offsets = {}
    state.vertex_buffers = {}
    state.index_buffer = {}
    state.resolve_attachments = {}
    state.resolve_count = 0
    state.stencil_reference = 0
    state.blend_constant = {}
    state.enabled_attribs = 0
    state.occlusion_query_set = {}
    state.active_occlusion_query = {}
    state.has_active_occlusion_query = false
}

@(private = "file")
gles_replay_detach_attachment :: proc(fbo_target: u32, attachment: u32) {
    gl.framebuffer_texture_2d(fbo_target, attachment, gl.TEXTURE_2D, {}, 0)
    gl.framebuffer_renderbuffer(fbo_target, attachment, gl.RENDERBUFFER, {})
}

@(private = "file")
gles_replay_attach_view :: proc(
    fbo_target: u32,
    attachment: u32,
    view: Texture_View,
    depth_slice: u32 = DEPTH_SLICE_UNDEFINED,
    loc := #caller_location,
) {
    view_impl := gles_texture_view_get_impl(view, loc)
    tex_impl := gles_texture_get_impl(view_impl.texture, loc)
    if tex_impl.is_renderbuffer {
        gl.framebuffer_renderbuffer(
            fbo_target,
            attachment,
            gl.RENDERBUFFER,
            tex_impl.gl_renderbuffer,
        )
        return
    }
    mip := i32(view_impl.selector.mip_start)
    layer := view_impl.selector.layer_start
    if depth_slice != DEPTH_SLICE_UNDEFINED {
        layer += depth_slice
    }
    if view_impl.selector.layer_count > 1 {
        gl.framebuffer_texture_multiview_ovr(
            fbo_target,
            attachment,
            tex_impl.gl_texture,
            mip,
            i32(layer),
            i32(view_impl.selector.layer_count),
        )
        return
    }
    switch tex_impl.target {
    case gl.TEXTURE_2D:
        gl.framebuffer_texture_2d(fbo_target, attachment, gl.TEXTURE_2D, tex_impl.gl_texture, mip)
    case gl.TEXTURE_CUBE_MAP:
        face := gl.TEXTURE_CUBE_MAP_POSITIVE_X + (layer % 6)
        gl.framebuffer_texture_2d(fbo_target, attachment, face, tex_impl.gl_texture, mip)
    case gl.TEXTURE_2D_ARRAY, gl.TEXTURE_3D:
        gl.framebuffer_texture_layer(fbo_target, attachment, tex_impl.gl_texture, mip, i32(layer))
    case:
        gl.framebuffer_texture_2d(fbo_target, attachment, gl.TEXTURE_2D, tex_impl.gl_texture, mip)
    }
}

@(private = "file")
gles_replay_begin_pass :: proc(
    state: ^Gles_Replay_State,
    cmd: Begin_Render_Pass_Cmd,
    loc := #caller_location,
) {
    device_impl := state.device_impl
    gles_replay_reset_pass_state(state)
    state.pass_width = cmd.width
    state.pass_height = cmd.height
    state.occlusion_query_set = cmd.occlusion_query_set

    gl.bind_framebuffer(gl.FRAMEBUFFER, device_impl.draw_fbo)
    for i in 0 ..< MAX_COLOR_ATTACHMENTS {
        gles_replay_detach_attachment(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0 + u32(i))
    }
    gles_replay_detach_attachment(gl.FRAMEBUFFER, gl.DEPTH_STENCIL_ATTACHMENT)
    gles_replay_detach_attachment(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT)
    gles_replay_detach_attachment(gl.FRAMEBUFFER, gl.STENCIL_ATTACHMENT)

    color_count := len(cmd.color_attachments)
    for color, i in cmd.color_attachments {
        attachment := gl.COLOR_ATTACHMENT0 + u32(i)
        gles_replay_attach_view(gl.FRAMEBUFFER, attachment, color.view, color.depth_slice, loc)
        if color.resolve_target != {} && state.resolve_count < len(state.resolve_attachments) {
            state.resolve_attachments[state.resolve_count] = Gles_Replay_Resolve_Attachment {
                attachment = attachment,
                dst        = color.resolve_target,
            }
            state.resolve_count += 1
        }
    }
    if ds, has_ds := cmd.depth_stencil_attachment.?; has_ds {
        view_impl := gles_texture_view_get_impl(ds.view, loc)
        aspects := texture_format_aspects_from(view_impl.format)
        attachment: u32
        if .Depth in aspects && .Stencil in aspects {
            attachment = gl.DEPTH_STENCIL_ATTACHMENT
        } else if .Depth in aspects {
            attachment = gl.DEPTH_ATTACHMENT
        } else {
            attachment = gl.STENCIL_ATTACHMENT
        }
        gles_replay_attach_view(gl.FRAMEBUFFER, attachment, ds.view, DEPTH_SLICE_UNDEFINED, loc)
    }

    if color_count > 0 {
        bufs: [MAX_COLOR_ATTACHMENTS]u32
        for i in 0 ..< color_count {
            bufs[i] = gl.COLOR_ATTACHMENT0 + u32(i)
        }
        gl.draw_buffers(bufs[:color_count])
    } else {
        none := [1]u32{gl.NONE}
        gl.draw_buffers(none[:])
    }

    gl.viewport(0, 0, i32(cmd.width), i32(cmd.height))
    gl.depth_range_f32(0, 1)
    gl.enable(gl.SCISSOR_TEST)
    gl.scissor(0, 0, i32(cmd.width), i32(cmd.height))
    gl.disable(gl.BLEND)
    gl.disable(gl.DEPTH_TEST)
    gl.disable(gl.STENCIL_TEST)
    gl.disable(gl.CULL_FACE)
    gl.disable(gl.POLYGON_OFFSET_FILL)
    gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE)
    gl.color_mask(true, true, true, true)
    gl.depth_mask(true)
    gl.stencil_mask(0xFFFFFFFF)

    for color, i in cmd.color_attachments {
        if color.ops.load != .Clear {
            continue
        }
        view_impl := gles_texture_view_get_impl(color.view, loc)
        clear := color.ops.clear_value
        is_int, is_signed := gles_format_is_int_render_target(view_impl.format)
        if is_int {
            if is_signed {
                values := [4]i32{i32(clear[0]), i32(clear[1]), i32(clear[2]), i32(clear[3])}
                gl.clear_buffer_i32_slice(gl.COLOR, u32(i), values[:])
            } else {
                values := [4]u32{u32(clear[0]), u32(clear[1]), u32(clear[2]), u32(clear[3])}
                gl.clear_buffer_u32_slice(gl.COLOR, u32(i), values[:])
            }
        } else {
            values := [4]f32{f32(clear[0]), f32(clear[1]), f32(clear[2]), f32(clear[3])}
            gl.clear_buffer_f32_slice(gl.COLOR, u32(i), values[:])
        }
    }

    if ds, has_ds := cmd.depth_stencil_attachment.?; has_ds {
        view_impl := gles_texture_view_get_impl(ds.view, loc)
        aspects := texture_format_aspects_from(view_impl.format)
        depth_clear := .Depth in aspects && ds.depth_ops.load == .Clear
        stencil_clear := .Stencil in aspects && ds.stencil_ops.load == .Clear
        if depth_clear || stencil_clear {
            gl.disable(gl.SCISSOR_TEST)
            if depth_clear && stencil_clear {
                gl.depth_mask(true)
                gl.stencil_mask(0xFFFF_FFFF)
                gl.clear_depth_f32(f32(ds.depth_ops.clear_value))
                gl.clear_stencil(i32(ds.stencil_ops.clear_value))
                gl.clear(gl.DEPTH_BUFFER_BIT | gl.STENCIL_BUFFER_BIT)
            } else if depth_clear {
                gl.depth_mask(true)
                gl.clear_depth_f32(f32(ds.depth_ops.clear_value))
                gl.clear(gl.DEPTH_BUFFER_BIT)
            } else {
                gl.stencil_mask(0xFFFF_FFFF)
                gl.clear_stencil(i32(ds.stencil_ops.clear_value))
                gl.clear(gl.STENCIL_BUFFER_BIT)
            }
            gl.enable(gl.SCISSOR_TEST)
        }
    }

    gl.bind_vertex_array(device_impl.main_vao)
}

@(private = "file")
gles_replay_resolve_attachment :: proc(
    state: ^Gles_Replay_State,
    resolve: Gles_Replay_Resolve_Attachment,
    loc := #caller_location,
) {
    device_impl := state.device_impl
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.draw_fbo)
    gl.read_buffer(resolve.attachment)
    gl.bind_framebuffer(gl.DRAW_FRAMEBUFFER, device_impl.copy_fbo)
    gles_replay_detach_attachment(gl.DRAW_FRAMEBUFFER, gl.COLOR_ATTACHMENT0)
    gles_replay_attach_view(
        gl.DRAW_FRAMEBUFFER,
        gl.COLOR_ATTACHMENT0,
        resolve.dst,
        DEPTH_SLICE_UNDEFINED,
        loc,
    )
    single := [1]u32{gl.COLOR_ATTACHMENT0}
    gl.draw_buffers(single[:])
    gl.disable(gl.SCISSOR_TEST)
    gl.color_mask(true, true, true, true)
    gl.blit_framebuffer(
        0,
        0,
        i32(state.pass_width),
        i32(state.pass_height),
        0,
        0,
        i32(state.pass_width),
        i32(state.pass_height),
        gl.COLOR_BUFFER_BIT,
        gl.NEAREST,
    )
    gles_replay_detach_attachment(gl.DRAW_FRAMEBUFFER, gl.COLOR_ATTACHMENT0)
}

@(private = "file")
gles_replay_end_pass :: proc(state: ^Gles_Replay_State, loc := #caller_location) {
    if state.resolve_count > 0 {
        for i in 0 ..< state.resolve_count {
            gles_replay_resolve_attachment(state, state.resolve_attachments[i], loc)
        }
        state.resolve_count = 0
        state.resolve_attachments = {}
        gl.bind_framebuffer(gl.FRAMEBUFFER, state.device_impl.draw_fbo)
        gl.read_buffer(gl.COLOR_ATTACHMENT0)
    }
    if state.enabled_attribs != 0 {
        for bit in 0 ..< 32 {
            if state.enabled_attribs & (u32(1) << u32(bit)) != 0 {
                gl.disable_vertex_attrib_array(u32(bit))
            }
        }
        state.enabled_attribs = 0
    }
    state.pipeline = nil
    state.bound_groups = {}
    state.group_offsets = {}
}

@(private = "file")
gles_replay_apply_stencil_func :: proc(state: ^Gles_Replay_State) {
    pipeline := state.pipeline
    if pipeline == nil || !pipeline.has_stencil {
        return
    }
    s, has_s := pipeline.stencil.?
    if !has_s {
        return
    }
    reference := i32(state.stencil_reference)
    gl.stencil_func_separate(gl.FRONT, s.front.func, reference, s.front.mask_read)
    gl.stencil_func_separate(gl.BACK, s.back.func, reference, s.back.mask_read)
}

@(private = "file")
gles_replay_apply_bind_groups :: proc(state: ^Gles_Replay_State, loc := #caller_location) {
    pipeline := state.pipeline
    if pipeline == nil || pipeline.layout_impl == nil {
        return
    }
    layout := pipeline.layout_impl
    samplers: [GLES_MAX_SAMPLER_SLOTS]gl.Sampler
    for i in 0 ..< len(samplers) {
        samplers[i] = {}
    }

    for group_index in 0 ..< MAX_BIND_GROUPS {
        group_impl := state.bound_groups[group_index]
        if group_impl == nil {
            continue
        }
        offsets := state.group_offsets[group_index]
        dynamic_index := 0
        for entry in group_impl.entries {
            layout_entry, found := gles_layout_find_entry(layout, u32(group_index), entry.binding)
            if !found {
                continue
            }
            switch entry.kind {
            case .Uniform_Buffer:
                raw := entry.raw.(Gles_Raw_Buffer_Binding)
                offset := raw.offset
                if raw.is_dynamic {
                    if dynamic_index < len(offsets) {
                        offset += u64(offsets[dynamic_index])
                    }
                    dynamic_index += 1
                }
                if raw.gl_buffer != 0 && raw.size > 0 {
                    gl.bind_buffer_range(
                        gl.UNIFORM_BUFFER,
                        layout_entry.slot,
                        raw.gl_buffer,
                        i32(offset),
                        i32(raw.size),
                    )
                }
            case .Texture:
                raw := entry.raw.(Gles_Raw_Texture_Binding)
                unit := layout_entry.slot
                if unit < GLES_MAX_TEXTURE_SLOTS && raw.texture_impl != nil {
                    gl.active_texture(gl.TEXTURE0 + unit)
                    gl.bind_texture(raw.texture_impl.target, raw.texture_impl.gl_texture)
                    if state.device_impl.caps.has_stencil_texturing &&
                       raw.view_impl != nil &&
                       texture_format_is_depth_stencil_format(raw.texture_impl.desc.format) {
                        aspects := texture_format_aspects_from(raw.texture_impl.desc.format)
                        if .Depth in aspects && .Stencil in aspects {
                            mode: u32 = gl.DEPTH_COMPONENT
                            if raw.view_impl.aspect == .Stencil_Only {
                                mode = gl.STENCIL_INDEX
                            }
                            gl.tex_parameter_i32(
                                raw.texture_impl.target,
                                gl.DEPTH_STENCIL_TEXTURE_MODE,
                                i32(mode),
                            )
                        }
                    }
                }
            case .Sampler:
                raw := entry.raw.(Gles_Raw_Sampler_Binding)
                slot := layout_entry.slot
                if slot < GLES_MAX_SAMPLER_SLOTS {
                    samplers[slot] = raw.gl_sampler
                }
            }
        }
    }

    for unit in 0 ..< GLES_MAX_TEXTURE_SLOTS {
        sampler: gl.Sampler
        mapped := pipeline.sampler_map[unit]
        if mapped >= 0 && mapped < GLES_MAX_SAMPLER_SLOTS {
            sampler = samplers[mapped]
        }
        gl.bind_sampler(u32(unit), sampler)
    }
    _ = loc
}

@(private = "file")
gles_replay_apply_blend :: proc(index: u32, per_buffer: bool, blend: Maybe(Gles_Blend_Desc)) {
    if b, has_blend := blend.?; has_blend {
        if per_buffer {
            gl.enable_draw_buffer(gl.BLEND, index)
            gl.blend_equation_separate_draw_buffer(index, b.color.equation, b.alpha.equation)
            gl.blend_func_separate_draw_buffer(
                index,
                b.color.src,
                b.color.dst,
                b.alpha.src,
                b.alpha.dst,
            )
        } else {
            gl.enable(gl.BLEND)
            gl.blend_equation_separate(b.color.equation, b.alpha.equation)
            gl.blend_func_separate(b.color.src, b.color.dst, b.alpha.src, b.alpha.dst)
        }
    } else if per_buffer {
        gl.disable_draw_buffer(gl.BLEND, index)
    } else {
        gl.disable(gl.BLEND)
    }
}

@(private = "file")
gles_replay_apply_pipeline :: proc(state: ^Gles_Replay_State, loc := #caller_location) {
    pipeline := state.pipeline
    if pipeline == nil {
        return
    }
    gl.use_program(pipeline.program)

    if pipeline.has_depth {
        if d, has_d := pipeline.depth.?; has_d {
            gl.enable(gl.DEPTH_TEST)
            gl.depth_func(d.func)
            gl.depth_mask(d.mask)
        } else {
            gl.disable(gl.DEPTH_TEST)
        }
    } else {
        gl.disable(gl.DEPTH_TEST)
    }

    if pipeline.has_stencil {
        if s, has_s := pipeline.stencil.?; has_s {
            gl.enable(gl.STENCIL_TEST)
            reference := i32(state.stencil_reference)
            gl.stencil_func_separate(gl.FRONT, s.front.func, reference, s.front.mask_read)
            gl.stencil_op_separate(
                gl.FRONT,
                s.front.fail_op,
                s.front.depth_fail_op,
                s.front.pass_op,
            )
            gl.stencil_mask_separate(gl.FRONT, s.front.mask_write)
            gl.stencil_func_separate(gl.BACK, s.back.func, reference, s.back.mask_read)
            gl.stencil_op_separate(gl.BACK, s.back.fail_op, s.back.depth_fail_op, s.back.pass_op)
            gl.stencil_mask_separate(gl.BACK, s.back.mask_write)
        } else {
            gl.disable(gl.STENCIL_TEST)
        }
    } else {
        gl.disable(gl.STENCIL_TEST)
    }

    if len(pipeline.color_targets) > 0 {
        gl.blend_color(
            state.blend_constant[0],
            state.blend_constant[1],
            state.blend_constant[2],
            state.blend_constant[3],
        )
        per_buffer :=
            state.device_impl.caps.has_draw_buffers_indexed && len(pipeline.color_targets) > 1
        if per_buffer {
            for target, i in pipeline.color_targets {
                index := u32(i)
                mask := target.mask
                gl.color_mask_draw_buffer(
                    index,
                    .Red in mask,
                    .Green in mask,
                    .Blue in mask,
                    .Alpha in mask,
                )
                gles_replay_apply_blend(index, true, target.blend)
            }
        } else {
            first := pipeline.color_targets[0]
            gles_replay_apply_blend(0, false, first.blend)
            mask := first.mask
            gl.color_mask(.Red in mask, .Green in mask, .Blue in mask, .Alpha in mask)
        }
    } else {
        gl.disable(gl.BLEND)
        gl.color_mask(true, true, true, true)
    }

    if pipeline.alpha_to_coverage_enabled {
        gl.enable(gl.SAMPLE_ALPHA_TO_COVERAGE)
    } else {
        gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE)
    }

    if pipeline.primitive.cull_face != 0 {
        gl.enable(gl.CULL_FACE)
        gl.cull_face(pipeline.primitive.cull_face)
    } else {
        gl.disable(gl.CULL_FACE)
    }
    gl.front_face(pipeline.primitive.front_face)

    bias := pipeline.depth_bias
    if bias.constant != 0 || bias.slope_scale != 0 {
        gl.enable(gl.POLYGON_OFFSET_FILL)
        if bias.clamp != 0 && state.device_impl.caps.has_polygon_offset_clamp {
            gl.polygon_offset_clamp(bias.slope_scale, f32(bias.constant), bias.clamp)
        } else {
            gl.polygon_offset(bias.slope_scale, f32(bias.constant))
        }
    } else {
        gl.disable(gl.POLYGON_OFFSET_FILL)
    }

    if pipeline.primitive.unclipped_depth && state.device_impl.caps.has_depth_clamp {
        gl.enable(gl.DEPTH_CLAMP)
    } else {
        gl.disable(gl.DEPTH_CLAMP)
    }

    gles_replay_apply_bind_groups(state, loc)
}

@(private = "file")
gles_replay_elem_type_is_normalized :: proc "contextless" (element_type: u32) -> bool {
    return(
        element_type == gl.BYTE ||
        element_type == gl.UNSIGNED_BYTE ||
        element_type == gl.SHORT ||
        element_type == gl.UNSIGNED_SHORT ||
        element_type == gl.UNSIGNED_INT_2_10_10_10_REV \
    )
}

@(private = "file")
gles_replay_bind_vertex_attributes :: proc(
    state: ^Gles_Replay_State,
    first_instance: u32,
    loc := #caller_location,
) {
    pipeline := state.pipeline
    if pipeline == nil {
        return
    }
    used_mask: u32
    for attr in pipeline.vertex_attributes {
        slot := attr.buffer_index
        if slot >= MAX_VERTEX_BUFFERS {
            continue
        }
        vb := state.vertex_buffers[slot]
        if !vb.bound || vb.gl_buffer == 0 {
            continue
        }
        if attr.location >= 32 {
            continue
        }
        instanced := pipeline.vertex_step[slot] == .Instance
        stride := pipeline.vertex_stride[slot]
        offset := vb.offset + u64(attr.offset)
        if instanced && first_instance != 0 {
            offset += u64(first_instance) * stride
        }
        gl.bind_buffer(gl.ARRAY_BUFFER, vb.gl_buffer)
        gl.enable_vertex_attrib_array(attr.location)
        gl.vertex_attrib_divisor(attr.location, 1 if instanced else 0)
        format := attr.format_desc
        if format.attrib_kind == .Integer {
            gl.vertex_attrib_pointer_i32(
                attr.location,
                format.element_count,
                format.element_type,
                i32(stride),
                i32(offset),
            )
        } else {
            normalized := gles_replay_elem_type_is_normalized(format.element_type)
            gl.vertex_attrib_pointer(
                attr.location,
                format.element_count,
                format.element_type,
                normalized,
                i32(stride),
                i32(offset),
            )
        }
        used_mask |= u32(1) << attr.location
    }
    stale := state.enabled_attribs &~ used_mask
    if stale != 0 {
        for bit in 0 ..< 32 {
            if stale & (u32(1) << u32(bit)) != 0 {
                gl.disable_vertex_attrib_array(u32(bit))
            }
        }
    }
    state.enabled_attribs = used_mask
    gl.bind_buffer(gl.ARRAY_BUFFER, {})
    _ = loc
}

@(private = "file")
gles_replay_draw_arrays :: proc(
    state: ^Gles_Replay_State,
    cmd: Draw_Cmd,
    loc := #caller_location,
) {
    pipeline := state.pipeline
    if pipeline == nil || cmd.vertex_count == 0 || cmd.instance_count == 0 {
        return
    }
    gles_replay_bind_vertex_attributes(state, cmd.first_instance, loc)
    gl.draw_arrays_instanced(
        pipeline.topology_gl,
        i32(cmd.first_vertex),
        i32(cmd.vertex_count),
        i32(cmd.instance_count),
    )
}

@(private = "file")
gles_replay_draw_indexed :: proc(
    state: ^Gles_Replay_State,
    cmd: Draw_Indexed_Cmd,
    loc := #caller_location,
) {
    pipeline := state.pipeline
    if pipeline == nil || cmd.index_count == 0 || cmd.instance_count == 0 {
        return
    }
    if !state.index_buffer.bound || state.index_buffer.gl_buffer == 0 {
        return
    }
    gles_replay_bind_vertex_attributes(state, cmd.first_instance, loc)
    gl.bind_buffer(gl.ELEMENT_ARRAY_BUFFER, state.index_buffer.gl_buffer)
    index_size := u64(2 if state.index_buffer.format == .Uint16 else 4)
    offset := state.index_buffer.offset + u64(cmd.first_index) * index_size
    element_type: u32 =
        gl.UNSIGNED_SHORT if state.index_buffer.format == .Uint16 else gl.UNSIGNED_INT
    gl.draw_elements_instanced(
        pipeline.topology_gl,
        i32(cmd.index_count),
        element_type,
        i32(offset),
        i32(cmd.instance_count),
    )
}

@(private = "file")
gles_replay_clear_buffer :: proc(cmd: Clear_Buffer_Cmd, loc := #caller_location) {
    impl := gles_buffer_get_impl(cmd.dst, loc)
    start := int(cmd.offset)
    end := start + int(cmd.size)
    if start < 0 || end > len(impl.shadow) || start >= end {
        return
    }
    for i in start ..< end {
        impl.shadow[i] = 0
    }
    gles_buffer_upload_range(impl, cmd.offset, cmd.size)
    gl.bind_buffer(impl.target, {})
}

@(private = "file")
gles_replay_copy_buffer_to_buffer :: proc(
    cmd: Copy_Buffer_To_Buffer_Cmd,
    loc := #caller_location,
) {
    if cmd.size == 0 {
        return
    }
    src := gles_buffer_get_impl(cmd.src, loc)
    dst := gles_buffer_get_impl(cmd.dst, loc)
    src_start := int(cmd.src_offset)
    src_end := src_start + int(cmd.size)
    dst_start := int(cmd.dst_offset)
    dst_end := dst_start + int(cmd.size)
    if src_start < 0 || src_end > len(src.shadow) || dst_start < 0 || dst_end > len(dst.shadow) {
        return
    }
    copy(dst.shadow[dst_start:dst_end], src.shadow[src_start:src_end])
    if dst.gl_buffer != 0 {
        gles_buffer_upload_range(dst, cmd.dst_offset, cmd.size)
        gl.bind_buffer(dst.target, {})
    }
}

gles_compressed_copy_from_buffer_to_shadow :: proc(
    tex: ^Gles_Texture_Impl,
    tex_info: Texel_Copy_Texture_Info,
    data: []u8,
    layout: Texel_Copy_Buffer_Layout,
    size: Extent_3D,
    loc := #caller_location,
) -> bool {
    if tex.compressed_shadow == nil || texture_format_is_compressed(tex.desc.format) == false {
        return false
    }
    desc := tex.desc
    block_w, block_h := texture_format_block_dimensions(desc.format, loc)
    block_bytes := u64(texture_format_block_copy_size(desc.format, tex_info.aspect, loc))
    if block_bytes == 0 || block_w == 0 || block_h == 0 {
        return false
    }
    width_blocks := size.width / block_w
    height_blocks := size.height / block_h
    if width_blocks == 0 || height_blocks == 0 {
        return false
    }
    row_bytes := u64(width_blocks) * block_bytes
    defined_pitch := layout.bytes_per_row != COPY_STRIDE_UNDEFINED && layout.bytes_per_row != 0
    pitch := defined_pitch ? u64(layout.bytes_per_row) : row_bytes
    defined_rows := layout.rows_per_image != COPY_STRIDE_UNDEFINED && layout.rows_per_image != 0
    rows_per_image := defined_rows ? u64(layout.rows_per_image) : u64(height_blocks)
    layer_pitch := pitch * rows_per_image
    base_offset := u64(layout.offset)
    base_x_block := tex_info.origin.x / block_w
    base_y_block := tex_info.origin.y / block_h
    for z in 0 ..< size.depth_or_array_layers {
        layer := tex_info.origin.z + z
        dst_base, dst_pitch, _, _, ok := gles_texture_compressed_shadow_offset(
            desc,
            desc.format,
            tex_info.mip_level,
            layer,
            loc,
        )
        if !ok {
            return false
        }
        for row in 0 ..< height_blocks {
            src_off := base_offset + u64(z) * layer_pitch + u64(row) * pitch
            dst_off :=
                dst_base + u64(base_y_block + row) * dst_pitch + u64(base_x_block) * block_bytes
            if src_off + row_bytes > u64(len(data)) ||
               dst_off + row_bytes > u64(len(tex.compressed_shadow)) {
                return false
            }
            copy(
                tex.compressed_shadow[dst_off:dst_off + row_bytes],
                data[src_off:src_off + row_bytes],
            )
        }
    }
    return true
}

gles_compressed_copy_shadow_to_buffer :: proc(
    tex: ^Gles_Texture_Impl,
    tex_info: Texel_Copy_Texture_Info,
    dst_shadow: []u8,
    layout: Texel_Copy_Buffer_Layout,
    size: Extent_3D,
    loc := #caller_location,
) -> (
    span_end: u64,
    ok: bool,
) {
    if tex.compressed_shadow == nil || !texture_format_is_compressed(tex.desc.format) {
        return
    }
    desc := tex.desc
    block_w, block_h := texture_format_block_dimensions(desc.format, loc)
    block_bytes := u64(texture_format_block_copy_size(desc.format, tex_info.aspect, loc))
    if block_bytes == 0 || block_w == 0 || block_h == 0 {
        return
    }
    width_blocks := size.width / block_w
    height_blocks := size.height / block_h
    if width_blocks == 0 || height_blocks == 0 {
        return
    }
    row_bytes := u64(width_blocks) * block_bytes
    defined_pitch := layout.bytes_per_row != COPY_STRIDE_UNDEFINED && layout.bytes_per_row != 0
    pitch := defined_pitch ? u64(layout.bytes_per_row) : row_bytes
    defined_rows := layout.rows_per_image != COPY_STRIDE_UNDEFINED && layout.rows_per_image != 0
    rows_per_image := defined_rows ? u64(layout.rows_per_image) : u64(height_blocks)
    layer_pitch := pitch * rows_per_image
    base_offset := u64(layout.offset)
    src_x_block := tex_info.origin.x / block_w
    src_y_block := tex_info.origin.y / block_h
    for z in 0 ..< size.depth_or_array_layers {
        layer := tex_info.origin.z + z
        src_base, src_pitch, _, _, layer_ok := gles_texture_compressed_shadow_offset(
            desc,
            desc.format,
            tex_info.mip_level,
            layer,
            loc,
        )
        if !layer_ok {
            return
        }
        for row in 0 ..< height_blocks {
            src_off :=
                src_base + u64(src_y_block + row) * src_pitch + u64(src_x_block) * block_bytes
            dst_off := base_offset + u64(z) * layer_pitch + u64(row) * pitch
            if src_off + row_bytes > u64(len(tex.compressed_shadow)) ||
               dst_off + row_bytes > u64(len(dst_shadow)) {
                return
            }
            copy(
                dst_shadow[dst_off:dst_off + row_bytes],
                tex.compressed_shadow[src_off:src_off + row_bytes],
            )
            span_end = max(span_end, dst_off + row_bytes)
        }
    }
    ok = true
    return
}

gles_compressed_copy_shadow_to_shadow :: proc(
    src: ^Gles_Texture_Impl,
    src_info: Texel_Copy_Texture_Info,
    dst: ^Gles_Texture_Impl,
    dst_info: Texel_Copy_Texture_Info,
    size: Extent_3D,
    loc := #caller_location,
) -> bool {
    if src.compressed_shadow == nil || dst.compressed_shadow == nil {
        return false
    }
    if !texture_format_is_compressed(src.desc.format) ||
       !texture_format_is_compressed(dst.desc.format) {
        return false
    }
    block_w, block_h := texture_format_block_dimensions(src.desc.format, loc)
    block_bytes := u64(texture_format_block_copy_size(src.desc.format, src_info.aspect, loc))
    if block_bytes == 0 || block_w == 0 || block_h == 0 {
        return false
    }
    width_blocks := size.width / block_w
    height_blocks := size.height / block_h
    if width_blocks == 0 || height_blocks == 0 {
        return false
    }
    row_bytes := u64(width_blocks) * block_bytes
    src_x_block := src_info.origin.x / block_w
    src_y_block := src_info.origin.y / block_h
    dst_x_block := dst_info.origin.x / block_w
    dst_y_block := dst_info.origin.y / block_h
    for z in 0 ..< size.depth_or_array_layers {
        src_layer := src_info.origin.z + z
        dst_layer := dst_info.origin.z + z
        src_base, src_pitch, _, _, src_ok := gles_texture_compressed_shadow_offset(
            src.desc,
            src.desc.format,
            src_info.mip_level,
            src_layer,
            loc,
        )
        dst_base, dst_pitch, _, _, dst_ok := gles_texture_compressed_shadow_offset(
            dst.desc,
            dst.desc.format,
            dst_info.mip_level,
            dst_layer,
            loc,
        )
        if !src_ok || !dst_ok {
            return false
        }
        for row in 0 ..< height_blocks {
            src_off :=
                src_base + u64(src_y_block + row) * src_pitch + u64(src_x_block) * block_bytes
            dst_off :=
                dst_base + u64(dst_y_block + row) * dst_pitch + u64(dst_x_block) * block_bytes
            if src_off + row_bytes > u64(len(src.compressed_shadow)) ||
               dst_off + row_bytes > u64(len(dst.compressed_shadow)) {
                return false
            }
            copy(
                dst.compressed_shadow[dst_off:dst_off + row_bytes],
                src.compressed_shadow[src_off:src_off + row_bytes],
            )
        }
    }
    return true
}

gles_compressed_upload_shadow_region :: proc(
    tex: ^Gles_Texture_Impl,
    mip: u32,
    layer: u32,
    origin_x: u32,
    origin_y: u32,
    width_blocks: u32,
    height_blocks: u32,
    loc := #caller_location,
) -> bool {
    if tex == nil || tex.destroyed || tex.compressed_shadow == nil || tex.gl_texture == 0 {
        return false
    }
    if !texture_format_is_compressed(tex.desc.format) || width_blocks == 0 || height_blocks == 0 {
        return false
    }
    block_w, block_h := texture_format_block_dimensions(tex.desc.format, loc)
    block_bytes := u64(texture_format_block_copy_size(tex.desc.format, .All, loc))
    if block_bytes == 0 || block_w == 0 || block_h == 0 {
        return false
    }
    src_base, src_pitch, _, _, ok := gles_texture_compressed_shadow_offset(
        tex.desc,
        tex.desc.format,
        mip,
        layer,
        loc,
    )
    if !ok {
        return false
    }
    row_bytes := u64(width_blocks) * block_bytes
    tmp := make([]u8, int(row_bytes) * int(height_blocks), context.temp_allocator)
    x_block := origin_x / block_w
    y_block := origin_y / block_h
    for row in 0 ..< height_blocks {
        src_off := src_base + u64(y_block + row) * src_pitch + u64(x_block) * block_bytes
        dst_off := u64(row) * row_bytes
        if src_off + row_bytes > u64(len(tex.compressed_shadow)) {
            return false
        }
        copy(tmp[dst_off:dst_off + row_bytes], tex.compressed_shadow[src_off:src_off + row_bytes])
    }
    gl.active_texture(gl.TEXTURE0)
    gl.bind_texture(tex.target, tex.gl_texture)
    gl.pixel_store_i32(gl.UNPACK_ROW_LENGTH, 0)
    gl.pixel_store_i32(gl.UNPACK_IMAGE_HEIGHT, 0)
    width_texels := i32(width_blocks * block_w)
    height_texels := i32(height_blocks * block_h)
    uploaded := true
    switch tex.target {
    case gl.TEXTURE_2D:
        gl.compressed_tex_sub_image_2d(
            gl.TEXTURE_2D,
            i32(mip),
            i32(origin_x),
            i32(origin_y),
            width_texels,
            height_texels,
            tex.format_desc.internal,
            tmp,
        )
    case gl.TEXTURE_CUBE_MAP:
        face_target := gl.TEXTURE_CUBE_MAP_POSITIVE_X + (layer % 6)
        gl.compressed_tex_sub_image_2d(
            face_target,
            i32(mip),
            i32(origin_x),
            i32(origin_y),
            width_texels,
            height_texels,
            tex.format_desc.internal,
            tmp,
        )
    case gl.TEXTURE_2D_ARRAY, gl.TEXTURE_3D:
        gl.compressed_tex_sub_image_3d(
            tex.target,
            i32(mip),
            i32(origin_x),
            i32(origin_y),
            i32(layer),
            width_texels,
            height_texels,
            1,
            tex.format_desc.internal,
            tmp,
        )
    case:
        uploaded = false
    }
    gl.bind_texture(tex.target, {})
    return uploaded
}

gles_upload_texture_data :: proc(
    tex_impl: ^Gles_Texture_Impl,
    tex_info: Texel_Copy_Texture_Info,
    data: []u8,
    layout: Texel_Copy_Buffer_Layout,
    size: Extent_3D,
    loc := #caller_location,
) -> bool {
    if tex_impl == nil ||
       tex_impl.destroyed ||
       tex_impl.gl_texture == 0 ||
       tex_impl.is_renderbuffer {
        return false
    }
    desc := tex_impl.desc
    if texture_format_is_compressed(desc.format) {
        return false
    }
    block_w, _ := texture_format_block_dimensions(desc.format, loc)
    block_bytes := texture_format_block_copy_size(desc.format, tex_info.aspect, loc)
    if block_bytes == 0 {
        return false
    }
    width_blocks := (size.width + block_w - 1) / block_w
    row_bytes := u64(width_blocks) * u64(block_bytes)
    defined_pitch := layout.bytes_per_row != COPY_STRIDE_UNDEFINED && layout.bytes_per_row != 0
    pitch := row_bytes
    if defined_pitch {
        pitch = u64(layout.bytes_per_row)
    }
    defined_rows := layout.rows_per_image != COPY_STRIDE_UNDEFINED && layout.rows_per_image != 0
    rows_per_image := u64(size.height)
    if defined_rows {
        rows_per_image = u64(layout.rows_per_image)
    }
    layer_pitch := pitch * rows_per_image
    base_offset := int(layout.offset)
    if base_offset < 0 || base_offset > len(data) {
        return false
    }
    format_desc := tex_impl.format_desc
    row_texels := i32(0)
    if defined_pitch {
        row_texels = i32(u64(layout.bytes_per_row) / u64(block_bytes))
    }
    image_height := i32(0)
    if defined_rows {
        image_height = i32(layout.rows_per_image)
    }
    gl.active_texture(gl.TEXTURE0)
    gl.bind_texture(tex_impl.target, tex_impl.gl_texture)
    gl.pixel_store_i32(gl.UNPACK_ROW_LENGTH, row_texels)
    gl.pixel_store_i32(gl.UNPACK_IMAGE_HEIGHT, image_height)
    if gles_is_layered_target(tex_impl.target) {
        gl.tex_sub_image_3d(
            tex_impl.target,
            i32(tex_info.mip_level),
            i32(tex_info.origin.x),
            i32(tex_info.origin.y),
            i32(tex_info.origin.z),
            i32(size.width),
            i32(size.height),
            i32(size.depth_or_array_layers),
            format_desc.external,
            format_desc.data_type,
            data[base_offset:],
        )
    } else {
        for layer in 0 ..< size.depth_or_array_layers {
            target: u32 = gl.TEXTURE_2D
            if tex_impl.target == gl.TEXTURE_CUBE_MAP {
                face := (tex_info.origin.z + layer) % 6
                target = gl.TEXTURE_CUBE_MAP_POSITIVE_X + face
            }
            offset := base_offset + int(u64(layer) * layer_pitch)
            if offset < 0 || offset >= len(data) {
                break
            }
            gl.tex_sub_image_2d(
                target,
                i32(tex_info.mip_level),
                i32(tex_info.origin.x),
                i32(tex_info.origin.y),
                i32(size.width),
                i32(size.height),
                format_desc.external,
                format_desc.data_type,
                data[offset:],
            )
        }
    }
    gl.pixel_store_i32(gl.UNPACK_ROW_LENGTH, 0)
    gl.pixel_store_i32(gl.UNPACK_IMAGE_HEIGHT, 0)
    gl.bind_texture(tex_impl.target, {})
    return true
}

@(private = "file")
gles_replay_copy_buffer_to_texture :: proc(
    cmd: Copy_Buffer_To_Texture_Cmd,
    loc := #caller_location,
) {
    buf := gles_buffer_get_impl(cmd.src.buffer, loc)
    tex := gles_texture_get_impl(cmd.dst.texture, loc)
    if texture_format_is_compressed(tex.desc.format) {
        if !gles_compressed_copy_from_buffer_to_shadow(
            tex,
            cmd.dst,
            buf.shadow,
            cmd.src.layout,
            cmd.size,
            loc,
        ) {
            return
        }
        block_w, block_h := texture_format_block_dimensions(tex.desc.format, loc)
        width_blocks := cmd.size.width / block_w
        height_blocks := cmd.size.height / block_h
        for z in 0 ..< cmd.size.depth_or_array_layers {
            layer := cmd.dst.origin.z + z
            _ = gles_compressed_upload_shadow_region(
                tex,
                cmd.dst.mip_level,
                layer,
                cmd.dst.origin.x,
                cmd.dst.origin.y,
                width_blocks,
                height_blocks,
                loc,
            )
        }
        return
    }
    _ = gles_upload_texture_data(tex, cmd.dst, buf.shadow, cmd.src.layout, cmd.size, loc)
}

@(private = "file")
gles_replay_texture_attach_read :: proc(
    device_impl: ^Gles_Device_Impl,
    tex_impl: ^Gles_Texture_Impl,
    mip_level: u32,
    layer: u32,
    loc := #caller_location,
) {
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.copy_fbo)
    switch tex_impl.target {
    case gl.TEXTURE_2D_ARRAY, gl.TEXTURE_3D:
        gl.framebuffer_texture_layer(
            gl.READ_FRAMEBUFFER,
            gl.COLOR_ATTACHMENT0,
            tex_impl.gl_texture,
            i32(mip_level),
            i32(layer),
        )
    case gl.TEXTURE_CUBE_MAP:
        face := gl.TEXTURE_CUBE_MAP_POSITIVE_X + (layer % 6)
        gl.framebuffer_texture_2d(
            gl.READ_FRAMEBUFFER,
            gl.COLOR_ATTACHMENT0,
            face,
            tex_impl.gl_texture,
            i32(mip_level),
        )
    case:
        gl.framebuffer_texture_2d(
            gl.READ_FRAMEBUFFER,
            gl.COLOR_ATTACHMENT0,
            gl.TEXTURE_2D,
            tex_impl.gl_texture,
            i32(mip_level),
        )
    }
    _ = loc
}

@(private = "file")
gles_replay_readback_convert_8bit :: proc(
    format: Texture_Format,
    src: []u8,
    src_pitch: int,
    dst: []u8,
    dst_offset: int,
    dst_pitch: int,
    width, height: int,
) -> bool {
    channels: int
    swap_bgra := false
    #partial switch format {
    case .R8_Unorm, .R8_Snorm, .R8_Uint, .R8_Sint:
        channels = 1
    case .RG8_Unorm, .RG8_Snorm, .RG8_Uint, .RG8_Sint:
        channels = 2
    case .RGBA8_Unorm, .RGBA8_Unorm_Srgb, .RGBA8_Snorm, .RGBA8_Uint, .RGBA8_Sint:
        channels = 4
    case .BGRA8_Unorm, .BGRA8_Unorm_Srgb:
        channels = 4
        swap_bgra = true
    case:
        return false
    }
    for y in 0 ..< height {
        src_row := y * src_pitch
        dst_row := dst_offset + y * dst_pitch
        if src_row + width * 4 > len(src) || dst_row + width * channels > len(dst) {
            return false
        }
        for x in 0 ..< width {
            s := src_row + x * 4
            d := dst_row + x * channels
            switch channels {
            case 1:
                dst[d] = src[s]
            case 2:
                dst[d] = src[s]
                dst[d + 1] = src[s + 1]
            case 4:
                if swap_bgra {
                    dst[d] = src[s + 2]
                    dst[d + 1] = src[s + 1]
                    dst[d + 2] = src[s]
                    dst[d + 3] = src[s + 3]
                } else {
                    dst[d] = src[s]
                    dst[d + 1] = src[s + 1]
                    dst[d + 2] = src[s + 2]
                    dst[d + 3] = src[s + 3]
                }
            }
        }
    }
    return true
}

@(private = "file")
gles_format_uses_8bit_conversion :: proc "contextless" (format: Texture_Format) -> bool {
    #partial switch format {
    case .R8_Unorm,
         .R8_Snorm,
         .R8_Uint,
         .R8_Sint,
         .RG8_Unorm,
         .RG8_Snorm,
         .RG8_Uint,
         .RG8_Sint,
         .BGRA8_Unorm,
         .BGRA8_Unorm_Srgb:
        return true
    }
    return false
}

@(private = "file")
gles_format_direct_rgba8_readback :: proc "contextless" (format: Texture_Format) -> bool {
    #partial switch format {
    case .RGBA8_Unorm, .RGBA8_Unorm_Srgb, .RGBA8_Snorm, .RGBA8_Uint, .RGBA8_Sint:
        return true
    }
    return false
}

@(private = "file")
gles_replay_copy_texture_to_buffer :: proc(
    device_impl: ^Gles_Device_Impl,
    cmd: Copy_Texture_To_Buffer_Cmd,
    loc := #caller_location,
) {
    tex := gles_texture_get_impl(cmd.src.texture, loc)
    dst := gles_buffer_get_impl(cmd.dst.buffer, loc)
    desc := tex.desc
    if tex.destroyed ||
       tex.gl_texture == 0 ||
       tex.is_renderbuffer ||
       dst.destroyed ||
       dst.gl_buffer == 0 {
        return
    }
    if texture_format_is_depth_stencil_format(desc.format) {
        return
    }
    if texture_format_is_compressed(desc.format) {
        span_end, ok := gles_compressed_copy_shadow_to_buffer(
            tex,
            cmd.src,
            dst.shadow,
            cmd.dst.layout,
            cmd.size,
            loc,
        )
        if ok && span_end > 0 {
            if span_end > dst.visible_size {
                span_end = dst.visible_size
            }
            if span_end > 0 {
                gles_buffer_upload_range(dst, 0, span_end)
                gl.bind_buffer(dst.target, {})
            }
        }
        return
    }
    block_bytes := texture_format_block_copy_size(desc.format, cmd.src.aspect, loc)
    if block_bytes == 0 {
        return
    }
    width_blocks := (cmd.size.width + 0) / 1
    row_bytes := u64(width_blocks) * u64(block_bytes)
    layout := cmd.dst.layout
    defined_pitch := layout.bytes_per_row != COPY_STRIDE_UNDEFINED && layout.bytes_per_row != 0
    pitch := row_bytes
    if defined_pitch {
        pitch = u64(layout.bytes_per_row)
    }
    defined_rows := layout.rows_per_image != COPY_STRIDE_UNDEFINED && layout.rows_per_image != 0
    rows_per_image := u64(cmd.size.height)
    if defined_rows {
        rows_per_image = u64(layout.rows_per_image)
    }
    layer_pitch := pitch * rows_per_image
    base_offset := int(layout.offset)
    if base_offset < 0 || base_offset > len(dst.shadow) {
        return
    }
    format_desc := tex.format_desc
    convert := gles_format_uses_8bit_conversion(desc.format)
    direct_rgba8 := gles_format_direct_rgba8_readback(desc.format)
    temp_allocator := device_impl.allocator
    temp: []u8
    if convert {
        temp = make([]u8, int(cmd.size.width) * int(cmd.size.height) * 4, temp_allocator)
        defer delete(temp, temp_allocator)
    }
    gl.active_texture(gl.TEXTURE0)
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.copy_fbo)
    gl.read_buffer(gl.COLOR_ATTACHMENT0)
    gl.pixel_store_i32(gl.PACK_ALIGNMENT, 1)

    for z in 0 ..< cmd.size.depth_or_array_layers {
        layer := cmd.src.origin.z + z
        gles_replay_texture_attach_read(device_impl, tex, cmd.src.mip_level, layer, loc)
        slice_offset := base_offset + int(u64(z) * layer_pitch)
        if slice_offset < 0 || slice_offset >= len(dst.shadow) {
            break
        }
        if convert {
            gl.pixel_store_i32(gl.PACK_ROW_LENGTH, 0)
            gl.read_pixels(
                i32(cmd.src.origin.x),
                i32(cmd.src.origin.y),
                i32(cmd.size.width),
                i32(cmd.size.height),
                gl.RGBA,
                gl.UNSIGNED_BYTE,
                temp,
            )
            if !gles_replay_readback_convert_8bit(
                desc.format,
                temp,
                int(cmd.size.width) * 4,
                dst.shadow,
                slice_offset,
                int(pitch),
                int(cmd.size.width),
                int(cmd.size.height),
            ) {
                break
            }
        } else {
            pack_row_length := i32(0)
            if defined_pitch && direct_rgba8 {
                pack_row_length = i32(u64(layout.bytes_per_row) / u64(block_bytes))
            }
            gl.pixel_store_i32(gl.PACK_ROW_LENGTH, pack_row_length)
            data := dst.shadow[slice_offset:]
            gl.read_pixels(
                i32(cmd.src.origin.x),
                i32(cmd.src.origin.y),
                i32(cmd.size.width),
                i32(cmd.size.height),
                format_desc.external,
                format_desc.data_type,
                data,
            )
        }
    }

    gl.pixel_store_i32(gl.PACK_ROW_LENGTH, 0)
    gl.framebuffer_texture_2d(gl.READ_FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, {}, 0)
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, {})

    upload_start := u64(base_offset)
    upload_end :=
        upload_start +
        u64(cmd.size.depth_or_array_layers - 1) * layer_pitch +
        u64(cmd.size.height - 1) * pitch +
        row_bytes
    if upload_end > dst.visible_size {
        upload_end = dst.visible_size
    }
    if upload_end > upload_start {
        gles_buffer_upload_range(dst, upload_start, upload_end - upload_start)
        gl.bind_buffer(dst.target, {})
    }
}

@(private = "file")
gles_replay_copy_texture_to_texture :: proc(
    device_impl: ^Gles_Device_Impl,
    cmd: Copy_Texture_To_Texture_Cmd,
    loc := #caller_location,
) {
    src := gles_texture_get_impl(cmd.src.texture, loc)
    dst := gles_texture_get_impl(cmd.dst.texture, loc)
    if src.destroyed || dst.destroyed || src.gl_texture == 0 || dst.gl_texture == 0 {
        return
    }
    if texture_format_is_depth_stencil_format(src.desc.format) ||
       texture_format_is_depth_stencil_format(dst.desc.format) {
        return
    }
    if texture_format_is_compressed(src.desc.format) ||
       texture_format_is_compressed(dst.desc.format) {
        if !gles_compressed_copy_shadow_to_shadow(src, cmd.src, dst, cmd.dst, cmd.size, loc) {
            return
        }
        block_w, block_h := texture_format_block_dimensions(dst.desc.format, loc)
        width_blocks := cmd.size.width / block_w
        height_blocks := cmd.size.height / block_h
        for z in 0 ..< cmd.size.depth_or_array_layers {
            layer := cmd.dst.origin.z + z
            _ = gles_compressed_upload_shadow_region(
                dst,
                cmd.dst.mip_level,
                layer,
                cmd.dst.origin.x,
                cmd.dst.origin.y,
                width_blocks,
                height_blocks,
                loc,
            )
        }
        return
    }
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.copy_fbo)
    gl.read_buffer(gl.COLOR_ATTACHMENT0)
    gl.active_texture(gl.TEXTURE0)
    gl.bind_texture(dst.target, dst.gl_texture)

    for z in 0 ..< cmd.size.depth_or_array_layers {
        src_layer := cmd.src.origin.z + z
        gles_replay_texture_attach_read(device_impl, src, cmd.src.mip_level, src_layer, loc)
        if gles_is_layered_target(dst.target) {
            gl.copy_tex_sub_image_3d(
                dst.target,
                i32(cmd.dst.mip_level),
                i32(cmd.dst.origin.x),
                i32(cmd.dst.origin.y),
                i32(cmd.dst.origin.z + z),
                i32(cmd.src.origin.x),
                i32(cmd.src.origin.y),
                i32(cmd.size.width),
                i32(cmd.size.height),
            )
        } else {
            target: u32 = gl.TEXTURE_2D
            if dst.target == gl.TEXTURE_CUBE_MAP {
                face := (cmd.dst.origin.z + z) % 6
                target = gl.TEXTURE_CUBE_MAP_POSITIVE_X + face
            }
            gl.copy_tex_sub_image_2d(
                target,
                i32(cmd.dst.mip_level),
                i32(cmd.dst.origin.x),
                i32(cmd.dst.origin.y),
                i32(cmd.src.origin.x),
                i32(cmd.src.origin.y),
                i32(cmd.size.width),
                i32(cmd.size.height),
            )
        }
    }

    gl.framebuffer_texture_2d(gl.READ_FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, {}, 0)
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, {})
    gl.bind_texture(dst.target, {})
}

@(private = "file")
gles_replay_clear_texture :: proc(
    device_impl: ^Gles_Device_Impl,
    cmd: Clear_Texture_Cmd,
    loc := #caller_location,
) {
    tex := gles_texture_get_impl(cmd.dst, loc)
    if tex.destroyed {
        return
    }
    range := cmd.subresource_range
    desc := tex.desc
    aspects := texture_format_aspects_from(desc.format)
    clear_color := .Color in aspects
    clear_depth := .Depth in aspects && (range.aspect == .All || range.aspect == .Depth_Only)
    clear_stencil := .Stencil in aspects && (range.aspect == .All || range.aspect == .Stencil_Only)
    if texture_format_is_depth_stencil_format(desc.format) {
        clear_color = false
        if range.aspect == .All {
            clear_depth = .Depth in aspects
            clear_stencil = .Stencil in aspects
        }
    }

    gl.bind_framebuffer(gl.FRAMEBUFFER, device_impl.draw_fbo)
    for i in 0 ..< MAX_COLOR_ATTACHMENTS {
        gles_replay_detach_attachment(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0 + u32(i))
    }
    gles_replay_detach_attachment(gl.FRAMEBUFFER, gl.DEPTH_STENCIL_ATTACHMENT)
    gles_replay_detach_attachment(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT)
    gles_replay_detach_attachment(gl.FRAMEBUFFER, gl.STENCIL_ATTACHMENT)
    gl.disable(gl.SCISSOR_TEST)
    gl.disable(gl.BLEND)
    gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE)
    gl.color_mask(true, true, true, true)
    gl.depth_mask(true)
    gl.stencil_mask(0xFFFF_FFFF)
    // clear_texture runs outside a render pass; leave the framebuffer with a
    // single color draw buffer for color clears or NONE for depth/stencil.
    if clear_color {
        single := [1]u32{gl.COLOR_ATTACHMENT0}
        gl.draw_buffers(single[:])
    } else {
        none := [1]u32{gl.NONE}
        gl.draw_buffers(none[:])
    }

    attach_point: u32
    if clear_color {
        attach_point = gl.COLOR_ATTACHMENT0
    } else if .Depth in aspects && .Stencil in aspects {
        attach_point = gl.DEPTH_STENCIL_ATTACHMENT
    } else if .Depth in aspects {
        attach_point = gl.DEPTH_ATTACHMENT
    } else {
        attach_point = gl.STENCIL_ATTACHMENT
    }

    for mip_offset in 0 ..< range.mip_level_count {
        mip := range.base_mip_level + mip_offset
        mip_depth := u32(1)
        if desc.dimension == .D3 {
            mip_depth = max(u32(1), desc.size.depth_or_array_layers >> mip)
        }
        z_count := mip_depth
        base_layer := range.base_array_layer
        if desc.dimension != .D3 && tex.target != gl.TEXTURE_3D {
            z_count = range.array_layer_count
        }
        for z in 0 ..< z_count {
            layer := base_layer + z
            if tex.is_renderbuffer {
                gl.framebuffer_renderbuffer(
                    gl.FRAMEBUFFER,
                    attach_point,
                    gl.RENDERBUFFER,
                    tex.gl_renderbuffer,
                )
            } else if gles_is_layered_target(tex.target) {
                gl.framebuffer_texture_layer(
                    gl.FRAMEBUFFER,
                    attach_point,
                    tex.gl_texture,
                    i32(mip),
                    i32(layer),
                )
            } else {
                target: u32 = gl.TEXTURE_2D
                if tex.target == gl.TEXTURE_CUBE_MAP {
                    face := (layer) % 6
                    target = gl.TEXTURE_CUBE_MAP_POSITIVE_X + face
                }
                gl.framebuffer_texture_2d(
                    gl.FRAMEBUFFER,
                    attach_point,
                    target,
                    tex.gl_texture,
                    i32(mip),
                )
            }
            if clear_color {
                is_int, is_signed := gles_format_is_int_render_target(desc.format)
                if is_int {
                    if is_signed {
                        values := [4]i32{0, 0, 0, 0}
                        gl.clear_buffer_i32_slice(gl.COLOR, 0, values[:])
                    } else {
                        values := [4]u32{0, 0, 0, 0}
                        gl.clear_buffer_u32_slice(gl.COLOR, 0, values[:])
                    }
                } else {
                    values := [4]f32{0, 0, 0, 0}
                    gl.clear_buffer_f32_slice(gl.COLOR, 0, values[:])
                }
            } else {
                if clear_depth {
                    gl.clear_depth_f32(0)
                }
                if clear_stencil {
                    gl.clear_stencil(0)
                }
                mask: u32
                if clear_depth {
                    mask |= gl.DEPTH_BUFFER_BIT
                }
                if clear_stencil {
                    mask |= gl.STENCIL_BUFFER_BIT
                }
                if mask != 0 {
                    gl.clear(mask)
                }
            }
        }
    }

    gl.enable(gl.SCISSOR_TEST)
}

@(private = "file")
gles_replay_resolve_query_set :: proc(
    device_impl: ^Gles_Device_Impl,
    cmd: Resolve_Query_Set_Cmd,
    loc := #caller_location,
) {
    set_impl := gles_query_set_get_impl(cmd.query_set, loc)
    if set_impl == nil || set_impl.destroyed {
        return
    }
    dst := gles_buffer_get_impl(cmd.destination, loc)
    value_count := int(cmd.query_count) * int(set_impl.results_per_query)
    total_bytes := u64(value_count) * 8
    start := int(cmd.destination_offset)
    end_offset := cmd.destination_offset + total_bytes
    if start < 0 || end_offset > dst.visible_size || int(end_offset) > len(dst.shadow) {
        return
    }
    for i in 0 ..< cmd.query_count {
        query := gles_query_set_get_or_create_query(
            set_impl,
            cmd.start_query + i,
            device_impl,
            loc,
        )
        result: u64
        if query != 0 {
            result = gl.get_query_parameter_u64(query, gl.QUERY_RESULT)
        }
        offset := start + int(i) * int(set_impl.results_per_query) * 8
        bytes := (^[8]u8)(&dst.shadow[offset])
        for b in 0 ..< 8 {
            bytes[b] = u8((result >> (u64(b) * 8)) & 0xFF)
        }
    }
    if total_bytes > 0 {
        gles_buffer_upload_range(dst, cmd.destination_offset, total_bytes)
        gl.bind_buffer(dst.target, {})
    }
}

@(private = "file")
gles_replay_commands :: proc(
    state: ^Gles_Replay_State,
    commands: ^Command_Allocator,
    loc := #caller_location,
) {
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch cmd in raw_cmd^ {
        case Begin_Render_Pass_Cmd:
            gles_replay_begin_pass(state, cmd, loc)
        case Render_Pass_End_Cmd:
            gles_replay_end_pass(state, loc)
        case Set_Render_Pipeline_Cmd:
            if impl := gles_render_pipeline_get_impl(cmd.pipeline, loc); impl != nil {
                state.pipeline = impl
                gles_replay_apply_pipeline(state, loc)
            }
        case Set_Bind_Group_Cmd:
            if cmd.index < MAX_BIND_GROUPS {
                if cmd.bind_group == {} {
                    state.bound_groups[cmd.index] = nil
                    state.group_offsets[cmd.index] = nil
                } else {
                    group_impl := gles_bind_group_get_impl(cmd.bind_group, loc)
                    state.bound_groups[cmd.index] = group_impl
                    state.group_offsets[cmd.index] = cmd.dynamic_offsets
                }
                gles_replay_apply_bind_groups(state, loc)
            }
        case Set_Vertex_Buffer_Cmd:
            if cmd.slot < MAX_VERTEX_BUFFERS {
                impl := gles_buffer_get_impl(cmd.buffer, loc)
                state.vertex_buffers[cmd.slot] = Gles_Replay_Vertex_Buffer {
                    gl_buffer = impl.gl_buffer,
                    offset    = cmd.offset,
                    size      = cmd.size,
                    bound     = true,
                }
            }
        case Set_Index_Buffer_Cmd:
            impl := gles_buffer_get_impl(cmd.buffer, loc)
            state.index_buffer = Gles_Replay_Index_Buffer {
                gl_buffer = impl.gl_buffer,
                offset    = cmd.offset,
                size      = cmd.size,
                format    = cmd.index_format,
                bound     = true,
            }
        case Set_Viewport_Cmd:
            // WebGPU viewport coordinates start at the top-left; GL starts at
            // the bottom-left. The shaders keep WebGPU's clip-space Y, so only
            // the viewport rectangle needs converting.
            gl.viewport(
                i32(cmd.x),
                i32(state.pass_height) - i32(cmd.y + cmd.height),
                i32(cmd.width),
                i32(cmd.height),
            )
            gl.depth_range_f32(cmd.min_depth, cmd.max_depth)
        case Set_Scissor_Cmd:
            gl.scissor(
                i32(cmd.x),
                i32(state.pass_height) - i32(cmd.y + cmd.height),
                i32(cmd.width),
                i32(cmd.height),
            )
            gl.enable(gl.SCISSOR_TEST)
        case Set_Blend_Constant_Cmd:
            state.blend_constant = {
                f32(cmd.color[0]),
                f32(cmd.color[1]),
                f32(cmd.color[2]),
                f32(cmd.color[3]),
            }
            gl.blend_color(
                state.blend_constant[0],
                state.blend_constant[1],
                state.blend_constant[2],
                state.blend_constant[3],
            )
        case Set_Stencil_Reference_Cmd:
            state.stencil_reference = cmd.reference
            gles_replay_apply_stencil_func(state)
        case Set_Immediate_Cmd:
        // Immediates are rejected during recording.
        case Draw_Cmd:
            gles_replay_draw_arrays(state, cmd, loc)
        case Draw_Indexed_Cmd:
            gles_replay_draw_indexed(state, cmd, loc)
        case Draw_Mesh_Tasks_Cmd, Draw_Indirect_Cmd, Multi_Draw_Indirect_Count_Cmd:
        // Unsupported commands are rejected during recording.
        case Push_Debug_Group_Cmd, Pop_Debug_Group_Cmd, Insert_Debug_Marker_Cmd:
        // No debug marker support in the WebGL2 bridge.
        case Execute_Bundle_Cmd:
            if bundle, bundle_ok := gles_render_bundle_lookup(state.device, cmd.bundle, loc);
               bundle_ok && bundle != nil {
                gles_replay_commands(state, &bundle.commands, loc)
            }
        case Clear_Buffer_Cmd:
            gles_replay_clear_buffer(cmd, loc)
        case Copy_Buffer_To_Buffer_Cmd:
            gles_replay_copy_buffer_to_buffer(cmd, loc)
        case Copy_Buffer_To_Texture_Cmd:
            gles_replay_copy_buffer_to_texture(cmd, loc)
        case Copy_Texture_To_Buffer_Cmd:
            gles_replay_copy_texture_to_buffer(state.device_impl, cmd, loc)
        case Copy_Texture_To_Texture_Cmd:
            gles_replay_copy_texture_to_texture(state.device_impl, cmd, loc)
        case Clear_Texture_Cmd:
            gles_replay_clear_texture(state.device_impl, cmd, loc)
        case Begin_Occlusion_Query_Cmd:
            if state.occlusion_query_set != {} {
                set_impl := gles_query_set_get_impl(state.occlusion_query_set, loc)
                if set_impl != nil && !set_impl.destroyed {
                    query := gles_query_set_get_or_create_query(
                        set_impl,
                        cmd.query_index,
                        state.device_impl,
                        loc,
                    )
                    if query != 0 {
                        gl.begin_query(gl.ANY_SAMPLES_PASSED, query)
                        state.active_occlusion_query = query
                        state.has_active_occlusion_query = true
                    }
                }
            }
        case End_Occlusion_Query_Cmd:
            if state.has_active_occlusion_query {
                gl.end_query(gl.ANY_SAMPLES_PASSED)
                state.has_active_occlusion_query = false
            }
        case Write_Timestamp_Cmd:
            set_impl := gles_query_set_get_impl(cmd.query_set, loc)
            if set_impl != nil && !set_impl.destroyed && set_impl.type == .Timestamp {
                query := gles_query_set_get_or_create_query(
                    set_impl,
                    cmd.query_index,
                    state.device_impl,
                    loc,
                )
                if query != 0 {
                    gl.query_counter(query, gl.TIMESTAMP)
                }
            }
        case Begin_Pipeline_Statistics_Query_Cmd, End_Pipeline_Statistics_Query_Cmd:
        // Unsupported queries are rejected during recording.
        case Resolve_Query_Set_Cmd:
            gles_replay_resolve_query_set(state.device_impl, cmd, loc)
        case Set_Compute_Pipeline_Cmd,
             Dispatch_Workgroups_Cmd,
             Dispatch_Workgroups_Indirect_Cmd,
             Begin_Compute_Pass_Cmd,
             End_Compute_Pass_Cmd:
        // Compute is unsupported in WebGL2 and rejected during recording.
        case Transition_Buffer_Cmd, Transition_Texture_Cmd:
        }
    }
    command_allocator_iterator_reset(commands)
}

gles_replay_command_buffer :: proc(
    device_impl: ^Gles_Device_Impl,
    cb: ^Gles_Command_Buffer_Impl,
    loc := #caller_location,
) {
    state := Gles_Replay_State {
        device_impl = device_impl,
        device      = Device(device_impl),
    }
    gles_replay_reset_pass_state(&state)
    gles_replay_commands(&state, &cb.commands, loc)
}

Gles_Submit_Validation_Cache :: struct {
    groups:       [16]Bind_Group,
    group_count:  int,
    buffers:      [32]Buffer,
    buffer_count: int,
}

@(private = "file")
gles_validation_cache_has_group :: proc(
    cache: ^Gles_Submit_Validation_Cache,
    group: Bind_Group,
) -> bool {
    for i in 0 ..< cache.group_count {
        if cache.groups[i] == group {
            return true
        }
    }
    return false
}

@(private = "file")
gles_validation_cache_add_group :: proc(cache: ^Gles_Submit_Validation_Cache, group: Bind_Group) {
    if cache.group_count < len(cache.groups) {
        cache.groups[cache.group_count] = group
        cache.group_count += 1
    }
}

@(private = "file")
gles_validation_cache_has_buffer :: proc(
    cache: ^Gles_Submit_Validation_Cache,
    buffer: Buffer,
) -> bool {
    for i in 0 ..< cache.buffer_count {
        if cache.buffers[i] == buffer {
            return true
        }
    }
    return false
}

@(private = "file")
gles_validation_cache_add_buffer :: proc(cache: ^Gles_Submit_Validation_Cache, buffer: Buffer) {
    if cache.buffer_count < len(cache.buffers) {
        cache.buffers[cache.buffer_count] = buffer
        cache.buffer_count += 1
    }
}

@(private = "file")
gles_submit_check_view :: proc(
    device_impl: ^Gles_Device_Impl,
    view: Texture_View,
    loc := #caller_location,
) -> bool {
    device := Device(device_impl)
    if view == {} {
        gpu_report_validation_error(device, "attachment view is not a live view", loc)
        return false
    }
    view_impl, view_ok := gles_lookup_texture_view(device, view, loc)
    if !view_ok {
        return false
    }
    _, texture_ok := gles_lookup_texture(device, view_impl.texture, loc)
    return texture_ok
}

@(private = "file")
gles_submit_check_buffer :: proc(
    device_impl: ^Gles_Device_Impl,
    buffer: Buffer,
    loc := #caller_location,
) -> bool {
    device := Device(device_impl)
    impl, ok := gles_lookup_buffer(device, buffer, loc)
    if !ok {
        return false
    }
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Active:
        gpu_report_validation_error(device, "buffer is mapped", loc)
        return false
    case Buffer_Map_State_Waiting:
        gpu_report_validation_error(device, "buffer has a pending mapping", loc)
        return false
    case Buffer_Map_State_Init:
        gpu_report_validation_error(device, "buffer is mapped at creation", loc)
        return false
    case Buffer_Map_State_Idle:
    }
    return true
}

@(private = "file")
gles_submit_check_texture :: proc(
    device_impl: ^Gles_Device_Impl,
    texture: Texture,
    loc := #caller_location,
) -> bool {
    _, ok := gles_lookup_texture(Device(device_impl), texture, loc)
    return ok
}

@(private = "file")
gles_submit_check_bind_group :: proc(
    device_impl: ^Gles_Device_Impl,
    group: Bind_Group,
    loc := #caller_location,
) -> bool {
    if group == {} {
        return true
    }
    device := Device(device_impl)
    group_impl, ok := gles_lookup_bind_group(device, group, loc)
    if !ok {
        return false
    }
    valid := true
    for entry in group_impl.entries {
        switch raw in entry.raw {
        case Gles_Raw_Buffer_Binding:
            valid &= gles_submit_check_buffer(device_impl, raw.buffer, loc)
        case Gles_Raw_Texture_Binding:
            valid &= gles_submit_check_texture(device_impl, raw.texture, loc)
        case Gles_Raw_Sampler_Binding:
            _, sampler_ok := gles_lookup_sampler(device, raw.sampler, loc)
            valid &= sampler_ok
        }
    }
    return valid
}

@(private = "file")
gles_validate_submit_buffer :: proc(
    cache: ^Gles_Submit_Validation_Cache,
    device_impl: ^Gles_Device_Impl,
    buffer: Buffer,
    loc := #caller_location,
) -> bool {
    if gles_validation_cache_has_buffer(cache, buffer) {
        return true
    }
    if !gles_submit_check_buffer(device_impl, buffer, loc) {
        return false
    }
    gles_validation_cache_add_buffer(cache, buffer)
    return true
}

@(private = "file")
gles_validate_submit_group :: proc(
    cache: ^Gles_Submit_Validation_Cache,
    device_impl: ^Gles_Device_Impl,
    group: Bind_Group,
    loc := #caller_location,
) -> bool {
    if gles_validation_cache_has_group(cache, group) {
        return true
    }
    if !gles_submit_check_bind_group(device_impl, group, loc) {
        return false
    }
    gles_validation_cache_add_group(cache, group)
    return true
}

gles_validate_submit_commands :: proc(
    device_impl: ^Gles_Device_Impl,
    commands: ^Command_Allocator,
    cache: ^Gles_Submit_Validation_Cache,
    loc := #caller_location,
) -> bool {
    valid := true
    device := Device(device_impl)
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch c in raw_cmd^ {
        case Begin_Render_Pass_Cmd:
            for color in c.color_attachments {
                valid &= gles_submit_check_view(device_impl, color.view, loc)
                if color.resolve_target != {} {
                    valid &= gles_submit_check_view(device_impl, color.resolve_target, loc)
                }
            }
            if ds, has_ds := c.depth_stencil_attachment.?; has_ds {
                valid &= gles_submit_check_view(device_impl, ds.view, loc)
            }
            if c.occlusion_query_set != {} {
                _, query_ok := gles_lookup_query_set(device, c.occlusion_query_set, loc)
                valid &= query_ok
            }
        case Set_Bind_Group_Cmd:
            if c.bind_group != {} {
                valid &= gles_validate_submit_group(cache, device_impl, c.bind_group, loc)
            }
        case Set_Vertex_Buffer_Cmd:
            valid &= gles_validate_submit_buffer(cache, device_impl, c.buffer, loc)
        case Set_Index_Buffer_Cmd:
            valid &= gles_validate_submit_buffer(cache, device_impl, c.buffer, loc)
        case Copy_Buffer_To_Buffer_Cmd:
            valid &= gles_validate_submit_buffer(cache, device_impl, c.src, loc)
            valid &= gles_validate_submit_buffer(cache, device_impl, c.dst, loc)
        case Copy_Buffer_To_Texture_Cmd:
            valid &= gles_validate_submit_buffer(cache, device_impl, c.src.buffer, loc)
            valid &= gles_submit_check_texture(device_impl, c.dst.texture, loc)
        case Copy_Texture_To_Buffer_Cmd:
            valid &= gles_submit_check_texture(device_impl, c.src.texture, loc)
            valid &= gles_validate_submit_buffer(cache, device_impl, c.dst.buffer, loc)
        case Copy_Texture_To_Texture_Cmd:
            valid &= gles_submit_check_texture(device_impl, c.src.texture, loc)
            valid &= gles_submit_check_texture(device_impl, c.dst.texture, loc)
        case Clear_Buffer_Cmd:
            valid &= gles_validate_submit_buffer(cache, device_impl, c.dst, loc)
        case Clear_Texture_Cmd:
            valid &= gles_submit_check_texture(device_impl, c.dst, loc)
        case Resolve_Query_Set_Cmd:
            _, query_ok := gles_lookup_query_set(device, c.query_set, loc)
            valid &= query_ok
            valid &= gles_validate_submit_buffer(cache, device_impl, c.destination, loc)
        case Execute_Bundle_Cmd:
            bundle_impl, bundle_ok := gles_render_bundle_lookup(device, c.bundle, loc)
            if !bundle_ok {
                valid = false
            } else if bundle_impl != nil {
                valid &= gles_validate_submit_commands(
                    device_impl,
                    &bundle_impl.commands,
                    cache,
                    loc,
                )
            }
        }
    }
    return valid
}
