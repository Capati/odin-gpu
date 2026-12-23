// EGL extension bindings from the Khronos EGL Registry (eglext.h, 2026-11-17).
// Extension entry points are resolved lazily through eglGetProcAddress and
// trap with a descriptive message when the implementation does not provide them.
package egl

// Types

SyncKHR                 :: distinct rawptr
AttribKHR               :: Attrib
LabelKHR                :: distinct rawptr
ObjectKHR               :: distinct rawptr
TimeKHR                 :: u64
ImageKHR                :: distinct rawptr
StreamKHR               :: distinct rawptr
Uint64KHR               :: u64
NativeFileDescriptorKHR :: i32
SizeiANDROID            :: int
NsecsANDROID            :: i64
DeviceEXT               :: distinct rawptr
OutputLayerEXT          :: distinct rawptr
OutputPortEXT           :: distinct rawptr
SyncNV                  :: distinct rawptr
TimeNV                  :: u64
Uint64NV                :: u64

ClientPixmapHI :: struct {
    pData:   rawptr,
    iWidth:  i32,
    iHeight: i32,
    iStride: i32,
}

DebugProcKHR :: #type proc "c" (
    error: u32,
    command: cstring,
    messageType: i32,
    threadLabel: LabelKHR,
    objectLabel: LabelKHR,
    message: cstring,
)

SetBlobFuncANDROID :: #type proc "c" (
    key: rawptr,
    key_size: SizeiANDROID,
    value: rawptr,
    value_size: SizeiANDROID,
)

GetBlobFuncANDROID :: #type proc "c" (
    key: rawptr,
    key_size: SizeiANDROID,
    value: rawptr,
    value_size: SizeiANDROID,
) -> SizeiANDROID

// Kept for compatibility with the previous hand-written extension declarations.
PFNEGLCREATESYNC64KHRPROC :: #type proc "c" (
    dpy: Display,
    type: u32,
    attrib_list: ^AttribKHR,
) -> SyncKHR

DebugMessageControlKHRType :: #type proc "c" (callback: DebugProcKHR, attrib_list: ^Attrib) -> i32


// Constants

