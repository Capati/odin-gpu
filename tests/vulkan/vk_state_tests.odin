#+build !js
package vulkan_tests

// Core
import "core:slice"
import "core:testing"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"
import gpu_allocator "../../gpu/allocator"

// Vulkan resource-state mapping tests: image layouts and stage/access masks.

@(private = "file")
test_queue_flags :: proc() -> vk.QueueFlags {
    return {.GRAPHICS, .COMPUTE}
}

@(test)
test_vk_result_failure_classification :: proc(t: ^testing.T) {
    testing.expect_value(t, gpu.vk_result_to_error(.SUCCESS), gpu.Error_Type.No_Error)
    testing.expect_value(
        t,
        gpu.vk_result_to_error(.ERROR_OUT_OF_HOST_MEMORY),
        gpu.Error_Type.Out_Of_Memory,
    )
    testing.expect_value(
        t,
        gpu.vk_result_to_error(.ERROR_OUT_OF_DEVICE_MEMORY),
        gpu.Error_Type.Out_Of_Memory,
    )
    testing.expect_value(
        t,
        gpu.vk_result_to_error(.ERROR_VALIDATION_FAILED),
        gpu.Error_Type.Validation,
    )
    testing.expect_value(
        t,
        gpu.vk_result_to_error(.ERROR_INITIALIZATION_FAILED),
        gpu.Error_Type.Internal,
    )
    testing.expect_value(t, gpu.vk_result_to_error(.ERROR_UNKNOWN), gpu.Error_Type.Internal)

    testing.expectf(
        t,
        gpu.vk_result_failure_message("vkCreateComputePipelines", .ERROR_INITIALIZATION_FAILED) ==
        "vkCreateComputePipelines failed: ERROR_INITIALIZATION_FAILED",
        "unexpected pipeline failure message",
    )
    testing.expectf(
        t,
        gpu.vk_result_failure_message("vkCreateGraphicsPipelines", .ERROR_UNKNOWN) ==
        "vkCreateGraphicsPipelines failed: ERROR_UNKNOWN",
        "unexpected graphics pipeline failure message",
    )
}

@(private = "file")
expect_workarounds :: proc(
    t: ^testing.T,
    vendor_id, device_id, api_version: u32,
    driver_id: vk.DriverId,
    have_driver: bool,
    expected: gpu.VK_Workarounds,
    what: string,
) {
    properties := vk.PhysicalDeviceProperties {
        vendorID   = vendor_id,
        deviceID   = device_id,
        apiVersion = api_version,
    }
    driver_props: Maybe(vk.PhysicalDeviceDriverPropertiesKHR)
    if have_driver {
        driver_props = vk.PhysicalDeviceDriverPropertiesKHR {
            driverID = driver_id,
        }
    }
    actual := gpu.vk_workarounds_for(&properties, api_version, driver_props)
    testing.expectf(t, actual == expected, "%s: expected %v, got %v", what, expected, actual)
}

@(test)
test_vk_workarounds_prediction :: proc(t: ^testing.T) {
    qualcomm_base := gpu.VK_Workarounds {
        .Qualcomm_Bounds_Check_Buffer_Accesses,
        .Qualcomm_Avoid_Int8_Vectors,
        .Qualcomm_Resolve_With_Command,
        .Qualcomm_Dedicated_Rg8_Images,
        .Qualcomm_Clear_Buffers_With_Copies,
    }
    when ODIN_OS == .Windows {
        qualcomm_base += {.Qualcomm_Poll_Timed_Semaphore_Waits}
    }

    adreno5xx := qualcomm_base + gpu.VK_Workarounds {
                .Adreno5xx_Nonempty_Descriptor_Set_Layout,
                .Adreno5xx_Split_Depth_Stencil_Clear,
                .Adreno5xx_Sampled_Stencil_Transfer_Src,
                .Adreno5xx_Buffer_Sizes_In_Push_Constants,
                .Adreno5xx_Force_Num_Workgroups,
            }
    expect_workarounds(
        t,
        gpu.VENDOR_QUALCOMM,
        0x0501_0000,
        vk.API_VERSION_1_1,
        .QUALCOMM_PROPRIETARY,
        true,
        adreno5xx,
        "Adreno 5xx",
    )
    expect_workarounds(
        t,
        gpu.VENDOR_QUALCOMM,
        0x0601_0000,
        vk.API_VERSION_1_1,
        .QUALCOMM_PROPRIETARY,
        true,
        qualcomm_base,
        "Adreno 6xx",
    )
    // Mesa's Turnip driver shares the Qualcomm PCI vendor ID but does not get
    // the proprietary-driver workarounds; the layout workaround is keyed by
    // vendor ID and device range upstream.
    expect_workarounds(
        t,
        gpu.VENDOR_QUALCOMM,
        0x0501_0000,
        vk.API_VERSION_1_1,
        .MESA_TURNIP,
        true,
        gpu.VK_Workarounds{.Adreno5xx_Nonempty_Descriptor_Set_Layout},
        "Qualcomm vendor with Turnip",
    )
    expect_workarounds(
        t,
        gpu.VENDOR_QUALCOMM,
        0x0501_0000,
        vk.API_VERSION_1_1,
        .QUALCOMM_PROPRIETARY,
        false,
        gpu.VK_Workarounds{.Adreno5xx_Nonempty_Descriptor_Set_Layout},
        "Adreno 5xx without driver properties",
    )
    expect_workarounds(
        t,
        gpu.VENDOR_NVIDIA,
        0x2204,
        vk.API_VERSION_1_3,
        .NVIDIA_PROPRIETARY,
        true,
        gpu.VK_Workarounds{.Nvidia_Fill_Buffer_Aligned_Offset_16},
        "NVIDIA",
    )
    expect_workarounds(
        t,
        gpu.VENDOR_INTEL,
        0x56A0,
        vk.API_VERSION_1_3,
        .INTEL_PROPRIETARY_WINDOWS,
        true,
        gpu.VK_Workarounds{},
        "Intel proprietary",
    )
    expect_workarounds(
        t,
        gpu.VENDOR_INTEL,
        0x56A0,
        vk.API_VERSION_1_3,
        .INTEL_OPEN_SOURCE_MESA,
        true,
        gpu.VK_Workarounds{.Mesa_Intel_F16_Saturate},
        "Mesa Intel",
    )
    expect_workarounds(
        t,
        gpu.VENDOR_INTEL,
        0x56A0,
        vk.API_VERSION_1_0,
        .INTEL_OPEN_SOURCE_MESA,
        true,
        gpu.VK_Workarounds{},
        "Mesa Intel without f16 API",
    )
    expect_workarounds(
        t,
        gpu.VENDOR_MESA,
        0,
        vk.API_VERSION_1_3,
        .MESA_LLVMPIPE,
        true,
        gpu.VK_Workarounds{},
        "Mesa llvmpipe",
    )

    no_driver: Maybe(vk.PhysicalDeviceDriverPropertiesKHR)
    testing.expect_value(
        t,
        gpu.vk_workarounds_for(nil, vk.API_VERSION_1_3, no_driver),
        gpu.VK_Workarounds{},
    )
}

