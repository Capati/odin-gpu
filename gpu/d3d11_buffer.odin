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

D3D11_Buffer_Handle :: distinct hm.Handle64

D3D11_DHM_Buffers :: DHM_Resource(D3D11_Buffer_Impl, D3D11_Buffer_Handle)

D3D11_Buffer_Storage_Type :: enum u8 {
    Staging,
    CPU_Writable_Constant_Buffer,
    GPU_Copy_Dst_Constant_Buffer,
    CPU_Writable_Non_Constant_Buffer,
    GPU_Writable_Non_Constant_Buffer,
}

D3D11_MAX_BUFFER_STORAGES        :: 5
D3D11_MAX_CPU_UPLOAD_BUFFER_SIZE :: 64 * 1024

D3D11_Buffer_Storage :: struct {
    d3d_buffer:       ^d3d11.IBuffer,
    revision:         u64,
    storage_type:     D3D11_Buffer_Storage_Type,
    // True when this DEFAULT storage was created with CPU_ACCESS_READ|WRITE
    // through the D3D11.1 MapOnDefaultBuffers path.
    mappable_default: bool,
    // True when the storage was created with UNORDERED_ACCESS +
    // BUFFER_ALLOW_RAW_VIEWS and can be targeted by a raw UAV ClearView.
    supports_raw_uav: bool,
}

D3D11_Buffer_View_Key :: struct {
    d3d_buffer: ^d3d11.IBuffer,
    offset:     u64,
    size:       u64,
}

D3D11_Index_Restart_Run :: struct {
    first_index: u32,
    index_count: u32,
}

D3D11_Index_Restart_Cache :: struct {
    valid:            bool,
    revision:         u64,
    storage_type:     D3D11_Buffer_Storage_Type,
    has_last_updated: bool,
    index_offset:     u64,
    first_index:      u32,
    index_count:      u32,
    format:           Index_Format,
    runs:             [dynamic]D3D11_Index_Restart_Run,
}

D3D11_Buffer_Impl :: struct {
    using base: _Buffer_Impl,

    handle:                D3D11_Buffer_Handle,
    label:                 string,
    public_usage:          Buffer_Usages,
    storages:              [D3D11_MAX_BUFFER_STORAGES]D3D11_Buffer_Storage,
    last_updated_storage:  D3D11_Buffer_Storage_Type,
    mappable_storage:      D3D11_Buffer_Storage_Type,
    // Storage currently mapped by internal temporary read/write helpers.
    temporary_map_storage: D3D11_Buffer_Storage_Type,
    has_last_updated:      bool,
    has_mappable:          bool,
    is_upload:             bool,
    upload_data:           []u8,
    gpu_initialized:       bool,
    destroyed:             bool,
    srv_cache:             map[D3D11_Buffer_View_Key]^d3d11.IShaderResourceView,
    uav_cache:             map[D3D11_Buffer_View_Key]^d3d11.IUnorderedAccessView,
    index_restart_cache:   D3D11_Index_Restart_Cache,
    // Optional CPU mirror of a buffer's visible bytes for CPU reads done
    // during replay (strip-restart indices, indirect/count arguments). Only
    // buffers with .Index/.Indirect usage and host writes use slots in the
    // device's inline shadow pool; no per-buffer heap.
    host_shadow_seen:      bool,
    host_shadow_slot:      u32, // 0 = none, otherwise slot index + 1
    host_shadow_valid:     bool,
}

@(require_results)
d3d11_buffer_get_internal_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    return d3d11_buffer_get_impl(buffer, loc)
}

@(require_results)
d3d11_buffer_get_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^D3D11_Buffer_Impl {
    assert_contextless(buffer != {}, "invalid buffer", loc)
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    return get_handle_impl(&device_impl.buffers, buffer.handle, loc)
}

d3d11_buffer_tracker_index :: proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> Tracker_Index {
    return d3d11_buffer_get_impl(buffer, loc).tracker_index
}

// -----------------------------------------------------------------------------
// Storage management
// -----------------------------------------------------------------------------

d3d11_buffer_can_emulate_upload :: proc "contextless" (
    usage: Buffer_Usages,
    visible_size: u64,
) -> bool {
    if .Map_Write not_in usage {
        return false
    }
    if (usage &~ Buffer_Usages{.Map_Write, .Copy_Src}) != {} {
        return false
    }
    return visible_size <= D3D11_MAX_CPU_UPLOAD_BUFFER_SIZE
}

