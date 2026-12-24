#+build !js
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:os"
import "core:sync"
import "core:time"

// Vendor
import vk "vendor:vulkan"

vk_set_procedures :: proc "contextless" () {
    // -----------------------------------------------------------------------------
    // Global procedures
    // -----------------------------------------------------------------------------

    get_instance_features = vk_get_instance_features
    get_instance_limits = vk_get_instance_limits
    has_instance_feature = vk_has_instance_feature

    // -----------------------------------------------------------------------------
    // Procedures of Adapter
    // -----------------------------------------------------------------------------

    adapter_get_features = vk_adapter_get_features
    adapter_get_info = vk_adapter_get_info
    adapter_info_free_members = vk_adapter_info_free_members
    adapter_get_limits = vk_adapter_get_limits
    adapter_has_feature = vk_adapter_has_feature
    adapter_create_device = vk_adapter_create_device
    adapter_get_label = vk_adapter_get_label
    adapter_set_label = vk_adapter_set_label
    adapter_add_ref = vk_adapter_add_ref
    adapter_release = vk_adapter_release

    _adapter_get_internal_impl = vk_adapter_get_internal_impl
    _adapter_texture_format_capabilities = vk_adapter_texture_format_capabilities

    // -----------------------------------------------------------------------------
    // Procedures of Bind_Group
    // -----------------------------------------------------------------------------

    bind_group_get_label = vk_bind_group_get_label
    bind_group_set_label = vk_bind_group_set_label
    bind_group_add_ref = vk_bind_group_add_ref
    bind_group_release = vk_bind_group_release

    _bind_group_get_internal_impl = vk_bind_group_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Blas / Tlas
    // -----------------------------------------------------------------------------

    device_create_blas_copy = vk_create_blas_copy
    blas_get_storage_size = vk_blas_get_storage_size
    blas_get_label = vk_blas_get_label
    blas_set_label = vk_blas_set_label
    blas_add_ref = vk_blas_add_ref
    blas_release = vk_blas_release

    device_create_tlas_copy = vk_create_tlas_copy
    tlas_get_storage_size = vk_tlas_get_storage_size
    tlas_get_label = vk_tlas_get_label
    tlas_set_label = vk_tlas_set_label
    tlas_add_ref = vk_tlas_add_ref
    tlas_release = vk_tlas_release

    // -----------------------------------------------------------------------------
    // Procedures of Bind_Group_Layout
    // -----------------------------------------------------------------------------

    bind_group_layout_get_label = vk_bind_group_layout_get_label
    bind_group_layout_set_label = vk_bind_group_layout_set_label
    bind_group_layout_add_ref = vk_bind_group_layout_add_ref
    bind_group_layout_release = vk_bind_group_layout_release

    _bind_group_layout_get_impl = vk_bind_group_layout_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Buffer
    // -----------------------------------------------------------------------------

    buffer_destroy = vk_buffer_destroy
    buffer_flush_mapped_ranges = vk_buffer_flush_mapped_ranges
    buffer_get_const_mapped_range = vk_buffer_get_const_mapped_range
    buffer_get_map_state = vk_buffer_get_map_state
    buffer_get_mapped_range = vk_buffer_get_mapped_range
    buffer_get_size = vk_buffer_get_size
    buffer_get_usage = vk_buffer_get_usage
    buffer_map_async = vk_buffer_map_async
    buffer_map_sync = vk_buffer_map_sync
    buffer_read_mapped_range = vk_buffer_read_mapped_range
    buffer_get_label = vk_buffer_get_label
    buffer_set_label = vk_buffer_set_label
    buffer_unmap = vk_buffer_unmap
    buffer_write_mapped_range = vk_buffer_write_mapped_range
    buffer_add_ref = vk_buffer_add_ref
    buffer_release = vk_buffer_release

    _buffer_get_internal_impl = vk_buffer_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Command_Buffer
    // -----------------------------------------------------------------------------

    command_buffer_get_label = vk_command_buffer_get_label
    command_buffer_set_label = vk_command_buffer_set_label
    command_buffer_add_ref = vk_command_buffer_add_ref
    command_buffer_release = vk_command_buffer_release

    _command_buffer_get_impl = vk_command_buffer_get_public_impl
    _command_buffer_arena_allocator = vk_command_buffer_arena_allocator

    // -----------------------------------------------------------------------------
    // Procedures of Command_Encoder
    // -----------------------------------------------------------------------------

    command_encoder_begin_compute_pass = vk_command_encoder_begin_compute_pass
    command_encoder_begin_ray_tracing_pass = vk_command_encoder_begin_ray_tracing_pass
    command_encoder_begin_render_pass = vk_command_encoder_begin_render_pass
    command_encoder_build_acceleration_structures =
        vk_command_encoder_build_acceleration_structures
    command_encoder_clear_buffer = vk_command_encoder_clear_buffer
    command_encoder_clear_texture = vk_command_encoder_clear_texture
    command_encoder_copy_acceleration_structure = vk_command_encoder_copy_acceleration_structure
    command_encoder_update_acceleration_structures =
        vk_command_encoder_update_acceleration_structures
    command_encoder_copy_buffer_to_buffer = vk_command_encoder_copy_buffer_to_buffer
    command_encoder_copy_buffer_to_texture = vk_command_encoder_copy_buffer_to_texture
    command_encoder_copy_texture_to_buffer = vk_command_encoder_copy_texture_to_buffer
    command_encoder_copy_texture_to_texture = vk_command_encoder_copy_texture_to_texture
    command_encoder_finish = vk_command_encoder_finish
    command_encoder_get_label = vk_command_encoder_get_label
    command_encoder_insert_debug_marker = vk_command_encoder_insert_debug_marker
    command_encoder_pop_debug_group = vk_command_encoder_pop_debug_group
    command_encoder_push_debug_group = vk_command_encoder_push_debug_group
    command_encoder_resolve_query_set = vk_command_encoder_resolve_query_set
    command_encoder_set_label = vk_command_encoder_set_label
    command_encoder_write_timestamp = vk_command_encoder_write_timestamp
    command_encoder_write_acceleration_structure_properties =
        vk_command_encoder_write_acceleration_structure_properties
    command_encoder_add_ref = vk_command_encoder_add_ref
    command_encoder_release = vk_command_encoder_release

    _command_encoder_get_internal_impl = vk_command_encoder_get_internal_impl
    _command_encoder_clear_buffer = vk_command_encoder_clear_buffer_internal
    _command_encoder_arena_allocator = vk_command_encoder_arena_allocator
    _command_encoder_transition_buffers = vk_command_encoder_transition_buffers

    // -----------------------------------------------------------------------------
    // Procedures of Compute_Pass_Encoder
    // -----------------------------------------------------------------------------

    compute_pass_dispatch_workgroups = vk_compute_pass_dispatch_workgroups
    compute_pass_dispatch_workgroups_indirect = vk_compute_pass_dispatch_workgroups_indirect
    compute_pass_end = vk_compute_pass_end
    compute_pass_get_label = vk_compute_pass_get_label
    compute_pass_insert_debug_marker = vk_compute_pass_insert_debug_marker
    compute_pass_pop_debug_group = vk_compute_pass_pop_debug_group
    compute_pass_push_debug_group = vk_compute_pass_push_debug_group
    compute_pass_set_bind_group = vk_compute_pass_set_bind_group
    compute_pass_set_immediates = vk_compute_pass_set_immediates
    compute_pass_set_label = vk_compute_pass_set_label
    compute_pass_set_pipeline = vk_compute_pass_set_pipeline
    compute_pass_add_ref = vk_compute_pass_add_ref
    compute_pass_release = vk_compute_pass_release

    _compute_pass_get_internal_impl = vk_compute_pass_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Compute_Pipeline
    // -----------------------------------------------------------------------------

    compute_pipeline_get_bind_group_layout = vk_compute_pipeline_get_bind_group_layout
    compute_pipeline_get_label = vk_compute_pipeline_get_label
    compute_pipeline_set_label = vk_compute_pipeline_set_label
    compute_pipeline_add_ref = vk_compute_pipeline_add_ref
    compute_pipeline_release = vk_compute_pipeline_release

    _compute_pipeline_get_internal_impl = vk_compute_pipeline_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Ray_Tracing_Pipeline
    // -----------------------------------------------------------------------------

    ray_tracing_pipeline_get_bind_group_layout = vk_ray_tracing_pipeline_get_bind_group_layout
    ray_tracing_pipeline_get_label = vk_ray_tracing_pipeline_get_label
    ray_tracing_pipeline_set_label = vk_ray_tracing_pipeline_set_label
    ray_tracing_pipeline_add_ref = vk_ray_tracing_pipeline_add_ref
    ray_tracing_pipeline_release = vk_ray_tracing_pipeline_release

    _ray_tracing_pipeline_get_internal_impl = vk_ray_tracing_pipeline_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Ray_Tracing_Pass_Encoder
    // -----------------------------------------------------------------------------

    ray_tracing_pass_add_ref = vk_ray_tracing_pass_add_ref
    ray_tracing_pass_end = vk_ray_tracing_pass_end
    ray_tracing_pass_get_label = vk_ray_tracing_pass_get_label
    ray_tracing_pass_insert_debug_marker = vk_ray_tracing_pass_insert_debug_marker
    ray_tracing_pass_pop_debug_group = vk_ray_tracing_pass_pop_debug_group
    ray_tracing_pass_push_debug_group = vk_ray_tracing_pass_push_debug_group
    ray_tracing_pass_release = vk_ray_tracing_pass_release
    ray_tracing_pass_set_bind_group = vk_ray_tracing_pass_set_bind_group
    ray_tracing_pass_set_immediates = vk_ray_tracing_pass_set_immediates
    ray_tracing_pass_set_label = vk_ray_tracing_pass_set_label
    ray_tracing_pass_set_pipeline = vk_ray_tracing_pass_set_pipeline
    ray_tracing_pass_trace_rays = vk_ray_tracing_pass_trace_rays
    ray_tracing_pass_trace_rays_indirect = vk_ray_tracing_pass_trace_rays_indirect

    _ray_tracing_pass_get_internal_impl = vk_ray_tracing_pass_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Device
    // -----------------------------------------------------------------------------

    device_get_adapter = vk_device_get_adapter
    device_get_instance = vk_device_get_instance
    device_get_features = vk_device_get_features
    device_get_limits = vk_device_get_limits
    device_has_feature = vk_device_has_feature
    device_create_bind_group = vk_device_create_bind_group
    device_create_bind_group_layout = vk_device_create_bind_group_layout
    device_create_blas = vk_create_blas
    device_create_buffer = vk_device_create_buffer
    device_create_command_encoder = vk_device_create_command_encoder
    device_create_compute_pipeline = vk_device_create_compute_pipeline
    device_create_compute_pipeline_async = vk_device_create_compute_pipeline_async
    device_create_external_texture = vk_device_create_external_texture
    device_create_pipeline_layout = vk_device_create_pipeline_layout
    device_create_query_set = vk_device_create_query_set
    device_create_ray_tracing_pipeline = vk_create_ray_tracing_pipeline
    device_create_render_bundle_encoder = vk_device_create_render_bundle_encoder
    device_create_render_pipeline = vk_device_create_render_pipeline
    device_create_render_pipeline_async = vk_device_create_render_pipeline_async
    device_create_sampler = vk_device_create_sampler
    device_create_tlas = vk_create_tlas
    device_create_shader_module = vk_device_create_shader_module
    device_create_shader_module_spirv = vk_device_create_shader_module_spirv
    device_create_texture = vk_device_create_texture
    device_start_graphics_debugger_capture = vk_device_start_graphics_debugger_capture
    device_stop_graphics_debugger_capture = vk_device_stop_graphics_debugger_capture
    device_destroy = vk_device_destroy
    device_get_adapter_info = vk_device_get_adapter_info
    device_get_lost_future = vk_device_get_lost_future
    device_get_queue = vk_device_get_queue
    device_poll = vk_device_poll
    device_get_native_metal_device = vk_device_get_native_metal_device
    device_pop_error_scope = vk_device_pop_error_scope
    device_push_error_scope = vk_device_push_error_scope
    device_backend = vk_device_backend
    device_is_embedded = vk_device_is_embedded
    device_get_label = vk_device_get_label
    device_set_label = vk_device_set_label
    device_set_lost_callback = vk_device_set_lost_callback
    device_set_uncaptured_error_callback = vk_device_set_uncaptured_error_callback
    device_add_ref = vk_device_add_ref
    device_release = vk_device_release

    _device_get_internal_impl = vk_device_get_internal_impl
    _device_capture_error_scope = vk_device_capture_error_scope

    // -----------------------------------------------------------------------------
    // Procedures of External_Texture
    // -----------------------------------------------------------------------------

    external_texture_set_label = vk_external_texture_set_label
    external_texture_add_ref = vk_external_texture_add_ref
    external_texture_release = vk_external_texture_release

    // _external_texture_get_internal_impl = vk_external_texture_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Instance
    // -----------------------------------------------------------------------------

    instance_create_surface = vk_instance_create_surface
    instance_get_wgsl_language_features = vk_instance_get_wgsl_language_features
    instance_has_wgsl_language_feature = vk_instance_has_wgsl_language_feature
    instance_process_events = vk_instance_process_events
    instance_create_adapter = vk_instance_create_adapter
    instance_enumerate_adapters = vk_instance_enumerate_adapters
    instance_wait_any = vk_instance_wait_any
    instance_backend = vk_instance_backend
    instance_is_embedded = vk_instance_is_embedded
    instance_add_ref = vk_instance_add_ref
    instance_release = vk_instance_release
    generate_report = vk_generate_report

    _instance_get_internal_impl = vk_instance_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Pipeline_Layout
    // -----------------------------------------------------------------------------

    pipeline_layout_get_label = vk_pipeline_layout_get_label
    pipeline_layout_set_label = vk_pipeline_layout_set_label
    pipeline_layout_add_ref = vk_pipeline_layout_add_ref
    pipeline_layout_release = vk_pipeline_layout_release

    _pipeline_layout_get_internal_impl = vk_pipeline_layout_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Query_Set
    // -----------------------------------------------------------------------------

    query_set_destroy = vk_query_set_destroy
    query_set_get_count = vk_query_set_get_count
    query_set_get_label = vk_query_set_get_label
    query_set_get_type = vk_query_set_get_type
    query_set_set_label = vk_query_set_set_label
    query_set_add_ref = vk_query_set_add_ref
    query_set_release = vk_query_set_release

    _query_set_get_internal_impl = vk_query_set_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Queue
    // -----------------------------------------------------------------------------

    queue_on_submitted_work_done = vk_queue_on_submitted_work_done
    queue_get_timestamp_period = vk_queue_get_timestamp_period
    queue_get_native_metal_command_queue = vk_queue_get_native_metal_command_queue
    queue_get_label = vk_queue_get_label
    queue_set_label = vk_queue_set_label
    queue_submit = vk_queue_submit
    queue_submit_for_index = vk_queue_submit_for_index
    queue_write_buffer_raw = vk_queue_write_buffer_raw
    queue_write_texture = vk_queue_write_texture
    queue_add_ref = vk_queue_add_ref
    queue_release = vk_queue_release

    _queue_get_internal_impl = vk_queue_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Render_Bundle
    // -----------------------------------------------------------------------------

    render_bundle_get_label = vk_render_bundle_get_label
    render_bundle_set_label = vk_render_bundle_set_label
    render_bundle_add_ref = vk_render_bundle_add_ref
    render_bundle_release = vk_render_bundle_release

    _render_bundle_get_internal_impl = vk_render_bundle_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Render_Bundle_Encoder
    // -----------------------------------------------------------------------------

    render_bundle_encoder_draw = vk_render_bundle_encoder_draw
    render_bundle_encoder_draw_indexed = vk_render_bundle_encoder_draw_indexed
    render_bundle_encoder_draw_indexed_indirect = vk_render_bundle_encoder_draw_indexed_indirect
    render_bundle_encoder_draw_indirect = vk_render_bundle_encoder_draw_indirect
    render_bundle_encoder_finish = vk_render_bundle_encoder_finish
    render_bundle_encoder_get_label = vk_render_bundle_encoder_get_label
    render_bundle_encoder_insert_debug_marker = vk_render_bundle_encoder_insert_debug_marker
    render_bundle_encoder_pop_debug_group = vk_render_bundle_encoder_pop_debug_group
    render_bundle_encoder_push_debug_group = vk_render_bundle_encoder_push_debug_group
    render_bundle_encoder_set_bind_group = vk_render_bundle_encoder_set_bind_group
    render_bundle_encoder_set_immediates = vk_render_bundle_encoder_set_immediates
    render_bundle_encoder_set_index_buffer = vk_render_bundle_encoder_set_index_buffer
    render_bundle_encoder_set_label = vk_render_bundle_encoder_set_label
    render_bundle_encoder_set_pipeline = vk_render_bundle_encoder_set_pipeline
    render_bundle_encoder_set_vertex_buffer = vk_render_bundle_encoder_set_vertex_buffer
    render_bundle_encoder_add_ref = vk_render_bundle_encoder_add_ref
    render_bundle_encoder_release = vk_render_bundle_encoder_release

    _render_bundle_encoder_get_internal_impl = vk_render_bundle_encoder_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Render_Pass_Encoder
    // -----------------------------------------------------------------------------

    render_pass_begin_occlusion_query = vk_render_pass_begin_occlusion_query
    render_pass_begin_pipeline_statistics_query = vk_render_pass_begin_pipeline_statistics_query
    render_pass_draw = vk_render_pass_draw
    render_pass_draw_indexed = vk_render_pass_draw_indexed
    render_pass_draw_indexed_indirect = vk_render_pass_draw_indexed_indirect
    render_pass_draw_indirect = vk_render_pass_draw_indirect
    render_pass_draw_mesh_tasks = vk_render_pass_draw_mesh_tasks
    render_pass_draw_mesh_tasks_indirect = vk_render_pass_draw_mesh_tasks_indirect
    render_pass_multi_draw_indirect = vk_render_pass_multi_draw_indirect
    render_pass_multi_draw_indexed_indirect = vk_render_pass_multi_draw_indexed_indirect
    render_pass_multi_draw_indirect_count = vk_render_pass_multi_draw_indirect_count
    render_pass_multi_draw_indexed_indirect_count =
        vk_render_pass_multi_draw_indexed_indirect_count
    render_pass_end = vk_render_pass_end
    render_pass_end_occlusion_query = vk_render_pass_end_occlusion_query
    render_pass_end_pipeline_statistics_query = vk_render_pass_end_pipeline_statistics_query
    render_pass_write_timestamp = vk_render_pass_write_timestamp
    render_pass_execute_bundles = vk_render_pass_execute_bundles
    render_pass_get_label = vk_render_pass_get_label
    render_pass_insert_debug_marker = vk_render_pass_insert_debug_marker
    render_pass_pop_debug_group = vk_render_pass_pop_debug_group
    render_pass_push_debug_group = vk_render_pass_push_debug_group
    render_pass_set_bind_group = vk_render_pass_set_bind_group
    render_pass_set_blend_constant = vk_render_pass_set_blend_constant
    render_pass_set_immediates = vk_render_pass_set_immediates
    render_pass_set_index_buffer = vk_render_pass_set_index_buffer
    render_pass_set_label = vk_render_pass_set_label
    render_pass_set_pipeline = vk_render_pass_set_pipeline
    render_pass_set_scissor_rect = vk_render_pass_set_scissor_rect
    render_pass_set_stencil_reference = vk_render_pass_set_stencil_reference
    render_pass_set_vertex_buffer = vk_render_pass_set_vertex_buffer
    render_pass_set_viewport = vk_render_pass_set_viewport
    render_pass_add_ref = vk_render_pass_add_ref
    render_pass_release = vk_render_pass_release

    _render_pass_get_internal_impl = vk_render_pass_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Render_Pipeline
    // -----------------------------------------------------------------------------

    render_pipeline_get_bind_group_layout = vk_render_pipeline_get_bind_group_layout
    render_pipeline_get_label = vk_render_pipeline_get_label
    render_pipeline_set_label = vk_render_pipeline_set_label
    render_pipeline_add_ref = vk_render_pipeline_add_ref
    render_pipeline_release = vk_render_pipeline_release

    _render_pipeline_get_internal_impl = vk_render_pipeline_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Sampler
    // -----------------------------------------------------------------------------

    sampler_get_label = vk_sampler_get_label
    sampler_set_label = vk_sampler_set_label
    sampler_add_ref = vk_sampler_add_ref
    sampler_release = vk_sampler_release

    _sampler_get_internal_impl = vk_sampler_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Shader_Module
    // -----------------------------------------------------------------------------

    shader_module_get_compilation_info = vk_shader_module_get_compilation_info
    shader_module_get_label = vk_shader_module_get_label
    shader_module_set_label = vk_shader_module_set_label
    shader_module_add_ref = vk_shader_module_add_ref
    shader_module_release = vk_shader_module_release

    _shader_module_get_internal_impl = vk_shader_module_get_internal_impl

    // Procedures of Supported_Instance_Features
    supported_instance_features_free_members = vk_supported_instance_features_free_members

    // Procedures of Supported_WGSL_Language_Features
    supported_wgsl_language_features_free_members =
        vk_supported_wgsl_language_features_free_members

    // -----------------------------------------------------------------------------
    // Procedures of Surface
    // -----------------------------------------------------------------------------

    surface_configure = vk_surface_configure
    surface_get_configuration = vk_surface_get_configuration
    surface_get_capabilities = vk_surface_get_capabilities
    surface_capabilities_free_members = vk_surface_capabilities_free_members
    surface_get_current_texture = vk_surface_get_current_texture
    surface_present = vk_surface_present
    surface_set_label = vk_surface_set_label
    surface_unconfigure = vk_surface_unconfigure
    surface_add_ref = vk_surface_add_ref
    surface_release = vk_surface_release

    _surface_get_internal_impl = vk_surface_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Surface_Texture
    // -----------------------------------------------------------------------------

    surface_texture_present = vk_surface_texture_present

    // -----------------------------------------------------------------------------
    // Procedures of Texture
    // -----------------------------------------------------------------------------

    texture_create_view = vk_texture_create_view
    texture_destroy = vk_texture_destroy
    texture_get_depth_or_array_layers = vk_texture_get_depth_or_array_layers
    texture_get_descriptor = vk_texture_get_descriptor
    texture_get_dimension = vk_texture_get_dimension
    texture_get_format = vk_texture_get_format
    texture_get_height = vk_texture_get_height
    texture_get_label = vk_texture_get_label
    texture_get_mip_level_count = vk_texture_get_mip_level_count
    texture_get_sample_count = vk_texture_get_sample_count
    texture_get_size = vk_texture_get_size
    texture_get_texture_binding_view_dimension = vk_texture_get_texture_binding_view_dimension
    texture_get_native_metal_texture = vk_texture_get_native_metal_texture
    texture_get_usage = vk_texture_get_usage
    texture_get_width = vk_texture_get_width
    texture_set_label = vk_texture_set_label
    texture_add_ref = vk_texture_add_ref
    texture_release = vk_texture_release

    _texture_get_internal_impl = vk_texture_get_internal_impl

    // -----------------------------------------------------------------------------
    // Procedures of Texture_View
    // -----------------------------------------------------------------------------

    texture_view_get_label = vk_texture_view_get_label
    texture_view_get_texture = vk_texture_view_get_texture
    texture_view_set_label = vk_texture_view_set_label
    texture_view_add_ref = vk_texture_view_add_ref
    texture_view_release = vk_texture_view_release

    _texture_view_get_internal_impl = vk_texture_view_get_internal_impl
}