@(test)
test_vk_host_only_memory_types_prediction :: proc(t: ^testing.T) {
    known := vk.MemoryPropertyFlags {
        .DEVICE_LOCAL,
        .HOST_VISIBLE,
        .HOST_COHERENT,
        .HOST_CACHED,
        .LAZILY_ALLOCATED,
    }
    properties := vk.PhysicalDeviceMemoryProperties {
        memoryTypeCount = 7,
    }
    properties.memoryTypes[0].propertyFlags = {}
    properties.memoryTypes[1].propertyFlags = {.DEVICE_LOCAL}
    properties.memoryTypes[2].propertyFlags = {.HOST_VISIBLE}
    properties.memoryTypes[3].propertyFlags = {.HOST_VISIBLE, .HOST_COHERENT}
    properties.memoryTypes[4].propertyFlags = {.HOST_VISIBLE, .HOST_COHERENT, .HOST_CACHED}
    properties.memoryTypes[5].propertyFlags = {
        .DEVICE_LOCAL,
        .HOST_VISIBLE,
        .HOST_COHERENT,
    }
    properties.memoryTypes[6].propertyFlags = {
        .HOST_VISIBLE,
        .HOST_COHERENT,
        .PROTECTED,
    }
    testing.expect_value(
        t,
        gpu.vk_compute_host_only_memory_types(&properties, known),
        (u32(1) << 3) | (u32(1) << 4),
    )

    // Unified memory: every host-visible type is also DEVICE_LOCAL.
    unified := vk.PhysicalDeviceMemoryProperties {
        memoryTypeCount = 3,
    }
    unified.memoryTypes[0].propertyFlags = {.DEVICE_LOCAL}
    unified.memoryTypes[1].propertyFlags = {
        .DEVICE_LOCAL,
        .HOST_VISIBLE,
        .HOST_COHERENT,
    }
    unified.memoryTypes[2].propertyFlags = {
        .DEVICE_LOCAL,
        .HOST_VISIBLE,
        .HOST_COHERENT,
        .HOST_CACHED,
    }
    testing.expect_value(t, gpu.vk_compute_host_only_memory_types(&unified, known), u32(0))
    testing.expect_value(t, gpu.vk_compute_host_only_memory_types(nil, known), u32(0))
}

@(private = "file")
expect_buffer_memory_selection :: proc(
    t: ^testing.T,
    usage: gpu.Buffer_Uses,
    raw_bits, valid_bits, host_only_bits: u32,
    expected_location: gpu_allocator.Memory_Location,
    expected_primary, expected_fallback: u32,
    expected_has_fallback: bool,
    what: string,
) {
    actual := gpu.vk_buffer_memory_selection(usage, raw_bits, valid_bits, host_only_bits)
    testing.expectf(
        t,
        actual.location == expected_location &&
        actual.primary_bits == expected_primary &&
        actual.fallback_bits == expected_fallback &&
        actual.has_fallback == expected_has_fallback,
        "%s: got location=%v primary=%d fallback=%d has_fallback=%v",
        what,
        actual.location,
        actual.primary_bits,
        actual.fallback_bits,
        actual.has_fallback,
    )
}

@(test)
test_vk_buffer_memory_selection :: proc(t: ^testing.T) {
    valid := u32(0b11_1111)
    host_only := (u32(1) << 3) | (u32(1) << 4)

    expect_buffer_memory_selection(
        t,
        gpu.BUFFER_USES_MAP_WRITE | gpu.BUFFER_USES_COPY_SRC,
        valid,
        valid,
        host_only,
        .Cpu_To_Gpu,
        host_only,
        valid,
        true,
        "staging Map_Write|Copy_Src",
    )
    expect_buffer_memory_selection(
        t,
        gpu.BUFFER_USES_MAP_WRITE,
        valid,
        valid,
        host_only,
        .Cpu_To_Gpu,
        host_only,
        valid,
        true,
        "staging Map_Write only",
    )
    expect_buffer_memory_selection(
        t,
        gpu.BUFFER_USES_MAP_WRITE | gpu.BUFFER_USES_UNIFORM,
        valid,
        valid,
        host_only,
        .Cpu_To_Gpu,
        valid,
        0,
        false,
        "mappable primary with uniform usage",
    )
    expect_buffer_memory_selection(
        t,
        gpu.BUFFER_USES_MAP_WRITE | gpu.BUFFER_USES_COPY_SRC | gpu.BUFFER_USES_VERTEX,
        valid,
        valid,
        host_only,
        .Cpu_To_Gpu,
        valid,
        0,
        false,
        "mappable primary with vertex usage",
    )
    expect_buffer_memory_selection(
        t,
        gpu.BUFFER_USES_MAP_READ | gpu.BUFFER_USES_COPY_DST,
        valid,
        valid,
        host_only,
        .Gpu_To_Cpu,
        valid,
        0,
        false,
        "readback Map_Read|Copy_Dst",
    )
    expect_buffer_memory_selection(
        t,
        gpu.BUFFER_USES_MAP_READ | gpu.BUFFER_USES_MAP_WRITE,
        valid,
        valid,
        host_only,
        .Gpu_To_Cpu,
        valid,
        0,
        false,
        "Map_Read|Map_Write",
    )
    expect_buffer_memory_selection(
        t,
        gpu.BUFFER_USES_VERTEX | gpu.BUFFER_USES_COPY_DST,
        valid,
        valid,
        host_only,
        .Gpu_Only,
        valid,
        0,
        false,
        "GPU-only",
    )
    expect_buffer_memory_selection(
        t,
        gpu.BUFFER_USES_MAP_WRITE | gpu.BUFFER_USES_COPY_SRC,
        0b111,
        0b111,
        0,
        .Cpu_To_Gpu,
        0b111,
        0,
        false,
        "unified memory staging",
    )
}

@(test)
test_vk_surface_configure_result_mapping :: proc(t: ^testing.T) {
    Row :: struct {
        result:  vk.Result,
        failure: gpu.VK_Surface_Configure_Failure,
        status:  gpu.Surface_Get_Current_Texture_Status,
    }
    rows := [?]Row {
        {.SUCCESS, .None, .Success},
        {.SUBOPTIMAL_KHR, .Outdated, .Outdated},
        {.ERROR_OUT_OF_DATE_KHR, .Outdated, .Outdated},
        {.NOT_READY, .Outdated, .Outdated},
        {.ERROR_SURFACE_LOST_KHR, .Lost, .Lost},
        {.ERROR_DEVICE_LOST, .None, .Success},
        {.ERROR_OUT_OF_HOST_MEMORY, .None, .Success},
    }
    for row in rows {
        failure := gpu.vk_surface_configure_failure_for_result(row.result)
        testing.expectf(
            t,
            failure == row.failure,
            "result %v mapped to %v, want %v",
            row.result,
            failure,
            row.failure,
        )
        status := gpu.vk_surface_failed_configure_status(failure)
        testing.expectf(
            t,
            status == row.status,
            "failure %v mapped to status %v, want %v",
            failure,
            status,
            row.status,
        )
    }
}

