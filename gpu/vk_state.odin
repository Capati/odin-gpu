#+build !js
package gpu

// Core
import intr "base:intrinsics"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan resource-state encoding.

The tracker works in abstract `Texture_Uses` and `Buffer_Uses` sets; this file
is where those sets turn into Vulkan image layouts, access masks, pipeline
stages and memory barriers. Every use-to-barrier mapping lives here, so a new
use or a layout fix only has to touch one file.

Two styles of barrier emission meet here: the batched `vk_encode_barriers` used
by tracker transitions, and the direct helpers
(`vk_texture_transition_layout`, `vk_texture_barrier`,
`vk_command_buffer_barrier`) for callers that already know the exact edge they
need. All of them bump `VK_Device_Impl.barrier_calls`, which the tests use to
assert when a barrier was, or was not, recorded.
*/

/*
A pipeline stage mask paired with the access mask for that dependency.

Returned by `vk_image_layout_get_stage_access` and used by `vk_texture_barrier`
to order accesses that keep the same layout. The two fields map directly to the
source/destination stage and access masks of a `vk.ImageMemoryBarrier`.
*/
VK_Stage_Access :: struct {
    // Stages that can read or write the resource in this layout.
    stage:  vk.PipelineStageFlags,
    // Memory accesses those stages perform.
    access: vk.AccessFlags,
}

/*
Reports whether `Ray_Tracing_Pipelines` is enabled on `device`.

Barrier masks include the ray-tracing shader stage only when this is true, so
the feature lookup stays next to the code that depends on it.
*/
@(private = "file")
vk_state_has_ray_tracing_pipelines :: #force_inline proc "contextless" (
    device: ^VK_Device_Impl,
) -> bool {
    // Features are stored as a small slice; scan it for the one flag needed.
    for feature in device.features {
        if feature == .Ray_Tracing_Pipelines {
            return true
        }
    }
    return false
}

/*
Reports whether `Mesh_Shader` is enabled on `device`.

Used when deciding whether task/mesh shader stages belong in a barrier's
graphics-queue stage mask.
*/
@(private = "file")
vk_state_has_mesh_shader :: #force_inline proc "contextless" (device: ^VK_Device_Impl) -> bool {
    // Same scan as the ray-tracing check above.
    for feature in device.features {
        if feature == .Mesh_Shader {
            return true
        }
    }
    return false
}