// Default validations
VK_VALIDATION_LAYER_NAME :: "VK_LAYER_KHRONOS_validation"

vk_create_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> (
    out: Instance,
) {
    // Alias to the temporary allocator
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Vulkan backend options
    options := descriptor.backend_options.vulkan
    command_pool_trim_window := vk_resolve_command_pool_trim_window(
        options.command_pool_trim_window,
        os.get_env("GPU_VULKAN_COMMAND_POOL_TRIM_WINDOW", ta),
    )

    // Get the vkGetInstanceProcAddr or null
    get_instance_proc_addr: vk.ProcGetInstanceProcAddr
    if options.get_instance_proc_addr != nil {
        get_instance_proc_addr = auto_cast options.get_instance_proc_addr
    }

    // Init the Vulkan library using the instance options
    if vk_initialization(.Init, get_instance_proc_addr) != .SUCCESS {
        return nil
    }
    defer if out == nil {
        _ = vk_initialization(.Uninit)
    }

    impl := new_clone(VK_Instance_Impl {
            ctx                      = context,
            allocator                = allocator,
            flags                    = descriptor.flags,
            current_future_id        = 1,
            backend                  = .Vulkan,
            is_embedded              = false,
            command_pool_trim_window = command_pool_trim_window,
        }, allocator)
    init_ref(impl)
    defer if out == nil {free(impl, allocator)}

    impl.pending_futures.allocator = impl.allocator

    // Query the highest Vulkan instance version supported by the
    // implementation. Vulkan 1.0 implementations may not expose
    // vk.EnumerateInstanceVersion.
    impl.instance_version = vk.API_VERSION_1_0

    if vk.EnumerateInstanceVersion != nil {
        if vk.EnumerateInstanceVersion(&impl.instance_version) != .SUCCESS {
            impl.instance_version = vk.API_VERSION_1_0
        }
    }

    // We only require Vulkan 1.0, but prefer Vulkan 1.3 when available
    impl.instance_version = min(impl.instance_version, vk.API_VERSION_1_3)

    // Query instance layers
    layer_count: u32
    vk_check(vk.EnumerateInstanceLayerProperties(&layer_count, nil))
    layer_properties := make([dynamic]vk.LayerProperties, layer_count, ta)
    vk_check(vk.EnumerateInstanceLayerProperties(&layer_count, raw_data(layer_properties)))

    // Check if validation layer is enabled
    validation_layer_available := vk_has_layer_property(
        layer_properties[:],
        VK_VALIDATION_LAYER_NAME,
    )

    // Query instance extensions
    extension_count: u32
    vk_check(vk.EnumerateInstanceExtensionProperties(nil, &extension_count, nil))
    instance_extensions := make([dynamic]vk.ExtensionProperties, extension_count, ta)
    vk_check(
        vk.EnumerateInstanceExtensionProperties(
            nil,
            &extension_count,
            raw_data(instance_extensions),
        ),
    )

    // Determine if VK_EXT_validation_features is available, so we can enable
    // GPU assisted validation and synchronization validation.
    validation_features_available: bool

    // Get all the instance extension properties from the validation layer
    if validation_layer_available {
        property_count: u32
        vk_check(
            vk.EnumerateInstanceExtensionProperties(
                VK_VALIDATION_LAYER_NAME,
                &property_count,
                nil,
            ),
        )
        if property_count > 0 {
            exts := make([]vk.ExtensionProperties, property_count, ta)
            vk_check(
                vk.EnumerateInstanceExtensionProperties(
                    VK_VALIDATION_LAYER_NAME,
                    &property_count,
                    raw_data(exts),
                ),
            )
            for &layer_ext in exts {
                // Check for duplicates before the append
                ext_name := byte_arr_str(&layer_ext.extensionName)
                if vk_has_extension(instance_extensions, ext_name) {
                    continue
                }
                append(&instance_extensions, layer_ext)
            }
        }

        validation_features_available = vk_has_extension(
            instance_extensions,
            vk.EXT_VALIDATION_FEATURES_EXTENSION_NAME,
        )
    }

    // Required instance extensions to enable
    extensions := make([dynamic]cstring, ta)

    // VK_KHR_surface
    if vk_has_extension(instance_extensions, vk.KHR_SURFACE_EXTENSION_NAME) {
        append(&extensions, vk.KHR_SURFACE_EXTENSION_NAME)
    }

    has_portability_enumeration: bool

    // Platform-specific WSI extensions
    when ODIN_OS == .Linux {
        // VK_KHR_xlib_surface
        if vk_has_extension(instance_extensions, vk.KHR_XLIB_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.KHR_XLIB_SURFACE_EXTENSION_NAME)
        }
        // VK_KHR_xcb_surface
        if vk_has_extension(instance_extensions, vk.KHR_XCB_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.KHR_XCB_SURFACE_EXTENSION_NAME)
        }
        // VK_KHR_wayland_surface
        if vk_has_extension(instance_extensions, vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME)
        }
    } else when ODIN_OS == .Windows {
        // VK_KHR_win32_surface
        if vk_has_extension(instance_extensions, vk.KHR_WIN32_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.KHR_WIN32_SURFACE_EXTENSION_NAME)
        }
    } else when ODIN_OS == .Darwin {
        // VK_EXT_metal_surface
        if vk_has_extension(instance_extensions, vk.EXT_METAL_SURFACE_EXTENSION_NAME) {
            append(&extensions, vk.EXT_METAL_SURFACE_EXTENSION_NAME)
        }
    }

    // VK_KHR_portability_enumeration. Non-conformant drivers exist on every
    // platform (MoltenVK, WIP Mesa bring-up), and the loader hides them unless
    // the instance asks for incomplete implementations. Keep it conditional on
    // the extension being exposed by the loader.
    if vk_has_extension(instance_extensions, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME) {
        has_portability_enumeration = true
        append(&extensions, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)
    }

    debug_utils_enabled :=
        .Debug in descriptor.flags &&
        vk_has_extension(instance_extensions, vk.EXT_DEBUG_UTILS_EXTENSION_NAME)

    // VK_EXT_debug_utils
    if debug_utils_enabled {
        append(&extensions, vk.EXT_DEBUG_UTILS_EXTENSION_NAME)
    }

    // VK_EXT_swapchain_colorspace for wide color gamut
    if vk_has_extension(instance_extensions, vk.EXT_SWAPCHAIN_COLOR_SPACE_EXTENSION_NAME) {
        append(&extensions, vk.EXT_SWAPCHAIN_COLOR_SPACE_EXTENSION_NAME)
    }

    // VK_KHR_get_physical_device_properties2
    if vk_has_extension(
        instance_extensions,
        vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME,
    ) {
        append(&extensions, vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME)
    }

    // Required instance layers to enable
    layers := make([dynamic]cstring, ta)

    // Request validation layer if asked.
    if .Validation in descriptor.flags {
        if validation_layer_available {
            append(&layers, VK_VALIDATION_LAYER_NAME)
        } else {
            log.warn(
                "VULKAN: validation layer [%s] requested but not available on this system",
                VK_VALIDATION_LAYER_NAME,
            )
            log.warn(
                "VULKAN: install the Vulkan SDK to enable validation:\n\t" +
                "https://vulkan.lunarg.com/sdk/home",
            )
            log.warn("VULKAN: ignoring validation layers...")
        }
    }

    flags: vk.InstanceCreateFlags

    // Only ask the instance to enumerate incomplete Vulkan implementations
    // (which we need on Mac) if we managed to find the extension that provides
    // the flag.
    if has_portability_enumeration {
        flags |= {.ENUMERATE_PORTABILITY_KHR}
    }

    app_info := vk.ApplicationInfo {
        sType              = .APPLICATION_INFO,
        pApplicationName   = "Odin/Vulkan",
        applicationVersion = vk.MAKE_VERSION(1, 0, 0),
        pEngineName        = "Odin/Vulkan",
        engineVersion      = vk.MAKE_VERSION(1, 0, 0),
        apiVersion         = impl.instance_version,
    }

    impl.has_properties2 =
        impl.instance_version >= vk.API_VERSION_1_1 ||
        vk_has_extension(
            instance_extensions,
            vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME,
        )

    create_info := vk.InstanceCreateInfo {
        sType                   = .INSTANCE_CREATE_INFO,
        flags                   = flags,
        pApplicationInfo        = &app_info,
        enabledLayerCount       = u32(len(layers)),
        ppEnabledLayerNames     = raw_data(layers),
        enabledExtensionCount   = u32(len(extensions)),
        ppEnabledExtensionNames = raw_data(extensions),
    }

    pnext_chain := make([dynamic]^vk.BaseOutStructure, ta)

    dbg_create_info := vk.DebugUtilsMessengerCreateInfoEXT {
        sType = .DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
    }
    if debug_utils_enabled {
        severity: vk.DebugUtilsMessageSeverityFlagsEXT = {.ERROR}

        // `log.Level` is ordered least-verbose-first (.Debug is the lowest
        // value), so a more verbose logger must compare `<=`, not `>=`.
        log_priority := context.logger.lowest_level

        if log_priority <= .Debug {severity |= {.VERBOSE}}
        if log_priority <= .Info {severity |= {.INFO}}
        if log_priority <= .Warning {severity |= {.WARNING}}

        dbg_create_info.messageSeverity = severity
        dbg_create_info.messageType = {.GENERAL, .VALIDATION, .PERFORMANCE}
        dbg_create_info.pfnUserCallback = vk_debug_callback
        dbg_create_info.pUserData = impl

        append(&pnext_chain, cast(^vk.BaseOutStructure)&dbg_create_info)
    }

    validation_features_list: [dynamic; 3]vk.ValidationFeatureEnableEXT

    validation_features := vk.ValidationFeaturesEXT {
        sType = .VALIDATION_FEATURES_EXT,
    }
    if validation_features_available {
        // Always enable synchronization validation
        append(&validation_features_list, vk.ValidationFeatureEnableEXT.SYNCHRONIZATION_VALIDATION)

        // Only enable GPU assisted validation if requested
        if .GPU_Based_Validation in descriptor.flags {
            append(&validation_features_list, vk.ValidationFeatureEnableEXT.GPU_ASSISTED)
            append(
                &validation_features_list,
                vk.ValidationFeatureEnableEXT.GPU_ASSISTED_RESERVE_BINDING_SLOT,
            )
        }

        validation_features.enabledValidationFeatureCount = u32(len(validation_features_list))
        validation_features.pEnabledValidationFeatures = raw_data(validation_features_list[:])

        append(&pnext_chain, cast(^vk.BaseOutStructure)&validation_features)
    }

    vk_setup_pnext_chain(&create_info, pnext_chain[:])

    // Create the Vulkan Instance
    if res := vk.CreateInstance(&create_info, nil, &impl.vk_instance); res != .SUCCESS {
        log.errorf("Vulkan: vk.CreateInstance failed: %v", res)
        return nil
    }

    {
        // Load instance-level functions under the loader mutex; the dispatch
        // table is process-wide.
        sync.guard(vk_loader_get_mutex())
        vk.load_proc_addresses_instance(impl.vk_instance)

        // Preserve this instance's destroy function before another instance
        // overwrites the global, ensuring its messenger uses the correct
        // dispatch entry.
        impl.fp_destroy_debug_messenger = vk.DestroyDebugUtilsMessengerEXT

        // Reinstall the public dispatch table in case the loader was unloaded.
        vk_set_procedures()
    }

    if debug_utils_enabled {
        vk_check(
            vk.CreateDebugUtilsMessengerEXT(
                impl.vk_instance,
                &dbg_create_info,
                nil,
                &impl.vk_debug_messenger,
            ),
        )
    }

    out = Instance(impl)

    return
}

