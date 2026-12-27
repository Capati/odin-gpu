#+build !js
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan texture views: creation, validation glue and the view handle lifecycle.

A view names a subresource range, format, dimension and component swizzle on an
existing `Texture` and owns the `VkImageView` that descriptors and framebuffers
rely on. Regular views keep a reference on their parent texture. Views over
swapchain images live in a small per-image cache owned by the surface, while
the overflow path falls back to an ordinary view so callers cannot grow the
cache without bound.
*/

/*
Handle to a Vulkan texture view implementation.

The handle identifies an entry in the device's `texture_views` table and is
paired with a `Device` in the public `Texture_View`.
*/
VK_Texture_View_Handle :: distinct hm.Handle64

/*
Backend state for one `Texture_View`.

The embedded `base` carries the resolved view descriptor and the reference
count shared by every backend. The Vulkan-specific fields hold the image view
and the ownership flags that decide whether releasing the public handle
destroys the Vulkan object or just drops a caller reference to a cached
swapchain view.
*/
VK_Texture_View_Impl :: struct {
    // Shared resolved descriptor, selector and reference count.
    using base: _Texture_View_Impl,

    // Image view bound in descriptors and attached to framebuffers.
    vk_image_view:     vk.ImageView,
    // Handle that indexes the device's texture-view table.
    handle:            VK_Texture_View_Handle,
    // True when the surface owns the image view and removes it with the swapchain.
    is_owning_vk_view: bool,
    // True for views over swapchain images, including cache overflow views.
    is_swapchain:      bool,
}

/*
Resolves `texture_view` to its Vulkan implementation.

Panics for a zero handle, an invalid device or a handle that is no longer live.
Callers that expect stale handles should use `vk_texture_view_get_if_valid`
instead.

Inputs:

- `texture_view`: Public view handle to resolve.
- `loc`: Caller location reported by the lookup assertion.

Returns:

- The live `VK_Texture_View_Impl` for `texture_view`.
*/
@(require_results)
vk_texture_view_get_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^VK_Texture_View_Impl {
    // Reject the null handle before touching the device map.
    assert_contextless(texture_view != {}, "invalid texture view", loc)
    device_impl := vk_device_get_impl(texture_view.device, loc)
    return get_handle_impl(&device_impl.texture_views, texture_view.handle, loc)
}

/*
Returns the shared `_Texture_View_Impl` portion of a view.

This is the hook wired into the generic instance dispatch, so core code can
read selectors and usage without knowing about the Vulkan-specific fields.
*/
@(require_results)
vk_texture_view_get_internal_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    return vk_texture_view_get_impl(texture_view, loc)
}

/*
Returns shared texture-view metadata when `texture_view` is live, or nil.
*/
@(require_results)
vk_texture_view_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    if texture_view == {} || texture_view.device == nil {
        return nil
    }
    device_impl := vk_device_get_impl(texture_view.device, loc)
    impl := vk_texture_view_get_if_valid(device_impl, texture_view)
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Looks up a view only when its handle is currently live.

Returns `nil` for a zero handle or an invalidated handle instead of panicking,
which is useful on validation paths that may observe a handle after its
resource was released.

Inputs:

- `device_impl`: Device owning the texture-view table.
- `texture_view`: Public view handle to probe.

Returns:

- The live implementation, or `nil` when the handle is null or stale.
*/
@(require_results)
vk_texture_view_get_if_valid :: #force_inline proc "contextless" (
    device_impl: ^VK_Device_Impl,
    texture_view: Texture_View,
) -> ^VK_Texture_View_Impl {
    if texture_view == {} {
        return nil
    }
    return dhm_get_if_valid(
        &device_impl.texture_views,
        unpack_handle(VK_Texture_View_Handle, texture_view.handle),
    )
}

