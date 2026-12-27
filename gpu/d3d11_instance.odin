#+build windows
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import "core:log"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"
import "core:time"

// Vendor
import "vendor:directx/dxgi"

D3D11_Instance_Impl :: struct {
    using base: _Instance_Impl,

    dxgi_factory:      ^dxgi.IFactory4,
    pending_futures:   map[u64]Future_Impl,
    future_mtx:        sync.Mutex,
    future_cond:       sync.Cond,
    current_future_id: u64,
    label:             string,
}

@(require_results)
d3d11_instance_get_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^D3D11_Instance_Impl {
    assert_contextless(instance != nil, "invalid instance", loc)
    return cast(^D3D11_Instance_Impl)instance
}

@(require_results)
d3d11_instance_get_internal_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^_Instance_Impl {
    return d3d11_instance_get_impl(instance, loc)
}

d3d11_set_procedures :: proc "contextless" () {
    get_instance_features = d3d11_get_instance_features
    get_instance_limits = d3d11_get_instance_limits
    has_instance_feature = d3d11_has_instance_feature

    adapter_get_features = d3d11_adapter_get_features
    adapter_get_info = d3d11_adapter_get_info
    adapter_info_free_members = d3d11_adapter_info_free_members
    adapter_get_limits = d3d11_adapter_get_limits
    adapter_has_feature = d3d11_adapter_has_feature
    adapter_create_device = d3d11_adapter_create_device
    adapter_get_label = d3d11_adapter_get_label
    adapter_set_label = d3d11_adapter_set_label
    adapter_add_ref = d3d11_adapter_add_ref
    adapter_release = d3d11_adapter_release
    _adapter_get_internal_impl = d3d11_adapter_get_internal_impl
    _adapter_texture_format_capabilities = d3d11_adapter_texture_format_capabilities

    bind_group_get_label = d3d11_bind_group_get_label
    bind_group_set_label = d3d11_bind_group_set_label
    bind_group_add_ref = d3d11_bind_group_add_ref
    bind_group_release = d3d11_bind_group_release
    _bind_group_get_internal_impl = d3d11_bind_group_get_internal_impl

    device_create_blas_copy = d3d11_create_blas_copy
    blas_get_storage_size = d3d11_blas_get_storage_size
    blas_get_label = d3d11_blas_get_label
    blas_set_label = d3d11_blas_set_label
    blas_add_ref = d3d11_blas_add_ref
    blas_release = d3d11_blas_release
    device_create_tlas_copy = d3d11_create_tlas_copy
    tlas_get_storage_size = d3d11_tlas_get_storage_size
    tlas_get_label = d3d11_tlas_get_label
    tlas_set_label = d3d11_tlas_set_label
    tlas_add_ref = d3d11_tlas_add_ref
    tlas_release = d3d11_tlas_release

    bind_group_layout_get_label = d3d11_bind_group_layout_get_label
    bind_group_layout_set_label = d3d11_bind_group_layout_set_label
    bind_group_layout_add_ref = d3d11_bind_group_layout_add_ref
    bind_group_layout_release = d3d11_bind_group_layout_release
    _bind_group_layout_get_impl = d3d11_bind_group_layout_get_internal_impl

    buffer_destroy = d3d11_buffer_destroy
    buffer_flush_mapped_ranges = d3d11_buffer_flush_mapped_ranges
    buffer_get_const_mapped_range = d3d11_buffer_get_const_mapped_range
    buffer_get_map_state = d3d11_buffer_get_map_state
    buffer_get_mapped_range = d3d11_buffer_get_mapped_range
    buffer_get_size = d3d11_buffer_get_size
    buffer_get_usage = d3d11_buffer_get_usage
    buffer_map_async = d3d11_buffer_map_async
    buffer_map_sync = d3d11_buffer_map_sync
    buffer_read_mapped_range = d3d11_buffer_read_mapped_range
    buffer_get_label = d3d11_buffer_get_label
    buffer_set_label = d3d11_buffer_set_label
    buffer_unmap = d3d11_buffer_unmap
    buffer_write_mapped_range = d3d11_buffer_write_mapped_range
    buffer_add_ref = d3d11_buffer_add_ref
    buffer_release = d3d11_buffer_release
    _buffer_get_internal_impl = d3d11_buffer_get_internal_impl

    command_buffer_get_label = d3d11_command_buffer_get_label
    command_buffer_set_label = d3d11_command_buffer_set_label
    command_buffer_add_ref = d3d11_command_buffer_add_ref
    command_buffer_release = d3d11_command_buffer_release
    _command_buffer_get_impl = d3d11_command_buffer_get_internal_impl
    _command_buffer_arena_allocator = d3d11_command_buffer_arena_allocator

    command_encoder_begin_compute_pass = d3d11_command_encoder_begin_compute_pass
    command_encoder_begin_ray_tracing_pass = d3d11_command_encoder_begin_ray_tracing_pass
    command_encoder_begin_render_pass = d3d11_command_encoder_begin_render_pass
    command_encoder_build_acceleration_structures =
        d3d11_command_encoder_build_acceleration_structures
    command_encoder_clear_buffer = d3d11_command_encoder_clear_buffer
    command_encoder_clear_texture = d3d11_command_encoder_clear_texture
    command_encoder_copy_acceleration_structure = d3d11_command_encoder_copy_acceleration_structure
    command_encoder_update_acceleration_structures =
        d3d11_command_encoder_update_acceleration_structures
    command_encoder_copy_buffer_to_buffer = d3d11_command_encoder_copy_buffer_to_buffer
    command_encoder_copy_buffer_to_texture = d3d11_command_encoder_copy_buffer_to_texture
    command_encoder_copy_texture_to_buffer = d3d11_command_encoder_copy_texture_to_buffer
    command_encoder_copy_texture_to_texture = d3d11_command_encoder_copy_texture_to_texture
    command_encoder_finish = d3d11_command_encoder_finish
    command_encoder_get_label = d3d11_command_encoder_get_label
    command_encoder_insert_debug_marker = d3d11_command_encoder_insert_debug_marker
    command_encoder_pop_debug_group = d3d11_command_encoder_pop_debug_group
    command_encoder_push_debug_group = d3d11_command_encoder_push_debug_group
    command_encoder_resolve_query_set = d3d11_command_encoder_resolve_query_set
    command_encoder_set_label = d3d11_command_encoder_set_label
    command_encoder_write_timestamp = d3d11_command_encoder_write_timestamp
    command_encoder_write_acceleration_structure_properties =
        d3d11_command_encoder_write_acceleration_structure_properties
    command_encoder_add_ref = d3d11_command_encoder_add_ref
    command_encoder_release = d3d11_command_encoder_release
    _command_encoder_get_internal_impl = d3d11_command_encoder_get_internal_impl
    _command_encoder_clear_buffer = d3d11_command_encoder_clear_buffer_internal
    _command_encoder_arena_allocator = d3d11_command_encoder_arena_allocator
    _command_encoder_transition_buffers = d3d11_command_encoder_transition_buffers

    compute_pass_begin_pipeline_statistics_query =
        d3d11_compute_pass_begin_pipeline_statistics_query
    compute_pass_dispatch_workgroups = d3d11_compute_pass_dispatch_workgroups
    compute_pass_dispatch_workgroups_indirect = d3d11_compute_pass_dispatch_workgroups_indirect
    compute_pass_end = d3d11_compute_pass_end
    compute_pass_end_pipeline_statistics_query = d3d11_compute_pass_end_pipeline_statistics_query
    compute_pass_get_label = d3d11_compute_pass_get_label
    compute_pass_insert_debug_marker = d3d11_compute_pass_insert_debug_marker
    compute_pass_pop_debug_group = d3d11_compute_pass_pop_debug_group
    compute_pass_push_debug_group = d3d11_compute_pass_push_debug_group
    compute_pass_set_bind_group = d3d11_compute_pass_set_bind_group
    compute_pass_set_immediates = d3d11_compute_pass_set_immediates
    compute_pass_set_label = d3d11_compute_pass_set_label
    compute_pass_set_pipeline = d3d11_compute_pass_set_pipeline
    compute_pass_write_timestamp = d3d11_compute_pass_write_timestamp
    compute_pass_add_ref = d3d11_compute_pass_add_ref
    compute_pass_release = d3d11_compute_pass_release
    _compute_pass_get_internal_impl = d3d11_compute_pass_get_internal_impl

    compute_pipeline_get_bind_group_layout = d3d11_compute_pipeline_get_bind_group_layout
    compute_pipeline_get_label = d3d11_compute_pipeline_get_label
    compute_pipeline_set_label = d3d11_compute_pipeline_set_label
    compute_pipeline_add_ref = d3d11_compute_pipeline_add_ref
    compute_pipeline_release = d3d11_compute_pipeline_release
    _compute_pipeline_get_internal_impl = d3d11_compute_pipeline_get_internal_impl

    ray_tracing_pipeline_get_bind_group_layout = d3d11_ray_tracing_pipeline_get_bind_group_layout
    ray_tracing_pipeline_get_label = d3d11_ray_tracing_pipeline_get_label
    ray_tracing_pipeline_set_label = d3d11_ray_tracing_pipeline_set_label
    ray_tracing_pipeline_add_ref = d3d11_ray_tracing_pipeline_add_ref
    ray_tracing_pipeline_release = d3d11_ray_tracing_pipeline_release

    ray_tracing_pass_add_ref = d3d11_ray_tracing_pass_add_ref
    ray_tracing_pass_end = d3d11_ray_tracing_pass_end
    ray_tracing_pass_get_label = d3d11_ray_tracing_pass_get_label
    ray_tracing_pass_insert_debug_marker = d3d11_ray_tracing_pass_insert_debug_marker
    ray_tracing_pass_pop_debug_group = d3d11_ray_tracing_pass_pop_debug_group
    ray_tracing_pass_push_debug_group = d3d11_ray_tracing_pass_push_debug_group
    ray_tracing_pass_release = d3d11_ray_tracing_pass_release
    ray_tracing_pass_set_bind_group = d3d11_ray_tracing_pass_set_bind_group
    ray_tracing_pass_set_immediates = d3d11_ray_tracing_pass_set_immediates
    ray_tracing_pass_set_label = d3d11_ray_tracing_pass_set_label
    ray_tracing_pass_set_pipeline = d3d11_ray_tracing_pass_set_pipeline
    ray_tracing_pass_trace_rays = d3d11_ray_tracing_pass_trace_rays
    ray_tracing_pass_trace_rays_indirect = d3d11_ray_tracing_pass_trace_rays_indirect

    device_get_adapter = d3d11_device_get_adapter
    device_get_instance = d3d11_device_get_instance
    device_get_features = d3d11_device_get_features
    device_get_limits = d3d11_device_get_limits
    device_has_feature = d3d11_device_has_feature
    device_create_bind_group = d3d11_create_bind_group
    device_create_bind_group_layout = d3d11_create_bind_group_layout
    device_create_blas = d3d11_create_blas
    device_create_buffer = d3d11_create_buffer
    device_create_command_encoder = d3d11_create_command_encoder
    device_create_compute_pipeline = d3d11_create_compute_pipeline
    device_create_compute_pipeline_async = d3d11_create_compute_pipeline_async
    device_create_external_texture = d3d11_create_external_texture
    device_create_pipeline_layout = d3d11_create_pipeline_layout
    device_create_query_set = d3d11_create_query_set
    device_create_ray_tracing_pipeline = d3d11_create_ray_tracing_pipeline
    device_create_render_bundle_encoder = d3d11_create_render_bundle_encoder
    device_create_render_pipeline = d3d11_create_render_pipeline
    device_create_render_pipeline_async = d3d11_create_render_pipeline_async
    device_create_sampler = d3d11_create_sampler
    device_create_tlas = d3d11_create_tlas
    device_create_shader_module = d3d11_create_shader_module
    device_create_shader_module_spirv = d3d11_create_shader_module_spirv
    device_create_shader_module_trusted = d3d11_create_shader_module_trusted
    device_create_texture = d3d11_create_texture
    device_start_graphics_debugger_capture = d3d11_device_start_graphics_debugger_capture
    device_stop_graphics_debugger_capture = d3d11_device_stop_graphics_debugger_capture
    device_destroy = d3d11_device_destroy
    device_get_adapter_info = d3d11_device_get_adapter_info
    device_get_lost_future = d3d11_device_get_lost_future
    device_get_queue = d3d11_device_get_queue
    device_poll = d3d11_device_poll
    device_get_native_metal_device = d3d11_device_get_native_metal_device
    device_pop_error_scope = d3d11_device_pop_error_scope
    device_push_error_scope = d3d11_device_push_error_scope
    device_backend = d3d11_device_backend
    device_is_embedded = d3d11_device_is_embedded
    device_get_label = d3d11_device_get_label
    device_set_label = d3d11_device_set_label
    device_set_lost_callback = d3d11_device_set_lost_callback
    device_set_uncaptured_error_callback = d3d11_device_set_uncaptured_error_callback
    device_add_ref = d3d11_device_add_ref
    device_release = d3d11_device_release
    _device_get_internal_impl = d3d11_device_get_internal_impl
    _device_capture_error_scope = d3d11_device_capture_error_scope

    external_texture_set_label = d3d11_external_texture_set_label
    external_texture_add_ref = d3d11_external_texture_add_ref
    external_texture_release = d3d11_external_texture_release

    instance_create_surface = d3d11_instance_create_surface
    instance_get_wgsl_language_features = d3d11_instance_get_wgsl_language_features
    instance_has_wgsl_language_feature = d3d11_instance_has_wgsl_language_feature
    instance_process_events = d3d11_instance_process_events
    instance_create_adapter = d3d11_instance_create_adapter
    instance_enumerate_adapters = d3d11_instance_enumerate_adapters
    instance_wait_any = d3d11_instance_wait_any
    instance_backend = d3d11_instance_backend
    instance_is_embedded = d3d11_instance_is_embedded
    instance_get_label = d3d11_instance_get_label
    instance_set_label = d3d11_instance_set_label
    instance_add_ref = d3d11_instance_add_ref
    instance_release = d3d11_instance_release
    generate_report = d3d11_generate_report
    _instance_get_internal_impl = d3d11_instance_get_internal_impl

    pipeline_layout_get_label = d3d11_pipeline_layout_get_label
    pipeline_layout_set_label = d3d11_pipeline_layout_set_label
    pipeline_layout_add_ref = d3d11_pipeline_layout_add_ref
    pipeline_layout_release = d3d11_pipeline_layout_release
    _pipeline_layout_get_internal_impl = d3d11_pipeline_layout_get_internal_impl

    query_set_destroy = d3d11_query_set_destroy
    query_set_get_count = d3d11_query_set_get_count
    query_set_get_label = d3d11_query_set_get_label
    query_set_get_type = d3d11_query_set_get_type
    query_set_set_label = d3d11_query_set_set_label
    query_set_add_ref = d3d11_query_set_add_ref
    query_set_release = d3d11_query_set_release
    _query_set_get_internal_impl = d3d11_query_set_get_internal_impl

    queue_on_submitted_work_done = d3d11_queue_on_submitted_work_done
    queue_get_timestamp_period = d3d11_queue_get_timestamp_period
    queue_get_native_metal_command_queue = d3d11_queue_get_native_metal_command_queue
    queue_get_label = d3d11_queue_get_label
    queue_set_label = d3d11_queue_set_label
    queue_submit = d3d11_queue_submit
    queue_submit_for_index = d3d11_queue_submit_for_index
    queue_write_buffer_raw = d3d11_queue_write_buffer_raw
    queue_write_texture = d3d11_queue_write_texture
    queue_add_ref = d3d11_queue_add_ref
    queue_release = d3d11_queue_release
    _queue_get_internal_impl = d3d11_queue_get_internal_impl

    render_bundle_get_label = d3d11_render_bundle_get_label
    render_bundle_set_label = d3d11_render_bundle_set_label
    render_bundle_add_ref = d3d11_render_bundle_add_ref
    render_bundle_release = d3d11_render_bundle_release
    _render_bundle_get_internal_impl = d3d11_render_bundle_get_internal_impl

    render_bundle_encoder_draw = d3d11_render_bundle_encoder_draw
    render_bundle_encoder_draw_indexed = d3d11_render_bundle_encoder_draw_indexed
    render_bundle_encoder_draw_indexed_indirect =
        d3d11_render_bundle_encoder_draw_indirect_indexed_wrapper
    render_bundle_encoder_draw_indirect = d3d11_render_bundle_encoder_draw_indirect_wrapper
    render_bundle_encoder_finish = d3d11_render_bundle_encoder_finish
    render_bundle_encoder_get_label = d3d11_render_bundle_encoder_get_label
    render_bundle_encoder_insert_debug_marker = d3d11_render_bundle_encoder_insert_debug_marker
    render_bundle_encoder_pop_debug_group = d3d11_render_bundle_encoder_pop_debug_group
    render_bundle_encoder_push_debug_group = d3d11_render_bundle_encoder_push_debug_group
    render_bundle_encoder_set_bind_group = d3d11_render_bundle_encoder_set_bind_group
    render_bundle_encoder_set_immediates = d3d11_render_bundle_encoder_set_immediates
    render_bundle_encoder_set_index_buffer = d3d11_render_bundle_encoder_set_index_buffer
    render_bundle_encoder_set_label = d3d11_render_bundle_encoder_set_label
    render_bundle_encoder_set_pipeline = d3d11_render_bundle_encoder_set_pipeline
    render_bundle_encoder_set_vertex_buffer = d3d11_render_bundle_encoder_set_vertex_buffer
    render_bundle_encoder_add_ref = d3d11_render_bundle_encoder_add_ref
    render_bundle_encoder_release = d3d11_render_bundle_encoder_release
    _render_bundle_encoder_get_internal_impl = d3d11_render_bundle_encoder_get_internal_impl

    render_pass_begin_occlusion_query = d3d11_render_pass_begin_occlusion_query
    render_pass_begin_pipeline_statistics_query = d3d11_render_pass_begin_pipeline_statistics_query
    render_pass_draw = d3d11_render_pass_draw
    render_pass_draw_indexed = d3d11_render_pass_draw_indexed
    render_pass_draw_indexed_indirect = d3d11_render_pass_draw_indexed_indirect
    render_pass_draw_indirect = d3d11_render_pass_draw_indirect
    render_pass_draw_mesh_tasks = d3d11_render_pass_draw_mesh_tasks
    render_pass_draw_mesh_tasks_indirect = d3d11_render_pass_draw_mesh_tasks_indirect
    render_pass_multi_draw_indirect = d3d11_render_pass_multi_draw_indirect_wrapper
    render_pass_multi_draw_indexed_indirect = d3d11_render_pass_multi_draw_indirect_indexed_wrapper
    render_pass_multi_draw_indirect_count = d3d11_render_pass_multi_draw_indirect_count_wrapper
    render_pass_multi_draw_indexed_indirect_count =
        d3d11_render_pass_multi_draw_indirect_count_indexed_wrapper
    render_pass_end = d3d11_render_pass_end
    render_pass_end_occlusion_query = d3d11_render_pass_end_occlusion_query
    render_pass_end_pipeline_statistics_query = d3d11_render_pass_end_pipeline_statistics_query
    render_pass_write_timestamp = d3d11_render_pass_write_timestamp
    render_pass_execute_bundles = d3d11_render_pass_execute_bundles
    render_pass_get_label = d3d11_render_pass_get_label
    render_pass_insert_debug_marker = d3d11_render_pass_insert_debug_marker
    render_pass_pop_debug_group = d3d11_render_pass_pop_debug_group
    render_pass_push_debug_group = d3d11_render_pass_push_debug_group
    render_pass_set_bind_group = d3d11_render_pass_set_bind_group
    render_pass_set_blend_constant = d3d11_render_pass_set_blend_constant
    render_pass_set_immediates = d3d11_render_pass_set_immediates
    render_pass_set_index_buffer = d3d11_render_pass_set_index_buffer
    render_pass_set_label = d3d11_render_pass_set_label
    render_pass_set_pipeline = d3d11_render_pass_set_pipeline
    render_pass_set_scissor_rect = d3d11_render_pass_set_scissor_rect
    render_pass_set_stencil_reference = d3d11_render_pass_set_stencil_reference
    render_pass_set_vertex_buffer = d3d11_render_pass_set_vertex_buffer
    render_pass_set_viewport = d3d11_render_pass_set_viewport
    render_pass_add_ref = d3d11_render_pass_add_ref
    render_pass_release = d3d11_render_pass_release
    _render_pass_get_internal_impl = d3d11_render_pass_get_internal_impl

    render_pipeline_get_bind_group_layout = d3d11_render_pipeline_get_bind_group_layout
    render_pipeline_get_label = d3d11_render_pipeline_get_label
    render_pipeline_set_label = d3d11_render_pipeline_set_label
    render_pipeline_add_ref = d3d11_render_pipeline_add_ref
    render_pipeline_release = d3d11_render_pipeline_release
    _render_pipeline_get_internal_impl = d3d11_render_pipeline_get_internal_impl

    sampler_get_label = d3d11_sampler_get_label
    sampler_set_label = d3d11_sampler_set_label
    sampler_add_ref = d3d11_sampler_add_ref
    sampler_release = d3d11_sampler_release
    _sampler_get_internal_impl = d3d11_sampler_get_internal_impl

    shader_module_get_compilation_info = d3d11_shader_module_get_compilation_info
    shader_module_get_label = d3d11_shader_module_get_label
    shader_module_set_label = d3d11_shader_module_set_label
    shader_module_add_ref = d3d11_shader_module_add_ref
    shader_module_release = d3d11_shader_module_release
    _shader_module_get_internal_impl = d3d11_shader_module_get_internal_impl

    surface_configure = d3d11_surface_configure
    surface_get_configuration = d3d11_surface_get_configuration
    surface_get_capabilities = d3d11_surface_get_capabilities
    surface_capabilities_free_members = d3d11_surface_capabilities_free_members
    surface_get_current_texture = d3d11_surface_get_current_texture
    surface_present = d3d11_surface_present
    surface_set_label = d3d11_surface_set_label
    surface_unconfigure = d3d11_surface_unconfigure
    surface_add_ref = d3d11_surface_add_ref
    surface_release = d3d11_surface_release
    surface_texture_present = d3d11_surface_texture_present
    _surface_get_internal_impl = d3d11_surface_get_internal_impl

    texture_create_view = d3d11_texture_create_view
    texture_destroy = d3d11_texture_destroy
    texture_get_depth_or_array_layers = d3d11_texture_get_depth_or_array_layers
    texture_get_descriptor = d3d11_texture_get_descriptor
    texture_get_dimension = d3d11_texture_get_dimension
    texture_get_format = d3d11_texture_get_format
    texture_get_height = d3d11_texture_get_height
    texture_get_label = d3d11_texture_get_label
    texture_get_mip_level_count = d3d11_texture_get_mip_level_count
    texture_get_sample_count = d3d11_texture_get_sample_count
    texture_get_size = d3d11_texture_get_size
    texture_get_texture_binding_view_dimension = d3d11_texture_get_texture_binding_view_dimension
    texture_get_native_metal_texture = d3d11_texture_get_native_metal_texture
    texture_get_usage = d3d11_texture_get_usage
    texture_get_width = d3d11_texture_get_width
    texture_set_label = d3d11_texture_set_label
    texture_add_ref = d3d11_texture_add_ref
    texture_release = d3d11_texture_release
    _texture_get_internal_impl = d3d11_texture_get_internal_impl

    texture_view_get_label = d3d11_texture_view_get_label
    texture_view_get_texture = d3d11_texture_view_get_texture
    texture_view_set_label = d3d11_texture_view_set_label
    texture_view_add_ref = d3d11_texture_view_add_ref
    texture_view_release = d3d11_texture_view_release
    _texture_view_get_internal_impl = d3d11_texture_view_get_internal_impl

    supported_instance_features_free_members = d3d11_supported_instance_features_free_members
    supported_wgsl_language_features_free_members =
        d3d11_supported_wgsl_language_features_free_members
}