vk_get_instance_features :: proc(loc := #caller_location) -> Instance_Features {
    // supports all instance features
    return {.Timed_Wait_Any, .Shader_Source_SPIRV, .Multiple_Devices_Per_Adapter}
}

vk_get_instance_limits :: proc(loc := #caller_location) -> (limits: Instance_Limits) {
    limits.timed_wait_any_max_count = max(uint) // unlimited
    return
}

@(require_results)
vk_has_instance_feature :: proc(feature: Instance_Feature_Name, loc := #caller_location) -> bool {
    return true // supports all instance features
}

VK_Instance_Impl :: struct {
    // base #subtype
    using base: _Instance_Impl,

    // Backend
    pending_futures:              map[u64]Future_Impl,
    future_mtx:                   sync.Mutex,
    // Signalled whenever any future becomes ready. `instance_wait_any` waits
    // here instead of blocking behind one future when the wait spans devices.
    future_cond:                  sync.Cond,
    vk_instance:                  vk.Instance,
    vk_debug_messenger:           vk.DebugUtilsMessengerEXT,
    // Cached because `load_proc_addresses_instance` rewrites the global table.
    fp_destroy_debug_messenger:   vk.ProcDestroyDebugUtilsMessengerEXT,
    current_future_id:            u64,
    instance_version:             u32,
    khr_validation_version:       u32,
    has_mvk_macos_surface:        bool,
    validation_layers_available:  bool,
    debug_utils_available:        bool,
    has_ext_swapchain_colorspace: bool,
    // True when vkGetPhysicalDeviceProperties2/Features2 may be used, either
    // because the instance is Vulkan 1.1+ or because the KHR extension was
    // enabled on a Vulkan 1.0 instance.
    has_properties2:              bool,
    command_pool_trim_window:     u32,
}

