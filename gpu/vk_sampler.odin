#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import hm "core:container/handle_map"
import "core:math"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan sampler creation, lookup and lifetime.

A `Sampler` wraps one Vulkan sampler handle chosen by its descriptor's filters,
address modes, LOD clamps, comparison op and anisotropy. Creation validates the
descriptor through the shared resolver, converts it to `vk.SamplerCreateInfo`
and routes it through a per-device cache that deduplicates identical create
infos and reference-counts each Vulkan sampler. Labels live in the device label
store, and released samplers are destroyed through the device deferred queue.

The public descriptor has no reduction-mode field, so sampler min/max filtering
is not exposed: `VkSamplerCreateInfo.reductionMode` keeps its default
weighted-average value, and the adapter leaves `samplerFilterMinmax` disabled.
*/

/*
Handle into the device's sampler table.

The generation-tagged handle maps a public `Sampler` to its `VK_Sampler_Impl`
entry; stale handles are rejected when resolving the implementation.
*/
VK_Sampler_Handle :: distinct hm.Handle64

/*
Backend state for one live public `Sampler` handle.

The embedded `base` carries the shared reference count plus the comparison and
filtering flags bind-group validation reads. The remaining fields keep the
device, the cached Vulkan sampler, the create info used to find the cache entry
again on release, and the table handle needed to remove the entry.
*/
VK_Sampler_Impl :: struct {
    // Shared refcount and validation flags.
    using base:  _Sampler_Impl,

    // Device that owns the sampler and its cache.
    device:      Device,
    // Vulkan sampler shared through the device sampler cache.
    vk_sampler:  vk.Sampler,
    // Create info keyed into the cache; reused when the deferred release runs.
    create_info: vk.SamplerCreateInfo,
    // Handle that identifies this entry in the device sampler table.
    handle:      VK_Sampler_Handle,
}

/*
Creates a sampler from a public descriptor.

The descriptor is validated and resolved first, so invalid LOD clamps, missing
border-color features and invalid anisotropy/filter combinations are reported
through the device validation path before any Vulkan work happens. The
resulting `vk.SamplerCreateInfo` goes through the cache, which returns an
existing Vulkan sampler when an equivalent one is still alive.

Anisotropic filtering is enabled only when the device supports it and the
resolved clamp is above 1; the requested clamp is capped at the device's
`maxSamplerAnisotropy` limit. Border color `.Zero` maps to transparent black,
matching the other backends, because Vulkan has no separate zero border color.
Reduction modes such as min/max filtering are not exposed by the API, so
`reductionMode` stays at its default weighted-average value.

Inputs:

- `device`: Device that owns the new sampler.
- `descriptor`: Public sampler description to validate and convert.
- `loc`: Caller location forwarded to validation and Vulkan helpers.

Returns:

- A new `Sampler` handle, or `{}` when validation or cache creation fails.
*/
@(require_results)
vk_create_sampler :: proc(
    device: Device,
    descriptor: Sampler_Descriptor,
    resolved: _Sampler_Descriptor_Impl,
    loc := #caller_location,
) -> Sampler {
    impl := vk_device_get_impl(device, loc)

    // Fill the fields that map directly from the descriptor. Optional state
    // (comparison and anisotropy) stays at its disabled default below.
    create_info := vk.SamplerCreateInfo {
        sType                   = .SAMPLER_CREATE_INFO,
        magFilter               = vk_conv_to_filter(descriptor.mag_filter),
        minFilter               = vk_conv_to_filter(descriptor.min_filter),
        mipmapMode              = vk_conv_to_sampler_filter_mode(descriptor.mipmap_filter),
        addressModeU            = vk_conv_to_sampler_address_mode(descriptor.address_mode_u),
        addressModeV            = vk_conv_to_sampler_address_mode(descriptor.address_mode_v),
        addressModeW            = vk_conv_to_sampler_address_mode(descriptor.address_mode_w),
        mipLodBias              = 0.0,
        anisotropyEnable        = false,
        maxAnisotropy           = 1.0,
        compareEnable           = false,
        compareOp               = .ALWAYS,
        minLod                  = descriptor.lod_min_clamp,
        maxLod                  = resolved.lod_max_clamp,
        borderColor             = vk_conv_to_border_color(descriptor.border_color),
        unnormalizedCoordinates = false,
    }

    // A defined compare function turns the sampler into a comparison sampler.
    if descriptor.compare != .Undefined {
        create_info.compareEnable = true
        create_info.compareOp = vk_conv_to_compare_op(descriptor.compare)
    }

    // Enable anisotropic filtering only when the device supports it, and clamp
    // the request to the device limit that Vulkan validates against.
    anisotropy := f32(resolved.anisotropy_clamp)
    if anisotropy > 1 && .Anisotropic_Filtering in impl.dl_features {
        adapter_impl := vk_adapter_get_impl(impl.adapter, loc)
        anisotropy = min(anisotropy, adapter_impl.vk_properties.limits.maxSamplerAnisotropy)
        if anisotropy > 1 {
            create_info.anisotropyEnable = true
            create_info.maxAnisotropy = anisotropy
        }
    }

    // The cache deduplicates identical create infos and refcounts the result.
    vk_sampler := vk_sampler_cache_create_sampler(&impl.sampler_cache, &create_info, loc)
    if vk_sampler == {} {
        return {}
    }

    // Bind-group validation reads the comparison/filtering summary from the
    // shared base fields, not from the Vulkan create info.
    is_comparison := descriptor.compare != .Undefined
    is_filtering :=
        descriptor.mag_filter == .Linear ||
        descriptor.min_filter == .Linear ||
        descriptor.mipmap_filter == .Linear
    _, sampler_handle := add_impl(&impl.samplers, VK_Sampler_Impl {
        base        = _Sampler_Impl {
            comparison = is_comparison,
            filtering  = is_filtering,
            resolved   = resolved,
        },
        device      = device,
        vk_sampler  = vk_sampler,
        create_info = create_info,
    })
    vk_label_set(&impl.labels, .Sampler, pack_handle(sampler_handle), descriptor.label)

    return new_handle(Sampler, device, sampler_handle)
}

