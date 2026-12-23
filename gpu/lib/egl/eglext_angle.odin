// ANGLE-specific EGL extension bindings from ANGLE's eglext_angle.h.
// Extension entry points are resolved lazily through eglGetProcAddress and
// trap with a descriptive message when the implementation does not provide them.
package egl

// Constants

ANGLE_VERSION_STRING_ANGLE                        :: 0x34FA
BIND_TO_TEXTURE_TARGET_ANGLE                      :: 0x348D
CGL_CONTEXT_ANGLE                                 :: 0x3485
CGL_PIXEL_FORMAT_ANGLE                            :: 0x3486
CONTEXT_BIND_GENERATES_RESOURCE_CHROMIUM          :: 0x33AD
CONTEXT_CLIENT_ARRAYS_ENABLED_ANGLE               :: 0x3452
CONTEXT_HARDENED_ANGLE                            :: 0x34F8
CONTEXT_MEMORY_USAGE_ANGLE                        :: 0x3462
CONTEXT_METAL_OWNERSHIP_IDENTITY_ANGLE            :: 0x34D2
CONTEXT_OPENGL_BACKWARDS_COMPATIBLE_ANGLE         :: 0x3483
CONTEXT_PASSTHROUGH_SHADERS_ANGLE                 :: 0x3463
CONTEXT_PROGRAM_BINARY_CACHE_ENABLED_ANGLE        :: 0x3459
CONTEXT_VIRTUALIZATION_GROUP_ANGLE                :: 0x3481
CONTEXT_WEBGL_COMPATIBILITY_ANGLE                 :: 0x33AC
D3D11_ELSE_D3D9_DISPLAY_ANGLE                     :: NativeDisplayType(uintptr(max(uintptr)) - 1)
D3D11_ONLY_DISPLAY_ANGLE                          :: NativeDisplayType(uintptr(max(uintptr)) - 2)
D3D11_TEXTURE_ANGLE                               :: 0x3484
D3D11_TEXTURE_ARRAY_SLICE_ANGLE                   :: 0x3493
D3D11_TEXTURE_PLANE_ANGLE                         :: 0x3492
D3D_TEXTURE_ANGLE                                 :: 0x33A3
D3D_TEXTURE_SUBRESOURCE_ID_ANGLE                  :: 0x33AB
DIRECT_COMPOSITION_ANGLE                          :: 0x33A5
DISPLAY_SEMAPHORE_SHARE_GROUP_ANGLE               :: 0x348D
DISPLAY_TEXTURE_SHARE_GROUP_ANGLE                 :: 0x33AF
DXGI_KEYED_MUTEX_ANGLE                            :: 0x33A2
EAGL_CONTEXT_ANGLE                                :: 0x348C
EXPERIMENTAL_PRESENT_PATH_ANGLE                   :: 0x33A4
EXPERIMENTAL_PRESENT_PATH_COPY_ANGLE              :: 0x33AA
EXPERIMENTAL_PRESENT_PATH_FAST_ANGLE              :: 0x33A9
EXTENSIONS_ENABLED_ANGLE                          :: 0x345F
EXTERNAL_CONTEXT_ANGLE                            :: 0x348E
EXTERNAL_SURFACE_ANGLE                            :: 0x348F
FEATURE_ALL_DISABLED_ANGLE                        :: 0x3469
FEATURE_CATEGORY_ANGLE                            :: 0x3461
FEATURE_COUNT_ANGLE                               :: 0x3465
FEATURE_NAME_ANGLE                                :: 0x3460
FEATURE_OVERRIDES_DISABLED_ANGLE                  :: 0x3467
FEATURE_OVERRIDES_ENABLED_ANGLE                   :: 0x3466
FEATURE_STATUS_ANGLE                              :: 0x3464
HIGH_POWER_ANGLE                                  :: 0x0002
IOSURFACE_ANGLE                                   :: 0x3454
IOSURFACE_PLANE_ANGLE                             :: 0x345A
IOSURFACE_READ_HINT_ANGLE                         :: 0x0001
IOSURFACE_USAGE_HINT_ANGLE                        :: 0x348A
IOSURFACE_WRITE_HINT_ANGLE                        :: 0x0002
LOW_POWER_ANGLE                                   :: 0x0001
METAL_DEVICE_ANGLE                                :: 0x34A6
METAL_TEXTURE_ANGLE                               :: 0x34A7
METAL_TEXTURE_ARRAY_SLICE_ANGLE                   :: 0x34DD
OPTIMAL_SURFACE_ORIENTATION_ANGLE                 :: 0x33A7
PLATFORM_ANGLE_ANGLE                              :: 0x3202
PLATFORM_ANGLE_D3D11ON12_ANGLE                    :: 0x3488
PLATFORM_ANGLE_D3D_LUID_HIGH_ANGLE                :: 0x34A0
PLATFORM_ANGLE_D3D_LUID_LOW_ANGLE                 :: 0x34A1
PLATFORM_ANGLE_DAWN_PROC_TABLE_ANGLE              :: 0x3468
PLATFORM_ANGLE_DEBUG_LAYERS_ENABLED_ANGLE         :: 0x3451
PLATFORM_ANGLE_DEVICE_CONTEXT_VOLATILE_CGL_ANGLE  :: 0x34A3
PLATFORM_ANGLE_DEVICE_CONTEXT_VOLATILE_EAGL_ANGLE :: 0x34A2
PLATFORM_ANGLE_DEVICE_ID_HIGH_ANGLE               :: 0x34D6
PLATFORM_ANGLE_DEVICE_ID_LOW_ANGLE                :: 0x34D7
PLATFORM_ANGLE_DEVICE_TYPE_ANGLE                  :: 0x3209
PLATFORM_ANGLE_DEVICE_TYPE_D3D_REFERENCE_ANGLE    :: 0x320C
PLATFORM_ANGLE_DEVICE_TYPE_D3D_WARP_ANGLE         :: 0x320B
PLATFORM_ANGLE_DEVICE_TYPE_EGL_ANGLE              :: 0x348E
PLATFORM_ANGLE_DEVICE_TYPE_HARDWARE_ANGLE         :: 0x320A
PLATFORM_ANGLE_DEVICE_TYPE_LAVAPIPE_ANGLE         :: 0x34FB
PLATFORM_ANGLE_DEVICE_TYPE_NULL_ANGLE             :: 0x345E
PLATFORM_ANGLE_DEVICE_TYPE_SWIFTSHADER_ANGLE      :: 0x3487
PLATFORM_ANGLE_DISPLAY_KEY_ANGLE                  :: 0x34DC
PLATFORM_ANGLE_EGL_HANDLE_ANGLE                   :: 0x3480
PLATFORM_ANGLE_ENABLE_AUTOMATIC_TRIM_ANGLE        :: 0x320F
PLATFORM_ANGLE_MAX_VERSION_MAJOR_ANGLE            :: 0x3204
PLATFORM_ANGLE_MAX_VERSION_MINOR_ANGLE            :: 0x3205
PLATFORM_ANGLE_NATIVE_PLATFORM_TYPE_ANGLE         :: 0x348F
PLATFORM_ANGLE_TYPE_ANGLE                         :: 0x3203
PLATFORM_ANGLE_TYPE_D3D11_ANGLE                   :: 0x3208
PLATFORM_ANGLE_TYPE_D3D9_ANGLE                    :: 0x3207
PLATFORM_ANGLE_TYPE_DEFAULT_ANGLE                 :: 0x3206
PLATFORM_ANGLE_TYPE_METAL_ANGLE                   :: 0x3489
PLATFORM_ANGLE_TYPE_NULL_ANGLE                    :: 0x33AE
PLATFORM_ANGLE_TYPE_OPENGLES_ANGLE                :: 0x320E
PLATFORM_ANGLE_TYPE_OPENGL_ANGLE                  :: 0x320D
PLATFORM_ANGLE_TYPE_VULKAN_ANGLE                  :: 0x3450
PLATFORM_ANGLE_TYPE_WEBGPU_ANGLE                  :: 0x34DD
PLATFORM_ANGLE_VULKAN_DEVICE_UUID_ANGLE           :: 0x34F0
PLATFORM_ANGLE_VULKAN_DRIVER_ID_ANGLE             :: 0x34F2
PLATFORM_ANGLE_VULKAN_DRIVER_UUID_ANGLE           :: 0x34F1
PLATFORM_ANGLE_WEBGPU_DEVICE_ANGLE                :: 0x34F6
PLATFORM_ANGLE_WEBGPU_INSTANCE_ANGLE              :: 0x34F7
PLATFORM_VULKAN_DISPLAY_MODE_HEADLESS_ANGLE       :: 0x34A5
PLATFORM_VULKAN_DISPLAY_MODE_SIMPLE_ANGLE         :: 0x34A4
POWER_PREFERENCE_ANGLE                            :: 0x3482
PROGRAM_CACHE_KEY_LENGTH_ANGLE                    :: 0x3456
PROGRAM_CACHE_RESIZE_ANGLE                        :: 0x3457
PROGRAM_CACHE_SIZE_ANGLE                          :: 0x3455
PROGRAM_CACHE_TRIM_ANGLE                          :: 0x3458
RENDERER_STRING_ANGLE                             :: 0x34F9
ROBUST_RESOURCE_INITIALIZATION_ANGLE              :: 0x3453
SOFTWARE_DISPLAY_ANGLE                            :: NativeDisplayType(uintptr(max(uintptr)))
SURFACE_ORIENTATION_ANGLE                         :: 0x33A8
SURFACE_ORIENTATION_INVERT_X_ANGLE                :: 0x0001
SURFACE_ORIENTATION_INVERT_Y_ANGLE                :: 0x0002
SWAP_INTERVAL_ANGLE                               :: 0x322F
SYNC_GLOBAL_FENCE_ANGLE                           :: 0x34DE
SYNC_METAL_COMMANDS_SCHEDULED_ANGLE               :: 0x34E0
SYNC_METAL_SHARED_EVENT_ANGLE                     :: 0x34D8
SYNC_METAL_SHARED_EVENT_OBJECT_ANGLE              :: 0x34D9
SYNC_METAL_SHARED_EVENT_SIGNALED_ANGLE            :: 0x34DC
SYNC_METAL_SHARED_EVENT_SIGNAL_VALUE_HI_ANGLE     :: 0x34DB
SYNC_METAL_SHARED_EVENT_SIGNAL_VALUE_LO_ANGLE     :: 0x34DA
TEXTURE_INTERNAL_FORMAT_ANGLE                     :: 0x345D
TEXTURE_OFFSET_X_ANGLE                            :: 0x3490
TEXTURE_OFFSET_Y_ANGLE                            :: 0x3491
TEXTURE_RECTANGLE_ANGLE                           :: 0x345B
TEXTURE_TYPE_ANGLE                                :: 0x345C
VULKAN_DEVICE_ANGLE                               :: 0x34AC
VULKAN_DEVICE_EXTENSIONS_ANGLE                    :: 0x34AD
VULKAN_FEATURES_ANGLE                             :: 0x34AE
VULKAN_GET_INSTANCE_PROC_ADDR                     :: 0x34D1
VULKAN_IMAGE_ANGLE                                :: 0x34D3
VULKAN_IMAGE_CREATE_INFO_HI_ANGLE                 :: 0x34D4
VULKAN_IMAGE_CREATE_INFO_LO_ANGLE                 :: 0x34D5
VULKAN_INSTANCE_ANGLE                             :: 0x34A9
VULKAN_INSTANCE_EXTENSIONS_ANGLE                  :: 0x34AA
VULKAN_PHYSICAL_DEVICE_ANGLE                      :: 0x34AB
VULKAN_QUEUE_ANGLE                                :: 0x34AF
VULKAN_QUEUE_FAMILIY_INDEX_ANGLE                  :: 0x34D0
VULKAN_VERSION_ANGLE                              :: 0x34A8
WEBGPU_ADAPTER_ANGLE                              :: 0x34F4
WEBGPU_DEVICE_ANGLE                               :: 0x34F3
WEBGPU_TEXTURE_ANGLE                              :: 0x34F5
X11_VISUAL_ID_ANGLE                               :: 0x33A3

