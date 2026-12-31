#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:strings"

foreign import "webgpu"

/*
WebGPU backend implementation for the JS/wasm build.

Binds the `gpu/wasm/webgpu.js` shim and implements the public WebGPU backend
callbacks registered by `webgpu_backend.odin`: instance and adapter queries,
device/resource creation, buffer mapping, command recording, render/compute
passes, pipelines, bind groups, queries and canvas-surface configuration.
Shared metadata mirrored on the core device tables lives in
`webgpu_objects.odin`; this file resolves handles through those tables, routes
labels/refcounts to the shim and frees mirrored state when handles retire.
*/

@(default_calling_convention = "c")
foreign webgpu {
    // -----------------------------------------------------------------------------
    // Global procedures
    // -----------------------------------------------------------------------------

    webgpuCreateInstance      :: proc(descriptor: ^Instance_Descriptor) -> Instance ---
    webgpuGetInstanceFeatures :: proc(features: ^Supported_Instance_Features) ---
    webgpuGetInstanceLimits   :: proc(limits: ^Instance_Limits) ---
    webgpuHasInstanceFeature  :: proc(feature: Instance_Feature_Name) -> bool ---
    webgpuGetProcAddress      :: proc(proc_name: string) -> Proc ---

    // -----------------------------------------------------------------------------
    // Procedures of Adapter
    // -----------------------------------------------------------------------------

    webgpuAdapterGetFeatures   :: proc(adapter: Adapter, features: ^Features) ---
    webgpuAdapterGetInfo       :: proc(adapter: Adapter, info: ^Adapter_Info) ---
    webgpuAdapterGetLimits     :: proc(adapter: Adapter, limits: ^Limits) ---
    webgpuAdapterHasFeature    :: proc(adapter: Adapter, feature: Feature_Name) -> bool ---
    webgpuAdapterRequestDevice :: proc(
        adapter: Adapter,
        #by_ptr descriptor: Device_Descriptor = {},
    ) -> Device ---
    webgpuAdapterAddRef        :: proc(adapter: Adapter) ---
    webgpuAdapterRelease       :: proc(adapter: Adapter) ---
    webgpuAdapterGetLabel      :: proc(adapter: Adapter, label: ^string) ---
    webgpuAdapterSetLabel      :: proc(adapter: Adapter, label: string) ---

    // -----------------------------------------------------------------------------
    // Procedures of Adapter_Info
    // -----------------------------------------------------------------------------

    webgpuAdapterInfoFreeMembers :: proc(adapter_info: Adapter_Info) ---

    // -----------------------------------------------------------------------------
    // Procedures of Bind_Group
    // -----------------------------------------------------------------------------

    webgpuBindGroupSetLabel :: proc(bind_group: Bind_Group, label: string) ---
    webgpuBindGroupAddRef   :: proc(bind_group: Bind_Group) ---
    webgpuBindGroupRelease  :: proc(bind_group: Bind_Group) ---

    // -----------------------------------------------------------------------------
    // Procedures of Bind_Group_Layout
    // -----------------------------------------------------------------------------

    webgpuBindGroupLayoutSetLabel :: proc(bind_group_layout: Bind_Group_Layout, label: string) ---
    webgpuBindGroupLayoutGetLabel :: proc(bind_group_layout: Bind_Group_Layout, label: ^string) ---
    webgpuBindGroupLayoutAddRef   :: proc(bind_group_layout: Bind_Group_Layout) ---
    webgpuBindGroupLayoutRelease  :: proc(bind_group_layout: Bind_Group_Layout) ---

    // -----------------------------------------------------------------------------
    // Procedures of Buffer
    // -----------------------------------------------------------------------------

    webgpuBufferDestroy             :: proc(buffer: Buffer) ---
    webgpuBufferGetConstMappedRange :: proc(buffer: Buffer, offset: uint, size: uint) -> rawptr ---
    webgpuBufferGetMappedRange      :: proc(buffer: Buffer, offset: uint, size: uint) -> rawptr ---
    webgpuBufferGetMapState         :: proc(buffer: Buffer) -> Buffer_Map_State ---
    webgpuBufferGetSize             :: proc(buffer: Buffer) -> u64 ---
    webgpuBufferGetUsage            :: proc(buffer: Buffer) -> Buffer_Usages ---
    webgpuBufferMapAsync :: proc(
        buffer: Buffer,
        mode: Map_Modes,
        offset: uint,
        size: uint,
        callback_info: Buffer_Map_Callback_Info,
    ) -> Future ---
    webgpuBufferReadMappedRange :: proc(
        buffer: Buffer,
        offset: uint,
        data: rawptr,
        size: uint,
    ) -> Status ---
    webgpuBufferSetLabel            :: proc(buffer: Buffer, label: string) ---
    webgpuBufferUnmap               :: proc(buffer: Buffer) ---
    webgpuBufferWriteMappedRange :: proc(
        buffer: Buffer,
        offset: uint,
        data: rawptr,
        size: uint,
    ) -> Status ---
    webgpuBufferAddRef              :: proc(buffer: Buffer) ---
    webgpuBufferRelease             :: proc(buffer: Buffer) ---

    // -----------------------------------------------------------------------------
    // Procedures of command_buffer
    // -----------------------------------------------------------------------------

    webgpuCommandBufferSetLabel :: proc(command_buffer: Command_Buffer, label: string) ---
    webgpuCommandBufferAddRef   :: proc(command_buffer: Command_Buffer) ---
    webgpuCommandBufferRelease  :: proc(command_buffer: Command_Buffer) ---

    // -----------------------------------------------------------------------------
    // Procedures of Command_Encoder
    // -----------------------------------------------------------------------------

    webgpuCommandEncoderBeginComputePass :: proc(
        command_encoder: Command_Encoder,
        #by_ptr descriptor: Compute_Pass_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuCommandEncoderBeginRenderPass :: proc(
        #by_ptr command_encoder: Command_Encoder,
        #by_ptr descriptor: Render_Pass_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuCommandEncoderClearBuffer :: proc(
        command_encoder: Command_Encoder,
        buffer: Buffer,
        offset: u64,
        size: u64,
    ) ---
    webgpuCommandEncoderCopyBufferToBuffer :: proc(
        command_encoder: Command_Encoder,
        source: Buffer,
        source_offset: u64,
        destination: Buffer,
        destination_offset: u64,
        size: u64,
    ) ---
    webgpuCommandEncoderCopyBufferToTexture :: proc(
        command_encoder: Command_Encoder,
        #by_ptr source: Texel_Copy_Buffer_Info,
        #by_ptr destination: Texel_Copy_Texture_Info,
        #by_ptr copy_size: Extent_3D,
    ) ---
    webgpuCommandEncoderCopyTextureToBuffer :: proc(
        command_encoder: Command_Encoder,
        #by_ptr source: Texel_Copy_Texture_Info,
        #by_ptr destination: Texel_Copy_Buffer_Info,
        #by_ptr copy_size: Extent_3D,
    ) ---
    webgpuCommandEncoderCopyTextureToTexture :: proc(
        command_encoder: Command_Encoder,
        #by_ptr source: Texel_Copy_Texture_Info,
        #by_ptr destination: Texel_Copy_Texture_Info,
        #by_ptr copy_size: Extent_3D,
    ) ---
    webgpuCommandEncoderFinish :: proc(
        #by_ptr command_encoder: Command_Encoder,
        #by_ptr descriptor: Command_Buffer_Descriptor = {},
        out: ^Handle_Packed,
    ) ---
    webgpuCommandEncoderInsertDebugMarker :: proc(
        command_encoder: Command_Encoder,
        marker_label: string,
    ) ---
    webgpuCommandEncoderPopDebugGroup        :: proc(command_encoder: Command_Encoder) ---
    webgpuCommandEncoderPushDebugGroup :: proc(
        command_encoder: Command_Encoder,
        group_label: string,
    ) ---
    webgpuCommandEncoderResolveQuerySet :: proc(
        command_encoder: Command_Encoder,
        query_set: Query_Set,
        first_query: u32,
        query_count: u32,
        destination: Buffer,
        destination_offset: u64,
    ) ---
    webgpuCommandEncoderSetLabel :: proc(
        command_encoder: Command_Encoder,
        label: string,
    ) ---
    webgpuCommandEncoderWriteTimestamp :: proc(
        command_encoder: Command_Encoder,
        query_set: Query_Set,
        query_index: u32,
    ) ---
    webgpuCommandEncoderAddRef               :: proc(command_encoder: Command_Encoder) ---
    webgpuCommandEncoderRelease              :: proc(command_encoder: Command_Encoder) ---

    // -----------------------------------------------------------------------------
    // Procedures of Compute_Pass
    // -----------------------------------------------------------------------------

    webgpuComputePassEncoderDispatchWorkgroups :: proc(
        compute_pass_encoder: Compute_Pass,
        workgroup_count_x: u32,
        workgroup_count_y: u32,
        workgroup_count_z: u32,
    ) ---
    webgpuComputePassEncoderDispatchWorkgroupsIndirect :: proc(
        compute_pass_encoder: Compute_Pass,
        indirect_buffer: Buffer,
        indirect_offset: u64,
    ) ---
    webgpuComputePassEncoderEnd :: proc(
        compute_pass_encoder: Compute_Pass,
    ) ---
    webgpuComputePassEncoderInsertDebugMarker :: proc(
        compute_pass_encoder: Compute_Pass,
        marker_label: string,
    ) ---
    webgpuComputePassEncoderPopDebugGroup :: proc(
        compute_pass_encoder: Compute_Pass,
    ) ---
    webgpuComputePassEncoderPushDebugGroup :: proc(
        compute_pass_encoder: Compute_Pass,
        group_label: string,
    ) ---
    webgpuComputePassEncoderSetBindGroup :: proc(
        compute_pass_encoder: Compute_Pass,
        group_index: u32,
        group: Bind_Group,
        dynamic_offset_count: uint,
        dynamic_offsets: [^]u32,
    ) ---
    webgpuComputePassEncoderSetImmediates :: proc(
        compute_pass_encoder: Compute_Pass,
        offset: u32,
        data: rawptr,
        size: uint,
    ) ---
    webgpuComputePassEncoderSetLabel :: proc(
        compute_pass_encoder: Compute_Pass,
        label: string,
    ) ---
    webgpuComputePassEncoderSetPipeline :: proc(
        compute_pass_encoder: Compute_Pass,
        pipeline: Compute_Pipeline,
    ) ---
    webgpuComputePassEncoderAddRef :: proc(
        compute_pass_encoder: Compute_Pass,
    ) ---
    webgpuComputePassEncoderRelease :: proc(
        compute_pass_encoder: Compute_Pass,
    ) ---

    // -----------------------------------------------------------------------------
    // Procedures of Compute_Pipeline
    // -----------------------------------------------------------------------------

    webgpuComputePipelineGetBindGroupLayout :: proc(
        compute_pipeline: Compute_Pipeline,
        group_index: u32,
        out: ^Handle_Packed,
    ) ---
    webgpuComputePipelineSetLabel :: proc(
        compute_pipeline: Compute_Pipeline,
        label: string,
    ) ---
    webgpuComputePipelineAddRef             :: proc(compute_pipeline: Compute_Pipeline) ---
    webgpuComputePipelineRelease            :: proc(compute_pipeline: Compute_Pipeline) ---

    // -----------------------------------------------------------------------------
    // Procedures of Device
    // -----------------------------------------------------------------------------

    webgpuDeviceCreateBindGroup :: proc(
        device: Device,
        #by_ptr descriptor: Bind_Group_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateBindGroupLayout :: proc(
        device: Device,
        #by_ptr descriptor: Bind_Group_Layout_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateBuffer :: proc(
        device: Device,
        #by_ptr descriptor: Buffer_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateCommandEncoder :: proc(
        device: Device,
        #by_ptr descriptor: Command_Encoder_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateComputePipeline :: proc(
        device: Device,
        #by_ptr descriptor: Compute_Pipeline_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateComputePipelineAsync :: proc(
        device: Device,
        #by_ptr descriptor: Compute_Pipeline_Descriptor,
        callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    ) -> Future ---
    webgpuDeviceCreatePipelineLayout :: proc(
        device: Device,
        #by_ptr descriptor: Pipeline_Layout_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateQuerySet :: proc(
        device: Device,
        #by_ptr descriptor: Query_Set_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateRenderBundleEncoder :: proc(
        device: Device,
        #by_ptr descriptor: Render_Bundle_Encoder_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateRenderPipeline :: proc(
        device: Device,
        #by_ptr descriptor: Render_Pipeline_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateRenderPipelineAsync :: proc(
        device: Device,
        #by_ptr descriptor: Render_Pipeline_Descriptor,
        callback_info: Create_Render_Pipeline_Async_Callback_Info,
    ) -> Future ---
    webgpuDeviceCreateSampler :: proc(
        device: Device,
        #by_ptr descriptor: Sampler_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateShaderModule :: proc(
        device: Device,
        #by_ptr descriptor: Shader_Module_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceCreateTexture :: proc(
        device: Device,
        #by_ptr descriptor: Texture_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuDeviceDestroy                    :: proc(device: Device) ---
    webgpuDeviceGetAdapter                 :: proc(device: Device) -> Adapter ---
    webgpuDeviceGetInstance                :: proc(device: Device) -> Instance ---
    webgpuDeviceGetAdapterInfo :: proc(
        device: Device,
        adapter_info: ^Adapter_Info,
    ) -> Status ---
    webgpuDeviceGetFeatures                :: proc(device: Device, features: ^Features) ---
    webgpuDeviceGetLimits                  :: proc(device: Device, limits: ^Limits) -> Status ---
    webgpuDeviceGetLostFuture              :: proc(device: Device) -> Future ---
    webgpuDeviceGetQueue                   :: proc(device: Device, out: ^Handle_Packed) ---
    webgpuDeviceHasFeature :: proc(
        device: Device,
        feature: Feature_Name,
    ) -> bool ---
    webgpuDevicePopErrorScope :: proc(
        device: Device,
        callback_info: Pop_Error_Scope_Callback_Info,
    ) -> Future ---
    webgpuDevicePushErrorScope             :: proc(device: Device, filter: Error_Filter) ---
    webgpuDeviceSetLabel                   :: proc(device: Device, label: string) ---
    webgpuDeviceSetOdinHandle              :: proc(device: Device, handle: rawptr) ---
    webgpuDeviceAddRef                     :: proc(device: Device) ---
    webgpuDeviceRelease                    :: proc(device: Device) ---

    // -----------------------------------------------------------------------------
    // Procedures of External_Texture
    // -----------------------------------------------------------------------------

    webgpuExternalTextureSetLabel :: proc(external_texture: External_Texture, label: string) ---
    webgpuExternalTextureAddRef   :: proc(external_texture: External_Texture) ---
    webgpuExternalTextureRelease  :: proc(external_texture: External_Texture) ---

    // -----------------------------------------------------------------------------
    // Procedures of Instance
    // -----------------------------------------------------------------------------

    webgpuInstanceCreateSurface :: proc(
        instance: Instance,
        #by_ptr selector: Surface_Source_Canvas_HTML_Selector,
    ) -> Surface ---
    webgpuInstanceGetWGSLLanguageFeatures :: proc(
        instance: Instance,
        features: ^Supported_WGSL_Language_Features,
    ) ---
    webgpuInstanceHasWGSLLanguageFeature :: proc(
        instance: Instance,
        feature: WGSL_Language_Feature_Name,
    ) -> bool ---
    webgpuInstanceProcessEvents           :: proc(instance: Instance) ---
    webgpuInstanceRequestAdapter :: proc(
        instance: Instance,
        #by_ptr options: Request_Adapter_Options = {},
    ) -> Adapter ---
    webgpuInstanceWaitAny :: proc(
        instance: Instance,
        future_count: uint,
        futures: [^]^Future_Wait_Info,
        timeout_ns: u64 = max(u64),
    ) -> Wait_Status ---
    webgpuInstanceAddRef                  :: proc(instance: Instance) ---
    webgpuInstanceRelease                 :: proc(instance: Instance) ---

    // -----------------------------------------------------------------------------
    // Procedures of Pipeline_Layout
    // -----------------------------------------------------------------------------

    webgpuPipelineLayoutSetLabel :: proc(pipeline_layout: Pipeline_Layout, label: string) ---
    webgpuPipelineLayoutAddRef   :: proc(pipeline_layout: Pipeline_Layout) ---
    webgpuPipelineLayoutRelease  :: proc(pipeline_layout: Pipeline_Layout) ---

    // -----------------------------------------------------------------------------
    // Procedures of Query_Set
    // -----------------------------------------------------------------------------

    webgpuQuerySetDestroy  :: proc(query_set: Query_Set) ---
    webgpuQuerySetGetCount :: proc(query_set: Query_Set) -> u32 ---
    webgpuQuerySetGetType  :: proc(query_set: Query_Set) -> Query_Type ---
    webgpuQuerySetSetLabel :: proc(query_set: Query_Set, label: string) ---
    webgpuQuerySetAddRef   :: proc(query_set: Query_Set) ---
    webgpuQuerySetRelease  :: proc(query_set: Query_Set) ---

    // -----------------------------------------------------------------------------
    // Procedures of Queue
    // -----------------------------------------------------------------------------

    webgpuQueueOnSubmittedWorkDone :: proc(
        queue: Queue,
        callback_info: Queue_Work_Done_Callback_Info,
    ) -> Future ---
    webgpuQueueSetLabel            :: proc(queue: Queue, label: string) ---
    webgpuQueueSubmit              :: proc(#by_ptr queue: Queue, commands: []Command_Buffer) ---
    webgpuQueueWriteBuffer :: proc(
        queue: Queue,
        buffer: Buffer,
        buffer_offset: u64,
        data: rawptr,
        size: uint,
    ) ---
    webgpuQueueWriteTexture :: proc(
        queue: Queue,
        #by_ptr destination: Texel_Copy_Texture_Info,
        data: rawptr,
        data_size: uint,
        #by_ptr data_layout: Texel_Copy_Buffer_Layout,
        #by_ptr write_size: Extent_3D,
    ) ---
    webgpuQueueAddRef              :: proc(queue: Queue) ---
    webgpuQueueRelease             :: proc(queue: Queue) ---

    // -----------------------------------------------------------------------------
    // Procedures of Render_Bundle
    // -----------------------------------------------------------------------------

    webgpuRenderBundleSetLabel :: proc(render_bundle: Render_Bundle, label: string) ---
    webgpuRenderBundleAddRef   :: proc(render_bundle: Render_Bundle) ---
    webgpuRenderBundleRelease  :: proc(render_bundle: Render_Bundle) ---

    // -----------------------------------------------------------------------------
    // Procedures of Render_Bundle_Encoder
    // -----------------------------------------------------------------------------

    webgpuRenderBundleEncoderDraw :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        vertex_count: u32,
        instance_count: u32,
        first_vertex: u32,
        first_instance: u32,
    ) ---
    webgpuRenderBundleEncoderDrawIndexed :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        index_count: u32,
        instance_count: u32,
        first_index: u32,
        base_vertex: i32,
        first_instance: u32,
    ) ---
    webgpuRenderBundleEncoderDrawIndexedIndirect :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        indirect_buffer: Buffer,
        indirect_offset: u64,
    ) ---
    webgpuRenderBundleEncoderDrawIndirect :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        indirect_buffer: Buffer,
        indirect_offset: u64,
    ) ---
    webgpuRenderBundleEncoderFinish :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        #by_ptr descriptor: Render_Bundle_Descriptor,
        out: ^Handle_Packed,
    ) ---
    webgpuRenderBundleEncoderInsertDebugMarker :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        marker_label: string,
    ) ---
    webgpuRenderBundleEncoderPopDebugGroup :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
    ) ---
    webgpuRenderBundleEncoderPushDebugGroup :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        group_label: string,
    ) ---
    webgpuRenderBundleEncoderSetBindGroup :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        group_index: u32,
        group: Bind_Group,
        dynamic_offset_count: uint,
        dynamic_offsets: [^]u32,
    ) ---
    webgpuRenderBundleEncoderSetImmediates :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        offset: u32,
        data: rawptr,
        size: uint,
    ) ---
    webgpuRenderBundleEncoderSetIndexBuffer :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        buffer: Buffer,
        format: Index_Format,
        offset: u64,
        size: u64,
    ) ---
    webgpuRenderBundleEncoderSetLabel :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        label: string,
    ) ---
    webgpuRenderBundleEncoderSetPipeline :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        pipeline: Render_Pipeline,
    ) ---
    webgpuRenderBundleEncoderSetVertexBuffer :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        slot: u32,
        buffer: Buffer,
        offset: u64,
        size: u64,
    ) ---
    webgpuRenderBundleEncoderAddRef :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
    ) ---
    webgpuRenderBundleEncoderRelease :: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
    ) ---

    // -----------------------------------------------------------------------------
    // Procedures of Render_Pass
    // -----------------------------------------------------------------------------

    webgpuRenderPassEncoderBeginOcclusionQuery :: proc(
        render_pass_encoder: Render_Pass,
        query_index: u32,
    ) ---
    webgpuRenderPassEncoderDraw :: proc(
        render_pass_encoder: Render_Pass,
        vertex_count: u32,
        instance_count: u32,
        first_vertex: u32,
        first_instance: u32,
    ) ---
    webgpuRenderPassEncoderDrawIndexed :: proc(
        render_pass_encoder: Render_Pass,
        index_count: u32,
        instance_count: u32,
        first_index: u32,
        base_vertex: i32,
        first_instance: u32,
    ) ---
    webgpuRenderPassEncoderDrawIndexedIndirect :: proc(
        render_pass_encoder: Render_Pass,
        indirect_buffer: Buffer,
        indirect_offset: u64,
    ) ---
    webgpuRenderPassEncoderDrawIndirect :: proc(
        render_pass_encoder: Render_Pass,
        indirect_buffer: Buffer,
        indirect_offset: u64,
    ) ---
    webgpuRenderPassEncoderEnd                 :: proc(#by_ptr render_pass_encoder: Render_Pass) ---
    webgpuRenderPassEncoderEndOcclusionQuery   :: proc(render_pass_encoder: Render_Pass) ---
    webgpuRenderPassEncoderExecuteBundles :: proc(
        render_pass_encoder: Render_Pass,
        bundle_count: uint,
        bundles: [^]Render_Bundle,
    ) ---
    webgpuRenderPassEncoderInsertDebugMarker :: proc(
        render_pass_encoder: Render_Pass,
        marker_label: string,
    ) ---
    webgpuRenderPassEncoderPopDebugGroup       :: proc(render_pass_encoder: Render_Pass) ---
    webgpuRenderPassEncoderPushDebugGroup :: proc(
        render_pass_encoder: Render_Pass,
        group_label: string,
    ) ---
    webgpuRenderPassEncoderSetBindGroup :: proc(
        render_pass_encoder: Render_Pass,
        group_index: u32,
        group: Bind_Group,
        dynamic_offsets: []u32,
    ) ---
    webgpuRenderPassEncoderSetBlendConstant :: proc(
        render_pass_encoder: Render_Pass,
        color: Color,
    ) ---
    webgpuRenderPassEncoderSetImmediates :: proc(
        render_pass_encoder: Render_Pass,
        offset: u32,
        data: rawptr,
        size: uint,
    ) ---
    webgpuRenderPassEncoderSetIndexBuffer :: proc(
        render_pass_encoder: Render_Pass,
        buffer: Buffer,
        format: Index_Format,
        offset: u64,
        size: u64,
    ) ---
    webgpuRenderPassEncoderSetLabel :: proc(
        render_pass_encoder: Render_Pass,
        label: string,
    ) ---
    webgpuRenderPassEncoderSetPipeline :: proc(
        render_pass_encoder: Render_Pass,
        pipeline: Render_Pipeline,
    ) ---
    webgpuRenderPassEncoderSetScissorRect :: proc(
        render_pass_encoder: Render_Pass,
        x: u32,
        y: u32,
        width: u32,
        height: u32,
    ) ---
    webgpuRenderPassEncoderSetStencilReference :: proc(
        render_pass_encoder: Render_Pass,
        reference: u32,
    ) ---
    webgpuRenderPassEncoderSetVertexBuffer :: proc(
        render_pass_encoder: Render_Pass,
        slot: u32,
        buffer: Buffer,
        offset: u64,
        size: u64,
    ) ---
    webgpuRenderPassEncoderSetViewport :: proc(
        render_pass_encoder: Render_Pass,
        x: f32,
        y: f32,
        width: f32,
        height: f32,
        min_depth: f32,
        max_depth: f32,
    ) ---
    webgpuRenderPassEncoderAddRef              :: proc(render_pass_encoder: Render_Pass) ---
    webgpuRenderPassEncoderRelease             :: proc(render_pass_encoder: Render_Pass) ---

    // -----------------------------------------------------------------------------
    // Procedures of Render_Pipeline
    // -----------------------------------------------------------------------------

    webgpuRenderPipelineGetBindGroupLayout :: proc(
        render_pipeline: Render_Pipeline,
        group_index: u32,
        out: ^Handle_Packed,
    ) ---
    webgpuRenderPipelineSetLabel :: proc(
        render_pipeline: Render_Pipeline,
        label: string,
    ) ---
    webgpuRenderPipelineAddRef             :: proc(render_pipeline: Render_Pipeline) ---
    webgpuRenderPipelineRelease            :: proc(render_pipeline: Render_Pipeline) ---

    // -----------------------------------------------------------------------------
    // Procedures of Sampler
    // -----------------------------------------------------------------------------

    webgpuSamplerSetLabel :: proc(sampler: Sampler, label: string) ---
    webgpuSamplerAddRef   :: proc(sampler: Sampler) ---
    webgpuSamplerRelease  :: proc(sampler: Sampler) ---

    // -----------------------------------------------------------------------------
    // Procedures of Shader_Module
    // -----------------------------------------------------------------------------

    webgpuShaderModuleGetCompilationInfo :: proc(
        shader_module: Shader_Module,
        callback_info: Compilation_Info_Callback_Info,
    ) -> Future ---
    webgpuShaderModuleSetLabel           :: proc(shader_module: Shader_Module, label: string) ---
    webgpuShaderModuleAddRef             :: proc(shader_module: Shader_Module) ---
    webgpuShaderModuleRelease            :: proc(shader_module: Shader_Module) ---

    // -----------------------------------------------------------------------------
    // Procedures of Supported_Instance_Features
    // -----------------------------------------------------------------------------

    webgpuSupportedInstanceFeaturesFreeMembers :: proc(
        supported_instance_features: Supported_Instance_Features,
    ) ---

    // -----------------------------------------------------------------------------
    // Procedures of Supported_WGSL_Language_Features
    // -----------------------------------------------------------------------------

    webgpuSupportedWGSLLanguageFeaturesFreeMembers :: proc(
        supported_wgsl_language_features: Supported_WGSL_Language_Features,
    ) ---

    // -----------------------------------------------------------------------------
    // Procedures of surface
    // -----------------------------------------------------------------------------

    webgpuSurfaceConfigure :: proc(
        surface: Surface,
        #by_ptr config: Surface_Configuration,
    ) ---
    webgpuSurfaceGetConfiguration :: proc(
        surface: Surface,
        config: ^Surface_Configuration,
    ) -> bool ---
    webgpuSurfaceGetCapabilities :: proc(
        surface: Surface,
        adapter: Adapter,
        capabilities: ^Surface_Capabilities,
    ) -> Status ---
    webgpuSurfaceGetCurrentTexture :: proc(surface: Surface, surface_texture: ^Surface_Texture) ---
    webgpuSurfacePresent           :: proc(surface: Surface) -> Status ---
    webgpuSurfaceSetLabel          :: proc(surface: Surface, label: string) ---
    webgpuSurfaceUnconfigure       :: proc(surface: Surface) ---
    webgpuSurfaceAddRef            :: proc(surface: Surface) ---
    webgpuSurfaceRelease           :: proc(surface: Surface) ---

    // -----------------------------------------------------------------------------
    // Procedures of Surface_Capabilities
    // -----------------------------------------------------------------------------

    webgpuSurfaceCapabilitiesFreeMembers :: proc(surface_capabilities: Surface_Capabilities) ---

    // -----------------------------------------------------------------------------
    // Procedures of Texture
    // -----------------------------------------------------------------------------

    webgpuTextureCreateView :: proc(
        #by_ptr texture: Texture,
        descriptor: ^Texture_View_Descriptor = nil,
        out: ^Handle_Packed,
    ) ---
    webgpuTextureDestroy                        :: proc(texture: Texture) ---
    webgpuTextureGetDepthOrArrayLayers          :: proc(texture: Texture) -> u32 ---
    webgpuTextureGetDimension                   :: proc(texture: Texture) -> Texture_Dimension ---
    webgpuTextureGetFormat                      :: proc(texture: Texture) -> Texture_Format ---
    webgpuTextureGetHeight                      :: proc(texture: Texture) -> u32 ---
    webgpuTextureGetMipLevelCount               :: proc(texture: Texture) -> u32 ---
    webgpuTextureGetSampleCount                 :: proc(texture: Texture) -> u32 ---
    webgpuTextureGetSize                        :: proc(texture: Texture, out: ^Extent_3D) ---
    webgpuTextureGetTextureBindingViewDimension :: proc(
        texture: Texture,
    ) -> Texture_View_Dimension ---
    webgpuTextureGetUsage                       :: proc(texture: Texture) -> Texture_Usages ---
    webgpuTextureGetWidth                       :: proc(texture: Texture) -> u32 ---
    webgpuTextureSetLabel                       :: proc(texture: Texture, label: string) ---
    webgpuTextureAddRef                         :: proc(texture: Texture) ---
    webgpuTextureRelease                        :: proc(texture: Texture) ---

    // -----------------------------------------------------------------------------
    // Procedures of Texture_View
    // -----------------------------------------------------------------------------

    webgpuTextureViewGetTexture :: proc(texture_view: Texture_View) -> Texture ---
    webgpuTextureViewSetLabel   :: proc(texture_view: Texture_View, label: string) ---
    webgpuTextureViewAddRef     :: proc(texture_view: Texture_View) ---
    webgpuTextureViewRelease    :: proc(texture_view: Texture_View) ---
}