/*
Returns the stage and access masks that go with a concrete image layout.

This is the layout-driven half of a barrier: given a layout, it answers which
stages can touch the image and which accesses they perform. It is used when the
layout stays the same but accesses still need ordering (`vk_texture_barrier`).
Layout-changing transitions build their masks from the semantic `Texture_Uses`
instead, because two different uses can share one layout yet still need a
memory barrier.

`.ATTACHMENT_OPTIMAL` is not accepted here: it is only a render-pass shorthand,
so callers resolve it to the color or depth/stencil attachment layout first.

Inputs:

- `layout`: Concrete image layout to describe.
- `queue_flags`: Queue the barrier is recorded on; passed to `vk_shader_stages`
  to keep only the shader stages the queue supports.
- `ray_tracing`: Whether ray-tracing shader stages belong in shader masks.
- `mesh_shader`: Whether task/mesh shader stages belong in shader masks.
- `loc`: Caller location reported if `layout` has no mapping.

Returns:

- The stage/access pair for `layout`.

Note:

- Any layout missing from the switch panics; add it here instead of falling
  through to a zero mask.
*/
vk_image_layout_get_stage_access :: #force_inline proc "contextless" (
    layout: vk.ImageLayout,
    queue_flags: vk.QueueFlags,
    ray_tracing: bool = false,
    mesh_shader: bool = false,
    loc := #caller_location,
) -> VK_Stage_Access {
    // Compute the shader stage bits once; several layouts below include shader
    // reads.
    shader_stages := vk_shader_stages(queue_flags, ray_tracing, mesh_shader)

    #partial switch layout {
    case .UNDEFINED:
        // No prior contents to make available; anchor the source at the top of
        // the pipe with no memory access.
        return {stage = {.TOP_OF_PIPE}, access = {}}
    case .COLOR_ATTACHMENT_OPTIMAL:
        // Color attachment reads and writes execute in the color output stage.
        return {
            stage  = {.COLOR_ATTACHMENT_OUTPUT},
            access = {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE},
        }
    case .DEPTH_STENCIL_ATTACHMENT_OPTIMAL, .DEPTH_ATTACHMENT_OPTIMAL, .STENCIL_ATTACHMENT_OPTIMAL:
        // All three attachment layouts use the early/late fragment tests and a
        // read/write mask. A "read-only" aspect can still store at pass end
        // when store-op-none is unsupported, so the write bit stays set.
        return {
            stage  = {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS},
            access = {.DEPTH_STENCIL_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_WRITE},
        }
    case .DEPTH_STENCIL_READ_ONLY_OPTIMAL:
        // Read-only attachment layout: fragment tests read depth/stencil and
        // shaders may sample the same image.
        return {
            stage  = {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS} | shader_stages,
            access = {.DEPTH_STENCIL_ATTACHMENT_READ, .SHADER_READ},
        }
    case .DEPTH_READ_ONLY_STENCIL_ATTACHMENT_OPTIMAL, .DEPTH_ATTACHMENT_STENCIL_READ_ONLY_OPTIMAL:
        // One aspect is writable, so attachment access stays read/write; the
        // read-only aspect can also be sampled from shaders.
        return {
            stage  = {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS} | shader_stages,
            access = {
                .DEPTH_STENCIL_ATTACHMENT_READ,
                .DEPTH_STENCIL_ATTACHMENT_WRITE,
                .SHADER_READ,
            },
        }
    case .SHADER_READ_ONLY_OPTIMAL:
        // Sampled image: shader stages only read it.
        return {stage = shader_stages, access = {.SHADER_READ}}
    case .TRANSFER_SRC_OPTIMAL:
        // Copy sources read through the transfer stage.
        return {stage = {.TRANSFER}, access = {.TRANSFER_READ}}
    case .TRANSFER_DST_OPTIMAL:
        // Copy destinations, clears and fills write through the transfer stage.
        return {stage = {.TRANSFER}, access = {.TRANSFER_WRITE}}
    case .GENERAL:
        // Storage images and other read/write use in GENERAL can be reached by
        // shaders and transfer commands alike.
        return {
            stage  = shader_stages | {.TRANSFER},
            access = {.SHADER_READ, .SHADER_WRITE, .TRANSFER_READ, .TRANSFER_WRITE},
        }
    case .PRESENT_SRC_KHR:
        // Presentation is the end of the pipe; there is no memory access left
        // to wait on.
        return {stage = {.BOTTOM_OF_PIPE}, access = {}}
    case:
        // `.ATTACHMENT_OPTIMAL` or a layout with no mapping lands here.
        panic_contextless("Unsupported image layout transition!", loc)
    }
}

/*
Turns a semantic texture-use set into Vulkan access flags.

The result describes every memory operation the listed uses can perform, so it
can be used on either side of a barrier. Layout choice is separate and lives in
`vk_conv_texture_uses_to_image_layout`.

Only uses that actually touch memory contribute bits. Bookkeeping and
layout-only states such as `.Uninitialized`, `.Present`, `.Transient`,
`.Complex` and `.Unknown` produce no access flags of their own.
*/
vk_access_for_texture_uses :: proc "contextless" (uses: Texture_Uses) -> vk.AccessFlags {
    access: vk.AccessFlags
    if .Copy_Dst in uses {
        // Copies, clears and queue writes write through the transfer stage.
        access |= {.TRANSFER_WRITE}
    }
    if .Copy_Src in uses {
        // Copies read through the transfer stage.
        access |= {.TRANSFER_READ}
    }

    if uses & (Texture_Uses{.Resource, .Depth_Sampled, .Stencil_Sampled}) != {} {
        // Sampled or fetched textures are only read by shaders, whichever
        // aspect is sampled.
        access |= {.SHADER_READ}
    }
    if .Storage_Read_Only in uses {
        // Read-only storage images are read by shaders too.
        access |= {.SHADER_READ}
    }
    if .Storage_Write_Only in uses {
        // Write-only storage images only need shader write access.
        access |= {.SHADER_WRITE}
    }
    if uses & (Texture_Uses{.Storage_Read_Write, .Storage_Atomic}) != {} {
        // Read-write and atomic storage use both directions.
        access |= {.SHADER_READ, .SHADER_WRITE}
    }

    if .Color_Target in uses {
        // Render target loads and stores use color attachment read/write.
        access |= {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE}
    }
    if uses & {.Depth_Read, .Depth_Write, .Stencil_Read, .Stencil_Write} != {} {
        // Read uses also write when store-op-none is unsupported: the read-only
        // aspect still stores at pass end.
        access |= {.DEPTH_STENCIL_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_WRITE}
    }
    return access
}

