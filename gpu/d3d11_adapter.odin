#+build windows
#+vet explicit-allocators
package gpu

// Core
import "core:fmt"
import "core:log"
import "core:slice"
import "core:strings"
import win32 "core:sys/windows"

// Vendor
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

D3D11_MAX_UAV_SLOTS :: 64

D3D11_Adapter_Capabilities :: struct {
    dedicated_video_memory:               u64,
    shared_system_memory:                 u64,
    max_feature_level:                    d3d11.FEATURE_LEVEL,
    conservative_raster_tier:             d3d11.CONSERVATIVE_RASTERIZATION_TIER,
    supports_vp_rt_index_no_gs_emulation: bool,
    supports_shared_resource_tier2:       bool,
    is_uma:                               bool,
    supports_rov:                         bool,
    supports_typed_uav_load_more_formats: bool,
    supports_map_no_overwrite_dynamic:    bool,
    supports_partial_cbuffer_update:      bool,
    supports_map_on_default_buffer:       bool,
    supports_map_on_default_texture:      bool,
    supports_conservative_raster:         bool,
    supports_bgra8_storage:               bool,
    supports_p010:                        bool,
    supports_f64:                         bool,
    supports_rg11b10_renderable:          bool,
    supports_16bit_norm:                  bool,
    supports_nv12:                        bool,
    supports_bc:                          bool,
    supports_box_copies:                  bool,
    supports_clear_view:                  bool,
    supports_clear_view_depth_only:       bool,
    supports_device3:                     bool,
    supports_constant_buffer_offsetting:  bool,
    supports_monitored_fence:             bool,
    supports_non_monitored_fence:         bool,
}

D3D11_Adapter_Impl :: struct {
    using base: _Adapter_Impl,

    dxgi_adapter:   ^dxgi.IAdapter2,
    probe_device:   ^d3d11.IDevice,
    caps:           D3D11_Adapter_Capabilities,
    desc:           dxgi.ADAPTER_DESC2,
    driver_version: [4]u16,
    is_warp:        bool,
    adapter_type:   Device_Type,
}

@(require_results)
d3d11_adapter_get_internal_impl :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^_Adapter_Impl {
    return d3d11_adapter_get_impl(adapter, loc)
}

@(require_results)
d3d11_adapter_get_impl :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^D3D11_Adapter_Impl {
    assert_contextless(adapter != nil, "invalid adapter", loc)
    return cast(^D3D11_Adapter_Impl)adapter
}

@(private = "file")
d3d11_format_support_has :: #force_inline proc "contextless" (
    mask: u32,
    flag: d3d11.FORMAT_SUPPORT,
) -> bool {
    return mask & u32(flag) != 0
}