@(require_results)
d3d11_instance_create_surface :: proc(
    instance: Instance,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> Surface {
    return d3d11_create_surface(instance, descriptor, loc)
}

d3d11_surface_get_internal_impl :: proc "contextless" (
    surface: Surface,
    loc := #caller_location,
) -> ^_Surface_Impl {
    return &d3d11_surface_get_impl(surface).base
}


@(require_results)
d3d11_create_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> (
    out: Instance,
) {
    debug := .Debug in descriptor.flags || .Validation in descriptor.flags

    dxgi_factory := d3d11_create_factory(debug, loc)
    if dxgi_factory == nil {
        return nil
    }
    defer if out == nil {
        dxgi_factory->Release()
    }

    impl := new_clone(D3D11_Instance_Impl {
            ctx               = context,
            allocator         = allocator,
            flags             = descriptor.flags,
            backend           = .D3D11,
            is_embedded       = false,
            current_future_id = 1,
            dxgi_factory      = dxgi_factory,
        }, allocator)
    if impl == nil {
        return nil
    }
    defer if out == nil {free(impl, allocator)}

    init_ref(impl)
    impl.pending_futures.allocator = allocator

    d3d11_set_procedures()

    out = Instance(impl)
    return
}

d3d11_get_instance_features :: proc(loc := #caller_location) -> Instance_Features {
    return {.Timed_Wait_Any}
}

d3d11_get_instance_limits :: proc(loc := #caller_location) -> (limits: Instance_Limits) {
    limits.timed_wait_any_max_count = max(uint)
    return
}

@(require_results)
d3d11_has_instance_feature :: proc(
    feature: Instance_Feature_Name,
    loc := #caller_location,
) -> bool {
    return feature == .Timed_Wait_Any
}

d3d11_instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    // D3D11 work is synchronous on the immediate context; pending futures are
    // resolved from `instance_wait_any` and `queue_submit`.
}