ALLOC_NEW_DISPLAY_EXT                          :: 0x3379
ALREADY_SIGNALED_NV                            :: 0x30EA
AUTO_STEREO_NV                                 :: 0x3136
BAD_DEVICE_EXT                                 :: 0x322B
BAD_OUTPUT_LAYER_EXT                           :: 0x322D
BAD_OUTPUT_PORT_EXT                            :: 0x322E
BAD_STATE_KHR                                  :: 0x321C
BAD_STREAM_KHR                                 :: 0x321B
BITMAP_ORIGIN_KHR                              :: 0x30C8
BITMAP_PITCH_KHR                               :: 0x30C7
BITMAP_PIXEL_ALPHA_OFFSET_KHR                  :: 0x30CC
BITMAP_PIXEL_BLUE_OFFSET_KHR                   :: 0x30CB
BITMAP_PIXEL_GREEN_OFFSET_KHR                  :: 0x30CA
BITMAP_PIXEL_LUMINANCE_OFFSET_KHR              :: 0x30CD
BITMAP_PIXEL_RED_OFFSET_KHR                    :: 0x30C9
BITMAP_PIXEL_SIZE_KHR                          :: 0x3110
BITMAP_POINTER_KHR                             :: 0x30C6
BOTTOM_NV                                      :: 0x336E
BUFFER_AGE_EXT                                 :: 0x313D
BUFFER_AGE_KHR                                 :: 0x313D
CLIENT_PIXMAP_POINTER_HI                       :: 0x8F74
CL_EVENT_HANDLE_KHR                            :: 0x309C
COLOR_ARGB_HI                                  :: 0x8F73
COLOR_COMPONENT_TYPE_EXT                       :: 0x3339
COLOR_COMPONENT_TYPE_FIXED_EXT                 :: 0x333A
COLOR_COMPONENT_TYPE_FLOAT_EXT                 :: 0x333B
COLOR_COMPONENT_TYPE_INTEGER_ARM               :: 0x3288
COLOR_COMPONENT_TYPE_UNSIGNED_INTEGER_ARM      :: 0x3287
COLOR_FORMAT_HI                                :: 0x8F70
COLOR_RGBA_HI                                  :: 0x8F72
COLOR_RGB_HI                                   :: 0x8F71
COMPOSITE_DEADLINE_ANDROID                     :: 0x3431
COMPOSITE_INTERVAL_ANDROID                     :: 0x3432
COMPOSITE_TO_PRESENT_LATENCY_ANDROID           :: 0x3433
COMPOSITION_LATCH_TIME_ANDROID                 :: 0x3436
COMPOSITOR_DROP_NEWEST_FRAME_EXT               :: 0x3462
COMPOSITOR_KEEP_NEWEST_FRAME_EXT               :: 0x3463
CONDITION_SATISFIED_KHR                        :: 0x30F6
CONDITION_SATISFIED_NV                         :: 0x30EC
CONFIG_SELECT_GROUP_EXT                        :: 0x34C0
CONFORMANT_KHR                                 :: 0x3042
CONSUMER_ACQUIRE_TIMEOUT_USEC_KHR              :: 0x321E
CONSUMER_AUTO_ORIENTATION_NV                   :: 0x3369
CONSUMER_FRAME_KHR                             :: 0x3213
CONSUMER_LATENCY_USEC_KHR                      :: 0x3210
CONSUMER_MAX_FRAME_HINT_NV                     :: 0x3338
CONSUMER_METADATA_NV                           :: 0x3254
CONTEXT_FLAGS_KHR                              :: 0x30FC
CONTEXT_MAJOR_VERSION_KHR                      :: 0x3098
CONTEXT_MINOR_VERSION_KHR                      :: 0x30FB
CONTEXT_OPENGL_COMPATIBILITY_PROFILE_BIT_KHR   :: 0x00000002
CONTEXT_OPENGL_CORE_PROFILE_BIT_KHR            :: 0x00000001
CONTEXT_OPENGL_DEBUG_BIT_KHR                   :: 0x00000001
CONTEXT_OPENGL_FORWARD_COMPATIBLE_BIT_KHR      :: 0x00000002
CONTEXT_OPENGL_NO_ERROR_KHR                    :: 0x31B3
CONTEXT_OPENGL_PROFILE_MASK_KHR                :: 0x30FD
CONTEXT_OPENGL_RESET_NOTIFICATION_STRATEGY_EXT :: 0x3138
CONTEXT_OPENGL_RESET_NOTIFICATION_STRATEGY_KHR :: 0x31BD
CONTEXT_OPENGL_ROBUST_ACCESS_BIT_KHR           :: 0x00000004
CONTEXT_OPENGL_ROBUST_ACCESS_EXT               :: 0x30BF
CONTEXT_PRIORITY_HIGH_IMG                      :: 0x3101
CONTEXT_PRIORITY_LEVEL_IMG                     :: 0x3100
CONTEXT_PRIORITY_LOW_IMG                       :: 0x3103
CONTEXT_PRIORITY_MEDIUM_IMG                    :: 0x3102
CONTEXT_PRIORITY_REALTIME_NV                   :: 0x3357
CONTEXT_RELEASE_BEHAVIOR_FLUSH_KHR             :: 0x2098
CONTEXT_RELEASE_BEHAVIOR_KHR                   :: 0x2097
CONTEXT_RELEASE_BEHAVIOR_NONE_KHR              :: 0
COVERAGE_BUFFERS_NV                            :: 0x30E0
COVERAGE_SAMPLES_NV                            :: 0x30E1
COVERAGE_SAMPLE_RESOLVE_DEFAULT_NV             :: 0x3132
COVERAGE_SAMPLE_RESOLVE_NONE_NV                :: 0x3133
COVERAGE_SAMPLE_RESOLVE_NV                     :: 0x3131
CTA861_3_MAX_CONTENT_LIGHT_LEVEL_EXT           :: 0x3360
CTA861_3_MAX_FRAME_AVERAGE_LEVEL_EXT           :: 0x3361
CUDA_DEVICE_NV                                 :: 0x323A
CUDA_EVENT_HANDLE_NV                           :: 0x323B
D3D11_DEVICE_ANGLE                             :: 0x33A1
D3D9_DEVICE_ANGLE                              :: 0x33A0
D3D_TEXTURE_2D_SHARE_HANDLE_ANGLE              :: 0x3200
DEBUG_CALLBACK_KHR                             :: 0x33B8
DEBUG_MSG_CRITICAL_KHR                         :: 0x33B9
DEBUG_MSG_ERROR_KHR                            :: 0x33BA
DEBUG_MSG_INFO_KHR                             :: 0x33BC
DEBUG_MSG_WARN_KHR                             :: 0x33BB
DEPTH_ENCODING_NONE_NV                         :: 0
DEPTH_ENCODING_NONLINEAR_NV                    :: 0x30E3
DEPTH_ENCODING_NV                              :: 0x30E2
DEQUEUE_READY_TIME_ANDROID                     :: 0x343B
DEVICE_EXT                                     :: 0x322C
DEVICE_TYPE_CPU_EXT                            :: 0x3594
DEVICE_TYPE_DISCRETE_GPU_EXT                   :: 0x3593
DEVICE_TYPE_EXT                                :: 0x3590
DEVICE_TYPE_INTEGRATED_GPU_EXT                 :: 0x3592
DEVICE_TYPE_OTHER_EXT                          :: 0x3591
DEVICE_UUID_EXT                                :: 0x335C
DISCARD_SAMPLES_ARM                            :: 0x3286
DISPLAY_PRESENT_TIME_ANDROID                   :: 0x343A
DMA_BUF_PLANE0_FD_EXT                          :: 0x3272
DMA_BUF_PLANE0_MODIFIER_HI_EXT                 :: 0x3444
DMA_BUF_PLANE0_MODIFIER_LO_EXT                 :: 0x3443
DMA_BUF_PLANE0_OFFSET_EXT                      :: 0x3273
DMA_BUF_PLANE0_PITCH_EXT                       :: 0x3274
DMA_BUF_PLANE1_FD_EXT                          :: 0x3275
DMA_BUF_PLANE1_MODIFIER_HI_EXT                 :: 0x3446
DMA_BUF_PLANE1_MODIFIER_LO_EXT                 :: 0x3445
DMA_BUF_PLANE1_OFFSET_EXT                      :: 0x3276
DMA_BUF_PLANE1_PITCH_EXT                       :: 0x3277
DMA_BUF_PLANE2_FD_EXT                          :: 0x3278
DMA_BUF_PLANE2_MODIFIER_HI_EXT                 :: 0x3448
DMA_BUF_PLANE2_MODIFIER_LO_EXT                 :: 0x3447
DMA_BUF_PLANE2_OFFSET_EXT                      :: 0x3279
DMA_BUF_PLANE2_PITCH_EXT                       :: 0x327A
DMA_BUF_PLANE3_FD_EXT                          :: 0x3440
DMA_BUF_PLANE3_MODIFIER_HI_EXT                 :: 0x344A
DMA_BUF_PLANE3_MODIFIER_LO_EXT                 :: 0x3449
DMA_BUF_PLANE3_OFFSET_EXT                      :: 0x3441
DMA_BUF_PLANE3_PITCH_EXT                       :: 0x3442
DRIVER_NAME_EXT                                :: 0x335E
DRIVER_UUID_EXT                                :: 0x335D
DRM_BUFFER_FORMAT_ARGB32_MESA                  :: 0x31D2
DRM_BUFFER_FORMAT_MESA                         :: 0x31D0
DRM_BUFFER_MESA                                :: 0x31D3
DRM_BUFFER_STRIDE_MESA                         :: 0x31D4
DRM_BUFFER_USE_CURSOR_MESA                     :: 0x00000004
DRM_BUFFER_USE_MESA                            :: 0x31D1
DRM_BUFFER_USE_SCANOUT_MESA                    :: 0x00000001
DRM_BUFFER_USE_SHARE_MESA                      :: 0x00000002
DRM_CONNECTOR_EXT                              :: 0x3236
DRM_CRTC_EXT                                   :: 0x3234
DRM_DEVICE_FILE_EXT                            :: 0x3233
DRM_MASTER_FD_EXT                              :: 0x333C
DRM_PLANE_EXT                                  :: 0x3235
DRM_RENDER_NODE_FILE_EXT                       :: 0x3377
EXTERNAL_REF_ID_EXT                            :: 0x3461
FIRST_COMPOSITION_GPU_FINISHED_TIME_ANDROID    :: 0x3439
FIRST_COMPOSITION_START_TIME_ANDROID           :: 0x3437
FIXED_SIZE_ANGLE                               :: 0x3201
FOREVER_KHR                                    :: max(u64)
FOREVER_NV                                     :: max(u64)
FORMAT_RGBA_8888_EXACT_KHR                     :: 0x30C2
FORMAT_RGBA_8888_KHR                           :: 0x30C3
FORMAT_RGB_565_EXACT_KHR                       :: 0x30C0
FORMAT_RGB_565_KHR                             :: 0x30C1
FRAMEBUFFER_TARGET_ANDROID                     :: 0x3147
FRONT_BUFFER_AUTO_REFRESH_ANDROID              :: 0x314C
FRONT_BUFFER_EXT                               :: 0x3464
GENERATE_RESET_ON_VIDEO_MEMORY_PURGE_NV        :: 0x334C
GL_COLORSPACE_BT2020_HLG_EXT                   :: 0x3540
GL_COLORSPACE_BT2020_LINEAR_EXT                :: 0x333F
GL_COLORSPACE_BT2020_PQ_EXT                    :: 0x3340
GL_COLORSPACE_DEFAULT_EXT                      :: 0x314D
GL_COLORSPACE_DISPLAY_P3_EXT                   :: 0x3363
GL_COLORSPACE_DISPLAY_P3_LINEAR_EXT            :: 0x3362
GL_COLORSPACE_DISPLAY_P3_PASSTHROUGH_EXT       :: 0x3490
GL_COLORSPACE_KHR                              :: 0x309D
GL_COLORSPACE_LINEAR_KHR                       :: 0x308A
GL_COLORSPACE_SCRGB_EXT                        :: 0x3351
GL_COLORSPACE_SCRGB_LINEAR_EXT                 :: 0x3350
GL_COLORSPACE_SRGB_KHR                         :: 0x3089
GL_RENDERBUFFER_KHR                            :: 0x30B9
GL_TEXTURE_2D_KHR                              :: 0x30B1
GL_TEXTURE_3D_KHR                              :: 0x30B2
GL_TEXTURE_CUBE_MAP_NEGATIVE_X_KHR             :: 0x30B4
GL_TEXTURE_CUBE_MAP_NEGATIVE_Y_KHR             :: 0x30B6
GL_TEXTURE_CUBE_MAP_NEGATIVE_Z_KHR             :: 0x30B8
GL_TEXTURE_CUBE_MAP_POSITIVE_X_KHR             :: 0x30B3
GL_TEXTURE_CUBE_MAP_POSITIVE_Y_KHR             :: 0x30B5
GL_TEXTURE_CUBE_MAP_POSITIVE_Z_KHR             :: 0x30B7
GL_TEXTURE_LEVEL_KHR                           :: 0x30BC
GL_TEXTURE_ZOFFSET_KHR                         :: 0x30BD
IMAGE_PRESERVED_KHR                            :: 0x30D2
IMPORT_EXPLICIT_SYNC_EXT                       :: 0x3472
IMPORT_IMPLICIT_SYNC_EXT                       :: 0x3471
IMPORT_SYNC_TYPE_EXT                           :: 0x3470
ITU_REC2020_EXT                                :: 0x3281
ITU_REC601_EXT                                 :: 0x327F
ITU_REC709_EXT                                 :: 0x3280
LAST_COMPOSITION_START_TIME_ANDROID            :: 0x3438
LEFT_NV                                        :: 0x336B
LINUX_DMA_BUF_EXT                              :: 0x3270
LINUX_DRM_FOURCC_EXT                           :: 0x3271
LOCK_SURFACE_BIT_KHR                           :: 0x0080
LOCK_USAGE_HINT_KHR                            :: 0x30C5
LOSE_CONTEXT_ON_RESET_EXT                      :: 0x31BF
LOSE_CONTEXT_ON_RESET_KHR                      :: 0x31BF
LOWER_LEFT_KHR                                 :: 0x30CE
MAP_PRESERVE_PIXELS_KHR                        :: 0x30C4
MATCH_FORMAT_KHR                               :: 0x3043
MAX_STREAM_METADATA_BLOCKS_NV                  :: 0x3250
MAX_STREAM_METADATA_BLOCK_SIZE_NV              :: 0x3251
MAX_STREAM_METADATA_TOTAL_SIZE_NV              :: 0x3252
METADATA0_SIZE_NV                              :: 0x3255
METADATA0_TYPE_NV                              :: 0x3259
METADATA1_SIZE_NV                              :: 0x3256
METADATA1_TYPE_NV                              :: 0x325A
METADATA2_SIZE_NV                              :: 0x3257
METADATA2_TYPE_NV                              :: 0x325B
METADATA3_SIZE_NV                              :: 0x3258
METADATA3_TYPE_NV                              :: 0x325C
METADATA_SCALING_EXT                           :: 50000
MULTIVIEW_VIEW_COUNT_EXT                       :: 0x3134
MUTABLE_RENDER_BUFFER_BIT_KHR                  :: 0x1000
NATIVE_BUFFER_ANDROID                          :: 0x3140
NATIVE_BUFFER_MULTIPLANE_SEPARATE_IMG          :: 0x3105
NATIVE_BUFFER_PLANE_OFFSET_IMG                 :: 0x3106
NATIVE_BUFFER_QNX                              :: 0x3551
NATIVE_BUFFER_TIZEN                            :: 0x32A0
NATIVE_BUFFER_USAGE_ANDROID                    :: 0x3143
NATIVE_BUFFER_USAGE_PROTECTED_BIT_ANDROID      :: 0x00000001
NATIVE_BUFFER_USAGE_RENDERBUFFER_BIT_ANDROID   :: 0x00000002
NATIVE_BUFFER_USAGE_TEXTURE_BIT_ANDROID        :: 0x00000004
NATIVE_PIXMAP_KHR                              :: 0x30B0
NATIVE_SURFACE_TIZEN                           :: 0x32A1
NO_CONFIG_KHR                                  :: Config(uintptr(0))
NO_DEVICE_EXT                                  :: DeviceEXT(uintptr(0))
NO_FILE_DESCRIPTOR_KHR                         :: NativeFileDescriptorKHR(-1)
NO_IMAGE_KHR                                   :: ImageKHR(uintptr(0))
NO_NATIVE_FENCE_FD_ANDROID                     :: -1
NO_OUTPUT_LAYER_EXT                            :: OutputLayerEXT(uintptr(0))
NO_OUTPUT_PORT_EXT                             :: OutputPortEXT(uintptr(0))
NO_RESET_NOTIFICATION_EXT                      :: 0x31BE
NO_RESET_NOTIFICATION_KHR                      :: 0x31BE
NO_STREAM_KHR                                  :: StreamKHR(uintptr(0))
NO_SYNC_KHR                                    :: SyncKHR(uintptr(0))
NO_SYNC_NV                                     :: SyncNV(uintptr(0))
OBJECT_CONTEXT_KHR                             :: 0x33B2
OBJECT_DISPLAY_KHR                             :: 0x33B1
OBJECT_IMAGE_KHR                               :: 0x33B4
OBJECT_STREAM_KHR                              :: 0x33B6
OBJECT_SURFACE_KHR                             :: 0x33B3
OBJECT_SYNC_KHR                                :: 0x33B5
OBJECT_THREAD_KHR                              :: 0x33B0
OPENGL_ES3_BIT_KHR                             :: 0x00000040
OPENWF_DEVICE_EXT                              :: 0x333D
OPENWF_DEVICE_ID_EXT                           :: 0x3237
OPENWF_PIPELINE_ID_EXT                         :: 0x3238
OPENWF_PORT_ID_EXT                             :: 0x3239
OPTIMAL_FORMAT_BIT_KHR                         :: 0x0100
PENDING_FRAME_NV                               :: 0x3329
PENDING_METADATA_NV                            :: 0x3328
PLATFORM_ANDROID_KHR                           :: 0x3141
PLATFORM_DEVICE_EXT                            :: 0x313F
PLATFORM_GBM_KHR                               :: 0x31D7
PLATFORM_GBM_MESA                              :: 0x31D7
PLATFORM_SCREEN_QNX                            :: 0x3550
PLATFORM_SURFACELESS_MESA                      :: 0x31DD
PLATFORM_WAYLAND_EXT                           :: 0x31D8
PLATFORM_WAYLAND_KHR                           :: 0x31D8
PLATFORM_X11_EXT                               :: 0x31D5
PLATFORM_X11_KHR                               :: 0x31D5
PLATFORM_X11_SCREEN_EXT                        :: 0x31D6
PLATFORM_X11_SCREEN_KHR                        :: 0x31D6
PLATFORM_XCB_EXT                               :: 0x31DC
PLATFORM_XCB_SCREEN_EXT                        :: 0x31DE
POST_SUB_BUFFER_SUPPORTED_NV                   :: 0x30BE
PRESENT_OPAQUE_EXT                             :: 0x31DF
PRIMARY_COMPOSITOR_CONTEXT_EXT                 :: 0x3460
PRODUCER_AUTO_ORIENTATION_NV                   :: 0x336A
PRODUCER_FRAME_KHR                             :: 0x3212
PRODUCER_MAX_FRAME_HINT_NV                     :: 0x3337
PRODUCER_METADATA_NV                           :: 0x3253
PROTECTED_CONTENT_EXT                          :: 0x32C0
QUADRUPLE_BUFFER_NV                            :: 0x3231
READS_DONE_TIME_ANDROID                        :: 0x343C
READ_SURFACE_BIT_KHR                           :: 0x0001
RECORDABLE_ANDROID                             :: 0x3142
RENDERER_EXT                                   :: 0x335F
RENDERING_COMPLETE_TIME_ANDROID                :: 0x3435
REQUESTED_PRESENT_TIME_ANDROID                 :: 0x3434
RIGHT_NV                                       :: 0x336C
SAMPLE_RANGE_HINT_EXT                          :: 0x327C
SIGNALED_KHR                                   :: 0x30F2
SIGNALED_NV                                    :: 0x30E8
SMPTE2086_DISPLAY_PRIMARY_BX_EXT               :: 0x3345
SMPTE2086_DISPLAY_PRIMARY_BY_EXT               :: 0x3346
SMPTE2086_DISPLAY_PRIMARY_GX_EXT               :: 0x3343
SMPTE2086_DISPLAY_PRIMARY_GY_EXT               :: 0x3344
SMPTE2086_DISPLAY_PRIMARY_RX_EXT               :: 0x3341
SMPTE2086_DISPLAY_PRIMARY_RY_EXT               :: 0x3342
SMPTE2086_MAX_LUMINANCE_EXT                    :: 0x3349
SMPTE2086_MIN_LUMINANCE_EXT                    :: 0x334A
SMPTE2086_WHITE_POINT_X_EXT                    :: 0x3347
SMPTE2086_WHITE_POINT_Y_EXT                    :: 0x3348
SOCKET_HANDLE_NV                               :: 0x324C
SOCKET_TYPE_INET_NV                            :: 0x324F
SOCKET_TYPE_NV                                 :: 0x324D
SOCKET_TYPE_UNIX_NV                            :: 0x324E
STREAM_BIT_KHR                                 :: 0x0800
STREAM_CONSUMER_IMAGE_NV                       :: 0x3373
STREAM_CONSUMER_IMAGE_USE_SCANOUT_NV           :: 0x3378
STREAM_CONSUMER_NV                             :: 0x3248
STREAM_CROSS_DISPLAY_NV                        :: 0x334E
STREAM_CROSS_OBJECT_NV                         :: 0x334D
STREAM_CROSS_PARTITION_NV                      :: 0x323F
STREAM_CROSS_PROCESS_NV                        :: 0x3245
STREAM_CROSS_SYSTEM_NV                         :: 0x334F
STREAM_DMA_NV                                  :: 0x3371
STREAM_DMA_SERVER_NV                           :: 0x3372
STREAM_ENDPOINT_NV                             :: 0x3243
STREAM_FIFO_LENGTH_KHR                         :: 0x31FC
STREAM_FIFO_SYNCHRONOUS_NV                     :: 0x3336
STREAM_FRAME_MAJOR_AXIS_NV                     :: 0x3368
STREAM_FRAME_ORIGIN_X_NV                       :: 0x3366
STREAM_FRAME_ORIGIN_Y_NV                       :: 0x3367
STREAM_IMAGE_ADD_NV                            :: 0x3374
STREAM_IMAGE_AVAILABLE_NV                      :: 0x3376
STREAM_IMAGE_REMOVE_NV                         :: 0x3375
STREAM_LOCAL_NV                                :: 0x3244
STREAM_PRODUCER_NV                             :: 0x3247
STREAM_PROTOCOL_FD_NV                          :: 0x3246
STREAM_PROTOCOL_NV                             :: 0x3242
STREAM_PROTOCOL_SOCKET_NV                      :: 0x324B
STREAM_STATE_CONNECTING_KHR                    :: 0x3216
STREAM_STATE_CREATED_KHR                       :: 0x3215
STREAM_STATE_DISCONNECTED_KHR                  :: 0x321A
STREAM_STATE_EMPTY_KHR                         :: 0x3217
STREAM_STATE_INITIALIZING_NV                   :: 0x3240
STREAM_STATE_KHR                               :: 0x3214
STREAM_STATE_NEW_FRAME_AVAILABLE_KHR           :: 0x3218
STREAM_STATE_OLD_FRAME_AVAILABLE_KHR           :: 0x3219
STREAM_TIME_CONSUMER_KHR                       :: 0x31FE
STREAM_TIME_NOW_KHR                            :: 0x31FD
STREAM_TIME_PENDING_NV                         :: 0x332A
STREAM_TIME_PRODUCER_KHR                       :: 0x31FF
STREAM_TYPE_NV                                 :: 0x3241
SUPPORT_RESET_NV                               :: 0x3334
SUPPORT_REUSE_NV                               :: 0x3335
SURFACE_COMPRESSION_EXT                        :: 0x34B0
SURFACE_COMPRESSION_FIXED_RATE_10BPC_EXT       :: 0x34BD
SURFACE_COMPRESSION_FIXED_RATE_11BPC_EXT       :: 0x34BE
SURFACE_COMPRESSION_FIXED_RATE_12BPC_EXT       :: 0x34BF
SURFACE_COMPRESSION_FIXED_RATE_1BPC_EXT        :: 0x34B4
SURFACE_COMPRESSION_FIXED_RATE_2BPC_EXT        :: 0x34B5
SURFACE_COMPRESSION_FIXED_RATE_3BPC_EXT        :: 0x34B6
SURFACE_COMPRESSION_FIXED_RATE_4BPC_EXT        :: 0x34B7
SURFACE_COMPRESSION_FIXED_RATE_5BPC_EXT        :: 0x34B8
SURFACE_COMPRESSION_FIXED_RATE_6BPC_EXT        :: 0x34B9
SURFACE_COMPRESSION_FIXED_RATE_7BPC_EXT        :: 0x34BA
SURFACE_COMPRESSION_FIXED_RATE_8BPC_EXT        :: 0x34BB
SURFACE_COMPRESSION_FIXED_RATE_9BPC_EXT        :: 0x34BC
SURFACE_COMPRESSION_FIXED_RATE_DEFAULT_EXT     :: 0x34B2
SURFACE_COMPRESSION_FIXED_RATE_NONE_EXT        :: 0x34B1
SURFACE_COMPRESSION_PLANE1_EXT                 :: 0x328E
SURFACE_COMPRESSION_PLANE2_EXT                 :: 0x328F
SWAP_INTERVAL_EXT                              :: 0x322F
SWAP_TEARING_HINT_ASYNC_EXT                    :: 0x35A2
SWAP_TEARING_HINT_DEFAULT_EXT                  :: 0x35A3
SWAP_TEARING_HINT_EXT                          :: 0x35A0
SWAP_TEARING_HINT_VSYNC_EXT                    :: 0x35A1
SYNC_CLIENT_EXT                                :: 0x3364
SYNC_CLIENT_SIGNAL_EXT                         :: 0x3365
SYNC_CL_EVENT_COMPLETE_KHR                     :: 0x30FF
SYNC_CL_EVENT_KHR                              :: 0x30FE
SYNC_CONDITION_KHR                             :: 0x30F8
SYNC_CONDITION_NV                              :: 0x30EE
SYNC_CUDA_EVENT_COMPLETE_NV                    :: 0x323D
SYNC_CUDA_EVENT_NV                             :: 0x323C
SYNC_FENCE_KHR                                 :: 0x30F9
SYNC_FENCE_NV                                  :: 0x30EF
SYNC_FLUSH_COMMANDS_BIT_KHR                    :: 0x0001
SYNC_FLUSH_COMMANDS_BIT_NV                     :: 0x0001
SYNC_NATIVE_FENCE_ANDROID                      :: 0x3144
SYNC_NATIVE_FENCE_FD_ANDROID                   :: 0x3145
SYNC_NATIVE_FENCE_SIGNALED_ANDROID             :: 0x3146
SYNC_NEW_FRAME_NV                              :: 0x321F
SYNC_PRIOR_COMMANDS_COMPLETE_KHR               :: 0x30F0
SYNC_PRIOR_COMMANDS_COMPLETE_NV                :: 0x30E6
SYNC_PRIOR_COMMANDS_IMPLICIT_EXTERNAL_ARM      :: 0x328A
SYNC_REUSABLE_KHR                              :: 0x30FA
SYNC_STATUS_KHR                                :: 0x30F1
SYNC_STATUS_NV                                 :: 0x30E7
SYNC_TYPE_KHR                                  :: 0x30F7
SYNC_TYPE_NV                                   :: 0x30ED
TELEMETRY_HINT_ANDROID                         :: 0x3570
TEXTURE_EXTERNAL_WL                            :: 0x31DA
TEXTURE_Y_UV_WL                                :: 0x31D8
TEXTURE_Y_U_V_WL                               :: 0x31D7
TEXTURE_Y_XUXV_WL                              :: 0x31D9
TIMEOUT_EXPIRED_KHR                            :: 0x30F5
TIMEOUT_EXPIRED_NV                             :: 0x30EB
TIMESTAMPS_ANDROID                             :: 0x3430
TIMESTAMP_INVALID_ANDROID                      :: NsecsANDROID(-1)
TIMESTAMP_PENDING_ANDROID                      :: NsecsANDROID(-2)
TOP_NV                                         :: 0x336D
TRACK_REFERENCES_KHR                           :: 0x3352
TRIPLE_BUFFER_NV                               :: 0x3230
UNSIGNALED_KHR                                 :: 0x30F3
UNSIGNALED_NV                                  :: 0x30E9
UPPER_LEFT_KHR                                 :: 0x30CF
VG_ALPHA_FORMAT_PRE_BIT_KHR                    :: 0x0040
VG_COLORSPACE_LINEAR_BIT_KHR                   :: 0x0020
VG_PARENT_IMAGE_KHR                            :: 0x30BA
WAYLAND_BUFFER_WL                              :: 0x31D5
WAYLAND_PLANE_WL                               :: 0x31D6
WAYLAND_Y_INVERTED_WL                          :: 0x31DB
WRITE_SURFACE_BIT_KHR                          :: 0x0002
X_AXIS_NV                                      :: 0x336F
YUV_BUFFER_EXT                                 :: 0x3300
YUV_CHROMA_HORIZONTAL_SITING_HINT_EXT          :: 0x327D
YUV_CHROMA_SITING_0_5_EXT                      :: 0x3285
YUV_CHROMA_SITING_0_EXT                        :: 0x3284
YUV_CHROMA_VERTICAL_SITING_HINT_EXT            :: 0x327E
YUV_COLOR_SPACE_HINT_EXT                       :: 0x327B
YUV_CSC_STANDARD_2020_EXT                      :: 0x330D
YUV_CSC_STANDARD_601_EXT                       :: 0x330B
YUV_CSC_STANDARD_709_EXT                       :: 0x330C
YUV_CSC_STANDARD_EXT                           :: 0x330A
YUV_DEPTH_RANGE_EXT                            :: 0x3317
YUV_DEPTH_RANGE_FULL_EXT                       :: 0x3319
YUV_DEPTH_RANGE_LIMITED_EXT                    :: 0x3318
YUV_FULL_RANGE_EXT                             :: 0x3282
YUV_NARROW_RANGE_EXT                           :: 0x3283
YUV_NUMBER_OF_PLANES_EXT                       :: 0x3311
YUV_ORDER_AYUV_EXT                             :: 0x3308
YUV_ORDER_EXT                                  :: 0x3301
YUV_ORDER_UYVY_EXT                             :: 0x3305
YUV_ORDER_VYUY_EXT                             :: 0x3307
YUV_ORDER_YUV_EXT                              :: 0x3302
YUV_ORDER_YUYV_EXT                             :: 0x3304
YUV_ORDER_YVU_EXT                              :: 0x3303
YUV_ORDER_YVYU_EXT                             :: 0x3306
YUV_PLANE0_TEXTURE_UNIT_NV                     :: 0x332C
YUV_PLANE1_TEXTURE_UNIT_NV                     :: 0x332D
YUV_PLANE2_TEXTURE_UNIT_NV                     :: 0x332E
YUV_PLANE_BPP_0_EXT                            :: 0x331B
YUV_PLANE_BPP_10_EXT                           :: 0x331D
YUV_PLANE_BPP_8_EXT                            :: 0x331C
YUV_PLANE_BPP_EXT                              :: 0x331A
YUV_SUBSAMPLE_4_2_0_EXT                        :: 0x3313
YUV_SUBSAMPLE_4_2_2_EXT                        :: 0x3314
YUV_SUBSAMPLE_4_4_4_EXT                        :: 0x3315
YUV_SUBSAMPLE_EXT                              :: 0x3312
Y_AXIS_NV                                      :: 0x3370
Y_INVERTED_NOK                                 :: 0x307F

