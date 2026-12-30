#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:fmt"
import "core:log"
import "core:mem"
import gl "lib/gl"

/*
WebGL2 command-buffer replay and submit validation.

Replays recorded `Command_Allocator` streams onto the single WebGL2 context:
render-pass attachment setup and load-op clears, pipeline/bind-group/vertex
state translation, draws, buffer and texture copies and clears, query
begin/end/resolve, and pre-resolved render-bundle replay. `gl_validate_submit_commands`
probes every top-level resource a recorded command references before any GL
call runs; immutable bundle resources are validated at record time and retained
by the bundle.
*/

/*
One vertex buffer slot captured by `Set_Vertex_Buffer_Cmd` during replay.

Holds the native GL buffer plus the byte window and bind flag used to derive
attribute pointers when a draw is issued.
*/
GL_Replay_Vertex_Buffer :: struct {
    // Native WebGL2 buffer name, or 0 when nothing is bound.
    gl_buffer: gl.Buffer,
    // Byte offset of the bound range inside the buffer.
    offset:    u64,
    // Size in bytes of the bound range.
    size:      u64,
    // Whether this slot has been bound in the current pass.
    bound:     bool,
}

/*
One index buffer captured by `Set_Index_Buffer_Cmd` during replay.

Carries the native GL buffer, the bound byte window, the index width and the
bind flag used by indexed draws.
*/
GL_Replay_Index_Buffer :: struct {
    // Native WebGL2 buffer name, or 0 when nothing is bound.
    gl_buffer: gl.Buffer,
    // Byte offset of the bound range inside the buffer.
    offset:    u64,
    // Size in bytes of the bound range.
    size:      u64,
    // Index width: `.Uint16` selects 16-bit indices, anything else 32-bit.
    format:    Index_Format,
    // Whether an index buffer has been bound in the current pass.
    bound:     bool,
}

/*
Sampled texture state captured for one texture unit during replay.

The GL texture object owns `TEXTURE_BASE_LEVEL` / `TEXTURE_MAX_LEVEL`, so the
replay cache records the last applied selector to restore the whole-texture
range when the unit is rebound or the pass ends.
*/
GL_Replay_Texture_Unit :: struct {
    // Native GL texture currently bound on the unit, or zero.
    texture:    gl.Texture,
    // GL target the texture was bound to, or zero.
    target:     u32,
    // Full mip count of the backing texture.
    mip_count:  u32,
    // Applied `TEXTURE_BASE_LEVEL`.
    base_level: i32,
    // Applied `TEXTURE_MAX_LEVEL`.
    max_level:  i32,
}

/*
Resolved render-bundle operations replayed without handle-table lookups.
*/
GL_Bundle_Set_Pipeline_Op :: struct {
    pipeline: ^GL_Render_Pipeline_Impl,
}

/*
Resolved bind-group bind recorded in a render bundle.
*/
GL_Bundle_Set_Bind_Group_Op :: struct {
    index:   u32,
    group:   ^GL_Bind_Group_Impl,
    offsets: []u32,
}

/*
Resolved vertex-buffer bind recorded in a render bundle.
*/
GL_Bundle_Set_Vertex_Buffer_Op :: struct {
    slot:      u32,
    gl_buffer: gl.Buffer,
    offset:    u64,
    size:      u64,
}

/*
Resolved index-buffer bind recorded in a render bundle.
*/
GL_Bundle_Set_Index_Buffer_Op :: struct {
    gl_buffer: gl.Buffer,
    offset:    u64,
    size:      u64,
    format:    Index_Format,
}

/*
Resolved non-indexed draw recorded in a render bundle.
*/
GL_Bundle_Draw_Op :: struct {
    vertex_count:   u32,
    instance_count: u32,
    first_vertex:   u32,
    first_instance: u32,
}

/*
Resolved indexed draw recorded in a render bundle.
*/
GL_Bundle_Draw_Indexed_Op :: struct {
    index_count:    u32,
    instance_count: u32,
    first_index:    u32,
    base_vertex:    i32,
    first_instance: u32,
}

/*
Resolved indirect draw recorded in a render bundle.
*/
GL_Bundle_Draw_Indirect_Op :: struct {
    buffer_impl: ^GL_Buffer_Impl,
    gl_buffer:   gl.Buffer,
    offset:      u64,
    family:      Draw_Command_Family,
}

/*
Resolved immediate-data write recorded in a render bundle.
*/
GL_Bundle_Set_Immediate_Op :: struct {
    offset: u32,
    data:   []u8,
}

/*
One pre-resolved render-bundle replay operation.
*/
GL_Bundle_Op :: union {
    GL_Bundle_Set_Pipeline_Op,
    GL_Bundle_Set_Bind_Group_Op,
    GL_Bundle_Set_Vertex_Buffer_Op,
    GL_Bundle_Set_Index_Buffer_Op,
    GL_Bundle_Set_Immediate_Op,
    GL_Bundle_Draw_Op,
    GL_Bundle_Draw_Indexed_Op,
    GL_Bundle_Draw_Indirect_Op,
}

/*
One deferred color-attachment resolve requested by a render pass.

The resolve is deferred to the end of the pass, once every draw has finished
writing into the multisampled source attachment.
*/
GL_Replay_Resolve_Attachment :: struct {
    // Color attachment point the resolved pixels are read from.
    attachment: u32,
    // Single-sampled view that receives the resolved pixels.
    dst:        Texture_View,
}

/*
Mutable replay state for one command-buffer submission.

Caches the state WebGL2 keeps between commands: the active pipeline, pass
extents, bound groups with their dynamic offsets, vertex and index buffers,
deferred resolves, stencil reference, blend constant, enabled vertex attribute
arrays and the active occlusion query.
*/
GL_Replay_State :: struct {
    // Device whose GL objects and tables are replayed.
    device_impl:                ^GL_Device_Impl,
    // Public device handle paired with `device_impl`.
    device:                     Device,
    // Pipeline bound by the most recent `Set_Render_Pipeline_Cmd`.
    pipeline:                   ^GL_Render_Pipeline_Impl,
    // Compute pipeline bound by the most recent `Set_Compute_Pipeline_Cmd`.
    compute_pipeline:           ^GL_Compute_Pipeline_Impl,
    // Whether replay is currently inside a compute pass.
    is_computing:               bool,
    // Width of the open render pass in pixels.
    pass_width:                 u32,
    // Height of the open render pass in pixels.
    pass_height:                u32,
    // Bind group bound at each bind group index, nil when unbound.
    bound_groups:               [MAX_BIND_GROUPS]^GL_Bind_Group_Impl,
    // Dynamic offsets recorded with each bound group.
    group_offsets:              [MAX_BIND_GROUPS][]u32,
    // Bitmask of bind group slots whose GL bindings must be refreshed before
    // the next draw or dispatch.
    dirty_bind_groups:          u32,
    // Whether the active pipeline's bind groups have been fully applied to GL.
    bind_groups_applied:        bool,
    // Vertex buffer slot state captured from `Set_Vertex_Buffer_Cmd`.
    vertex_buffers:             [MAX_VERTEX_BUFFERS]GL_Replay_Vertex_Buffer,
    // Index buffer state captured from `Set_Index_Buffer_Cmd`.
    index_buffer:               GL_Replay_Index_Buffer,
    // Color-attachment resolves deferred until the pass ends.
    resolve_attachments:        [MAX_COLOR_ATTACHMENTS]GL_Replay_Resolve_Attachment,
    // Number of valid entries in `resolve_attachments`.
    resolve_count:              int,
    // Current stencil reference value.
    stencil_reference:          u32,
    // Current blend constant color.
    blend_constant:             [4]f32,
    // CPU copy of the current immediate-data block.
    immediate_data:             [MAX_IMMEDIATE_DATA_BYTES]u8,
    // Sampled texture state applied to each texture unit.
    texture_units:              [GL_MAX_TEXTURE_SLOTS]GL_Replay_Texture_Unit,
    // Whether the current render pass framebuffer is incomplete.
    pass_incomplete:            bool,
    // Bitmask of the vertex attribute arrays enabled by the last draw.
    enabled_attribs:            u32,
    // Vertex-buffer slots changed since the last attribute setup.
    dirty_vertex_slots:         u32,
    // Pipeline that produced the current vertex-attribute setup.
    attribute_pipeline:         ^GL_Render_Pipeline_Impl,
    // First-instance value used by the current vertex-attribute setup.
    attribute_first_instance:   u32,
    // Occlusion query set of the open render pass.
    occlusion_query_set:        Query_Set,
    // Native GL query currently recording an occlusion query, or 0.
    active_occlusion_query:     gl.Query,
    // Whether `active_occlusion_query` is recording.
    has_active_occlusion_query: bool,
}

/*
Clears the per-pass portion of the replay state cache.

Inputs:

- `state`: Replay state reset for a newly started render pass.

Note:

- Keeps the device fields; every pass-scoped binding, resolve and query field
  returns to its zero value.
*/
@(private = "file")
gl_replay_restore_texture_views :: proc(state: ^GL_Replay_State) {
    // Restore the whole-texture mip range of every unit a view selector changed.
    for unit in 0 ..< GL_MAX_TEXTURE_SLOTS {
        entry := state.texture_units[unit]
        if entry.texture == 0 ||
           entry.target == 0 ||
           entry.target == gl.TEXTURE_2D_MULTISAMPLE {
            continue
        }
        full_max := i32(max(entry.mip_count, 1)) - 1
        if entry.base_level == 0 && entry.max_level == full_max {
            continue
        }
        gl.active_texture(gl.TEXTURE0 + u32(unit))
        gl.bind_texture(entry.target, entry.texture)
        gl.tex_parameter_i32(entry.target, gl.TEXTURE_BASE_LEVEL, 0)
        gl.tex_parameter_i32(entry.target, gl.TEXTURE_MAX_LEVEL, full_max)
    }
    state.texture_units = {}
}

@(private = "file")
gl_replay_reset_pass_state :: proc(state: ^GL_Replay_State) {
    // Restore sampler-visible texture state before dropping the pass cache.
    gl_replay_restore_texture_views(state)
    // Drop every binding, resolve and query recorded by the previous pass.
    state.pipeline = nil
    state.compute_pipeline = nil
    state.is_computing = false
    state.pass_incomplete = false
    state.pass_width = 0
    state.pass_height = 0
    state.bound_groups = {}
    state.group_offsets = {}
    state.dirty_bind_groups = 0
    state.bind_groups_applied = false
    state.vertex_buffers = {}
    state.index_buffer = {}
    state.resolve_attachments = {}
    state.resolve_count = 0
    state.stencil_reference = 0
    state.blend_constant = {}
    state.enabled_attribs = 0
    state.dirty_vertex_slots = 0
    state.attribute_pipeline = nil
    state.attribute_first_instance = 0
    state.occlusion_query_set = {}
    state.active_occlusion_query = {}
    state.has_active_occlusion_query = false
}

/*
Detaches any texture or renderbuffer from a framebuffer attachment point.

Inputs:

- `fbo_target`: Framebuffer target, `gl.READ_FRAMEBUFFER` or `gl.DRAW_FRAMEBUFFER`.
- `attachment`: Attachment point to clear, such as `gl.COLOR_ATTACHMENT0`.

Note:

- Both object kinds are detached because WebGL2 has a single per-point
  attachment and does not report which kind occupies it.
*/
@(private = "file")
gl_replay_detach_attachment :: proc(fbo_target: u32, attachment: u32) {
    // A null texture or renderbuffer name detaches whatever is attached.
    gl.framebuffer_texture_2d(fbo_target, attachment, gl.TEXTURE_2D, {}, 0)
    gl.framebuffer_renderbuffer(fbo_target, attachment, gl.RENDERBUFFER, {})
}

@(private = "file")
gl_replay_detach_all_attachments :: proc(fbo_target: u32) {
    for i in 0 ..< MAX_COLOR_ATTACHMENTS {
        gl_replay_detach_attachment(fbo_target, gl.COLOR_ATTACHMENT0 + u32(i))
    }
    gl_replay_detach_attachment(fbo_target, gl.DEPTH_STENCIL_ATTACHMENT)
    gl_replay_detach_attachment(fbo_target, gl.DEPTH_ATTACHMENT)
    gl_replay_detach_attachment(fbo_target, gl.STENCIL_ATTACHMENT)
}

/*
Attaches a depth/stencil texture or renderbuffer subresource to a framebuffer.

Inputs:

- `fbo_target`: Framebuffer target being modified.
- `tex`: Texture whose subresource is attached.
- `attachment`: Attachment point selected from the texture format aspects.
- `mip`: Mip level to attach.
- `layer`: Array layer, cube face or 3D depth slice to attach.
*/
@(private = "file")
gl_replay_attach_depth_stencil :: proc(
    fbo_target: u32,
    tex: ^GL_Texture_Impl,
    attachment: u32,
    mip: u32,
    layer: u32,
) {
    if tex.is_renderbuffer {
        gl.framebuffer_renderbuffer(fbo_target, attachment, gl.RENDERBUFFER, tex.gl_renderbuffer)
        return
    }
    switch tex.target {
    case gl.TEXTURE_1D:
        gl.framebuffer_texture_1d(
            fbo_target,
            attachment,
            gl.TEXTURE_1D,
            tex.gl_texture,
            i32(mip),
        )
    case gl.TEXTURE_2D_MULTISAMPLE:
        gl.framebuffer_texture_2d(
            fbo_target,
            attachment,
            gl.TEXTURE_2D_MULTISAMPLE,
            tex.gl_texture,
            i32(mip),
        )
    case gl.TEXTURE_2D_ARRAY, gl.TEXTURE_CUBE_MAP_ARRAY, gl.TEXTURE_3D:
        gl.framebuffer_texture_layer(fbo_target, attachment, tex.gl_texture, i32(mip), i32(layer))
    case gl.TEXTURE_CUBE_MAP:
        face := gl.TEXTURE_CUBE_MAP_POSITIVE_X + (layer % 6)
        gl.framebuffer_texture_2d(fbo_target, attachment, face, tex.gl_texture, i32(mip))
    case:
        gl.framebuffer_texture_2d(
            fbo_target,
            attachment,
            gl.TEXTURE_2D,
            tex.gl_texture,
            i32(mip),
        )
    }
}

/*
Copies whole depth/stencil subresources with glBlitFramebuffer.

Inputs:

- `device_impl`: Device owning the shared scratch framebuffers.
- `src`/`dst`: Backing texture implementations of the copy.
- `cmd`: Recorded copy command with subresource origins and extent.
- `loc`: Caller location reported by handle lookups.

Note:

- Depth and stencil blits must use identical rectangles and NEAREST
  filtering; depth/stencil blits cannot be emulated by texel copies.
- Each layer attaches to `copy_fbo` as the read source and `draw_fbo` as the
  write destination, then detaches before moving to the next layer.
*/
@(private = "file")
gl_replay_copy_depth_stencil_texture :: proc(
    device_impl: ^GL_Device_Impl,
    src: ^GL_Texture_Impl,
    dst: ^GL_Texture_Impl,
    cmd: Copy_Texture_To_Texture_Cmd,
    loc := #caller_location,
) {
    device := Device(device_impl)
    aspects := _texture_copy_aspects(src.desc.format, cmd.src.aspect)
    if card(aspects) == 0 {
        aspects = texture_format_aspects_from(src.desc.format)
    }
    attach_point: u32
    if .Depth in aspects && .Stencil in aspects {
        attach_point = gl.DEPTH_STENCIL_ATTACHMENT
    } else if .Depth in aspects {
        attach_point = gl.DEPTH_ATTACHMENT
    } else {
        attach_point = gl.STENCIL_ATTACHMENT
    }
    mask: u32
    if .Depth in aspects {
        mask |= gl.DEPTH_BUFFER_BIT
    }
    if .Stencil in aspects {
        mask |= gl.STENCIL_BUFFER_BIT
    }
    if mask == 0 {
        gpu_report_validation_error(device, "depth/stencil copy selects no aspect", loc)
        return
    }

    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.copy_fbo)
    gl.bind_framebuffer(gl.DRAW_FRAMEBUFFER, device_impl.draw_fbo)
    gl_replay_detach_all_attachments(gl.READ_FRAMEBUFFER)
    gl_replay_detach_all_attachments(gl.DRAW_FRAMEBUFFER)
    gl.read_buffer(gl.NONE)
    none := [1]u32{gl.NONE}
    gl.draw_buffers(none[:])
    gl.disable(gl.SCISSOR_TEST)
    gl.depth_mask(true)
    gl.stencil_mask(0xFFFF_FFFF)

    width := i32(cmd.size.width)
    height := i32(cmd.size.height)
    for z in 0 ..< cmd.size.depth_or_array_layers {
        gl_replay_attach_depth_stencil(
            gl.READ_FRAMEBUFFER,
            src,
            attach_point,
            cmd.src.mip_level,
            cmd.src.origin.z + z,
        )
        gl_replay_attach_depth_stencil(
            gl.DRAW_FRAMEBUFFER,
            dst,
            attach_point,
            cmd.dst.mip_level,
            cmd.dst.origin.z + z,
        )
        if !gl_check_framebuffer_complete(
            device,
            gl.READ_FRAMEBUFFER,
            "depth/stencil copy source",
            loc,
        ) ||
           !gl_check_framebuffer_complete(
               device,
               gl.DRAW_FRAMEBUFFER,
               "depth/stencil copy destination",
               loc,
           ) {
            break
        }
        gl.blit_framebuffer(
            0,
            0,
            width,
            height,
            0,
            0,
            width,
            height,
            mask,
            gl.NEAREST,
        )
        gl_replay_detach_all_attachments(gl.READ_FRAMEBUFFER)
        gl_replay_detach_all_attachments(gl.DRAW_FRAMEBUFFER)
    }

    gl_replay_detach_all_attachments(gl.READ_FRAMEBUFFER)
    gl_replay_detach_all_attachments(gl.DRAW_FRAMEBUFFER)
    gl.bind_framebuffer(gl.FRAMEBUFFER, {})
}

