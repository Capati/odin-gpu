#+build js
#+vet explicit-allocators
package gpu

/*
WebGPU backend entry tables.

Static tables wire every WebGPU backend operation into the centralized backend
dispatch API, then expose the combined table and metadata callbacks through the
WebGPU registration entry.
*/

/*
Instance operations for the WebGPU backend.
*/
_WEBGPU_INSTANCE_API :: Backend_Instance_Api {
    process_events             = webgpu_instance_process_events,
    create_adapter             = webgpu_instance_create_adapter,
    enumerate_adapters         = webgpu_instance_enumerate_adapters,
    create_surface             = webgpu_instance_create_surface,
    get_wgsl_language_features = webgpu_instance_get_wgsl_language_features,
    has_wgsl_language_feature  = webgpu_instance_has_wgsl_language_feature,
    wait_any                   = webgpu_instance_wait_any,
    generate_report            = webgpu_generate_report,
    release                    = webgpu_instance_release,
}

/*
Adapter operations for the WebGPU backend.
*/
_WEBGPU_ADAPTER_API :: Backend_Adapter_Api {
    get_features                = webgpu_adapter_get_features,
    get_info                    = webgpu_adapter_get_info,
    info_free_members           = webgpu_adapter_info_free_members,
    get_limits                  = webgpu_adapter_get_limits,
    has_feature                 = webgpu_adapter_has_feature,
    create_device               = webgpu_adapter_create_device,
    get_label                   = webgpu_adapter_get_label,
    set_label                   = webgpu_adapter_set_label,
    add_ref                     = webgpu_adapter_add_ref,
    release                     = webgpu_adapter_release,
    texture_format_capabilities = webgpu_adapter_texture_format_capabilities,
}