@(test)
test_vk_surface_backend_options_mapping :: proc(t: ^testing.T) {
    testing.expect(
        t,
        gpu.surface_backend_options_is_empty({}),
        "zero surface backend options reported non-empty",
    )

    options := gpu.Surface_Backend_Options {
        vulkan = {swapchain_create_flags = {.Protected}},
    }
    testing.expect(
        t,
        !gpu.surface_backend_options_is_empty(options),
        "swapchain flag option reported empty",
    )

    options = gpu.Surface_Backend_Options {
        vulkan = {swapchain_create_chain = rawptr(uintptr(1))},
    }
    testing.expect(
        t,
        !gpu.surface_backend_options_is_empty(options),
        "swapchain chain option reported empty",
    )

    flags := gpu.Vulkan_Swapchain_Create_Flags {
        .Split_Instance_Bind_Regions,
        .Protected,
        .Mutable_Format,
        .Deferred_Memory_Allocation,
        .Present_Id_2,
        .Present_Wait_2,
        .Multisampled_Render_To_Single_Sampled,
        .Present_Timing,
    }
    vk_flags := gpu.vk_conv_to_swapchain_create_flags(flags)
    for expected in ([8]vk.SwapchainCreateFlagKHR {
            .SPLIT_INSTANCE_BIND_REGIONS,
            .PROTECTED,
            .MUTABLE_FORMAT,
            .DEFERRED_MEMORY_ALLOCATION,
            .PRESENT_ID_2,
            .PRESENT_WAIT_2,
            .MULTISAMPLED_RENDER_TO_SINGLE_SAMPLED_EXT,
            .PRESENT_TIMING_EXT,
        }) {
        testing.expectf(
            t,
            expected in vk_flags,
            "Vulkan swapchain flag %v was not mapped",
            expected,
        )
    }
    testing.expect(
        t,
        gpu.vk_conv_to_swapchain_create_flags({}) == {},
        "empty surface swapchain flags mapped to non-empty Vulkan flags",
    )

    internal := vk.BaseOutStructure{}
    user1 := vk.BaseOutStructure{}
    user2 := vk.BaseOutStructure{}
    user1.pNext = &user2
    head := gpu.vk_surface_chain_swapchain_pnext(&internal, rawptr(&user1))
    testing.expect(t, head == rawptr(&internal), "internal head was not first")
    testing.expect(t, internal.pNext == &user1, "caller chain was not linked")
    testing.expect(t, user1.pNext == &user2, "caller chain was modified")
    testing.expect(t, user2.pNext == nil, "caller chain tail was modified")

    only_caller := gpu.vk_surface_chain_swapchain_pnext(nil, rawptr(&user1))
    testing.expect(t, only_caller == rawptr(&user1), "caller-only chain head changed")
    testing.expect(t, user1.pNext == &user2, "caller-only chain was modified")
}

@(test)
test_vk_color_space_conversion :: proc(t: ^testing.T) {
    rows := [?]struct {
        color_space: gpu.Surface_Color_Space,
        expected:    vk.ColorSpaceKHR,
    } {
        {.Srgb, .SRGB_NONLINEAR},
        {.Extended_Srgb_Linear, .EXTENDED_SRGB_LINEAR_EXT},
        {.Extended_Srgb, .EXTENDED_SRGB_NONLINEAR_EXT},
        {.Display_P3, .DISPLAY_P3_NONLINEAR_EXT},
        {.Extended_Display_P3, .DISPLAY_P3_LINEAR_EXT},
        {.Bt2100_Pq, .HDR10_ST2084_EXT},
        {.Bt2100_Hlg, .HDR10_HLG_EXT},
    }
    for row in rows {
        testing.expect_value(t, gpu.vk_conv_to_color_space(row.color_space), row.expected)
        actual, ok := gpu.vk_conv_from_color_space(row.expected)
        testing.expectf(
            t,
            ok,
            "Vulkan color space %v was not recognized",
            row.expected,
        )
        testing.expect_value(t, actual, row.color_space)
    }
    _, ok := gpu.vk_conv_from_color_space(.DCI_P3_NONLINEAR_EXT)
    testing.expect(t, !ok, "unsupported Vulkan color space was accepted")
}

@(test)
test_vk_image_usage_flags_conversion :: proc(t: ^testing.T) {
    public := gpu.Texture_Usages {
        .Copy_Src,
        .Copy_Dst,
        .Texture_Binding,
        .Storage_Binding,
        .Render_Attachment,
        .Transient_Attachment,
    }
    expected_public := vk.ImageUsageFlags {
        .TRANSFER_SRC,
        .TRANSFER_DST,
        .SAMPLED,
        .STORAGE,
        .COLOR_ATTACHMENT,
        .TRANSIENT_ATTACHMENT,
    }
    testing.expect_value(
        t,
        gpu.vk_conv_to_image_usage_flags(public, .RGBA8_Unorm),
        expected_public,
    )

    depth := vk.ImageUsageFlags {
        .DEPTH_STENCIL_ATTACHMENT,
        .SAMPLED,
    }
    testing.expect_value(
        t,
        gpu.vk_conv_from_image_usage_flags(depth),
        gpu.Texture_Usages{.Render_Attachment, .Texture_Binding},
    )

    semantic := gpu.Texture_Uses {
        .Copy_Src,
        .Resource,
        .Depth_Write,
        .Storage_Atomic,
        .Transient,
    }
    expected_semantic := vk.ImageUsageFlags {
        .TRANSFER_SRC,
        .SAMPLED,
        .DEPTH_STENCIL_ATTACHMENT,
        .STORAGE,
        .TRANSIENT_ATTACHMENT,
    }
    testing.expect_value(
        t,
        gpu.vk_conv_to_image_usage_flags(semantic),
        expected_semantic,
    )
}

@(test)
test_vk_buffer_usage_flags_conversion :: proc(t: ^testing.T) {
    usage := gpu.Buffer_Uses {
        .Copy_Src,
        .Query_Resolve,
        .Uniform,
        .Storage_Read_Write,
        .Index,
        .Vertex,
        .Indirect,
        .Acceleration_Structure_Scratch,
        .Bottom_Level_Acceleration_Structure_Input,
        .Ray_Tracing_Pipeline_Shader_Data,
    }
    expected := vk.BufferUsageFlags {
        .TRANSFER_SRC,
        .TRANSFER_DST,
        .UNIFORM_BUFFER,
        .STORAGE_BUFFER,
        .INDEX_BUFFER,
        .VERTEX_BUFFER,
        .INDIRECT_BUFFER,
        .SHADER_DEVICE_ADDRESS,
        .ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_KHR,
        .SHADER_BINDING_TABLE_KHR,
    }
    testing.expect_value(t, gpu.vk_conv_to_buffer_usage_flags(usage), expected)
    testing.expect_value(
        t,
        gpu.vk_conv_to_buffer_usage_flags(gpu.Buffer_Uses{.Map_Read}),
        vk.BufferUsageFlags{},
    )
}