// Functions

@(private)
impl_BindWaylandDisplayWL: proc "c" (dpy: Display, display: rawptr) -> b32

BindWaylandDisplayWL :: proc "c" (dpy: Display, display: rawptr) -> b32 {
    if impl_BindWaylandDisplayWL == nil {
        if !load_extension_proc(&impl_BindWaylandDisplayWL, "eglBindWaylandDisplayWL") {
            unimplemented_contextless(
                "EGL extension function is not available: eglBindWaylandDisplayWL",
            )
        }
    }
    return impl_BindWaylandDisplayWL(dpy, display)
}

@(private)
impl_ClientSignalSyncEXT: proc "c" (dpy: Display, sync: Sync, attrib_list: ^Attrib) -> b32

ClientSignalSyncEXT :: proc "c" (dpy: Display, sync: Sync, attrib_list: ^Attrib) -> b32 {
    if impl_ClientSignalSyncEXT == nil {
        if !load_extension_proc(&impl_ClientSignalSyncEXT, "eglClientSignalSyncEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglClientSignalSyncEXT",
            )
        }
    }
    return impl_ClientSignalSyncEXT(dpy, sync, attrib_list)
}

@(private)
impl_ClientWaitSyncKHR: proc "c" (dpy: Display, sync: SyncKHR, flags: i32, timeout: TimeKHR) -> i32

ClientWaitSyncKHR :: proc "c" (dpy: Display, sync: SyncKHR, flags: i32, timeout: TimeKHR) -> i32 {
    if impl_ClientWaitSyncKHR == nil {
        if !load_extension_proc(&impl_ClientWaitSyncKHR, "eglClientWaitSyncKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglClientWaitSyncKHR",
            )
        }
    }
    return impl_ClientWaitSyncKHR(dpy, sync, flags, timeout)
}

@(private)
impl_ClientWaitSyncNV: proc "c" (sync: SyncNV, flags: i32, timeout: TimeNV) -> i32

ClientWaitSyncNV :: proc "c" (sync: SyncNV, flags: i32, timeout: TimeNV) -> i32 {
    if impl_ClientWaitSyncNV == nil {
        if !load_extension_proc(&impl_ClientWaitSyncNV, "eglClientWaitSyncNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglClientWaitSyncNV",
            )
        }
    }
    return impl_ClientWaitSyncNV(sync, flags, timeout)
}

@(private)
impl_CompositorBindTexWindowEXT: proc "c" (external_win_id: i32) -> b32

CompositorBindTexWindowEXT :: proc "c" (external_win_id: i32) -> b32 {
    if impl_CompositorBindTexWindowEXT == nil {
        if !load_extension_proc(
            &impl_CompositorBindTexWindowEXT,
            "eglCompositorBindTexWindowEXT",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCompositorBindTexWindowEXT",
            )
        }
    }
    return impl_CompositorBindTexWindowEXT(external_win_id)
}

@(private)
impl_CompositorSetContextAttributesEXT: proc "c" (
    external_ref_id: i32,
    context_attributes: ^i32,
    num_entries: i32,
) -> b32

CompositorSetContextAttributesEXT :: proc "c" (
    external_ref_id: i32,
    context_attributes: ^i32,
    num_entries: i32,
) -> b32 {
    if impl_CompositorSetContextAttributesEXT == nil {
        if !load_extension_proc(
            &impl_CompositorSetContextAttributesEXT,
            "eglCompositorSetContextAttributesEXT",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCompositorSetContextAttributesEXT",
            )
        }
    }
    return impl_CompositorSetContextAttributesEXT(external_ref_id, context_attributes, num_entries)
}

@(private)
impl_CompositorSetContextListEXT: proc "c" (external_ref_ids: ^i32, num_entries: i32) -> b32

CompositorSetContextListEXT :: proc "c" (external_ref_ids: ^i32, num_entries: i32) -> b32 {
    if impl_CompositorSetContextListEXT == nil {
        if !load_extension_proc(
            &impl_CompositorSetContextListEXT,
            "eglCompositorSetContextListEXT",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCompositorSetContextListEXT",
            )
        }
    }
    return impl_CompositorSetContextListEXT(external_ref_ids, num_entries)
}

@(private)
impl_CompositorSetSizeEXT: proc "c" (external_win_id: i32, width: i32, height: i32) -> b32