d3d11_instance_get_wgsl_language_features :: proc(
    instance: Instance,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Supported_WGSL_Language_Features {
    features := make(
        []WGSL_Language_Feature_Name,
        len(WGSL_LANGUAGE_FEATURES_D3D11),
        allocator,
    )
    copy(features, WGSL_LANGUAGE_FEATURES_D3D11)
    return Supported_WGSL_Language_Features{features = features}
}

@(require_results)
d3d11_instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    _ = instance
    _ = loc
    for supported in WGSL_LANGUAGE_FEATURES_D3D11 {
        if supported == feature {
            return true
        }
    }
    return false
}

d3d11_instance_backend :: proc(instance: Instance, loc := #caller_location) -> Backend_Type {
    return .D3D11
}

d3d11_instance_is_embedded :: proc(instance: Instance, loc := #caller_location) -> bool {
    return false
}

d3d11_instance_get_label :: proc(instance: Instance, loc := #caller_location) -> string {
    impl := d3d11_instance_get_impl(instance, loc)
    return impl.label
}

d3d11_instance_set_label :: proc(instance: Instance, label: string, loc := #caller_location) {
    impl := d3d11_instance_get_impl(instance, loc)
    context.allocator = impl.allocator
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    impl.label = ""
    if label != "" {
        impl.label = strings.clone(label, impl.allocator)
    }
}