@(require_results)
vk_instance_get_internal_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^_Instance_Impl {
    return vk_instance_get_impl(instance, loc)
}

@(require_results)
vk_instance_get_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^VK_Instance_Impl {
    assert_contextless(instance != nil, "invalid instance", loc)
    return cast(^VK_Instance_Impl)instance
}

vk_instance_backend :: proc(instance: Instance, loc := #caller_location) -> Backend_Type {
    impl := vk_instance_get_impl(instance, loc)
    return impl.backend
}

vk_instance_is_embedded :: proc(instance: Instance, loc := #caller_location) -> bool {
    impl := vk_instance_get_impl(instance, loc)
    return impl.is_embedded
}

vk_generate_report :: proc(instance: Instance, loc := #caller_location) -> Global_Report {
    // Registry bookkeeping is not tracked by this backend.
    return {}
}

@(require_results)
vk_instance_create_surface :: proc(
    instance: Instance,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> Surface {
    impl := vk_instance_get_impl(instance, loc)

    vk_surface: vk.SurfaceKHR

    when ODIN_OS == .Linux {
        #partial switch source in descriptor.source {
        case Surface_Source_Wayland_Surface:
            assert(source.surface != nil, "VULKAN: Invalid Wayland surface", loc)
            assert(source.display != nil, "VULKAN: Invalid Wayland display", loc)
            ci := vk.WaylandSurfaceCreateInfoKHR {
                sType   = .WAYLAND_SURFACE_CREATE_INFO_KHR,
                surface = auto_cast source.surface,
                display = auto_cast source.display,
            }
            vk_check(vk.CreateWaylandSurfaceKHR(impl.vk_instance, &ci, nil, &vk_surface))
        case Surface_Source_XCB_Window:
            assert(source.connection != nil, "VULKAN: Invalid XCB connection", loc)
            assert(source.window != 0, "VULKAN: Invalid XCB window", loc)
            ci := vk.XcbSurfaceCreateInfoKHR {
                sType      = .XCB_SURFACE_CREATE_INFO_KHR,
                connection = auto_cast source.connection,
                window     = auto_cast source.window,
            }
            vk_check(vk.CreateXcbSurfaceKHR(impl.vk_instance, &ci, nil, &vk_surface))
        case Surface_Source_Xlib_Window:
            assert(source.display != nil, "VULKAN: Invalid Xlib display", loc)
            assert(source.window != 0, "VULKAN: Invalid Xlib window", loc)
            ci := vk.XlibSurfaceCreateInfoKHR {
                sType  = .XLIB_SURFACE_CREATE_INFO_KHR,
                dpy    = auto_cast source.display,
                window = auto_cast source.window,
            }
            vk_check(vk.CreateXlibSurfaceKHR(impl.vk_instance, &ci, nil, &vk_surface))
        case:
            panic("VULKAN: Invalid surface source for Linux", loc)
        }
    } else when ODIN_OS == .Windows {
        #partial switch source in descriptor.source {
        case Surface_Source_Windows_HWND:
            assert(source.hwnd != nil, "VULKAN: Invalid Windows HWND", loc)
            ci := vk.Win32SurfaceCreateInfoKHR {
                sType     = .WIN32_SURFACE_CREATE_INFO_KHR,
                hinstance = auto_cast source.hinstance,
                hwnd      = auto_cast source.hwnd,
            }
            vk_check(vk.CreateWin32SurfaceKHR(impl.vk_instance, &ci, nil, &vk_surface))
        case:
            panic("VULKAN: Invalid surface source for Windows", loc)
        }
    } else when ODIN_OS == .Darwin {
        #partial switch source in descriptor.source {
        case Surface_Source_Metal_Layer:
            assert(source.layer != nil, "VULKAN: Invalid Darwin metal layer", loc)
            ci := vk.MetalSurfaceCreateInfoEXT {
                sType  = .METAL_SURFACE_CREATE_INFO_EXT,
                pLayer = auto_cast source.layer,
            }
            vk_check(vk.CreateMetalSurfaceEXT(impl.vk_instance, &ci, nil, &vk_surface))
        case:
            panic("VULKAN: Invalid surface source for Darwin", loc)
        }
    } else {
        #panic("VULKAN: Unsupported platform")
    }

    ensure(vk_surface != {}, "VULKAN: Failed to create vk.SurfaceKHR", loc)

    surface_impl := new_clone(VK_Surface_Impl {
            instance       = instance,
            allocator      = impl.allocator,
            vk_surface     = vk_surface,
            get_next_image = true,
        }, impl.allocator)
    init_ref(surface_impl)
    surface_impl.submit_history.allocator = impl.allocator
    reserve(&surface_impl.submit_history, 4)
    vk_instance_add_ref(instance, loc)

    return Surface(surface_impl)
}