// Functions

@(private)
impl_AcquireExternalContextANGLE: proc "c" (dpy: Display, drawAndRead: Surface)

AcquireExternalContextANGLE :: proc "c" (dpy: Display, drawAndRead: Surface) {
    if impl_AcquireExternalContextANGLE == nil {
        if !load_extension_proc(
            &impl_AcquireExternalContextANGLE,
            "eglAcquireExternalContextANGLE",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglAcquireExternalContextANGLE",
            )
        }
    }
    impl_AcquireExternalContextANGLE(dpy, drawAndRead)
}

@(private)
impl_CopyMetalSharedEventANGLE: proc "c" (dpy: Display, sync: Sync) -> rawptr

CopyMetalSharedEventANGLE :: proc "c" (dpy: Display, sync: Sync) -> rawptr {
    if impl_CopyMetalSharedEventANGLE == nil {
        if !load_extension_proc(&impl_CopyMetalSharedEventANGLE, "eglCopyMetalSharedEventANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCopyMetalSharedEventANGLE",
            )
        }
    }
    return impl_CopyMetalSharedEventANGLE(dpy, sync)
}

@(private)
impl_CreateDeviceANGLE: proc "c" (
    device_type: i32,
    native_device: rawptr,
    attrib_list: ^Attrib,
) -> DeviceEXT

