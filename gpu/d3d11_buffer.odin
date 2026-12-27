#+build windows
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:mem"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"

// Vendor
import "vendor:directx/d3d11"

/*
D3D11 buffer storage, mapping and lifetime.

A D3D11 buffer can back its data with several storage variants (staging,
CPU-writable/DYNAMIC or GPU/DEFAULT constant/non-constant buffers). This file
creates and synchronizes those storages, implements WebGPU map/unmap and host
write paths, caches raw SRV/UAV views, tracks initialization and host-shadow
mirrors, and releases COM resources through the deferred queue.
*/

/*
Handle identifying a buffer in the D3D11 device table.

The handle is distinct from other handle-map keys so it cannot be confused with
another resource.
*/
D3D11_Buffer_Handle :: distinct hm.Handle64

/*
Handle-to-implementation table for D3D11 buffers.

Maps each public `Buffer` handle to its `D3D11_Buffer_Impl` for the lifetime of
the owning device.
*/
D3D11_DHM_Buffers :: DHM_Resource(D3D11_Buffer_Impl, D3D11_Buffer_Handle)

/*
Storage variant used to back a D3D11 buffer.

A buffer can hold one storage of each kind, lazily created when a path needs it.
*/
D3D11_Buffer_Storage_Type :: enum u8 {
    // STAGING storage used for readback and synchronization copies.
    Staging,
    // DYNAMIC constant buffer updated from the host.
    CPU_Writable_Constant_Buffer,
    // DEFAULT constant buffer usable as a GPU copy destination.
    GPU_Copy_Dst_Constant_Buffer,
    // DYNAMIC non-constant buffer updated from the host.
    CPU_Writable_Non_Constant_Buffer,
    // DEFAULT non-constant buffer used for GPU reads/writes.
    GPU_Writable_Non_Constant_Buffer,
}

/*
Number of storage variants indexed by `D3D11_Buffer_Storage_Type`.
*/
D3D11_MAX_BUFFER_STORAGES :: 5

/*
Maximum visible size of a buffer emulated as a CPU-side upload shadow.

Larger Map_Write buffers use GPU/DYNAMIC storage instead of emulation.
*/
D3D11_MAX_CPU_UPLOAD_BUFFER_SIZE :: 64 * 1024

/*
One lazily created native D3D11 buffer storage for a core buffer.

Tracks the COM buffer, its content revision, the storage role and capability
flags used for mapping and raw UAV clears.
*/
D3D11_Buffer_Storage :: struct {
    // Native D3D11 buffer for this storage variant, or nil until created.
    d3d_buffer:       ^d3d11.IBuffer,
    // Content revision last written to this storage.
    revision:         u64,
    // Storage variant represented by this entry.
    storage_type:     D3D11_Buffer_Storage_Type,
    // True when this DEFAULT storage was created with CPU_ACCESS_READ|WRITE
    // through the D3D11.1 MapOnDefaultBuffers path.
    mappable_default: bool,
    // True when the storage was created with UNORDERED_ACCESS +
    // BUFFER_ALLOW_RAW_VIEWS and can be targeted by a raw UAV ClearView.
    supports_raw_uav: bool,
}

/*
Cache key identifying a raw buffer SRV or UAV view.

Views are keyed by the backing native buffer, byte offset and byte size so a
view can be reused across blit and copy paths.
*/
D3D11_Buffer_View_Key :: struct {
    // Native D3D11 buffer that backs the view.
    d3d_buffer: ^d3d11.IBuffer,
    // Byte offset of the view inside the buffer.
    offset:     u64,
    // Byte size of the view.
    size:       u64,
}

/*
One contiguous index range that contains no primitive restart value.
*/
D3D11_Index_Restart_Run :: struct {
    // First index value in the run.
    first_index: u32,
    // Number of consecutive indices in the run.
    index_count: u32,
}

/*
Cached primitive-restart analysis for an index buffer.

Stores the source revision and binding range plus the parsed runs of indices
that avoid the restart value, allowing strip-restart emulation to reuse the
scan while the buffer contents and binding are unchanged.
*/
D3D11_Index_Restart_Cache :: struct {
    // Whether the cached analysis matches the current binding and contents.
    valid:            bool,
    // Revision of the source storage when the runs were parsed.
    revision:         u64,
    // Storage variant whose revision was recorded.
    storage_type:     D3D11_Buffer_Storage_Type,
    // Whether the buffer had a last-updated storage at parse time.
    has_last_updated: bool,
    // Byte offset of the analyzed index binding.
    index_offset:     u64,
    // First index argument used for the analysis.
    first_index:      u32,
    // Number of indices analyzed.
    index_count:      u32,
    // Index element format used by the analysis.
    format:           Index_Format,
    // Parsed runs of indices that avoid primitive restart.
    runs:             [dynamic]D3D11_Index_Restart_Run,
}

/*
Recorded state for one D3D11 buffer.

The shared base holds public size/usage/tracker state; the rest owns storage
variants, cached views, upload-shadow data, index-restart analysis and the
optional host-shadow mirror used for CPU reads during replay.
*/
D3D11_Buffer_Impl :: struct {
    // Shared buffer fields: device, size, usage, tracking and refcount.
    using base: _Buffer_Impl,

    // Key of this buffer in the device buffer table.
    handle:                D3D11_Buffer_Handle,
    // Owned debug label text.
    label:                 string,
    // Lazily created storage variants indexed by storage type.
    storages:              [D3D11_MAX_BUFFER_STORAGES]D3D11_Buffer_Storage,
    // Storage variant holding the latest authoritative contents.
    last_updated_storage:  D3D11_Buffer_Storage_Type,
    // Storage variant currently mapped by the application.
    mappable_storage:      D3D11_Buffer_Storage_Type,
    // Storage currently mapped by internal temporary read/write helpers.
    temporary_map_storage: D3D11_Buffer_Storage_Type,
    // Whether any storage has been written yet.
    has_last_updated:      bool,
    // Whether `mappable_storage` holds an active native mapping.
    has_mappable:          bool,
    // Whether contents live in an emulated CPU-side upload shadow.
    is_upload:             bool,
    // Host shadow bytes for upload-emulated buffers.
    upload_data:           []u8,
    // Whether the GPU storage has been zero-initialized.
    gpu_initialized:       bool,
    // Cached raw buffer SRVs keyed by native storage/range.
    srv_cache:             map[D3D11_Buffer_View_Key]^d3d11.IShaderResourceView,
    // Cached raw buffer UAVs keyed by native storage/range.
    uav_cache:             map[D3D11_Buffer_View_Key]^d3d11.IUnorderedAccessView,
    // Cached primitive-restart analysis for index reads.
    index_restart_cache:   D3D11_Index_Restart_Cache,
    // Optional CPU mirror of a buffer's visible bytes for CPU reads done
    // during replay (strip-restart indices, indirect/count arguments). Only
    // buffers with .Index/.Indirect usage and host writes use slots in the
    // device's inline shadow pool; no per-buffer heap.
    // Whether a CPU-read path has observed this buffer's shadow.
    host_shadow_seen:      bool,
    // Shadow pool token: 0 = none, otherwise slot index + 1 or small token.
    host_shadow_slot:      u32,
    // Whether the shadow bytes currently mirror the authoritative contents.
    host_shadow_valid:     bool,
}

/*
Returns the shared `_Buffer_Impl` portion of a buffer.

Inputs:

- `buffer`: Buffer handle to resolve.

Returns:

- Pointer to the shared buffer header.

Note:

- Panics through `d3d11_buffer_get_impl` when the handle is invalid.
*/
@(require_results)
d3d11_buffer_get_internal_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    return d3d11_buffer_get_impl(buffer, loc)
}

/*
Returns shared buffer metadata when `buffer` is live, or nil for a stale handle.

Inputs:

- `buffer`: Public buffer handle to inspect.

Returns:

- Shared `_Buffer_Impl`, or `nil` when the handle is empty, stale or has no
  device.

Note:

- Probes the device table without panicking.
*/
@(require_results)
d3d11_buffer_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    // Empty and device-less handles cannot name a live buffer.
    if buffer == {} || buffer.device == nil {
        return nil
    }
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    // Probe once without panicking so stale handles return nil.
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Resolves a buffer handle to its D3D11 implementation.

Inputs:

- `buffer`: Buffer handle to look up in its device table.

Returns:

- Pointer to the live `D3D11_Buffer_Impl`.

Note:

- Panics when the handle is empty or stale.
*/
@(require_results)
d3d11_buffer_get_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^D3D11_Buffer_Impl {
    // Reject null handles before resolving the device table entry.
    assert_contextless(buffer != {}, "invalid buffer", loc)
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    return get_handle_impl(&device_impl.buffers, buffer.handle, loc)
}

/*
Returns the tracker index assigned to a buffer.

Inputs:

- `buffer`: Buffer whose tracker index is queried.

Returns:

- The buffer's dense tracker index.
*/
d3d11_buffer_tracker_index :: proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> Tracker_Index {
    return d3d11_buffer_get_impl(buffer, loc).tracker_index
}

// -----------------------------------------------------------------------------
// Storage management
// -----------------------------------------------------------------------------

/*
Reports whether a buffer can be emulated with a CPU-side upload shadow.

Inputs:

- `usage`: Public buffer usage set.
- `visible_size`: Application-visible buffer size in bytes.

Returns:

- `true` when usage is limited to Map_Write (and optionally Copy_Src) and the
  visible size fits `D3D11_MAX_CPU_UPLOAD_BUFFER_SIZE`; `false` otherwise.

Note:

- Emulated upload buffers keep zeroed host memory and create D3D storage lazily.
*/
d3d11_buffer_can_emulate_upload :: proc "contextless" (
    usage: Buffer_Usages,
    visible_size: u64,
) -> bool {
    // Only Map_Write buffers that may also be copied out can use the shadow.
    if .Map_Write not_in usage {
        return false
    }
    if (usage &~ Buffer_Usages{.Map_Write, .Copy_Src}) != {} {
        return false
    }
    return visible_size <= D3D11_MAX_CPU_UPLOAD_BUFFER_SIZE
}

/*
Returns the aligned byte size of a buffer's native D3D11 storage.

Inputs:

- `impl`: Buffer implementation whose size and usage are inspected.

Returns:

- Storage size aligned to 256 bytes for uniform buffers, or 16 bytes otherwise,
  with a minimum of 4 bytes and 12 bytes for indirect buffers.
*/
d3d11_buffer_storage_size :: proc "contextless" (impl: ^D3D11_Buffer_Impl) -> u64 {
    // Keep a 4-byte minimum, then apply usage-specific alignment/minimum rules.
    size := max(impl.size, u64(4))
    if .Uniform in impl.usage {
        // SetConstantBuffers1 counts are 16-constant (256-byte) aligned.
        return align_size(size, 256)
    }
    if .Indirect in impl.usage {
        // The debug layer requires indirect buffers to be at least 12 bytes.
        size = max(size, u64(12))
    }
    return align_size(size, 16)
}