/*
Creates a `vk.ImageView` for a subresource range of `self` and names it for
debugging.

The helper is shared by every view path in the backend. `num_levels` defaults
to `vk.REMAINING_MIP_LEVELS`, and a zero count is treated the same way, so the
view covers every remaining mip from `base_level`. `components` defaults to the
identity channel mapping.

Inputs:

- `self`: Texture whose Vulkan image is viewed.
- `type`: Vulkan image view type matching the resolved view dimension.
- `format`: Vulkan format for the view, already mapped from the public format.
- `aspect_mask`: Aspect bits (color, depth, stencil or plane) the view exposes.
- `base_level`: First mip level included in the view.
- `num_levels`: Number of mip levels, or zero for all remaining levels.
- `base_layer`: First array layer included in the view.
- `num_layers`: Number of array layers included in the view.
- `components`: Channel swizzle mapping; the zero value is `.IDENTITY`.
- `debug_name`: Label copied onto the Vulkan object when debug utils are on.
- `loc`: Caller location forwarded to device lookup and error reporting.

Returns:

- The created `vk.ImageView`; panics through `vk_check` on failure.
*/
vk_texture_create_image_view :: proc(
    self: ^VK_Texture_Impl,
    type: vk.ImageViewType,
    format: vk.Format,
    aspect_mask: vk.ImageAspectFlags,
    base_level: u32,
    num_levels: u32 = vk.REMAINING_MIP_LEVELS,
    base_layer: u32 = 0,
    num_layers: u32 = 1,
    components: vk.ComponentMapping = {},
    debug_name := "",
    loc := #caller_location,
) -> (
    vk_image_view: vk.ImageView,
) {
    // Resolve the device's function table once for creation and naming.
    device_impl := vk_device_get_impl(self.device, loc)

    // Zero means "remaining levels" just like Vulkan's sentinel value.
    level_count := num_levels > 0 ? num_levels : vk.REMAINING_MIP_LEVELS

    image_view_create_info := vk.ImageViewCreateInfo {
        sType            = .IMAGE_VIEW_CREATE_INFO,
        image            = self.vk_image,
        viewType         = type,
        format           = format,
        components       = components,
        subresourceRange = {
            aspectMask     = aspect_mask,
            baseMipLevel   = base_level,
            levelCount     = level_count,
            baseArrayLayer = base_layer,
            layerCount     = num_layers,
        },
    }

    vk_check(
        device_impl.fp.CreateImageView(
            device_impl.vk_device,
            &image_view_create_info,
            nil,
            &vk_image_view,
        ),
        loc = loc,
    )
    vk_utils_set_debug_object_name(&device_impl.fp, .IMAGE_VIEW, vk_image_view, debug_name, loc)

    return
}