/*
Checks that the currently bound framebuffer is complete.

Inputs:

- `device`: Device that receives the validation error.
- `target`: Framebuffer target to query.
- `description`: Short label naming the framebuffer kind.
- `loc`: Caller location reported with the error.

Returns:

- `true` when the GL status is `FRAMEBUFFER_COMPLETE`.
*/
@(require_results)
gl_check_framebuffer_complete :: proc(
    device: Device,
    target: u32,
    description: string,
    loc := #caller_location,
) -> bool {
    status := gl.check_framebuffer_status(target)
    if status == gl.FRAMEBUFFER_COMPLETE {
        return true
    }
    msg := fmt.tprintf("GL %s framebuffer is incomplete (status 0x%x)", description, status)
    log.errorf("%s", msg, location = loc)
    gpu_report_validation_error(device, msg, loc)
    return false
}

/*
Attaches one texture view to a framebuffer attachment point.

Inputs:

- `fbo_target`: Framebuffer target, `gl.READ_FRAMEBUFFER` or `gl.DRAW_FRAMEBUFFER`.
- `attachment`: Attachment point such as `gl.COLOR_ATTACHMENT0`.
- `view`: Texture view whose subresource is attached.
- `depth_slice`: Depth slice inside a 3D view, or `DEPTH_SLICE_UNDEFINED`.
- `loc`: Caller location reported by handle lookups.
*/
@(private = "file")
gl_replay_attach_view :: proc(
    fbo_target: u32,
    attachment: u32,
    view: Texture_View,
    depth_slice: u32 = DEPTH_SLICE_UNDEFINED,
    loc := #caller_location,
) {
    view_impl := gl_texture_view_get_impl(view, loc)
    tex_impl := gl_texture_get_impl(view_impl.texture, loc)
    // Renderbuffer-backed views (multisampled or stencil-only) attach the
    // renderbuffer object instead of a texture level.
    if tex_impl.is_renderbuffer {
        gl.framebuffer_renderbuffer(
            fbo_target,
            attachment,
            gl.RENDERBUFFER,
            tex_impl.gl_renderbuffer,
        )
        return
    }
    // Resolve the mip level and base layer the view selects, offset by the
    // depth slice requested for a 3D attachment.
    mip := i32(view_impl.selector.mip_start)
    layer := view_impl.selector.layer_start
    if depth_slice != DEPTH_SLICE_UNDEFINED {
        layer += depth_slice
    }
    // Multiview views attach every layer of the view in one attachment.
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
    // Single-layer attachments pick the target matching the backing texture:
    // cube faces use the face target, array/3D textures attach one layer.
    switch tex_impl.target {
    case gl.TEXTURE_2D:
        gl.framebuffer_texture_2d(fbo_target, attachment, gl.TEXTURE_2D, tex_impl.gl_texture, mip)
    case gl.TEXTURE_2D_MULTISAMPLE:
        gl.framebuffer_texture_2d(
            fbo_target,
            attachment,
            gl.TEXTURE_2D_MULTISAMPLE,
            tex_impl.gl_texture,
            mip,
        )
    case gl.TEXTURE_CUBE_MAP:
        face := gl.TEXTURE_CUBE_MAP_POSITIVE_X + (layer % 6)
        gl.framebuffer_texture_2d(fbo_target, attachment, face, tex_impl.gl_texture, mip)
    case gl.TEXTURE_2D_ARRAY, gl.TEXTURE_CUBE_MAP_ARRAY, gl.TEXTURE_3D:
        gl.framebuffer_texture_layer(fbo_target, attachment, tex_impl.gl_texture, mip, i32(layer))
    case:
        gl.framebuffer_texture_2d(fbo_target, attachment, gl.TEXTURE_2D, tex_impl.gl_texture, mip)
    }
}

/*
Starts replay of a render pass: attachments, load-op clears and baseline state.

Inputs:

- `state`: Replay state for the submission.
- `cmd`: Recorded begin-render-pass command with attachments and pass extents.
- `loc`: Caller location reported by handle lookups.

Note:

- Every attachment of the shared draw framebuffer is detached before the pass
  views are attached, so views from earlier passes are never retained.
*/
@(private = "file")
gl_replay_begin_pass :: proc(
    state: ^GL_Replay_State,
    cmd: Begin_Render_Pass_Cmd,
    loc := #caller_location,
) {
    device_impl := state.device_impl
    // Reset the pass-scoped state cache before configuring the new pass.
    gl_replay_reset_pass_state(state)
    state.pass_width = cmd.width
    state.pass_height = cmd.height
    state.occlusion_query_set = cmd.occlusion_query_set

    // Detach stale attachments so only this pass's views stay attached.
    gl.bind_framebuffer(gl.FRAMEBUFFER, device_impl.draw_fbo)
    for i in 0 ..< MAX_COLOR_ATTACHMENTS {
        gl_replay_detach_attachment(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0 + u32(i))
    }
    gl_replay_detach_attachment(gl.FRAMEBUFFER, gl.DEPTH_STENCIL_ATTACHMENT)
    gl_replay_detach_attachment(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT)
    gl_replay_detach_attachment(gl.FRAMEBUFFER, gl.STENCIL_ATTACHMENT)

    // Attach the color views and remember the resolve targets to run once the
    // pass ends.
    color_count := len(cmd.color_attachments)
    for color, i in cmd.color_attachments {
        attachment := gl.COLOR_ATTACHMENT0 + u32(i)
        gl_replay_attach_view(gl.FRAMEBUFFER, attachment, color.view, color.depth_slice, loc)
        if color.resolve_target != {} && state.resolve_count < len(state.resolve_attachments) {
            state.resolve_attachments[state.resolve_count] = GL_Replay_Resolve_Attachment {
                attachment = attachment,
                dst        = color.resolve_target,
            }
            state.resolve_count += 1
        }
    }
    // Attach the depth/stencil view at the point its format aspects select.
    if ds, has_ds := cmd.depth_stencil_attachment.?; has_ds {
        view_impl := gl_texture_view_get_impl(ds.view, loc)
        aspects := texture_format_aspects_from(view_impl.format)
        attachment: u32
        if .Depth in aspects && .Stencil in aspects {
            attachment = gl.DEPTH_STENCIL_ATTACHMENT
        } else if .Depth in aspects {
            attachment = gl.DEPTH_ATTACHMENT
        } else {
            attachment = gl.STENCIL_ATTACHMENT
        }
        gl_replay_attach_view(gl.FRAMEBUFFER, attachment, ds.view, DEPTH_SLICE_UNDEFINED, loc)
    }

    // Tell GL which color attachment points the fragment shader may write.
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

    // An incomplete attachment set cannot produce fragments; report it and
    // skip the pass's draws instead of leaving GL errors pending.
    if !gl_check_framebuffer_complete(Device(device_impl), gl.FRAMEBUFFER, "render pass", loc) {
        state.pass_incomplete = true
        state.resolve_count = 0
        state.resolve_attachments = {}
        return
    }

    // Reset fixed-function state to the WebGPU pass defaults; the pipeline
    // applied inside the pass overrides whatever it needs.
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

    // Apply color load ops while the scissor rectangle is still the pass
    // rectangle, so the clear is limited to the pass area.
    for color, i in cmd.color_attachments {
        if color.ops.load != .Clear {
            continue
        }
        view_impl := gl_texture_view_get_impl(color.view, loc)
        clear := color.ops.clear_value
        // Integer render targets need an integer clear entry point; float
        // targets take the f32 path.
        is_int, is_signed := gl_format_is_int_render_target(view_impl.format)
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

    // Apply depth/stencil load ops. These clears must ignore the scissor
    // rectangle, so SCISSOR_TEST is temporarily disabled.
    if ds, has_ds := cmd.depth_stencil_attachment.?; has_ds {
        view_impl := gl_texture_view_get_impl(ds.view, loc)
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

    // Draws use the device VAO, which carries the attribute state.
    gl.bind_vertex_array(device_impl.main_vao)
}

/*
Resolves one multisampled color attachment into its single-sampled target.

Inputs:

- `state`: Replay state holding the pass extents.
- `resolve`: Attachment point and destination view of the resolve.
- `loc`: Caller location reported by handle lookups.

Note:

- Blits from the pass attachment in `draw_fbo` into `copy_fbo`, then detaches
  the copy target again; the caller restores the framebuffer bindings.
*/
@(private = "file")
gl_replay_resolve_attachment :: proc(
    state: ^GL_Replay_State,
    resolve: GL_Replay_Resolve_Attachment,
    loc := #caller_location,
) {
    device_impl := state.device_impl
    // Read from the pass attachment, write into the copy framebuffer.
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.draw_fbo)
    gl.read_buffer(resolve.attachment)
    gl.bind_framebuffer(gl.DRAW_FRAMEBUFFER, device_impl.copy_fbo)
    gl_replay_detach_attachment(gl.DRAW_FRAMEBUFFER, gl.COLOR_ATTACHMENT0)
    gl_replay_attach_view(
        gl.DRAW_FRAMEBUFFER,
        gl.COLOR_ATTACHMENT0,
        resolve.dst,
        DEPTH_SLICE_UNDEFINED,
        loc,
    )
    // The blit needs draw buffer 0 pointing at the resolve target, scissor
    // disabled and the color write mask fully open.
    single := [1]u32{gl.COLOR_ATTACHMENT0}
    gl.draw_buffers(single[:])
    if !gl_check_framebuffer_complete(
        Device(device_impl),
        gl.DRAW_FRAMEBUFFER,
        "resolve destination",
        loc,
    ) {
        gl_replay_detach_attachment(gl.DRAW_FRAMEBUFFER, gl.COLOR_ATTACHMENT0)
        return
    }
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
    // Release the resolve target so no texture stays attached to `copy_fbo`.
    gl_replay_detach_attachment(gl.DRAW_FRAMEBUFFER, gl.COLOR_ATTACHMENT0)
}

/*
Ends replay of a render pass: deferred resolves, attribute cleanup and reset.

Inputs:

- `state`: Replay state of the pass being closed.
- `loc`: Caller location reported by handle lookups.

Note:

- Runs every deferred color resolve, disables the vertex attribute arrays the
  pass enabled and drops the pipeline and bind group bindings.
*/
@(private = "file")
gl_replay_end_pass :: proc(state: ^GL_Replay_State, loc := #caller_location) {
    // Resolves run after the last draw so the multisampled source is complete.
    if state.resolve_count > 0 {
        for i in 0 ..< state.resolve_count {
            gl_replay_resolve_attachment(state, state.resolve_attachments[i], loc)
        }
        state.resolve_count = 0
        state.resolve_attachments = {}
        // Restore the whole-framebuffer binding and the default read buffer.
        gl.bind_framebuffer(gl.FRAMEBUFFER, state.device_impl.draw_fbo)
        gl.read_buffer(gl.COLOR_ATTACHMENT0)
    }
    // Disable the attribute arrays this pass enabled so the next pass starts
    // from a clean VAO.
    if state.enabled_attribs != 0 {
        for bit in 0 ..< 32 {
            if state.enabled_attribs & (u32(1) << u32(bit)) != 0 {
                gl.disable_vertex_attrib_array(u32(bit))
            }
        }
        state.enabled_attribs = 0
    }
    // Drop the cached pipeline and bind group bindings.
    state.pipeline = nil
    state.bound_groups = {}
    state.group_offsets = {}
    state.dirty_bind_groups = 0
    state.bind_groups_applied = false
}

/*
Re-applies the bound pipeline's stencil compare functions.

Inputs:

- `state`: Replay state whose cached stencil reference is applied.

Note:

- Used by `Set_Stencil_Reference_Cmd` so the new reference reaches the front and
  back face functions without re-applying the whole pipeline.
*/
@(private = "file")
gl_replay_apply_stencil_func :: proc(state: ^GL_Replay_State) {
    pipeline := state.pipeline
    // Nothing to update until a pipeline with stencil state is bound.
    if pipeline == nil || !pipeline.has_stencil {
        return
    }
    s, has_s := pipeline.stencil.?
    if !has_s {
        return
    }
    // Both faces share the pass-wide reference value.
    reference := i32(state.stencil_reference)
    gl.stencil_func_separate(gl.FRONT, s.front.func, reference, s.front.mask_read)
    gl.stencil_func_separate(gl.BACK, s.back.func, reference, s.back.mask_read)
}

/*
Returns the pipeline layout used by the active render or compute pipeline.
*/
@(private = "file")
gl_replay_current_layout :: proc(state: ^GL_Replay_State) -> ^GL_Pipeline_Layout_Impl {
    if state.compute_pipeline != nil {
        return state.compute_pipeline.layout_impl
    }
    if state.pipeline != nil {
        return state.pipeline.layout_impl
    }
    return nil
}

/*
Returns the sampler map of the active render or compute pipeline.
*/
@(private = "file")
gl_replay_current_sampler_map :: proc(
    state: ^GL_Replay_State,
) -> ^[GL_MAX_TEXTURE_SLOTS]i32 {
    if state.compute_pipeline != nil {
        return &state.compute_pipeline.sampler_map
    }
    if state.pipeline != nil {
        return &state.pipeline.sampler_map
    }
    return nil
}

/*
Returns the texture-unit source table of the active render or compute pipeline.
*/
@(private = "file")
gl_replay_current_texture_sources :: proc(
    state: ^GL_Replay_State,
) -> ^[GL_MAX_TEXTURE_SLOTS]GL_Texture_Unit_Source {
    if state.compute_pipeline != nil {
        return &state.compute_pipeline.texture_sources
    }
    if state.pipeline != nil {
        return &state.pipeline.texture_sources
    }
    return nil
}

/*
Binds one sampled texture view to one texture unit.

Inputs:

- `state`: Replay state owning the cached texture-unit state.
- `unit`: Destination texture unit.
- `raw`: Validated texture-view binding to apply.

Note:

- Restores a previously customised texture before replacing it and applies the
  view selector's mip range to the texture object.
*/
@(private = "file")
gl_replay_bind_texture_unit :: proc(
    state: ^GL_Replay_State,
    unit: u32,
    raw: GL_Raw_Texture_Binding,
) {
    if unit >= GL_MAX_TEXTURE_SLOTS || raw.texture_impl == nil {
        return
    }
    target := raw.texture_impl.target
    gl.active_texture(gl.TEXTURE0 + unit)
    // Restore a previously customised texture before replacing it.
    previous := state.texture_units[unit]
    previous_full_max := i32(max(previous.mip_count, 1)) - 1
    if previous.texture != 0 &&
       previous.texture != raw.texture_impl.gl_texture &&
       previous.target != 0 &&
       previous.target != gl.TEXTURE_2D_MULTISAMPLE &&
       (previous.base_level != 0 || previous.max_level != previous_full_max) {
        gl.bind_texture(previous.target, previous.texture)
        gl.tex_parameter_i32(previous.target, gl.TEXTURE_BASE_LEVEL, 0)
        gl.tex_parameter_i32(previous.target, gl.TEXTURE_MAX_LEVEL, previous_full_max)
    }
    gl.bind_texture(target, raw.texture_impl.gl_texture)
    // Apply the view's mip range to the texture object.
    base_level: i32 = 0
    max_level: i32 = i32(max(raw.texture_impl.desc.mip_level_count, 1)) - 1
    selector := Texture_Selector{}
    if raw.view_impl != nil {
        selector = raw.view_impl.selector
        if selector.mip_count > 0 {
            base_level = i32(selector.mip_start)
            max_level = i32(selector.mip_start + selector.mip_count) - 1
        }
    }
    if target == gl.TEXTURE_2D_MULTISAMPLE {
        base_level = 0
        max_level = 0
    } else {
        gl.tex_parameter_i32(target, gl.TEXTURE_BASE_LEVEL, base_level)
        gl.tex_parameter_i32(target, gl.TEXTURE_MAX_LEVEL, max_level)
    }
    state.texture_units[unit] = GL_Replay_Texture_Unit {
        texture    = raw.texture_impl.gl_texture,
        target     = target,
        mip_count  = raw.texture_impl.desc.mip_level_count,
        base_level = base_level,
        max_level  = max_level,
    }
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

/*
Binds one group slot's entries and collects its sampler bindings.

Returns a bitmask of the sampler slots written into `samplers`, so callers can
update only the texture units paired with the changed group.
*/
@(private = "file")
gl_replay_bind_group_entries :: proc(
    state: ^GL_Replay_State,
    group_index: u32,
    samplers: ^[GL_MAX_SAMPLER_SLOTS]gl.Sampler,
) -> u32 {
    layout := gl_replay_current_layout(state)
    if layout == nil {
        return 0
    }
    group_impl := state.bound_groups[group_index]
    if group_impl == nil {
        return 0
    }
    offsets := state.group_offsets[group_index]
    dynamic_index := 0
    sampler_mask: u32

    // Bind only the entries belonging to this group.
    for entry in group_impl.entries {
        layout_entry, found := gl_layout_find_entry(layout, group_index, entry.binding)
        if !found {
            continue
        }
        switch entry.kind {
        case .Uniform_Buffer, .Storage_Buffer:
            raw := entry.raw.(GL_Raw_Buffer_Binding)
            offset := raw.offset
            if raw.is_dynamic {
                if dynamic_index < len(offsets) {
                    offset += u64(offsets[dynamic_index])
                }
                dynamic_index += 1
            }
            if raw.gl_buffer != 0 && raw.size > 0 {
                target: u32 = gl.UNIFORM_BUFFER
                if entry.kind == .Storage_Buffer {
                    target = gl.SHADER_STORAGE_BUFFER
                }
                gl.bind_buffer_range(
                    target,
                    layout_entry.slot,
                    raw.gl_buffer,
                    i32(offset),
                    i32(raw.size),
                )
            }
        case .Storage_Texture:
            raw := entry.raw.(GL_Raw_Texture_Binding)
            unit := layout_entry.slot
            if unit < GL_MAX_IMAGE_SLOTS && raw.texture_impl != nil && raw.view_impl != nil {
                access: u32 = gl.WRITE_ONLY
                #partial switch layout_entry.storage_access {
                case .Read_Only:
                    access = gl.READ_ONLY
                case .Read_Write, .Atomic:
                    access = gl.READ_WRITE
                }
                layered :=
                    raw.view_impl.dimension == .D2_Array || raw.view_impl.dimension == .D3
                layer: i32 = 0
                if !layered {
                    layer = i32(raw.view_impl.selector.layer_start)
                }
                gl.bind_image_texture(
                    unit,
                    raw.texture_impl.gl_texture,
                    i32(raw.view_impl.selector.mip_start),
                    layered,
                    layer,
                    access,
                    raw.texture_impl.format_desc.internal,
                )
            }
        case .Texture:
            raw := entry.raw.(GL_Raw_Texture_Binding)
            gl_replay_bind_texture_unit(state, layout_entry.slot, raw)
            // Bind the same view to every extra unit the program paired with
            // another sampler on this texture binding.
            sources := gl_replay_current_texture_sources(state)
            if sources != nil {
                for unit in 0 ..< GL_MAX_TEXTURE_SLOTS {
                    if u32(unit) == layout_entry.slot {
                        continue
                    }
                    source := sources[unit]
                    if source.valid &&
                       source.group == group_index &&
                       source.binding == entry.binding {
                        gl_replay_bind_texture_unit(state, u32(unit), raw)
                    }
                }
            }
        case .Sampler:
            raw := entry.raw.(GL_Raw_Sampler_Binding)
            slot := layout_entry.slot
            if slot < GL_MAX_SAMPLER_SLOTS {
                samplers[slot] = raw.gl_sampler
                sampler_mask |= u32(1) << u32(slot)
            }
        }
    }
    return sampler_mask
}

/*
Binds the uniform buffers, textures and samplers of every bound bind group.

Inputs:

- `state`: Replay state holding the bound groups and their dynamic offsets.
- `loc`: Caller location reported by handle lookups.

Note:

- Slots come from the pipeline layout, so only bindings the pipeline declares
  are bound; sampler objects are applied after all texture bindings through the
  pipeline's texture-unit to sampler-slot map.
*/
@(private = "file")
gl_replay_apply_bind_groups :: proc(state: ^GL_Replay_State, loc := #caller_location) {
    // Bind groups can only be applied once a pipeline with a layout is bound.
    if gl_replay_current_layout(state) == nil {
        return
    }
    samplers: [GL_MAX_SAMPLER_SLOTS]gl.Sampler
    for i in 0 ..< len(samplers) {
        samplers[i] = {}
    }

    // Walk every group slot, skipping the indices the pass left unbound.
    for group_index in 0 ..< MAX_BIND_GROUPS {
        _ = gl_replay_bind_group_entries(state, u32(group_index), &samplers)
    }

    // Attach one sampler object to every texture unit the pipeline uses; a
    // zero sampler restores the texture's own sampling state.
    sampler_map := gl_replay_current_sampler_map(state)
    for unit in 0 ..< GL_MAX_TEXTURE_SLOTS {
        sampler: gl.Sampler
        if sampler_map != nil {
            mapped := sampler_map[unit]
            if mapped >= 0 && mapped < GL_MAX_SAMPLER_SLOTS {
                sampler = samplers[mapped]
            }
        }
        gl.bind_sampler(u32(unit), sampler)
    }
    _ = loc
}

/*
Rebinds one group slot after a bind-group change.

Only the changed group's entries and the texture units paired with its sampler
slots are touched; other bound groups keep their existing GL state.
*/
@(private = "file")
gl_replay_apply_bind_group :: proc(
    state: ^GL_Replay_State,
    group_index: u32,
    loc := #caller_location,
) {
    if gl_replay_current_layout(state) == nil || group_index >= MAX_BIND_GROUPS {
        return
    }
    samplers: [GL_MAX_SAMPLER_SLOTS]gl.Sampler
    sampler_mask := gl_replay_bind_group_entries(state, group_index, &samplers)
    sampler_map := gl_replay_current_sampler_map(state)
    if sampler_mask == 0 || sampler_map == nil {
        return
    }
    for unit in 0 ..< GL_MAX_TEXTURE_SLOTS {
        mapped := sampler_map[unit]
        if mapped >= 0 &&
           mapped < GL_MAX_SAMPLER_SLOTS &&
           (sampler_mask & (u32(1) << u32(mapped))) != 0 {
            gl.bind_sampler(u32(unit), samplers[mapped])
        }
    }
    _ = loc
}

/*
Applies pending bind-group changes for the active pipeline.

Inputs:

- `state`: Replay state holding bound groups, dirty flags and the active
  pipeline.
- `loc`: Caller location reported by handle lookups.

Note:

- Called right before a draw or dispatch, so every draw resolves its own
  texture, sampler and buffer bindings from the recorded pipeline state instead
  of relying on whatever earlier GL commands left behind.
- A pipeline change forces a full re-application because its layout and sampler
  map may differ; later changes only refresh the dirty group slots.
- The program is unbound while bindings are mutated so the driver never sees a
  transient sampler/texture mismatch, then the pipeline program is activated.
*/
@(private = "file")
gl_replay_flush_bind_groups :: proc(state: ^GL_Replay_State, loc := #caller_location) {
    // Nothing to resolve without a pipeline layout.
    layout := gl_replay_current_layout(state)
    if layout == nil {
        return
    }
    program: gl.Program
    if state.compute_pipeline != nil {
        program = state.compute_pipeline.program
    } else if state.pipeline != nil {
        program = state.pipeline.program
    } else {
        return
    }
    full := !state.bind_groups_applied
    if !full && state.dirty_bind_groups == 0 {
        return
    }
    // Suspend the active program while texture and sampler bindings change.
    gl.use_program({})
    if full {
        gl_replay_apply_bind_groups(state, loc)
    } else {
        for group_index in 0 ..< MAX_BIND_GROUPS {
            if (state.dirty_bind_groups & (u32(1) << u32(group_index))) != 0 {
                gl_replay_apply_bind_group(state, u32(group_index), loc)
            }
        }
    }
    state.dirty_bind_groups = 0
    state.bind_groups_applied = true
    gl.use_program(program)
    _ = loc
}

/*
Applies blend state either globally or to a single draw buffer.

Inputs:

- `index`: Draw buffer index used when `per_buffer` is set.
- `per_buffer`: Use the `EXT_draw_buffers_indexed` per-buffer entry points.
- `blend`: Blend descriptor, or an empty `Maybe` to disable blending.
*/
@(private = "file")
gl_replay_apply_blend :: proc(index: u32, per_buffer: bool, blend: Maybe(GL_Blend_Desc)) {
    // A present descriptor enables blending with separate color/alpha state.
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
        // No blend descriptor disables blending for the target.
        gl.disable(gl.BLEND)
    }
}

