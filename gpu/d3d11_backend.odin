#+build windows
#+vet explicit-allocators
package gpu

/*
D3D11 backend entry tables.

Static tables wire every D3D11 backend operation into the centralized backend
dispatch API, then expose the combined table through the D3D11 backend
registration entry.
*/

/*
Instance operations for the D3D11 backend.

Entries resolve the D3D11 instance payload through the core instance entry
list.
*/
_D3D11_INSTANCE_API :: Backend_Instance_Api {
    process_events             = d3d11_instance_process_events,
    create_adapter             = d3d11_instance_create_adapter,
    enumerate_adapters         = d3d11_instance_enumerate_adapters,
    create_surface             = d3d11_instance_create_surface,
    get_wgsl_language_features = d3d11_instance_get_wgsl_language_features,
    has_wgsl_language_feature  = d3d11_instance_has_wgsl_language_feature,
    generate_report            = d3d11_generate_report,
    release                    = d3d11_release_backend_instance,
}

/*
Adapter operations for the D3D11 backend.
*/
_D3D11_ADAPTER_API :: Backend_Adapter_Api {
    get_features               = d3d11_adapter_get_features,
    get_info                   = d3d11_adapter_get_info,
    info_free_members          = d3d11_adapter_info_free_members,
    get_limits                 = d3d11_adapter_get_limits,
    has_feature                = d3d11_adapter_has_feature,
    create_device              = d3d11_adapter_create_device,
    get_label                  = d3d11_adapter_get_label,
    set_label                  = d3d11_adapter_set_label,
    add_ref                    = d3d11_adapter_add_ref,
    release                    = d3d11_adapter_release,
    texture_format_capabilities = d3d11_adapter_texture_format_capabilities,
}

/*
Surface operations for the D3D11 backend.
*/
_D3D11_SURFACE_API :: Backend_Surface_Api {
    get_capabilities          = d3d11_surface_get_capabilities,
    configure                 = d3d11_surface_configure,
    get_configuration         = d3d11_surface_get_configuration,
    unconfigure               = d3d11_surface_unconfigure,
    get_current_texture       = d3d11_surface_get_current_texture,
    present                   = d3d11_surface_present,
    discard                   = d3d11_surface_discard,
    wait_frame                = d3d11_surface_wait_frame,
    set_label                 = d3d11_surface_set_label,
    release                   = d3d11_surface_release,
    capabilities_free_members = d3d11_surface_capabilities_free_members,
}

