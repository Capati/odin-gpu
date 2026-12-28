#+build !js
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan render-pass resources and caches.

This file builds cached `VkRenderPass` objects from attachment/load-store keys,
caches framebuffers per command-buffer slot, and owns the render-pass handle
implementation used while recording. Pass creation is shared across cached
keys; framebuffer entries expire across command-buffer resets and are destroyed
through the device deferred-deletion queue.
*/

/*
Attachment view entry in a framebuffer-cache key.

Pairs the public texture view with the depth slice used when the view covers a
layered attachment.
*/
VK_Framebuffer_Cache_Texture_View :: struct {
    // Public texture view bound as the attachment.
    texture_view: Texture_View,
    // Depth slice selected when the view spans a layered attachment.
    depth_slice:  u32,
}

/*
Key identifying a cached framebuffer for one render pass and command buffer.

The key records the pass, extent, attachment count and ordered attachment views
plus depth slices so matching framebuffers can be reused across passes.
*/
VK_Framebuffer_Key :: struct {
    // Native render pass the framebuffer is created for.
    render_pass:      vk.RenderPass,
    // Framebuffer width in pixels.
    width:            u32,
    // Framebuffer height in pixels.
    height:           u32,
    // Number of populated attachment slots.
    attachment_count: u32,
    // Ordered attachment views and depth slices.
    texture_views:    [MAX_ATTACHMENT_COUNT]VK_Framebuffer_Cache_Texture_View,
}

/*
Maximum number of framebuffer entries kept in one command-buffer cache after a
reset.
*/
VK_FRAMEBUFFER_CACHE_RETENTION_LIMIT :: 32
/*
Number of command-buffer resets a cached framebuffer may stay unused before it
is evicted.
*/
VK_FRAMEBUFFER_CACHE_MAX_IDLE_RESETS :: 8

/*
Cached framebuffer entry for one `VK_Framebuffer_Key`.

Carries the cache key inline, the native framebuffer and attachment image views,
and the idle-reset counter used for reset retention.
*/
VK_Framebuffer_Cache :: struct {
    // Cache key describing the render pass, extent and attachments.
    using key:      VK_Framebuffer_Key,
    // Native framebuffer created from the key.
    vk_framebuffer: vk.Framebuffer,
    // Native image views passed to framebuffer creation.
    attachments:    [MAX_ATTACHMENT_COUNT]vk.ImageView,
    // Command-buffer resets since a render pass last used this framebuffer.
    idle_resets:    u8,
}

/*
Map of framebuffer-cache keys to cached framebuffers.

Stored per command-buffer slot and guarded by `VK_Device_Impl.framebuffer_cache_mtx`.
*/
VK_Framebuffer_Cache_Map :: map[VK_Framebuffer_Key]VK_Framebuffer_Cache

/*
Returns the depth/stencil aspects an attachment view selects.

Inputs:

- `view_impl`: Texture view whose format and aspect selector are inspected.

Returns:

- The selected depth/stencil aspects of the view; empty for plane views or
  non-depth/stencil formats.

Note:

- Combined depth/stencil textures expose both aspects for an `.All` view, while
  aspect-specific views narrow the set to just depth or just stencil.
- The tracker and render-pass key use this to avoid touching the unselected
  aspect.
*/
vk_texture_view_depth_stencil_aspects :: proc(
    view_impl: ^VK_Texture_View_Impl,
) -> Format_Aspects {
    // Narrow the format's depth/stencil aspects to the view selector.
    format_aspects := texture_format_aspects_from(view_impl.format) & {.Depth, .Stencil}
    switch view_impl.aspect {
    case .All:
        return format_aspects
    case .Depth_Only:
        return format_aspects & {.Depth}
    case .Stencil_Only:
        return format_aspects & {.Stencil}
    case .Plane0, .Plane1, .Plane2:
        return {}
    }
    return {}
}

/*
Decides whether one cached framebuffer survives a command-buffer reset.

Inputs:

- `entry`: Cache entry whose idle-reset counter is updated.
- `retained`: Running count of entries retained for this reset.

Returns:

- `true` when the entry is kept and both counters are advanced; `false` when
  the entry is too idle or the retention limit is reached.

Note:

- Private file helper.
*/
vk_framebuffer_cache_entry_retain_after_reset :: proc(
    entry: ^VK_Framebuffer_Cache,
    retained: ^u32,
) -> bool {
    // Expire entries idle too long or beyond the retention budget.
    if entry.idle_resets >= VK_FRAMEBUFFER_CACHE_MAX_IDLE_RESETS ||
       retained^ >= VK_FRAMEBUFFER_CACHE_RETENTION_LIMIT {
        return false
    }
    // Age and retain this entry.
    entry.idle_resets += 1
    retained^ += 1
    return true
}

/*
Applies reset retention to one command-buffer framebuffer cache.

Inputs:

- `cache`: Cache map to prune.
- `evicted_keys`: Output list receiving keys removed from `cache`.
- `evicted_framebuffers`: Output list receiving handles to destroy.

Note:

- Clears both output lists before scanning; evicted keys are removed from the
  map after iteration, leaving destruction to the caller.
- Private file helper.
*/
vk_framebuffer_cache_retain_after_reset :: proc(
    cache: ^VK_Framebuffer_Cache_Map,
    evicted_keys: ^[dynamic]VK_Framebuffer_Key,
    evicted_framebuffers: ^[dynamic]vk.Framebuffer,
) {
    retained: u32
    // Reset output lists and classify each cached entry.
    clear(evicted_keys)
    clear(evicted_framebuffers)
    for key, &entry in cache {
        if !vk_framebuffer_cache_entry_retain_after_reset(&entry, &retained) {
            append(evicted_keys, key)
            append(evicted_framebuffers, entry.vk_framebuffer)
        }
    }
    // Delete evicted keys after iteration so the map is not mutated while walked.
    for key in evicted_keys {
        delete_key(cache, key)
    }
}

/*
Sets the extent stored in a framebuffer-cache query.

Inputs:

- `query`: Cache entry being assembled.
- `width`: Framebuffer width.
- `height`: Framebuffer height.
*/
vk_framebuffer_query_set_extent :: proc(query: ^VK_Framebuffer_Cache, width: u32, height: u32) {
    // Store extent on the query key.
    query.width = width
    query.height = height
}

