#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

import "vendor:directx/d3d11"

/*
D3D11 pipeline-layout register mapping and lifetime management.

Pipeline layouts store child bind-group layouts, build per-group binding tables
that map public binding classes to D3D11 CBV/SRV/sampler/UAV slots, enforce
per-stage D3D11 register limits, retain child layouts and expose label and
reference-count APIs. Shared lookups resolve live bind-group layouts without
panicking for bind-group creation.
*/

/*
Number of D3D11 constant-buffer register slots per shader stage.
*/
D3D11_MAX_CBV_SLOTS                   :: 14
/*
Constant-buffer slot reserved for internal immediates.
*/
D3D11_INTERNAL_CBV_SLOT               :: 13
/*
Byte size reserved for the internal immediate-data constant buffer.
*/
D3D11_INTERNAL_CBV_SIZE               :: 96
/*
Byte offset of the first-vertex immediate inside the internal constant buffer.
*/
D3D11_IMMEDIATE_FIRST_VERTEX_OFFSET   :: 64
/*
Byte offset of the first-instance immediate inside the internal constant buffer.
*/
D3D11_IMMEDIATE_FIRST_INSTANCE_OFFSET :: 68
/*
Byte offset of the workgroup-count immediate inside the internal constant buffer.
*/
D3D11_IMMEDIATE_NUM_WORKGROUPS_OFFSET :: 80
/*
Number of D3D11 shader-resource register slots per shader stage.
*/
D3D11_MAX_SRV_SLOTS                   :: 128
/*
Number of D3D11 sampler register slots per shader stage.
*/
D3D11_MAX_SAMPLER_SLOTS               :: 16

/*
D3D11 register class used for layout binding accounting.

Each binding is classified as constant buffer, shader resource, sampler or
unordered access view.
*/
D3D11_Binding_Class :: enum u8 {
    // Constant-buffer view register class.
    Cbv,
    // Shader-resource view register class.
    Srv,
    // Sampler state register class.
    Sampler,
    // Unordered-access view register class.
    Uav,
}

/*
Resolved D3D11 binding information for one pipeline-layout entry.

Caches the register class, visible shader stages and whether the entry is an
external texture (which expands into multiple registers).
*/
D3D11_Layout_Binding_Info :: struct {
    // D3D11 register class used for slot accounting.
    class:    D3D11_Binding_Class,
    // Shader stages that can see this binding.
    visible:  Shader_Stages,
    // Whether this entry is an external texture spanning multiple registers.
    external: bool,
}

/*
Handle identifying a pipeline layout in the D3D11 device table.
*/
D3D11_Pipeline_Layout_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 pipeline layouts.
*/
D3D11_DHM_Pipeline_Layouts   :: DHM_Resource(
    D3D11_Pipeline_Layout_Impl,
    D3D11_Pipeline_Layout_Handle,
)

/*
State for one D3D11 pipeline layout.

Stores retained child bind-group layouts, per-group binding maps, immediate size,
the table key and the owned label.
*/
D3D11_Pipeline_Layout_Impl :: struct {
    // Shared pipeline-layout fields: device and refcount.
    using base:              _Pipeline_Layout_Impl,
    // Retained child bind-group layout handles by group index.
    bind_group_layouts:      [MAX_BIND_GROUPS]Bind_Group_Layout,
    // Number of populated child layout slots.
    bind_group_layout_count: u32,
    // Per-group binding classification maps keyed by binding index.
    bindings:                [MAX_BIND_GROUPS]map[u32]D3D11_Layout_Binding_Info,
    // Push-constant/immediate data size in bytes.
    immediate_size:          u32,
    // Key of this layout in the device pipeline-layout table.
    handle:                  D3D11_Pipeline_Layout_Handle,
    // Owned debug label text.
    label:                   string,
}

