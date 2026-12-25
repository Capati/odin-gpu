#+vet explicit-allocators
package gpu

// Handle to a top-level acceleration structure.
//
// A `Tlas` contains instances of `Blas` handles with per-instance transforms
// and masks. Create it with `device_create_tlas` and build it with
// `command_encoder_build_acceleration_structures`.
Tlas :: distinct Handle

// Describes a top-level acceleration structure for `device_create_tlas`.
Tlas_Descriptor :: struct {
    label:         string,
    // Maximum number of instances that can be built into this TLAS.
    max_instances: u32,
    flags:         Acceleration_Structure_Flags,
    update_mode:   Acceleration_Structure_Update_Mode,
}

// One instance in a TLAS build.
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

// A TLAS and the instances to build into it.
Tlas_Build_Entry :: struct {
    tlas:      Tlas,
    instances: []Tlas_Instance,
}

// Creates a top-level acceleration structure sized for `max_instances`.
device_create_tlas: proc(
    device: Device,
    descriptor: Tlas_Descriptor,
    loc := #caller_location,
) -> Tlas

// Describes a destination TLAS created for copying another TLAS.
Tlas_Copy_Descriptor :: struct {
    label:        string,
    // Storage size of the destination in bytes. Zero uses the source's storage
    // size, which is sufficient for `.Clone`. For `.Compact`, pass the size
    // returned by an `Acceleration_Structure_Compacted_Size` query.
    storage_size: u64,
}

// Creates a destination TLAS for copying `source`. The destination is populated
// by `command_encoder_copy_acceleration_structure` and cannot be built directly.
device_create_tlas_copy: proc(
    device: Device,
    source: Tlas,
    descriptor: Tlas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Tlas

// Returns the TLAS storage size in bytes.
tlas_get_storage_size: proc(tlas: Tlas, loc := #caller_location) -> u64

// Returns the TLAS's debug label.
tlas_get_label: proc(tlas: Tlas, loc := #caller_location) -> string

// Sets the TLAS's debug label.
tlas_set_label: proc(tlas: Tlas, label: string, loc := #caller_location)

// Increments the TLAS's reference count.
tlas_add_ref: proc(tlas: Tlas, loc := #caller_location)

// Decrements the TLAS's reference count, destroying it when it reaches zero.
tlas_release: proc(tlas: Tlas, loc := #caller_location)
