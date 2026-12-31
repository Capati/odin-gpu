#+build windows
#+vet explicit-allocators
package gpu

import "core:mem"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"

/*
D3D11 command replay, bind/state application and submit validation.

Replays recorded command allocators onto the immediate context: applies bind
groups, immediates, render targets/blend/depth state, vertex/index state,
viewport/scissor, draws/indirects, compute dispatches, transfers, queries,
bundles and debug annotations. Also owns deferred upload/readback paths, strip
restart translation, retained-command cleanup and submit-time resource checks.
*/

/*
Mutable replay state for one command-buffer replay.

Inputs:

- ``device_impl`: Device implementation owning the context/d3d_context.`
- ``render_pipeline`/`compute_pipeline`: Currently bound pipeline implementations.`
- ``bind_groups`/`group_offsets`: Bound bind-group implementations and dynamic offsets.`
- ``render_targets`/`depth_stencil`: Current render-pass output views.`
- ``vertex_buffers`/`index_buffer`: Current geometry bindings and offsets.`
- ``immediate_data`: CPU mirror of immediate/cbuffer constants.`
- ``viewport`/`scissor`: Lazy render state and dirty flags.`
- ``bindings_dirty`/render state dirty flags: Deferred D3D11 state application tracking.`
- ``bound_*_high`: Highest bound register per stage used to unbind only touched slots.`
- ``query_resolves`: Pending query resolves collected during replay.`

Note:

- Initialized per command-buffer replay and reused by nested bundle replay.
*/
D3D11_Replay_Context :: struct {
    device_impl:             ^D3D11_Device_Impl,
    render_pipeline:         ^D3D11_Render_Pipeline_Impl,
    compute_pipeline:        ^D3D11_Compute_Pipeline_Impl,
    blend_constant:          [4]f32,
    stencil_reference:       u32,
    bind_groups:             [MAX_BIND_GROUPS]^D3D11_Bind_Group_Impl,
    group_offsets:           [MAX_BIND_GROUPS][]u32,
    render_targets:          [MAX_COLOR_ATTACHMENTS]^d3d11.IRenderTargetView,
    rtv_count:               u32,
    depth_stencil:           ^d3d11.IDepthStencilView,
    vertex_buffers:          [MAX_VERTEX_BUFFERS]Buffer,
    vertex_offsets:          [MAX_VERTEX_BUFFERS]u64,
    vertex_sizes:            [MAX_VERTEX_BUFFERS]u64,
    index_buffer:            Buffer,
    index_format:            Index_Format,
    index_offset:            u64,
    index_buffer_size:       u64,
    immediate_data:          [MAX_IMMEDIATE_DATA_BYTES]u8,
    first_vertex:            u32,
    first_instance:          u32,
    workgroup_count_x:       u32,
    workgroup_count_y:       u32,
    workgroup_count_z:       u32,
    // Viewport/scissor are applied lazily before a draw so clear-only passes
    // emit no D3D11 viewport/scissor calls and repeated sets coalesce.
    viewport:                d3d11.VIEWPORT,
    scissor:                 win32.RECT,
    viewport_dirty:          bool,
    scissor_dirty:           bool,
    pass:                    ^D3D11_Replay_Pass,
    pass_storage:            D3D11_Replay_Pass,
    query_resolves:          ^[dynamic]D3D11_Pending_Query_Resolve,
    active_statistics_query: ^d3d11.IQuery,

    // State tracking: avoid re-issuing identical D3D11 state calls on draws
    // when the pipeline, bind groups or render state did not change.
    bindings_dirty:           [3]bool,
    render_targets_dirty:     bool,
    render_blend_dirty:       bool,
    render_depth_dirty:       bool,
    vertex_buffers_dirty:     bool,
    index_buffer_dirty:       bool,
    internal_cbv_bound:       [3]bool,
    immediate_uploaded:       [D3D11_INTERNAL_CBV_SIZE]u8,
    immediate_uploaded_valid: bool,
    // Highest D3D11 binding slots touched since the last unbind, per stage
    // (0=VS, 1=PS, 2=CS), so unbinding only clears what was actually bound.
    bound_cbv_high:           [3]u32,
    bound_srv_high:           [3]u32,
    bound_sampler_high:       [3]u32,
    bound_cs_uav_high:        u32,
    om_uav_high:              u32,
    om_bound:                 bool,
    compute_shader_dirty:     bool,
    bound_group_handles:      [MAX_BIND_GROUPS]Bind_Group,
    bind_targets:             D3D11_Replay_Bind_Targets,
}

/*
Recorded color resolve from a render-pass attachment.

Inputs:

- ``src`/`dst`: Source and resolve-target textures.`
- ``src_mip`/`src_layer`/`src_mips`: Source subresource and mip count.`
- ``dst_mip`/`dst_layer`/`dst_mips`: Destination subresource and mip count.`
- ``format`: DXGI resolve format.`
*/
D3D11_Replay_Resolve :: struct {
    // Source texture handle.
    src:       Texture,
    // Source mip level, array layer and mip count.
    src_mip:   u32,
    src_layer: u32,
    src_mips:  u32,
    // Destination texture handle.
    dst:       Texture,
    // Destination mip level, array layer and mip count.
    dst_mip:   u32,
    dst_layer: u32,
    dst_mips:  u32,
    // Resolve format.
    format:    Texture_Format,
}

/*
Per-render-pass replay bookkeeping.

Inputs:

- ``width`/`height`: Render target dimensions.`
- ``has_ds`: Whether the pass has a depth/stencil attachment.`
- ``occlusion_query_set`: Configured occlusion query set.`
- ``active_occlusion_query`: Currently open occlusion query.`
- ``resolves`: Recorded color resolves.`
- ``discard_rtvs`/`discard_dsv`: Views to discard at pass end.`
*/
D3D11_Replay_Pass :: struct {
    // Render target dimensions.
    width:                  u32,
    height:                 u32,
    // Whether a depth/stencil attachment is present.
    has_ds:                 bool,
    // Configured occlusion query set and active query.
    occlusion_query_set:    Query_Set,
    active_occlusion_query: ^d3d11.IQuery,
    // Recorded color resolves.
    resolves:               [MAX_COLOR_ATTACHMENTS]D3D11_Replay_Resolve,
    resolve_count:          u32,
    // Views to discard at pass end.
    discard_rtvs:           [MAX_COLOR_ATTACHMENTS]^d3d11.IRenderTargetView,
    discard_rtv_count:      u32,
    discard_dsv:            ^d3d11.IDepthStencilView,
}

/*
Returns the dynamic offset for a binding.

Inputs:

- ``group`: Bind group implementation with sorted dynamic bindings.`
- ``offsets`: Supplied dynamic offsets.`
- ``binding`: Binding index to look up.`

Returns:

- The matching dynamic offset, or `0` when absent.
*/
d3d11_replay_dynamic_offset :: proc(
    group: ^D3D11_Bind_Group_Impl,
    offsets: []u32,
    binding: u32,
) -> u32 {
    // Return the dynamic offset matching the binding.
    for dyn_binding, i in group.dynamic_bindings {
        if dyn_binding.binding == binding && i < len(offsets) {
            return offsets[i]
        }
    }
    return 0
}

/*
Maps a buffer storage for replay writes.

Inputs:

- ``impl`: Buffer implementation to map.`
- ``loc`: Caller location.`

Returns:

- `ptr`: Mapped CPU pointer, or `nil` on failure.
- `ok`: `true` when mapped.

Note:

- Selects the staging or mappable-default storage type and records the temporary mapping.
*/
@(private = "file")
d3d11_replay_buffer_write_begin_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) -> (
    ptr: rawptr,
    ok: bool,
) {
    // Ensure initialized storage, select mapping type and map the buffer.
    device_impl := d3d11_device_get_impl(impl.device, loc)
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
    storage_type := D3D11_Buffer_Storage_Type.Staging
    map_type := d3d11.MAP.WRITE
    if d3d11_buffer_can_use_mappable_default(impl, loc) {
        storage_type = .GPU_Writable_Non_Constant_Buffer
        map_type = .READ_WRITE
    }
    storage := d3d11_buffer_sync_storage_locked(impl, storage_type, loc)
    if storage == nil || storage.d3d_buffer == nil {
        return nil, false
    }
    mapped: d3d11.MAPPED_SUBRESOURCE
    if device_impl.d3d_context->Map(
           cast(^d3d11.IResource)storage.d3d_buffer,
           0,
           map_type,
           {},
           &mapped,
       ) !=
       win32.S_OK {
        return nil, false
    }
    impl.temporary_map_storage = storage_type
    return mapped.pData, true
}

/*
Ends a replay buffer write mapping.

Inputs:

- ``impl`: Buffer implementation whose mapping ends.`

Note:

- Unmaps the temporary storage, marks it updated and invalidates host shadows.
*/
@(private = "file")
d3d11_replay_buffer_write_end_locked :: proc(impl: ^D3D11_Buffer_Impl, loc := #caller_location) {
    // Unmap temporary storage and mark the buffer updated.
    device_impl := d3d11_device_get_impl(impl.device, loc)
    storage := &impl.storages[impl.temporary_map_storage]
    if storage.d3d_buffer != nil {
        device_impl.d3d_context->Unmap(cast(^d3d11.IResource)storage.d3d_buffer, 0)
    }
    d3d11_buffer_mark_updated(impl, impl.temporary_map_storage)
    d3d11_buffer_invalidate_host_shadow(impl)
    impl.temporary_map_storage = .Staging
}

/*
Maps a buffer for replay reads.

Inputs:

- ``impl`: Buffer implementation to read.`
- ``loc`: Caller location.`

Returns:

- `ptr`: Mapped or upload-data pointer, or `nil` on failure.
- `ok`: `true` when readable.

Note:

- Upload buffers return their host data directly.
*/
@(private = "file")
d3d11_replay_buffer_read_begin_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) -> (
    ptr: rawptr,
    ok: bool,
) {
    // Return upload host data or map GPU storage for reading.
    if impl.is_upload {
        if len(impl.upload_data) == 0 {
            return nil, false
        }
        return raw_data(impl.upload_data), true
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
    storage_type := D3D11_Buffer_Storage_Type.Staging
    if d3d11_buffer_can_use_mappable_default(impl, loc) {
        storage_type = .GPU_Writable_Non_Constant_Buffer
    }
    storage := d3d11_buffer_sync_storage_locked(impl, storage_type, loc)
    if storage == nil || storage.d3d_buffer == nil {
        return nil, false
    }
    mapped: d3d11.MAPPED_SUBRESOURCE
    if device_impl.d3d_context->Map(
           cast(^d3d11.IResource)storage.d3d_buffer,
           0,
           .READ,
           {},
           &mapped,
       ) !=
       win32.S_OK {
        return nil, false
    }
    impl.temporary_map_storage = storage_type
    return mapped.pData, true
}

/*
Ends a replay buffer read mapping.

Inputs:

- ``impl`: Buffer implementation whose mapping ends.`
*/
@(private = "file")
d3d11_replay_buffer_read_end_locked :: proc(impl: ^D3D11_Buffer_Impl, loc := #caller_location) {
    device_impl := d3d11_device_get_impl(impl.device, loc)
    storage := &impl.storages[impl.temporary_map_storage]
    if storage.d3d_buffer != nil {
        device_impl.d3d_context->Unmap(cast(^d3d11.IResource)storage.d3d_buffer, 0)
    }
    impl.temporary_map_storage = .Staging
}

/*
Creates or returns the shared immediate constant buffer.

Inputs:

- ``impl`: Device implementation.`
- ``loc`: Caller location.`

Returns:

- The internal constant-buffer handle.

Note:

- Creation failures panic through `d3d_check`.
*/
@(private = "file")
d3d11_replay_ensure_immediate_buffer_locked :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> ^d3d11.IBuffer {
    // Lazily create the internal immediate constant buffer.
    if impl.immediate_buffer != nil {
        return impl.immediate_buffer
    }
    desc := d3d11.BUFFER_DESC {
        ByteWidth = D3D11_INTERNAL_CBV_SIZE,
        Usage     = .DEFAULT,
        BindFlags = {.CONSTANT_BUFFER},
        MiscFlags = {},
    }
    buffer: ^d3d11.IBuffer
    d3d_check(
        impl.d3d_device->CreateBuffer(&desc, nil, &buffer),
        "D3D11: failed to create immediate constant buffer",
        loc,
    )
    context.allocator = impl.allocator
    impl.immediate_buffer = buffer
    return buffer
}

/*
Uploads/binds immediate data and builtin draw/dispatch values.

Inputs:

- ``ctx`: Replay context holding immediate data and builtin values.`
- ``layout`: Active pipeline layout, or `nil`.`
- ``for_compute`: Whether to bind the internal CBV for compute stage.`

Note:

- Only uploads when the 96-byte parameter block changed; binds slot 13 for VS/PS or CS.
*/
@(private = "file")
d3d11_replay_apply_immediates_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    layout: ^D3D11_Pipeline_Layout_Impl,
    for_compute: bool,
    loc := #caller_location,
) {
    // Pack immediate/builtin data, upload when changed and bind the CBV slot.
    impl := ctx.device_impl
    cbuffer := d3d11_replay_ensure_immediate_buffer_locked(impl, loc)

    data: [D3D11_INTERNAL_CBV_SIZE]u8
    if layout != nil {
        copy_size := min(int(layout.immediate_size), MAX_IMMEDIATE_DATA_BYTES)
        if copy_size > 0 {
            mem.copy(&data[0], &ctx.immediate_data[0], copy_size)
        }
    }
    (cast(^u32)&data[D3D11_IMMEDIATE_FIRST_VERTEX_OFFSET])^ = ctx.first_vertex
    (cast(^u32)&data[D3D11_IMMEDIATE_FIRST_INSTANCE_OFFSET])^ = ctx.first_instance
    (cast(^u32)&data[D3D11_IMMEDIATE_NUM_WORKGROUPS_OFFSET])^ = ctx.workgroup_count_x
    (cast(^u32)&data[D3D11_IMMEDIATE_NUM_WORKGROUPS_OFFSET + 4])^ = ctx.workgroup_count_y
    (cast(^u32)&data[D3D11_IMMEDIATE_NUM_WORKGROUPS_OFFSET + 8])^ = ctx.workgroup_count_z
    if !ctx.immediate_uploaded_valid ||
       mem.compare_ptrs(&data[0], &ctx.immediate_uploaded[0], D3D11_INTERNAL_CBV_SIZE) != 0 {
        d3d11_update_subresource_locked(
            impl,
            cast(^d3d11.IResource)cbuffer,
            0,
            nil,
            raw_data(data[:]),
            0,
            0,
            true,
        )
        ctx.immediate_uploaded = data
        ctx.immediate_uploaded_valid = true
    }

    cb := cbuffer
    if for_compute {
        if !ctx.internal_cbv_bound[2] {
            impl.d3d_context->CSSetConstantBuffers(D3D11_INTERNAL_CBV_SLOT, 1, &cb)
            ctx.internal_cbv_bound[2] = true
        }
        if ctx.bound_cbv_high[2] < D3D11_INTERNAL_CBV_SLOT + 1 {
            ctx.bound_cbv_high[2] = D3D11_INTERNAL_CBV_SLOT + 1
        }
    } else {
        if !ctx.internal_cbv_bound[0] {
            impl.d3d_context->VSSetConstantBuffers(D3D11_INTERNAL_CBV_SLOT, 1, &cb)
            ctx.internal_cbv_bound[0] = true
        }
        if !ctx.internal_cbv_bound[1] {
            impl.d3d_context->PSSetConstantBuffers(D3D11_INTERNAL_CBV_SLOT, 1, &cb)
            ctx.internal_cbv_bound[1] = true
        }
        if ctx.bound_cbv_high[0] < D3D11_INTERNAL_CBV_SLOT + 1 {
            ctx.bound_cbv_high[0] = D3D11_INTERNAL_CBV_SLOT + 1
        }
        if ctx.bound_cbv_high[1] < D3D11_INTERNAL_CBV_SLOT + 1 {
            ctx.bound_cbv_high[1] = D3D11_INTERNAL_CBV_SLOT + 1
        }
    }
}