/*
Native device operations for the D3D11 backend.

Covers device lifecycle, resources, pipelines, encoders, render/compute/ray
tracing passes, render bundles, acceleration structures and external textures.
*/
_D3D11_DEVICE_API :: Backend_Device_Api {
    poll                                                    = d3d11_device_poll,
    get_native_metal_device                                 = d3d11_device_get_native_metal_device,
    get_adapter                                             = d3d11_device_get_adapter,
    get_instance                                            = d3d11_device_get_instance,
    start_graphics_debugger_capture                         =
        d3d11_device_start_graphics_debugger_capture,
    stop_graphics_debugger_capture                          =
        d3d11_device_stop_graphics_debugger_capture,
    destroy                                                 = d3d11_device_destroy,
    get_adapter_info                                        = d3d11_device_get_adapter_info,
    get_features                                            = d3d11_device_get_features,
    get_limits                                              = d3d11_device_get_limits,
    get_lost_future                                         = d3d11_device_get_lost_future,
    get_queue                                               = d3d11_device_get_queue,
    has_feature                                             = d3d11_device_has_feature,
    pop_error_scope                                         = _device_pop_error_scope,
    push_error_scope                                        = _device_push_error_scope,
    backend                                                 = d3d11_device_backend,
    is_embedded                                             = d3d11_device_is_embedded,
    set_lost_callback                                       = d3d11_device_set_lost_callback,
    set_uncaptured_error_callback                           =
        d3d11_device_set_uncaptured_error_callback,
    get_label                                               = d3d11_device_get_label,
    set_label                                               = d3d11_device_set_label,
    add_ref                                                 = d3d11_device_add_ref,
    release                                                 = d3d11_device_release,
    capture_error_scope                                     = _device_capture_error_scope,
    create_sampler                                          = d3d11_create_sampler,
    sampler_get_label                                       = d3d11_sampler_get_label,
    sampler_set_label                                       = d3d11_sampler_set_label,
    sampler_add_ref                                         = d3d11_sampler_add_ref,
    sampler_release                                         = d3d11_sampler_release,
    create_buffer                                           = d3d11_create_buffer,
    buffer_destroy                                          = d3d11_buffer_destroy,
    buffer_flush_mapped_ranges                              = d3d11_buffer_flush_mapped_ranges,
    buffer_get_const_mapped_range                           = d3d11_buffer_get_const_mapped_range,
    buffer_get_mapped_range                                 = d3d11_buffer_get_mapped_range,
    buffer_get_map_state                                    = d3d11_buffer_get_map_state,
    buffer_get_size                                         = d3d11_buffer_get_size,
    buffer_get_usage                                        = d3d11_buffer_get_usage,
    buffer_map_async                                        = d3d11_buffer_map_async,
    buffer_map_sync                                         = d3d11_buffer_map_sync,
    buffer_read_mapped_range                                = d3d11_buffer_read_mapped_range,
    buffer_unmap                                            = d3d11_buffer_unmap,
    buffer_write_mapped_range                               = d3d11_buffer_write_mapped_range,
    buffer_get_label                                        = d3d11_buffer_get_label,
    buffer_set_label                                        = d3d11_buffer_set_label,
    buffer_add_ref                                          = d3d11_buffer_add_ref,
    buffer_release                                          = d3d11_buffer_release,
    buffer_get_internal_impl                                = d3d11_buffer_get_internal_impl,
    buffer_get_internal_impl_if_valid                       =
        d3d11_buffer_get_internal_impl_if_valid,
    buffer_zero_initialization                              = d3d11_buffer_zero_initialization,
    create_texture                                          = d3d11_create_texture,
    texture_get_native_metal_texture                        =
        d3d11_texture_get_native_metal_texture,
    texture_create_view                                     = d3d11_texture_create_view,
    texture_destroy                                         = d3d11_texture_destroy,
    texture_get_depth_or_array_layers                       =
        d3d11_texture_get_depth_or_array_layers,
    texture_get_descriptor                                  = d3d11_texture_get_descriptor,
    texture_get_dimension                                   = d3d11_texture_get_dimension,
    texture_get_format                                      = d3d11_texture_get_format,
    texture_get_height                                      = d3d11_texture_get_height,
    texture_get_mip_level_count                             = d3d11_texture_get_mip_level_count,
    texture_get_sample_count                                = d3d11_texture_get_sample_count,
    texture_get_size                                        = d3d11_texture_get_size,
    texture_get_texture_binding_view_dimension              =
        d3d11_texture_get_texture_binding_view_dimension,
    texture_get_usage                                       = d3d11_texture_get_usage,
    texture_get_width                                       = d3d11_texture_get_width,
    texture_get_label                                       = d3d11_texture_get_label,
    texture_set_label                                       = d3d11_texture_set_label,
    texture_add_ref                                         = d3d11_texture_add_ref,
    texture_release                                         = d3d11_texture_release,
    texture_get_internal_impl                               = d3d11_texture_get_internal_impl,
    texture_get_internal_impl_if_valid                      =
        d3d11_texture_get_internal_impl_if_valid,
    texture_view_get_texture                                = d3d11_texture_view_get_texture,
    texture_view_get_label                                  = d3d11_texture_view_get_label,
    texture_view_set_label                                  = d3d11_texture_view_set_label,
    texture_view_add_ref                                    = d3d11_texture_view_add_ref,
    texture_view_release                                    = d3d11_texture_view_release,
    texture_view_get_internal_impl                          = d3d11_texture_view_get_internal_impl,
    texture_view_get_internal_impl_if_valid                 =
        d3d11_texture_view_get_internal_impl_if_valid,
    create_query_set                                        = d3d11_create_query_set,
    query_set_destroy                                       = d3d11_query_set_destroy,
    query_set_get_count                                     = d3d11_query_set_get_count,
    query_set_get_type                                      = d3d11_query_set_get_type,
    query_set_get_label                                     = d3d11_query_set_get_label,
    query_set_set_label                                     = d3d11_query_set_set_label,
    query_set_add_ref                                       = d3d11_query_set_add_ref,
    query_set_release                                       = d3d11_query_set_release,
    query_set_get_internal_impl                             = d3d11_query_set_get_internal_impl,
    query_set_get_internal_impl_if_valid                    =
        d3d11_query_set_get_internal_impl_if_valid,
    sampler_get_internal_impl                               = d3d11_sampler_get_internal_impl,
    sampler_get_internal_impl_if_valid                      =
        d3d11_sampler_get_internal_impl_if_valid,
    create_shader_module                                    = d3d11_create_shader_module,
    create_shader_module_spirv                              = d3d11_create_shader_module_spirv,
    create_shader_module_trusted                            = d3d11_create_shader_module_trusted,
    shader_module_get_compilation_info                      =
        d3d11_shader_module_get_compilation_info,
    shader_module_get_label                                 = d3d11_shader_module_get_label,
    shader_module_set_label                                 = d3d11_shader_module_set_label,
    shader_module_add_ref                                   = d3d11_shader_module_add_ref,
    shader_module_release                                   = d3d11_shader_module_release,
    shader_module_get_internal_impl                         = d3d11_shader_module_get_internal_impl,
    shader_module_get_entry_point_io                        = d3d11_shader_module_get_entry_point_io,
    shader_module_get_bind_group_count                      =
        d3d11_shader_module_get_bind_group_count,
    create_pipeline_layout                                  = d3d11_create_pipeline_layout,
    pipeline_layout_get_label                               = d3d11_pipeline_layout_get_label,
    pipeline_layout_set_label                               = d3d11_pipeline_layout_set_label,
    pipeline_layout_add_ref                                 = d3d11_pipeline_layout_add_ref,
    pipeline_layout_release                                 = d3d11_pipeline_layout_release,
    pipeline_layout_get_internal_impl                       =
        d3d11_pipeline_layout_get_internal_impl,
    create_compute_pipeline                                 = d3d11_create_compute_pipeline,
    create_compute_pipeline_async                           = d3d11_create_compute_pipeline_async,
    compute_pipeline_get_bind_group_layout                  =
        d3d11_compute_pipeline_get_bind_group_layout,
    compute_pipeline_get_label                              = d3d11_compute_pipeline_get_label,
    compute_pipeline_set_label                              = d3d11_compute_pipeline_set_label,
    compute_pipeline_add_ref                                = d3d11_compute_pipeline_add_ref,
    compute_pipeline_release                                = d3d11_compute_pipeline_release,
    compute_pipeline_get_internal_impl                      =
        d3d11_compute_pipeline_get_internal_impl,
    create_render_pipeline                                  = d3d11_create_render_pipeline,
    create_render_pipeline_async                            = d3d11_create_render_pipeline_async,
    render_pipeline_get_bind_group_layout                   =
        d3d11_render_pipeline_get_bind_group_layout,
    render_pipeline_get_label                               = d3d11_render_pipeline_get_label,
    render_pipeline_set_label                               = d3d11_render_pipeline_set_label,
    render_pipeline_add_ref                                 = d3d11_render_pipeline_add_ref,
    render_pipeline_release                                 = d3d11_render_pipeline_release,
    render_pipeline_get_internal_impl                       =
        d3d11_render_pipeline_get_internal_impl,
    create_ray_tracing_pipeline                             = d3d11_create_ray_tracing_pipeline,
    ray_tracing_pipeline_get_bind_group_layout              =
        d3d11_ray_tracing_pipeline_get_bind_group_layout,
    ray_tracing_pipeline_get_label                          = d3d11_ray_tracing_pipeline_get_label,
    ray_tracing_pipeline_set_label                          = d3d11_ray_tracing_pipeline_set_label,
    ray_tracing_pipeline_add_ref                            = d3d11_ray_tracing_pipeline_add_ref,
    ray_tracing_pipeline_release                            = d3d11_ray_tracing_pipeline_release,
    create_bind_group_layout                                = d3d11_create_bind_group_layout,
    bind_group_layout_get_label                             = d3d11_bind_group_layout_get_label,
    bind_group_layout_set_label                             = d3d11_bind_group_layout_set_label,
    bind_group_layout_add_ref                               = d3d11_bind_group_layout_add_ref,
    bind_group_layout_release                               = d3d11_bind_group_layout_release,
    bind_group_layout_get_impl                              =
        d3d11_bind_group_layout_get_internal_impl,
    create_bind_group                                       = d3d11_create_bind_group,
    bind_group_get_label                                    = d3d11_bind_group_get_label,
    bind_group_set_label                                    = d3d11_bind_group_set_label,
    bind_group_add_ref                                      = d3d11_bind_group_add_ref,
    bind_group_release                                      = d3d11_bind_group_release,
    bind_group_get_internal_impl                            = d3d11_bind_group_get_internal_impl,
    command_buffer_get_label                                = d3d11_command_buffer_get_label,
    command_buffer_set_label                                = d3d11_command_buffer_set_label,
    command_buffer_add_ref                                  = d3d11_command_buffer_add_ref,
    command_buffer_release                                  = d3d11_command_buffer_release,
    command_buffer_get_impl                                 =
        d3d11_command_buffer_get_internal_impl,
    command_buffer_arena_allocator                          = d3d11_command_buffer_arena_allocator,
    create_command_encoder                                  = d3d11_create_command_encoder,
    command_encoder_clear_texture                           = d3d11_command_encoder_clear_texture,
    command_encoder_begin_compute_pass                      =
        d3d11_command_encoder_begin_compute_pass,
    command_encoder_begin_render_pass                       =
        d3d11_command_encoder_begin_render_pass,
    command_encoder_clear_buffer                            = d3d11_command_encoder_clear_buffer,
    command_encoder_copy_buffer_to_buffer                   =
        d3d11_command_encoder_copy_buffer_to_buffer,
    command_encoder_copy_buffer_to_texture                  =
        d3d11_command_encoder_copy_buffer_to_texture,
    command_encoder_copy_texture_to_buffer                  =
        d3d11_command_encoder_copy_texture_to_buffer,
    command_encoder_copy_texture_to_texture                 =
        d3d11_command_encoder_copy_texture_to_texture,
    command_encoder_build_acceleration_structures           =
        d3d11_command_encoder_build_acceleration_structures,
    command_encoder_update_acceleration_structures          =
        d3d11_command_encoder_update_acceleration_structures,
    command_encoder_copy_acceleration_structure             =
        d3d11_command_encoder_copy_acceleration_structure,
    command_encoder_write_acceleration_structure_properties =
        d3d11_command_encoder_write_acceleration_structure_properties,
    command_encoder_finish                                  = d3d11_command_encoder_finish,
    command_encoder_insert_debug_marker                     =
        d3d11_command_encoder_insert_debug_marker,
    command_encoder_pop_debug_group                         = d3d11_command_encoder_pop_debug_group,
    command_encoder_push_debug_group                        =
        d3d11_command_encoder_push_debug_group,
    command_encoder_resolve_query_set                       =
        d3d11_command_encoder_resolve_query_set,
    command_encoder_write_timestamp                         = d3d11_command_encoder_write_timestamp,
    command_encoder_get_label                               = d3d11_command_encoder_get_label,
    command_encoder_set_label                               = d3d11_command_encoder_set_label,
    command_encoder_add_ref                                 = d3d11_command_encoder_add_ref,
    command_encoder_release                                 = d3d11_command_encoder_release,
    command_encoder_get_internal_impl                       =
        d3d11_command_encoder_get_internal_impl,
    command_encoder_arena_allocator                         = d3d11_command_encoder_arena_allocator,
    command_encoder_transition_buffers                      =
        d3d11_command_encoder_transition_buffers,
    compute_pass_begin_pipeline_statistics_query            =
        d3d11_compute_pass_begin_pipeline_statistics_query,
    compute_pass_end_pipeline_statistics_query              =
        d3d11_compute_pass_end_pipeline_statistics_query,
    compute_pass_write_timestamp                            = d3d11_compute_pass_write_timestamp,
    compute_pass_dispatch_workgroups                        =
        d3d11_compute_pass_dispatch_workgroups,
    compute_pass_dispatch_workgroups_indirect               =
        d3d11_compute_pass_dispatch_workgroups_indirect,
    compute_pass_end                                        = d3d11_compute_pass_end,
    compute_pass_insert_debug_marker                        =
        d3d11_compute_pass_insert_debug_marker,
    compute_pass_pop_debug_group                            = d3d11_compute_pass_pop_debug_group,
    compute_pass_push_debug_group                           = d3d11_compute_pass_push_debug_group,
    compute_pass_set_bind_group                             = d3d11_compute_pass_set_bind_group,
    compute_pass_set_immediates                             = d3d11_compute_pass_set_immediates,
    compute_pass_set_pipeline                               = d3d11_compute_pass_set_pipeline,
    compute_pass_get_label                                  = d3d11_compute_pass_get_label,
    compute_pass_set_label                                  = d3d11_compute_pass_set_label,
    compute_pass_add_ref                                    = d3d11_compute_pass_add_ref,
    compute_pass_release                                    = d3d11_compute_pass_release,
    compute_pass_get_internal_impl                          = d3d11_compute_pass_get_internal_impl,
    render_pass_multi_draw_indirect                         =
        d3d11_render_pass_multi_draw_indirect_wrapper,
    render_pass_multi_draw_indexed_indirect                 =
        d3d11_render_pass_multi_draw_indirect_indexed_wrapper,
    render_pass_multi_draw_indirect_count                   =
        d3d11_render_pass_multi_draw_indirect_count_wrapper,
    render_pass_multi_draw_indexed_indirect_count           =
        d3d11_render_pass_multi_draw_indirect_count_indexed_wrapper,
    render_pass_begin_pipeline_statistics_query             =
        d3d11_render_pass_begin_pipeline_statistics_query,
    render_pass_end_pipeline_statistics_query               =
        d3d11_render_pass_end_pipeline_statistics_query,
    render_pass_write_timestamp                             = d3d11_render_pass_write_timestamp,
    render_pass_begin_occlusion_query                       =
        d3d11_render_pass_begin_occlusion_query,
    render_pass_draw                                        = d3d11_render_pass_draw,
    render_pass_draw_indexed                                = d3d11_render_pass_draw_indexed,
    render_pass_draw_indexed_indirect                       =
        d3d11_render_pass_draw_indexed_indirect,
    render_pass_draw_indirect                               = d3d11_render_pass_draw_indirect,
    render_pass_draw_mesh_tasks                             = d3d11_render_pass_draw_mesh_tasks,
    render_pass_draw_mesh_tasks_indirect                    =
        d3d11_render_pass_draw_mesh_tasks_indirect,
    render_pass_end                                         = d3d11_render_pass_end,
    render_pass_end_occlusion_query                         = d3d11_render_pass_end_occlusion_query,
    render_pass_execute_bundles                             = d3d11_render_pass_execute_bundles,
    render_pass_insert_debug_marker                         = d3d11_render_pass_insert_debug_marker,
    render_pass_pop_debug_group                             = d3d11_render_pass_pop_debug_group,
    render_pass_push_debug_group                            = d3d11_render_pass_push_debug_group,
    render_pass_set_bind_group                              = d3d11_render_pass_set_bind_group,
    render_pass_set_blend_constant                          = d3d11_render_pass_set_blend_constant,
    render_pass_set_immediates                              = d3d11_render_pass_set_immediates,
    render_pass_set_index_buffer                            = d3d11_render_pass_set_index_buffer,
    render_pass_set_pipeline                                = d3d11_render_pass_set_pipeline,
    render_pass_set_scissor_rect                            = d3d11_render_pass_set_scissor_rect,
    render_pass_set_stencil_reference                       =
        d3d11_render_pass_set_stencil_reference,
    render_pass_set_vertex_buffer                           = d3d11_render_pass_set_vertex_buffer,
    render_pass_set_viewport                                = d3d11_render_pass_set_viewport,
    render_pass_get_label                                   = d3d11_render_pass_get_label,
    render_pass_set_label                                   = d3d11_render_pass_set_label,
    render_pass_add_ref                                     = d3d11_render_pass_add_ref,
    render_pass_release                                     = d3d11_render_pass_release,
    render_pass_get_internal_impl                           = d3d11_render_pass_get_internal_impl,
    render_pass_get_internal_impl_if_valid                  =
        d3d11_render_pass_get_internal_impl_if_valid,
    create_render_bundle_encoder                            = d3d11_create_render_bundle_encoder,
    render_bundle_get_label                                 = d3d11_render_bundle_get_label,
    render_bundle_set_label                                 = d3d11_render_bundle_set_label,
    render_bundle_add_ref                                   = d3d11_render_bundle_add_ref,
    render_bundle_release                                   = d3d11_render_bundle_release,
    render_bundle_get_internal_impl                         = d3d11_render_bundle_get_internal_impl,
    render_bundle_get_internal_impl_if_valid                =
        d3d11_render_bundle_get_internal_impl_if_valid,
    render_bundle_encoder_draw                              = d3d11_render_bundle_encoder_draw,
    render_bundle_encoder_draw_indexed                      =
        d3d11_render_bundle_encoder_draw_indexed,
    render_bundle_encoder_draw_indexed_indirect             =
        d3d11_render_bundle_encoder_draw_indirect_indexed_wrapper,
    render_bundle_encoder_draw_indirect                     =
        d3d11_render_bundle_encoder_draw_indirect_wrapper,
    render_bundle_encoder_finish                            = d3d11_render_bundle_encoder_finish,
    render_bundle_encoder_insert_debug_marker               =
        d3d11_render_bundle_encoder_insert_debug_marker,
    render_bundle_encoder_pop_debug_group                   =
        d3d11_render_bundle_encoder_pop_debug_group,
    render_bundle_encoder_push_debug_group                  =
        d3d11_render_bundle_encoder_push_debug_group,
    render_bundle_encoder_set_bind_group                    =
        d3d11_render_bundle_encoder_set_bind_group,
    render_bundle_encoder_set_immediates                    =
        d3d11_render_bundle_encoder_set_immediates,
    render_bundle_encoder_set_index_buffer                  =
        d3d11_render_bundle_encoder_set_index_buffer,
    render_bundle_encoder_set_pipeline                      =
        d3d11_render_bundle_encoder_set_pipeline,
    render_bundle_encoder_set_vertex_buffer                 =
        d3d11_render_bundle_encoder_set_vertex_buffer,
    render_bundle_encoder_get_label                         = d3d11_render_bundle_encoder_get_label,
    render_bundle_encoder_set_label                         = d3d11_render_bundle_encoder_set_label,
    render_bundle_encoder_add_ref                           = d3d11_render_bundle_encoder_add_ref,
    render_bundle_encoder_release                           = d3d11_render_bundle_encoder_release,
    render_bundle_encoder_get_internal_impl                 =
        d3d11_render_bundle_encoder_get_internal_impl,
    command_encoder_clear_buffer_internal                   =
        d3d11_command_encoder_clear_buffer_internal,
    create_blas                                             = d3d11_create_blas,
    create_blas_copy                                        = d3d11_create_blas_copy,
    blas_get_storage_size                                   = d3d11_blas_get_storage_size,
    blas_get_label                                          = d3d11_blas_get_label,
    blas_set_label                                          = d3d11_blas_set_label,
    blas_add_ref                                            = d3d11_blas_add_ref,
    blas_release                                            = d3d11_blas_release,
    create_tlas                                             = d3d11_create_tlas,
    create_tlas_copy                                        = d3d11_create_tlas_copy,
    tlas_get_storage_size                                   = d3d11_tlas_get_storage_size,
    tlas_get_label                                          = d3d11_tlas_get_label,
    tlas_set_label                                          = d3d11_tlas_set_label,
    tlas_add_ref                                            = d3d11_tlas_add_ref,
    tlas_release                                            = d3d11_tlas_release,
    command_encoder_begin_ray_tracing_pass                  =
        d3d11_command_encoder_begin_ray_tracing_pass,
    ray_tracing_pass_set_pipeline                           = d3d11_ray_tracing_pass_set_pipeline,
    ray_tracing_pass_set_bind_group                         = d3d11_ray_tracing_pass_set_bind_group,
    ray_tracing_pass_set_immediates                         = d3d11_ray_tracing_pass_set_immediates,
    ray_tracing_pass_trace_rays                             = d3d11_ray_tracing_pass_trace_rays,
    ray_tracing_pass_trace_rays_indirect                    =
        d3d11_ray_tracing_pass_trace_rays_indirect,
    ray_tracing_pass_end                                    = d3d11_ray_tracing_pass_end,
    ray_tracing_pass_insert_debug_marker                    =
        d3d11_ray_tracing_pass_insert_debug_marker,
    ray_tracing_pass_push_debug_group                       =
        d3d11_ray_tracing_pass_push_debug_group,
    ray_tracing_pass_pop_debug_group                        =
        d3d11_ray_tracing_pass_pop_debug_group,
    ray_tracing_pass_get_label                              = d3d11_ray_tracing_pass_get_label,
    ray_tracing_pass_set_label                              = d3d11_ray_tracing_pass_set_label,
    ray_tracing_pass_add_ref                                = d3d11_ray_tracing_pass_add_ref,
    ray_tracing_pass_release                                = d3d11_ray_tracing_pass_release,
    create_external_texture                                 = d3d11_create_external_texture,
    external_texture_set_label                              = d3d11_external_texture_set_label,
    external_texture_add_ref                                 = d3d11_external_texture_add_ref,
    external_texture_release                                 = d3d11_external_texture_release,
    external_texture_get_internal_impl_if_valid              =
        d3d11_external_texture_get_internal_impl_if_valid,
}