CompositorSetSizeEXT :: proc "c" (external_win_id: i32, width: i32, height: i32) -> b32 {
    if impl_CompositorSetSizeEXT == nil {
        if !load_extension_proc(&impl_CompositorSetSizeEXT, "eglCompositorSetSizeEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCompositorSetSizeEXT",
            )
        }
    }
    return impl_CompositorSetSizeEXT(external_win_id, width, height)
}

@(private)
impl_CompositorSetWindowAttributesEXT: proc "c" (
    external_win_id: i32,
    window_attributes: ^i32,
    num_entries: i32,
) -> b32

CompositorSetWindowAttributesEXT :: proc "c" (
    external_win_id: i32,
    window_attributes: ^i32,
    num_entries: i32,
) -> b32 {
    if impl_CompositorSetWindowAttributesEXT == nil {
        if !load_extension_proc(
            &impl_CompositorSetWindowAttributesEXT,
            "eglCompositorSetWindowAttributesEXT",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCompositorSetWindowAttributesEXT",
            )
        }
    }
    return impl_CompositorSetWindowAttributesEXT(external_win_id, window_attributes, num_entries)
}

@(private)
impl_CompositorSetWindowListEXT: proc "c" (
    external_ref_id: i32,
    external_win_ids: ^i32,
    num_entries: i32,
) -> b32

CompositorSetWindowListEXT :: proc "c" (
    external_ref_id: i32,
    external_win_ids: ^i32,
    num_entries: i32,
) -> b32 {
    if impl_CompositorSetWindowListEXT == nil {
        if !load_extension_proc(
            &impl_CompositorSetWindowListEXT,
            "eglCompositorSetWindowListEXT",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCompositorSetWindowListEXT",
            )
        }
    }
    return impl_CompositorSetWindowListEXT(external_ref_id, external_win_ids, num_entries)
}

@(private)
impl_CompositorSwapPolicyEXT: proc "c" (external_win_id: i32, policy: i32) -> b32

CompositorSwapPolicyEXT :: proc "c" (external_win_id: i32, policy: i32) -> b32 {
    if impl_CompositorSwapPolicyEXT == nil {
        if !load_extension_proc(&impl_CompositorSwapPolicyEXT, "eglCompositorSwapPolicyEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCompositorSwapPolicyEXT",
            )
        }
    }
    return impl_CompositorSwapPolicyEXT(external_win_id, policy)
}

@(private)
impl_CreateDRMImageMESA: proc "c" (dpy: Display, attrib_list: ^i32) -> ImageKHR

CreateDRMImageMESA :: proc "c" (dpy: Display, attrib_list: ^i32) -> ImageKHR {
    if impl_CreateDRMImageMESA == nil {
        if !load_extension_proc(&impl_CreateDRMImageMESA, "eglCreateDRMImageMESA") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateDRMImageMESA",
            )
        }
    }
    return impl_CreateDRMImageMESA(dpy, attrib_list)
}

@(private)
impl_CreateFenceSyncNV: proc "c" (dpy: Display, condition: u32, attrib_list: ^i32) -> SyncNV

CreateFenceSyncNV :: proc "c" (dpy: Display, condition: u32, attrib_list: ^i32) -> SyncNV {
    if impl_CreateFenceSyncNV == nil {
        if !load_extension_proc(&impl_CreateFenceSyncNV, "eglCreateFenceSyncNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateFenceSyncNV",
            )
        }
    }
    return impl_CreateFenceSyncNV(dpy, condition, attrib_list)
}

@(private)
impl_CreateImageKHR: proc "c" (
    dpy: Display,
    ctx: Context,
    target: u32,
    buffer: ClientBuffer,
    attrib_list: ^i32,
) -> ImageKHR

CreateImageKHR :: proc "c" (
    dpy: Display,
    ctx: Context,
    target: u32,
    buffer: ClientBuffer,
    attrib_list: ^i32,
) -> ImageKHR {
    if impl_CreateImageKHR == nil {
        if !load_extension_proc(&impl_CreateImageKHR, "eglCreateImageKHR") {
            unimplemented_contextless("EGL extension function is not available: eglCreateImageKHR")
        }
    }
    return impl_CreateImageKHR(dpy, ctx, target, buffer, attrib_list)
}

@(private)
impl_CreateNativeClientBufferANDROID: proc "c" (attrib_list: ^i32) -> ClientBuffer

CreateNativeClientBufferANDROID :: proc "c" (attrib_list: ^i32) -> ClientBuffer {
    if impl_CreateNativeClientBufferANDROID == nil {
        if !load_extension_proc(
            &impl_CreateNativeClientBufferANDROID,
            "eglCreateNativeClientBufferANDROID",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateNativeClientBufferANDROID",
            )
        }
    }
    return impl_CreateNativeClientBufferANDROID(attrib_list)
}

@(private)
impl_CreatePixmapSurfaceHI: proc "c" (
    dpy: Display,
    config: Config,
    pixmap: ^ClientPixmapHI,
) -> Surface

CreatePixmapSurfaceHI :: proc "c" (
    dpy: Display,
    config: Config,
    pixmap: ^ClientPixmapHI,
) -> Surface {
    if impl_CreatePixmapSurfaceHI == nil {
        if !load_extension_proc(&impl_CreatePixmapSurfaceHI, "eglCreatePixmapSurfaceHI") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreatePixmapSurfaceHI",
            )
        }
    }
    return impl_CreatePixmapSurfaceHI(dpy, config, pixmap)
}

@(private)
impl_CreatePlatformPixmapSurfaceEXT: proc "c" (
    dpy: Display,
    config: Config,
    native_pixmap: rawptr,
    attrib_list: ^i32,
) -> Surface

CreatePlatformPixmapSurfaceEXT :: proc "c" (
    dpy: Display,
    config: Config,
    native_pixmap: rawptr,
    attrib_list: ^i32,
) -> Surface {
    if impl_CreatePlatformPixmapSurfaceEXT == nil {
        if !load_extension_proc(
            &impl_CreatePlatformPixmapSurfaceEXT,
            "eglCreatePlatformPixmapSurfaceEXT",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreatePlatformPixmapSurfaceEXT",
            )
        }
    }
    return impl_CreatePlatformPixmapSurfaceEXT(dpy, config, native_pixmap, attrib_list)
}

@(private)
impl_CreatePlatformWindowSurfaceEXT: proc "c" (
    dpy: Display,
    config: Config,
    native_window: rawptr,
    attrib_list: ^i32,
) -> Surface

CreatePlatformWindowSurfaceEXT :: proc "c" (
    dpy: Display,
    config: Config,
    native_window: rawptr,
    attrib_list: ^i32,
) -> Surface {
    if impl_CreatePlatformWindowSurfaceEXT == nil {
        if !load_extension_proc(
            &impl_CreatePlatformWindowSurfaceEXT,
            "eglCreatePlatformWindowSurfaceEXT",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreatePlatformWindowSurfaceEXT",
            )
        }
    }
    return impl_CreatePlatformWindowSurfaceEXT(dpy, config, native_window, attrib_list)
}

@(private)
impl_CreateStreamAttribKHR: proc "c" (dpy: Display, attrib_list: ^Attrib) -> StreamKHR

CreateStreamAttribKHR :: proc "c" (dpy: Display, attrib_list: ^Attrib) -> StreamKHR {
    if impl_CreateStreamAttribKHR == nil {
        if !load_extension_proc(&impl_CreateStreamAttribKHR, "eglCreateStreamAttribKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateStreamAttribKHR",
            )
        }
    }
    return impl_CreateStreamAttribKHR(dpy, attrib_list)
}

@(private)
impl_CreateStreamFromFileDescriptorKHR: proc "c" (
    dpy: Display,
    file_descriptor: NativeFileDescriptorKHR,
) -> StreamKHR

CreateStreamFromFileDescriptorKHR :: proc "c" (
    dpy: Display,
    file_descriptor: NativeFileDescriptorKHR,
) -> StreamKHR {
    if impl_CreateStreamFromFileDescriptorKHR == nil {
        if !load_extension_proc(
            &impl_CreateStreamFromFileDescriptorKHR,
            "eglCreateStreamFromFileDescriptorKHR",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateStreamFromFileDescriptorKHR",
            )
        }
    }
    return impl_CreateStreamFromFileDescriptorKHR(dpy, file_descriptor)
}

@(private)
impl_CreateStreamKHR: proc "c" (dpy: Display, attrib_list: ^i32) -> StreamKHR

CreateStreamKHR :: proc "c" (dpy: Display, attrib_list: ^i32) -> StreamKHR {
    if impl_CreateStreamKHR == nil {
        if !load_extension_proc(&impl_CreateStreamKHR, "eglCreateStreamKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateStreamKHR",
            )
        }
    }
    return impl_CreateStreamKHR(dpy, attrib_list)
}

@(private)
impl_CreateStreamProducerSurfaceKHR: proc "c" (
    dpy: Display,
    config: Config,
    stream: StreamKHR,
    attrib_list: ^i32,
) -> Surface

CreateStreamProducerSurfaceKHR :: proc "c" (
    dpy: Display,
    config: Config,
    stream: StreamKHR,
    attrib_list: ^i32,
) -> Surface {
    if impl_CreateStreamProducerSurfaceKHR == nil {
        if !load_extension_proc(
            &impl_CreateStreamProducerSurfaceKHR,
            "eglCreateStreamProducerSurfaceKHR",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateStreamProducerSurfaceKHR",
            )
        }
    }
    return impl_CreateStreamProducerSurfaceKHR(dpy, config, stream, attrib_list)
}

@(private)
impl_CreateStreamSyncNV: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    type: u32,
    attrib_list: ^i32,
) -> SyncKHR

CreateStreamSyncNV :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    type: u32,
    attrib_list: ^i32,
) -> SyncKHR {
    if impl_CreateStreamSyncNV == nil {
        if !load_extension_proc(&impl_CreateStreamSyncNV, "eglCreateStreamSyncNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateStreamSyncNV",
            )
        }
    }
    return impl_CreateStreamSyncNV(dpy, stream, type, attrib_list)
}

@(private)
impl_CreateSync64KHR: proc "c" (dpy: Display, type: u32, attrib_list: ^AttribKHR) -> SyncKHR

CreateSync64KHR :: proc "c" (dpy: Display, type: u32, attrib_list: ^AttribKHR) -> SyncKHR {
    if impl_CreateSync64KHR == nil {
        if !load_extension_proc(&impl_CreateSync64KHR, "eglCreateSync64KHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateSync64KHR",
            )
        }
    }
    return impl_CreateSync64KHR(dpy, type, attrib_list)
}

@(private)
impl_CreateSyncKHR: proc "c" (dpy: Display, type: u32, attrib_list: ^i32) -> SyncKHR

CreateSyncKHR :: proc "c" (dpy: Display, type: u32, attrib_list: ^i32) -> SyncKHR {
    if impl_CreateSyncKHR == nil {
        if !load_extension_proc(&impl_CreateSyncKHR, "eglCreateSyncKHR") {
            unimplemented_contextless("EGL extension function is not available: eglCreateSyncKHR")
        }
    }
    return impl_CreateSyncKHR(dpy, type, attrib_list)
}

@(private)
impl_CreateWaylandBufferFromImageWL: proc "c" (dpy: Display, image: ImageKHR) -> rawptr

CreateWaylandBufferFromImageWL :: proc "c" (dpy: Display, image: ImageKHR) -> rawptr {
    if impl_CreateWaylandBufferFromImageWL == nil {
        if !load_extension_proc(
            &impl_CreateWaylandBufferFromImageWL,
            "eglCreateWaylandBufferFromImageWL",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglCreateWaylandBufferFromImageWL",
            )
        }
    }
    return impl_CreateWaylandBufferFromImageWL(dpy, image)
}

@(private)
impl_DebugMessageControlKHR: proc "c" (callback: DebugProcKHR, attrib_list: ^Attrib) -> i32

DebugMessageControlKHR :: proc "c" (callback: DebugProcKHR, attrib_list: ^Attrib) -> i32 {
    if impl_DebugMessageControlKHR == nil {
        if !load_extension_proc(&impl_DebugMessageControlKHR, "eglDebugMessageControlKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglDebugMessageControlKHR",
            )
        }
    }
    return impl_DebugMessageControlKHR(callback, attrib_list)
}

@(private)
impl_DestroyDisplayEXT: proc "c" (dpy: Display) -> b32

DestroyDisplayEXT :: proc "c" (dpy: Display) -> b32 {
    if impl_DestroyDisplayEXT == nil {
        if !load_extension_proc(&impl_DestroyDisplayEXT, "eglDestroyDisplayEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglDestroyDisplayEXT",
            )
        }
    }
    return impl_DestroyDisplayEXT(dpy)
}

@(private)
impl_DestroyImageKHR: proc "c" (dpy: Display, image: ImageKHR) -> b32