/*
Maps a public bind-group-layout entry type to its D3D11 register class.

Inputs:

- `entry`: Public bind-group-layout entry to classify.

Returns:

- The corresponding `D3D11_Binding_Class`.
- `true` when the entry type is supported, or `false` otherwise.

Note:

- Uniform buffers map to CBV; storage textures and buffers map to UAV; read-only
  storage buffers and sampled textures map to SRV; samplers map to Sampler.
- External textures are accounted as SRV (their expansion also reserves a CBV
  slot during table building).
*/
d3d11_binding_layout_class :: proc "contextless" (
    entry: Bind_Group_Layout_Entry,
) -> (
    D3D11_Binding_Class,
    bool,
) {
    // Classify each supported public entry type into a D3D11 register class.
    #partial switch t in entry.type {
    case Buffer_Binding_Layout:
        switch t.type {
        case .Uniform:
            return .Cbv, true
        case .Storage:
            return .Uav, true
        case .Read_Only_Storage:
            return .Srv, true
        case .Binding_Not_Used, .Undefined:
        case:
        }
    case Sampler_Binding_Layout:
        return .Sampler, true
    case Texture_Binding_Layout:
        return .Srv, true
    case Storage_Texture_Binding_Layout:
        // Undefined access defaults to write-only (UAV).
        access := t.access
        if access == .Undefined {
            access = .Write_Only
        }
        if access == .Read_Only {
            return .Srv, true
        }
        return .Uav, true
    case External_Texture_Binding_Layout:
        // External textures bind three SRVs and a CBV; `.Srv` is the primary
        // class used for register-limit accounting.
        return .Srv, true
    case:
    }
    return {}, false
}