// -----------------------------------------------------------------------------
// Global procedures
// -----------------------------------------------------------------------------

/*
Returns the instance features reported by the WebGPU shim.

Returns:

- A copied `Instance_Features` list owned by the caller.

Note:

- The shim list is allocated in JS memory and freed before returning.
*/
webgpu_get_instance_features :: proc(loc := #caller_location) -> (features: Instance_Features) {
    supported: Supported_Instance_Features
    webgpuGetInstanceFeatures(&supported)
    // The shim allocates the list with `js_alloc`; copy it out and release it.
    defer webgpuSupportedInstanceFeaturesFreeMembers(supported)
    for feature in supported.features {
        append(&features, feature)
    }
    return
}

/*
Returns the WebGPU instance limits reported by the shim.

Returns:

- The `Instance_Limits` filled by the shim.
*/
webgpu_get_instance_limits :: proc(loc := #caller_location) -> (limits: Instance_Limits) {
    webgpuGetInstanceLimits(&limits)
    return
}

/*
Reports whether the WebGPU instance exposes `feature`.

Inputs:

- `feature`: Instance feature to test.

Returns:

- `true` when the shim reports the instance feature.
*/
webgpu_has_instance_feature :: proc(
    feature: Instance_Feature_Name,
    loc := #caller_location,
) -> bool {
    return webgpuHasInstanceFeature(feature)
}

/*
Accepts and ignores a log callback on the browser backend.

Inputs:

- `callback`: Requested log callback (ignored on the browser).
- `userdata`: Userdata forwarded with log messages (ignored).

Note:

- Web log output goes to the browser console, which the embedder already controls.
*/
webgpu_set_log_callback :: proc(
    callback: Log_Callback,
    userdata: rawptr,
    loc := #caller_location,
) {
    // Native backends log through a callback; the web runtime forwards `print`
    // and panics to the JS console, which the embedder already controls.
}

/*
Accepts and ignores the requested log level on the browser backend.

Inputs:

- `level`: Requested log level (ignored on the browser).

Note:

- Web log output is controlled by the browser console.
*/
webgpu_set_log_level :: proc(level: Log_Level, loc := #caller_location) {
    // See `webgpu_set_log_callback`: log output is the browser console.
}

/*
Returns the WebGPU backend version number.

Returns:

- Always `0`; the web build has no native ABI to version.
*/
webgpu_get_version :: proc(loc := #caller_location) -> u32 {
    // There is no native ABI to version on the web.
    return 0
}

// -----------------------------------------------------------------------------
// Procedures of Adapter
// -----------------------------------------------------------------------------

/*
Copies the strings of a shim-filled `Adapter_Info` into `allocator` and frees
the shim strings.
*/
_webgpu_clone_adapter_info :: proc(
    raw: Adapter_Info,
    allocator: runtime.Allocator,
) -> Adapter_Info {
    // Clone each shim string, then free the JS allocations.
    info := raw
    if len(raw.name) > 0 {
        info.name = strings.clone(raw.name, allocator)
    }
    if len(raw.device_pci_bus_id) > 0 {
        info.device_pci_bus_id = strings.clone(raw.device_pci_bus_id, allocator)
    }
    if len(raw.driver) > 0 {
        info.driver = strings.clone(raw.driver, allocator)
    }
    if len(raw.driver_info) > 0 {
        info.driver_info = strings.clone(raw.driver_info, allocator)
    }
    webgpuAdapterInfoFreeMembers(raw)
    return info
}

/*
Returns the feature set enabled on a WebGPU adapter.

Inputs:

- `adapter`: Adapter handle.

Returns:

- The feature set cached when the adapter was wrapped.
*/
webgpu_adapter_get_features :: proc(
    adapter: Adapter,
    loc := #caller_location,
) -> (
    features: Features,
) {
    // Read the cached feature set from the adapter wrapper.
    return _webgpu_adapter_impl(adapter, loc).features
}

/*
Returns information about a WebGPU adapter.

Inputs:

- `adapter`: Adapter handle.
- `allocator`: Allocator that owns the returned strings or slices.

Returns:

- Adapter strings copied into `allocator`; free with `adapter_info_free_members()`.

Note:

- The shim strings are copied out of JS memory and freed after copying.
*/
webgpu_adapter_get_info :: proc(
    adapter: Adapter,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    info: Adapter_Info,
) {
    // Ask the shim for raw info, then clone its strings.
    raw: Adapter_Info
    webgpuAdapterGetInfo(_webgpu_adapter_handle(adapter, loc), &raw)
    return _webgpu_clone_adapter_info(raw, allocator)
}

/*
Frees the strings owned by an adapter info value.

Inputs:

- `adapter_info`: Adapter info value whose strings are freed.
- `allocator`: Allocator that owns the returned strings or slices.

Note:

- Only strings cloned by `webgpu_adapter_get_info()` are freed.
*/
webgpu_adapter_info_free_members :: proc(
    adapter_info: Adapter_Info,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Free each owned adapter-info string.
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
Returns the limits cached on a WebGPU adapter wrapper.

Inputs:

- `adapter`: Adapter handle.

Returns:

- The adapter limits cached at creation.
*/
webgpu_adapter_get_limits :: proc(adapter: Adapter, loc := #caller_location) -> Limits {
    return _webgpu_adapter_impl(adapter, loc).limits
}

/*
Reports whether a WebGPU adapter supports `feature`.

Inputs:

- `adapter`: Adapter handle.
- `feature`: Feature to test.

Returns:

- `true` when the shim adapter reports the feature.
*/
webgpu_adapter_has_feature :: proc(
    adapter: Adapter,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    return webgpuAdapterHasFeature(_webgpu_adapter_handle(adapter, loc), feature)
}

/*
Creates a WebGPU device from an adapter.

Inputs:

- `adapter`: Adapter handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Device` wrapper, or `nil` when the shim refuses the request.

Note:

- The shim device callbacks are installed while wrapping the device.
*/
webgpu_adapter_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    js_device := webgpuAdapterRequestDevice(_webgpu_adapter_handle(adapter, loc), descriptor)
    if js_device == nil {
        return nil
    }
    return _webgpu_wrap_device(adapter, js_device, descriptor, loc)
}

/*
Returns the debug label of a WebGPU adapter.

Inputs:

- `adapter`: Adapter handle.

Returns:

- The owned label stored on the adapter wrapper.
*/
webgpu_adapter_get_label :: proc(adapter: Adapter, loc := #caller_location) -> string {
    return _webgpu_adapter_impl(adapter, loc).label
}

