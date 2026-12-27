#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:slice"
import "core:sync"

// Vendor
import gpua "allocator"
import "lib/vma"
import vk "vendor:vulkan"

/*
Vulkan texture backend: image creation, descriptor and memory ownership, and
the deferred release path.

Each `Texture` wraps a `VK_Texture_Impl` stored in the device handle table. A
regular texture owns its descriptor copy (including `view_formats`), its Vulkan
image and the VMA or internal-allocator memory behind it, plus the
initialization tracker. Swapchain images are different: the surface creates and
destroys them, keeps the public handles in its own list, and only borrows the
device table for access. Reference counting defers image destruction until the
last holder and any queued host writes are done.
*/

/*
Memory backing one Vulkan image.

Only the variant matching the compile-time `USE_VMA` setting is populated: VMA
owns the image and its memory together, while the internal allocator stores a
separate memory-block allocation in `gpua.VK_Allocation`. The deferred image
deletor switches on the active variant when the image is finally destroyed.
*/
VK_Texture_Memory_Allocation :: union {
    gpua.VK_Allocation,
    vma.Allocation,
}

/*
Generate-checked handle identifying one entry in the device's texture table.

The handle is stored in `Texture.handle` and unpacked when looking up
implementations or labels, so a recycled table slot cannot be mistaken for an
older texture.
*/
VK_Texture_Handle :: distinct hm.Handle64

/*
Immutable properties used to match cached views of a swapchain image.

Every field mirrors a resolved view descriptor: format, dimension, aspect,
swizzle and the count-based mip/layer range. Usage is deliberately not part of
the key because a cache hit also compares the resolved usage masks.
*/
VK_Swapchain_View_Key :: struct {
    // View format and binding dimensionality.
    format:      Texture_Format,
    dimension:   Texture_View_Dimension,
    // Selected aspect and component swizzle.
    aspect:      Texture_Aspect,
    swizzle:     Texture_Component_Swizzle,
    // Count-based mip range inside the swapchain image.
    mip_start:   u32,
    mip_count:   u32,
    // Count-based array-layer range inside the swapchain image.
    layer_start: u32,
    layer_count: u32,
}

/*
Maximum number of cached views kept per swapchain image.

The cache is a fixed-capacity array so repeated per-frame view creation does
not grow the texture table without bound. Once it is full, extra views fall
back to ordinary owning views.
*/
VK_MAX_SWAPCHAIN_IMAGE_VIEWS :: 4

/*
One cached swapchain image view and the selector key that produced it.

`view` holds the cache's reference on the view; a cache hit returns the same
handle with a caller reference added on top.
*/
VK_Swapchain_View :: struct {
    // Resolved descriptor fields used for cache lookups.
    key:  VK_Swapchain_View_Key,
    // Public view handle owned by the cache until the swapchain is retired.
    view: Texture_View,
}