d3d11_instance_add_ref :: proc(instance: Instance, loc := #caller_location) {
    impl := d3d11_instance_get_impl(instance, loc)
    add_ref(impl, loc)
}

d3d11_instance_release :: proc(instance: Instance, loc := #caller_location) {
    impl := d3d11_instance_get_impl(instance, loc)
    if release_ref(impl, loc) {
        context.allocator = impl.allocator

        if len(impl.pending_futures) > 0 {
            log.warnf("D3D11: leaked [%d] pending futures", len(impl.pending_futures))
        }
        delete(impl.pending_futures)

        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        if impl.dxgi_factory != nil {
            impl.dxgi_factory->Release()
        }

        free(impl, impl.allocator)
    }
}

d3d11_generate_report :: proc(instance: Instance, loc := #caller_location) -> Global_Report {
    return {}
}

d3d11_supported_instance_features_free_members :: proc(
    features: []Instance_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}

/*
Frees the slice returned by supported-WGSL-language-feature queries.

Inputs:

- `features`: Language-feature slice to free.
- `allocator`: Allocator that owns the slice.
*/
d3d11_supported_wgsl_language_features_free_members :: proc(
    features: []WGSL_Language_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}

// -----------------------------------------------------------------------------
// Adapter enumeration and creation
// -----------------------------------------------------------------------------

