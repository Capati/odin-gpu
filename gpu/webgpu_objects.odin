#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

/*
WebGPU wrappers, core metadata tables and JS handle translation.

Each public WebGPU object is backed by a JavaScript shim object identified by a
packed handle, while core validation, label queries and lifetime tracking run
against Odin-side wrappers allocated from the owning device. The wrapper
structs embed their shared `_*_Impl` headers at offset zero so core dispatch
casts them directly, and `js_handle` stores the shim index used at the foreign
call boundary.
*/

/*
WebGPU instance payload stored on the core `Instance` backend entry.

The core instance header owns the label, reference count and backend list; this
payload keeps the JS shim index that identifies the WebGPU object.
*/
WebGPU_Instance_Impl :: struct {
    // Allocator that owns this payload.
    allocator: runtime.Allocator,
    // Instance flags requested at creation.
    flags:     Instance_Flags,
    // JS shim index of the underlying WebGPU instance.
    js_handle: Instance,
}

/*
WebGPU adapter rooted at the core adapter header.

`_Adapter_Impl` sits at offset zero, so `^WebGPU_Adapter_Impl` is also a
`^_Adapter_Impl` for core dispatch. The JS shim index is unwrapped at the shim
boundary.
*/
WebGPU_Adapter_Impl :: struct {
    // Shared adapter header at offset zero for core dispatch.
    using base: _Adapter_Impl,
    // JS shim index of the underlying WebGPU adapter.
    js_handle:  Adapter,
}

/*
Shared texture metadata mirrored for a JS-backed WebGPU texture.
*/
WebGPU_Texture_Impl :: struct {
    // Shared texture fields: descriptor, device, counters and refcount.
    using base: _Texture_Impl,
}

/*
Shared texture-view metadata mirrored for a JS-backed WebGPU view.
*/
WebGPU_Texture_View_Impl :: struct {
    // Shared texture-view fields: texture, device, selector and refcount.
    using base: _Texture_View_Impl,
}

/*
Shared buffer metadata mirrored for a JS-backed WebGPU buffer.
*/
WebGPU_Buffer_Impl :: struct {
    // Shared buffer fields: device, sizes, usage and map state.
    using base: _Buffer_Impl,
}

/*
Shared sampler metadata mirrored for a JS-backed WebGPU sampler.
*/
WebGPU_Sampler_Impl :: struct {
    // Shared sampler fields: comparison, filtering and resolved descriptor.
    using base: _Sampler_Impl,
}

/*
Shared query-set metadata mirrored for a JS-backed WebGPU query set.
*/
WebGPU_Query_Set_Impl :: struct {
    // Shared query-set fields: device, type, count and refcount.
    using base: _Query_Set_Impl,
}

/*
Shared shader-module metadata mirrored for a JS-backed WebGPU module.
*/
WebGPU_Shader_Module_Impl :: struct {
    // Shared shader-module fields: device and refcount.
    using base: _Shader_Module_Impl,
}

/*
Shared pipeline-layout metadata mirrored for a JS-backed WebGPU layout.
*/
WebGPU_Pipeline_Layout_Impl :: struct {
    // Shared pipeline-layout fields: device and refcount.
    using base: _Pipeline_Layout_Impl,
}

/*
Shared bind-group-layout metadata mirrored for a JS-backed WebGPU layout.
*/
WebGPU_Bind_Group_Layout_Impl :: struct {
    // Shared layout fields: device and normalized binding entries.
    using base: _Bind_Group_Layout_Impl,
    // Reference count for the layout wrapper and its entries map.
    ref:        Ref_Count_Type,
}

/*
Shared bind-group metadata mirrored for a JS-backed WebGPU bind group.
*/
WebGPU_Bind_Group_Impl :: struct {
    // Shared bind-group fields: device, layout, usage states and refcount.
    using base: _Bind_Group_Impl,
}

/*
Shared render-pass metadata mirrored for a JS-backed WebGPU pass.
*/
WebGPU_Render_Pass_Impl :: struct {
    // Shared render-pass fields: device, formats, samples and render flag.
    using base: _Render_Pass_Impl,
}

/*
Shared render-bundle-encoder metadata mirrored for a JS-backed WebGPU encoder.
*/
WebGPU_Render_Bundle_Encoder_Impl :: struct {
    // Shared encoder fields: device, attachment state and refcount.
    using base: _Render_Bundle_Encoder_Impl,
}