/*
Appends one attachment to a framebuffer-cache query.

Inputs:

- `query`: Cache entry being assembled.
- `texture_view`: Attachment texture view key.
- `image_view`: Native image view for the framebuffer.
- `depth_slice`: Depth slice used for layered attachment views.

Note:

- The caller must not exceed `MAX_ATTACHMENT_COUNT`.
*/
vk_framebuffer_query_add_attachment :: proc(
    query: ^VK_Framebuffer_Cache,
    texture_view: Texture_View,
    image_view: vk.ImageView,
    depth_slice: u32 = 0,
) {
    // Append the key view and native image view at the current slot.
    idx := query.attachment_count
    query.texture_views[idx] = VK_Framebuffer_Cache_Texture_View {
        texture_view = texture_view,
        depth_slice  = depth_slice,
    }
    query.attachments[idx] = image_view
    query.attachment_count += 1
}

/*
Description of one render-pass attachment in the render-pass cache key.

The format, initial/subpass layout, final layout and load/store operations
determine which native `VkRenderPass` can satisfy the attachment.
*/
VK_Attachment_Key :: struct {
    // Vulkan format of the attachment.
    format:       vk.Format,
    // Layout the attachment is in when the pass begins. The tracker-driven
    // barriers emitted before `CmdBeginRenderPass` have already moved the
    // image here, and it is also the subpass layout.
    layout:       vk.ImageLayout,
    // Layout the attachment is transitioned to by the render pass itself.
    // Differs from `layout` for swapchain images, which end in `.PRESENT_SRC`
    // so no separate post-pass barrier is needed.
    final_layout: vk.ImageLayout,
    // Load operation applied at attachment load time.
    load_op:      Load_Op,
    // Store operation applied when the pass ends.
    store_op:     Store_Op,
}

/*
Cache key for one color attachment, including its optional resolve target.
*/
VK_Color_Attachment_Key :: struct {
    // Base attachment key for the color target.
    using base: VK_Attachment_Key,
    // Resolve target key, with `.UNDEFINED` format when no resolve is used.
    resolve:    VK_Attachment_Key,
}

/*
Cache key for the depth/stencil attachment, including stencil load/store ops.
*/
VK_Depth_Stencil_Attachment_Key :: struct {
    // Base attachment key for the depth/stencil target.
    using base:       VK_Attachment_Key,
    // Load operation for the stencil aspect.
    stencil_load_op:  Load_Op,
    // Store operation for the stencil aspect.
    stencil_store_op: Store_Op,
}

/*
Cache key for a native Vulkan render pass.

Holds color attachment keys, depth/stencil key, sample count, multiview mask and
read-only aspect flags so equivalent passes share one `VkRenderPass`.
*/
VK_Render_Pass_Key :: struct {
    // Ordered color attachment keys; `.UNDEFINED` formats mark holes.
    colors:            [MAX_COLOR_ATTACHMENTS]VK_Color_Attachment_Key,
    // Depth/stencil attachment key, empty when format is `.UNDEFINED`.
    depth_stencil:     VK_Depth_Stencil_Attachment_Key,
    // Multisample count used by all attachments.
    sample_count:      u32,
    // Multiview view mask, or zero for non-multiview passes.
    multiview_mask:    u32,
    // Whether the depth aspect is read-only.
    depth_read_only:   bool,
    // Whether the stencil aspect is read-only.
    stencil_read_only: bool,
}

/*
Maximum number of native render passes retained in the device cache.
*/
VK_RENDER_PASS_CACHE_MAX  :: 64
/*
Number of recent render-pass cache entries checked before the full map.
*/
VK_RENDER_PASS_RECENT_MAX :: 4

/*
Recent-cache entry for one render-pass key.

Stores a cheap signature, the full key and the cached native render pass so
repeated passes avoid hashing the full key.
*/
VK_Render_Pass_Recent :: struct {
    // Whether this recent-cache slot is populated.
    used:        bool,
    // Cheap signature used to reject non-matching keys.
    signature:   u64,
    // Full render-pass key for authoritative comparison.
    key:         VK_Render_Pass_Key,
    // Cached native render pass for `key`.
    render_pass: vk.RenderPass,
}

/*
Computes a cheap pre-filter signature for a render-pass key.

Inputs:

- `key`: Render-pass cache key to summarize.

Returns:

- A 64-bit signature mixing sample count, color count, first color format,
  depth/stencil format and multiview mask.

Note:

- Rejects almost every miss before hashing the 360-byte key; full key
  comparison remains authoritative.
*/
vk_render_pass_key_signature :: proc(key: ^VK_Render_Pass_Key) -> u64 {
    // Count populated color slots until the first hole.
    color_count := u32(0)
    for color in key.colors {
        if color.base.format == .UNDEFINED {
            break
        }
        color_count += 1
    }
    signature :=
        u64(key.sample_count) |
        (u64(color_count) << 32) |
        (u64(u32(key.colors[0].base.format)) << 40) |
        (u64(u32(key.depth_stencil.format)) << 48)
    // Mixing the mask keeps default vs multiview keys from colliding in the
    // signature pre-filter; the full key comparison stays authoritative.
    signature ~= u64(key.multiview_mask) * 0x9E37_79B9_7F4A_7C15
    return signature
}

/*
Removes a render pass from the MRU order list.

Inputs:

- `order`: Fixed-size MRU handle array.
- `count`: Current number of populated entries; decremented on removal.
- `render_pass`: Handle to remove.

Note:

- Shifts later entries down and stops at the first match; a missing handle is a
  no-op.
*/
vk_render_pass_order_remove :: proc(
    order: ^[VK_RENDER_PASS_CACHE_MAX]vk.RenderPass,
    count: ^u32,
    render_pass: vk.RenderPass,
) {
    // Shift later entries down over the matching handle.
    for i in 0 ..< int(count^) {
        if order[i] != render_pass {
            continue
        }
        for j in i ..< int(count^) - 1 {
            order[j] = order[j + 1]
        }
        count^ -= 1
        return
    }
}

/*
Handle identifying a render pass in the device table.

The handle is distinct from other handle-map keys so it cannot be confused with
another Vulkan resource.
*/
VK_Render_Pass_Handle :: distinct hm.Handle64