/*
Reports whether a buffer is eligible for the D3D11.1 MapOnDefaultBuffers path.

Inputs:

- `impl`: Buffer implementation to inspect.

Returns:

- `true` when the buffer is not upload-emulated, the device path and adapter
  capability are enabled, usage excludes uniform/vertex/index/indirect, and the
  requested map mode is allowed; `false` otherwise.

Note:

- Buffers with uniform/vertex/index/indirect usage are excluded.
- On non-UMA adapters Map_Write keeps the DYNAMIC path unless explicitly forced.
*/
d3d11_buffer_can_use_mappable_default :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) -> bool {
    // Upload-emulated buffers already hold a CPU shadow; check device paths.
    if impl.is_upload {
        return false
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    if !device_impl.paths.use_map_on_default_buffers {
        return false
    }
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    if !adapter_impl.caps.supports_map_on_default_buffer {
        return false
    }
    usage := impl.usage
    if .Uniform in usage || .Vertex in usage || .Index in usage || .Indirect in usage {
        return false
    }
    if .Map_Write not_in usage && .Map_Read not_in usage {
        return false
    }
    if .Map_Write in usage && !device_impl.paths.mappable_default_map_write {
        return false
    }
    return true
}

/*
Reports whether a storage variant can be the destination of a resource copy.

Inputs:

- `storage`: Storage variant to inspect.

Returns:

- `true` for GPU copy-destination constant buffers, GPU-writable non-constant
  buffers and staging buffers; `false` for CPU-writable DYNAMIC storage.
*/
d3d11_buffer_storage_supports_copy_dst :: proc "contextless" (
    storage: ^D3D11_Buffer_Storage,
) -> bool {
    // DEFAULT GPU storages and staging buffers accept direct resource copies.
    #partial switch storage.storage_type {
    case .GPU_Copy_Dst_Constant_Buffer, .GPU_Writable_Non_Constant_Buffer, .Staging:
        return true
    }
    return false
}

/*
Computes the effective buffer usage set for D3D11 path selection.

Inputs:

- `impl`: Buffer implementation whose usage is inspected.

Returns:

- The public/backend usage set, with `.Copy_Src` added when a GPU-writable
  storage or indirect buffer is also CPU-visible.

Note:

- The added Copy_Src permits a staging/readback path without changing the
  public usage.
*/
d3d11_buffer_effective_uses :: proc "contextless" (impl: ^D3D11_Buffer_Impl) -> Buffer_Uses {
    uses := impl.usage
    // GPU-visible storage/indirect reads that are also CPU-visible need Copy_Src.
    has_gpu_writable := (uses & Buffer_Uses{.Storage_Read_Write, .Indirect}) != {}
    has_cpu_visible := .Map_Read in uses || (uses & BUFFER_USES_STAGING) == BUFFER_USES_STAGING
    if has_gpu_writable && has_cpu_visible {
        uses |= {.Copy_Src}
    }
    return uses
}

/*
Returns the requested storage variant, creating its native buffer on first use.

Inputs:

- `impl`: Buffer implementation owning the storage array.
- `storage_type`: Storage variant to create or reuse.

Returns:

- Pointer to the populated `D3D11_Buffer_Storage`.

Note:

- DYNAMIC constant/non-constant storages get CPU write access and bind flags;
  DEFAULT GPU storage gets device-local flags and optional mappable-default
  CPU access; staging storage gets STAGING usage.
- Constant-buffer storages are capped at 64 KiB and have a minimum 16-byte
  width.
- `CreateBuffer` failure is fatal through `d3d_check`.
- Caller must hold the device context lock; internal helper.
*/
d3d11_buffer_get_or_create_storage_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage_type: D3D11_Buffer_Storage_Type,
    loc := #caller_location,
) -> ^D3D11_Buffer_Storage {
    storage := &impl.storages[storage_type]
    if storage.d3d_buffer != nil {
        return storage
    }

    device_impl := d3d11_device_get_impl(impl.device, loc)

    // Build the descriptor appropriate for the requested storage role.
    byte_width := u32(d3d11_buffer_storage_size(impl))
    desc := d3d11.BUFFER_DESC {
        ByteWidth           = byte_width,
        StructureByteStride = 0,
    }

    switch storage_type {
    case .CPU_Writable_Constant_Buffer:
        desc.Usage = .DYNAMIC
        desc.CPUAccessFlags = {.WRITE}
        desc.BindFlags = {.CONSTANT_BUFFER}
        desc.MiscFlags = {}

    case .GPU_Copy_Dst_Constant_Buffer:
        desc.Usage = .DEFAULT
        desc.CPUAccessFlags = {}
        desc.BindFlags = {.CONSTANT_BUFFER}
        desc.MiscFlags = {}

    case .CPU_Writable_Non_Constant_Buffer:
        non_uniform_usage := impl.usage & ~Buffer_Uses{.Uniform, .Storage_Read_Write}
        desc.Usage = .DYNAMIC
        desc.CPUAccessFlags = {.WRITE}
        desc.BindFlags = d3d11_ensure_nonzero_bind_flags(
            d3d11_conv_to_buffer_bind_flags(non_uniform_usage, loc),
        )
        desc.MiscFlags = d3d11_conv_to_buffer_misc_flags(non_uniform_usage, loc)

    case .GPU_Writable_Non_Constant_Buffer:
        non_uniform_usage :=
            d3d11_buffer_effective_uses(impl) & ~Buffer_Uses{.Uniform} & ~BUFFER_USES_MAPPABLE
        mappable_default := d3d11_buffer_can_use_mappable_default(impl, loc)
        desc.Usage = .DEFAULT
        desc.CPUAccessFlags = mappable_default ? d3d11.CPU_ACCESS_FLAGS{.READ, .WRITE} : {}
        desc.BindFlags = d3d11_ensure_nonzero_bind_flags(
            d3d11_conv_to_buffer_bind_flags(non_uniform_usage, loc),
        )
        desc.MiscFlags = d3d11_conv_to_buffer_misc_flags(non_uniform_usage, loc)
        storage.mappable_default = mappable_default

    case .Staging:
        desc.Usage = .STAGING
        desc.CPUAccessFlags = {.READ, .WRITE}
        desc.BindFlags = {}
        desc.MiscFlags = {}
    }

    if storage_type == .CPU_Writable_Constant_Buffer ||
       storage_type == .GPU_Copy_Dst_Constant_Buffer {
        // Constant buffer resources are limited to 64 KiB on D3D11.
        if desc.ByteWidth > 65536 {
            desc.ByteWidth = 65536
        }
        desc.ByteWidth = max(desc.ByteWidth, 16)
    }

    // Record raw-UAV capability before creating the native buffer.
    storage.supports_raw_uav =
        (.UNORDERED_ACCESS in desc.BindFlags) && (.BUFFER_ALLOW_RAW_VIEWS in desc.MiscFlags)
    d3d_buffer: ^d3d11.IBuffer
    d3d_check(
        device_impl.d3d_device->CreateBuffer(&desc, nil, &d3d_buffer),
        "D3D11: CreateBuffer failed",
        loc,
    )

    storage.d3d_buffer = d3d_buffer
    storage.storage_type = storage_type
    storage.revision = 0
    return storage
}

/*
Marks a storage variant as the latest authoritative buffer contents.

Inputs:

- `impl`: Buffer implementation to update.
- `storage_type`: Storage variant that received the new contents.

Note:

- Advances the storage revision and records it as `last_updated_storage`.
- Callers that mutate GPU-visible bytes must also invalidate any host-shadow
  mirror when the mutation did not come through the host-write shadow path.
*/
d3d11_buffer_mark_updated :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage_type: D3D11_Buffer_Storage_Type,
) {
    // Advance the storage revision and remember it as the authoritative copy.
    storage := &impl.storages[storage_type]
    storage.revision += 1
    impl.last_updated_storage = storage_type
    impl.has_last_updated = true
}

/*
Copies authoritative buffer contents into a target storage when needed.

Inputs:

- `impl`: Buffer implementation being synchronized.
- `storage_type`: Storage variant to synchronize as the destination.

Returns:

- Pointer to the synchronized destination storage.

Note:

- Returns immediately when no storage was updated yet, the target already holds
  the current revision, or the target is the same storage.
- Copy-destination storages use `CopyResource` or a bounded
  `CopySubresourceRegion` for constant buffers; DYNAMIC storages synchronize
  through staging and mapped copies.
- Caller must hold the device context lock.
*/
d3d11_buffer_sync_storage_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage_type: D3D11_Buffer_Storage_Type,
    loc := #caller_location,
) -> ^D3D11_Buffer_Storage {
    device_impl := d3d11_device_get_impl(impl.device, loc)
    ctx := device_impl.d3d_context

    dst := d3d11_buffer_get_or_create_storage_locked(impl, storage_type, loc)
    // Nothing to copy until a storage has authoritative contents.
    if !impl.has_last_updated {
        return dst
    }
    current_type := impl.last_updated_storage
    current := &impl.storages[current_type]
    if current_type == storage_type || current.d3d_buffer == nil {
        return dst
    }
    // Skip the copy when the destination already matches the revision.
    if dst.revision == current.revision && dst.d3d_buffer != nil {
        return dst
    }

    if d3d11_buffer_storage_supports_copy_dst(dst) {
        if dst.storage_type == .Staging && current.storage_type == .Staging {
            return dst
        }
        // Equal byte widths use CopyResource; mismatched constant storage uses
        // a bounded region copy.
        if current.storage_type == .GPU_Copy_Dst_Constant_Buffer ||
           current.storage_type == .CPU_Writable_Constant_Buffer ||
           (storage_type == .GPU_Copy_Dst_Constant_Buffer ||
                   storage_type == .CPU_Writable_Constant_Buffer) {
            copy_size := min(d3d11_buffer_storage_size(impl), 65536)
            src_box := d3d11.BOX {
                left   = 0,
                top    = 0,
                front  = 0,
                right  = u32(copy_size),
                bottom = 1,
                back   = 1,
            }
            ctx->CopySubresourceRegion(dst.d3d_buffer, 0, 0, 0, 0, current.d3d_buffer, 0, &src_box)
        } else {
            ctx->CopyResource(dst.d3d_buffer, current.d3d_buffer)
        }
        dst.revision = current.revision
        return dst
    }

    // Slow path: dst cannot be a CopyResource target (e.g. DYNAMIC storage).
    // Sync through Staging, then Map/copy.
    staging := d3d11_buffer_get_or_create_storage_locked(impl, .Staging, loc)
    if staging.revision != current.revision {
        if dst.storage_type == .Staging {
            // Copy through a region copy when sizes differ; normal sizes match.
            if d3d11_buffer_storage_size(impl) <= 65536 ||
               !(storage_type == .GPU_Copy_Dst_Constant_Buffer ||
                       storage_type == .CPU_Writable_Constant_Buffer) {
                ctx->CopyResource(staging.d3d_buffer, current.d3d_buffer)
            } else {
                src_box := d3d11.BOX {
                    left   = 0,
                    top    = 0,
                    front  = 0,
                    right  = 65536,
                    bottom = 1,
                    back   = 1,
                }
                ctx->CopySubresourceRegion(
                    staging.d3d_buffer,
                    0,
                    0,
                    0,
                    0,
                    current.d3d_buffer,
                    0,
                    &src_box,
                )
            }
            staging.revision = current.revision
        } else {
            src_box := d3d11.BOX {
                left   = 0,
                top    = 0,
                front  = 0,
                right  = u32(d3d11_buffer_storage_size(impl)),
                bottom = 1,
                back   = 1,
            }
            ctx->CopySubresourceRegion(
                staging.d3d_buffer,
                0,
                0,
                0,
                0,
                current.d3d_buffer,
                0,
                &src_box,
            )
            staging.revision = current.revision
        }
    }

    mapped_src: d3d11.MAPPED_SUBRESOURCE
    d3d_check(
        ctx->Map(staging.d3d_buffer, 0, .READ, {}, &mapped_src),
        "D3D11: Map(staging READ) failed",
        loc,
    )

    mapped_dst: d3d11.MAPPED_SUBRESOURCE
    hr := ctx->Map(dst.d3d_buffer, 0, .WRITE_DISCARD, {}, &mapped_dst)
    if win32.SUCCEEDED(hr) {
        mem.copy(mapped_dst.pData, mapped_src.pData, int(d3d11_buffer_storage_size(impl)))
        ctx->Unmap(dst.d3d_buffer, 0)
    }
    ctx->Unmap(staging.d3d_buffer, 0)

    d3d_check(hr, "D3D11: Map(dynamic WRITE_DISCARD) failed", loc)
    dst.revision = current.revision
    return dst
}

