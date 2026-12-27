#+vet explicit-allocators
package gpu

/*
Handle to a bottom-level acceleration structure.

A `Blas` stores triangle or axis-aligned bounding box geometry for ray
queries and ray tracing pipelines. Create with `device_create_blas`, populate
with `command_encoder_build_acceleration_structures`, and reference it from a
`Tlas` or a bind group.
*/
Blas :: distinct Handle

/*
Flags controlling acceleration-structure building and capabilities.
*/
Acceleration_Structure_Flag :: enum u8 {
    // Allow incremental updates with a geometry layout that does not change.
    Allow_Update,
    // Allow compaction into a smaller acceleration structure.
    Allow_Compaction,
    // Optimize for fast ray traversal.
    Prefer_Fast_Trace,
    // Optimize for fast builds.
    Prefer_Fast_Build,
    // Optimize for a low memory footprint.
    Low_Memory,
    // Apply per-geometry transform matrices when building a BLAS.
    Use_Transform,
    // Allow returning hit triangle vertex positions.
    Allow_Ray_Hit_Vertex_Return,
}

/*
Bit set of flags applied to a BLAS or TLAS.
*/
Acceleration_Structure_Flags :: bit_set[Acceleration_Structure_Flag;Flags]

/*
Flags for one geometry inside a BLAS.
*/
Acceleration_Structure_Geometry_Flag :: enum u8 {
    // The geometry is opaque; no any-hit shaders are invoked for it.
    Opaque,
    // Guarantee that any-hit shaders are invoked at most once per primitive.
    No_Duplicate_Any_Hit_Invocation,
}

/*
Bit set of flags applied to one BLAS geometry.
*/
Acceleration_Structure_Geometry_Flags :: bit_set[Acceleration_Structure_Geometry_Flag;Flags]

/*
Flags for one instance inside a TLAS.
*/
Acceleration_Structure_Instance_Flag :: enum u8 {
    // Treat triangle front faces as counter-clockwise.
    Front_Face_CCW,
    // Treat the instance as opaque regardless of BLAS geometry flags.
    Force_Opaque,
    // Treat the instance as non-opaque regardless of BLAS geometry flags.
    Force_No_Opaque,
}

/*
Bit set of flags applied to one TLAS instance.
*/
Acceleration_Structure_Instance_Flags :: bit_set[Acceleration_Structure_Instance_Flag;Flags]

/*
Selects between a full build and an incremental update when possible.
`Build` always rebuilds from scratch; `Prefer_Update` refits only when the
structure was previously built with `Allow_Update` and the new build has the
same layout signature, falling back to a full build otherwise.
*/
Acceleration_Structure_Update_Mode :: enum i32 {
    Build,
    Prefer_Update,
}

/*
Identifies either a BLAS or a TLAS in shared acceleration-structure commands.
*/
Acceleration_Structure :: union {
    Blas,
    Tlas,
}

/*
How `command_encoder_copy_acceleration_structure` copies an acceleration
structure.
*/
Acceleration_Structure_Copy_Mode :: enum u8 {
    // Copy the structure without compacting it.
    Clone,
    // Compact a source built with `Allow_Compaction` into a smaller destination.
    Compact,
}

/*
Describes a destination BLAS created for copying another BLAS.
*/
Blas_Copy_Descriptor :: struct {
    label:        string,
    // Storage size of the destination in bytes. Zero uses the source's storage
    // size, which is sufficient for `.Clone`. For `.Compact`, pass the size
    // returned by an `Acceleration_Structure_Compacted_Size` query.
    storage_size: u64,
}

/*
Size-defining attributes of one triangle geometry in a BLAS.
*/
Blas_Triangle_Geometry_Size :: struct {
    vertex_format: Vertex_Format,
    vertex_count:  u32,
    // `.Undefined` when the geometry is non-indexed; otherwise `.Uint16` or
    // `.Uint32` with `index_count` set.
    index_format:  Index_Format,
    index_count:   u32,
    flags:         Acceleration_Structure_Geometry_Flags,
}

/*
Size-defining attributes of one AABB geometry group in a BLAS.
*/
Blas_Aabb_Geometry_Size :: struct {
    primitive_count: u32,
    flags:           Acceleration_Structure_Geometry_Flags,
}

/*
Size-defining description of one BLAS geometry, triangle or AABB.
*/
Blas_Geometry_Size :: union {
    Blas_Triangle_Geometry_Size,
    Blas_Aabb_Geometry_Size,
}