/*
Applies a render pipeline's fixed-function state to the context.

Inputs:

- `state`: Replay state supplying the pass blend constant and device caps.
- `loc`: Caller location reported by handle lookups.

Note:

- Translates depth/stencil tests, per-target blend and color masks, alpha to
  coverage, cull/front-face, depth bias and depth clamp. Bind groups and the
  program are resolved lazily by `gl_replay_flush_bind_groups` before each draw.
  Per-draw-buffer entry points are only used when `EXT_draw_buffers_indexed` is
  present and the pipeline has several targets.
*/
@(private = "file")
gl_replay_apply_pipeline :: proc(state: ^GL_Replay_State, loc := #caller_location) {
    pipeline := state.pipeline
    // Nothing to apply until a render pipeline has been bound.
    if pipeline == nil {
        return
    }
    // The new pipeline's layout and program need a full bind-group refresh.
    state.bind_groups_applied = false
    // Bind the pipeline VAO so draw-time buffer updates reach the right VAO.
    if pipeline.vao != 0 {
        gl.bind_vertex_array(pipeline.vao)
    }

    // Depth test is enabled only when the pipeline carries depth state.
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

    // Stencil test: separate front/back ops sharing the pass reference.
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

    // Color write masks and blend state follow the pipeline's color targets.
    if len(pipeline.color_targets) > 0 {
        gl.blend_color(
            state.blend_constant[0],
            state.blend_constant[1],
            state.blend_constant[2],
            state.blend_constant[3],
        )
        // Per-draw-buffer entry points are only needed for multiple targets.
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
                gl_replay_apply_blend(index, true, target.blend)
            }
        } else {
            first := pipeline.color_targets[0]
            gl_replay_apply_blend(0, false, first.blend)
            mask := first.mask
            gl.color_mask(.Red in mask, .Green in mask, .Blue in mask, .Alpha in mask)
        }
    } else {
        gl.disable(gl.BLEND)
        gl.color_mask(true, true, true, true)
    }

    // Alpha-to-coverage follows the multisample coverage state of the pipeline.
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

    // Depth bias uses the clamp extension when it is present and requested.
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

    // Depth clamp is only available with the depth-clamp extension.
    if pipeline.primitive.unclipped_depth && state.device_impl.caps.has_depth_clamp {
        gl.enable(gl.DEPTH_CLAMP)
    } else {
        gl.disable(gl.DEPTH_CLAMP)
    }
    _ = loc
}

/*
Binds the vertex-buffer ranges for a pipeline whose VAO owns the attribute
formats.

Inputs:

- `state`: Replay state holding the pipeline and the vertex buffer slots.
- `first_instance`: Start instance of the draw, which advances instance-stepped
  attributes.

Note:

- `glBindVertexBuffer` updates the bindings stored in the currently bound
  pipeline VAO, using the pipeline's stride and per-slot step divisor.
*/
@(private = "file")
gl_replay_bind_vertex_buffers :: proc(state: ^GL_Replay_State, first_instance: u32) {
    pipeline := state.pipeline
    if pipeline == nil || pipeline.vao == 0 {
        return
    }
    for slot in 0 ..< MAX_VERTEX_BUFFERS {
        if (pipeline.vertex_mask & (u32(1) << u32(slot))) == 0 {
            continue
        }
        vb := state.vertex_buffers[slot]
        if !vb.bound || vb.gl_buffer == 0 {
            continue
        }
        stride := pipeline.vertex_stride[slot]
        offset := vb.offset
        if pipeline.vertex_step[slot] == .Instance && first_instance != 0 {
            offset += u64(first_instance) * stride
        }
        gl.bind_vertex_buffer(u32(slot), vb.gl_buffer, i32(offset), i32(stride))
    }
}

/*
Binds the vertex attribute pointers required by the bound pipeline.

Inputs:

- `state`: Replay state holding the pipeline and the vertex buffer slots.
- `first_instance`: Start instance of the draw, which advances instance-stepped
  attributes.
- `loc`: Caller location reported by handle lookups.

Note:

- Attribute arrays enabled by a previous draw but unused by this pipeline are
  disabled, and the generic `ARRAY_BUFFER` binding is cleared afterwards.
*/
@(private = "file")
gl_replay_bind_vertex_attributes :: proc(
    state: ^GL_Replay_State,
    first_instance: u32,
    loc := #caller_location,
) {
    pipeline := state.pipeline
    // No attribute state can be derived without a pipeline.
    if pipeline == nil {
        return
    }
    // Pipeline-owned VAOs already carry attribute formats and divisors; only
    // the per-draw buffer ranges need updating.
    if pipeline.vao != 0 {
        gl_replay_bind_vertex_buffers(state, first_instance)
        gl.use_program(pipeline.program)
        return
    }
    pipeline_changed := state.attribute_pipeline != pipeline
    first_instance_changed := state.attribute_first_instance != first_instance
    dirty_slots := state.dirty_vertex_slots
    if pipeline_changed || first_instance_changed {
        dirty_slots = 0xFFFF_FFFF
    }

    // Track the attribute arrays this draw enables.
    used_mask: u32
    bound_buffer: gl.Buffer
    bound_any := false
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
        bit := u32(1) << attr.location
        used_mask |= bit
        slot_bit := u32(1) << slot
        if (dirty_slots & slot_bit) == 0 {
            continue
        }
        // Instance-stepped attributes advance by whole strides per instance.
        instanced := pipeline.vertex_step[slot] == .Instance
        stride := pipeline.vertex_stride[slot]
        offset := vb.offset + u64(attr.offset)
        if instanced && first_instance != 0 {
            offset += u64(first_instance) * stride
        }
        // Point the attribute at the bound range plus the attribute offset.
        if !bound_any || bound_buffer != vb.gl_buffer {
            gl.bind_buffer(gl.ARRAY_BUFFER, vb.gl_buffer)
            bound_buffer = vb.gl_buffer
            bound_any = true
        }
        was_enabled := (state.enabled_attribs & bit) != 0
        if !was_enabled {
            gl.enable_vertex_attrib_array(attr.location)
        }
        if pipeline_changed || !was_enabled {
            gl.vertex_attrib_divisor(attr.location, 1 if instanced else 0)
        }
        // Integer attributes need the integer entry point to avoid conversion.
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
            normalized := gl_vertex_format_is_normalized(format)
            gl.vertex_attrib_pointer(
                attr.location,
                format.element_count,
                format.element_type,
                normalized,
                i32(stride),
                i32(offset),
            )
        }
    }
    // Disable the arrays a previous draw enabled that this pipeline ignores.
    stale := state.enabled_attribs &~ used_mask
    if stale != 0 {
        for bit in 0 ..< 32 {
            if stale & (u32(1) << u32(bit)) != 0 {
                gl.disable_vertex_attrib_array(u32(bit))
            }
        }
    }
    // Remember what stays enabled until the next draw or the end of the pass.
    state.enabled_attribs = used_mask
    state.dirty_vertex_slots = 0
    state.attribute_pipeline = pipeline
    state.attribute_first_instance = first_instance
    // Leave the generic array binding empty again.
    if bound_any {
        gl.bind_buffer(gl.ARRAY_BUFFER, {})
    }
    // Activate the program only once the full draw-time vertex state is set,
    // so the driver's first-use specialization matches the draw.
    gl.use_program(pipeline.program)
    _ = loc
}