/*
Vulkan backend state for one `Texture`.

The embedded `base` carries the shared descriptor copy, device handle, tracker
index, full subresource range, destroyed flag and reference count. The fields
below add the Vulkan image, its allocation, cached format/usage data used on hot
barrier paths, the swapchain ownership flags and the init tracker. Regular
textures own their image and memory through the deferred deletor; swapchain
textures wrap a surface-owned image and are never destroyed by this code.
*/
VK_Texture_Impl :: struct {
    // Shared descriptor, tracker index, destroyed flag and refcount.
    using base:            _Texture_Impl,
    // Active VMA or internal-allocator allocation backing `vk_image`.
    allocation:            VK_Texture_Memory_Allocation,
    // Vulkan extent derived from the descriptor size.
    vk_extent:             vk.Extent3D,
    // Surface owning the image when `is_swapchain` is set.
    surface:               Surface,
    // Hot fields for the barrier / pass path.
    // Vulkan image handle used by barriers, copies and render passes.
    vk_image:              vk.Image,
    // Vulkan usage mask derived from the internal usage set.
    vk_usage_flags:        vk.ImageUsageFlags,
    // Vulkan image type matching the texture dimension.
    vk_type:               vk.ImageType,
    // Vulkan format used for aspect and layout decisions.
    vk_image_format:       vk.Format,
    // Sample count flag matching the descriptor sample count.
    vk_samples:            vk.SampleCountFlags,
    // Level and layer counts of the full subresource range.
    num_levels:            u32,
    num_layers:            u32,
    // Handle-table key used for labels and removal.
    handle:                VK_Texture_Handle,
    // True for surface-owned swapchain images; release leaves them alive.
    is_owning_vk_image:    bool,
    // Reserved for depth/stencil resolve ordering; no path sets it today.
    is_resolve_attachment: bool,
    // Cached format aspect checks used by validation and init.
    is_depth_format:       bool,
    is_stencil_format:     bool,
    // True for textures wrapping surface swapchain images.
    is_swapchain:          bool,
    // Application-requested usage mask, separate from derived internal uses.
    public_usage:          Texture_Usages,
    // See `VK_Buffer_Impl.deferred_holds`.
    deferred_holds:        Ref_Count_Type,
    // Set once a release leaves only deferred-write holds, so repeated public
    // releases are no-ops until those holds are discharged.
    public_released:       bool,
    // Guards against queueing the same image for deletion twice.
    destroy_enqueued:      bool,
    // Swapchain image position. Only meaningful when is_swapchain is set;
    // lets later phases resolve (surface, image) from the texture alone
    // without taking the surface lock.
    swapchain_index:       u32,
    // Cold from the barrier path: the swapchain-view cache and the global
    // init tracker stay reachable via `base`/`init` when needed, but live
    // after the hot fields so common barrier reads do not pull them in.
    swapchain_views:       [dynamic; VK_MAX_SWAPCHAIN_IMAGE_VIEWS]VK_Swapchain_View,
    // Memory-initialisation state: which subresources hold defined contents.
    init:                  Texture_Init_Tracker,
}