@(test)
test_vk_surface_present_submit_decision :: proc(t: ^testing.T) {
    Row :: struct {
        state:       gpu.Texture_Uses,
        has_signals: bool,
        submit:      bool,
    }
    rows := [?]Row {
        {gpu.TEXTURE_USES_PRESENT, true, false},
        {gpu.TEXTURE_USES_PRESENT, false, true},
        {gpu.TEXTURE_USES_COLOR_TARGET, true, true},
        {gpu.TEXTURE_USES_UNINITIALIZED, true, true},
        {gpu.TEXTURE_USES_COPY_SRC, true, true},
    }
    for row in rows {
        actual := gpu.vk_surface_needs_present_submit(row.state, row.has_signals)
        testing.expectf(
            t,
            actual == row.submit,
            "state %v signals=%v: submit=%v, want %v",
            row.state,
            row.has_signals,
            actual,
            row.submit,
        )
    }
}

@(test)
test_vk_texture_uses_mapping :: proc(t: ^testing.T) {
    queue_flags := test_queue_flags()
    shader_stages := vk.PipelineStageFlags{.VERTEX_SHADER, .FRAGMENT_SHADER, .COMPUTE_SHADER}

    layouts := [?]struct {
        uses:     gpu.Texture_Uses,
        expected: vk.ImageLayout,
    } {
        {gpu.TEXTURE_USES_UNINITIALIZED, .UNDEFINED},
        {{.Copy_Src}, .TRANSFER_SRC_OPTIMAL},
        {{.Copy_Dst}, .TRANSFER_DST_OPTIMAL},
        {gpu.TEXTURE_USES_RESOURCE, .SHADER_READ_ONLY_OPTIMAL},
        {gpu.TEXTURE_USES_COLOR_TARGET, .COLOR_ATTACHMENT_OPTIMAL},
        {gpu.TEXTURE_USES_COLOR_TARGET | gpu.TEXTURE_USES_RESOURCE, .COLOR_ATTACHMENT_OPTIMAL},
        {gpu.TEXTURE_USES_STORAGE_READ_ONLY, .GENERAL},
        {gpu.TEXTURE_USES_STORAGE_WRITE_ONLY, .GENERAL},
        {gpu.TEXTURE_USES_STORAGE_READ_WRITE, .GENERAL},
        {gpu.TEXTURE_USES_PRESENT, .PRESENT_SRC_KHR},
        {gpu.TEXTURE_USES_DEPTH_READ, .DEPTH_STENCIL_READ_ONLY_OPTIMAL},
        {gpu.TEXTURE_USES_DEPTH_WRITE, .DEPTH_ATTACHMENT_STENCIL_READ_ONLY_OPTIMAL},
        {gpu.TEXTURE_USES_STENCIL_WRITE, .DEPTH_READ_ONLY_STENCIL_ATTACHMENT_OPTIMAL},
        {
            gpu.TEXTURE_USES_DEPTH_WRITE | gpu.TEXTURE_USES_STENCIL_WRITE,
            .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
        },
        {gpu.TEXTURE_USES_COPY_DST | gpu.TEXTURE_USES_RESOURCE, .SHADER_READ_ONLY_OPTIMAL},
    }
    for row in layouts {
        actual := gpu.vk_conv_texture_uses_to_image_layout(row.uses)
        testing.expectf(
            t,
            actual == row.expected,
            "layout for %v: expected %v, got %v",
            row.uses,
            row.expected,
            actual,
        )
    }

    access_rows := [?]struct {
        uses:     gpu.Texture_Uses,
        expected: vk.AccessFlags,
    } {
        {gpu.TEXTURE_USES_UNINITIALIZED, {}},
        {gpu.TEXTURE_USES_COPY_SRC, {.TRANSFER_READ}},
        {gpu.TEXTURE_USES_COPY_DST, {.TRANSFER_WRITE}},
        {gpu.TEXTURE_USES_RESOURCE, {.SHADER_READ}},
        {gpu.TEXTURE_USES_STORAGE_WRITE_ONLY, {.SHADER_WRITE}},
        {
            gpu.TEXTURE_USES_STORAGE_READ_WRITE,
            {.SHADER_READ, .SHADER_WRITE},
        },
        {
            gpu.TEXTURE_USES_COLOR_TARGET,
            {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE},
        },
        {
            gpu.TEXTURE_USES_DEPTH_READ,
            {.DEPTH_STENCIL_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_WRITE},
        },
        {gpu.TEXTURE_USES_PRESENT, {}},
    }
    for row in access_rows {
        actual := gpu.vk_access_for_texture_uses(row.uses)
        testing.expectf(
            t,
            actual == row.expected,
            "access for %v: expected %v, got %v",
            row.uses,
            row.expected,
            actual,
        )
    }

    stage_rows := [?]struct {
        uses:     gpu.Texture_Uses,
        expected: vk.PipelineStageFlags,
    } {
        {{}, {.TOP_OF_PIPE}},
        {gpu.TEXTURE_USES_COPY_SRC, {.TRANSFER}},
        {gpu.TEXTURE_USES_RESOURCE, shader_stages},
        {gpu.TEXTURE_USES_COLOR_TARGET, {.COLOR_ATTACHMENT_OUTPUT}},
        {gpu.TEXTURE_USES_DEPTH_WRITE, {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS}},
        {
            gpu.TEXTURE_USES_COPY_DST | gpu.TEXTURE_USES_COLOR_TARGET,
            {.TRANSFER, .COLOR_ATTACHMENT_OUTPUT},
        },
    }
    for row in stage_rows {
        actual := gpu.vk_stage_for_texture_uses(row.uses, queue_flags)
        testing.expectf(
            t,
            actual == row.expected,
            "stage for %v: expected %v, got %v",
            row.uses,
            row.expected,
            actual,
        )
    }
}