/*
Applies one immediate vector or scalar leaf to `program`.
*/
@(private = "file")
gl_immediate_apply_vector :: proc(
    program: gl.Program,
    location: i32,
    kind: GL_Immediate_Kind,
    offset: int,
    bytes: []u8,
) {
    count := 1
    #partial switch kind {
    case .F32x2, .I32x2, .U32x2:
        count = 2
    case .F32x3, .I32x3, .U32x3:
        count = 3
    case .F32x4, .I32x4, .U32x4:
        count = 4
    }
    #partial switch kind {
    case .F32, .F32x2, .F32x3, .F32x4:
        vals: [4]f32
        mem.copy(&vals[0], &bytes[offset], count * 4)
        switch count {
        case 1:
            gl.program_uniform_1_f32_slice(program, location, vals[:1])
        case 2:
            gl.program_uniform_2_f32_slice(program, location, vals[:2])
        case 3:
            gl.program_uniform_3_f32_slice(program, location, vals[:3])
        case 4:
            gl.program_uniform_4_f32_slice(program, location, vals[:4])
        }
    case .I32, .I32x2, .I32x3, .I32x4:
        vals: [4]i32
        mem.copy(&vals[0], &bytes[offset], count * 4)
        switch count {
        case 1:
            gl.program_uniform_1_i32_slice(program, location, vals[:1])
        case 2:
            gl.program_uniform_2_i32_slice(program, location, vals[:2])
        case 3:
            gl.program_uniform_3_i32_slice(program, location, vals[:3])
        case 4:
            gl.program_uniform_4_i32_slice(program, location, vals[:4])
        }
    case .U32, .U32x2, .U32x3, .U32x4:
        vals: [4]u32
        mem.copy(&vals[0], &bytes[offset], count * 4)
        switch count {
        case 1:
            gl.program_uniform_1_u32_slice(program, location, vals[:1])
        case 2:
            gl.program_uniform_2_u32_slice(program, location, vals[:2])
        case 3:
            gl.program_uniform_3_u32_slice(program, location, vals[:3])
        case 4:
            gl.program_uniform_4_u32_slice(program, location, vals[:4])
        }
    }
}

/*
Applies one immediate matrix leaf to `program`.
*/
@(private = "file")
gl_immediate_apply_matrix :: proc(
    program: gl.Program,
    location: i32,
    kind: GL_Immediate_Kind,
    offset: int,
    bytes: []u8,
) {
    cols, rows: int
    #partial switch kind {
    case .Mat2x2:
        cols, rows = 2, 2
    case .Mat2x3:
        cols, rows = 2, 3
    case .Mat2x4:
        cols, rows = 2, 4
    case .Mat3x2:
        cols, rows = 3, 2
    case .Mat3x3:
        cols, rows = 3, 3
    case .Mat3x4:
        cols, rows = 3, 4
    case .Mat4x2:
        cols, rows = 4, 2
    case .Mat4x3:
        cols, rows = 4, 3
    case .Mat4x4:
        cols, rows = 4, 4
    case:
        return
    }
    col_stride := 8 if rows == 2 else 16
    packed: [16]f32
    for c in 0 ..< cols {
        src_col := offset + c * col_stride
        for r in 0 ..< rows {
            mem.copy(&packed[c * rows + r], &bytes[src_col + r * 4], 4)
        }
    }
    values := packed[:cols * rows]
    switch kind {
    case .Mat2x2:
        gl.program_uniform_matrix_2_f32_slice(program, location, false, values)
    case .Mat2x3:
        gl.program_uniform_matrix_2x3_f32_slice(program, location, false, values)
    case .Mat2x4:
        gl.program_uniform_matrix_2x4_f32_slice(program, location, false, values)
    case .Mat3x2:
        gl.program_uniform_matrix_3x2_f32_slice(program, location, false, values)
    case .Mat3x3:
        gl.program_uniform_matrix_3_f32_slice(program, location, false, values)
    case .Mat3x4:
        gl.program_uniform_matrix_3x4_f32_slice(program, location, false, values)
    case .Mat4x2:
        gl.program_uniform_matrix_4x2_f32_slice(program, location, false, values)
    case .Mat4x3:
        gl.program_uniform_matrix_4x3_f32_slice(program, location, false, values)
    case .Mat4x4:
        gl.program_uniform_matrix_4_f32_slice(program, location, false, values)
    case .F32, .I32, .U32,
         .F32x2, .F32x3, .F32x4,
         .I32x2, .I32x3, .I32x4,
         .U32x2, .U32x3, .U32x4:
    }
}

/*
Uploads every immediate uniform of a linked program from `data`.
*/
@(private = "file")
gl_apply_immediate_descs :: proc(
    program: gl.Program,
    descs: []GL_Immediate_Desc,
    data: ^[MAX_IMMEDIATE_DATA_BYTES]u8,
) {
    bytes := data[:]
    for desc in descs {
        if desc.location < 0 {
            continue
        }
        start := int(desc.offset)
        end := start + int(desc.size_bytes)
        if start < 0 || end > len(bytes) {
            continue
        }
        #partial switch desc.kind {
        case .Mat2x2, .Mat2x3, .Mat2x4,
             .Mat3x2, .Mat3x3, .Mat3x4,
             .Mat4x2, .Mat4x3, .Mat4x4:
            gl_immediate_apply_matrix(program, desc.location, desc.kind, start, bytes)
        case .F32, .F32x2, .F32x3, .F32x4,
             .I32, .I32x2, .I32x3, .I32x4,
             .U32, .U32x2, .U32x3, .U32x4:
            gl_immediate_apply_vector(program, desc.location, desc.kind, start, bytes)
        }
    }
}

/*
Uploads the render pipeline's immediate uniforms before a draw.
*/
@(private = "file")
gl_replay_apply_render_immediates :: proc(state: ^GL_Replay_State) {
    pipeline := state.pipeline
    if pipeline == nil || len(pipeline.immediate_descs) == 0 {
        return
    }
    gl_apply_immediate_descs(pipeline.program, pipeline.immediate_descs, &state.immediate_data)
}

/*
Uploads the draw's `first_instance` to the pipeline's internal uniform.

The GLSL emitter reads `@builtin(instance_index)` as
`uint(gl_InstanceID) + oda_first_instance` because GL's `gl_InstanceID` does not
include `first_instance`. Indirect draws pass 0, since GL handles per-command
base instances natively.
*/
@(private = "file")
gl_replay_apply_first_instance :: proc(pipeline: ^GL_Render_Pipeline_Impl, first_instance: u32) {
    if pipeline == nil || pipeline.first_instance_location < 0 {
        return
    }
    gl.uniform_1_u32(pipeline.first_instance_location, first_instance)
}

/*
Uploads the compute pipeline's immediate uniforms before a dispatch.
*/
@(private = "file")
gl_replay_apply_compute_immediates :: proc(state: ^GL_Replay_State) {
    pipeline := state.compute_pipeline
    if pipeline == nil || len(pipeline.immediate_descs) == 0 {
        return
    }
    gl_apply_immediate_descs(pipeline.program, pipeline.immediate_descs, &state.immediate_data)
}

/*
Issues a non-indexed instanced draw with the bound pipeline.

Inputs:

- `state`: Replay state holding the pipeline and the vertex buffer slots.
- `cmd`: Recorded draw command with counts, first vertex and first instance.
- `loc`: Caller location reported by handle lookups.
*/
@(private = "file")
gl_replay_draw_arrays :: proc(
    state: ^GL_Replay_State,
    cmd: Draw_Cmd,
    loc := #caller_location,
) {
    if state.pass_incomplete {
        return
    }
    pipeline := state.pipeline
    // An empty draw or a missing pipeline is a no-op.
    if pipeline == nil || cmd.vertex_count == 0 || cmd.instance_count == 0 {
        return
    }
    gl_replay_flush_bind_groups(state, loc)
    // Attributes are refreshed only for changed buffers, pipeline or instance.
    gl_replay_bind_vertex_attributes(state, cmd.first_instance, loc)
    gl_replay_apply_first_instance(pipeline, cmd.first_instance)
    gl_replay_apply_render_immediates(state)
    gl.draw_arrays_instanced(
        pipeline.topology_gl,
        i32(cmd.first_vertex),
        i32(cmd.vertex_count),
        i32(cmd.instance_count),
    )
    gl_replay_mark_writable_storage(state, loc)
}

/*
Issues an indexed instanced draw with the bound pipeline.

Inputs:

- `state`: Replay state holding the pipeline, vertex and index buffers.
- `cmd`: Recorded indexed draw command.
- `loc`: Caller location reported by handle lookups.

Note:

- `base_vertex` is rejected while recording because WebGL2 has no base-vertex
  draw entry point.
*/
@(private = "file")
gl_replay_draw_indexed :: proc(
    state: ^GL_Replay_State,
    cmd: Draw_Indexed_Cmd,
    loc := #caller_location,
) {
    if state.pass_incomplete {
        return
    }
    pipeline := state.pipeline
    // An empty draw, missing pipeline or missing index buffer is a no-op.
    if pipeline == nil || cmd.index_count == 0 || cmd.instance_count == 0 {
        return
    }
    if !state.index_buffer.bound || state.index_buffer.gl_buffer == 0 {
        return
    }
    gl_replay_flush_bind_groups(state, loc)
    // Attributes are refreshed only for changed buffers, pipeline or instance.
    gl_replay_bind_vertex_attributes(state, cmd.first_instance, loc)
    gl_replay_apply_first_instance(pipeline, cmd.first_instance)
    gl_replay_apply_render_immediates(state)
    gl.bind_buffer(gl.ELEMENT_ARRAY_BUFFER, state.index_buffer.gl_buffer)
    // The index width selects the element type and the first-index byte offset.
    index_size := u64(2 if state.index_buffer.format == .Uint16 else 4)
    offset := state.index_buffer.offset + u64(cmd.first_index) * index_size
    element_type: u32 =
        gl.UNSIGNED_SHORT if state.index_buffer.format == .Uint16 else gl.UNSIGNED_INT
    if cmd.base_vertex != 0 {
        gl.draw_elements_instanced_base_vertex(
            pipeline.topology_gl,
            i32(cmd.index_count),
            element_type,
            i32(offset),
            i32(cmd.instance_count),
            cmd.base_vertex,
        )
    } else {
        gl.draw_elements_instanced(
            pipeline.topology_gl,
            i32(cmd.index_count),
            element_type,
            i32(offset),
            i32(cmd.instance_count),
        )
    }
    gl_replay_mark_writable_storage(state, loc)
}

/*
Returns the bound vertex-buffer sizes for indirect argument validation.
*/
@(private = "file")
gl_replay_indirect_vertex_sizes :: proc(state: ^GL_Replay_State) -> [MAX_VERTEX_BUFFERS]u64 {
    sizes: [MAX_VERTEX_BUFFERS]u64
    for vb, slot in state.vertex_buffers {
        if vb.bound {
            sizes[slot] = vb.size
        }
    }
    return sizes
}

/*
Reports whether one decoded indirect draw record fits the current replay state.
*/
@(private = "file")
gl_replay_indirect_record_valid :: proc(
    state: ^GL_Replay_State,
    args_bytes: []u8,
    indexed: bool,
) -> bool {
    if state.pipeline == nil {
        return false
    }
    word_count := 5 if indexed else 4
    args: [5]u32
    if !_indirect_decode_args(args_bytes, args[:word_count]) {
        return false
    }
    sizes := gl_replay_indirect_vertex_sizes(state)
    return _indirect_draw_args_valid(
        &state.pipeline.base,
        sizes[:],
        state.index_buffer.bound && state.index_buffer.gl_buffer != 0,
        state.index_buffer.format,
        state.index_buffer.size,
        indexed,
        device_has_feature(state.device, .Indirect_First_Instance),
        args[:word_count],
    )
}