/*
Creates a Vulkan texture and registers it with the device.

The descriptor is already validated and resolved by core
`_resolve_texture_descriptor`, and the texture takes ownership of a copy of
`view_formats` so callers may free their slice after this returns. The image is
created with optimal tiling and GPU-only memory from VMA or the internal
allocator, receives the create flags needed for cube views, 3D slice rendering,
mutable/view formats and multi-planar planes, and is seeded into the device
tracker and label store in the undefined-layout state.

Inputs:

- `device`: Device that will own the texture.
- `descriptor`: Validated texture descriptor from core validation.
- `loc`: Caller location forwarded to allocation and tracker helpers.

Returns:

- The new `Texture`, or `{}` when image creation failed.

Note:

- The stored descriptor keeps its `view_formats` copy but not the label text;
  labels live in the device label store and are returned through
  `vk_texture_get_label` and `vk_texture_get_descriptor`.
*/
@(require_results)
vk_create_texture :: proc(
    device: Device,
    descriptor: _Texture_Descriptor_Impl,
    loc := #caller_location,
) -> Texture {
    impl := vk_device_get_impl(device, loc)
    adapter_impl := vk_adapter_get_impl(impl.adapter, loc)
    desc := descriptor

    // The descriptor keeps `view_formats` for later `texture_get_descriptor` and
    // view validation, so own a copy instead of borrowing the caller's slice.
    if len(desc.view_formats) > 0 {
        desc.view_formats = slice.clone(desc.view_formats, impl.allocator)
    }
    success := false
    defer if !success && len(desc.view_formats) > 0 {
        delete(desc.view_formats, impl.allocator)
    }

    // 3D color and depth targets need 2D-array compatibility for slice
    // rendering, cube-compatible shapes mark the image as cube-capable, and
    // view formats or multi-planar planes require mutable format (plus
    // extended usage for the planes).
    vk_create_flags: vk.ImageCreateFlags
    if desc.dimension == .D3 &&
       (.Color_Target in desc.internal_usage || .Depth_Write in desc.internal_usage) {
        vk_create_flags += {.D2_ARRAY_COMPATIBLE}
    }
    if texture_descriptor_is_cube_compatible(desc) {
        vk_create_flags += {.CUBE_COMPATIBLE}
    }
    if len(desc.view_formats) > 0 || texture_format_is_multi_planar(desc.format) {
        vk_create_flags += {.MUTABLE_FORMAT}
    }
    if texture_format_is_multi_planar(desc.format) {
        vk_create_flags += {.EXTENDED_USAGE}
    }

    // Convert the resolved descriptor fields to their Vulkan equivalents.
    vk_image_type := vk_conv_to_image_type(desc.dimension)
    vk_format := vk_conv_to_format(adapter_impl.caps, desc.format)
    vk_extent := vk_conv_to_extent_3d(desc.size, desc.dimension)
    vk_image_usage_flags := vk_conv_to_image_usage_flags(desc.internal_usage)
    vk_samples := vk_conv_to_sample_count_flags(desc.sample_count, loc)

    image_create_info := vk.ImageCreateInfo {
        sType         = .IMAGE_CREATE_INFO,
        flags         = vk_create_flags,
        imageType     = vk_image_type,
        format        = vk_format,
        extent        = vk_extent,
        mipLevels     = desc.mip_level_count,
        arrayLayers   = texture_descriptor_array_layer_count(desc, loc),
        samples       = vk_samples,
        // Optimal tiling with exclusive ownership; contents start undefined
        // and are initialized lazily through the init tracker.
        tiling        = .OPTIMAL,
        usage         = vk_image_usage_flags,
        sharingMode   = .EXCLUSIVE,
        initialLayout = .UNDEFINED,
    }

    // View-format reinterpretation needs the format list chained onto create
    // info when the driver supports it; older drivers still accept a
    // mutable-format image without the list.
    view_format_count := u32(len(desc.view_formats))

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    vk_format_list_info: vk.ImageFormatListCreateInfo
    if view_format_count > 0 && adapter_impl.caps.image_format_list {
        vk_view_formats := make([dynamic]vk.Format, 0, view_format_count + 1, ta)

        // Convert every allowed view format and include the base format too,
        // since Vulkan requires the image's own format in the list.
        for f in desc.view_formats {
            append(&vk_view_formats, vk_conv_to_format(adapter_impl.caps, f))
        }
        append(&vk_view_formats, vk_format)

        vk_format_list_info = vk.ImageFormatListCreateInfo {
            sType           = .IMAGE_FORMAT_LIST_CREATE_INFO,
            viewFormatCount = view_format_count + 1,
            pViewFormats    = raw_data(vk_view_formats),
        }
        image_create_info.pNext = &vk_format_list_info
    }

    vk_image: vk.Image

    when USE_VMA {
        // VMA inspects the image create info through `.AUTO` and picks
        // GPU-local memory from the adapter's valid memory-type mask.
        vma_alloc_info := vma.AllocationCreateInfo {
            usage          = .AUTO,
            requiredFlags  = {.DEVICE_LOCAL},
            memoryTypeBits = impl.valid_memory_type_bits,
        }
        vma_allocation: vma.Allocation
        if res := vma.CreateImage(
            impl.vma_allocator,
            image_create_info,
            vma_alloc_info,
            &vk_image,
            &vma_allocation,
            nil,
        ); res != .SUCCESS {
            vk_try(device, res, "vmaCreateImage", loc)
            return {}
        }
    } else {
        // Create the image first; its memory requirements determine the
        // allocation that has to back it.
        if res := impl.fp.CreateImage(impl.vk_device, &image_create_info, nil, &vk_image);
           res != .SUCCESS {
            vk_try(device, res, "vkCreateImage", loc)
            return {}
        }

        requirements: vk.MemoryRequirements
        impl.fp.GetImageMemoryRequirements(impl.vk_device, vk_image, &requirements)

        // Intersect the image's allowed memory types with the adapter's usable
        // set before asking the internal allocator for a block.
        masked_requirements := requirements
        masked_requirements.memoryTypeBits &= impl.valid_memory_type_bits
        if masked_requirements.memoryTypeBits == 0 {
            // No usable memory type can back this image; undo creation and
            // report the failure through the device error path.
            impl.fp.DestroyImage(impl.vk_device, vk_image, nil)
            gpu_report_error(device, .Out_Of_Memory, "Vulkan image has no valid memory type", loc)
            return {}
        }

        alloc_desc := gpua.VK_Allocation_Create_Desc {
            // Allocator name used for leak reports.
            name              = desc.label,
            requirements      = masked_requirements,
            location          = .Gpu_Only,
            // Optimal-tiling images are non-linear; managed memory can be
            // suballocated from shared blocks.
            linear            = false,
            allocation_scheme = gpua.VK_ALLOCATION_SCHEME_MANAGED,
        }

        gpu_allocation: gpua.VK_Allocation
        alloc_err := gpua.vk_allocator_allocate(
            &impl.gpu_allocator,
            alloc_desc,
            &gpu_allocation,
            loc,
        )
        if alloc_err != .None {
            // The image already exists, so destroy it before the fatal
            // allocator check unwinds.
            impl.fp.DestroyImage(impl.vk_device, vk_image, nil)
            gpua.gpu_alloc_check(alloc_err, loc)
            return {}
        }

        // Bind the suballocated memory range to the image.
        if res := impl.fp.BindImageMemory(
            impl.vk_device,
            vk_image,
            gpu_allocation.device_memory,
            vk.DeviceSize(gpu_allocation.offset),
        ); res != .SUCCESS {
            vk_try(device, res, "vkBindImageMemory", loc)
            // Leave nothing behind: the image exists but is unusable.
            impl.fp.DestroyImage(impl.vk_device, vk_image, nil)
            gpua.vk_allocator_free(&impl.gpu_allocator, &gpu_allocation)
            return {}
        }
    }

    ensure(vk_image != {}, "VULKAN: Failed to create vk.Image", loc)

    // Allocate a dense tracker index before inserting the implementation.
    tracker_index := shared_tracker_index_allocator_alloc(&impl.tracker_indices.textures)

    // The device label store owns the label text; do not keep the caller's
    // borrowed string inside the stored descriptor.
    desc.label = ""

    texture_impl, texture_handle := add_impl(
        &impl.textures,
        VK_Texture_Impl {
            // Shared descriptor and handle-table bookkeeping.
            desc_impl             = desc,
            device                = device,
            tracker_index         = tracker_index,
            full_range            = Texture_Selector {
                mip_start   = 0,
                mip_count   = desc.mip_level_count,
                layer_start = 0,
                layer_count = image_create_info.arrayLayers,
            },

            // Vulkan image state read by barriers, passes and validation.
            vk_extent             = vk_extent,
            vk_image              = vk_image,
            vk_usage_flags        = vk_image_usage_flags,
            vk_type               = vk_image_type,
            vk_image_format       = vk_format,
            vk_samples            = vk_samples,
            num_levels            = desc.mip_level_count,
            num_layers            = image_create_info.arrayLayers,
            is_owning_vk_image    = false,
            is_resolve_attachment = false,
            is_depth_format       = texture_format_has_depth_aspect(desc.format),
            is_stencil_format     = texture_format_has_stencil_aspect(desc.format),
            is_swapchain          = false,
            public_usage          = desc.usage,
        },
    )

    // `add_impl` copies the literal, so fill in the active allocation variant
    // on the stored entry.
    when USE_VMA {
        texture_impl.allocation = vma_allocation
    } else {
        texture_impl.allocation = gpu_allocation
    }

    // The image starts with undefined layout and discarded contents, so every
    // subresource begins uninitialized. Combined depth-stencil images track
    // two aspects and multi-planar images one per plane; everything else
    // tracks a single aspect.
    aspect_count: u32 = 1
    if texture_format_is_combined_depth_stencil_format(desc.format) {
        aspect_count = 2
    } else if texture_format_is_multi_planar(desc.format) {
        aspect_count = max(1, texture_format_planes(desc.format))
    }
    texture_init_tracker_init(
        &texture_impl.init,
        impl.allocator,
        desc.mip_level_count,
        image_create_info.arrayLayers,
        aspect_count,
    )

    // Publish the public handle and seed the device tracker in the undefined
    // layout state.
    texture_public := new_handle(Texture, device, texture_handle)
    {
        sync.guard(&impl.trackers_mtx)
        device_texture_tracker_insert_single(
            &impl.trackers.textures,
            vk_tracked_texture(texture_public, texture_impl),
            {.Uninitialized},
        )
    }

    // Clone the caller's label into the device label store; the caller may
    // free its string as soon as this returns.
    vk_label_set(&impl.labels, .Texture, pack_handle(texture_handle), descriptor.label)

    success = true
    return texture_public
}