CreateDeviceANGLE :: proc "c" (
    device_type: i32,
    native_device: rawptr,
    attrib_list: ^Attrib,
) -> DeviceEXT {
    if impl_CreateDeviceANGLE == nil {
        if !load_extension_proc(&impl_CreateDeviceANGLE, "eglCreateDeviceANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateDeviceANGLE",
            )
        }
    }
    return impl_CreateDeviceANGLE(device_type, native_device, attrib_list)
}

@(private)
impl_CreateStreamProducerD3DTextureANGLE: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attrib_list: ^Attrib,
) -> b32

CreateStreamProducerD3DTextureANGLE :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attrib_list: ^Attrib,
) -> b32 {
    if impl_CreateStreamProducerD3DTextureANGLE == nil {
        if !load_extension_proc(
            &impl_CreateStreamProducerD3DTextureANGLE,
            "eglCreateStreamProducerD3DTextureANGLE",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateStreamProducerD3DTextureANGLE",
            )
        }
    }
    return impl_CreateStreamProducerD3DTextureANGLE(dpy, stream, attrib_list)
}

@(private)
impl_ExportVkImageANGLE: proc "c" (
    dpy: Display,
    image: Image,
    vk_image: rawptr,
    vk_image_create_info: rawptr,
) -> b32