/*
Clears a byte range of GPU storage to zero.

Inputs:

- `impl`: Buffer implementation owning the storage.
- `storage`: GPU storage to clear.
- `start`: First byte offset to clear.
- `end`: One past the last byte offset to clear.

Note:

- Invalidates any host-shadow mirror.
- Uses D3D11.1 `ClearView` on a cached raw UAV when enabled, supported and
  alignment allows; otherwise falls back to the zero-staging copy helper.
- Caller must hold the device context lock; internal helper.
*/
d3d11_buffer_clear_storage_range_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage: ^D3D11_Buffer_Storage,
    start, end: u64,
    loc := #caller_location,
) {
    if storage == nil || storage.d3d_buffer == nil || end <= start {
        return
    }
    d3d11_buffer_invalidate_host_shadow(impl)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    if device_impl.paths.use_clear_view &&
       device_impl.d3d_context1 != nil &&
       storage.supports_raw_uav &&
       start % 4 == 0 {
        aligned_end := d3d11_align_size(end, 4)
        // Rounding up is only allowed into the buffer's padding, never into
        // user-visible bytes beyond the cleared range.
        if aligned_end <= d3d11_buffer_storage_size(impl) &&
           (aligned_end == end || end >= impl.visible_size) {
            uav := d3d11_buffer_get_or_create_uav_for_storage_locked(
                impl,
                storage,
                start,
                end - start,
                loc,
            )
            if uav != nil {
                color: [4]f32
                device_impl.d3d_context1->ClearView(cast(^d3d11.IView)uav, &color, nil, 0)
                device_impl.clear_view_calls += 1
                return
            }
        }
    }
    d3d11_device_clear_buffer_range_locked(device_impl, storage.d3d_buffer, start, end, loc)
}

/*
Ensures a GPU-backed buffer has been zero-initialized once.

Inputs:

- `impl`: Buffer implementation whose initialization state is checked.

Note:

- When `gpu_initialized` is false, clears the GPU-writable storage, marks it
  updated, records the initialization tracker range and sets the flag.
- Caller must hold the device context lock.
*/
d3d11_buffer_ensure_zero_initialized_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) {
    // Already initialized GPU storage needs no further work.
    if impl.gpu_initialized {
        return
    }
    // Clear the GPU storage once and record the initialized range.
    storage := d3d11_buffer_get_or_create_storage_locked(
        impl,
        .GPU_Writable_Non_Constant_Buffer,
        loc,
    )
    d3d11_buffer_clear_storage_range_locked(impl, storage, 0, impl.size, loc)
    d3d11_buffer_mark_updated(impl, .GPU_Writable_Non_Constant_Buffer)
    buffer_init_tracker_mark_initialized(&impl.init, 0, impl.size)
    impl.gpu_initialized = true
}

/*
Maps a byte range of the authoritative buffer contents for CPU reading.

Inputs:

- `impl`: Buffer implementation to read.
- `offset`: First visible byte offset to map.
- `size`: Number of bytes to map; zero returns a nil pointer with `ok == true`.

Returns:

- `ptr`: Pointer to the mapped bytes, or `nil` on failure.
- `ok`: `true` when the range was mapped; `false` when bounds or mapping failed.

Note:

- Upload buffers return their host memory directly.
- GPU buffers ensure zero initialization, then use the mappable-default READ
  path when eligible or copy only the requested aligned range into staging.
- Call `d3d11_buffer_unmap_read_range_locked` when done; caller holds the
  context lock.
*/
d3d11_buffer_map_read_range_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> (
    ptr: rawptr,
    ok: bool,
) {
    // Empty ranges map successfully without touching storage.
    if size == 0 {
        return nil, true
    }
    if offset > impl.visible_size || size > impl.visible_size - offset {
        return nil, false
    }
    if impl.is_upload {
        if offset > u64(len(impl.upload_data)) || size > u64(len(impl.upload_data)) - offset {
            return nil, false
        }
        return rawptr(uintptr(raw_data(impl.upload_data)) + uintptr(offset)), true
    }

    device_impl := d3d11_device_get_impl(impl.device, loc)
    ctx := device_impl.d3d_context
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)

    storage_capacity := d3d11_buffer_storage_size(impl)
    if offset > storage_capacity || size > storage_capacity - offset {
        return nil, false
    }

    // Prefer mapping the default CPU-mappable storage when available.
    if d3d11_buffer_can_use_mappable_default(impl, loc) {
        storage := d3d11_buffer_sync_storage_locked(impl, .GPU_Writable_Non_Constant_Buffer, loc)
        if storage == nil || storage.d3d_buffer == nil {
            return nil, false
        }
        mapped: d3d11.MAPPED_SUBRESOURCE
        if ctx->Map(storage.d3d_buffer, 0, .READ, {}, &mapped) != win32.S_OK {
            return nil, false
        }
        impl.temporary_map_storage = .GPU_Writable_Non_Constant_Buffer
        return rawptr(uintptr(mapped.pData) + uintptr(offset)), true
    }

    // Otherwise use staging, copying only the requested aligned range.
    staging: ^D3D11_Buffer_Storage
    if impl.has_last_updated &&
       impl.last_updated_storage == .Staging &&
       impl.storages[D3D11_Buffer_Storage_Type.Staging].d3d_buffer != nil {
        staging = &impl.storages[D3D11_Buffer_Storage_Type.Staging]
    } else {
        staging = d3d11_buffer_get_or_create_storage_locked(impl, .Staging, loc)
        if staging == nil || staging.d3d_buffer == nil {
            return nil, false
        }
        if impl.has_last_updated {
            current := &impl.storages[impl.last_updated_storage]
            if current.d3d_buffer != nil &&
               current.d3d_buffer != staging.d3d_buffer &&
               staging.revision != current.revision {
                // Copy only the requested range. Align buffer box bounds to four
                // bytes, which D3D11 requires for buffer copies.
                start := offset & ~u64(3)
                end := min(d3d11_align_size(offset + size, 4), storage_capacity)
                if end > start && u64(u32(start)) == start && u64(u32(end)) == end {
                    src_box := d3d11.BOX {
                        left   = u32(start),
                        top    = 0,
                        front  = 0,
                        right  = u32(end),
                        bottom = 1,
                        back   = 1,
                    }
                    ctx->CopySubresourceRegion(
                        staging.d3d_buffer,
                        0,
                        u32(start),
                        0,
                        0,
                        current.d3d_buffer,
                        0,
                        &src_box,
                    )
                } else {
                    d3d11_buffer_sync_storage_locked(impl, .Staging, loc)
                }
            }
        }
    }

    mapped: d3d11.MAPPED_SUBRESOURCE
    if ctx->Map(staging.d3d_buffer, 0, .READ, {}, &mapped) != win32.S_OK {
        return nil, false
    }
    impl.temporary_map_storage = .Staging
    return rawptr(uintptr(mapped.pData) + uintptr(offset)), true
}