/*
Reports whether a `FORMAT_SUPPORT2` bit is set in `mask`.

Inputs:

- `mask`: Extended format-support bitmask returned by D3D11.
- `flag`: Extended support flag to test.

Returns:

- `true` when the flag bit is present; `false` otherwise.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_format_support2_has :: #force_inline proc "contextless" (
    mask: u32,
    flag: d3d11.FORMAT_SUPPORT2,
) -> bool {
    return mask & u32(flag) != 0
}

/*
Queries D3D11 `FORMAT_SUPPORT` bits for one DXGI format.

Inputs:

- `device`: Probe device used for the query.
- `format`: DXGI format to check.

Returns:

- `support`: Raw format-support bitmask, or zero on failure.
- `ok`: `true` when the format is known and the query succeeded; `false` on
  `.UNKNOWN` or a failed call.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_adapter_check_format_support :: proc(
    device: ^d3d11.IDevice,
    format: dxgi.FORMAT,
) -> (
    support: u32,
    ok: bool,
) {
    // Unknown formats and failed queries report no support bits.
    if format == .UNKNOWN {
        return 0, false
    }
    if !win32.SUCCEEDED(device->CheckFormatSupport(format, &support)) {
        return 0, false
    }
    return support, true
}

/*
Probes optional D3D11 feature structures and format support into `out.caps`.

Inputs:

- `out`: Adapter implementation whose capability struct is populated.

Note:

- Queries doubles, feature options, options1/2/3/5 and the D3D11.1 device
  interface when available.
- Probes format support for BGRA8 storage, P010, RG11B10 renderability, 16-bit
  norm sampling, NV12 sampling and BC1 sampling.
- Failed probes leave their capability bits at the default false value.
- Private file helper.
*/
@(private = "file")
d3d11_adapter_probe_caps :: proc(out: ^D3D11_Adapter_Impl, loc := #caller_location) {
    device := out.probe_device

    // Query optional feature structs; failed calls leave defaults in place.
    doubles: d3d11.FEATURE_DATA_DOUBLES
    if win32.SUCCEEDED(device->CheckFeatureSupport(.DOUBLES, &doubles, size_of(doubles))) {
        out.caps.supports_f64 = bool(doubles.DoublePrecisionFloatShaderOps)
    }

    options: d3d11.FEATURE_DATA_OPTIONS
    if win32.SUCCEEDED(device->CheckFeatureSupport(.OPTIONS, &options, size_of(options))) {
        out.caps.supports_map_no_overwrite_dynamic =
            bool(options.MapNoOverwriteOnDynamicBufferSRV) &&
            bool(options.MapNoOverwriteOnDynamicConstantBuffer)
        out.caps.supports_partial_cbuffer_update = bool(options.ConstantBufferPartialUpdate)
        out.caps.supports_constant_buffer_offsetting = bool(options.ConstantBufferOffsetting)
        out.caps.supports_clear_view = bool(options.ClearView)
        out.caps.supports_box_copies = bool(options.CopyWithOverlap)
    }

    // Device3 support gates conservative rasterization below.
    device3: ^D3D11_IDevice3
    if win32.SUCCEEDED(device->QueryInterface(D3D11_IDevice3_UUID, cast(^rawptr)&device3)) &&
       device3 != nil {
        out.caps.supports_device3 = true
        d3d11_com_release(cast(rawptr)device3)
    }

    options1: d3d11.FEATURE_DATA_OPTIONS1
    if win32.SUCCEEDED(device->CheckFeatureSupport(.OPTIONS1, &options1, size_of(options1))) {
        out.caps.supports_map_on_default_buffer = bool(options1.MapOnDefaultBuffers)
        out.caps.supports_clear_view_depth_only = bool(
            options1.ClearViewAlsoSupportsDepthOnlyFormats,
        )
    }

    options2: d3d11.FEATURE_DATA_OPTIONS2
    if win32.SUCCEEDED(device->CheckFeatureSupport(.OPTIONS2, &options2, size_of(options2))) {
        out.caps.is_uma = bool(options2.UnifiedMemoryArchitecture)
        out.caps.supports_rov = bool(options2.ROVsSupported)
        out.caps.supports_map_on_default_texture = bool(options2.MapOnDefaultTextures)
        out.caps.supports_typed_uav_load_more_formats = bool(
            options2.TypedUAVLoadAdditionalFormats,
        )
        out.caps.conservative_raster_tier = options2.ConservativeRasterizationTier
        out.caps.supports_conservative_raster =
            out.caps.supports_device3 &&
            options2.ConservativeRasterizationTier !=
                d3d11.CONSERVATIVE_RASTERIZATION_TIER.CONSERVATIVE_RASTERIZATION_NOT_SUPPORTED
    }

    options3: d3d11.FEATURE_DATA_OPTIONS3
    if win32.SUCCEEDED(device->CheckFeatureSupport(.OPTIONS3, &options3, size_of(options3))) {
        out.caps.supports_vp_rt_index_no_gs_emulation = bool(
            options3.VPAndRTArrayIndexFromAnyShaderFeedingRasterizer,
        )
    }

    options5: d3d11.FEATURE_DATA_OPTIONS5
    if win32.SUCCEEDED(device->CheckFeatureSupport(.OPTIONS5, &options5, size_of(options5))) {
        out.caps.supports_shared_resource_tier2 =
            options5.SharedResourceTier >= d3d11.SHARED_RESOURCE_TIER._2
    }

    // Format support probes
    {
        info := d3d11.FEATURE_DATA_FORMAT_SUPPORT2 {
            InFormat = .B8G8R8A8_UNORM,
        }
        if win32.SUCCEEDED(device->CheckFeatureSupport(.FORMAT_SUPPORT2, &info, size_of(info))) {
            out.caps.supports_bgra8_storage = d3d11_format_support2_has(
                info.OutFormatSupport2,
                .UAV_TYPED_STORE,
            )
        }
    }
    {
        info := d3d11.FEATURE_DATA_FORMAT_SUPPORT {
            InFormat = .P010,
        }
        if win32.SUCCEEDED(device->CheckFeatureSupport(.FORMAT_SUPPORT, &info, size_of(info))) {
            out.caps.supports_p010 =
                d3d11_format_support_has(info.OutFormatSupport, .TEXTURE2D) &&
                d3d11_format_support_has(info.OutFormatSupport, .SHADER_LOAD) &&
                d3d11_format_support_has(info.OutFormatSupport, .SHADER_SAMPLE)
        }
    }
    {
        support, ok := d3d11_adapter_check_format_support(device, .R11G11B10_FLOAT)
        out.caps.supports_rg11b10_renderable =
            ok && d3d11_format_support_has(support, .RENDER_TARGET)
    }
    {
        support, ok := d3d11_adapter_check_format_support(device, .R16_UNORM)
        out.caps.supports_16bit_norm =
            ok &&
            d3d11_format_support_has(support, .TEXTURE2D) &&
            d3d11_format_support_has(support, .SHADER_SAMPLE)
    }
    {
        info := d3d11.FEATURE_DATA_FORMAT_SUPPORT {
            InFormat = .NV12,
        }
        if win32.SUCCEEDED(device->CheckFeatureSupport(.FORMAT_SUPPORT, &info, size_of(info))) {
            out.caps.supports_nv12 =
                d3d11_format_support_has(info.OutFormatSupport, .TEXTURE2D) &&
                d3d11_format_support_has(info.OutFormatSupport, .SHADER_LOAD)
        }
    }
    {
        support, ok := d3d11_adapter_check_format_support(device, .BC1_UNORM)
        out.caps.supports_bc =
            ok &&
            d3d11_format_support_has(support, .TEXTURE2D) &&
            d3d11_format_support_has(support, .SHADER_SAMPLE)
    }
}