/*
Scratch arrays for applying one stage's bind groups.

Inputs:

- ``cbvs`/`cbv_firsts`/`cbv_nums`: Constant buffer bindings and ranges.`
- ``srvs`/`samplers`/`uavs`: Resource/sampler/UAV binding arrays.`
- ``*_high`: Highest active slot for each binding class.`
*/
@(private = "file")
D3D11_Replay_Bind_Targets :: struct {
    // Constant buffers and their first-constant/count ranges.
    cbvs:         [D3D11_MAX_CBV_SLOTS]^d3d11.IBuffer,
    cbv_firsts:   [D3D11_MAX_CBV_SLOTS]u32,
    cbv_nums:     [D3D11_MAX_CBV_SLOTS]u32,
    // Shader resource views.
    srvs:         [D3D11_MAX_SRV_SLOTS]^d3d11.IShaderResourceView,
    // Sampler states.
    samplers:     [D3D11_MAX_SAMPLER_SLOTS]^d3d11.ISamplerState,
    // Unordered access views.
    uavs:         [D3D11_MAX_UAV_SLOTS]^d3d11.IUnorderedAccessView,
    // Highest active slot for each binding class.
    cbv_high:     u32,
    srv_high:     u32,
    sampler_high: u32,
    uav_high:     u32,
}

/*
Resolves one bind-group entry into native replay bindings.

Inputs:

- ``ctx`: Replay context with dynamic offsets.`
- ``stage_index`: Stage index (0=VS, 1=PS, 2=CS).`
- ``group_impl`/`group_index`: Bind-group implementation and slot.`
- ``binding`: Public binding index.`
- ``entry`: Resolved bind-group entry.`
- ``class`/`slot`/`role`: Reflected binding class, register slot and role.`
- ``targets`: Per-stage target arrays receiving native views/buffers.`

Note:

- External textures expand to plane SRVs and a parameter CBV; textures are zero-initialized.
*/
@(private = "file")
d3d11_replay_bind_entry_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    stage_index: int,
    group_impl: ^D3D11_Bind_Group_Impl,
    group_index: u32,
    binding: u32,
    entry: D3D11_Bind_Group_Entry,
    class: D3D11_Binding_Class,
    slot: u32,
    role: D3D11_Binding_Role,
    targets: ^D3D11_Replay_Bind_Targets,
    loc := #caller_location,
) {
    dyn: u32
    if entry.is_dynamic {
        dyn = d3d11_replay_dynamic_offset(group_impl, ctx.group_offsets[group_index], binding)
    }
    switch entry.kind {
    case .Buffer:
        switch class {
        case .Cbv:
            if slot < D3D11_MAX_CBV_SLOTS && entry.buffer_impl != nil {
                storage := d3d11_buffer_get_constant_storage_locked(entry.buffer_impl, loc)
                if storage != nil && storage.d3d_buffer != nil {
                    targets.cbvs[slot] = storage.d3d_buffer
                    // D3D11 SetConstantBuffers1 offsets and counts are in
                    // 16-byte shader constants and must be multiples of 16
                    // constants (256 bytes).
                    first := u32((entry.buffer_offset + u64(dyn)) / 16)
                    num := u32(((entry.buffer_size + 255) / 256) * 16)
                    if num < 16 {
                        num = 16
                    }
                    if num > 4096 {
                        num = 4096
                    }
                    targets.cbv_firsts[slot] = first
                    targets.cbv_nums[slot] = num
                    if slot + 1 > targets.cbv_high {
                        targets.cbv_high = slot + 1
                    }
                }
            }
        case .Srv:
            if slot < D3D11_MAX_SRV_SLOTS && entry.buffer_impl != nil {
                offset := (entry.buffer_offset + u64(dyn)) & ~u64(3)
                targets.srvs[slot] = d3d11_buffer_get_or_create_srv_locked(
                    entry.buffer_impl,
                    offset,
                    entry.buffer_size,
                    loc,
                )
                if slot + 1 > targets.srv_high {
                    targets.srv_high = slot + 1
                }
            }
        case .Uav:
            if stage_index == 2 && slot < D3D11_MAX_UAV_SLOTS && entry.buffer_impl != nil {
                offset := (entry.buffer_offset + u64(dyn)) & ~u64(3)
                targets.uavs[slot] = d3d11_buffer_get_or_create_uav_locked(
                    entry.buffer_impl,
                    offset,
                    entry.buffer_size,
                    loc,
                )
                if slot + 1 > targets.uav_high {
                    targets.uav_high = slot + 1
                }
            }
        case .Sampler:
        }
    case .Texture_View:
        tex_impl := d3d11_texture_get_impl(entry.texture_view_impl.texture, loc)
        d3d11_texture_ensure_zero_initialized_locked(tex_impl, loc)
        switch class {
        case .Srv:
            if slot < D3D11_MAX_SRV_SLOTS {
                targets.srvs[slot] = d3d11_texture_view_get_or_create_srv_locked(
                    entry.texture_view_impl,
                    loc,
                )
                if slot + 1 > targets.srv_high {
                    targets.srv_high = slot + 1
                }
            }
        case .Uav:
            if stage_index == 2 && slot < D3D11_MAX_UAV_SLOTS {
                targets.uavs[slot] = d3d11_texture_view_get_or_create_uav_locked(
                    entry.texture_view_impl,
                    loc,
                )
                if slot + 1 > targets.uav_high {
                    targets.uav_high = slot + 1
                }
            }
        case .Cbv, .Sampler:
        }
    case .Sampler:
        if slot < D3D11_MAX_SAMPLER_SLOTS && entry.sampler_impl != nil {
            targets.samplers[slot] = entry.sampler_impl.d3d_sampler_state
            if slot + 1 > targets.sampler_high {
                targets.sampler_high = slot + 1
            }
        }
    case .External_Texture:
        ext := entry.external_impl
        if ext == nil {
            return
        }
        switch class {
        case .Srv:
            if slot < D3D11_MAX_SRV_SLOTS {
                plane := 0
                #partial switch role {
                case .External_Plane1:
                    plane = 1
                case .External_Plane2:
                    plane = 2
                }
                if u32(plane) >= ext.num_planes {
                    plane = 0
                }
                view_impl := ext.plane_impls[plane]
                if view_impl != nil {
                    tex_impl := d3d11_texture_get_impl(view_impl.texture, loc)
                    d3d11_texture_ensure_zero_initialized_locked(tex_impl, loc)
                    targets.srvs[slot] = d3d11_texture_view_get_or_create_srv_locked(
                        view_impl,
                        loc,
                    )
                    if slot + 1 > targets.srv_high {
                        targets.srv_high = slot + 1
                    }
                }
            }
        case .Cbv:
            if role == .External_Params && slot < D3D11_MAX_CBV_SLOTS && ext.params_buffer != nil {
                targets.cbvs[slot] = ext.params_buffer
                targets.cbv_firsts[slot] = 0
                targets.cbv_nums[slot] = D3D11_EXTERNAL_TEXTURE_PARAMS_BUFFER_SIZE / 16
                if slot + 1 > targets.cbv_high {
                    targets.cbv_high = slot + 1
                }
            }
        case .Sampler, .Uav:
        }
    }
}

/*
Applies all reflected bind groups for one shader stage.

Inputs:

- ``ctx`: Replay context with bind groups and target scratch storage.`
- ``stage_index`: Stage index (0=VS, 1=PS, 2=CS).`
- ``compiled`: Compiled shader whose bindings drive the slot ranges.`

Note:

- Clears only the slot ranges declared by the shader, fills targets then issues the
  stage bind calls.
*/
@(private = "file")
d3d11_replay_apply_bind_groups_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    stage_index: int,
    compiled: ^D3D11_Compiled_Shader,
    loc := #caller_location,
) {
    if compiled == nil {
        return
    }
    impl := ctx.device_impl
    d3d_ctx := impl.d3d_context
    d3d_ctx1 := impl.d3d_context1
    targets := &ctx.bind_targets

    // Compute the used slot ranges for this stage and clear only those slots;
    // D3D only reads the [0, high) ranges that are bound.
    cbv_high: u32
    srv_high: u32
    sampler_high: u32
    uav_high: u32
    for binding in compiled.bindings {
        switch binding.class {
        case .Cbv:
            if binding.slot < D3D11_MAX_CBV_SLOTS && binding.slot + 1 > cbv_high {
                cbv_high = binding.slot + 1
            }
        case .Srv:
            if binding.slot < D3D11_MAX_SRV_SLOTS && binding.slot + 1 > srv_high {
                srv_high = binding.slot + 1
            }
        case .Sampler:
            if binding.slot < D3D11_MAX_SAMPLER_SLOTS && binding.slot + 1 > sampler_high {
                sampler_high = binding.slot + 1
            }
        case .Uav:
            if stage_index == 2 &&
               binding.slot < D3D11_MAX_UAV_SLOTS &&
               binding.slot + 1 > uav_high {
                uav_high = binding.slot + 1
            }
        }
    }
    for i in 0 ..< cbv_high {
        targets.cbvs[i] = nil
        targets.cbv_firsts[i] = 0
        targets.cbv_nums[i] = 0
    }
    for i in 0 ..< srv_high {
        targets.srvs[i] = nil
    }
    for i in 0 ..< sampler_high {
        targets.samplers[i] = nil
    }
    for i in 0 ..< uav_high {
        targets.uavs[i] = nil
    }
    targets.cbv_high = 0
    targets.srv_high = 0
    targets.sampler_high = 0
    targets.uav_high = 0

    for binding in compiled.bindings {
        if binding.group >= MAX_BIND_GROUPS {
            continue
        }
        group_impl := ctx.bind_groups[binding.group]
        if group_impl == nil {
            continue
        }
        entry, found := group_impl.entries[binding.binding]
        if !found {
            continue
        }
        d3d11_replay_bind_entry_locked(
            ctx,
            stage_index,
            group_impl,
            binding.group,
            binding.binding,
            entry,
            binding.class,
            binding.slot,
            binding.role,
            targets,
            loc,
        )
    }

    // D3D11 forbids binding one resource as both shader input and UAV during
    // a dispatch. Bind group swaps such as storage-buffer ping-pong move a
    // resource between those roles, so clear the old compute inputs/outputs
    // before installing the new set.
    if stage_index == 2 {
        if targets.uav_high > 0 && ctx.bound_srv_high[2] > 0 {
            null_srvs: [D3D11_MAX_SRV_SLOTS]^d3d11.IShaderResourceView
            d3d_ctx->CSSetShaderResources(0, ctx.bound_srv_high[2], &null_srvs[0])
            ctx.bound_srv_high[2] = 0
        }
        if targets.srv_high > 0 && ctx.bound_cs_uav_high > 0 {
            null_uavs: [D3D11_MAX_UAV_SLOTS]^d3d11.IUnorderedAccessView
            d3d_ctx->CSSetUnorderedAccessViews(
                0,
                ctx.bound_cs_uav_high,
                &null_uavs[0],
                nil,
            )
            ctx.bound_cs_uav_high = 0
        }
    }

    switch stage_index {
    case 0:
        if targets.cbv_high > 0 {
            d3d_ctx1->VSSetConstantBuffers1(
                0,
                targets.cbv_high,
                &targets.cbvs[0],
                &targets.cbv_firsts[0],
                &targets.cbv_nums[0],
            )
            if targets.cbv_high > ctx.bound_cbv_high[0] {
                ctx.bound_cbv_high[0] = targets.cbv_high
            }
        }
        if targets.srv_high > 0 {
            d3d_ctx->VSSetShaderResources(0, targets.srv_high, &targets.srvs[0])
            if targets.srv_high > ctx.bound_srv_high[0] {
                ctx.bound_srv_high[0] = targets.srv_high
            }
        }
        if targets.sampler_high > 0 {
            d3d_ctx->VSSetSamplers(0, targets.sampler_high, &targets.samplers[0])
            if targets.sampler_high > ctx.bound_sampler_high[0] {
                ctx.bound_sampler_high[0] = targets.sampler_high
            }
        }
    case 1:
        if targets.cbv_high > 0 {
            d3d_ctx1->PSSetConstantBuffers1(
                0,
                targets.cbv_high,
                &targets.cbvs[0],
                &targets.cbv_firsts[0],
                &targets.cbv_nums[0],
            )
            if targets.cbv_high > ctx.bound_cbv_high[1] {
                ctx.bound_cbv_high[1] = targets.cbv_high
            }
        }
        if targets.srv_high > 0 {
            d3d_ctx->PSSetShaderResources(0, targets.srv_high, &targets.srvs[0])
            if targets.srv_high > ctx.bound_srv_high[1] {
                ctx.bound_srv_high[1] = targets.srv_high
            }
        }
        if targets.sampler_high > 0 {
            d3d_ctx->PSSetSamplers(0, targets.sampler_high, &targets.samplers[0])
            if targets.sampler_high > ctx.bound_sampler_high[1] {
                ctx.bound_sampler_high[1] = targets.sampler_high
            }
        }
    case 2:
        if targets.cbv_high > 0 {
            d3d_ctx1->CSSetConstantBuffers1(
                0,
                targets.cbv_high,
                &targets.cbvs[0],
                &targets.cbv_firsts[0],
                &targets.cbv_nums[0],
            )
            if targets.cbv_high > ctx.bound_cbv_high[2] {
                ctx.bound_cbv_high[2] = targets.cbv_high
            }
        }
        if targets.srv_high > 0 {
            d3d_ctx->CSSetShaderResources(0, targets.srv_high, &targets.srvs[0])
            if targets.srv_high > ctx.bound_srv_high[2] {
                ctx.bound_srv_high[2] = targets.srv_high
            }
        }
        if targets.sampler_high > 0 {
            d3d_ctx->CSSetSamplers(0, targets.sampler_high, &targets.samplers[0])
            if targets.sampler_high > ctx.bound_sampler_high[2] {
                ctx.bound_sampler_high[2] = targets.sampler_high
            }
        }
        if targets.uav_high > 0 {
            d3d_ctx->CSSetUnorderedAccessViews(0, targets.uav_high, &targets.uavs[0], nil)
            if targets.uav_high > ctx.bound_cs_uav_high {
                ctx.bound_cs_uav_high = targets.uav_high
            }
        }
    }
}