DestroyImageKHR :: proc "c" (dpy: Display, image: ImageKHR) -> b32 {
    if impl_DestroyImageKHR == nil {
        if !load_extension_proc(&impl_DestroyImageKHR, "eglDestroyImageKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglDestroyImageKHR",
            )
        }
    }
    return impl_DestroyImageKHR(dpy, image)
}

@(private)
impl_DestroyStreamKHR: proc "c" (dpy: Display, stream: StreamKHR) -> b32

DestroyStreamKHR :: proc "c" (dpy: Display, stream: StreamKHR) -> b32 {
    if impl_DestroyStreamKHR == nil {
        if !load_extension_proc(&impl_DestroyStreamKHR, "eglDestroyStreamKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglDestroyStreamKHR",
            )
        }
    }
    return impl_DestroyStreamKHR(dpy, stream)
}

@(private)
impl_DestroySyncKHR: proc "c" (dpy: Display, sync: SyncKHR) -> b32

DestroySyncKHR :: proc "c" (dpy: Display, sync: SyncKHR) -> b32 {
    if impl_DestroySyncKHR == nil {
        if !load_extension_proc(&impl_DestroySyncKHR, "eglDestroySyncKHR") {
            unimplemented_contextless("EGL extension function is not available: eglDestroySyncKHR")
        }
    }
    return impl_DestroySyncKHR(dpy, sync)
}

@(private)
impl_DestroySyncNV: proc "c" (sync: SyncNV) -> b32

DestroySyncNV :: proc "c" (sync: SyncNV) -> b32 {
    if impl_DestroySyncNV == nil {
        if !load_extension_proc(&impl_DestroySyncNV, "eglDestroySyncNV") {
            unimplemented_contextless("EGL extension function is not available: eglDestroySyncNV")
        }
    }
    return impl_DestroySyncNV(sync)
}

@(private)
impl_DupNativeFenceFDANDROID: proc "c" (dpy: Display, sync: SyncKHR) -> i32

DupNativeFenceFDANDROID :: proc "c" (dpy: Display, sync: SyncKHR) -> i32 {
    if impl_DupNativeFenceFDANDROID == nil {
        if !load_extension_proc(&impl_DupNativeFenceFDANDROID, "eglDupNativeFenceFDANDROID") {
            unimplemented_contextless(
                "EGL extension function is not available: eglDupNativeFenceFDANDROID",
            )
        }
    }
    return impl_DupNativeFenceFDANDROID(dpy, sync)
}

@(private)
impl_ExportDMABUFImageMESA: proc "c" (
    dpy: Display,
    image: ImageKHR,
    fds: ^i32,
    strides: ^i32,
    offsets: ^i32,
) -> b32

ExportDMABUFImageMESA :: proc "c" (
    dpy: Display,
    image: ImageKHR,
    fds: ^i32,
    strides: ^i32,
    offsets: ^i32,
) -> b32 {
    if impl_ExportDMABUFImageMESA == nil {
        if !load_extension_proc(&impl_ExportDMABUFImageMESA, "eglExportDMABUFImageMESA") {
            unimplemented_contextless(
                "EGL extension function is not available: eglExportDMABUFImageMESA",
            )
        }
    }
    return impl_ExportDMABUFImageMESA(dpy, image, fds, strides, offsets)
}

@(private)
impl_ExportDMABUFImageQueryMESA: proc "c" (
    dpy: Display,
    image: ImageKHR,
    fourcc: ^i32,
    num_planes: ^i32,
    modifiers: ^Uint64KHR,
) -> b32

ExportDMABUFImageQueryMESA :: proc "c" (
    dpy: Display,
    image: ImageKHR,
    fourcc: ^i32,
    num_planes: ^i32,
    modifiers: ^Uint64KHR,
) -> b32 {
    if impl_ExportDMABUFImageQueryMESA == nil {
        if !load_extension_proc(
            &impl_ExportDMABUFImageQueryMESA,
            "eglExportDMABUFImageQueryMESA",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglExportDMABUFImageQueryMESA",
            )
        }
    }
    return impl_ExportDMABUFImageQueryMESA(dpy, image, fourcc, num_planes, modifiers)
}

@(private)
impl_ExportDRMImageMESA: proc "c" (
    dpy: Display,
    image: ImageKHR,
    name: ^i32,
    handle: ^i32,
    stride: ^i32,
) -> b32

ExportDRMImageMESA :: proc "c" (
    dpy: Display,
    image: ImageKHR,
    name: ^i32,
    handle: ^i32,
    stride: ^i32,
) -> b32 {
    if impl_ExportDRMImageMESA == nil {
        if !load_extension_proc(&impl_ExportDRMImageMESA, "eglExportDRMImageMESA") {
            unimplemented_contextless(
                "EGL extension function is not available: eglExportDRMImageMESA",
            )
        }
    }
    return impl_ExportDRMImageMESA(dpy, image, name, handle, stride)
}

@(private)
impl_FenceNV: proc "c" (sync: SyncNV) -> b32

FenceNV :: proc "c" (sync: SyncNV) -> b32 {
    if impl_FenceNV == nil {
        if !load_extension_proc(&impl_FenceNV, "eglFenceNV") {
            unimplemented_contextless("EGL extension function is not available: eglFenceNV")
        }
    }
    return impl_FenceNV(sync)
}

@(private)
impl_GetCompositorTimingANDROID: proc "c" (
    dpy: Display,
    surface: Surface,
    numTimestamps: i32,
    names: ^i32,
    values: ^NsecsANDROID,
) -> b32

GetCompositorTimingANDROID :: proc "c" (
    dpy: Display,
    surface: Surface,
    numTimestamps: i32,
    names: ^i32,
    values: ^NsecsANDROID,
) -> b32 {
    if impl_GetCompositorTimingANDROID == nil {
        if !load_extension_proc(
            &impl_GetCompositorTimingANDROID,
            "eglGetCompositorTimingANDROID",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetCompositorTimingANDROID",
            )
        }
    }
    return impl_GetCompositorTimingANDROID(dpy, surface, numTimestamps, names, values)
}

@(private)
impl_GetCompositorTimingSupportedANDROID: proc "c" (
    dpy: Display,
    surface: Surface,
    name: i32,
) -> b32

GetCompositorTimingSupportedANDROID :: proc "c" (
    dpy: Display,
    surface: Surface,
    name: i32,
) -> b32 {
    if impl_GetCompositorTimingSupportedANDROID == nil {
        if !load_extension_proc(
            &impl_GetCompositorTimingSupportedANDROID,
            "eglGetCompositorTimingSupportedANDROID",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetCompositorTimingSupportedANDROID",
            )
        }
    }
    return impl_GetCompositorTimingSupportedANDROID(dpy, surface, name)
}

@(private)
impl_GetDisplayDriverConfig: proc "c" (dpy: Display) -> cstring

GetDisplayDriverConfig :: proc "c" (dpy: Display) -> cstring {
    if impl_GetDisplayDriverConfig == nil {
        if !load_extension_proc(&impl_GetDisplayDriverConfig, "eglGetDisplayDriverConfig") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetDisplayDriverConfig",
            )
        }
    }
    return impl_GetDisplayDriverConfig(dpy)
}

@(private)
impl_GetDisplayDriverName: proc "c" (dpy: Display) -> cstring

GetDisplayDriverName :: proc "c" (dpy: Display) -> cstring {
    if impl_GetDisplayDriverName == nil {
        if !load_extension_proc(&impl_GetDisplayDriverName, "eglGetDisplayDriverName") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetDisplayDriverName",
            )
        }
    }
    return impl_GetDisplayDriverName(dpy)
}

@(private)
impl_GetFrameTimestampSupportedANDROID: proc "c" (
    dpy: Display,
    surface: Surface,
    timestamp: i32,
) -> b32

GetFrameTimestampSupportedANDROID :: proc "c" (
    dpy: Display,
    surface: Surface,
    timestamp: i32,
) -> b32 {
    if impl_GetFrameTimestampSupportedANDROID == nil {
        if !load_extension_proc(
            &impl_GetFrameTimestampSupportedANDROID,
            "eglGetFrameTimestampSupportedANDROID",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetFrameTimestampSupportedANDROID",
            )
        }
    }
    return impl_GetFrameTimestampSupportedANDROID(dpy, surface, timestamp)
}

@(private)
impl_GetFrameTimestampsANDROID: proc "c" (
    dpy: Display,
    surface: Surface,
    frameId: Uint64KHR,
    numTimestamps: i32,
    timestamps: ^i32,
    values: ^NsecsANDROID,
) -> b32

GetFrameTimestampsANDROID :: proc "c" (
    dpy: Display,
    surface: Surface,
    frameId: Uint64KHR,
    numTimestamps: i32,
    timestamps: ^i32,
    values: ^NsecsANDROID,
) -> b32 {
    if impl_GetFrameTimestampsANDROID == nil {
        if !load_extension_proc(&impl_GetFrameTimestampsANDROID, "eglGetFrameTimestampsANDROID") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetFrameTimestampsANDROID",
            )
        }
    }
    return impl_GetFrameTimestampsANDROID(dpy, surface, frameId, numTimestamps, timestamps, values)
}

@(private)
impl_GetMscRateANGLE: proc "c" (
    dpy: Display,
    surface: Surface,
    numerator: ^i32,
    denominator: ^i32,
) -> b32

GetMscRateANGLE :: proc "c" (
    dpy: Display,
    surface: Surface,
    numerator: ^i32,
    denominator: ^i32,
) -> b32 {
    if impl_GetMscRateANGLE == nil {
        if !load_extension_proc(&impl_GetMscRateANGLE, "eglGetMscRateANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetMscRateANGLE",
            )
        }
    }
    return impl_GetMscRateANGLE(dpy, surface, numerator, denominator)
}

@(private)
impl_GetNativeClientBufferANDROID: proc "c" (buffer: rawptr) -> ClientBuffer

GetNativeClientBufferANDROID :: proc "c" (buffer: rawptr) -> ClientBuffer {
    if impl_GetNativeClientBufferANDROID == nil {
        if !load_extension_proc(
            &impl_GetNativeClientBufferANDROID,
            "eglGetNativeClientBufferANDROID",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetNativeClientBufferANDROID",
            )
        }
    }
    return impl_GetNativeClientBufferANDROID(buffer)
}

@(private)
impl_GetNextFrameIdANDROID: proc "c" (dpy: Display, surface: Surface, frameId: ^Uint64KHR) -> b32

GetNextFrameIdANDROID :: proc "c" (dpy: Display, surface: Surface, frameId: ^Uint64KHR) -> b32 {
    if impl_GetNextFrameIdANDROID == nil {
        if !load_extension_proc(&impl_GetNextFrameIdANDROID, "eglGetNextFrameIdANDROID") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetNextFrameIdANDROID",
            )
        }
    }
    return impl_GetNextFrameIdANDROID(dpy, surface, frameId)
}

@(private)
impl_GetOutputLayersEXT: proc "c" (
    dpy: Display,
    attrib_list: ^Attrib,
    layers: ^OutputLayerEXT,
    max_layers: i32,
    num_layers: ^i32,
) -> b32

GetOutputLayersEXT :: proc "c" (
    dpy: Display,
    attrib_list: ^Attrib,
    layers: ^OutputLayerEXT,
    max_layers: i32,
    num_layers: ^i32,
) -> b32 {
    if impl_GetOutputLayersEXT == nil {
        if !load_extension_proc(&impl_GetOutputLayersEXT, "eglGetOutputLayersEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetOutputLayersEXT",
            )
        }
    }
    return impl_GetOutputLayersEXT(dpy, attrib_list, layers, max_layers, num_layers)
}

@(private)
impl_GetOutputPortsEXT: proc "c" (
    dpy: Display,
    attrib_list: ^Attrib,
    ports: ^OutputPortEXT,
    max_ports: i32,
    num_ports: ^i32,
) -> b32

GetOutputPortsEXT :: proc "c" (
    dpy: Display,
    attrib_list: ^Attrib,
    ports: ^OutputPortEXT,
    max_ports: i32,
    num_ports: ^i32,
) -> b32 {
    if impl_GetOutputPortsEXT == nil {
        if !load_extension_proc(&impl_GetOutputPortsEXT, "eglGetOutputPortsEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetOutputPortsEXT",
            )
        }
    }
    return impl_GetOutputPortsEXT(dpy, attrib_list, ports, max_ports, num_ports)
}

@(private)
impl_GetPlatformDisplayEXT: proc "c" (
    platform: u32,
    native_display: rawptr,
    attrib_list: ^i32,
) -> Display

GetPlatformDisplayEXT :: proc "c" (
    platform: u32,
    native_display: rawptr,
    attrib_list: ^i32,
) -> Display {
    if impl_GetPlatformDisplayEXT == nil {
        if !load_extension_proc(&impl_GetPlatformDisplayEXT, "eglGetPlatformDisplayEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetPlatformDisplayEXT",
            )
        }
    }
    return impl_GetPlatformDisplayEXT(platform, native_display, attrib_list)
}