@(private = "file")
d3d11_adapter_fill_limits :: proc(out: ^D3D11_Adapter_Impl) {
    caps := out.caps

    max_uniform_buffers_per_stage: u32 = d3d11.COMMONSHADER_CONSTANT_BUFFER_API_SLOT_COUNT - 1 // reserve CBV slot 13 for immediates
    max_sampled_textures: u32 = d3d11.COMMONSHADER_INPUT_RESOURCE_SLOT_COUNT
    max_samplers: u32 = d3d11.COMMONSHADER_SAMPLER_SLOT_COUNT

    max_uav_per_stage: u32
    if caps.max_feature_level >= ._11_1 {
        max_uav_per_stage = D3D11_MAX_UAV_SLOTS / 2
    } else {
        max_uav_per_stage = d3d11.PS_CS_UAV_REGISTER_COUNT
    }
    max_storage_textures: u32 = max_uav_per_stage / 2
    max_storage_buffers: u32 = max_uav_per_stage / 2
    max_vertex_buffers: u32 = MAX_VERTEX_BUFFERS

    out.limits = Limits {
        max_texture_dimension_1d                            = d3d11.REQ_TEXTURE1D_U_DIMENSION,
        max_texture_dimension_2d                            = d3d11.REQ_TEXTURE2D_U_OR_V_DIMENSION,
        max_texture_dimension_3d                            = d3d11.REQ_TEXTURE3D_U_V_OR_W_DIMENSION,
        max_texture_array_layers                            = d3d11.REQ_TEXTURE2D_ARRAY_AXIS_DIMENSION,
        max_bind_groups                                     = MAX_BIND_GROUPS,
        max_bind_groups_plus_vertex_buffers                 = MAX_BIND_GROUPS + max_vertex_buffers,
        max_bindings_per_bind_group                         = MAX_BINDINGS_PER_BIND_GROUP,
        max_dynamic_uniform_buffers_per_pipeline_layout     = max_uniform_buffers_per_stage,
        max_dynamic_storage_buffers_per_pipeline_layout     = max_storage_buffers,
        max_sampled_textures_per_shader_stage               = max_sampled_textures,
        max_samplers_per_shader_stage                       = max_samplers,
        max_storage_buffers_per_shader_stage                = max_storage_buffers,
        max_storage_textures_per_shader_stage               = max_storage_textures,
        max_uniform_buffers_per_shader_stage                = max_uniform_buffers_per_stage,
        max_uniform_buffer_binding_size                     = u64(
            d3d11.REQ_CONSTANT_BUFFER_ELEMENT_COUNT,
        ) * 16,
        max_storage_buffer_binding_size                     = 2 << 30,
        min_uniform_buffer_offset_alignment                 = 256,
        min_storage_buffer_offset_alignment                 = 32,
        max_vertex_buffers                                  = max_vertex_buffers,
        max_buffer_size                                     = 2 << 30,
        max_vertex_attributes                               = d3d11.IA_VERTEX_INPUT_RESOURCE_SLOT_COUNT - 2,
        max_vertex_buffer_array_stride                      = d3d11.SO_BUFFER_MAX_STRIDE_IN_BYTES,
        max_inter_stage_shader_variables                    = d3d11.PS_INPUT_REGISTER_COUNT - 2,
        max_color_attachments                               = d3d11.SIMULTANEOUS_RENDER_TARGET_COUNT,
        max_color_attachment_bytes_per_sample               = d3d11.SIMULTANEOUS_RENDER_TARGET_COUNT * 16,
        max_compute_workgroup_storage_size                  = 32768,
        max_compute_invocations_per_workgroup               = d3d11.CS_THREAD_GROUP_MAX_THREADS_PER_GROUP,
        max_compute_workgroup_size_x                        = d3d11.CS_THREAD_GROUP_MAX_X,
        max_compute_workgroup_size_y                        = d3d11.CS_THREAD_GROUP_MAX_Y,
        max_compute_workgroup_size_z                        = d3d11.CS_THREAD_GROUP_MAX_Z,
        max_compute_workgroups_per_dimension                = d3d11.CS_DISPATCH_MAX_THREAD_GROUPS_PER_DIMENSION,
        max_immediate_size                                  = MAX_IMMEDIATE_DATA_BYTES,
        max_non_sampler_bindings                            = 1_000_000,
        max_binding_array_elements_per_shader_stage         = 0,
        max_binding_array_sampler_elements_per_shader_stage = 0,
        max_multiview_view_count                            = 0,
    }

    // Fill the copy and bounds-check alignments used by validation.
    out.alignments = Alignments {
        buffer_copy_offset             = 4,
        buffer_copy_pitch              = COPY_BYTES_PER_ROW_ALIGNMENT,
        uniform_bounds_check_alignment = 256,
    }
}