/*
Creates a view over `texture` from a descriptor already resolved and validated
by the core view-descriptor resolver.

The returned handle starts with one caller reference. Regular views also keep a
reference on their parent texture until the last view reference is dropped.
Views over swapchain images are cached per image and matched by the resolved
descriptor fields plus the resolved public usage; the cache holds one reference
and the caller receives another. When the small cache is full, the new view is
handed out as an ordinary owning view instead of growing the table.

Inputs:

- `texture`: Texture whose subresources the view exposes.
- `descriptor`: Validated view descriptor from core validation.
- `loc`: Caller location forwarded to lookup helpers.

Returns:

- The new or cached `Texture_View`, or an empty handle when lookup fails.
*/
@(require_results)
vk_texture_create_view :: proc(
    texture: Texture,
    descriptor: _Texture_View_Descriptor_Impl,
    loc := #caller_location,
) -> Texture_View {
    // The handle map is the source of truth for liveness; one probe gives us
    // the implementation without a second locked lookup.
    device_impl := vk_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, texture.handle),
    )
    if impl == nil {
        gpu_report_validation_error(texture.device, "texture is not a live handle", loc)
        return {}
    }

    desc := descriptor
    public_usage := desc.public_usage

    if impl.is_owning_vk_image {
        // Swapchain images belong to the surface. A small per-texture cache
        // reuses views for identical descriptors so per-frame view creation
        // does not churn Vulkan objects.
        key := VK_Swapchain_View_Key {
            format      = desc.format,
            dimension   = desc.dimension,
            aspect      = desc.range.aspect,
            swizzle     = desc.swizzle,
            mip_start   = desc.range.base_mip_level,
            mip_count   = desc.range.mip_level_count,
            layer_start = desc.range.base_array_layer,
            layer_count = desc.range.array_layer_count,
        }
        surface_impl := vk_surface_get_impl(impl.surface, loc)
        sync.guard(&surface_impl.mtx)
        for entry in impl.swapchain_views {
            if entry.key != key {
                continue
            }
            // The key covers immutable view properties; usage narrows what the
            // view may be used for and has to match as well.
            view_impl := vk_texture_view_get_impl(entry.view, loc)
            if view_impl.public_usage != public_usage || view_impl.usage != desc.usage {
                continue
            }
            // Hand out a second reference; the cache keeps its own.
            texture_view_add_ref(entry.view, loc)
            return entry.view
        }

        adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
        vk_image_view := vk_texture_create_image_view(
            impl,
            type         = vk_conv_to_image_view_type(desc.dimension),
            format       = vk_conv_to_format(adapter_impl.caps, desc.format),
            aspect_mask  = vk_conv_to_image_aspect_flags(desc.range.aspect, desc.format),
            base_level   = desc.range.base_mip_level,
            num_levels   = desc.range.mip_level_count,
            base_layer   = desc.range.base_array_layer,
            num_layers   = desc.range.array_layer_count,
            components   = vk_conv_component_swizzle(
                swizzle              = desc.swizzle,
                is_depth_stencil     = texture_format_is_depth_stencil_format(desc.format),
                supports_swizzle_one = adapter_impl.caps.depth_stencil_swizzle_one,
            ),
            debug_name   = desc.label,
        )
        _, texture_view_handle := add_impl(
            &device_impl.texture_views,
            VK_Texture_View_Impl {
                device            = impl.device,
                texture           = texture,
                vk_image_view     = vk_image_view,
                is_owning_vk_view = true,
                is_swapchain      = true,
                format            = desc.format,
                dimension         = desc.dimension,
                usage             = desc.usage,
                public_usage      = public_usage,
                aspect            = desc.range.aspect,
                swizzle           = desc.swizzle,
                selector          = {
                    mip_start   = desc.range.base_mip_level,
                    mip_count   = desc.range.mip_level_count,
                    layer_start = desc.range.base_array_layer,
                    layer_count = desc.range.array_layer_count,
                },
            },
        )
        view := new_handle(Texture_View, impl.device, texture_view_handle)
        vk_label_set(
            &device_impl.labels,
            .Texture_View,
            pack_handle(texture_view_handle),
            desc.label,
        )
        if len(impl.swapchain_views) < VK_MAX_SWAPCHAIN_IMAGE_VIEWS {
            // The cache owns one reference; callers get their own on return.
            append(&impl.swapchain_views, VK_Swapchain_View{key = key, view = view})
            texture_view_add_ref(view, loc)
        } else {
            // Degenerate callers cannot grow the table: hand out a normal owning
            // view that releases its Vulkan object instead of caching it.
            view_impl := vk_texture_view_get_impl(view, loc)
            view_impl.is_owning_vk_view = false
        }
        return view
    }

    // Ordinary texture: create the Vulkan view and keep the parent alive.
    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
    vk_image_view := vk_texture_create_image_view(
        impl,
        type         = vk_conv_to_image_view_type(desc.dimension),
        format       = vk_conv_to_format(adapter_impl.caps, desc.format),
        aspect_mask  = vk_conv_to_image_aspect_flags(desc.range.aspect, desc.format),
        base_level   = desc.range.base_mip_level,
        num_levels   = desc.range.mip_level_count,
        base_layer   = desc.range.base_array_layer,
        num_layers   = desc.range.array_layer_count,
        components   = vk_conv_component_swizzle(
            swizzle              = desc.swizzle,
            is_depth_stencil     = texture_format_is_depth_stencil_format(desc.format),
            supports_swizzle_one = adapter_impl.caps.depth_stencil_swizzle_one,
        ),
        debug_name   = desc.label,
    )

    _, texture_view_handle := add_impl(
        &device_impl.texture_views,
        VK_Texture_View_Impl {
            device            = impl.device,
            texture           = texture,
            vk_image_view     = vk_image_view,
            is_owning_vk_view = false,
            is_swapchain      = false,
            format            = desc.format,
            dimension         = desc.dimension,
            usage             = desc.usage,
            public_usage      = public_usage,
            aspect            = desc.range.aspect,
            swizzle           = desc.swizzle,
            // The tracker selector is count-based, matching the descriptor.
            selector          = {
                mip_start   = desc.range.base_mip_level,
                mip_count   = desc.range.mip_level_count,
                layer_start = desc.range.base_array_layer,
                layer_count = desc.range.array_layer_count,
            },
        },
    )

    // The view owns a reference on the texture until the view is released.
    vk_texture_add_ref(texture, loc)
    vk_label_set(
        &device_impl.labels,
        .Texture_View,
        pack_handle(texture_view_handle),
        desc.label,
    )

    return new_handle(Texture_View, impl.device, texture_view_handle)
}

