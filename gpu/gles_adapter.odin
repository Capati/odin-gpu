#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import gl "lib/gl"

/*
WebGL2/GLES adapter objects.

The adapter wraps the shared adapter header with the capability record probed
from the WebGL2 context, derives the public/downlevel feature lists and the
limits and alignment tables from those capabilities, and forwards device
creation and texture-format capability queries to the GLES backend.
*/

/*
State for one WebGL2 adapter.

The shared base carries the instance, allocator, features, limits, alignments
and label; the GLES adapter caches the context capabilities it was built from
so devices created from it reuse the same probed limits.
*/
Gles_Adapter_Impl :: struct {
    // Shared adapter fields: instance, allocator, features, limits and label.
    using base: _Adapter_Impl,
    // Capabilities probed from the WebGL2 context at adapter creation.
    caps:       Gles_Capabilities,
}

/*
Resolves an adapter handle to its GLES implementation.

Inputs:

- `adapter`: Adapter handle to resolve.

Returns:

- Pointer to the live `Gles_Adapter_Impl`.

Note:

- Panics when the adapter is `nil`.
*/
@(require_results)
gles_adapter_get_impl :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^Gles_Adapter_Impl {
    assert_contextless(adapter != nil, "invalid adapter", loc)
    return cast(^Gles_Adapter_Impl)adapter
}

@(require_results)
gles_adapter_get_internal_impl :: proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^_Adapter_Impl {
    return &gles_adapter_get_impl(adapter, loc).base
}

@(private = "file")
gles_adapter_add_feature :: proc(adapter: ^Gles_Adapter_Impl, feature: Feature_Name) {
    for existing in adapter.features {
        if existing == feature {
            return
        }
    }
    append(&adapter.features, feature)
}

/*
Derives the adapter's public and downlevel feature lists from its capabilities.

Inputs:

- `adapter`: Adapter whose `features` and `dl_features` are filled.

Note:

- Starts from an empty feature list, so both lists are rebuilt from the probed
  capabilities.
- Clip distances, dual-source blending and multisampled shading are probed but
  stay disabled until the shader compiler emits the matching GLSL ES features.
- Private file helper.
*/
@(private = "file")
gles_adapter_fill_features :: proc(adapter: ^Gles_Adapter_Impl) {
    caps := &adapter.caps

    // We keep every buffer's contents in a CPU shadow copy and upload dirty
    // ranges, so buffers can combine mapping with any other usage.
    adapter.features = Features{}
    // Baseline downlevel features that WebGL2 always provides.
    adapter.dl_features = {
        .Comparison_Samplers,
        .Non_Power_Of_Two_Mipmapped_Textures,
        .Full_Draw_Index_Uint32,
    }

    // Optional downlevel features gated on probed capabilities.
    if caps.has_anisotropic && caps.max_anisotropy >= 16 {
        adapter.dl_features |= {.Anisotropic_Filtering}
    }
    if caps.has_draw_buffers_indexed {
        adapter.dl_features |= {.Independent_Blend}
    }
    if caps.has_sample_variables {
        adapter.dl_features |= {.Multisampled_Shading}
    }
    if caps.has_noperspective_interpolation {
        adapter.dl_features |= {.Linear_Interpolation}
    }
    if caps.has_polygon_offset_clamp {
        adapter.dl_features |= {.Depth_Bias_Clamp}
    }

    // Public features available on every WebGL2 context.
    gles_adapter_add_feature(adapter, .Mappable_Primary_Buffers)
    gles_adapter_add_feature(adapter, .Clear_Texture)
    gles_adapter_add_feature(adapter, .Depth32_Float_Stencil8)
    gles_adapter_add_feature(adapter, .Texture_Adapter_Specific_Format_Features)
    // Format, sampling and addressing features follow the probed extensions.
    if caps.has_norm16 {
        gles_adapter_add_feature(adapter, .Texture_Format_16Bit_Norm)
    }
    if caps.has_float_linear {
        gles_adapter_add_feature(adapter, .Float32_Filterable)
    }
    if caps.has_float_color && caps.has_float_blend {
        gles_adapter_add_feature(adapter, .Float32_Blendable)
    }
    if caps.has_border_clamp {
        gles_adapter_add_feature(adapter, .Address_Mode_Clamp_To_Border)
        gles_adapter_add_feature(adapter, .Address_Mode_Clamp_To_Zero)
    }
    if caps.has_depth_clamp {
        gles_adapter_add_feature(adapter, .Depth_Clip_Control)
    }
    if caps.has_multiview && caps.max_multiview_views >= 2 {
        gles_adapter_add_feature(adapter, .Multiview)
    }
    // Timestamps need the extension and a non-zero counter width; Chrome
    // reports zero bits when `TIMESTAMP` queries are unavailable.
    if caps.has_timer_query && caps.timestamp_query_bits > 0 {
        gles_adapter_add_feature(adapter, .Timestamp_Query)
        gles_adapter_add_feature(adapter, .Timestamp_Query_Inside_Encoders)
        gles_adapter_add_feature(adapter, .Timestamp_Query_Inside_Passes)
    }
    // Block-compression families each need their whole extension chain.
    bcn_exts := caps.has_s3tc && caps.has_s3tc_srgb && caps.has_rgtc && caps.has_bptc
    if bcn_exts {
        gles_adapter_add_feature(adapter, .Texture_Compression_BC)
        gles_adapter_add_feature(adapter, .Texture_Compression_BC_Sliced_3D)
    }
    if caps.has_etc {
        gles_adapter_add_feature(adapter, .Texture_Compression_ETC2)
    }
    if caps.has_astc_ldr {
        gles_adapter_add_feature(adapter, .Texture_Compression_ASTC)
        gles_adapter_add_feature(adapter, .Texture_Compression_ASTC_Sliced_3D)
    }
    if caps.has_astc_hdr {
        gles_adapter_add_feature(adapter, .Texture_Compression_Astc_Hdr)
    }
    if bcn_exts || caps.has_etc || caps.has_astc_ldr || caps.has_astc_hdr {
        adapter.dl_features |= {.Texture_Compression}
    }
    // Clip distances, dual-source blending and multisampled shading are probed
    // but remain disabled until the shader compiler emits the matching GLSL ES
    // features (clip_distances/dual-source WGSL extensions are F7).
}