/*
Populates and sorts the adapter's supported WebGPU feature list.

Inputs:

- `out`: Adapter implementation whose `features` list is appended to and
  sorted.

Note:

- Appends baseline D3D11 features, skips `Primitive_Index` on Intel adapters,
  and adds optional features from the probed capability bits.
- Storage features require feature level 11.1 or later.
- Private file helper.
*/
@(private = "file")
d3d11_adapter_fill_features :: proc(out: ^D3D11_Adapter_Impl) {
    caps := out.caps

    // Baseline features always available on the D3D11 backend.
    append(&out.features, Feature_Name.Depth_Clip_Control)
    append(&out.features, Feature_Name.Float32_Blendable)
    append(&out.features, Feature_Name.Clip_Distances)
    append(&out.features, Feature_Name.Dual_Source_Blending)
    append(&out.features, Feature_Name.Texture_Formats_Tier1)
    if out.desc.VendorId != 0x8086 {
        // Primitive-index is disabled on Intel D3D11 adapters.
        append(&out.features, Feature_Name.Primitive_Index)
    }
    append(&out.features, Feature_Name.Indirect_First_Instance)
    append(&out.features, Feature_Name.Multi_Draw_Indirect_Count)
    append(&out.features, Feature_Name.Pipeline_Statistics_Query)
    append(&out.features, Feature_Name.Polygon_Mode_Line)
    append(&out.features, Feature_Name.Timestamp_Query)
    append(&out.features, Feature_Name.Timestamp_Query_Inside_Encoders)
    append(&out.features, Feature_Name.Timestamp_Query_Inside_Passes)
    append(&out.features, Feature_Name.Clear_Texture)
    append(&out.features, Feature_Name.Float32_Filterable)
    append(&out.features, Feature_Name.Texture_Adapter_Specific_Format_Features)
    append(&out.features, Feature_Name.Depth32_Float_Stencil8)
    append(&out.features, Feature_Name.Address_Mode_Clamp_To_Border)
    append(&out.features, Feature_Name.Mappable_Primary_Buffers)
    append(&out.features, Feature_Name.Immediates)
    append(&out.features, Feature_Name.External_Texture)

    // Optional features follow the probed capability bits.
    if caps.supports_bgra8_storage {
        append(&out.features, Feature_Name.BGRA8_Unorm_Storage)
    }
    if caps.supports_conservative_raster {
        append(&out.features, Feature_Name.Conservative_Rasterization)
    }
    if caps.supports_p010 {
        append(&out.features, Feature_Name.Texture_Format_P010)
    }
    if caps.supports_f64 {
        append(&out.features, Feature_Name.Shader_F64)
    }
    if caps.supports_rg11b10_renderable {
        append(&out.features, Feature_Name.RG11B10_Ufloat_Renderable)
    }
    if caps.supports_16bit_norm {
        append(&out.features, Feature_Name.Texture_Format_16Bit_Norm)
    }
    if caps.supports_nv12 {
        append(&out.features, Feature_Name.Texture_Format_Nv12)
    }
    if caps.supports_bc {
        append(&out.features, Feature_Name.Texture_Compression_BC)
        append(&out.features, Feature_Name.Texture_Compression_BC_Sliced_3D)
    }
    if caps.max_feature_level >= ._11_1 {
        append(&out.features, Feature_Name.Vertex_Writable_Storage)
    }

    // Keep the list sorted for binary-search feature queries.
    slice.sort(out.features[:])
}