d3d11_buffer_storage_size :: proc "contextless" (impl: ^D3D11_Buffer_Impl) -> u64 {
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

// Returns whether this buffer is eligible for the D3D11.1 MapOnDefaultBuffers
// path (DEFAULT storage with CPU access flags shared by CPU mapping and GPU
// binding). Buffers with uniform/vertex/index/indirect usage are excluded, and
// on non-UMA adapters MapWrite keeps the DYNAMIC path unless explicitly forced.
d3d11_buffer_can_use_mappable_default :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) -> bool {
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

d3d11_buffer_storage_supports_copy_dst :: proc "contextless" (
    storage: ^D3D11_Buffer_Storage,
) -> bool {
    #partial switch storage.storage_type {
    case .GPU_Copy_Dst_Constant_Buffer, .GPU_Writable_Non_Constant_Buffer, .Staging:
        return true
    }
    return false
}

d3d11_buffer_effective_uses :: proc "contextless" (impl: ^D3D11_Buffer_Impl) -> Buffer_Uses {
    uses := impl.usage
    has_gpu_writable := (uses & Buffer_Uses{.Storage_Read_Write, .Indirect}) != {}
    has_cpu_visible := .Map_Read in uses || (uses & BUFFER_USES_STAGING) == BUFFER_USES_STAGING
    if has_gpu_writable && has_cpu_visible {
        uses |= {.Copy_Src}
    }
    return uses
}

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

d3d11_buffer_mark_updated :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage_type: D3D11_Buffer_Storage_Type,
) {
    storage := &impl.storages[storage_type]
    storage.revision += 1
    impl.last_updated_storage = storage_type
    impl.has_last_updated = true
}

