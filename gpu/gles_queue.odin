#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"
import gl "lib/gl"

Gles_Queue_Impl :: struct {
    using base: _Queue_Impl,
    handle:     Gles_Queue_Handle,
    label:      string,
}

@(require_results)
gles_queue_get_impl :: #force_inline proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^Gles_Queue_Impl {
    device_impl := gles_device_get_impl(queue.device, loc)
    return get_handle_impl(&device_impl.queues, queue.handle, loc)
}

@(require_results)
gles_queue_get_internal_impl :: proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^_Queue_Impl {
    return &gles_queue_get_impl(queue, loc).base
}

gles_queue_create :: proc(device: Device, label: string, loc := #caller_location) -> Queue {
    device_impl := gles_device_get_impl(device, loc)
    impl, handle := add_impl(&device_impl.queues, Gles_Queue_Impl {
        base = _Queue_Impl{device = device},
        handle = {},
    })
    if impl == nil {
        return {}
    }
    impl.handle = handle
    if label != "" {
        impl.label = strings.clone(label, device_impl.allocator)
    }
    return new_handle(Queue, device, handle)
}

// Drops the device-owned reference to its default queue.
gles_queue_release_internal :: proc(queue: Queue, loc := #caller_location) {
    if queue == {} {
        return
    }
    device_impl := gles_device_get_impl(queue.device, loc)
    impl := dhm_get_if_valid(&device_impl.queues, unpack_handle(Gles_Queue_Handle, queue.handle))
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.queues, impl.handle)
    }
}

gles_queue_get_label :: proc(queue: Queue, loc := #caller_location) -> string {
    return gles_queue_get_impl(queue, loc).label
}

gles_queue_set_label :: proc(queue: Queue, label: string, loc := #caller_location) {
    impl := gles_queue_get_impl(queue, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_queue_add_ref :: proc(queue: Queue, loc := #caller_location) {
    impl := gles_queue_get_impl(queue, loc)
    add_ref(impl, loc)
}

gles_queue_release :: proc(queue: Queue, loc := #caller_location) {
    if queue == {} {
        return
    }
    device_impl := gles_device_get_impl(queue.device, loc)
    impl := dhm_get_if_valid(&device_impl.queues, unpack_handle(Gles_Queue_Handle, queue.handle))
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.queues, impl.handle)
    }
}

gles_queue_get_timestamp_period :: proc(queue: Queue, loc := #caller_location) -> f32 {
    if queue == {} {
        return 0
    }
    impl := gles_queue_get_impl(queue, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    if device_impl.caps.has_timer_query && device_impl.caps.timestamp_query_bits > 0 {
        // WebGL timer query results are already in nanoseconds.
        return 1.0
    }
    return 0
}

gles_queue_get_native_metal_command_queue :: proc(
    queue: Queue,
    loc := #caller_location,
) -> rawptr {
    _ = queue
    _ = loc
    return nil
}

gles_queue_on_submitted_work_done :: proc(
    queue: Queue,
    callback_info: Queue_Work_Done_Callback_Info,
    loc := #caller_location,
) -> Future {
    _ = queue
    _ = loc
    if callback_info.callback != nil {
        callback_info.callback(.Success, "", callback_info.userdata1, callback_info.userdata2)
    }
    return {}
}

gles_queue_submit_for_index :: proc(
    queue: Queue,
    commands: []Command_Buffer,
    loc := #caller_location,
) -> Submission_Index {
    impl := gles_queue_get_impl(queue, loc)
    device_impl := gles_device_get_impl(impl.device, loc)

    valid := true
    cmd_impls := make([dynamic]^Gles_Command_Buffer_Impl, 0, len(commands), context.temp_allocator)
    defer delete(cmd_impls)

    for command_buffer in commands {
        if command_buffer == {} {
            gpu_report_validation_error(impl.device, "command buffer is not live", loc)
            valid = false
            continue
        }
        if command_buffer.device != impl.device {
            gpu_report_validation_error(
                impl.device,
                "command buffer belongs to another device",
                loc,
            )
            valid = false
            continue
        }
        cb_impl := dhm_get_if_valid(
            &device_impl.command_buffers,
            unpack_handle(Gles_Command_Buffer_Handle, command_buffer.handle),
        )
        if cb_impl == nil {
            gpu_report_validation_error(impl.device, "command buffer is not live", loc)
            valid = false
            continue
        }
        if cb_impl.submitted {
            gpu_report_validation_error(
                impl.device,
                "command buffer has already been submitted",
                loc,
            )
            valid = false
            continue
        }
        cb_impl.submitted = true
        if cb_impl.invalid {
            gpu_report_validation_error(impl.device, "command buffer is invalid", loc)
            valid = false
            continue
        }
        append(&cmd_impls, cb_impl)
    }
    if !valid {
        return {}
    }

    validation_cache := Gles_Submit_Validation_Cache{}
    validation_ok := true
    for cb_impl in cmd_impls {
        validation_ok &= gles_validate_submit_commands(
            device_impl,
            &cb_impl.commands,
            &validation_cache,
            loc,
        )
    }
    if !validation_ok {
        return {}
    }

    // Reset shared GL state to a known baseline before replaying.
    gl.bind_vertex_array(device_impl.main_vao)
    gl.bind_framebuffer(gl.FRAMEBUFFER, {})
    gl.disable(gl.BLEND)
    gl.disable(gl.DEPTH_TEST)
    gl.disable(gl.STENCIL_TEST)
    gl.disable(gl.SCISSOR_TEST)
    gl.disable(gl.CULL_FACE)
    gl.disable(gl.POLYGON_OFFSET_FILL)
    gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE)
    if device_impl.caps.has_depth_clamp {
        gl.disable(gl.DEPTH_CLAMP)
    }
    if device_impl.caps.has_provoking_vertex {
        // WebGPU's flat interpolation defaults to the first vertex; WebGL
        // defaults to the last vertex.
        gl.provoking_vertex(gl.FIRST_VERTEX_CONVENTION)
    }
    gl.pixel_store_i32(gl.UNPACK_ALIGNMENT, 1)
    gl.pixel_store_i32(gl.PACK_ALIGNMENT, 1)
    gl.pixel_store_i32(gl.UNPACK_ROW_LENGTH, 0)
    gl.pixel_store_i32(gl.UNPACK_IMAGE_HEIGHT, 0)
    gl.pixel_store_i32(gl.PACK_ROW_LENGTH, 0)

    for cb_impl in cmd_impls {
        gles_replay_command_buffer(device_impl, cb_impl, loc)
    }
    gl.flush()
    return 0
}