/*
Enumerates DXGI adapters matching the adapter request options.

Inputs:

- `factory`: DXGI factory used for enumeration.
- `options`: Adapter request options controlling fallback and power preference.
- `allocator`: Allocator for the returned adapter list.

Returns:

- A dynamic array of `IAdapter1` references; the caller owns each reference and
  the array.

Note:

- `force_fallback_adapter` enumerates only the WARP adapter.
- Power preference uses `IFactory6` when available, otherwise falls back to
  plain adapter enumeration.
*/
@(private = "file")
d3d11_dxgi_enum_adapters :: proc(
    factory: ^dxgi.IFactory4,
    options: Request_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> [dynamic]^dxgi.IAdapter1 {
    list := make([dynamic]^dxgi.IAdapter1, allocator)

    // Fallback requests enumerate only the WARP software adapter.
    if options.force_fallback_adapter {
        warp: ^dxgi.IAdapter1
        hr := factory->EnumWarpAdapter(dxgi.IAdapter1_UUID, cast(^rawptr)&warp)
        if win32.SUCCEEDED(hr) && warp != nil {
            append(&list, warp)
        }
        return list
    }

    // Map the public power preference to a DXGI GPU preference.
    preference: dxgi.GPU_PREFERENCE = .UNSPECIFIED
    #partial switch options.power_preference {
    case .Low_Power:
        preference = .MINIMUM_POWER
    case .High_Performance:
        preference = .HIGH_PERFORMANCE
    }

    // Prefer IFactory6's preference-aware enumeration when available.
    factory6: ^dxgi.IFactory6
    use_factory6 :=
        win32.SUCCEEDED(factory->QueryInterface(dxgi.IFactory6_UUID, cast(^rawptr)&factory6)) &&
        factory6 != nil
    defer if use_factory6 {
        factory6->Release()
    }

    // Enumerate adapters until the factory reports no more matches.
    for i: u32 = 0;; i += 1 {
        adapter: ^dxgi.IAdapter1
        hr: dxgi.HRESULT
        if use_factory6 {
            hr = factory6->EnumAdapterByGpuPreference(
                i,
                preference,
                dxgi.IAdapter1_UUID,
                cast(^rawptr)&adapter,
            )
        } else {
            hr = factory->EnumAdapters1(i, &adapter)
        }

        if hr == dxgi.ERROR_NOT_FOUND {
            break
        }
        if !win32.SUCCEEDED(hr) || adapter == nil {
            break
        }
        append(&list, adapter)
    }

    return list
}

