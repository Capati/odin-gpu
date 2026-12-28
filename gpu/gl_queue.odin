#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"
import gl "lib/gl"

/*
WebGL2 queue handles, submission and host-side write entry points.

The payload wraps the shared queue header with its table key and owned
label. WebGL2 exposes no command buffers of its own, so submission
validates, resets the shared GL state and replays the recorded commands
directly into the WebGL command stream; queue writes validate and then
upload host data through the buffer and texture shadow paths.
*/

/*
State for one WebGL2 queue handle.

The queue itself holds no backend objects: submissions replay
synchronously on the calling thread, so only the header, table key and
debug label are stored.
*/
GL_Queue_Impl :: struct {
    // Shared queue fields: owning device and reference count.
    using base: _Queue_Impl,
    // Key of this queue in the device queue table.
    handle:     GL_Queue_Handle,
    // Owned debug label text.
    label:      string,
}

/*
Resolves a queue handle to its WebGL2 implementation.

Inputs:

- `queue`: Queue handle to look up.

Returns:

- Pointer to the live `GL_Queue_Impl`.

Note:

- Panics when the device or the table handle is invalid or stale.
*/
@(require_results)
gl_queue_get_impl :: #force_inline proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^GL_Queue_Impl {
    // Resolve through the owning device's queue table.
    device_impl := gl_device_get_impl(queue.device, loc)
    return get_handle_impl(&device_impl.queues, queue.handle, loc)
}

/*
Returns the shared `_Queue_Impl` portion of a queue.

Inputs:

- `queue`: Queue handle to resolve.

Returns:

- Pointer to the shared queue header.
*/
@(require_results)
gl_queue_get_internal_impl :: proc "contextless" (
    queue: Queue,
    loc := #caller_location,
) -> ^_Queue_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_queue_get_impl(queue, loc).base
}

/*
Creates a WebGL2 queue handle for a device.

Inputs:

- `device`: Device that will own the queue.
- `label`: Optional debug label.
- `loc`: Caller location reported by handle lookups.

Returns:

- A new `Queue` handle with one reference, or `{}` when the table insert
  failed.

Note:

- The device retains the first queue it creates as its default queue.
*/
gl_queue_create :: proc(device: Device, label: string, loc := #caller_location) -> Queue {
    device_impl := gl_device_get_impl(device, loc)
    // Publish the table entry with a zero handle before it is keyed.
    impl, handle := add_impl(&device_impl.queues, GL_Queue_Impl {
        base = _Queue_Impl{device = device},
        handle = {},
    })
    if impl == nil {
        return {}
    }
    // Key the entry, clone the optional label and hand out the public handle.
    impl.handle = handle
    if label != "" {
        impl.label = strings.clone(label, device_impl.allocator)
    }
    return new_handle(Queue, device, handle)
}

/*
Drops the device-owned reference to the device's default queue.

Inputs:

- `queue`: Queue handle whose device-owned reference is dropped.
- `loc`: Caller location reported by handle lookups.

Note:

- Empty and stale handles are ignored; the last reference frees the label
  and retires the queue table entry.
- Callers that obtained the queue from `device_get_queue` hold their own
  reference, so the entry stays alive until they release it.
*/
gl_queue_release_internal :: proc(queue: Queue, loc := #caller_location) {
    // Empty handles name no live queue.
    if queue == {} {
        return
    }
    device_impl := gl_device_get_impl(queue.device, loc)
    // Probe without panicking so stale handles are ignored.
    impl := dhm_get_if_valid(&device_impl.queues, unpack_handle(GL_Queue_Handle, queue.handle))
    if impl == nil {
        return
    }
    // Drop the label and retire the table entry with the last reference.
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.queues, impl.handle)
    }
}

/*
Returns the queue's debug label.

Inputs:

- `queue`: Queue to query.

Returns:

- The stored label string.
*/
gl_queue_get_label :: proc(queue: Queue, loc := #caller_location) -> string {
    // Return the owned label stored on the implementation.
    return gl_queue_get_impl(queue, loc).label
}