/*
Applies render targets, UAV overlap, blend and depth-stencil state.

Inputs:

- ``ctx`: Replay context with dirty flags and output views.`
- ``pipeline`: Active render pipeline.`
- ``loc`: Caller location.`

Note:

- Handles fragment UAV slots overlapping render-target slots via
  OMSetRenderTargetsAndUnorderedAccessViews.
*/
@(private = "file")
d3d11_replay_apply_render_outputs_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    pipeline: ^D3D11_Render_Pipeline_Impl,
    loc := #caller_location,
) {
    // Apply render targets/UAVs, blend state and depth-stencil state.
    if !ctx.render_targets_dirty && !ctx.render_blend_dirty && !ctx.render_depth_dirty {
        return
    }
    impl := ctx.device_impl
    d3d_ctx := impl.d3d_context

    if ctx.render_targets_dirty {
        bindings: []D3D11_Shader_Binding
        if pipeline.fragment_compiled != nil {
            bindings = pipeline.fragment_compiled.bindings
        }

        has_uav := false
        max_slot: u32
        for binding in bindings {
            if binding.class != .Uav {
                continue
            }
            has_uav = true
            if binding.slot > max_slot {
                max_slot = binding.slot
            }
        }
        rtv_ptr: [^]^d3d11.IRenderTargetView = ctx.rtv_count > 0 ? &ctx.render_targets[0] : nil
        if has_uav && max_slot >= ctx.rtv_count {
            uavs: [D3D11_MAX_UAV_SLOTS]^d3d11.IUnorderedAccessView
            highest_uav_slot: u32
            for binding in bindings {
                if binding.class != .Uav || binding.group >= MAX_BIND_GROUPS {
                    continue
                }
                if binding.slot < ctx.rtv_count {
                    continue
                }
                group_impl := ctx.bind_groups[binding.group]
                if group_impl == nil {
                    continue
                }
                entry, found := group_impl.entries[binding.binding]
                if !found {
                    continue
                }
                index := binding.slot - ctx.rtv_count
                if index >= u32(D3D11_MAX_UAV_SLOTS) {
                    continue
                }
                dyn: u32
                if entry.is_dynamic {
                    dyn = d3d11_replay_dynamic_offset(
                        group_impl,
                        ctx.group_offsets[binding.group],
                        binding.binding,
                    )
                }
                switch entry.kind {
                case .Buffer:
                    if entry.buffer_impl != nil {
                        offset := (entry.buffer_offset + u64(dyn)) & ~u64(3)
                        uavs[index] = d3d11_buffer_get_or_create_uav_locked(
                            entry.buffer_impl,
                            offset,
                            entry.buffer_size,
                            loc,
                        )
                    }
                case .Texture_View:
                    tex_impl := d3d11_texture_get_impl(entry.texture_view_impl.texture, loc)
                    d3d11_texture_ensure_zero_initialized_locked(tex_impl, loc)
                    uavs[index] = d3d11_texture_view_get_or_create_uav_locked(
                        entry.texture_view_impl,
                        loc,
                    )
                case .Sampler, .External_Texture:
                }
                if uavs[index] != nil && binding.slot + 1 > highest_uav_slot {
                    highest_uav_slot = binding.slot + 1
                }
            }
            d3d_ctx->OMSetRenderTargetsAndUnorderedAccessViews(
                ctx.rtv_count,
                rtv_ptr,
                ctx.depth_stencil,
                ctx.rtv_count,
                max_slot - ctx.rtv_count + 1,
                &uavs[0],
                nil,
            )
            if ctx.rtv_count > 0 || ctx.depth_stencil != nil || highest_uav_slot > 0 {
                ctx.om_bound = true
            }
            if highest_uav_slot > ctx.om_uav_high {
                ctx.om_uav_high = highest_uav_slot
            }
        } else {
            d3d_ctx->OMSetRenderTargets(ctx.rtv_count, rtv_ptr, ctx.depth_stencil)
            if ctx.rtv_count > 0 || ctx.depth_stencil != nil {
                ctx.om_bound = true
            }
        }
        ctx.render_targets_dirty = false
    }
    if ctx.render_blend_dirty {
        d3d_ctx->OMSetBlendState(pipeline.blend_state, &ctx.blend_constant, pipeline.sample_mask)
        ctx.render_blend_dirty = false
    }
    if ctx.render_depth_dirty {
        d3d_ctx->OMSetDepthStencilState(
            pipeline.depth_stencil_state,
            (ctx.stencil_reference & 0xff),
        )
        ctx.render_depth_dirty = false
    }
}

/*
Applies all deferred state required before a draw.

Inputs:

- ``ctx`: Replay context.`
- ``indexed`: Whether an index buffer is required.`
- ``loc`: Caller location.`

Returns:

- `true` when draw state is ready; `false` when required buffers are unavailable.
*/
@(private = "file")
d3d11_replay_prepare_draw_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    indexed: bool,
    loc := #caller_location,
) -> bool {
    // Flush dirty bind groups, immediates, outputs, geometry and viewport state.
    pipeline := ctx.render_pipeline
    if pipeline == nil {
        return false
    }
    impl := ctx.device_impl
    d3d_ctx := impl.d3d_context

    if ctx.bindings_dirty[0] {
        d3d11_replay_apply_bind_groups_locked(ctx, 0, pipeline.vertex_compiled, loc)
        ctx.bindings_dirty[0] = false
    }
    if pipeline.fragment_compiled != nil && ctx.bindings_dirty[1] {
        d3d11_replay_apply_bind_groups_locked(ctx, 1, pipeline.fragment_compiled, loc)
        ctx.bindings_dirty[1] = false
    }
    d3d11_replay_apply_immediates_locked(ctx, pipeline.layout_impl, false, loc)
    d3d11_replay_apply_render_outputs_locked(ctx, pipeline, loc)

    if ctx.vertex_buffers_dirty {
        buffers: [MAX_VERTEX_BUFFERS]^d3d11.IBuffer
        strides: [MAX_VERTEX_BUFFERS]u32
        offsets: [MAX_VERTEX_BUFFERS]u32
        highest := u32(0)
        for slot in 0 ..< MAX_VERTEX_BUFFERS {
            if (pipeline.vertex_mask & (1 << u32(slot))) == 0 {
                continue
            }
            buffer_impl := d3d11_buffer_get_impl(ctx.vertex_buffers[slot], loc)
            storage := d3d11_buffer_get_gpu_storage_locked(buffer_impl, false, loc)
            if storage == nil || storage.d3d_buffer == nil {
                return false
            }
            buffers[slot] = storage.d3d_buffer
            strides[slot] = u32(pipeline.vertex_stride[slot])
            offsets[slot] = u32(ctx.vertex_offsets[slot])
            highest = u32(slot) + 1
        }
        if highest > 0 {
            d3d_ctx->IASetVertexBuffers(0, highest, &buffers[0], &strides[0], &offsets[0])
        }
        ctx.vertex_buffers_dirty = false
    }
    if indexed && ctx.index_buffer_dirty {
        buffer_impl := d3d11_buffer_get_impl(ctx.index_buffer, loc)
        storage := d3d11_buffer_get_gpu_storage_locked(buffer_impl, false, loc)
        if storage == nil || storage.d3d_buffer == nil {
            return false
        }
        format := d3d11_conv_to_index_format(ctx.index_format, loc)
        d3d_ctx->IASetIndexBuffer(storage.d3d_buffer, format, u32(ctx.index_offset))
        ctx.index_buffer_dirty = false
    }
    if ctx.viewport_dirty {
        d3d_ctx->RSSetViewports(1, &ctx.viewport)
        ctx.viewport_dirty = false
    }
    if ctx.scissor_dirty {
        d3d_ctx->RSSetScissorRects(1, &ctx.scissor)
        ctx.scissor_dirty = false
    }
    return true
}

/*
Copies builtin draw/dispatch arguments into the immediate CB.

Inputs:

- ``ctx`: Replay context.`
- ``src_buffer`: GPU buffer holding builtin arguments.`
- ``src_offset`: Byte offset in the source buffer.`
- ``dst_offset`: Byte offset in the internal CB.`
- ``size`: Byte count to copy.`
- ``loc`: Caller location.`

Note:

- Invalidates the CPU mirror cache because the GPU copy changed the CB.
*/
@(private = "file")
d3d11_replay_copy_builtin_immediates_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    src_buffer: ^d3d11.IBuffer,
    src_offset: u64,
    dst_offset: u32,
    size: u32,
    loc := #caller_location,
) {
    dst := d3d11_replay_ensure_immediate_buffer_locked(ctx.device_impl, loc)
    src_box := d3d11.BOX {
        left   = u32(src_offset),
        top    = 0,
        front  = 0,
        right  = u32(src_offset) + size,
        bottom = 1,
        back   = 1,
    }
    ctx.device_impl.d3d_context->CopySubresourceRegion(
        dst,
        0,
        dst_offset,
        0,
        0,
        src_buffer,
        0,
        &src_box,
    )
    // The GPU copy overwrote part of the CPU-mirrored immediate CB.
    ctx.immediate_uploaded_valid = false
}

/*
Reports whether the current replay state accepts one indirect draw record.

Inputs:

- `ctx`: Replay context holding the active pipeline and bound geometry.
- `family`: Draw command family selecting the argument layout.
- `args`: Decoded argument words for one draw.

Returns:

- `true` when the draw arguments fit the bound buffers and feature set.
*/
@(private = "file")
d3d11_replay_indirect_args_valid :: proc(
    ctx: ^D3D11_Replay_Context,
    family: Draw_Command_Family,
    args: []u32,
) -> bool {
    if ctx.render_pipeline == nil || family == .Draw_Mesh_Tasks {
        return false
    }
    indexed := family == .Draw_Indexed
    device := Device(ctx.device_impl)
    return _indirect_draw_args_valid(
        &ctx.render_pipeline.base,
        ctx.vertex_sizes[:],
        ctx.index_buffer != {},
        ctx.index_format,
        ctx.index_buffer_size,
        indexed,
        device_has_feature(device, .Indirect_First_Instance),
        args,
    )
}

/*
Executes one indirect draw from argument words.

Inputs:

- ``ctx`: Replay context.`
- ``family`: Draw command family (draw/indexed).`
- ``args`: Raw argument words read from the indirect buffer.`
- ``loc`: Caller location.`

Note:

- Updates builtin immediates and dispatches direct or indexed draws.
*/
@(private = "file")
d3d11_replay_draw_args :: proc(
    ctx: ^D3D11_Replay_Context,
    family: Draw_Command_Family,
    args: []u32,
    loc := #caller_location,
) {
    // Execute one indirect draw from argument words.
    d3d_ctx := ctx.device_impl.d3d_context
    if _device_validation_indirect_call_enabled(Device(ctx.device_impl)) &&
       !d3d11_replay_indirect_args_valid(ctx, family, args) {
        return
    }
    layout: ^D3D11_Pipeline_Layout_Impl
    if ctx.render_pipeline != nil {
        layout = ctx.render_pipeline.layout_impl
    }
    switch family {
    case .Draw:
        if len(args) < 4 {
            return
        }
        ctx.first_vertex = args[2]
        ctx.first_instance = args[3]
        d3d11_replay_apply_immediates_locked(ctx, layout, false, loc)
        d3d_ctx->DrawInstanced(args[0], args[1], args[2], args[3])
    case .Draw_Indexed:
        if len(args) < 5 {
            return
        }
        ctx.first_vertex = args[3]
        ctx.first_instance = args[4]
        d3d11_replay_apply_immediates_locked(ctx, layout, false, loc)
        d3d11_replay_draw_indexed_locked(
            ctx,
            args[0],
            args[1],
            args[2],
            cast(i32)args[3],
            args[4],
            loc,
        )
    case .Draw_Mesh_Tasks:
    }
}

/*
Maps a buffer range for replay reads.

Inputs:

- ``impl`: Buffer implementation.`
- ``offset`: Byte offset.`
- ``size`: Byte size.`
- ``loc`: Caller location.`

Returns:

- `data`: Mapped slice, or `nil`.
- `ok`: `true` when mapped (zero-size is trivially ok).
*/
@(private = "file")
d3d11_replay_buffer_map_read_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> (
    data: []u8,
    ok: bool,
) {
    // Map the requested buffer range for reading.
    if size == 0 {
        return nil, true
    }
    ptr, mapped := d3d11_buffer_map_read_range_locked(impl, offset, size, loc)
    if !mapped || ptr == nil {
        return nil, false
    }
    return (cast([^]u8)ptr)[:int(size)], true
}

/*
Unmaps a previously read-mapped buffer.

Inputs:

- ``impl`: Buffer implementation.`
- ``loc`: Caller location.`
*/
@(private = "file")
d3d11_replay_buffer_unmap_read_locked :: proc(impl: ^D3D11_Buffer_Impl, loc := #caller_location) {
    d3d11_buffer_unmap_read_range_locked(impl, loc)
}

/*
Reads a buffer range from host shadow or GPU mapping.

Inputs:

- ``ctx`: Replay context.`
- ``impl`: Buffer implementation.`
- ``offset`: Byte offset.`
- ``size`: Byte count.`
- ``seed_shadow`: Whether to seed the host shadow on full-buffer reads.`
- ``loc`: Caller location.`

Returns:

- `data`: Readable bytes, or `nil`.
- `mapped`: Whether the bytes are UV-mapped and need unmapping.
- `ok`: `true` on success.
*/
@(private = "file")
d3d11_replay_buffer_read_cpu_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    seed_shadow: bool,
    loc := #caller_location,
) -> (
    data: []u8,
    mapped: bool,
    ok: bool,
) {
    // Read buffer bytes from host shadow or mapped storage.
    if size == 0 {
        return nil, false, true
    }
    device_impl := ctx.device_impl
    if seed_shadow {
        impl.host_shadow_seen = true
    }
    shadow := d3d11_buffer_host_shadow_slice(device_impl, impl)
    if impl.host_shadow_valid &&
       shadow != nil &&
       offset <= u64(len(shadow)) &&
       size <= u64(len(shadow)) - offset {
        return shadow[int(offset):int(offset + size)], false, true
    }
    ptr, mapped_ok := d3d11_buffer_map_read_range_locked(impl, offset, size, loc)
    if !mapped_ok || ptr == nil {
        return nil, false, false
    }
    mapped_data := (cast([^]u8)ptr)[:int(size)]
    if seed_shadow &&
       offset == 0 &&
       size == impl.visible_size &&
       d3d11_buffer_seed_host_shadow_full(impl, device_impl, mapped_data) {
        d3d11_buffer_unmap_read_range_locked(impl, loc)
        seeded := d3d11_buffer_host_shadow_slice(device_impl, impl)
        if seeded != nil && size <= u64(len(seeded)) {
            return seeded[:int(size)], false, true
        }
        return nil, false, false
    }
    return mapped_data, true, true
}

/*
Copies a buffer range into caller storage during replay.

Inputs:

- ``ctx`: Replay context.`
- ``impl`: Buffer implementation.`
- ``offset`: Byte offset.`
- ``out`: Destination bytes.`
- ``loc`: Caller location.`

Returns:

- `true` when the range was read; `false` when out-of-bounds or unmappable.
*/
@(private = "file")
d3d11_replay_read_buffer_bytes_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    out: []u8,
    loc := #caller_location,
) -> bool {
    // Bounds-check and copy buffer bytes into output storage.
    if u64(len(out)) == 0 {
        return true
    }
    if offset > u64(impl.visible_size) || u64(len(out)) > u64(impl.visible_size) - offset {
        return false
    }
    data, mapped, ok := d3d11_replay_buffer_read_cpu_locked(
        ctx,
        impl,
        offset,
        u64(len(out)),
        true,
        loc,
    )
    if !ok {
        return false
    }
    copy(out, data)
    if mapped {
        d3d11_replay_buffer_unmap_read_locked(impl, loc)
    }
    return true
}

/*
Reports whether strip restart translation is needed.

Inputs:

- ``ctx`: Replay context.`

Returns:

- `true` for strip topologies with an explicit strip index format.
*/
@(private = "file")
d3d11_replay_strip_restart_active :: proc(ctx: ^D3D11_Replay_Context) -> bool {
    // Check whether strip restart splitting is required.
    pipeline := ctx.render_pipeline
    if pipeline == nil || pipeline.strip_index_format == .Undefined {
        return false
    }
    if ctx.index_format != .Uint16 && ctx.index_format != .Uint32 {
        return false
    }
    return pipeline.topology == .Triangle_Strip || pipeline.topology == .Line_Strip
}