/*
Replaces the WebGPU adapter debug label.

Inputs:

- `adapter`: Adapter handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_adapter_set_label :: proc(adapter: Adapter, label: string, loc := #caller_location) {
    impl := _webgpu_adapter_impl(adapter, loc)
    // Mirror the label in the Odin-readable copy and on the JS adapter object.
    new_label := label != "" ? strings.clone(label, impl.allocator) : ""
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    impl.label = new_label
    webgpuAdapterSetLabel(impl.js_handle, label)
}

/*
Retains one reference to a WebGPU adapter.

Inputs:

- `adapter`: Adapter handle.

Note:

- Increments the shared adapter implementation refcount.
*/
webgpu_adapter_add_ref :: proc(adapter: Adapter, loc := #caller_location) {
    impl := _webgpu_adapter_impl(adapter, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGPU adapter.

Inputs:

- `adapter`: Adapter handle.

Note:

- At zero the JS adapter is released, the owned label freed and the instance reference
  dropped.
*/
webgpu_adapter_release :: proc(adapter: Adapter, loc := #caller_location) {
    // Drop the wrapper reference; the last one releases the JS adapter.
    if adapter == nil {
        return
    }
    impl := _webgpu_adapter_impl(adapter, loc)
    if release_ref(impl, loc) {
        webgpuAdapterRelease(impl.js_handle)
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        instance := impl.instance
        allocator := impl.allocator
        free(impl, allocator)
        instance_release(instance, loc)
    }
}

// -----------------------------------------------------------------------------
// Adapter private procedures
// -----------------------------------------------------------------------------

/*
Computes the texture-format capabilities of a WebGPU adapter.

Inputs:

- `adapter`: Adapter handle.
- `format`: Texture format to query.

Returns:

- Capabilities derived from the adapter feature set.

Note:

- Browsers expose no per-format query, so the guaranteed format table is gated by the
  adapter features.
*/
webgpu_adapter_texture_format_capabilities :: proc(
    adapter: Adapter,
    format: Texture_Format,
    loc := #caller_location,
) -> (
    caps: Texture_Format_Capabilities,
) {
    // Browsers expose no per-format capability query, so report what the WebGPU
    // spec guarantees (the same table the validation path uses), gated by the
    // adapter's features. `Sampled_Minmax` stays unset: WebGPU has no min/max
    // reduction sampler.
    features := webgpu_adapter_get_features(adapter, loc)
    guaranteed := texture_format_guaranteed_format_features(format, features[:], loc)

    if .Copy_Src in guaranteed.allowed_usages {
        caps |= {.Copy_Src}
    }
    if .Copy_Dst in guaranteed.allowed_usages {
        caps |= {.Copy_Dst}
    }
    if .Texture_Binding in guaranteed.allowed_usages {
        caps |= {.Sampled}
    }

    if .Render_Attachment in guaranteed.allowed_usages {
        if texture_format_is_depth_stencil_format(format) {
            caps |= {.Depth_Stencil_Attachment}
        } else {
            caps |= {.Color_Attachment}
            // `Color_Attachment_Blend` implies color-attachable, so only set it
            // for formats that are actually renderable.
            if .Blendable in guaranteed.flags {
                caps |= {.Color_Attachment_Blend}
            }
        }
    }

    if .Storage_Binding in guaranteed.allowed_usages {
        if .Storage_Read_Only in guaranteed.flags {caps |= {.Storage_Read_Only}}
        if .Storage_Write_Only in guaranteed.flags {caps |= {.Storage_Write_Only}}
        if .Storage_Read_Write in guaranteed.flags {caps |= {.Storage_Read_Write}}
        if .Storage_Atomic in guaranteed.flags {caps |= {.Storage_Atomic}}
    }

    if .Filterable in guaranteed.flags {caps |= {.Sampled_Linear}}
    if .Multisample_X2 in guaranteed.flags {caps |= {.Multisample_X2}}
    if .Multisample_X4 in guaranteed.flags {caps |= {.Multisample_X4}}
    if .Multisample_X8 in guaranteed.flags {caps |= {.Multisample_X8}}
    if .Multisample_X16 in guaranteed.flags {caps |= {.Multisample_X16}}
    if .Multisample_Resolve in guaranteed.flags {caps |= {.Multisample_Resolve}}

    return
}

// -----------------------------------------------------------------------------
// Procedures of Bind_Group
// -----------------------------------------------------------------------------

/*
Returns an empty label; WebGPU bind-group labels live only on the JS shim object.
*/
webgpu_bind_group_get_label :: proc(bind_group: Bind_Group, loc := #caller_location) -> string {
    return ""
}

/*
Replaces the WebGPU bind group debug label.

Inputs:

- `bind_group`: Bind group handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_bind_group_set_label :: proc(
    bind_group: Bind_Group,
    label: string,
    loc := #caller_location,
) {
    webgpuBindGroupSetLabel(bind_group, label)
}

/*
Retains one reference to a WebGPU bind group.

Inputs:

- `bind_group`: Bind group handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_bind_group_add_ref :: proc(bind_group: Bind_Group, loc := #caller_location) {
    device_impl := _webgpu_device_impl(bind_group.device, loc)
    if meta, found := device_impl.bind_groups[bind_group.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuBindGroupAddRef(bind_group)
}

/*
Releases one reference to a WebGPU bind group.

Inputs:

- `bind_group`: Bind group handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry. The tracker state attached to the bind group is freed as well.
*/
webgpu_bind_group_release :: proc(bind_group: Bind_Group, loc := #caller_location) {
    webgpuBindGroupRelease(bind_group)
    device_impl := _webgpu_device_impl(bind_group.device, loc)
    meta, found := device_impl.bind_groups[bind_group.handle]
    if !found || meta == nil {
        return
    }
    // Metadata follows the JS handle refcount; the last release removes both
    // tracker state and the packed-handle map entry.
    if release_ref(&meta.base, loc) {
        bind_group_states_free(&meta.base.used)
        delete_key(&device_impl.bind_groups, bind_group.handle)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared bind-group metadata behind a WebGPU bind group handle, or
`nil` when the handle is not live.

Inputs:

- `bind_group`: Public bind group handle to resolve.

Returns:

- The shared bind-group header, or `nil` when the handle is not live.
*/
webgpu_bind_group_get_internal_impl :: proc "contextless" (
    bind_group: Bind_Group,
    loc := #caller_location,
) -> ^_Bind_Group_Impl {
    // Resolve the shared metadata through the device table.
    if bind_group == {} || bind_group.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(bind_group.device, loc)
    meta, found := device_impl.bind_groups[bind_group.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

// -----------------------------------------------------------------------------
// Procedures of Bind_Group_Layout
// -----------------------------------------------------------------------------

/*
Returns the bind-group-layout debug label stored by the shim.

Inputs:

- `bind_group_layout`: Bind-group layout handle.

Returns:

- The label written by the shim; it points into JS-owned memory.

Note:

- The returned string is invalidated by the next label change or release.
*/
webgpu_bind_group_layout_get_label :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> string {
    // Ask the shim for its label copy.
    label: string
    webgpuBindGroupLayoutGetLabel(bind_group_layout, &label)
    return label
}

/*
Replaces the WebGPU bind-group layout debug label.

Inputs:

- `bind_group_layout`: Bind-group layout handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_bind_group_layout_set_label :: proc(
    bind_group_layout: Bind_Group_Layout,
    label: string,
    loc := #caller_location,
) {
    webgpuBindGroupLayoutSetLabel(bind_group_layout, label)
}

/*
Retains one reference to a WebGPU bind-group layout.

Inputs:

- `bind_group_layout`: Bind-group layout handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_bind_group_layout_add_ref :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    // Retain the mirrored layout metadata and the JS handle.
    device_impl := _webgpu_device_impl(bind_group_layout.device, loc)
    if meta, found := device_impl.bind_group_layouts[bind_group_layout.handle];
       found && meta != nil {
        add_ref(meta, loc)
    }
    webgpuBindGroupLayoutAddRef(bind_group_layout)
}

/*
Releases one reference to a WebGPU bind-group layout.

Inputs:

- `bind_group_layout`: Bind-group layout handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry. The owned binding-entry map is freed as well.
*/
webgpu_bind_group_layout_release :: proc(
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) {
    // Drop the JS handle and free layout metadata at zero.
    webgpuBindGroupLayoutRelease(bind_group_layout)
    device_impl := _webgpu_device_impl(bind_group_layout.device, loc)
    meta, found := device_impl.bind_group_layouts[bind_group_layout.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(meta, loc) {
        delete_key(&device_impl.bind_group_layouts, bind_group_layout.handle)
        delete(meta.entries)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared bind-group-layout metadata behind a WebGPU layout handle, or
`nil` when the handle is not live.
*/
webgpu_bind_group_layout_get_impl :: proc "contextless" (
    bind_group_layout: Bind_Group_Layout,
    loc := #caller_location,
) -> ^_Bind_Group_Layout_Impl {
    // Resolve the shared layout metadata through the device table.
    if bind_group_layout == {} || bind_group_layout.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(bind_group_layout.device, loc)
    meta, found := device_impl.bind_group_layouts[bind_group_layout.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

// -----------------------------------------------------------------------------
// Procedures of Buffer
// -----------------------------------------------------------------------------

/*
Destroys the WebGPU buffer and marks its metadata destroyed.

Inputs:

- `buffer`: Buffer handle.

Note:

- The handle stays releaseable; later lookups treat it as destroyed.
*/
webgpu_buffer_destroy :: proc(buffer: Buffer, loc := #caller_location) {
    device_impl := _webgpu_device_impl(buffer.device, loc)
    if meta, found := device_impl.buffers[buffer.handle]; found && meta != nil {
        meta.destroyed = true
    }
    webgpuBufferDestroy(buffer)
}

/*
No-op mapping flush for the WebGPU backend; submissions are flushed by the shim.
*/
webgpu_buffer_flush_mapped_ranges :: proc(
    buffer: Buffer,
    offset: uint,
    size: uint,
    loc := #caller_location,
) {}

/*
Returns an empty label; WebGPU buffer labels live only on the JS shim object.
*/
webgpu_buffer_get_label :: proc(buffer: Buffer, loc := #caller_location) -> string {
    return ""
}

/*
Returns a read-only host pointer into a mapped WebGPU buffer range.

Inputs:

- `buffer`: Buffer handle.
- `offset`: Byte offset within the mapping or buffer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.

Returns:

- Pointer to the mapped range, or `nil` when the buffer is not mapped.

Note:

- A `size` of `0` maps from `offset` to the end of the mapping.
*/
webgpu_buffer_get_const_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    // The core API spells "to the end of the mapping" as size 0; the shim wants
    // the `WHOLE_MAP_SIZE` sentinel.
    shim_size := size == 0 ? WHOLE_MAP_SIZE : size
    return webgpuBufferGetConstMappedRange(buffer, offset, shim_size)
}

/*
Returns a read/write host pointer into a mapped WebGPU buffer range.

Inputs:

- `buffer`: Buffer handle.
- `offset`: Byte offset within the mapping or buffer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.

Returns:

- Pointer to the mapped range, or `nil` when the buffer is not mapped.

Note:

- A `size` of `0` maps from `offset` to the end of the mapping.
*/
webgpu_buffer_get_mapped_range :: proc(
    buffer: Buffer,
    offset: uint = 0,
    size: uint = WHOLE_MAP_SIZE,
    loc := #caller_location,
) -> rawptr {
    // The core API spells "to the end of the mapping" as size 0; the shim wants
    // the `WHOLE_MAP_SIZE` sentinel.
    shim_size := size == 0 ? WHOLE_MAP_SIZE : size
    return webgpuBufferGetMappedRange(buffer, offset, shim_size)
}

/*
Returns the current mapping state of a WebGPU buffer.

Inputs:

- `buffer`: Buffer handle.

Returns:

- The shim-reported `Buffer_Map_State`.
*/
webgpu_buffer_get_map_state :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Map_State {
    return webgpuBufferGetMapState(buffer)
}

/*
Returns the visible size of a WebGPU buffer.

Inputs:

- `buffer`: Buffer handle.

Returns:

- Buffer size in bytes.
*/
webgpu_buffer_get_size :: proc(buffer: Buffer, loc := #caller_location) -> u64 {
    return webgpuBufferGetSize(buffer)
}

/*
Returns the public usage mask of a WebGPU buffer.

Inputs:

- `buffer`: Buffer handle.

Returns:

- The usage flags supplied at creation.
*/
webgpu_buffer_get_usage :: proc(buffer: Buffer, loc := #caller_location) -> Buffer_Usages {
    return webgpuBufferGetUsage(buffer)
}

/*
Starts an asynchronous mapping of a WebGPU buffer range.

Inputs:

- `buffer`: Buffer handle.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset within the mapping or buffer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.
- `callback_info`: Callback and userdata notified when the operation completes.

Returns:

- A shim future that resolves when the mapping request finishes.

Note:

- A `size` of `0` means the rest of the buffer and is translated to the shim sentinel.
*/
webgpu_buffer_map_async :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    callback_info: Buffer_Map_Callback_Info,
    loc := #caller_location,
) -> Future {
    // Convert the "until end of buffer" size sentinel before reaching the shim,
    // which would otherwise request a zero-byte mapping.
    shim_size := size == 0 ? WHOLE_MAP_SIZE : size
    return webgpuBufferMapAsync(buffer, Map_Modes{mode}, offset, shim_size, callback_info)
}

/*
Maps a WebGPU buffer range synchronously and returns its host pointer.

Inputs:

- `buffer`: Buffer handle.
- `mode`: Read or write mapping mode.
- `offset`: Byte offset within the mapping or buffer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.

Returns:

- Pointer to the mapped range, or `nil` when mapping fails.

Note:

- An already-mapped buffer returns its existing range; otherwise the map future is
  waited on through the shim.
*/
webgpu_buffer_map_sync :: proc(
    buffer: Buffer,
    mode: Map_Mode,
    offset: uint,
    size: uint,
    loc := #caller_location,
) -> rawptr {
    // WebGPU maps asynchronously, but the wasm entry points are `promising`, so
    // `instance_wait_any` can suspend until `buffer_map_async` completes.
    if webgpu_buffer_get_map_state(buffer, loc) == .Mapped {
        // Already mapped (for example at creation): just hand out the range.
        return webgpu_buffer_get_mapped_range(buffer, offset, size, loc)
    }

    future := webgpu_buffer_map_async(buffer, mode, offset, size, {}, loc)
    info := Future_Wait_Info {
        future = future,
    }
    // Wait on the owning device's instance; the WebGPU wait path resolves the
    // instance payload before dispatching to the shim.
    instance := _webgpu_device_impl(buffer.device, loc).instance
    _ = webgpu_instance_wait_any(instance, []^Future_Wait_Info{&info}, max(u64), loc)

    if webgpu_buffer_get_map_state(buffer, loc) != .Mapped {
        // The request was refused (validation error, destroyed buffer, ...).
        return nil
    }
    return webgpu_buffer_get_mapped_range(buffer, offset, size, loc)
}

/*
Copies data out of a mapped WebGPU buffer range into `data`.

Inputs:

- `buffer`: Buffer handle.
- `offset`: Byte offset within the mapping or buffer.
- `data`: Host data pointer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.

Returns:

- Status returned by the JS shim.
*/
webgpu_buffer_read_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    // Forward the mapped-range copy to the shim.
    return webgpuBufferReadMappedRange(buffer, offset, data, size)
}

/*
Replaces the WebGPU buffer debug label.

Inputs:

- `buffer`: Buffer handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_buffer_set_label :: proc(buffer: Buffer, label: string, loc := #caller_location) {
    webgpuBufferSetLabel(buffer, label)
}

/*
Unmaps a mapped WebGPU buffer.

Inputs:

- `buffer`: Buffer handle.
*/
webgpu_buffer_unmap :: proc(buffer: Buffer, loc := #caller_location) {
    webgpuBufferUnmap(buffer)
}

/*
Copies `data` into a mapped WebGPU buffer range.

Inputs:

- `buffer`: Buffer handle.
- `offset`: Byte offset within the mapping or buffer.
- `data`: Host data pointer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.

Returns:

- Status returned by the JS shim.
*/
webgpu_buffer_write_mapped_range :: proc(
    buffer: Buffer,
    offset: uint,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) -> Status {
    // Forward the mapped-range copy to the shim.
    return webgpuBufferWriteMappedRange(buffer, offset, data, size)
}

/*
Retains one reference to a WebGPU buffer.

Inputs:

- `buffer`: Buffer handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_buffer_add_ref :: proc(buffer: Buffer, loc := #caller_location) {
    device_impl := _webgpu_device_impl(buffer.device, loc)
    if meta, found := device_impl.buffers[buffer.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuBufferAddRef(buffer)
}

/*
Releases one reference to a WebGPU buffer.

Inputs:

- `buffer`: Buffer handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_buffer_release :: proc(buffer: Buffer, loc := #caller_location) {
    // Release the JS buffer and free mirrored metadata at zero.
    webgpuBufferRelease(buffer)
    device_impl := _webgpu_device_impl(buffer.device, loc)
    meta, found := device_impl.buffers[buffer.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.buffers, buffer.handle)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared buffer metadata behind a WebGPU buffer handle.
*/
webgpu_buffer_get_internal_impl :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    // Resolve the shared metadata through the device table.
    device_impl := _webgpu_device_impl(buffer.device, loc)
    meta, found := device_impl.buffers[buffer.handle]
    assert_contextless(found && meta != nil, "invalid WebGPU buffer", loc)
    return &meta.base
}

/*
Returns shared buffer metadata when the WebGPU handle is live, or nil.
*/
webgpu_buffer_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    buffer: Buffer,
    loc := #caller_location,
) -> ^_Buffer_Impl {
    // Probe the device table without panicking on stale handles.
    if buffer == {} || buffer.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(buffer.device, loc)
    meta, found := device_impl.buffers[buffer.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

// -----------------------------------------------------------------------------
// Procedures of Command_Buffer
// -----------------------------------------------------------------------------

/*
Returns an empty label; WebGPU command-buffer labels live only on the JS shim object.
*/
webgpu_command_buffer_get_label :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU command buffer debug label.

Inputs:

- `command_buffer`: Command buffer handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_command_buffer_set_label :: proc(
    command_buffer: Command_Buffer,
    label: string,
    loc := #caller_location,
) {
    webgpuCommandBufferSetLabel(command_buffer, label)
}

/*
Retains one reference to a WebGPU command buffer.

Inputs:

- `command_buffer`: Command buffer handle.

Note:

- Forwards the reference to the JS shim handle.
*/
webgpu_command_buffer_add_ref :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    webgpuCommandBufferAddRef(command_buffer)
}

/*
Releases one reference to a WebGPU command buffer.

Inputs:

- `command_buffer`: Command buffer handle.

Note:

- Forwards the release to the JS shim handle.
*/
webgpu_command_buffer_release :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    webgpuCommandBufferRelease(command_buffer)
}

// -----------------------------------------------------------------------------
// Procedures of Command_Encoder_Impl
// -----------------------------------------------------------------------------

/*
Begins a compute pass on a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
- `descriptor`: Public descriptor for the new object.
- `resolved`: Resolved descriptor metadata computed by core validation.

Returns:

- A new `Compute_Pass` handle, or `{}` when validation fails.

Note:

- Returns `{}` when `resolved` is invalid or the shim yields an empty handle.
*/
webgpu_command_encoder_begin_compute_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Compute_Pass_Descriptor = {},
    resolved: _Compute_Pass_Descriptor_Impl,
    loc := #caller_location,
) -> Compute_Pass {
    if !resolved.valid {
        return {}
    }
    out: Handle_Packed
    webgpuCommandEncoderBeginComputePass(command_encoder, descriptor, &out)
    if out == 0 {
        return {}
    }
    return new_handle_packed(Compute_Pass, command_encoder.device, out)
}

/*
Begins a render pass and mirrors its attachment metadata.

Inputs:

- `command_encoder`: Command encoder handle.
- `descriptor`: Public descriptor for the new object.
- `resolved`: Resolved descriptor metadata computed by core validation.

Returns:

- A new `Render_Pass` handle, or `{}` when validation fails.

Note:

- On metadata allocation failure the shim pass is released and `{}` is returned.
*/
webgpu_command_encoder_begin_render_pass :: proc(
    command_encoder: Command_Encoder,
    descriptor: Render_Pass_Descriptor,
    resolved: _Render_Pass_Query_Validation,
    loc := #caller_location,
) -> Render_Pass {
    // Ask the shim to begin the pass and mirror its attachments.
    if !resolved.valid {
        return {}
    }
    out: Handle_Packed
    webgpuCommandEncoderBeginRenderPass(command_encoder, descriptor, &out)
    if out == 0 {
        return {}
    }
    render_pass := new_handle_packed(Render_Pass, command_encoder.device, out)
    if _webgpu_render_pass_meta_add(command_encoder.device, out, descriptor, loc) == nil {
        webgpuRenderPassEncoderRelease(render_pass)
        return {}
    }
    return render_pass
}

/*
Records a buffer clear on a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
- `buffer`: Buffer handle.
- `offset`: Byte offset in the buffer or resource.
- `size`: Byte length; `WHOLE_MAP_SIZE` means the whole range.
*/
webgpu_command_encoder_clear_buffer :: proc(
    command_encoder: Command_Encoder,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // Forward the encoder command to the shim.
    webgpuCommandEncoderClearBuffer(command_encoder, buffer, offset, size)
}

/*
Reports that `clear_texture` is unsupported on the browser backend.

Inputs:

- `command_encoder`: Command encoder handle.
- `texture`: Texture handle.
- `range`: Image subresource range to clear.

Note:

- WebGPU has no texture-clear command.
*/
webgpu_command_encoder_clear_texture :: proc(
    command_encoder: Command_Encoder,
    texture: Texture,
    range: Image_Subresource_Range,
    loc := #caller_location,
) {
    // Report the unsupported clear command.
    gpu_report_validation_error(
        command_encoder.device,
        "clear_texture is not supported on the browser backend",
        loc,
    )
}

/*
Records a buffer-to-buffer copy on a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
- `source`: Source buffer handle.
- `source_offset`: Byte offset in the source resource.
- `destination`: Destination buffer handle.
- `destination_offset`: Byte offset in the destination resource.
- `size`: Byte length; `WHOLE_MAP_SIZE` means the whole range.
*/
webgpu_command_encoder_copy_buffer_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Buffer,
    source_offset: u64,
    destination: Buffer,
    destination_offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // Forward the copy or resolve command to the shim.
    webgpuCommandEncoderCopyBufferToBuffer(
        command_encoder,
        source,
        source_offset,
        destination,
        destination_offset,
        size,
    )
}

/*
Records a buffer-to-texture copy on a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
- `source`: Buffer side of the copy.
- `destination`: Texture side of the copy.
- `copy_size`: Extent of the copied region.
*/
webgpu_command_encoder_copy_buffer_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Buffer_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    // Forward the copy or resolve command to the shim.
    webgpuCommandEncoderCopyBufferToTexture(command_encoder, source, destination, copy_size)
}

/*
Records a texture-to-buffer copy on a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
- `source`: Texture side of the copy.
- `destination`: Buffer side of the copy.
- `copy_size`: Extent of the copied region.
*/
webgpu_command_encoder_copy_texture_to_buffer :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Buffer_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    // Forward the copy or resolve command to the shim.
    webgpuCommandEncoderCopyTextureToBuffer(command_encoder, source, destination, copy_size)
}

/*
Records a texture-to-texture copy on a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
- `source`: Texture side of the copy.
- `destination`: Texture side of the copy.
- `copy_size`: Extent of the copied region.
*/
webgpu_command_encoder_copy_texture_to_texture :: proc(
    command_encoder: Command_Encoder,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Texture_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    // Forward the copy or resolve command to the shim.
    webgpuCommandEncoderCopyTextureToTexture(command_encoder, source, destination, copy_size)
}

/*
Finishes recording and returns the finished command buffer.

Inputs:

- `command_encoder`: Command encoder handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- The finished `Command_Buffer`, or `{}` when the shim yields an empty handle.
*/
webgpu_command_encoder_finish :: proc(
    command_encoder: Command_Encoder,
    descriptor: Command_Buffer_Descriptor = {},
    loc := #caller_location,
) -> Command_Buffer {
    out: Handle_Packed
    webgpuCommandEncoderFinish(command_encoder, descriptor, &out)
    if out == 0 {
        return {}
    }
    return new_handle_packed(Command_Buffer, command_encoder.device, out)
}

/*
Inserts a debug marker into a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
- `marker_label`: Debug marker text.
*/
webgpu_command_encoder_insert_debug_marker :: proc(
    command_encoder: Command_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    webgpuCommandEncoderInsertDebugMarker(command_encoder, marker_label)
}

/*
Closes the innermost debug group of a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
*/
webgpu_command_encoder_pop_debug_group :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) {
    webgpuCommandEncoderPopDebugGroup(command_encoder)
}

/*
Opens a debug group on a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.
- `group_label`: Debug group label.
*/
webgpu_command_encoder_push_debug_group :: proc(
    command_encoder: Command_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    webgpuCommandEncoderPushDebugGroup(command_encoder, group_label)
}

/*
Resolves a WebGPU query set into `destination`.

Inputs:

- `command_encoder`: Command encoder handle.
- `query_set`: Query set handle.
- `first_query`: First query index to resolve.
- `query_count`: Number of queries to resolve.
- `destination`: Destination buffer handle.
- `destination_offset`: Byte offset in the destination resource.
*/
webgpu_command_encoder_resolve_query_set :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    first_query: u32,
    query_count: u32,
    destination: Buffer,
    destination_offset: u64,
    loc := #caller_location,
) {
    // Forward the copy or resolve command to the shim.
    webgpuCommandEncoderResolveQuerySet(
        command_encoder,
        query_set,
        first_query,
        query_count,
        destination,
        destination_offset,
    )
}