/*
Returns the pipeline stages that can access a texture in `uses`.

Copies map to TRANSFER, sampled and storage uses map to the queue's shader
stages, color attachments map to COLOR_ATTACHMENT_OUTPUT, and depth/stencil
tests map to the early and late fragment test stages. A non-empty stage mask is
always returned so it can go straight into a barrier.

Inputs:

- `uses`: Semantic uses to translate.
- `queue_flags`: Queue flags passed to `vk_shader_stages`.
- `ray_tracing`: Include ray-tracing shader stages in shader masks.
- `mesh_shader`: Include task/mesh shader stages in shader masks.

Returns:

- Stage mask for `uses`, or `{.TOP_OF_PIPE}` when no stage matched.
*/
vk_stage_for_texture_uses :: proc "contextless" (
    uses: Texture_Uses,
    queue_flags: vk.QueueFlags,
    ray_tracing: bool = false,
    mesh_shader: bool = false,
) -> vk.PipelineStageFlags {
    stage: vk.PipelineStageFlags
    if uses & (Texture_Uses{.Copy_Src, .Copy_Dst}) != {} {
        // Copies, clears and resolves run on the transfer stage.
        stage |= {.TRANSFER}
    }

    // Shader-visible uses all share the same stage set, so collect them once.
    shader_stages: Texture_Uses = {
        .Resource,
        .Depth_Sampled,
        .Stencil_Sampled,
        .Storage_Read_Only,
        .Storage_Write_Only,
        .Storage_Read_Write,
        .Storage_Atomic,
    }
    if uses & shader_stages != {} {
        // The concrete shader stages depend on queue type and enabled features.
        stage |= vk_shader_stages(queue_flags, ray_tracing, mesh_shader)
    }

    if .Color_Target in uses {
        // Color attachment load/store happens at the end of the pipeline.
        stage |= {.COLOR_ATTACHMENT_OUTPUT}
    }
    // Depth and stencil accesses are split between the early and late tests.
    fragment_tests: Texture_Uses = {
        .Depth_Read,
        .Depth_Write,
        .Stencil_Read,
        .Stencil_Write,
    }
    if uses & fragment_tests != {} {
        stage |= {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS}
    }

    if stage == {} {
        // Pipeline barriers cannot carry an empty stage mask; use the
        // top-of-pipe anchor for a use set that requested no stage.
        stage = {.TOP_OF_PIPE}
    }
    return stage
}