/*
Appends a non-empty index run to the restart-run list.

Inputs:

- ``runs`: Destination run list.`
- ``first_index`: First index of the run.`
- ``index_count`: Number of indices in the run.`
*/
@(private = "file")
d3d11_replay_index_add_run :: proc(
    runs: ^[dynamic]D3D11_Index_Restart_Run,
    first_index: u32,
    index_count: u32,
) {
    // Append a non-empty index run.
    if index_count > 0 {
        append(runs, D3D11_Index_Restart_Run {
            first_index = first_index,
            index_count = index_count,
        })
    }
}

/*
Builds and caches index runs split on restart values.

Inputs:

- ``ctx`: Replay context.`
- ``buffer_impl`: Index buffer implementation.`
- ``index_count`: Number of indices.`
- ``first_index`: First index to scan.`
- ``loc`: Caller location.`

Returns:

- `true` when runs were built successfully.

Note:

- Caches runs by buffer revision, index offset/format and draw range.
*/
@(private = "file")
d3d11_replay_build_strip_restart_runs_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    buffer_impl: ^D3D11_Buffer_Impl,
    index_count: u32,
    first_index: u32,
    loc := #caller_location,
) -> bool {
    // Build or reuse cached index runs split on restart values.
    device_impl := ctx.device_impl
    d3d11_buffer_ensure_zero_initialized_locked(buffer_impl, loc)
    buffer_impl.host_shadow_seen = true

    cache := &buffer_impl.index_restart_cache
    revision: u64
    storage_type: D3D11_Buffer_Storage_Type
    has_last_updated := buffer_impl.has_last_updated
    if has_last_updated {
        storage_type = buffer_impl.last_updated_storage
        revision = buffer_impl.storages[storage_type].revision
    }
    if cache.valid &&
       cache.has_last_updated == has_last_updated &&
       cache.revision == revision &&
       cache.storage_type == storage_type &&
       cache.index_offset == ctx.index_offset &&
       cache.first_index == first_index &&
       cache.index_count == index_count &&
       cache.format == ctx.index_format {
        return true
    }

    index_size := u64(2 if ctx.index_format == .Uint16 else 4)
    byte_offset := ctx.index_offset + u64(first_index) * index_size
    byte_size := u64(index_count) * index_size
    if byte_offset > u64(buffer_impl.visible_size) ||
       byte_size > u64(buffer_impl.visible_size) - byte_offset {
        return false
    }
    shadow := d3d11_buffer_host_shadow_slice(ctx.device_impl, buffer_impl)
    use_shadow :=
        buffer_impl.host_shadow_valid &&
        shadow != nil &&
        byte_offset + byte_size <= u64(len(shadow))
    mapped_read := false
    data: []u8
    if use_shadow {
        data = shadow[int(byte_offset):int(byte_offset + byte_size)]
    } else {
        read_data, read_ok := d3d11_replay_buffer_map_read_locked(
            buffer_impl,
            byte_offset,
            byte_size,
            loc,
        )
        if !read_ok {
            return false
        }
        data = read_data
        mapped_read = true
    }
    defer if mapped_read {
        d3d11_replay_buffer_unmap_read_locked(buffer_impl, loc)
    }

    if cache.runs == nil {
        cache.runs = make([dynamic]D3D11_Index_Restart_Run, 0, 0, device_impl.allocator)
    }
    prev_allocator := context.allocator
    context.allocator = device_impl.allocator
    defer context.allocator = prev_allocator
    clear(&cache.runs)

    run_start := u32(0)
    run_len := u32(0)
    if ctx.index_format == .Uint16 {
        indices := cast([^]u16)raw_data(data)
        for i in 0 ..< index_count {
            if indices[i] == 0xffff {
                d3d11_replay_index_add_run(&cache.runs, first_index + run_start, run_len)
                run_len = 0
            } else {
                if run_len == 0 {
                    run_start = i
                }
                run_len += 1
            }
        }
    } else {
        indices := cast([^]u32)raw_data(data)
        for i in 0 ..< index_count {
            if indices[i] == 0xffff_ffff {
                d3d11_replay_index_add_run(&cache.runs, first_index + run_start, run_len)
                run_len = 0
            } else {
                if run_len == 0 {
                    run_start = i
                }
                run_len += 1
            }
        }
    }
    d3d11_replay_index_add_run(&cache.runs, first_index + run_start, run_len)

    cache.valid = true
    cache.has_last_updated = has_last_updated
    cache.revision = revision
    cache.storage_type = storage_type
    cache.index_offset = ctx.index_offset
    cache.first_index = first_index
    cache.index_count = index_count
    cache.format = ctx.index_format
    return true
}

/*
Executes an indexed draw, splitting strip restarts when needed.

Inputs:

- ``ctx`: Replay context.`
- ``index_count`/`instance_count`: Draw counts.`
- ``first_index`/`base_vertex`/`first_instance`: Draw offsets.`
- ``loc`: Caller location.`
*/
@(private = "file")
d3d11_replay_draw_indexed_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    // Draw indexed directly or split strip-restart runs.
    d3d_ctx := ctx.device_impl.d3d_context
    if !d3d11_replay_strip_restart_active(ctx) || index_count == 0 || instance_count == 0 {
        d3d_ctx->DrawIndexedInstanced(
            index_count,
            instance_count,
            first_index,
            base_vertex,
            first_instance,
        )
        return
    }
    if ctx.index_buffer == {} {
        return
    }
    buffer_impl := d3d11_buffer_get_impl(ctx.index_buffer, loc)
    if buffer_impl == nil || buffer_impl.destroyed {
        return
    }
    if !d3d11_replay_build_strip_restart_runs_locked(
        ctx,
        buffer_impl,
        index_count,
        first_index,
        loc,
    ) {
        return
    }
    for run in buffer_impl.index_restart_cache.runs {
        d3d_ctx->DrawIndexedInstanced(
            run.index_count,
            instance_count,
            run.first_index,
            base_vertex,
            first_instance,
        )
    }
}

/*
Executes a single indirect draw directly on the GPU.

Inputs:

- ``ctx`: Replay context.`
- ``buffer_impl`: Indirect-argument buffer.`
- ``offset`: Byte offset of arguments.`
- ``family`: Draw family.`
- ``loc`: Caller location.`

Returns:

- `true` when GPU indirect draw was issued; `false` when storage is unavailable.

Note:

- Copies builtin first-vertex/first-instance values from the argument buffer first.
*/
@(private = "file")
d3d11_replay_draw_indirect_gpu_single_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    buffer_impl: ^D3D11_Buffer_Impl,
    offset: u64,
    family: Draw_Command_Family,
    loc := #caller_location,
) -> bool {
    // Copy builtin arguments and issue a GPU indirect draw.
    storage := d3d11_buffer_get_gpu_storage_locked(buffer_impl, false, loc)
    if storage == nil || storage.d3d_buffer == nil {
        return false
    }
    d3d11_replay_copy_builtin_immediates_locked(
        ctx,
        storage.d3d_buffer,
        offset + (family == .Draw_Indexed ? 12 : 8),
        D3D11_IMMEDIATE_FIRST_VERTEX_OFFSET,
        8,
        loc,
    )
    if family == .Draw_Indexed {
        ctx.device_impl.d3d_context->DrawIndexedInstancedIndirect(storage.d3d_buffer, u32(offset))
    } else {
        ctx.device_impl.d3d_context->DrawInstancedIndirect(storage.d3d_buffer, u32(offset))
    }
    return true
}

/*
Reads a texture directly into a CPU-mapped buffer through subresource reads.

Inputs:

- ``ctx`: Replay context.`
- ``src`: Source texture.`
- ``mip`: Source mip level.`
- ``origin`/`size`: Source copy region.`
- ``dst`: Destination buffer.`
- ``dst_offset`: Destination byte offset.`
- ``bytes_per_row_in`/`rows_per_image_in`: Destination layout.`
- ``loc`: Caller location.`

Returns:

- `true` when the CPU read succeeded.

Note:

- Requires a CPU-mappable texture and D3D11.3 read/write-subresource support.
*/
@(private = "file")
d3d11_replay_read_texture_to_buffer_cpu_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    src: ^D3D11_Texture_Impl,
    mip: u32,
    origin: Origin_3D,
    size: Extent_3D,
    dst: ^D3D11_Buffer_Impl,
    dst_offset: u64,
    bytes_per_row_in: u32,
    rows_per_image_in: u32,
    loc := #caller_location,
) -> bool {
    // Read texture subresources through the CPU-mappable path.
    impl := ctx.device_impl
    if !src.cpu_mappable || !impl.paths.use_rw_subresource || impl.d3d_device3 == nil {
        return false
    }
    d3d11_texture_ensure_zero_initialized_locked(src, loc)
    d3d11_buffer_ensure_zero_initialized_locked(dst, loc)

    block_w, block_h := texture_format_block_dimensions(src.desc.format)
    block_bytes := d3d11_format_texel_byte_size(src.desc.format)
    row_bytes := ((size.width + block_w - 1) / block_w) * block_bytes
    blocks_y := (size.height + block_h - 1) / block_h
    pitch := bytes_per_row_in
    if pitch == 0 || pitch == COPY_STRIDE_UNDEFINED {
        pitch = row_bytes
    }
    layer_pitch := u64(rows_per_image_in) * u64(pitch)
    if rows_per_image_in == 0 || rows_per_image_in == COPY_STRIDE_UNDEFINED {
        layer_pitch = u64(pitch) * u64(blocks_y)
    }
    if layer_pitch > u64(max(u32)) {
        return false
    }

    dst_ptr, ok := d3d11_replay_buffer_write_begin_locked(dst, loc)
    if !ok {
        return false
    }
    defer d3d11_replay_buffer_write_end_locked(dst, loc)

    if src.desc.dimension == .D3 {
        box := d3d11.BOX {
            left   = origin.x,
            top    = origin.y,
            front  = origin.z,
            right  = origin.x + size.width,
            bottom = origin.y + size.height,
            back   = origin.z + size.depth_or_array_layers,
        }
        dst_data := rawptr(uintptr(dst_ptr) + uintptr(dst_offset))
        return d3d11_texture_read_subresource_locked(
            impl,
            src,
            mip,
            dst_data,
            pitch,
            u32(layer_pitch),
            &box,
            loc,
        )
    }

    for slice_index in 0 ..< size.depth_or_array_layers {
        layer := origin.z + slice_index
        subresource := d3d11_subresource_index(mip, layer, src.desc.mip_level_count)
        box := d3d11.BOX {
            left   = origin.x,
            top    = origin.y,
            front  = 0,
            right  = origin.x + size.width,
            bottom = origin.y + size.height,
            back   = 1,
        }
        dst_data := rawptr(uintptr(dst_ptr) + uintptr(dst_offset + u64(slice_index) * layer_pitch))
        if !d3d11_texture_read_subresource_locked(
            impl,
            src,
            subresource,
            dst_data,
            pitch,
            u32(layer_pitch),
            &box,
            loc,
        ) {
            return false
        }
    }
    return true
}

/*
Reads a texture into a buffer through a reusable staging texture.

Inputs:

- ``ctx`: Replay context.`
- ``src`: Source texture.`
- ``mip`: Source mip level.`
- ``origin`/`size`: Source copy region.`
- ``dst`: Destination buffer.`
- ``dst_offset`: Destination byte offset.`
- ``bytes_per_row_in`/`rows_per_image_in`: Destination layout.`
- ``loc`: Caller location.`

Returns:

- `true` when the staging readback copied all slices.
*/
@(private = "file")
d3d11_replay_read_texture_to_buffer_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    src: ^D3D11_Texture_Impl,
    mip: u32,
    origin: Origin_3D,
    size: Extent_3D,
    dst: ^D3D11_Buffer_Impl,
    dst_offset: u64,
    bytes_per_row_in: u32,
    rows_per_image_in: u32,
    loc := #caller_location,
) -> bool {
    // Read texture slices through the reusable staging texture.
    impl := ctx.device_impl
    d3d_ctx := impl.d3d_context
    d3d11_texture_ensure_zero_initialized_locked(src, loc)
    d3d11_buffer_ensure_zero_initialized_locked(dst, loc)

    block_w, block_h := texture_format_block_dimensions(src.desc.format)
    block_bytes := d3d11_format_texel_byte_size(src.desc.format)
    row_bytes := ((size.width + block_w - 1) / block_w) * block_bytes
    blocks_y := (size.height + block_h - 1) / block_h
    pitch := bytes_per_row_in
    if pitch == 0 || pitch == COPY_STRIDE_UNDEFINED {
        pitch = row_bytes
    }
    layer_pitch := u64(rows_per_image_in) * u64(pitch)
    if rows_per_image_in == 0 || rows_per_image_in == COPY_STRIDE_UNDEFINED {
        layer_pitch = u64(pitch) * u64(blocks_y)
    }
    slices := src.desc.dimension == .D3 ? size.depth_or_array_layers : size.depth_or_array_layers

    dst_ptr, ok := d3d11_replay_buffer_write_begin_locked(dst, loc)
    if !ok {
        return false
    }
    defer d3d11_replay_buffer_write_end_locked(dst, loc)

    staging_format := d3d11_conv_to_dxgi_format(src.desc.format, loc)
    staging_tex: ^d3d11.ITexture2D
    if impl.readback_texture != nil &&
       impl.readback_texture_format == staging_format &&
       impl.readback_texture_width >= size.width &&
       impl.readback_texture_height >= size.height {
        staging_tex = impl.readback_texture
    } else {
        if impl.readback_texture != nil {
            d3d11_defer_com_release(Device(impl), cast(rawptr)impl.readback_texture, loc)
            impl.readback_texture = nil
        }
        staging_desc := d3d11.TEXTURE2D_DESC {
            Width = size.width,
            Height = size.height,
            MipLevels = 1,
            ArraySize = 1,
            Format = staging_format,
            SampleDesc = {Count = 1, Quality = 0},
            Usage = .STAGING,
            BindFlags = {},
            CPUAccessFlags = {.READ},
            MiscFlags = {},
        }
        if impl.d3d_device->CreateTexture2D(&staging_desc, nil, &staging_tex) != win32.S_OK {
            return false
        }
        impl.readback_texture = staging_tex
        impl.readback_texture_format = staging_format
        impl.readback_texture_width = size.width
        impl.readback_texture_height = size.height
    }

    for slice_index in 0 ..< slices {
        src_subresource: u32
        box: d3d11.BOX
        if src.desc.dimension == .D3 {
            src_subresource = mip
            box = d3d11.BOX {
                left   = origin.x,
                top    = origin.y,
                front  = origin.z + slice_index,
                right  = origin.x + size.width,
                bottom = origin.y + size.height,
                back   = origin.z + slice_index + 1,
            }
        } else {
            layer := origin.z + slice_index
            src_subresource = d3d11_subresource_index(mip, layer, src.desc.mip_level_count)
            box = d3d11.BOX {
                left   = origin.x,
                top    = origin.y,
                front  = 0,
                right  = origin.x + size.width,
                bottom = origin.y + size.height,
                back   = 1,
            }
        }
        d3d_ctx->CopySubresourceRegion(
            cast(^d3d11.IResource)staging_tex,
            0,
            0,
            0,
            0,
            src.d3d_resource,
            src_subresource,
            &box,
        )
        mapped: d3d11.MAPPED_SUBRESOURCE
        if d3d_ctx->Map(cast(^d3d11.IResource)staging_tex, 0, .READ, {}, &mapped) != win32.S_OK {
            return false
        }
        base_offset := dst_offset + u64(slice_index) * layer_pitch
        for row in 0 ..< blocks_y {
            dst_row := cast([^]u8)(cast(uintptr)dst_ptr +
                uintptr(base_offset + u64(row) * u64(pitch)))
            src_row := cast([^]u8)(cast(uintptr)mapped.pData + uintptr(row * mapped.RowPitch))
            copy(dst_row[:row_bytes], src_row[:row_bytes])
        }
        d3d_ctx->Unmap(cast(^d3d11.IResource)staging_tex, 0)
    }
    return true
}