/*
Returns the shared `_Sampler_Impl` fields for `sampler`.

This is the backend hook behind the generic sampler summary lookup, so callers
can read the reference count and comparison/filtering flags without knowing the
Vulkan implementation type.
*/
@(require_results)
vk_sampler_get_internal_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    return &vk_sampler_get_impl(sampler, loc).base
}

/*
Returns shared sampler metadata when `sampler` is live, or `nil` for a stale,
foreign or released handle.

Inputs:

- `sampler`: Public sampler handle to resolve.
- `loc`: Caller location reported by lookup assertions.

Returns:

- The shared sampler header, or `nil` when the handle is not live.
*/
@(require_results)
vk_sampler_get_internal_impl_if_valid :: proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    if sampler == {} || sampler.device == nil {
        return nil
    }
    device_impl := vk_device_get_impl(sampler.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.samplers,
        unpack_handle(VK_Sampler_Handle, sampler.handle),
    )
    if impl == nil || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Resolves a public `Sampler` to its backend implementation.

The handle table lookup panics with `loc` for an unknown or released handle;
callers must hold a live reference to the sampler.
*/
@(require_results)
vk_sampler_get_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^VK_Sampler_Impl {
    device_impl := vk_device_get_impl(sampler.device, loc)
    return get_handle_impl(&device_impl.samplers, sampler.handle, loc)
}