/*
Ends a temporary mapped read range.

Inputs:

- `impl`: Buffer implementation whose temporary mapping is released.

Note:

- Upload buffers are a no-op.
- Unmaps `temporary_map_storage` when its native buffer exists and resets the
  tracked storage type to staging.
*/
d3d11_buffer_unmap_read_range_locked :: proc(impl: ^D3D11_Buffer_Impl, loc := #caller_location) {
    // Upload buffers were never natively mapped.
    if impl.is_upload {
        return
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    storage := &impl.storages[impl.temporary_map_storage]
    // Release the native mapping when the temporary storage exists.
    if storage.d3d_buffer != nil {
        device_impl.d3d_context->Unmap(cast(^d3d11.IResource)storage.d3d_buffer, 0)
    }
    impl.temporary_map_storage = .Staging
}

/*
Frees the cached primitive-restart runs and clears validity.

Inputs:

- `impl`: Buffer implementation whose cache is freed.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_buffer_free_index_restart_cache :: proc(impl: ^D3D11_Buffer_Impl) {
    if impl.index_restart_cache.runs != nil {
        delete(impl.index_restart_cache.runs)
        impl.index_restart_cache.runs = nil
    }
    impl.index_restart_cache.valid = false
}

/*
Reports whether a buffer may keep a CPU host-shadow mirror.

Inputs:

- `impl`: Buffer implementation to inspect.

Returns:

- `true` when public usage includes Index or Indirect and excludes Storage;
  `false` otherwise.

Note:

- Writable storage/UAV buffers are excluded because the application can mutate
  them on the GPU; host-write mirroring is only valid for read-oriented inputs.
- Private file helper.
*/
@(private = "file")
d3d11_buffer_can_shadow_cpu_read :: proc(impl: ^D3D11_Buffer_Impl) -> bool {
    // Buffers the application can bind as writable storage/UAV cannot be
    // tracked by host-write mirroring; keep using GPU readback for those.
    // (Indirect buffers internally carry Storage_Read_Write for D3D bind flags
    // even when public usage lacks Storage, so check public_usage here.)
    return(
        (.Index in impl.public_usage || .Indirect in impl.public_usage) &&
        .Storage not_in impl.public_usage \
    )
}

/*
Marks the buffer's host-shadow mirror as stale.

Inputs:

- `impl`: Buffer implementation whose shadow validity is cleared.
*/
d3d11_buffer_invalidate_host_shadow :: proc(impl: ^D3D11_Buffer_Impl) {
    impl.host_shadow_valid = false
}

/*
Returns the device-pool shadow slice backing a buffer's host mirror.

Inputs:

- `device_impl`: Device owning the inline shadow slots.
- `impl`: Buffer implementation whose slot token and visible size are used.

Returns:

- Slice of the slot sized to `visible_size`, or `nil` when the token is invalid
  or the size does not fit the slot.
*/
d3d11_buffer_host_shadow_slice :: proc(
    device_impl: ^D3D11_Device_Impl,
    impl: ^D3D11_Buffer_Impl,
) -> []u8 {
    slot := impl.host_shadow_slot
    // Regular slot tokens are 1..D3D11_HOST_SHADOW_SLOT_COUNT.
    if slot >= 1 && slot <= D3D11_HOST_SHADOW_SLOT_COUNT {
        if impl.visible_size == 0 || impl.visible_size > D3D11_HOST_SHADOW_SLOT_SIZE {
            return nil
        }
        return device_impl.host_shadow_slots[int(slot - 1)][:int(impl.visible_size)]
    }
    // Small-slot tokens start at D3D11_HOST_SHADOW_SMALL_TOKEN_BASE.
    if slot >= D3D11_HOST_SHADOW_SMALL_TOKEN_BASE &&
       slot < D3D11_HOST_SHADOW_SMALL_TOKEN_BASE + D3D11_HOST_SHADOW_SMALL_SLOT_COUNT {
        if impl.visible_size == 0 || impl.visible_size > D3D11_HOST_SHADOW_SMALL_SLOT_SIZE {
            return nil
        }
        index := int(slot - D3D11_HOST_SHADOW_SMALL_TOKEN_BASE)
        return device_impl.host_shadow_small_slots[index][:int(impl.visible_size)]
    }
    return nil
}

/*
Reserves an inline device shadow slot for a buffer.

Inputs:

- `device_impl`: Device owning the shadow pool.
- `size`: Visible buffer size in bytes.

Returns:

- A slot token (`0` when none is available), where small slots use a dedicated
  token range and regular slots use index + 1.

Note:

- Uses the small-slot pool first when `size` fits it, then the general pool.
- Private file helper.
*/
@(private = "file")
d3d11_host_shadow_acquire :: proc(device_impl: ^D3D11_Device_Impl, size: u64) -> u32 {
    if size == 0 || size > D3D11_HOST_SHADOW_SLOT_SIZE {
        return 0
    }
    sync.guard(&device_impl.host_shadow_mtx)
    // Try compact small slots first, then fall back to regular slots.
    if size <= D3D11_HOST_SHADOW_SMALL_SLOT_SIZE {
        for i in 0 ..< D3D11_HOST_SHADOW_SMALL_SLOT_COUNT {
            bit := u32(1) << u32(i)
            if device_impl.host_shadow_small_used & bit == 0 {
                device_impl.host_shadow_small_used |= bit
                return D3D11_HOST_SHADOW_SMALL_TOKEN_BASE + u32(i)
            }
        }
    }
    for i in 0 ..< D3D11_HOST_SHADOW_SLOT_COUNT {
        bit := u32(1) << u32(i)
        if device_impl.host_shadow_used & bit == 0 {
            device_impl.host_shadow_used |= bit
            return u32(i) + 1
        }
    }
    return 0
}

/*
Releases a buffer's inline host-shadow slot back to the device pool.

Inputs:

- `impl`: Buffer implementation to detach from its slot.
- `device_impl`: Device owning the shadow pool.

Note:

- Clears the corresponding used bit under `host_shadow_mtx`, resets the slot
  token to zero and invalidates the shadow.
- Private file helper.
*/
@(private = "file")
d3d11_buffer_release_host_shadow :: proc(
    impl: ^D3D11_Buffer_Impl,
    device_impl: ^D3D11_Device_Impl,
) {
    slot := impl.host_shadow_slot
    // Clear the matching used bit for either regular or small slot tokens.
    if slot != 0 {
        if slot <= D3D11_HOST_SHADOW_SLOT_COUNT {
            sync.guard(&device_impl.host_shadow_mtx)
            device_impl.host_shadow_used &= ~(u32(1) << (slot - 1))
        } else if slot >= D3D11_HOST_SHADOW_SMALL_TOKEN_BASE &&
           slot < D3D11_HOST_SHADOW_SMALL_TOKEN_BASE + D3D11_HOST_SHADOW_SMALL_SLOT_COUNT {
            sync.guard(&device_impl.host_shadow_mtx)
            device_impl.host_shadow_small_used &= ~(u32(1) <<
                (slot - D3D11_HOST_SHADOW_SMALL_TOKEN_BASE))
        }
        impl.host_shadow_slot = 0
    }
    impl.host_shadow_valid = false
}

/*
Seeds a buffer's host-shadow mirror with a full snapshot.

Inputs:

- `impl`: Buffer implementation receiving the shadow.
- `device_impl`: Device owning the shadow pool.
- `data`: Source bytes; must cover at least `visible_size`.

Returns:

- `true` when the shadow was filled and marked valid; `false` when the buffer
  is ineligible, too large, the slot is unavailable or the slice is invalid.

Note:

- Acquires a slot lazily when the buffer has none yet.
*/
d3d11_buffer_seed_host_shadow_full :: proc(
    impl: ^D3D11_Buffer_Impl,
    device_impl: ^D3D11_Device_Impl,
    data: []u8,
) -> bool {
    // Reject undersized sources, oversized buffers or ineligible usage.
    if len(data) < int(impl.visible_size) ||
       impl.visible_size == 0 ||
       impl.visible_size > D3D11_HOST_SHADOW_SLOT_SIZE ||
       !d3d11_buffer_can_shadow_cpu_read(impl) {
        return false
    }
    // Acquire a pool slot lazily when the buffer has none yet.
    if impl.host_shadow_slot == 0 {
        slot := d3d11_host_shadow_acquire(device_impl, impl.visible_size)
        if slot == 0 {
            return false
        }
        impl.host_shadow_slot = slot
    }
    shadow := d3d11_buffer_host_shadow_slice(device_impl, impl)
    if shadow == nil {
        return false
    }
    // Copy the full visible snapshot and mark the mirror valid.
    copy(shadow, data[:int(impl.visible_size)])
    impl.host_shadow_valid = true
    return true
}

/*
Mirrors host writes into the optional buffer shadow.

Inputs:

- `impl`: Buffer implementation receiving the write.
- `device_impl`: Device owning the shadow pool.
- `offset`: Byte offset of the write within the buffer.
- `data`: Bytes written by the host.

Note:

- A valid shadow is updated in place for full or partial writes.
- A previously unseen shadow is acquired on a full overwrite only when the
  buffer has been observed by a CPU-read path.
- If the pool is exhausted or the buffer exceeds the slot size, the shadow
  stays disabled and reads fall back to GPU readback.
- Private file helper.
*/
@(private = "file")
d3d11_buffer_update_host_shadow_host_write :: proc(
    impl: ^D3D11_Buffer_Impl,
    device_impl: ^D3D11_Device_Impl,
    offset: u64,
    data: []u8,
) {
    // Ignore empty writes, oversized buffers or ineligible usage.
    if len(data) == 0 ||
       impl.visible_size == 0 ||
       impl.visible_size > D3D11_HOST_SHADOW_SLOT_SIZE ||
       !d3d11_buffer_can_shadow_cpu_read(impl) {
        return
    }
    // Update an already-valid shadow in place for partial or full writes.
    if impl.host_shadow_valid && impl.host_shadow_slot != 0 {
        shadow := d3d11_buffer_host_shadow_slice(device_impl, impl)
        if shadow == nil || offset >= impl.visible_size {
            return
        }
        n := min(u64(len(data)), impl.visible_size - offset)
        copy(shadow[int(offset):int(offset + n)], data[:int(n)])
        return
    }
    // Otherwise seed only on a full overwrite after a CPU-read observation.
    if !impl.host_shadow_seen || offset != 0 || u64(len(data)) < impl.visible_size {
        return
    }
    d3d11_buffer_seed_host_shadow_full(impl, device_impl, data)
}

/*
Returns a GPU-writable non-constant storage synchronized with authoritative data.

Inputs:

- `impl`: Buffer implementation whose storage is requested.
- `for_write`: Reserved write-path hint (currently both reads and writes use the
  same synchronized GPU storage).

Returns:

- Pointer to the synchronized GPU-writable storage.

Note:

- Ensures zero initialization before synchronization.
- Caller must hold the device context lock.
*/
d3d11_buffer_get_gpu_storage_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    for_write := false,
    loc := #caller_location,
) -> ^D3D11_Buffer_Storage {
    // Ensure initialized storage holds the latest authoritative contents.
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
    storage := d3d11_buffer_sync_storage_locked(impl, .GPU_Writable_Non_Constant_Buffer, loc)
    return storage
}

/*
Returns a GPU copy-destination constant-buffer storage synchronized with
authoritative data.

Inputs:

- `impl`: Buffer implementation whose constant storage is requested.

Returns:

- Pointer to the synchronized constant-buffer storage.

Note:

- Ensures zero initialization before synchronization.
*/
d3d11_buffer_get_constant_storage_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) -> ^D3D11_Buffer_Storage {
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
    return d3d11_buffer_sync_storage_locked(impl, .GPU_Copy_Dst_Constant_Buffer, loc)
}

/*
Marks a storage write through the standard revision path.

Inputs:

- `impl`: Buffer implementation to update.
- `storage_type`: Storage variant that received the write.
*/
d3d11_buffer_mark_write_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage_type: D3D11_Buffer_Storage_Type,
) {
    d3d11_buffer_mark_updated(impl, storage_type)
}