/*
Returns an empty label; WebGPU command-encoder labels live only on the JS shim object.
*/
webgpu_command_encoder_get_label :: proc(
    command_encoder: Command_Encoder,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU command encoder debug label.

Inputs:

- `command_encoder`: Command encoder handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_command_encoder_set_label :: proc(
    command_encoder: Command_Encoder,
    label: string,
    loc := #caller_location,
) {
    webgpuCommandEncoderSetLabel(command_encoder, label)
}

/*
Records a timestamp write into a WebGPU query set.

Inputs:

- `command_encoder`: Command encoder handle.
- `query_set`: Query set handle.
- `query_index`: Index of the query slot.
*/
webgpu_command_encoder_write_timestamp :: proc(
    command_encoder: Command_Encoder,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    // Forward the timestamp write to the shim.
    webgpuCommandEncoderWriteTimestamp(command_encoder, query_set, query_index)
}

/*
Retains one reference to a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.

Note:

- Forwards the reference to the JS shim handle.
*/
webgpu_command_encoder_add_ref :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    webgpuCommandEncoderAddRef(command_encoder)
}

/*
Releases one reference to a WebGPU command encoder.

Inputs:

- `command_encoder`: Command encoder handle.

Note:

- Forwards the release to the JS shim handle.
*/
webgpu_command_encoder_release :: proc(command_encoder: Command_Encoder, loc := #caller_location) {
    webgpuCommandEncoderRelease(command_encoder)
}

// -----------------------------------------------------------------------------
// Procedures of Compute_Pass
// -----------------------------------------------------------------------------

/*
Dispatches a compute grid on a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.
- `workgroup_count_x`: Workgroup count along X.
- `workgroup_count_y`: Workgroup count along Y.
- `workgroup_count_z`: Workgroup count along Z.
*/
webgpu_compute_pass_dispatch_workgroups :: proc(
    compute_pass: Compute_Pass,
    workgroup_count_x: u32,
    workgroup_count_y: u32,
    workgroup_count_z: u32,
    loc := #caller_location,
) {
    // Dispatch the compute work through the shim.
    webgpuComputePassEncoderDispatchWorkgroups(
        compute_pass,
        workgroup_count_x,
        workgroup_count_y,
        workgroup_count_z,
    )
}

/*
Dispatches compute work with arguments read from `indirect_buffer`.

Inputs:

- `compute_pass`: Compute pass handle.
- `indirect_buffer`: Buffer containing the draw or dispatch arguments.
- `indirect_offset`: Byte offset of the arguments in `indirect_buffer`.
*/
webgpu_compute_pass_dispatch_workgroups_indirect :: proc(
    compute_pass: Compute_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Dispatch the compute work through the shim.
    webgpuComputePassEncoderDispatchWorkgroupsIndirect(
        compute_pass,
        indirect_buffer,
        indirect_offset,
    )
}

/*
Reports that pipeline statistics queries are unsupported on the browser backend.

Inputs:

- `compute_pass`: Compute pass handle.
- `query_set`: Query set handle.
- `query_index`: Index of the query slot.

Note:

- WebGPU exposes no pipeline statistics queries.
*/
webgpu_compute_pass_begin_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    // Report the unsupported query operation.
    gpu_report_validation_error(
        compute_pass.device,
        "pipeline statistics queries are not supported on the browser backend",
        loc,
    )
}

/*
Ignores a pipeline-statistics end on the browser backend.

Inputs:

- `compute_pass`: Compute pass handle.

Note:

- The matching begin already reports a validation error.
*/
webgpu_compute_pass_end_pipeline_statistics_query :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) {}

/*
Reports that compute-pass timestamps are unsupported on the browser backend.

Inputs:

- `compute_pass`: Compute pass handle.
- `query_set`: Query set handle.
- `query_index`: Index of the query slot.
*/
webgpu_compute_pass_write_timestamp :: proc(
    compute_pass: Compute_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    // Report the unsupported query operation.
    gpu_report_validation_error(
        compute_pass.device,
        "write_timestamp is not supported on the browser backend",
        loc,
    )
}

/*
Ends a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.
*/
webgpu_compute_pass_end :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    webgpuComputePassEncoderEnd(compute_pass)
}

/*
Inserts a debug marker into a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.
- `marker_label`: Debug marker text.
*/
webgpu_compute_pass_insert_debug_marker :: proc(
    compute_pass: Compute_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    webgpuComputePassEncoderInsertDebugMarker(compute_pass, marker_label)
}

/*
Closes the innermost debug group of a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.
*/
webgpu_compute_pass_pop_debug_group :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    webgpuComputePassEncoderPopDebugGroup(compute_pass)
}

/*
Opens a debug group on a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.
- `group_label`: Debug group label.
*/
webgpu_compute_pass_push_debug_group :: proc(
    compute_pass: Compute_Pass,
    group_label: string,
    loc := #caller_location,
) {
    webgpuComputePassEncoderPushDebugGroup(compute_pass, group_label)
}

/*
Binds a bind group and its dynamic offsets on a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.
- `group_index`: Bind-group index.
- `group`: Bind group handle.
- `dynamic_offsets`: Dynamic offsets applied to the bind group.
*/
webgpu_compute_pass_set_bind_group :: proc(
    compute_pass: Compute_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32,
    loc := #caller_location,
) {
    // Pack the offset slice and forward the bind to the shim.
    webgpuComputePassEncoderSetBindGroup(
        compute_pass,
        group_index,
        group,
        uint(len(dynamic_offsets)),
        raw_data(dynamic_offsets),
    )
}

/*
Writes immediate push-constant data on a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.
- `offset`: Byte offset of the immediate-data write.
- `data`: Host data pointer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.
*/
webgpu_compute_pass_set_immediates :: proc(
    compute_pass: Compute_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    // Forward the compute-pass call to the shim.
    webgpuComputePassEncoderSetImmediates(compute_pass, offset, data, size)
}

/*
Returns an empty label; WebGPU compute-pass labels live only on the JS shim object.
*/
webgpu_compute_pass_get_label :: proc(
    compute_pass: Compute_Pass,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU compute pass debug label.

Inputs:

- `compute_pass`: Compute pass handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_compute_pass_set_label :: proc(
    compute_pass: Compute_Pass,
    label: string,
    loc := #caller_location,
) {
    webgpuComputePassEncoderSetLabel(compute_pass, label)
}

/*
Binds a compute pipeline on a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.
- `pipeline`: Compute pipeline handle.
*/
webgpu_compute_pass_set_pipeline :: proc(
    compute_pass: Compute_Pass,
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    webgpuComputePassEncoderSetPipeline(compute_pass, pipeline)
}

/*
Retains one reference to a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.

Note:

- Forwards the reference to the JS shim handle.
*/
webgpu_compute_pass_add_ref :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    webgpuComputePassEncoderAddRef(compute_pass)
}

/*
Releases one reference to a WebGPU compute pass.

Inputs:

- `compute_pass`: Compute pass handle.

Note:

- Forwards the release to the JS shim handle.
*/
webgpu_compute_pass_release :: proc(compute_pass: Compute_Pass, loc := #caller_location) {
    webgpuComputePassEncoderRelease(compute_pass)
}

// -----------------------------------------------------------------------------
// Procedures of Compute_Pipeline
// -----------------------------------------------------------------------------

/*
Returns a bind-group layout reflected from a WebGPU compute pipeline.

Inputs:

- `compute_pipeline`: Compute pipeline handle.
- `group_index`: Bind-group index.

Returns:

- A new `Bind_Group_Layout` handle, or `{}` when the shim yields an empty handle.

Note:

- The reflected layout is not mirrored in the device metadata table.
*/
webgpu_compute_pipeline_get_bind_group_layout :: proc(
    compute_pipeline: Compute_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    // Ask the shim for the reflected layout and wrap it.
    out: Handle_Packed
    webgpuComputePipelineGetBindGroupLayout(compute_pipeline, group_index, &out)
    if out == 0 {
        return {}
    }
    return new_handle_packed(Bind_Group_Layout, compute_pipeline.device, out)
}

/*
Returns an empty label; WebGPU compute-pipeline labels live only on the JS shim object.
*/
webgpu_compute_pipeline_get_label :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU compute pipeline debug label.

Inputs:

- `compute_pipeline`: Compute pipeline handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_compute_pipeline_set_label :: proc(
    compute_pipeline: Compute_Pipeline,
    label: string,
    loc := #caller_location,
) {
    webgpuComputePipelineSetLabel(compute_pipeline, label)
}

/*
Retains one reference to a WebGPU compute pipeline.

Inputs:

- `compute_pipeline`: Compute pipeline handle.

Note:

- Forwards the reference to the JS shim handle.
*/
webgpu_compute_pipeline_add_ref :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    webgpuComputePipelineAddRef(compute_pipeline)
}

/*
Releases one reference to a WebGPU compute pipeline.

Inputs:

- `compute_pipeline`: Compute pipeline handle.

Note:

- Forwards the release to the JS shim handle.
*/
webgpu_compute_pipeline_release :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) {
    webgpuComputePipelineRelease(compute_pipeline)
}

// -----------------------------------------------------------------------------
// Procedures of _Device_Impl
// -----------------------------------------------------------------------------

/*
Returns the adapter that created a WebGPU device.

Inputs:

- `device`: Device handle.

Returns:

- The borrowed adapter handle.
*/
webgpu_device_get_adapter :: proc(device: Device, loc := #caller_location) -> Adapter {
    return _webgpu_device_impl(device, loc).adapter
}

/*
Returns the instance that owns a WebGPU device.

Inputs:

- `device`: Device handle.

Returns:

- The borrowed instance handle.
*/
webgpu_device_get_instance :: proc(device: Device, loc := #caller_location) -> Instance {
    return _webgpu_device_impl(device, loc).instance
}

/*
Creates a WebGPU bind group and registers its metadata.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Bind_Group` handle, or `{}` when creation fails.

Note:

- The shim releases the native group when metadata allocation fails.
*/
webgpu_device_create_bind_group :: proc(
    device: Device,
    descriptor: Bind_Group_Descriptor,
    loc := #caller_location,
) -> Bind_Group {
    // Ask the shim for a bind group and mirror its layout.
    out: Handle_Packed
    webgpuDeviceCreateBindGroup(_webgpu_device_handle(device, loc), descriptor, &out)
    if out == 0 {
        return {}
    }
    bind_group := new_handle_packed(Bind_Group, device, out)
    if _webgpu_bind_group_meta_add(device, out, descriptor.layout, loc) == nil {
        webgpuBindGroupRelease(bind_group)
        return {}
    }
    return bind_group
}

/*
Creates a WebGPU bind-group layout and mirrors its entries.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.
- `entries`: Layout entries published on the descriptor.

Returns:

- A new `Bind_Group_Layout` handle, or `{}` when creation fails.

Note:

- The entry list is published on the descriptor handed to the shim and copied into the
  metadata map.
*/
webgpu_device_create_bind_group_layout :: proc(
    device: Device,
    descriptor: Bind_Group_Layout_Descriptor,
    entries: []Bind_Group_Layout_Entry,
    loc := #caller_location,
) -> Bind_Group_Layout {
    // Publish the entries on the descriptor and mirror the layout.
    public := descriptor
    public.entries = entries
    out: Handle_Packed
    webgpuDeviceCreateBindGroupLayout(_webgpu_device_handle(device, loc), public, &out)
    if out == 0 {
        return {}
    }
    layout := new_handle_packed(Bind_Group_Layout, device, out)
    if _webgpu_bind_group_layout_meta_add(device, out, public, loc) == nil {
        webgpuBindGroupLayoutRelease(layout)
        return {}
    }
    return layout
}

/*
Creates a WebGPU buffer from the resolved buffer descriptor.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Buffer` handle, or `{}` when creation fails.

Note:

- The public descriptor rebuilds the usage mask from `public_usage`; the shim only
  understands public usage bits.
*/
webgpu_device_create_buffer :: proc(
    device: Device,
    descriptor: Buffer_Descriptor_Impl,
    loc := #caller_location,
) -> Buffer {
    // Build the public descriptor and mirror buffer metadata.
    out: Handle_Packed
    public := Buffer_Descriptor {
        label              = descriptor.label,
        usage              = descriptor.public_usage,
        size               = descriptor.visible_size,
        mapped_at_creation = descriptor.mapped_at_creation,
    }
    webgpuDeviceCreateBuffer(_webgpu_device_handle(device, loc), public, &out)
    if out == 0 {
        return {}
    }
    buffer := new_handle_packed(Buffer, device, out)
    if _webgpu_buffer_meta_add(device, out, descriptor, loc) == nil {
        webgpuBufferRelease(buffer)
        return {}
    }
    return buffer
}

/*
Creates a WebGPU command encoder.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Command_Encoder` handle, or `{}` when the shim yields an empty handle.
*/
webgpu_device_create_command_encoder :: proc(
    device: Device,
    descriptor: Command_Encoder_Descriptor,
    loc := #caller_location,
) -> Command_Encoder {
    // Ask the shim to create the object and wrap the handle.
    out: Handle_Packed
    webgpuDeviceCreateCommandEncoder(_webgpu_device_handle(device, loc), descriptor, &out)
    if out == 0 {
        return {}
    }
    return new_handle_packed(Command_Encoder, device, out)
}

/*
Creates a WebGPU compute pipeline.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Compute_Pipeline` handle, or `{}` when the shim yields an empty handle.
*/
webgpu_device_create_compute_pipeline :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    loc := #caller_location,
) -> Compute_Pipeline {
    // Ask the shim to create the object and wrap the handle.
    out: Handle_Packed
    webgpuDeviceCreateComputePipeline(_webgpu_device_handle(device, loc), descriptor, &out)
    if out == 0 {
        return {}
    }
    return new_handle_packed(Compute_Pipeline, device, out)
}

/*
Creates a WebGPU compute pipeline asynchronously.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.
- `callback_info`: Callback and userdata notified when the operation completes.

Returns:

- A shim future that resolves when the pipeline is created.
*/
webgpu_device_create_compute_pipeline_async :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    // Forward the async creation request to the shim.
    return webgpuDeviceCreateComputePipelineAsync(
        _webgpu_device_handle(device, loc),
        descriptor,
        callback_info,
    )
}

/*
Creates a WebGPU pipeline layout and registers its metadata.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Pipeline_Layout` handle, or `{}` when creation fails.
*/
webgpu_device_create_pipeline_layout :: proc(
    device: Device,
    descriptor: Pipeline_Layout_Descriptor,
    loc := #caller_location,
) -> Pipeline_Layout {
    // Ask the shim for a layout and mirror its metadata.
    out: Handle_Packed
    webgpuDeviceCreatePipelineLayout(_webgpu_device_handle(device, loc), descriptor, &out)
    if out == 0 {
        return {}
    }
    layout := new_handle_packed(Pipeline_Layout, device, out)
    if _webgpu_pipeline_layout_meta_add(
        device,
        out,
        u32(len(descriptor.bind_group_layouts)),
        loc,
    ) == nil {
        webgpuPipelineLayoutRelease(layout)
        return {}
    }
    return layout
}

/*
Creates a WebGPU query set from the resolved descriptor.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.
- `resolved`: Resolved descriptor metadata computed by core validation.

Returns:

- A new `Query_Set` handle, or `{}` when creation fails.

Note:

- The resolved query type and count override the public descriptor fields.
*/
webgpu_device_create_query_set :: proc(
    device: Device,
    descriptor: Query_Set_Descriptor,
    resolved: _Query_Set_Descriptor_Impl,
    loc := #caller_location,
) -> Query_Set {
    // Apply the resolved query fields and mirror metadata.
    out: Handle_Packed
    public := descriptor
    public.type = resolved.type
    public.count = resolved.count
    webgpuDeviceCreateQuerySet(_webgpu_device_handle(device, loc), public, &out)
    if out == 0 {
        return {}
    }
    query_set := new_handle_packed(Query_Set, device, out)
    if _webgpu_query_set_meta_add(device, out, resolved, loc) == nil {
        webgpuQuerySetRelease(query_set)
        return {}
    }
    return query_set
}

/*
Creates a WebGPU render-bundle encoder and mirrors its attachment state.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.
- `resolved`: Resolved descriptor metadata computed by core validation.

Returns:

- A new `Render_Bundle_Encoder` handle, or `{}` when creation fails.

Note:

- Returns `{}` before reaching the shim when `resolved` is invalid.
*/
webgpu_device_create_render_bundle_encoder :: proc(
    device: Device,
    descriptor: Render_Bundle_Encoder_Descriptor,
    resolved: _Render_Bundle_Encoder_Descriptor_Impl,
    loc := #caller_location,
) -> Render_Bundle_Encoder {
    // Ask the shim for an encoder and mirror its attachments.
    if !resolved.valid {
        return {}
    }
    out: Handle_Packed
    webgpuDeviceCreateRenderBundleEncoder(_webgpu_device_handle(device, loc), descriptor, &out)
    if out == 0 {
        return {}
    }
    render_bundle_encoder := new_handle_packed(Render_Bundle_Encoder, device, out)
    if _webgpu_render_bundle_encoder_meta_add(device, out, descriptor, resolved, loc) == nil {
        webgpuRenderBundleEncoderRelease(render_bundle_encoder)
        return {}
    }
    return render_bundle_encoder
}

/*
Creates a WebGPU render pipeline.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Render_Pipeline` handle, or `{}` when the shim yields an empty handle.
*/
webgpu_device_create_render_pipeline :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    loc := #caller_location,
) -> Render_Pipeline {
    // Ask the shim to create the object and wrap the handle.
    out: Handle_Packed
    webgpuDeviceCreateRenderPipeline(_webgpu_device_handle(device, loc), descriptor, &out)
    if out == 0 {
        return {}
    }
    return new_handle_packed(Render_Pipeline, device, out)
}

/*
Creates a WebGPU render pipeline asynchronously.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.
- `callback_info`: Callback and userdata notified when the operation completes.

Returns:

- A shim future that resolves when the pipeline is created.
*/
webgpu_device_create_render_pipeline_async :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    callback_info: Create_Render_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    // Forward the async creation request to the shim.
    return webgpuDeviceCreateRenderPipelineAsync(
        _webgpu_device_handle(device, loc),
        descriptor,
        callback_info,
    )
}

/*
Creates a WebGPU sampler from the resolved sampler descriptor.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.
- `resolved`: Resolved descriptor metadata computed by core validation.

Returns:

- A new `Sampler` handle, or `{}` when creation fails.

Note:

- The resolved LOD clamp and anisotropy values override the public descriptor fields.
*/
webgpu_device_create_sampler :: proc(
    device: Device,
    descriptor: Sampler_Descriptor,
    resolved: _Sampler_Descriptor_Impl,
    loc := #caller_location,
) -> Sampler {
    // Apply the resolved sampler fields and mirror metadata.
    out: Handle_Packed
    public := descriptor
    public.lod_max_clamp = resolved.lod_max_clamp
    public.anisotropy_clamp = resolved.anisotropy_clamp
    webgpuDeviceCreateSampler(_webgpu_device_handle(device, loc), public, &out)
    if out == 0 {
        return {}
    }
    sampler := new_handle_packed(Sampler, device, out)
    if _webgpu_sampler_meta_add(device, out, descriptor, resolved, loc) == nil {
        webgpuSamplerRelease(sampler)
        return {}
    }
    return sampler
}

/*
Resolves the WGSL source for a WebGPU shader package.

Inputs:

- `device`: Device that will own the module and receive validation errors.
- `data`: Caller-owned package bytes, copied before decoding.
- `pkg`: Receives the decoded package; the returned string aliases its storage.
- `loc`: Caller location forwarded to validation reporting.

Returns:

- `code`: Package WGSL source, valid until the caller destroys `pkg`.
- `ok`: `true` when the package decoded, contained a WebGPU WGSL payload, and
  passed device feature and limit validation.
*/
@(private = "file")
webgpu_shader_package_wgsl_source :: proc(
    device: Device,
    data: []u8,
    pkg: ^Shader_Package,
    loc := #caller_location,
) -> (
    code: string,
    ok: bool,
) {
    device_impl := _webgpu_device_impl(device, loc)
    decode_err := shader_package_decode(data, device_impl.allocator, pkg)
    if len(decode_err) > 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf("invalid shader package: %s", decode_err),
            loc,
        )
        return
    }

    section, _, found := shader_package_find_payload(pkg, .WebGPU, .Wgsl)
    if !found {
        gpu_report_validation_error(
            device,
            "shader package has no WGSL payload for the WebGPU backend " +
            "(packages built with --no-wgsl cannot be used on WebGPU)",
            loc,
        )
        return
    }
    if len(section.data) == 0 {
        gpu_report_validation_error(
            device,
            "shader package WGSL payload for the WebGPU backend is empty",
            loc,
        )
        return
    }
    if !shader_package_validate_device(device, pkg.decoded.metadata, loc) {
        return
    }

    code = string(section.data)
    ok = true
    return
}