gles_queue_submit :: proc(queue: Queue, commands: []Command_Buffer, loc := #caller_location) {
    _ = gles_queue_submit_for_index(queue, commands, loc)
}

gles_queue_write_buffer_raw :: proc(
    queue: Queue,
    buffer: Buffer,
    offset: u64,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := gles_queue_get_impl(queue, loc)
    buffer_impl, ok := gles_lookup_buffer(impl.device, buffer, loc)
    if !ok {
        return
    }
    if .Copy_Dst not_in buffer_impl.public_usage {
        gpu_report_validation_error(
            impl.device,
            "queue write buffer requires the [Copy_Dst] usage",
            loc,
        )
        return
    }
    #partial switch _ in buffer_impl.map_state {
    case Buffer_Map_State_Active:
        gpu_report_validation_error(impl.device, "buffer cannot be written while mapped", loc)
        return
    case Buffer_Map_State_Waiting:
        gpu_report_validation_error(
            impl.device,
            "buffer cannot be written while a mapping is pending",
            loc,
        )
        return
    case Buffer_Map_State_Init:
        gpu_report_validation_error(
            impl.device,
            "buffer cannot be written while mapped at creation",
            loc,
        )
        return
    case:
    }
    if offset % 4 != 0 || u64(size) % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "queue write buffer offset and size must be multiples of 4",
            loc,
        )
        return
    }
    if offset > buffer_impl.visible_size || u64(size) > buffer_impl.visible_size - offset {
        gpu_report_validation_error(
            impl.device,
            "queue write buffer range exceeds the buffer size",
            loc,
        )
        return
    }
    if size == 0 {
        return
    }
    if data == nil {
        gpu_report_validation_error(impl.device, "queue write buffer data is nil", loc)
        return
    }
    start := int(offset)
    end := start + int(size)
    if start < 0 || end > len(buffer_impl.shadow) {
        return
    }
    copy(buffer_impl.shadow[start:end], (cast([^]u8)data)[:int(size)])
    if !buffer_impl.destroyed && buffer_impl.gl_buffer != 0 {
        gles_buffer_upload_range(buffer_impl, offset, u64(size))
        gl.bind_buffer(buffer_impl.target, {})
    }
}

