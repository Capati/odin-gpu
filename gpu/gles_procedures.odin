#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

gles_set_procedures :: proc "contextless" (allocator: runtime.Allocator = {}) {
    // Global procedures
    get_instance_features = gles_get_instance_features
    get_instance_limits = gles_get_instance_limits
    has_instance_feature = gles_has_instance_feature

    // Procedures of Adapter
    adapter_get_features = gles_adapter_get_features
    adapter_get_info = gles_adapter_get_info
    adapter_info_free_members = gles_adapter_info_free_members
    adapter_get_limits = gles_adapter_get_limits
    adapter_has_feature = gles_adapter_has_feature
    adapter_create_device = gles_adapter_create_device
    adapter_get_label = gles_adapter_get_label
    adapter_set_label = gles_adapter_set_label
    adapter_add_ref = gles_adapter_add_ref
    adapter_release = gles_adapter_release
    _adapter_get_internal_impl = gles_adapter_get_internal_impl
    _adapter_texture_format_capabilities = gles_adapter_texture_format_capabilities

    // Procedures of Bind_Group
    bind_group_get_label = gles_bind_group_get_label
    bind_group_set_label = gles_bind_group_set_label
    bind_group_add_ref = gles_bind_group_add_ref
    bind_group_release = gles_bind_group_release
    _bind_group_get_internal_impl = gles_bind_group_get_internal_impl

    // Procedures of Blas / Tlas
    device_create_blas_copy = gles_create_blas_copy
    blas_get_storage_size = gles_blas_get_storage_size
    blas_get_label = gles_blas_get_label
    blas_set_label = gles_blas_set_label
    blas_add_ref = gles_blas_add_ref
    blas_release = gles_blas_release
    device_create_tlas_copy = gles_create_tlas_copy
    tlas_get_storage_size = gles_tlas_get_storage_size
    tlas_get_label = gles_tlas_get_label
    tlas_set_label = gles_tlas_set_label
    tlas_add_ref = gles_tlas_add_ref
    tlas_release = gles_tlas_release

    // Procedures of Bind_Group_Layout
    bind_group_layout_get_label = gles_bind_group_layout_get_label
    bind_group_layout_set_label = gles_bind_group_layout_set_label
    bind_group_layout_add_ref = gles_bind_group_layout_add_ref
    bind_group_layout_release = gles_bind_group_layout_release
    _bind_group_layout_get_impl = gles_bind_group_layout_get_internal_impl

    // Procedures of Buffer
    buffer_destroy = gles_buffer_destroy
    buffer_flush_mapped_ranges = gles_buffer_flush_mapped_ranges
    buffer_get_const_mapped_range = gles_buffer_get_const_mapped_range
    buffer_get_map_state = gles_buffer_get_map_state
    buffer_get_mapped_range = gles_buffer_get_mapped_range
    buffer_get_size = gles_buffer_get_size
    buffer_get_usage = gles_buffer_get_usage
    buffer_map_async = gles_buffer_map_async
    buffer_map_sync = gles_buffer_map_sync
    buffer_read_mapped_range = gles_buffer_read_mapped_range
    buffer_get_label = gles_buffer_get_label
    buffer_set_label = gles_buffer_set_label
    buffer_unmap = gles_buffer_unmap
    buffer_write_mapped_range = gles_buffer_write_mapped_range
    buffer_add_ref = gles_buffer_add_ref
    buffer_release = gles_buffer_release
    _buffer_get_internal_impl = gles_buffer_get_internal_impl

    // Procedures of Command_Buffer
    command_buffer_get_label = gles_command_buffer_get_label
    command_buffer_set_label = gles_command_buffer_set_label
    command_buffer_add_ref = gles_command_buffer_add_ref
    command_buffer_release = gles_command_buffer_release
    _command_buffer_get_impl = gles_command_buffer_get_internal_impl
    _command_buffer_arena_allocator = gles_command_buffer_arena_allocator

    // Procedures of Command_Encoder
    command_encoder_begin_compute_pass = gles_command_encoder_begin_compute_pass
    command_encoder_begin_ray_tracing_pass = gles_command_encoder_begin_ray_tracing_pass
    command_encoder_begin_render_pass = gles_command_encoder_begin_render_pass
    command_encoder_build_acceleration_structures =
        gles_command_encoder_build_acceleration_structures
    command_encoder_clear_buffer = gles_command_encoder_clear_buffer
    command_encoder_clear_texture = gles_command_encoder_clear_texture
    command_encoder_copy_acceleration_structure = gles_command_encoder_copy_acceleration_structure
    command_encoder_update_acceleration_structures =
        gles_command_encoder_update_acceleration_structures
    command_encoder_copy_buffer_to_buffer = gles_command_encoder_copy_buffer_to_buffer
    command_encoder_copy_buffer_to_texture = gles_command_encoder_copy_buffer_to_texture
    command_encoder_copy_texture_to_buffer = gles_command_encoder_copy_texture_to_buffer
    command_encoder_copy_texture_to_texture = gles_command_encoder_copy_texture_to_texture
    command_encoder_finish = gles_command_encoder_finish
    command_encoder_get_label = gles_command_encoder_get_label
    command_encoder_insert_debug_marker = gles_command_encoder_insert_debug_marker
    command_encoder_pop_debug_group = gles_command_encoder_pop_debug_group
    command_encoder_push_debug_group = gles_command_encoder_push_debug_group
    command_encoder_resolve_query_set = gles_command_encoder_resolve_query_set
    command_encoder_set_label = gles_command_encoder_set_label
    command_encoder_write_timestamp = gles_command_encoder_write_timestamp
    command_encoder_write_acceleration_structure_properties =
        gles_command_encoder_write_acceleration_structure_properties
    command_encoder_add_ref = gles_command_encoder_add_ref
    command_encoder_release = gles_command_encoder_release
    _command_encoder_get_internal_impl = gles_command_encoder_get_internal_impl
    _command_encoder_clear_buffer = gles_command_encoder_clear_buffer_internal
    _command_encoder_arena_allocator = gles_command_encoder_arena_allocator
    _command_encoder_transition_buffers = gles_command_encoder_transition_buffers

    // Procedures of Compute_Pass
    compute_pass_begin_pipeline_statistics_query =
        gles_compute_pass_begin_pipeline_statistics_query
    compute_pass_dispatch_workgroups = gles_compute_pass_dispatch_workgroups
    compute_pass_dispatch_workgroups_indirect = gles_compute_pass_dispatch_workgroups_indirect
    compute_pass_end = gles_compute_pass_end
    compute_pass_end_pipeline_statistics_query = gles_compute_pass_end_pipeline_statistics_query
    compute_pass_get_label = gles_compute_pass_get_label
    compute_pass_insert_debug_marker = gles_compute_pass_insert_debug_marker
    compute_pass_pop_debug_group = gles_compute_pass_pop_debug_group
    compute_pass_push_debug_group = gles_compute_pass_push_debug_group
    compute_pass_set_bind_group = gles_compute_pass_set_bind_group
    compute_pass_set_immediates = gles_compute_pass_set_immediates
    compute_pass_set_label = gles_compute_pass_set_label
    compute_pass_set_pipeline = gles_compute_pass_set_pipeline
    compute_pass_write_timestamp = gles_compute_pass_write_timestamp
    compute_pass_add_ref = gles_compute_pass_add_ref
    compute_pass_release = gles_compute_pass_release
    _compute_pass_get_internal_impl = gles_compute_pass_get_internal_impl

    // Procedures of Compute_Pipeline
    compute_pipeline_get_bind_group_layout = gles_compute_pipeline_get_bind_group_layout
    compute_pipeline_get_label = gles_compute_pipeline_get_label
    compute_pipeline_set_label = gles_compute_pipeline_set_label
    compute_pipeline_add_ref = gles_compute_pipeline_add_ref
    compute_pipeline_release = gles_compute_pipeline_release
    _compute_pipeline_get_internal_impl = gles_compute_pipeline_get_internal_impl

    // Procedures of Ray_Tracing_Pipeline
    ray_tracing_pipeline_get_bind_group_layout = gles_ray_tracing_pipeline_get_bind_group_layout
    ray_tracing_pipeline_get_label = gles_ray_tracing_pipeline_get_label
    ray_tracing_pipeline_set_label = gles_ray_tracing_pipeline_set_label
    ray_tracing_pipeline_add_ref = gles_ray_tracing_pipeline_add_ref
    ray_tracing_pipeline_release = gles_ray_tracing_pipeline_release

    // Procedures of Ray_Tracing_Pass_Encoder
    ray_tracing_pass_add_ref = gles_ray_tracing_pass_add_ref
    ray_tracing_pass_end = gles_ray_tracing_pass_end
    ray_tracing_pass_get_label = gles_ray_tracing_pass_get_label
    ray_tracing_pass_insert_debug_marker = gles_ray_tracing_pass_insert_debug_marker
    ray_tracing_pass_pop_debug_group = gles_ray_tracing_pass_pop_debug_group
    ray_tracing_pass_push_debug_group = gles_ray_tracing_pass_push_debug_group
    ray_tracing_pass_release = gles_ray_tracing_pass_release
    ray_tracing_pass_set_bind_group = gles_ray_tracing_pass_set_bind_group
    ray_tracing_pass_set_immediates = gles_ray_tracing_pass_set_immediates
    ray_tracing_pass_set_label = gles_ray_tracing_pass_set_label
    ray_tracing_pass_set_pipeline = gles_ray_tracing_pass_set_pipeline
    ray_tracing_pass_trace_rays = gles_ray_tracing_pass_trace_rays
    ray_tracing_pass_trace_rays_indirect = gles_ray_tracing_pass_trace_rays_indirect

    // Procedures of Device
    device_get_adapter = gles_device_get_adapter
    device_get_instance = gles_device_get_instance
    device_get_features = gles_device_get_features
    device_get_limits = gles_device_get_limits
    device_has_feature = gles_device_has_feature
    device_create_bind_group = gles_create_bind_group
    device_create_bind_group_layout = gles_create_bind_group_layout
    device_create_blas_copy = gles_create_blas_copy
    device_create_blas = gles_create_blas
    device_create_buffer = gles_create_buffer
    device_create_command_encoder = gles_create_command_encoder
    device_create_compute_pipeline = gles_create_compute_pipeline
    device_create_compute_pipeline_async = gles_create_compute_pipeline_async
    device_create_external_texture = gles_create_external_texture
    device_create_pipeline_layout = gles_create_pipeline_layout
    device_create_query_set = gles_create_query_set
    device_create_ray_tracing_pipeline = gles_create_ray_tracing_pipeline
    device_create_render_bundle_encoder = gles_create_render_bundle_encoder
    device_create_render_pipeline = gles_create_render_pipeline
    device_create_render_pipeline_async = gles_create_render_pipeline_async
    device_create_sampler = gles_create_sampler
    device_create_tlas_copy = gles_create_tlas_copy
    device_create_tlas = gles_create_tlas
    device_create_shader_module = gles_create_shader_module
    device_create_shader_module_spirv = gles_create_shader_module_spirv
    device_create_shader_module_trusted = gles_create_shader_module_trusted
    device_create_texture = gles_create_texture
    device_start_graphics_debugger_capture = gles_device_start_graphics_debugger_capture
    device_stop_graphics_debugger_capture = gles_device_stop_graphics_debugger_capture
    device_destroy = gles_device_destroy
    device_get_adapter_info = gles_device_get_adapter_info
    device_get_lost_future = gles_device_get_lost_future
    device_get_queue = gles_device_get_queue
    device_poll = gles_device_poll
    device_get_native_metal_device = gles_device_get_native_metal_device
    device_pop_error_scope = gles_device_pop_error_scope
    device_push_error_scope = gles_device_push_error_scope
    device_backend = gles_device_backend
    device_is_embedded = gles_device_is_embedded
    device_get_label = gles_device_get_label
    device_set_label = gles_device_set_label
    device_set_lost_callback = gles_device_set_lost_callback
    device_set_uncaptured_error_callback = gles_device_set_uncaptured_error_callback
    device_add_ref = gles_device_add_ref
    device_release = gles_device_release
    _device_get_internal_impl = gles_device_get_internal_impl
    _device_capture_error_scope = gles_device_capture_error_scope

    // Procedures of External_Texture
    external_texture_set_label = gles_external_texture_set_label
    external_texture_add_ref = gles_external_texture_add_ref
    external_texture_release = gles_external_texture_release

    // Procedures of Instance
    instance_create_surface = gles_instance_create_surface
    instance_get_wgsl_language_features = gles_instance_get_wgsl_language_features
    instance_has_wgsl_language_feature = gles_instance_has_wgsl_language_feature
    instance_process_events = gles_instance_process_events
    instance_create_adapter = gles_instance_create_adapter
    instance_enumerate_adapters = gles_instance_enumerate_adapters
    instance_wait_any = gles_instance_wait_any
    instance_backend = gles_instance_backend
    instance_is_embedded = gles_instance_is_embedded
    instance_get_label = gles_instance_get_label
    instance_set_label = gles_instance_set_label
    instance_add_ref = gles_instance_add_ref
    instance_release = gles_instance_release
    generate_report = gles_generate_report
    _instance_get_internal_impl = gles_instance_get_internal_impl

    // Procedures of Pipeline_Layout
    pipeline_layout_get_label = gles_pipeline_layout_get_label
    pipeline_layout_set_label = gles_pipeline_layout_set_label
    pipeline_layout_add_ref = gles_pipeline_layout_add_ref
    pipeline_layout_release = gles_pipeline_layout_release
    _pipeline_layout_get_internal_impl = gles_pipeline_layout_get_internal_impl

    // Procedures of Query_Set
    query_set_destroy = gles_query_set_destroy
    query_set_get_count = gles_query_set_get_count
    query_set_get_label = gles_query_set_get_label
    query_set_get_type = gles_query_set_get_type
    query_set_set_label = gles_query_set_set_label
    query_set_add_ref = gles_query_set_add_ref
    query_set_release = gles_query_set_release
    _query_set_get_internal_impl = gles_query_set_get_internal_impl

    // Procedures of Queue
    queue_on_submitted_work_done = gles_queue_on_submitted_work_done
    queue_get_timestamp_period = gles_queue_get_timestamp_period
    queue_get_native_metal_command_queue = gles_queue_get_native_metal_command_queue
    queue_get_label = gles_queue_get_label
    queue_set_label = gles_queue_set_label
    queue_submit = gles_queue_submit
    queue_submit_for_index = gles_queue_submit_for_index
    queue_write_buffer_raw = gles_queue_write_buffer_raw
    queue_write_texture = gles_queue_write_texture
    queue_add_ref = gles_queue_add_ref
    queue_release = gles_queue_release
    _queue_get_internal_impl = gles_queue_get_internal_impl

    // Procedures of Render_Bundle
    render_bundle_get_label = gles_render_bundle_get_label
    render_bundle_set_label = gles_render_bundle_set_label
    render_bundle_add_ref = gles_render_bundle_add_ref
    render_bundle_release = gles_render_bundle_release
    _render_bundle_get_internal_impl = gles_render_bundle_get_internal_impl

    // Procedures of Render_Bundle_Encoder
    render_bundle_encoder_draw = gles_render_bundle_encoder_draw
    render_bundle_encoder_draw_indexed = gles_render_bundle_encoder_draw_indexed
    render_bundle_encoder_draw_indexed_indirect =
        gles_render_bundle_encoder_draw_indexed_indirect_wrapper
    render_bundle_encoder_draw_indirect = gles_render_bundle_encoder_draw_indirect_wrapper
    render_bundle_encoder_finish = gles_render_bundle_encoder_finish
    render_bundle_encoder_get_label = gles_render_bundle_encoder_get_label
    render_bundle_encoder_insert_debug_marker = gles_render_bundle_encoder_insert_debug_marker
    render_bundle_encoder_pop_debug_group = gles_render_bundle_encoder_pop_debug_group
    render_bundle_encoder_push_debug_group = gles_render_bundle_encoder_push_debug_group
    render_bundle_encoder_set_bind_group = gles_render_bundle_encoder_set_bind_group
    render_bundle_encoder_set_immediates = gles_render_bundle_encoder_set_immediates
    render_bundle_encoder_set_index_buffer = gles_render_bundle_encoder_set_index_buffer
    render_bundle_encoder_set_label = gles_render_bundle_encoder_set_label
    render_bundle_encoder_set_pipeline = gles_render_bundle_encoder_set_pipeline
    render_bundle_encoder_set_vertex_buffer = gles_render_bundle_encoder_set_vertex_buffer
    render_bundle_encoder_add_ref = gles_render_bundle_encoder_add_ref
    render_bundle_encoder_release = gles_render_bundle_encoder_release
    _render_bundle_encoder_get_internal_impl = gles_render_bundle_encoder_get_internal_impl

    // Procedures of Render_Pass
    render_pass_begin_occlusion_query = gles_render_pass_begin_occlusion_query
    render_pass_begin_pipeline_statistics_query = gles_render_pass_begin_pipeline_statistics_query
    render_pass_draw = gles_render_pass_draw
    render_pass_draw_indexed = gles_render_pass_draw_indexed
    render_pass_draw_indexed_indirect = gles_render_pass_draw_indexed_indirect
    render_pass_draw_indirect = gles_render_pass_draw_indirect
    render_pass_draw_mesh_tasks = gles_render_pass_draw_mesh_tasks
    render_pass_draw_mesh_tasks_indirect = gles_render_pass_draw_mesh_tasks_indirect
    render_pass_multi_draw_indirect = gles_render_pass_multi_draw_indirect
    render_pass_multi_draw_indexed_indirect = gles_render_pass_multi_draw_indexed_indirect
    render_pass_multi_draw_indirect_count = gles_render_pass_multi_draw_indirect_count
    render_pass_multi_draw_indexed_indirect_count =
        gles_render_pass_multi_draw_indexed_indirect_count
    render_pass_end = gles_render_pass_end
    render_pass_end_occlusion_query = gles_render_pass_end_occlusion_query
    render_pass_end_pipeline_statistics_query = gles_render_pass_end_pipeline_statistics_query
    render_pass_write_timestamp = gles_render_pass_write_timestamp
    render_pass_execute_bundles = gles_render_pass_execute_bundles
    render_pass_get_label = gles_render_pass_get_label
    render_pass_insert_debug_marker = gles_render_pass_insert_debug_marker
    render_pass_pop_debug_group = gles_render_pass_pop_debug_group
    render_pass_push_debug_group = gles_render_pass_push_debug_group
    render_pass_set_bind_group = gles_render_pass_set_bind_group
    render_pass_set_blend_constant = gles_render_pass_set_blend_constant
    render_pass_set_immediates = gles_render_pass_set_immediates
    render_pass_set_index_buffer = gles_render_pass_set_index_buffer
    render_pass_set_label = gles_render_pass_set_label
    render_pass_set_pipeline = gles_render_pass_set_pipeline
    render_pass_set_scissor_rect = gles_render_pass_set_scissor_rect
    render_pass_set_stencil_reference = gles_render_pass_set_stencil_reference
    render_pass_set_vertex_buffer = gles_render_pass_set_vertex_buffer
    render_pass_set_viewport = gles_render_pass_set_viewport
    render_pass_add_ref = gles_render_pass_add_ref
    render_pass_release = gles_render_pass_release
    _render_pass_get_internal_impl = gles_render_pass_get_internal_impl

    // Procedures of Render_Pipeline
    render_pipeline_get_bind_group_layout = gles_render_pipeline_get_bind_group_layout
    render_pipeline_get_label = gles_render_pipeline_get_label
    render_pipeline_set_label = gles_render_pipeline_set_label
    render_pipeline_add_ref = gles_render_pipeline_add_ref
    render_pipeline_release = gles_render_pipeline_release
    _render_pipeline_get_internal_impl = gles_render_pipeline_get_internal_impl

    // Procedures of Sampler
    sampler_get_label = gles_sampler_get_label
    sampler_set_label = gles_sampler_set_label
    sampler_add_ref = gles_sampler_add_ref
    sampler_release = gles_sampler_release
    _sampler_get_internal_impl = gles_sampler_get_internal_impl

    // Procedures of Shader_Module
    shader_module_get_compilation_info = gles_shader_module_get_compilation_info
    shader_module_get_label = gles_shader_module_get_label
    shader_module_set_label = gles_shader_module_set_label
    shader_module_add_ref = gles_shader_module_add_ref
    shader_module_release = gles_shader_module_release
    _shader_module_get_internal_impl = gles_shader_module_get_internal_impl

    // Procedures of Surface
    surface_configure = gles_surface_configure
    surface_get_configuration = gles_surface_get_configuration
    surface_get_capabilities = gles_surface_get_capabilities
    surface_capabilities_free_members = gles_surface_capabilities_free_members
    surface_get_current_texture = gles_surface_get_current_texture
    surface_present = gles_surface_present
    surface_set_label = gles_surface_set_label
    surface_unconfigure = gles_surface_unconfigure
    surface_add_ref = gles_surface_add_ref
    surface_release = gles_surface_release
    surface_texture_present = gles_surface_texture_present
    _surface_get_internal_impl = gles_surface_get_internal_impl

    // Procedures of Texture
    texture_create_view = gles_texture_create_view
    texture_destroy = gles_texture_destroy
    texture_get_depth_or_array_layers = gles_texture_get_depth_or_array_layers
    texture_get_descriptor = gles_texture_get_descriptor
    texture_get_dimension = gles_texture_get_dimension
    texture_get_format = gles_texture_get_format
    texture_get_height = gles_texture_get_height
    texture_get_label = gles_texture_get_label
    texture_get_mip_level_count = gles_texture_get_mip_level_count
    texture_get_sample_count = gles_texture_get_sample_count
    texture_get_size = gles_texture_get_size
    texture_get_texture_binding_view_dimension = gles_texture_get_texture_binding_view_dimension
    texture_get_native_metal_texture = gles_texture_get_native_metal_texture
    texture_get_usage = gles_texture_get_usage
    texture_get_width = gles_texture_get_width
    texture_set_label = gles_texture_set_label
    texture_add_ref = gles_texture_add_ref
    texture_release = gles_texture_release
    _texture_get_internal_impl = gles_texture_get_internal_impl

    // Procedures of Texture_View
    texture_view_get_label = gles_texture_view_get_label
    texture_view_get_texture = gles_texture_view_get_texture
    texture_view_set_label = gles_texture_view_set_label
    texture_view_add_ref = gles_texture_view_add_ref
    texture_view_release = gles_texture_view_release
    _texture_view_get_internal_impl = gles_texture_view_get_internal_impl

    // Procedures of supported feature helpers
    supported_instance_features_free_members = gles_supported_instance_features_free_members
    supported_wgsl_language_features_free_members =
        gles_supported_wgsl_language_features_free_members
    _ = allocator
}