/*
Shared render-bundle metadata mirrored for a JS-backed WebGPU bundle.
*/
WebGPU_Render_Bundle_Impl :: struct {
    // Shared bundle fields: device, attachment state and refcount.
    using base: _Render_Bundle_Impl,
}

/*
WebGPU device rooted at the core device header.

`_Device_Impl` sits at offset zero, so `^WebGPU_Device_Impl` is also a
`^_Device_Impl` for shared validation and surface dispatch.
*/
WebGPU_Device_Impl :: struct {
    // Shared device header at offset zero for validation and dispatch.
    using base:             _Device_Impl,
    // JS shim index of the underlying WebGPU device.
    js_handle:              Device,
    // Live texture metadata keyed by packed JS handle.
    textures:               map[Handle_Packed]^WebGPU_Texture_Impl,
    // Live texture-view metadata keyed by packed JS handle.
    texture_views:          map[Handle_Packed]^WebGPU_Texture_View_Impl,
    // Live buffer metadata keyed by packed JS handle.
    buffers:                map[Handle_Packed]^WebGPU_Buffer_Impl,
    // Live sampler metadata keyed by packed JS handle.
    samplers:               map[Handle_Packed]^WebGPU_Sampler_Impl,
    // Live query-set metadata keyed by packed JS handle.
    query_sets:             map[Handle_Packed]^WebGPU_Query_Set_Impl,
    // Live shader-module metadata keyed by packed JS handle.
    shader_modules:         map[Handle_Packed]^WebGPU_Shader_Module_Impl,
    // Live pipeline-layout metadata keyed by packed JS handle.
    pipeline_layouts:       map[Handle_Packed]^WebGPU_Pipeline_Layout_Impl,
    // Live bind-group-layout metadata keyed by packed JS handle.
    bind_group_layouts:     map[Handle_Packed]^WebGPU_Bind_Group_Layout_Impl,
    // Live bind-group metadata keyed by packed JS handle.
    bind_groups:            map[Handle_Packed]^WebGPU_Bind_Group_Impl,
    // Live render-pass metadata keyed by packed JS handle.
    render_passes:          map[Handle_Packed]^WebGPU_Render_Pass_Impl,
    // Live render-bundle-encoder metadata keyed by packed JS handle.
    render_bundle_encoders: map[Handle_Packed]^WebGPU_Render_Bundle_Encoder_Impl,
    // Live render-bundle metadata keyed by packed JS handle.
    render_bundles:         map[Handle_Packed]^WebGPU_Render_Bundle_Impl,
}

/*
WebGPU surface payload linked to the core `_Surface_Impl` header.

The core surface owns the label, reference count, pinned device and active
backend; this payload keeps the JS shim index and the mirrored configuration so
core `surface_get_configuration` and texture acquisition can translate device
handles without reading JS-side configuration back into core handles.
*/
WebGPU_Surface_Impl :: struct {
    // Shared core surface header owned by the instance.
    using base:        ^_Surface_Impl,
    // JS shim index of the underlying WebGPU canvas surface.
    js_handle:         Surface,
    // Whether the surface currently has an active configuration.
    configured:        bool,
    // Mirrored configuration returned by `get_configuration`.
    configured_config: Surface_Configuration,
    // Core device handle pinned by the configuration.
    configured_device: Device,
    // Packed JS handle of the most recent acquired texture.
    current_texture:   Handle_Packed,
}

/*
Returns the WebGPU instance payload behind a core `Instance` handle.
*/
_webgpu_instance_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^WebGPU_Instance_Impl {
    // Resolve the WebGPU payload stored on the core instance entry.
    native := _instance_backend_native(instance, .WebGPU, loc)
    assert_contextless(native != nil, "invalid WebGPU instance", loc)
    return cast(^WebGPU_Instance_Impl)native
}

/*
Returns the JS shim index of `instance`.
*/
@(require_results)
_webgpu_instance_handle :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> Instance {
    return _webgpu_instance_impl(instance, loc).js_handle
}

/*
Returns the WebGPU adapter wrapper behind a core `Adapter` handle.
*/
_webgpu_adapter_impl :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^WebGPU_Adapter_Impl {
    assert_contextless(adapter != nil, "invalid WebGPU adapter", loc)
    return cast(^WebGPU_Adapter_Impl)adapter
}