/*
Returns the generic `_Texture_Impl` portion of a texture.

Code that only needs shared fields such as the init tracker or tracker index
can use this instead of depending on the full Vulkan implementation struct.

Inputs:

- `texture`: Public texture handle to resolve.
- `loc`: Caller location attached to lookup assertions.

Returns:

- The live `_Texture_Impl` for `texture`.
*/
@(require_results)
vk_texture_get_internal_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    return vk_texture_get_impl(texture, loc)
}

/*
Returns shared texture metadata when `texture` is live, or nil for a stale handle.
*/
@(require_results)
vk_texture_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    if texture == {} || texture.device == nil {
        return nil
    }
    device_impl := vk_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, texture.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Looks up the Vulkan texture implementation behind `texture`.

The handle is resolved against the device's texture table; a zero, stale or
unknown handle traps during debug builds because internal callers must hold a
live texture by this point. Callers that expect stale handles should probe the
table with `dhm_get_if_valid` instead.

Inputs:

- `texture`: Public texture handle to resolve.
- `loc`: Caller location attached to lookup assertions.

Returns:

- The live `VK_Texture_Impl` for `texture`.
*/
@(require_results)
vk_texture_get_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^VK_Texture_Impl {
    // Reject the null handle before touching the device table.
    assert_contextless(texture != {}, "invalid texture", loc)
    device_impl := vk_device_get_impl(texture.device, loc)
    return get_handle_impl(&device_impl.textures, texture.handle, loc)
}