@(test)
test_vk_subgroup_size_option_support :: proc(t: ^testing.T) {
    effective, requires_control, ok := gpu.vk_subgroup_size_resolve(gpu.SUBGROUP_SIZE_AUTO, 4, 32)
    testing.expect(t, ok && !requires_control && effective == 0)

    effective, requires_control, ok = gpu.vk_subgroup_size_resolve(gpu.SUBGROUP_SIZE_FULL, 4, 32)
    testing.expect(t, ok && requires_control && effective == 32)

    effective, requires_control, ok = gpu.vk_subgroup_size_resolve(gpu.SUBGROUP_SIZE_FULL, 4, 0)
    testing.expect(t, !ok)

    effective, requires_control, ok = gpu.vk_subgroup_size_resolve(
        gpu.subgroup_size_fixed(8),
        4,
        32,
    )
    testing.expect(t, ok && requires_control && effective == 8)

    for bad in ([5]u32{0, 3, 2, 64, 1024}) {
        _, _, valid := gpu.vk_subgroup_size_resolve(gpu.subgroup_size_fixed(bad), 4, 32)
        testing.expectf(t, !valid, "fixed subgroup size %d should be rejected", bad)
    }

    for stage in ([6]gpu.Shader_Stage{.Vertex, .Fragment, .Compute, .Task, .Mesh, .Ray_Generation}) {
        testing.expect(
            t,
            gpu.vk_subgroup_size_stage_supported(gpu.SUBGROUP_SIZE_AUTO, stage),
            "Auto should be allowed in every stage",
        )
    }
    testing.expect(t, gpu.vk_subgroup_size_stage_supported(gpu.SUBGROUP_SIZE_FULL, .Compute))
    testing.expect(t, gpu.vk_subgroup_size_stage_supported(gpu.SUBGROUP_SIZE_FULL, .Task))
    testing.expect(t, gpu.vk_subgroup_size_stage_supported(gpu.SUBGROUP_SIZE_FULL, .Mesh))
    testing.expect(t, !gpu.vk_subgroup_size_stage_supported(gpu.SUBGROUP_SIZE_FULL, .Vertex))
    testing.expect(t, !gpu.vk_subgroup_size_stage_supported(gpu.SUBGROUP_SIZE_FULL, .Fragment))
    testing.expect(t, gpu.vk_subgroup_size_stage_supported(gpu.subgroup_size_fixed(32), .Compute))
    testing.expect(t, !gpu.vk_subgroup_size_stage_supported(gpu.subgroup_size_fixed(32), .Task))
    testing.expect(t, !gpu.vk_subgroup_size_stage_supported(gpu.subgroup_size_fixed(32), .Mesh))

    testing.expect(t, !gpu.vk_subgroup_entry_workgroup_ok(0, 32))
    testing.expect(t, !gpu.vk_subgroup_entry_workgroup_ok(64, 0))
    testing.expect(t, !gpu.vk_subgroup_entry_workgroup_ok(48, 32))
    testing.expect(t, gpu.vk_subgroup_entry_workgroup_ok(128, 32))
}

@(test)
test_vk_cooperative_matrix_compute_support_cases :: proc(t: ^testing.T) {
    f32_non_sat := vk.CooperativeMatrixPropertiesKHR {
        MSize      = 8,
        NSize      = 8,
        KSize      = 32,
        AType      = .FLOAT32,
        BType      = .FLOAT32,
        CType      = .FLOAT32,
        ResultType = .FLOAT32,
    }
    f32_sat := f32_non_sat
    f32_sat.saturatingAccumulation = true
    f16_ab := vk.CooperativeMatrixPropertiesKHR {
        MSize      = 8,
        NSize      = 16,
        KSize      = 16,
        AType      = .FLOAT16,
        BType      = .FLOAT16,
        CType      = .FLOAT32,
        ResultType = .FLOAT32,
    }
    f16_cr := vk.CooperativeMatrixPropertiesKHR {
        MSize      = 16,
        NSize      = 8,
        KSize      = 16,
        AType      = .FLOAT32,
        BType      = .FLOAT32,
        CType      = .FLOAT16,
        ResultType = .FLOAT16,
    }
    i32_non_sat := vk.CooperativeMatrixPropertiesKHR {
        MSize      = 16,
        NSize      = 16,
        KSize      = 16,
        AType      = .SINT32,
        BType      = .SINT32,
        CType      = .SINT32,
        ResultType = .SINT32,
    }
    u32_non_sat := vk.CooperativeMatrixPropertiesKHR {
        MSize      = 16,
        NSize      = 16,
        KSize      = 16,
        AType      = .UINT32,
        BType      = .UINT32,
        CType      = .UINT32,
        ResultType = .UINT32,
    }

    Case :: struct {
        expected:     bool,
        api_version:  u32,
        enabled:      bool,
        stages:       vk.ShaderStageFlags,
        configs:      []vk.CooperativeMatrixPropertiesKHR,
        supports_f16: bool,
    }
    base := Case {
        expected     = true,
        api_version  = vk.API_VERSION_1_3,
        enabled      = true,
        stages       = {.COMPUTE},
        configs      = []vk.CooperativeMatrixPropertiesKHR{f32_non_sat},
        supports_f16 = true,
    }
    cases := []Case {
        base,
        {
            expected     = true,
            api_version  = vk.API_VERSION_1_3,
            enabled      = true,
            stages       = {.COMPUTE},
            configs      = []vk.CooperativeMatrixPropertiesKHR{f16_ab},
            supports_f16 = true,
        },
        {
            expected     = true,
            api_version  = vk.API_VERSION_1_3,
            enabled      = true,
            stages       = {.COMPUTE},
            configs      = []vk.CooperativeMatrixPropertiesKHR{f16_cr},
            supports_f16 = true,
        },
        {
            expected     = true,
            api_version  = vk.MAKE_API_VERSION(0, 1, 4, 0),
            enabled      = true,
            stages       = {.COMPUTE},
            configs      = []vk.CooperativeMatrixPropertiesKHR{f32_sat, f16_ab, f32_non_sat},
            supports_f16 = false,
        },
        {
            api_version  = vk.MAKE_API_VERSION(0, 1, 2, 1),
            enabled      = true,
            stages       = {.COMPUTE},
            configs      = []vk.CooperativeMatrixPropertiesKHR{f32_non_sat},
            supports_f16 = true,
        },
        {
            api_version  = vk.API_VERSION_1_3,
            enabled      = false,
            stages       = {.COMPUTE},
            configs      = []vk.CooperativeMatrixPropertiesKHR{f32_non_sat},
            supports_f16 = true,
        },
        {
            api_version  = vk.API_VERSION_1_3,
            enabled      = true,
            stages       = {},
            configs      = []vk.CooperativeMatrixPropertiesKHR{f32_non_sat},
            supports_f16 = true,
        },
        {
            api_version  = vk.API_VERSION_1_3,
            enabled      = true,
            stages       = {.COMPUTE},
            configs      = []vk.CooperativeMatrixPropertiesKHR{f32_sat},
            supports_f16 = true,
        },
        {
            api_version  = vk.API_VERSION_1_3,
            enabled      = true,
            stages       = {.COMPUTE},
            configs      = []vk.CooperativeMatrixPropertiesKHR{f16_ab, f16_cr},
            supports_f16 = false,
        },
        {
            api_version  = vk.API_VERSION_1_3,
            enabled      = true,
            stages       = {.COMPUTE},
            configs      = []vk.CooperativeMatrixPropertiesKHR{i32_non_sat, u32_non_sat},
            supports_f16 = true,
        },
    }
    for c, i in cases {
        actual := gpu.vk_cooperative_matrix_compute_is_supported(
            c.api_version,
            c.enabled,
            c.stages,
            c.configs,
            c.supports_f16,
        )
        testing.expectf(
            t,
            actual == c.expected,
            "case %d: expected %v, got %v",
            i,
            c.expected,
            actual,
        )
    }
}