/*
Returns the texture a view belongs to.

The texture handle is borrowed; the view keeps it alive until the view itself
is released.

Inputs:

- `texture_view`: Public view handle to inspect.
- `loc`: Caller location reported by the lookup assertion.

Returns:

- The parent `Texture` handle.
*/
vk_texture_view_get_texture :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> Texture {
    return vk_texture_view_get_impl(texture_view, loc).texture
}

/*
Returns the debug label stored for a texture view.

The returned string is borrowed from the device's label store and stays valid
until the next `texture_view_set_label` for the same view or until the view is
released.

Inputs:

- `texture_view`: Public view handle to inspect.
- `loc`: Caller location reported by lookup assertions.

Returns:

- The view's label, or `""` when it has none.
*/
vk_texture_view_get_label :: proc(texture_view: Texture_View, loc := #caller_location) -> string {
    impl := vk_texture_view_get_impl(texture_view, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Texture_View, pack_handle(impl.handle))
}

/*
Sets the debug label for a texture view.

The new label is cloned into the device's label store before the old string is
released, so passing the current label back in is safe. When debug utils are
available the new name is mirrored onto the Vulkan image view too.

Inputs:

- `texture_view`: Public view handle to update.
- `label`: New label; an empty string clears it.
- `loc`: Caller location forwarded to lookup and debug naming.
*/
vk_texture_view_set_label :: proc(
    texture_view: Texture_View,
    label: string,
    loc := #caller_location,
) {
    impl := vk_texture_view_get_impl(texture_view, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update the host-side label table and the native object name.
    vk_label_set(&device_impl.labels, .Texture_View, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .IMAGE_VIEW, impl.vk_image_view, label, loc)
}

/*
Increments a texture view's reference count.

Bind groups, command buffers and the swapchain view cache call this to keep a
view alive while they still name it.

Inputs:

- `texture_view`: Public view handle to retain.
- `loc`: Caller location reported by the lookup assertion.
*/
vk_texture_view_add_ref :: proc(texture_view: Texture_View, loc := #caller_location) {
    impl := vk_texture_view_get_impl(texture_view, loc)
    add_ref(impl, loc)
}

/*
Collects every cached framebuffer that references `view` and removes its cache
entry.

The search covers every command-buffer cache slot under the framebuffer-cache
lock. Matching framebuffers are appended to `matched` for the caller to retire;
this function only detaches the cache entries. `owns_temp_guard` is false when
the caller already has a temp-allocator guard active, so the scratch key array
is not freed out from under the caller.

Inputs:

- `device_impl`: Device owning the command-buffer caches.
- `view`: Texture view handle to evict.
- `matched`: Caller-owned list receiving the detached Vulkan framebuffers.
- `owns_temp_guard`: Whether this call sets up its own temp-allocator guard.
*/
vk_framebuffer_cache_remove_view :: proc(
    device_impl: ^VK_Device_Impl,
    view: Texture_View,
    matched: ^[dynamic]vk.Framebuffer,
    owns_temp_guard := true,
) {
    // Scratch keys for one buffer pass; the temp allocator keeps this off the
    // heap when the caller already owns a guard.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = !owns_temp_guard)
    stale_keys: [dynamic]VK_Framebuffer_Key
    stale_keys.allocator = ta

    // Serialize with framebuffer cache lookups and insertions while scanning
    // and removing entries.
    sync.guard(&device_impl.framebuffer_cache_mtx)
    for &buf in device_impl.submitter.buffers {
        if len(buf.framebuffer_cache) == 0 {
            continue
        }
        clear(&stale_keys)
        for key, cache in buf.framebuffer_cache {
            for i in 0 ..< int(cache.attachment_count) {
                if cache.texture_views[i].texture_view == view {
                    // Record one match per cache entry even if the view appears
                    // in more than one attachment slot.
                    append(matched, cache.vk_framebuffer)
                    append(&stale_keys, key)
                    break
                }
            }
        }
        // Delete after the map walk so iteration is not invalidated.
        for key in stale_keys {
            delete_key(&buf.framebuffer_cache, key)
        }
    }
}

/*
Detaches every cached framebuffer that uses `view` and queues it for deferred
destruction.

Called when a view is released, or when a swapchain retires its cached views,
so later command buffers cannot reuse a framebuffer that still names the
retired image view. The collection runs before any deferred-deletion lock is
taken.

Inputs:

- `device_impl`: Device whose framebuffer caches are scanned.
- `view`: Texture view handle losing its framebuffer users.
- `loc`: Caller location forwarded to deferred deletion.
*/
vk_framebuffer_cache_invalidate_view :: proc(
    device_impl: ^VK_Device_Impl,
    view: Texture_View,
    loc := #caller_location,
) {
    // Keep the temp guard active while the shared helper fills `matched` with
    // the caller's allocator.
    matched: [dynamic]vk.Framebuffer
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    matched.allocator = ta
    vk_framebuffer_cache_remove_view(device_impl, view, &matched, owns_temp_guard = false)

    // Queue after the cache lock is released. The deferred deletor destroys
    // framebuffers before views and images on the same submission.
    for framebuffer in matched {
        resource: VK_Deferred_Resource = framebuffer
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource, loc)
    }
}