vk_instance_get_wgsl_language_features :: proc(
    instance: Instance,
    loc := #caller_location,
) -> Supported_WGSL_Language_Features {
    _ = instance
    _ = loc
    features := make([]WGSL_Language_Feature_Name, len(WGSL_LANGUAGE_FEATURES_VULKAN))
    copy(features, WGSL_LANGUAGE_FEATURES_VULKAN)
    return Supported_WGSL_Language_Features{features = features}
}

@(require_results)
vk_instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    _ = instance
    _ = loc
    for supported in WGSL_LANGUAGE_FEATURES_VULKAN {
        if supported == feature {
            return true
        }
    }
    return false
}

vk_instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    // Vulkan work is synchronous here and callbacks are resolved by
    // `instance_wait_any`, so there is nothing to pump.
}

vk_instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    impl := vk_instance_get_impl(instance, loc)

    if options.backend_type != .Undefined && options.backend_type != .Vulkan {
        return {}
    }

    rate_physical_device :: proc(pd: vk.PhysicalDevice, options: Request_Adapter_Options) -> u32 {
        properties: vk.PhysicalDeviceProperties
        vk.GetPhysicalDeviceProperties(pd, &properties)

        score: u32 = 1

        // Rate the preferred device type
        if options.force_fallback_adapter {
            // Force software/CPU renderer: lowest priority device type
            if properties.deviceType != .CPU {
                return 0
            }
        } else {
            #partial switch options.power_preference {
            case .High_Performance:
                #partial switch properties.deviceType {
                case .DISCRETE_GPU:
                    score += 1000
                case .INTEGRATED_GPU:
                    score += 100
                case .VIRTUAL_GPU:
                    score += 50
                case .CPU:
                    score += 10
                case:
                    score += 1
                }
            case .Low_Power:
                switch properties.deviceType {
                case .INTEGRATED_GPU:
                    score += 1000
                case .VIRTUAL_GPU:
                    score += 100
                case .CPU:
                    score += 50
                case .DISCRETE_GPU:
                    score += 10
                case .OTHER:
                    score += 1
                }
            case:
                // No preference, just pick discrete over integrated, no strong bias
                if properties.deviceType == .DISCRETE_GPU {score += 100}
                if properties.deviceType == .INTEGRATED_GPU {score += 50}
            }
        }

        score += properties.limits.maxImageDimension2D

        return score
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    device_count: u32
    res := vk.EnumeratePhysicalDevices(impl.vk_instance, &device_count, nil)
    if res != .SUCCESS {
        log.errorf("vk.EnumeratePhysicalDevices failed: %v", res)
        return {}
    }
    physical_devices := make([]vk.PhysicalDevice, device_count, ta)
    res = vk.EnumeratePhysicalDevices(impl.vk_instance, &device_count, raw_data(physical_devices))
    if res != .SUCCESS {
        log.errorf("vk.EnumeratePhysicalDevices failed: %v", res)
        return {}
    }

    suitable_device: VK_Adapter_Impl
    has_suitable_device := false
    best_score: u32

    for pd in physical_devices {
        adapter, adapter_ok := vk_create_adapter(pd, instance, options.compatible_surface)
        if !adapter_ok {
            continue
        }

        score := rate_physical_device(pd, options)
        if score > best_score || !has_suitable_device {
            if has_suitable_device {
                vk_adapter_release_internal(&suitable_device) // free the previous best
            }
            best_score = score
            suitable_device = adapter
            has_suitable_device = true
        } else {
            vk_adapter_release_internal(&adapter) // free this losing candidate immediately
        }
    }

    if !has_suitable_device {
        log.error("No suitable adapter found")
        return {}
    }

    adapter_impl := new_clone(suitable_device, impl.allocator)
    init_ref(adapter_impl)

    // Success
    return Adapter(adapter_impl)
}