/*
Records a layout transition for one texture subresource range.

`state_from` and `state_to` are tracker use sets; their image layouts come from
`vk_conv_texture_uses_to_image_layout`. If both sides map to the same layout
this is a no-op. The stage and access masks come from the semantic uses rather
than the layouts, and depth-stencil resolve attachments also get color
attachment stage/access bits for Vulkan's resolve ordering rules.

Inputs:

- `device`: Device impl supplying queue flags, features and the barrier counter.
- `texture`: Texture impl whose `vk_image` is transitioned.
- `vk_command_buffer`: Raw command buffer to record the barrier into.
- `state_from`: Tracker state the image is currently in.
- `state_to`: Tracker state the image is moving to.
- `subresource_range`: Mip levels, array layers and aspect mask to transition.
- `loc`: Caller location kept for the helper signature.

Note:

- The caller owns tracker bookkeeping; this helper only records the Vulkan
  barrier and does not update any tracker state.
*/
@(private)
vk_texture_transition_layout :: proc(
    device: ^VK_Device_Impl,
    texture: ^VK_Texture_Impl,
    vk_command_buffer: vk.CommandBuffer,
    state_from: Texture_Uses,
    state_to: Texture_Uses,
    subresource_range: vk.ImageSubresourceRange,
    loc := #caller_location,
) {
    // Both layouts come from the tracker states, so they are always specific
    // (`.ATTACHMENT_OPTIMAL` never appears) and never need normalizing.
    old_image_layout := vk_conv_texture_uses_to_image_layout(state_from)
    new_image_layout := vk_conv_texture_uses_to_image_layout(state_to)

    // Same layout on both sides: there is no layout transition to record here.
    // Same-layout visibility edges go through `vk_texture_barrier` instead.
    if old_image_layout == new_image_layout {
        return // no-op
    }

    // Depth resolve attachments need extra color-attachment ordering; look the
    // flag up once from the image's Vulkan usage bits.
    is_depth_attachment := vk_image_usage_flags_is_depth_attachment(texture.vk_usage_flags)

    // Enabled features decide whether optional shader stages go into the masks.
    ray_tracing := vk_state_has_ray_tracing_pipelines(device)
    mesh_shader := vk_state_has_mesh_shader(device)
    // Source/destination stages come from the semantic uses, not from the two
    // layouts, so same-layout writes still get ordered.
    src_stage := vk_stage_for_texture_uses(state_from, device.queue_flags, ray_tracing, mesh_shader)
    dst_stage := vk_stage_for_texture_uses(state_to, device.queue_flags, ray_tracing, mesh_shader)
    // Access masks follow the same semantic sets.
    src_access := vk_access_for_texture_uses(state_from)
    dst_access := vk_access_for_texture_uses(state_to)

    if is_depth_attachment && texture.is_resolve_attachment {
        // https://registry.khronos.org/vulkan/specs/latest/html/vkspec.html#renderpass-resolve-operations
        // Resolve ordering is expressed in color-attachment terms, so add the
        // color output stage and read/write accesses to both sides.
        src_stage |= {.COLOR_ATTACHMENT_OUTPUT}
        dst_stage |= {.COLOR_ATTACHMENT_OUTPUT}
        src_access |= {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE}
        dst_access |= {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE}
    }

    // Queue-family ownership transfers are not tracked, so both indices stay
    // ignored and the barrier is valid on the recording queue.
    barrier := vk.ImageMemoryBarrier {
        sType               = .IMAGE_MEMORY_BARRIER,
        srcAccessMask       = src_access,
        dstAccessMask       = dst_access,
        oldLayout           = old_image_layout,
        newLayout           = new_image_layout,
        srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
        image               = texture.vk_image,
        subresourceRange    = subresource_range,
    }

    // Diagnostic count shared by every helper in this file; tests read it to
    // check when barriers were emitted or elided.
    intr.atomic_add(&device.barrier_calls, 1)
    // One image barrier and no global memory or buffer barriers.
    device.fp.CmdPipelineBarrier(
        commandBuffer            = vk_command_buffer,
        srcStageMask             = src_stage,
        dstStageMask             = dst_stage,
        // No dependency flags: default global dependency scope.
        dependencyFlags          = {},
        memoryBarrierCount       = 0,
        pMemoryBarriers          = nil,
        bufferMemoryBarrierCount = 0,
        pBufferMemoryBarriers    = nil,
        imageMemoryBarrierCount  = 1,
        pImageMemoryBarriers     = &barrier,
    )
}