/*
Writes host bytes into a buffer range.

Inputs:

- `dst`: Destination buffer implementation.
- `offset`: Byte offset within the buffer.
- `data`: Source bytes to write.

Note:

- Upload-emulated buffers copy into `upload_data` and mark the range initialized.
- GPU buffers ensure zero initialization, update the GPU storage range through
  `d3d11_update_subresource_locked`, advance the revision, mark initialization
  and update the host-shadow mirror.
- Out-of-range upload writes are ignored.
- Caller must hold the device context lock; internal helper.
*/
d3d11_buffer_write_host_bytes_locked :: proc(
    dst: ^D3D11_Buffer_Impl,
    offset: u64,
    data: []u8,
    loc := #caller_location,
) {
    if len(data) == 0 {
        return
    }
    // Upload-emulated buffers write their CPU shadow directly.
    if dst.is_upload {
        start := int(offset)
        end := start + len(data)
        if start < 0 || end > len(dst.upload_data) {
            return
        }
        copy(dst.upload_data[start:end], data)
        buffer_init_tracker_mark_initialized(&dst.init, offset, u64(len(data)))
        return
    }
    // Native buffers update the synchronized GPU storage range.
    device_impl := d3d11_device_get_impl(dst.device, loc)
    d3d11_buffer_ensure_zero_initialized_locked(dst, loc)
    storage := d3d11_buffer_get_gpu_storage_locked(dst, true, loc)
    if storage == nil || storage.d3d_buffer == nil {
        return
    }
    box := d3d11.BOX {
        left   = u32(offset),
        top    = 0,
        front  = 0,
        right  = u32(offset + u64(len(data))),
        bottom = 1,
        back   = 1,
    }
    d3d11_update_subresource_locked(
        device_impl,
        storage.d3d_buffer,
        0,
        &box,
        raw_data(data),
        0,
        0,
        offset == 0 && dst.visible_size > 0 && u64(len(data)) == dst.visible_size,
    )
    d3d11_buffer_mark_updated(dst, storage.storage_type)
    buffer_init_tracker_mark_initialized(&dst.init, offset, u64(len(data)))
    d3d11_buffer_update_host_shadow_host_write(dst, device_impl, offset, data)
}

/*
Copies bytes between two buffer implementations on the immediate context.

Inputs:

- `src`: Source buffer implementation.
- `src_offset`: Source byte offset.
- `dst`: Destination buffer implementation.
- `dst_offset`: Destination byte offset.
- `size`: Number of bytes to copy.

Note:

- Upload sources route through `d3d11_buffer_write_host_bytes_locked`; upload
  destinations are ignored.
- GPU copies use `CopySubresourceRegion`, mark the destination updated and
  invalidate its host shadow.
- Caller must hold the device context lock; internal helper.
*/
d3d11_buffer_copy_to_buffer_locked :: proc(
    src: ^D3D11_Buffer_Impl,
    src_offset: u64,
    dst: ^D3D11_Buffer_Impl,
    dst_offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // Empty copies are no-ops; upload sources are routed through host writes.
    if size == 0 {
        return
    }
    if src.is_upload {
        start := int(src_offset)
        end := start + int(size)
        if start < 0 || end > len(src.upload_data) {
            return
        }
        d3d11_buffer_write_host_bytes_locked(dst, dst_offset, src.upload_data[start:end], loc)
        return
    }
    // Upload-emulated destinations are not valid GPU copy targets.
    if dst.is_upload {
        return
    }
    device_impl := d3d11_device_get_impl(dst.device, loc)
    ctx := device_impl.d3d_context

    // Synchronize both GPU storages, then copy the source subresource region.
    src_storage := d3d11_buffer_get_gpu_storage_locked(src, false, loc)
    dst_storage := d3d11_buffer_get_gpu_storage_locked(dst, true, loc)

    src_box := d3d11.BOX {
        left   = u32(src_offset),
        top    = 0,
        front  = 0,
        right  = u32(src_offset + size),
        bottom = 1,
        back   = 1,
    }
    ctx->CopySubresourceRegion(
        dst_storage.d3d_buffer,
        0,
        u32(dst_offset),
        0,
        0,
        src_storage.d3d_buffer,
        0,
        &src_box,
    )
    d3d11_buffer_mark_updated(dst, .GPU_Writable_Non_Constant_Buffer)
    d3d11_buffer_invalidate_host_shadow(dst)
}

/*
Clears a byte range of a buffer to zero.

Inputs:

- `impl`: Buffer implementation to clear.
- `offset`: First byte offset to clear.
- `size`: Number of bytes to clear.

Note:

- Upload buffers zero their host shadow range and mark initialization.
- GPU buffers ensure zero initialization, clear the GPU storage range and mark
  the storage updated.
- Caller must hold the device context lock; internal helper.
*/
d3d11_buffer_clear_range_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // Empty clears are no-ops; upload shadows zero their host range directly.
    if size == 0 {
        return
    }
    if impl.is_upload {
        start := int(offset)
        end := start + int(size)
        if start < 0 || end > len(impl.upload_data) {
            return
        }
        mem.set(raw_data(impl.upload_data[start:end]), 0, int(size))
        buffer_init_tracker_mark_initialized(&impl.init, offset, size)
        return
    }
    // GPU buffers clear the synchronized storage range and mark it updated.
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
    storage := d3d11_buffer_get_gpu_storage_locked(impl, true, loc)
    d3d11_buffer_clear_storage_range_locked(impl, storage, offset, offset + size, loc)
    d3d11_buffer_mark_updated(impl, .GPU_Writable_Non_Constant_Buffer)
}

// -----------------------------------------------------------------------------
// Raw SRV / UAV views
// -----------------------------------------------------------------------------

