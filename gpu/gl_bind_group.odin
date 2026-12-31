#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import gl "lib/gl"

/*
WebGL2 bind group layouts, pipeline layouts and bind groups.

Normalizes public layout and bind group descriptors into the small resource set
WebGL2 can address (uniform buffers, sampled textures and samplers), maps each
binding to a fixed uniform/texture/sampler slot, retains the resources a bind
group references and owns the label/refcount lifetime of every handle.
*/

/*
Resource category stored by a WebGL2 pipeline layout entry.

The kind selects which GL slot space a binding consumes and which raw binding
payload a bind group entry carries.
*/
GL_Binding_Kind :: enum u8 {
    // Uniform buffer bound through a `UNIFORM_BUFFER` slot.
    Uniform_Buffer,
    // Shader storage buffer bound through a `SHADER_STORAGE_BUFFER` slot.
    Storage_Buffer,
    // Sampled texture bound through a texture unit.
    Texture,
    // Sampler object bound through a texture unit.
    Sampler,
    // Storage texture bound through an image unit.
    Storage_Texture,
}

/*
Normalized layout entry recorded in a WebGL2 pipeline layout.

Pairs a public binding number with its category, resolved GL slot index and
shader-stage visibility.
*/
GL_Layout_Entry_Info :: struct {
    // Binding number inside the bind group.
    binding:            u32,
    // Resource category of the binding.
    kind:               GL_Binding_Kind,
    // Resolved GL slot (uniform block, texture unit or sampler unit).
    slot:               u32,
    // Shader stages that can see the binding.
    visibility:         Shader_Stages,
    // Whether the binding consumes a dynamic offset.
    has_dynamic_offset: bool,
    // Normalized access mode for storage texture bindings.
    storage_access:     Storage_Texture_Access,
    // Whether a storage buffer binding is writable.
    storage_writable:   bool,
    // Texture view dimension the shader binding must match (`.Undefined` when
    // unconstrained).
    view_dimension:     Texture_View_Dimension,
    // Sample type of sampled texture bindings.
    sample_type:        Texture_Sample_Type,
    // Whether sampled texture bindings require a multisampled texture.
    multisampled:       bool,
    // Texel format of storage texture bindings.
    storage_format:     Texture_Format,
    // Sampler type of sampler bindings.
    sampler_type:       Sampler_Binding_Type,
}

/*
Per-group layout summary embedded in a WebGL2 pipeline layout.

Entries are sorted by binding number so dynamic offsets and bind replay are
deterministic.
*/
GL_Group_Info :: struct {
    // Sorted layout entries of one bind group index; nil for empty group slots.
    entries: []GL_Layout_Entry_Info,
}

/*
State for one WebGL2 bind group layout.

Wraps the shared layout header with the table handle, owned label and the
entry map indexed by binding number.
*/
GL_Bind_Group_Layout_Impl :: struct {
    // Shared layout fields: owning device and reference count.
    using base: _Bind_Group_Layout_Impl,
    // Key of this layout in the device bind-group-layout table.
    handle:     GL_Bind_Group_Layout_Handle,
    // Owned debug label text.
    label:      string,
    // Public reference count mirrored for atomic release checks.
    ref:        Ref_Count_Type,
}

/*
State for one WebGL2 pipeline layout.

Holds the referenced bind group layouts, the per-group slot assignments derived
from them and the total slot counts validated against the device limits.
*/
GL_Pipeline_Layout_Impl :: struct {
    // Shared pipeline-layout fields: owning device and reference count.
    using base:              _Pipeline_Layout_Impl,
    // Key of this layout in the device pipeline-layout table.
    handle:                  GL_Pipeline_Layout_Handle,
    // Owned debug label text.
    label:                   string,
    // Per-group slot assignments, indexed by bind group index.
    group_infos:             []GL_Group_Info,
    // Retained bind group layout handles; `{}` marks an empty group slot.
    bind_group_layouts:      [MAX_BIND_GROUPS]Bind_Group_Layout,
    // Immediate-data size in bytes; emulated through uniform variables.
    immediate_size:          u32,
    // Total uniform buffer slots consumed by the layout.
    uniform_slots:           u32,
    // Total storage buffer slots consumed by the layout.
    storage_slots:           u32,
    // Total texture units consumed by the layout.
    texture_slots:           u32,
    // Total sampler slots consumed by the layout.
    sampler_slots:           u32,
    // Total image units consumed by the layout.
    image_slots:             u32,
}

/*
Raw uniform buffer binding cached by a WebGL2 bind group.

Keeps the retaining handle, the implementation pointer used for liveness checks
and the resolved GL buffer range needed at replay time.
*/
GL_Raw_Buffer_Binding :: struct {
    // Retained public buffer handle.
    buffer:      Buffer,
    // Cached buffer implementation used for destroyed-resource validation.
    buffer_impl: ^GL_Buffer_Impl,
    // Native GL buffer name captured when the group was created.
    gl_buffer:   gl.Buffer,
    // Byte offset of the bound range.
    offset:      u64,
    // Resolved byte size of the bound range.
    size:        u64,
    // Whether the binding consumes a dynamic offset.
    is_dynamic:  bool,
    // Uniform buffer offset alignment required for dynamic offsets.
    alignment:   u64,
}

/*
Raw sampled texture binding cached by a WebGL2 bind group.

Keeps the retained view and backing texture handles plus the cached
implementations needed for replay and liveness checks.
*/
GL_Raw_Texture_Binding :: struct {
    // Retained public texture-view handle.
    view:         Texture_View,
    // Cached texture-view implementation used when binding this unit.
    view_impl:    ^GL_Texture_View_Impl,
    // Retained backing texture handle.
    texture:      Texture,
    // Cached texture implementation used for destroyed-resource validation.
    texture_impl: ^GL_Texture_Impl,
}

/*
Raw sampler binding cached by a WebGL2 bind group.

Keeps the retained sampler handle, its implementation pointer and the native GL
sampler name recorded at creation time.
*/
GL_Raw_Sampler_Binding :: struct {
    // Retained public sampler handle.
    sampler:      Sampler,
    // Cached sampler implementation used for liveness checks.
    sampler_impl: ^GL_Sampler_Impl,
    // Native GL sampler object captured when the group was created.
    gl_sampler:   gl.Sampler,
}

/*
Validated resource payload of one WebGL2 bind group entry.

The active variant matches the entry kind and owners the retained resource.
*/
GL_Raw_Binding :: union {
    GL_Raw_Buffer_Binding,
    GL_Raw_Texture_Binding,
    GL_Raw_Sampler_Binding,
}