/*
Recorded state for one open Vulkan render pass.

The base holds shared pass fields; the rest caches recording-time encoder,
pipeline, layout, bind-group, vertex, index, query and attachment state while
the pass is open. Passes are created per begin call and removed on release.
*/
VK_Render_Pass_Impl :: struct {
    // Shared pass fields: device, allocator, encoder, flags and refcount.
    using base: _Render_Pass_Impl,
    // Key of this pass in the device's render pass table.
    handle:     VK_Render_Pass_Handle,

    // Recording-time caches. Valid only while this pass is open; the base
    // handle fields remain the source of truth across submit or device loss.
    // The device impl is a plain pointer cast (`vk_device_get_impl`), so it is
    // not cached here: doing so would make the pass and device types depend on
    // each other through the device's pass handle map.
    // Encoder that owns the cached command buffer.
    cached_encoder: ^VK_Command_Encoder_Impl,
    // Command-buffer implementation recording the open pass.
    cached_cmdbuf:  ^VK_Command_Buffer_Impl,

    // Direct-recording state.
    // Currently bound render pipeline, or `{}` before the first bind.
    active_pipeline:        Render_Pipeline,
    // Resolved impl of `active_pipeline`, cached on pipeline bind so the draw
    // paths do not pay the handle-map probe (a mutex-protected map lookup) per
    // draw. The pass impl is created fresh per `begin_render_pass`, so the
    // pointer starts nil every pass, and the pass's tracker holds a reference
    // for as long as the pass can run, so the impl outlives the cache.
    active_pipeline_impl:   ^VK_Render_Pipeline_Impl,
    // Layout of `active_pipeline`, cached so the per-draw bind-group flush does
    // not resolve the pipeline impl again.
    active_layout:          Pipeline_Layout,
    // Resolved impl of `active_layout`, cached on pipeline bind for the same
    // reason as `active_pipeline_impl`: the draw-time bind-group validation and
    // the bind flush need the layout's children and slot mask, and resolving
    // the handle map per draw costs a shared-mutex probe. Read only while this
    // pass records, like the other recording-time caches above.
    active_layout_impl:     ^VK_Pipeline_Layout_Impl,
    // Set when the bound groups or pipeline layout changed since the last draw;
    // draw paths revalidate only while set (see vk_pipeline_bind_groups_validate).
    bind_groups_dirty:      bool,
    // Buffer handle currently bound as the index buffer.
    index_buffer:           Buffer,
    // Format of the bound index buffer.
    index_format:           Index_Format,
    // Resolved byte size of the bound index buffer range.
    index_buffer_size:      u64,
    // Offset of the current index binding, kept so a rebind of identical values can
    // be skipped (`vk_render_pass_set_index_buffer`).
    index_buffer_offset:    u64,
    // Whether an index buffer is currently bound.
    has_index_buffer:       bool,
    // Which vertex buffer slots have been bound.
    vertex_slots:           [MAX_VERTEX_BUFFERS]bool,
    // Byte offset of each bound vertex buffer slot.
    vertex_offsets:         [MAX_VERTEX_BUFFERS]u64,
    // Resolved byte size of each bound vertex buffer slot.
    vertex_sizes:           [MAX_VERTEX_BUFFERS]u64,
    // Vulkan handles are emitted lazily, one `CmdBindVertexBuffers` per
    // contiguous dirty run before the next draw, so per-slot WebGPU calls do
    // not each become a driver call.
    // Native Vulkan buffer handles for each vertex slot.
    vertex_buffers:         [MAX_VERTEX_BUFFERS]vk.Buffer,
    // Bitmask of vertex slots whose native handle must be bound lazily.
    vertex_dirty_mask:      u32,
    // Bind group slot assignments for the active pipeline layout.
    bind_group_slots:       [MAX_BIND_GROUPS]VK_Bind_Group_Slot,
    // Bitmask of bind group slots with an assigned group.
    bind_group_assigned_mask: u32,
    // Bitmask of vertex buffer slots with a bound buffer.
    vertex_bound_mask:        u32,
    // Whether the occupied bind group plus vertex buffer slots exceed the
    // device limit; recomputed whenever either slot mask changes.
    slot_limit_exceeded:      bool,
    // Set only while `execute_bundles` replays a bundle. The bundle's commands
    // were validated and its resource usage tallied when it was encoded, and the
    // whole tally is merged into the pass once before the replay, so the replayed
    // setters skip re-validating offsets and re-merging usage. Without this a
    // bundle pays validation twice and is slower than recording directly.
    replaying_bundle:       bool,
    // Timestamp-write configuration captured at pass begin.
    timestamp_writes:       Render_Pass_Timestamp_Writes,
    // Query set bound for the active occlusion query, or `{}`.
    occlusion_query_set:    Query_Set,
    // The depth/stencil attachment and the aspects the pass writes, kept so a
    // sampled/storage group bound to the same subresource can be checked per
    // aspect (the generic usage scope does not carry a view's aspect).
    // Depth/stencil texture handle bound to the pass.
    depth_texture:          Texture,
    // Subresource selector for the depth/stencil attachment.
    depth_selector:         Texture_Selector,
    // Uses the pass performs on the depth/stencil attachment.
    depth_uses:             Texture_Uses,
    // Only one query may be active at a time. WebGPU's render pass encoder has a
    // single `occlusionQueryActive` flag (the CTS nested-begin tests reject a
    // second active query), and pipeline-statistics queries share that slot here.
    // Query set of the currently active query, or `{}` when none is active.
    active_query_set:       Query_Set,
    // Index of the currently active query inside `active_query_set`.
    active_query_index:     u32,
    // Distinct query slots used by this pass and reset at pass end.
    used_queries:           [32]Query_Set_Write,
    // Number of populated entries in `used_queries`.
    used_query_count:       u32,
    // Swapchain textures that need present signaling after the pass.
    present_textures:       [MAX_ATTACHMENT_COUNT]Texture,
    // Number of populated entries in `present_textures`.
    present_count:          u32,
    // What each color attachment's load/store ops were, kept so `render_pass_end`
    // can record the memory-initialisation actions the pass implies: a store
    // defines the range, a discard makes it undefined again.
    // Per-color attachment load/store descriptions.
    color_attachments:      [MAX_ATTACHMENT_COUNT]Render_Pass_Color_Attachment,
    // Number of populated entries in `color_attachments`.
    color_count:            u32,
    // The load/store ops of each depth/stencil aspect the attachment view
    // selects, resolved at begin time. An undefined load means the view does
    // not select that aspect. Read-only aspects load as `.Load` and have an
    // undefined store, so they request initialization without discarding their
    // contents.
    // Load operation selected for the depth aspect at begin time.
    depth_load_op:          Load_Op,
    // Store operation selected for the depth aspect at begin time.
    depth_store_op:         Store_Op,
    // Load operation selected for the stencil aspect at begin time.
    stencil_load_op:        Load_Op,
    // Store operation selected for the stencil aspect at begin time.
    stencil_store_op:       Store_Op,
    // Render pass width encoded at begin time.
    width:                  u32,
    // Render pass height encoded at begin time.
    height:                 u32,
    // Number of debug groups pushed and not yet popped.
    debug_group_depth:      u32,
    // A tombstone for a refused `begin_render_pass`: ending it reports misuse
    // and poisons the encoder, but it records nothing.
    is_invalid:             bool,
    // Surfaces discarded earlier in this command buffer and read by this pass;
    // their repair clears are emitted into the transit buffer at pass end.
    pending_discard_fixups: [dynamic]Texture_Discard,
}