/*
Creates a WebGPU shader module and registers its metadata.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Shader_Module` handle, or `{}` when creation fails.

Note:

- Package sources are decoded only for their WGSL payload and then fed through
  the normal WGSL shader-module path.
*/
webgpu_device_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    // Keep a decoded package alive until the shim has copied its WGSL source.
    public := descriptor
    pkg: Shader_Package
    defer shader_package_destroy(&pkg)
    if package_src, is_package := descriptor.source.(Shader_Source_Package); is_package {
        code, package_ok := webgpu_shader_package_wgsl_source(
            device,
            package_src.data,
            &pkg,
            loc,
        )
        if !package_ok {
            return {}
        }
        public.source = Shader_Source_WGSL{code = code}
    }

    // Ask the shim for a module and mirror its metadata.
    out: Handle_Packed
    webgpuDeviceCreateShaderModule(_webgpu_device_handle(device, loc), public, &out)
    if out == 0 {
        return {}
    }
    shader_module := new_handle_packed(Shader_Module, device, out)
    if _webgpu_shader_module_meta_add(device, out, loc) == nil {
        webgpuShaderModuleRelease(shader_module)
        return {}
    }
    return shader_module
}

/*
Rejects SPIR-V shader source on the browser backend.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- Always `{}`; WebGPU only consumes WGSL sources.

Note:

- Reports a validation error before returning.
*/
webgpu_device_create_shader_module_spirv :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_SpirV,
    loc := #caller_location,
) -> Shader_Module {
    // Report the unsupported shader source.
    gpu_report_validation_error(
        device,
        "SPIR-V shader source is not supported on the browser backend",
        loc,
    )
    return {}
}

/*
Creates a WebGPU shader module, ignoring skipped runtime checks.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.
- `runtime_checks`: Runtime shader checks requested by the caller (ignored).

Returns:

- A new `Shader_Module` handle, or `{}` when creation fails.

Note:

- The browser backend cannot disable shader validation, so this matches
  `webgpu_device_create_shader_module`.
*/
webgpu_device_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    // Create the module without extra runtime checks.
    return webgpu_device_create_shader_module(device, descriptor, loc)
}

/*
Creates a WebGPU texture from the resolved texture descriptor.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Texture` handle, or `{}` when creation fails.
*/
webgpu_device_create_texture :: proc(
    device: Device,
    descriptor: _Texture_Descriptor_Impl,
    loc := #caller_location,
) -> Texture {
    // Ask the shim for a texture and mirror its descriptor.
    out: Handle_Packed
    webgpuDeviceCreateTexture(_webgpu_device_handle(device, loc), descriptor.desc, &out)
    if out == 0 {
        return {}
    }
    texture := new_handle_packed(Texture, device, out)
    if _webgpu_texture_meta_add(device, out, descriptor, loc) == nil {
        webgpuTextureRelease(texture)
        return {}
    }
    return texture
}

/*
Destroys the native WebGPU device.

Inputs:

- `device`: Device handle.

Note:

- Mirrored resource metadata stays reachable until the device reference is released.
*/
webgpu_device_destroy :: proc(device: Device, loc := #caller_location) {
    webgpuDeviceDestroy(_webgpu_device_handle(device, loc))
}

/*
Returns adapter information reported for a WebGPU device.

Inputs:

- `device`: Device handle.
- `allocator`: Allocator for the returned strings.

Returns:

- `info`: adapter strings copied into `allocator`.
- `status`: status returned by the shim.

Note:

- Free the returned strings with `adapter_info_free_members()` using the same
  allocator.
*/
webgpu_device_get_adapter_info :: proc(
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    info: Adapter_Info,
    status: Status,
) {
    raw: Adapter_Info
    status = webgpuDeviceGetAdapterInfo(_webgpu_device_handle(device, loc), &raw)
    if status != .Success {
        return {}, status
    }
    // Copy shim strings into caller-owned memory.
    info = _webgpu_clone_adapter_info(raw, allocator)
    return
}

/*
Returns the features enabled on a WebGPU device.

Inputs:

- `device`: Device handle.

Returns:

- The feature set cached when the device was wrapped.
*/
webgpu_device_get_features :: proc(device: Device, loc := #caller_location) -> Features {
    return _webgpu_device_impl(device, loc).features
}

/*
Returns the cached limits of the WebGPU device.
*/
webgpu_device_get_limits :: proc(device: Device, loc := #caller_location) -> Limits {
    return _webgpu_device_impl(device, loc).limits
}

/*
Returns a future that resolves when a WebGPU device is lost.

Inputs:

- `device`: Device handle.

Returns:

- A shim future registered for the device-lost promise.
*/
webgpu_device_get_lost_future :: proc(device: Device, loc := #caller_location) -> Future {
    return webgpuDeviceGetLostFuture(_webgpu_device_handle(device, loc))
}

/*
Returns the default queue of a WebGPU device.

Inputs:

- `device`: Device handle.

Returns:

- The `Queue` handle, or `{}` when the shim yields an empty handle.
*/
webgpu_device_get_queue :: proc(device: Device, loc := #caller_location) -> Queue {
    queue_packed: Handle_Packed
    webgpuDeviceGetQueue(_webgpu_device_handle(device, loc), &queue_packed)
    if queue_packed == 0 {
        return {}
    }
    return new_handle_packed(Queue, device, queue_packed)
}

/*
Polls device work on the browser backend.

Inputs:

- `device`: Device handle.
- `wait`: Whether to block until work completes (unused on the browser).
- `submission_index`: Optional submission-index output (unused on the browser).

Returns:

- Always `true`; browsers process queue work automatically.
*/
webgpu_device_poll :: proc(
    device: Device,
    wait: bool,
    submission_index: ^Submission_Index,
    loc := #caller_location,
) -> bool {
    // Browsers poll automatically; there is no explicit wait to perform.
    return true
}

/*
Attempts to start a graphics debugger capture.

Inputs:

- `device`: Device handle.

Returns:

- Always `false`; browser captures are driven by devtools.
*/
webgpu_device_start_graphics_debugger_capture :: proc(
    device: Device,
    loc := #caller_location,
) -> bool {
    return false
}

/*
Ignores a graphics-debugger capture stop on the browser backend.

Inputs:

- `device`: Device handle.
*/
webgpu_device_stop_graphics_debugger_capture :: proc(device: Device, loc := #caller_location) {}

/*
Returns the native Metal device behind a WebGPU device.

Inputs:

- `device`: Device handle.

Returns:

- Always `nil`; WebGPU exposes no native Metal handle.
*/
webgpu_device_get_native_metal_device :: proc(device: Device, loc := #caller_location) -> rawptr {
    return nil
}

/*
Rejects changing the device-lost callback after creation.

Inputs:

- `device`: Device handle.
- `callback_info`: Callback and userdata notified when the operation completes.

Note:

- The callback is taken from the device descriptor at creation time.
*/
webgpu_device_set_lost_callback :: proc(
    device: Device,
    callback_info: Device_Lost_Callback_Info,
    loc := #caller_location,
) {
    // Report that callbacks cannot change after creation.
    gpu_report_validation_error(
        device,
        "changing the device-lost callback is not supported on the browser backend",
        loc,
    )
}

/*
Rejects changing the uncaptured-error callback after creation.

Inputs:

- `device`: Device handle.
- `callback_info`: Callback and userdata notified when the operation completes.

Note:

- The callback is taken from the device descriptor at creation time.
*/
webgpu_device_set_uncaptured_error_callback :: proc(
    device: Device,
    callback_info: Uncaptured_Error_Callback_Info,
    loc := #caller_location,
) {
    // Report that callbacks cannot change after creation.
    gpu_report_validation_error(
        device,
        "changing the uncaptured-error callback is not supported on the browser backend",
        loc,
    )
}

/*
Reports whether a WebGPU device enables `feature`.

Inputs:

- `device`: Device handle.
- `feature`: Feature to test.

Returns:

- `true` when the device enables the feature.
*/
webgpu_device_has_feature :: proc(
    device: Device,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    return webgpuDeviceHasFeature(_webgpu_device_handle(device, loc), feature)
}

/*
Pops a WebGPU error scope and returns a future for its result.

Inputs:

- `device`: Device handle.
- `callback_info`: Callback and userdata notified when the operation completes.

Returns:

- A shim future that resolves with the scope result.
*/
webgpu_device_pop_error_scope :: proc(
    device: Device,
    callback_info: Pop_Error_Scope_Callback_Info,
    loc := #caller_location,
) -> Future {
    return webgpuDevicePopErrorScope(_webgpu_device_handle(device, loc), callback_info)
}

/*
Pushes a WebGPU error scope for `filter`.

Inputs:

- `device`: Device handle.
- `filter`: Error class captured by the new scope.
*/
webgpu_device_push_error_scope :: proc(
    device: Device,
    filter: Error_Filter,
    loc := #caller_location,
) {
    webgpuDevicePushErrorScope(_webgpu_device_handle(device, loc), filter)
}

/*
Returns the backend type that owns a device.

Inputs:

- `device`: Device handle.

Returns:

- Always `.WebGPU`.
*/
webgpu_device_backend :: proc(device: Device, loc := #caller_location) -> Backend_Type {
    return _webgpu_device_impl(device, loc).backend
}

/*
Reports whether a device runs embedded in the embedder.

Inputs:

- `device`: Device handle.

Returns:

- Always `false`; the WebGPU backend is not embedded.
*/
webgpu_device_is_embedded :: proc(device: Device, loc := #caller_location) -> bool {
    return _webgpu_device_impl(device, loc).is_embedded
}

/*
Returns an empty label; WebGPU device labels live only on the JS shim object.
*/
webgpu_device_get_label :: proc(device: Device, loc := #caller_location) -> string {
    // WebGPU device labels live on the shim object; there is no readable copy.
    return ""
}

/*
Replaces the WebGPU device debug label.

Inputs:

- `device`: Device handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_device_set_label :: proc(device: Device, label: string, loc := #caller_location) {
    webgpuDeviceSetLabel(_webgpu_device_handle(device, loc), label)
}

/*
Retains one reference to a WebGPU device.

Inputs:

- `device`: Device handle.

Note:

- Increments the shared device implementation refcount.
*/
webgpu_device_add_ref :: proc(device: Device, loc := #caller_location) {
    impl := _webgpu_device_impl(device, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGPU device.

Inputs:

- `device`: Device handle.

Note:

- At zero all mirrored resource tables are freed and the JS device and adapter
  references are released.
*/
webgpu_device_release :: proc(device: Device, loc := #caller_location) {
    if device == nil {
        return
    }
    impl := _webgpu_device_impl(device, loc)
    if release_ref(impl, loc) {
        for _, meta in impl.textures {
            if meta != nil {
                _webgpu_texture_meta_destroy(impl, meta)
            }
        }
        delete(impl.textures)
        for _, meta in impl.texture_views {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.texture_views)
        for _, meta in impl.buffers {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.buffers)
        for _, meta in impl.samplers {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.samplers)
        for _, meta in impl.query_sets {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.query_sets)
        // Free pass and bundle metadata mirrors before releasing the JS device.
        for _, meta in impl.render_passes {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.render_passes)
        for _, meta in impl.render_bundle_encoders {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.render_bundle_encoders)
        for _, meta in impl.render_bundles {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.render_bundles)
        // Free metadata tables whose handles were never explicitly released.
        for _, meta in impl.shader_modules {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.shader_modules)
        for _, meta in impl.pipeline_layouts {
            if meta != nil {
                free(meta, impl.allocator)
            }
        }
        delete(impl.pipeline_layouts)
        for _, meta in impl.bind_group_layouts {
            if meta != nil {
                delete(meta.entries)
                free(meta, impl.allocator)
            }
        }
        delete(impl.bind_group_layouts)
        for _, meta in impl.bind_groups {
            if meta != nil {
                bind_group_states_free(&meta.base.used)
                free(meta, impl.allocator)
            }
        }
        delete(impl.bind_groups)
        webgpuDeviceRelease(impl.js_handle)
        adapter := impl.adapter
        allocator := impl.allocator
        free(impl, allocator)
        webgpu_adapter_release(adapter, loc)
    }
}

// -----------------------------------------------------------------------------
// Procedures of External_Texture
// -----------------------------------------------------------------------------

/*
Creates a WebGPU external texture.

Inputs:

- `device`: Device handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- Always `{}`; the browser backend does not create external textures.
*/
webgpu_device_create_external_texture :: proc(
    device: Device,
    descriptor: External_Texture_Descriptor,
    loc := #caller_location,
) -> External_Texture {
    // Return an empty external texture.
    _ = device
    _ = descriptor
    _ = loc
    return {}
}

/*
Replaces the WebGPU external texture debug label.

Inputs:

- `external_texture`: External texture handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_external_texture_set_label :: proc(
    external_texture: External_Texture,
    label: string,
    loc := #caller_location,
) {
    webgpuExternalTextureSetLabel(external_texture, label)
}

/*
Retains one reference to a WebGPU external texture.

Inputs:

- `external_texture`: External texture handle.

Note:

- Forwards the reference to the JS shim handle.
*/
webgpu_external_texture_add_ref :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {
    webgpuExternalTextureAddRef(external_texture)
}

/*
Releases one reference to a WebGPU external texture.

Inputs:

- `external_texture`: External texture handle.

Note:

- Forwards the release to the JS shim handle.
*/
webgpu_external_texture_release :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {
    webgpuExternalTextureRelease(external_texture)
}

// -----------------------------------------------------------------------------
// Procedures of Instance
// -----------------------------------------------------------------------------

/*
Creates the WebGPU surface payload for the core surface `core`.

Inputs:

- `instance`: Instance that owns the surface.
- `core`: Core surface header the payload links to.
- `descriptor`: Public surface descriptor carrying the canvas selector source.

Returns:

- The WebGPU surface payload and `true`, or `nil` and `false` when the source
  is not a non-empty canvas selector or allocation fails.

Note:

- Other source variants are declined instead of panicking so another backend can
  still accept the surface.
*/
webgpu_instance_create_surface :: proc(
    instance: Instance,
    core: ^_Surface_Impl,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> (
    native: rawptr,
    ok: bool,
) {
    // Create the JS surface for the canvas selector and wrap it.
    #partial switch source in descriptor.source {
    case Surface_Source_Canvas_HTML_Selector:
        if source.selector == "" {
            log.errorf("WebGPU: surface selector must not be empty", location = loc)
            return nil, false
        }
        js_surface := webgpuInstanceCreateSurface(_webgpu_instance_handle(instance, loc), source)
        if js_surface == nil {
            return nil, false
        }
        impl := new_clone(WebGPU_Surface_Impl {
                base      = core,
                js_handle = js_surface,
            }, core.allocator)
        if impl == nil {
            webgpuSurfaceRelease(js_surface)
            return nil, false
        }
        return rawptr(impl), true
    case:
        log.errorf(
            "WebGPU: surface source must be Surface_Source_Canvas_HTML_Selector",
            location = loc,
        )
    }
    return nil, false
}

/*
Returns the WGSL language features supported by the WebGPU instance.

Inputs:

- `instance`: Instance handle.
- `allocator`: Allocator that owns the returned strings or slices.

Returns:

- A copied feature list owned by `allocator`.

Note:

- The shim list lives in JS memory and is freed after copying.
*/
webgpu_instance_get_wgsl_language_features :: proc(
    instance: Instance,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    features: Supported_WGSL_Language_Features,
) {
    // The shim fills a JS-heap list; copy it into the caller's allocator so
    // the returned slice follows the same ownership contract as other backends.
    raw: Supported_WGSL_Language_Features
    webgpuInstanceGetWGSLLanguageFeatures(_webgpu_instance_handle(instance, loc), &raw)
    defer webgpuSupportedWGSLLanguageFeaturesFreeMembers(raw)
    features.features = make([]WGSL_Language_Feature_Name, len(raw.features), allocator)
    copy(features.features, raw.features)
    return
}

/*
Reports whether the WebGPU instance supports a WGSL language feature.

Inputs:

- `instance`: Instance handle.
- `feature`: WGSL language feature to test.

Returns:

- `true` when the shim reports the WGSL feature.
*/
webgpu_instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    // Query the shim for the WGSL feature.
    return webgpuInstanceHasWGSLLanguageFeature(
        _webgpu_instance_handle(instance, loc),
        feature,
    )
}

/*
Processes pending WebGPU events for the instance.

Inputs:

- `instance`: Instance handle.
*/
webgpu_instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    webgpuInstanceProcessEvents(_webgpu_instance_handle(instance, loc))
}

/*
Requests a WebGPU adapter from an instance.

Inputs:

- `instance`: Instance handle.
- `options`: Adapter request or enumeration options.

Returns:

- A new `Adapter` wrapper, or `nil` when no adapter is available.

Note:

- Requests for another backend type are refused before reaching the shim.
*/
webgpu_instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    if options.backend_type != .Undefined && options.backend_type != .WebGPU {
        return nil
    }
    js_adapter := webgpuInstanceRequestAdapter(_webgpu_instance_handle(instance, loc), options)
    if js_adapter == nil {
        return nil
    }
    device_type := options.force_fallback_adapter ? Device_Type.Cpu : Device_Type.Unknown
    return _webgpu_wrap_adapter(instance, js_adapter, device_type, loc)
}

/*
Waits on futures through the WebGPU shim.

Inputs:

- `instance`: Instance handle.
- `futures`: Wait-info entries to resolve or wait on.
- `timeout_ns`: Maximum wait time in nanoseconds.

Returns:

- The wait status reported by the shim.

Note:

- `WebAssembly.Suspending` unwinds the wasm stack until a future settles or the
  timeout elapses.
*/
webgpu_instance_wait_any :: proc(
    instance: Instance,
    futures: []^Future_Wait_Info,
    timeout_ns: u64 = max(u64),
    loc := #caller_location,
) -> Wait_Status {
    // `WebAssembly.Suspending` unwinds the wasm stack until a future settles or
    // times out, then resumes with the result.
    return webgpuInstanceWaitAny(
        _webgpu_instance_handle(instance, loc),
        uint(len(futures)),
        raw_data(futures),
        timeout_ns,
    )
}

/*
Returns an empty global report for the browser backend.

Inputs:

- `instance`: Instance handle.

Returns:

- A zero `Global_Report`; object bookkeeping is owned by the browser.
*/
webgpu_generate_report :: proc(
    instance: Instance,
    loc := #caller_location,
) -> (
    report: Global_Report,
) {
    // Registry bookkeeping is a native concept; the browser owns its objects.
    return {}
}

/*
Enumerates the adapters available to a browser WebGPU instance.

Inputs:

- `instance`: Instance handle.
- `options`: Adapter request or enumeration options.
- `allocator`: Allocator that owns the returned strings or slices.

Returns:

- A one-entry adapter slice owned by `allocator`, or `nil` when no adapter is
  available.

Note:

- Browsers expose a single adapter through `create_adapter()`.
*/
webgpu_instance_enumerate_adapters :: proc(
    instance: Instance,
    options: Instance_Enumerate_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    adapters: []Adapter,
) {
    if options.backends != {} && .BrowserWebGPU not_in options.backends {
        return nil
    }

    // Browsers expose a single adapter through `requestAdapter` and offer no
    // enumeration, so report the one adapter the browser hands out. As with
    // `instance_create_adapter`, the caller owns the result.
    adapter := webgpu_instance_create_adapter(instance, {}, loc)
    if adapter == nil {
        return nil
    }

    adapters = make([]Adapter, 1, allocator)
    adapters[0] = adapter
    return
}

/*
Returns the backend type of an instance.

Inputs:

- `instance`: Instance handle.

Returns:

- Always `.WebGPU`.
*/
webgpu_instance_backend :: proc(instance: Instance, loc := #caller_location) -> Backend_Type {
    return .WebGPU
}

/*
Reports whether an instance runs embedded in the embedder.

Inputs:

- `instance`: Instance handle.

Returns:

- Always `false`; the WebGPU backend is not embedded.
*/
webgpu_instance_is_embedded :: proc(instance: Instance, loc := #caller_location) -> bool {
    return false
}

/*
Retains one reference to a WebGPU instance.

Inputs:

- `instance`: Instance handle.

Note:

- Increments the shared instance implementation refcount.
*/
webgpu_instance_add_ref :: proc(instance: Instance, loc := #caller_location) {
    instance_add_ref(instance, loc)
}

/*
Releases one reference to a WebGPU instance.

Inputs:

- `instance`: Instance handle.

Note:

- Backend payload release invoked by the core instance at refcount zero; the JS
  instance is released and the payload freed.
*/
webgpu_instance_release :: proc(instance: Instance, loc := #caller_location) {
    // Release the JS instance and free the backend payload.
    if instance == nil {
        return
    }
    impl := _webgpu_instance_impl(instance, loc)
    webgpuInstanceRelease(impl.js_handle)
    allocator := impl.allocator
    free(impl, allocator)
}

// -----------------------------------------------------------------------------
// Procedures of Pipeline_Layout
// -----------------------------------------------------------------------------