/*
Describes a bottom-level acceleration structure for `device_create_blas`.
*/
Blas_Descriptor :: struct {
    label:       string,
    flags:       Acceleration_Structure_Flags,
    update_mode: Acceleration_Structure_Update_Mode,
    // Sizes of every geometry that will be built into this BLAS. All entries
    // must have the same kind (triangle or AABB).
    geometry:    []Blas_Geometry_Size,
}

/*
Build description for one triangle geometry.
*/
Blas_Triangle_Geometry :: struct {
    vertex_format:           Vertex_Format,
    vertex_count:            u32,
    index_format:            Index_Format,
    index_count:             u32,
    flags:                   Acceleration_Structure_Geometry_Flags,
    vertex_buffer:           Buffer,
    first_vertex:            u32,
    vertex_stride:           u64,
    index_buffer:            Buffer,
    first_index:             u32,
    transform_buffer:        Buffer,
    transform_buffer_offset: u64,
}

/*
Build description for one AABB geometry group.
*/
Blas_Aabb_Geometry :: struct {
    primitive_count:  u32,
    flags:            Acceleration_Structure_Geometry_Flags,
    stride:           u64,
    aabb_buffer:      Buffer,
    primitive_offset: u32,
}

/*
Build description of one BLAS geometry, triangle or AABB.
*/
Blas_Geometry :: union {
    Blas_Triangle_Geometry,
    Blas_Aabb_Geometry,
}

/*
A BLAS and the geometry data to build into it.
*/
Blas_Build_Entry :: struct {
    blas:     Blas,
    geometry: []Blas_Geometry,
}

/*
Creates a bottom-level acceleration structure sized for `descriptor.geometry`.

Inputs:

- `device`: Device that will own the BLAS.
- `descriptor`: Label, flags, update mode and geometry sizes.

Returns:

- The new `Blas`, or `{}` when validation or allocation fails.
*/
device_create_blas :: proc(
    device: Device,
    descriptor: Blas_Descriptor,
    loc := #caller_location,
) -> Blas {
    api := _device_get_device_api_impl(device, loc)
    // Backend allocation sizes native acceleration-structure storage.
    return api.create_blas(device, descriptor, loc)
}

/*
Creates a destination BLAS for copying `source`.

Inputs:

- `device`: Device that will own the copy destination.
- `source`: BLAS whose storage is copied.
- `descriptor`: Optional label and destination storage size.

Returns:

- The new destination `Blas`, or `{}` when validation or allocation fails.

Note:

- The destination is populated by `command_encoder_copy_acceleration_structure`
  and cannot be built directly.
*/
device_create_blas_copy :: proc(
    device: Device,
    source: Blas,
    descriptor: Blas_Copy_Descriptor = {},
    loc := #caller_location,
) -> Blas {
    api := _device_get_device_api_impl(device, loc)
    // Backend allocation sizes the copy destination from the source.
    return api.create_blas_copy(device, source, descriptor, loc)
}

/*
Returns the BLAS storage size in bytes.

Inputs:

- `blas`: BLAS whose storage size is queried.

Returns:

- Storage size of the acceleration structure in bytes.
*/
blas_get_storage_size :: proc(blas: Blas, loc := #caller_location) -> u64 {
    api := _device_get_device_api_impl(blas.device, loc)
    // Query the backend's native storage size.
    return api.blas_get_storage_size(blas, loc)
}

/*
Returns the BLAS's debug label.

Inputs:

- `blas`: BLAS whose label is queried.

Returns:

- The BLAS's current debug label.
*/
blas_get_label :: proc(blas: Blas, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(blas.device, loc)
    // The backend owns the label storage for the BLAS.
    return api.blas_get_label(blas, loc)
}

/*
Sets the BLAS's debug label.

Inputs:

- `blas`: BLAS whose label is updated.
- `label`: New debug label.
*/
blas_set_label :: proc(blas: Blas, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(blas.device, loc)
    // Let the backend copy the label into BLAS-owned storage.
    api.blas_set_label(blas, label, loc)
}

/*
Increments the BLAS's reference count.

Inputs:

- `blas`: BLAS receiving another reference.

Note:

- Every `blas_add_ref()` call must be balanced by `blas_release()`.
*/
blas_add_ref :: proc(blas: Blas, loc := #caller_location) {
    api := _device_get_device_api_impl(blas.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.blas_add_ref(blas, loc)
}

/*
Decrements the BLAS's reference count, destroying it at zero.

Inputs:

- `blas`: BLAS whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
blas_release :: proc(blas: Blas, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if blas == {} {
        return
    }
    api := _device_get_device_api_impl(blas.device, loc)
    // Let the backend drop its reference and free at zero.
    api.blas_release(blas, loc)
}