/*
Maximum number of distinct query slots tracked for reset in one render pass.
*/
VK_RENDER_PASS_MAX_QUERY_USES :: 32

/*
Records one query slot in the pass's reset list.

Inputs:

- `impl`: Render pass whose used-query list is updated.
- `query_set`: Query set used by the query; `{}` is ignored as a no-op.
- `query_index`: Query index inside `query_set`.

Returns:

- `true` when the slot was added or was already present.
- `false` when the fixed list is full and a validation error was reported.

Note:

- Duplicate slots are accepted without adding another entry.
- The fixed list keeps bypass callers from overflowing.
*/
vk_render_pass_track_query_use :: proc(
    impl: ^VK_Render_Pass_Impl,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) -> (
    ok: bool,
) {
    // Empty query sets are not tracked.
    if query_set == {} {
        return true
    }
    // Duplicate slots still report success without growing the list.
    for i in 0 ..< impl.used_query_count {
        use := impl.used_queries[i]
        if use.query_set == query_set && use.index == query_index {
            return true
        }
    }
    if impl.used_query_count >= VK_RENDER_PASS_MAX_QUERY_USES {
        gpu_report_validation_error(
            impl.device,
            "too many query uses in one render pass",
            loc,
        )
        return false
    }
    // Append a new slot and advance the populated count.
    impl.used_queries[impl.used_query_count] = Query_Set_Write {
        query_set = query_set,
        index     = query_index,
    }
    impl.used_query_count += 1
    return true
}

/*
Computes the multiview mask used by a render pass descriptor.

Inputs:

- `desc`: Resolved render-pass descriptor.

Returns:

- The effective multiview view mask, or `0` when the pass is single-layer.

Note:

- An explicit non-zero `multiview_mask` wins; otherwise a multi-layer color or
  depth/stencil attachment implies the contiguous layer mask.
- Layer counts of 32 or more produce all bits set.
*/
vk_render_pass_effective_multiview_mask :: proc(
    desc: ^_Render_Pass_Descriptor_Impl,
    loc := #caller_location,
) -> u32 {
    // An explicit non-zero mask wins over attachment inference.
    if mask, has_mask := desc.multiview_mask.?; has_mask && mask != 0 {
        return mask
    }
    // Otherwise infer the layer count from the first multi-layer view.
    layers: u32 = 1
    for color in desc.color_attachments {
        view_impl := vk_texture_view_get_impl(color.view, loc)
        if view_impl.selector.layer_count > 1 {
            layers = view_impl.selector.layer_count
            break
        }
    }
    if layers == 1 {
        if ds, has_ds := desc.depth_stencil_attachment.?; has_ds {
            view_impl := vk_texture_view_get_impl(ds.view, loc)
            if view_impl.selector.layer_count > 1 {
                layers = view_impl.selector.layer_count
            }
        }
    }
    // Single-layer passes are not multiview; cap wide masks to all bits.
    if layers < 2 {
        return 0
    }
    if layers >= 32 {
        return ~u32(0)
    }
    return (u32(1) << layers) - 1
}