/*
Returns the JS shim index of `adapter`.
*/
@(require_results)
_webgpu_adapter_handle :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> Adapter {
    return _webgpu_adapter_impl(adapter, loc).js_handle
}

/*
Returns the WebGPU device wrapper behind a core `Device` handle.
*/
_webgpu_device_impl :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^WebGPU_Device_Impl {
    assert_contextless(device != nil, "invalid WebGPU device", loc)
    return cast(^WebGPU_Device_Impl)device
}

/*
Returns the JS shim index of `device`.
*/
@(require_results)
_webgpu_device_handle :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> Device {
    return _webgpu_device_impl(device, loc).js_handle
}

/*
Returns the WebGPU surface payload behind a core `Surface` handle.
*/
_webgpu_surface_impl :: #force_inline proc "contextless" (
    surface: Surface,
    loc := #caller_location,
) -> ^WebGPU_Surface_Impl {
    // Read the WebGPU payload stored on the core surface entry.
    core := _surface_get_internal_impl(surface, loc)
    native := core.backends[.WebGPU].native
    assert_contextless(native != nil, "invalid WebGPU surface", loc)
    return cast(^WebGPU_Surface_Impl)native
}

/*
Returns the JS shim index of `surface`.
*/
@(require_results)
_webgpu_surface_handle :: #force_inline proc "contextless" (
    surface: Surface,
    loc := #caller_location,
) -> Surface {
    return _webgpu_surface_impl(surface, loc).js_handle
}

/*
Creates the WebGPU instance payload for the shared core instance builder.
*/
@(require_results)
webgpu_create_backend_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> (
    out: rawptr,
) {
    // Request the JS shim instance; nil means WebGPU is unavailable.
    instance := webgpuCreateInstance(nil)
    if instance == nil {
        return nil
    }
    // Release the shim instance when payload allocation fails below.
    defer if out == nil {webgpuInstanceRelease(instance)}

    // Allocate the core instance payload with the requested flags.
    impl := new_clone(WebGPU_Instance_Impl {
            allocator = allocator,
            flags     = descriptor.flags,
            js_handle = instance,
        }, allocator)
    if impl == nil {
        return nil
    }
    out = rawptr(impl)
    return
}

/*
Wraps a JS adapter index in a core adapter header.

The wrapper owns the adapter shim reference and one core instance reference;
adapter creation fills the generic ranking fields before returning to core.
*/
@(require_results)
_webgpu_wrap_adapter :: proc(
    instance: Instance,
    js_adapter: Adapter,
    device_type: Device_Type,
    loc := #caller_location,
) -> Adapter {
    if js_adapter == nil {
        return nil
    }
    // Allocate the wrapper from the owning instance's allocator.
    allocator := _instance_get_internal_impl(instance, loc).allocator
    impl := new_clone(WebGPU_Adapter_Impl {
            base = _Adapter_Impl {
                object      = _Object_Impl{api = &_webgpu_entry.api},
                instance    = instance,
                device_type = device_type,
                dl_features = {
                    .Compute_Shaders,
                    .Base_Vertex,
                    .Read_Only_Depth_Stencil,
                    .Non_Power_Of_Two_Mipmapped_Textures,
                    .Cube_Array_Textures,
                    .Comparison_Samplers,
                    .Independent_Blend,
                    .Vertex_Storage,
                    .Anisotropic_Filtering,
                    .Fragment_Storage,
                    .Multisampled_Shading,
                    .Webgpu_Texture_Format_Support,
                    .Buffer_Bindings_Not_16_Byte_Aligned,
                    .Unrestricted_Index_Buffer,
                    .Full_Draw_Index_Uint32,
                    .Depth_Bias_Clamp,
                    .View_Formats,
                    .Surface_View_Formats,
                },
                alignments  = {
                    buffer_copy_offset             = 4,
                    buffer_copy_pitch              = COPY_BYTES_PER_ROW_ALIGNMENT,
                    uniform_bounds_check_alignment = 256,
                },
                allocator   = allocator,
            },
            js_handle = js_adapter,
        }, allocator)
    if impl == nil {
        webgpuAdapterRelease(js_adapter)
        return nil
    }
    // Mirror the JS adapter's negotiated features and limits.
    webgpuAdapterGetFeatures(js_adapter, &impl.features)
    webgpuAdapterGetLimits(js_adapter, &impl.limits)
    // Publish the reference count and retain the owning core instance.
    init_ref(impl)
    instance_add_ref(instance, loc)
    return Adapter(impl)
}