// Copies the authoritative contents into `storage_type`. Caller holds the
// device context lock.
d3d11_buffer_sync_storage_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage_type: D3D11_Buffer_Storage_Type,
    loc := #caller_location,
) -> ^D3D11_Buffer_Storage {
    device_impl := d3d11_device_get_impl(impl.device, loc)
    ctx := device_impl.d3d_context

    dst := d3d11_buffer_get_or_create_storage_locked(impl, storage_type, loc)
    if !impl.has_last_updated {
        return dst
    }
    current_type := impl.last_updated_storage
    current := &impl.storages[current_type]
    if current_type == storage_type || current.d3d_buffer == nil {
        return dst
    }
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

// Clears `[start, end)` of a GPU storage to zero. Uses D3D11.1 ClearView on a
// cached raw UAV when enabled and supported, otherwise the zero staging copy
// fallback. Caller holds the device context lock.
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

d3d11_buffer_ensure_zero_initialized_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) {
    if impl.gpu_initialized {
        return
    }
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

// Maps a byte range of the authoritative buffer contents for CPU reading.
// Upload buffers return their host memory directly. GPU buffers copy only the
// requested (4-byte-aligned) range into the staging storage, avoiding a full
// buffer CopyResource for small readbacks such as indirect arguments or strip
// index scans. Call `d3d11_buffer_unmap_read_range_locked` when done.
d3d11_buffer_map_read_range_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> (
    ptr: rawptr,
    ok: bool,
) {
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

d3d11_buffer_unmap_read_range_locked :: proc(impl: ^D3D11_Buffer_Impl, loc := #caller_location) {
    if impl.is_upload {
        return
    }
    device_impl := d3d11_device_get_impl(impl.device, loc)
    storage := &impl.storages[impl.temporary_map_storage]
    if storage.d3d_buffer != nil {
        device_impl.d3d_context->Unmap(cast(^d3d11.IResource)storage.d3d_buffer, 0)
    }
    impl.temporary_map_storage = .Staging
}

@(private = "file")
d3d11_buffer_free_index_restart_cache :: proc(impl: ^D3D11_Buffer_Impl) {
    if impl.index_restart_cache.runs != nil {
        delete(impl.index_restart_cache.runs)
        impl.index_restart_cache.runs = nil
    }
    impl.index_restart_cache.valid = false
}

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

d3d11_buffer_invalidate_host_shadow :: proc(impl: ^D3D11_Buffer_Impl) {
    impl.host_shadow_valid = false
}

d3d11_buffer_host_shadow_slice :: proc(
    device_impl: ^D3D11_Device_Impl,
    impl: ^D3D11_Buffer_Impl,
) -> []u8 {
    slot := impl.host_shadow_slot
    if slot >= 1 && slot <= D3D11_HOST_SHADOW_SLOT_COUNT {
        if impl.visible_size == 0 || impl.visible_size > D3D11_HOST_SHADOW_SLOT_SIZE {
            return nil
        }
        return device_impl.host_shadow_slots[int(slot - 1)][:int(impl.visible_size)]
    }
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

@(private = "file")
d3d11_host_shadow_acquire :: proc(device_impl: ^D3D11_Device_Impl, size: u64) -> u32 {
    if size == 0 || size > D3D11_HOST_SHADOW_SLOT_SIZE {
        return 0
    }
    sync.guard(&device_impl.host_shadow_mtx)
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

@(private = "file")
d3d11_buffer_release_host_shadow :: proc(
    impl: ^D3D11_Buffer_Impl,
    device_impl: ^D3D11_Device_Impl,
) {
    slot := impl.host_shadow_slot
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

d3d11_buffer_seed_host_shadow_full :: proc(
    impl: ^D3D11_Buffer_Impl,
    device_impl: ^D3D11_Device_Impl,
    data: []u8,
) -> bool {
    if len(data) < int(impl.visible_size) ||
       impl.visible_size == 0 ||
       impl.visible_size > D3D11_HOST_SHADOW_SLOT_SIZE ||
       !d3d11_buffer_can_shadow_cpu_read(impl) {
        return false
    }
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
    copy(shadow, data[:int(impl.visible_size)])
    impl.host_shadow_valid = true
    return true
}

// Mirrors host writes into the optional buffer shadow. A full overwrite after
// the buffer was seen by a CPU-read path (strip-restart split or indirect
// argument read) acquires/revalidates a pool slot; partial writes update an
// already-valid shadow. If the pool is exhausted or the buffer exceeds the
// slot size, the shadow stays disabled and reads use the GPU readback fallback.
@(private = "file")
d3d11_buffer_update_host_shadow_host_write :: proc(
    impl: ^D3D11_Buffer_Impl,
    device_impl: ^D3D11_Device_Impl,
    offset: u64,
    data: []u8,
) {
    if len(data) == 0 ||
       impl.visible_size == 0 ||
       impl.visible_size > D3D11_HOST_SHADOW_SLOT_SIZE ||
       !d3d11_buffer_can_shadow_cpu_read(impl) {
        return
    }
    if impl.host_shadow_valid && impl.host_shadow_slot != 0 {
        shadow := d3d11_buffer_host_shadow_slice(device_impl, impl)
        if shadow == nil || offset >= impl.visible_size {
            return
        }
        n := min(u64(len(data)), impl.visible_size - offset)
        copy(shadow[int(offset):int(offset + n)], data[:int(n)])
        return
    }
    if !impl.host_shadow_seen || offset != 0 || u64(len(data)) < impl.visible_size {
        return
    }
    d3d11_buffer_seed_host_shadow_full(impl, device_impl, data)
}

// Returns a GPU-usable storage for non-uniform reads/writes, synchronized with
// the authoritative contents. Caller holds the device context lock.
d3d11_buffer_get_gpu_storage_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    for_write := false,
    loc := #caller_location,
) -> ^D3D11_Buffer_Storage {
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
    storage := d3d11_buffer_sync_storage_locked(impl, .GPU_Writable_Non_Constant_Buffer, loc)
    return storage
}

d3d11_buffer_get_constant_storage_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    loc := #caller_location,
) -> ^D3D11_Buffer_Storage {
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
    return d3d11_buffer_sync_storage_locked(impl, .GPU_Copy_Dst_Constant_Buffer, loc)
}

d3d11_buffer_mark_write_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    storage_type: D3D11_Buffer_Storage_Type,
) {
    d3d11_buffer_mark_updated(impl, storage_type)
}

d3d11_buffer_write_host_bytes_locked :: proc(
    dst: ^D3D11_Buffer_Impl,
    offset: u64,
    data: []u8,
    loc := #caller_location,
) {
    if len(data) == 0 {
        return
    }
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

// Copies `size` bytes inside/between buffers on the immediate context. Caller
// holds the device context lock.
d3d11_buffer_copy_to_buffer_locked :: proc(
    src: ^D3D11_Buffer_Impl,
    src_offset: u64,
    dst: ^D3D11_Buffer_Impl,
    dst_offset: u64,
    size: u64,
    loc := #caller_location,
) {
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
    if dst.is_upload {
        return
    }
    device_impl := d3d11_device_get_impl(dst.device, loc)
    ctx := device_impl.d3d_context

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

// Clears a byte range to zero in the GPU storage. Caller holds the device
// context lock.
d3d11_buffer_clear_range_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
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
    d3d11_buffer_ensure_zero_initialized_locked(impl, loc)
    storage := d3d11_buffer_get_gpu_storage_locked(impl, true, loc)
    d3d11_buffer_clear_storage_range_locked(impl, storage, offset, offset + size, loc)
    d3d11_buffer_mark_updated(impl, .GPU_Writable_Non_Constant_Buffer)
}

// -----------------------------------------------------------------------------
// Raw SRV / UAV views
// -----------------------------------------------------------------------------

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

d3d11_buffer_get_or_create_uav_locked :: proc(
    impl: ^D3D11_Buffer_Impl,
    offset: u64,
    size: u64,
    loc := #caller_location,
) -> ^d3d11.IUnorderedAccessView {
    storage := d3d11_buffer_get_gpu_storage_locked(impl, true, loc)
    return d3d11_buffer_get_or_create_uav_for_storage_locked(impl, storage, offset, size, loc)
}

// -----------------------------------------------------------------------------
// Creation
// -----------------------------------------------------------------------------

@(require_results)
d3d11_create_buffer :: proc(
    device: Device,
    descriptor: Buffer_Descriptor,
    loc := #caller_location,
) -> Buffer {
    device_impl := d3d11_device_get_impl(device, loc)

    desc, ok := pre_device_create_buffer(device, descriptor, loc)
    if !ok {
        return {}
    }

    impl, handle := add_impl(&device_impl.buffers, D3D11_Buffer_Impl {
        map_state    = Buffer_Map_State_Idle{},
        device       = device,
        size         = desc.size,
        visible_size = desc.visible_size,
        public_usage = descriptor.usage,
        usage        = desc.usage,
        is_coherent  = true,
    })
    if impl == nil {
        return {}
    }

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
    buffer_init_tracker_init(&impl.init, device_impl.allocator, desc.size)

    out := new_handle(Buffer, device, handle)

    if !d3d11_post_device_create_buffer(device, out, desc, loc) {
        d3d11_buffer_release(out, loc)
        return {}
    }

    return out
}

d3d11_post_device_create_buffer :: proc(
    device: Device,
    buffer: Buffer,
    descriptor: Buffer_Descriptor_Impl,
    loc := #caller_location,
) -> bool {
    device_impl := d3d11_device_get_impl(device, loc)
    impl := d3d11_buffer_get_impl(buffer, loc)

    impl.tracker_index = shared_tracker_index_allocator_alloc(&device_impl.tracker_indices.buffers)

    zero_buffer_mapping_locked :: proc(
        buffer: Buffer,
        impl: ^D3D11_Buffer_Impl,
        size: u64,
        loc := #caller_location,
    ) {
        device_impl2 := d3d11_device_get_impl(buffer.device, loc)
        sync.guard(&device_impl2.context_mtx)
        storage_type := impl_storage_for_write(impl, loc)
        storage := d3d11_buffer_get_or_create_storage_locked(impl, storage_type, loc)
        mapped: d3d11.MAPPED_SUBRESOURCE
        if storage.mappable_default {
            d3d_check(
                device_impl2.d3d_context->Map(storage.d3d_buffer, 0, .READ_WRITE, {}, &mapped),
                "D3D11: Map(buffer zero READ_WRITE) failed",
                loc,
            )
        } else {
            d3d_check(
                device_impl2.d3d_context->Map(storage.d3d_buffer, 0, .WRITE_DISCARD, {}, &mapped),
                "D3D11: Map(buffer zero WRITE_DISCARD) failed",
                loc,
            )
        }
        mem.set(mapped.pData, 0, int(d3d11_buffer_storage_size(impl)))
        device_impl2.d3d_context->Unmap(storage.d3d_buffer, 0)
        d3d11_buffer_mark_updated(impl, storage_type)
        buffer_init_tracker_mark_initialized(&impl.init, 0, size)
        impl.gpu_initialized = true
    }

    if d3d11_buffer_can_emulate_upload(impl.public_usage, impl.visible_size) {
        impl.is_upload = true
        impl.upload_data = make([]u8, int(impl.size), device_impl.allocator)
        mem.set(raw_data(impl.upload_data), 0, int(impl.size))
        buffer_init_tracker_mark_initialized(&impl.init, 0, impl.size)
        impl.gpu_initialized = true
        upload_use: Buffer_Uses
        if descriptor.mapped_at_creation {
            ptr: rawptr
            if impl.visible_size > 0 {
                ptr = rawptr(raw_data(impl.upload_data))
            }
            impl.map_state = Buffer_Map_State_Active {
                ptr         = ptr,
                is_coherent = true,
                range       = {0, impl.visible_size},
                mode        = .Write,
            }
            impl.mapped_ptr = ptr
            intr.atomic_add(&device_impl.mapped_buffers, 1)
            upload_use = {.Map_Write}
        }
        if sync.guard(&device_impl.trackers_mtx) {
            device_buffer_tracker_insert_single(
                &device_impl.trackers.buffers,
                impl.tracker_index,
                buffer,
                upload_use,
            )
        }
        return true
    }

    visible_size := impl.visible_size
    actual_size := impl.size

    buffer_use: Buffer_Uses
    if !descriptor.mapped_at_creation {
        if .Map_Write in descriptor.usage || .Map_Read in descriptor.usage {
            zero_buffer_mapping_locked(buffer, impl, visible_size, loc)
            buffer_init_tracker_mark_initialized(&impl.init, 0, actual_size)
            impl.gpu_initialized = true
        }
    } else if .Map_Write in descriptor.usage {
        zero_buffer_mapping_locked(buffer, impl, actual_size, loc)
        ptr: rawptr
        map_size := visible_size
        if map_size == 0 {
            ptr = nil
        } else {
            ptr = d3d11_buffer_map_range(buffer, .Write, 0, uint(map_size), loc)
        }
        impl.map_state = Buffer_Map_State_Active {
            ptr         = ptr,
            is_coherent = true,
            range       = {0, map_size},
            mode        = .Write,
        }
        impl.mapped_ptr = ptr
        buffer_use = {.Map_Write}
    } else {
        staging_buffer: Staging_Buffer
        if !staging_buffer_init_or_error(&staging_buffer, device, actual_size, loc) {
            gpu_report_error(
                device,
                .Out_Of_Memory,
                "failed to allocate buffer initialization staging buffer",
                loc,
            )
            return false
        }
        staging_buffer_write_zeros(&staging_buffer)

        impl.map_state = Buffer_Map_State_Init {
            staging_buffer = staging_buffer,
        }
        buffer_use = {.Copy_Dst}
    }

    {
        sync.guard(&device_impl.trackers_mtx)
        device_buffer_tracker_insert_single(
            &device_impl.trackers.buffers,
            impl.tracker_index,
            buffer,
            buffer_use,
        )
    }
    return true
}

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

    mapped_start, mapped_end: u64
    base: rawptr
    switch &state in impl.map_state {
    case Buffer_Map_State_Init:
        mapped_start = 0
        mapped_end = impl.visible_size
        base = state.staging_buffer.ptr

    case Buffer_Map_State_Active:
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

d3d11_buffer_get_const_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    ptr, ok := d3d11_buffer_get_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return nil
    }
    return ptr
}

d3d11_buffer_get_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    ptr, ok := d3d11_buffer_get_mapped_range_checked(buffer, offset, size, true, loc)
    if !ok {
        return nil
    }
    return ptr
}

d3d11_buffer_get_map_state :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Map_State {
    device_impl := d3d11_device_get_impl(buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.buffers,
        unpack_handle(D3D11_Buffer_Handle, buffer.handle),
    )
    if impl == nil {
        return .Unmapped
    }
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

d3d11_buffer_get_size :: proc(buffer: Buffer, loc := #caller_location) -> u64 {
    impl := d3d11_buffer_get_impl(buffer, loc)
    return impl.visible_size
}

d3d11_buffer_get_usage :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Usages {
    impl := d3d11_buffer_get_impl(buffer, loc)
    return impl.public_usage
}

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

    #partial switch state in impl.map_state {
    case Buffer_Map_State_Active:
        return state.ptr
    }

    resolved_size := size
    if resolved_size == WHOLE_MAP_SIZE || resolved_size == 0 {
        ensure(u64(offset) <= impl.visible_size, "offset out of bounds", loc)
        resolved_size = uint(impl.visible_size) - offset
    }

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

d3d11_buffer_map_wait :: proc(userdata: Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
        device_impl := d3d11_device_get_impl(data.buffer.device)
        buffer_impl := d3d11_buffer_get_impl(data.buffer)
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
        instance_impl := d3d11_device_instance_impl(device_impl)
        {
            sync.guard(&instance_impl.future_mtx)
            if pending, ok := instance_impl.pending_futures[data.future_id]; ok {
                pending.ready = true
                instance_impl.pending_futures[data.future_id] = pending
            }
        }
        sync.cond_broadcast(&instance_impl.future_cond)
        return true
    }
    return false
}