/*
Creates a native Vulkan render pass for `key`.

Inputs:

- `device_impl`: Device that will own the render pass.
- `key`: Attachment, resolve, depth/stencil and multiview cache key.

Returns:

- The created `vk.RenderPass` handle.

Note:

- Holes in the color/resolve lists become `ATTACHMENT_UNUSED` references with
  `.UNDEFINED` layout.
- Read-only depth/stencil aspects use `STORE_OP_NONE` when supported, otherwise
  fall back to `STORE`.
- Multiview keys chain a `RenderPassMultiviewCreateInfo` using the same mask for
  view and correlation masks.
- Creation failure is fatal through `vk_check`.
*/
vk_create_render_pass :: proc(
    device_impl: ^VK_Device_Impl,
    key: ^VK_Render_Pass_Key,
    loc := #caller_location,
) -> vk.RenderPass {
    attachments: [dynamic; MAX_ATTACHMENT_COUNT]vk.AttachmentDescription
    refs_color: [dynamic; MAX_COLOR_ATTACHMENTS]vk.AttachmentReference
    refs_resolve: [dynamic; MAX_COLOR_ATTACHMENTS]vk.AttachmentReference

    ref_depth: vk.AttachmentReference
    has_depth: bool
    has_resolve: bool

    samples := vk_conv_to_sample_count_flags(key.sample_count)

    // Used for holes in the color / resolve lists. Layout must be UNDEFINED
    // for ATTACHMENT_UNUSED references or the validation layers complain.
    unused := vk.AttachmentReference {
        attachment = vk.ATTACHMENT_UNUSED,
        layout     = .UNDEFINED,
    }

    // Effective color count = highest populated slot + 1.  Holes below that are
    // preserved as `unused` references so the subpass layout matches the cache
    // key exactly (i.e. we don't silently truncate on a gap).
    color_count: int
    for &color_key, i in key.colors {
        if color_key.format != .UNDEFINED {
            color_count = i + 1
        }
    }

    // Color attachments
    for i in 0 ..< color_count {
        color_key := &key.colors[i]

        if color_key.format == .UNDEFINED {
            append(&refs_color, unused)
            append(&refs_resolve, unused)
            continue
        }

        attachment_idx := u32(len(attachments))

        append(&attachments, vk.AttachmentDescription {
            format         = color_key.format,
            samples        = samples,
            loadOp         = vk_conv_to_attachment_load_op(color_key.load_op),
            storeOp        = vk_conv_to_attachment_store_op(color_key.store_op),
            stencilLoadOp  = .DONT_CARE,
            stencilStoreOp = .DONT_CARE,
            initialLayout  = color_key.layout,
            finalLayout    = color_key.final_layout,
        })

        append(&refs_color, vk.AttachmentReference {
            attachment = attachment_idx,
            layout     = color_key.layout,
        })

        // Resolve target
        if color_key.resolve.format != .UNDEFINED {
            has_resolve = true
            resolve_idx := u32(len(attachments))

            append(&attachments, vk.AttachmentDescription {
                format         = color_key.resolve.format,
                samples        = {._1},
                loadOp         = vk_conv_to_attachment_load_op(color_key.resolve.load_op),
                storeOp        = vk_conv_to_attachment_store_op(color_key.resolve.store_op),
                stencilLoadOp  = .DONT_CARE,
                stencilStoreOp = .DONT_CARE,
                initialLayout  = color_key.resolve.layout,
                finalLayout    = color_key.resolve.final_layout,
            })

            append(&refs_resolve, vk.AttachmentReference {
                attachment = resolve_idx,
                layout     = color_key.resolve.layout,
            })
        } else {
            append(&refs_resolve, unused)
        }
    }

    // Depth / stencil attachment
    if key.depth_stencil.format != .UNDEFINED {
        depth_idx := u32(len(attachments))
        has_depth = true

        depth_load_op := vk_conv_to_attachment_load_op(key.depth_stencil.load_op)
        depth_store_op := vk_conv_to_attachment_store_op(key.depth_stencil.store_op)
        stencil_load_op := vk_conv_to_attachment_load_op(key.depth_stencil.stencil_load_op)
        stencil_store_op := vk_conv_to_attachment_store_op(key.depth_stencil.stencil_store_op)

        // Read-only DS attachments must not be written to. If the device
        // advertises STORE_OP_NONE (VK_KHR_maintenance5 / Vulkan 1.3) we can
        // say so precisely; otherwise fall back to STORE the driver still
        // won't write anything because the subpass is read-only.
        store_op_for_read_only: vk.AttachmentStoreOp = .STORE
        if device_impl.caps.store_op_none {
            store_op_for_read_only = .NONE
        }

        if key.depth_read_only {depth_store_op = store_op_for_read_only}
        if key.stencil_read_only {stencil_store_op = store_op_for_read_only}

        append(&attachments, vk.AttachmentDescription {
            format         = key.depth_stencil.format,
            samples        = samples,
            loadOp         = depth_load_op,
            storeOp        = depth_store_op,
            stencilLoadOp  = stencil_load_op,
            stencilStoreOp = stencil_store_op,
            initialLayout  = key.depth_stencil.layout,
            finalLayout    = key.depth_stencil.final_layout,
        })

        ref_depth = vk.AttachmentReference {
            attachment = depth_idx,
            layout     = key.depth_stencil.layout,
        }
    }

    // Subpass
    subpass := vk.SubpassDescription {
        pipelineBindPoint       = .GRAPHICS,
        colorAttachmentCount    = u32(len(refs_color)),
        pColorAttachments       = raw_data(refs_color[:]),
        pResolveAttachments     = has_resolve ? raw_data(refs_resolve[:]) : nil,
        pDepthStencilAttachment = has_depth ? &ref_depth : nil,
    }

    // Create info
    create_info := vk.RenderPassCreateInfo {
        sType           = .RENDER_PASS_CREATE_INFO,
        attachmentCount = u32(len(attachments)),
        pAttachments    = raw_data(attachments[:]),
        subpassCount    = 1,
        pSubpasses      = &subpass,
    }

    // Multiview (VK_KHR_multiview / Vulkan 1.1 core).  viewMasks and
    // correlationMasks each get one entry per subpass; we have one subpass, and
    // we use the same mask for both.
    view_masks: u32
    multiview_info: vk.RenderPassMultiviewCreateInfo
    if key.multiview_mask != 0 {
        view_masks = key.multiview_mask

        multiview_info = vk.RenderPassMultiviewCreateInfo {
            sType                = .RENDER_PASS_MULTIVIEW_CREATE_INFO,
            subpassCount         = 1,
            pViewMasks           = &view_masks,
            correlationMaskCount = 1,
            pCorrelationMasks    = &view_masks,
        }
        create_info.pNext = &multiview_info
    }

    vk_render_pass: vk.RenderPass
    vk_check(vk.CreateRenderPass(device_impl.vk_device, &create_info, nil, &vk_render_pass))

    return vk_render_pass
}

/*
Looks up a native render pass in the device cache.

Inputs:

- `device_impl`: Device whose render-pass cache is searched.
- `key`: Render-pass cache key.

Returns:

- `cached`: Matching native render pass, or `{}` on a miss.
- `found`: `true` when a matching cached pass exists.

Note:

- Checks the small recent-cache array first, then the full cache map.
- On a hit, updates the MRU order list and recent entry under the cache lock.
*/
@(require_results)
vk_render_pass_cache_lookup :: proc(
    device_impl: ^VK_Device_Impl,
    key: ^VK_Render_Pass_Key,
) -> (
    cached: vk.RenderPass,
    found: bool,
) {
    // The recent-cache path avoids map hashing on repeated passes.
    sync.guard(&device_impl.render_pass_cache_mtx)
    signature := vk_render_pass_key_signature(key)
    for entry in device_impl.render_pass_recent {
        if !entry.used || entry.signature != signature || entry.key != key^ {
            continue
        }
        cached = entry.render_pass
        found = true
        vk_render_pass_order_remove(
            &device_impl.render_pass_cache_order,
            &device_impl.render_pass_cache_order_len,
            cached,
        )
        device_impl.render_pass_cache_order[device_impl.render_pass_cache_order_len] = cached
        device_impl.render_pass_cache_order_len += 1
        return
    }

    // Fall back to the full map and refresh both MRU and recent caches on a hit.
    cached, found = device_impl.render_pass_cache[key^]
    if found {
        vk_render_pass_order_remove(
            &device_impl.render_pass_cache_order,
            &device_impl.render_pass_cache_order_len,
            cached,
        )
        device_impl.render_pass_cache_order[device_impl.render_pass_cache_order_len] = cached
        device_impl.render_pass_cache_order_len += 1

        recent := &device_impl.render_pass_recent[device_impl.render_pass_recent_next]
        recent^ = {
            used        = true,
            signature   = signature,
            key         = key^,
            render_pass = cached,
        }
        device_impl.render_pass_recent_next =
            (device_impl.render_pass_recent_next + 1) % VK_RENDER_PASS_RECENT_MAX
    }
    return
}