/*
Wraps a JS device index in a core device header and records the core handle for
JS device callbacks.
*/
@(require_results)
_webgpu_wrap_device :: proc(
    adapter: Adapter,
    js_device: Device,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    if js_device == nil {
        return nil
    }
    // Allocate the wrapper from the adapter's allocator.
    adapter_impl := _webgpu_adapter_impl(adapter, loc)
    allocator := adapter_impl.allocator
    impl := new_clone(WebGPU_Device_Impl {
            base = _Device_Impl {
                object         = _Object_Impl{api = &_webgpu_entry.api},
                instance       = adapter_impl.instance,
                adapter        = adapter,
                dl_features    = adapter_impl.dl_features,
                alignments     = adapter_impl.alignments,
                backend                   = .WebGPU,
                is_embedded               = false,
                shader_sources            = {.WGSL, .Package},
                allocator                 = allocator,
                uncaptured_error_callback = descriptor.uncaptured_error_callback_info,
            },
            js_handle = js_device,
        }, allocator)
    if impl == nil {
        webgpuDeviceRelease(js_device)
        return nil
    }
    // Mirror the JS device's negotiated features and limits.
    webgpuDeviceGetFeatures(js_device, &impl.features)
    webgpuDeviceGetLimits(js_device, &impl.limits)
    // Create the per-type metadata tables used by validation and lookups.
    impl.textures = make(map[Handle_Packed]^WebGPU_Texture_Impl, allocator)
    impl.texture_views = make(map[Handle_Packed]^WebGPU_Texture_View_Impl, allocator)
    impl.buffers = make(map[Handle_Packed]^WebGPU_Buffer_Impl, allocator)
    impl.samplers = make(map[Handle_Packed]^WebGPU_Sampler_Impl, allocator)
    impl.query_sets = make(map[Handle_Packed]^WebGPU_Query_Set_Impl, allocator)
    impl.shader_modules = make(map[Handle_Packed]^WebGPU_Shader_Module_Impl, allocator)
    impl.pipeline_layouts = make(map[Handle_Packed]^WebGPU_Pipeline_Layout_Impl, allocator)
    impl.bind_group_layouts = make(
        map[Handle_Packed]^WebGPU_Bind_Group_Layout_Impl,
        allocator,
    )
    impl.bind_groups = make(map[Handle_Packed]^WebGPU_Bind_Group_Impl, allocator)
    // Pass, encoder and bundle metadata tables are keyed by packed JS handles.
    impl.render_passes = make(map[Handle_Packed]^WebGPU_Render_Pass_Impl, allocator)
    impl.render_bundle_encoders = make(
        map[Handle_Packed]^WebGPU_Render_Bundle_Encoder_Impl,
        allocator,
    )
    impl.render_bundles = make(map[Handle_Packed]^WebGPU_Render_Bundle_Impl, allocator)
    init_ref(impl)
    add_ref(adapter_impl, loc)
    webgpuDeviceSetOdinHandle(js_device, rawptr(impl))
    return Device(impl)
}

/*
Registers core texture metadata for a JS-backed WebGPU texture handle.
*/
_webgpu_texture_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    descriptor: _Texture_Descriptor_Impl,
    loc := #caller_location,
) -> ^WebGPU_Texture_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    allocator := device_impl.allocator
    // Build the shared header with the full texture subresource range.
    impl := new_clone(WebGPU_Texture_Impl {
            base = _Texture_Impl {
                desc_impl = descriptor,
                device = device,
                full_range = Texture_Selector {
                    mip_start = 0,
                    mip_count = descriptor.mip_level_count,
                    layer_start = 0,
                    layer_count = texture_descriptor_array_layer_count(descriptor.desc, loc),
                },
                destroyed = false,
            },
        }, allocator)
    if impl == nil {
        return nil
    }
    // WebGPU labels live on the JS shim object, so do not retain the string.
    impl.desc_impl.desc.label = ""
    // Own a stable copy of the view-format list for `texture_get_descriptor`.
    if len(descriptor.view_formats) > 0 {
        owned := make([]Texture_Format, len(descriptor.view_formats), allocator)
        copy(owned, descriptor.view_formats)
        impl.desc_impl.desc.view_formats = owned
    }
    init_ref(impl)
    device_impl.textures[packed] = impl
    return impl
}

