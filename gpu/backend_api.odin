#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

/*
Backend entry tables for the centralized API.

Public procedures dispatch through these tables instead of mutable global
procedure pointers. A backend builds one static table and stores it on the
shared implementation headers, so instances created with different backends
can coexist. Groups are added as their public procedures are converted.
*/

/*
Instance operations used by the centralized API.

Entries take the public `Instance` handle and resolve their backend payload
through the core instance entry list. `loc` is an explicit parameter because
procedure-pointer types cannot declare default arguments.
*/
Backend_Instance_Api :: struct {
    // Processes queued backend events for the instance.
    process_events: proc(instance: Instance, loc: runtime.Source_Code_Location),
    // Creates an adapter for the requested options.
    create_adapter: proc(
        instance: Instance,
        options: Request_Adapter_Options,
        loc: runtime.Source_Code_Location,
    ) -> Adapter,
    // Enumerates every adapter this backend exposes.
    enumerate_adapters: proc(
        instance: Instance,
        options: Instance_Enumerate_Adapter_Options,
        allocator: runtime.Allocator,
        loc: runtime.Source_Code_Location,
    ) -> []Adapter,
    // Creates the backend surface payload for a core surface.
    create_surface: proc(
        instance: Instance,
        core: ^_Surface_Impl,
        descriptor: Surface_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> (
        native: rawptr,
        ok: bool,
    ),
    // Returns the WGSL language features the instance supports.
    get_wgsl_language_features: proc(
        instance: Instance,
        allocator: runtime.Allocator,
        loc: runtime.Source_Code_Location,
    ) -> Supported_WGSL_Language_Features,
    // Reports whether the instance supports one WGSL feature.
    has_wgsl_language_feature: proc(
        instance: Instance,
        feature: WGSL_Language_Feature_Name,
        loc: runtime.Source_Code_Location,
    ) -> bool,
    // Waits on the supplied futures and reports completion state.
    wait_any: proc(
        instance: Instance,
        futures: []^Future_Wait_Info,
        timeout_ns: u64,
        loc: runtime.Source_Code_Location,
    ) -> Wait_Status,
    // Builds a diagnostic report for the instance.
    generate_report: proc(
        instance: Instance,
        loc: runtime.Source_Code_Location,
    ) -> Global_Report,
    // Drops one backend reference from the owning object.
    release: proc(instance: Instance, loc: runtime.Source_Code_Location),
}

/*
Adapter operations used by the centralized API.

Each entry is implemented by a backend file (`gpu/vk_*`, `gpu/d3d11_*`) and
driven by the backend table stored on the adapter. `loc` is an explicit
parameter because procedure-pointer types cannot declare default arguments.
*/
Backend_Adapter_Api :: struct {
    // Returns the object's feature set.
    get_features: proc(adapter: Adapter, loc: runtime.Source_Code_Location) -> Features,
    // Returns adapter information and its strings.
    get_info: proc(
        adapter: Adapter,
        allocator: runtime.Allocator,
        loc: runtime.Source_Code_Location,
    ) -> Adapter_Info,
    // Frees heap members owned by adapter information.
    info_free_members: proc(
        adapter_info: Adapter_Info,
        allocator: runtime.Allocator,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the object's limits.
    get_limits: proc(adapter: Adapter, loc: runtime.Source_Code_Location) -> Limits,
    // Reports whether one feature is enabled.
    has_feature: proc(
        adapter: Adapter,
        feature: Feature_Name,
        loc: runtime.Source_Code_Location,
    ) -> bool,
    // Creates a device from the adapter.
    create_device: proc(
        adapter: Adapter,
        descriptor: Device_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Device,
    // Reads the object's debug label.
    get_label: proc(adapter: Adapter, loc: runtime.Source_Code_Location) -> string,
    // Writes the object's debug label.
    set_label: proc(adapter: Adapter, label: string, loc: runtime.Source_Code_Location),
    // Increments the owning object's backend reference count.
    add_ref: proc(adapter: Adapter, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the owning object.
    release: proc(adapter: Adapter, loc: runtime.Source_Code_Location),
    // Returns raw format capabilities reported by the adapter.
    texture_format_capabilities: proc(
        adapter: Adapter,
        format: Texture_Format,
        loc: runtime.Source_Code_Location,
    ) -> Texture_Format_Capabilities,
}

/*
Surface operations used by the centralized API.

Each entry is implemented by a backend file (`gpu/vk_*`, `gpu/d3d11_*`) and
driven by the backend table stored in the core surface payload. `loc` is an
explicit parameter because procedure-pointer types cannot declare default
arguments.
*/
Backend_Surface_Api :: struct {
    // Returns surface capabilities for the adapter.
    get_capabilities: proc(
        surface: Surface,
        adapter: Adapter,
        allocator: runtime.Allocator,
        loc: runtime.Source_Code_Location,
    ) -> Surface_Capabilities,
    // Configures the swapchain surface.
    configure: proc(
        surface: Surface,
        config: Surface_Configuration,
        backend_options: Surface_Backend_Options,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the current surface configuration and whether it exists.
    get_configuration: proc(
        surface: Surface,
        loc: runtime.Source_Code_Location,
    ) -> (
        Surface_Configuration,
        bool,
    ),
    // Releases the surface's swapchain configuration.
    unconfigure: proc(surface: Surface, loc: runtime.Source_Code_Location),
    // Acquires the surface texture for the current frame.
    get_current_texture: proc(
        surface: Surface,
        loc: runtime.Source_Code_Location,
    ) -> Surface_Texture,
    // Presents the acquired surface texture.
    present: proc(surface: Surface, loc: runtime.Source_Code_Location) -> Status,
    // Retires an acquired surface texture without presenting it, when the
    // backend can do so without an implicit present. Nil falls back to present.
    discard: proc(surface: Surface, loc: runtime.Source_Code_Location) -> Status,
    // Blocks until the surface can provide the next frame.
    wait_frame: proc(surface: Surface, loc: runtime.Source_Code_Location),
    // Writes the object's debug label.
    set_label: proc(surface: Surface, label: string, loc: runtime.Source_Code_Location),
    // Increments the owning object's backend reference count.
    add_ref: proc(surface: Surface, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the owning object.
    release: proc(surface: Surface, loc: runtime.Source_Code_Location),
    // Frees heap members owned by surface capabilities.
    capabilities_free_members: proc(
        surface_capabilities: Surface_Capabilities,
        allocator: runtime.Allocator,
        loc: runtime.Source_Code_Location,
    ),
}

/*
Native device operations used by the centralized API.

Each entry is implemented by a backend file (`gpu/vk_*`, `gpu/d3d11_*`) and
called with the same handles the public procedure receives. `loc` is an
explicit parameter because procedure-pointer types cannot declare default
arguments.
*/
Backend_Device_Api :: struct {
    // Polls device completion, optionally waiting for work.
    poll:                            proc(
        device: Device,
        wait: bool,
        submission_index: ^Submission_Index,
        loc: runtime.Source_Code_Location,
    ) -> bool,
    // Returns the native Metal device pointer when backed by Metal.
    get_native_metal_device: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> rawptr,
    // Returns the adapter that created the object.
    get_adapter: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> Adapter,
    // Returns the instance that owns the object.
    get_instance: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> Instance,
    // Starts a backend graphics debugger capture.
    start_graphics_debugger_capture: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> bool,
    // Stops an active graphics debugger capture.
    stop_graphics_debugger_capture:  proc(device: Device, loc: runtime.Source_Code_Location),
    // Destroys the backend object independently of reference counting.
    destroy:                         proc(device: Device, loc: runtime.Source_Code_Location),
    // Returns adapter information and status for the device.
    get_adapter_info:                proc(
        device: Device,
        allocator: runtime.Allocator,
        loc: runtime.Source_Code_Location,
    ) -> (Adapter_Info, Status),
    // Returns the object's feature set.
    get_features: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> Features,
    // Returns the object's limits.
    get_limits: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> Limits,
    // Returns the device-lost future.
    get_lost_future: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> Future,
    // Returns the device's default queue.
    get_queue: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> Queue,
    // Reports whether one feature is enabled.
    has_feature:                     proc(
        device: Device,
        feature: Feature_Name,
        loc: runtime.Source_Code_Location,
    ) -> bool,
    // Pops an error scope and returns its resolution future.
    pop_error_scope:                 proc(
        device: Device,
        callback_info: Pop_Error_Scope_Callback_Info,
        loc: runtime.Source_Code_Location,
    ) -> Future,
    // Pushes a filtered error scope.
    push_error_scope:                proc(
        device: Device,
        filter: Error_Filter,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the backend tag that owns the device.
    backend: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> Backend_Type,
    // Reports whether the device runs in-process for the embedder.
    is_embedded: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> bool,
    // Installs the device-lost callback.
    set_lost_callback:               proc(
        device: Device,
        callback_info: Device_Lost_Callback_Info,
        loc: runtime.Source_Code_Location,
    ),
    // Installs the uncaptured-error callback.
    set_uncaptured_error_callback:   proc(
        device: Device,
        callback_info: Uncaptured_Error_Callback_Info,
        loc: runtime.Source_Code_Location,
    ),
    // Reads the object's debug label.
    get_label: proc(
        device: Device,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    set_label: proc(
        device: Device,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the owning object's backend reference count.
    add_ref:                         proc(device: Device, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the owning object.
    release:                         proc(device: Device, loc: runtime.Source_Code_Location),
    // Reports an error into the active error scope.
    capture_error_scope:             proc(
        device: Device,
        error_type: Error_Type,
        message: string,
        loc: runtime.Source_Code_Location,
    ) -> bool,

    // Buffer operations.
    create_buffer:                proc(
        device: Device,
        descriptor: Buffer_Descriptor_Impl,
        loc: runtime.Source_Code_Location,
    ) -> Buffer,
    // Destroys a buffer in the backend.
    buffer_destroy:               proc(buffer: Buffer, loc: runtime.Source_Code_Location),
    // Flushes pending mapped writes for a buffer range.
    buffer_flush_mapped_ranges:   proc(
        buffer: Buffer,
        offset: uint,
        size: uint,
        loc: runtime.Source_Code_Location,
    ),
    // Returns a read-only pointer into a mapped buffer range.
    buffer_get_const_mapped_range: proc(
        buffer: Buffer,
        offset: uint,
        size: uint,
        loc: runtime.Source_Code_Location,
    ) -> rawptr,
    // Returns a writable pointer into a mapped buffer range.
    buffer_get_mapped_range:      proc(
        buffer: Buffer,
        offset: uint,
        size: uint,
        loc: runtime.Source_Code_Location,
    ) -> rawptr,
    // Returns the buffer's current map state.
    buffer_get_map_state: proc(
        buffer: Buffer,
        loc: runtime.Source_Code_Location,
    ) -> Buffer_Map_State,
    // Returns the buffer size in bytes.
    buffer_get_size:              proc(buffer: Buffer, loc: runtime.Source_Code_Location) -> u64,
    // Returns the buffer's public usage flags.
    buffer_get_usage: proc(
        buffer: Buffer,
        loc: runtime.Source_Code_Location,
    ) -> Buffer_Usages,
    // Starts an asynchronous buffer map.
    buffer_map_async:             proc(
        buffer: Buffer,
        mode: Map_Mode,
        offset: uint,
        size: uint,
        callback_info: Buffer_Map_Callback_Info,
        loc: runtime.Source_Code_Location,
    ) -> Future,
    // Maps a buffer range synchronously.
    buffer_map_sync:              proc(
        buffer: Buffer,
        mode: Map_Mode,
        offset: uint,
        size: uint,
        loc: runtime.Source_Code_Location,
    ) -> rawptr,
    // Copies bytes out of a mapped buffer range.
    buffer_read_mapped_range:     proc(
        buffer: Buffer,
        offset: uint,
        data: rawptr,
        size: uint,
        loc: runtime.Source_Code_Location,
    ) -> Status,
    // Unmaps the buffer.
    buffer_unmap:                 proc(buffer: Buffer, loc: runtime.Source_Code_Location),
    // Copies bytes into a mapped buffer range.
    buffer_write_mapped_range:    proc(
        buffer: Buffer,
        offset: uint,
        data: rawptr,
        size: uint,
        loc: runtime.Source_Code_Location,
    ) -> Status,
    // Reads the object's debug label.
    buffer_get_label:             proc(buffer: Buffer, loc: runtime.Source_Code_Location) -> string,
    // Writes the object's debug label.
    buffer_set_label: proc(
        buffer: Buffer,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    buffer_add_ref:               proc(buffer: Buffer, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    buffer_release:               proc(buffer: Buffer, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    buffer_get_internal_impl:     proc "contextless" (
        buffer: Buffer,
        loc: runtime.Source_Code_Location,
    ) -> ^_Buffer_Impl,
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    buffer_get_internal_impl_if_valid: proc "contextless" (
        buffer: Buffer,
        loc: runtime.Source_Code_Location,
    ) -> ^_Buffer_Impl,
    // Raw backend primitive that zeroes a buffer allocation range.
    buffer_zero_initialization: proc(
        buffer: Buffer,
        offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ) -> bool,
    // Optional backend hook that zeros an initialization padding tail.
    buffer_clear_initialization_range: proc(
        buffer: Buffer,
        offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ),

    // Texture operations.
    create_texture:                       proc(
        device: Device,
        descriptor: _Texture_Descriptor_Impl,
        loc: runtime.Source_Code_Location,
    ) -> Texture,
    // Returns the native Metal texture pointer when backed by Metal.
    texture_get_native_metal_texture: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> rawptr,
    // Creates a texture view in the backend.
    texture_create_view:                  proc(
        texture: Texture,
        descriptor: _Texture_View_Descriptor_Impl,
        loc: runtime.Source_Code_Location,
    ) -> Texture_View,
    // Destroys a texture in the backend.
    texture_destroy:                      proc(texture: Texture, loc: runtime.Source_Code_Location),
    // Reads depth or array layers of the texture.
    texture_get_depth_or_array_layers: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> u32,
    // Reads descriptor of the texture.
    texture_get_descriptor:               proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> Texture_Descriptor,
    // Reads dimension of the texture.
    texture_get_dimension: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> Texture_Dimension,
    // Reads format of the texture.
    texture_get_format: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> Texture_Format,
    // Reads height of the texture.
    texture_get_height: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> u32,
    // Reads mip level count of the texture.
    texture_get_mip_level_count: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> u32,
    // Reads sample count of the texture.
    texture_get_sample_count: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> u32,
    // Reads size of the texture.
    texture_get_size: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> Extent_3D,
    // Reads texture binding view dimension of the texture.
    texture_get_texture_binding_view_dimension: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> Texture_View_Dimension,
    // Reads usage of the texture.
    texture_get_usage: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> Texture_Usages,
    // Reads width of the texture.
    texture_get_width: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> u32,
    // Reads the object's debug label.
    texture_get_label: proc(
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    texture_set_label: proc(
        texture: Texture,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    texture_add_ref:                      proc(texture: Texture, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    texture_release:                      proc(texture: Texture, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    texture_get_internal_impl:            proc "contextless" (
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> ^_Texture_Impl,
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    texture_get_internal_impl_if_valid:   proc "contextless" (
        texture: Texture,
        loc: runtime.Source_Code_Location,
    ) -> ^_Texture_Impl,

    // Texture_View operations.
    texture_view_get_texture:         proc(
        texture_view: Texture_View,
        loc: runtime.Source_Code_Location,
    ) -> Texture,
    // Reads the object's debug label.
    texture_view_get_label:           proc(
        texture_view: Texture_View,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    texture_view_set_label:           proc(
        texture_view: Texture_View,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    texture_view_add_ref: proc(
        texture_view: Texture_View,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    texture_view_release: proc(
        texture_view: Texture_View,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    texture_view_get_internal_impl:   proc "contextless" (
        texture_view: Texture_View,
        loc: runtime.Source_Code_Location,
    ) -> ^_Texture_View_Impl,
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    texture_view_get_internal_impl_if_valid: proc "contextless" (
        texture_view: Texture_View,
        loc: runtime.Source_Code_Location,
    ) -> ^_Texture_View_Impl,

    // Query_Set operations.
    create_query_set:              proc(
        device: Device,
        descriptor: Query_Set_Descriptor,
        resolved: _Query_Set_Descriptor_Impl,
        loc: runtime.Source_Code_Location,
    ) -> Query_Set,
    // Destroys a query set in the backend.
    query_set_destroy:             proc(query_set: Query_Set, loc: runtime.Source_Code_Location),
    // Reads count of the query set.
    query_set_get_count: proc(
        query_set: Query_Set,
        loc: runtime.Source_Code_Location,
    ) -> u32,
    // Reads type of the query set.
    query_set_get_type: proc(
        query_set: Query_Set,
        loc: runtime.Source_Code_Location,
    ) -> Query_Type,
    // Reads the object's debug label.
    query_set_get_label: proc(
        query_set: Query_Set,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    query_set_set_label: proc(
        query_set: Query_Set,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    query_set_add_ref:             proc(query_set: Query_Set, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    query_set_release:             proc(query_set: Query_Set, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    query_set_get_internal_impl:   proc "contextless" (
        query_set: Query_Set,
        loc: runtime.Source_Code_Location,
    ) -> ^_Query_Set_Impl,
    /*
    Returns shared query-set metadata when the handle is live, or `nil` for a
    stale, destroyed or released handle.
    */
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    query_set_get_internal_impl_if_valid: proc "contextless" (
        query_set: Query_Set,
        loc: runtime.Source_Code_Location,
    ) -> ^_Query_Set_Impl,

    // Sampler operations.
    create_sampler:                proc(
        device: Device,
        descriptor: Sampler_Descriptor,
        resolved: _Sampler_Descriptor_Impl,
        loc: runtime.Source_Code_Location,
    ) -> Sampler,
    // Reads the object's debug label.
    sampler_get_label: proc(
        sampler: Sampler,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    sampler_set_label: proc(
        sampler: Sampler,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    sampler_add_ref:               proc(sampler: Sampler, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    sampler_release:               proc(sampler: Sampler, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    sampler_get_internal_impl:     proc "contextless" (
        sampler: Sampler,
        loc: runtime.Source_Code_Location,
    ) -> ^_Sampler_Impl,
    /*
    Returns shared sampler metadata when the handle is live, or `nil` for a
    stale, foreign or released handle.
    */
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    sampler_get_internal_impl_if_valid: proc "contextless" (
        sampler: Sampler,
        loc: runtime.Source_Code_Location,
    ) -> ^_Sampler_Impl,

    // Shader_Module operations.
    create_shader_module:         proc(
        device: Device,
        descriptor: Shader_Module_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Shader_Module,
    // Creates a shader module from SPIR-V code.
    create_shader_module_spirv:   proc(
        device: Device,
        descriptor: Shader_Module_Descriptor_SpirV,
        loc: runtime.Source_Code_Location,
    ) -> Shader_Module,
    // Creates a shader module with caller-guaranteed validation.
    create_shader_module_trusted: proc(
        device: Device,
        descriptor: Shader_Module_Descriptor,
        runtime_checks: Shader_Runtime_Checks,
        loc: runtime.Source_Code_Location,
    ) -> Shader_Module,
    // Requests asynchronous compilation information.
    shader_module_get_compilation_info: proc(
        shader_module: Shader_Module,
        callback_info: Compilation_Info_Callback_Info,
        loc: runtime.Source_Code_Location,
    ) -> Future,
    // Reads the object's debug label.
    shader_module_get_label: proc(
        shader_module: Shader_Module,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    shader_module_set_label: proc(
        shader_module: Shader_Module,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    shader_module_add_ref: proc(
        shader_module: Shader_Module,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    shader_module_release: proc(
        shader_module: Shader_Module,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    shader_module_get_internal_impl: proc "contextless" (
        shader_module: Shader_Module,
        loc: runtime.Source_Code_Location,
    ) -> ^_Shader_Module_Impl,
    // Copies the reflected stage interface of one entry point for validation.
    shader_module_get_entry_point_io: proc(
        shader_module: Shader_Module,
        stage: Shader_Stage,
        entry_point: string,
        inputs: ^[dynamic]Shader_Io_Var,
        outputs: ^[dynamic]Shader_Io_Var,
        allocator: runtime.Allocator,
        loc: runtime.Source_Code_Location,
    ) -> Shader_Io_Query_Result,
    // Returns the number of bind group slots used by an entry point, counting
    // up to the highest used group index, or `false` when reflection is
    // unavailable.
    shader_module_get_bind_group_count: proc(
        shader_module: Shader_Module,
        stage: Shader_Stage,
        entry_point: string,
        loc: runtime.Source_Code_Location,
    ) -> (u32, bool),

    // Pipeline_Layout operations.
    create_pipeline_layout:         proc(
        device: Device,
        descriptor: Pipeline_Layout_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Pipeline_Layout,
    // Reads the object's debug label.
    pipeline_layout_get_label:      proc(
        pipeline_layout: Pipeline_Layout,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    pipeline_layout_set_label:      proc(
        pipeline_layout: Pipeline_Layout,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    pipeline_layout_add_ref:        proc(
        pipeline_layout: Pipeline_Layout,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    pipeline_layout_release:        proc(
        pipeline_layout: Pipeline_Layout,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    pipeline_layout_get_internal_impl: proc "contextless" (
        pipeline_layout: Pipeline_Layout,
        loc: runtime.Source_Code_Location,
    ) -> ^_Pipeline_Layout_Impl,

    // Compute_Pipeline operations.
    create_compute_pipeline:       proc(
        device: Device,
        descriptor: Compute_Pipeline_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Compute_Pipeline,
    // Creates a compute pipeline asynchronously.
    create_compute_pipeline_async: proc(
        device: Device,
        descriptor: Compute_Pipeline_Descriptor,
        callback_info: Create_Compute_Pipeline_Async_Callback_Info,
        loc: runtime.Source_Code_Location,
    ) -> Future,
    // Reads bind group layout of the compute pipeline.
    compute_pipeline_get_bind_group_layout: proc(
        compute_pipeline: Compute_Pipeline,
        group_index: u32,
        loc: runtime.Source_Code_Location,
    ) -> Bind_Group_Layout,
    // Reads the object's debug label.
    compute_pipeline_get_label:    proc(
        compute_pipeline: Compute_Pipeline,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    compute_pipeline_set_label:    proc(
        compute_pipeline: Compute_Pipeline,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    compute_pipeline_add_ref:      proc(
        compute_pipeline: Compute_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    compute_pipeline_release:      proc(
        compute_pipeline: Compute_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    compute_pipeline_get_internal_impl: proc "contextless" (
        compute_pipeline: Compute_Pipeline,
        loc: runtime.Source_Code_Location,
    ) -> ^_Compute_Pipeline_Impl,

    // Render_Pipeline operations.
    create_render_pipeline:       proc(
        device: Device,
        descriptor: Render_Pipeline_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Render_Pipeline,
    // Creates a render pipeline asynchronously.
    create_render_pipeline_async: proc(
        device: Device,
        descriptor: Render_Pipeline_Descriptor,
        callback_info: Create_Render_Pipeline_Async_Callback_Info,
        loc: runtime.Source_Code_Location,
    ) -> Future,
    // Reads bind group layout of the render pipeline.
    render_pipeline_get_bind_group_layout: proc(
        render_pipeline: Render_Pipeline,
        group_index: u32,
        loc: runtime.Source_Code_Location,
    ) -> Bind_Group_Layout,
    // Reads the object's debug label.
    render_pipeline_get_label:     proc(
        render_pipeline: Render_Pipeline,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    render_pipeline_set_label:     proc(
        render_pipeline: Render_Pipeline,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    render_pipeline_add_ref:       proc(
        render_pipeline: Render_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    render_pipeline_release:       proc(
        render_pipeline: Render_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    render_pipeline_get_internal_impl: proc "contextless" (
        render_pipeline: Render_Pipeline,
        loc: runtime.Source_Code_Location,
    ) -> ^_Render_Pipeline_Impl,

    // Ray_Tracing_Pipeline operations.
    create_ray_tracing_pipeline:  proc(
        device: Device,
        descriptor: Ray_Tracing_Pipeline_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Ray_Tracing_Pipeline,
    // Reads bind group layout of the ray tracing pipeline.
    ray_tracing_pipeline_get_bind_group_layout: proc(
        ray_tracing_pipeline: Ray_Tracing_Pipeline,
        group_index: u32,
        loc: runtime.Source_Code_Location,
    ) -> Bind_Group_Layout,
    // Reads the object's debug label.
    ray_tracing_pipeline_get_label: proc(
        ray_tracing_pipeline: Ray_Tracing_Pipeline,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    ray_tracing_pipeline_set_label: proc(
        ray_tracing_pipeline: Ray_Tracing_Pipeline,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    ray_tracing_pipeline_add_ref:  proc(
        ray_tracing_pipeline: Ray_Tracing_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    ray_tracing_pipeline_release:  proc(
        ray_tracing_pipeline: Ray_Tracing_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    ray_tracing_pipeline_get_internal_impl: proc "contextless" (
        ray_tracing_pipeline: Ray_Tracing_Pipeline,
        loc: runtime.Source_Code_Location,
    ) -> ^_Ray_Tracing_Pipeline_Impl,

    // Bind_Group_Layout operations.
    create_bind_group_layout: proc(
        device: Device,
        descriptor: Bind_Group_Layout_Descriptor,
        entries: []Bind_Group_Layout_Entry,
        loc: runtime.Source_Code_Location,
    ) -> Bind_Group_Layout,
    // Reads the object's debug label.
    bind_group_layout_get_label: proc(
        bind_group_layout: Bind_Group_Layout,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    bind_group_layout_set_label: proc(
        bind_group_layout: Bind_Group_Layout,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    bind_group_layout_add_ref: proc(
        bind_group_layout: Bind_Group_Layout,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    bind_group_layout_release: proc(
        bind_group_layout: Bind_Group_Layout,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    bind_group_layout_get_impl: proc "contextless" (
        bind_group_layout: Bind_Group_Layout,
        loc: runtime.Source_Code_Location,
    ) -> ^_Bind_Group_Layout_Impl,

    // Bind_Group operations.
    create_bind_group: proc(
        device: Device,
        descriptor: Bind_Group_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Bind_Group,
    // Reads the object's debug label.
    bind_group_get_label: proc(bind_group: Bind_Group, loc: runtime.Source_Code_Location) -> string,
    // Writes the object's debug label.
    bind_group_set_label: proc(
        bind_group: Bind_Group,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    bind_group_add_ref: proc(bind_group: Bind_Group, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    bind_group_release: proc(bind_group: Bind_Group, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    bind_group_get_internal_impl: proc "contextless" (
        bind_group: Bind_Group,
        loc: runtime.Source_Code_Location,
    ) -> ^_Bind_Group_Impl,

    // Command_Buffer operations.
    command_buffer_get_label: proc(
        command_buffer: Command_Buffer,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    command_buffer_set_label: proc(
        command_buffer: Command_Buffer,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    command_buffer_add_ref: proc(command_buffer: Command_Buffer, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    command_buffer_release: proc(command_buffer: Command_Buffer, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    command_buffer_get_impl: proc "contextless" (
        command_buffer: Command_Buffer,
        loc: runtime.Source_Code_Location,
    ) -> ^_Command_Buffer_Impl,
    // Returns the arena allocator owning the object's transient state.
    command_buffer_arena_allocator: proc(
        command_buffer: Command_Buffer,
        loc: runtime.Source_Code_Location,
    ) -> runtime.Allocator,

    // Command_Encoder operations.
    create_command_encoder: proc(
        device: Device,
        descriptor: Command_Encoder_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Command_Encoder,
    // Backend entry for `command_encoder_clear_texture`.
    command_encoder_clear_texture: proc(
        command_encoder: Command_Encoder,
        texture: Texture,
        range: Image_Subresource_Range,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_begin_compute_pass`.
    command_encoder_begin_compute_pass: proc(
        command_encoder: Command_Encoder,
        descriptor: Compute_Pass_Descriptor,
        resolved: _Compute_Pass_Descriptor_Impl,
        loc: runtime.Source_Code_Location,
    ) -> Compute_Pass,
    // Backend entry for `command_encoder_begin_render_pass`.
    command_encoder_begin_render_pass: proc(
        command_encoder: Command_Encoder,
        descriptor: Render_Pass_Descriptor,
        resolved: _Render_Pass_Query_Validation,
        loc: runtime.Source_Code_Location,
    ) -> Render_Pass,
    // Backend entry for `command_encoder_clear_buffer`.
    command_encoder_clear_buffer: proc(
        command_encoder: Command_Encoder,
        buffer: Buffer,
        offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_copy_buffer_to_buffer`.
    command_encoder_copy_buffer_to_buffer: proc(
        command_encoder: Command_Encoder,
        source: Buffer,
        source_offset: u64,
        destination: Buffer,
        destination_offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_copy_buffer_to_texture`.
    command_encoder_copy_buffer_to_texture: proc(
        command_encoder: Command_Encoder,
        source: Texel_Copy_Buffer_Info,
        destination: Texel_Copy_Texture_Info,
        copy_size: Extent_3D,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_copy_texture_to_buffer`.
    command_encoder_copy_texture_to_buffer: proc(
        command_encoder: Command_Encoder,
        source: Texel_Copy_Texture_Info,
        destination: Texel_Copy_Buffer_Info,
        copy_size: Extent_3D,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_copy_texture_to_texture`.
    command_encoder_copy_texture_to_texture: proc(
        command_encoder: Command_Encoder,
        source: Texel_Copy_Texture_Info,
        destination: Texel_Copy_Texture_Info,
        copy_size: Extent_3D,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_build_acceleration_structures`.
    command_encoder_build_acceleration_structures: proc(
        command_encoder: Command_Encoder,
        blas_builds: []Blas_Build_Entry,
        tlas_builds: []Tlas_Build_Entry,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_update_acceleration_structures`.
    command_encoder_update_acceleration_structures: proc(
        command_encoder: Command_Encoder,
        blas_updates: []Blas_Build_Entry,
        tlas_updates: []Tlas_Build_Entry,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_copy_acceleration_structure`.
    command_encoder_copy_acceleration_structure: proc(
        command_encoder: Command_Encoder,
        source: Acceleration_Structure,
        destination: Acceleration_Structure,
        mode: Acceleration_Structure_Copy_Mode,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_write_acceleration_structure_properties`.
    command_encoder_write_acceleration_structure_properties: proc(
        command_encoder: Command_Encoder,
        query_set: Query_Set,
        first_query: u32,
        structures: []Acceleration_Structure,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_finish`.
    command_encoder_finish: proc(
        command_encoder: Command_Encoder,
        descriptor: Command_Buffer_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Command_Buffer,
    // Backend entry for `command_encoder_insert_debug_marker`.
    command_encoder_insert_debug_marker: proc(
        command_encoder: Command_Encoder,
        marker_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_pop_debug_group`.
    command_encoder_pop_debug_group: proc(
        command_encoder: Command_Encoder,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_push_debug_group`.
    command_encoder_push_debug_group: proc(
        command_encoder: Command_Encoder,
        group_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_resolve_query_set`.
    command_encoder_resolve_query_set: proc(
        command_encoder: Command_Encoder,
        query_set: Query_Set,
        first_query: u32,
        query_count: u32,
        destination: Buffer,
        destination_offset: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_write_timestamp`.
    command_encoder_write_timestamp: proc(
        command_encoder: Command_Encoder,
        query_set: Query_Set,
        query_index: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Reads the object's debug label.
    command_encoder_get_label: proc(
        command_encoder: Command_Encoder,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    command_encoder_set_label: proc(
        command_encoder: Command_Encoder,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    command_encoder_add_ref: proc(
        command_encoder: Command_Encoder,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    command_encoder_release: proc(
        command_encoder: Command_Encoder,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    command_encoder_get_internal_impl: proc "contextless" (
        command_encoder: Command_Encoder,
        loc: runtime.Source_Code_Location,
    ) -> ^_Command_Encoder_Impl,
    // Returns the arena allocator owning the object's transient state.
    command_encoder_arena_allocator: proc(
        command_encoder: Command_Encoder,
        loc: runtime.Source_Code_Location,
    ) -> runtime.Allocator,
    // Backend entry for `command_encoder_transition_buffers`.
    command_encoder_transition_buffers: proc(
        command_encoder: Command_Encoder,
        barriers: []Buffer_State_Transition,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `command_encoder_clear_buffer_internal`.
    command_encoder_clear_buffer_internal: proc(
        command_encoder: Command_Encoder,
        buffer: Buffer,
        offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ),

    // Compute_Pass operations.
    compute_pass_begin_pipeline_statistics_query: proc(
        compute_pass: Compute_Pass,
        query_set: Query_Set,
        query_index: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_end_pipeline_statistics_query`.
    compute_pass_end_pipeline_statistics_query: proc(
        compute_pass: Compute_Pass,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_write_timestamp`.
    compute_pass_write_timestamp: proc(
        compute_pass: Compute_Pass,
        query_set: Query_Set,
        query_index: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_dispatch_workgroups`.
    compute_pass_dispatch_workgroups: proc(
        compute_pass: Compute_Pass,
        workgroup_count_x: u32,
        workgroup_count_y: u32,
        workgroup_count_z: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_dispatch_workgroups_indirect`.
    compute_pass_dispatch_workgroups_indirect: proc(
        compute_pass: Compute_Pass,
        indirect_buffer: Buffer,
        indirect_offset: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_end`.
    compute_pass_end: proc(compute_pass: Compute_Pass, loc: runtime.Source_Code_Location),
    // Backend entry for `compute_pass_insert_debug_marker`.
    compute_pass_insert_debug_marker: proc(
        compute_pass: Compute_Pass,
        marker_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_pop_debug_group`.
    compute_pass_pop_debug_group: proc(
        compute_pass: Compute_Pass,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_push_debug_group`.
    compute_pass_push_debug_group: proc(
        compute_pass: Compute_Pass,
        group_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_set_bind_group`.
    compute_pass_set_bind_group: proc(
        compute_pass: Compute_Pass,
        group_index: u32,
        group: Bind_Group,
        dynamic_offsets: []u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_set_immediates`.
    compute_pass_set_immediates: proc(
        compute_pass: Compute_Pass,
        offset: u32,
        data: rawptr,
        size: uint,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `compute_pass_set_pipeline`.
    compute_pass_set_pipeline: proc(
        compute_pass: Compute_Pass,
        pipeline: Compute_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Reads the object's debug label.
    compute_pass_get_label: proc(
        compute_pass: Compute_Pass,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    compute_pass_set_label: proc(
        compute_pass: Compute_Pass,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    compute_pass_add_ref: proc(compute_pass: Compute_Pass, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    compute_pass_release: proc(compute_pass: Compute_Pass, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    compute_pass_get_internal_impl: proc "contextless" (
        compute_pass: Compute_Pass,
        loc: runtime.Source_Code_Location,
    ) -> ^_Compute_Pass_Impl,

    // Render_Pass operations.
    render_pass_multi_draw_indirect: proc(
        encoder: Render_Pass,
        buffer: Buffer,
        offset: u64,
        count: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_multi_draw_indexed_indirect`.
    render_pass_multi_draw_indexed_indirect: proc(
        encoder: Render_Pass,
        buffer: Buffer,
        offset: u64,
        count: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_multi_draw_indirect_count`.
    render_pass_multi_draw_indirect_count: proc(
        encoder: Render_Pass,
        buffer: Buffer,
        offset: u64,
        count_buffer: Buffer,
        count_buffer_offset: u64,
        max_count: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_multi_draw_indexed_indirect_count`.
    render_pass_multi_draw_indexed_indirect_count: proc(
        encoder: Render_Pass,
        buffer: Buffer,
        offset: u64,
        count_buffer: Buffer,
        count_buffer_offset: u64,
        max_count: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_begin_pipeline_statistics_query`.
    render_pass_begin_pipeline_statistics_query: proc(
        render_pass: Render_Pass,
        query_set: Query_Set,
        query_index: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_end_pipeline_statistics_query`.
    render_pass_end_pipeline_statistics_query: proc(
        render_pass: Render_Pass,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_write_timestamp`.
    render_pass_write_timestamp: proc(
        render_pass: Render_Pass,
        query_set: Query_Set,
        query_index: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_begin_occlusion_query`.
    render_pass_begin_occlusion_query: proc(
        render_pass: Render_Pass,
        query_index: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_draw`.
    render_pass_draw: proc(
        render_pass: Render_Pass,
        vertex_count: u32,
        instance_count: u32,
        first_vertex: u32,
        first_instance: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_draw_indexed`.
    render_pass_draw_indexed: proc(
        render_pass: Render_Pass,
        index_count: u32,
        instance_count: u32,
        first_index: u32,
        base_vertex: i32,
        first_instance: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_draw_indexed_indirect`.
    render_pass_draw_indexed_indirect: proc(
        render_pass: Render_Pass,
        indirect_buffer: Buffer,
        indirect_offset: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_draw_indirect`.
    render_pass_draw_indirect: proc(
        render_pass: Render_Pass,
        indirect_buffer: Buffer,
        indirect_offset: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_draw_mesh_tasks`.
    render_pass_draw_mesh_tasks: proc(
        render_pass: Render_Pass,
        group_count_x: u32,
        group_count_y: u32,
        group_count_z: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_draw_mesh_tasks_indirect`.
    render_pass_draw_mesh_tasks_indirect: proc(
        render_pass: Render_Pass,
        indirect_buffer: Buffer,
        indirect_offset: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_end`.
    render_pass_end: proc(render_pass: Render_Pass, loc: runtime.Source_Code_Location),
    // Backend entry for `render_pass_end_occlusion_query`.
    render_pass_end_occlusion_query: proc(
        render_pass: Render_Pass,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_execute_bundles`.
    render_pass_execute_bundles: proc(
        render_pass: Render_Pass,
        bundles: []Render_Bundle,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_insert_debug_marker`.
    render_pass_insert_debug_marker: proc(
        render_pass: Render_Pass,
        marker_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_pop_debug_group`.
    render_pass_pop_debug_group: proc(render_pass: Render_Pass, loc: runtime.Source_Code_Location),
    // Backend entry for `render_pass_push_debug_group`.
    render_pass_push_debug_group: proc(
        render_pass: Render_Pass,
        group_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_bind_group`.
    render_pass_set_bind_group: proc(
        render_pass: Render_Pass,
        group_index: u32,
        group: Bind_Group,
        dynamic_offsets: []u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_blend_constant`.
    render_pass_set_blend_constant: proc(
        render_pass: Render_Pass,
        color: Color,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_immediates`.
    render_pass_set_immediates: proc(
        render_pass: Render_Pass,
        offset: u32,
        data: rawptr,
        size: uint,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_index_buffer`.
    render_pass_set_index_buffer: proc(
        render_pass: Render_Pass,
        buffer: Buffer,
        format: Index_Format,
        offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_pipeline`.
    render_pass_set_pipeline: proc(
        render_pass: Render_Pass,
        pipeline: Render_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_scissor_rect`.
    render_pass_set_scissor_rect: proc(
        render_pass: Render_Pass,
        x: u32,
        y: u32,
        width: u32,
        height: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_stencil_reference`.
    render_pass_set_stencil_reference: proc(
        render_pass: Render_Pass,
        reference: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_vertex_buffer`.
    render_pass_set_vertex_buffer: proc(
        render_pass: Render_Pass,
        slot: u32,
        buffer: Buffer,
        offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_pass_set_viewport`.
    render_pass_set_viewport: proc(
        render_pass: Render_Pass,
        x: f32,
        y: f32,
        width: f32,
        height: f32,
        min_depth: f32,
        max_depth: f32,
        loc: runtime.Source_Code_Location,
    ),
    // Reads the object's debug label.
    render_pass_get_label: proc(
        render_pass: Render_Pass,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    render_pass_set_label: proc(
        render_pass: Render_Pass,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    render_pass_add_ref: proc(render_pass: Render_Pass, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    render_pass_release: proc(render_pass: Render_Pass, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    render_pass_get_internal_impl: proc "contextless" (
        render_pass: Render_Pass,
        loc: runtime.Source_Code_Location,
    ) -> ^_Render_Pass_Impl,
    /*
    Returns shared render-pass metadata when the handle is live, or `nil` for a
    stale or released handle.
    */
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    render_pass_get_internal_impl_if_valid: proc "contextless" (
        render_pass: Render_Pass,
        loc: runtime.Source_Code_Location,
    ) -> ^_Render_Pass_Impl,

    // Render_Bundle operations.
    create_render_bundle_encoder: proc(
        device: Device,
        descriptor: Render_Bundle_Encoder_Descriptor,
        resolved: _Render_Bundle_Encoder_Descriptor_Impl,
        loc: runtime.Source_Code_Location,
    ) -> Render_Bundle_Encoder,
    // Reads the object's debug label.
    render_bundle_get_label: proc(
        render_bundle: Render_Bundle,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    render_bundle_set_label: proc(
        render_bundle: Render_Bundle,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    render_bundle_add_ref: proc(render_bundle: Render_Bundle, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    render_bundle_release: proc(render_bundle: Render_Bundle, loc: runtime.Source_Code_Location),
    // Returns the shared implementation header for the handle.
    render_bundle_get_internal_impl: proc "contextless" (
        render_bundle: Render_Bundle,
        loc: runtime.Source_Code_Location,
    ) -> ^_Render_Bundle_Impl,
    /*
    Returns shared render-bundle metadata when the handle is live, or `nil` for
    a stale or released handle.
    */
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    render_bundle_get_internal_impl_if_valid: proc "contextless" (
        render_bundle: Render_Bundle,
        loc: runtime.Source_Code_Location,
    ) -> ^_Render_Bundle_Impl,

    // Render_Bundle_Encoder operations.
    render_bundle_encoder_draw: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        vertex_count: u32,
        instance_count: u32,
        first_vertex: u32,
        first_instance: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_draw_indexed`.
    render_bundle_encoder_draw_indexed: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        index_count: u32,
        instance_count: u32,
        first_index: u32,
        base_vertex: i32,
        first_instance: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_draw_indexed_indirect`.
    render_bundle_encoder_draw_indexed_indirect: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        indirect_buffer: Buffer,
        indirect_offset: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_draw_indirect`.
    render_bundle_encoder_draw_indirect: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        indirect_buffer: Buffer,
        indirect_offset: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_finish`.
    render_bundle_encoder_finish: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        descriptor: Render_Bundle_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Render_Bundle,
    // Backend entry for `render_bundle_encoder_insert_debug_marker`.
    render_bundle_encoder_insert_debug_marker: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        marker_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_pop_debug_group`.
    render_bundle_encoder_pop_debug_group: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_push_debug_group`.
    render_bundle_encoder_push_debug_group: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        group_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_set_bind_group`.
    render_bundle_encoder_set_bind_group: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        group_index: u32,
        group: Bind_Group,
        dynamic_offsets: []u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_set_immediates`.
    render_bundle_encoder_set_immediates: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        offset: u32,
        data: rawptr,
        size: uint,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_set_index_buffer`.
    render_bundle_encoder_set_index_buffer: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        buffer: Buffer,
        format: Index_Format,
        offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_set_pipeline`.
    render_bundle_encoder_set_pipeline: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        pipeline: Render_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `render_bundle_encoder_set_vertex_buffer`.
    render_bundle_encoder_set_vertex_buffer: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        slot: u32,
        buffer: Buffer,
        offset: u64,
        size: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Reads the object's debug label.
    render_bundle_encoder_get_label: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    render_bundle_encoder_set_label: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    render_bundle_encoder_add_ref: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    render_bundle_encoder_release: proc(
        render_bundle_encoder: Render_Bundle_Encoder,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    render_bundle_encoder_get_internal_impl: proc "contextless" (
        render_bundle_encoder: Render_Bundle_Encoder,
        loc: runtime.Source_Code_Location,
    ) -> ^_Render_Bundle_Encoder_Impl,

    // Blas operations.
    create_blas: proc(
        device: Device,
        descriptor: Blas_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Blas,
    // Creates a copied bottom-level acceleration structure.
    create_blas_copy: proc(
        device: Device,
        source: Blas,
        descriptor: Blas_Copy_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Blas,
    // Reads storage size of the blas.
    blas_get_storage_size: proc(blas: Blas, loc: runtime.Source_Code_Location) -> u64,
    // Reads the object's debug label.
    blas_get_label: proc(blas: Blas, loc: runtime.Source_Code_Location) -> string,
    // Writes the object's debug label.
    blas_set_label: proc(blas: Blas, label: string, loc: runtime.Source_Code_Location),
    // Increments the object's backend reference count.
    blas_add_ref: proc(blas: Blas, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    blas_release: proc(blas: Blas, loc: runtime.Source_Code_Location),

    // Tlas operations.
    create_tlas: proc(
        device: Device,
        descriptor: Tlas_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Tlas,
    // Creates a copied top-level acceleration structure.
    create_tlas_copy: proc(
        device: Device,
        source: Tlas,
        descriptor: Tlas_Copy_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Tlas,
    // Reads storage size of the tlas.
    tlas_get_storage_size: proc(tlas: Tlas, loc: runtime.Source_Code_Location) -> u64,
    // Reads the object's debug label.
    tlas_get_label: proc(tlas: Tlas, loc: runtime.Source_Code_Location) -> string,
    // Writes the object's debug label.
    tlas_set_label: proc(tlas: Tlas, label: string, loc: runtime.Source_Code_Location),
    // Increments the object's backend reference count.
    tlas_add_ref: proc(tlas: Tlas, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the object.
    tlas_release: proc(tlas: Tlas, loc: runtime.Source_Code_Location),
    /*
    Returns shared TLAS metadata when the handle is live, or `nil` for a stale,
    foreign or released handle.
    */
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    tlas_get_internal_impl_if_valid: proc "contextless" (
        tlas: Tlas,
        loc: runtime.Source_Code_Location,
    ) -> ^_Tlas_Impl,

    // Ray_Tracing_Pass operations.
    command_encoder_begin_ray_tracing_pass: proc(
        command_encoder: Command_Encoder,
        descriptor: Ray_Tracing_Pass_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> Ray_Tracing_Pass,
    // Backend entry for `ray_tracing_pass_set_pipeline`.
    ray_tracing_pass_set_pipeline: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        pipeline: Ray_Tracing_Pipeline,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `ray_tracing_pass_set_bind_group`.
    ray_tracing_pass_set_bind_group: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        group_index: u32,
        group: Bind_Group,
        dynamic_offsets: []u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `ray_tracing_pass_set_immediates`.
    ray_tracing_pass_set_immediates: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        offset: u32,
        data: rawptr,
        size: uint,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `ray_tracing_pass_trace_rays`.
    ray_tracing_pass_trace_rays: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        count_x: u32,
        count_y: u32,
        count_z: u32,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `ray_tracing_pass_trace_rays_indirect`.
    ray_tracing_pass_trace_rays_indirect: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        indirect_buffer: Buffer,
        indirect_offset: u64,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `ray_tracing_pass_end`.
    ray_tracing_pass_end: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `ray_tracing_pass_insert_debug_marker`.
    ray_tracing_pass_insert_debug_marker: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        marker_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `ray_tracing_pass_push_debug_group`.
    ray_tracing_pass_push_debug_group: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        group_label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Backend entry for `ray_tracing_pass_pop_debug_group`.
    ray_tracing_pass_pop_debug_group: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        loc: runtime.Source_Code_Location,
    ),
    // Reads the object's debug label.
    ray_tracing_pass_get_label: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        loc: runtime.Source_Code_Location,
    ) -> string,
    // Writes the object's debug label.
    ray_tracing_pass_set_label: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    ray_tracing_pass_add_ref: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    ray_tracing_pass_release: proc(
        ray_tracing_pass: Ray_Tracing_Pass,
        loc: runtime.Source_Code_Location,
    ),
    // Returns the shared implementation header for the handle.
    ray_tracing_pass_get_internal_impl: proc "contextless" (
        ray_tracing_pass: Ray_Tracing_Pass,
        loc: runtime.Source_Code_Location,
    ) -> ^_Ray_Tracing_Pass_Impl,

    // External_Texture operations.
    create_external_texture: proc(
        device: Device,
        descriptor: External_Texture_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> External_Texture,
    // Writes the object's debug label.
    external_texture_set_label: proc(
        external_texture: External_Texture,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the object's backend reference count.
    external_texture_add_ref: proc(
        external_texture: External_Texture,
        loc: runtime.Source_Code_Location,
    ),
    // Drops one backend reference from the object.
    external_texture_release: proc(
        external_texture: External_Texture,
        loc: runtime.Source_Code_Location,
    ),
    /*
    Returns shared external-texture metadata when the handle is live, or `nil`
    for a stale, foreign or released handle.
    */
    // Returns the shared implementation header when the handle is live, otherwise `nil`.
    external_texture_get_internal_impl_if_valid: proc "contextless" (
        external_texture: External_Texture,
        loc: runtime.Source_Code_Location,
    ) -> ^_External_Texture_Impl,
}

/*
Native queue operations used by the centralized API.

Queues resolve their backend through `queue.device`; this works for backends
with a `_Queue_Impl` wrapper and for WebGPU's packed queue handle.
*/
Backend_Queue_Api :: struct {
    // Submits command buffers and returns the submission index.
    submit_for_index:               proc(
        queue: Queue,
        commands: []Command_Buffer,
        loc: runtime.Source_Code_Location,
    ) -> Submission_Index,
    // Returns the timestamp tick period for the queue.
    get_timestamp_period:           proc(queue: Queue, loc: runtime.Source_Code_Location) -> f32,
    // Returns the native Metal command queue when backed by Metal.
    get_native_metal_command_queue: proc(queue: Queue, loc: runtime.Source_Code_Location) -> rawptr,
    // Registers a callback for the submitted work future.
    on_submitted_work_done:         proc(
        queue: Queue,
        callback_info: Queue_Work_Done_Callback_Info,
        loc: runtime.Source_Code_Location,
    ) -> Future,
    // Submits command buffers to the queue.
    submit:                         proc(
        queue: Queue,
        commands: []Command_Buffer,
        loc: runtime.Source_Code_Location,
    ),
    // Writes raw bytes into a buffer through the queue.
    write_buffer_raw:               proc(
        queue: Queue,
        buffer: Buffer,
        offset: u64,
        data: rawptr,
        size: uint,
        loc: runtime.Source_Code_Location,
    ),
    // Uploads data into a texture through the queue.
    write_texture:                  proc(
        queue: Queue,
        destination: Texel_Copy_Texture_Info,
        data: []u8,
        data_layout: Texel_Copy_Buffer_Layout,
        write_size: Extent_3D,
        loc: runtime.Source_Code_Location,
    ),
    // Reads the object's debug label.
    get_label:                      proc(queue: Queue, loc: runtime.Source_Code_Location) -> string,
    // Writes the object's debug label.
    set_label: proc(
        queue: Queue,
        label: string,
        loc: runtime.Source_Code_Location,
    ),
    // Increments the owning object's backend reference count.
    add_ref:                        proc(queue: Queue, loc: runtime.Source_Code_Location),
    // Drops one backend reference from the owning object.
    release:                        proc(queue: Queue, loc: runtime.Source_Code_Location),
}

/*
Entry table of one backend.

Each backend instance entry embeds this table, and every adapter and device
created by that backend carries a pointer to the entry's table on its shared
implementation header, so converted procedures reach the owning backend
without global pointers. The role tables are grouped by object lifecycle.
*/
Backend_Api :: struct {
    // Backend that owns this table.
    backend:  Backend_Type,
    // Instance operations.
    instance: Backend_Instance_Api,
    // Adapter operations.
    adapter:  Backend_Adapter_Api,
    // Surface operations.
    surface:  Backend_Surface_Api,
    // Native device operations.
    device:   Backend_Device_Api,
    // Native queue operations.
    queue:    Backend_Queue_Api,
}

/*
Common dispatch header embedded at offset zero of every core object header.

The domain headers (`_Instance_Impl`, `_Adapter_Impl`, `_Device_Impl`,
`_Surface_Impl`) embed this header with `using`, so `impl.api` resolves to the
owning backend table and backend implementations can form nested subtype chains
through their domain header.
*/
_Object_Impl :: struct {
    // Backend dispatch table for the owning object.
    api: ^Backend_Api,
}

/*
Static registration record for one compiled backend.

The native build keeps one entry per backend in priority order; the core uses
it to initialize requested backends, aggregate handle-less feature queries and
choose the primary backend. The JS build keeps one entry per single-active
backend for the same metadata.
*/
Backend_Entry :: struct {
    // Backend tag represented by this entry.
    backend:         Backend_Type,
    // Entry table for this backend's operations, embedded by value so the
    // descriptor can live in read-only storage.
    api:             Backend_Api,
    // Whether this backend runs in-process for the embedder.
    is_embedded:     bool,
    // Static instance features advertised by this backend.
    get_features:    proc(loc: runtime.Source_Code_Location) -> Instance_Features,
    // Static instance limits advertised by this backend.
    get_limits:      proc(loc: runtime.Source_Code_Location) -> Instance_Limits,
    // Answers whether a single instance-level feature is supported.
    has_feature:     proc(
        feature: Instance_Feature_Name,
        loc: runtime.Source_Code_Location,
    ) -> bool,
    // Creates the backend's native instance payload; nil means failure.
    create_instance:      proc(
        allocator: runtime.Allocator,
        descriptor: Instance_Descriptor,
        loc: runtime.Source_Code_Location,
    ) -> rawptr,
    // Reports the concrete backend type of a created instance payload.
    //
    // Nil falls back to `backend`. Backends whose public flag maps to more
    // than one concrete type (desktop OpenGL vs OpenGL ES) report the actual
    // context type here after creation.
    resolve_backend_type: proc(
        native: rawptr,
        loc: runtime.Source_Code_Location,
    ) -> Backend_Type,
}

/*
Maps a public `Backend` flag to its `Backend_Type` tag.

Inputs:

- `backend`: Public backend flag to translate.

Returns:

- The matching `Backend_Type`, or `.Undefined` for an unknown flag.
*/
_backend_to_type :: proc(backend: Backend) -> Backend_Type {
    // Translate each public flag to the internal tag.
    #partial switch backend {
    case .Vulkan:        return .Vulkan
    case .GL:
        when ODIN_OS == .JS {
            return .OpenGLES
        } else {
            return .OpenGL
        }
    case .Metal:         return .Metal
    case .DX11:          return .D3D11
    case .DX12:          return .D3D12
    case .BrowserWebGPU: return .WebGPU
    }
    return .Undefined
}

/*
Maps a backend tag to the public `Backends` bit set.

Inputs:

- `backend`: Internal backend tag to translate.

Returns:

- A bit set containing the matching public backend flag, or an empty set.
*/
_backend_type_to_backends :: proc(backend: Backend_Type) -> Backends {
    // Translate each internal tag to its public bit-set singleton.
    #partial switch backend {
    case .Vulkan:   return {.Vulkan}
    case .D3D11:    return {.DX11}
    case .D3D12:    return {.DX12}
    case .Metal:    return {.Metal}
    case .OpenGL:   return {.GL}
    case .OpenGLES: return {.GL}
    case .WebGPU:   return {.BrowserWebGPU}
    }
    return {}
}

/*
Returns the backend entry table stored on `instance`.

Inputs:

- `instance`: Instance whose shared implementation header is read.

Returns:

- The backend API table that owns the instance.
*/
@(require_results)
_instance_api :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^Backend_Api {
    // The API table lives on the shared impl header, not the backend payload.
    return _instance_get_internal_impl(instance, loc).api
}

/*
Returns the backend entry table stored on `adapter`.

Inputs:

- `adapter`: Adapter whose shared implementation header is read.

Returns:

- The backend API table that owns the adapter.
*/
@(require_results)
_adapter_api :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^Backend_Api {
    // The API table lives on the shared impl header, not the backend payload.
    return _adapter_get_internal_impl(adapter, loc).api
}

/*
Returns the backend entry table stored on `device`.

Inputs:

- `device`: Device whose shared implementation header is read.

Returns:

- The backend API table that owns the device.
*/
@(require_results)
_device_api :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^Backend_Api {
    // The API table lives on the shared impl header, not the backend payload.
    return _device_get_internal_impl(device, loc).api
}

/*
Returns the device role table stored on `device`.

Inputs:

- `device`: Device whose device dispatch table is read.

Returns:

- The backend's device operations table.
*/
@(require_results)
_device_get_device_api_impl :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^Backend_Device_Api {
    // Follow the shared header's API table to its embedded device role.
    impl := _device_get_internal_impl(device, loc)
    api := impl.api
    return &api.device
}

/*
Returns the queue role table for the device that owns `queue`.

Inputs:

- `queue`: Queue whose owning device selects the backend table.

Returns:

- The backend's queue operations table.
*/
@(require_results)
_queue_get_queue_api_impl :: #force_inline proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^Backend_Queue_Api {
    // Queues identify their device; the device's API table supplies the queue role.
    impl := _device_get_internal_impl(queue.device, loc)
    api := impl.api
    return &api.queue
}