/*
Logically destroys `texture` without retiring its handle.

The handle stays valid until `texture_release` (WebGPU semantics). Marking the
implementation destroyed makes validation reject later attachment, bind-group
and queue work while the image itself is destroyed by the deferred deletor when
the last reference drops. Zero, stale and already-destroyed handles are ignored
so repeated calls are harmless.

Inputs:

- `texture`: Public texture handle to destroy.
- `loc`: Caller location forwarded to lookup and error reporting.
*/
vk_texture_destroy :: proc(texture: Texture, loc := #caller_location) {
    // Null handles are ignored so callers can destroy unconditionally.
    if texture == {} {
        return
    }
    device_impl := vk_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, texture.handle),
    )
    if impl == nil {
        return
    }

    // Repeated destroys are harmless and must not bump the destroyed-resource
    // counter a second time.
    if impl.destroyed {
        return
    }

    // The image and its allocation are released by the deferred deletor when
    // `texture_release` drops the last reference.
    impl.destroyed = true
    intr.atomic_add(&device_impl.destroyed_resources, 1)
}

/*
Returns the depth (for 3D textures) or array-layer count supplied in the
texture descriptor.
*/
vk_texture_get_depth_or_array_layers :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := vk_texture_get_impl(texture, loc)
    return impl.desc.size.depth_or_array_layers
}

/*
Returns a copy of the descriptor the texture was created with.

`view_formats` points at the texture-owned array and `label` at the device
label store's copy; both stay valid until the texture is released and must not
be freed by the caller. The label reflects later calls to
`vk_texture_set_label`.
*/
vk_texture_get_descriptor :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Descriptor {
    impl := vk_texture_get_impl(texture, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    desc := impl.desc
    // The label store owns the text and tracks `texture_set_label`; the stored
    // descriptor itself only has a borrowed creation-time label pointer.
    desc.label = vk_label_get(&device_impl.labels, .Texture, pack_handle(impl.handle))
    return desc
}

/*
Returns the texture dimension.
*/
vk_texture_get_dimension :: proc(texture: Texture, loc := #caller_location) -> Texture_Dimension {
    impl := vk_texture_get_impl(texture, loc)
    return impl.desc.dimension
}

/*
Returns the public texture format.
*/
vk_texture_get_format :: proc(texture: Texture, loc := #caller_location) -> Texture_Format {
    impl := vk_texture_get_impl(texture, loc)
    return impl.desc.format
}

/*
Returns the height supplied when the texture was created.
*/
vk_texture_get_height :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := vk_texture_get_impl(texture, loc)
    return impl.desc.size.height
}

/*
Returns the mip level count supplied when the texture was created.
*/
vk_texture_get_mip_level_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := vk_texture_get_impl(texture, loc)
    return impl.desc.mip_level_count
}

/*
Returns the sample count supplied when the texture was created.
*/
vk_texture_get_sample_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := vk_texture_get_impl(texture, loc)
    return impl.desc.sample_count
}

/*
Returns the texture size supplied when the texture was created.
*/
vk_texture_get_size :: proc(texture: Texture, loc := #caller_location) -> Extent_3D {
    impl := vk_texture_get_impl(texture, loc)
    return impl.desc.size
}