/*
Replaces the queue's debug label.

Inputs:

- `queue`: Queue whose label is replaced.
- `label`: New label text.
*/
gl_queue_set_label :: proc(queue: Queue, label: string, loc := #caller_location) {
    impl := gl_queue_get_impl(queue, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the queue's reference count.

Inputs:

- `queue`: Queue to retain.
*/
gl_queue_add_ref :: proc(queue: Queue, loc := #caller_location) {
    impl := gl_queue_get_impl(queue, loc)
    // Retain the queue implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 queue handle.

Inputs:

- `queue`: Queue handle whose reference is dropped.

Note:

- Empty and stale handles are ignored; the last reference frees the label
  and retires the queue table entry.
*/
gl_queue_release :: proc(queue: Queue, loc := #caller_location) {
    // Empty handles name no live queue.
    if queue == {} {
        return
    }
    device_impl := gl_device_get_impl(queue.device, loc)
    // Probe without panicking so stale handles are ignored.
    impl := dhm_get_if_valid(&device_impl.queues, unpack_handle(GL_Queue_Handle, queue.handle))
    if impl == nil {
        return
    }
    // Free the label and retire the table entry with the last reference.
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.queues, impl.handle)
    }
}

/*
Returns the timestamp period for one GPU timestamp tick.

Inputs:

- `queue`: Queue whose device is queried.

Returns:

- `1.0` (nanoseconds per tick) when timer queries are available, otherwise
  `0`.

Note:

- WebGL timer query results are already expressed in nanoseconds, so no
  counter-frequency conversion is needed.
*/
gl_queue_get_timestamp_period :: proc(queue: Queue, loc := #caller_location) -> f32 {
    // An empty queue handle names no device to query.
    if queue == {} {
        return 0
    }
    impl := gl_queue_get_impl(queue, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    if device_impl.caps.has_timer_query && device_impl.caps.timestamp_query_bits > 0 {
        // WebGL timer query results are already in nanoseconds.
        return 1.0
    }
    return 0
}

/*
Returns the native Metal command queue.

Inputs:

- `queue`: Queue to query.

Returns:

- `nil`; the WebGL2 backend has no Metal command queue.
*/
gl_queue_get_native_metal_command_queue :: proc(
    queue: Queue,
    loc := #caller_location,
) -> rawptr {
    // Unsupported on WebGL2: there is no native command queue to expose.
    _ = queue
    _ = loc
    return nil
}

/*
Returns a future (and optional callback) for submitted work completion.

Inputs:

- `queue`: Queue whose submitted work is tracked.
- `callback_info`: Optional work-done callback and userdata.
- `loc`: Caller location.

Returns:

- `{}`; the completion callback fires synchronously because submission
  replays the recorded work and flushes the GL command stream.
*/
gl_queue_on_submitted_work_done :: proc(
    queue: Queue,
    callback_info: Queue_Work_Done_Callback_Info,
    loc := #caller_location,
) -> Future {
    // Submission is synchronous, so the callback can fire immediately.
    _ = queue
    _ = loc
    if callback_info.callback != nil {
        callback_info.callback(.Success, "", callback_info.userdata1, callback_info.userdata2)
    }
    return {}
}

/*
Validates command buffers, replays them and returns a submission index.

Inputs:

- `queue`: Queue receiving the submission.
- `commands`: Command buffers to execute in order.
- `loc`: Caller location reported by validation.

Returns:

- Always `0` on success, because WebGL2 submissions complete synchronously;
  `{}` (also `0`) when command validation failed.

Note:

- Command buffers are marked submitted before submit-time resource
  validation, matching the other backends, so a failed submit still
  consumes them.
- Shared GL state is reset to a fixed baseline before replaying so no
  pipeline inherits state from a previous submission.
*/
gl_queue_submit_for_index :: proc(
    queue: Queue,
    commands: []Command_Buffer,
    loc := #caller_location,
) -> Submission_Index {
    impl := gl_queue_get_impl(queue, loc)
    device_impl := gl_device_get_impl(impl.device, loc)

    valid := true
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    // Resolve and validate every command buffer before touching GL state.
    cmd_impls := make([dynamic]^GL_Command_Buffer_Impl, 0, len(commands), ta)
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
            unpack_handle(GL_Command_Buffer_Handle, command_buffer.handle),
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

    // Run submit-time resource validation across all command buffers.
    validation_cache := GL_Submit_Validation_Cache{}
    validation_ok := true
    for cb_impl in cmd_impls {
        validation_ok &= gl_validate_submit_commands(
            device_impl,
            &cb_impl.commands,
            &validation_cache,
            loc,
        )
    }
    if !validation_ok {
        return {}
    }

    // Lock the device's GL context for the state reset and replay.
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Reset shared GL state to a known baseline before replaying.
    gl.bind_vertex_array(device_impl.main_vao)
    gl.bind_framebuffer(gl.FRAMEBUFFER, {})
    // Disable every pipeline-owned capability so nothing leaks between submits.
    gl.disable(gl.BLEND)
    gl.disable(gl.DEPTH_TEST)
    gl.disable(gl.STENCIL_TEST)
    gl.disable(gl.SCISSOR_TEST)
    gl.disable(gl.CULL_FACE)
    gl.disable(gl.POLYGON_OFFSET_FILL)
    gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE)
    if !device_impl.caps.version.is_embedded {
        // The translated vertex shaders write `gl_PointSize`, which only has an
        // effect on desktop GL when point size programming is enabled.
        gl.enable(gl.PROGRAM_POINT_SIZE)
    }
    if device_impl.caps.has_depth_clamp {
        gl.disable(gl.DEPTH_CLAMP)
    }
    if device_impl.caps.has_provoking_vertex {
        // WebGPU's flat interpolation defaults to the first vertex; WebGL
        // defaults to the last vertex.
        gl.provoking_vertex(gl.FIRST_VERTEX_CONVENTION)
    }
    // Upload paths pass tightly packed rows with no row length or image height.
    gl.pixel_store_i32(gl.UNPACK_ALIGNMENT, 1)
    gl.pixel_store_i32(gl.PACK_ALIGNMENT, 1)
    gl.pixel_store_i32(gl.UNPACK_ROW_LENGTH, 0)
    gl.pixel_store_i32(gl.UNPACK_IMAGE_HEIGHT, 0)
    gl.pixel_store_i32(gl.PACK_ROW_LENGTH, 0)

    // Replay each command buffer into the WebGL command stream.
    for cb_impl in cmd_impls {
        gl_replay_command_buffer(device_impl, cb_impl, loc)
    }
    // Flush so the browser starts executing the recorded work promptly.
    gl.flush()
    return 0
}

/*
Submits command buffers to the queue.

Inputs:

- `queue`: Queue receiving the submission.
- `commands`: Command buffers to execute.

Note:

- Delegates to `gl_queue_submit_for_index` and discards the submission
  index.
*/
gl_queue_submit :: proc(queue: Queue, commands: []Command_Buffer, loc := #caller_location) {
    // The submission index is always zero on WebGL2; nothing to propagate.
    #force_inline gl_queue_submit_for_index(queue, commands, loc)
}

/*
Writes host bytes into a buffer through the queue.

Inputs:

- `queue`: Queue receiving the write.
- `buffer`: Destination buffer with `Copy_Dst` usage.
- `offset`: Destination byte offset; must be a multiple of four.
- `data`: Source bytes.
- `size`: Byte count; must be a multiple of four.
- `loc`: Caller location reported by validation.

Note:

- Rejects buffers that are mapped or awaiting a mapping, unaligned
  offset/size and out-of-range writes.
- The write is applied immediately: the bytes are mirrored into the host
  shadow and uploaded to the GL buffer when one still exists.
*/
gl_queue_write_buffer_raw :: proc(
    queue: Queue,
    buffer: Buffer,
    offset: u64,
    data: rawptr,
    size: uint,
    loc := #caller_location,
) {
    impl := gl_queue_get_impl(queue, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Validate destination liveness, usage, mapping state, alignment and range.
    buffer_impl, ok := gl_lookup_buffer(impl.device, buffer, loc)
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
    // A buffer cannot be written while a mapping is active or pending.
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
    // WebGPU requires four-byte aligned write offsets and sizes.
    if offset % 4 != 0 || u64(size) % 4 != 0 {
        gpu_report_validation_error(
            impl.device,
            "queue write buffer offset and size must be multiples of 4",
            loc,
        )
        return
    }
    // The written range must stay inside the application-visible size.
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
    // Mirror the bytes into the CPU shadow so later uploads stay coherent.
    start := int(offset)
    end := start + int(size)
    if start < 0 || end > len(buffer_impl.shadow) {
        return
    }
    gl_buffer_sync_from_gpu(buffer_impl, loc)
    copy(buffer_impl.shadow[start:end], (cast([^]u8)data)[:int(size)])
    // Push the written range to GL storage when the buffer still has one.
    if !buffer_impl.destroyed && buffer_impl.gl_buffer != 0 {
        gl_buffer_upload_range(buffer_impl, offset, u64(size))
        gl.bind_buffer(buffer_impl.target, {})
    }
}

/*
Writes host bytes into a texture subresource through the queue.

Inputs:

- `queue`: Queue receiving the write.
- `destination`: Destination subresource (texture, mip, origin, aspect).
- `data`: Source bytes.
- `data_layout`: Byte offset, row pitch and rows per image.
- `write_size`: Copy extent in texels.
- `loc`: Caller location reported by validation.

Note:

- Rejects missing `Copy_Dst`, multisampled textures, invalid aspects, mip
  levels outside the range and malformed layout/size ranges.
- Compressed formats copy into the block shadow and upload the touched
  blocks; other formats upload the validated region directly.
*/
gl_queue_write_texture :: proc(
    queue: Queue,
    destination: Texel_Copy_Texture_Info,
    data: []u8,
    data_layout: Texel_Copy_Buffer_Layout,
    write_size: Extent_3D,
    loc := #caller_location,
) {
    impl := gl_queue_get_impl(queue, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Validate the destination texture, usage, format aspects, mip and bounds.
    tex_impl, ok := gl_lookup_texture(impl.device, destination.texture, loc)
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
    if !_texture_buffer_copy_aspect_valid(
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
    if !_texture_copy_region_validate(
        impl.device,
        &tex_impl.base,
        destination.mip_level,
        destination.origin,
        write_size,
        destination.aspect,
        loc,
    ) {
        return
    }
    // Compressed formats copy into the block shadow and upload per layer.
    if texture_format_is_compressed(tex_impl.desc.format) {
        tex_info := Texel_Copy_Texture_Info {
            texture   = destination.texture,
            mip_level = destination.mip_level,
            origin    = destination.origin,
            aspect    = destination.aspect,
        }
        if !gl_compressed_copy_from_buffer_to_shadow(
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
            _ = gl_compressed_upload_shadow_region(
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
    // Resolve the texel layout, then validate the row and image pitches.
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
    // The last addressed byte must still be inside the source slice.
    total :=
        u64(data_layout.offset) +
        u64(write_size.depth_or_array_layers - 1) * u64(rows_per_image) * u64(pitch) +
        u64(blocks_y - 1) * u64(pitch) +
        u64(row_bytes)
    if total > u64(len(data)) {
        gpu_report_validation_error(impl.device, "queue write texture data is too small", loc)
        return
    }
    // Upload the validated region through the shared texture upload path.
    _ = gl_upload_texture_data(tex_impl, destination, data, data_layout, write_size, loc)
}

/*
Reports whether a texture format can receive an external image copy.

Inputs:

- `format`: Destination texture format.

Returns:

- `true` for the WebGPU copy-external-image destination formats supported by
  the WebGL2 backend.
*/
@(require_results)
gl_external_image_dst_format_valid :: proc(format: Texture_Format) -> bool {
    #partial switch format {
    case .R8_Unorm,
         .R16_Float,
         .R32_Float,
         .RG8_Unorm,
         .RG16_Float,
         .RG32_Float,
         .RGBA8_Unorm,
         .RGBA8_Unorm_Srgb,
         .BGRA8_Unorm,
         .BGRA8_Unorm_Srgb,
         .RGB10A2_Unorm,
         .RGBA16_Float,
         .RGBA32_Float:
        return true
    }
    return false
}

/*
Copies a browser external image into a WebGL2 texture.

Inputs:

- `queue`: Queue owning the destination device and GL context.
- `source`: External image source, source origin and Y-flip flag.
- `destination`: Destination texture subresource and tagged-copy options.
- `copy_size`: Width, height and single-layer depth of the upload.
- `loc`: Caller location used for validation diagnostics.

Note:

- Only implemented on the JavaScript target; native targets report that the
  operation is WebGL2-only.
- Sets the WebGL `UNPACK_FLIP_Y_WEBGL` and
  `UNPACK_PREMULTIPLY_ALPHA_WEBGL` pixel-store flags from the source and
  destination options, then restores them to false.
*/
gl_queue_copy_external_image_to_texture :: proc(
    queue: Queue,
    source: Copy_External_Image_Source_Info,
    destination: Copy_External_Image_Dest_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    when ODIN_OS != .JS {
        impl := gl_queue_get_impl(queue, loc)
        _ = source
        _ = destination
        _ = copy_size
        gpu_report_validation_error(
            impl.device,
            "copy_external_image_to_texture is only supported by the WebGL2 backend",
            loc,
        )
    } else {
        // The WebGL pixel-store parameters that control DOM image uploads.
        UNPACK_FLIP_Y_WEBGL :: u32(0x9240)
        UNPACK_PREMULTIPLY_ALPHA_WEBGL :: u32(0x9241)

        impl := gl_queue_get_impl(queue, loc)
        device_impl := gl_device_get_impl(impl.device, loc)
        inst_impl := gl_instance_get_impl(device_impl.instance, loc)
        gl_platform_context_guard(&inst_impl.gl_context, loc)

        if source.source.selector == "" {
            gpu_report_validation_error(
                impl.device,
                "external image source selector is empty",
                loc,
            )
            return
        }
        kind_ok := true
        #partial switch source.source.kind {
        case .Image_Bitmap,
             .HTML_Image_Element,
             .HTML_Video_Element,
             .HTML_Canvas_Element,
             .Offscreen_Canvas:
        case:
            kind_ok = false
        }
        if !kind_ok {
            gpu_report_validation_error(
                impl.device,
                "external image source kind is invalid",
                loc,
            )
            return
        }
        if source.origin[0] != 0 || source.origin[1] != 0 {
            gpu_report_validation_error(
                impl.device,
                "external image source origin must be zero on the WebGL2 backend",
                loc,
            )
            return
        }
        if destination.color_space != .SRGB {
            gpu_report_validation_error(
                impl.device,
                "external image destination color space must be sRGB on the WebGL2 backend",
                loc,
            )
            return
        }
        if source.source.kind == .Image_Bitmap &&
           (source.flip_y || destination.premultiplied_alpha) {
            gpu_report_validation_error(
                impl.device,
                "ImageBitmap external image copies do not support flip_y or premultiplied_alpha on the WebGL2 backend",
                loc,
            )
            return
        }
        if destination.aspect != .All {
            gpu_report_validation_error(
                impl.device,
                "external image destination aspect must be All",
                loc,
            )
            return
        }

        tex_impl, tex_ok := gl_lookup_texture(impl.device, destination.texture, loc)
        if !tex_ok {
            return
        }
        if .Copy_Dst not_in tex_impl.desc.usage ||
           .Render_Attachment not_in tex_impl.desc.usage {
            gpu_report_validation_error(
                impl.device,
                "external image destination requires [Copy_Dst] and [Render_Attachment] usages",
                loc,
            )
            return
        }
        if tex_impl.desc.dimension != .D2 {
            gpu_report_validation_error(
                impl.device,
                "external image destination must be a 2D texture",
                loc,
            )
            return
        }
        if tex_impl.desc.sample_count > 1 ||
           tex_impl.is_renderbuffer ||
           tex_impl.target == gl.TEXTURE_2D_MULTISAMPLE {
            gpu_report_validation_error(
                impl.device,
                "external image destination cannot be multisampled",
                loc,
            )
            return
        }
        if !gl_external_image_dst_format_valid(tex_impl.desc.format) {
            gpu_report_validation_error(
                impl.device,
                "external image destination format is not supported",
                loc,
            )
            return
        }
        if copy_size.width == 0 ||
           copy_size.height == 0 ||
           copy_size.depth_or_array_layers == 0 {
            return
        }
        if copy_size.depth_or_array_layers != 1 {
            gpu_report_validation_error(
                impl.device,
                "external image copy must cover one texture layer",
                loc,
            )
            return
        }
        if !_texture_copy_region_validate(
            impl.device,
            &tex_impl.base,
            destination.mip_level,
            destination.origin,
            copy_size,
            destination.aspect,
            loc,
        ) {
            return
        }

        format_desc := tex_impl.format_desc
        gl.active_texture(gl.TEXTURE0 + GL_TEXTURE_SCRATCH_UNIT)
        gl.bind_texture(tex_impl.target, tex_impl.gl_texture)
        gl.pixel_store_i32(UNPACK_FLIP_Y_WEBGL, source.flip_y ? 1 : 0)
        gl.pixel_store_i32(
            UNPACK_PREMULTIPLY_ALPHA_WEBGL,
            destination.premultiplied_alpha ? 1 : 0,
        )

        upload_ok := false
        if tex_impl.target == gl.TEXTURE_2D_ARRAY ||
           tex_impl.target == gl.TEXTURE_CUBE_MAP_ARRAY {
            upload_ok = gl.external_image_upload_3d(
                tex_impl.target,
                i32(destination.mip_level),
                i32(destination.origin.x),
                i32(destination.origin.y),
                i32(destination.origin.z),
                i32(copy_size.width),
                i32(copy_size.height),
                1,
                format_desc.external,
                format_desc.data_type,
                u32(source.source.kind),
                source.source.selector,
            )
        } else {
            upload_target := tex_impl.target
            if tex_impl.target == gl.TEXTURE_CUBE_MAP {
                upload_target =
                    gl.TEXTURE_CUBE_MAP_POSITIVE_X + (destination.origin.z % 6)
            }
            upload_ok = gl.external_image_upload_2d(
                upload_target,
                i32(destination.mip_level),
                i32(destination.origin.x),
                i32(destination.origin.y),
                i32(copy_size.width),
                i32(copy_size.height),
                format_desc.external,
                format_desc.data_type,
                u32(source.source.kind),
                source.source.selector,
            )
        }

        gl.pixel_store_i32(UNPACK_FLIP_Y_WEBGL, 0)
        gl.pixel_store_i32(UNPACK_PREMULTIPLY_ALPHA_WEBGL, 0)
        gl.bind_texture(tex_impl.target, {})
        if !upload_ok {
            gpu_report_validation_error(
                impl.device,
                "external image source could not be resolved or uploaded",
                loc,
            )
        }
    }
}