d3d11_buffer_map_sync_resolve :: proc(userdata: Future_Data) {
    #partial switch data in userdata {
    case Future_Data_For_Map_Buffer_Async:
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

    instance_impl := d3d11_device_instance_impl(device_impl, loc)
    id := intr.atomic_add(&instance_impl.current_future_id, 1)

    impl.map_state = Buffer_Pending_Mapping {
        range = {u64(offset), u64(offset) + resolved_size},
        op = {mode = mode},
        future_id = id,
        parent_buffer = buffer,
    }
    intr.atomic_add(&device_impl.mapped_buffers, 1)

    sync.guard(&instance_impl.future_mtx)
    instance_impl.pending_futures[id] = {
        resolve = d3d11_buffer_map_sync_resolve,
        wait = d3d11_buffer_map_wait,
        userdata = Future_Data_For_Map_Buffer_Async {
            buffer        = buffer,
            mode          = mode,
            offset        = offset,
            size          = uint(resolved_size),
            callback_info = callback_info,
            loc           = loc,
            future_id     = id,
        },
        poll = true,
        ready = false,
    }
    sync.cond_broadcast(&instance_impl.future_cond)

    return {id = id}
}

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

    mapping := impl.map_state
    impl.map_state = Buffer_Map_State_Idle{}
    impl.mapped_ptr = nil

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

    case Buffer_Pending_Mapping:
        if state.future_id != 0 {
            instance_impl := d3d11_device_instance_impl(device_impl, loc)
            sync.guard(&instance_impl.future_mtx)
            delete_key(&instance_impl.pending_futures, state.future_id)
            state.future_id = 0
        }

    case Buffer_Map_State_Active:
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