/*
Returns a cached raw buffer SRV for a byte range, creating it on first use.

Inputs:

- `impl`: Buffer implementation owning the SRV cache.
- `offset`: Byte offset of the view.
- `size`: Byte size of the view.

Returns:

- Cached or newly created raw `IShaderResourceView`.

Note:

- Uses the synchronized GPU storage and caches by native buffer/offset/size.
- Size is aligned to a minimum of 4 bytes.
- Creation failure is fatal through `d3d_check`.
- Caller must hold the device context lock; internal helper.
*/
d3d11_buffer_get_or_create_srv_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> ^d3d11.IShaderResourceView {
    storage := d3d11_buffer_get_gpu_storage_locked(impl, false, loc)
    key := D3D11_Buffer_View_Key {
        d3d_buffer = storage.d3d_buffer,
        offset     = offset,
        size       = size,
    }
    // Reuse a cached raw view for this storage range.
    if cached, ok := impl.srv_cache[key]; ok {
        return cached
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    aligned_size := align_size(max(size, 4), 4)
    desc := d3d11.SHADER_RESOURCE_VIEW_DESC {
        Format = .R32_TYPELESS,
        ViewDimension = .BUFFEREX,
        BufferEx = {
            FirstElement = u32(offset / 4),
            NumElements  = u32(aligned_size / 4),
            Flags        = {.RAW},
        },
    }
    srv: ^d3d11.IShaderResourceView
    d3d_check(
        device_impl.d3d_device->CreateShaderResourceView(storage.d3d_buffer, &desc, &srv),
        "D3D11: CreateShaderResourceView(buffer) failed",
        loc,
    )
    impl.srv_cache[key] = srv
    return srv
}

/*
Returns a cached raw UAV for a storage and byte range, creating it on first use.

Inputs:

- `impl`: Buffer implementation owning the UAV cache.
- `storage`: Storage variant that supplies the native buffer.
- `offset`: Byte offset of the view.
- `size`: Byte size of the view.

Returns:

- Cached or newly created raw `IUnorderedAccessView`.

Note:

- Caches by native buffer/offset/size and aligns size to a minimum of 4 bytes.
- Creation failure is fatal through `d3d_check`.
- Caller must hold the device context lock; internal helper.
*/
d3d11_buffer_get_or_create_uav_for_storage_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage: ^D3D11_Buffer_Storage,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> ^d3d11.IUnorderedAccessView {
    key := D3D11_Buffer_View_Key {
        d3d_buffer = storage.d3d_buffer,
        offset     = offset,
        size       = size,
    }
    // Reuse a cached raw view for this storage range.
    if cached, ok := impl.uav_cache[key]; ok {
        return cached
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    aligned_size := align_size(max(size, 4), 4)
    desc := d3d11.UNORDERED_ACCESS_VIEW_DESC {
        Format = .R32_TYPELESS,
        ViewDimension = .BUFFER,
        Buffer = {
            FirstElement = u32(offset / 4),
            NumElements  = u32(aligned_size / 4),
            Flags        = {.RAW},
        },
    }
    uav: ^d3d11.IUnorderedAccessView
    d3d_check(
        device_impl.d3d_device->CreateUnorderedAccessView(storage.d3d_buffer, &desc, &uav),
        "D3D11: CreateUnorderedAccessView(buffer) failed",
        loc,
    )
    impl.uav_cache[key] = uav
    return uav
}

/*
Returns a cached raw UAV on the buffer's GPU storage.

Inputs:

- `impl`: Buffer implementation owning the UAV cache.
- `offset`: Byte offset of the view.
- `size`: Byte size of the view.

Returns:

- Cached or newly created raw `IUnorderedAccessView`.

Note:

- Resolves the synchronized GPU-writable storage before creating the view.
*/
d3d11_buffer_get_or_create_uav_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> ^d3d11.IUnorderedAccessView {
    // Resolve the GPU storage and delegate to the storage-keyed cache helper.
    storage := d3d11_buffer_get_gpu_storage_locked(impl, true, loc)
    return d3d11_buffer_get_or_create_uav_for_storage_locked(impl, storage, offset, size, loc)
}

// -----------------------------------------------------------------------------
// Creation
// -----------------------------------------------------------------------------

/*
Creates a D3D11 buffer implementation and public handle.

Inputs:

- `device`: Device that will own the buffer.
- `descriptor`: Resolved buffer descriptor from the core path.

Returns:

- A new `Buffer` handle, or `{}` when table allocation fails.

Note:

- Publishes shared size/usage/tracker fields, clones the label and allocates
  the SRV/UAV caches.
- Upload-emulated buffers allocate a zeroed CPU-side shadow up front and mark
  initialization complete; native D3D storage is created lazily.
*/
@(require_results)
d3d11_create_buffer :: proc(
    device: Device,
    descriptor: Buffer_Descriptor_Impl,
    loc := #caller_location,
) -> Buffer {
    device_impl := d3d11_device_get_impl(device, loc)
    desc := descriptor

    impl, handle := add_impl(&device_impl.buffers, D3D11_Buffer_Impl {
        base = _Buffer_Impl {
            device       = device,
            size         = desc.size,
            visible_size = desc.visible_size,
            map_state    = Buffer_Map_State_Idle{},
            usage        = desc.usage,
            public_usage = desc.public_usage,
            is_coherent  = true,
        },
    })
    if impl == nil {
        return {}
    }

    // Own the label and initialize per-buffer view caches.
    context.allocator = device_impl.allocator
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    impl.srv_cache = make(
        map[D3D11_Buffer_View_Key]^d3d11.IShaderResourceView,
        device_impl.allocator,
    )
    impl.uav_cache = make(
        map[D3D11_Buffer_View_Key]^d3d11.IUnorderedAccessView,
        device_impl.allocator,
    )

    // Upload-emulated buffers keep a CPU-side zeroed shadow as their
    // authoritative copy; the actual backing storage is created on demand.
    if d3d11_buffer_can_emulate_upload(desc.public_usage, desc.visible_size) {
        impl.is_upload = true
        impl.upload_data = make([]u8, int(desc.size), device_impl.allocator)
        mem.set(raw_data(impl.upload_data), 0, int(desc.size))
        impl.gpu_initialized = true
    }

    return new_handle(Buffer, device, handle)
}

/*
Zeroes an initialization range of a D3D11 buffer through its storage path.

Inputs:

- `buffer`: Buffer to zero.
- `offset`: First byte offset of the initialization range.
- `size`: Number of bytes to initialize.

Returns:

- `true` when the range was zeroed (or `size == 0`); `false` when an
  upload-shadow range is out of bounds.

Note:

- Upload-emulated buffers zero the requested shadow range.
- GPU-backed buffers map and zero the native storage, mark the storage updated
  and record the buffer as initialized.
*/
d3d11_buffer_zero_initialization :: proc(
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> bool {
    impl := d3d11_buffer_get_impl(buffer, loc)
    if size == 0 {
        return true
    }
    // Upload-emulated buffers zero the requested host-shadow slice.
    if impl.is_upload {
        start := int(offset)
        end := start + int(size)
        if start < 0 || end > len(impl.upload_data) {
            return false
        }
        mem.set(raw_data(impl.upload_data[start:end]), 0, int(size))
        buffer_init_tracker_mark_initialized(&impl.init, offset, offset + size)
        impl.gpu_initialized = true
        return true
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    sync.guard(&device_impl.context_mtx)
    storage_type := impl_storage_for_write(impl, loc)
    storage := d3d11_buffer_get_or_create_storage_locked(impl, storage_type, loc)
    // Map the write storage; mappable-default keeps surrounding bytes intact.
    mapped: d3d11.MAPPED_SUBRESOURCE
    if storage.mappable_default {
        d3d_check(
            device_impl.d3d_context->Map(storage.d3d_buffer, 0, .READ_WRITE, {}, &mapped),
            "D3D11: Map(buffer zero READ_WRITE) failed",
            loc,
        )
    } else {
        d3d_check(
            device_impl.d3d_context->Map(storage.d3d_buffer, 0, .WRITE_DISCARD, {}, &mapped),
            "D3D11: Map(buffer zero WRITE_DISCARD) failed",
            loc,
        )
    }
    mem.set(mapped.pData, 0, int(d3d11_buffer_storage_size(impl)))
    device_impl.d3d_context->Unmap(storage.d3d_buffer, 0)
    d3d11_buffer_mark_updated(impl, storage_type)
    buffer_init_tracker_mark_initialized(&impl.init, 0, impl.size)
    impl.gpu_initialized = true
    return true
}

/*
Selects the storage variant to map for host writes.

Inputs:

- `impl`: Buffer implementation whose usage and mappable defaults are checked.

Returns:

- `.CPU_Writable_Constant_Buffer` for uniform-only buffers,
  `.GPU_Writable_Non_Constant_Buffer` when mappable-default sharing applies, or
  `.CPU_Writable_Non_Constant_Buffer` otherwise.
*/
impl_storage_for_write :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) -> D3D11_Buffer_Storage_Type {
    if .Uniform in impl.usage &&
       (impl.usage &
               Buffer_Uses{.Vertex, .Index, .Storage_Read_Write, .Storage_Read_Only, .Copy_Src}) ==
           {} {
        return .CPU_Writable_Constant_Buffer
    }
    if d3d11_buffer_can_use_mappable_default(impl, loc) {
        // Share the DEFAULT CPU-mappable storage between CPU writes and GPU use.
        return .GPU_Writable_Non_Constant_Buffer
    }
    return .CPU_Writable_Non_Constant_Buffer
}

// -----------------------------------------------------------------------------
// Mapping
// -----------------------------------------------------------------------------

/*
Resolves and validates a mapped byte range of a buffer.

Inputs:

- `buffer`: Buffer handle to inspect.
- `offset`: Byte offset within the mapped range.
- `size`: Requested byte size or `WHOLE_MAP_SIZE`.
- `writable`: Whether the caller needs a writable mapping.

Returns:

- Pointer into the mapped range, or `nil` on validation failure.
- `ok`: `true` when the range was mapped and validated.

Note:

- Validates live/not-destroyed state, map state, read-only writes, 8-byte
  offset alignment, 4-byte size alignment and range bounds against the mapped
  region.
- Reports validation errors through the device validation path.
*/
d3d11_buffer_get_mapped_range_checked :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    writable: bool,
    loc := #caller_location,
) -> (
    rawptr,
    bool,
) {
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    // Resolve without panicking so stale/destroyed handles report validation errors.
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return nil, false
    }
    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return nil, false
    }

    // Derive the mapped region and base pointer from the current map state.
    mapped_start, mapped_end: u64
    base: rawptr
    switch &state in impl.map_state {
    case Buffer_Map_State_Init:
        mapped_start = 0
        mapped_end = impl.visible_size
        base = state.staging_buffer.ptr

    case Buffer_Map_State_Active:
        // A read-only mapping cannot satisfy a writable range request.
        if writable && state.mode == .Read {
            gpu_report_validation_error(
                buffer.device,
                "buffer is mapped for reading only; use buffer_get_const_mapped_range",
                loc,
            )
            return nil, false
        }
        mapped_start = state.range.start
        mapped_end = state.range.end
        base = state.ptr

    case Buffer_Pending_Mapping:
        gpu_report_validation_error(buffer.device, "buffer is waiting on a pending mapping", loc)
        return nil, false
    case Buffer_Map_State_Idle:
        gpu_report_validation_error(buffer.device, "buffer is not mapped", loc)
        return nil, false
    }

    // Validate alignment, WHOLE_MAP_SIZE resolution and mapped-region bounds.
    valid := true
    valid &= gpu_validate(
        buffer.device,
        offset % 8 == 0,
        "mapped range offset must be a multiple of 8",
        loc,
    )
    valid &= gpu_validate(
        buffer.device,
        size == WHOLE_MAP_SIZE || size % 4 == 0,
        "mapped range size must be a multiple of 4",
        loc,
    )

    resolved_size := u64(size)
    if (size == 0 || size == WHOLE_MAP_SIZE) && u64(offset) <= impl.visible_size {
        resolved_size = impl.visible_size - u64(offset)
    }
    valid &= gpu_validate(
        buffer.device,
        u64(offset) >= mapped_start &&
        u64(offset) <= mapped_end &&
        resolved_size <= mapped_end - u64(offset),
        "mapped range is outside the mapped region",
        loc,
    )
    if !valid {
        return nil, false
    }

    return rawptr(uintptr(base) + uintptr(u64(offset) - mapped_start)), true
}

/*
Returns a read-only pointer into the buffer's current mapping.

Inputs:

- `buffer`: Buffer handle to read.
- `offset`: Byte offset within the mapped range.
- `size`: Requested byte size or `WHOLE_MAP_SIZE`.

Returns:

- Pointer into the mapped range, or `nil` when mapping validation fails.
*/
d3d11_buffer_get_const_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    // Reject writable accesses; return nil on validation failure.
    ptr, ok := d3d11_buffer_get_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return nil
    }
    return ptr
}

/*
Returns a writable pointer into the buffer's current mapping.

Inputs:

- `buffer`: Buffer handle to read/write.
- `offset`: Byte offset within the mapped range.
- `size`: Requested byte size or `WHOLE_MAP_SIZE`.

Returns:

- Pointer into the mapped range, or `nil` when mapping validation fails.
*/
d3d11_buffer_get_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    // Allow writable accesses; return nil on validation failure.
    ptr, ok := d3d11_buffer_get_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return nil
    }
    return ptr
}

/*
Returns the public map state of a buffer.

Inputs:

- `buffer`: Buffer handle to inspect.

Returns:

- `.Mapped` for initial or active mappings, `.Pending` for a pending async
  mapping, or `.Unmapped` for idle or stale handles.
*/
d3d11_buffer_get_map_state :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Map_State {
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    // Stale handles read as unmapped without panicking.
    if impl == nil {
        return .Unmapped
    }
    // Map internal states to the public map-state enum.
    switch state in impl.map_state {
    case Buffer_Map_State_Active:
        return .Mapped
    case Buffer_Map_State_Init:
        return .Mapped
    case Buffer_Pending_Mapping:
        return .Pending
    case Buffer_Map_State_Idle:
        return .Unmapped
    }
    return .Unmapped
}

/*
Returns the buffer's application-visible size in bytes.

Inputs:

- `buffer`: Buffer handle to inspect.

Returns:

- The visible byte size.
*/
d3d11_buffer_get_size :: proc(buffer: Buffer, loc := #caller_location) -> u64 {
    impl := d3d11_buffer_get_impl(buffer, loc)
    return impl.visible_size
}

/*
Returns the buffer's public usage set.

Inputs:

- `buffer`: Buffer handle to inspect.

Returns:

- The public `Buffer_Usages`.
*/
d3d11_buffer_get_usage :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Usages {
    impl := d3d11_buffer_get_impl(buffer, loc)
    return impl.public_usage
}