/*
Returns the default view dimension for binding `texture`.

1D and 3D textures map to themselves. Single-layer 2D textures bind as `.D2`;
cube-compatible arrays (square, layer count divisible by six) map to `.Cube`
for six layers or `.Cube_Array` otherwise, and other multi-layer 2D textures
map to `.D2_Array`.
*/
vk_texture_get_texture_binding_view_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_View_Dimension {
    impl := vk_texture_get_impl(texture, loc)
    desc := impl.desc
    #partial switch desc.dimension {
    case .D1:
        return .D1
    case .D3:
        return .D3
    case .D2:
        layers := desc.size.depth_or_array_layers
        if layers == 1 {
            return .D2
        }
        // Cube-compatible arrays bind as cubes, with a single cube for six
        // layers and an array of cubes for larger multiples of six.
        if texture_descriptor_is_cube_compatible(impl.desc_impl) {
            return layers == 6 ? .Cube : .Cube_Array
        }
        return .D2_Array
    }
    return .D2
}

/*
Returns `nil`; Vulkan has no Metal texture to expose.
*/
vk_texture_get_native_metal_texture :: proc(texture: Texture, loc := #caller_location) -> rawptr {
    return nil
}

/*
Returns the usage flags the application requested for `texture`.

The internal usage set may also carry derived backend bits, so the public mask
stored at creation is returned unchanged.
*/
vk_texture_get_usage :: proc(texture: Texture, loc := #caller_location) -> Texture_Usages {
    impl := vk_texture_get_impl(texture, loc)
    return impl.public_usage
}

/*
Returns the width supplied when the texture was created.
*/
vk_texture_get_width :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := vk_texture_get_impl(texture, loc)
    return impl.desc.size.width
}

/*
Returns the debug label stored for `texture`.

The returned string is borrowed from the device label store and stays valid
until the next `vk_texture_set_label` for the same texture or until release.
*/
vk_texture_get_label :: proc(texture: Texture, loc := #caller_location) -> string {
    impl := vk_texture_get_impl(texture, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Texture, pack_handle(impl.handle))
}

/*
Sets the debug label for `texture`.

The label table clones the new string before replacing the old one, so passing
the current label back in is safe. When debug-utils naming is available the
Vulkan image receives the same name.
*/
vk_texture_set_label :: proc(texture: Texture, label: string, loc := #caller_location) {
    impl := vk_texture_get_impl(texture, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update the host-side label table and mirror the name onto the image.
    vk_label_set(&device_impl.labels, .Texture, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .IMAGE, impl.vk_image, label, loc)
}

/*
Increments a texture's reference count.

Views, command buffers and deferred-write batches call this to keep the image
alive while they still reference it.
*/
vk_texture_add_ref :: proc(texture: Texture, loc := #caller_location) {
    impl := vk_texture_get_impl(texture, loc)
    add_ref(impl, loc)
}

/*
Returns the full subresource range of a texture in the tracker's count-based
selector form.
*/
vk_texture_full_selector :: #force_inline proc "contextless" (
    impl: ^VK_Texture_Impl,
) -> Texture_Selector {
    return {
        mip_start   = 0,
        mip_count   = impl.num_levels,
        layer_start = 0,
        layer_count = impl.num_layers,
    }
}

/*
Builds the tracker entry for a texture and its implementation.

`Tracked_Texture` stores the public handle because the tracker only compares
handles and selectors and never dereferences the texture.
*/
vk_tracked_texture :: #force_inline proc "contextless" (
    texture: Texture,
    impl: ^VK_Texture_Impl,
) -> Tracked_Texture {
    return {
        index   = impl.tracker_index,
        texture = texture,
        full    = vk_texture_full_selector(impl),
    }
}

/*
Releases one reference to `texture`.

Zero and stale handles are ignored, matching the other backends and letting
cleanup code release handles that may already be gone. Swapchain textures are
owned by the surface, so releasing their handle is a no-op; the surface
destroys the wrappers when the swapchain is retired.

Inputs:

- `texture`: Public texture handle to release.
- `loc`: Caller location forwarded to the release implementation.
*/
vk_texture_release :: proc(texture: Texture, loc := #caller_location) {
    // Null handles are ignored so callers can release unconditionally.
    if texture == {} {
        return
    }
    vk_texture_release_impl(texture, {}, false, loc)
}