@(private)
impl_GetStreamFileDescriptorKHR: proc "c" (
    dpy: Display,
    stream: StreamKHR,
) -> NativeFileDescriptorKHR

GetStreamFileDescriptorKHR :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
) -> NativeFileDescriptorKHR {
    if impl_GetStreamFileDescriptorKHR == nil {
        if !load_extension_proc(
            &impl_GetStreamFileDescriptorKHR,
            "eglGetStreamFileDescriptorKHR",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetStreamFileDescriptorKHR",
            )
        }
    }
    return impl_GetStreamFileDescriptorKHR(dpy, stream)
}

@(private)
impl_GetSyncAttribKHR: proc "c" (dpy: Display, sync: SyncKHR, attribute: i32, value: ^i32) -> b32

GetSyncAttribKHR :: proc "c" (dpy: Display, sync: SyncKHR, attribute: i32, value: ^i32) -> b32 {
    if impl_GetSyncAttribKHR == nil {
        if !load_extension_proc(&impl_GetSyncAttribKHR, "eglGetSyncAttribKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetSyncAttribKHR",
            )
        }
    }
    return impl_GetSyncAttribKHR(dpy, sync, attribute, value)
}

@(private)
impl_GetSyncAttribNV: proc "c" (sync: SyncNV, attribute: i32, value: ^i32) -> b32

GetSyncAttribNV :: proc "c" (sync: SyncNV, attribute: i32, value: ^i32) -> b32 {
    if impl_GetSyncAttribNV == nil {
        if !load_extension_proc(&impl_GetSyncAttribNV, "eglGetSyncAttribNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetSyncAttribNV",
            )
        }
    }
    return impl_GetSyncAttribNV(sync, attribute, value)
}

@(private)
impl_GetSystemTimeFrequencyNV: proc "c" () -> Uint64NV

GetSystemTimeFrequencyNV :: proc "c" () -> Uint64NV {
    if impl_GetSystemTimeFrequencyNV == nil {
        if !load_extension_proc(&impl_GetSystemTimeFrequencyNV, "eglGetSystemTimeFrequencyNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetSystemTimeFrequencyNV",
            )
        }
    }
    return impl_GetSystemTimeFrequencyNV()
}

@(private)
impl_GetSystemTimeNV: proc "c" () -> Uint64NV

GetSystemTimeNV :: proc "c" () -> Uint64NV {
    if impl_GetSystemTimeNV == nil {
        if !load_extension_proc(&impl_GetSystemTimeNV, "eglGetSystemTimeNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglGetSystemTimeNV",
            )
        }
    }
    return impl_GetSystemTimeNV()
}

@(private)
impl_LabelObjectKHR: proc "c" (
    display: Display,
    objectType: u32,
    object: ObjectKHR,
    label: LabelKHR,
) -> i32

LabelObjectKHR :: proc "c" (
    display: Display,
    objectType: u32,
    object: ObjectKHR,
    label: LabelKHR,
) -> i32 {
    if impl_LabelObjectKHR == nil {
        if !load_extension_proc(&impl_LabelObjectKHR, "eglLabelObjectKHR") {
            unimplemented_contextless("EGL extension function is not available: eglLabelObjectKHR")
        }
    }
    return impl_LabelObjectKHR(display, objectType, object, label)
}

@(private)
impl_LockSurfaceKHR: proc "c" (dpy: Display, surface: Surface, attrib_list: ^i32) -> b32

LockSurfaceKHR :: proc "c" (dpy: Display, surface: Surface, attrib_list: ^i32) -> b32 {
    if impl_LockSurfaceKHR == nil {
        if !load_extension_proc(&impl_LockSurfaceKHR, "eglLockSurfaceKHR") {
            unimplemented_contextless("EGL extension function is not available: eglLockSurfaceKHR")
        }
    }
    return impl_LockSurfaceKHR(dpy, surface, attrib_list)
}

@(private)
impl_OutputLayerAttribEXT: proc "c" (
    dpy: Display,
    layer: OutputLayerEXT,
    attribute: i32,
    value: Attrib,
) -> b32

OutputLayerAttribEXT :: proc "c" (
    dpy: Display,
    layer: OutputLayerEXT,
    attribute: i32,
    value: Attrib,
) -> b32 {
    if impl_OutputLayerAttribEXT == nil {
        if !load_extension_proc(&impl_OutputLayerAttribEXT, "eglOutputLayerAttribEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglOutputLayerAttribEXT",
            )
        }
    }
    return impl_OutputLayerAttribEXT(dpy, layer, attribute, value)
}

@(private)
impl_OutputPortAttribEXT: proc "c" (
    dpy: Display,
    port: OutputPortEXT,
    attribute: i32,
    value: Attrib,
) -> b32

OutputPortAttribEXT :: proc "c" (
    dpy: Display,
    port: OutputPortEXT,
    attribute: i32,
    value: Attrib,
) -> b32 {
    if impl_OutputPortAttribEXT == nil {
        if !load_extension_proc(&impl_OutputPortAttribEXT, "eglOutputPortAttribEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglOutputPortAttribEXT",
            )
        }
    }
    return impl_OutputPortAttribEXT(dpy, port, attribute, value)
}

@(private)
impl_PostSubBufferNV: proc "c" (
    dpy: Display,
    surface: Surface,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) -> b32

PostSubBufferNV :: proc "c" (
    dpy: Display,
    surface: Surface,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
) -> b32 {
    if impl_PostSubBufferNV == nil {
        if !load_extension_proc(&impl_PostSubBufferNV, "eglPostSubBufferNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglPostSubBufferNV",
            )
        }
    }
    return impl_PostSubBufferNV(dpy, surface, x, y, width, height)
}

@(private)
impl_PresentationTimeANDROID: proc "c" (dpy: Display, surface: Surface, time: NsecsANDROID) -> b32

PresentationTimeANDROID :: proc "c" (dpy: Display, surface: Surface, time: NsecsANDROID) -> b32 {
    if impl_PresentationTimeANDROID == nil {
        if !load_extension_proc(&impl_PresentationTimeANDROID, "eglPresentationTimeANDROID") {
            unimplemented_contextless(
                "EGL extension function is not available: eglPresentationTimeANDROID",
            )
        }
    }
    return impl_PresentationTimeANDROID(dpy, surface, time)
}

@(private)
impl_QueryDebugKHR: proc "c" (attribute: i32, value: ^Attrib) -> b32

QueryDebugKHR :: proc "c" (attribute: i32, value: ^Attrib) -> b32 {
    if impl_QueryDebugKHR == nil {
        if !load_extension_proc(&impl_QueryDebugKHR, "eglQueryDebugKHR") {
            unimplemented_contextless("EGL extension function is not available: eglQueryDebugKHR")
        }
    }
    return impl_QueryDebugKHR(attribute, value)
}

@(private)
impl_QueryDeviceAttribEXT: proc "c" (device: DeviceEXT, attribute: i32, value: ^Attrib) -> b32

QueryDeviceAttribEXT :: proc "c" (device: DeviceEXT, attribute: i32, value: ^Attrib) -> b32 {
    if impl_QueryDeviceAttribEXT == nil {
        if !load_extension_proc(&impl_QueryDeviceAttribEXT, "eglQueryDeviceAttribEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDeviceAttribEXT",
            )
        }
    }
    return impl_QueryDeviceAttribEXT(device, attribute, value)
}

@(private)
impl_QueryDeviceBinaryEXT: proc "c" (
    device: DeviceEXT,
    name: i32,
    max_size: i32,
    value: rawptr,
    size: ^i32,
) -> b32

QueryDeviceBinaryEXT :: proc "c" (
    device: DeviceEXT,
    name: i32,
    max_size: i32,
    value: rawptr,
    size: ^i32,
) -> b32 {
    if impl_QueryDeviceBinaryEXT == nil {
        if !load_extension_proc(&impl_QueryDeviceBinaryEXT, "eglQueryDeviceBinaryEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDeviceBinaryEXT",
            )
        }
    }
    return impl_QueryDeviceBinaryEXT(device, name, max_size, value, size)
}

@(private)
impl_QueryDeviceStringEXT: proc "c" (device: DeviceEXT, name: i32) -> cstring

QueryDeviceStringEXT :: proc "c" (device: DeviceEXT, name: i32) -> cstring {
    if impl_QueryDeviceStringEXT == nil {
        if !load_extension_proc(&impl_QueryDeviceStringEXT, "eglQueryDeviceStringEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDeviceStringEXT",
            )
        }
    }
    return impl_QueryDeviceStringEXT(device, name)
}

@(private)
impl_QueryDevicesEXT: proc "c" (max_devices: i32, devices: ^DeviceEXT, num_devices: ^i32) -> b32

QueryDevicesEXT :: proc "c" (max_devices: i32, devices: ^DeviceEXT, num_devices: ^i32) -> b32 {
    if impl_QueryDevicesEXT == nil {
        if !load_extension_proc(&impl_QueryDevicesEXT, "eglQueryDevicesEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDevicesEXT",
            )
        }
    }
    return impl_QueryDevicesEXT(max_devices, devices, num_devices)
}

@(private)
impl_QueryDisplayAttribEXT: proc "c" (dpy: Display, attribute: i32, value: ^Attrib) -> b32

QueryDisplayAttribEXT :: proc "c" (dpy: Display, attribute: i32, value: ^Attrib) -> b32 {
    if impl_QueryDisplayAttribEXT == nil {
        if !load_extension_proc(&impl_QueryDisplayAttribEXT, "eglQueryDisplayAttribEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDisplayAttribEXT",
            )
        }
    }
    return impl_QueryDisplayAttribEXT(dpy, attribute, value)
}

@(private)
impl_QueryDisplayAttribKHR: proc "c" (dpy: Display, name: i32, value: ^Attrib) -> b32

QueryDisplayAttribKHR :: proc "c" (dpy: Display, name: i32, value: ^Attrib) -> b32 {
    if impl_QueryDisplayAttribKHR == nil {
        if !load_extension_proc(&impl_QueryDisplayAttribKHR, "eglQueryDisplayAttribKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDisplayAttribKHR",
            )
        }
    }
    return impl_QueryDisplayAttribKHR(dpy, name, value)
}

@(private)
impl_QueryDisplayAttribNV: proc "c" (dpy: Display, attribute: i32, value: ^Attrib) -> b32

QueryDisplayAttribNV :: proc "c" (dpy: Display, attribute: i32, value: ^Attrib) -> b32 {
    if impl_QueryDisplayAttribNV == nil {
        if !load_extension_proc(&impl_QueryDisplayAttribNV, "eglQueryDisplayAttribNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDisplayAttribNV",
            )
        }
    }
    return impl_QueryDisplayAttribNV(dpy, attribute, value)
}

@(private)
impl_QueryDmaBufFormatsEXT: proc "c" (
    dpy: Display,
    max_formats: i32,
    formats: ^i32,
    num_formats: ^i32,
) -> b32

QueryDmaBufFormatsEXT :: proc "c" (
    dpy: Display,
    max_formats: i32,
    formats: ^i32,
    num_formats: ^i32,
) -> b32 {
    if impl_QueryDmaBufFormatsEXT == nil {
        if !load_extension_proc(&impl_QueryDmaBufFormatsEXT, "eglQueryDmaBufFormatsEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDmaBufFormatsEXT",
            )
        }
    }
    return impl_QueryDmaBufFormatsEXT(dpy, max_formats, formats, num_formats)
}

@(private)
impl_QueryDmaBufModifiersEXT: proc "c" (
    dpy: Display,
    format: i32,
    max_modifiers: i32,
    modifiers: ^Uint64KHR,
    external_only: ^b32,
    num_modifiers: ^i32,
) -> b32

QueryDmaBufModifiersEXT :: proc "c" (
    dpy: Display,
    format: i32,
    max_modifiers: i32,
    modifiers: ^Uint64KHR,
    external_only: ^b32,
    num_modifiers: ^i32,
) -> b32 {
    if impl_QueryDmaBufModifiersEXT == nil {
        if !load_extension_proc(&impl_QueryDmaBufModifiersEXT, "eglQueryDmaBufModifiersEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryDmaBufModifiersEXT",
            )
        }
    }
    return impl_QueryDmaBufModifiersEXT(
        dpy,
        format,
        max_modifiers,
        modifiers,
        external_only,
        num_modifiers,
    )
}

@(private)
impl_QueryNativeDisplayNV: proc "c" (dpy: Display, display_id: ^NativeDisplayType) -> b32

QueryNativeDisplayNV :: proc "c" (dpy: Display, display_id: ^NativeDisplayType) -> b32 {
    if impl_QueryNativeDisplayNV == nil {
        if !load_extension_proc(&impl_QueryNativeDisplayNV, "eglQueryNativeDisplayNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryNativeDisplayNV",
            )
        }
    }
    return impl_QueryNativeDisplayNV(dpy, display_id)
}

@(private)
impl_QueryNativePixmapNV: proc "c" (dpy: Display, surf: Surface, pixmap: ^NativePixmapType) -> b32