/*
Inserts a newly created render pass unless another thread already won the race.

Inputs:

- `device_impl`: Device owning the render-pass cache.
- `key`: Cache key for the candidate pass.
- `candidate`: Newly created native render pass.

Returns:

- `result`: The cached pass handle to use.
- `inserted`: `true` when `candidate` was inserted; `false` when an existing
  entry won.
- `evicted`: Native pass evicted to make room, or `{}` when none was evicted.

Note:

- Inserting refreshes the recent cache and resets it when a new key is added.
- When the MRU cache is full, the oldest pass is removed from the map and
  returned for deferred destruction.
*/
@(require_results)
vk_render_pass_cache_insert_if_absent :: proc(
    device_impl: ^VK_Device_Impl,
    key: ^VK_Render_Pass_Key,
    candidate: vk.RenderPass,
) -> (
    result: vk.RenderPass,
    inserted: bool,
    evicted: vk.RenderPass,
) {
    sync.guard(&device_impl.render_pass_cache_mtx)
    // Another thread may have inserted the same key while we created a pass.
    if cached, found := device_impl.render_pass_cache[key^]; found {
        recent := &device_impl.render_pass_recent[device_impl.render_pass_recent_next]
        recent^ = {
            used        = true,
            signature   = vk_render_pass_key_signature(key),
            key         = key^,
            render_pass = cached,
        }
        device_impl.render_pass_recent_next =
            (device_impl.render_pass_recent_next + 1) % VK_RENDER_PASS_RECENT_MAX
        return cached, false, {}
    }
    // Publish the new pass and evict the oldest cached pass when full.
    device_impl.render_pass_cache[key^] = candidate
    if device_impl.render_pass_cache_order_len == VK_RENDER_PASS_CACHE_MAX {
        oldest := device_impl.render_pass_cache_order[0]
        vk_render_pass_order_remove(
            &device_impl.render_pass_cache_order,
            &device_impl.render_pass_cache_order_len,
            oldest,
        )
        // The order list only carries handles; find the key that owns the
        // evicted handle. Eviction happens at most once per new key after the
        // cache is full, so the scan is not on the per-pass path.
        evicted_key: VK_Render_Pass_Key
        has_evicted_key := false
        for old_key, old_render_pass in device_impl.render_pass_cache {
            if old_render_pass == oldest {
                evicted_key = old_key
                has_evicted_key = true
                break
            }
        }
        if has_evicted_key {
            delete_key(&device_impl.render_pass_cache, evicted_key)
            evicted = oldest
        }
    }
    // Add the candidate to the MRU list and make it the sole recent entry.
    device_impl.render_pass_cache_order[device_impl.render_pass_cache_order_len] = candidate
    device_impl.render_pass_cache_order_len += 1
    device_impl.render_pass_recent = {}
    device_impl.render_pass_recent_next = 0
    recent := &device_impl.render_pass_recent[0]
    recent^ = {
        used        = true,
        signature   = vk_render_pass_key_signature(key),
        key         = key^,
        render_pass = candidate,
    }
    device_impl.render_pass_recent_next = 1 % VK_RENDER_PASS_RECENT_MAX
    return candidate, true, evicted
}

/*
Removes every cached framebuffer for `render_pass` and collects its handle.

Inputs:

- `device_impl`: Device owning command-buffer framebuffer caches.
- `render_pass`: Native render pass whose framebuffers are removed.
- `matched`: Output list receiving removed framebuffer handles.

Note:

- Scans every submitter command-buffer slot under `framebuffer_cache_mtx`.
- Removed keys are deleted after iteration; no Vulkan destruction happens here.
*/
vk_framebuffer_cache_remove_render_pass_collect :: proc(
    device_impl: ^VK_Device_Impl,
    render_pass: vk.RenderPass,
    matched: ^[dynamic]vk.Framebuffer,
) {
    stale_keys: [dynamic]VK_Framebuffer_Key
    stale_keys.allocator = device_impl.allocator
    defer delete(stale_keys)

    // Scan every submitter slot and collect framebuffers for this pass.
    sync.guard(&device_impl.framebuffer_cache_mtx)
    for &buf in device_impl.submitter.buffers {
        if len(buf.framebuffer_cache) == 0 {
            continue
        }
        clear(&stale_keys)
        for key, cache in buf.framebuffer_cache {
            if key.render_pass == render_pass {
                append(matched, cache.vk_framebuffer)
                append(&stale_keys, key)
            }
        }
        // Delete matching keys after iteration.
        for key in stale_keys {
            delete_key(&buf.framebuffer_cache, key)
        }
    }
}

/*
Removes every cached framebuffer for `render_pass` and queues destruction.

Inputs:

- `device_impl`: Device owning command-buffer framebuffer caches.
- `render_pass`: Native render pass whose framebuffers are removed.

Note:

- Collects matching framebuffers then queues each on the deferred-deletion list
  so destruction waits for active work.
*/
vk_framebuffer_cache_remove_render_pass :: proc(
    device_impl: ^VK_Device_Impl,
    render_pass: vk.RenderPass,
    loc := #caller_location,
) {
    matched: [dynamic]vk.Framebuffer
    matched.allocator = device_impl.allocator
    defer delete(matched)

    // Collect matches, then queue each handle for deferred destruction.
    vk_framebuffer_cache_remove_render_pass_collect(device_impl, render_pass, &matched)
    for framebuffer in matched {
        resource: VK_Deferred_Resource = framebuffer
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource, loc)
    }
}