/*
Builds the adapter's limits and alignment tables from the probed capabilities.

Inputs:

- `adapter`: Adapter whose `limits` and `alignments` are filled.

Note:

- Starts from `DEFAULT_DOWNLEVEL_WEBGL2_LIMITS` and only raises limits the
  context reports above them, except color attachments which track the
  probed attachment count.
- Private file helper.
*/
@(private = "file")
gles_adapter_fill_limits :: proc(adapter: ^Gles_Adapter_Impl) {
    limits := DEFAULT_DOWNLEVEL_WEBGL2_LIMITS
    caps := &adapter.caps

    // Texture dimensions and array layers, capped to WebGL2-typical maxima.
    limits.max_texture_dimension_2d = max(
        limits.max_texture_dimension_2d,
        min(caps.max_texture_size, 16384),
    )
    limits.max_texture_dimension_3d = max(
        limits.max_texture_dimension_3d,
        min(caps.max_3d_texture_size, 2048),
    )
    limits.max_texture_array_layers = max(
        limits.max_texture_array_layers,
        min(caps.max_array_texture_layers, 2048),
    )
    // Uniform blocks cannot be bound larger than the WebGL2 minimum block size.
    limits.max_uniform_buffer_binding_size = max(
        limits.max_uniform_buffer_binding_size,
        u64(min(u32(max(caps.max_uniform_block_size, 16384)), 65536)),
    )
    // Color attachments are limited by both the attachment and draw-buffer caps.
    max_color_attachments := min(caps.max_color_attachments, caps.max_draw_buffers)
    if max_color_attachments > 0 {
        limits.max_color_attachments = min(u32(MAX_COLOR_ATTACHMENTS), max_color_attachments)
        limits.max_color_attachment_bytes_per_sample = max(
            limits.max_color_attachment_bytes_per_sample,
            limits.max_color_attachments * 16,
        )
    }
    // WebGL2 shares uniform-block bindings across stages, so use the smaller cap.
    max_uniform_blocks := min(caps.max_vertex_uniform_blocks, caps.max_fragment_uniform_blocks)
    if max_uniform_blocks > 0 {
        limits.max_uniform_buffers_per_shader_stage = max(
            limits.max_uniform_buffers_per_shader_stage,
            max_uniform_blocks,
        )
        limits.max_dynamic_uniform_buffers_per_pipeline_layout = max(
            limits.max_dynamic_uniform_buffers_per_pipeline_layout,
            max_uniform_blocks,
        )
    }
    if caps.has_multiview && caps.max_multiview_views > 0 {
        limits.max_multiview_view_count = caps.max_multiview_views
    }
    adapter.limits = limits
    // Copy offsets are 4-byte aligned and rows 256-byte aligned, matching the
    // texel-copy validation performed by the command encoder.
    adapter.alignments = {
        buffer_copy_offset             = 4,
        buffer_copy_pitch              = 256,
        uniform_bounds_check_alignment = 256,
    }
}

gles_create_adapter :: proc(instance: Instance, loc := #caller_location) -> Adapter {
    inst_impl := gles_instance_get_impl(instance, loc)
    impl := new_clone(Gles_Adapter_Impl {
            base = _Adapter_Impl {
                instance  = instance,
                allocator = inst_impl.allocator,
            },
            caps = inst_impl.caps,
        }, inst_impl.allocator)
    if impl == nil {
        return nil
    }
    gles_adapter_fill_features(impl)
    gles_adapter_fill_limits(impl)
    init_ref(impl)
    gles_instance_add_ref(instance, loc)
    return Adapter(impl)
}

@(require_results)
gles_adapter_get_features :: proc(adapter: Adapter, loc := #caller_location) -> Features {
    impl := gles_adapter_get_impl(adapter, loc)
    return impl.features
}

