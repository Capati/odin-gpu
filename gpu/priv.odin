#+vet explicit-allocators
// #+build !js
#+private
package gpu

// Core
import intr "base:intrinsics"

/*
Internal helpers shared by the native backends and core validation.

This file holds reference counting, usage translation between public descriptors
and tracker use sets, texture-format feature queries and copy-range helpers.
It is private to the package and excluded from JS builds.
*/

/*
Packs a major/minor version into a single comparable number.

Inputs:

- `major`: Major version number.
- `minor`: Minor version number.

Returns:

- `major * 100 + minor`.
*/
ver_pack :: #force_inline proc "contextless" (major, minor: u32) -> u32 {
    return major * 100 + minor
}

/*
Atomic reference-count storage embedded in tracked objects.
*/
Ref_Count_Type :: distinct u32

/*
Initializes an object's reference count to one.

Inputs:

- `obj`: Object with a `ref` field to initialize.

Note:

- The object must start unreferenced; otherwise the assertion fires.
*/
init_ref :: #force_inline proc "contextless" (
    obj: ^$T,
    loc := #caller_location,
) where intr.type_has_field(T, "ref") {
    assert_contextless(
        intr.atomic_load_explicit(&obj.ref, .Relaxed) == 0,
        "[init_ref]: already initialized",
        loc,
    )
    intr.atomic_add(&obj.ref, 1)
}

/*
Adds one reference to an initialized object.

Inputs:

- `obj`: Object whose reference count is incremented.

Note:

- The object must already hold at least one reference.
*/
add_ref :: #force_inline proc "contextless" (
    obj: ^$T,
    loc := #caller_location,
) where intr.type_has_field(T, "ref") {
    assert_contextless(
        intr.atomic_load_explicit(&obj.ref, .Relaxed) > 0,
        "[add_ref]: underflow",
        loc,
    )
    intr.atomic_add(&obj.ref, 1)
}

/*
Drops one reference and reports whether the object can be released.

Inputs:

- `obj`: Object whose reference count is decremented.

Returns:

- `true` when the dropped reference was the last one.

Note:

- The object must already hold at least one reference.
*/
@(require_results)
release_ref :: #force_inline proc "contextless" (
    obj: ^$T,
    loc := #caller_location,
) -> bool where intr.type_has_field(T, "ref") {
    assert_contextless(
        intr.atomic_load_explicit(&obj.ref, .Relaxed) > 0,
        "[release_ref]: underflow",
        loc,
    )
    return intr.atomic_sub(&obj.ref, 1) == 1 // Was this the last reference?
}

/*
Translates public buffer usage flags into internal tracker use bits.

Inputs:

- `usage`: Public buffer usage flags.

Returns:

- Internal `Buffer_Uses` set for the tracker.
*/
map_buffer_usage :: #force_inline proc "contextless" (usage: Buffer_Usages) -> (u: Buffer_Uses) {
    if .Map_Read in usage {
        u |= {.Map_Read}
    }
    if .Map_Write in usage {
        u |= {.Map_Write}
    }
    if .Copy_Src in usage {
        u |= {.Copy_Src}
    }
    if .Copy_Dst in usage {
        u |= {.Copy_Dst}
    }
    if .Index in usage {
        u |= {.Index}
    }
    if .Vertex in usage {
        u |= {.Vertex}
    }
    if .Uniform in usage {
        u |= {.Uniform}
    }
    if .Storage in usage {
        u |= {.Storage_Read_Only, .Storage_Read_Write}
    }
    if .Indirect in usage {
        u |= {.Indirect}
    }
    if .Query_Resolve in usage {
        u |= {.Query_Resolve}
    }
    if .Blas_Input in usage {
        u |= {.Bottom_Level_Acceleration_Structure_Input}
    }
    if .Tlas_Input in usage {
        u |= {.Top_Level_Acceleration_Structure_Input}
    }
    return u
}

/*
Memory preference flags used by backend allocations.
*/
Memory_Flags :: bit_set[Memory_Flag;u32]

/*
Individual memory allocation preferences.
*/
Memory_Flag :: enum {
    // Allocation is short-lived and may use transient memory.
    Transient,
    // Prefer host-coherent memory where available.
    Prefer_Coherent,
}