/*
Recorded state for one binding of a WebGL2 bind group.

Pairs the binding number with its category and the validated resource payload.
*/
GL_Bind_Group_Entry :: struct {
    // Binding number inside the bind group.
    binding: u32,
    // Resource category stored by this entry.
    kind:    GL_Binding_Kind,
    // Validated resource payload matching `kind`.
    raw:     GL_Raw_Binding,
}

/*
Recorded state for one WebGL2 bind group.

Owns the retained resources of every entry, the layout that validated the group
and the usage state merged from those resources.
*/
GL_Bind_Group_Impl :: struct {
    // Shared bind group fields: device, layout, usage state and refcount.
    using base:            _Bind_Group_Impl,
    // Key of this bind group in the device bind-group table.
    handle:                GL_Bind_Group_Handle,
    // Owned debug label text.
    label:                 string,
    // Validated entries sorted by binding number.
    entries:               []GL_Bind_Group_Entry,
    // Cached layout implementation used for slot lookups at replay time.
    layout_impl:           ^GL_Bind_Group_Layout_Impl,
    // Number of entries that consume a dynamic offset.
    dynamic_binding_count: u32,
}

/*
Resolves a bind group layout handle to its WebGL2 implementation.

Inputs:

- `layout`: Bind group layout handle to look up.

Returns:

- Pointer to the live `GL_Bind_Group_Layout_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_bind_group_layout_get_impl :: #force_inline proc "contextless" (
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^GL_Bind_Group_Layout_Impl {
    // Resolve through the owning device's bind group layout table.
    device_impl := gl_device_get_impl(layout.device, loc)
    return get_handle_impl(&device_impl.bind_group_layouts, layout.handle, loc)
}

/*
Returns the shared bind-group-layout state, or `nil` when the handle is stale,
cross-device, or publicly released.

Inputs:

- `layout`: Public bind group layout handle to resolve.

Returns:

- The shared layout header, or `nil` when the handle is not live.
*/
@(require_results)
gl_bind_group_layout_get_internal_impl :: proc "contextless" (
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^_Bind_Group_Layout_Impl {
    // Empty or device-less handles cannot name a live layout.
    if layout == {} || layout.device == nil {
        return nil
    }
    device_impl := gl_device_get_impl(layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.bind_group_layouts,
        unpack_handle(GL_Bind_Group_Layout_Handle, layout.handle),
    )
    // Reject stale handles and layouts whose last reference was dropped.
    if impl == nil || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Creates a WebGL2 bind group layout from validated entries.

Inputs:

- `device`: Device that will own the layout.
- `descriptor`: Layout descriptor providing the debug label.
- `entries`: Validated bind group layout entries to copy.

Returns:

- A new `Bind_Group_Layout` handle, or `{}` when an entry uses a feature the
  WebGL2 backend cannot express.

Note:

- Rejects binding arrays, storage buffers, unsupported texture dimensions
  (1D on WebGL2/GLES, cube arrays without context support), multisampled
  bindings, storage textures, external textures and acceleration structures
  before allocating any state.
- Entries are indexed by binding number in the layout map and the label is
  cloned with the device allocator.
*/
@(require_results)
gl_create_bind_group_layout :: proc(
    device: Device,
    descriptor: Bind_Group_Layout_Descriptor,
    entries: []Bind_Group_Layout_Entry,
    loc := #caller_location,
) -> Bind_Group_Layout {
    device_impl := gl_device_get_impl(device, loc)

    // Reject every entry shape WebGL2 cannot map onto fixed GL slots.
    valid := true
    for entry in entries {
        if entry.count != 0 {
            gpu_report_validation_error(
                device,
                "binding arrays are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
        }
        #partial switch t in entry.type {
        case Buffer_Binding_Layout:
            if (t.type == .Storage || t.type == .Read_Only_Storage) &&
               !gl_caps_supports_compute(&device_impl.caps) {
                gpu_report_validation_error(
                    device,
                    "storage buffers are not supported by this GL context",
                    loc,
                )
                valid = false
            }
        case Texture_Binding_Layout:
            if (t.view_dimension == .D1 && device_impl.caps.version.is_embedded) ||
               (t.view_dimension == .Cube_Array &&
                       !gl_cube_map_array_supported(&device_impl.caps)) {
                gpu_report_validation_error(
                    device,
                    "texture binding dimension is not supported by the GL backend",
                    loc,
                )
                valid = false
            }
            if t.multisampled &&
               !gl_multisampled_texture_binding_supported(&device_impl.caps) {
                gpu_report_validation_error(
                    device,
                    "multisampled texture bindings are not supported by this GL context",
                    loc,
                )
                valid = false
            }
        case Storage_Texture_Binding_Layout:
            if !gl_caps_supports_compute(&device_impl.caps) {
                gpu_report_validation_error(
                    device,
                    "storage textures are not supported by this GL context",
                    loc,
                )
                valid = false
            } else if t.view_dimension != .D2 &&
               t.view_dimension != .D2_Array &&
               t.view_dimension != .D3 {
                gpu_report_validation_error(
                    device,
                    "storage texture dimension is not supported by the GL backend",
                    loc,
                )
                valid = false
            }
        case External_Texture_Binding_Layout:
            gpu_report_validation_error(
                device,
                "external textures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
        case Acceleration_Structure_Binding_Layout:
            gpu_report_validation_error(
                device,
                "acceleration structures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
        }
    }
    if !valid {
        return {}
    }

    // Publish the layout in the device table.
    impl, handle := add_impl(&device_impl.bind_group_layouts, GL_Bind_Group_Layout_Impl {
            base = _Bind_Group_Layout_Impl{device = device},
            handle = {},
        })
    if impl == nil {
        return {}
    }
    // Own the entry map and the optional label.
    impl.handle = handle
    impl.entries = make(map[u32]Bind_Group_Layout_Entry, len(entries), device_impl.allocator)
    for entry in entries {
        impl.entries[entry.binding] = entry
    }
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Bind_Group_Layout, device, handle)
}

/*
Returns the bind group layout's debug label.

Inputs:

- `layout`: Layout whose label is queried.

Returns:

- The stored label string.
*/
gl_bind_group_layout_get_label :: proc(
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> string {
    // Return the owned label text stored on the implementation.
    return gl_bind_group_layout_get_impl(layout, loc).label
}

/*
Replaces the bind group layout's debug label.

Inputs:

- `layout`: Layout whose label is replaced.
- `label`: New label text.
*/
gl_bind_group_layout_set_label :: proc(
    layout: Bind_Group_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := gl_bind_group_layout_get_impl(layout, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the bind group layout's reference count.

Inputs:

- `layout`: Layout to retain.
*/
gl_bind_group_layout_add_ref :: proc(layout: Bind_Group_Layout, loc := #caller_location) {
    impl := gl_bind_group_layout_get_impl(layout, loc)
    // Retain the bind group layout implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 bind group layout.

Inputs:

- `layout`: Layout handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; the last reference frees the entry map, the
  label and retires the table entry.
*/
gl_bind_group_layout_release :: proc(layout: Bind_Group_Layout, loc := #caller_location) {
    // Empty handles name no live layout.
    if layout == {} {
        return
    }
    device_impl := gl_device_get_impl(layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.bind_group_layouts,
        unpack_handle(GL_Bind_Group_Layout_Handle, layout.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Free the entry map and label, then retire the table entry.
        context.allocator = device_impl.allocator
        delete(impl.entries)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.bind_group_layouts, impl.handle)
    }
}

// -----------------------------------------------------------------------------
// Pipeline layout
// -----------------------------------------------------------------------------

/*
Resolves a pipeline layout handle to its WebGL2 implementation.

Inputs:

- `layout`: Pipeline layout handle to look up.

Returns:

- Pointer to the live `GL_Pipeline_Layout_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_pipeline_layout_get_impl :: #force_inline proc "contextless" (
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^GL_Pipeline_Layout_Impl {
    // Resolve through the owning device's pipeline layout table.
    device_impl := gl_device_get_impl(layout.device, loc)
    return get_handle_impl(&device_impl.pipeline_layouts, layout.handle, loc)
}

/*
Returns the shared pipeline-layout state, or `nil` when the handle is stale,
cross-device, or publicly released.

Inputs:

- `layout`: Public pipeline layout handle to resolve.

Returns:

- The shared pipeline layout header, or `nil` when the handle is not live.
*/
@(require_results)
gl_pipeline_layout_get_internal_impl :: proc "contextless" (
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^_Pipeline_Layout_Impl {
    // Empty or device-less handles cannot name a live pipeline layout.
    if layout == {} || layout.device == nil {
        return nil
    }
    device_impl := gl_device_get_impl(layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.pipeline_layouts,
        unpack_handle(GL_Pipeline_Layout_Handle, layout.handle),
    )
    // Reject stale handles and layouts whose last reference was dropped.
    if impl == nil || intr.atomic_load_explicit(&impl.base.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Builds a WebGL2 pipeline layout and assigns GL slots to every group entry.

Inputs:

- `device`: Device that will own the pipeline layout.
- `descriptor`: Pipeline layout descriptor naming the group layouts.

Returns:

- A new `Pipeline_Layout` handle, or `{}` when validation or allocation fails.

Note:

- Immediate data is emulated through shader uniform variables.
- Null group layout slots are legal and simply contribute no entries.
- Slot counts are validated against `GL_MAX_UBO_SLOTS`,
  `GL_MAX_TEXTURE_SLOTS` and `GL_MAX_SAMPLER_SLOTS`.
- Each referenced bind group layout is retained and released with the pipeline
  layout.
*/
@(private = "file")
gl_create_pipeline_layout_impl :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    device_impl := gl_device_get_impl(device, loc)

    group_infos := make(
        []GL_Group_Info,
        len(descriptor.bind_group_layouts),
        device_impl.allocator,
    )
    cleanup_infos :: proc(group_infos: []GL_Group_Info, allocator: runtime.Allocator) {
        // Free every entry array before the outer slice.
        for info in group_infos {
            if info.entries != nil {
                delete(info.entries, allocator)
            }
        }
        delete(group_infos, allocator)
    }
    ok := true

    uniform_slot: u32
    storage_slot: u32
    texture_slot: u32
    sampler_slot: u32
    image_slot: u32

    // Walk the group layouts and hand out sequential GL slots per category.
    for bgl, group in descriptor.bind_group_layouts {
        // A null layout slot is legal and simply has no resource entries.
        if bgl == {} {
            continue
        }
        bgl_impl, bgl_ok := gl_lookup_bind_group_layout(device, bgl, loc)
        if !bgl_ok {
            ok = false
            break
        }
        entries := make(
            [dynamic]GL_Layout_Entry_Info,
            0,
            len(bgl_impl.entries),
            device_impl.allocator,
        )
        for binding, entry in bgl_impl.entries {
            info := GL_Layout_Entry_Info {
                binding    = binding,
                visibility = entry.visibility,
            }
            switch t in entry.type {
            case Buffer_Binding_Layout:
                #partial switch t.type {
                case .Uniform:
                    info.kind = .Uniform_Buffer
                    info.slot = uniform_slot
                    uniform_slot += 1
                case .Storage, .Read_Only_Storage:
                    if !gl_caps_supports_compute(&device_impl.caps) {
                        gpu_report_validation_error(
                            device,
                            "storage buffers are not supported by this GL context",
                            loc,
                        )
                        ok = false
                        break
                    }
                    info.kind = .Storage_Buffer
                    info.slot = storage_slot
                    info.storage_writable = t.type == .Storage
                    storage_slot += 1
                case:
                    gpu_report_validation_error(
                        device,
                        "buffer binding type is not supported by the GL backend",
                        loc,
                    )
                    ok = false
                    break
                }
                info.has_dynamic_offset = t.has_dynamic_offset
            case Texture_Binding_Layout:
                info.kind = .Texture
                info.slot = texture_slot
                info.view_dimension = t.view_dimension
                info.sample_type = t.sample_type
                info.multisampled = t.multisampled
                texture_slot += 1
            case Sampler_Binding_Layout:
                info.kind = .Sampler
                info.slot = sampler_slot
                info.sampler_type = t.type
                sampler_slot += 1
            case Storage_Texture_Binding_Layout:
                if !gl_caps_supports_compute(&device_impl.caps) {
                    gpu_report_validation_error(
                        device,
                        "storage textures are not supported by this GL context",
                        loc,
                    )
                    ok = false
                    break
                }
                info.kind = .Storage_Texture
                info.slot = image_slot
                info.view_dimension = t.view_dimension
                info.storage_format = t.format
                image_slot += 1
                access := t.access
                if access == .Undefined || access == .Binding_Not_Used {
                    access = .Write_Only
                }
                info.storage_access = access
            case External_Texture_Binding_Layout,
                 Acceleration_Structure_Binding_Layout:
                gpu_report_validation_error(
                    device,
                    "binding type is not supported by the GL backend",
                    loc,
                )
                ok = false
            }
            if !ok {
                break
            }
            append(&entries, info)
        }
        if !ok {
            delete(entries)
            break
        }
        // Sort entries by binding index so dynamic offsets and replay are
        // deterministic.
        for i in 1 ..< len(entries) {
            value := entries[i]
            j := i
            for j > 0 && entries[j - 1].binding > value.binding {
                entries[j] = entries[j - 1]
                j -= 1
            }
            entries[j] = value
        }
        group_infos[group] = GL_Group_Info {
            entries = entries[:],
        }
    }

    // Validate the total slot usage against the device limits.
    if ok {
        ok = gpu_validate(
            device,
            uniform_slot <= GL_MAX_UBO_SLOTS,
            "pipeline layout uses too many uniform buffer slots",
            loc,
        )
        ok =
            gpu_validate(
                device,
                texture_slot <= GL_MAX_TEXTURE_SLOTS,
                "pipeline layout uses too many texture units",
                loc,
            ) &&
            ok
        ok =
            gpu_validate(
                device,
                sampler_slot <= GL_MAX_SAMPLER_SLOTS,
                "pipeline layout uses too many sampler slots",
                loc,
            ) &&
            ok
        ok =
            gpu_validate(
                device,
                storage_slot <= GL_MAX_STORAGE_SLOTS,
                "pipeline layout uses too many storage buffer slots",
                loc,
            ) &&
            ok
        ok =
            gpu_validate(
                device,
                image_slot <= GL_MAX_IMAGE_SLOTS,
                "pipeline layout uses too many image slots",
                loc,
            ) &&
            ok
    }
    if !ok {
        cleanup_infos(group_infos, device_impl.allocator)
        return {}
    }

    // Publish the layout and transfer the group state ownership.
    impl, handle := add_impl(&device_impl.pipeline_layouts, GL_Pipeline_Layout_Impl {
        base = _Pipeline_Layout_Impl{device = device},
        handle = {},
    })
    if impl == nil {
        cleanup_infos(group_infos, device_impl.allocator)
        return {}
    }
    impl.handle = handle
    impl.group_infos = group_infos
    impl.bind_group_layout_count = u32(len(descriptor.bind_group_layouts))
    impl.immediate_size = descriptor.immediate_size
    impl.uniform_slots = uniform_slot
    impl.storage_slots = storage_slot
    impl.texture_slots = texture_slot
    impl.sampler_slots = sampler_slot
    impl.image_slots = image_slot
    // Retain each non-empty group layout for the lifetime of this layout.
    for bgl, group in descriptor.bind_group_layouts {
        impl.bind_group_layouts[group] = bgl
        if bgl != {} {
            gl_bind_group_layout_add_ref(bgl, loc)
        }
    }
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Pipeline_Layout, device, handle)
}

/*
Creates a WebGL2 pipeline layout.

Inputs:

- `device`: Device that will own the pipeline layout.
- `descriptor`: Pipeline layout descriptor naming the group layouts.

Returns:

- A new `Pipeline_Layout` handle, or `{}` when validation fails.

Note:

- Delegates to `gl_create_pipeline_layout_impl`, which validates slot counts
  against the WebGL2 limits and records the immediate-data size.
*/
gl_create_pipeline_layout :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    // The public entry point mirrors the implementation proc verbatim.
    return gl_create_pipeline_layout_impl(device, descriptor, loc)
}

/*
Returns the pipeline layout's debug label.

Inputs:

- `layout`: Pipeline layout whose label is queried.

Returns:

- The stored label string.
*/
gl_pipeline_layout_get_label :: proc(
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> string {
    // Return the owned label text stored on the implementation.
    return gl_pipeline_layout_get_impl(layout, loc).label
}

/*
Replaces the pipeline layout's debug label.

Inputs:

- `layout`: Pipeline layout whose label is replaced.
- `label`: New label text.
*/
gl_pipeline_layout_set_label :: proc(
    layout: Pipeline_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := gl_pipeline_layout_get_impl(layout, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the pipeline layout's reference count.

Inputs:

- `layout`: Pipeline layout to retain.
*/
gl_pipeline_layout_add_ref :: proc(layout: Pipeline_Layout, loc := #caller_location) {
    impl := gl_pipeline_layout_get_impl(layout, loc)
    // Retain the pipeline layout implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 pipeline layout.

Inputs:

- `layout`: Pipeline layout handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; the last reference drops every retained bind
  group layout reference, frees the group infos and label and retires the table
  entry.
*/
gl_pipeline_layout_release :: proc(layout: Pipeline_Layout, loc := #caller_location) {
    // Empty handles name no live pipeline layout.
    if layout == {} {
        return
    }
    device_impl := gl_device_get_impl(layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.pipeline_layouts,
        unpack_handle(GL_Pipeline_Layout_Handle, layout.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        // Drop the layout references retained at creation.
        for i in 0 ..< impl.bind_group_layout_count {
            bgl := impl.bind_group_layouts[i]
            if bgl != {} {
                gl_bind_group_layout_release(bgl, loc)
            }
        }
        // Free the per-group entry arrays and the outer group slice.
        for info in impl.group_infos {
            if info.entries != nil {
                delete(info.entries, device_impl.allocator)
            }
        }
        if impl.group_infos != nil {
            delete(impl.group_infos, device_impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.pipeline_layouts, impl.handle)
    }
}

/*
One shader-stage binding table used while inferring a pipeline layout.
*/
GL_Inferred_Stage_Bindings :: struct {
    bindings: ^GL_Shader_Bindings,
    stage:    Shader_Stage,
}

@(private = "file")
gl_inferred_binding_equivalent :: proc(a, b: Binding_Type) -> bool {
    switch ta in a {
    case Buffer_Binding_Layout:
        tb, ok := b.(Buffer_Binding_Layout)
        return ok && ta == tb
    case Sampler_Binding_Layout:
        tb, ok := b.(Sampler_Binding_Layout)
        return ok && ta == tb
    case Texture_Binding_Layout:
        tb, ok := b.(Texture_Binding_Layout)
        return ok && ta == tb
    case Storage_Texture_Binding_Layout:
        tb, ok := b.(Storage_Texture_Binding_Layout)
        return ok && ta == tb
    case External_Texture_Binding_Layout, Acceleration_Structure_Binding_Layout:
    }
    return false
}

@(private = "file")
gl_inferred_add_binding :: proc(
    groups: ^[MAX_BIND_GROUPS][dynamic]Bind_Group_Layout_Entry,
    group_used: ^[MAX_BIND_GROUPS]bool,
    max_group: ^int,
    group, binding: u32,
    visibility: Shader_Stages,
    entry_type: Binding_Type,
    limits: Limits,
    device: Device,
    loc := #caller_location,
) -> bool {
    if group >= limits.max_bind_groups || group >= MAX_BIND_GROUPS {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "shader binding group %d exceeds the device's `max_bind_groups` limit of %d",
                group,
                limits.max_bind_groups,
            ),
            loc,
        )
        return false
    }
    g := int(group)
    group_used[g] = true
    max_group^ = max(max_group^, g)
    for &existing in groups[g] {
        if existing.binding != binding {
            continue
        }
        if !gl_inferred_binding_equivalent(existing.type, entry_type) {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "shader stages declare incompatible binding types for group %d binding %d",
                    group,
                    binding,
                ),
                loc,
            )
            return false
        }
        existing.visibility |= visibility
        return true
    }
    append(&groups[g], Bind_Group_Layout_Entry {
        binding    = binding,
        visibility = visibility,
        type       = entry_type,
    })
    return true
}

/*
Infers a pipeline layout from GL shader binding metadata.

Inputs:

- `device`: Device that will own any inferred bind group layouts and the
  pipeline layout.
- `stages`: Stage binding tables participating in the pipeline.

Returns:

- `layout`: The inferred pipeline layout, or `{}` when no layout is needed or
  inference fails.
- `needed`: `true` when shaders declare bindings, storage resources or
  immediate data and a layout must be used.
- `ok`: `false` after reporting a validation error.

Note:

- The returned layout owns its inferred child bind-group layouts and exposes
  them through the pipeline's `get_bind_group_layout` API.
*/
@(require_results)
gl_infer_pipeline_layout :: proc(
    device: Device,
    stages: []GL_Inferred_Stage_Bindings,
    loc := #caller_location,
) -> (
    layout: Pipeline_Layout,
    needed: bool,
    ok: bool,
) {
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    limits := _device_get_internal_impl(device, loc).limits

    groups: [MAX_BIND_GROUPS][dynamic]Bind_Group_Layout_Entry
    for g in 0 ..< MAX_BIND_GROUPS {
        groups[g].allocator = ta
    }
    group_used: [MAX_BIND_GROUPS]bool
    max_group := -1
    immediate_size: u32
    has_resources := false

    for stage in stages {
        bindings := stage.bindings
        if bindings == nil || !bindings.has_metadata {
            continue
        }
        visibility := Shader_Stages{stage.stage}
        immediate_size = max(immediate_size, bindings.immediate_size)

        for block in bindings.blocks {
            has_resources = true
            if !gl_inferred_add_binding(
                &groups,
                &group_used,
                &max_group,
                block.group,
                block.binding,
                visibility,
                Buffer_Binding_Layout{type = .Uniform},
                limits,
                device,
                loc,
            ) {
                return {}, true, false
            }
        }
        for ssbo in bindings.ssbos {
            has_resources = true
            buffer_type: Buffer_Binding_Type = .Storage
            if !ssbo.storage_writable {
                buffer_type = .Read_Only_Storage
            }
            if !gl_inferred_add_binding(
                &groups,
                &group_used,
                &max_group,
                ssbo.group,
                ssbo.binding,
                visibility,
                Buffer_Binding_Layout{type = buffer_type},
                limits,
                device,
                loc,
            ) {
                return {}, true, false
            }
        }
        for image in bindings.images {
            has_resources = true
            if !gl_inferred_add_binding(
                &groups,
                &group_used,
                &max_group,
                image.group,
                image.binding,
                visibility,
                Storage_Texture_Binding_Layout {
                    access         = image.access,
                    format         = image.format,
                    view_dimension = image.view_dimension,
                },
                limits,
                device,
                loc,
            ) {
                return {}, true, false
            }
        }
        for sampler in bindings.samplers {
            has_resources = true
            if !gl_inferred_add_binding(
                &groups,
                &group_used,
                &max_group,
                sampler.texture_group,
                sampler.texture_binding,
                visibility,
                Texture_Binding_Layout {
                    sample_type    = sampler.sample_type,
                    view_dimension = sampler.view_dimension,
                    multisampled   = sampler.multisampled,
                },
                limits,
                device,
                loc,
            ) {
                return {}, true, false
            }
            if sampler.has_sampler {
                sampler_type: Sampler_Binding_Type = sampler.comparison ? .Comparison : .Undefined
                if !gl_inferred_add_binding(
                    &groups,
                    &group_used,
                    &max_group,
                    sampler.sampler_group,
                    sampler.sampler_binding,
                    visibility,
                    Sampler_Binding_Layout{type = sampler_type},
                    limits,
                    device,
                    loc,
                ) {
                    return {}, true, false
                }
            }
        }
    }

    if !has_resources && immediate_size == 0 {
        return {}, false, true
    }
    needed = true

    if max_group < 0 {
        layout = device_create_pipeline_layout(
            device,
            {immediate_size = immediate_size},
            loc,
        )
        if layout == {} {
            return {}, true, false
        }
        return layout, true, true
    }

    group_layouts := make([]Bind_Group_Layout, max_group + 1, ta)
    for g in 0 ..< max_group + 1 {
        if !group_used[g] || len(groups[g]) == 0 {
            continue
        }
        entries := groups[g][:]
        // Keep creation order deterministic by sorting on binding index.
        for i in 1 ..< len(entries) {
            value := entries[i]
            j := i
            for j > 0 && entries[j - 1].binding > value.binding {
                entries[j] = entries[j - 1]
                j -= 1
            }
            entries[j] = value
        }
        group_layouts[g] = device_create_bind_group_layout(
            device,
            {entries = entries},
            loc,
        )
        if group_layouts[g] == {} {
            for previous in group_layouts {
                if previous != {} {
                    bind_group_layout_release(previous, loc)
                }
            }
            return {}, true, false
        }
    }

    layout = device_create_pipeline_layout(
        device,
        {
            bind_group_layouts = group_layouts,
            immediate_size     = immediate_size,
        },
        loc,
    )
    // The pipeline layout retains each child; release creation references.
    for child in group_layouts {
        if child != {} {
            bind_group_layout_release(child, loc)
        }
    }
    if layout == {} {
        return {}, true, false
    }
    return layout, true, true
}

// -----------------------------------------------------------------------------
// Bind group
// -----------------------------------------------------------------------------

/*
Resolves a bind group handle to its WebGL2 implementation.

Inputs:

- `group`: Bind group handle to look up.

Returns:

- Pointer to the live `GL_Bind_Group_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_bind_group_get_impl :: #force_inline proc "contextless" (
    group: Bind_Group,
    loc := #caller_location,
) -> ^GL_Bind_Group_Impl {
    // Resolve through the owning device's bind group table.
    device_impl := gl_device_get_impl(group.device, loc)
    return get_handle_impl(&device_impl.bind_groups, group.handle, loc)
}

/*
Returns the shared `_Bind_Group_Impl` portion of a bind group.

Inputs:

- `group`: Bind group handle to resolve.

Returns:

- Pointer to the shared bind group header.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_bind_group_get_internal_impl :: #force_inline proc "contextless" (
    group: Bind_Group,
    loc := #caller_location,
) -> ^_Bind_Group_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_bind_group_get_impl(group, loc).base
}

/*
Drops the resource references retained by a set of bind group entries.

Inputs:

- `device_impl`: Owning device whose allocator and tables are in use.
- `entries`: Entries whose retained buffers, views or samplers are released.

Note:

- Safe to call on partially built entry lists; every retained handle is
  released through its own refcounted release proc.
- The device parameter is accepted for symmetry with the other release helpers
  and reserved for future per-device bookkeeping.
*/
@(private = "file")
gl_bind_group_release_resources :: proc(
    device_impl: ^GL_Device_Impl,
    entries: []GL_Bind_Group_Entry,
    loc := #caller_location,
) {
    // Release the resource each entry retained at creation time.
    for entry in entries {
        switch raw in entry.raw {
        case GL_Raw_Buffer_Binding:
            if raw.buffer != {} {
                gl_buffer_release(raw.buffer, loc)
            }
        case GL_Raw_Texture_Binding:
            if raw.view != {} {
                gl_texture_view_release(raw.view, loc)
            }
        case GL_Raw_Sampler_Binding:
            if raw.sampler != {} {
                gl_sampler_release(raw.sampler, loc)
            }
        }
    }
    _ = device_impl
}

/*
Reports whether a texture's actual sample type satisfies a layout sample type.

Inputs:

- `actual`: Sample type derived from the bound texture view.
- `layout`: Sample type declared by the texture binding layout.

Returns:

- `true` when the binding is legal for this backend.

Note:

- `.Undefined` and `.Binding_Not_Used` layouts accept every actual type, and a
  `.Depth` layout also accepts depth textures whose sample type is undefined.
*/
@(private = "file")
gl_sample_type_matches_layout :: proc(
    actual: Texture_Sample_Type,
    layout: Texture_Sample_Type,
) -> bool {
    // Only a few layout sample types are pedantic about the actual type.
    switch layout {
    case .Float:
        return actual == .Float
    case .Unfilterable_Float:
        return actual == .Float || actual == .Unfilterable_Float
    case .Depth:
        return actual == .Depth || actual == .Undefined
    case .Sint:
        return actual == .Sint
    case .Uint:
        return actual == .Uint
    case .Undefined, .Binding_Not_Used:
        return true
    }
    return false
}

/*
Reports whether a sampled texture view can be bound without texture views.

Inputs:

- `texture_impl`: Backing texture implementation.
- `view_impl`: View whose selector and dimension are checked.

Returns:

- `true` when the GL target matches the view dimension and the view's layer
  range covers the whole backing storage. Non-zero layer offsets and partial
  layer subsets cannot be expressed for sampled textures.
*/
gl_sampled_texture_view_supported :: proc(
    texture_impl: ^GL_Texture_Impl,
    view_impl: ^GL_Texture_View_Impl,
) -> bool {
    selector := view_impl.selector
    if selector.layer_start != 0 {
        return false
    }
    #partial switch view_impl.dimension {
    case .D1:
        return texture_impl.target == gl.TEXTURE_1D
    case .D2:
        return selector.layer_count == 1 &&
               (texture_impl.target == gl.TEXTURE_2D ||
                       texture_impl.target == gl.TEXTURE_2D_MULTISAMPLE ||
                       texture_impl.target == gl.TEXTURE_2D_ARRAY)
    case .D2_Array:
        return texture_impl.target == gl.TEXTURE_2D_ARRAY &&
               selector.layer_count == texture_impl.desc.size.depth_or_array_layers
    case .Cube:
        return texture_impl.target == gl.TEXTURE_CUBE_MAP && selector.layer_count == 6
    case .Cube_Array:
        return texture_impl.target == gl.TEXTURE_CUBE_MAP_ARRAY &&
               selector.layer_count == texture_impl.desc.size.depth_or_array_layers
    case .D3:
        return texture_impl.target == gl.TEXTURE_3D
    case .Undefined:
    }
    return false
}

/*
Reports whether a storage texture view can be bound as an image unit.

Inputs:

- `texture_impl`: Backing texture implementation.
- `view_impl`: View whose selector and dimension are checked.

Returns:

- `true` when `glBindImageTexture` can express the view's layer range.
*/
gl_storage_texture_view_supported :: proc(
    texture_impl: ^GL_Texture_Impl,
    view_impl: ^GL_Texture_View_Impl,
) -> bool {
    selector := view_impl.selector
    #partial switch view_impl.dimension {
    case .D2:
        return selector.layer_count == 1 &&
               (texture_impl.target == gl.TEXTURE_2D ||
                       texture_impl.target == gl.TEXTURE_2D_ARRAY)
    case .D2_Array:
        return texture_impl.target == gl.TEXTURE_2D_ARRAY &&
               selector.layer_start == 0 &&
               selector.layer_count == texture_impl.desc.size.depth_or_array_layers
    case .D3:
        return texture_impl.target == gl.TEXTURE_3D && selector.layer_start == 0
    case:
    }
    return false
}

/*
Creates a WebGL2 bind group from a descriptor and its layout.

Inputs:

- `device`: Device that will own the bind group.
- `descriptor`: Bind group descriptor naming the layout and its entries.

Returns:

- A new `Bind_Group` handle, or `{}` when validation or allocation fails.

Note:

- Every entry is checked against its layout entry: resource kind, buffer usage
  and range, sampler filtering/comparison, texture usage, view dimension,
  multisampling, stencil aspect and sample type.
- Resources are retained while validating, so a failed creation releases every
  reference it acquired before returning.
- Entries are sorted by binding number for deterministic replay and dynamic
  offset order, and the merged usage state is optimized before publication.
- The bind group retains its layout for the lifetime of the group.
*/
@(private = "file")
gl_create_bind_group_impl :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    device_impl := gl_device_get_impl(device, loc)
    limits := device_impl.limits

    // Resolve the layout and reject stale, released or cross-device handles.
    layout_impl, layout_ok := gl_lookup_bind_group_layout(device, descriptor.layout, loc)
    if !layout_ok {
        return {}
    }
    // Validate the descriptor entry count before building any state.
    if !_bind_group_entry_count_validate(
        device,
        len(descriptor.entries),
        len(layout_impl.entries),
        loc,
    ) {
        return {}
    }

    // Usage state is transferred to the published bind group on success.
    used: Bind_Group_States
    bind_group_states_init(&used, device_impl.allocator)
    used_transferred := false
    defer if !used_transferred {
        bind_group_states_free(&used)
    }

    // Entries own their retained resources until the group is published.
    entries := make(
        [dynamic]GL_Bind_Group_Entry,
        0,
        len(descriptor.entries),
        device_impl.allocator,
    )
    transferred := false
    defer if !transferred {
        gl_bind_group_release_resources(device_impl, entries[:], loc)
        delete(entries)
    }
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    seen := make([dynamic]u32, 0, len(descriptor.entries), ta)
    valid := true
    dynamic_count: u32

    // Validate and normalize each entry against its layout entry.
    for group_entry in descriptor.entries {
        layout_entry, found, binding_ok := _bind_group_entry_binding_validate(
            device,
            layout_impl.entries,
            group_entry.binding,
            &seen,
            loc,
        )
        if !binding_ok {
            valid = false
        }
        if !found {
            continue
        }

        switch resource in group_entry.resource {
        case Buffer_Binding:
            layout, is_buffer := layout_entry.type.(Buffer_Binding_Layout)
            is_storage := layout.type == .Storage || layout.type == .Read_Only_Storage
            if !is_buffer || (layout.type != .Uniform && !is_storage) {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            if is_storage && !gl_caps_supports_compute(&device_impl.caps) {
                gpu_report_validation_error(
                    device,
                    "storage buffers are not supported by this GL context",
                    loc,
                )
                valid = false
                continue
            }
            buffer_impl, buffer_ok := gl_lookup_buffer(device, resource.buffer, loc)
            if !buffer_ok {
                valid = false
                continue
            }
            effective_size, buffer_binding_ok := _bind_group_buffer_binding_validate(
                device,
                layout,
                resource,
                buffer_impl.visible_size,
                buffer_impl.public_usage,
                loc,
            )
            if !buffer_binding_ok {
                valid = false
                continue
            }
            // Record the usage scope and retain the buffer.
            buffer_uses, _ := bind_group_buffer_internal_use(layout_entry, loc)
            buffer_bind_group_state_insert_single(
                &used.buffers,
                buffer_impl.tracker_index,
                resource.buffer,
                buffer_uses,
            )
            gl_buffer_add_ref(resource.buffer, loc)
            if layout.has_dynamic_offset {
                dynamic_count += 1
            }
            alignment := u64(limits.min_uniform_buffer_offset_alignment)
            if is_storage {
                alignment = u64(limits.min_storage_buffer_offset_alignment)
            }
            append(&entries, GL_Bind_Group_Entry {
                binding = group_entry.binding,
                kind = is_storage ? .Storage_Buffer : .Uniform_Buffer,
                raw = GL_Raw_Buffer_Binding {
                    buffer      = resource.buffer,
                    buffer_impl = buffer_impl,
                    gl_buffer   = buffer_impl.gl_buffer,
                    offset      = resource.offset,
                    size        = effective_size,
                    is_dynamic  = layout.has_dynamic_offset,
                    alignment   = alignment,
                },
            })

        case Sampler:
            // Sampler entries must match a sampler layout and be live.
            layout, is_sampler := layout_entry.type.(Sampler_Binding_Layout)
            if !is_sampler {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            sampler_impl, sampler_ok := gl_lookup_sampler(device, resource, loc)
            if !sampler_ok {
                valid = false
                continue
            }
            if !_bind_group_sampler_entry_validate(
                device,
                layout,
                sampler_impl.comparison,
                sampler_impl.filtering,
                loc,
            ) {
                valid = false
                continue
            }
            gl_sampler_add_ref(resource, loc)
            append(&entries, GL_Bind_Group_Entry {
                binding = group_entry.binding,
                kind = .Sampler,
                raw = GL_Raw_Sampler_Binding {
                    sampler      = resource,
                    sampler_impl = sampler_impl,
                    gl_sampler   = sampler_impl.gl_sampler,
                },
            })

        case Texture_View:
            // Texture entries match either a sampled or storage texture layout.
            texture_layout, is_texture := layout_entry.type.(Texture_Binding_Layout)
            _, is_storage_texture := layout_entry.type.(Storage_Texture_Binding_Layout)
            if !is_texture && !is_storage_texture {
                gpu_report_validation_error(
                    device,
                    "bind group entry kind does not match the layout",
                    loc,
                )
                valid = false
                continue
            }
            view_impl, view_ok := gl_lookup_texture_view(device, resource, loc)
            if !view_ok {
                valid = false
                continue
            }
            texture_impl, texture_ok := gl_lookup_texture(device, view_impl.texture, loc)
            if !texture_ok {
                valid = false
                continue
            }
            if texture_impl.is_renderbuffer {
                gpu_report_validation_error(
                    device,
                    "renderbuffer-backed textures cannot be bound in a bind group",
                    loc,
                )
                valid = false
                continue
            }
            if is_storage_texture {
                if !gl_caps_supports_compute(&device_impl.caps) {
                    gpu_report_validation_error(
                        device,
                        "storage textures are not supported by this GL context",
                        loc,
                    )
                    valid = false
                    continue
                }
                if !_bind_group_texture_binding_validate(
                    device,
                    layout_entry.type,
                    &view_impl.base,
                    texture_impl.desc.usage,
                    texture_impl.sample_count,
                    loc,
                ) {
                    valid = false
                    continue
                }
                view_uses, _ := bind_group_view_internal_use(layout_entry, loc)
                texture_view_bind_group_state_insert_single(
                    &used.views,
                    resource,
                    gl_texture_tracked(view_impl.texture, texture_impl),
                    view_impl.selector,
                    view_uses,
                )
                gl_texture_view_add_ref(resource, loc)
                append(&entries, GL_Bind_Group_Entry {
                    binding = group_entry.binding,
                    kind = .Storage_Texture,
                    raw = GL_Raw_Texture_Binding {
                        view         = resource,
                        view_impl    = view_impl,
                        texture      = view_impl.texture,
                        texture_impl = texture_impl,
                    },
                })
                continue
            }
            if .Texture_Binding not_in view_impl.public_usage ||
               .Texture_Binding not_in texture_impl.desc.usage {
                gpu_report_validation_error(
                    device,
                    "texture is missing the [Texture_Binding] usage",
                    loc,
                )
                valid = false
                continue
            }
            if view_impl.dimension != texture_layout.view_dimension {
                gpu_report_validation_error(
                    device,
                    "texture view dimension does not match the binding layout",
                    loc,
                )
                valid = false
                continue
            }
            if texture_layout.multisampled || texture_impl.sample_count > 1 {
                if !gl_multisampled_texture_binding_supported(&device_impl.caps) {
                    gpu_report_validation_error(
                        device,
                        "multisampled texture bindings are not supported by this GL context",
                        loc,
                    )
                    valid = false
                    continue
                }
                if (texture_impl.sample_count > 1) != texture_layout.multisampled {
                    gpu_report_validation_error(
                        device,
                        "texture multisampling does not match the layout",
                        loc,
                    )
                    valid = false
                    continue
                }
            }
            if view_impl.aspect == .Stencil_Only && !device_impl.caps.has_stencil_texturing {
                gpu_report_validation_error(
                    device,
                    "stencil texture views require the WEBGL_stencil_texturing extension",
                    loc,
                )
                valid = false
                continue
            }
            actual_type := texture_format_sample_type(
                view_impl.format,
                view_impl.aspect,
                device_impl.features[:],
                loc,
            )
            if !gl_sample_type_matches_layout(actual_type, texture_layout.sample_type) {
                gpu_report_validation_error(
                    device,
                    "texture view sample type does not match the binding layout",
                    loc,
                )
                valid = false
                continue
            }
            // Record the usage scope and retain the view.
            view_uses, _ := bind_group_view_internal_use(layout_entry, loc)
            texture_view_bind_group_state_insert_single(
                &used.views,
                resource,
                gl_texture_tracked(view_impl.texture, texture_impl),
                view_impl.selector,
                view_uses,
            )
            gl_texture_view_add_ref(resource, loc)
            append(&entries, GL_Bind_Group_Entry {
                binding = group_entry.binding,
                kind = .Texture,
                raw = GL_Raw_Texture_Binding {
                    view         = resource,
                    view_impl    = view_impl,
                    texture      = view_impl.texture,
                    texture_impl = texture_impl,
                },
            })

        case []Buffer_Binding, []Sampler, []Texture_View:
            gpu_report_validation_error(
                device,
                "binding arrays are not supported by the WebGL2 backend",
                loc,
            )
            valid = false

        case Tlas, []Tlas:
            gpu_report_validation_error(
                device,
                "acceleration structures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false
            continue
        case External_Texture:
            gpu_report_validation_error(
                device,
                "external textures are not supported by the WebGL2 backend",
                loc,
            )
            valid = false

        case:
            gpu_report_validation_error(device, "bind group entry has no valid resource", loc)
            valid = false
        }
        if !valid {
            break
        }
    }

    if !valid {
        return {}
    }
    // Sort by binding index for deterministic replay and dynamic offset order.
    for i in 1 ..< len(entries) {
        value := entries[i]
        j := i
        for j > 0 && entries[j - 1].binding > value.binding {
            entries[j] = entries[j - 1]
            j -= 1
        }
        entries[j] = value
    }

    // Merge the usage state and publish the group.
    bind_group_states_optimize(&used)
    impl, handle := add_impl(&device_impl.bind_groups, GL_Bind_Group_Impl {
        base = _Bind_Group_Impl {
            device = device,
            layout = descriptor.layout,
            used   = used,
        },
        handle = {},
        entries = entries[:],
        layout_impl = layout_impl,
        dynamic_binding_count = dynamic_count,
    })
    if impl == nil {
        return {}
    }
    used_transferred = true
    impl.handle = handle
    transferred = true // ownership transferred to impl.entries
    gl_bind_group_layout_add_ref(descriptor.layout, loc)
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Bind_Group, device, handle)
}

/*
Creates a WebGL2 bind group.

Inputs:

- `device`: Device that will own the bind group.
- `descriptor`: Bind group descriptor naming the layout and its entries.

Returns:

- A new `Bind_Group` handle, or `{}` when validation fails.

Note:

- Delegates to `gl_create_bind_group_impl`, which validates every entry and
  retains the resources it binds.
*/
gl_create_bind_group :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    // The public entry point mirrors the implementation proc verbatim.
    return gl_create_bind_group_impl(device, descriptor, loc)
}

/*
Returns the bind group's debug label.

Inputs:

- `group`: Bind group whose label is queried.

Returns:

- The stored label string.
*/
gl_bind_group_get_label :: proc(group: Bind_Group, loc := #caller_location) -> string {
    // Return the owned label text stored on the implementation.
    return gl_bind_group_get_impl(group, loc).label
}

/*
Replaces the bind group's debug label.

Inputs:

- `group`: Bind group whose label is replaced.
- `label`: New label text.
*/
gl_bind_group_set_label :: proc(group: Bind_Group, label: string, loc := #caller_location) {
    impl := gl_bind_group_get_impl(group, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the bind group's reference count.

Inputs:

- `group`: Bind group to retain.
*/
gl_bind_group_add_ref :: proc(group: Bind_Group, loc := #caller_location) {
    impl := gl_bind_group_get_impl(group, loc)
    // Retain the bind group implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 bind group.

Inputs:

- `group`: Bind group handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; the last reference frees the usage state,
  releases every retained resource and the layout reference, frees the label and
  retires the table entry.
*/
gl_bind_group_release :: proc(group: Bind_Group, loc := #caller_location) {
    // Empty handles name no live bind group.
    if group == {} {
        return
    }
    device_impl := gl_device_get_impl(group.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.bind_groups,
        unpack_handle(GL_Bind_Group_Handle, group.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Free the usage state, then drop every retained resource reference.
        context.allocator = device_impl.allocator
        bind_group_states_free(&impl.used)
        if impl.entries != nil {
            gl_bind_group_release_resources(device_impl, impl.entries, loc)
            delete(impl.entries, device_impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        // The group retained its layout at creation, so the reference must be
        // dropped before the handle is retired or the layout leaks forever.
        gl_bind_group_layout_release(impl.layout, loc)
        remove_handle_impl(&device_impl.bind_groups, impl.handle)
    }
}