/*
Reports whether indirect arguments can be read from a buffer's CPU shadow.
*/
@(private = "file")
gl_replay_indirect_shadow_range :: proc(
    impl: ^GL_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> (
    data: []u8,
    ok: bool,
) {
    if impl == nil || impl.destroyed || impl.gl_buffer == 0 {
        return nil, false
    }
    gl_buffer_sync_from_gpu(impl, loc)
    if impl.gpu_written ||
       offset > u64(len(impl.shadow)) ||
       size > u64(len(impl.shadow)) - offset {
        return nil, false
    }
    start := int(offset)
    return impl.shadow[start:int(offset + size)], true
}

/*
Issues an indirect draw using a pre-resolved GL indirect buffer.

Inputs:

- `state`: Replay state holding the pipeline, vertex and index buffers.
- `gl_buffer`: Native GL buffer holding the indirect argument struct.
- `offset`: Byte offset of the argument struct inside `gl_buffer`.
- `family`: Argument layout: `.Draw` (16 bytes) or `.Draw_Indexed` (20 bytes).
- `loc`: Caller location reported by handle lookups.

Note:

- Binds the buffer to `DRAW_INDIRECT_BUFFER` for the call and leaves it
  unbound again; the vertex attributes are refreshed for every indirect draw
  because the argument contents are not known on the CPU.
*/
@(private = "file")
gl_replay_draw_indirect_emit :: proc(
    state: ^GL_Replay_State,
    gl_buffer: gl.Buffer,
    offset: u64,
    family: Draw_Command_Family,
    count: u32,
    loc := #caller_location,
) {
    if state.pass_incomplete {
        return
    }
    pipeline := state.pipeline
    if pipeline == nil || gl_buffer == 0 || family == .Draw_Mesh_Tasks || count == 0 {
        return
    }
    indexed := family == .Draw_Indexed
    if indexed && (!state.index_buffer.bound || state.index_buffer.gl_buffer == 0) {
        return
    }
    gl_replay_flush_bind_groups(state, loc)
    gl_replay_bind_vertex_attributes(state, 0, loc)
    gl_replay_apply_first_instance(pipeline, 0)
    gl_replay_apply_render_immediates(state)
    gl.bind_buffer(gl.DRAW_INDIRECT_BUFFER, gl_buffer)
    if indexed {
        gl.bind_buffer(gl.ELEMENT_ARRAY_BUFFER, state.index_buffer.gl_buffer)
        element_type: u32 =
            gl.UNSIGNED_SHORT if state.index_buffer.format == .Uint16 else gl.UNSIGNED_INT
        if count == 1 {
            gl.draw_elements_indirect_offset(pipeline.topology_gl, element_type, i32(offset))
        } else {
            gl.multi_draw_elements_indirect_offset(
                pipeline.topology_gl,
                element_type,
                offset,
                i32(count),
            )
        }
    } else {
        if count == 1 {
            gl.draw_arrays_indirect_offset(pipeline.topology_gl, i32(offset))
        } else {
            gl.multi_draw_arrays_indirect_offset(pipeline.topology_gl, offset, i32(count))
        }
    }
    gl.bind_buffer(gl.DRAW_INDIRECT_BUFFER, {})
    gl_replay_mark_writable_storage(state, loc)
}

/*
Issues an indirect draw after validating each argument record when CPU
validation is enabled.
*/
@(private = "file")
gl_replay_draw_indirect_resolved :: proc(
    state: ^GL_Replay_State,
    buffer_impl: ^GL_Buffer_Impl,
    gl_buffer: gl.Buffer,
    offset: u64,
    family: Draw_Command_Family,
    count: u32,
    loc := #caller_location,
) {
    if state.pass_incomplete || count == 0 || gl_buffer == 0 || family == .Draw_Mesh_Tasks {
        return
    }
    if _device_validation_indirect_call_enabled(state.device) && buffer_impl != nil {
        indexed := family == .Draw_Indexed
        arg_size := u64(20 if indexed else 16)
        data, readable := gl_replay_indirect_shadow_range(
            buffer_impl,
            offset,
            arg_size * u64(count),
            loc,
        )
        if readable {
            all_valid := true
            for i in 0 ..< count {
                start := int(u64(i) * arg_size)
                if !gl_replay_indirect_record_valid(
                    state,
                    data[start:start + int(arg_size)],
                    indexed,
                ) {
                    all_valid = false
                    break
                }
            }
            if !all_valid {
                // Issue only valid records individually so invalid ones become
                // no-ops.
                for i in 0 ..< count {
                    start := int(u64(i) * arg_size)
                    if gl_replay_indirect_record_valid(
                        state,
                        data[start:start + int(arg_size)],
                        indexed,
                    ) {
                        gl_replay_draw_indirect_emit(
                            state,
                            gl_buffer,
                            offset + u64(i) * arg_size,
                            family,
                            1,
                            loc,
                        )
                    }
                }
                return
            }
        }
    }
    gl_replay_draw_indirect_emit(state, gl_buffer, offset, family, count, loc)
}

/*
Issues a recorded indirect draw command.

Inputs:

- `state`: Replay state holding the pipeline and vertex/index buffers.
- `cmd`: Recorded indirect draw command naming the argument buffer.
- `loc`: Caller location reported by handle lookups.
*/
@(private = "file")
gl_replay_draw_indirect :: proc(
    state: ^GL_Replay_State,
    cmd: Draw_Indirect_Cmd,
    loc := #caller_location,
) {
    if cmd.count == 0 {return}
    impl := gl_buffer_get_impl(cmd.buffer, loc)
    if impl.destroyed || impl.gl_buffer == 0 {
        return
    }
    gl_replay_draw_indirect_resolved(
        state,
        impl,
        impl.gl_buffer,
        cmd.offset,
        cmd.family,
        cmd.count,
        loc,
    )
}

/*
Issues a recorded counted multi-draw indirect command.

Inputs:

- `state`: Replay state holding the pipeline, vertex and index buffers.
- `cmd`: Recorded counted multi-draw command.
- `loc`: Caller location reported by handle lookups.
*/
@(private = "file")
gl_replay_multi_draw_indirect_count :: proc(
    state: ^GL_Replay_State,
    cmd: Multi_Draw_Indirect_Count_Cmd,
    loc := #caller_location,
) {
    if state.pass_incomplete || cmd.max_count == 0 {return}
    buffer_impl := gl_buffer_get_impl(cmd.buffer, loc)
    count_impl := gl_buffer_get_impl(cmd.count_buffer, loc)
    if buffer_impl.destroyed ||
       buffer_impl.gl_buffer == 0 ||
       count_impl.destroyed ||
       count_impl.gl_buffer == 0 {
        return
    }
    pipeline := state.pipeline
    if pipeline == nil || cmd.family == .Draw_Mesh_Tasks {
        return
    }
    indexed := cmd.family == .Draw_Indexed
    if indexed && (!state.index_buffer.bound || state.index_buffer.gl_buffer == 0) {
        return
    }
    if _device_validation_indirect_call_enabled(state.device) {
        count_data, count_readable := gl_replay_indirect_shadow_range(
            count_impl,
            cmd.count_buffer_offset,
            4,
            loc,
        )
        arg_size := u64(20 if indexed else 16)
        args_data, args_readable := gl_replay_indirect_shadow_range(
            buffer_impl,
            cmd.offset,
            arg_size * u64(cmd.max_count),
            loc,
        )
        if count_readable && args_readable {
            raw_count: u32
            mem.copy(&raw_count, raw_data(count_data), 4)
            draw_count := min(raw_count, cmd.max_count)
            if draw_count == 0 {
                return
            }
            all_valid := true
            for i in 0 ..< draw_count {
                start := int(u64(i) * arg_size)
                if !gl_replay_indirect_record_valid(
                    state,
                    args_data[start:start + int(arg_size)],
                    indexed,
                ) {
                    all_valid = false
                    break
                }
            }
            if !all_valid {
                // Issue only valid records individually so invalid ones become
                // no-ops.
                for i in 0 ..< draw_count {
                    start := int(u64(i) * arg_size)
                    if gl_replay_indirect_record_valid(
                        state,
                        args_data[start:start + int(arg_size)],
                        indexed,
                    ) {
                        gl_replay_draw_indirect_emit(
                            state,
                            buffer_impl.gl_buffer,
                            cmd.offset + u64(i) * arg_size,
                            cmd.family,
                            1,
                            loc,
                        )
                    }
                }
                return
            }
        }
    }
    gl_replay_flush_bind_groups(state, loc)
    gl_replay_bind_vertex_attributes(state, 0, loc)
    gl_replay_apply_first_instance(pipeline, 0)
    gl_replay_apply_render_immediates(state)
    gl.bind_buffer(gl.DRAW_INDIRECT_BUFFER, buffer_impl.gl_buffer)
    gl.bind_buffer(gl.PARAMETER_BUFFER, count_impl.gl_buffer)
    if indexed {
        gl.bind_buffer(gl.ELEMENT_ARRAY_BUFFER, state.index_buffer.gl_buffer)
        element_type: u32 =
            gl.UNSIGNED_SHORT if state.index_buffer.format == .Uint16 else gl.UNSIGNED_INT
        gl.multi_draw_elements_indirect_count_offset(
            pipeline.topology_gl,
            element_type,
            cmd.offset,
            cmd.count_buffer_offset,
            i32(cmd.max_count),
        )
    } else {
        gl.multi_draw_arrays_indirect_count_offset(
            pipeline.topology_gl,
            cmd.offset,
            cmd.count_buffer_offset,
            i32(cmd.max_count),
        )
    }
    gl.bind_buffer(gl.PARAMETER_BUFFER, {})
    gl.bind_buffer(gl.DRAW_INDIRECT_BUFFER, {})
    gl_replay_mark_writable_storage(state, loc)
}

/*
Clears a byte range of a buffer in the host shadow and on the GPU.

Inputs:

- `cmd`: Recorded clear command naming the buffer, offset and size.
- `loc`: Caller location reported by handle lookups.

Note:

- Ranges outside the shadow allocation are ignored; the cleared range is
  re-uploaded so later draws and copies observe the zeroed bytes.
*/
@(private = "file")
gl_replay_clear_buffer :: proc(cmd: Clear_Buffer_Cmd, loc := #caller_location) {
    impl := gl_buffer_get_impl(cmd.dst, loc)
    gl_buffer_sync_from_gpu(impl, loc)
    // Clamp the request to the shadow allocation before clearing.
    start := int(cmd.offset)
    end := start + int(cmd.size)
    if start < 0 || end > len(impl.shadow) || start >= end {
        return
    }
    // Zero the shadow first; the GPU copy is refreshed from it below.
    for i in start ..< end {
        impl.shadow[i] = 0
    }
    // Re-upload the cleared range and leave no buffer bound.
    gl_buffer_upload_range(impl, cmd.offset, cmd.size)
    gl.bind_buffer(impl.target, {})
}

/*
Copies a byte range between two buffers through the host shadows.

Inputs:

- `cmd`: Recorded copy command with the source and destination ranges.
- `loc`: Caller location reported by handle lookups.

Note:

- The destination shadow is updated first and then re-uploaded; recording
  rejects copies whose source and destination are the same buffer.
*/
@(private = "file")
gl_replay_copy_buffer_to_buffer :: proc(
    cmd: Copy_Buffer_To_Buffer_Cmd,
    loc := #caller_location,
) {
    // An empty copy touches nothing.
    if cmd.size == 0 {
        return
    }
    src := gl_buffer_get_impl(cmd.src, loc)
    dst := gl_buffer_get_impl(cmd.dst, loc)
    gl_buffer_sync_from_gpu(src, loc)
    gl_buffer_sync_from_gpu(dst, loc)
    src_start := int(cmd.src_offset)
    src_end := src_start + int(cmd.size)
    dst_start := int(cmd.dst_offset)
    dst_end := dst_start + int(cmd.size)
    // Clamp both ranges to the shadows before copying.
    if src_start < 0 || src_end > len(src.shadow) || dst_start < 0 || dst_end > len(dst.shadow) {
        return
    }
    copy(dst.shadow[dst_start:dst_end], src.shadow[src_start:src_end])
    // Upload the copied bytes so GPU reads observe them.
    if dst.gl_buffer != 0 {
        gl_buffer_upload_range(dst, cmd.dst_offset, cmd.size)
        gl.bind_buffer(dst.target, {})
    }
}

/*
Copies compressed blocks from a host buffer into a texture's shadow storage.

Inputs:

- `tex`: Compressed texture owning the shadow.
- `tex_info`: Destination mip level, origin and aspect.
- `data`: Host source bytes laid out by `layout`.
- `layout`: Buffer layout with offset and optional row/image strides.
- `size`: Copy extent in texels, aligned to the block dimensions.
- `loc`: Caller location reported by the format helpers.

Returns:

- `true` when every layer was copied; `false` for an uncompressed texture,
  degenerate block geometry or a source span outside `data`.
*/
gl_compressed_copy_from_buffer_to_shadow :: proc(
    tex: ^GL_Texture_Impl,
    tex_info: Texel_Copy_Texture_Info,
    data: []u8,
    layout: Texel_Copy_Buffer_Layout,
    size: Extent_3D,
    loc := #caller_location,
) -> bool {
    // Only compressed textures with shadow storage accept block copies.
    if tex.compressed_shadow == nil || texture_format_is_compressed(tex.desc.format) == false {
        return false
    }
    desc := tex.desc
    // Block geometry decides the row length in bytes.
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
    // Undefined or zero strides mean tightly packed rows and images.
    row_bytes := u64(width_blocks) * block_bytes
    defined_pitch := layout.bytes_per_row != COPY_STRIDE_UNDEFINED && layout.bytes_per_row != 0
    pitch := defined_pitch ? u64(layout.bytes_per_row) : row_bytes
    defined_rows := layout.rows_per_image != COPY_STRIDE_UNDEFINED && layout.rows_per_image != 0
    rows_per_image := defined_rows ? u64(layout.rows_per_image) : u64(height_blocks)
    layer_pitch := pitch * rows_per_image
    base_offset := u64(layout.offset)
    base_x_block := tex_info.origin.x / block_w
    base_y_block := tex_info.origin.y / block_h
    // Walk every layer of the region and copy it row by row.
    for z in 0 ..< size.depth_or_array_layers {
        layer := tex_info.origin.z + z
        dst_base, dst_pitch, _, _, ok := gl_texture_compressed_shadow_offset(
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

/*
Copies compressed blocks from a texture shadow into a host buffer.

Inputs:

- `tex`: Compressed texture owning the shadow.
- `tex_info`: Source mip level, origin and aspect.
- `dst_shadow`: Host destination bytes laid out by `layout`.
- `layout`: Buffer layout with offset and optional row/image strides.
- `size`: Copy extent in texels, aligned to the block dimensions.
- `loc`: Caller location reported by the format helpers.

Returns:

- `span_end`: Highest byte offset written, used as the caller's upload range.
- `ok`: `true` when the whole region was copied.
*/
gl_compressed_copy_shadow_to_buffer :: proc(
    tex: ^GL_Texture_Impl,
    tex_info: Texel_Copy_Texture_Info,
    dst_shadow: []u8,
    layout: Texel_Copy_Buffer_Layout,
    size: Extent_3D,
    loc := #caller_location,
) -> (
    span_end: u64,
    ok: bool,
) {
    // Only compressed textures with shadow storage accept block copies.
    if tex.compressed_shadow == nil || !texture_format_is_compressed(tex.desc.format) {
        return
    }
    desc := tex.desc
    // Block geometry decides the row length in bytes.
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
    // Undefined or zero strides mean tightly packed rows and images.
    row_bytes := u64(width_blocks) * block_bytes
    defined_pitch := layout.bytes_per_row != COPY_STRIDE_UNDEFINED && layout.bytes_per_row != 0
    pitch := defined_pitch ? u64(layout.bytes_per_row) : row_bytes
    defined_rows := layout.rows_per_image != COPY_STRIDE_UNDEFINED && layout.rows_per_image != 0
    rows_per_image := defined_rows ? u64(layout.rows_per_image) : u64(height_blocks)
    layer_pitch := pitch * rows_per_image
    base_offset := u64(layout.offset)
    src_x_block := tex_info.origin.x / block_w
    src_y_block := tex_info.origin.y / block_h
    // Walk every layer of the region and copy it row by row.
    for z in 0 ..< size.depth_or_array_layers {
        layer := tex_info.origin.z + z
        src_base, src_pitch, _, _, layer_ok := gl_texture_compressed_shadow_offset(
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

/*
Copies compressed blocks between the shadows of two compressed textures.

Inputs:

- `src`: Compressed source texture.
- `src_info`: Source mip level, origin and aspect.
- `dst`: Compressed destination texture.
- `dst_info`: Destination mip level, origin and aspect.
- `size`: Copy extent in texels, aligned to the block dimensions.
- `loc`: Caller location reported by the format helpers.

Returns:

- `true` when every layer was copied; `false` when either texture is not
  compressed or a layer or byte span is out of range.
*/
gl_compressed_copy_shadow_to_shadow :: proc(
    src: ^GL_Texture_Impl,
    src_info: Texel_Copy_Texture_Info,
    dst: ^GL_Texture_Impl,
    dst_info: Texel_Copy_Texture_Info,
    size: Extent_3D,
    loc := #caller_location,
) -> bool {
    // Both textures must be compressed and carry shadow storage.
    if src.compressed_shadow == nil || dst.compressed_shadow == nil {
        return false
    }
    if !texture_format_is_compressed(src.desc.format) ||
       !texture_format_is_compressed(dst.desc.format) {
        return false
    }
    // Block geometry of the source format drives the copy extents.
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
    // Convert both texel origins into block coordinates.
    row_bytes := u64(width_blocks) * block_bytes
    src_x_block := src_info.origin.x / block_w
    src_y_block := src_info.origin.y / block_h
    dst_x_block := dst_info.origin.x / block_w
    dst_y_block := dst_info.origin.y / block_h
    // Walk the layers, resolving both shadow bases before copying rows.
    for z in 0 ..< size.depth_or_array_layers {
        src_layer := src_info.origin.z + z
        dst_layer := dst_info.origin.z + z
        src_base, src_pitch, _, _, src_ok := gl_texture_compressed_shadow_offset(
            src.desc,
            src.desc.format,
            src_info.mip_level,
            src_layer,
            loc,
        )
        dst_base, dst_pitch, _, _, dst_ok := gl_texture_compressed_shadow_offset(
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

/*
Uploads one block-aligned region of a compressed shadow to the GL texture.

Inputs:

- `tex`: Compressed texture owning both the shadow and the GL texture.
- `mip`: Mip level receiving the region.
- `layer`: Array layer or cube face receiving the region.
- `origin_x`/`origin_y`: Destination origin in texels.
- `width_blocks`/`height_blocks`: Region extent in blocks.
- `loc`: Caller location reported by the format helpers.

Returns:

- `true` when the region was staged and uploaded; `false` for a destroyed or
  uncompressed texture, a degenerate extent, an out-of-range layer or an
  unsupported texture target.
*/
gl_compressed_upload_shadow_region :: proc(
    tex: ^GL_Texture_Impl,
    mip: u32,
    layer: u32,
    origin_x: u32,
    origin_y: u32,
    width_blocks: u32,
    height_blocks: u32,
    loc := #caller_location,
) -> bool {
    // Reject textures that cannot receive a compressed upload.
    if tex == nil || tex.destroyed || tex.compressed_shadow == nil || tex.gl_texture == 0 {
        return false
    }
    if !texture_format_is_compressed(tex.desc.format) || width_blocks == 0 || height_blocks == 0 {
        return false
    }
    // Resolve the block geometry and the base offset of the destination layer.
    block_w, block_h := texture_format_block_dimensions(tex.desc.format, loc)
    block_bytes := u64(texture_format_block_copy_size(tex.desc.format, .All, loc))
    if block_bytes == 0 || block_w == 0 || block_h == 0 {
        return false
    }
    src_base, src_pitch, _, _, ok := gl_texture_compressed_shadow_offset(
        tex.desc,
        tex.desc.format,
        mip,
        layer,
        loc,
    )
    if !ok {
        return false
    }
    // Stage the rows contiguously so a single GL upload covers the region.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    row_bytes := u64(width_blocks) * block_bytes
    tmp := make([]u8, int(row_bytes) * int(height_blocks), ta)
    defer delete(tmp, ta)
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
    // Upload on the scratch unit with unpacking reset to tightly packed rows.
    gl.active_texture(gl.TEXTURE0 + GL_TEXTURE_SCRATCH_UNIT)
    gl.bind_texture(tex.target, tex.gl_texture)
    gl.pixel_store_i32(gl.UNPACK_ROW_LENGTH, 0)
    gl.pixel_store_i32(gl.UNPACK_IMAGE_HEIGHT, 0)
    width_texels := i32(width_blocks * block_w)
    height_texels := i32(height_blocks * block_h)
    uploaded := true
    // Cube faces and layered targets need different compressed entry points.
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
    case gl.TEXTURE_2D_ARRAY, gl.TEXTURE_CUBE_MAP_ARRAY, gl.TEXTURE_3D:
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
    // Leave the scratch unit with no texture bound.
    gl.bind_texture(tex.target, {})
    return uploaded
}

/*
Uploads texel data into a non-compressed GL texture from a host buffer.

Inputs:

- `tex_impl`: Destination texture; renderbuffers and compressed formats are
  rejected.
- `tex_info`: Destination mip level, origin and aspect.
- `data`: Host source bytes laid out by `layout`.
- `layout`: Buffer layout with offset and optional row/image strides.
- `size`: Copy extent in texels.
- `loc`: Caller location reported by the format helpers.

Returns:

- `true` when the upload was issued; `false` for an unusable destination or a
  layout that does not fit the source slice.
*/
gl_upload_texture_data :: proc(
    tex_impl: ^GL_Texture_Impl,
    tex_info: Texel_Copy_Texture_Info,
    data: []u8,
    layout: Texel_Copy_Buffer_Layout,
    size: Extent_3D,
    loc := #caller_location,
) -> bool {
    // Reject destinations that cannot take a texture upload.
    if tex_impl == nil ||
       tex_impl.destroyed ||
       tex_impl.gl_texture == 0 ||
       tex_impl.is_renderbuffer ||
       tex_impl.target == gl.TEXTURE_2D_MULTISAMPLE {
        return false
    }
    desc := tex_impl.desc
    // Compressed formats stage through the shadow instead.
    if texture_format_is_compressed(desc.format) {
        return false
    }
    // Compute the packed row length and honour the caller's strides.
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
    // UNPACK_ROW_LENGTH is expressed in texels, not bytes.
    row_texels := i32(0)
    if defined_pitch {
        row_texels = i32(u64(layout.bytes_per_row) / u64(block_bytes))
    }
    image_height := i32(0)
    if defined_rows {
        image_height = i32(layout.rows_per_image)
    }
    // Bind on the scratch unit and describe the row/image strides to GL.
    gl.active_texture(gl.TEXTURE0 + GL_TEXTURE_SCRATCH_UNIT)
    gl.bind_texture(tex_impl.target, tex_impl.gl_texture)
    gl.pixel_store_i32(gl.UNPACK_ROW_LENGTH, row_texels)
    gl.pixel_store_i32(gl.UNPACK_IMAGE_HEIGHT, image_height)
    // 1D targets take one 1D upload; layered targets take one 3D upload.
    if tex_impl.target == gl.TEXTURE_1D {
        gl.tex_sub_image_1d(
            gl.TEXTURE_1D,
            i32(tex_info.mip_level),
            i32(tex_info.origin.x),
            i32(size.width),
            format_desc.external,
            format_desc.data_type,
            data[base_offset:],
        )
    } else if gl_is_layered_target(tex_impl.target) {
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
    // Restore tightly packed unpacking state and unbind the scratch unit.
    gl.pixel_store_i32(gl.UNPACK_ROW_LENGTH, 0)
    gl.pixel_store_i32(gl.UNPACK_IMAGE_HEIGHT, 0)
    gl.bind_texture(tex_impl.target, {})
    return true
}

/*
Copies buffer bytes into a texture subresource region.

Inputs:

- `cmd`: Recorded copy command with the buffer layout and the texture region.
- `loc`: Caller location reported by handle lookups.

Note:

- Compressed formats stage blocks through the texture shadow and then upload
  the touched region per layer; other formats upload directly from the buffer
  shadow.
*/
@(private = "file")
gl_replay_copy_buffer_to_texture :: proc(
    cmd: Copy_Buffer_To_Texture_Cmd,
    loc := #caller_location,
) {
    // Resolve both endpoints; recording already proved they are live.
    buf := gl_buffer_get_impl(cmd.src.buffer, loc)
    gl_buffer_sync_from_gpu(buf, loc)
    tex := gl_texture_get_impl(cmd.dst.texture, loc)
    // Compressed textures copy blocks into the shadow, then upload the region.
    if texture_format_is_compressed(tex.desc.format) {
        if !gl_compressed_copy_from_buffer_to_shadow(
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
        // Update the touched block region of every destination layer.
        for z in 0 ..< cmd.size.depth_or_array_layers {
            layer := cmd.dst.origin.z + z
            _ = gl_compressed_upload_shadow_region(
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
    // Non-compressed formats upload texels straight from the buffer shadow.
    _ = gl_upload_texture_data(tex, cmd.dst, buf.shadow, cmd.src.layout, cmd.size, loc)
}

/*
Attaches one texture subresource to `copy_fbo` as the read attachment.

Inputs:

- `device_impl`: Device owning the shared copy framebuffer.
- `tex_impl`: Texture whose subresource becomes readable.
- `mip_level`: Mip level to attach.
- `layer`: Array layer or cube face to attach.
- `loc`: Caller location reported by handle lookups.

Note:

- The attachment point is always `gl.COLOR_ATTACHMENT0`; callers detach it
  again once the readback is finished.
*/
@(private = "file")
gl_replay_texture_attach_read :: proc(
    device_impl: ^GL_Device_Impl,
    tex_impl: ^GL_Texture_Impl,
    mip_level: u32,
    layer: u32,
    loc := #caller_location,
) -> bool {
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.copy_fbo)
    // Layered textures attach one layer, cube faces attach the face target,
    // 1D textures attach through the 1D entry point.
    switch tex_impl.target {
    case gl.TEXTURE_1D:
        gl.framebuffer_texture_1d(
            gl.READ_FRAMEBUFFER,
            gl.COLOR_ATTACHMENT0,
            gl.TEXTURE_1D,
            tex_impl.gl_texture,
            i32(mip_level),
        )
    case gl.TEXTURE_2D_MULTISAMPLE:
        gl.framebuffer_texture_2d(
            gl.READ_FRAMEBUFFER,
            gl.COLOR_ATTACHMENT0,
            gl.TEXTURE_2D_MULTISAMPLE,
            tex_impl.gl_texture,
            i32(mip_level),
        )
    case gl.TEXTURE_2D_ARRAY, gl.TEXTURE_CUBE_MAP_ARRAY, gl.TEXTURE_3D:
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
    return gl_check_framebuffer_complete(
        Device(device_impl),
        gl.READ_FRAMEBUFFER,
        "texture copy source",
        loc,
    )
}

/*
Converts RGBA8 readback rows into the destination texture's channel layout.

Inputs:

- `format`: Destination texture format, which selects the channel count.
- `src`: RGBA8 rows produced by `glReadPixels`.
- `src_pitch`: Row pitch of `src` in bytes.
- `dst`: Buffer shadow receiving the converted rows.
- `dst_offset`: Byte offset of the first destination row in `dst`.
- `dst_pitch`: Row pitch of the destination in bytes.
- `width`/`height`: Region extents in texels.

Returns:

- `true` when the rows were converted; `false` for an unsupported format or a
  span outside either slice.

Note:

- BGRA formats swap the red and blue channels on the way out.
*/
@(private = "file")
gl_replay_readback_convert_8bit :: proc(
    format: Texture_Format,
    src: []u8,
    src_pitch: int,
    dst: []u8,
    dst_offset: int,
    dst_pitch: int,
    width, height: int,
) -> bool {
    // Pick the channel layout and whether the source rows need a BGRA swizzle.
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
    // Convert every row after checking both source and destination spans.
    for y in 0 ..< height {
        src_row := y * src_pitch
        dst_row := dst_offset + y * dst_pitch
        if src_row + width * 4 > len(src) || dst_row + width * channels > len(dst) {
            return false
        }
        for x in 0 ..< width {
            s := src_row + x * 4
            d := dst_row + x * channels
            // Narrow or swizzle the four readback channels into the destination.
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

/*
Reports whether readback of a format converts RGBA8 pixels on the CPU.

Inputs:

- `format`: Texture format being read back.

Returns:

- `true` for the single/dual-channel and BGRA 8-bit formats, which are read as
  RGBA8 and converted instead of being read straight into the shadow.
*/
@(private = "file")
gl_format_uses_8bit_conversion :: proc "contextless" (format: Texture_Format) -> bool {
    // Read as RGBA8 and convert on the CPU for these formats.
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

/*
Reports whether readback of a format can read straight into the shadow.

Inputs:

- `format`: Texture format being read back.

Returns:

- `true` for the four-channel RGBA8 formats, whose rows already match the
  shadow layout.
*/
@(private = "file")
gl_format_direct_rgba8_readback :: proc "contextless" (format: Texture_Format) -> bool {
    // Four-channel RGBA8 formats match the shadow layout directly.
    #partial switch format {
    case .RGBA8_Unorm, .RGBA8_Unorm_Srgb, .RGBA8_Snorm, .RGBA8_Uint, .RGBA8_Sint:
        return true
    }
    return false
}

/*
Copies a texture subresource region into a buffer through the host shadow.

Inputs:

- `device_impl`: Device owning the shared copy framebuffer and allocator.
- `cmd`: Recorded copy command with the texture region and buffer layout.
- `loc`: Caller location reported by handle lookups.

Note:

- Renderbuffer, destroyed and zero-name sources are skipped, as are
  depth/stencil formats; compressed formats copy from the texture shadow.
- Single/dual-channel and BGRA 8-bit formats read RGBA8 and convert on the CPU,
  RGBA8 formats read straight into the shadow.
- The touched range of the destination shadow is uploaded once at the end.
*/
@(private = "file")
gl_replay_copy_texture_to_buffer :: proc(
    device_impl: ^GL_Device_Impl,
    cmd: Copy_Texture_To_Buffer_Cmd,
    loc := #caller_location,
) {
    // Resolve both endpoints before probing their native objects.
    tex := gl_texture_get_impl(cmd.src.texture, loc)
    dst := gl_buffer_get_impl(cmd.dst.buffer, loc)
    desc := tex.desc
    // Renderbuffers, destroyed objects and non-texture destinations are skipped.
    if tex.destroyed ||
       tex.gl_texture == 0 ||
       tex.is_renderbuffer ||
       dst.destroyed ||
       dst.gl_buffer == 0 {
        return
    }
    // Depth/stencil readback needs aspect-specific paths WebGL2 does not have.
    if texture_format_is_depth_stencil_format(desc.format) {
        return
    }
    gl_buffer_sync_from_gpu(dst, loc)
    // Compressed textures read back from the shadow, not from the GL texture.
    if texture_format_is_compressed(desc.format) {
        span_end, ok := gl_compressed_copy_shadow_to_buffer(
            tex,
            cmd.src,
            dst.shadow,
            cmd.dst.layout,
            cmd.size,
            loc,
        )
        // Upload the span the copy touched, clamped to the visible buffer.
        if ok && span_end > 0 {
            if span_end > dst.visible_size {
                span_end = dst.visible_size
            }
            if span_end > 0 {
                gl_buffer_upload_range(dst, 0, span_end)
                gl.bind_buffer(dst.target, {})
            }
        }
        return
    }
    // Uncompressed texels are 1x1 blocks, so one row holds `width` texels.
    block_bytes := texture_format_block_copy_size(desc.format, cmd.src.aspect, loc)
    if block_bytes == 0 {
        return
    }
    width_blocks := (cmd.size.width + 0) / 1
    row_bytes := u64(width_blocks) * u64(block_bytes)
    // Honour the caller's row and image strides when they are defined.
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
    // Choose direct readback or CPU conversion for this format.
    format_desc := tex.format_desc
    convert := gl_format_uses_8bit_conversion(desc.format)
    temp_allocator := device_impl.allocator
    temp: []u8
    if convert {
        temp = make([]u8, int(cmd.size.width) * int(cmd.size.height) * 4, temp_allocator)
        defer delete(temp, temp_allocator)
    }
    // Read back through the copy framebuffer with a PACK_ALIGNMENT of one.
    gl.active_texture(gl.TEXTURE0)
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.copy_fbo)
    gl.read_buffer(gl.COLOR_ATTACHMENT0)
    gl.pixel_store_i32(gl.PACK_ALIGNMENT, 1)

    // Read one layer at a time, converting or copying straight into the shadow.
    for z in 0 ..< cmd.size.depth_or_array_layers {
        layer := cmd.src.origin.z + z
        if !gl_replay_texture_attach_read(device_impl, tex, cmd.src.mip_level, layer, loc) {
            break
        }
        slice_offset := base_offset + int(u64(z) * layer_pitch)
        if slice_offset < 0 || slice_offset >= len(dst.shadow) {
            break
        }
        // Conversions read tightly packed RGBA8 rows into the temporary buffer.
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
            if !gl_replay_readback_convert_8bit(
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
            // Direct readback lets GL place the rows at the caller's pitch.
            pack_row_length := i32(0)
            if defined_pitch {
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

    // Restore the default packing state and detach the read attachment.
    gl.pixel_store_i32(gl.PACK_ROW_LENGTH, 0)
    gl.framebuffer_texture_2d(gl.READ_FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, {}, 0)
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, {})

    // Upload the span the readback touched, clamped to the visible buffer size.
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
        gl_buffer_upload_range(dst, upload_start, upload_end - upload_start)
        gl.bind_buffer(dst.target, {})
    }
}

/*
Copies a texture subresource region into another texture.

Inputs:

- `device_impl`: Device owning the shared copy framebuffer.
- `cmd`: Recorded copy command naming both subresource regions.
- `loc`: Caller location reported by handle lookups.

Note:

- Destroyed handles and renderbuffer-backed (multisampled) textures have no GL
  texture to copy from, and depth/stencil copies are skipped.
- Compressed formats copy through both texture shadows and re-upload the
  destination region; other formats copy through the read framebuffer.
*/
@(private = "file")
gl_replay_copy_texture_to_texture :: proc(
    device_impl: ^GL_Device_Impl,
    cmd: Copy_Texture_To_Texture_Cmd,
    loc := #caller_location,
) {
    src := gl_texture_get_impl(cmd.src.texture, loc)
    dst := gl_texture_get_impl(cmd.dst.texture, loc)
    if src.destroyed || dst.destroyed {
        return
    }
    src_depth_stencil := texture_format_is_depth_stencil_format(src.desc.format)
    dst_depth_stencil := texture_format_is_depth_stencil_format(dst.desc.format)
    if src_depth_stencil || dst_depth_stencil {
        if !src_depth_stencil || !dst_depth_stencil {
            gpu_report_validation_error(
                Device(device_impl),
                "depth/stencil copy requires matching depth/stencil formats",
                loc,
            )
            return
        }
        if (src.is_renderbuffer && src.gl_renderbuffer == 0) ||
           (!src.is_renderbuffer && src.gl_texture == 0) ||
           (dst.is_renderbuffer && dst.gl_renderbuffer == 0) ||
           (!dst.is_renderbuffer && dst.gl_texture == 0) {
            return
        }
        gl_replay_copy_depth_stencil_texture(device_impl, src, dst, cmd, loc)
        return
    }
    // Skip handles whose GL texture is gone, such as renderbuffer textures.
    if src.gl_texture == 0 || dst.gl_texture == 0 {
        return
    }
    // Compressed textures copy through the shadows and re-upload the region.
    if texture_format_is_compressed(src.desc.format) ||
       texture_format_is_compressed(dst.desc.format) {
        if !gl_compressed_copy_shadow_to_shadow(src, cmd.src, dst, cmd.dst, cmd.size, loc) {
            return
        }
        block_w, block_h := texture_format_block_dimensions(dst.desc.format, loc)
        width_blocks := cmd.size.width / block_w
        height_blocks := cmd.size.height / block_h
        // Upload the touched block region of every destination layer.
        for z in 0 ..< cmd.size.depth_or_array_layers {
            layer := cmd.dst.origin.z + z
            _ = gl_compressed_upload_shadow_region(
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
    // Non-compressed copies read from the source through the copy framebuffer.
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, device_impl.copy_fbo)
    gl.read_buffer(gl.COLOR_ATTACHMENT0)
    gl.active_texture(gl.TEXTURE0 + GL_TEXTURE_SCRATCH_UNIT)
    gl.bind_texture(dst.target, dst.gl_texture)

    for z in 0 ..< cmd.size.depth_or_array_layers {
        src_layer := cmd.src.origin.z + z
        if !gl_replay_texture_attach_read(device_impl, src, cmd.src.mip_level, src_layer, loc) {
            break
        }
        // 1D targets copy one span; layered targets copy a whole layer and
        // 2D and cube targets copy per face.
        if dst.target == gl.TEXTURE_1D {
            gl.copy_tex_sub_image_1d(
                gl.TEXTURE_1D,
                i32(cmd.dst.mip_level),
                i32(cmd.dst.origin.x),
                i32(cmd.src.origin.x),
                i32(cmd.src.origin.y),
                i32(cmd.size.width),
            )
        } else if gl_is_layered_target(dst.target) {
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

    // Detach the read attachment and leave the scratch unit unbound.
    gl.framebuffer_texture_2d(gl.READ_FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, {}, 0)
    gl.bind_framebuffer(gl.READ_FRAMEBUFFER, {})
    gl.bind_texture(dst.target, {})
}

/*
Clears a texture subresource range to zero using a framebuffer clear.

Inputs:

- `device_impl`: Device owning the shared draw framebuffer.
- `cmd`: Recorded clear command naming the texture and subresource range.
- `loc`: Caller location reported by handle lookups.

Note:

- Color formats clear through `clear_buffer_*`, depth/stencil formats through
  `glClear`, and the touched aspect selects the attachment point.
- Renderbuffer-backed textures (multisampled or stencil-only) clear through the
  renderbuffer attachment; 3D textures clear slice by slice.
*/
@(private = "file")
gl_replay_clear_texture :: proc(
    device_impl: ^GL_Device_Impl,
    cmd: Clear_Texture_Cmd,
    loc := #caller_location,
) {
    tex := gl_texture_get_impl(cmd.dst, loc)
    // A destroyed texture has no storage left to clear.
    if tex.destroyed {
        return
    }
    // Work out which aspects the requested range covers.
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

    // Start from an empty draw framebuffer with clears fully enabled.
    gl.bind_framebuffer(gl.FRAMEBUFFER, device_impl.draw_fbo)
    for i in 0 ..< MAX_COLOR_ATTACHMENTS {
        gl_replay_detach_attachment(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0 + u32(i))
    }
    gl_replay_detach_attachment(gl.FRAMEBUFFER, gl.DEPTH_STENCIL_ATTACHMENT)
    gl_replay_detach_attachment(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT)
    gl_replay_detach_attachment(gl.FRAMEBUFFER, gl.STENCIL_ATTACHMENT)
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

    // The first aspect being cleared selects the attachment point.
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

    // Clear every mip level and layer the range names.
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
            // Attach the touched subresource: renderbuffer, layer or face.
            if tex.is_renderbuffer {
                gl.framebuffer_renderbuffer(
                    gl.FRAMEBUFFER,
                    attach_point,
                    gl.RENDERBUFFER,
                    tex.gl_renderbuffer,
                )
            } else if gl_is_layered_target(tex.target) {
                gl.framebuffer_texture_layer(
                    gl.FRAMEBUFFER,
                    attach_point,
                    tex.gl_texture,
                    i32(mip),
                    i32(layer),
                )
            } else {
                target: u32 = gl.TEXTURE_2D
                if tex.target == gl.TEXTURE_2D_MULTISAMPLE {
                    target = gl.TEXTURE_2D_MULTISAMPLE
                } else if tex.target == gl.TEXTURE_CUBE_MAP {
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
            if !gl_check_framebuffer_complete(
                Device(device_impl),
                gl.FRAMEBUFFER,
                "texture clear",
                loc,
            ) {
                gl.enable(gl.SCISSOR_TEST)
                return
            }
            // Color clears use clear_buffer so integer formats clear exactly.
            if clear_color {
                is_int, is_signed := gl_format_is_int_render_target(desc.format)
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
                // Depth/stencil clears go through glClear with the matching bits.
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

    // clear_texture runs outside a pass; restore the scissor test.
    gl.enable(gl.SCISSOR_TEST)
}

/*
Resolves query results into a destination buffer.

Inputs:

- `device_impl`: Device providing the query table and allocator.
- `cmd`: Recorded resolve command naming the queries and the buffer range.
- `loc`: Caller location reported by handle lookups.

Note:

- Each result is written as a little-endian `u64` into the destination shadow
  and the whole span is uploaded; out-of-range destinations are ignored.
*/
/*
Resets replay state for a compute pass.
*/
@(private = "file")
gl_replay_begin_compute_pass :: proc(
    state: ^GL_Replay_State,
    cmd: Begin_Compute_Pass_Cmd,
    loc := #caller_location,
) {
    _ = cmd
    _ = loc
    gl_replay_reset_pass_state(state)
    state.is_computing = true
}

/*
Ends a compute pass in replay and makes storage writes visible.
*/
@(private = "file")
gl_replay_end_compute_pass :: proc(state: ^GL_Replay_State, loc := #caller_location) {
    _ = loc
    if state.compute_pipeline != nil {
        gl.memory_barrier(gl.ALL_BARRIER_BITS)
    }
    state.compute_pipeline = nil
    state.is_computing = false
    state.bound_groups = {}
    state.group_offsets = {}
    state.dirty_bind_groups = 0
    state.bind_groups_applied = false
}

/*
Binds a compute pipeline in replay; its bind groups are applied lazily before
the first dispatch.
*/
@(private = "file")
gl_replay_set_compute_pipeline :: proc(
    state: ^GL_Replay_State,
    cmd: Set_Compute_Pipeline_Cmd,
    loc := #caller_location,
) {
    pipeline := gl_compute_pipeline_get_impl(cmd.pipeline, loc)
    if pipeline == nil {
        return
    }
    // A pipeline change requires a full bind-group refresh before the dispatch.
    if state.compute_pipeline != pipeline {
        state.compute_pipeline = pipeline
        state.bind_groups_applied = false
    }
}

/*
Marks every writable storage buffer bound for the active compute pipeline as
GPU-written so later host-shadow reads refresh from the GL buffer first.
*/
@(private = "file")
gl_replay_mark_writable_storage :: proc(state: ^GL_Replay_State, loc := #caller_location) {
    layout := gl_replay_current_layout(state)
    if layout == nil {
        return
    }
    for group_index in 0 ..< MAX_BIND_GROUPS {
        group := state.bound_groups[group_index]
        if group == nil {
            continue
        }
        for entry in group.entries {
            if entry.kind != .Storage_Buffer {
                continue
            }
            layout_entry, found := gl_layout_find_entry(layout, u32(group_index), entry.binding)
            if !found || !layout_entry.storage_writable {
                continue
            }
            raw := entry.raw.(GL_Raw_Buffer_Binding)
            if raw.buffer_impl != nil {
                raw.buffer_impl.gpu_written = true
            }
        }
    }
    _ = loc
}

/*
Issues a direct compute dispatch during replay.
*/
@(private = "file")
gl_replay_dispatch_workgroups :: proc(
    state: ^GL_Replay_State,
    cmd: Dispatch_Workgroups_Cmd,
    loc := #caller_location,
) {
    pipeline := state.compute_pipeline
    if pipeline == nil {
        return
    }
    if cmd.workgroup_count_x == 0 ||
       cmd.workgroup_count_y == 0 ||
       cmd.workgroup_count_z == 0 {
        return
    }
    gl_replay_flush_bind_groups(state, loc)
    gl.use_program(pipeline.program)
    gl_replay_apply_compute_immediates(state)
    gl.dispatch_compute(cmd.workgroup_count_x, cmd.workgroup_count_y, cmd.workgroup_count_z)
    gl_replay_mark_writable_storage(state, loc)
    gl.memory_barrier(gl.ALL_BARRIER_BITS)
}

/*
Issues an indirect compute dispatch during replay.
*/
@(private = "file")
gl_replay_dispatch_workgroups_indirect :: proc(
    state: ^GL_Replay_State,
    cmd: Dispatch_Workgroups_Indirect_Cmd,
    loc := #caller_location,
) {
    pipeline := state.compute_pipeline
    if pipeline == nil {
        return
    }
    buffer_impl := gl_buffer_get_impl(cmd.indirect_buffer, loc)
    if _device_validation_indirect_call_enabled(state.device) {
        data, readable := gl_replay_indirect_shadow_range(
            buffer_impl,
            cmd.indirect_offset,
            12,
            loc,
        )
        if readable {
            args: [3]u32
            if !_indirect_decode_args(data, args[:]) {
                return
            }
            limits := _device_get_internal_impl(state.device, loc).limits
            if !_indirect_dispatch_args_valid(
                args[:],
                limits.max_compute_workgroups_per_dimension,
            ) {
                return
            }
        }
    }
    gl_replay_flush_bind_groups(state, loc)
    gl.use_program(pipeline.program)
    gl_replay_apply_compute_immediates(state)
    gl.bind_buffer(gl.DISPATCH_INDIRECT_BUFFER, buffer_impl.gl_buffer)
    gl.dispatch_compute_indirect(i32(cmd.indirect_offset))
    gl.bind_buffer(gl.DISPATCH_INDIRECT_BUFFER, {})
    gl_replay_mark_writable_storage(state, loc)
    gl.memory_barrier(gl.ALL_BARRIER_BITS)
}

@(private = "file")
gl_replay_resolve_query_set :: proc(
    device_impl: ^GL_Device_Impl,
    cmd: Resolve_Query_Set_Cmd,
    loc := #caller_location,
) {
    set_impl := gl_query_set_get_impl(cmd.query_set, loc)
    // A destroyed query set has no queries left to read.
    if set_impl == nil || set_impl.destroyed {
        return
    }
    dst := gl_buffer_get_impl(cmd.destination, loc)
    value_count := int(cmd.query_count) * int(set_impl.results_per_query)
    total_bytes := u64(value_count) * 8
    start := int(cmd.destination_offset)
    end_offset := cmd.destination_offset + total_bytes
    if start < 0 || end_offset > dst.visible_size || int(end_offset) > len(dst.shadow) {
        return
    }
    gl_buffer_sync_from_gpu(dst, loc)
    // Read each query result; a slot without a GL query contributes zero.
    for i in 0 ..< cmd.query_count {
        query := gl_query_set_get_or_create_query(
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
    // Upload the resolved bytes and leave no buffer bound.
    if total_bytes > 0 {
        gl_buffer_upload_range(dst, cmd.destination_offset, total_bytes)
        gl.bind_buffer(dst.target, {})
    }
}

/*
Replays a pre-resolved render-bundle operation stream against the context.

The operations are resolved once when the bundle is finished, so replay avoids
public-handle lookups and uses the same bind-group and vertex-attribute caches
as the render-pass replay path.
*/
@(private = "file")
gl_replay_bundle :: proc(
    state: ^GL_Replay_State,
    bundle: ^GL_Render_Bundle_Impl,
    loc := #caller_location,
) {
    if state.pass_incomplete {
        return
    }
    for op in bundle.ops {
        #partial switch o in op {
        case GL_Bundle_Set_Pipeline_Op:
            if state.pipeline != o.pipeline {
                state.pipeline = o.pipeline
                gl_replay_apply_pipeline(state, loc)
            }
        case GL_Bundle_Set_Bind_Group_Op:
            if o.index < MAX_BIND_GROUPS {
                state.bound_groups[o.index] = o.group
                state.group_offsets[o.index] = o.offsets
                state.dirty_bind_groups |= u32(1) << o.index
            }
        case GL_Bundle_Set_Vertex_Buffer_Op:
            if o.slot < MAX_VERTEX_BUFFERS {
                state.vertex_buffers[o.slot] = GL_Replay_Vertex_Buffer {
                    gl_buffer = o.gl_buffer,
                    offset    = o.offset,
                    size      = o.size,
                    bound     = true,
                }
                state.dirty_vertex_slots |= u32(1) << u32(o.slot)
            }
        case GL_Bundle_Set_Immediate_Op:
            if len(o.data) > 0 {
                start := int(o.offset)
                end := start + len(o.data)
                if start >= 0 && end <= len(state.immediate_data) {
                    copy(state.immediate_data[start:end], o.data)
                }
            }
        case GL_Bundle_Set_Index_Buffer_Op:
            state.index_buffer = GL_Replay_Index_Buffer {
                gl_buffer = o.gl_buffer,
                offset    = o.offset,
                size      = o.size,
                format    = o.format,
                bound     = true,
            }
        case GL_Bundle_Draw_Op:
            cmd := Draw_Cmd {
                vertex_count   = o.vertex_count,
                instance_count = o.instance_count,
                first_vertex   = o.first_vertex,
                first_instance = o.first_instance,
            }
            gl_replay_draw_arrays(state, cmd, loc)
        case GL_Bundle_Draw_Indexed_Op:
            cmd := Draw_Indexed_Cmd {
                index_count    = o.index_count,
                instance_count = o.instance_count,
                first_index    = o.first_index,
                base_vertex    = o.base_vertex,
                first_instance = o.first_instance,
            }
            gl_replay_draw_indexed(state, cmd, loc)
        case GL_Bundle_Draw_Indirect_Op:
            gl_replay_draw_indirect_resolved(
                state,
                o.buffer_impl,
                o.gl_buffer,
                o.offset,
                o.family,
                1,
                loc,
            )
        }
    }
}

/*
Replays every command of a `Command_Allocator` stream against the context.

Inputs:

- `state`: Replay state for the submission.
- `commands`: Allocator holding the recorded commands.
- `loc`: Caller location reported by handle lookups.

Note:

- Commands WebGL2 cannot perform (immediates, indirect and mesh draws, pipeline
  statistics, compute and debug markers) were rejected while recording and are
  skipped here; render bundles recurse into this procedure.
*/
@(private = "file")
gl_replay_commands :: proc(
    state: ^GL_Replay_State,
    commands: ^Command_Allocator,
    loc := #caller_location,
) {
    // Replay the stream from the first recorded command.
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch cmd in raw_cmd^ {
        case Begin_Render_Pass_Cmd:
            gl_replay_begin_pass(state, cmd, loc)
        case Render_Pass_End_Cmd:
            gl_replay_end_pass(state, loc)
        case Begin_Compute_Pass_Cmd:
            gl_replay_begin_compute_pass(state, cmd, loc)
        case End_Compute_Pass_Cmd:
            gl_replay_end_compute_pass(state, loc)
        case Set_Compute_Pipeline_Cmd:
            gl_replay_set_compute_pipeline(state, cmd, loc)
        case Dispatch_Workgroups_Cmd:
            gl_replay_dispatch_workgroups(state, cmd, loc)
        case Dispatch_Workgroups_Indirect_Cmd:
            gl_replay_dispatch_workgroups_indirect(state, cmd, loc)
        case Set_Render_Pipeline_Cmd:
            if impl := gl_render_pipeline_get_impl(cmd.pipeline, loc); impl != nil {
                if state.pipeline != impl {
                    state.pipeline = impl
                    gl_replay_apply_pipeline(state, loc)
                }
            }
        case Set_Bind_Group_Cmd:
            if cmd.index < MAX_BIND_GROUPS {
                if cmd.bind_group == {} {
                    state.bound_groups[cmd.index] = nil
                    state.group_offsets[cmd.index] = nil
                } else {
                    group_impl := gl_bind_group_get_impl(cmd.bind_group, loc)
                    state.bound_groups[cmd.index] = group_impl
                    state.group_offsets[cmd.index] = cmd.dynamic_offsets
                }
                state.dirty_bind_groups |= u32(1) << cmd.index
            }
        case Set_Vertex_Buffer_Cmd:
            if cmd.slot < MAX_VERTEX_BUFFERS {
                impl := gl_buffer_get_impl(cmd.buffer, loc)
                state.vertex_buffers[cmd.slot] = GL_Replay_Vertex_Buffer {
                    gl_buffer = impl.gl_buffer,
                    offset    = cmd.offset,
                    size      = cmd.size,
                    bound     = true,
                }
                state.dirty_vertex_slots |= u32(1) << u32(cmd.slot)
            }
        case Set_Index_Buffer_Cmd:
            impl := gl_buffer_get_impl(cmd.buffer, loc)
            state.index_buffer = GL_Replay_Index_Buffer {
                gl_buffer = impl.gl_buffer,
                offset    = cmd.offset,
                size      = cmd.size,
                format    = cmd.index_format,
                bound     = true,
            }
        case Set_Viewport_Cmd:
            // The shader writer flips clip-space Y so GL attachment rows match
            // WebGPU's top-left origin, so viewport Y needs no conversion.
            gl.viewport(
                i32(cmd.x),
                i32(cmd.y),
                i32(cmd.width),
                i32(cmd.height),
            )
            gl.depth_range_f32(cmd.min_depth, cmd.max_depth)
        case Set_Scissor_Cmd:
            gl.scissor(
                i32(cmd.x),
                i32(cmd.y),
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
            gl_replay_apply_stencil_func(state)
        case Set_Immediate_Cmd:
            if len(cmd.data) > 0 {
                start := int(cmd.offset)
                end := start + len(cmd.data)
                if start >= 0 && end <= len(state.immediate_data) {
                    copy(state.immediate_data[start:end], cmd.data)
                }
            }
        case Draw_Cmd:
            gl_replay_draw_arrays(state, cmd, loc)
        case Draw_Indexed_Cmd:
            gl_replay_draw_indexed(state, cmd, loc)
        case Draw_Indirect_Cmd:
            gl_replay_draw_indirect(state, cmd, loc)
        case Multi_Draw_Indirect_Count_Cmd:
            gl_replay_multi_draw_indirect_count(state, cmd, loc)
        case Draw_Mesh_Tasks_Cmd:
        // Unsupported commands are rejected during recording.
        case Push_Debug_Group_Cmd, Pop_Debug_Group_Cmd, Insert_Debug_Marker_Cmd:
        // No debug marker support in the WebGL2 bridge.
        case Execute_Bundle_Cmd:
            // A bundle replays its pre-resolved operation stream directly.
            if bundle, bundle_ok := gl_render_bundle_lookup(state.device, cmd.bundle, loc);
               bundle_ok && bundle != nil {
                gl_replay_bundle(state, bundle, loc)
            }
        case Clear_Buffer_Cmd:
            gl_replay_clear_buffer(cmd, loc)
        case Copy_Buffer_To_Buffer_Cmd:
            gl_replay_copy_buffer_to_buffer(cmd, loc)
        case Copy_Buffer_To_Texture_Cmd:
            gl_replay_copy_buffer_to_texture(cmd, loc)
        case Copy_Texture_To_Buffer_Cmd:
            gl_replay_copy_texture_to_buffer(state.device_impl, cmd, loc)
        case Copy_Texture_To_Texture_Cmd:
            gl_replay_copy_texture_to_texture(state.device_impl, cmd, loc)
        case Clear_Texture_Cmd:
            gl_replay_clear_texture(state.device_impl, cmd, loc)
        case Begin_Occlusion_Query_Cmd:
            if state.occlusion_query_set != {} {
                set_impl := gl_query_set_get_impl(state.occlusion_query_set, loc)
                if set_impl != nil && !set_impl.destroyed {
                    query := gl_query_set_get_or_create_query(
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
            set_impl := gl_query_set_get_impl(cmd.query_set, loc)
            if set_impl != nil && !set_impl.destroyed && set_impl.type == .Timestamp {
                query := gl_query_set_get_or_create_query(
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
            gl_replay_resolve_query_set(state.device_impl, cmd, loc)
        case Transition_Buffer_Cmd, Transition_Texture_Cmd:
        }
    }
    // Leave the iterator rewound for the next consumer.
    command_allocator_iterator_reset(commands)
}

/*
Replays one command buffer onto the WebGL2 context.

Inputs:

- `device_impl`: Device owning the command buffer's resources.
- `cb`: Command buffer whose recorded commands are replayed.
- `loc`: Caller location reported by handle lookups.

Note:

- A fresh replay state is created per command buffer and the pass state cache
  is reset before the first command runs.
*/
gl_replay_command_buffer :: proc(
    device_impl: ^GL_Device_Impl,
    cb: ^GL_Command_Buffer_Impl,
    loc := #caller_location,
) {
    // Each command buffer replays with its own state cache.
    state := GL_Replay_State {
        device_impl = device_impl,
        device      = Device(device_impl),
    }
    // Reset pass state so the first command starts from a clean cache.
    gl_replay_reset_pass_state(&state)
    gl_replay_commands(&state, &cb.commands, loc)
    // Leave every sampled texture with its whole mip chain available.
    gl_replay_restore_texture_views(&state)
}

/*
Deduplicates resource validation while probing one submission.

Records the bind groups and buffers that already passed validation, so a
command stream reusing the same resources pays for one lookup instead of one
per command. When a table is full, further handles skip the cache and are
validated again.
*/
GL_Submit_Validation_Cache :: struct {
    // Bind groups that already passed validation.
    groups:       [16]Bind_Group,
    // Number of filled entries in `groups`.
    group_count:  int,
    // Buffers that already passed validation.
    buffers:      [32]Buffer,
    // Number of filled entries in `buffers`.
    buffer_count: int,
}

/*
Reports whether a bind group is already recorded in the validation cache.

Inputs:

- `cache`: Validation cache to scan.
- `group`: Bind group handle to look for.

Returns:

- `true` when `group` was already recorded.
*/
@(private = "file")
gl_validation_cache_has_group :: proc(
    cache: ^GL_Submit_Validation_Cache,
    group: Bind_Group,
) -> bool {
    // Only the filled prefix of the table is probed.
    for i in 0 ..< cache.group_count {
        if cache.groups[i] == group {
            return true
        }
    }
    return false
}

/*
Records a bind group that passed validation in the cache.

Inputs:

- `cache`: Validation cache to extend.
- `group`: Bind group handle that passed validation.

Note:

- Groups beyond the fixed capacity are not recorded and stay uncached.
*/
@(private = "file")
gl_validation_cache_add_group :: proc(cache: ^GL_Submit_Validation_Cache, group: Bind_Group) {
    // Ignore the entry once the table is full.
    if cache.group_count < len(cache.groups) {
        cache.groups[cache.group_count] = group
        cache.group_count += 1
    }
}

/*
Reports whether a buffer is already recorded in the validation cache.

Inputs:

- `cache`: Validation cache to scan.
- `buffer`: Buffer handle to look for.

Returns:

- `true` when `buffer` was already recorded.
*/
@(private = "file")
gl_validation_cache_has_buffer :: proc(
    cache: ^GL_Submit_Validation_Cache,
    buffer: Buffer,
) -> bool {
    // Only the filled prefix of the table is probed.
    for i in 0 ..< cache.buffer_count {
        if cache.buffers[i] == buffer {
            return true
        }
    }
    return false
}

/*
Records a buffer that passed validation in the cache.

Inputs:

- `cache`: Validation cache to extend.
- `buffer`: Buffer handle that passed validation.

Note:

- Buffers beyond the fixed capacity are not recorded and stay uncached.
*/
@(private = "file")
gl_validation_cache_add_buffer :: proc(cache: ^GL_Submit_Validation_Cache, buffer: Buffer) {
    // Ignore the entry once the table is full.
    if cache.buffer_count < len(cache.buffers) {
        cache.buffers[cache.buffer_count] = buffer
        cache.buffer_count += 1
    }
}

/*
Probes that an attachment view and its backing texture are still live.

Inputs:

- `device_impl`: Device that reports the validation errors.
- `view`: Texture view to probe.
- `loc`: Caller location reported with the errors.

Returns:

- `true` when the view resolves to a live texture.
*/
@(private = "file")
gl_submit_check_view :: proc(
    device_impl: ^GL_Device_Impl,
    view: Texture_View,
    loc := #caller_location,
) -> bool {
    device := Device(device_impl)
    // An empty handle cannot name an attachment.
    if view == {} {
        gpu_report_validation_error(device, "attachment view is not a live view", loc)
        return false
    }
    // The view must resolve, and its backing texture must still be alive.
    view_impl, view_ok := gl_lookup_texture_view(device, view, loc)
    if !view_ok {
        return false
    }
    _, texture_ok := gl_lookup_texture(device, view_impl.texture, loc)
    return texture_ok
}

/*
Probes that a buffer is live and has no mapping in flight.

Inputs:

- `device_impl`: Device that reports the validation errors.
- `buffer`: Buffer handle to probe.
- `loc`: Caller location reported with the errors.

Returns:

- `true` when the buffer is live and unmapped.

Note:

- Active, pending and creation mappings all conflict with submitted GPU work.
*/
@(private = "file")
gl_submit_check_buffer :: proc(
    device_impl: ^GL_Device_Impl,
    buffer: Buffer,
    loc := #caller_location,
) -> bool {
    device := Device(device_impl)
    impl, ok := gl_lookup_buffer(device, buffer, loc)
    if !ok {
        return false
    }
    // Any mapping state invalidates a submitted use of the buffer.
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

/*
Probes that a texture handle is still live.

Inputs:

- `device_impl`: Device that reports the validation errors.
- `texture`: Texture handle to probe.
- `loc`: Caller location reported with the errors.

Returns:

- `true` when the texture resolves to a live, non-destroyed texture.
*/
@(private = "file")
gl_submit_check_texture :: proc(
    device_impl: ^GL_Device_Impl,
    texture: Texture,
    loc := #caller_location,
) -> bool {
    // The lookup reports the validation error and rejects destroyed textures.
    _, ok := gl_lookup_texture(Device(device_impl), texture, loc)
    return ok
}

/*
Probes a bind group and every resource it references.

Inputs:

- `device_impl`: Device that reports the validation errors.
- `group`: Bind group handle to probe; an empty group passes.
- `loc`: Caller location reported with the errors.

Returns:

- `true` when the group and all of its buffers, textures and samplers are live.
*/
@(private = "file")
gl_submit_check_bind_group :: proc(
    device_impl: ^GL_Device_Impl,
    group: Bind_Group,
    loc := #caller_location,
) -> bool {
    // An empty bind group slot holds no resources and is always valid.
    if group == {} {
        return true
    }
    device := Device(device_impl)
    group_impl, ok := gl_lookup_bind_group(device, group, loc)
    if !ok {
        return false
    }
    // Probe every entry; failures are accumulated so each one is reported.
    valid := true
    for entry in group_impl.entries {
        switch raw in entry.raw {
        case GL_Raw_Buffer_Binding:
            valid &= gl_submit_check_buffer(device_impl, raw.buffer, loc)
        case GL_Raw_Texture_Binding:
            valid &= gl_submit_check_texture(device_impl, raw.texture, loc)
        case GL_Raw_Sampler_Binding:
            _, sampler_ok := gl_lookup_sampler(device, raw.sampler, loc)
            valid &= sampler_ok
        }
    }
    return valid
}

/*
Probes a buffer, reusing the cache entry when it was already checked.

Inputs:

- `cache`: Validation cache shared by the submission.
- `device_impl`: Device that reports the validation errors.
- `buffer`: Buffer handle to probe.
- `loc`: Caller location reported with the errors.

Returns:

- `true` when the buffer passed validation now or earlier in this submission.
*/
@(private = "file")
gl_validate_submit_buffer :: proc(
    cache: ^GL_Submit_Validation_Cache,
    device_impl: ^GL_Device_Impl,
    buffer: Buffer,
    loc := #caller_location,
) -> bool {
    // A cached buffer already passed in this submission.
    if gl_validation_cache_has_buffer(cache, buffer) {
        return true
    }
    if !gl_submit_check_buffer(device_impl, buffer, loc) {
        return false
    }
    gl_validation_cache_add_buffer(cache, buffer)
    return true
}

/*
Probes a bind group, reusing the cache entry when it was already checked.

Inputs:

- `cache`: Validation cache shared by the submission.
- `device_impl`: Device that reports the validation errors.
- `group`: Bind group handle to probe.
- `loc`: Caller location reported with the errors.

Returns:

- `true` when the group passed validation now or earlier in this submission.
*/
@(private = "file")
gl_validate_submit_group :: proc(
    cache: ^GL_Submit_Validation_Cache,
    device_impl: ^GL_Device_Impl,
    group: Bind_Group,
    loc := #caller_location,
) -> bool {
    // A cached group already passed in this submission.
    if gl_validation_cache_has_group(cache, group) {
        return true
    }
    if !gl_submit_check_bind_group(device_impl, group, loc) {
        return false
    }
    gl_validation_cache_add_group(cache, group)
    return true
}

/*
Validates every resource a recorded command stream references.

Inputs:

- `device_impl`: Device that reports the validation errors.
- `commands`: Command allocator to scan.
- `cache`: Validation cache shared across the submission's command buffers.
- `loc`: Caller location reported with the errors.

Returns:

- `true` when every attachment, bind group, buffer, texture, query set and
  bundle is still live.

Note:

- Runs before any GL call, so a destroyed or mapped resource can never reach
  the replay path where handle lookups would panic.
*/
gl_validate_submit_commands :: proc(
    device_impl: ^GL_Device_Impl,
    commands: ^Command_Allocator,
    cache: ^GL_Submit_Validation_Cache,
    loc := #caller_location,
) -> bool {
    valid := true
    device := Device(device_impl)
    // Scan the stream from the first recorded command.
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch c in raw_cmd^ {
        // Attachments, resolve targets, depth/stencil and the occlusion set.
        case Begin_Render_Pass_Cmd:
            for color in c.color_attachments {
                valid &= gl_submit_check_view(device_impl, color.view, loc)
                if color.resolve_target != {} {
                    valid &= gl_submit_check_view(device_impl, color.resolve_target, loc)
                }
            }
            if ds, has_ds := c.depth_stencil_attachment.?; has_ds {
                valid &= gl_submit_check_view(device_impl, ds.view, loc)
            }
            if c.occlusion_query_set != {} {
                _, query_ok := gl_lookup_query_set(device, c.occlusion_query_set, loc)
                valid &= query_ok
            }
        case Set_Bind_Group_Cmd:
            if c.bind_group != {} {
                valid &= gl_validate_submit_group(cache, device_impl, c.bind_group, loc)
            }
        case Set_Vertex_Buffer_Cmd:
            valid &= gl_validate_submit_buffer(cache, device_impl, c.buffer, loc)
        case Set_Index_Buffer_Cmd:
            valid &= gl_validate_submit_buffer(cache, device_impl, c.buffer, loc)
        case Draw_Indirect_Cmd:
            valid &= gl_validate_submit_buffer(cache, device_impl, c.buffer, loc)
        case Multi_Draw_Indirect_Count_Cmd:
            valid &= gl_validate_submit_buffer(cache, device_impl, c.buffer, loc)
            valid &= gl_validate_submit_buffer(cache, device_impl, c.count_buffer, loc)
        case Copy_Buffer_To_Buffer_Cmd:
            valid &= gl_validate_submit_buffer(cache, device_impl, c.src, loc)
            valid &= gl_validate_submit_buffer(cache, device_impl, c.dst, loc)
        case Copy_Buffer_To_Texture_Cmd:
            valid &= gl_validate_submit_buffer(cache, device_impl, c.src.buffer, loc)
            valid &= gl_submit_check_texture(device_impl, c.dst.texture, loc)
        case Copy_Texture_To_Buffer_Cmd:
            valid &= gl_submit_check_texture(device_impl, c.src.texture, loc)
            valid &= gl_validate_submit_buffer(cache, device_impl, c.dst.buffer, loc)
        case Copy_Texture_To_Texture_Cmd:
            valid &= gl_submit_check_texture(device_impl, c.src.texture, loc)
            valid &= gl_submit_check_texture(device_impl, c.dst.texture, loc)
        case Clear_Buffer_Cmd:
            valid &= gl_validate_submit_buffer(cache, device_impl, c.dst, loc)
        case Clear_Texture_Cmd:
            valid &= gl_submit_check_texture(device_impl, c.dst, loc)
        case Resolve_Query_Set_Cmd:
            // Resolves read the query set and write the destination buffer.
            _, query_ok := gl_lookup_query_set(device, c.query_set, loc)
            valid &= query_ok
            valid &= gl_validate_submit_buffer(cache, device_impl, c.destination, loc)
        case Write_Timestamp_Cmd:
            // Timestamp writes must target a query set that is still live.
            _, query_ok := gl_lookup_query_set(device, c.query_set, loc)
            valid &= query_ok
        case Begin_Compute_Pass_Cmd:
            if c.timestamp_writes.query_set != {} {
                _, query_ok := gl_lookup_query_set(device, c.timestamp_writes.query_set, loc)
                valid &= query_ok
            }
        case Dispatch_Workgroups_Indirect_Cmd:
            valid &= gl_validate_submit_buffer(cache, device_impl, c.indirect_buffer, loc)
        case Execute_Bundle_Cmd:
            // The bundle handle must be live, and every resource its immutable
            // command stream references must still be alive at submit time.
            bundle_impl, bundle_ok := gl_render_bundle_lookup(device, c.bundle, loc)
            valid &= bundle_ok
            if bundle_ok {
                valid &= gl_validate_submit_commands(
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