/*
One pending buffer mapping: the requested mode and optional completion callback.
*/
Buffer_Map_Operation :: struct {
    // Map mode requested by the operation.
    mode:     Map_Mode,
    // Callback invoked when the mapping completes, if any.
    callback: Maybe(Buffer_Map_Callback),
}

/*
A buffer mapping waiting for GPU work before it can become active.
*/
Buffer_Pending_Mapping :: struct {
    // Mapped byte range.
    range:         Range(u64),
    // Requested mapping mode and callback.
    op:            Buffer_Map_Operation,
    // The future `map_async` registered, so unmap/release can cancel it.
    future_id:     u64,
    // hold the parent alive while the mapping is active
    parent_buffer: Buffer,
}

/*
Buffer mapping state for a buffer mapped at creation.
*/
Buffer_Map_State_Init :: struct {
    // Staging buffer carrying the initial mapped contents.
    staging_buffer: Staging_Buffer,
}

/*
Buffer mapping state while waiting for the GPU to finish before mapping.
*/
Buffer_Map_State_Waiting :: Buffer_Pending_Mapping

/*
Active mapped pointer and coherence information.
*/
Buffer_Mapping :: struct {
    // Host pointer to the mapped range.
    ptr:         rawptr,
    // Whether the mapping is host-coherent.
    is_coherent: bool,
}

/*
Byte range of a buffer mapping.
*/
Memory_Range :: Range(u64)

/*
Buffer mapping state while the range is mapped.
*/
Buffer_Map_State_Active :: struct {
    using mapping: Buffer_Mapping,
    // Mapped byte range.
    range:         Memory_Range,
    // Requested map mode.
    mode:          Map_Mode,
}

/*
Buffer mapping state while the buffer is not mapped.
*/
Buffer_Map_State_Idle :: struct {}

/*
Union of all buffer mapping states.
*/
Buffer_Map_State_Impl :: union #no_nil {
    Buffer_Map_State_Init,
    Buffer_Map_State_Waiting,
    Buffer_Map_State_Active,
    Buffer_Map_State_Idle,
}

/*
Texture format capability flags.
*/
Texture_Format_Capabilities :: bit_set[Texture_Format_Capabilities_Flags;u32]

/*
Individual texture-format capability bits.
*/
Texture_Format_Capabilities_Flags :: enum u32 {
    // Format can be sampled.
    Sampled,
    // Format can be sampled with a linear sampler.
    Sampled_Linear,
    // Format can be sampled with a min/max reduction sampler.
    Sampled_Minmax,

    // Format can be used as storage with read-only access.
    Storage_Read_Only,
    // Format can be used as storage with write-only access.
    Storage_Write_Only,
    // Format can be used as storage with both read and write access.
    Storage_Read_Write,
    // Format can be used as storage with atomics.
    Storage_Atomic,

    // Format can be used as color and input attachment.
    Color_Attachment,
    // Format can be used as color (with blending) and input attachment.
    Color_Attachment_Blend,
    // Format can be used as depth-stencil and input attachment.
    Depth_Stencil_Attachment,

    // Format can be multisampled by x2.
    Multisample_X2,
    // Format can be multisampled by x4.
    Multisample_X4,
    // Format can be multisampled by x8.
    Multisample_X8,
    // Format can be multisampled by x16.
    Multisample_X16,

    // Format can be used for render pass resolve targets.
    Multisample_Resolve,

    // Format can be copied from.
    Copy_Src,
    // Format can be copied to.
    Copy_Dst,
}

/*
Texture format aspect flags.
*/
Format_Aspects :: bit_set[Texture_Format_Aspect;u8]

/*
Individual texture format aspects and planes.
*/
Texture_Format_Aspect :: enum {
    // Color aspect.
    Color,
    // Depth aspect.
    Depth,
    // Stencil aspect.
    Stencil,
    // First multi-planar plane.
    Plane0,
    // Second multi-planar plane.
    Plane1,
    // Third multi-planar plane.
    Plane2,
}