/*
Records an execution/memory barrier for a texture without changing its layout.

Use this when both sides are already in the same layout and only the stage or
access ordering is missing. `.ATTACHMENT_OPTIMAL` is resolved here to the
depth/stencil or color attachment layout, because
`vk_image_layout_get_stage_access` only accepts concrete layouts. Both sides of
the barrier use the same stage/access pair.

Inputs:

- `device`: Device impl supplying queue flags, features and the barrier counter.
- `texture`: Texture impl whose image receives the barrier.
- `vk_command_buffer`: Raw command buffer to record into.
- `layout`: Layout both sides are already in, or `.ATTACHMENT_OPTIMAL` to
  resolve from the image's usage flags.
- `subresource_range`: Mip levels, array layers and aspect mask covered.
- `loc`: Caller location kept for the helper signature.

Note:

- The barrier is always recorded; there is no skip check like the tracker
  transition path performs.
*/
@(private)
vk_texture_barrier :: proc "contextless" (
    device: ^VK_Device_Impl,
    texture: ^VK_Texture_Impl,
    vk_command_buffer: vk.CommandBuffer,
    layout: vk.ImageLayout,
    subresource_range: vk.ImageSubresourceRange,
    loc := #caller_location,
) {
    // Depth resolve attachments need color-attachment ordering; the same flag
    // also decides how `.ATTACHMENT_OPTIMAL` resolves below.
    is_depth_attachment := vk_image_usage_flags_is_depth_attachment(texture.vk_usage_flags)

    resolved_layout := layout
    if resolved_layout == .ATTACHMENT_OPTIMAL {
        // The render-pass alias has to become a concrete layout, chosen from
        // the image's depth/stencil attachment usage bit.
        resolved_layout =
            is_depth_attachment ? .DEPTH_STENCIL_ATTACHMENT_OPTIMAL : .COLOR_ATTACHMENT_OPTIMAL
    }

    // Look up the stage/access pair for the concrete layout; the feature flags
    // add ray-tracing or task/mesh stages when the device supports them.
    stage_access := vk_image_layout_get_stage_access(
        layout      = resolved_layout,
        queue_flags = device.queue_flags,
        ray_tracing = vk_state_has_ray_tracing_pipelines(device),
        mesh_shader = vk_state_has_mesh_shader(device),
    )

    if is_depth_attachment && texture.is_resolve_attachment {
        // Same resolve rule as the layout-transition helper: resolve traffic is
        // ordered as color-attachment read/write in the color output stage.
        stage_access.stage |= {.COLOR_ATTACHMENT_OUTPUT}
        stage_access.access |= {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE}
    }

    // Old and new layout are the same, so only the stage/access masks create
    // the dependency. Queue-family ownership transfers are not tracked, so both
    // indices stay ignored.
    barrier := vk.ImageMemoryBarrier {
        sType               = .IMAGE_MEMORY_BARRIER,
        srcAccessMask       = stage_access.access,
        dstAccessMask       = stage_access.access,
        oldLayout           = resolved_layout,
        newLayout           = resolved_layout,
        srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
        image               = texture.vk_image,
        subresourceRange    = subresource_range,
    }

    // Diagnostic count shared by all barrier helpers in this file.
    intr.atomic_add(&device.barrier_calls, 1)
    // One image barrier and no global memory or buffer barriers.
    device.fp.CmdPipelineBarrier(
        commandBuffer            = vk_command_buffer,
        srcStageMask             = stage_access.stage,
        dstStageMask             = stage_access.stage,
        // No dependency flags: default global dependency scope.
        dependencyFlags          = {},
        memoryBarrierCount       = 0,
        pMemoryBarriers          = nil,
        bufferMemoryBarrierCount = 0,
        pBufferMemoryBarriers    = nil,
        imageMemoryBarrierCount  = 1,
        pImageMemoryBarriers     = &barrier,
    )
}