/*
Fills the downlevel feature set supported by the D3D11 adapter.

Inputs:

- `out`: Adapter implementation whose `dl_features` set is replaced.

Note:

- Adds vertex storage at feature level 11.1 and WebGPU texture-format support
  when BC formats are available.
- Private file helper.
*/
@(private = "file")
d3d11_adapter_fill_dl_features :: proc(out: ^D3D11_Adapter_Impl) {
    // Baseline downlevel features shared with the WebGPU model.
    out.dl_features = {
        .Compute_Shaders,
        .Base_Vertex,
        .Non_Power_Of_Two_Mipmapped_Textures,
        .Comparison_Samplers,
        .Fragment_Storage,
        .Depth_Texture_And_Buffer_Copies,
        .Buffer_Bindings_Not_16_Byte_Aligned,
        .Indirect_Execution,
        .View_Formats,
        .Unrestricted_Index_Buffer,
        .Full_Draw_Index_Uint32,
        .Depth_Bias_Clamp,
        .Independent_Blend,
        .Anisotropic_Filtering,
        .Cube_Array_Textures,
        .Surface_View_Formats,
        .Read_Only_Depth_Stencil,
        .Texture_Compression,
    }
    // Feature-level and format-dependent downlevel additions.
    if out.caps.max_feature_level >= ._11_1 {
        out.dl_features |= {.Vertex_Storage}
    }
    if out.caps.supports_bc {
        out.dl_features |= {.Webgpu_Texture_Format_Support}
    }
}

@(require_results)
d3d11_create_adapter :: proc(
    dxgi_adapter1: ^dxgi.IAdapter1,
    instance: ^D3D11_Instance_Impl,
    loc := #caller_location,
) -> (
    out: D3D11_Adapter_Impl,
    ok: bool,
) {
    dxgi_adapter2: ^dxgi.IAdapter2
    if !d3d_check_ok(
        dxgi_adapter1->QueryInterface(dxgi.IAdapter2_UUID, cast(^rawptr)&dxgi_adapter2),
        "D3D11: failed to query IDXGIAdapter2",
        loc,
    ) {
        return out, false
    }
    defer if !ok {
        dxgi_adapter2->Release()
    }

    desc: dxgi.ADAPTER_DESC2
    if !d3d_check_ok(
        dxgi_adapter2->GetDesc2(&desc),
        "D3D11: failed to query adapter description",
        loc,
    ) {
        return out, false
    }

    // Query adapter4 for fence support flags when available.
    fence_flags: dxgi.ADAPTER_FLAGS3
    adapter4: ^dxgi.IAdapter4
    if win32.SUCCEEDED(
           dxgi_adapter2->QueryInterface(dxgi.IAdapter4_UUID, cast(^rawptr)&adapter4),
       ) &&
       adapter4 != nil {
        defer adapter4->Release()
        desc3: dxgi.ADAPTER_DESC3
        if win32.SUCCEEDED(adapter4->GetDesc3(&desc3)) {
            fence_flags = desc3.Flags
        }
    }

    name_buf: [256]u8
    name := win32.utf16_to_utf8_buf(name_buf[:], desc.Description[:])
    // WARP identifies the Microsoft Basic Render Driver software adapter.
    is_warp := strings.contains(name, "Microsoft Basic Render Driver")

    // Extract the UMD driver version components when available.
    driver_version: [4]u16
    umd_version: win32.LARGE_INTEGER
    if hr := dxgi_adapter1->CheckInterfaceSupport(dxgi.IDevice_UUID, &umd_version);
       hr == win32.S_OK {
        driver_version = {
            u16(umd_version >> 48),
            u16(umd_version >> 32),
            u16(umd_version >> 16),
            u16(umd_version),
        }
    }

    feature_levels := [2]d3d11.FEATURE_LEVEL{d3d11.FEATURE_LEVEL._11_1, ._11_0}
    flags: d3d11.CREATE_DEVICE_FLAGS = {.BGRA_SUPPORT}
    if .Debug in instance.flags || .Validation in instance.flags {
        flags |= {.DEBUG}
    }

    device: ^d3d11.IDevice
    ctx: ^d3d11.IDeviceContext
    level: d3d11.FEATURE_LEVEL
    hr := d3d11.CreateDevice(
        cast(^dxgi.IAdapter)dxgi_adapter2,
        .UNKNOWN,
        nil,
        flags,
        raw_data(feature_levels[:]),
        u32(len(feature_levels)),
        d3d11.SDK_VERSION,
        &device,
        &level,
        &ctx,
    )
    if win32.FAILED(hr) && .DEBUG in flags {
        // Debug layer might not be installed; retry without it.
        flags &= ~{.DEBUG}
        hr = d3d11.CreateDevice(
            cast(^dxgi.IAdapter)dxgi_adapter2,
            .UNKNOWN,
            nil,
            flags,
            raw_data(feature_levels[:]),
            u32(len(feature_levels)),
            d3d11.SDK_VERSION,
            &device,
            &level,
            &ctx,
        )
    }
    if !d3d_check_ok(hr, "D3D11: D3D11CreateDevice failed", loc) {
        return out, false
    }
    if ctx != nil {
        ctx->Release()
    }
    defer if !ok {
        if device != nil {
            device->Release()
        }
    }

    if level < ._11_0 {
        log.warnf("D3D11 [%s]: unsupported feature level %v", name, level)
        return out, false
    }

    out.allocator = instance.allocator
    out.instance = Instance(instance)
    out.label = ""
    out.dxgi_adapter = dxgi_adapter2
    out.probe_device = device
    out.desc = desc
    out.driver_version = driver_version
    out.is_warp = is_warp

    out.caps.dedicated_video_memory = u64(desc.DedicatedVideoMemory)
    out.caps.shared_system_memory = u64(desc.SharedSystemMemory)
    out.caps.max_feature_level = level
    out.caps.supports_monitored_fence = .SUPPORT_MONITORED_FENCES in fence_flags
    out.caps.supports_non_monitored_fence = .SUPPORT_NON_MONITORED_FENCES in fence_flags

    // Probe optional capabilities and enforce the one required option.
    d3d11_adapter_probe_caps(&out, loc)
    if !out.caps.supports_constant_buffer_offsetting {
        log.errorf("D3D11 [%s]: ConstantBufferOffsetting is required", name)
        return out, false
    }

    if .SOFTWARE in desc.Flags {
        out.adapter_type = .Cpu
    } else {
        out.adapter_type = .Integrated_Gpu if out.caps.is_uma else .Discrete_Gpu
    }

    d3d11_adapter_fill_limits(&out)
    d3d11_adapter_fill_features(&out)
    d3d11_adapter_fill_dl_features(&out)

    return out, true
}