/*
Translates public texture usage flags into internal tracker uses for one aspect.

Inputs:

- `usage`: Public texture usage flags.
- `aspect`: Format aspects the texture covers.
- `flags`: Format feature flags used for storage access checks.

Returns:

- Internal `Texture_Uses` set for the tracker.
*/
map_texture_usage :: proc(
    usage: Texture_Usages,
    aspect: Format_Aspects,
    flags: Texture_Format_Feature_Flags,
    loc := #caller_location,
) -> (
    u: Texture_Uses,
) {
    if .Copy_Src in usage {u |= {.Copy_Src}}
    if .Copy_Dst in usage {u |= {.Copy_Dst}}
    if .Texture_Binding in usage {u |= {.Resource}}
    if .Storage_Binding in usage {
        if .Storage_Read_Only in flags {u |= {.Storage_Read_Only}}
        if .Storage_Write_Only in flags {u |= {.Storage_Write_Only}}
        if .Storage_Read_Write in flags {u |= {.Storage_Read_Write}}
    }
    is_color := aspect & {.Color, .Plane0, .Plane1, .Plane2} != {}
    if .Render_Attachment in usage && is_color {
        {u |= {.Color_Target}}
    }
    if .Render_Attachment in usage && !is_color {
        {u |= {.Depth_Write, .Depth_Read, .Stencil_Write, .Stencil_Read}}
    }
    if .Storage_Atomic in usage {u |= {.Storage_Atomic}}
    if .Transient_Attachment in usage {u |= {.Transient}}
    return
}

/*
Returns the aspects present in a texture format.

Inputs:

- `format`: Texture format to classify.

Returns:

- Aspect mask for the format.
*/
texture_format_aspects_from :: proc(format: Texture_Format) -> Format_Aspects {
    #partial switch format {
    case .Stencil8:
        return {.Stencil}
    case .Depth16_Unorm, .Depth32_Float, .Depth24Plus:
        return {.Depth}
    case .Depth32Float_Stencil8, .Depth24Plus_Stencil8:
        return {.Depth, .Stencil}
    case .NV12, .P010:
        return {.Plane0, .Plane1}
    case:
        return {.Color}
    }
}

/*
Derives the tracker uses for a texture descriptor.

Inputs:

- `desc`: Texture descriptor to inspect.
- `format_features`: Features supported by the texture format.

Returns:

- Internal `Texture_Uses` for the image.
*/
map_texture_usage_for_texture :: proc(
    desc: Texture_Descriptor,
    format_features: Texture_Format_Features,
    loc := #caller_location,
) -> (
    uses: Texture_Uses,
) {
    // The image's use set is derived by the tracker, which owns the two guarantees
    // an image needs to exist at all: it always carries `Copy_Dst` so the range can
    // be defined, and it always carries a view-capable use so `createView` is legal.
    //
    // Deriving it here from `map_texture_usage` would instead hand `Color_Target` to
    // any 2D texture whose *format* supports render attachments, whether or not the
    // application asked for `Render_Attachment`.
    uses = texture_descriptor_image_uses(desc, format_features)

    // `Transient` is not a tracked use — the tracker's state sets never carry it —
    // but the Vulkan image must be created with `TRANSIENT_ATTACHMENT`, so it is
    // added here, after the derivation.
    if .Transient_Attachment in desc.usage {
        uses += {.Transient}
    }
    return
}