// Readiness slice used when a wait-any spans multiple devices: no single
// fence can represent the whole set, so wake periodically and re-scan.
VK_FUTURE_MIXED_DEVICE_WAIT_SLICE :: time.Millisecond

@(require_results)
vk_future_wait_device :: proc(userdata: Future_Data) -> (device: Device, ok: bool) {
    switch data in userdata {
    case Future_Data_For_Work_Done:
        return data.device, true
    case Future_Data_For_Lost_Device:
        return data.device, true
    case Future_Data_For_Map_Buffer_Async:
        return data.buffer.device, true
    }
    return {}, false
}

vk_instance_wait_any :: proc(
    instance: Instance,
    futures: []^Future_Wait_Info,
    timeout_ns: u64 = max(u64),
    loc := #caller_location,
) -> Wait_Status {
    impl := vk_instance_get_impl(instance, loc)

    if timeout_ns != 0 && timeout_ns != max(u64) {
        if !vk_has_instance_feature(.Timed_Wait_Any, loc) {
            return .Error
        }
        limit := vk_get_instance_limits(loc).timed_wait_any_max_count
        if limit != max(uint) && uint(len(futures)) > limit {
            return .Error
        }
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    start := time.tick_now()
    to_resolve := make([dynamic]Future_Impl, 0, len(futures), ta)
    to_wait := make([dynamic]Future_Impl, 0, len(futures), ta)

    for {
        clear(&to_resolve)
        clear(&to_wait)
        resolved := false
        mixed_devices := false
        wait_device: Device
        have_wait_device := false

        {
            sync.guard(&impl.future_mtx)
            for f in futures {
                if f.completed {continue}
                id := f.future.id
                if id == 0 {
                    // No operation: already complete.
                    f.completed = true
                    resolved = true
                    continue
                }
                pending, ok := impl.pending_futures[id]
                if !ok {
                    // Unknown ids have already been resolved.
                    f.completed = true
                    resolved = true
                    continue
                }
                if pending.poll && !pending.ready {
                    if dev, has_device := vk_future_wait_device(pending.userdata); has_device {
                        if !have_wait_device {
                            wait_device = dev
                            have_wait_device = true
                        } else if dev != wait_device {
                            mixed_devices = true
                        }
                    }
                    append(&to_wait, pending)
                    continue
                }
                delete_key(&impl.pending_futures, id)
                f.completed = true
                resolved = true
                append(&to_resolve, pending)
            }
        }
        // Callbacks may call back into the API; never run them under future_mtx.
        for pending in to_resolve {
            if pending.resolve != nil {
                pending.resolve(pending.userdata)
            }
        }
        if resolved {
            return .Success
        }
        if len(to_wait) == 0 || timeout_ns == 0 {
            return .Timed_Out
        }

        remaining := timeout_ns
        if timeout_ns != max(u64) {
            elapsed := u64(time.tick_since(start))
            if elapsed >= timeout_ns {
                return .Timed_Out
            }
            remaining = timeout_ns - elapsed
        }

        // Advance every pending future without blocking first, so a ready
        // future on another device is not hidden behind the first one.
        progressed := false
        for pending in to_wait {
            if pending.wait != nil && pending.wait(pending.userdata, 0) {
                progressed = true
            }
        }
        if progressed {
            continue
        }

        if mixed_devices {
            wait_slice := VK_FUTURE_MIXED_DEVICE_WAIT_SLICE
            if remaining < u64(wait_slice) {
                wait_slice = time.Duration(remaining)
            }
            sync.mutex_lock(&impl.future_mtx)
            sync.cond_wait_with_timeout(&impl.future_cond, &impl.future_mtx, wait_slice)
            sync.mutex_unlock(&impl.future_mtx)
            continue
        }

        first := to_wait[0]
        if first.wait == nil {
            return .Error
        }
        _ = first.wait(first.userdata, remaining)
    }
}

vk_instance_add_ref :: proc(instance: Instance, loc := #caller_location) {
    impl := vk_instance_get_impl(instance, loc)
    add_ref(impl, loc)
}

vk_instance_enumerate_adapters :: proc(
    instance: Instance,
    options: Instance_Enumerate_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Adapter {
    impl := vk_instance_get_impl(instance, loc)

    if options.backends != {} && .Vulkan not_in options.backends {
        return nil
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    device_count: u32
    res := vk.EnumeratePhysicalDevices(impl.vk_instance, &device_count, nil)
    if res != .SUCCESS {
        log.errorf("vk.EnumeratePhysicalDevices failed: %v", res)
        return nil
    }
    physical_devices := make([]vk.PhysicalDevice, device_count, ta)
    res = vk.EnumeratePhysicalDevices(impl.vk_instance, &device_count, raw_data(physical_devices))
    if res != .SUCCESS {
        log.errorf("vk.EnumeratePhysicalDevices failed: %v", res)
        return nil
    }

    adapters := make([dynamic]Adapter, 0, device_count, allocator)
    for pd in physical_devices {
        adapter, ok := vk_create_adapter(pd, instance, {}, loc)
        if !ok {
            continue
        }

        adapter_impl := new_clone(adapter, impl.allocator)
        init_ref(adapter_impl)
        append(&adapters, Adapter(adapter_impl))
    }

    return adapters[:]
}

vk_instance_release :: proc(instance: Instance, loc := #caller_location) {
    impl := vk_instance_get_impl(instance, loc)
    if release_ref(impl, loc) {
        context.allocator = impl.allocator

        if len(impl.pending_futures) > 0 {
            log.warnf("Leaked [%d] pending futures", len(impl.pending_futures))
        }
        delete(impl.pending_futures)

        if impl.vk_debug_messenger != {} {
            if impl.fp_destroy_debug_messenger != nil {
                impl.fp_destroy_debug_messenger(impl.vk_instance, impl.vk_debug_messenger, nil)
            } else {
                vk.DestroyDebugUtilsMessengerEXT(impl.vk_instance, impl.vk_debug_messenger, nil)
            }
        }
        vk.DestroyInstance(impl.vk_instance, nil)

        _ = vk_initialization(.Uninit)

        free(impl)
    }
}

// -----------------------------------------------------------------------------
// Procedures of Supported_Instance_Features
// -----------------------------------------------------------------------------

vk_supported_instance_features_free_members :: proc(
    features: []Instance_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}

// -----------------------------------------------------------------------------
// Procedures of Supported_WGSL_Language_Features
// -----------------------------------------------------------------------------

vk_supported_wgsl_language_features_free_members :: proc(
    features: []WGSL_Language_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}