/*
Releases one reference to `texture_view`.

A zero or already-retired handle is ignored, matching the other backends and
letting cleanup paths release references that may survive a swapchain
teardown. A cached swapchain view normally keeps the cache's reference after
the caller drops theirs, so the surface destroys its Vulkan image view when the
swapchain is retired. Other views defer their `vk.ImageView` until the next
submission retires and drop their parent texture reference on the last release;
swapchain overflow views own their image view without holding a texture
reference.

Inputs:

- `texture_view`: Public view handle to release.
- `loc`: Caller location forwarded to lookups and deferred deletion.
*/
vk_texture_view_release :: proc(texture_view: Texture_View, loc := #caller_location) {
    // Null handles and handles already retired by a swapchain teardown are
    // no-ops, so cleanup paths can release stale references safely.
    if texture_view == {} {
        return
    }
    device_impl := vk_device_get_impl(texture_view.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.texture_views,
        unpack_handle(VK_Texture_View_Handle, texture_view.handle),
    )
    if impl == nil {
        return
    }

    // Cached swapchain views are destroyed by the surface; releasing only drops
    // one reference and leaves the cache's reference in place.
    if impl.is_owning_vk_view {
        if release_ref(impl, loc) {
            vk_framebuffer_cache_invalidate_view(device_impl, texture_view, loc)
            vk_label_remove(&device_impl.labels, .Texture_View, pack_handle(impl.handle))
            remove_handle_impl(&device_impl.texture_views, impl.handle)
        }
        return
    }

    // Ordinary and overflow views own their Vulkan image view and follow the
    // normal deferred-destruction path on the last reference.
    if release_ref(impl, loc) {
        // Invalidate framebuffer-cache users before the image view disappears.
        vk_framebuffer_cache_invalidate_view(device_impl, texture_view, loc)

        // Defer the image view; the deletor orders it before its parent image.
        resource: VK_Deferred_Resource = impl.vk_image_view
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource, loc)

        // Ordinary views hold a reference on their parent texture. Swapchain
        // overflow views do not, and releasing a surface-owned texture is a
        // no-op anyway.
        if !impl.is_swapchain {
            vk_texture_release(impl.texture, loc)
        }

        vk_label_remove(&device_impl.labels, .Texture_View, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.texture_views, impl.handle)
    }
}