/*
Maps a byte range of a buffer for CPU access.

Inputs:

- `buffer`: Buffer handle to map.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset of the mapped range.
- `size`: Requested byte size or `WHOLE_MAP_SIZE`/zero.

Returns:

- Pointer to the mapped bytes.

Note:

- Returns the existing pointer when a mapping is already active.
- Upload-emulated buffers map their host shadow directly.
- GPU write mappings invalidate the host shadow, zero-initialize and choose
  mappable-default `READ_WRITE` or `WRITE_DISCARD` with staging preservation.
- GPU read mappings synchronize the appropriate read storage and map it `READ`.
- Updates the active map state and `mapped_buffers` count.
*/
d3d11_buffer_map_range :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    loc := #caller_location,
) -> rawptr {
    impl := d3d11_buffer_get_impl(buffer, loc)
    assert(!impl.destroyed, "buffer has been destroyed", loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)

    // An already-active mapping returns its existing pointer.
    #partial switch state in impl.map_state {
    case Buffer_Map_State_Active:
        return state.ptr
    }

    // Resolve WHOLE_MAP_SIZE/zero from the remaining visible range.
    resolved_size := size
    if resolved_size == WHOLE_MAP_SIZE || resolved_size == 0 {
        ensure(u64(offset) <= impl.visible_size, "offset out of bounds", loc)
        resolved_size = uint(impl.visible_size) - offset
    }

    // Upload-emulated buffers map their CPU shadow directly.
    if impl.is_upload {
        base := raw_data(impl.upload_data)
        ptr: rawptr
        if len(impl.upload_data) > 0 {
            ptr = rawptr(uintptr(base) + uintptr(offset))
        }
        was_idle := true
        #partial switch _ in impl.map_state {
        case Buffer_Map_State_Idle:
            was_idle = true
        case:
            was_idle = false
        }
        impl.map_state = Buffer_Map_State_Active {
            ptr         = ptr,
            is_coherent = true,
            range       = {u64(offset), u64(offset) + u64(resolved_size)},
            mode        = mode,
        }
        impl.mapped_ptr = ptr
        if was_idle {
            intr.atomic_add(&device_impl.mapped_buffers, 1)
        }
        return ptr
    }

    // GPU mappings hold the context lock across map setup.
    sync.guard(&device_impl.context_mtx)

    mapped_base: rawptr
    if mode == .Write {
        d3d11_buffer_invalidate_host_shadow(impl)
        storage_type := impl_storage_for_write(impl, loc)
        d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
        storage := d3d11_buffer_get_or_create_storage_locked(impl, storage_type, loc)
        mapped: d3d11.MAPPED_SUBRESOURCE
        if storage.mappable_default {
            // DEFAULT mappable storage: sync any authoritative staging contents
            // into it, then map directly. D3D11 preserves bytes outside the
            // mapped range for BUFFER_MAP_WRITE/READ_WRITE on default buffers.
            storage = d3d11_buffer_sync_storage_locked(impl, storage_type, loc)
            d3d_check(
                device_impl.d3d_context->Map(storage.d3d_buffer, 0, .READ_WRITE, {}, &mapped),
                "D3D11: Map(default mappable buffer READ_WRITE) failed",
                loc,
            )
        } else {
            copy_size := d3d11_buffer_storage_size(impl)
            if storage_type == .CPU_Writable_Constant_Buffer {
                copy_size = min(copy_size, 65536)
            }
            if impl.has_last_updated {
                // Dynamic buffers can only be mapped WRITE_DISCARD, so snapshot the
                // old contents and copy them back to preserve bytes outside the
                // host's mapped range.
                staging := d3d11_buffer_sync_storage_locked(impl, .Staging, loc)
                staged: d3d11.MAPPED_SUBRESOURCE
                d3d_check(
                    device_impl.d3d_context->Map(staging.d3d_buffer, 0, .READ, {}, &staged),
                    "D3D11: Map(staging READ) failed",
                    loc,
                )
                d3d_check(
                    device_impl.d3d_context->Map(
                        storage.d3d_buffer,
                        0,
                        .WRITE_DISCARD,
                        {},
                        &mapped,
                    ),
                    "D3D11: Map(buffer WRITE_DISCARD) failed",
                    loc,
                )
                mem.copy(mapped.pData, staged.pData, int(copy_size))
                device_impl.d3d_context->Unmap(cast(^d3d11.IResource)staging.d3d_buffer, 0)
            } else {
                d3d_check(
                    device_impl.d3d_context->Map(
                        storage.d3d_buffer,
                        0,
                        .WRITE_DISCARD,
                        {},
                        &mapped,
                    ),
                    "D3D11: Map(buffer WRITE_DISCARD) failed",
                    loc,
                )
            }
        }
        impl.mappable_storage = storage_type
        impl.has_mappable = true
        mapped_base = mapped.pData
    } else {
        // Read mappings sync into staging or mappable-default storage first.
        d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
        map_storage_type := D3D11_Buffer_Storage_Type.Staging
        if d3d11_buffer_can_use_mappable_default(impl, loc) {
            map_storage_type = .GPU_Writable_Non_Constant_Buffer
        }
        storage := d3d11_buffer_sync_storage_locked(impl, map_storage_type, loc)
        mapped: d3d11.MAPPED_SUBRESOURCE
        d3d_check(
            device_impl.d3d_context->Map(storage.d3d_buffer, 0, .READ, {}, &mapped),
            "D3D11: Map(buffer READ) failed",
            loc,
        )
        impl.mappable_storage = map_storage_type
        impl.has_mappable = true
        mapped_base = mapped.pData
    }

    ptr := rawptr(uintptr(mapped_base) + uintptr(offset))
    impl.mapped_ptr = ptr
    was_idle := true
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Idle:
        was_idle = true
    case:
        was_idle = false
    }
    impl.map_state = Buffer_Map_State_Active {
        ptr         = ptr,
        is_coherent = true,
        range       = {u64(offset), u64(offset) + u64(resolved_size)},
        mode        = mode,
    }
    if was_idle {
        intr.atomic_add(&device_impl.mapped_buffers, 1)
    }
    return ptr
}

/*
Synchronously maps a buffer range, waiting for prior queue work on reads.

Inputs:

- `buffer`: Buffer handle to map.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset of the mapped range.
- `size`: Requested byte size or `WHOLE_MAP_SIZE`/zero.

Returns:

- Pointer to the mapped bytes.

Note:

- Read mappings wait for the last issued queue value before mapping.
- Write mappings forward directly to `d3d11_buffer_map_range`.
- Returns the existing pointer when a mapping is already active.
*/
d3d11_buffer_map_sync :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    loc := #caller_location,
) -> rawptr {
    impl := d3d11_buffer_get_impl(buffer, loc)
    assert(!impl.destroyed, "buffer has been destroyed", loc)

    #partial switch state in impl.map_state {
    case Buffer_Map_State_Active:
        return state.ptr
    }

    // Sync read mappings wait for all currently issued queue work first.
    if mode == .Read {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        last: u64
        {
            sync.guard(&device_impl.queue_state.mutex)
            last = device_impl.queue_state.last_issued
        }
        if last != 0 {
            _ = d3d11_queue_wait_value(device_impl, last, max(u64), loc)
        }
    }

    return d3d11_buffer_map_range(buffer, mode, offset, size, loc)
}

/*
Waits on a pending `buffer_map_async` future.

Inputs:

- `userdata`: Future payload for a pending async buffer mapping.
- `timeout_ns`: Wait budget in nanoseconds.

Returns:

- `true` when the future is ready (upload buffers resolve without waiting);
  `false` when the queue wait times out or the payload is not a map future.
*/
d3d11_buffer_map_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        device_impl := d3d11_device_get_impl(data.buffer.device)
        buffer_impl := d3d11_buffer_get_impl(data.buffer)
        // Upload shadows resolve without waiting on queue work.
        if buffer_impl == nil || !buffer_impl.is_upload {
            target: u64
            {
                sync.guard(&device_impl.queue_state.mutex)
                target = device_impl.queue_state.last_issued
                if target == 0 {
                    target = device_impl.queue_state.completed_value
                }
            }
            if !d3d11_queue_wait_value(device_impl, target, timeout_ns) {
                return false
            }
        }
        // Mark the mapping future ready once its target work completed.
        adapter_impl := d3d11_adapter_get_impl(device_impl.adapter)
        _instance_future_mark_ready(adapter_impl.instance, data.future_id)
        return true
    }
    return false
}

/*
Resolves a pending async buffer-mapping future.

Inputs:

- `userdata`: Future payload containing the map request.

Note:

- Performs the mapping with the stored mode/offset/size and invokes the user
  callback with `.Success` when present.
- Other future payload variants are unreachable.
*/
d3d11_buffer_map_sync_resolve :: proc(userdata: Future_Data) {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        // Perform the stored mapping and report success to the callback.
        _ = d3d11_buffer_map_range(data.buffer, data.mode, data.offset, data.size, data.loc)
        if data.callback_info.callback != nil {
            data.callback_info.callback(
                .Success,
                "",
                data.callback_info.userdata1,
                data.callback_info.userdata2,
            )
        }
    case:
        unreachable()
    }
}

/*
Starts an asynchronous buffer mapping and returns its future.

Inputs:

- `buffer`: Buffer handle to map.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset of the mapped range.
- `size`: Requested byte size or `WHOLE_MAP_SIZE`/zero.
- `callback_info`: Optional callback invoked when the mapping resolves.

Returns:

- A pending `Future`, or `{}` when validation fails.

Note:

- Validates live/destroyed state, mode usage, idle map state, alignment and
  bounds before allocating a future id.
- Marks the buffer as pending, increments `mapped_buffers` and registers the
  future's resolve/wait hooks.
*/
@(require_results)
d3d11_buffer_map_async :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    callback_info: Buffer_Map_Callback_Info,
    loc := #caller_location,
) -> Future {
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        gpu_report_validation_error(buffer.device, "buffer is not a live handle", loc)
        return {}
    }
    if impl.destroyed {
        gpu_report_validation_error(buffer.device, "buffer has been destroyed", loc)
        return {}
    }

    // Validate usage, map state, alignment and the requested range.
    valid := true
    if mode == .Read {
        valid &= gpu_validate(
            buffer.device,
            .Map_Read in impl.usage,
            "map_async(READ) requires the [Map_Read] usage",
            loc,
        )
    } else {
        valid &= gpu_validate(
            buffer.device,
            .Map_Write in impl.usage,
            "map_async(WRITE) requires the [Map_Write] usage",
            loc,
        )
    }

    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Idle:
    case:
        valid &= gpu_validate(
            buffer.device,
            false,
            "buffer already has a mapping or a pending mapping",
            loc,
        )
    }

    valid &= gpu_validate(
        buffer.device,
        offset % 8 == 0,
        "map_async offset must be a multiple of 8",
        loc,
    )
    valid &= gpu_validate(
        buffer.device,
        size == WHOLE_MAP_SIZE || size % 4 == 0,
        "map_async size must be a multiple of 4",
        loc,
    )

    resolved_size := u64(size)
    if (size == 0 || size == WHOLE_MAP_SIZE) && u64(offset) <= impl.visible_size {
        resolved_size = impl.visible_size - u64(offset)
    }
    valid &= gpu_validate(
        buffer.device,
        u64(offset) <= impl.visible_size && resolved_size <= impl.visible_size - u64(offset),
        "map_async range is out of bounds",
        loc,
    )
    if !valid {
        return {}
    }

    // Allocate a future id, mark the buffer pending and register the future.
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    instance := adapter_impl.instance
    id := _instance_alloc_future_id(instance, loc)

    impl.map_state = Buffer_Pending_Mapping {
        range = {u64(offset), u64(offset) + resolved_size},
        op = {mode = mode},
        future_id = id,
        parent_buffer = buffer,
    }
    intr.atomic_add(&device_impl.mapped_buffers, 1)

    _instance_register_future_with_id(
        instance,
        id,
        Future_Impl {
            resolve = d3d11_buffer_map_sync_resolve,
            wait    = d3d11_buffer_map_wait,
            userdata = Future_Data_For_Map_Buffer_Async {
                buffer        = buffer,
                mode          = mode,
                offset        = offset,
                size          = uint(resolved_size),
                callback_info = callback_info,
                loc           = loc,
                future_id     = id,
            },
            poll  = true,
            ready = false,
        },
        loc,
    )

    return {id = id}
}