/*
Returns an empty label; WebGPU pipeline-layout labels live only on the JS shim object.
*/
webgpu_pipeline_layout_get_label :: proc(
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU pipeline layout debug label.

Inputs:

- `pipeline_layout`: Pipeline layout handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_pipeline_layout_set_label :: proc(
    pipeline_layout: Pipeline_Layout,
    label: string,
    loc := #caller_location,
) {
    webgpuPipelineLayoutSetLabel(pipeline_layout, label)
}

/*
Retains one reference to a WebGPU pipeline layout.

Inputs:

- `pipeline_layout`: Pipeline layout handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_pipeline_layout_add_ref :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    device_impl := _webgpu_device_impl(pipeline_layout.device, loc)
    if meta, found := device_impl.pipeline_layouts[pipeline_layout.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuPipelineLayoutAddRef(pipeline_layout)
}

/*
Releases one reference to a WebGPU pipeline layout.

Inputs:

- `pipeline_layout`: Pipeline layout handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_pipeline_layout_release :: proc(pipeline_layout: Pipeline_Layout, loc := #caller_location) {
    // Release the JS layout and free mirrored metadata at zero.
    webgpuPipelineLayoutRelease(pipeline_layout)
    device_impl := _webgpu_device_impl(pipeline_layout.device, loc)
    meta, found := device_impl.pipeline_layouts[pipeline_layout.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.pipeline_layouts, pipeline_layout.handle)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared pipeline-layout metadata behind a WebGPU layout handle, or
`nil` when the handle is not live.
*/
webgpu_pipeline_layout_get_internal_impl :: proc "contextless" (
    pipeline_layout: Pipeline_Layout,
    loc := #caller_location,
) -> ^_Pipeline_Layout_Impl {
    // Resolve the shared layout metadata through the device table.
    if pipeline_layout == {} || pipeline_layout.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(pipeline_layout.device, loc)
    meta, found := device_impl.pipeline_layouts[pipeline_layout.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

// -----------------------------------------------------------------------------
// Procedures of Query_Set
// -----------------------------------------------------------------------------

/*
Destroys the WebGPU query set and marks its metadata destroyed.

Inputs:

- `query_set`: Query set handle.

Note:

- The handle stays releaseable; later lookups treat it as destroyed.
*/
webgpu_query_set_destroy :: proc(query_set: Query_Set, loc := #caller_location) {
    device_impl := _webgpu_device_impl(query_set.device, loc)
    if meta, found := device_impl.query_sets[query_set.handle]; found && meta != nil {
        meta.destroyed = true
    }
    webgpuQuerySetDestroy(query_set)
}

/*
Returns the number of queries in a WebGPU query set.

Inputs:

- `query_set`: Query set handle.

Returns:

- Query count reported by the shim.
*/
webgpu_query_set_get_count :: proc(query_set: Query_Set, loc := #caller_location) -> u32 {
    return webgpuQuerySetGetCount(query_set)
}

/*
Returns the query type of a WebGPU query set.

Inputs:

- `query_set`: Query set handle.

Returns:

- The `Query_Type` reported by the shim.
*/
webgpu_query_set_get_type :: proc(query_set: Query_Set, loc := #caller_location) -> Query_Type {
    return webgpuQuerySetGetType(query_set)
}

/*
Returns an empty label; WebGPU query-set labels live only on the JS shim object.
*/
webgpu_query_set_get_label :: proc(query_set: Query_Set, loc := #caller_location) -> string {
    return ""
}

/*
Replaces the WebGPU query set debug label.

Inputs:

- `query_set`: Query set handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_query_set_set_label :: proc(query_set: Query_Set, label: string, loc := #caller_location) {
    webgpuQuerySetSetLabel(query_set, label)
}

/*
Retains one reference to a WebGPU query set.

Inputs:

- `query_set`: Query set handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_query_set_add_ref :: proc(query_set: Query_Set, loc := #caller_location) {
    device_impl := _webgpu_device_impl(query_set.device, loc)
    if meta, found := device_impl.query_sets[query_set.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuQuerySetAddRef(query_set)
}

/*
Releases one reference to a WebGPU query set.

Inputs:

- `query_set`: Query set handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_query_set_release :: proc(query_set: Query_Set, loc := #caller_location) {
    // Release the JS query set and free mirrored metadata at zero.
    webgpuQuerySetRelease(query_set)
    device_impl := _webgpu_device_impl(query_set.device, loc)
    meta, found := device_impl.query_sets[query_set.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.query_sets, query_set.handle)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared query-set metadata behind a WebGPU query-set handle.
*/
webgpu_query_set_get_internal_impl :: #force_inline proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    // Resolve the shared metadata through the device table.
    device_impl := _webgpu_device_impl(query_set.device, loc)
    meta, found := device_impl.query_sets[query_set.handle]
    assert_contextless(found && meta != nil, "invalid WebGPU query set", loc)
    return &meta.base
}

/*
Returns shared query-set metadata when `query_set` is live, or `nil` for a
stale, destroyed or released handle.

Inputs:

- `query_set`: Public query-set handle to resolve.

Returns:

- The shared query-set header, or `nil` when the handle is not live.
*/
@(require_results)
webgpu_query_set_get_internal_impl_if_valid :: proc "contextless" (
    query_set: Query_Set,
    loc := #caller_location,
) -> ^_Query_Set_Impl {
    // Probe the device table without panicking on stale handles.
    if query_set == {} || query_set.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(query_set.device, loc)
    meta, found := device_impl.query_sets[query_set.handle]
    if !found || meta == nil || meta.destroyed {
        return nil
    }
    return &meta.base
}

// -----------------------------------------------------------------------------
// Procedures of Queue
// -----------------------------------------------------------------------------

/*
Registers a callback for when previously submitted queue work finishes.

Inputs:

- `queue`: Queue handle.
- `callback_info`: Callback and userdata notified when the operation completes.

Returns:

- A shim future that resolves when the work completes.
*/
webgpu_queue_on_submitted_work_done :: proc(
    queue: Queue,
    callback_info: Queue_Work_Done_Callback_Info,
    loc := #caller_location,
) -> Future {
    return webgpuQueueOnSubmittedWorkDone(queue, callback_info)
}

/*
Returns an empty label; WebGPU queue labels live only on the JS shim object.
*/
webgpu_queue_get_label :: proc(queue: Queue, loc := #caller_location) -> string {
    // WebGPU queue labels live on the shim object; there is no readable copy.
    return ""
}

/*
Replaces the WebGPU queue debug label.

Inputs:

- `queue`: Queue handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_queue_set_label :: proc(queue: Queue, label: string, loc := #caller_location) {
    webgpuQueueSetLabel(queue, label)
}
/*
Submits command buffers to a WebGPU queue.

Inputs:

- `queue`: Queue handle.
- `commands`: Command buffers to submit.
*/
webgpu_queue_submit    :: proc(queue: Queue, commands: []Command_Buffer, loc := #caller_location) {
    webgpuQueueSubmit(queue, commands)
}

/*
Uploads host data into a WebGPU buffer through the queue.

Inputs:

- `queue`: Queue handle.
- `buffer`: Buffer handle.
- `buffer_offset`: Byte offset in the destination buffer.
- `data`: Host data pointer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.
*/
webgpu_queue_write_buffer_raw :: proc(
    queue: Queue,
    buffer: Buffer,
    buffer_offset: u64,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    // Forward the upload to the shim.
    webgpuQueueWriteBuffer(queue, buffer, buffer_offset, data, size)
}

/*
Uploads host bytes into a WebGPU texture through the queue.

Inputs:

- `queue`: Queue handle.
- `destination`: Texture side of the copy.
- `data`: Host bytes to upload.
- `data_layout`: Byte layout of the uploaded data.
- `write_size`: Extent of the written texture region.
*/
webgpu_queue_write_texture :: proc(
    queue: Queue,
    destination: Texel_Copy_Texture_Info,
    data: []u8,
    data_layout: Texel_Copy_Buffer_Layout,
    write_size: Extent_3D,
    loc := #caller_location,
) {
    // Forward the upload to the shim.
    webgpuQueueWriteTexture(queue, destination, raw_data(data), len(data), data_layout, write_size)
}

/*
Submits command buffers and reports a submission index.

Inputs:

- `queue`: Queue handle.
- `commands`: Command buffers to submit.

Returns:

- Always `0`; the browser backend has no submission indices.
*/
webgpu_queue_submit_for_index :: proc(
    queue: Queue,
    commands: []Command_Buffer,
    loc := #caller_location,
) -> Submission_Index {
    // The web has no submission indices; submit and report an empty index.
    webgpu_queue_submit(queue, commands, loc)
    return 0
}

/*
Returns the timestamp period of a WebGPU queue.

Inputs:

- `queue`: Queue handle.

Returns:

- Always `1.0`; WebGPU timestamps are already reported in nanoseconds.
*/
webgpu_queue_get_timestamp_period :: proc(queue: Queue, loc := #caller_location) -> f32 {
    // WebGPU timestamp queries are already reported in nanoseconds.
    return 1.0
}

/*
Returns the native Metal command queue behind a WebGPU queue.

Inputs:

- `queue`: Queue handle.

Returns:

- Always `nil`; WebGPU exposes no native Metal handle.
*/
webgpu_queue_get_native_metal_command_queue :: proc(
    queue: Queue,
    loc := #caller_location,
) -> rawptr {
    return nil
}

/*
Retains one reference to a WebGPU queue.

Inputs:

- `queue`: Queue handle.

Note:

- Forwards the reference to the JS shim handle.
*/
webgpu_queue_add_ref :: proc(queue: Queue, loc := #caller_location) {
    webgpuQueueAddRef(queue)
}

/*
Releases one reference to a WebGPU queue.

Inputs:

- `queue`: Queue handle.

Note:

- Forwards the release to the JS shim handle.
*/
webgpu_queue_release :: proc(queue: Queue, loc := #caller_location) {
    webgpuQueueRelease(queue)
}

// -----------------------------------------------------------------------------
// Procedures of Render_Bundle
// -----------------------------------------------------------------------------

/*
Returns an empty label; WebGPU render-bundle labels live only on the JS shim object.
*/
webgpu_render_bundle_get_label :: proc(
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU render bundle debug label.

Inputs:

- `render_bundle`: Render bundle handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_render_bundle_set_label :: proc(
    render_bundle: Render_Bundle,
    label: string,
    loc := #caller_location,
) {
    webgpuRenderBundleSetLabel(render_bundle, label)
}

/*
Retains one reference to a WebGPU render bundle.

Inputs:

- `render_bundle`: Render bundle handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_render_bundle_add_ref :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    device_impl := _webgpu_device_impl(render_bundle.device, loc)
    if meta, found := device_impl.render_bundles[render_bundle.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuRenderBundleAddRef(render_bundle)
}

/*
Releases one reference to a WebGPU render bundle.

Inputs:

- `render_bundle`: Render bundle handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_render_bundle_release :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    // Release the JS bundle and free mirrored metadata at zero.
    webgpuRenderBundleRelease(render_bundle)
    if render_bundle == {} || render_bundle.device == nil {
        return
    }
    device_impl := _webgpu_device_impl(render_bundle.device, loc)
    meta, found := device_impl.render_bundles[render_bundle.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.render_bundles, render_bundle.handle)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared render-bundle metadata behind a WebGPU bundle handle.

Inputs:

- `render_bundle`: Public render-bundle handle to resolve.

Returns:

- The shared render-bundle header.
*/
webgpu_render_bundle_get_internal_impl :: #force_inline proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // Resolve the shared metadata through the device table.
    device_impl := _webgpu_device_impl(render_bundle.device, loc)
    meta, found := device_impl.render_bundles[render_bundle.handle]
    assert_contextless(found && meta != nil, "invalid WebGPU render bundle", loc)
    return &meta.base
}

/*
Returns shared render-bundle metadata when `render_bundle` is live, or `nil`
for a stale or released handle.

Inputs:

- `render_bundle`: Public render-bundle handle to resolve.

Returns:

- The shared render-bundle header, or `nil` when the handle is not live.
*/
@(require_results)
webgpu_render_bundle_get_internal_impl_if_valid :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // Probe the device table without panicking on stale handles.
    if render_bundle == {} || render_bundle.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(render_bundle.device, loc)
    meta, found := device_impl.render_bundles[render_bundle.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

// -----------------------------------------------------------------------------
// Procedures of Render_Bundle_Encoder
// -----------------------------------------------------------------------------

/*
Records a non-indexed draw on a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `vertex_count`: Number of vertices to draw.
- `instance_count`: Number of instances to draw.
- `first_vertex`: First vertex to draw.
- `first_instance`: First instance to draw.
*/
webgpu_render_bundle_encoder_draw :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    // Forward the draw to the shim.
    webgpuRenderBundleEncoderDraw(
        render_bundle_encoder,
        vertex_count,
        instance_count,
        first_vertex,
        first_instance,
    )
}

/*
Records an indexed draw on a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `index_count`: Unsigned integer parameter.
- `instance_count`: Number of instances to draw.
- `first_index`: First index to draw.
- `base_vertex`: Base vertex added to each index.
- `first_instance`: First instance to draw.
*/
webgpu_render_bundle_encoder_draw_indexed :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    // Forward the draw to the shim.
    webgpuRenderBundleEncoderDrawIndexed(
        render_bundle_encoder,
        index_count,
        instance_count,
        first_index,
        base_vertex,
        first_instance,
    )
}

/*
Records an indexed indirect draw on a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `indirect_buffer`: Buffer containing the draw or dispatch arguments.
- `indirect_offset`: Byte offset of the arguments in `indirect_buffer`.
*/
webgpu_render_bundle_encoder_draw_indexed_indirect :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Forward the draw to the shim.
    webgpuRenderBundleEncoderDrawIndexedIndirect(
        render_bundle_encoder,
        indirect_buffer,
        indirect_offset,
    )
}

/*
Records an indirect draw on a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `indirect_buffer`: Buffer containing the draw or dispatch arguments.
- `indirect_offset`: Byte offset of the arguments in `indirect_buffer`.
*/
webgpu_render_bundle_encoder_draw_indirect :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Forward the draw to the shim.
    webgpuRenderBundleEncoderDrawIndirect(render_bundle_encoder, indirect_buffer, indirect_offset)
}

/*
Finishes a WebGPU render-bundle encoder and mirrors the bundle metadata.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Render_Bundle` handle, or `{}` when the shim yields an empty handle.

Note:

- The bundle metadata copies the encoder attachment formats and sample count.
*/
webgpu_render_bundle_encoder_finish :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    descriptor: Render_Bundle_Descriptor,
    loc := #caller_location,
) -> Render_Bundle {
    // Finish the encoder and mirror the resulting bundle.
    device_impl := _webgpu_device_impl(render_bundle_encoder.device, loc)
    encoder_meta := device_impl.render_bundle_encoders[render_bundle_encoder.handle]
    out: Handle_Packed
    webgpuRenderBundleEncoderFinish(render_bundle_encoder, descriptor, &out)
    if out == 0 {
        return {}
    }
    render_bundle := new_handle_packed(Render_Bundle, render_bundle_encoder.device, out)
    if encoder_meta != nil {
        if _webgpu_render_bundle_meta_add(
            render_bundle_encoder.device,
            out,
            encoder_meta,
            loc,
        ) == nil {
            webgpuRenderBundleRelease(render_bundle)
            return {}
        }
    }
    return render_bundle
}

/*
Inserts a debug marker into a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `marker_label`: Debug marker text.
*/
webgpu_render_bundle_encoder_insert_debug_marker :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    marker_label: string,
    loc := #caller_location,
) {
    webgpuRenderBundleEncoderInsertDebugMarker(render_bundle_encoder, marker_label)
}

/*
Closes the innermost debug group of a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
*/
webgpu_render_bundle_encoder_pop_debug_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    webgpuRenderBundleEncoderPopDebugGroup(render_bundle_encoder)
}

/*
Opens a debug group on a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `group_label`: Debug group label.
*/
webgpu_render_bundle_encoder_push_debug_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    group_label: string,
    loc := #caller_location,
) {
    webgpuRenderBundleEncoderPushDebugGroup(render_bundle_encoder, group_label)
}

/*
Binds a bind group and its dynamic offsets in a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `group_index`: Bind-group index.
- `group`: Bind group handle.
- `dynamic_offsets`: Dynamic offsets applied to the bind group.
*/
webgpu_render_bundle_encoder_set_bind_group :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32,
    loc := #caller_location,
) {
    // Pack the offset slice and forward the bind to the shim.
    webgpuRenderBundleEncoderSetBindGroup(
        render_bundle_encoder,
        group_index,
        group,
        uint(len(dynamic_offsets)),
        raw_data(dynamic_offsets),
    )
}

/*
Writes immediate push-constant data in a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `offset`: Byte offset of the immediate-data write.
- `data`: Host data pointer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.
*/
webgpu_render_bundle_encoder_set_immediates :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    // Forward the render-bundle-encoder call to the shim.
    webgpuRenderBundleEncoderSetImmediates(render_bundle_encoder, offset, data, size)
}

/*
Binds an index buffer in a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `buffer`: Buffer handle.
- `format`: Index format for the bound index buffer.
- `offset`: Byte offset in the buffer or resource.
- `size`: Byte length; `WHOLE_MAP_SIZE` means the whole range.
*/
webgpu_render_bundle_encoder_set_index_buffer :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // Forward the render-bundle-encoder call to the shim.
    webgpuRenderBundleEncoderSetIndexBuffer(render_bundle_encoder, buffer, format, offset, size)
}

/*
Returns an empty label; WebGPU render-bundle-encoder labels live only on the JS shim object.
*/
webgpu_render_bundle_encoder_get_label :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU render-bundle encoder debug label.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_render_bundle_encoder_set_label :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    label: string,
    loc := #caller_location,
) {
    webgpuRenderBundleEncoderSetLabel(render_bundle_encoder, label)
}

/*
Binds a render pipeline in a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `pipeline`: Render pipeline handle.
*/
webgpu_render_bundle_encoder_set_pipeline :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    webgpuRenderBundleEncoderSetPipeline(render_bundle_encoder, pipeline)
}

/*
Binds a vertex buffer slot in a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.
- `slot`: Vertex buffer slot.
- `buffer`: Buffer handle.
- `offset`: Byte offset in the buffer or resource.
- `size`: Byte length; `WHOLE_MAP_SIZE` means the whole range.
*/
webgpu_render_bundle_encoder_set_vertex_buffer :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    slot: u32,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // Forward the render-bundle-encoder call to the shim.
    webgpuRenderBundleEncoderSetVertexBuffer(render_bundle_encoder, slot, buffer, offset, size)
}

/*
Retains one reference to a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_render_bundle_encoder_add_ref :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    // Retain the mirrored encoder metadata and the JS handle.
    device_impl := _webgpu_device_impl(render_bundle_encoder.device, loc)
    if meta, found := device_impl.render_bundle_encoders[render_bundle_encoder.handle];
       found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuRenderBundleEncoderAddRef(render_bundle_encoder)
}

/*
Releases one reference to a WebGPU render-bundle encoder.

Inputs:

- `render_bundle_encoder`: Render-bundle encoder handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_render_bundle_encoder_release :: proc(
    render_bundle_encoder: Render_Bundle_Encoder,
    loc := #caller_location,
) {
    // Drop the JS handle and free encoder metadata at zero.
    webgpuRenderBundleEncoderRelease(render_bundle_encoder)
    if render_bundle_encoder == {} || render_bundle_encoder.device == nil {
        return
    }
    device_impl := _webgpu_device_impl(render_bundle_encoder.device, loc)
    meta, found := device_impl.render_bundle_encoders[render_bundle_encoder.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.render_bundle_encoders, render_bundle_encoder.handle)
        free(meta, device_impl.allocator)
    }
}

// -----------------------------------------------------------------------------
// Procedures of Render_Pass
// -----------------------------------------------------------------------------

/*
Starts an occlusion query in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `query_index`: Index of the query slot.
*/
webgpu_render_pass_begin_occlusion_query :: proc(
    render_pass: Render_Pass,
    query_index: u32,
    loc := #caller_location,
) {
    webgpuRenderPassEncoderBeginOcclusionQuery(render_pass, query_index)
}

/*
Records a non-indexed draw in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `vertex_count`: Number of vertices to draw.
- `instance_count`: Number of instances to draw.
- `first_vertex`: First vertex to draw.
- `first_instance`: First instance to draw.
*/
webgpu_render_pass_draw :: proc(
    render_pass: Render_Pass,
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
    loc := #caller_location,
) {
    // Forward the draw to the shim.
    webgpuRenderPassEncoderDraw(
        render_pass,
        vertex_count,
        instance_count,
        first_vertex,
        first_instance,
    )
}

/*
Records an indexed draw in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `index_count`: Unsigned integer parameter.
- `instance_count`: Number of instances to draw.
- `first_index`: First index to draw.
- `base_vertex`: Base vertex added to each index.
- `first_instance`: First instance to draw.
*/
webgpu_render_pass_draw_indexed :: proc(
    render_pass: Render_Pass,
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
    loc := #caller_location,
) {
    // Forward the draw to the shim.
    webgpuRenderPassEncoderDrawIndexed(
        render_pass,
        index_count,
        instance_count,
        first_index,
        base_vertex,
        first_instance,
    )
}

/*
Records an indexed indirect draw in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `indirect_buffer`: Buffer containing the draw or dispatch arguments.
- `indirect_offset`: Byte offset of the arguments in `indirect_buffer`.
*/
webgpu_render_pass_draw_indexed_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Forward the draw to the shim.
    webgpuRenderPassEncoderDrawIndexedIndirect(render_pass, indirect_buffer, indirect_offset)
}