/*
No-op frame-latency wait for the WebGPU backend.
*/
webgpu_surface_wait_frame :: proc(surface: Surface, loc := #caller_location) {}

/*
Surface operations for the WebGPU backend.
*/
_WEBGPU_SURFACE_API :: Backend_Surface_Api {
    get_capabilities          = webgpu_surface_get_capabilities,
    configure                 = webgpu_surface_configure,
    get_configuration         = webgpu_surface_get_configuration,
    unconfigure               = webgpu_surface_unconfigure,
    get_current_texture       = webgpu_surface_get_current_texture,
    present                   = webgpu_surface_present,
    wait_frame                = webgpu_surface_wait_frame,
    set_label                 = webgpu_surface_set_label,
    release                   = webgpu_surface_release,
    capabilities_free_members = webgpu_surface_capabilities_free_members,
}

/*
Device operations for the WebGPU backend.
*/
_WEBGPU_DEVICE_API :: Backend_Device_Api {
    poll                                                    = webgpu_device_poll,
    get_native_metal_device                                 = webgpu_device_get_native_metal_device,
    get_adapter                                             = webgpu_device_get_adapter,
    get_instance                                            = webgpu_device_get_instance,
    start_graphics_debugger_capture =
        webgpu_device_start_graphics_debugger_capture,
    stop_graphics_debugger_capture =
        webgpu_device_stop_graphics_debugger_capture,
    destroy                                                 = webgpu_device_destroy,
    get_adapter_info                                        = webgpu_device_get_adapter_info,
    get_features                                            = webgpu_device_get_features,
    get_limits                                              = webgpu_device_get_limits,
    get_lost_future                                         = webgpu_device_get_lost_future,
    get_queue                                               = webgpu_device_get_queue,
    has_feature                                             = webgpu_device_has_feature,
    pop_error_scope                                         = webgpu_device_pop_error_scope,
    push_error_scope                                        = webgpu_device_push_error_scope,
    backend                                                 = webgpu_device_backend,
    is_embedded                                             = webgpu_device_is_embedded,
    set_lost_callback                                       = webgpu_device_set_lost_callback,
    set_uncaptured_error_callback =
        webgpu_device_set_uncaptured_error_callback,
    get_label                                               = webgpu_device_get_label,
    set_label                                               = webgpu_device_set_label,
    add_ref                                                 = webgpu_device_add_ref,
    release                                                 = webgpu_device_release,
    create_buffer                                           = webgpu_device_create_buffer,
    buffer_destroy                                          = webgpu_buffer_destroy,
    buffer_flush_mapped_ranges                              = webgpu_buffer_flush_mapped_ranges,
    buffer_get_const_mapped_range                           = webgpu_buffer_get_const_mapped_range,
    buffer_get_mapped_range                                 = webgpu_buffer_get_mapped_range,
    buffer_get_map_state                                    = webgpu_buffer_get_map_state,
    buffer_get_size                                         = webgpu_buffer_get_size,
    buffer_get_usage                                        = webgpu_buffer_get_usage,
    buffer_map_async                                        = webgpu_buffer_map_async,
    buffer_map_sync                                         = webgpu_buffer_map_sync,
    buffer_read_mapped_range                                = webgpu_buffer_read_mapped_range,
    buffer_unmap                                            = webgpu_buffer_unmap,
    buffer_write_mapped_range                               = webgpu_buffer_write_mapped_range,
    buffer_get_label                                        = webgpu_buffer_get_label,
    buffer_set_label                                        = webgpu_buffer_set_label,
    buffer_add_ref                                          = webgpu_buffer_add_ref,
    buffer_release                                          = webgpu_buffer_release,
    buffer_get_internal_impl                                = webgpu_buffer_get_internal_impl,
    buffer_get_internal_impl_if_valid =
        webgpu_buffer_get_internal_impl_if_valid,
    create_texture                                          = webgpu_device_create_texture,
    texture_get_native_metal_texture =
        webgpu_texture_get_native_metal_texture,
    texture_create_view                                     = webgpu_texture_create_view,
    texture_destroy                                         = webgpu_texture_destroy,
    texture_get_depth_or_array_layers =
        webgpu_texture_get_depth_or_array_layers,
    texture_get_descriptor                                  = webgpu_texture_get_descriptor,
    texture_get_dimension                                   = webgpu_texture_get_dimension,
    texture_get_format                                      = webgpu_texture_get_format,
    texture_get_height                                      = webgpu_texture_get_height,
    texture_get_mip_level_count                             = webgpu_texture_get_mip_level_count,
    texture_get_sample_count                                = webgpu_texture_get_sample_count,
    texture_get_size                                        = webgpu_texture_get_size,
    texture_get_texture_binding_view_dimension =
        webgpu_texture_get_texture_binding_view_dimension,
    texture_get_usage                                       = webgpu_texture_get_usage,
    texture_get_width                                       = webgpu_texture_get_width,
    texture_get_label                                       = webgpu_texture_get_label,
    texture_set_label                                       = webgpu_texture_set_label,
    texture_add_ref                                         = webgpu_texture_add_ref,
    texture_release                                         = webgpu_texture_release,
    texture_get_internal_impl                               = webgpu_texture_get_internal_impl,
    texture_get_internal_impl_if_valid =
        webgpu_texture_get_internal_impl_if_valid,
    texture_view_get_texture                                = webgpu_texture_view_get_texture,
    texture_view_get_label                                  = webgpu_texture_view_get_label,
    texture_view_set_label                                  = webgpu_texture_view_set_label,
    texture_view_add_ref                                    = webgpu_texture_view_add_ref,
    texture_view_release                                    = webgpu_texture_view_release,
    texture_view_get_internal_impl                          = webgpu_texture_view_get_internal_impl,
    texture_view_get_internal_impl_if_valid =
        webgpu_texture_view_get_internal_impl_if_valid,
    create_query_set                                        = webgpu_device_create_query_set,
    query_set_destroy                                       = webgpu_query_set_destroy,
    query_set_get_count                                     = webgpu_query_set_get_count,
    query_set_get_type                                      = webgpu_query_set_get_type,
    query_set_get_label                                     = webgpu_query_set_get_label,
    query_set_set_label                                     = webgpu_query_set_set_label,
    query_set_add_ref                                       = webgpu_query_set_add_ref,
    query_set_release                                       = webgpu_query_set_release,
    query_set_get_internal_impl                             = webgpu_query_set_get_internal_impl,
    query_set_get_internal_impl_if_valid =
        webgpu_query_set_get_internal_impl_if_valid,
    create_sampler                                          = webgpu_device_create_sampler,
    sampler_get_label                                       = webgpu_sampler_get_label,
    sampler_set_label                                       = webgpu_sampler_set_label,
    sampler_add_ref                                         = webgpu_sampler_add_ref,
    sampler_release                                         = webgpu_sampler_release,
    sampler_get_internal_impl                               = webgpu_sampler_get_internal_impl,
    sampler_get_internal_impl_if_valid =
        webgpu_sampler_get_internal_impl_if_valid,
    create_shader_module                                    = webgpu_device_create_shader_module,
    create_shader_module_spirv =
        webgpu_device_create_shader_module_spirv,
    create_shader_module_trusted =
        webgpu_device_create_shader_module_trusted,
    shader_module_get_compilation_info =
        webgpu_shader_module_get_compilation_info,
    shader_module_get_label                                 = webgpu_shader_module_get_label,
    shader_module_set_label                                 = webgpu_shader_module_set_label,
    shader_module_add_ref                                   = webgpu_shader_module_add_ref,
    shader_module_release                                   = webgpu_shader_module_release,
    shader_module_get_internal_impl =
        webgpu_shader_module_get_internal_impl,
    shader_module_get_entry_point_io =
        webgpu_shader_module_get_entry_point_io,
    create_pipeline_layout                                  = webgpu_device_create_pipeline_layout,
    pipeline_layout_get_label                               = webgpu_pipeline_layout_get_label,
    pipeline_layout_set_label                               = webgpu_pipeline_layout_set_label,
    pipeline_layout_add_ref                                 = webgpu_pipeline_layout_add_ref,
    pipeline_layout_release                                 = webgpu_pipeline_layout_release,
    pipeline_layout_get_internal_impl =
        webgpu_pipeline_layout_get_internal_impl,
    create_compute_pipeline                                 = webgpu_device_create_compute_pipeline,
    create_compute_pipeline_async =
        webgpu_device_create_compute_pipeline_async,
    compute_pipeline_get_bind_group_layout =
        webgpu_compute_pipeline_get_bind_group_layout,
    compute_pipeline_get_label                              = webgpu_compute_pipeline_get_label,
    compute_pipeline_set_label                              = webgpu_compute_pipeline_set_label,
    compute_pipeline_add_ref                                = webgpu_compute_pipeline_add_ref,
    compute_pipeline_release                                = webgpu_compute_pipeline_release,
    create_render_pipeline                                  = webgpu_device_create_render_pipeline,
    create_render_pipeline_async =
        webgpu_device_create_render_pipeline_async,
    render_pipeline_get_bind_group_layout =
        webgpu_render_pipeline_get_bind_group_layout,
    render_pipeline_get_label                               = webgpu_render_pipeline_get_label,
    render_pipeline_set_label                               = webgpu_render_pipeline_set_label,
    render_pipeline_add_ref                                 = webgpu_render_pipeline_add_ref,
    render_pipeline_release                                 = webgpu_render_pipeline_release,
    create_ray_tracing_pipeline =
        webgpu_device_create_ray_tracing_pipeline,
    ray_tracing_pipeline_get_bind_group_layout =
        webgpu_ray_tracing_pipeline_get_bind_group_layout,
    ray_tracing_pipeline_get_label                          = webgpu_ray_tracing_pipeline_get_label,
    ray_tracing_pipeline_set_label                          = webgpu_ray_tracing_pipeline_set_label,
    ray_tracing_pipeline_add_ref                            = webgpu_ray_tracing_pipeline_add_ref,
    ray_tracing_pipeline_release                            = webgpu_ray_tracing_pipeline_release,
    create_bind_group_layout =
        webgpu_device_create_bind_group_layout,
    bind_group_layout_get_label                             = webgpu_bind_group_layout_get_label,
    bind_group_layout_set_label                             = webgpu_bind_group_layout_set_label,
    bind_group_layout_add_ref                               = webgpu_bind_group_layout_add_ref,
    bind_group_layout_release                               = webgpu_bind_group_layout_release,
    bind_group_layout_get_impl                              = webgpu_bind_group_layout_get_impl,
    create_bind_group                                       = webgpu_device_create_bind_group,
    bind_group_get_label                                    = webgpu_bind_group_get_label,
    bind_group_set_label                                    = webgpu_bind_group_set_label,
    bind_group_add_ref                                      = webgpu_bind_group_add_ref,
    bind_group_release                                      = webgpu_bind_group_release,
    bind_group_get_internal_impl                            = webgpu_bind_group_get_internal_impl,
    command_buffer_get_label                                = webgpu_command_buffer_get_label,
    command_buffer_set_label                                = webgpu_command_buffer_set_label,
    command_buffer_add_ref                                  = webgpu_command_buffer_add_ref,
    command_buffer_release                                  = webgpu_command_buffer_release,
    create_command_encoder                                  = webgpu_device_create_command_encoder,
    command_encoder_clear_texture                           = webgpu_command_encoder_clear_texture,
    command_encoder_begin_compute_pass =
        webgpu_command_encoder_begin_compute_pass,
    command_encoder_begin_render_pass =
        webgpu_command_encoder_begin_render_pass,
    command_encoder_clear_buffer                            = webgpu_command_encoder_clear_buffer,
    command_encoder_copy_buffer_to_buffer =
        webgpu_command_encoder_copy_buffer_to_buffer,
    command_encoder_copy_buffer_to_texture =
        webgpu_command_encoder_copy_buffer_to_texture,
    command_encoder_copy_texture_to_buffer =
        webgpu_command_encoder_copy_texture_to_buffer,
    command_encoder_copy_texture_to_texture =
        webgpu_command_encoder_copy_texture_to_texture,
    command_encoder_build_acceleration_structures =
        webgpu_command_encoder_build_acceleration_structures,
    command_encoder_update_acceleration_structures =
        webgpu_command_encoder_update_acceleration_structures,
    command_encoder_copy_acceleration_structure =
        webgpu_command_encoder_copy_acceleration_structure,
    command_encoder_write_acceleration_structure_properties =
        webgpu_command_encoder_write_acceleration_structure_properties,
    command_encoder_finish                                  = webgpu_command_encoder_finish,
    command_encoder_insert_debug_marker =
        webgpu_command_encoder_insert_debug_marker,
    command_encoder_pop_debug_group =
        webgpu_command_encoder_pop_debug_group,
    command_encoder_push_debug_group =
        webgpu_command_encoder_push_debug_group,
    command_encoder_resolve_query_set =
        webgpu_command_encoder_resolve_query_set,
    command_encoder_write_timestamp =
        webgpu_command_encoder_write_timestamp,
    command_encoder_get_label                               = webgpu_command_encoder_get_label,
    command_encoder_set_label                               = webgpu_command_encoder_set_label,
    command_encoder_add_ref                                 = webgpu_command_encoder_add_ref,
    command_encoder_release                                 = webgpu_command_encoder_release,
    compute_pass_begin_pipeline_statistics_query =
        webgpu_compute_pass_begin_pipeline_statistics_query,
    compute_pass_end_pipeline_statistics_query =
        webgpu_compute_pass_end_pipeline_statistics_query,
    compute_pass_write_timestamp                            = webgpu_compute_pass_write_timestamp,
    compute_pass_dispatch_workgroups =
        webgpu_compute_pass_dispatch_workgroups,
    compute_pass_dispatch_workgroups_indirect =
        webgpu_compute_pass_dispatch_workgroups_indirect,
    compute_pass_end                                        = webgpu_compute_pass_end,
    compute_pass_insert_debug_marker =
        webgpu_compute_pass_insert_debug_marker,
    compute_pass_pop_debug_group                            = webgpu_compute_pass_pop_debug_group,
    compute_pass_push_debug_group                           = webgpu_compute_pass_push_debug_group,
    compute_pass_set_bind_group                             = webgpu_compute_pass_set_bind_group,
    compute_pass_set_immediates                             = webgpu_compute_pass_set_immediates,
    compute_pass_set_pipeline                               = webgpu_compute_pass_set_pipeline,
    compute_pass_get_label                                  = webgpu_compute_pass_get_label,
    compute_pass_set_label                                  = webgpu_compute_pass_set_label,
    compute_pass_add_ref                                    = webgpu_compute_pass_add_ref,
    compute_pass_release                                    = webgpu_compute_pass_release,
    render_pass_multi_draw_indirect =
        webgpu_render_pass_multi_draw_indirect,
    render_pass_multi_draw_indexed_indirect =
        webgpu_render_pass_multi_draw_indexed_indirect,
    render_pass_multi_draw_indirect_count =
        webgpu_render_pass_multi_draw_indirect_count,
    render_pass_multi_draw_indexed_indirect_count =
        webgpu_render_pass_multi_draw_indexed_indirect_count,
    render_pass_begin_pipeline_statistics_query =
        webgpu_render_pass_begin_pipeline_statistics_query,
    render_pass_end_pipeline_statistics_query =
        webgpu_render_pass_end_pipeline_statistics_query,
    render_pass_write_timestamp                             = webgpu_render_pass_write_timestamp,
    render_pass_begin_occlusion_query =
        webgpu_render_pass_begin_occlusion_query,
    render_pass_draw                                        = webgpu_render_pass_draw,
    render_pass_draw_indexed                                = webgpu_render_pass_draw_indexed,
    render_pass_draw_indexed_indirect =
        webgpu_render_pass_draw_indexed_indirect,
    render_pass_draw_indirect                               = webgpu_render_pass_draw_indirect,
    render_pass_draw_mesh_tasks                             = webgpu_render_pass_draw_mesh_tasks,
    render_pass_draw_mesh_tasks_indirect =
        webgpu_render_pass_draw_mesh_tasks_indirect,
    render_pass_end                                         = webgpu_render_pass_end,
    render_pass_end_occlusion_query =
        webgpu_render_pass_end_occlusion_query,
    render_pass_execute_bundles                             = webgpu_render_pass_execute_bundles,
    render_pass_insert_debug_marker =
        webgpu_render_pass_insert_debug_marker,
    render_pass_pop_debug_group                             = webgpu_render_pass_pop_debug_group,
    render_pass_push_debug_group                            = webgpu_render_pass_push_debug_group,
    render_pass_set_bind_group                              = webgpu_render_pass_set_bind_group,
    render_pass_set_blend_constant                          = webgpu_render_pass_set_blend_constant,
    render_pass_set_immediates                              = webgpu_render_pass_set_immediates,
    render_pass_set_index_buffer                            = webgpu_render_pass_set_index_buffer,
    render_pass_set_pipeline                                = webgpu_render_pass_set_pipeline,
    render_pass_set_scissor_rect                            = webgpu_render_pass_set_scissor_rect,
    render_pass_set_stencil_reference =
        webgpu_render_pass_set_stencil_reference,
    render_pass_set_vertex_buffer                           = webgpu_render_pass_set_vertex_buffer,
    render_pass_set_viewport                                = webgpu_render_pass_set_viewport,
    render_pass_get_label                                   = webgpu_render_pass_get_label,
    render_pass_set_label                                   = webgpu_render_pass_set_label,
    render_pass_add_ref                                     = webgpu_render_pass_add_ref,
    render_pass_release                                     = webgpu_render_pass_release,
    render_pass_get_internal_impl                           = webgpu_render_pass_get_internal_impl,
    render_pass_get_internal_impl_if_valid =
        webgpu_render_pass_get_internal_impl_if_valid,
    create_render_bundle_encoder =
        webgpu_device_create_render_bundle_encoder,
    render_bundle_get_label                                 = webgpu_render_bundle_get_label,
    render_bundle_set_label                                 = webgpu_render_bundle_set_label,
    render_bundle_add_ref                                   = webgpu_render_bundle_add_ref,
    render_bundle_release                                   = webgpu_render_bundle_release,
    render_bundle_get_internal_impl =
        webgpu_render_bundle_get_internal_impl,
    render_bundle_get_internal_impl_if_valid =
        webgpu_render_bundle_get_internal_impl_if_valid,
    render_bundle_encoder_draw                              = webgpu_render_bundle_encoder_draw,
    render_bundle_encoder_draw_indexed =
        webgpu_render_bundle_encoder_draw_indexed,
    render_bundle_encoder_draw_indexed_indirect =
        webgpu_render_bundle_encoder_draw_indexed_indirect,
    render_bundle_encoder_draw_indirect =
        webgpu_render_bundle_encoder_draw_indirect,
    render_bundle_encoder_finish                            = webgpu_render_bundle_encoder_finish,
    render_bundle_encoder_insert_debug_marker =
        webgpu_render_bundle_encoder_insert_debug_marker,
    render_bundle_encoder_pop_debug_group =
        webgpu_render_bundle_encoder_pop_debug_group,
    render_bundle_encoder_push_debug_group =
        webgpu_render_bundle_encoder_push_debug_group,
    render_bundle_encoder_set_bind_group =
        webgpu_render_bundle_encoder_set_bind_group,
    render_bundle_encoder_set_immediates =
        webgpu_render_bundle_encoder_set_immediates,
    render_bundle_encoder_set_index_buffer =
        webgpu_render_bundle_encoder_set_index_buffer,
    render_bundle_encoder_set_pipeline =
        webgpu_render_bundle_encoder_set_pipeline,
    render_bundle_encoder_set_vertex_buffer =
        webgpu_render_bundle_encoder_set_vertex_buffer,
    render_bundle_encoder_get_label =
        webgpu_render_bundle_encoder_get_label,
    render_bundle_encoder_set_label =
        webgpu_render_bundle_encoder_set_label,
    render_bundle_encoder_add_ref                           = webgpu_render_bundle_encoder_add_ref,
    render_bundle_encoder_release                           = webgpu_render_bundle_encoder_release,
    create_blas                                             = webgpu_device_create_blas,
    create_blas_copy                                        = webgpu_device_create_blas_copy,
    blas_get_storage_size                                   = webgpu_blas_get_storage_size,
    blas_get_label                                          = webgpu_blas_get_label,
    blas_set_label                                          = webgpu_blas_set_label,
    blas_add_ref                                            = webgpu_blas_add_ref,
    blas_release                                            = webgpu_blas_release,
    create_tlas                                             = webgpu_device_create_tlas,
    create_tlas_copy                                        = webgpu_device_create_tlas_copy,
    tlas_get_storage_size                                   = webgpu_tlas_get_storage_size,
    tlas_get_label                                          = webgpu_tlas_get_label,
    tlas_set_label                                          = webgpu_tlas_set_label,
    tlas_add_ref                                            = webgpu_tlas_add_ref,
    tlas_release                                            = webgpu_tlas_release,
    command_encoder_begin_ray_tracing_pass =
        webgpu_command_encoder_begin_ray_tracing_pass,
    ray_tracing_pass_set_pipeline                           = webgpu_ray_tracing_pass_set_pipeline,
    ray_tracing_pass_set_bind_group =
        webgpu_ray_tracing_pass_set_bind_group,
    ray_tracing_pass_set_immediates =
        webgpu_ray_tracing_pass_set_immediates,
    ray_tracing_pass_trace_rays                             = webgpu_ray_tracing_pass_trace_rays,
    ray_tracing_pass_trace_rays_indirect =
        webgpu_ray_tracing_pass_trace_rays_indirect,
    ray_tracing_pass_end                                    = webgpu_ray_tracing_pass_end,
    ray_tracing_pass_insert_debug_marker =
        webgpu_ray_tracing_pass_insert_debug_marker,
    ray_tracing_pass_push_debug_group =
        webgpu_ray_tracing_pass_push_debug_group,
    ray_tracing_pass_pop_debug_group =
        webgpu_ray_tracing_pass_pop_debug_group,
    ray_tracing_pass_get_label                              = webgpu_ray_tracing_pass_get_label,
    ray_tracing_pass_set_label                              = webgpu_ray_tracing_pass_set_label,
    ray_tracing_pass_add_ref                                = webgpu_ray_tracing_pass_add_ref,
    ray_tracing_pass_release                                = webgpu_ray_tracing_pass_release,
    create_external_texture                                 = webgpu_device_create_external_texture,
    external_texture_set_label                              = webgpu_external_texture_set_label,
    external_texture_add_ref                                = webgpu_external_texture_add_ref,
    external_texture_release                                = webgpu_external_texture_release,
}

/*
Queue operations for the WebGPU backend.
*/
_WEBGPU_QUEUE_API :: Backend_Queue_Api {
    submit_for_index               = webgpu_queue_submit_for_index,
    get_timestamp_period           = webgpu_queue_get_timestamp_period,
    get_native_metal_command_queue = webgpu_queue_get_native_metal_command_queue,
    on_submitted_work_done         = webgpu_queue_on_submitted_work_done,
    submit                         = webgpu_queue_submit,
    write_buffer_raw               = webgpu_queue_write_buffer_raw,
    write_texture                  = webgpu_queue_write_texture,
    get_label                      = webgpu_queue_get_label,
    set_label                      = webgpu_queue_set_label,
    add_ref                        = webgpu_queue_add_ref,
    release                        = webgpu_queue_release,
}

/*
Entry table for the WebGPU backend.
*/
_WEBGPU_API :: Backend_Api {
    backend  = .WebGPU,
    instance = _WEBGPU_INSTANCE_API,
    adapter  = _WEBGPU_ADAPTER_API,
    surface  = _WEBGPU_SURFACE_API,
    device   = _WEBGPU_DEVICE_API,
    queue    = _WEBGPU_QUEUE_API,
}

/*
Static registration record for the WebGPU backend.
*/
@rodata
_webgpu_entry := Backend_Entry {
    backend         = .WebGPU,
    api             = _WEBGPU_API,
    is_embedded     = false,
    get_features    = webgpu_get_instance_features,
    get_limits      = webgpu_get_instance_limits,
    has_feature     = webgpu_has_instance_feature,
    create_instance = webgpu_create_backend_instance,
}