@(private = "file")
d3d11_instance_rate_adapter :: proc(
    impl: ^D3D11_Adapter_Impl,
    options: Request_Adapter_Options,
) -> u32 {
    score: u32 = 1

    if options.force_fallback_adapter {
        if impl.adapter_type != .Cpu {
            return 0
        }
    } else {
        #partial switch options.power_preference {
        case .High_Performance:
            #partial switch impl.adapter_type {
            case .Discrete_Gpu:
                score += 1000
            case .Integrated_Gpu:
                score += 100
            case .Virtual_Gpu:
                score += 50
            case .Cpu:
                score += 10
            case .Unknown:
                score += 1
            }
        case .Low_Power:
            #partial switch impl.adapter_type {
            case .Integrated_Gpu:
                score += 1000
            case .Virtual_Gpu:
                score += 100
            case .Cpu:
                score += 50
            case .Discrete_Gpu:
                score += 10
            case .Unknown:
                score += 1
            }
        case .None:
            if impl.adapter_type == .Discrete_Gpu {
                score += 100
            }
            if impl.adapter_type == .Integrated_Gpu {
                score += 50
            }
        }
    }

    score += impl.limits.max_texture_dimension_2d
    return score
}

@(require_results)
d3d11_instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    impl := d3d11_instance_get_impl(instance, loc)

    // Reject requests explicitly targeting another backend.
    if options.backend_type != .Undefined && options.backend_type != .D3D11 {
        return {}
    }

    // Enumerate candidates using scratch storage; release adapter refs after.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    adapters := d3d11_dxgi_enum_adapters(impl.dxgi_factory, options, ta, loc)
    defer {
        for a in adapters {
            if a != nil {
                a->Release()
            }
        }
        delete(adapters)
    }

    best: D3D11_Adapter_Impl
    has_best := false
    best_score: u32

    for dxgi_adapter in adapters {
        candidate, ok := d3d11_create_adapter(dxgi_adapter, impl)
        if !ok {
            continue
        }

        score := d3d11_instance_rate_adapter(&candidate, options)
        if score == 0 {
            d3d11_adapter_uninit(&candidate)
            continue
        }

        if !has_best || score > best_score {
            if has_best {
                d3d11_adapter_uninit(&best)
            }
            best = candidate
            best_score = score
            has_best = true
        } else {
            d3d11_adapter_uninit(&candidate)
        }
    }

    if !has_best {
        log.error("D3D11: no suitable adapter found")
        return {}
    }

    adapter_impl := new_clone(best, impl.allocator)
    if adapter_impl == nil {
        d3d11_adapter_uninit(&best)
        return {}
    }
    init_ref(adapter_impl)
    add_ref(impl, loc)

    return Adapter(adapter_impl)
}