/*
Queue operations for the D3D11 backend.
*/
_D3D11_QUEUE_API :: Backend_Queue_Api {
    submit_for_index               = d3d11_queue_submit_for_index,
    get_timestamp_period           = d3d11_queue_get_timestamp_period,
    get_native_metal_command_queue = d3d11_queue_get_native_metal_command_queue,
    on_submitted_work_done         = d3d11_queue_on_submitted_work_done,
    submit                         = d3d11_queue_submit,
    write_buffer_raw               = d3d11_queue_write_buffer_raw,
    write_texture                  = d3d11_queue_write_texture,
    get_label                      = d3d11_queue_get_label,
    set_label                      = d3d11_queue_set_label,
    add_ref                        = d3d11_queue_add_ref,
    release                        = d3d11_queue_release,
}

/*
Entry table for the D3D11 backend.

The API bundle is embedded by value in the read-only `_d3d11_entry`; the core
instance stores a pointer to `_d3d11_entry.api` so converted procedures reach
the backend without touching mutable globals.
*/
_D3D11_API :: Backend_Api {
    backend  = .D3D11,
    instance = _D3D11_INSTANCE_API,
    adapter  = _D3D11_ADAPTER_API,
    surface  = _D3D11_SURFACE_API,
    device   = _D3D11_DEVICE_API,
    queue    = _D3D11_QUEUE_API,
}

/*
Static registration record for the D3D11 backend.
*/
@rodata
_d3d11_entry := Backend_Entry {
    backend         = .D3D11,
    api             = _D3D11_API,
    is_embedded     = false,
    get_features    = d3d11_get_instance_features,
    get_limits      = d3d11_get_instance_limits,
    has_feature     = d3d11_has_instance_feature,
    create_instance = d3d11_create_backend_instance,
}