/*
Folds a batch of tracker transitions into up to two `vkCmdPipelineBarrier`
calls.

Each `Texture_State_Transition` and `Buffer_State_Transition` moves a resource
from one semantic use set to another. Transitions that need nothing are
dropped here: unchanged ordered read-only states, an empty source state and the
tracker's `Unknown` marker never reach Vulkan. Everything else becomes an image
or buffer memory barrier. The per-call `srcStageMask` and `dstStageMask` are
the union of every barrier's stages in that call; this over-synchronises the
stages a little, but lets one call carry many barriers with per-barrier access
masks.

Barriers that touch acceleration-structure access go in a second call with
their own stage masks. Sharing a `vkCmdPipelineBarrier` with shader-stage
barriers is only safe when rayQuery is enabled; without it, the call's single
`dstStageMask` union violates VUID 06257.

The `image_barriers` and `buffer_barriers` arrays live on `cmdbuf` as scratch
storage. They are cleared, filled and reused on every pass, so steady-state
recording does not allocate per frame.

Inputs:

- `device_impl`: Device impl providing queue flags, features and the dispatch
  table.
- `cmdbuf`: Command buffer impl supplying the scratch arrays and the target
  `current_cmdbuf`.
- `texture_transitions`: Texture transitions from the tracker; may be empty.
- `buffer_transitions`: Buffer transitions from the tracker; may be empty.
- `loc`: Caller location passed to resource impl lookups.

Note:

- Tracker bookkeeping happens outside this procedure; it only turns the given
  transitions into Vulkan commands.
*/
@(private)
vk_encode_barriers :: proc(
    device_impl: ^VK_Device_Impl,
    cmdbuf: ^VK_Command_Buffer_Impl,
    texture_transitions: []Texture_State_Transition,
    buffer_transitions: []Buffer_State_Transition,
    loc := #caller_location,
) {
    // Nothing to encode; leave the command buffer alone.
    if len(texture_transitions) == 0 && len(buffer_transitions) == 0 {
        return
    }

    // Scratch lives on the command buffer: no per-frame allocation.
    image_barriers := &cmdbuf.image_barriers
    buffer_barriers := &cmdbuf.buffer_barriers
    // Any barrier whose access masks intersect these bits belongs to pass 1.
    accel_access := vk.AccessFlags {
        .ACCELERATION_STRUCTURE_READ_KHR,
        .ACCELERATION_STRUCTURE_WRITE_KHR,
    }

    // Barriers that carry acceleration-structure access must not share a
    // `vkCmdPipelineBarrier` call with shader-stage barriers unless rayQuery
    // is enabled: the call's single dstStageMask is the union of every barrier
    // in it (VUID 06257). Emit them in a second call with their own stages.
    for pass in 0 ..< 2 {
        // Pass 0 handles ordinary barriers; pass 1 handles acceleration-
        // structure barriers.
        accel_pass := pass == 1
        // Reuse the scratch arrays for this pass.
        clear(image_barriers)
        clear(buffer_barriers)

        // Accumulate the single stage mask for this pass's pipeline barrier.
        src_stage: vk.PipelineStageFlags
        dst_stage: vk.PipelineStageFlags

        for &tr in buffer_transitions {
            // Empty source state means no earlier GPU access to order against;
            // buffers have no layout to transition either.
            if tr.from == {} {
                continue
            }

            // Resolve the public handle to the Vulkan buffer and its metadata.
            buffer_impl := vk_buffer_get_impl(tr.buffer, loc)
            // Optional shader stages depend on enabled device features.
            ray_tracing := vk_state_has_ray_tracing_pipelines(device_impl)
            mesh_shader := vk_state_has_mesh_shader(device_impl)
            // Translate source and destination uses into stage/access parts.
            src_part, src_access :=
                vk_conv_buffer_uses_to_barrier(
                    tr.from, device_impl.queue_flags, ray_tracing, mesh_shader)
            dst_part, dst_access :=
                vk_conv_buffer_uses_to_barrier(
                    tr.to, device_impl.queue_flags, ray_tracing, mesh_shader)

            // Acceleration-structure barriers are split into their own call.
            is_accel := (src_access | dst_access) & accel_access != {}
            if is_accel != accel_pass {
                continue
            }
            // Drop unchanged ordered read-only states; everything else, including
            // same-state writes and clear/copy pairs, needs a real barrier.
            if buffer_uses_skip_transition(tr.from, tr.to, VK_BUFFER_ORDERED_USES_MASK) {
                continue
            }

            // Vulkan rejects empty stage masks; anchor a missing side at the
            // top or bottom of the pipe.
            if src_part == {} {
                src_part = {.TOP_OF_PIPE}
            }
            if dst_part == {} {
                dst_part = {.BOTTOM_OF_PIPE}
            }
            // Fold this barrier's stages into the call-wide masks.
            src_stage |= src_part
            dst_stage |= dst_part

            // The tracker has one state per buffer, so every buffer transition
            // covers the whole buffer. Queue-family transfers are not tracked.
            append(buffer_barriers, vk.BufferMemoryBarrier {
                sType               = .BUFFER_MEMORY_BARRIER,
                srcAccessMask       = src_access,
                dstAccessMask       = dst_access,
                srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
                dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
                buffer              = buffer_impl.vk_buffer,
                offset              = 0,
                size                = vk.DeviceSize(vk.WHOLE_SIZE),
            })
        }

        // Textures never carry acceleration-structure access, so they all go
        // into pass 0.
        if !accel_pass {
            for &tr in texture_transitions {
                // Skip empty or unknown source states; neither describes a
                // real layout/access to barrier from.
                if tr.from == {} || tr.from == TEXTURE_USES_UNKNOWN {
                    continue
                }
                // Ordered read-only uses with the same state need no barrier. Same-state
                // writes (storage, color target, copy destination) and layout-changing
                // transitions still do. The helper also ignores which read-only
                // aspect is sampled: sampling depth and sampling stencil are the
                // same layout and access.
                if texture_uses_skip_transition_ignoring_aspect(
                    tr.from, VK_TEXTURE_ORDERED_USES_MASK, tr.to) {
                    continue
                }

                // Resolve the public handle to the Vulkan image and metadata.
                texture_impl := vk_texture_get_impl(tr.texture, loc)

                // An acquired swapchain image may still be UNDEFINED (first use after
                // creation) or PRESENT. Vulkan allows oldLayout = UNDEFINED in both
                // cases, while claiming PRESENT against an undefined image is invalid.
                from_state := tr.from
                if texture_impl.is_swapchain && from_state == TEXTURE_USES_PRESENT {
                    from_state = TEXTURE_USES_UNINITIALIZED
                }

                // Map the tracker states to Vulkan layouts. Both are concrete
                // layouts, never the `.ATTACHMENT_OPTIMAL` shorthand.
                old_layout := vk_conv_texture_uses_to_image_layout(from_state)
                new_layout := vk_conv_texture_uses_to_image_layout(tr.to)

                // Stage and access masks come from the semantic uses, not from the
                // layouts: two uses can share a layout and still need a memory barrier
                // (storage writes in GENERAL, consecutive color-target passes, clear
                // then copy in TRANSFER_DST, ...). The tracker already filtered ordered
                // read-only transitions, so every transition here is a real dependency.
                ray_tracing := vk_state_has_ray_tracing_pipelines(device_impl)
                mesh_shader := vk_state_has_mesh_shader(device_impl)
                tr_src_stage :=
                    vk_stage_for_texture_uses(
                        from_state, device_impl.queue_flags, ray_tracing, mesh_shader)
                tr_dst_stage :=
                    vk_stage_for_texture_uses(
                        tr.to, device_impl.queue_flags, ray_tracing, mesh_shader)
                // Access masks use the same from/to states, with the swapchain
                // `Present` source already rewritten to `Uninitialized`.
                src_access := vk_access_for_texture_uses(from_state)
                dst_access := vk_access_for_texture_uses(tr.to)

                is_depth_resolve_attachment :=
                    vk_image_usage_flags_is_depth_attachment(texture_impl.vk_usage_flags) &&
                    texture_impl.is_resolve_attachment
                if is_depth_resolve_attachment {
                    // Depth resolve attachments need color-attachment ordering on
                    // both sides, same as the direct barrier helpers.
                    tr_src_stage |= {.COLOR_ATTACHMENT_OUTPUT}
                    tr_dst_stage |= {.COLOR_ATTACHMENT_OUTPUT}
                    src_access |= {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE}
                    dst_access |= {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE}
                }

                // Fold this barrier's stages into the call-wide masks.
                src_stage |= tr_src_stage
                dst_stage |= tr_dst_stage

                // One barrier for this mip/layer range. `.All` is resolved
                // through the texture format so depth/stencil images get the
                // right aspect mask.
                append(image_barriers, vk.ImageMemoryBarrier {
                    sType               = .IMAGE_MEMORY_BARRIER,
                    srcAccessMask       = src_access,
                    dstAccessMask       = dst_access,
                    oldLayout           = old_layout,
                    newLayout           = new_layout,
                    // No queue-family ownership transfer: the barrier runs on
                    // the queue that recorded this command buffer.
                    srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
                    dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
                    image               = texture_impl.vk_image,
                    subresourceRange    = {
                        aspectMask     = vk_conv_to_image_aspect_flags(.All, texture_impl.format),
                        baseMipLevel   = tr.selector.mip_start,
                        levelCount     = tr.selector.mip_count,
                        baseArrayLayer = tr.selector.layer_start,
                        layerCount     = tr.selector.layer_count,
                    },
                })
            }
        }

        // Skip a pass that collected nothing, typically the acceleration pass
        // when the frame has no acceleration-structure work.
        if len(image_barriers^) == 0 && len(buffer_barriers^) == 0 {
            continue
        }

        // A pipeline barrier must have non-empty stage masks.
        if src_stage == {} {
            src_stage = {.TOP_OF_PIPE}
        }
        if dst_stage == {} {
            dst_stage = {.BOTTOM_OF_PIPE}
        }

        // Prepare the buffer/image counts and data pointers for the call.
        // Empty lists pass nil pointers instead of relying on the data
        // pointer of an empty slice.
        buffer_count := u32(len(buffer_barriers^))
        image_count := u32(len(image_barriers^))
        buffer_barriers_ptr: [^]vk.BufferMemoryBarrier =
            buffer_count > 0 ? raw_data(buffer_barriers^[:]) : nil
        image_barriers_ptr: [^]vk.ImageMemoryBarrier =
            image_count > 0 ? raw_data(image_barriers^[:]) : nil

        // Count the Vulkan call, not the individual barriers; tests read
        // `barrier_calls` to check batching and barrier elision.
        intr.atomic_add(&device_impl.barrier_calls, 1)
        device_impl.fp.CmdPipelineBarrier(
            // Record into the buffer currently open for this recording.
            commandBuffer            = cmdbuf.current_cmdbuf,
            // Call-wide stage masks cover every barrier; access masks stay
            // per barrier in the structs below.
            srcStageMask             = src_stage,
            dstStageMask             = dst_stage,
            // No dependency flags: default global dependency scope.
            dependencyFlags          = {},
            // No global memory barriers, only the buffer/image barriers below.
            memoryBarrierCount       = 0,
            pMemoryBarriers          = nil,
            bufferMemoryBarrierCount = buffer_count,
            pBufferMemoryBarriers    = buffer_barriers_ptr,
            imageMemoryBarrierCount  = image_count,
            pImageMemoryBarriers     = image_barriers_ptr,
        )
    }
}