/*
Replays a buffer-to-texture copy.

Inputs:

- ``ctx`: Replay context.`
- ``command`: Recorded copy command.`
- ``loc`: Caller location.`

Note:

- Prefers the compute blit path, then a CPU write path, then UpdateSubresource writes.
*/
@(private = "file")
d3d11_replay_copy_buffer_to_texture_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Copy_Buffer_To_Texture_Cmd,
    loc := #caller_location,
) {
    impl := ctx.device_impl
    src_impl, ok := d3d11_lookup_buffer(Device(impl), command.src.buffer, loc)
    if !ok {
        return
    }
    dst_impl, tex_ok := d3d11_lookup_texture(Device(impl), command.dst.texture, loc)
    if !tex_ok {
        return
    }
    use_cpu_write :=
        dst_impl.cpu_mappable &&
        ctx.device_impl.paths.use_rw_subresource &&
        ctx.device_impl.d3d_device3 != nil
    if !use_cpu_write && d3d11_replay_blit_buffer_to_texture_locked(ctx, command, loc) {
        return
    }
    d3d11_texture_ensure_zero_initialized_locked(dst_impl, loc)

    block_w, block_h := texture_format_block_dimensions(dst_impl.desc.format)
    block_bytes := d3d11_format_texel_byte_size(dst_impl.desc.format)
    row_bytes := ((command.size.width + block_w - 1) / block_w) * block_bytes
    pitch := command.src.layout.bytes_per_row
    if pitch == 0 || pitch == COPY_STRIDE_UNDEFINED {
        pitch = row_bytes
    }
    rows_per_image := command.src.layout.rows_per_image
    if rows_per_image == 0 || rows_per_image == COPY_STRIDE_UNDEFINED {
        rows_per_image = max(u32(1), (command.size.height + block_h - 1) / block_h)
    }
    layer_pitch := u32(rows_per_image) * pitch

    data_ptr, read_ok := d3d11_replay_buffer_read_begin_locked(src_impl, loc)
    if !read_ok {
        return
    }
    defer d3d11_replay_buffer_read_end_locked(src_impl, loc)

    origin := command.dst.origin
    copy_size := command.size
    desc := dst_impl.desc
    slices := copy_size.depth_or_array_layers
    mip_w, mip_h, mip_d := d3d11_texture_mip_size(desc, command.dst.mip_level)
    full_depth_stencil := texture_format_is_depth_stencil_format(desc.format)
    for slice_index in 0 ..< slices {
        // Buffer layout starts at the copy rectangle; origin only maps the
        // destination texture box.
        byte_offset := command.src.layout.offset + u64(slice_index) * u64(layer_pitch)
        src_slice := cast([^]u8)(uintptr(data_ptr) + uintptr(byte_offset))
        if desc.dimension == .D3 {
            box := d3d11.BOX {
                left   = origin.x,
                top    = origin.y,
                front  = origin.z,
                right  = origin.x + copy_size.width,
                bottom = origin.y + copy_size.height,
                back   = origin.z + copy_size.depth_or_array_layers,
            }
            full :=
                !full_depth_stencil &&
                origin.x == 0 &&
                origin.y == 0 &&
                origin.z == 0 &&
                copy_size.width == mip_w &&
                copy_size.height == mip_h &&
                copy_size.depth_or_array_layers == mip_d
            d3d11_texture_write_subresource_locked(
                impl,
                dst_impl,
                command.dst.mip_level,
                &box,
                src_slice,
                pitch,
                layer_pitch,
                full,
                loc,
            )
            break
        }
        layer := origin.z + slice_index
        subresource := d3d11_subresource_index(command.dst.mip_level, layer, desc.mip_level_count)
        box := d3d11.BOX {
            left   = origin.x,
            top    = origin.y,
            front  = 0,
            right  = origin.x + copy_size.width,
            bottom = origin.y + copy_size.height,
            back   = 1,
        }
        full :=
            !full_depth_stencil &&
            origin.x == 0 &&
            origin.y == 0 &&
            copy_size.width == mip_w &&
            copy_size.height == mip_h
        d3d11_texture_write_subresource_locked(
            impl,
            dst_impl,
            subresource,
            &box,
            src_slice,
            pitch,
            layer_pitch,
            full,
            loc,
        )
    }
}

/*
Replays a texture-to-texture copy.

Inputs:

- ``ctx`: Replay context.`
- ``command`: Recorded copy command.`
- ``loc`: Caller location.`
*/
@(private = "file")
d3d11_replay_copy_texture_to_texture_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Copy_Texture_To_Texture_Cmd,
    loc := #caller_location,
) {
    // Replay texture-to-texture copies by subresource.
    impl := ctx.device_impl
    d3d_ctx := impl.d3d_context
    src_impl, src_ok := d3d11_lookup_texture(Device(impl), command.src.texture, loc)
    if !src_ok {
        return
    }
    dst_impl, dst_ok := d3d11_lookup_texture(Device(impl), command.dst.texture, loc)
    if !dst_ok {
        return
    }
    d3d11_texture_ensure_zero_initialized_locked(src_impl, loc)
    d3d11_texture_ensure_zero_initialized_locked(dst_impl, loc)

    origin := command.src.origin
    dst_origin := command.dst.origin
    size := command.size
    src_desc := src_impl.desc
    dst_desc := dst_impl.desc
    // D3D11 requires depth-stencil and multisampled copies to cover the whole
    // subresource with a NULL source box and zero destination offsets.
    whole_subresource :=
        texture_format_is_depth_stencil_format(src_desc.format) ||
        src_desc.sample_count > 1 ||
        dst_desc.sample_count > 1
    if src_desc.dimension == .D3 {
        box := d3d11.BOX {
            left   = origin.x,
            top    = origin.y,
            front  = origin.z,
            right  = origin.x + size.width,
            bottom = origin.y + size.height,
            back   = origin.z + size.depth_or_array_layers,
        }
        d3d_ctx->CopySubresourceRegion(
            dst_impl.d3d_resource,
            command.dst.mip_level,
            dst_origin.x,
            dst_origin.y,
            dst_origin.z,
            src_impl.d3d_resource,
            command.src.mip_level,
            &box,
        )
        return
    }
    for slice_index in 0 ..< size.depth_or_array_layers {
        src_layer := origin.z + slice_index
        dst_layer := dst_origin.z + slice_index
        src_sub := d3d11_subresource_index(
            command.src.mip_level,
            src_layer,
            src_desc.mip_level_count,
        )
        dst_sub := d3d11_subresource_index(
            command.dst.mip_level,
            dst_layer,
            dst_desc.mip_level_count,
        )
        if whole_subresource {
            d3d_ctx->CopySubresourceRegion(
                dst_impl.d3d_resource,
                dst_sub,
                0,
                0,
                0,
                src_impl.d3d_resource,
                src_sub,
                nil,
            )
            continue
        }
        box := d3d11.BOX {
            left   = origin.x,
            top    = origin.y,
            front  = 0,
            right  = origin.x + size.width,
            bottom = origin.y + size.height,
            back   = 1,
        }
        d3d_ctx->CopySubresourceRegion(
            dst_impl.d3d_resource,
            dst_sub,
            dst_origin.x,
            dst_origin.y,
            0,
            src_impl.d3d_resource,
            src_sub,
            &box,
        )
    }
}

/*
Compares two u32 slices element-wise.

Inputs:

- ``a`, `b`: Slices to compare.`

Returns:

- `true` when lengths and elements are equal.
*/
@(private = "file")
d3d11_replay_u32_slices_equal :: proc(a, b: []u32) -> bool {
    // Compare two dynamic-offset slices.
    if len(a) != len(b) {
        return false
    }
    for i in 0 ..< len(a) {
        if a[i] != b[i] {
            return false
        }
    }
    return true
}

/*
Applies a recorded bind-group command and marks affected stages dirty.

Inputs:

- ``ctx`: Replay context.`
- ``command`: Bind-group command.`
- ``loc`: Caller location.`

Note:

- Skips redundant binds with identical group and dynamic offsets.
*/
@(private = "file")
d3d11_replay_bind_group_command_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Set_Bind_Group_Cmd,
    loc := #caller_location,
) {
    if command.index >= MAX_BIND_GROUPS {
        return
    }
    if ctx.bound_group_handles[command.index] == command.bind_group &&
       d3d11_replay_u32_slices_equal(ctx.group_offsets[command.index], command.dynamic_offsets) {
        return
    }
    ctx.bound_group_handles[command.index] = command.bind_group
    // Only invalidate the stages of the currently selected pipeline(s) that
    // actually consume this bind group. Pipeline changes mark all stages dirty.
    have_pipeline := false
    if ctx.render_pipeline != nil {
        have_pipeline = true
        mask := ctx.render_pipeline.group_stage_mask[command.index]
        if mask & 1 != 0 {
            ctx.bindings_dirty[0] = true
        }
        if mask & 2 != 0 {
            ctx.bindings_dirty[1] = true
        }
        if ctx.render_pipeline.fragment_uav_groups & (1 << command.index) != 0 {
            ctx.render_targets_dirty = true
        }
    }
    if ctx.compute_pipeline != nil {
        have_pipeline = true
        if ctx.compute_pipeline.group_stage_mask[command.index] & 4 != 0 {
            ctx.bindings_dirty[2] = true
        }
    }
    if !have_pipeline {
        ctx.bindings_dirty = {true, true, true}
        ctx.render_targets_dirty = true
    }
    if command.bind_group == {} {
        ctx.bind_groups[command.index] = nil
        ctx.group_offsets[command.index] = nil
        return
    }
    ctx.bind_groups[command.index] = d3d11_bind_group_get_impl(command.bind_group, loc)
    ctx.group_offsets[command.index] = command.dynamic_offsets
}

/*
Applies a recorded render pipeline and marks dependent state dirty.

Inputs:

- ``ctx`: Replay context.`
- ``command`: Render-pipeline command.`
- ``loc`: Caller location.`
*/
@(private = "file")
d3d11_replay_set_pipeline_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Set_Render_Pipeline_Cmd,
    loc := #caller_location,
) {
    // Bind native render shader/input/topology/rasterizer state.
    pipeline := d3d11_render_pipeline_get_impl(command.pipeline, loc)
    ctx.render_pipeline = pipeline
    ctx.bindings_dirty[0] = true
    ctx.bindings_dirty[1] = true
    ctx.render_targets_dirty = true
    ctx.render_blend_dirty = true
    ctx.render_depth_dirty = true
    ctx.vertex_buffers_dirty = true
    d3d_ctx := ctx.device_impl.d3d_context
    d3d_ctx->VSSetShader(pipeline.vertex_shader, nil, 0)
    d3d_ctx->PSSetShader(pipeline.pixel_shader, nil, 0)
    d3d_ctx->IASetInputLayout(pipeline.input_layout)
    d3d_ctx->IASetPrimitiveTopology(pipeline.d3d_topology)
    d3d_ctx->RSSetState(pipeline.rasterizer_state)
}

/*
Applies a recorded compute pipeline.

Inputs:

- ``ctx`: Replay context.`
- ``command`: Compute-pipeline command.`
- ``loc`: Caller location.`
*/
@(private = "file")
d3d11_replay_set_compute_pipeline_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Set_Compute_Pipeline_Cmd,
    loc := #caller_location,
) {
    // Bind the compute shader and mark bindings dirty.
    pipeline := d3d11_compute_pipeline_get_impl(command.pipeline, loc)
    ctx.compute_pipeline = pipeline
    ctx.bindings_dirty[2] = true
    ctx.device_impl.d3d_context->CSSetShader(pipeline.compute_shader, nil, 0)
    ctx.compute_shader_dirty = false
}

/*
Replays a query-set resolve command.

Inputs:

- ``ctx`: Replay context collecting pending query resolves.`
- ``command`: Resolve command.`
- ``loc`: Caller location.`

Note:

- Occlusion resolves use GPU predication; timestamp/pipeline-statistics resolves
  are deferred until submission completion.
*/
@(private = "file")
d3d11_replay_resolve_query_set_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Resolve_Query_Set_Cmd,
    loc := #caller_location,
) {
    impl := ctx.device_impl
    d3d_ctx := impl.d3d_context
    set_impl := d3d11_query_set_get_impl(command.query_set, loc)
    dst_impl, ok := d3d11_lookup_buffer(Device(impl), command.destination, loc)
    if !ok {
        return
    }
    if set_impl.type == .Occlusion {
        // Resolve on the GPU: clear the result range, then use the finished
        // occlusion predicates to conditionally write 1. Nothing here may
        // block the CPU waiting for the GPU.
        d3d11_buffer_ensure_zero_initialized_locked(dst_impl, loc)
        storage := d3d11_buffer_get_gpu_storage_locked(dst_impl, true, loc)
        if storage == nil || storage.d3d_buffer == nil {
            return
        }
        d3d_ctx1 := impl.d3d_context1
        if d3d_ctx1 == nil {
            return
        }
        start := command.destination_offset
        end := start + u64(command.query_count) * 8
        d3d11_buffer_clear_storage_range_locked(dst_impl, storage, start, end, loc)
        one: u64 = 1
        for i in 0 ..< command.query_count {
            index := command.start_query + i
            query := d3d11_query_set_get_or_create_query(set_impl, index, impl, loc)
            if query == nil {
                continue
            }
            offset := start + u64(i) * 8
            box := d3d11.BOX {
                left   = u32(offset),
                top    = 0,
                front  = 0,
                right  = u32(offset + 8),
                bottom = 1,
                back   = 1,
            }
            d3d_ctx->SetPredication(cast(^d3d11.IPredicate)query, false)
            d3d_ctx1->UpdateSubresource1(
                cast(^d3d11.IResource)storage.d3d_buffer,
                0,
                &box,
                &one,
                0,
                0,
                0,
            )
            d3d_ctx->SetPredication(nil, false)
        }
        d3d11_buffer_mark_updated(dst_impl, .GPU_Writable_Non_Constant_Buffer)
        d3d11_buffer_invalidate_host_shadow(dst_impl)
        return
    }

    // Timestamp and pipeline-statistics queries have no GPU copy path in
    // D3D11. Resolve them once the submission's event query completes instead
    // of blocking replay.
    if set_impl.type == .Timestamp || set_impl.type == .Pipeline_Statistics {
        if ctx.query_resolves != nil {
            queries := make([]^d3d11.IQuery, command.query_count, impl.allocator)
            for i in 0 ..< command.query_count {
                index := command.start_query + i
                query := d3d11_query_set_get_or_create_query(set_impl, index, impl, loc)
                if query != nil {
                    query->AddRef()
                }
                queries[i] = query
            }
            statistics_types: []Pipeline_Statistics_Types
            if set_impl.type == .Pipeline_Statistics && len(set_impl.statistics_types) > 0 {
                statistics_types = make(
                    []Pipeline_Statistics_Types,
                    len(set_impl.statistics_types),
                    impl.allocator,
                )
                copy(statistics_types, set_impl.statistics_types)
            }
            d3d11_buffer_add_ref(command.destination, loc)
            append(ctx.query_resolves, D3D11_Pending_Query_Resolve {
                kind               = set_impl.type,
                destination        = command.destination,
                destination_offset = command.destination_offset,
                queries            = queries,
                statistics_types   = statistics_types,
            })
        }
    }
}