@(require_results)
gles_adapter_get_info :: proc(
    adapter: Adapter,
    allocator := context.allocator,
    loc := #caller_location,
) -> Adapter_Info {
    impl := gles_adapter_get_impl(adapter, loc)
    name, vendor, _renderer, version := gles_web_adapter_info_strings(allocator, loc)

    vendor_id: u32
    lower := strings.to_lower(vendor, context.temp_allocator)
    switch {
    case strings.contains(lower, "nvidia"):
        vendor_id = VENDOR_NVIDIA
    case strings.contains(lower, "amd") || strings.contains(lower, "ati"):
        vendor_id = VENDOR_AMD
    case strings.contains(lower, "intel"):
        vendor_id = VENDOR_INTEL
    case strings.contains(lower, "apple"):
        vendor_id = VENDOR_APPLE
    case strings.contains(lower, "qualcomm"):
        vendor_id = VENDOR_QUALCOMM
    case strings.contains(lower, "arm"):
        vendor_id = VENDOR_ARM
    case strings.contains(lower, "imagination") || strings.contains(lower, "imgtec"):
        vendor_id = VENDOR_IMGTEC
    case strings.contains(lower, "broadcom"):
        vendor_id = VENDOR_BROADCOM
    case strings.contains(lower, "mesa"):
        vendor_id = VENDOR_MESA
    }

    info: Adapter_Info
    info.name = name
    info.vendor = vendor_id
    info.device = 0
    info.device_type = .Unknown
    info.device_pci_bus_id = ""
    info.driver = ""
    info.driver_info = version
    info.backend = .OpenGLES
    info.subgroup_min_size = DEFAULT_SUBGROUP_MIN_SIZE
    info.subgroup_max_size = DEFAULT_SUBGROUP_MAX_SIZE
    return info
}

gles_adapter_info_free_members :: proc(
    adapter_info: Adapter_Info,
    allocator := context.allocator,
    loc := #caller_location,
) {
    if len(adapter_info.name) > 0 {
        delete(adapter_info.name, allocator)
    }
    if len(adapter_info.device_pci_bus_id) > 0 {
        delete(adapter_info.device_pci_bus_id, allocator)
    }
    if len(adapter_info.driver) > 0 {
        delete(adapter_info.driver, allocator)
    }
    if len(adapter_info.driver_info) > 0 {
        delete(adapter_info.driver_info, allocator)
    }
}

/*
Returns the limits computed for the adapter.

Inputs:

- `adapter`: Adapter whose limits are queried.

Returns:

- A copy of the adapter's `Limits`.
*/
@(require_results)
gles_adapter_get_limits :: proc(adapter: Adapter, loc := #caller_location) -> Limits {
    impl := gles_adapter_get_impl(adapter, loc)
    return impl.limits
}

/*
Reports whether the adapter advertises a feature.

Inputs:

- `adapter`: Adapter whose feature list is searched.
- `feature`: Feature to look for.

Returns:

- `true` when the feature was derived from the probed capabilities.

Note:

- Adapter support does not enable the feature on a device; it must also be
  listed in `Device_Descriptor.required_features`.
*/
@(require_results)
gles_adapter_has_feature :: proc(
    adapter: Adapter,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    impl := gles_adapter_get_impl(adapter, loc)
    // The advertised list is short, so a linear scan is the cheapest lookup.
    for f in impl.features {
        if f == feature {
            return true
        }
    }
    return false
}

/*
Creates a device from the adapter through the shared device-creation path.

Inputs:

- `adapter`: Adapter used to open the logical device.
- `descriptor`: Required features, limits and callbacks.

Returns:

- The new `Device`, or `nil` when required features or limits are unsupported.
*/
@(require_results)
gles_adapter_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    return gles_create_device(adapter, descriptor, loc)
}

gles_adapter_get_label :: proc(adapter: Adapter, loc := #caller_location) -> string {
    return gles_adapter_get_impl(adapter, loc).label
}

gles_adapter_set_label :: proc(adapter: Adapter, label: string, loc := #caller_location) {
    impl := gles_adapter_get_impl(adapter, loc)
    gles_replace_label(&impl.label, label, impl.allocator)
}

gles_adapter_add_ref :: proc(adapter: Adapter, loc := #caller_location) {
    impl := gles_adapter_get_impl(adapter, loc)
    add_ref(impl, loc)
}

gles_adapter_release :: proc(adapter: Adapter, loc := #caller_location) {
    if adapter == nil {
        return
    }
    impl := gles_adapter_get_impl(adapter, loc)
    if release_ref(impl, loc) {
        context.allocator = impl.allocator
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        instance := impl.instance
        free(impl, impl.allocator)
        gles_instance_release(instance, loc)
    }
}

gles_adapter_texture_format_capabilities :: proc(
    adapter: Adapter,
    format: Texture_Format,
    loc := #caller_location,
) -> Texture_Format_Capabilities {
    impl := gles_adapter_get_impl(adapter, loc)
    return gles_texture_format_capabilities(&impl.caps, impl.features, format, loc)
}
