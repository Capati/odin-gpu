#+build !js
package gpu

// Vendor
import vk "vendor:vulkan"

// Driver/hardware workarounds predicted from the physical device identity.
//
// A set flag records that the adapter matches the affected vendor/driver/device
// predicate. Command and shader paths must explicitly check their flag before
// applying a workaround; merely forecasting a flag does not change behavior.
// These predictions model known workaround gates, but without the
// affected hardware/driver they are not validated in the field here.
VK_Workaround :: enum u8 {
    // Adreno 5xx mishandles draws with an empty set before a used set.
    Adreno5xx_Nonempty_Descriptor_Set_Layout,
    // Adreno 5xx mis-clears multisampled depth/stencil when one aspect clears.
    Adreno5xx_Split_Depth_Stencil_Clear,
    // Adreno 5xx may return wrong stencil samples unless the image is copy src.
    Adreno5xx_Sampled_Stencil_Transfer_Src,
    // Adreno 5xx OpArrayLength can crash; pass buffer sizes in push constants.
    Adreno5xx_Buffer_Sizes_In_Push_Constants,
    // Adreno 5xx indirect dispatch can read stale arguments without this.
    Adreno5xx_Force_Num_Workgroups,
    // Qualcomm proprietary drivers need explicit shader buffer bounds checks.
    Qualcomm_Bounds_Check_Buffer_Accesses,
    // Qualcomm proprietary drivers miscompile 8-bit integer vector ops.
    Qualcomm_Avoid_Int8_Vectors,
    // Qualcomm proprietary drivers resolve multisampled sRGB in the wrong way.
    Qualcomm_Resolve_With_Command,
    // Qualcomm proprietary drivers can alias Rg8Unorm images sharing memory.
    Qualcomm_Dedicated_Rg8_Images,
    // Qualcomm vkCmdFillBuffer skips or overruns ranges; clear by copying.
    Qualcomm_Clear_Buffers_With_Copies,
    // Qualcomm's Windows driver ignores nonzero vkWaitSemaphores timeouts.
    Qualcomm_Poll_Timed_Semaphore_Waits,
    // NVIDIA fill-buffer workaround for large aligned offsets.
    Nvidia_Fill_Buffer_Aligned_Offset_16,
    // Mesa's Intel driver miscompiles f16 vector saturate; use NMin/NMax.
    Mesa_Intel_F16_Saturate,
}

VK_Workarounds :: bit_set[VK_Workaround;u32]

@(require_results)
vk_workarounds_for :: proc(
    properties: ^vk.PhysicalDeviceProperties,
    api_version: u32,
    driver_props: Maybe(vk.PhysicalDeviceDriverPropertiesKHR),
) -> VK_Workarounds {
    out: VK_Workarounds
    if properties == nil {
        return out
    }

    vendor_id := properties.vendorID
    device_id := properties.deviceID

    driver_id: vk.DriverId
    has_driver_id := false
    if driver, ok := driver_props.?; ok {
        driver_id = driver.driverID
        has_driver_id = true
    }

    qualcomm_proprietary := has_driver_id && driver_id == .QUALCOMM_PROPRIETARY
    // Adreno device IDs hold the GPU generation in the top byte.
    adreno_5xx := qualcomm_proprietary && (device_id >> 24) == 5

    if vendor_id == VENDOR_QUALCOMM && device_id >= 0x0500_0000 && device_id < 0x0600_0000 {
        out += {.Adreno5xx_Nonempty_Descriptor_Set_Layout}
    }
    if adreno_5xx {
        out += {
            .Adreno5xx_Split_Depth_Stencil_Clear,
            .Adreno5xx_Sampled_Stencil_Transfer_Src,
            .Adreno5xx_Buffer_Sizes_In_Push_Constants,
            .Adreno5xx_Force_Num_Workgroups,
        }
    }
    if qualcomm_proprietary {
        out += {
            .Qualcomm_Bounds_Check_Buffer_Accesses,
            .Qualcomm_Avoid_Int8_Vectors,
            .Qualcomm_Resolve_With_Command,
            .Qualcomm_Dedicated_Rg8_Images,
            .Qualcomm_Clear_Buffers_With_Copies,
        }
        when ODIN_OS == .Windows {
            out += {.Qualcomm_Poll_Timed_Semaphore_Waits}
        }
    }
    if vendor_id == VENDOR_NVIDIA {
        out += {.Nvidia_Fill_Buffer_Aligned_Offset_16}
    }
    // f16 shader support requires Vulkan 1.1 (or an extension on 1.0), so the
    // saturate workaround is only meaningful from API 1.1 onwards.
    if has_driver_id && driver_id == .INTEL_OPEN_SOURCE_MESA && api_version >= vk.API_VERSION_1_1 {
        out += {.Mesa_Intel_F16_Saturate}
    }
    return out
}