ExportVkImageANGLE :: proc "c" (
    dpy: Display,
    image: Image,
    vk_image: rawptr,
    vk_image_create_info: rawptr,
) -> b32 {
    if impl_ExportVkImageANGLE == nil {
        if !load_extension_proc(&impl_ExportVkImageANGLE, "eglExportVkImageANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglExportVkImageANGLE",
            )
        }
    }
    return impl_ExportVkImageANGLE(dpy, image, vk_image, vk_image_create_info)
}

@(private)
impl_ForceGPUSwitchANGLE: proc "c" (dpy: Display, gpuIDHigh: i32, gpuIDLow: i32)

ForceGPUSwitchANGLE :: proc "c" (dpy: Display, gpuIDHigh: i32, gpuIDLow: i32) {
    if impl_ForceGPUSwitchANGLE == nil {
        if !load_extension_proc(&impl_ForceGPUSwitchANGLE, "eglForceGPUSwitchANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglForceGPUSwitchANGLE",
            )
        }
    }
    impl_ForceGPUSwitchANGLE(dpy, gpuIDHigh, gpuIDLow)
}

@(private)
impl_GetSyncValuesCHROMIUM: proc "c" (
    dpy: Display,
    surface: Surface,
    ust: ^Uint64KHR,
    msc: ^Uint64KHR,
    sbc: ^Uint64KHR,
) -> b32

GetSyncValuesCHROMIUM :: proc "c" (
    dpy: Display,
    surface: Surface,
    ust: ^Uint64KHR,
    msc: ^Uint64KHR,
    sbc: ^Uint64KHR,
) -> b32 {
    if impl_GetSyncValuesCHROMIUM == nil {
        if !load_extension_proc(&impl_GetSyncValuesCHROMIUM, "eglGetSyncValuesCHROMIUM") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetSyncValuesCHROMIUM",
            )
        }
    }
    return impl_GetSyncValuesCHROMIUM(dpy, surface, ust, msc, sbc)
}

@(private)
impl_HandleGPUSwitchANGLE: proc "c" (dpy: Display)

HandleGPUSwitchANGLE :: proc "c" (dpy: Display) {
    if impl_HandleGPUSwitchANGLE == nil {
        if !load_extension_proc(&impl_HandleGPUSwitchANGLE, "eglHandleGPUSwitchANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglHandleGPUSwitchANGLE",
            )
        }
    }
    impl_HandleGPUSwitchANGLE(dpy)
}

@(private)
impl_LockVulkanQueueANGLE: proc "c" (dpy: Display)

LockVulkanQueueANGLE :: proc "c" (dpy: Display) {
    if impl_LockVulkanQueueANGLE == nil {
        if !load_extension_proc(&impl_LockVulkanQueueANGLE, "eglLockVulkanQueueANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglLockVulkanQueueANGLE",
            )
        }
    }
    impl_LockVulkanQueueANGLE(dpy)
}