/*
Releases a deferred-write hold whose last use is the submission named by
`wait_on`.

The caller already added one deferred-write hold and reference to the texture;
this drops the hold count and releases that reference, pinning deferred
destruction to the known submission instead of guessing the next one.

Inputs:

- `texture`: Live texture held by a deferred-write batch.
- `wait_on`: Submission that consumed the queued write.
- `loc`: Caller location forwarded to the release path.
*/
vk_texture_release_after :: proc(
    texture: Texture,
    wait_on: VK_Submit_Handle,
    loc := #caller_location,
) {
    impl := vk_texture_get_impl(texture, loc)
    // Discharge the deferred-write hold before dropping the reference so the
    // release path knows this is not a public application release.
    intr.atomic_sub(&impl.deferred_holds, 1)
    vk_texture_release_impl(texture, wait_on, true, loc)
}

/*
Shared release body for `vk_texture_release` and `vk_texture_release_after`.

Swapchain images are skipped because the surface owns both the image and its
wrapper lifetime. For ordinary textures the function drops one reference,
marks the texture logically destroyed when only deferred-write holds remain,
and once the last reference is gone queues the deferred image, frees the owned
view-format list and retires the handle and label.

Inputs:

- `texture`: Public texture handle to release.
- `wait_on`: Submission to pin destruction to when `have_wait_on` is set.
- `have_wait_on`: Whether this call is discharging a deferred-write hold.
- `loc`: Caller location for lookup assertions and deferred deletion.
*/
vk_texture_release_impl :: proc(
    texture: Texture,
    wait_on: VK_Submit_Handle,
    have_wait_on: bool,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(VK_Texture_Handle, texture.handle),
    )
    if impl == nil {
        return
    }

    if impl.is_owning_vk_image {
        // Swapchain textures are owned by the surface. A deferred-write hold
        // still took a ref; drop it without touching the surface's handle.
        if have_wait_on {
            _ = release_ref(impl, loc)
        }
        return
    }

    ref_count := intr.atomic_load_explicit(&impl.ref, .Acquire)
    holds := intr.atomic_load_explicit(&impl.deferred_holds, .Acquire)
    // Once only deferred-write holds remain, repeated public releases must not
    // consume one of their references. Hold discharge paths decrement
    // `deferred_holds` before entering, so they still pass this check.
    if !have_wait_on && impl.public_released && ref_count <= holds {
        return
    }

    last := release_ref(impl, loc)

    // See `vk_buffer_release_impl`: a public release that leaves only deferred
    // holds is logically destroyed while the handle survives until the flush.
    // A plain last release ends with both counters at zero and is not a logical
    // destroy.
    if !have_wait_on {
        remaining_holds := intr.atomic_load_explicit(&impl.deferred_holds, .Acquire)
        remaining_ref := intr.atomic_load_explicit(&impl.ref, .Acquire)
        if remaining_holds > 0 && remaining_ref == remaining_holds {
            impl.public_released = true
            if !impl.destroyed {
                impl.destroyed = true
                intr.atomic_add(&device_impl.destroyed_resources, 1)
            }
        }
    }

    if last {
        if !impl.destroy_enqueued {
            deferred: VK_Deferred_Resource = VK_Deferred_Image {
                image         = impl.vk_image,
                tracker_index = impl.tracker_index,
                allocation    = impl.allocation,
                init          = impl.init,
            }
            if have_wait_on {
                // The deferred-write flush knows the exact submission to wait on.
                vk_deferred_add_resource_after(&device_impl.deferred, &deferred, wait_on, loc)
            } else {
                // A normal public release parks the image behind the next
                // submission so work already recorded can finish using it.
                vk_deferred_add_resource(
                    &device_impl.deferred,
                    &device_impl.submitter,
                    &deferred,
                    loc,
                )
            }
            impl.destroy_enqueued = true
        }

        // Drop the host-side label and owned view-format copy, then retire the
        // handle so later lookups ignore it.
        vk_label_remove(&device_impl.labels, .Texture, pack_handle(impl.handle))
        if len(impl.desc.view_formats) > 0 {
            delete(impl.desc.view_formats, device_impl.allocator)
            impl.desc.view_formats = nil
        }
        remove_handle_impl(&device_impl.textures, impl.handle)
    }
}