/*
Resolves a pipeline-layout handle to its D3D11 implementation.

Inputs:

- `pipeline_layout`: Pipeline-layout handle to look up.

Returns:

- Pointer to the live `D3D11_Pipeline_Layout_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
d3d11_pipeline_layout_get_impl :: #force_inline proc "contextless" (
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^D3D11_Pipeline_Layout_Impl {
    // Resolve through the owning device's pipeline-layout table.
    device_impl := d3d11_device_get_impl(pipeline_layout.device, loc)
    return get_handle_impl(&device_impl.pipeline_layouts, pipeline_layout.handle, loc)
}

/*
Returns shared pipeline-layout state when the handle is live.

Inputs:

- `pipeline_layout`: Public pipeline-layout handle to resolve.

Returns:

- Pointer to the shared pipeline-layout header, or `nil` when the handle is
  empty, stale, cross-device or publicly released.
*/
@(require_results)
d3d11_pipeline_layout_get_internal_impl :: proc "contextless" (
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^_Pipeline_Layout_Impl {
    // Empty or device-less handles cannot name a live layout.
    if pipeline_layout == {} || pipeline_layout.device == nil {
        return nil
    }
    device_impl := d3d11_device_get_impl(pipeline_layout.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.pipeline_layouts,
        unpack_handle(D3D11_Pipeline_Layout_Handle, pipeline_layout.handle),
    )
    // Reject stale handles whose reference count reached zero.
    if impl == nil || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Builds binding maps and enforces D3D11 register limits for a pipeline layout.

Inputs:

- `device`: Device used for adapter caps, validation and allocation.
- `layout`: Pipeline-layout implementation to populate.
- `descriptor`: Pipeline-layout descriptor with child layouts and immediate size.

Returns:

- `true` when the table is valid and populated; `false` after reporting a
  register-limit error.

Note:

- Retains every non-empty child layout as it is stored so failure cleanup and
  later release stay balanced.
- External textures count as three SRVs and one CBV per visible stage.
- Feature level 11.0 restricts UAVs to the PS/CS register window.
*/
@(require_results)
d3d11_pipeline_layout_build_table :: proc(
    device: Device,
    layout: ^D3D11_Pipeline_Layout_Impl,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> bool {
    // Determine the feature-level UAV budget before counting bindings.
    device_impl := d3d11_device_get_impl(device, loc)
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    max_uav_slots: u32 = D3D11_MAX_UAV_SLOTS
    if adapter_impl.caps.max_feature_level < ._11_1 {
        // Feature level 11.0 only exposes the PS/CS UAV register window.
        max_uav_slots = u32(d3d11.PS_CS_UAV_REGISTER_COUNT)
    }

    // Record layout-wide metadata and start per-stage register accounting.
    layout.bind_group_layout_count = u32(len(descriptor.bind_group_layouts))
    layout.immediate_size = descriptor.immediate_size
    stage_counts: [3][4]u32

    for bgl, group in descriptor.bind_group_layouts {
        if group >= MAX_BIND_GROUPS {
            break
        }
        layout.bind_group_layouts[group] = bgl
        if bgl == {} {
            continue
        }
        // Retain each stored child so drop_children and release stay balanced.
        d3d11_bind_group_layout_add_ref(bgl, loc)
        bgl_impl := d3d11_bind_group_layout_get_impl(bgl, loc)
        if layout.bindings[group] == nil {
            layout.bindings[group] = make(
                map[u32]D3D11_Layout_Binding_Info,
                len(bgl_impl.entries),
                device_impl.allocator,
            )
        }
        // Populate the per-group binding map and count visible registers.
        for key, entry in bgl_impl.entries {
            class, ok := d3d11_binding_layout_class(entry)
            if !ok {
                continue
            }
            _, is_external := entry.type.(External_Texture_Binding_Layout)
            layout.bindings[group][key] = D3D11_Layout_Binding_Info {
                class    = class,
                visible  = entry.visibility,
                external = is_external,
            }
            // External textures consume three SRVs and one CBV per stage.
            for stage in 0 ..< 3 {
                if d3d11_stage_visible(entry.visibility, stage) {
                    if is_external {
                        stage_counts[stage][int(D3D11_Binding_Class.Srv)] += 3
                        stage_counts[stage][int(D3D11_Binding_Class.Cbv)] += 1
                    } else {
                        stage_counts[stage][int(class)] += 1
                    }
                }
            }
        }
    }

    // Enforce D3D11 per-stage register budgets (CBV reserves the internal slot).
    for stage in 0 ..< 3 {
        if stage_counts[stage][int(D3D11_Binding_Class.Cbv)] > D3D11_MAX_CBV_SLOTS - 1 ||
           stage_counts[stage][int(D3D11_Binding_Class.Srv)] > D3D11_MAX_SRV_SLOTS ||
           stage_counts[stage][int(D3D11_Binding_Class.Sampler)] > D3D11_MAX_SAMPLER_SLOTS ||
           stage_counts[stage][int(D3D11_Binding_Class.Uav)] > max_uav_slots {
            gpu_report_validation_error(
                device,
                "pipeline layout exceeds D3D11 register limits",
                loc,
            )
            return false
        }
    }

    return true
}

/*
Releases retained child layouts and frees per-group binding maps.

Inputs:

- `layout`: Pipeline-layout implementation whose children are dropped.

Note:

- Releases each non-empty child layout stored in the table and deletes every
  allocated per-group binding map.
*/
d3d11_pipeline_layout_drop_children :: proc(
    layout: ^D3D11_Pipeline_Layout_Impl,
    loc := #caller_location,
) {
    // Release each retained child layout and free every binding map.
    for i in 0 ..< layout.bind_group_layout_count {
        bgl := layout.bind_group_layouts[i]
        if bgl != {} {
            d3d11_bind_group_layout_release(bgl, loc)
        }
    }
    for i in 0 ..< MAX_BIND_GROUPS {
        if layout.bindings[i] != nil {
            delete(layout.bindings[i])
        }
    }
}

/*
Creates a D3D11 pipeline layout from a descriptor.

Inputs:

- `device`: Device that will own the layout.
- `descriptor`: Pipeline-layout descriptor.

Returns:

- A new `Pipeline_Layout` handle, or `{}` when register-limit validation fails.

Note:

- Child layouts are retained while the binding table is built.
- On build failure, retained children/bindings and the label are released and
  the table entry is removed before returning `{}`.
*/
d3d11_create_pipeline_layout :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    device_impl := d3d11_device_get_impl(device, loc)

    layout_impl, layout_handle := add_impl(
        &device_impl.pipeline_layouts,
        D3D11_Pipeline_Layout_Impl {
            base = _Pipeline_Layout_Impl{device = device},
        },
    )
    layout_impl.label = strings.clone(descriptor.label, device_impl.allocator)

    // Build the binding table; on failure release only refs already retained.
    if !d3d11_pipeline_layout_build_table(device, layout_impl, descriptor, loc) {
        d3d11_pipeline_layout_drop_children(layout_impl, loc)
        delete(layout_impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.pipeline_layouts, layout_handle)
        return {}
    }

    return new_handle(Pipeline_Layout, device, layout_handle)
}

/*
Returns the pipeline layout's debug label.

Inputs:

- `pipeline_layout`: Layout whose label is queried.

Returns:

- The stored label string.
*/
d3d11_pipeline_layout_get_label :: proc(
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the implementation.
    return d3d11_pipeline_layout_get_impl(pipeline_layout, loc).label
}

/*
Replaces the pipeline layout's debug label.

Inputs:

- `pipeline_layout`: Layout whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed.
*/
d3d11_pipeline_layout_set_label :: proc(
    pipeline_layout: Pipeline_Layout,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_pipeline_layout_get_impl(pipeline_layout, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the pipeline layout's reference count.

Inputs:

- `pipeline_layout`: Layout to retain.

Note:

- Balance with `d3d11_pipeline_layout_release`.
*/
d3d11_pipeline_layout_add_ref :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    impl := d3d11_pipeline_layout_get_impl(pipeline_layout, loc)
    // Retain the pipeline-layout implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 pipeline layout.

Inputs:

- `pipeline_layout`: Pipeline-layout handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference releases retained child layouts and binding maps, frees the
  label and retires the device table entry.
*/
d3d11_pipeline_layout_release :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    // Empty handles name no live layout.
    if pipeline_layout == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(pipeline_layout.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.pipeline_layouts,
        unpack_handle(D3D11_Pipeline_Layout_Handle, pipeline_layout.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Release retained children/maps, free label and retire table entry.
        device_impl := d3d11_device_get_impl(impl.device, loc)
        d3d11_pipeline_layout_drop_children(impl, loc)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.pipeline_layouts, impl.handle)
    }
}

/*
Safely resolves a bind-group-layout handle used by bind-group creation.

Inputs:

- `device`: Device requesting the lookup.
- `bgl`: Bind-group-layout handle to resolve.

Returns:

- The live `D3D11_Bind_Group_Layout_Impl`, or `nil` when the handle is empty or
  not present in its device table.

Note:

- A handle from another device is resolved in its own device table so callers
  can report a cross-device validation error without panicking.
*/
d3d11_bind_group_layout_impl_lookup :: proc(
    device: Device,
    bgl: Bind_Group_Layout,
    loc := #caller_location,
) -> ^D3D11_Bind_Group_Layout_Impl {
    // Empty handles resolve to nil; foreign handles resolve in their own table.
    if bgl == {} {
        return nil
    }
    if bgl.device != device {
        bgl_device := d3d11_device_get_impl(bgl.device, loc)
        return dhm_get_if_valid(
            &bgl_device.bind_group_layouts,
            unpack_handle(D3D11_Bind_Group_Layout_Handle, bgl.handle),
        )
    }
    device_impl := d3d11_device_get_impl(device, loc)
    return dhm_get_if_valid(
        &device_impl.bind_group_layouts,
        unpack_handle(D3D11_Bind_Group_Layout_Handle, bgl.handle),
    )
}