/*
Releases the DXGI adapter and probe device owned by a D3D11 adapter.

Inputs:

- `impl`: Adapter implementation to tear down.

Note:

- Both references are nil-checked and cleared, so repeated calls are safe.
*/
d3d11_adapter_uninit :: proc(impl: ^D3D11_Adapter_Impl, loc := #caller_location) {
    // Drop the probe device, then the retained DXGI adapter.
    if impl.probe_device != nil {
        impl.probe_device->Release()
        impl.probe_device = nil
    }
    if impl.dxgi_adapter != nil {
        impl.dxgi_adapter->Release()
        impl.dxgi_adapter = nil
    }
}

/*
Returns the sorted feature list supported by the adapter.

Inputs:

- `adapter`: Adapter whose features are queried.

Returns:

- The adapter's sorted feature slice, owned by the adapter.
*/
@(require_results)
d3d11_adapter_get_features :: proc(adapter: Adapter, loc := #caller_location) -> Features {
    impl := d3d11_adapter_get_impl(adapter, loc)
    return impl.features
}

/*
Returns adapter information with caller-owned strings allocated from `allocator`.

Inputs:

- `adapter`: Adapter whose information is queried.
- `allocator`: Allocator used for the returned name and driver strings.

Returns:

- An `Adapter_Info` describing the DXGI adapter.

Note:

- Release the strings with `adapter_info_free_members` using the same allocator.
- Vulkan-style fields not exposed by D3D11 are left empty; subgroup sizes use
  the default values.
*/
@(require_results)
d3d11_adapter_get_info :: proc(
    adapter: Adapter,
    allocator := context.allocator,
    loc := #caller_location,
) -> Adapter_Info {
    impl := d3d11_adapter_get_impl(adapter, loc)

    // Convert the UTF-16 adapter name and build caller-owned info strings.
    buf: [256]u8
    name := win32.utf16_to_utf8_buf(buf[:], impl.desc.Description[:])

    info: Adapter_Info
    info.name = strings.clone(name, allocator)
    info.vendor = impl.desc.VendorId
    info.device = impl.desc.DeviceId
    info.device_type = impl.adapter_type
    info.device_pci_bus_id = ""
    info.driver = fmt.aprintf(
        "%d.%d.%d.%d",
        impl.driver_version.x,
        impl.driver_version.y,
        impl.driver_version.z,
        impl.driver_version.w,
        allocator = allocator,
    )
    info.driver_info = ""
    info.backend = .D3D11
    info.subgroup_min_size = DEFAULT_SUBGROUP_MIN_SIZE
    info.subgroup_max_size = DEFAULT_SUBGROUP_MAX_SIZE

    return info
}