/*
Unmaps a buffer and finalizes any staged or pending work.

Inputs:

- `buffer`: Buffer handle to unmap.

Note:

- Stale or destroyed handles are ignored.
- Pending same-generation async mappings remove their future; active mappings
  unmap native storage and mark write mappings updated.
- Initial (mapped-at-creation) mappings copy the staging buffer into upload data
  for emulated uploads or enqueue a GPU buffer copy for native storage.
- `mapped_buffers` is decremented for active/pending/initial mappings.
*/
d3d11_buffer_unmap :: proc(buffer: Buffer, loc := #caller_location) {
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        return
    }
    if impl.destroyed {
        return
    }

    // Capture the old mapping, then clear the live mapping state first.
    mapping := impl.map_state
    impl.map_state = Buffer_Map_State_Idle{}
    impl.mapped_ptr = nil

    // Decrement the mapped-buffer count for every non-idle state.
    #partial switch _ in mapping {
    case Buffer_Map_State_Idle:
    case:
        if intr.atomic_load_explicit(&device_impl.mapped_buffers, .Relaxed) > 0 {
            intr.atomic_sub(&device_impl.mapped_buffers, 1)
        }
    }

    switch &state in mapping {
    case Buffer_Map_State_Idle:
        return

    case Buffer_Map_State_Init:
        // Flush a mapped-at-creation staging buffer into its owner.
        if impl.is_upload {
            // Upload-emulated buffers own a CPU shadow; copy staged contents
            // directly into it instead of queueing a GPU copy.
            data := staging_buffer_get_data(&state.staging_buffer, loc)
            n := min(len(impl.upload_data), len(data))
            if n > 0 {
                copy(impl.upload_data[:n], data[:n])
            }
            _ = staging_buffer_flush(&state.staging_buffer, loc)
            staging_buffer_uninit(&state.staging_buffer, loc)
            buffer_init_tracker_mark_initialized(&impl.init, 0, u64(n))
            impl.gpu_initialized = true
        } else {
            flushed := staging_buffer_flush(&state.staging_buffer, loc)
            d3d11_queue_enqueue_buffer_copy(
                device_impl,
                flushed.buffer,
                0,
                buffer,
                0,
                flushed.size,
                true,
                loc,
            )
            buffer_init_tracker_mark_initialized(&impl.init, 0, flushed.size)
            impl.gpu_initialized = true
        }

    case Buffer_Pending_Mapping:
        // Cancel a pending async mapping future.
        if state.future_id != 0 {
            adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
            _instance_remove_future(adapter_impl.instance, state.future_id, loc)
            state.future_id = 0
        }

    case Buffer_Map_State_Active:
        // Active upload mappings only clear map state; GPU mappings unmap.
        if impl.is_upload {
            return
        }
        sync.guard(&device_impl.context_mtx)
        storage_type := impl.mappable_storage
        storage := &impl.storages[storage_type]
        if storage.d3d_buffer != nil {
            device_impl.d3d_context->Unmap(cast(^d3d11.IResource)storage.d3d_buffer, 0)
        }
        if state.mode == .Write {
            d3d11_buffer_mark_updated(impl, storage_type)
        }
    }
}

/*
Flushes a mapped range to device-visible memory.

Inputs:

- `buffer`: Buffer whose mapping is flushed.
- `offset`: First byte offset to flush.
- `size`: Number of bytes to flush.

Note:

- No-op because D3D11 host-visible memory is coherent.
*/
d3d11_buffer_flush_mapped_ranges :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    loc := #caller_location,
) {
    // D3D11 host-visible memory is coherent; nothing to flush.
}

/*
Copies bytes out of a mapped buffer range.

Inputs:

- `buffer`: Buffer handle to read.
- `offset`: Byte offset within the mapped range.
- `data`: Destination pointer.
- `size`: Number of bytes to copy.

Returns:

- `.Success` when the range was copied; `.Error` when mapping validation fails.
*/
d3d11_buffer_read_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    // Resolve the read-only mapped range before copying bytes out.
    src, ok := d3d11_buffer_get_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return .Error
    }
    copy(([^]u8)(data)[:size], ([^]u8)(src)[:size])
    return .Success
}

/*
Copies bytes into a mapped buffer range.

Inputs:

- `buffer`: Buffer handle to write.
- `offset`: Byte offset within the mapped range.
- `data`: Source pointer.
- `size`: Number of bytes to copy.

Returns:

- `.Success` when the range was copied; `.Error` when mapping validation fails.
*/
d3d11_buffer_write_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    // Resolve the writable mapped range before copying bytes in.
    dst, ok := d3d11_buffer_get_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return .Error
    }
    copy(([^]u8)(dst)[:size], ([^]u8)(data)[:size])
    return .Success
}

// -----------------------------------------------------------------------------
// Lifetime
// -----------------------------------------------------------------------------

/*
Marks a buffer destroyed and queues its COM resources for deferred release.

Inputs:

- `buffer`: Buffer handle to destroy.

Note:

- Idempotent for stale/already-destroyed handles.
- Unmaps any active/pending/initial mapping, marks the buffer destroyed,
  increments `destroyed_resources`, queues storages and cached SRV/UAV views for
  deferred deletion, clears the caches, frees index-restart and host-shadow
  state.
- The implementation and handle table entry remain until the last reference is
  released.
*/
d3d11_buffer_destroy :: proc(buffer: Buffer, loc := #caller_location) {
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        return
    }
    if impl.destroyed {
        return
    }

    // Drop any active or pending mapping before queueing COM destruction.
    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Pending_Mapping:
        d3d11_buffer_unmap(buffer, loc)
    case Buffer_Map_State_Idle:
    }

    // Mark destroyed and queue native buffers/views for deferred release.
    impl.destroyed = true
    intr.atomic_add(&device_impl.destroyed_resources, 1)

    for &storage in impl.storages {
        if storage.d3d_buffer != nil {
            d3d11_queue_defer_com(device_impl, cast(rawptr)storage.d3d_buffer, loc)
            storage.d3d_buffer = nil
        }
    }
    for _, srv in impl.srv_cache {
        d3d11_queue_defer_com(device_impl, cast(rawptr)srv, loc)
    }
    for _, uav in impl.uav_cache {
        d3d11_queue_defer_com(device_impl, cast(rawptr)uav, loc)
    }
    clear(&impl.srv_cache)
    clear(&impl.uav_cache)
    d3d11_buffer_free_index_restart_cache(impl)
    d3d11_buffer_release_host_shadow(impl, device_impl)
}

/*
Returns the buffer's debug label.

Inputs:

- `buffer`: Buffer whose label is queried.

Returns:

- The stored label string.
*/
d3d11_buffer_get_label :: proc(buffer: Buffer, loc := #caller_location) -> string {
    impl := d3d11_buffer_get_impl(buffer, loc)
    // Return the owned label text.
    return impl.label
}

/*
Replaces the buffer's debug label and updates storage debug names.

Inputs:

- `buffer`: Buffer whose label is replaced.
- `label`: New label text.

Note:

- The label is cloned with the device allocator and applied to every existing
  storage's D3D debug name.
*/
d3d11_buffer_set_label :: proc(buffer: Buffer, label: string, loc := #caller_location) {
    impl := d3d11_buffer_get_impl(buffer, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    context.allocator = device_impl.allocator
    // Replace the owned label and mirror it to existing native buffers.
    if impl.label != "" {
        delete(impl.label, device_impl.allocator)
    }
    impl.label = ""
    if label != "" {
        impl.label = strings.clone(label, device_impl.allocator)
    }
    for &storage in impl.storages {
        if storage.d3d_buffer != nil {
            d3d11_debug_name(cast(^d3d11.IDeviceChild)storage.d3d_buffer, label, loc)
        }
    }
}

/*
Increments the buffer's reference count.

Inputs:

- `buffer`: Buffer to retain.

Note:

- Balance with `d3d11_buffer_release`.
*/
d3d11_buffer_add_ref :: proc(buffer: Buffer, loc := #caller_location) {
    impl := d3d11_buffer_get_impl(buffer, loc)
    // Retain the buffer implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 buffer.

Inputs:

- `buffer`: Buffer handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- Unmaps while the user reference is still live; the last reference queues
  remaining storages and views for deferred destruction when not already
  destroyed, frees tracker index, label, caches, restart cache, host shadow,
  init tracker and upload data, then retires the table entry.
*/
d3d11_buffer_release :: proc(buffer: Buffer, loc := #caller_location) {
    if buffer == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(&_impl_dev.buffers, unpack_handle(D3D11_Buffer_Handle, buffer.handle))
    if impl == nil {
        return
    }
    // Unmap while the user reference is still live: unmapping a mapped-at-creation
    // buffer queues a GPU copy that retains the buffer until submission.
    if !impl.destroyed {
        #partial switch _ in impl.map_state {
        case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Pending_Mapping:
            d3d11_buffer_unmap(buffer, loc)
        case Buffer_Map_State_Idle:
        }
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        context.allocator = device_impl.allocator

        // If destroy did not already queue native resources, queue them now.
        if !impl.destroyed {
            for &storage in impl.storages {
                if storage.d3d_buffer != nil {
                    d3d11_queue_defer_com(device_impl, cast(rawptr)storage.d3d_buffer, loc)
                    storage.d3d_buffer = nil
                }
            }
            for _, srv in impl.srv_cache {
                d3d11_queue_defer_com(device_impl, cast(rawptr)srv, loc)
            }
            for _, uav in impl.uav_cache {
                d3d11_queue_defer_com(device_impl, cast(rawptr)uav, loc)
            }
        }

        // Free tracker metadata, owned maps/shadow/init state and upload data.
        shared_tracker_index_allocator_free(
            &device_impl.tracker_indices.buffers,
            impl.tracker_index,
        )
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        delete(impl.srv_cache)
        delete(impl.uav_cache)
        d3d11_buffer_free_index_restart_cache(impl)
        d3d11_buffer_release_host_shadow(impl, device_impl)
        buffer_init_tracker_free(&impl.init)
        if impl.upload_data != nil {
            delete(impl.upload_data, device_impl.allocator)
            impl.upload_data = nil
        }
        remove_handle_impl(&device_impl.buffers, impl.handle)
    }
}