@(test)
test_vk_exposed_cooperative_matrix_properties_filters :: proc(t: ^testing.T) {
    base := vk.CooperativeMatrixPropertiesKHR {
        MSize      = 16,
        NSize      = 16,
        KSize      = 16,
        AType      = .FLOAT32,
        BType      = .FLOAT32,
        CType      = .FLOAT32,
        ResultType = .FLOAT32,
    }
    f32_sat := base
    f32_sat.saturatingAccumulation = true
    f16_ab := base
    f16_ab.AType = .FLOAT16
    f16_ab.BType = .FLOAT16
    f16_cr := base
    f16_cr.CType = .FLOAT16
    f16_cr.ResultType = .FLOAT16
    int_entry := base
    int_entry.AType = .SINT32
    int_entry.BType = .SINT32
    int_entry.CType = .UINT32
    int_entry.ResultType = .UINT32

    all := []vk.CooperativeMatrixPropertiesKHR{base, f32_sat, f16_ab, f16_cr, int_entry}

    none := gpu.vk_exposed_cooperative_matrix_properties(
        []gpu.Feature_Name{.Shader_F16},
        all,
        context.allocator,
    )
    testing.expect_value(t, len(none), 0)

    without_f16 := gpu.vk_exposed_cooperative_matrix_properties(
        []gpu.Feature_Name{.Cooperative_Matrix},
        all,
        context.allocator,
    )
    defer delete(without_f16, context.allocator)
    testing.expect_value(t, len(without_f16), 2)
    if len(without_f16) == 2 {
        testing.expect_value(t, without_f16[0], base)
        testing.expect_value(t, without_f16[1], f32_sat)
    }

    with_f16 := gpu.vk_exposed_cooperative_matrix_properties(
        []gpu.Feature_Name{.Cooperative_Matrix, .Shader_F16},
        all,
        context.allocator,
    )
    defer delete(with_f16, context.allocator)
    testing.expect_value(t, len(with_f16), 4)
    if len(with_f16) == 4 {
        testing.expect_value(t, with_f16[0], base)
        testing.expect_value(t, with_f16[1], f32_sat)
        testing.expect_value(t, with_f16[2], f16_ab)
        testing.expect_value(t, with_f16[3], f16_cr)
    }
}

@(test)
test_vk_fill_device_features_cooperative_matrix_robustness :: proc(t: ^testing.T) {
    probe: gpu.VK_Physical_Device_Features
    probe.cooperative_matrix = vk.PhysicalDeviceCooperativeMatrixFeaturesKHR {
        sType                               = .PHYSICAL_DEVICE_COOPERATIVE_MATRIX_FEATURES_KHR,
        cooperativeMatrix                   = true,
        cooperativeMatrixRobustBufferAccess = true,
    }
    probe.vulkan_memory_model = vk.PhysicalDeviceVulkanMemoryModelFeaturesKHR {
        sType                        = .PHYSICAL_DEVICE_VULKAN_MEMORY_MODEL_FEATURES,
        vulkanMemoryModel            = true,
        vulkanMemoryModelDeviceScope = true,
    }
    requested := []gpu.Feature_Name{.Cooperative_Matrix}

    out: gpu.VK_Physical_Device_Features
    gpu.vk_fill_device_features(&out, requested, &probe, robust_buffer_access = true)
    feature, ok := out.cooperative_matrix.?
    testing.expect(t, ok, "cooperative matrix feature should be copied when requested")
    if ok {
        testing.expect(t, bool(feature.cooperativeMatrix))
        testing.expect(t, bool(feature.cooperativeMatrixRobustBufferAccess))
    }
    memory_model, memory_model_ok := out.vulkan_memory_model.?
    testing.expect(t, memory_model_ok, "cooperative matrix needs the Vulkan memory model")
    if memory_model_ok {
        testing.expect(t, bool(memory_model.vulkanMemoryModel))
        testing.expect(t, bool(memory_model.vulkanMemoryModelDeviceScope))
    }

    out = {}
    gpu.vk_fill_device_features(&out, requested, &probe, robust_buffer_access = false)
    feature, ok = out.cooperative_matrix.?
    testing.expect(t, ok)
    if ok {
        testing.expect(
            t,
            !bool(feature.cooperativeMatrixRobustBufferAccess),
            "robust buffer access must stay off without the device feature",
        )
    }

    probe.cooperative_matrix = vk.PhysicalDeviceCooperativeMatrixFeaturesKHR {
        sType             = .PHYSICAL_DEVICE_COOPERATIVE_MATRIX_FEATURES_KHR,
        cooperativeMatrix = true,
    }
    out = {}
    gpu.vk_fill_device_features(&out, requested, &probe, robust_buffer_access = true)
    feature, ok = out.cooperative_matrix.?
    testing.expect(t, ok)
    if ok {
        testing.expect(
            t,
            !bool(feature.cooperativeMatrixRobustBufferAccess),
            "robust buffer access must stay off when the driver does not support it",
        )
    }

    out = {}
    gpu.vk_fill_device_features(&out, nil, &probe, robust_buffer_access = true)
    _, unused_model := out.vulkan_memory_model.?
    testing.expect(t, !unused_model, "the memory model is only enabled for cooperative matrix")
}

@(test)
test_vk_fill_device_features_robustness_and_portability :: proc(t: ^testing.T) {
    probe := gpu.VK_Physical_Device_Features {
        image_robustness                 = vk.PhysicalDeviceImageRobustnessFeaturesEXT {
            sType             = .PHYSICAL_DEVICE_IMAGE_ROBUSTNESS_FEATURES,
            robustImageAccess = true,
        },
        robustness2                      = vk.PhysicalDeviceRobustness2FeaturesEXT {
            sType               = .PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT,
            robustBufferAccess2 = true,
            robustImageAccess2  = true,
        },
        shader_integer_dot_product       = vk.PhysicalDeviceShaderIntegerDotProductFeatures {
            sType                   = .PHYSICAL_DEVICE_SHADER_INTEGER_DOT_PRODUCT_FEATURES,
            shaderIntegerDotProduct = true,
        },
        zero_initialize_workgroup_memory =
            vk.PhysicalDeviceZeroInitializeWorkgroupMemoryFeatures {
                sType                               =
                    .PHYSICAL_DEVICE_ZERO_INITIALIZE_WORKGROUP_MEMORY_FEATURES,
                shaderZeroInitializeWorkgroupMemory = true,
            },
        portability_subset               = vk.PhysicalDevicePortabilitySubsetFeaturesKHR {
            sType                  = .PHYSICAL_DEVICE_PORTABILITY_SUBSET_FEATURES_KHR,
            imageViewFormatSwizzle = true,
            multisampleArrayImage  = true,
        },
    }

    out: gpu.VK_Physical_Device_Features
    gpu.vk_fill_device_features(&out, nil, &probe, robust_buffer_access = true)

    image_robustness, image_ok := out.image_robustness.?
    testing.expect(t, image_ok, "image robustness should be enabled when supported")
    if image_ok {
        testing.expect(t, bool(image_robustness.robustImageAccess))
    }

    robustness2, robustness_ok := out.robustness2.?
    testing.expect(t, robustness_ok, "robustness2 should be enabled when supported")
    if robustness_ok {
        testing.expect(t, bool(robustness2.robustBufferAccess2))
        testing.expect(t, bool(robustness2.robustImageAccess2))
    }

    dot_product, dot_ok := out.shader_integer_dot_product.?
    testing.expect(t, dot_ok)
    if dot_ok {
        testing.expect(t, bool(dot_product.shaderIntegerDotProduct))
    }

    zero_init, zero_ok := out.zero_initialize_workgroup_memory.?
    testing.expect(t, zero_ok)
    if zero_ok {
        testing.expect(t, bool(zero_init.shaderZeroInitializeWorkgroupMemory))
    }

    portability, portability_ok := out.portability_subset.?
    testing.expect(t, portability_ok)
    if portability_ok {
        testing.expect(t, bool(portability.imageViewFormatSwizzle))
        testing.expect(t, bool(portability.multisampleArrayImage))
    }

    // Robustness2 buffer guarantees need core robust buffer access enabled.
    out = {}
    gpu.vk_fill_device_features(&out, nil, &probe, robust_buffer_access = false)
    robustness2, robustness_ok = out.robustness2.?
    testing.expect(t, robustness_ok)
    if robustness_ok {
        testing.expect(t, !bool(robustness2.robustBufferAccess2))
        testing.expect(t, bool(robustness2.robustImageAccess2))
    }
}