/*
Frees texture metadata and its owned view-format list.
*/
_webgpu_texture_meta_destroy :: proc(
    device_impl: ^WebGPU_Device_Impl,
    impl: ^WebGPU_Texture_Impl,
) {
    // Release the owned view-format list before the metadata allocation.
    if len(impl.desc_impl.desc.view_formats) > 0 {
        delete(impl.desc_impl.desc.view_formats, device_impl.allocator)
    }
    free(impl, device_impl.allocator)
}

/*
Removes and frees texture metadata for `packed`, if present.
*/
_webgpu_texture_meta_remove :: proc(
    device_impl: ^WebGPU_Device_Impl,
    packed: Handle_Packed,
) -> bool {
    // Missing entries are ignored so surface reconfiguration is idempotent.
    impl, found := device_impl.textures[packed]
    if !found || impl == nil {
        return false
    }
    delete_key(&device_impl.textures, packed)
    _webgpu_texture_meta_destroy(device_impl, impl)
    return true
}

/*
Registers core buffer metadata for a JS-backed WebGPU buffer handle.
*/
_webgpu_buffer_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    descriptor: Buffer_Descriptor_Impl,
    loc := #caller_location,
) -> ^WebGPU_Buffer_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    // Creation-mapped buffers start in an active write mapping.
    map_state: Buffer_Map_State_Impl = Buffer_Map_State_Idle{}
    if descriptor.mapped_at_creation {
        map_state = Buffer_Map_State_Active {
            ptr         = nil,
            is_coherent = true,
            range       = {0, descriptor.visible_size},
            mode        = .Write,
        }
    }
    impl := new_clone(WebGPU_Buffer_Impl {
            base = _Buffer_Impl {
                device       = device,
                size         = descriptor.visible_size,
                visible_size = descriptor.visible_size,
                map_state    = map_state,
                usage        = descriptor.usage,
                public_usage = descriptor.public_usage,
                is_coherent  = true,
            },
        }, device_impl.allocator)
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.buffers[packed] = impl
    return impl
}

/*
Registers core sampler metadata for a JS-backed WebGPU sampler handle.
*/
_webgpu_sampler_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    descriptor: Sampler_Descriptor,
    resolved: _Sampler_Descriptor_Impl,
    loc := #caller_location,
) -> ^WebGPU_Sampler_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    // Derive the filtering/comparison flags shared with core validation.
    is_filtering :=
        descriptor.mag_filter == .Linear ||
        descriptor.min_filter == .Linear ||
        descriptor.mipmap_filter == .Linear
    impl := new_clone(WebGPU_Sampler_Impl {
            base = _Sampler_Impl {
                comparison = descriptor.compare != .Undefined,
                filtering  = is_filtering,
                resolved   = resolved,
            },
        }, device_impl.allocator)
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.samplers[packed] = impl
    return impl
}

/*
Registers core query-set metadata for a JS-backed WebGPU query-set handle.
*/
_webgpu_query_set_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    resolved: _Query_Set_Descriptor_Impl,
    loc := #caller_location,
) -> ^WebGPU_Query_Set_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    // Mirror the resolved query kind, count and slot stride for validation.
    impl := new_clone(WebGPU_Query_Set_Impl {
            base = _Query_Set_Impl {
                device            = device,
                type              = resolved.type,
                count             = resolved.count,
                results_per_query = resolved.results_per_query,
            },
        }, device_impl.allocator)
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.query_sets[packed] = impl
    return impl
}

/*
Registers core shader-module metadata for a JS-backed WebGPU module handle.
*/
_webgpu_shader_module_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    loc := #caller_location,
) -> ^WebGPU_Shader_Module_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    // Shader modules only need the owning device and reference count.
    impl := new_clone(WebGPU_Shader_Module_Impl {
            base = _Shader_Module_Impl{
                device = device,
            },
        }, device_impl.allocator)
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.shader_modules[packed] = impl
    return impl
}

/*
Registers core pipeline-layout metadata for a JS-backed WebGPU layout handle.
*/
_webgpu_pipeline_layout_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    bind_group_layout_count: u32,
    loc := #caller_location,
) -> ^WebGPU_Pipeline_Layout_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    // Pipeline layouts only need the owning device and reference count.
    impl := new_clone(WebGPU_Pipeline_Layout_Impl {
            base = _Pipeline_Layout_Impl{
                device                  = device,
                bind_group_layout_count = bind_group_layout_count,
            },
        }, device_impl.allocator)
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.pipeline_layouts[packed] = impl
    return impl
}