/*
Builds format features from an adapter's raw format capabilities.

Inputs:

- `adapter`: Adapter that reports the format capabilities.
- `format`: Texture format to describe.

Returns:

- Allowed usage set and feature flags for the format.
*/
adaper_texture_format_features :: proc(
    adapter: Adapter,
    format: Texture_Format,
    loc := #caller_location,
) -> Texture_Format_Features {
    caps := _adapter_texture_format_capabilities(adapter, format, loc)
    allowed_usages: Texture_Usages

    if .Copy_Src in caps {allowed_usages |= {.Copy_Src}}
    if .Copy_Dst in caps {allowed_usages |= {.Copy_Dst}}

    if .Sampled in caps {allowed_usages |= {.Texture_Binding}}
    if caps & {
                   .Storage_Write_Only,
                   .Storage_Read_Only,
                   .Storage_Read_Write,
                   .Storage_Atomic,
               } != {} {
        allowed_usages |= {.Storage_Binding}
    }

    if caps & {.Color_Attachment, .Depth_Stencil_Attachment} != {} {
        allowed_usages |= {.Render_Attachment, .Transient_Attachment}
    }
    if .Storage_Atomic in caps {allowed_usages |= {.Storage_Atomic}}

    flags: Texture_Format_Feature_Flags

    if .Storage_Read_Only in caps {flags |= {.Storage_Read_Only}}
    if .Storage_Write_Only in caps {flags |= {.Storage_Write_Only}}
    if .Storage_Read_Write in caps {flags |= {.Storage_Read_Write}}

    if .Storage_Atomic in caps {flags |= {.Storage_Atomic}}

    if .Sampled_Linear in caps {flags |= {.Filterable}}

    if .Color_Attachment_Blend in caps {flags |= {.Blendable}}

    if .Multisample_X2 in caps {flags |= {.Multisample_X2}}
    if .Multisample_X4 in caps {flags |= {.Multisample_X4}}
    if .Multisample_X8 in caps {flags |= {.Multisample_X8}}
    if .Multisample_X16 in caps {flags |= {.Multisample_X16}}

    if .Multisample_Resolve in caps {flags |= {.Multisample_Resolve}}

    return {
        allowed_usages,
        flags,
    }
}

/*
Returns a device's format features, applying device-level float gates.

Inputs:

- `device`: Device whose capabilities apply.
- `format`: Texture format to describe.

Returns:

- Allowed usage set and feature flags for the format.
*/
device_texture_format_features :: proc(
    device: Device,
    format: Texture_Format,
    loc := #caller_location,
) -> Texture_Format_Features {
    // device_features := device_get_features_view(device, loc)

    adapter := device_get_adapter(device, loc)
    format_features := adaper_texture_format_features(adapter, format, loc)
    if (format == .R32_Float || format == .RG32_Float || format == .RGBA32_Float) &&
       !device_has_feature(device, .Float32_Filterable) {
        format_features.flags -= {.Filterable}
    }
    if (format == .R32_Float || format == .RG32_Float || format == .RGBA32_Float) &&
       !device_has_feature(device, .Float32_Blendable) {
        format_features.flags -= {.Blendable}
    }

    // Feature-gated format usages must stay disabled even when raw adapter
    // capabilities expose them. GL always reads adapter capabilities, and
    // other backends do so when Texture_Adapter_Specific_Format_Features is
    // enabled.
    #partial switch format {
    case .RG11B10_Ufloat:
        if !device_has_feature(device, .RG11B10_Ufloat_Renderable) {
            format_features.allowed_usages &~= {.Render_Attachment, .Transient_Attachment}
            format_features.flags &~= {.Multisample_Resolve}
        }
    case .BGRA8_Unorm:
        if !device_has_feature(device, .BGRA8_Unorm_Storage) {
            format_features.allowed_usages &~= {.Storage_Binding, .Storage_Atomic}
            format_features.flags &~= {
                .Storage_Read_Only,
                .Storage_Write_Only,
                .Storage_Read_Write,
                .Storage_Atomic,
            }
        }
    }
    return format_features
}

/*
Describes format features together with whether the device supports the format.

Inputs:

- `device`: Device to query.
- `format`: Texture format to describe.

Returns:

- Format features and whether the required feature is enabled.
*/
device_describe_format_features :: proc(
    device: Device,
    format: Texture_Format,
    loc := #caller_location,
) -> (
    features: Texture_Format_Features,
    ok: bool,
) {
    device_features := device_get_features(device, loc)

    required_features := texture_format_required_features(format, loc)
    // A zero feature is the "no extra feature required" sentinel here; texture
    // formats never require the zero-valued feature.
    ok = required_features == {} || device_has_feature(device, required_features)

    // OpenGL/GLES/WebGL2 are downlevel backends for WebGPU format guarantees,
    // so always consult the adapter's probed capabilities there instead of
    // assuming the guaranteed table. Other backends use adapter-specific
    // capabilities only when the device opts into
    // Texture_Adapter_Specific_Format_Features.
    backend := device_backend(device, loc)
    downlevel := backend == .OpenGL || backend == .OpenGLES
    if device_has_feature(device, .Texture_Adapter_Specific_Format_Features) || downlevel {
        features = device_texture_format_features(device, format, loc)
    } else {
        features = texture_format_guaranteed_format_features(format, device_features[:], loc)
    }

    return
}