@(test)
test_vk_fill_device_features_acceleration_binding_array :: proc(t: ^testing.T) {
    probe := gpu.VK_Physical_Device_Features {
        acceleration_structure = vk.PhysicalDeviceAccelerationStructureFeaturesKHR {
            sType                                                 =
                .PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR,
            accelerationStructure                                 = true,
            descriptorBindingAccelerationStructureUpdateAfterBind = true,
        },
        buffer_device_address = vk.PhysicalDeviceBufferDeviceAddressFeaturesKHR {
            sType               = .PHYSICAL_DEVICE_BUFFER_DEVICE_ADDRESS_FEATURES_KHR,
            bufferDeviceAddress = true,
        },
    }

    requested := []gpu.Feature_Name{.Acceleration_Structure_Binding_Array}
    out: gpu.VK_Physical_Device_Features
    gpu.vk_fill_device_features(&out, requested, &probe)

    acceleration, acceleration_ok := out.acceleration_structure.?
    testing.expect(t, acceleration_ok)
    if acceleration_ok {
        testing.expect(t, bool(acceleration.accelerationStructure))
        testing.expect(
            t,
            bool(acceleration.descriptorBindingAccelerationStructureUpdateAfterBind),
        )
    }
    _, buffer_address_ok := out.buffer_device_address.?
    testing.expect(t, buffer_address_ok, "ray tracing stack should enable buffer addresses")

    requested = []gpu.Feature_Name{.Ray_Query}
    out = {}
    gpu.vk_fill_device_features(&out, requested, &probe)
    acceleration, acceleration_ok = out.acceleration_structure.?
    testing.expect(t, acceleration_ok)
    if acceleration_ok {
        testing.expect(
            t,
            !bool(acceleration.descriptorBindingAccelerationStructureUpdateAfterBind),
            "acceleration structure arrays must be requested explicitly",
        )
    }
}

@(test)
test_vk_fill_device_features_ycbcr_and_per_vertex :: proc(t: ^testing.T) {
    probe := gpu.VK_Physical_Device_Features {
        core = {
            fillModeNonSolid               = true,
            depthClamp                     = true,
            vertexPipelineStoresAndAtomics = true,
        },
        shader_barycentrics = vk.PhysicalDeviceFragmentShaderBarycentricFeaturesKHR {
            sType                     = .PHYSICAL_DEVICE_FRAGMENT_SHADER_BARYCENTRIC_FEATURES_KHR,
            fragmentShaderBarycentric = true,
        },
        sampler_ycbcr_conversion = vk.PhysicalDeviceSamplerYcbcrConversionFeatures {
            sType                   = .PHYSICAL_DEVICE_SAMPLER_YCBCR_CONVERSION_FEATURES,
            samplerYcbcrConversion = true,
        },
    }

    // `vk_fill_device_features` expects the requested list sorted, like device
    // creation does.
    requested := []gpu.Feature_Name{
        .Texture_Format_P010,
        .Shader_Per_Vertex,
        .Polygon_Mode_Line,
        .Depth_Clip_Control,
        .Vertex_Writable_Storage,
    }
    slice.sort(requested)

    out: gpu.VK_Physical_Device_Features
    gpu.vk_fill_device_features(&out, requested, &probe)

    barycentrics, barycentrics_ok := out.shader_barycentrics.?
    testing.expect(t, barycentrics_ok, "per-vertex request should enable barycentrics")
    if barycentrics_ok {
        testing.expect(t, bool(barycentrics.fragmentShaderBarycentric))
    }

    ycbcr, ycbcr_ok := out.sampler_ycbcr_conversion.?
    testing.expect(t, ycbcr_ok, "P010 request should enable sampler YCbCr conversion")
    if ycbcr_ok {
        testing.expect(t, bool(ycbcr.samplerYcbcrConversion))
    }

    testing.expect(
        t,
        bool(out.core.fillModeNonSolid),
        "line polygon mode should enable fillModeNonSolid",
    )
    testing.expect(t, bool(out.core.depthClamp), "depth clip control should enable depthClamp")
    testing.expect(
        t,
        bool(out.core.vertexPipelineStoresAndAtomics),
        "vertex storage should enable vertexPipelineStoresAndAtomics",
    )
}

@(test)
test_vk_conv_component_swizzle_depth_stencil_one :: proc(t: ^testing.T) {
    swizzle := gpu.Texture_Component_Swizzle {
        r = .One,
        g = .One,
        b = .One,
        a = .One,
    }

    fallback := gpu.vk_conv_component_swizzle(
        swizzle,
        is_depth_stencil = true,
        supports_swizzle_one = false,
    )
    testing.expect_value(t, fallback.r, vk.ComponentSwizzle.A)
    testing.expect_value(t, fallback.g, vk.ComponentSwizzle.A)
    testing.expect_value(t, fallback.b, vk.ComponentSwizzle.A)
    testing.expect_value(t, fallback.a, vk.ComponentSwizzle.A)

    supported := gpu.vk_conv_component_swizzle(
        swizzle,
        is_depth_stencil = true,
        supports_swizzle_one = true,
    )
    testing.expect_value(t, supported.r, vk.ComponentSwizzle.ONE)
    testing.expect_value(t, supported.g, vk.ComponentSwizzle.ONE)
    testing.expect_value(t, supported.b, vk.ComponentSwizzle.ONE)
    testing.expect_value(t, supported.a, vk.ComponentSwizzle.ONE)

    color := gpu.vk_conv_component_swizzle(
        swizzle,
        is_depth_stencil = false,
        supports_swizzle_one = false,
    )
    testing.expect_value(t, color.r, vk.ComponentSwizzle.ONE)
    testing.expect_value(t, color.g, vk.ComponentSwizzle.ONE)
    testing.expect_value(t, color.b, vk.ComponentSwizzle.ONE)
    testing.expect_value(t, color.a, vk.ComponentSwizzle.ONE)
}

@(test)
test_vk_descriptor_counts_total_does_not_overflow :: proc(t: ^testing.T) {
    counts := gpu.VK_Descriptor_Counts {
        sampler       = max(u32),
        sampled_image = max(u32),
    }
    testing.expect_value(t, gpu.vk_descriptor_counts_total(counts), u64(max(u32)) * 2)
}