/*
Registers core bind-group-layout metadata for a JS-backed WebGPU layout handle.
*/
_webgpu_bind_group_layout_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    descriptor: Bind_Group_Layout_Descriptor,
    loc := #caller_location,
) -> ^WebGPU_Bind_Group_Layout_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    allocator := device_impl.allocator
    // Index the layout entries by binding number for core validation.
    entries := make(map[u32]Bind_Group_Layout_Entry, len(descriptor.entries), allocator)
    for entry in descriptor.entries {
        entries[entry.binding] = entry
    }
    impl := new_clone(WebGPU_Bind_Group_Layout_Impl {
            base = _Bind_Group_Layout_Impl {
                device  = device,
                entries = entries,
            },
        }, allocator)
    if impl == nil {
        // Release the entries map when wrapper allocation fails.
        delete(entries)
        return nil
    }
    init_ref(impl)
    device_impl.bind_group_layouts[packed] = impl
    return impl
}

/*
Registers core bind-group metadata for a JS-backed WebGPU bind group handle.

Inputs:

- `device`: Device that owns the bind group.
- `packed`: Packed JS shim index of the new bind group.
- `layout`: Public layout handle the bind group was created from.

Returns:

- The new metadata header, or `nil` when allocation fails.
*/
_webgpu_bind_group_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^WebGPU_Bind_Group_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    allocator := device_impl.allocator
    impl := new_clone(WebGPU_Bind_Group_Impl {
            base = _Bind_Group_Impl {
                device = device,
                layout = layout,
            },
        }, allocator)
    if impl == nil {
        return nil
    }
    // Initialize the shared tracker state even though WebGPU buffer/view
    // tracking is handled by the JS shim; release frees it symmetrically.
    bind_group_states_init(&impl.base.used, allocator)
    init_ref(impl)
    device_impl.bind_groups[packed] = impl
    return impl
}

/*
Registers core render-pass metadata for a JS-backed WebGPU pass handle.

Inputs:

- `device`: Device that owns the render pass.
- `packed`: Packed JS shim index of the new render pass.
- `descriptor`: Public descriptor whose attachments describe the pass state.

Returns:

- The new metadata header, or `nil` when a view is missing or allocation fails.
*/
_webgpu_render_pass_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    descriptor: Render_Pass_Descriptor,
    loc := #caller_location,
) -> ^WebGPU_Render_Pass_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    color_formats: Color_Formats
    sample_count: u32 = 1
    have_sample_count := false
    // Resolve each color attachment's view, format and first sample count.
    for color in descriptor.color_attachments {
        view_impl := _texture_view_lookup_internal_impl(color.view, loc)
        if view_impl == nil {
            return nil
        }
        append(&color_formats, view_impl.format)
        if !have_sample_count {
            if texture_impl := _texture_lookup_internal_impl(view_impl.texture, loc);
               texture_impl != nil {
                sample_count = texture_impl.sample_count
                have_sample_count = true
            }
        }
    }
    // Mirror the depth/stencil format and read-only flags for bundle checks.
    depth_stencil: Render_Bundle_Depth_Stencil
    if descriptor.depth_stencil_attachment != nil {
        ds := descriptor.depth_stencil_attachment^
        view_impl := _texture_view_lookup_internal_impl(ds.view, loc)
        if view_impl == nil {
            return nil
        }
        depth_stencil.depth_stencil_format = view_impl.format
        depth_stencil.depth_read_only = ds.depth_read_only
        depth_stencil.stencil_read_only = ds.stencil_read_only
        if !have_sample_count {
            if texture_impl := _texture_lookup_internal_impl(view_impl.texture, loc);
               texture_impl != nil {
                sample_count = texture_impl.sample_count
            }
        }
    }
    // Mirror only the descriptor's explicit mask, matching the resolved
    // descriptor supplied to the native backends.
    multiview_mask := descriptor.multiview_mask
    impl := new_clone(
        WebGPU_Render_Pass_Impl {
            base = _Render_Pass_Impl {
                device            = device,
                color_formats     = color_formats,
                depth_stencil     = depth_stencil,
                has_depth_stencil = descriptor.depth_stencil_attachment != nil,
                sample_count      = sample_count,
                multiview_mask    = multiview_mask,
                is_rendering      = true,
            },
        },
        device_impl.allocator,
    )
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.render_passes[packed] = impl
    return impl
}