/*
Derives the internal tracker usage of a buffer bound through this layout entry,
and whether the binding declared it as storage.

Inputs:

- `entry`: Bind-group layout entry to inspect.

Returns:

- Buffer uses and whether the entry is a storage buffer.

Note:

- Any non-buffer binding panics.
*/
bind_group_buffer_internal_use :: proc(
    entry: Bind_Group_Layout_Entry,
    loc := #caller_location,
) -> (
    uses: Buffer_Uses,
    is_storage: bool,
) {
    layout: Buffer_Binding_Layout
    #partial switch t in entry.type {
    case Buffer_Binding_Layout:
        layout = t
    case:
        panic("Expected uniform buffer, storage buffer or readonly storage buffer", loc)
    }

    is_storage = layout.type == .Storage || layout.type == .Read_Only_Storage

    #partial switch layout.type {
    case .Uniform:
        uses = {.Uniform}
    case .Storage:
        uses = {.Storage_Read_Write}
    case .Read_Only_Storage:
        uses = {.Storage_Read_Only}
    case:
        panic("Expected uniform buffer, storage buffer or readonly storage buffer", loc)
    }

    return
}

/*
Derives the internal tracker usage of a texture view bound through this layout
entry, and whether the binding declared it as storage.

Inputs:

- `entry`: Bind-group layout entry to inspect.

Returns:

- Texture uses and whether the entry is a storage texture.

Note:

- Any non-texture binding panics.
*/
bind_group_view_internal_use :: proc(
    entry: Bind_Group_Layout_Entry,
    loc := #caller_location,
) -> (
    uses: Texture_Uses,
    is_storage: bool,
) {
    switch t in entry.type {
    case Texture_Binding_Layout:
        uses = {.Resource}
        is_storage = false
    case Storage_Texture_Binding_Layout:
        is_storage = true
        #partial switch t.access {
        case .Write_Only:
            uses = {.Storage_Write_Only}
        case .Read_Only:
            uses = {.Storage_Read_Only}
        case .Read_Write:
            uses = {.Storage_Read_Write}
        case:
            uses = {.Storage_Read_Write}
        }
    case:
        panic("Expected texture or storage texture binding", loc)
    case Buffer_Binding_Layout,
         Sampler_Binding_Layout,
         External_Texture_Binding_Layout,
         Acceleration_Structure_Binding_Layout:
        panic("Expected texture or storage texture binding", loc)
    }

    return
}

/*
Description of a buffer-to-buffer copy range.
*/
Buffer_Copy :: struct {
    // Source byte offset.
    src_offset: u64,
    // Destination byte offset.
    dst_offset: u64,
    // Number of bytes to copy.
    size:       u64,
}

/*
Subresource and origin for one side of a texture copy.
*/
Texture_Copy_Base :: struct {
    // Mip level being copied.
    mip_level:   u32,
    // Array layer being copied.
    array_layer: u32,
    // Origin within a texture.
    // Note:    for 1D and 2D textures, Z must be 0.
    origin:      Origin_3D,
    // Format aspects being copied.
    aspect:      Format_Aspects,
}

/*
Copy extent in texels.
*/
Copy_Extent :: struct {
    // Width in texels.
    width:  u32,
    // Height in texels.
    height: u32,
    // Depth in texels.
    depth:  u32,
}

/*
Description of a texture-to-texture copy.
*/
Texture_Copy :: struct {
    // Source subresource and origin.
    src_base: Texture_Copy_Base,
    // Destination subresource and origin.
    dst_base: Texture_Copy_Base,
    // Copied extent.
    size:     Copy_Extent,
}

/*
Description of a buffer-to-texture or texture-to-buffer copy.
*/
Buffer_Texture_Copy :: struct {
    // Texel copy layout for the buffer side.
    buffer_layout: Texel_Copy_Buffer_Layout,
    // Texture subresource and origin.
    texture_base:  Texture_Copy_Base,
    // Copied extent.
    size:          Copy_Extent,
}