@(test)
test_vk_descriptor_pool_set_bounds_for_large_update_after_bind :: proc(t: ^testing.T) {
    small_bindless := gpu.VK_Descriptor_Bucket_Key {
        counts = {
            sampled_image = gpu.VK_LARGE_UPDATE_AFTER_BIND_DESCRIPTOR_THRESHOLD,
        },
        update_after_bind = true,
    }
    min_sets, max_sets := gpu.vk_descriptor_pool_set_bounds(small_bindless)
    testing.expect_value(t, min_sets, gpu.VK_POOL_MIN_SETS)
    testing.expect_value(t, max_sets, gpu.VK_POOL_MAX_SETS)

    large_bindless := gpu.VK_Descriptor_Bucket_Key {
        counts = {
            sampled_image = gpu.VK_LARGE_UPDATE_AFTER_BIND_DESCRIPTOR_THRESHOLD + 1,
        },
        update_after_bind = true,
    }
    min_sets, max_sets = gpu.vk_descriptor_pool_set_bounds(large_bindless)
    testing.expect_value(t, min_sets, gpu.VK_LARGE_UPDATE_AFTER_BIND_MIN_SETS)
    testing.expect_value(t, max_sets, gpu.VK_LARGE_UPDATE_AFTER_BIND_MAX_SETS)

    large_regular := gpu.VK_Descriptor_Bucket_Key {
        counts = {
            sampled_image = gpu.VK_LARGE_UPDATE_AFTER_BIND_DESCRIPTOR_THRESHOLD + 1,
        },
    }
    min_sets, max_sets = gpu.vk_descriptor_pool_set_bounds(large_regular)
    testing.expect_value(t, min_sets, gpu.VK_POOL_MIN_SETS)
    testing.expect_value(t, max_sets, gpu.VK_POOL_MAX_SETS)
}

@(test)
test_vk_descriptor_should_destroy_last_pool_policy :: proc(t: ^testing.T) {
    testing.expect(
        t,
        !gpu.vk_descriptor_should_destroy_last_pool(2, 4, 4, false, 8),
        "small pools should keep one standby pool",
    )
    testing.expect(
        t,
        gpu.vk_descriptor_should_destroy_last_pool(3, 8, 8, false, 16),
        "the 8-set pool should be destroyed with 8 sets of headroom",
    )
    testing.expect(
        t,
        gpu.vk_descriptor_should_destroy_last_pool(4, 16, 16, false, 32),
        "the 16-set pool should be destroyed with 16 sets of headroom",
    )
    testing.expect(
        t,
        gpu.vk_descriptor_should_destroy_last_pool(2, 64, 64, false, 128),
        "standard empty pools should still be destroyed",
    )
    testing.expect(
        t,
        gpu.vk_descriptor_should_destroy_last_pool(3, 8, 8, true, 8),
        "an empty fragmented pool adds no available sets",
    )
    testing.expect(
        t,
        !gpu.vk_descriptor_should_destroy_last_pool(1, 64, 64, false, 64),
        "the last pool should never be destroyed",
    )
    testing.expect(
        t,
        !gpu.vk_descriptor_should_destroy_last_pool(3, 7, 8, false, 15),
        "a non-empty pool should never be destroyed",
    )

    // Multiple trailing empty pools shrink all the way down to the standby
    // bounds.
    capacities := [dynamic]u32{}
    defer delete(capacities)
    for cap in ([5]u32{4, 4, 8, 16, 32}) {
        append(&capacities, cap)
    }
    available := u32(64)
    for len(capacities) > 0 {
        cap := capacities[len(capacities) - 1]
        if !gpu.vk_descriptor_should_destroy_last_pool(
            len(capacities),
            cap,
            cap,
            false,
            available,
        ) {
            break
        }
        pop(&capacities)
        available -= cap
    }
    testing.expect_value(t, len(capacities), 2)
    testing.expect_value(t, capacities[0], u32(4))
    testing.expect_value(t, capacities[1], u32(4))
    testing.expect_value(t, available, u32(8))
}

@(test)
test_vk_buffer_uses_mapping :: proc(t: ^testing.T) {
    queue_flags := test_queue_flags()
    shader_stages := vk.PipelineStageFlags{.VERTEX_SHADER, .FRAGMENT_SHADER, .COMPUTE_SHADER}

    access_rows := [?]struct {
        uses:     gpu.Buffer_Uses,
        expected: vk.AccessFlags,
    } {
        {gpu.BUFFER_USES_UNINITIALIZED, {}},
        {gpu.BUFFER_USES_MAP_READ, {.HOST_READ}},
        {gpu.BUFFER_USES_MAP_WRITE, {.HOST_WRITE}},
        {gpu.BUFFER_USES_COPY_SRC, {.TRANSFER_READ}},
        {gpu.BUFFER_USES_COPY_DST, {.TRANSFER_WRITE}},
        {gpu.BUFFER_USES_INDEX, {.INDEX_READ}},
        {gpu.BUFFER_USES_VERTEX, {.VERTEX_ATTRIBUTE_READ}},
        {gpu.BUFFER_USES_UNIFORM, {.UNIFORM_READ}},
        {gpu.BUFFER_USES_STORAGE_READ_ONLY, {.SHADER_READ}},
        {gpu.BUFFER_USES_STORAGE_READ_WRITE, {.SHADER_READ, .SHADER_WRITE}},
        {gpu.BUFFER_USES_INDIRECT, {.INDIRECT_COMMAND_READ}},
        {
            gpu.BUFFER_USES_COPY_SRC | gpu.BUFFER_USES_UNIFORM,
            {.TRANSFER_READ, .UNIFORM_READ},
        },
    }
    for row in access_rows {
        _, actual := gpu.vk_conv_buffer_uses_to_barrier(row.uses, queue_flags)
        testing.expectf(
            t,
            actual == row.expected,
            "access for %v: expected %v, got %v",
            row.uses,
            row.expected,
            actual,
        )
    }

    stage_rows := [?]struct {
        uses:     gpu.Buffer_Uses,
        expected: vk.PipelineStageFlags,
    } {
        {gpu.BUFFER_USES_MAP_READ, {.HOST}},
        {gpu.BUFFER_USES_COPY_SRC, {.TRANSFER}},
        {gpu.BUFFER_USES_INDEX, {.VERTEX_INPUT}},
        {gpu.BUFFER_USES_VERTEX, {.VERTEX_INPUT}},
        {gpu.BUFFER_USES_UNIFORM, shader_stages},
        {gpu.BUFFER_USES_STORAGE_READ_ONLY, shader_stages},
        {gpu.BUFFER_USES_STORAGE_READ_WRITE, shader_stages},
        {gpu.BUFFER_USES_INDIRECT, {.DRAW_INDIRECT}},
        {
            gpu.BUFFER_USES_VERTEX | gpu.BUFFER_USES_UNIFORM,
            {.VERTEX_INPUT} | shader_stages,
        },
    }
    for row in stage_rows {
        actual, _ := gpu.vk_conv_buffer_uses_to_barrier(row.uses, queue_flags)
        testing.expectf(
            t,
            actual == row.expected,
            "stage for %v: expected %v, got %v",
            row.uses,
            row.expected,
            actual,
        )
    }
}