/*
Frees the caller-owned strings inside an `Adapter_Info`.

Inputs:

- `adapter_info`: Information returned by `d3d11_adapter_get_info`.
- `allocator`: Allocator that created the strings.

Note:

- Empty strings are skipped, so partially populated info values are safe.
*/
d3d11_adapter_info_free_members :: proc(
    adapter_info: Adapter_Info,
    allocator := context.allocator,
    loc := #caller_location,
) {
    // Free each non-empty string with the allocator that created it.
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
d3d11_adapter_get_limits :: proc(adapter: Adapter, loc := #caller_location) -> Limits {
    impl := d3d11_adapter_get_impl(adapter, loc)
    return impl.limits
}

/*
Reports whether the adapter supports `feature`.

Inputs:

- `adapter`: Adapter whose feature list is searched.
- `feature`: Feature to look for.

Returns:

- `true` when `feature` is in the adapter's sorted feature list; `false`
  otherwise.

Note:

- The feature list is sorted, so the lookup is a binary search.
*/
@(require_results)
d3d11_adapter_has_feature :: proc(
    adapter: Adapter,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    impl := d3d11_adapter_get_impl(adapter, loc)
    // The feature list is sorted at creation, so use a binary search.
    _, found := slice.binary_search(impl.features[:], feature)
    return found
}

/*
Creates a D3D11 device from the adapter.

Inputs:

- `adapter`: Adapter that will own the new device.
- `descriptor`: Device descriptor forwarded to D3D11 device creation.

Returns:

- The new `Device` handle, or `{}` when creation fails.
*/
@(require_results)
d3d11_adapter_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    // Forward device creation to the D3D11 backend implementation.
    return d3d11_create_device(adapter, descriptor, loc)
}

/*
Returns the adapter's debug label.

Inputs:

- `adapter`: Adapter whose label is queried.

Returns:

- The stored label string.
*/
d3d11_adapter_get_label :: proc(adapter: Adapter, loc := #caller_location) -> string {
    impl := d3d11_adapter_get_impl(adapter, loc)
    return impl.label
}

/*
Replaces the adapter's debug label.

Inputs:

- `adapter`: Adapter whose label is replaced.
- `label`: New label; an empty string clears the stored label.

Note:

- The old label is freed and the new value cloned with the adapter's allocator.
*/
d3d11_adapter_set_label :: proc(adapter: Adapter, label: string, loc := #caller_location) {
    impl := d3d11_adapter_get_impl(adapter, loc)
    context.allocator = impl.allocator
    // Free the old label, then clone the replacement when non-empty.
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    impl.label = ""
    if label != "" {
        impl.label = strings.clone(label, impl.allocator)
    }
}

d3d11_adapter_add_ref :: proc(adapter: Adapter, loc := #caller_location) {
    impl := d3d11_adapter_get_impl(adapter, loc)
    add_ref(impl, loc)
}

d3d11_adapter_release :: proc(adapter: Adapter, loc := #caller_location) {
    impl := d3d11_adapter_get_impl(adapter, loc)
    if release_ref(impl, loc) {
        context.allocator = impl.allocator

        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        d3d11_adapter_uninit(impl, loc)
        d3d11_instance_release(impl.instance, loc)

        free(impl, impl.allocator)
    }
}