/*
Records a timestamp query write.

Inputs:

- ``ctx`: Replay context.`
- ``command`: Timestamp write command.`
- ``loc`: Caller location.`
*/
@(private = "file")
d3d11_replay_write_timestamp_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Write_Timestamp_Cmd,
    loc := #caller_location,
) {
    // Resolve the timestamp query object and end it.
    set_impl := d3d11_query_set_get_impl(command.query_set, loc)
    query := d3d11_query_set_get_or_create_query(
        set_impl,
        command.query_index,
        ctx.device_impl,
        loc,
    )
    if query != nil {
        ctx.device_impl.d3d_context->End(query)
    }
}

/*
Begins replay of a render pass and binds/clears attachments.

Inputs:

- ``ctx`: Replay context.`
- ``command`: Begin-render-pass command.`
- ``loc`: Caller location.`

Returns:

- The replay pass bookkeeping structure.

Note:

- Creates RTVs/DSVs, records clears/resolves/discards and initializes pass viewport/scissor.
*/
@(private = "file")
d3d11_replay_begin_render_pass_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Begin_Render_Pass_Cmd,
    loc := #caller_location,
) -> ^D3D11_Replay_Pass {
    impl := ctx.device_impl
    ctx.bindings_dirty = {true, true, true}
    ctx.render_targets_dirty = true
    ctx.render_blend_dirty = true
    ctx.render_depth_dirty = true
    ctx.internal_cbv_bound = {false, false, false}
    pass := &ctx.pass_storage
    pass^ = {}
    pass.width = command.width
    pass.height = command.height
    pass.occlusion_query_set = command.occlusion_query_set
    ctx.pass = pass
    ctx.rtv_count = 0
    ctx.depth_stencil = nil

    for color in command.color_attachments {
        if color.view == {} {
            continue
        }
        view_impl := d3d11_texture_view_get_impl(color.view, loc)
        tex_impl := d3d11_texture_get_impl(view_impl.texture, loc)
        depth_slice := color.depth_slice == DEPTH_SLICE_UNDEFINED ? 0 : color.depth_slice
        rtv := d3d11_texture_view_get_or_create_rtv_locked(view_impl, depth_slice, loc)
        if rtv == nil {
            continue
        }
        if color.ops.load == .Clear {
            clear := color.ops.clear_value
            used_draw := d3d11_clear_color_value_locked(
                impl,
                rtv,
                view_impl.format,
                clear,
                command.width,
                command.height,
                tex_impl.desc.dimension == .D3,
                loc,
            )
            if used_draw {
                // The big-integer clear fallback draws with the shared clear
                // pipeline and leaves state bound; track it for pass-end unbind.
                // It also replaces b13 (first_vertex etc.) with the zeroed
                // internal buffer, so replay must re-bind the pipeline's
                // immediate buffer on the next draw.
                ctx.om_bound = true
                ctx.internal_cbv_bound = {false, false, false}
                if ctx.bound_cbv_high[1] < 1 {
                    ctx.bound_cbv_high[1] = 1
                }
            }
            d3d11_texture_mark_initialized_locked(tex_impl, loc)
        } else if color.ops.load == .Load {
            d3d11_texture_ensure_zero_initialized_locked(tex_impl, loc)
        }
        if ctx.rtv_count < MAX_COLOR_ATTACHMENTS {
            ctx.render_targets[ctx.rtv_count] = rtv
            ctx.rtv_count += 1
        }
        if color.ops.store == .Discard && pass.discard_rtv_count < MAX_COLOR_ATTACHMENTS {
            pass.discard_rtvs[pass.discard_rtv_count] = rtv
            pass.discard_rtv_count += 1
        }
        if color.resolve_target != {} && pass.resolve_count < MAX_COLOR_ATTACHMENTS {
            resolve_impl := d3d11_texture_view_get_impl(color.resolve_target, loc)
            pass.resolves[pass.resolve_count] = D3D11_Replay_Resolve {
                src       = view_impl.texture,
                src_mip   = view_impl.selector.mip_start,
                src_layer = view_impl.selector.layer_start,
                src_mips  = tex_impl.desc.mip_level_count,
                dst       = resolve_impl.texture,
                dst_mip   = resolve_impl.selector.mip_start,
                dst_layer = resolve_impl.selector.layer_start,
                dst_mips  = d3d11_texture_get_impl(resolve_impl.texture, loc).desc.mip_level_count,
                format    = view_impl.format,
            }
            pass.resolve_count += 1
        }
    }

    if ds, has_ds := command.depth_stencil_attachment.?; has_ds {
        pass.has_ds = true
        view_impl := d3d11_texture_view_get_impl(ds.view, loc)
        tex_impl := d3d11_texture_get_impl(view_impl.texture, loc)
        dsv := d3d11_texture_view_get_or_create_dsv_locked(
            view_impl,
            ds.depth_read_only,
            ds.stencil_read_only,
            loc,
        )
        if dsv != nil {
            flags: d3d11.CLEAR_FLAGS
            depth_clear := false
            stencil_clear := false
            aspects := texture_format_aspects_from(view_impl.format)
            if .Depth in aspects && !ds.depth_read_only {
                if ds.depth_ops.load == .Clear {
                    flags |= {.DEPTH}
                    depth_clear = true
                }
            }
            if .Stencil in aspects && !ds.stencil_read_only {
                if ds.stencil_ops.load == .Clear {
                    flags |= {.STENCIL}
                    stencil_clear = true
                }
            }
            if depth_clear || stencil_clear {
                depth_value := depth_clear ? f32(ds.depth_ops.clear_value) : f32(0)
                stencil_value := stencil_clear ? u8(ds.stencil_ops.clear_value & 0xff) : u8(0)
                d3d11_clear_depth_view_locked(
                    impl,
                    dsv,
                    view_impl.format,
                    flags,
                    depth_value,
                    stencil_value,
                    loc,
                )
                d3d11_texture_mark_initialized_locked(tex_impl, loc)
            } else if ds.depth_ops.load == .Load || ds.stencil_ops.load == .Load {
                d3d11_texture_ensure_zero_initialized_locked(tex_impl, loc)
            }
            // DiscardView discards the whole view, so it is only safe when every
            // writable aspect stored by this attachment is discarded. Read-only
            // aspects never participate in the store and must be preserved.
            discard_depth :=
                .Depth not_in aspects || (!ds.depth_read_only && ds.depth_ops.store == .Discard)
            discard_stencil :=
                .Stencil not_in aspects ||
                (!ds.stencil_read_only && ds.stencil_ops.store == .Discard)
            if discard_depth && discard_stencil {
                pass.discard_dsv = dsv
            }
            ctx.depth_stencil = dsv
        }
    }

    ctx.viewport = d3d11.VIEWPORT {
        TopLeftX = 0,
        TopLeftY = 0,
        Width    = f32(command.width),
        Height   = f32(command.height),
        MinDepth = 0,
        MaxDepth = 1,
    }
    ctx.scissor = win32.RECT {
        left   = 0,
        top    = 0,
        right  = i32(command.width),
        bottom = i32(command.height),
    }
    ctx.viewport_dirty = true
    ctx.scissor_dirty = true
    ctx.pass = pass
    return pass
}

/*
Unbinds tracked shader/render state slots after a pass.

Inputs:

- ``ctx`: Replay context.`
- ``loc`: Caller location.`
*/
@(private = "file")
d3d11_replay_unbind_state_locked :: proc(ctx: ^D3D11_Replay_Context, loc := #caller_location) {
    // Unbind tracked shader/render slots and mark state dirty.
    impl := ctx.device_impl
    d3d_ctx := impl.d3d_context

    null_cbvs: [D3D11_MAX_CBV_SLOTS]^d3d11.IBuffer
    null_srvs: [D3D11_MAX_SRV_SLOTS]^d3d11.IShaderResourceView
    null_samplers: [D3D11_MAX_SAMPLER_SLOTS]^d3d11.ISamplerState
    null_uavs: [D3D11_MAX_UAV_SLOTS]^d3d11.IUnorderedAccessView

    for stage in 0 ..< 3 {
        cbv_high := ctx.bound_cbv_high[stage]
        if cbv_high > 0 {
            switch stage {
            case 0:
                d3d_ctx->VSSetConstantBuffers(0, cbv_high, &null_cbvs[0])
            case 1:
                d3d_ctx->PSSetConstantBuffers(0, cbv_high, &null_cbvs[0])
            case 2:
                d3d_ctx->CSSetConstantBuffers(0, cbv_high, &null_cbvs[0])
            }
            ctx.bound_cbv_high[stage] = 0
        }
        srv_high := ctx.bound_srv_high[stage]
        if srv_high > 0 {
            switch stage {
            case 0:
                d3d_ctx->VSSetShaderResources(0, srv_high, &null_srvs[0])
            case 1:
                d3d_ctx->PSSetShaderResources(0, srv_high, &null_srvs[0])
            case 2:
                d3d_ctx->CSSetShaderResources(0, srv_high, &null_srvs[0])
            }
            ctx.bound_srv_high[stage] = 0
        }
        sampler_high := ctx.bound_sampler_high[stage]
        if sampler_high > 0 {
            switch stage {
            case 0:
                d3d_ctx->VSSetSamplers(0, sampler_high, &null_samplers[0])
            case 1:
                d3d_ctx->PSSetSamplers(0, sampler_high, &null_samplers[0])
            case 2:
                d3d_ctx->CSSetSamplers(0, sampler_high, &null_samplers[0])
            }
            ctx.bound_sampler_high[stage] = 0
        }
    }
    if ctx.bound_cs_uav_high > 0 {
        d3d_ctx->CSSetUnorderedAccessViews(0, ctx.bound_cs_uav_high, &null_uavs[0], nil)
        ctx.bound_cs_uav_high = 0
    }
    if ctx.om_bound || ctx.om_uav_high > 0 {
        if ctx.om_uav_high > 0 {
            d3d_ctx->OMSetRenderTargetsAndUnorderedAccessViews(
                0,
                nil,
                nil,
                0,
                ctx.om_uav_high,
                &null_uavs[0],
                nil,
            )
        } else {
            d3d_ctx->OMSetRenderTargets(0, nil, nil)
        }
        ctx.om_bound = false
        ctx.om_uav_high = 0
    }
    ctx.rtv_count = 0
    ctx.depth_stencil = nil
    ctx.bindings_dirty = {true, true, true}
    ctx.render_targets_dirty = true
    ctx.render_blend_dirty = true
    ctx.render_depth_dirty = true
    ctx.internal_cbv_bound = {false, false, false}
    _ = loc
}

/*
Ends replay of a render pass, resolves and discards attachments.

Inputs:

- ``ctx`: Replay context.`
- ``loc`: Caller location.`
*/
@(private = "file")
d3d11_replay_end_render_pass_locked :: proc(ctx: ^D3D11_Replay_Context, loc := #caller_location) {
    pass := ctx.pass
    if pass != nil {
        for i in 0 ..< pass.resolve_count {
            resolve := pass.resolves[i]
            src_impl := d3d11_texture_get_impl(resolve.src, loc)
            dst_impl := d3d11_texture_get_impl(resolve.dst, loc)
            // Keep the lazy zero-init tracker consistent: the resolve target is
            // overwritten on the GPU without going through Clear/copy paths.
            d3d11_texture_ensure_zero_initialized_locked(dst_impl, loc)
            src_sub := d3d11_subresource_index(
                resolve.src_mip,
                resolve.src_layer,
                resolve.src_mips,
            )
            dst_sub := d3d11_subresource_index(
                resolve.dst_mip,
                resolve.dst_layer,
                resolve.dst_mips,
            )
            fmt := d3d11_conv_to_dxgi_format(resolve.format, loc)
            ctx.device_impl.d3d_context->ResolveSubresource(
                dst_impl.d3d_resource,
                dst_sub,
                src_impl.d3d_resource,
                src_sub,
                fmt,
            )
        }
        // Discard after resolves and before unbinding. DiscardView is only
        // effective while the view is still bound to the pipeline.
        if ctx.device_impl.paths.use_discard_view && ctx.device_impl.d3d_context1 != nil {
            for i in 0 ..< pass.discard_rtv_count {
                rtv := pass.discard_rtvs[i]
                if rtv != nil {
                    ctx.device_impl.d3d_context1->DiscardView(cast(^d3d11.IView)rtv)
                    ctx.device_impl.discard_view_calls += 1
                }
            }
            if pass.discard_dsv != nil {
                ctx.device_impl.d3d_context1->DiscardView(cast(^d3d11.IView)pass.discard_dsv)
                ctx.device_impl.discard_view_calls += 1
            }
        }
    }
    d3d11_replay_unbind_state_locked(ctx, loc)
    ctx.pass = nil
}