/*
Removes every cached framebuffer from every command-buffer slot.

Inputs:

- `device_impl`: Device owning command-buffer framebuffer caches.
- `matched`: Output list receiving every removed framebuffer handle.

Note:

- Clears each slot's framebuffer map after collecting handles.
- Used by device teardown; destruction is left to the caller.
*/
vk_framebuffer_cache_clear_all :: proc(
    device_impl: ^VK_Device_Impl,
    matched: ^[dynamic]vk.Framebuffer,
) {
    // Collect every framebuffer and clear each slot's map.
    sync.guard(&device_impl.framebuffer_cache_mtx)
    for &buf in device_impl.submitter.buffers {
        if len(buf.framebuffer_cache) == 0 {
            continue
        }
        for _, cache in buf.framebuffer_cache {
            append(matched, cache.vk_framebuffer)
        }
        clear(&buf.framebuffer_cache)
    }
}

/*
Returns a cached render pass or creates and publishes a new one.

Inputs:

- `device_impl`: Device owning the render-pass cache.
- `key`: Render-pass cache key.

Returns:

- The native render pass handle to use.

Note:

- Cache lookup happens first; misses create the native pass outside the cache
  lock, then publish under exclusive access.
- If another thread inserted the same key, the newly created pass is destroyed.
- An evicted pass has its framebuffers removed before the pass is queued for
  deferred destruction.
*/
vk_render_pass_cache_get_or_create :: proc(
    device_impl: ^VK_Device_Impl,
    key: ^VK_Render_Pass_Key,
    loc := #caller_location,
) -> vk.RenderPass {
    if cached, found := vk_render_pass_cache_lookup(device_impl, key); found {
        return cached
    }

    // Create outside the cache lock, then publish; a race loser destroys its pass.
    created := vk_create_render_pass(device_impl, key, loc)
    result, inserted, evicted := vk_render_pass_cache_insert_if_absent(device_impl, key, created)
    if !inserted {
        device_impl.fp.DestroyRenderPass(device_impl.vk_device, created, nil)
    } else if evicted != {} {
        // Drop framebuffers for the evicted pass before deferring its destruction.
        vk_framebuffer_cache_remove_render_pass(device_impl, evicted, loc)
        resource: VK_Deferred_Resource = evicted
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
    }
    return result
}

/*
Looks up a cached framebuffer in one command-buffer slot.

Inputs:

- `device_impl`: Device owning the cache lock.
- `buf`: Command-buffer implementation whose cache is searched.
- `key`: Framebuffer cache key.

Returns:

- `cached`: Matching native framebuffer, or `{}` on a miss.
- `found`: `true` when a cached framebuffer exists.

Note:

- A hit resets the entry's `idle_resets` counter to zero.
*/
@(require_results)
vk_framebuffer_cache_lookup :: proc(
    device_impl: ^VK_Device_Impl,
    buf: ^VK_Command_Buffer_Impl,
    key: ^VK_Framebuffer_Key,
) -> (
    cached: vk.Framebuffer,
    found: bool,
) {
    // A cache hit refreshes the entry's idle-reset counter.
    sync.guard(&device_impl.framebuffer_cache_mtx)
    if entry, ok := &buf.framebuffer_cache[key^]; ok {
        entry.idle_resets = 0
        return entry.vk_framebuffer, true
    }
    return
}

/*
Inserts a newly created framebuffer unless one already exists for its key.

Inputs:

- `device_impl`: Device owning the cache lock.
- `buf`: Command-buffer implementation whose cache receives the entry.
- `candidate`: Framebuffer cache entry to insert.

Returns:

- `result`: Cached native framebuffer handle to use.
- `inserted`: `true` when `candidate` was stored; `false` when an existing entry
  won.

Note:

- The stored entry starts with `idle_resets` reset to zero.
*/
@(require_results)
vk_framebuffer_cache_insert_if_absent :: proc(
    device_impl: ^VK_Device_Impl,
    buf: ^VK_Command_Buffer_Impl,
    candidate: ^VK_Framebuffer_Cache,
) -> (
    result: vk.Framebuffer,
    inserted: bool,
) {
    // Return the existing framebuffer when another thread inserted the key first.
    sync.guard(&device_impl.framebuffer_cache_mtx)
    if cached, found := buf.framebuffer_cache[candidate.key]; found {
        return cached.vk_framebuffer, false
    }
    // Store a fresh cache entry with its idle counter reset.
    candidate.idle_resets = 0
    buf.framebuffer_cache[candidate.key] = candidate^
    return candidate.vk_framebuffer, true
}

/*
Returns a cached framebuffer or creates and publishes a new one.

Inputs:

- `device_impl`: Device owning the cache lock and Vulkan function table.
- `buf`: Command-buffer implementation receiving the cache entry.
- `query`: Framebuffer cache query populated by the caller.
- `render_pass`: Native render pass the framebuffer belongs to.
- `width`: Framebuffer width.
- `height`: Framebuffer height.

Returns:

- The native framebuffer handle to use.

Note:

- Lookup happens first; a hit returns without creating a Vulkan framebuffer.
- Creation always uses `layers = 1` because Vulkan requires that for multiview
  render passes.
- If another thread inserted the same key first, the newly created framebuffer
  is destroyed and the cached handle is returned.
*/
vk_framebuffer_cache_get_or_create :: proc(
    device_impl: ^VK_Device_Impl,
    buf: ^VK_Command_Buffer_Impl,
    query: ^VK_Framebuffer_Cache,
    render_pass: vk.RenderPass,
    width, height: u32,
    loc := #caller_location,
) -> vk.Framebuffer {
    query.render_pass = render_pass
    // Reuse a cached framebuffer before creating a native object.
    if cached, found := vk_framebuffer_cache_lookup(device_impl, buf, &query.key); found {
        return cached
    }

    framebuffer_info := vk.FramebufferCreateInfo {
        sType           = .FRAMEBUFFER_CREATE_INFO,
        renderPass      = render_pass,
        attachmentCount = query.attachment_count,
        pAttachments    = raw_data(query.attachments[:query.attachment_count]),
        width           = width,
        height          = height,
        // Vulkan requires layers == 1 for multiview render passes; layered
        // attachments are addressed through the subpass view mask instead.
        layers          = 1,
    }
    created: vk.Framebuffer
    vk_check(
        device_impl.fp.CreateFramebuffer(device_impl.vk_device, &framebuffer_info, nil, &created),
        loc = loc,
    )

    // Publish the new framebuffer; a race loser destroys its unused handle.
    query.vk_framebuffer = created
    result, inserted := vk_framebuffer_cache_insert_if_absent(device_impl, buf, query)
    if !inserted {
        device_impl.fp.DestroyFramebuffer(device_impl.vk_device, created, nil)
    }
    return result
}