gles_queue_write_texture :: proc(
    queue: Queue,
    destination: Texel_Copy_Texture_Info,
    data: []u8,
    data_layout: Texel_Copy_Buffer_Layout,
    write_size: Extent_3D,
    loc := #caller_location,
) {
    impl := gles_queue_get_impl(queue, loc)
    tex_impl, ok := gles_lookup_texture(impl.device, destination.texture, loc)
    if !ok {
        return
    }
    if .Copy_Dst not_in tex_impl.desc.usage {
        gpu_report_validation_error(
            impl.device,
            "queue write texture destination is missing the [Copy_Dst] usage",
            loc,
        )
        return
    }
    if tex_impl.desc.sample_count > 1 {
        gpu_report_validation_error(
            impl.device,
            "queue write texture cannot target a multisampled texture",
            loc,
        )
        return
    }
    if write_size.width == 0 || write_size.height == 0 || write_size.depth_or_array_layers == 0 {
        return
    }
    if !gles_copy_aspect_valid(tex_impl.desc.format, destination.aspect, loc) ||
       !texture_format_depth_stencil_copy_supported(
               tex_impl.desc.format,
               destination.aspect,
               true,
           ) {
        gpu_report_validation_error(
            impl.device,
            "queue write texture aspect is not valid for the texture format",
            loc,
        )
        return
    }
    if destination.mip_level >= tex_impl.desc.mip_level_count {
        gpu_report_validation_error(
            impl.device,
            "queue write texture mip level is out of bounds",
            loc,
        )
        return
    }
    if !gles_texture_copy_region_validate(
        impl.device,
        tex_impl,
        destination.mip_level,
        destination.origin,
        write_size,
        destination.aspect,
        loc,
    ) {
        return
    }
    if texture_format_is_compressed(tex_impl.desc.format) {
        tex_info := Texel_Copy_Texture_Info {
            texture   = destination.texture,
            mip_level = destination.mip_level,
            origin    = destination.origin,
            aspect    = destination.aspect,
        }
        if !gles_compressed_copy_from_buffer_to_shadow(
            tex_impl,
            tex_info,
            data,
            data_layout,
            write_size,
            loc,
        ) {
            return
        }
        block_width, block_height := texture_format_block_dimensions(tex_impl.desc.format, loc)
        width_blocks := write_size.width / block_width
        height_blocks := write_size.height / block_height
        for z in 0 ..< write_size.depth_or_array_layers {
            layer := destination.origin.z + z
            _ = gles_compressed_upload_shadow_region(
                tex_impl,
                destination.mip_level,
                layer,
                destination.origin.x,
                destination.origin.y,
                width_blocks,
                height_blocks,
                loc,
            )
        }
        return
    }
    block_w, block_h := texture_format_block_dimensions(tex_impl.desc.format, loc)
    block_bytes := texture_format_block_copy_size(tex_impl.desc.format, destination.aspect, loc)
    if block_bytes == 0 {
        gpu_report_validation_error(
            impl.device,
            "queue write texture format is not supported by the WebGL2 backend",
            loc,
        )
        return
    }
    row_bytes := ((write_size.width + block_w - 1) / block_w) * block_bytes
    blocks_y := (write_size.height + block_h - 1) / block_h
    multiple_rows := write_size.height > 1 || write_size.depth_or_array_layers > 1
    pitch := data_layout.bytes_per_row
    if pitch == 0 || pitch == COPY_STRIDE_UNDEFINED {
        if multiple_rows {
            gpu_report_validation_error(
                impl.device,
                "queue write texture requires bytes_per_row",
                loc,
            )
            return
        }
        pitch = row_bytes
    } else if pitch < row_bytes {
        gpu_report_validation_error(
            impl.device,
            "queue write texture bytes_per_row is too small",
            loc,
        )
        return
    }
    rows_per_image := data_layout.rows_per_image
    if rows_per_image == 0 || rows_per_image == COPY_STRIDE_UNDEFINED {
        if write_size.depth_or_array_layers > 1 {
            gpu_report_validation_error(
                impl.device,
                "queue write texture requires rows_per_image",
                loc,
            )
            return
        }
        rows_per_image = blocks_y
    } else if rows_per_image < blocks_y {
        gpu_report_validation_error(
            impl.device,
            "queue write texture rows_per_image is too small",
            loc,
        )
        return
    }
    total :=
        u64(data_layout.offset) +
        u64(write_size.depth_or_array_layers - 1) * u64(rows_per_image) * u64(pitch) +
        u64(blocks_y - 1) * u64(pitch) +
        u64(row_bytes)
    if total > u64(len(data)) {
        gpu_report_validation_error(impl.device, "queue write texture data is too small", loc)
        return
    }
    _ = gles_upload_texture_data(tex_impl, destination, data, data_layout, write_size, loc)
}