/*
Replays all recorded commands in an allocator.

Inputs:

- ``ctx`: Replay context.`
- ``commands`: Command allocator containing recorded commands.`
- ``loc`: Caller location.`
*/
d3d11_replay_command_list_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    commands: ^Command_Allocator,
    loc := #caller_location,
) {
    impl := ctx.device_impl
    d3d_ctx := impl.d3d_context
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        switch c in raw_cmd^ {
        case Begin_Render_Pass_Cmd:
            _ = d3d11_replay_begin_render_pass_locked(ctx, c, loc)
        case Render_Pass_End_Cmd:
            d3d11_replay_end_render_pass_locked(ctx, loc)
        case Begin_Compute_Pass_Cmd:
            ctx.rtv_count = 0
            ctx.depth_stencil = nil
            d3d_ctx->OMSetRenderTargets(0, nil, nil)
            ctx.bindings_dirty = {true, true, true}
            ctx.render_targets_dirty = true
            ctx.render_blend_dirty = true
            ctx.render_depth_dirty = true
            ctx.internal_cbv_bound = {false, false, false}
        case End_Compute_Pass_Cmd:
            d3d11_replay_unbind_state_locked(ctx, loc)
        case Set_Render_Pipeline_Cmd:
            d3d11_replay_set_pipeline_locked(ctx, c, loc)
        case Set_Compute_Pipeline_Cmd:
            d3d11_replay_set_compute_pipeline_locked(ctx, c, loc)
        case Set_Bind_Group_Cmd:
            d3d11_replay_bind_group_command_locked(ctx, c, loc)
        case Set_Vertex_Buffer_Cmd:
            if c.slot < MAX_VERTEX_BUFFERS {
                ctx.vertex_buffers[c.slot] = c.buffer
                ctx.vertex_offsets[c.slot] = c.offset
                ctx.vertex_sizes[c.slot] = c.size
                ctx.vertex_buffers_dirty = true
            }
        case Set_Index_Buffer_Cmd:
            ctx.index_buffer = c.buffer
            ctx.index_format = c.index_format
            ctx.index_offset = c.offset
            ctx.index_buffer_size = c.size
            ctx.index_buffer_dirty = true
        case Set_Blend_Constant_Cmd:
            ctx.blend_constant = [4]f32 {
                f32(c.color[0]),
                f32(c.color[1]),
                f32(c.color[2]),
                f32(c.color[3]),
            }
            ctx.render_blend_dirty = true
        case Set_Stencil_Reference_Cmd:
            ctx.stencil_reference = c.reference
            ctx.render_depth_dirty = true
        case Set_Viewport_Cmd:
            vp := d3d11.VIEWPORT {
                TopLeftX = c.x,
                TopLeftY = c.y,
                Width    = c.width,
                Height   = c.height,
                MinDepth = c.min_depth,
                MaxDepth = c.max_depth,
            }
            if ctx.viewport_dirty || ctx.viewport != vp {
                ctx.viewport = vp
                ctx.viewport_dirty = true
            }
        case Set_Scissor_Cmd:
            rect := win32.RECT {
                left   = i32(c.x),
                top    = i32(c.y),
                right  = i32(c.x + c.width),
                bottom = i32(c.y + c.height),
            }
            if ctx.scissor_dirty || ctx.scissor != rect {
                ctx.scissor = rect
                ctx.scissor_dirty = true
            }
        case Set_Immediate_Cmd:
            if len(c.data) > 0 {
                end := int(c.offset) + len(c.data)
                if end <= len(ctx.immediate_data) {
                    copy(ctx.immediate_data[c.offset:end], c.data)
                }
            }
        case Draw_Cmd:
            ctx.first_vertex = c.first_vertex
            ctx.first_instance = c.first_instance
            if d3d11_replay_prepare_draw_locked(ctx, false, loc) {
                d3d_ctx->DrawInstanced(
                    c.vertex_count,
                    c.instance_count,
                    c.first_vertex,
                    c.first_instance,
                )
            }
        case Draw_Indexed_Cmd:
            ctx.first_vertex = cast(u32)c.base_vertex
            ctx.first_instance = c.first_instance
            if d3d11_replay_prepare_draw_locked(ctx, true, loc) {
                d3d11_replay_draw_indexed_locked(
                    ctx,
                    c.index_count,
                    c.instance_count,
                    c.first_index,
                    c.base_vertex,
                    c.first_instance,
                    loc,
                )
            }
        case Draw_Mesh_Tasks_Cmd:
        case Draw_Indirect_Cmd:
            ctx.first_vertex = 0
            ctx.first_instance = 0
            if !d3d11_replay_prepare_draw_locked(ctx, c.family == .Draw_Indexed, loc) {
                continue
            }
            buffer_impl := d3d11_buffer_get_impl(c.buffer, loc)
            if buffer_impl == nil || c.count == 0 {
                continue
            }
            restart_strip := c.family == .Draw_Indexed && d3d11_replay_strip_restart_active(ctx)
            validate_indirect := _device_validation_indirect_call_enabled(Device(ctx.device_impl))
            if c.count == 1 && !restart_strip && !validate_indirect {
                if d3d11_replay_draw_indirect_gpu_single_locked(
                    ctx,
                    buffer_impl,
                    c.offset,
                    c.family,
                    loc,
                ) {
                    continue
                }
            }
            arg_size := u64(c.family == .Draw_Indexed ? 20 : 16)
            arg_count := int(arg_size / 4)
            data, mapped, read_ok := d3d11_replay_buffer_read_cpu_locked(
                ctx,
                buffer_impl,
                c.offset,
                arg_size * u64(c.count),
                true,
                loc,
            )
            if !read_ok {
                continue
            }
            args_u32: [5]u32
            for i in 0 ..< c.count {
                start := u64(i) * arg_size
                mem.copy(
                    rawptr(&args_u32[0]),
                    rawptr(uintptr(raw_data(data)) + uintptr(start)),
                    int(arg_size),
                )
                d3d11_replay_draw_args(ctx, c.family, args_u32[:arg_count], loc)
            }
            if mapped {
                d3d11_replay_buffer_unmap_read_locked(buffer_impl, loc)
            }
        case Multi_Draw_Indirect_Count_Cmd:
            if !d3d11_replay_prepare_draw_locked(ctx, c.family == .Draw_Indexed, loc) {
                continue
            }
            buffer_impl := d3d11_buffer_get_impl(c.buffer, loc)
            count_impl := d3d11_buffer_get_impl(c.count_buffer, loc)
            if buffer_impl == nil || count_impl == nil {
                continue
            }
            count_bytes: [4]u8
            if !d3d11_replay_read_buffer_bytes_locked(
                ctx,
                count_impl,
                c.count_buffer_offset,
                count_bytes[:],
                loc,
            ) {
                continue
            }
            count := min(transmute(u32)count_bytes, c.max_count)
            if count == 0 {
                continue
            }
            restart_strip := c.family == .Draw_Indexed && d3d11_replay_strip_restart_active(ctx)
            validate_indirect := _device_validation_indirect_call_enabled(Device(ctx.device_impl))
            if count == 1 && !restart_strip && !validate_indirect {
                if d3d11_replay_draw_indirect_gpu_single_locked(
                    ctx,
                    buffer_impl,
                    c.offset,
                    c.family,
                    loc,
                ) {
                    continue
                }
            }
            arg_size := u64(c.family == .Draw_Indexed ? 20 : 16)
            arg_count := int(arg_size / 4)
            data, mapped, read_ok := d3d11_replay_buffer_read_cpu_locked(
                ctx,
                buffer_impl,
                c.offset,
                arg_size * u64(count),
                true,
                loc,
            )
            if !read_ok {
                continue
            }
            args_u32: [5]u32
            for i in 0 ..< count {
                start := u64(i) * arg_size
                mem.copy(
                    rawptr(&args_u32[0]),
                    rawptr(uintptr(raw_data(data)) + uintptr(start)),
                    int(arg_size),
                )
                d3d11_replay_draw_args(ctx, c.family, args_u32[:arg_count], loc)
            }
            if mapped {
                d3d11_replay_buffer_unmap_read_locked(buffer_impl, loc)
            }
        case Dispatch_Workgroups_Cmd:
            ctx.workgroup_count_x = c.workgroup_count_x
            ctx.workgroup_count_y = c.workgroup_count_y
            ctx.workgroup_count_z = c.workgroup_count_z
            if ctx.compute_pipeline != nil {
                if ctx.bindings_dirty[2] {
                    d3d11_replay_apply_bind_groups_locked(
                        ctx,
                        2,
                        ctx.compute_pipeline.compiled_shader,
                        loc,
                    )
                    ctx.bindings_dirty[2] = false
                }
                d3d11_replay_apply_immediates_locked(
                    ctx,
                    ctx.compute_pipeline.layout_impl,
                    true,
                    loc,
                )
                if ctx.compute_shader_dirty {
                    d3d_ctx->CSSetShader(ctx.compute_pipeline.compute_shader, nil, 0)
                    ctx.compute_shader_dirty = false
                }
            }
            d3d_ctx->Dispatch(c.workgroup_count_x, c.workgroup_count_y, c.workgroup_count_z)
        case Dispatch_Workgroups_Indirect_Cmd:
            ctx.workgroup_count_x = 0
            ctx.workgroup_count_y = 0
            ctx.workgroup_count_z = 0
            validate_indirect := _device_validation_indirect_call_enabled(Device(ctx.device_impl))
            if validate_indirect {
                buffer_impl := d3d11_buffer_get_impl(c.indirect_buffer, loc)
                if buffer_impl == nil {
                    continue
                }
                arg_bytes: [3]u32
                if !d3d11_replay_read_buffer_bytes_locked(
                    ctx,
                    buffer_impl,
                    c.indirect_offset,
                    (cast([^]u8)raw_data(arg_bytes[:]))[:size_of(arg_bytes)],
                    loc,
                ) {
                    continue
                }
                limits := _device_get_internal_impl(Device(ctx.device_impl), loc).limits
                if !_indirect_dispatch_args_valid(
                    arg_bytes[:],
                    limits.max_compute_workgroups_per_dimension,
                ) {
                    continue
                }
            }
            if ctx.compute_pipeline != nil {
                if ctx.bindings_dirty[2] {
                    d3d11_replay_apply_bind_groups_locked(
                        ctx,
                        2,
                        ctx.compute_pipeline.compiled_shader,
                        loc,
                    )
                    ctx.bindings_dirty[2] = false
                }
                d3d11_replay_apply_immediates_locked(
                    ctx,
                    ctx.compute_pipeline.layout_impl,
                    true,
                    loc,
                )
                if ctx.compute_shader_dirty {
                    d3d_ctx->CSSetShader(ctx.compute_pipeline.compute_shader, nil, 0)
                    ctx.compute_shader_dirty = false
                }
            }
            buffer_impl := d3d11_buffer_get_impl(c.indirect_buffer, loc)
            if buffer_impl != nil {
                storage := d3d11_buffer_get_gpu_storage_locked(buffer_impl, false, loc)
                if storage != nil && storage.d3d_buffer != nil {
                    d3d11_replay_copy_builtin_immediates_locked(
                        ctx,
                        storage.d3d_buffer,
                        c.indirect_offset,
                        D3D11_IMMEDIATE_NUM_WORKGROUPS_OFFSET,
                        12,
                        loc,
                    )
                    d3d_ctx->DispatchIndirect(storage.d3d_buffer, u32(c.indirect_offset))
                }
            }
        case Copy_Buffer_To_Buffer_Cmd:
            src_impl, src_ok := d3d11_lookup_buffer(Device(impl), c.src, loc)
            dst_impl, dst_ok := d3d11_lookup_buffer(Device(impl), c.dst, loc)
            if src_ok && dst_ok {
                d3d11_buffer_copy_to_buffer_locked(
                    src_impl,
                    c.src_offset,
                    dst_impl,
                    c.dst_offset,
                    c.size,
                    loc,
                )
            }
        case Clear_Buffer_Cmd:
            dst_impl, dst_ok := d3d11_lookup_buffer(Device(impl), c.dst, loc)
            if dst_ok {
                d3d11_buffer_clear_range_locked(dst_impl, c.offset, c.size, loc)
            }
        case Clear_Texture_Cmd:
            tex_impl, tex_ok := d3d11_lookup_texture(Device(impl), c.dst, loc)
            if !tex_ok {
                continue
            }
            range := c.subresource_range
            mip_count := range.mip_level_count
            if mip_count == 0 {
                mip_count = tex_impl.desc.mip_level_count - range.base_mip_level
            }
            layer_count := range.array_layer_count
            if tex_impl.desc.dimension != .D3 && layer_count == 0 {
                layer_count = tex_impl.desc.size.depth_or_array_layers - range.base_array_layer
            }
            for mip in range.base_mip_level ..< range.base_mip_level + mip_count {
                if tex_impl.desc.dimension == .D3 {
                    _ = d3d11_texture_clear_subresource_zero_locked(tex_impl, mip, 0, loc)
                } else {
                    for layer in range.base_array_layer ..< range.base_array_layer + layer_count {
                        _ = d3d11_texture_clear_subresource_zero_locked(tex_impl, mip, layer, loc)
                    }
                }
            }
            d3d11_texture_mark_initialized_locked(tex_impl, loc)
        case Copy_Buffer_To_Texture_Cmd:
            d3d11_replay_copy_buffer_to_texture_locked(ctx, c, loc)
            // The blit path uses and unbinds compute-stage state.
            ctx.bindings_dirty[2] = true
            ctx.compute_shader_dirty = true
        case Copy_Texture_To_Buffer_Cmd:
            src_impl, src_ok := d3d11_lookup_texture(Device(impl), c.src.texture, loc)
            dst_impl, dst_ok := d3d11_lookup_buffer(Device(impl), c.dst.buffer, loc)
            if src_ok && dst_ok {
                cpu_read := false
                if src_impl.cpu_mappable &&
                   ctx.device_impl.paths.use_rw_subresource &&
                   ctx.device_impl.d3d_device3 != nil {
                    cpu_read = d3d11_replay_read_texture_to_buffer_cpu_locked(
                        ctx,
                        src_impl,
                        c.src.mip_level,
                        c.src.origin,
                        c.size,
                        dst_impl,
                        c.dst.layout.offset,
                        c.dst.layout.bytes_per_row,
                        c.dst.layout.rows_per_image,
                        loc,
                    )
                }
                if !cpu_read && !d3d11_replay_blit_texture_to_buffer_locked(ctx, c, loc) {
                    d3d11_replay_read_texture_to_buffer_locked(
                        ctx,
                        src_impl,
                        c.src.mip_level,
                        c.src.origin,
                        c.size,
                        dst_impl,
                        c.dst.layout.offset,
                        c.dst.layout.bytes_per_row,
                        c.dst.layout.rows_per_image,
                        loc,
                    )
                }
            }
            ctx.bindings_dirty[2] = true
            ctx.compute_shader_dirty = true
        case Copy_Texture_To_Texture_Cmd:
            d3d11_replay_copy_texture_to_texture_locked(ctx, c, loc)
        case Execute_Bundle_Cmd:
            bundle_impl := d3d11_render_bundle_get_impl(c.bundle, loc)
            if bundle_impl != nil {
                d3d11_replay_command_list_locked(ctx, &bundle_impl.commands, loc)
            }
        case Write_Timestamp_Cmd:
            d3d11_replay_write_timestamp_locked(ctx, c, loc)
        case Begin_Occlusion_Query_Cmd:
            if ctx.pass != nil && ctx.pass.occlusion_query_set != {} {
                set_impl := d3d11_query_set_get_impl(ctx.pass.occlusion_query_set, loc)
                query := d3d11_query_set_get_or_create_query(set_impl, c.query_index, impl, loc)
                if query != nil {
                    d3d_ctx->Begin(query)
                    ctx.pass.active_occlusion_query = query
                }
            }
        case End_Occlusion_Query_Cmd:
            if ctx.pass != nil && ctx.pass.active_occlusion_query != nil {
                d3d_ctx->End(ctx.pass.active_occlusion_query)
                ctx.pass.active_occlusion_query = nil
            }
        case Begin_Pipeline_Statistics_Query_Cmd:
            set_impl := d3d11_query_set_get_impl(c.query_set, loc)
            query := d3d11_query_set_get_or_create_query(set_impl, c.query_index, impl, loc)
            if query != nil {
                d3d_ctx->Begin(query)
                ctx.active_statistics_query = query
            }
        case End_Pipeline_Statistics_Query_Cmd:
            if ctx.active_statistics_query != nil {
                d3d_ctx->End(ctx.active_statistics_query)
                ctx.active_statistics_query = nil
            }
        case Resolve_Query_Set_Cmd:
            d3d11_replay_resolve_query_set_locked(ctx, c, loc)
        case Push_Debug_Group_Cmd:
            if impl.annotation != nil {
                d3d11_annotation_begin(impl.annotation, c.label)
            }
        case Pop_Debug_Group_Cmd:
            if impl.annotation != nil {
                d3d11_annotation_end(impl.annotation)
            }
        case Insert_Debug_Marker_Cmd:
            if impl.annotation != nil {
                d3d11_annotation_marker(impl.annotation, c.label)
            }
        case Transition_Buffer_Cmd, Transition_Texture_Cmd:
        case:
        }
    }
}