/*
Converts a 3D extent into a copy extent for the texture dimension.

Inputs:

- `extent`: Source extent.
- `dim`: Texture dimension.

Returns:

- Copy extent with depth forced to 1 for 1D/2D textures.
*/
map_extent_to_copy_size :: proc(
    extent: Extent_3D,
    dim: Texture_Dimension,
    loc := #caller_location,
) -> Copy_Extent {
    assert(dim != .Undefined, "Invalid texture dimension", loc)
    depth: u32
    #partial switch dim {
    case .D1, .D2:
        depth = 1
    case .D3:
        depth = extent.depth_or_array_layers
    case:
        unreachable()
    }
    return {
        width  = extent.width,
        height = extent.height,
        depth  = depth,
    }
}

/*
Returns the copy extent for a texture descriptor.

Inputs:

- `self`: Texture descriptor to inspect.

Returns:

- Copy extent matching the descriptor size and dimension.
*/
texture_descriptor_copy_extent :: proc(self: Texture_Descriptor) -> Copy_Extent {
    return map_extent_to_copy_size(self.size, self.dimension)
}

/*
A D2 texture is cube-compatible if it has square faces and a layer count
that is a multiple of 6.

This is a storage-shape check for backends that can create cube views on a
cube-compatible image or resource (Vulkan, D3D11). It is independent from the
default binding view dimension, which `texture_binding_view_dimension` or
`texture_descriptor_texture_binding_view_dimension` decide.

Inputs:

- `self`: Resolved texture descriptor to test.

Returns:

- `true` when the texture can be used as a cube or cube-array.
*/
texture_descriptor_is_cube_compatible :: #force_inline proc "contextless" (
    self: _Texture_Descriptor_Impl,
) -> bool {
    return(
        self.dimension == .D2 &&
        self.size.width == self.size.height &&
        is_multiple_of(self.size.depth_or_array_layers, 6) \
    )
}

/*
Resolves the mapped byte range size for a map request.

Inputs:

- `allocated_size`: Total allocated buffer size.
- `requested_size`: Requested range size, or `WHOLE_MAP_SIZE`.
- `offset`: Offset into the allocation.

Returns:

- Resolved range size clamped/checked against the allocation.
*/
@(private, require_results)
resolve_mapped_range_size :: proc(
    allocated_size: u64,
    requested_size: uint = WHOLE_MAP_SIZE,
    offset: uint = 0,
    loc := #caller_location,
) -> u64 {
    assert(is_multiple_of(offset, MAP_ALIGNMENT), "unaligned offset", loc)
    assert(u64(offset) <= allocated_size, "offset past end of mapped range", loc)

    range_size: u64
    if requested_size == WHOLE_MAP_SIZE || requested_size == 0 {
        range_size = intr.saturating_sub(allocated_size, u64(offset))
    } else {
        range_size = u64(requested_size)
        assert(
            u64(offset) + range_size <= allocated_size,
            "requested range extends past end of mapped range",
            loc,
        )
    }

    assert(is_multiple_of(range_size, COPY_BUFFER_ALIGNMENT), "unaligned range size", loc)

    return range_size
}

/*
Device alignment and ray-tracing scratch requirements.
*/
Alignments :: struct {
    // The alignment of the start of the buffer used as a GPU copy source.
    buffer_copy_offset:                         u64,
    // The alignment of the row pitch of the texture data stored in a buffer
    // that is used in a GPU copy operation.
    buffer_copy_pitch:                          u64,
    // The finest alignment of bound range checking for uniform buffers.
    uniform_bounds_check_alignment:             u64,
    // The size of the raw TLAS instance
    raw_tlas_instance_size:                     u32,
    // What the scratch buffer for building an acceleration structure must be
    // aligned to
    ray_tracing_scratch_buffer_alignment:       u32,
    // How large a single piece of group data is. That is, how large the vector
    // returned from `device_get_raytracing_pipeline_group_data` is.
    //
    // If ray tracing pipelines are implemented, this must be non zero.
    ray_tracing_pipeline_group_data_size:       u32,
    // If ray tracing pipelines are implemented, this must be a power of two
    // (and non zero).
    ray_tracing_pipeline_group_data_alignment:  u32,
    // If ray tracing pipelines are implemented, this must be a power of two
    // (and non zero).
    //
    // The offset within `PipelineGroupData` must be a multiple of this
    ray_tracing_pipeline_data_offset_alignment: u32,
}