/*
Records an indirect draw in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `indirect_buffer`: Buffer containing the draw or dispatch arguments.
- `indirect_offset`: Byte offset of the arguments in `indirect_buffer`.
*/
webgpu_render_pass_draw_indirect :: proc(
    render_pass: Render_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
) {
    // Forward the draw to the shim.
    webgpuRenderPassEncoderDrawIndirect(render_pass, indirect_buffer, indirect_offset)
}

/*
Reports that multi-draw is unsupported on the browser backend.

Inputs:

- `render_pass`: Render pass handle.
- `buffer`: Buffer handle.
- `offset`: Byte offset in the buffer or resource.
- `count`: Number of draws or queries.

Note:

- WebGPU has no multi-draw command.
*/
webgpu_render_pass_multi_draw_indirect :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    // Report the unsupported multi-draw command.
    gpu_report_validation_error(
        render_pass.device,
        "multi-draw is not supported on the browser backend",
        loc,
    )
}

/*
Reports that indexed multi-draw is unsupported on the browser backend.

Inputs:

- `render_pass`: Render pass handle.
- `buffer`: Buffer handle.
- `offset`: Byte offset in the buffer or resource.
- `count`: Number of draws or queries.

Note:

- WebGPU has no multi-draw command.
*/
webgpu_render_pass_multi_draw_indexed_indirect :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count: u32,
    loc := #caller_location,
) {
    // Report the unsupported multi-draw command.
    gpu_report_validation_error(
        render_pass.device,
        "multi-draw is not supported on the browser backend",
        loc,
    )
}

/*
Reports that counted multi-draw is unsupported on the browser backend.

Inputs:

- `render_pass`: Render pass handle.
- `buffer`: Buffer handle.
- `offset`: Byte offset in the buffer or resource.
- `count_buffer`: Buffer holding the draw count.
- `count_buffer_offset`: Byte offset of the draw count in `count_buffer`.
- `max_count`: Maximum number of draws to issue.

Note:

- WebGPU has no multi-draw command.
*/
webgpu_render_pass_multi_draw_indirect_count :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    // Report the unsupported multi-draw command.
    gpu_report_validation_error(
        render_pass.device,
        "multi-draw is not supported on the browser backend",
        loc,
    )
}

/*
Reports that counted indexed multi-draw is unsupported on the browser backend.

Inputs:

- `render_pass`: Render pass handle.
- `buffer`: Buffer handle.
- `offset`: Byte offset in the buffer or resource.
- `count_buffer`: Buffer holding the draw count.
- `count_buffer_offset`: Byte offset of the draw count in `count_buffer`.
- `max_count`: Maximum number of draws to issue.

Note:

- WebGPU has no multi-draw command.
*/
webgpu_render_pass_multi_draw_indexed_indirect_count :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    offset: u64,
    count_buffer: Buffer,
    count_buffer_offset: u64,
    max_count: u32,
    loc := #caller_location,
) {
    // Report the unsupported multi-draw command.
    gpu_report_validation_error(
        render_pass.device,
        "multi-draw is not supported on the browser backend",
        loc,
    )
}

/*
Reports that pipeline statistics queries are unsupported on the browser backend.

Inputs:

- `render_pass`: Render pass handle.
- `query_set`: Query set handle.
- `query_index`: Index of the query slot.
*/
webgpu_render_pass_begin_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    // Report the unsupported query operation.
    gpu_report_validation_error(
        render_pass.device,
        "pipeline statistics queries are not supported on the browser backend",
        loc,
    )
}

/*
Ignores a pipeline-statistics end on the browser backend.

Inputs:

- `render_pass`: Render pass handle.

Note:

- The matching begin already reports a validation error.
*/
webgpu_render_pass_end_pipeline_statistics_query :: proc(
    render_pass: Render_Pass,
    loc := #caller_location,
) {}

/*
Reports that render-pass timestamps are unsupported on the browser backend.

Inputs:

- `render_pass`: Render pass handle.
- `query_set`: Query set handle.
- `query_index`: Index of the query slot.
*/
webgpu_render_pass_write_timestamp :: proc(
    render_pass: Render_Pass,
    query_set: Query_Set,
    query_index: u32,
    loc := #caller_location,
) {
    // Report the unsupported query operation.
    gpu_report_validation_error(
        render_pass.device,
        "write_timestamp is not supported on the browser backend",
        loc,
    )
}

/*
Ends a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
*/
webgpu_render_pass_end :: proc(render_pass: Render_Pass, loc := #caller_location) {
    webgpuRenderPassEncoderEnd(render_pass)
}

/*
Ends the active occlusion query in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
*/
webgpu_render_pass_end_occlusion_query :: proc(render_pass: Render_Pass, loc := #caller_location) {
    webgpuRenderPassEncoderEndOcclusionQuery(render_pass)
}

/*
Executes render bundles in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `bundles`: Render bundles to execute in order.
*/
webgpu_render_pass_execute_bundles :: proc(
    render_pass: Render_Pass,
    bundles: []Render_Bundle,
    loc := #caller_location,
) {
    webgpuRenderPassEncoderExecuteBundles(render_pass, uint(len(bundles)), raw_data(bundles))
}

/*
Inserts a debug marker into a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `marker_label`: Debug marker text.
*/
webgpu_render_pass_insert_debug_marker :: proc(
    render_pass: Render_Pass,
    marker_label: string,
    loc := #caller_location,
) {
    webgpuRenderPassEncoderInsertDebugMarker(render_pass, marker_label)
}

/*
Closes the innermost debug group of a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
*/
webgpu_render_pass_pop_debug_group :: proc(render_pass: Render_Pass, loc := #caller_location) {
    webgpuRenderPassEncoderPopDebugGroup(render_pass)
}

/*
Opens a debug group on a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `group_label`: Debug group label.
*/
webgpu_render_pass_push_debug_group :: proc(
    render_pass: Render_Pass,
    group_label: string,
    loc := #caller_location,
) {
    webgpuRenderPassEncoderPushDebugGroup(render_pass, group_label)
}

/*
Binds a bind group and its dynamic offsets in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `group_index`: Bind-group index.
- `group`: Bind group handle.
- `dynamic_offsets`: Dynamic offsets applied to the bind group.
*/
webgpu_render_pass_set_bind_group :: proc(
    render_pass: Render_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32,
    loc := #caller_location,
) {
    // Forward the render-pass call to the shim.
    webgpuRenderPassEncoderSetBindGroup(render_pass, group_index, group, dynamic_offsets)
}

/*
Sets the blend constant color in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `color`: Blend constant color.
*/
webgpu_render_pass_set_blend_constant :: proc(
    render_pass: Render_Pass,
    color: Color,
    loc := #caller_location,
) {
    webgpuRenderPassEncoderSetBlendConstant(render_pass, color)
}

/*
Writes immediate push-constant data in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `offset`: Byte offset of the immediate-data write.
- `data`: Host data pointer.
- `size`: Byte length; `0` means the rest of the mapping or buffer.
*/
webgpu_render_pass_set_immediates :: proc(
    render_pass: Render_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    // Forward the render-pass call to the shim.
    webgpuRenderPassEncoderSetImmediates(render_pass, offset, data, size)
}

/*
Binds an index buffer in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `buffer`: Buffer handle.
- `format`: Index format for the bound index buffer.
- `offset`: Byte offset in the buffer or resource.
- `size`: Byte length; `WHOLE_MAP_SIZE` means the whole range.
*/
webgpu_render_pass_set_index_buffer :: proc(
    render_pass: Render_Pass,
    buffer: Buffer,
    format: Index_Format,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // Forward the render-pass call to the shim.
    webgpuRenderPassEncoderSetIndexBuffer(render_pass, buffer, format, offset, size)
}

/*
Returns an empty label; WebGPU render-pass labels live only on the JS shim object.
*/
webgpu_render_pass_get_label :: proc(
    render_pass: Render_Pass,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU render pass debug label.

Inputs:

- `render_pass`: Render pass handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_render_pass_set_label :: proc(
    render_pass: Render_Pass,
    label: string,
    loc := #caller_location,
) {
    webgpuRenderPassEncoderSetLabel(render_pass, label)
}

/*
Binds a render pipeline in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `pipeline`: Render pipeline handle.
*/
webgpu_render_pass_set_pipeline :: proc(
    render_pass: Render_Pass,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) {
    webgpuRenderPassEncoderSetPipeline(render_pass, pipeline)
}

/*
Sets the scissor rectangle in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `x`: Left edge of the scissor rectangle.
- `y`: Top edge of the scissor rectangle.
- `width`: Region width.
- `height`: Region height.
*/
webgpu_render_pass_set_scissor_rect :: proc(
    render_pass: Render_Pass,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    loc := #caller_location,
) {
    // Forward the render-pass call to the shim.
    webgpuRenderPassEncoderSetScissorRect(render_pass, x, y, width, height)
}

/*
Sets the stencil reference value in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `reference`: Stencil reference value.
*/
webgpu_render_pass_set_stencil_reference :: proc(
    render_pass: Render_Pass,
    reference: u32,
    loc := #caller_location,
) {
    webgpuRenderPassEncoderSetStencilReference(render_pass, reference)
}

/*
Binds a vertex buffer slot in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `slot`: Vertex buffer slot.
- `buffer`: Buffer handle.
- `offset`: Byte offset in the buffer or resource.
- `size`: Byte length; `WHOLE_MAP_SIZE` means the whole range.
*/
webgpu_render_pass_set_vertex_buffer :: proc(
    render_pass: Render_Pass,
    slot: u32,
    buffer: Buffer,
    offset: u64,
    size: u64,
    loc := #caller_location,
) {
    // Forward the render-pass call to the shim.
    webgpuRenderPassEncoderSetVertexBuffer(render_pass, slot, buffer, offset, size)
}

/*
Sets the viewport in a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.
- `x`: Viewport X origin.
- `y`: Viewport Y origin.
- `width`: Viewport width.
- `height`: Viewport height.
- `min_depth`: Floating-point parameter.
- `max_depth`: Floating-point parameter.
*/
webgpu_render_pass_set_viewport :: proc(
    render_pass: Render_Pass,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
    loc := #caller_location,
) {
    // Forward the render-pass call to the shim.
    webgpuRenderPassEncoderSetViewport(render_pass, x, y, width, height, min_depth, max_depth)
}

/*
Retains one reference to a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_render_pass_add_ref :: proc(render_pass: Render_Pass, loc := #caller_location) {
    device_impl := _webgpu_device_impl(render_pass.device, loc)
    if meta, found := device_impl.render_passes[render_pass.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuRenderPassEncoderAddRef(render_pass)
}

/*
Releases one reference to a WebGPU render pass.

Inputs:

- `render_pass`: Render pass handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_render_pass_release :: proc(render_pass: Render_Pass, loc := #caller_location) {
    // Release the JS pass and free mirrored metadata at zero.
    webgpuRenderPassEncoderRelease(render_pass)
    if render_pass == {} || render_pass.device == nil {
        return
    }
    device_impl := _webgpu_device_impl(render_pass.device, loc)
    meta, found := device_impl.render_passes[render_pass.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.render_passes, render_pass.handle)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared render-pass metadata behind a WebGPU pass handle.

Inputs:

- `render_pass`: Public render-pass handle to resolve.

Returns:

- The shared render-pass header.
*/
webgpu_render_pass_get_internal_impl :: #force_inline proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    // Resolve the shared metadata through the device table.
    device_impl := _webgpu_device_impl(render_pass.device, loc)
    meta, found := device_impl.render_passes[render_pass.handle]
    assert_contextless(found && meta != nil, "invalid WebGPU render pass", loc)
    return &meta.base
}