@(require_results)
d3d11_instance_enumerate_adapters :: proc(
    instance: Instance,
    options: Instance_Enumerate_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Adapter {
    impl := d3d11_instance_get_impl(instance, loc)

    // No backend filter or a matching DX11 filter allows enumeration.
    if options.backends != {} && .DX11 not_in options.backends {
        return nil
    }

    // Enumerate DXGI adapters with scratch storage and release refs afterward.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta)

    adapters := d3d11_dxgi_enum_adapters(impl.dxgi_factory, {}, ta, loc)
    defer {
        for a in adapters {
            if a != nil {
                a->Release()
            }
        }
        delete(adapters)
    }

    out := make([dynamic]Adapter, 0, len(adapters), allocator)
    for dxgi_adapter in adapters {
        candidate, ok := d3d11_create_adapter(dxgi_adapter, impl)
        if !ok {
            continue
        }
        adapter_impl := new_clone(candidate, impl.allocator)
        if adapter_impl == nil {
            d3d11_adapter_uninit(&candidate)
            continue
        }
        init_ref(adapter_impl)
        add_ref(impl, loc)
        append(&out, Adapter(adapter_impl))
    }
    return out[:]
}

// -----------------------------------------------------------------------------
// Futures
// -----------------------------------------------------------------------------

D3D11_FUTURE_MIXED_DEVICE_WAIT_SLICE :: time.Millisecond

@(require_results)
d3d11_future_wait_device :: proc(userdata: Future_Data) -> (device: Device, ok: bool) {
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

d3d11_future_register :: proc(
    instance: Instance,
    future: Future_Impl,
    loc := #caller_location,
) -> Future {
    impl := d3d11_instance_get_impl(instance, loc)
    id := intr.atomic_add(&impl.current_future_id, 1)

    sync.guard(&impl.future_mtx)
    impl.pending_futures[id] = future
    sync.cond_broadcast(&impl.future_cond)

    return {id}
}

d3d11_future_resolve :: proc(instance: Instance, id: u64, loc := #caller_location) {
    if id == 0 {
        return
    }
    impl := d3d11_instance_get_impl(instance, loc)

    pending: Future_Impl
    found := false
    {
        sync.guard(&impl.future_mtx)
        if existing, ok := impl.pending_futures[id]; ok {
            pending = existing
            found = true
            delete_key(&impl.pending_futures, id)
        }
    }
    if found && pending.resolve != nil {
        pending.resolve(pending.userdata)
    }
}

// Resolves every future whose producer already set `ready`.
d3d11_instance_poll_futures :: proc(instance: Instance, loc := #caller_location) {
    impl := d3d11_instance_get_impl(instance, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    to_resolve := make([dynamic]Future_Impl, 0, 0, ta)

    {
        sync.guard(&impl.future_mtx)
        for id, pending in impl.pending_futures {
            if pending.ready {
                append(&to_resolve, pending)
                delete_key(&impl.pending_futures, id)
            }
        }
    }
    for pending in to_resolve {
        if pending.resolve != nil {
            pending.resolve(pending.userdata)
        }
    }
}

d3d11_instance_wait_any :: proc(
    instance: Instance,
    futures: []^Future_Wait_Info,
    timeout_ns: u64 = max(u64),
    loc := #caller_location,
) -> Wait_Status {
    impl := d3d11_instance_get_impl(instance, loc)

    if timeout_ns != 0 && timeout_ns != max(u64) {
        if !d3d11_has_instance_feature(.Timed_Wait_Any, loc) {
            return .Error
        }
        limit := d3d11_get_instance_limits(loc).timed_wait_any_max_count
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
                if f.completed {
                    continue
                }
                id := f.future.id
                if id == 0 {
                    f.completed = true
                    resolved = true
                    continue
                }
                pending, ok := impl.pending_futures[id]
                if !ok {
                    f.completed = true
                    resolved = true
                    continue
                }
                if pending.poll && !pending.ready {
                    if dev, has_device := d3d11_future_wait_device(pending.userdata); has_device {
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
            wait_slice := D3D11_FUTURE_MIXED_DEVICE_WAIT_SLICE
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