@(private)
impl_LoseDeviceANGLE: proc "c" (dpy: Display) -> b32

LoseDeviceANGLE :: proc "c" (dpy: Display) -> b32 {
    if impl_LoseDeviceANGLE == nil {
        if !load_extension_proc(&impl_LoseDeviceANGLE, "eglLoseDeviceANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglLoseDeviceANGLE",
            )
        }
    }
    return impl_LoseDeviceANGLE(dpy)
}

@(private)
impl_PrepareSwapBuffersANGLE: proc "c" (dpy: Display, surface: Surface) -> b32

PrepareSwapBuffersANGLE :: proc "c" (dpy: Display, surface: Surface) -> b32 {
    if impl_PrepareSwapBuffersANGLE == nil {
        if !load_extension_proc(&impl_PrepareSwapBuffersANGLE, "eglPrepareSwapBuffersANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglPrepareSwapBuffersANGLE",
            )
        }
    }
    return impl_PrepareSwapBuffersANGLE(dpy, surface)
}

@(private)
impl_ProgramCacheGetAttribANGLE: proc "c" (dpy: Display, attrib: u32) -> i32

ProgramCacheGetAttribANGLE :: proc "c" (dpy: Display, attrib: u32) -> i32 {
    if impl_ProgramCacheGetAttribANGLE == nil {
        if !load_extension_proc(
            &impl_ProgramCacheGetAttribANGLE,
            "eglProgramCacheGetAttribANGLE",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglProgramCacheGetAttribANGLE",
            )
        }
    }
    return impl_ProgramCacheGetAttribANGLE(dpy, attrib)
}

@(private)
impl_ProgramCachePopulateANGLE: proc "c" (
    dpy: Display,
    key: rawptr,
    keysize: i32,
    binary: rawptr,
    binarysize: i32,
)

ProgramCachePopulateANGLE :: proc "c" (
    dpy: Display,
    key: rawptr,
    keysize: i32,
    binary: rawptr,
    binarysize: i32,
) {
    if impl_ProgramCachePopulateANGLE == nil {
        if !load_extension_proc(&impl_ProgramCachePopulateANGLE, "eglProgramCachePopulateANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglProgramCachePopulateANGLE",
            )
        }
    }
    impl_ProgramCachePopulateANGLE(dpy, key, keysize, binary, binarysize)
}

@(private)
impl_ProgramCacheQueryANGLE: proc "c" (
    dpy: Display,
    index: i32,
    key: rawptr,
    keysize: ^i32,
    binary: rawptr,
    binarysize: ^i32,
)

ProgramCacheQueryANGLE :: proc "c" (
    dpy: Display,
    index: i32,
    key: rawptr,
    keysize: ^i32,
    binary: rawptr,
    binarysize: ^i32,
) {
    if impl_ProgramCacheQueryANGLE == nil {
        if !load_extension_proc(&impl_ProgramCacheQueryANGLE, "eglProgramCacheQueryANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglProgramCacheQueryANGLE",
            )
        }
    }
    impl_ProgramCacheQueryANGLE(dpy, index, key, keysize, binary, binarysize)
}

@(private)
impl_ProgramCacheResizeANGLE: proc "c" (dpy: Display, limit: i32, mode: i32) -> i32

ProgramCacheResizeANGLE :: proc "c" (dpy: Display, limit: i32, mode: i32) -> i32 {
    if impl_ProgramCacheResizeANGLE == nil {
        if !load_extension_proc(&impl_ProgramCacheResizeANGLE, "eglProgramCacheResizeANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglProgramCacheResizeANGLE",
            )
        }
    }
    return impl_ProgramCacheResizeANGLE(dpy, limit, mode)
}

@(private)
impl_QueryDisplayAttribANGLE: proc "c" (dpy: Display, attribute: i32, value: ^Attrib) -> b32

QueryDisplayAttribANGLE :: proc "c" (dpy: Display, attribute: i32, value: ^Attrib) -> b32 {
    if impl_QueryDisplayAttribANGLE == nil {
        if !load_extension_proc(&impl_QueryDisplayAttribANGLE, "eglQueryDisplayAttribANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDisplayAttribANGLE",
            )
        }
    }
    return impl_QueryDisplayAttribANGLE(dpy, attribute, value)
}

@(private)
impl_QueryStringiANGLE: proc "c" (dpy: Display, name: i32, index: i32) -> cstring