d3d11_buffer_flush_mapped_ranges :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    loc := #caller_location,
) {
    // D3D11 host-visible memory is coherent; nothing to flush.
}

d3d11_buffer_read_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    src, ok := d3d11_buffer_get_mapped_range_checked(buffer, offset, size, false, loc)
    if !ok {
        return .Error
    }
    copy(([^]u8)(data)[:size], ([^]u8)(src)[:size])
    return .Success
}

d3d11_buffer_write_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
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

    #partial switch _ in impl.map_state {
    case Buffer_Map_State_Init, Buffer_Map_State_Active, Buffer_Pending_Mapping:
        d3d11_buffer_unmap(buffer, loc)
    case Buffer_Map_State_Idle:
    }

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

d3d11_buffer_get_label :: proc(buffer: Buffer, loc := #caller_location) -> string {
    impl := d3d11_buffer_get_impl(buffer, loc)
    return impl.label
}

d3d11_buffer_set_label :: proc(buffer: Buffer, label: string, loc := #caller_location) {
    impl := d3d11_buffer_get_impl(buffer, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    context.allocator = device_impl.allocator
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

d3d11_buffer_add_ref :: proc(buffer: Buffer, loc := #caller_location) {
    impl := d3d11_buffer_get_impl(buffer, loc)
    add_ref(impl, loc)
}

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
