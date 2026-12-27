#+vet explicit-allocators
package gpu

/*
Handle to a top-level acceleration structure.

A `Tlas` contains instances of `Blas` handles with per-instance transforms
and masks. Create it with `device_create_tlas` and build it with
`command_encoder_build_acceleration_structures`.
*/
Tlas :: distinct Handle

/*
Describes a top-level acceleration structure for `device_create_tlas`.
*/
Tlas_Descriptor :: struct {
    label:         string,
    // Maximum number of instances that can be built into this TLAS.
    max_instances: u32,
    flags:         Acceleration_Structure_Flags,
    update_mode:   Acceleration_Structure_Update_Mode,
}

/*
One instance in a TLAS build.
*/
Tlas_Instance :: struct {
    // Geometry to instance. Must be a live, built BLAS.
    blas:               Blas,
    // Affine 3x4 transform matrix in row-major order (Vulkan layout).
    transform:          [12]f32,
    // Custom instance identifier, lower 24 bits used.
    custom_data:        u32,
    // 8-bit ray cull mask.
    mask:               u8,
    // Intersection shader/ray-query record offset, lower 24 bits used.
    intersection_index: u32,
    flags:              Acceleration_Structure_Instance_Flags,
}

/*
A TLAS and the instances to build into it.
*/
Tlas_Build_Entry :: struct {
    tlas:      Tlas,
    instances: []Tlas_Instance,
}

/*
Creates a top-level acceleration structure sized for `max_instances`.

Inputs:

- `device`: Device that will own the TLAS.
- `descriptor`: Label, instance capacity, flags and update mode.

Returns:

- The new `Tlas`, or `{}` when validation or allocation fails.
*/
device_create_tlas :: proc(
    device: Device,
    descriptor: Tlas_Descriptor,
    loc := #caller_location,
) -> Tlas {
    api := _device_get_device_api_impl(device, loc)
    // Backend allocation sizes native top-level acceleration storage.
    return api.create_tlas(device, descriptor, loc)
}

/*
Describes a destination TLAS created for copying another TLAS.
*/
Tlas_Copy_Descriptor :: struct {
    label:        string,
    // Storage size of the destination in bytes. Zero uses the source's storage
    // size, which is sufficient for `.Clone`. For `.Compact`, pass the size
    // returned by an `Acceleration_Structure_Compacted_Size` query.
    storage_size: u64,
}

/*
Creates a destination TLAS for copying `source`.

Inputs:

- `device`: Device that will own the copy destination.
- `source`: TLAS whose storage is copied.
- `descriptor`: Optional label and destination storage size.

Returns:

- The new destination `Tlas`, or `{}` when validation or allocation fails.

Note:

- The destination is populated by `command_encoder_copy_acceleration_structure`
  and cannot be built directly.
*/
device_create_tlas_copy :: proc(
    device: Device,
    source: Tlas,
    descriptor: Tlas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Tlas {
    api := _device_get_device_api_impl(device, loc)
    // Backend allocation sizes the copy destination from the source.
    return api.create_tlas_copy(device, source, descriptor, loc)
}

/*
Returns the TLAS storage size in bytes.

Inputs:

- `tlas`: TLAS whose storage size is queried.

Returns:

- Storage size of the acceleration structure in bytes.
*/
tlas_get_storage_size :: proc(tlas: Tlas, loc := #caller_location) -> u64 {
    api := _device_get_device_api_impl(tlas.device, loc)
    // Query the backend's native storage size.
    return api.tlas_get_storage_size(tlas, loc)
}

/*
Returns the TLAS's debug label.

Inputs:

- `tlas`: TLAS whose label is queried.

Returns:

- The TLAS's current debug label.
*/
tlas_get_label :: proc(tlas: Tlas, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(tlas.device, loc)
    // The backend owns the label storage for the TLAS.
    return api.tlas_get_label(tlas, loc)
}

/*
Sets the TLAS's debug label.

Inputs:

- `tlas`: TLAS whose label is updated.
- `label`: New debug label.
*/
tlas_set_label :: proc(tlas: Tlas, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(tlas.device, loc)
    // Let the backend copy the label into TLAS-owned storage.
    api.tlas_set_label(tlas, label, loc)
}

/*
Increments the TLAS's reference count.

Inputs:

- `tlas`: TLAS receiving another reference.

Note:

- Every `tlas_add_ref()` call must be balanced by `tlas_release()`.
*/
tlas_add_ref :: proc(tlas: Tlas, loc := #caller_location) {
    api := _device_get_device_api_impl(tlas.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.tlas_add_ref(tlas, loc)
}

/*
Decrements the TLAS's reference count, destroying it at zero.

Inputs:

- `tlas`: TLAS whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
tlas_release :: proc(tlas: Tlas, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if tlas == {} {
        return
    }
    api := _device_get_device_api_impl(tlas.device, loc)
    // Let the backend drop its reference and free at zero.
    api.tlas_release(tlas, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared TLAS state embedded at the start of backend implementations.

The device and reference count identify ownership; `destroyed` lets lookup
paths reject a handle whose native acceleration structure was torn down.
*/
_Tlas_Impl :: struct {
    // Backend device that owns the TLAS.
    device:    Device,
    ref:       Ref_Count_Type,
    destroyed: bool,
}

/*
Returns shared TLAS metadata when `tlas` is live, or `nil` for a stale, foreign
or released handle.

Inputs:

- `tlas`: Public top-level acceleration structure handle to resolve.

Returns:

- The shared TLAS header, or `nil` when the handle is not live.
*/
_tlas_lookup_internal_impl :: proc "contextless" (
    tlas: Tlas,
    loc := #caller_location,
) -> ^_Tlas_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if tlas == {} || tlas.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(tlas.device, loc)
    lookup := api.tlas_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(tlas, loc)
}