QueryStringiANGLE :: proc "c" (dpy: Display, name: i32, index: i32) -> cstring {
    if impl_QueryStringiANGLE == nil {
        if !load_extension_proc(&impl_QueryStringiANGLE, "eglQueryStringiANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryStringiANGLE",
            )
        }
    }
    return impl_QueryStringiANGLE(dpy, name, index)
}

@(private)
impl_ReacquireHighPowerGPUANGLE: proc "c" (dpy: Display, ctx: Context)

ReacquireHighPowerGPUANGLE :: proc "c" (dpy: Display, ctx: Context) {
    if impl_ReacquireHighPowerGPUANGLE == nil {
        if !load_extension_proc(
            &impl_ReacquireHighPowerGPUANGLE,
            "eglReacquireHighPowerGPUANGLE",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglReacquireHighPowerGPUANGLE",
            )
        }
    }
    impl_ReacquireHighPowerGPUANGLE(dpy, ctx)
}

@(private)
impl_ReleaseDeviceANGLE: proc "c" (device: DeviceEXT) -> b32

ReleaseDeviceANGLE :: proc "c" (device: DeviceEXT) -> b32 {
    if impl_ReleaseDeviceANGLE == nil {
        if !load_extension_proc(&impl_ReleaseDeviceANGLE, "eglReleaseDeviceANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglReleaseDeviceANGLE",
            )
        }
    }
    return impl_ReleaseDeviceANGLE(device)
}

@(private)
impl_ReleaseExternalContextANGLE: proc "c" (dpy: Display)

ReleaseExternalContextANGLE :: proc "c" (dpy: Display) {
    if impl_ReleaseExternalContextANGLE == nil {
        if !load_extension_proc(
            &impl_ReleaseExternalContextANGLE,
            "eglReleaseExternalContextANGLE",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglReleaseExternalContextANGLE",
            )
        }
    }
    impl_ReleaseExternalContextANGLE(dpy)
}

@(private)
impl_ReleaseHighPowerGPUANGLE: proc "c" (dpy: Display, ctx: Context)

ReleaseHighPowerGPUANGLE :: proc "c" (dpy: Display, ctx: Context) {
    if impl_ReleaseHighPowerGPUANGLE == nil {
        if !load_extension_proc(&impl_ReleaseHighPowerGPUANGLE, "eglReleaseHighPowerGPUANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglReleaseHighPowerGPUANGLE",
            )
        }
    }
    impl_ReleaseHighPowerGPUANGLE(dpy, ctx)
}

@(private)
impl_SetValidationEnabledANGLE: proc "c" (validationState: b32)

SetValidationEnabledANGLE :: proc "c" (validationState: b32) {
    if impl_SetValidationEnabledANGLE == nil {
        if !load_extension_proc(&impl_SetValidationEnabledANGLE, "eglSetValidationEnabledANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSetValidationEnabledANGLE",
            )
        }
    }
    impl_SetValidationEnabledANGLE(validationState)
}

@(private)
impl_StreamPostD3DTextureANGLE: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    texture: rawptr,
    attrib_list: ^Attrib,
) -> b32

StreamPostD3DTextureANGLE :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    texture: rawptr,
    attrib_list: ^Attrib,
) -> b32 {
    if impl_StreamPostD3DTextureANGLE == nil {
        if !load_extension_proc(&impl_StreamPostD3DTextureANGLE, "eglStreamPostD3DTextureANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamPostD3DTextureANGLE",
            )
        }
    }
    return impl_StreamPostD3DTextureANGLE(dpy, stream, texture, attrib_list)
}

@(private)
impl_UnlockVulkanQueueANGLE: proc "c" (dpy: Display)

UnlockVulkanQueueANGLE :: proc "c" (dpy: Display) {
    if impl_UnlockVulkanQueueANGLE == nil {
        if !load_extension_proc(&impl_UnlockVulkanQueueANGLE, "eglUnlockVulkanQueueANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglUnlockVulkanQueueANGLE",
            )
        }
    }
    impl_UnlockVulkanQueueANGLE(dpy)
}

@(private)
impl_WaitUntilWorkScheduledANGLE: proc "c" (dpy: Display)

WaitUntilWorkScheduledANGLE :: proc "c" (dpy: Display) {
    if impl_WaitUntilWorkScheduledANGLE == nil {
        if !load_extension_proc(
            &impl_WaitUntilWorkScheduledANGLE,
            "eglWaitUntilWorkScheduledANGLE",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglWaitUntilWorkScheduledANGLE",
            )
        }
    }
    impl_WaitUntilWorkScheduledANGLE(dpy)
}