/*
Returns the generic `_Render_Pass_Impl` portion of a render pass.

Inputs:

- `render_pass`: Render pass handle to resolve.

Returns:

- Pointer to the shared pass header.

Note:

- Panics through `vk_render_pass_get_impl` when the handle is invalid.
*/
@(require_results)
vk_render_pass_get_internal_impl :: #force_inline proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    // The shared header is embedded in the Vulkan pass implementation.
    return vk_render_pass_get_impl(render_pass, loc)
}

/*
Returns Vulkan render-pass metadata when the handle is still live.

Inputs:

- `render_pass`: Public render-pass handle.

Returns:

- Shared metadata header, or `nil` for a stale handle.
*/
@(require_results)
vk_render_pass_get_internal_impl_if_valid :: proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    // Empty and device-less handles cannot name a live pass.
    if render_pass == {} || render_pass.device == nil {
        return nil
    }
    device_impl := vk_device_get_impl(render_pass.device, loc)
    // Probe once without panicking so a retired handle reports as stale.
    impl := dhm_get_if_valid(
        &device_impl.render_passes,
        unpack_handle(VK_Render_Pass_Handle, render_pass.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Resolves a render pass handle to its Vulkan implementation.

Inputs:

- `render_pass`: Render pass handle to look up in its device table.

Returns:

- Pointer to the live `VK_Render_Pass_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
vk_render_pass_get_impl :: #force_inline proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^VK_Render_Pass_Impl {
    // Resolve through the owning device's render pass table.
    device_impl := vk_device_get_impl(render_pass.device, loc)
    return get_handle_impl(&device_impl.render_passes, render_pass.handle, loc)
}

/*
Validates an insert-debug-marker call on an open pass.

Inputs:

- `render_pass`: Pass receiving the marker.
- `marker_label`: Marker label requested by the caller.

Note:

- Debug markers are accepted but not emitted; a closed pass reports a
  validation error.
*/
vk_render_pass_insert_debug_marker :: proc(
    render_pass: Render_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    // Markers are not emitted, but calling after pass end is still an error.
    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
    }
}

/*
Pops one debug group from the pass's stack.

Inputs:

- `render_pass`: Pass whose debug group stack is popped.

Note:

- A closed pass reports a validation error.
- Popping an empty stack reports a validation error and marks the pass invalid.
*/
vk_render_pass_pop_debug_group :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    if impl.debug_group_depth == 0 {
        gpu_report_validation_error(impl.device, "debug group stack underflow", loc)
        impl.is_invalid = true
        return
    }
    // Pop one tracked debug group.
    impl.debug_group_depth -= 1
}

/*
Pushes one debug group onto the pass's stack.

Inputs:

- `render_pass`: Pass receiving the debug group.
- `group_label`: Label requested for the debug group.

Note:

- Only tracks nesting depth; no Vulkan debug marker is emitted.
- A closed pass reports a validation error and leaves the depth unchanged.
*/
vk_render_pass_push_debug_group :: proc(
    render_pass: Render_Pass,
    group_label: string,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    if !impl.is_rendering {
        gpu_report_validation_error(impl.device, "render pass has ended", loc)
        return
    }
    // Track nesting so pass end can reject an unpopped stack.
    impl.debug_group_depth += 1
}

/*
Returns the render pass's debug label.

Inputs:

- `render_pass`: Pass whose label is queried.

Returns:

- The stored label string from the device label store.
*/
vk_render_pass_get_label :: proc(render_pass: Render_Pass, loc := #caller_location) -> string {
    impl := vk_render_pass_get_impl(render_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Labels live in the device label store keyed by the pass handle.
    return vk_label_get(&device_impl.labels, .Render_Pass, pack_handle(impl.handle))
}

/*
Replaces the render pass's debug label.

Inputs:

- `render_pass`: Pass whose label is updated.
- `label`: New label text.

Note:

- The label store is updated only; a pass has no Vulkan object name.
*/
vk_render_pass_set_label :: proc(
    render_pass: Render_Pass,
    label: string,
    loc := #caller_location,
) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // A pass only produces commands; it has no Vulkan object to name.
    vk_label_set(&device_impl.labels, .Render_Pass, pack_handle(impl.handle), label)
}

/*
Increments the render pass's reference count.

Inputs:

- `render_pass`: Pass to retain.

Note:

- Balance with `vk_render_pass_release`.
*/
vk_render_pass_add_ref :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    // Retain the render pass implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a render pass.

Inputs:

- `render_pass`: Render pass handle whose reference is dropped.

Note:

- The last reference abandons any open encoder state, frees pending discard
  fixups, releases the owned command encoder and removes the label and device
  table entry.
- Releasing an open pass clears encoder rendering/encoding flags so the encoder
  cannot outlive the removed pass.
*/
vk_render_pass_release :: proc(render_pass: Render_Pass, loc := #caller_location) {
    impl := vk_render_pass_get_impl(render_pass, loc)
    if release_ref(impl, loc) {
        if impl.is_rendering {
            // Releasing an open pass abandons its encoder. Do not leave a live
            // encoder pointing at a render pass that has been removed.
            encoder_impl := vk_command_encoder_get_impl(impl.encoder, loc)
            impl.is_rendering = false
            encoder_impl.is_rendering = false
            encoder_impl.is_encoding = false
        }
        // Free pending fixups and release the encoder owned by the pass.
        delete(impl.pending_discard_fixups)
        vk_command_encoder_release(impl.encoder, loc)
        device_impl := vk_device_get_impl(impl.device, loc)
        // Retire the label and device table entry last.
        vk_label_remove(&device_impl.labels, .Render_Pass, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.render_passes, impl.handle)
    }
}