/*
Registers core render-bundle-encoder metadata for a JS-backed WebGPU encoder.

Inputs:

- `device`: Device that owns the encoder.
- `packed`: Packed JS shim index of the new encoder.
- `descriptor`: Public encoder descriptor.
- `resolved`: Normalized sample count and validation result from core.

Returns:

- The new metadata header, or `nil` when allocation fails.
*/
_webgpu_render_bundle_encoder_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    descriptor: Render_Bundle_Encoder_Descriptor,
    resolved: _Render_Bundle_Encoder_Descriptor_Impl,
    loc := #caller_location,
) -> ^WebGPU_Render_Bundle_Encoder_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    base: _Render_Bundle_Encoder_Impl
    base.device = device
    // Clamp the target list to the fixed metadata array before copying.
    base.color_count = min(u32(len(descriptor.color_formats)), u32(MAX_COLOR_ATTACHMENTS))
    for format, i in descriptor.color_formats[:base.color_count] {
        base.color_formats[i] = format
    }
    // Copy optional depth/stencil compatibility state.
    if descriptor.depth_stencil != nil {
        base.has_depth_stencil = true
        base.depth_stencil = descriptor.depth_stencil^
    }
    // Mirror the resolved sample count, multiview mask and validation state.
    base.sample_count = resolved.sample_count
    base.multiview_mask = descriptor.multiview
    base.is_encoding = true
    base.failed = !resolved.valid
    impl := new_clone(WebGPU_Render_Bundle_Encoder_Impl{base = base}, device_impl.allocator)
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.render_bundle_encoders[packed] = impl
    return impl
}

/*
Registers core render-bundle metadata for a JS-backed WebGPU bundle handle.

Inputs:

- `device`: Device that owns the bundle.
- `packed`: Packed JS shim index of the finished bundle.
- `encoder_impl`: Encoder metadata carrying attachment formats and sample count.

Returns:

- The new metadata header, or `nil` when allocation fails.
*/
_webgpu_render_bundle_meta_add :: proc(
    device: Device,
    packed: Handle_Packed,
    encoder_impl: ^WebGPU_Render_Bundle_Encoder_Impl,
    loc := #caller_location,
) -> ^WebGPU_Render_Bundle_Impl {
    device_impl := _webgpu_device_impl(device, loc)
    // Copy the finished encoder's attachment state into the bundle metadata.
    impl := new_clone(
        WebGPU_Render_Bundle_Impl {
            base = _Render_Bundle_Impl {
                device            = device,
                color_formats     = encoder_impl.color_formats,
                color_count       = encoder_impl.color_count,
                depth_stencil     = encoder_impl.depth_stencil,
                has_depth_stencil = encoder_impl.has_depth_stencil,
                sample_count      = encoder_impl.sample_count,
                multiview_mask    = encoder_impl.multiview_mask,
            },
        },
        device_impl.allocator,
    )
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.render_bundles[packed] = impl
    return impl
}

/*
Registers core texture-view metadata for a JS-backed WebGPU view handle.
*/
_webgpu_texture_view_meta_add :: proc(
    texture: Texture,
    packed: Handle_Packed,
    descriptor: _Texture_View_Descriptor_Impl,
    loc := #caller_location,
) -> ^WebGPU_Texture_View_Impl {
    device_impl := _webgpu_device_impl(texture.device, loc)
    // Mirror the parent texture, resolved range and view interpretation.
    impl := new_clone(WebGPU_Texture_View_Impl {
            base = _Texture_View_Impl {
                texture = texture,
                device = texture.device,
                selector = Texture_Selector {
                    mip_start = descriptor.range.base_mip_level,
                    mip_count = descriptor.range.mip_level_count,
                    layer_start = descriptor.range.base_array_layer,
                    layer_count = descriptor.range.array_layer_count,
                },
                format = descriptor.format,
                dimension = descriptor.dimension,
                usage = descriptor.usage,
                aspect = descriptor.range.aspect,
                swizzle = descriptor.swizzle,
                public_usage = descriptor.public_usage,
            },
        }, device_impl.allocator)
    if impl == nil {
        return nil
    }
    init_ref(impl)
    device_impl.texture_views[packed] = impl
    return impl
}