@(require_results)
d3d11_adapter_texture_format_capabilities :: proc(
    adapter: Adapter,
    format: Texture_Format,
    loc := #caller_location,
) -> (
    caps: Texture_Format_Capabilities,
) {
    assert(format != .Undefined, "Invalid texture format", loc)

    impl := d3d11_adapter_get_impl(adapter, loc)
    device := impl.probe_device

    // Convert to the DXGI format; unknown mappings have no capabilities.
    dxgi_format := d3d11_conv_to_dxgi_format(format, loc)
    if dxgi_format == .UNKNOWN {
        return {}
    }

    // Probe SRV/UAV support using the view format appropriate for the aspects.
    srv_uav_format: dxgi.FORMAT
    if texture_format_is_combined_depth_stencil_format(format, loc) {
        srv_uav_format = d3d11_conv_format_for_srv_uav(format, {.Depth}, loc)
    } else {
        srv_uav_format = d3d11_conv_format_for_srv_uav(
            format,
            texture_format_aspects_from(format),
            loc,
        )
    }

    // Base format support is required; SRV/UAV support may use another format.
    support, ok := d3d11_adapter_check_format_support(device, dxgi_format)
    if !ok {
        return {}
    }

    support_srv_uav := support
    if srv_uav_format != dxgi_format {
        support_srv_uav, _ = d3d11_adapter_check_format_support(device, srv_uav_format)
    }

    // Query extended format support for typed UAV storage and atomics.
    out_support2: u32
    if srv_uav_format != .UNKNOWN {
        info := d3d11.FEATURE_DATA_FORMAT_SUPPORT2 {
            InFormat = srv_uav_format,
        }
        if win32.SUCCEEDED(device->CheckFeatureSupport(.FORMAT_SUPPORT2, &info, size_of(info))) {
            out_support2 = info.OutFormatSupport2
        }
    }

    // Every supported D3D11 format can copy; derive the remaining flags.
    caps |= {.Copy_Src, .Copy_Dst}

    is_texture :=
        d3d11_format_support_has(support, .TEXTURE1D) ||
        d3d11_format_support_has(support, .TEXTURE2D) ||
        d3d11_format_support_has(support, .TEXTURE3D) ||
        d3d11_format_support_has(support, .TEXTURECUBE)

    if is_texture && d3d11_format_support_has(support_srv_uav, .SHADER_LOAD) {
        caps |= {.Sampled}
    }
    if d3d11_format_support_has(support_srv_uav, .SHADER_SAMPLE) {
        caps |= {.Sampled_Linear}
    }
    if d3d11_format_support_has(support, .RENDER_TARGET) {
        caps |= {.Color_Attachment}
    }
    if d3d11_format_support_has(support, .BLENDABLE) {
        caps |= {.Color_Attachment_Blend}
    }
    if d3d11_format_support_has(support, .DEPTH_STENCIL) {
        caps |= {.Depth_Stencil_Attachment}
    }

    storage_read_only := d3d11_format_support2_has(out_support2, .UAV_TYPED_LOAD)
    storage_write_only := d3d11_format_support2_has(out_support2, .UAV_TYPED_STORE)
    if storage_read_only {
        caps |= {.Storage_Read_Only}
    }
    if storage_write_only {
        caps |= {.Storage_Write_Only}
    }
    if storage_read_only && storage_write_only {
        caps |= {.Storage_Read_Write}
    }
    if d3d11_format_support2_has(out_support2, .UAV_ATOMIC_UNSIGNED_MIN_OR_MAX) {
        caps |= {.Storage_Atomic}
    }

    // A missing MSAA load or target support disables all MSAA counts below.
    no_msaa_load :=
        .Sampled in caps && !d3d11_format_support_has(support_srv_uav, .MULTISAMPLE_LOAD)
    no_msaa_target :=
        (d3d11_format_support_has(support, .RENDER_TARGET) ||
            d3d11_format_support_has(support, .DEPTH_STENCIL)) &&
        !d3d11_format_support_has(support, .MULTISAMPLE_RENDERTARGET)

    if d3d11_format_support_has(support, .MULTISAMPLE_RESOLVE) {
        caps |= {.Multisample_Resolve}
    }

    // Probe each fixed MSAA count; a zero quality-level count means unsupported.
    check_samples :: proc(
        device: ^d3d11.IDevice,
        dxgi_format: dxgi.FORMAT,
        sample_count: u32,
        flag: Texture_Format_Capabilities_Flags,
        no_msaa_load, no_msaa_target: bool,
        caps: ^Texture_Format_Capabilities,
    ) {
        quality_levels: u32
        hr := device->CheckMultisampleQualityLevels(dxgi_format, sample_count, &quality_levels)
        if win32.SUCCEEDED(hr) && quality_levels != 0 && !no_msaa_load && !no_msaa_target {
            caps^ |= {flag}
        }
    }

    check_samples(device, dxgi_format, 2, .Multisample_X2, no_msaa_load, no_msaa_target, &caps)
    check_samples(device, dxgi_format, 4, .Multisample_X4, no_msaa_load, no_msaa_target, &caps)
    check_samples(device, dxgi_format, 8, .Multisample_X8, no_msaa_load, no_msaa_target, &caps)
    check_samples(device, dxgi_format, 16, .Multisample_X16, no_msaa_load, no_msaa_target, &caps)

    return
}