/*
Returns the sampler's debug label.

Labels are stored in the device label store keyed by the sampler handle, so the
returned string stays valid until the next `vk_sampler_set_label` on this
sampler or until the sampler is released.
*/
vk_sampler_get_label :: proc(sampler: Sampler, loc := #caller_location) -> string {
    impl := vk_sampler_get_impl(sampler, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Look up the borrowed label stored for this sampler table handle.
    return vk_label_get(&device_impl.labels, .Sampler, pack_handle(impl.handle))
}

/*
Replaces the sampler's debug label.

The label store clones the new text, and the same name is mirrored onto the
Vulkan sampler for debug utils when the extension is available.
*/
vk_sampler_set_label :: proc(sampler: Sampler, label: string, loc := #caller_location) {
    impl := vk_sampler_get_impl(sampler, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update the host-side label store, then mirror it onto the Vulkan object.
    vk_label_set(&device_impl.labels, .Sampler, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .SAMPLER, impl.vk_sampler, label, loc)
}

/*
Increments the sampler's shared reference count.
*/
vk_sampler_add_ref :: proc(sampler: Sampler, loc := #caller_location) {
    impl := vk_sampler_get_impl(sampler, loc)
    // The shared refcount keeps the handle table entry alive.
    add_ref(impl, loc)
}

/*
Drops one reference to the sampler, deferring GPU-side teardown at zero.

When the last handle reference goes away, a `VK_Deferred_Sampler` is queued so
the cached Vulkan sampler is only released after in-flight work retires. The
label and handle table entry are removed immediately; the cache entry itself is
decremented by the deferred destroy path.
*/
vk_sampler_release :: proc(sampler: Sampler, loc := #caller_location) {
    impl := vk_sampler_get_impl(sampler, loc)
    if release_ref(impl) {
        device_impl := vk_device_get_impl(impl.device, loc)

        // Park the sampler against the next submission instead of destroying
        // it while recorded work may still reference it.
        resource: VK_Deferred_Resource = VK_Deferred_Sampler {
            cache       = &device_impl.sampler_cache,
            create_info = impl.create_info,
            sampler     = impl.vk_sampler,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
        vk_label_remove(&device_impl.labels, .Sampler, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.samplers, impl.handle)
    }
}

// -----------------------------------------------------------------------------
// Sampler Cache
// -----------------------------------------------------------------------------

/*
Maximum unique sampler capacity that still uses the cache.

Devices reporting a larger sampler allocation limit can create effectively
unbounded samplers, so the cache is disabled and each creation passes straight
through to Vulkan.
*/
VK_ENABLE_SAMPLER_CACHE_CUTOFF :: 1 << 20

/*
Canonical `vk.SamplerCreateInfo` fields keyed into the sampler cache.

The key is a dense 64-byte value so map lookups compare by value instead of
hashing a full create info with padding and pointers. Float fields are stored
as canonical bit patterns and fields Vulkan ignores for the current state are
zeroed before the key is built. `pNext` is not represented, so the cache path
requires it to be nil.
*/
VK_Sampler_Cache_Key :: struct #packed {
    // Sampler creation flags.
    flags:                    vk.SamplerCreateFlags,
    // Canonicalized `mipLodBias` bits; currently always `0.0`.
    mip_lod_bias_bits:        u32,
    // Canonicalized `maxAnisotropy` bits, zero when anisotropy is disabled.
    max_anisotropy_bits:      u32,
    // Canonicalized `minLod` bits.
    min_lod_bits:             u32,
    // Canonicalized `maxLod` bits.
    max_lod_bits:             u32,
    // Magnification filter.
    mag_filter:               vk.Filter,
    // Minification filter.
    min_filter:               vk.Filter,
    // Mipmap filter mode, kept separate from the minification filter.
    mipmap_mode:              vk.SamplerMipmapMode,
    // Addressing mode for the U axis.
    address_mode_u:           vk.SamplerAddressMode,
    // Addressing mode for the V axis.
    address_mode_v:           vk.SamplerAddressMode,
    // Addressing mode for the W axis.
    address_mode_w:           vk.SamplerAddressMode,
    // Comparison op, normalized to `.NEVER` when comparison is disabled.
    compare_op:               vk.CompareOp,
    // Border color, normalized when no axis uses clamp-to-border.
    border_color:             vk.BorderColor,
    // Whether anisotropic filtering is enabled.
    anisotropy_enable:        b32,
    // Whether comparison sampling is enabled.
    compare_enable:           b32,
    // Whether unnormalized texture coordinates are used.
    unnormalized_coordinates: b32,
}

// The packed key stays the size of sixteen 32-bit slots.
#assert(size_of(VK_Sampler_Cache_Key) == 16 * size_of(u32))

/*
Converts an `f32` into a bit pattern suitable for a cache key.

Negative zero folds into positive zero and every NaN folds into one canonical
quiet NaN, so values that behave identically do not split into separate cache
entries.
*/
vk_sampler_cache_f32_bits :: proc "contextless" (v: f32) -> u32 {
    // Fold -0.0 into +0.0 so both zeroes share a key.
    if v == 0 && math.sign_bit(v) {
        return 0
    }
    // Fold every NaN bit pattern onto one canonical quiet NaN.
    if math.is_nan(v) {
        return 0x7FC0_0000
    }
    return transmute(u32)v
}

/*
Builds the cache key for `info`, dropping fields Vulkan ignores.

Fields that only matter under certain flags are normalized so equivalent create
infos share an entry: `compareOp` is reset unless comparison is enabled,
`borderColor` is reset unless an axis clamps to border, and `maxAnisotropy` is
reset unless anisotropy is enabled. `mipmapMode` stays as-is because it selects
mip-level blending independently of the minification filter. The cache path
requires `info.pNext` to be nil because extension structs are not encoded in
the key.

Inputs:

- `info`: Vulkan sampler create info to canonicalize.
- `loc`: Caller location reported if `pNext` is unexpectedly set.

Returns:

- The packed, canonicalized cache key.
*/
vk_sampler_cache_key_from_create_info :: proc(
    info: ^vk.SamplerCreateInfo,
    loc := #caller_location,
) -> VK_Sampler_Cache_Key {
    // pNext must be nil for the cache path; otherwise extension structs would
    // alias different samplers onto the same key.
    ensure(info.pNext == nil, "VULKAN: [VK_Sampler_Cache_Key] does not encode [pNext]", loc)

    // compareOp is ignored unless compareEnable is set.
    compare_op := info.compareOp
    if !info.compareEnable {
        compare_op = .NEVER
    }

    // borderColor is only meaningful if any address mode is CLAMP_TO_BORDER.
    border_color := info.borderColor
    if info.addressModeU != .CLAMP_TO_BORDER &&
       info.addressModeV != .CLAMP_TO_BORDER &&
       info.addressModeW != .CLAMP_TO_BORDER {
        border_color = .FLOAT_TRANSPARENT_BLACK
    }

    // maxAnisotropy is ignored unless anisotropyEnable is set.
    max_anisotropy_bits: u32
    if info.anisotropyEnable {
        max_anisotropy_bits = vk_sampler_cache_f32_bits(info.maxAnisotropy)
    }

    // mipmapMode is always meaningful, so it is stored without normalization.
    return {
        flags                    = info.flags,
        mip_lod_bias_bits        = vk_sampler_cache_f32_bits(info.mipLodBias),
        max_anisotropy_bits      = max_anisotropy_bits,
        min_lod_bits             = vk_sampler_cache_f32_bits(info.minLod),
        max_lod_bits             = vk_sampler_cache_f32_bits(info.maxLod),
        mag_filter               = info.magFilter,
        min_filter               = info.minFilter,
        mipmap_mode              = info.mipmapMode,
        address_mode_u           = info.addressModeU,
        address_mode_v           = info.addressModeV,
        address_mode_w           = info.addressModeW,
        compare_op               = compare_op,
        border_color             = border_color,
        anisotropy_enable        = info.anisotropyEnable,
        compare_enable           = info.compareEnable,
        unnormalized_coordinates = info.unnormalizedCoordinates,
    }
}

/*
One cached Vulkan sampler and how many live sampler handles use it.

`ref_count` counts `Sampler` handles created for this create info, not
individual reference-count bumps on one handle: a cache hit increments it and
the deferred release path decrements it once per handle.
*/
VK_Sampler_Cache_Entry :: struct {
    // Vulkan sampler shared by every matching handle.
    sampler:   vk.Sampler,
    // Number of live handles using `sampler`.
    ref_count: u32,
}

/*
Map from canonical create-info keys to cached samplers.

Odin's map handles hashing and equality of the packed key struct, so no custom
hash or comparison procedure is needed.
*/
VK_Sampler_Cache_Map :: map[VK_Sampler_Cache_Key]VK_Sampler_Cache_Entry

/*
Per-device cache of live Vulkan samplers.

Some drivers cap unique sampler objects at a low number (often 4000), so
identical sampler descriptions are deduplicated and reference-counted instead
of creating a fresh `VkSampler` for every descriptor. When the device reports a
practically unbounded sampler limit, `passthrough` turns the cache off and
creation and destruction go straight to Vulkan.
*/
VK_Sampler_Cache :: struct {
    // Device that owns every cached Vulkan sampler.
    device:         Device,
    // Live cache entries keyed by canonical create info.
    samplers:       VK_Sampler_Cache_Map,
    // Maximum number of unique samplers allowed before creation is rejected.
    total_capacity: u32,
    // True when the cache is bypassed and every create makes a new sampler.
    passthrough:    bool,
    // Guards `samplers` and every entry's `ref_count`.
    mtx:            sync.Mutex,
}

/*
Initializes an empty sampler cache for `device`.

`total_capacity` is the device's sampler allocation limit; zero falls back to
the common 4000-sampler budget. Caches above `VK_ENABLE_SAMPLER_CACHE_CUTOFF`
are disabled because the device can create effectively unlimited samplers. The
map is allocated through `allocator`, which frees it in
`vk_sampler_cache_destroy`.
*/
vk_sampler_cache_init :: proc(
    self: ^VK_Sampler_Cache,
    device: Device,
    total_capacity: u32,
    allocator: runtime.Allocator,
) {
    self.device = device
    self.samplers = make(VK_Sampler_Cache_Map, allocator)
    // Treat a zero limit as the common 4000-sampler budget.
    self.total_capacity = total_capacity == 0 ? 4000 : total_capacity
    // Only disable the cache if the device can create an unbounded number of
    // samplers.
    self.passthrough = self.total_capacity > VK_ENABLE_SAMPLER_CACHE_CUTOFF
}

/*
Frees the sampler cache and destroys any cached samplers still alive.

Normal teardown has already drained the deferred queue, so any entry left here
belongs to a handle that was never released. Destroying those Vulkan objects
keeps device teardown from leaking them before the map storage is freed.
*/
vk_sampler_cache_destroy :: proc(self: ^VK_Sampler_Cache) {
    // Leftover entries only exist for handles that were never released; clean
    // up their Vulkan samplers before dropping the map.
    if !self.passthrough && len(self.samplers) > 0 {
        device_impl := vk_device_get_impl(self.device)
        for _, entry in self.samplers {
            device_impl.fp.DestroySampler(device_impl.vk_device, entry.sampler, nil)
        }
    }
    delete(self.samplers)
}

/*
Returns a Vulkan sampler matching `create_info`, creating one if needed.

Cache hits increment the entry's reference count and return the shared
`vk.Sampler`. On a miss the driver call runs outside the cache lock so a slow
create does not block other sampler lookups; the entry is re-checked before
inserting so a concurrent creator wins cleanly and the extra sampler is
destroyed. When the cache is full, validation reports an error and `{}` is
returned. In passthrough mode every call creates a fresh sampler.

Inputs:

- `self`: Device sampler cache.
- `create_info`: Fully populated Vulkan create info; `pNext` must be nil.
- `loc`: Caller location forwarded to Vulkan checks and error reporting.

Returns:

- The Vulkan sampler, or `{}` when the cache cannot hold another sampler.
*/
vk_sampler_cache_create_sampler :: proc(
    self: ^VK_Sampler_Cache,
    create_info: ^vk.SamplerCreateInfo,
    loc := #caller_location,
) -> vk.Sampler {
    // Wrap the two driver calls used by both the cached and passthrough paths.
    create_sampler :: proc(
        device: Device,
        create_info: ^vk.SamplerCreateInfo,
        loc := #caller_location,
    ) -> vk.Sampler {
        device_impl := vk_device_get_impl(device, loc)
        vk_sampler: vk.Sampler
        // Creation failure is fatal; vk_check panics with the result.
        vk_check(
            device_impl.fp.CreateSampler(device_impl.vk_device, create_info, nil, &vk_sampler),
            loc = loc,
        )
        return vk_sampler
    }

    create_sampler_destroy :: proc(device: Device, sampler: vk.Sampler, loc := #caller_location) {
        device_impl := vk_device_get_impl(device, loc)
        device_impl.fp.DestroySampler(device_impl.vk_device, sampler, nil)
    }

    if self.passthrough {
        // Bypass the map entirely when the device limit is practically unbounded.
        return create_sampler(self.device, create_info, loc)
    }

    key := vk_sampler_cache_key_from_create_info(create_info, loc)

    // Check the cache, then create outside the lock so a slow driver call does
    // not serialize every sampler creation. Re-check on insert: another thread
    // may have created the same sampler in the meantime.
    sync.lock(&self.mtx)
    if entry, ok := &self.samplers[key]; ok {
        // Copy the handle while locked; the entry can disappear after unlock.
        sampler := entry.sampler
        entry.ref_count += 1
        sync.unlock(&self.mtx)
        return sampler
    }
    if u32(len(self.samplers)) >= self.total_capacity {
        sync.unlock(&self.mtx)
        gpu_report_validation_error(
            self.device,
            "no more unique samplers fit the device sampler cache",
            loc,
        )
        return {}
    }
    sync.unlock(&self.mtx)

    // Create without holding the cache lock.
    vk_sampler := create_sampler(self.device, create_info, loc)

    sync.lock(&self.mtx)
    if entry, ok := &self.samplers[key]; ok {
        // Another thread inserted this key while the sampler was being created.
        // Keep the cached one, boost its count and discard the duplicate.
        sampler := entry.sampler
        entry.ref_count += 1
        sync.unlock(&self.mtx)
        create_sampler_destroy(self.device, vk_sampler, loc)
        return sampler
    }
    if u32(len(self.samplers)) >= self.total_capacity {
        // The cache filled up while the sampler was being created.
        sync.unlock(&self.mtx)
        create_sampler_destroy(self.device, vk_sampler, loc)
        gpu_report_validation_error(
            self.device,
            "no more unique samplers fit the device sampler cache",
            loc,
        )
        return {}
    }
    self.samplers[key] = VK_Sampler_Cache_Entry {
        sampler   = vk_sampler,
        ref_count = 1,
    }
    sync.unlock(&self.mtx)

    return vk_sampler
}

/*
Drops one cache reference for a sampler and destroys it at zero uses.

In passthrough mode `provided_sampler` is destroyed directly. Otherwise the
entry is looked up by `create_info`, checked against `provided_sampler`, and its
reference count decremented; when the count reaches zero the key is removed and
the Vulkan sampler is destroyed outside the cache lock. Mismatched create infos
or already-removed entries are invariant failures reported by `ensure`.

Inputs:

- `self`: Device sampler cache.
- `create_info`: Create info that was used when the sampler was created.
- `provided_sampler`: Vulkan sampler returned by the matching create call.
- `loc`: Caller location used by the lookup and invariant checks.
*/
vk_sampler_cache_destroy_sampler :: proc(
    self: ^VK_Sampler_Cache,
    create_info: ^vk.SamplerCreateInfo,
    provided_sampler: vk.Sampler,
    loc := #caller_location,
) {
    device_impl := vk_device_get_impl(self.device, loc)

    if self.passthrough {
        // No cache entry exists in passthrough mode, so destroy directly.
        device_impl.fp.DestroySampler(device_impl.vk_device, provided_sampler, nil)
        return
    }

    key := vk_sampler_cache_key_from_create_info(create_info, loc)

    should_destroy := false
    sync.lock(&self.mtx)

    entry, entry_ok := &self.samplers[key]

    // The deferred release path must always find the exact sampler it created.
    ensure(
        entry_ok,
        "VULKAN: Trying to destroy a sampler that does not exist in the cache. " +
        "\n\tEither [create_info] does not match the one used at create time, or the " +
        "sampler was already fully released.",
        loc,
    )
    ensure(
        entry.sampler == provided_sampler,
        "VULKAN: Provided sampler handle does not match the cached one for this key.",
        loc,
    )
    ensure(
        entry.ref_count > 0,
        "VULKAN: Sampler cache entry reference count is already zero.",
        loc,
    )

    // Drop this handle's cache reference; remove the key on the last user.
    entry.ref_count -= 1
    if entry.ref_count == 0 {
        delete_key(&self.samplers, key)
        should_destroy = true
    }
    sync.unlock(&self.mtx)

    // Destroy outside the cache lock: the driver call can block.
    if should_destroy {
        device_impl.fp.DestroySampler(device_impl.vk_device, provided_sampler, nil)
    }
}