/*
Returns shared render-pass metadata when `render_pass` is live, or `nil` for a
stale or released handle.

Inputs:

- `render_pass`: Public render-pass handle to resolve.

Returns:

- The shared render-pass header, or `nil` when the handle is not live.
*/
@(require_results)
webgpu_render_pass_get_internal_impl_if_valid :: proc "contextless" (
    render_pass: Render_Pass,
    loc := #caller_location,
) -> ^_Render_Pass_Impl {
    // Probe the device table without panicking on stale handles.
    if render_pass == {} || render_pass.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(render_pass.device, loc)
    meta, found := device_impl.render_passes[render_pass.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

// -----------------------------------------------------------------------------
// Procedures of Render_Pipeline
// -----------------------------------------------------------------------------

/*
Returns a bind-group layout reflected from a WebGPU render pipeline.

Inputs:

- `render_pipeline`: Render pipeline handle.
- `group_index`: Bind-group index.

Returns:

- A new `Bind_Group_Layout` handle, or `{}` when the shim yields an empty handle.

Note:

- The reflected layout is not mirrored in the device metadata table.
*/
webgpu_render_pipeline_get_bind_group_layout :: proc(
    render_pipeline: Render_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    // Ask the shim for the reflected layout and wrap it.
    out: Handle_Packed
    webgpuRenderPipelineGetBindGroupLayout(render_pipeline, group_index, &out)
    if out == 0 {
        return {}
    }
    return new_handle_packed(Bind_Group_Layout, render_pipeline.device, out)
}

/*
Returns an empty label; WebGPU render-pipeline labels live only on the JS shim object.
*/
webgpu_render_pipeline_get_label :: proc(
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU render pipeline debug label.

Inputs:

- `render_pipeline`: Render pipeline handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_render_pipeline_set_label :: proc(
    render_pipeline: Render_Pipeline,
    label: string,
    loc := #caller_location,
) {
    webgpuRenderPipelineSetLabel(render_pipeline, label)
}

/*
Retains one reference to a WebGPU render pipeline.

Inputs:

- `render_pipeline`: Render pipeline handle.

Note:

- Forwards the reference to the JS shim handle.
*/
webgpu_render_pipeline_add_ref :: proc(render_pipeline: Render_Pipeline, loc := #caller_location) {
    webgpuRenderPipelineAddRef(render_pipeline)
}

/*
Releases one reference to a WebGPU render pipeline.

Inputs:

- `render_pipeline`: Render pipeline handle.

Note:

- Forwards the release to the JS shim handle.
*/
webgpu_render_pipeline_release :: proc(render_pipeline: Render_Pipeline, loc := #caller_location) {
    webgpuRenderPipelineRelease(render_pipeline)
}

// -----------------------------------------------------------------------------
// Procedures of Sampler
// -----------------------------------------------------------------------------

/*
Returns an empty label; WebGPU sampler labels live only on the JS shim object.
*/
webgpu_sampler_get_label :: proc(sampler: Sampler, loc := #caller_location) -> string {
    return ""
}

/*
Replaces the WebGPU sampler debug label.

Inputs:

- `sampler`: Sampler handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_sampler_set_label :: proc(sampler: Sampler, label: string, loc := #caller_location) {
    webgpuSamplerSetLabel(sampler, label)
}

/*
Retains one reference to a WebGPU sampler.

Inputs:

- `sampler`: Sampler handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_sampler_add_ref :: proc(sampler: Sampler, loc := #caller_location) {
    device_impl := _webgpu_device_impl(sampler.device, loc)
    if meta, found := device_impl.samplers[sampler.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuSamplerAddRef(sampler)
}

/*
Releases one reference to a WebGPU sampler.

Inputs:

- `sampler`: Sampler handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_sampler_release :: proc(sampler: Sampler, loc := #caller_location) {
    // Release the JS sampler and free mirrored metadata at zero.
    webgpuSamplerRelease(sampler)
    device_impl := _webgpu_device_impl(sampler.device, loc)
    meta, found := device_impl.samplers[sampler.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.samplers, sampler.handle)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared sampler metadata behind a WebGPU sampler handle.
*/
webgpu_sampler_get_internal_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    // Resolve the shared metadata through the device table.
    device_impl := _webgpu_device_impl(sampler.device, loc)
    meta, found := device_impl.samplers[sampler.handle]
    assert_contextless(found && meta != nil, "invalid WebGPU sampler", loc)
    return &meta.base
}

/*
Returns shared sampler metadata when `sampler` is live, or `nil` for a stale,
foreign or released handle.

Inputs:

- `sampler`: Public sampler handle to resolve.
- `loc`: Caller location reported by lookup assertions.

Returns:

- The shared sampler header, or `nil` when the handle is not live.
*/
@(require_results)
webgpu_sampler_get_internal_impl_if_valid :: proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    // Probe the device table without panicking on stale handles.
    if sampler == {} || sampler.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(sampler.device, loc)
    meta, found := device_impl.samplers[sampler.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

// -----------------------------------------------------------------------------
// Procedures of Shader_Module
// -----------------------------------------------------------------------------

/*
Starts a compilation-info query for a WebGPU shader module.

Inputs:

- `shader_module`: Shader module handle.
- `callback_info`: Callback and userdata notified when the operation completes.

Returns:

- A shim future that resolves with the compilation info.
*/
webgpu_shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    return webgpuShaderModuleGetCompilationInfo(shader_module, callback_info)
}

/*
Returns an empty label; WebGPU shader-module labels live only on the JS shim object.
*/
webgpu_shader_module_get_label :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU shader module debug label.

Inputs:

- `shader_module`: Shader module handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    webgpuShaderModuleSetLabel(shader_module, label)
}

/*
Retains one reference to a WebGPU shader module.

Inputs:

- `shader_module`: Shader module handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    device_impl := _webgpu_device_impl(shader_module.device, loc)
    if meta, found := device_impl.shader_modules[shader_module.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuShaderModuleAddRef(shader_module)
}

/*
Releases one reference to a WebGPU shader module.

Inputs:

- `shader_module`: Shader module handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_shader_module_release :: proc(shader_module: Shader_Module, loc := #caller_location) {
    // Release the JS module and free mirrored metadata at zero.
    webgpuShaderModuleRelease(shader_module)
    device_impl := _webgpu_device_impl(shader_module.device, loc)
    meta, found := device_impl.shader_modules[shader_module.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.shader_modules, shader_module.handle)
        free(meta, device_impl.allocator)
    }
}

/*
Returns the shared shader-module metadata behind a WebGPU module handle, or
`nil` when the handle is not live.
*/
webgpu_shader_module_get_internal_impl :: proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    // Resolve the shared metadata through the device table.
    if shader_module == {} || shader_module.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(shader_module.device, loc)
    meta, found := device_impl.shader_modules[shader_module.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

/*
Reports that the browser WebGPU backend has no host-side shader interface
reflection; the browser validates inter-stage interfaces.

Inputs:

- `shader_module`: Shader module handle (ignored).
- `stage`, `entry_point`: Entry point to inspect (ignored).
- `inputs`, `outputs`: Destination lists (unchanged).
- `allocator`: Allocator argument (ignored).
- `loc`: Caller location.

Returns:

- Always `.Unavailable`.
*/
webgpu_shader_module_get_entry_point_io :: proc(
    shader_module: Shader_Module,
    stage: Shader_Stage,
    entry_point: string,
    inputs: ^[dynamic]Shader_Io_Var,
    outputs: ^[dynamic]Shader_Io_Var,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Shader_Io_Query_Result {
    _ = shader_module
    _ = stage
    _ = entry_point
    _ = inputs
    _ = outputs
    _ = allocator
    _ = loc
    return .Unavailable
}

// -----------------------------------------------------------------------------
// Procedures of Supported_Instance_Features
// -----------------------------------------------------------------------------

/*
Frees the feature list owned by a `Supported_Instance_Features` value.

Inputs:

- `features`: Feature list whose storage is freed.
- `allocator`: Allocator that owns the returned strings or slices.

Note:

- The list is allocated on the JS heap; the matching allocator is unused.
*/
webgpu_supported_instance_features_free_members :: proc(
    features: []Instance_Feature_Name,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // `webgpuGetInstanceFeatures` allocates this list with `js_alloc`.
    webgpuSupportedInstanceFeaturesFreeMembers(Supported_Instance_Features{features = features})
}

// -----------------------------------------------------------------------------
// Procedures of Supported_WGSL_Language_Features
// -----------------------------------------------------------------------------

/*
Frees the feature list owned by a `Supported_WGSL_Language_Features` value.

Inputs:

- `features`: Feature list whose storage is freed.
- `allocator`: Allocator that owns the returned strings or slices.

Note:

- The list is allocated on the JS heap; the matching allocator is unused.
*/
webgpu_supported_wgsl_language_features_free_members :: proc(
    features: []WGSL_Language_Feature_Name,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // The shim allocates this list on the JS heap (`webgpuInstanceGetWGSLLanguageFeatures`).
    webgpuSupportedWGSLLanguageFeaturesFreeMembers(
        Supported_WGSL_Language_Features{features = features},
    )
}

// -----------------------------------------------------------------------------
// Procedures of Surface
// -----------------------------------------------------------------------------

/*
Copies the slices of shim-filled surface capabilities into `allocator`.
*/
_webgpu_copy_surface_capabilities :: proc(
    raw: Surface_Capabilities,
    allocator: runtime.Allocator,
) -> Surface_Capabilities {
    // Copy each shim slice into the caller allocator.
    caps := raw
    if len(raw.formats) > 0 {
        caps.formats = make([]Texture_Format, len(raw.formats), allocator)
        copy(caps.formats, raw.formats)
    } else {
        caps.formats = nil
    }
    if len(raw.format_capabilities) > 0 {
        caps.format_capabilities = make(
            []Surface_Format_Capabilities,
            len(raw.format_capabilities),
            allocator,
        )
        copy(caps.format_capabilities, raw.format_capabilities)
    } else {
        caps.format_capabilities = nil
    }
    if len(raw.present_modes) > 0 {
        caps.present_modes = make([]Present_Mode, len(raw.present_modes), allocator)
        copy(caps.present_modes, raw.present_modes)
    } else {
        caps.present_modes = nil
    }
    if len(raw.alpha_modes) > 0 {
        caps.alpha_modes = make([]Composite_Alpha_Mode, len(raw.alpha_modes), allocator)
        copy(caps.alpha_modes, raw.alpha_modes)
    } else {
        caps.alpha_modes = nil
    }
    return caps
}

/*
Retires the mirrored metadata of a WebGPU surface's previously acquired texture.

Inputs:

- `impl`: WebGPU surface payload whose current texture is dropped.
- `loc`: Caller location.

Note:

- Only the Odin-side metadata entry is removed; the JS surface context owns the
  texture handle itself.
*/
_webgpu_surface_retire_texture :: proc(
    impl: ^WebGPU_Surface_Impl,
    loc := #caller_location,
) {
    // Drop the metadata for the last acquired texture using its own device, so
    // a reconfigure to another device cannot strand the entry.
    if impl.current_texture != 0 && impl.configured_device != nil {
        prev_device := _webgpu_device_impl(impl.configured_device, loc)
        _webgpu_texture_meta_remove(prev_device, impl.current_texture)
    }
    impl.current_texture = 0
}

/*
Configures a WebGPU canvas surface for `config.device`.

Inputs:

- `surface`: Surface handle.
- `config`: Requested surface configuration.
- `backend_options`: Backend-specific surface options; must be empty for WebGPU.

Note:

- Backend options are rejected; an acquired texture is retired before the
  configuration changes.
*/
webgpu_surface_configure :: proc(
    surface: Surface,
    config: Surface_Configuration,
    backend_options := Surface_Backend_Options{},
    loc := #caller_location,
) {
    if !surface_backend_options_is_empty(backend_options) {
        if config.device != nil {
            gpu_report_validation_error(
                config.device,
                "surface backend options are not supported by the WebGPU backend",
                loc,
            )
        }
        return
    }
    if config.device == nil {
        return
    }
    impl := _webgpu_surface_impl(surface, loc)
    // A reconfigure drops the previous frame texture before the device changes.
    _webgpu_surface_retire_texture(impl, loc)

    shim_config := config
    shim_config.device = _webgpu_device_handle(config.device, loc)
    webgpuSurfaceConfigure(_webgpu_surface_handle(surface, loc), shim_config)

    // Keep the core device handle in the stored config; the shim stores only
    // the native device index.
    impl.configured = true
    impl.configured_config = config
    impl.configured_device = config.device
}

/*
Returns the mirrored configuration of a WebGPU surface.

Inputs:

- `surface`: Surface handle.

Returns:

- The stored configuration and `true`, or `{}` and `false` while unconfigured.
*/
webgpu_surface_get_configuration :: proc(
    surface: Surface,
    loc := #caller_location,
) -> (
    Surface_Configuration,
    bool,
) {
    // Return the mirrored configuration only while configured.
    impl := _webgpu_surface_impl(surface, loc)
    if !impl.configured {
        return {}, false
    }
    return impl.configured_config, true
}

/*
Queries the WebGPU surface capabilities for an adapter.

Inputs:

- `surface`: Surface handle.
- `adapter`: Adapter handle.
- `allocator`: Allocator that owns the returned strings or slices.

Returns:

- Capabilities copied into `allocator`; free with
  `surface_capabilities_free_members()`.

Note:

- The shim capability slices are freed after copying.
*/
webgpu_surface_get_capabilities :: proc(
    surface: Surface,
    adapter: Adapter,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    caps: Surface_Capabilities,
) {
    // Fill shim capabilities, copy them and free the shim slices.
    raw: Surface_Capabilities
    webgpuSurfaceGetCapabilities(
        _webgpu_surface_handle(surface, loc),
        _webgpu_adapter_handle(adapter, loc),
        &raw,
    )
    defer webgpuSurfaceCapabilitiesFreeMembers(raw)
    return _webgpu_copy_surface_capabilities(raw, allocator)
}

/*
Acquires the current canvas texture from a WebGPU surface.

Inputs:

- `surface`: Surface handle.

Returns:

- The acquired `Surface_Texture` including its status.

Note:

- The previous frame texture metadata is retired before acquiring and the new texture
  is mirrored on the configured device.
*/
webgpu_surface_get_current_texture :: proc(
    surface: Surface,
    loc := #caller_location,
) -> (
    surface_texture: Surface_Texture,
) {
    impl := _webgpu_surface_impl(surface, loc)
    // Drop the metadata for last frame's surface texture before acquiring.
    _webgpu_surface_retire_texture(impl, loc)
    webgpuSurfaceGetCurrentTexture(impl.js_handle, &surface_texture)
    surface_texture.surface = surface
    if impl.configured_device != nil {
        surface_texture.texture.device = impl.configured_device
    }
    texture := surface_texture.texture
    if texture.handle != 0 && texture.device != nil {
        desc := _Texture_Descriptor_Impl {
            size            = {
                width                = webgpuTextureGetWidth(texture),
                height               = webgpuTextureGetHeight(texture),
                depth_or_array_layers = webgpuTextureGetDepthOrArrayLayers(texture),
            },
            mip_level_count = webgpuTextureGetMipLevelCount(texture),
            sample_count    = webgpuTextureGetSampleCount(texture),
            dimension       = webgpuTextureGetDimension(texture),
            format          = webgpuTextureGetFormat(texture),
            usage           = webgpuTextureGetUsage(texture),
        }
        _ = _webgpu_texture_meta_add(texture.device, texture.handle, desc, loc)
        impl.current_texture = texture.handle
    }
    return
}

/*
Presents a configured WebGPU surface.

Inputs:

- `surface`: Surface handle.

Returns:

- Status returned by the shim; canvas presentation is implicit in WebGPU.
*/
webgpu_surface_present :: proc(surface: Surface, loc := #caller_location) -> Status {
    return webgpuSurfacePresent(_webgpu_surface_handle(surface, loc))
}

/*
Presents the surface that owns a `Surface_Texture`.

Inputs:

- `texture`: Surface texture whose surface is presented.

Returns:

- Status returned by the surface present path.

Note:

- Panics when the surface texture has no owning surface.
*/
webgpu_surface_texture_present :: proc(
    texture: Surface_Texture,
    loc := #caller_location,
) -> Status {
    assert(texture.surface != {}, "Surface texture has no surface", loc)
    return webgpu_surface_present(texture.surface, loc)
}

/*
Replaces the WebGPU surface debug label.

Inputs:

- `surface`: Surface handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_surface_set_label :: proc(surface: Surface, label: string, loc := #caller_location) {
    webgpuSurfaceSetLabel(_webgpu_surface_handle(surface, loc), label)
}

/*
Unconfigures a WebGPU surface and retires its texture metadata.

Inputs:

- `surface`: Surface handle.

Note:

- Existing `Surface_Texture` values from the surface become invalid.
*/
webgpu_surface_unconfigure :: proc(surface: Surface, loc := #caller_location) {
    impl := _webgpu_surface_impl(surface, loc)
    // Release the acquired texture metadata before tearing down the context.
    _webgpu_surface_retire_texture(impl, loc)
    webgpuSurfaceUnconfigure(impl.js_handle)
    impl.configured = false
    impl.configured_config = {}
    impl.configured_device = nil
}

/*
Retains one reference to a WebGPU surface.

Inputs:

- `surface`: Surface handle.

Note:

- Increments the shared surface implementation refcount.
*/
webgpu_surface_add_ref :: proc(surface: Surface, loc := #caller_location) {
    impl := _surface_get_internal_impl(surface, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGPU surface.

Inputs:

- `surface`: Surface handle.

Note:

- Core invokes this at refcount zero; the surface is unconfigured, the JS surface
  released and the payload freed.
*/
webgpu_surface_release :: proc(surface: Surface, loc := #caller_location) {
    if surface == nil {
        return
    }
    impl := _webgpu_surface_impl(surface, loc)
    // Run the backend unconfigure path so mirrored texture metadata is retired.
    if impl.configured {
        webgpu_surface_unconfigure(surface, loc)
    } else {
        _webgpu_surface_retire_texture(impl, loc)
    }
    webgpuSurfaceRelease(impl.js_handle)
    allocator := impl.base.allocator
    free(impl, allocator)
}

// -----------------------------------------------------------------------------
// Procedures of Surface_Capabilities
// -----------------------------------------------------------------------------

/*
Frees the slices owned by a `Surface_Capabilities` value.

Inputs:

- `surface_capabilities`: Capabilities value whose slices are freed.
- `allocator`: Allocator that owns the returned strings or slices.
*/
webgpu_surface_capabilities_free_members :: proc(
    surface_capabilities: Surface_Capabilities,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Free each owned capability slice.
    if surface_capabilities.formats != nil {
        delete(surface_capabilities.formats, allocator)
    }
    if surface_capabilities.format_capabilities != nil {
        delete(surface_capabilities.format_capabilities, allocator)
    }
    if surface_capabilities.present_modes != nil {
        delete(surface_capabilities.present_modes, allocator)
    }
    if surface_capabilities.alpha_modes != nil {
        delete(surface_capabilities.alpha_modes, allocator)
    }
}

// -----------------------------------------------------------------------------
// Procedures of Texture
// -----------------------------------------------------------------------------

/*
Creates a WebGPU texture view and mirrors its selector metadata.

Inputs:

- `texture`: Texture handle.
- `descriptor`: Public descriptor for the new object.

Returns:

- A new `Texture_View` handle, or `{}` when creation fails.

Note:

- On metadata allocation failure the shim view is released and `{}` is returned.
*/
webgpu_texture_create_view :: proc(
    texture: Texture,
    descriptor: _Texture_View_Descriptor_Impl,
    loc := #caller_location,
) -> Texture_View {
    // Publish the public view descriptor and mirror the view.
    public := Texture_View_Descriptor {
        label             = descriptor.label,
        format            = descriptor.format,
        dimension         = descriptor.dimension,
        usage             = descriptor.public_usage,
        aspect            = descriptor.range.aspect,
        base_mip_level    = descriptor.range.base_mip_level,
        mip_level_count   = descriptor.range.mip_level_count,
        base_array_layer  = descriptor.range.base_array_layer,
        array_layer_count = descriptor.range.array_layer_count,
        swizzle           = descriptor.swizzle,
    }
    view_packed: Handle_Packed
    webgpuTextureCreateView(texture, &public, &view_packed)
    if view_packed == 0 {
        return {}
    }
    view := new_handle_packed(Texture_View, texture.device, view_packed)
    if _webgpu_texture_view_meta_add(texture, view_packed, descriptor, loc) == nil {
        webgpuTextureViewRelease(view)
        return {}
    }
    // The view owns a reference to its backing texture.
    webgpu_texture_add_ref(texture, loc)
    return view
}

/*
Destroys the WebGPU texture and marks its metadata destroyed.

Inputs:

- `texture`: Texture handle.

Note:

- The handle stays releaseable; later lookups treat it as destroyed.
*/
webgpu_texture_destroy :: proc(texture: Texture, loc := #caller_location) {
    device_impl := _webgpu_device_impl(texture.device, loc)
    if meta, found := device_impl.textures[texture.handle]; found && meta != nil {
        meta.destroyed = true
    }
    webgpuTextureDestroy(texture)
}

/*
Returns the shared texture metadata behind a WebGPU texture handle.
*/
webgpu_texture_get_internal_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    // Resolve the shared metadata through the device table.
    device_impl := _webgpu_device_impl(texture.device, loc)
    meta, found := device_impl.textures[texture.handle]
    assert_contextless(found && meta != nil, "invalid WebGPU texture", loc)
    return &meta.base
}

/*
Returns shared texture metadata when the WebGPU handle is live, or nil.
*/
webgpu_texture_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    // Probe the device table without panicking on stale handles.
    if texture == {} || texture.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(texture.device, loc)
    meta, found := device_impl.textures[texture.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

/*
Returns the depth or array-layer count of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- Depth for 3D textures or array-layer count otherwise.
*/
webgpu_texture_get_depth_or_array_layers :: proc(
    texture: Texture,
    loc := #caller_location,
) -> u32 {
    return webgpuTextureGetDepthOrArrayLayers(texture)
}

/*
Returns the descriptor mirrored for a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- The normalized texture descriptor; the `view_formats` slice is borrowed from the
  metadata.

Note:

- When metadata is missing the descriptor is rebuilt from properties exposed by the
  shim.
*/
webgpu_texture_get_descriptor :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Descriptor {
    device_impl := _webgpu_device_impl(texture.device, loc)
    if meta, found := device_impl.textures[texture.handle]; found && meta != nil {
        return meta.desc_impl.desc
    }
    // Rebuilt from the properties the browser does expose
    size: Extent_3D
    webgpuTextureGetSize(texture, &size)
    dimension := webgpuTextureGetDimension(texture)
    return {
        label                           = "",
        size                            = size,
        mip_level_count                 = webgpuTextureGetMipLevelCount(texture),
        sample_count                    = webgpuTextureGetSampleCount(texture),
        dimension                       = dimension,
        format                          = webgpuTextureGetFormat(texture),
        usage                           = webgpuTextureGetUsage(texture),
        view_formats                    = nil,
        texture_binding_view_dimension = texture_descriptor_infer_binding_view_dimension(
            dimension,
            size.depth_or_array_layers,
        ),
    }
}

/*
Returns the dimensionality of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- The shim-reported `Texture_Dimension`.
*/
webgpu_texture_get_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Dimension {
    return webgpuTextureGetDimension(texture)
}

/*
Returns the format of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- The shim-reported `Texture_Format`.
*/
webgpu_texture_get_format :: proc(texture: Texture, loc := #caller_location) -> Texture_Format {
    return webgpuTextureGetFormat(texture)
}

/*
Returns the height of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- Texture height in texels.
*/
webgpu_texture_get_height :: proc(texture: Texture, loc := #caller_location) -> u32 {
    return webgpuTextureGetHeight(texture)
}

/*
Returns the mip-level count of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- Number of mip levels.
*/
webgpu_texture_get_mip_level_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    return webgpuTextureGetMipLevelCount(texture)
}

/*
Returns the sample count of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- Number of samples per texel.
*/
webgpu_texture_get_sample_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    return webgpuTextureGetSampleCount(texture)
}

/*
Returns the extent of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- The shim-reported `Extent_3D`.
*/
webgpu_texture_get_size :: proc(texture: Texture, loc := #caller_location) -> Extent_3D {
    out: Extent_3D
    webgpuTextureGetSize(texture, &out)
    return out
}

/*
Returns the binding view dimension of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- The `Texture_View_Dimension` reported by the shim.
*/
webgpu_texture_get_texture_binding_view_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_View_Dimension {
    device_impl := _webgpu_device_impl(texture.device, loc)
    if meta, found := device_impl.textures[texture.handle]; found && meta != nil {
        return texture_descriptor_texture_binding_view_dimension(meta.desc_impl)
    }
    return webgpuTextureGetTextureBindingViewDimension(texture)
}

/*
Returns the native Metal texture behind a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- Always `nil`; WebGPU exposes no native Metal handle.
*/
webgpu_texture_get_native_metal_texture :: proc(
    texture: Texture,
    loc := #caller_location,
) -> rawptr {
    return nil
}

/*
Returns the usage mask of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- The shim-reported `Texture_Usages`.
*/
webgpu_texture_get_usage :: proc(texture: Texture, loc := #caller_location) -> Texture_Usages {
    return webgpuTextureGetUsage(texture)
}

/*
Returns the width of a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Returns:

- Texture width in texels.
*/
webgpu_texture_get_width :: proc(texture: Texture, loc := #caller_location) -> u32 {
    return webgpuTextureGetWidth(texture)
}

/*
Returns an empty label; WebGPU texture labels live only on the JS shim object.
*/
webgpu_texture_get_label :: proc(texture: Texture, loc := #caller_location) -> string {
    return ""
}

/*
Replaces the WebGPU texture debug label.

Inputs:

- `texture`: Texture handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_texture_set_label :: proc(texture: Texture, label: string, loc := #caller_location) {
    webgpuTextureSetLabel(texture, label)
}

/*
Retains one reference to a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_texture_add_ref :: proc(texture: Texture, loc := #caller_location) {
    device_impl := _webgpu_device_impl(texture.device, loc)
    if meta, found := device_impl.textures[texture.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuTextureAddRef(texture)
}

/*
Releases one reference to a WebGPU texture.

Inputs:

- `texture`: Texture handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry. The descriptor copy and its view formats are freed as well.
*/
webgpu_texture_release :: proc(texture: Texture, loc := #caller_location) {
    // Release the JS texture and free mirrored metadata at zero.
    webgpuTextureRelease(texture)
    device_impl := _webgpu_device_impl(texture.device, loc)
    meta, found := device_impl.textures[texture.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        delete_key(&device_impl.textures, texture.handle)
        _webgpu_texture_meta_destroy(device_impl, meta)
    }
}

// -----------------------------------------------------------------------------
// Procedures of Texture_View
// -----------------------------------------------------------------------------

/*
Returns the texture that backs a WebGPU texture view.

Inputs:

- `texture_view`: Texture view handle.

Returns:

- The mirrored backing texture handle, or `{}` when the view is stale.

Note:

- Stale views without mirrored metadata return `{}` instead of asking the shim.
*/
webgpu_texture_view_get_texture :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> Texture {
    device_impl := _webgpu_device_impl(texture_view.device, loc)
    if meta, found := device_impl.texture_views[texture_view.handle]; found && meta != nil {
        return meta.texture
    }
    // A view without mirrored metadata is stale. The shim getter returns an
    // argument address rather than a packed handle, so never fall back to it.
    return {}
}

/*
Returns the shared texture-view metadata behind a WebGPU view handle.
*/
webgpu_texture_view_get_internal_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    // Forward the texture call to the shim.
    device_impl := _webgpu_device_impl(texture_view.device, loc)
    meta, found := device_impl.texture_views[texture_view.handle]
    assert_contextless(found && meta != nil, "invalid WebGPU texture view", loc)
    return &meta.base
}

/*
Returns shared texture-view metadata when the WebGPU handle is live, or nil.
*/
webgpu_texture_view_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    // Forward the texture call to the shim.
    if texture_view == {} || texture_view.device == nil {
        return nil
    }
    device_impl := _webgpu_device_impl(texture_view.device, loc)
    meta, found := device_impl.texture_views[texture_view.handle]
    if !found || meta == nil {
        return nil
    }
    return &meta.base
}

/*
Returns an empty label; WebGPU texture-view labels live only on the JS shim object.
*/
webgpu_texture_view_get_label :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> string {
    return ""
}

/*
Replaces the WebGPU texture view debug label.

Inputs:

- `texture_view`: Texture view handle.
- `label`: New debug label text.

Note:

- The label is forwarded to the JS shim object.
*/
webgpu_texture_view_set_label :: proc(
    texture_view: Texture_View,
    label: string,
    loc := #caller_location,
) {
    webgpuTextureViewSetLabel(texture_view, label)
}

/*
Retains one reference to a WebGPU texture view.

Inputs:

- `texture_view`: Texture view handle.

Note:

- Increments both the JS shim reference and the mirrored metadata refcount.
*/
webgpu_texture_view_add_ref :: proc(texture_view: Texture_View, loc := #caller_location) {
    device_impl := _webgpu_device_impl(texture_view.device, loc)
    if meta, found := device_impl.texture_views[texture_view.handle]; found && meta != nil {
        add_ref(&meta.base, loc)
    }
    webgpuTextureViewAddRef(texture_view)
}

/*
Releases one reference to a WebGPU texture view.

Inputs:

- `texture_view`: Texture view handle.

Note:

- Drops the JS shim handle and, on the last reference, frees the mirrored metadata and
  table entry.
*/
webgpu_texture_view_release :: proc(texture_view: Texture_View, loc := #caller_location) {
    // Forward the texture call to the shim.
    webgpuTextureViewRelease(texture_view)
    device_impl := _webgpu_device_impl(texture_view.device, loc)
    meta, found := device_impl.texture_views[texture_view.handle]
    if !found || meta == nil {
        return
    }
    if release_ref(&meta.base, loc) {
        texture := meta.texture
        delete_key(&device_impl.texture_views, texture_view.handle)
        free(meta, device_impl.allocator)
        // Drop the backing texture reference owned by the view.
        webgpu_texture_release(texture, loc)
    }
}