QueryNativePixmapNV :: proc "c" (dpy: Display, surf: Surface, pixmap: ^NativePixmapType) -> b32 {
    if impl_QueryNativePixmapNV == nil {
        if !load_extension_proc(&impl_QueryNativePixmapNV, "eglQueryNativePixmapNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryNativePixmapNV",
            )
        }
    }
    return impl_QueryNativePixmapNV(dpy, surf, pixmap)
}

@(private)
impl_QueryNativeWindowNV: proc "c" (dpy: Display, surf: Surface, window: ^NativeWindowType) -> b32

QueryNativeWindowNV :: proc "c" (dpy: Display, surf: Surface, window: ^NativeWindowType) -> b32 {
    if impl_QueryNativeWindowNV == nil {
        if !load_extension_proc(&impl_QueryNativeWindowNV, "eglQueryNativeWindowNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryNativeWindowNV",
            )
        }
    }
    return impl_QueryNativeWindowNV(dpy, surf, window)
}

@(private)
impl_QueryOutputLayerAttribEXT: proc "c" (
    dpy: Display,
    layer: OutputLayerEXT,
    attribute: i32,
    value: ^Attrib,
) -> b32

QueryOutputLayerAttribEXT :: proc "c" (
    dpy: Display,
    layer: OutputLayerEXT,
    attribute: i32,
    value: ^Attrib,
) -> b32 {
    if impl_QueryOutputLayerAttribEXT == nil {
        if !load_extension_proc(&impl_QueryOutputLayerAttribEXT, "eglQueryOutputLayerAttribEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryOutputLayerAttribEXT",
            )
        }
    }
    return impl_QueryOutputLayerAttribEXT(dpy, layer, attribute, value)
}

@(private)
impl_QueryOutputLayerStringEXT: proc "c" (
    dpy: Display,
    layer: OutputLayerEXT,
    name: i32,
) -> cstring

QueryOutputLayerStringEXT :: proc "c" (dpy: Display, layer: OutputLayerEXT, name: i32) -> cstring {
    if impl_QueryOutputLayerStringEXT == nil {
        if !load_extension_proc(&impl_QueryOutputLayerStringEXT, "eglQueryOutputLayerStringEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryOutputLayerStringEXT",
            )
        }
    }
    return impl_QueryOutputLayerStringEXT(dpy, layer, name)
}

@(private)
impl_QueryOutputPortAttribEXT: proc "c" (
    dpy: Display,
    port: OutputPortEXT,
    attribute: i32,
    value: ^Attrib,
) -> b32

QueryOutputPortAttribEXT :: proc "c" (
    dpy: Display,
    port: OutputPortEXT,
    attribute: i32,
    value: ^Attrib,
) -> b32 {
    if impl_QueryOutputPortAttribEXT == nil {
        if !load_extension_proc(&impl_QueryOutputPortAttribEXT, "eglQueryOutputPortAttribEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryOutputPortAttribEXT",
            )
        }
    }
    return impl_QueryOutputPortAttribEXT(dpy, port, attribute, value)
}

@(private)
impl_QueryOutputPortStringEXT: proc "c" (dpy: Display, port: OutputPortEXT, name: i32) -> cstring

QueryOutputPortStringEXT :: proc "c" (dpy: Display, port: OutputPortEXT, name: i32) -> cstring {
    if impl_QueryOutputPortStringEXT == nil {
        if !load_extension_proc(&impl_QueryOutputPortStringEXT, "eglQueryOutputPortStringEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryOutputPortStringEXT",
            )
        }
    }
    return impl_QueryOutputPortStringEXT(dpy, port, name)
}

@(private)
impl_QueryStreamAttribKHR: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attribute: u32,
    value: ^Attrib,
) -> b32

QueryStreamAttribKHR :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attribute: u32,
    value: ^Attrib,
) -> b32 {
    if impl_QueryStreamAttribKHR == nil {
        if !load_extension_proc(&impl_QueryStreamAttribKHR, "eglQueryStreamAttribKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryStreamAttribKHR",
            )
        }
    }
    return impl_QueryStreamAttribKHR(dpy, stream, attribute, value)
}

@(private)
impl_QueryStreamConsumerEventNV: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    timeout: Time,
    event: ^u32,
    aux: ^Attrib,
) -> i32

QueryStreamConsumerEventNV :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    timeout: Time,
    event: ^u32,
    aux: ^Attrib,
) -> i32 {
    if impl_QueryStreamConsumerEventNV == nil {
        if !load_extension_proc(
            &impl_QueryStreamConsumerEventNV,
            "eglQueryStreamConsumerEventNV",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryStreamConsumerEventNV",
            )
        }
    }
    return impl_QueryStreamConsumerEventNV(dpy, stream, timeout, event, aux)
}

@(private)
impl_QueryStreamKHR: proc "c" (dpy: Display, stream: StreamKHR, attribute: u32, value: ^i32) -> b32

QueryStreamKHR :: proc "c" (dpy: Display, stream: StreamKHR, attribute: u32, value: ^i32) -> b32 {
    if impl_QueryStreamKHR == nil {
        if !load_extension_proc(&impl_QueryStreamKHR, "eglQueryStreamKHR") {
            unimplemented_contextless("EGL extension function is not available: eglQueryStreamKHR")
        }
    }
    return impl_QueryStreamKHR(dpy, stream, attribute, value)
}

@(private)
impl_QueryStreamMetadataNV: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    name: u32,
    n: i32,
    offset: i32,
    size: i32,
    data: rawptr,
) -> b32

QueryStreamMetadataNV :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    name: u32,
    n: i32,
    offset: i32,
    size: i32,
    data: rawptr,
) -> b32 {
    if impl_QueryStreamMetadataNV == nil {
        if !load_extension_proc(&impl_QueryStreamMetadataNV, "eglQueryStreamMetadataNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryStreamMetadataNV",
            )
        }
    }
    return impl_QueryStreamMetadataNV(dpy, stream, name, n, offset, size, data)
}

@(private)
impl_QueryStreamTimeKHR: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attribute: u32,
    value: ^TimeKHR,
) -> b32

QueryStreamTimeKHR :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attribute: u32,
    value: ^TimeKHR,
) -> b32 {
    if impl_QueryStreamTimeKHR == nil {
        if !load_extension_proc(&impl_QueryStreamTimeKHR, "eglQueryStreamTimeKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryStreamTimeKHR",
            )
        }
    }
    return impl_QueryStreamTimeKHR(dpy, stream, attribute, value)
}

@(private)
impl_QueryStreamu64KHR: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attribute: u32,
    value: ^Uint64KHR,
) -> b32

QueryStreamu64KHR :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attribute: u32,
    value: ^Uint64KHR,
) -> b32 {
    if impl_QueryStreamu64KHR == nil {
        if !load_extension_proc(&impl_QueryStreamu64KHR, "eglQueryStreamu64KHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryStreamu64KHR",
            )
        }
    }
    return impl_QueryStreamu64KHR(dpy, stream, attribute, value)
}

@(private)
impl_QuerySupportedCompressionRatesEXT: proc "c" (
    dpy: Display,
    config: Config,
    attrib_list: ^Attrib,
    rates: ^i32,
    rate_size: i32,
    num_rates: ^i32,
) -> b32

QuerySupportedCompressionRatesEXT :: proc "c" (
    dpy: Display,
    config: Config,
    attrib_list: ^Attrib,
    rates: ^i32,
    rate_size: i32,
    num_rates: ^i32,
) -> b32 {
    if impl_QuerySupportedCompressionRatesEXT == nil {
        if !load_extension_proc(
            &impl_QuerySupportedCompressionRatesEXT,
            "eglQuerySupportedCompressionRatesEXT",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglQuerySupportedCompressionRatesEXT",
            )
        }
    }
    return impl_QuerySupportedCompressionRatesEXT(
        dpy,
        config,
        attrib_list,
        rates,
        rate_size,
        num_rates,
    )
}

@(private)
impl_QuerySurface64KHR: proc "c" (
    dpy: Display,
    surface: Surface,
    attribute: i32,
    value: ^AttribKHR,
) -> b32

QuerySurface64KHR :: proc "c" (
    dpy: Display,
    surface: Surface,
    attribute: i32,
    value: ^AttribKHR,
) -> b32 {
    if impl_QuerySurface64KHR == nil {
        if !load_extension_proc(&impl_QuerySurface64KHR, "eglQuerySurface64KHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQuerySurface64KHR",
            )
        }
    }
    return impl_QuerySurface64KHR(dpy, surface, attribute, value)
}

@(private)
impl_QuerySurfacePointerANGLE: proc "c" (
    dpy: Display,
    surface: Surface,
    attribute: i32,
    value: ^rawptr,
) -> b32

QuerySurfacePointerANGLE :: proc "c" (
    dpy: Display,
    surface: Surface,
    attribute: i32,
    value: ^rawptr,
) -> b32 {
    if impl_QuerySurfacePointerANGLE == nil {
        if !load_extension_proc(&impl_QuerySurfacePointerANGLE, "eglQuerySurfacePointerANGLE") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQuerySurfacePointerANGLE",
            )
        }
    }
    return impl_QuerySurfacePointerANGLE(dpy, surface, attribute, value)
}

@(private)
impl_QueryWaylandBufferWL: proc "c" (
    dpy: Display,
    buffer: rawptr,
    attribute: i32,
    value: ^i32,
) -> b32

QueryWaylandBufferWL :: proc "c" (
    dpy: Display,
    buffer: rawptr,
    attribute: i32,
    value: ^i32,
) -> b32 {
    if impl_QueryWaylandBufferWL == nil {
        if !load_extension_proc(&impl_QueryWaylandBufferWL, "eglQueryWaylandBufferWL") {
            unimplemented_contextless(
                "EGL extension function is not available: eglQueryWaylandBufferWL",
            )
        }
    }
    return impl_QueryWaylandBufferWL(dpy, buffer, attribute, value)
}

@(private)
impl_ResetStreamNV: proc "c" (dpy: Display, stream: StreamKHR) -> b32

ResetStreamNV :: proc "c" (dpy: Display, stream: StreamKHR) -> b32 {
    if impl_ResetStreamNV == nil {
        if !load_extension_proc(&impl_ResetStreamNV, "eglResetStreamNV") {
            unimplemented_contextless("EGL extension function is not available: eglResetStreamNV")
        }
    }
    return impl_ResetStreamNV(dpy, stream)
}

@(private)
impl_SetBlobCacheFuncsANDROID: proc "c" (
    dpy: Display,
    set: SetBlobFuncANDROID,
    get: GetBlobFuncANDROID,
)

SetBlobCacheFuncsANDROID :: proc "c" (
    dpy: Display,
    set: SetBlobFuncANDROID,
    get: GetBlobFuncANDROID,
) {
    if impl_SetBlobCacheFuncsANDROID == nil {
        if !load_extension_proc(&impl_SetBlobCacheFuncsANDROID, "eglSetBlobCacheFuncsANDROID") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSetBlobCacheFuncsANDROID",
            )
        }
    }
    impl_SetBlobCacheFuncsANDROID(dpy, set, get)
}

@(private)
impl_SetDamageRegionKHR: proc "c" (
    dpy: Display,
    surface: Surface,
    rects: ^i32,
    n_rects: i32,
) -> b32

SetDamageRegionKHR :: proc "c" (dpy: Display, surface: Surface, rects: ^i32, n_rects: i32) -> b32 {
    if impl_SetDamageRegionKHR == nil {
        if !load_extension_proc(&impl_SetDamageRegionKHR, "eglSetDamageRegionKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSetDamageRegionKHR",
            )
        }
    }
    return impl_SetDamageRegionKHR(dpy, surface, rects, n_rects)
}

@(private)
impl_SetStreamAttribKHR: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attribute: u32,
    value: Attrib,
) -> b32

SetStreamAttribKHR :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attribute: u32,
    value: Attrib,
) -> b32 {
    if impl_SetStreamAttribKHR == nil {
        if !load_extension_proc(&impl_SetStreamAttribKHR, "eglSetStreamAttribKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSetStreamAttribKHR",
            )
        }
    }
    return impl_SetStreamAttribKHR(dpy, stream, attribute, value)
}

@(private)
impl_SetStreamMetadataNV: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    n: i32,
    offset: i32,
    size: i32,
    data: rawptr,
) -> b32

SetStreamMetadataNV :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    n: i32,
    offset: i32,
    size: i32,
    data: rawptr,
) -> b32 {
    if impl_SetStreamMetadataNV == nil {
        if !load_extension_proc(&impl_SetStreamMetadataNV, "eglSetStreamMetadataNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSetStreamMetadataNV",
            )
        }
    }
    return impl_SetStreamMetadataNV(dpy, stream, n, offset, size, data)
}

@(private)
impl_SignalSyncKHR: proc "c" (dpy: Display, sync: SyncKHR, mode: u32) -> b32