/*
Releases command-owned references and retained allocations.

Inputs:

- ``device`: Device owning command allocations.`
- ``commands`: Command allocator to scan.`
- ``free_retained_allocations`: Whether heap-allocated command payloads must be freed.`
- ``loc`: Caller location.`

Note:

- Releases pipelines/bind groups/vertex/index buffers/bundles retained by recorded commands.
*/
d3d11_command_allocator_release_retained :: proc(
    device: Device,
    commands: ^Command_Allocator,
    free_retained_allocations := false,
    loc := #caller_location,
) {
    // Scan commands and release retained resources/payloads.
    device_impl := d3d11_device_get_impl(device, loc)
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch c in raw_cmd^ {
        case Set_Render_Pipeline_Cmd:
            if c.pipeline != {} {
                d3d11_render_pipeline_release(c.pipeline, loc)
            }
        case Set_Compute_Pipeline_Cmd:
            if c.pipeline != {} {
                d3d11_compute_pipeline_release(c.pipeline, loc)
            }
        case Set_Bind_Group_Cmd:
            if c.bind_group != {} {
                d3d11_bind_group_release(c.bind_group, loc)
            }
            if free_retained_allocations && c.dynamic_offsets != nil {
                delete(c.dynamic_offsets, device_impl.allocator)
            }
        case Set_Immediate_Cmd:
            if free_retained_allocations && c.data != nil {
                delete(c.data, device_impl.allocator)
            }
        case Push_Debug_Group_Cmd:
            if free_retained_allocations && c.label != "" {
                delete(c.label, device_impl.allocator)
            }
        case Insert_Debug_Marker_Cmd:
            if free_retained_allocations && c.label != "" {
                delete(c.label, device_impl.allocator)
            }
        case Set_Vertex_Buffer_Cmd:
            if c.buffer != {} {
                d3d11_buffer_release(c.buffer, loc)
            }
        case Set_Index_Buffer_Cmd:
            if c.buffer != {} {
                d3d11_buffer_release(c.buffer, loc)
            }
        case Execute_Bundle_Cmd:
            if c.bundle != {} {
                d3d11_render_bundle_release(c.bundle, loc)
            }
        case:
        }
    }
    command_allocator_iterator_reset(commands)
}

/*
Replays one command buffer onto the immediate context.

Inputs:

- ``device_impl`: Device implementation owning the context.`
- ``cmdbuf`: Command buffer to replay.`
- ``query_resolves`: Destination for deferred query resolves.`
- ``loc`: Caller location.`
*/
d3d11_replay_command_buffer_locked :: proc(
    device_impl: ^D3D11_Device_Impl,
    cmdbuf: ^D3D11_Command_Buffer_Impl,
    query_resolves: ^[dynamic]D3D11_Pending_Query_Resolve,
    loc := #caller_location,
) {
    // Initialize replay context and replay the command list.
    ctx := D3D11_Replay_Context {
        device_impl          = device_impl,
        query_resolves       = query_resolves,
        bindings_dirty       = {true, true, true},
        render_targets_dirty = true,
        render_blend_dirty   = true,
        render_depth_dirty   = true,
        vertex_buffers_dirty = true,
        index_buffer_dirty   = true,
        compute_shader_dirty = true,
    }
    d3d11_replay_command_list_locked(&ctx, &cmdbuf.commands, loc)
}

/*
Validates a texture handle at submit time.

Inputs:

- ``device_impl`: Device implementation.`
- ``texture`: Texture handle.`
- ``loc`: Caller location.`

Returns:

- `true` when the texture resolves as live.
*/
@(private = "file")
d3d11_submit_check_texture :: proc(
    device_impl: ^D3D11_Device_Impl,
    texture: Texture,
    loc := #caller_location,
) -> bool {
    // Resolve the texture handle for submit validation.
    _, ok := d3d11_lookup_texture(Device(device_impl), texture, loc)
    return ok
}

/*
Validates a buffer handle and mapping state at submit time.

Inputs:

- ``device_impl`: Device implementation.`
- ``buffer`: Buffer handle.`
- ``check_mapped`: Whether to reject actively/pending mapped buffers.`
- ``loc`: Caller location.`

Returns:

- `true` when the buffer is live and usable.
*/
@(private = "file")
d3d11_submit_check_buffer :: proc(
    device_impl: ^D3D11_Device_Impl,
    buffer: Buffer,
    check_mapped := true,
    loc := #caller_location,
) -> bool {
    // Resolve the buffer and reject mapped states.
    impl, ok := d3d11_lookup_buffer(Device(device_impl), buffer, loc)
    if !ok {
        return false
    }
    if check_mapped {
        #partial switch _ in impl.map_state {
        case Buffer_Map_State_Active:
            gpu_report_validation_error(Device(device_impl), "buffer is mapped", loc)
            return false
        case Buffer_Map_State_Init:
            gpu_report_validation_error(Device(device_impl), "buffer is mapped at creation", loc)
            return false
        case Buffer_Map_State_Waiting:
            gpu_report_validation_error(Device(device_impl), "buffer has a pending mapping", loc)
            return false
        case:
        }
    }
    return true
}

/*
Validates a texture-view attachment and its backing texture at submit time.

Inputs:

- ``device_impl`: Device implementation.`
- ``view`: Texture-view handle.`
- ``loc`: Caller location.`

Returns:

- `true` when the view and texture are live, owned by this device and not destroyed.
*/
@(private = "file")
d3d11_submit_check_view :: proc(
    device_impl: ^D3D11_Device_Impl,
    view: Texture_View,
    loc := #caller_location,
) -> bool {
    // Resolve the view and verify its backing texture.
    if view == {} {
        gpu_report_validation_error(Device(device_impl), "attachment view is not a live view", loc)
        return false
    }
    view_device := d3d11_device_get_impl(view.device, loc)
    view_impl := dhm_get_if_valid(
        &view_device.texture_views,
        unpack_handle(D3D11_Texture_View_Handle, view.handle),
    )
    if view_impl == nil {
        gpu_report_validation_error(Device(device_impl), "attachment view is not a live view", loc)
        return false
    }
    if view_impl.device != Device(device_impl) {
        gpu_report_validation_error(
            Device(device_impl),
            "attachment view belongs to another device",
            loc,
        )
        return false
    }
    texture_impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(D3D11_Texture_Handle, view_impl.texture.handle),
    )
    if texture_impl == nil || texture_impl.destroyed {
        gpu_report_validation_error(
            Device(device_impl),
            "attachment texture has been destroyed",
            loc,
        )
        return false
    }
    return true
}

/*
Validates a bind group and referenced resources at submit time.

Inputs:

- ``device_impl`: Device implementation.`
- ``group`: Bind-group handle; `{}` is valid.`
- ``loc`: Caller location.`

Returns:

- `true` when live/owned resources are all valid.
*/
@(private = "file")
d3d11_submit_check_bind_group :: proc(
    device_impl: ^D3D11_Device_Impl,
    group: Bind_Group,
    loc := #caller_location,
) -> bool {
    // Validate the bind group and its referenced resources.
    if group == {} {
        return true
    }
    group_device := d3d11_device_get_impl(group.device, loc)
    group_impl := dhm_get_if_valid(
        &group_device.bind_groups,
        unpack_handle(D3D11_Bind_Group_Handle, group.handle),
    )
    if group_impl == nil {
        gpu_report_validation_error(
            Device(device_impl),
            "bind group is not a live bind group",
            loc,
        )
        return false
    }
    if group_impl.device != Device(device_impl) {
        gpu_report_validation_error(
            Device(device_impl),
            "bind group belongs to another device",
            loc,
        )
        return false
    }
    for _, entry in group_impl.entries {
        if entry.kind == .Buffer {
            if !d3d11_submit_check_buffer(device_impl, entry.buffer, true, loc) {
                return false
            }
        } else if entry.kind == .Texture_View {
            texture_impl := dhm_get_if_valid(
                &device_impl.textures,
                unpack_handle(D3D11_Texture_Handle, entry.texture_view_impl.texture.handle),
            )
            if texture_impl == nil || texture_impl.destroyed {
                gpu_report_validation_error(
                    Device(device_impl),
                    "bind group references a destroyed texture",
                    loc,
                )
                return false
            }
        } else if entry.kind == .External_Texture && entry.external_impl != nil {
            for plane in 0 ..< int(entry.external_impl.num_planes) {
                view_impl := entry.external_impl.plane_impls[plane]
                texture_impl := dhm_get_if_valid(
                    &device_impl.textures,
                    unpack_handle(D3D11_Texture_Handle, view_impl.texture.handle),
                )
                if texture_impl == nil || texture_impl.destroyed {
                    gpu_report_validation_error(
                        Device(device_impl),
                        "bind group references a destroyed texture",
                        loc,
                    )
                    return false
                }
            }
        }
    }
    return true
}

/*
Small fixed-size cache of already validated groups/buffers for one submission.

Inputs:

- ``groups`/`group_count`: Validated bind-group handles.`
- ``buffers`/`buffer_count`: Validated buffer handles.`
*/
D3D11_Submit_Validation_Cache :: struct {
    // Cached validated bind-group handles.
    groups:       [16]Bind_Group,
    group_count:  int,
    // Cached validated buffer handles.
    buffers:      [32]Buffer,
    buffer_count: int,
}

/*
Reports whether a bind group is in the submit validation cache.

Inputs:

- ``cache`: Validation cache.`
- ``group`: Handle to search.`
*/
@(private = "file")
d3d11_validation_cache_has_group :: proc(
    cache: ^D3D11_Submit_Validation_Cache,
    group: Bind_Group,
) -> bool {
    // Search cached bind-group handles.
    for i in 0 ..< cache.group_count {
        if cache.groups[i] == group {
            return true
        }
    }
    return false
}

/*
Adds a bind group to the submit validation cache when space remains.

Inputs:

- ``cache`: Validation cache.`
- ``group`: Handle to add.`
*/
@(private = "file")
d3d11_validation_cache_add_group :: proc(
    cache: ^D3D11_Submit_Validation_Cache,
    group: Bind_Group,
) {
    // Cache a validated bind-group handle.
    if cache.group_count < len(cache.groups) {
        cache.groups[cache.group_count] = group
        cache.group_count += 1
    }
}

/*
Reports whether a buffer is in the submit validation cache.

Inputs:

- ``cache`: Validation cache.`
- ``buffer`: Handle to search.`
*/
@(private = "file")
d3d11_validation_cache_has_buffer :: proc(
    cache: ^D3D11_Submit_Validation_Cache,
    buffer: Buffer,
) -> bool {
    // Search cached buffer handles.
    for i in 0 ..< cache.buffer_count {
        if cache.buffers[i] == buffer {
            return true
        }
    }
    return false
}

/*
Adds a buffer to the submit validation cache when space remains.

Inputs:

- ``cache`: Validation cache.`
- ``buffer`: Handle to add.`
*/
@(private = "file")
d3d11_validation_cache_add_buffer :: proc(cache: ^D3D11_Submit_Validation_Cache, buffer: Buffer) {
    // Cache a validated buffer handle.
    if cache.buffer_count < len(cache.buffers) {
        cache.buffers[cache.buffer_count] = buffer
        cache.buffer_count += 1
    }
}

/*
Validates a buffer at submit time, using the cache to avoid repeats.

Inputs:

- ``cache`: Validation cache.`
- ``device_impl`: Device implementation.`
- ``buffer`: Buffer handle.`
- ``loc`: Caller location.`

Returns:

- `true` when valid.
*/
@(private = "file")
d3d11_validate_submit_buffer :: proc(
    cache: ^D3D11_Submit_Validation_Cache,
    device_impl: ^D3D11_Device_Impl,
    buffer: Buffer,
    loc := #caller_location,
) -> bool {
    // Validate a buffer through the submit validation cache.
    if d3d11_validation_cache_has_buffer(cache, buffer) {
        return true
    }
    if !d3d11_submit_check_buffer(device_impl, buffer, true, loc) {
        return false
    }
    d3d11_validation_cache_add_buffer(cache, buffer)
    return true
}

/*
Validates all resource handles and query sets used by recorded commands.

Inputs:

- ``device_impl`: Device implementation.`
- ``commands`: Command allocator to validate.`
- ``cache`: Shared validation cache.`
- ``loc`: Caller location.`

Returns:

- `true` when every referenced resource/query is valid.

Note:

- Recurses into executed render bundles.
*/
d3d11_validate_submit_commands :: proc(
    device_impl: ^D3D11_Device_Impl,
    commands: ^Command_Allocator,
    cache: ^D3D11_Submit_Validation_Cache,
    loc := #caller_location,
) -> bool {
    // Validate resources/queries used by recorded commands.
    valid := true
    dev := Device(device_impl)
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch c in raw_cmd^ {
        case Begin_Render_Pass_Cmd:
            for color in c.color_attachments {
                valid &= d3d11_submit_check_view(device_impl, color.view, loc)
                if color.resolve_target != {} {
                    valid &= d3d11_submit_check_view(device_impl, color.resolve_target, loc)
                }
            }
            if ds, has_ds := c.depth_stencil_attachment.?; has_ds {
                valid &= d3d11_submit_check_view(device_impl, ds.view, loc)
            }
            if c.occlusion_query_set != {} {
                _, qok := d3d11_lookup_query_set(dev, c.occlusion_query_set, .Occlusion, loc)
                valid &= qok
            }
            if tw, has_tw := c.timestamp_writes.?; has_tw && tw.query_set != {} {
                _, qok := d3d11_lookup_query_set(dev, tw.query_set, .Timestamp, loc)
                valid &= qok
            }
        case Begin_Compute_Pass_Cmd:
            if c.timestamp_writes.query_set != {} {
                _, qok := d3d11_lookup_query_set(
                    dev,
                    c.timestamp_writes.query_set,
                    .Timestamp,
                    loc,
                )
                valid &= qok
            }
        case Set_Bind_Group_Cmd:
            if c.bind_group != {} && !d3d11_validation_cache_has_group(cache, c.bind_group) {
                group_ok := d3d11_submit_check_bind_group(device_impl, c.bind_group, loc)
                valid &= group_ok
                if group_ok {
                    d3d11_validation_cache_add_group(cache, c.bind_group)
                }
            }
        case Set_Vertex_Buffer_Cmd:
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.buffer, loc)
        case Set_Index_Buffer_Cmd:
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.buffer, loc)
        case Draw_Indirect_Cmd:
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.buffer, loc)
        case Multi_Draw_Indirect_Count_Cmd:
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.buffer, loc)
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.count_buffer, loc)
        case Dispatch_Workgroups_Indirect_Cmd:
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.indirect_buffer, loc)
        case Copy_Buffer_To_Buffer_Cmd:
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.src, loc)
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.dst, loc)
        case Copy_Buffer_To_Texture_Cmd:
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.src.buffer, loc)
            valid &= d3d11_submit_check_texture(device_impl, c.dst.texture, loc)
        case Copy_Texture_To_Buffer_Cmd:
            valid &= d3d11_submit_check_texture(device_impl, c.src.texture, loc)
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.dst.buffer, loc)
        case Copy_Texture_To_Texture_Cmd:
            valid &= d3d11_submit_check_texture(device_impl, c.src.texture, loc)
            valid &= d3d11_submit_check_texture(device_impl, c.dst.texture, loc)
        case Clear_Buffer_Cmd:
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.dst, loc)
        case Clear_Texture_Cmd:
            valid &= d3d11_submit_check_texture(device_impl, c.dst, loc)
        case Resolve_Query_Set_Cmd:
            _, qok := d3d11_lookup_query_set(dev, c.query_set, .Occlusion, loc, false)
            valid &= qok
            valid &= d3d11_validate_submit_buffer(cache, device_impl, c.destination, loc)
        case Write_Timestamp_Cmd:
            _, qok := d3d11_lookup_query_set(dev, c.query_set, .Timestamp, loc)
            valid &= qok
        case Begin_Pipeline_Statistics_Query_Cmd:
            _, qok := d3d11_lookup_query_set(dev, c.query_set, .Pipeline_Statistics, loc)
            valid &= qok
        case Execute_Bundle_Cmd:
            bundle_device := d3d11_device_get_impl(c.bundle.device, loc)
            bundle_impl := dhm_get_if_valid(
                &bundle_device.render_bundles,
                unpack_handle(D3D11_Render_Bundle_Handle, c.bundle.handle),
            )
            if bundle_impl == nil {
                gpu_report_validation_error(dev, "render bundle is not live", loc)
                valid = false
            } else {
                valid &= d3d11_validate_submit_commands(
                    device_impl,
                    &bundle_impl.commands,
                    cache,
                    loc,
                )
            }
        case:
        }
    }
    return valid
}