/*
Records one buffer memory barrier on a range of a raw Vulkan buffer.

This is the direct counterpart to `vk_encode_barriers`: it takes `Buffer_Uses`
states instead of a tracker transition, always records a barrier (there is no
skip check) and writes it straight into `command_buffer`. Callers use it when
they know the exact dependency they need, such as a buffer transition on the
immediate path or the host read barrier before mapping.

Inputs:

- `device`: Device impl supplying queue flags, features and the barrier counter.
- `command_buffer`: Raw command buffer to record into.
- `buffer`: Vulkan buffer handle to barrier.
- `state_from`: Uses on the source side of the dependency.
- `state_to`: Uses on the destination side.
- `offset`: Range start in bytes; defaults to `0`.
- `size`: Range length in bytes; defaults to `WHOLE_SIZE`.
- `loc`: Caller location kept for the helper signature.

Note:

- Both queue-family indices are ignored: the backend does not perform
  queue-family ownership transfers here.
*/
@(private)
vk_command_buffer_barrier :: proc "contextless" (
    device: ^VK_Device_Impl,
    command_buffer: vk.CommandBuffer,
    buffer: vk.Buffer,
    state_from: Buffer_Uses,
    state_to: Buffer_Uses,
    offset: vk.DeviceSize = 0,
    size: vk.DeviceSize = vk.DeviceSize(WHOLE_SIZE),
    loc := #caller_location,
) {
    // Optional shader stages depend on enabled device features.
    ray_tracing := vk_state_has_ray_tracing_pipelines(device)
    mesh_shader := vk_state_has_mesh_shader(device)
    // Convert each side's semantic uses into stage/access masks.
    src_stage, src_access :=
        vk_conv_buffer_uses_to_barrier(state_from, device.queue_flags, ray_tracing, mesh_shader)
    dst_stage, dst_access :=
        vk_conv_buffer_uses_to_barrier(state_to, device.queue_flags, ray_tracing, mesh_shader)

    // Note: this is done so that we never end up with empty stage flags
    if src_stage == {} {
        src_stage = {.TOP_OF_PIPE}
    }
    if dst_stage == {} {
        dst_stage = {.BOTTOM_OF_PIPE}
    }

    // One barrier for the requested slice of the buffer; both queue-family
    // indices stay ignored because there is no ownership transfer.
    barrier := vk.BufferMemoryBarrier {
        sType               = .BUFFER_MEMORY_BARRIER,
        srcAccessMask       = src_access,
        dstAccessMask       = dst_access,
        srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
        buffer              = buffer,
        offset              = offset,
        size                = size,
    }

    // Diagnostic count shared by all barrier helpers in this file.
    intr.atomic_add(&device.barrier_calls, 1)
    // One buffer barrier and no global memory or image barriers.
    device.fp.CmdPipelineBarrier(
        commandBuffer            = command_buffer,
        srcStageMask             = src_stage,
        dstStageMask             = dst_stage,
        // No dependency flags: default global dependency scope.
        dependencyFlags          = {},
        memoryBarrierCount       = 0,
        pMemoryBarriers          = nil,
        bufferMemoryBarrierCount = 1,
        pBufferMemoryBarriers    = &barrier,
        imageMemoryBarrierCount  = 0,
        pImageMemoryBarriers     = nil,
    )
}