SignalSyncKHR :: proc "c" (dpy: Display, sync: SyncKHR, mode: u32) -> b32 {
    if impl_SignalSyncKHR == nil {
        if !load_extension_proc(&impl_SignalSyncKHR, "eglSignalSyncKHR") {
            unimplemented_contextless("EGL extension function is not available: eglSignalSyncKHR")
        }
    }
    return impl_SignalSyncKHR(dpy, sync, mode)
}

@(private)
impl_SignalSyncNV: proc "c" (sync: SyncNV, mode: u32) -> b32

SignalSyncNV :: proc "c" (sync: SyncNV, mode: u32) -> b32 {
    if impl_SignalSyncNV == nil {
        if !load_extension_proc(&impl_SignalSyncNV, "eglSignalSyncNV") {
            unimplemented_contextless("EGL extension function is not available: eglSignalSyncNV")
        }
    }
    return impl_SignalSyncNV(sync, mode)
}

@(private)
impl_StreamAcquireImageNV: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    pImage: ^Image,
    sync: Sync,
) -> b32

StreamAcquireImageNV :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    pImage: ^Image,
    sync: Sync,
) -> b32 {
    if impl_StreamAcquireImageNV == nil {
        if !load_extension_proc(&impl_StreamAcquireImageNV, "eglStreamAcquireImageNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamAcquireImageNV",
            )
        }
    }
    return impl_StreamAcquireImageNV(dpy, stream, pImage, sync)
}

@(private)
impl_StreamAttribKHR: proc "c" (dpy: Display, stream: StreamKHR, attribute: u32, value: i32) -> b32

StreamAttribKHR :: proc "c" (dpy: Display, stream: StreamKHR, attribute: u32, value: i32) -> b32 {
    if impl_StreamAttribKHR == nil {
        if !load_extension_proc(&impl_StreamAttribKHR, "eglStreamAttribKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamAttribKHR",
            )
        }
    }
    return impl_StreamAttribKHR(dpy, stream, attribute, value)
}

@(private)
impl_StreamConsumerAcquireAttribKHR: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attrib_list: ^Attrib,
) -> b32

StreamConsumerAcquireAttribKHR :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attrib_list: ^Attrib,
) -> b32 {
    if impl_StreamConsumerAcquireAttribKHR == nil {
        if !load_extension_proc(
            &impl_StreamConsumerAcquireAttribKHR,
            "eglStreamConsumerAcquireAttribKHR",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamConsumerAcquireAttribKHR",
            )
        }
    }
    return impl_StreamConsumerAcquireAttribKHR(dpy, stream, attrib_list)
}

@(private)
impl_StreamConsumerAcquireKHR: proc "c" (dpy: Display, stream: StreamKHR) -> b32

StreamConsumerAcquireKHR :: proc "c" (dpy: Display, stream: StreamKHR) -> b32 {
    if impl_StreamConsumerAcquireKHR == nil {
        if !load_extension_proc(&impl_StreamConsumerAcquireKHR, "eglStreamConsumerAcquireKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamConsumerAcquireKHR",
            )
        }
    }
    return impl_StreamConsumerAcquireKHR(dpy, stream)
}

@(private)
impl_StreamConsumerGLTextureExternalAttribsNV: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attrib_list: ^Attrib,
) -> b32

StreamConsumerGLTextureExternalAttribsNV :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attrib_list: ^Attrib,
) -> b32 {
    if impl_StreamConsumerGLTextureExternalAttribsNV == nil {
        if !load_extension_proc(
            &impl_StreamConsumerGLTextureExternalAttribsNV,
            "eglStreamConsumerGLTextureExternalAttribsNV",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamConsumerGLTextureExternalAttribsNV",
            )
        }
    }
    return impl_StreamConsumerGLTextureExternalAttribsNV(dpy, stream, attrib_list)
}

@(private)
impl_StreamConsumerGLTextureExternalKHR: proc "c" (dpy: Display, stream: StreamKHR) -> b32

StreamConsumerGLTextureExternalKHR :: proc "c" (dpy: Display, stream: StreamKHR) -> b32 {
    if impl_StreamConsumerGLTextureExternalKHR == nil {
        if !load_extension_proc(
            &impl_StreamConsumerGLTextureExternalKHR,
            "eglStreamConsumerGLTextureExternalKHR",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamConsumerGLTextureExternalKHR",
            )
        }
    }
    return impl_StreamConsumerGLTextureExternalKHR(dpy, stream)
}

@(private)
impl_StreamConsumerOutputEXT: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    layer: OutputLayerEXT,
) -> b32

StreamConsumerOutputEXT :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    layer: OutputLayerEXT,
) -> b32 {
    if impl_StreamConsumerOutputEXT == nil {
        if !load_extension_proc(&impl_StreamConsumerOutputEXT, "eglStreamConsumerOutputEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamConsumerOutputEXT",
            )
        }
    }
    return impl_StreamConsumerOutputEXT(dpy, stream, layer)
}

@(private)
impl_StreamConsumerReleaseAttribKHR: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attrib_list: ^Attrib,
) -> b32

StreamConsumerReleaseAttribKHR :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    attrib_list: ^Attrib,
) -> b32 {
    if impl_StreamConsumerReleaseAttribKHR == nil {
        if !load_extension_proc(
            &impl_StreamConsumerReleaseAttribKHR,
            "eglStreamConsumerReleaseAttribKHR",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamConsumerReleaseAttribKHR",
            )
        }
    }
    return impl_StreamConsumerReleaseAttribKHR(dpy, stream, attrib_list)
}

@(private)
impl_StreamConsumerReleaseKHR: proc "c" (dpy: Display, stream: StreamKHR) -> b32

StreamConsumerReleaseKHR :: proc "c" (dpy: Display, stream: StreamKHR) -> b32 {
    if impl_StreamConsumerReleaseKHR == nil {
        if !load_extension_proc(&impl_StreamConsumerReleaseKHR, "eglStreamConsumerReleaseKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamConsumerReleaseKHR",
            )
        }
    }
    return impl_StreamConsumerReleaseKHR(dpy, stream)
}

@(private)
impl_StreamFlushNV: proc "c" (dpy: Display, stream: StreamKHR) -> b32

StreamFlushNV :: proc "c" (dpy: Display, stream: StreamKHR) -> b32 {
    if impl_StreamFlushNV == nil {
        if !load_extension_proc(&impl_StreamFlushNV, "eglStreamFlushNV") {
            unimplemented_contextless("EGL extension function is not available: eglStreamFlushNV")
        }
    }
    return impl_StreamFlushNV(dpy, stream)
}

@(private)
impl_StreamImageConsumerConnectNV: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    num_modifiers: i32,
    modifiers: ^Uint64KHR,
    attrib_list: ^Attrib,
) -> b32

StreamImageConsumerConnectNV :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    num_modifiers: i32,
    modifiers: ^Uint64KHR,
    attrib_list: ^Attrib,
) -> b32 {
    if impl_StreamImageConsumerConnectNV == nil {
        if !load_extension_proc(
            &impl_StreamImageConsumerConnectNV,
            "eglStreamImageConsumerConnectNV",
        ) {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamImageConsumerConnectNV",
            )
        }
    }
    return impl_StreamImageConsumerConnectNV(dpy, stream, num_modifiers, modifiers, attrib_list)
}

@(private)
impl_StreamReleaseImageNV: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    image: Image,
    sync: Sync,
) -> b32

StreamReleaseImageNV :: proc "c" (
    dpy: Display,
    stream: StreamKHR,
    image: Image,
    sync: Sync,
) -> b32 {
    if impl_StreamReleaseImageNV == nil {
        if !load_extension_proc(&impl_StreamReleaseImageNV, "eglStreamReleaseImageNV") {
            unimplemented_contextless(
                "EGL extension function is not available: eglStreamReleaseImageNV",
            )
        }
    }
    return impl_StreamReleaseImageNV(dpy, stream, image, sync)
}

@(private)
impl_SwapBuffersRegion2NOK: proc "c" (
    dpy: Display,
    surface: Surface,
    numRects: i32,
    rects: ^i32,
) -> b32

SwapBuffersRegion2NOK :: proc "c" (
    dpy: Display,
    surface: Surface,
    numRects: i32,
    rects: ^i32,
) -> b32 {
    if impl_SwapBuffersRegion2NOK == nil {
        if !load_extension_proc(&impl_SwapBuffersRegion2NOK, "eglSwapBuffersRegion2NOK") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSwapBuffersRegion2NOK",
            )
        }
    }
    return impl_SwapBuffersRegion2NOK(dpy, surface, numRects, rects)
}

@(private)
impl_SwapBuffersRegionNOK: proc "c" (
    dpy: Display,
    surface: Surface,
    numRects: i32,
    rects: ^i32,
) -> b32

SwapBuffersRegionNOK :: proc "c" (
    dpy: Display,
    surface: Surface,
    numRects: i32,
    rects: ^i32,
) -> b32 {
    if impl_SwapBuffersRegionNOK == nil {
        if !load_extension_proc(&impl_SwapBuffersRegionNOK, "eglSwapBuffersRegionNOK") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSwapBuffersRegionNOK",
            )
        }
    }
    return impl_SwapBuffersRegionNOK(dpy, surface, numRects, rects)
}

@(private)
impl_SwapBuffersWithDamageEXT: proc "c" (
    dpy: Display,
    surface: Surface,
    rects: ^i32,
    n_rects: i32,
) -> b32

SwapBuffersWithDamageEXT :: proc "c" (
    dpy: Display,
    surface: Surface,
    rects: ^i32,
    n_rects: i32,
) -> b32 {
    if impl_SwapBuffersWithDamageEXT == nil {
        if !load_extension_proc(&impl_SwapBuffersWithDamageEXT, "eglSwapBuffersWithDamageEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSwapBuffersWithDamageEXT",
            )
        }
    }
    return impl_SwapBuffersWithDamageEXT(dpy, surface, rects, n_rects)
}

@(private)
impl_SwapBuffersWithDamageKHR: proc "c" (
    dpy: Display,
    surface: Surface,
    rects: ^i32,
    n_rects: i32,
) -> b32

SwapBuffersWithDamageKHR :: proc "c" (
    dpy: Display,
    surface: Surface,
    rects: ^i32,
    n_rects: i32,
) -> b32 {
    if impl_SwapBuffersWithDamageKHR == nil {
        if !load_extension_proc(&impl_SwapBuffersWithDamageKHR, "eglSwapBuffersWithDamageKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglSwapBuffersWithDamageKHR",
            )
        }
    }
    return impl_SwapBuffersWithDamageKHR(dpy, surface, rects, n_rects)
}

@(private)
impl_UnbindWaylandDisplayWL: proc "c" (dpy: Display, display: rawptr) -> b32

UnbindWaylandDisplayWL :: proc "c" (dpy: Display, display: rawptr) -> b32 {
    if impl_UnbindWaylandDisplayWL == nil {
        if !load_extension_proc(&impl_UnbindWaylandDisplayWL, "eglUnbindWaylandDisplayWL") {
            unimplemented_contextless(
                "EGL extension function is not available: eglUnbindWaylandDisplayWL",
            )
        }
    }
    return impl_UnbindWaylandDisplayWL(dpy, display)
}

@(private)
impl_UnlockSurfaceKHR: proc "c" (dpy: Display, surface: Surface) -> b32

UnlockSurfaceKHR :: proc "c" (dpy: Display, surface: Surface) -> b32 {
    if impl_UnlockSurfaceKHR == nil {
        if !load_extension_proc(&impl_UnlockSurfaceKHR, "eglUnlockSurfaceKHR") {
            unimplemented_contextless(
                "EGL extension function is not available: eglUnlockSurfaceKHR",
            )
        }
    }
    return impl_UnlockSurfaceKHR(dpy, surface)
}

@(private)
impl_UnsignalSyncEXT: proc "c" (dpy: Display, sync: Sync, attrib_list: ^Attrib) -> b32

UnsignalSyncEXT :: proc "c" (dpy: Display, sync: Sync, attrib_list: ^Attrib) -> b32 {
    if impl_UnsignalSyncEXT == nil {
        if !load_extension_proc(&impl_UnsignalSyncEXT, "eglUnsignalSyncEXT") {
            unimplemented_contextless(
                "EGL extension function is not available: eglUnsignalSyncEXT",
            )
        }
    }
    return impl_UnsignalSyncEXT(dpy, sync, attrib_list)
}

@(private)
impl_WaitSyncKHR: proc "c" (dpy: Display, sync: SyncKHR, flags: i32) -> i32

WaitSyncKHR :: proc "c" (dpy: Display, sync: SyncKHR, flags: i32) -> i32 {
    if impl_WaitSyncKHR == nil {
        if !load_extension_proc(&impl_WaitSyncKHR, "eglWaitSyncKHR") {
            unimplemented_contextless("EGL extension function is not available: eglWaitSyncKHR")
        }
    }
    return impl_WaitSyncKHR(dpy, sync, flags)
}
