#+build js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"
import gl "lib/gl"

Gles_Texture_Impl :: struct {
    using base:        _Texture_Impl,
    handle:            Gles_Texture_Handle,
    gl_texture:        gl.Texture,
    gl_renderbuffer:   gl.Renderbuffer,
    target:            u32,
    is_renderbuffer:   bool,
    owns_gl:           bool,
    format_desc:       Gles_Texture_Format_Desc,
    copy_size:         Copy_Extent,
    swapchain_surface: Surface,
    compressed_shadow: []u8,
}

// Tightly packed block layout for one compressed mip level.
gles_texture_compressed_mip_layout :: proc(
    desc: Texture_Descriptor,
    format: Texture_Format,
    mip: u32,
    loc := #caller_location,
) -> (
    blocks_x: u32,
    blocks_y: u32,
    layer_count: u32,
    row_pitch: u64,
    mip_bytes: u64,
) {
    block_w, block_h := texture_format_block_dimensions(format, loc)
    block_bytes := u64(texture_format_block_copy_size(format, .All, loc))
    mip_w := max(u32(1), desc.size.width >> mip)
    mip_h := max(u32(1), desc.size.height >> mip)
    blocks_x = (mip_w + block_w - 1) / block_w
    blocks_y = (mip_h + block_h - 1) / block_h
    row_pitch = u64(blocks_x) * block_bytes
    if desc.dimension == .D3 {
        layer_count = max(u32(1), desc.size.depth_or_array_layers >> mip)
    } else {
        layer_count = texture_descriptor_array_layer_count(desc)
    }
    mip_bytes = row_pitch * u64(blocks_y) * u64(layer_count)
    return
}

gles_texture_compressed_shadow_size :: proc(
    desc: Texture_Descriptor,
    format: Texture_Format,
    loc := #caller_location,
) -> u64 {
    total: u64
    mips := max(u32(1), desc.mip_level_count)
    for mip in 0 ..< mips {
        _, _, _, _, mip_bytes := gles_texture_compressed_mip_layout(desc, format, mip, loc)
        total += mip_bytes
    }
    return total
}

gles_texture_compressed_shadow_offset :: proc(
    desc: Texture_Descriptor,
    format: Texture_Format,
    mip: u32,
    layer: u32,
    loc := #caller_location,
) -> (
    offset: u64,
    row_pitch: u64,
    blocks_x: u32,
    blocks_y: u32,
    ok: bool,
) {
    mips := max(u32(1), desc.mip_level_count)
    if mip >= mips {
        return
    }
    offset = 0
    for m in 0 ..< mip {
        _, _, _, _, mip_bytes := gles_texture_compressed_mip_layout(desc, format, m, loc)
        offset += mip_bytes
    }
    layer_count: u32
    blocks_x, blocks_y, layer_count, row_pitch, _ = gles_texture_compressed_mip_layout(
        desc,
        format,
        mip,
        loc,
    )
    if layer >= layer_count {
        return
    }
    offset += u64(layer) * row_pitch * u64(blocks_y)
    ok = true
    return
}

@(require_results)
gles_texture_get_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^Gles_Texture_Impl {
    device_impl := gles_device_get_impl(texture.device, loc)
    return get_handle_impl(&device_impl.textures, texture.handle, loc)
}

@(require_results)
gles_texture_get_internal_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    return &gles_texture_get_impl(texture, loc).base
}

@(require_results)
gles_texture_tracked :: proc(texture: Texture, impl: ^Gles_Texture_Impl) -> Tracked_Texture {
    return tracked_texture(
        impl.tracker_index,
        texture,
        impl.desc.mip_level_count,
        texture_descriptor_array_layer_count(impl.desc),
    )
}

@(private = "file")
gles_texture_describe :: proc(
    device: Device,
    desc: ^Texture_Descriptor,
    loc := #caller_location,
) -> (
    impl_desc: _Texture_Descriptor_Impl,
    ok: bool,
) {
    device_impl := gles_device_get_impl(device, loc)
    resolved, resolved_ok := _resolve_texture_descriptor(device, desc, loc)
    if !resolved_ok {
        return {}, false
    }
    if resolved.dimension == .D1 {
        gpu_report_validation_error(
            device,
            "1D textures are not supported by the WebGL2 backend",
            loc,
        )
        return {}, false
    }
    if resolved.sample_count > 1 {
        if resolved.sample_count > device_impl.caps.max_samples {
            gpu_report_validation_error(
                device,
                "multisampled texture sample count exceeds GL_MAX_SAMPLES on the WebGL2 backend",
                loc,
            )
            return {}, false
        }
        if .Render_Attachment not_in resolved.usage {
            gpu_report_validation_error(
                device,
                "multisampled textures require [Render_Attachment] usage on the WebGL2 backend",
                loc,
            )
            return {}, false
        }
        if .Texture_Binding in resolved.usage {
            gpu_report_validation_error(
                device,
                "multisampled texture bindings are not supported by the WebGL2 backend",
                loc,
            )
            return {}, false
        }
    }
    if texture_format_is_multi_planar(resolved.format) {
        gpu_report_validation_error(
            device,
            "multi-planar textures are not supported by the WebGL2 backend",
            loc,
        )
        return {}, false
    }
    if _, ok := gles_texture_format_desc(resolved.format, &device_impl.caps, loc); !ok {
        gpu_report_validation_error(
            device,
            "texture format is not supported by the WebGL2 backend",
            loc,
        )
        return {}, false
    }
    if _, target_ok := gles_texture_target_from_desc(resolved, loc); !target_ok {
        gpu_report_validation_error(
            device,
            "texture dimension is not supported by the WebGL2 backend",
            loc,
        )
        return {}, false
    }
    return resolved, true
}

@(require_results)
gles_create_texture :: proc(
    device: Device,
    descriptor: Texture_Descriptor,
    loc := #caller_location,
) -> Texture {
    device_impl := gles_device_get_impl(device, loc)
    desc_copy := descriptor
    resolved, ok := gles_texture_describe(device, &desc_copy, loc)
    if !ok {
        return {}
    }
    format_desc, fmt_ok := gles_texture_format_desc(resolved.format, &device_impl.caps, loc)
    if !fmt_ok {
        return {}
    }
    target, target_ok := gles_texture_target_from_desc(resolved, loc)
    if !target_ok {
        return {}
    }

    w := resolved.size.width
    h := resolved.size.height
    depth_or_layers := resolved.dimension == .D3 ? resolved.size.depth_or_array_layers : 1

    gl_texture := gl.Texture(0)
    gl_renderbuffer := gl.Renderbuffer(0)
    is_multisampled := resolved.sample_count > 1
    is_renderbuffer := resolved.format == .Stencil8 || is_multisampled

    if is_renderbuffer {
        gl_renderbuffer = gl.create_renderbuffer()
        if gl_renderbuffer == 0 {
            gpu_report_validation_error(device, "failed to create GL renderbuffer", loc)
            return {}
        }
        gl.bind_renderbuffer(gl.RENDERBUFFER, gl_renderbuffer)
        if is_multisampled {
            gl.renderbuffer_storage_multisample(
                gl.RENDERBUFFER,
                i32(resolved.sample_count),
                format_desc.internal,
                i32(w),
                i32(h),
            )
        } else {
            gl.renderbuffer_storage(gl.RENDERBUFFER, format_desc.internal, i32(w), i32(h))
        }
        gl.bind_renderbuffer(gl.RENDERBUFFER, {})
        target = 0
    } else {
        gl_texture = gl.create_texture()
        if gl_texture == 0 {
            gpu_report_validation_error(device, "failed to create GL texture", loc)
            return {}
        }
        gl.bind_texture(target, gl_texture)
        gl.tex_parameter_i32(target, gl.TEXTURE_MIN_FILTER, i32(gl.NEAREST))
        gl.tex_parameter_i32(target, gl.TEXTURE_MAG_FILTER, i32(gl.NEAREST))

        layers_or_depth := resolved.size.depth_or_array_layers
        if target == gl.TEXTURE_2D || target == gl.TEXTURE_CUBE_MAP {
            if resolved.mip_level_count > 1 && (w < 1 || h < 1) {
                gl.bind_texture(target, {})
                gl.delete_texture(gl_texture)
                return {}
            }
            gl.tex_storage_2d(
                target,
                i32(resolved.mip_level_count),
                format_desc.internal,
                i32(w),
                i32(h),
            )
        } else {
            gl.tex_storage_3d(
                target,
                i32(resolved.mip_level_count),
                format_desc.internal,
                i32(w),
                i32(h),
                i32(layers_or_depth),
            )
        }
        // Leave the active texture unit unbound; the replay state cache tracks
        // texture unit bindings explicitly.
        gl.bind_texture(target, {})
        _ = depth_or_layers
    }

    layer_count := texture_descriptor_array_layer_count(resolved.desc)
    tracker_index := shared_tracker_index_allocator_alloc(&device_impl.tracker_indices.textures)
    impl, handle := add_impl(&device_impl.textures, Gles_Texture_Impl {
        base = _Texture_Impl {
            desc_impl = resolved,
            device = device,
            tracker_index = tracker_index,
            full_range = {
                mip_start   = 0,
                mip_count   = resolved.mip_level_count,
                layer_start = 0,
                layer_count = layer_count,
            },
            destroyed = false,
        },
        handle = {},
        gl_texture = gl_texture,
        gl_renderbuffer = gl_renderbuffer,
        target = target,
        is_renderbuffer = is_renderbuffer,
        owns_gl = true,
        format_desc = format_desc,
        copy_size = texture_descriptor_copy_extent(resolved.desc),
    })
    if impl == nil {
        shared_tracker_index_allocator_free(&device_impl.tracker_indices.textures, tracker_index)
        if gl_texture != 0 {
            gl.delete_texture(gl_texture)
        }
        if gl_renderbuffer != 0 {
            gl.delete_renderbuffer(gl_renderbuffer)
        }
        return {}
    }
    impl.handle = handle
    if descriptor.label != "" {
        impl.desc_impl.desc.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    if format_desc.compressed {
        shadow_size := gles_texture_compressed_shadow_size(resolved.desc, resolved.format, loc)
        if shadow_size > 0 {
            impl.compressed_shadow = make([]u8, int(shadow_size), device_impl.allocator)
        }
    }
    return new_handle(Texture, device, handle)
}

// Creates a synthetic texture handle wrapping an externally owned GL texture
// (used by the WebGL swapchain). The caller keeps ownership of the GL object
// until the surface is reconfigured/released.
gles_create_swapchain_texture :: proc(
    device: Device,
    surface: Surface,
    gl_texture: gl.Texture,
    target: u32,
    format: Texture_Format,
    size: Extent_3D,
    loc := #caller_location,
) -> Texture {
    device_impl := gles_device_get_impl(device, loc)
    format_desc, ok := gles_texture_format_desc(format, &device_impl.caps, loc)
    if !ok {
        return {}
    }
    desc_impl := _Texture_Descriptor_Impl {
        desc = {
            size            = size,
            mip_level_count = 1,
            sample_count    = 1,
            dimension       = .D2,
            format          = format,
            usage           = {.Render_Attachment, .Copy_Src, .Copy_Dst},
        },
        internal_usage = {.Color_Target, .Copy_Dst},
    }
    tracker_index := shared_tracker_index_allocator_alloc(&device_impl.tracker_indices.textures)
    impl, handle := add_impl(&device_impl.textures, Gles_Texture_Impl {
        base = _Texture_Impl {
            desc_impl = desc_impl,
            device = device,
            tracker_index = tracker_index,
            full_range = {
                mip_start   = 0,
                mip_count   = 1,
                layer_start = 0,
                layer_count = 1,
            },
        },
        handle = {},
        gl_texture = gl_texture,
        target = target,
        owns_gl = false,
        format_desc = format_desc,
        copy_size = {width = size.width, height = size.height, depth = 1},
        swapchain_surface = surface,
    })
    if impl == nil {
        shared_tracker_index_allocator_free(&device_impl.tracker_indices.textures, tracker_index)
        return {}
    }
    impl.handle = handle
    return new_handle(Texture, device, handle)
}

gles_texture_destroy :: proc(texture: Texture, loc := #caller_location) {
    if texture == {} {
        return
    }
    if texture_impl := gles_texture_get_impl(texture, loc); texture_impl.swapchain_surface != {} {
        return
    }
    device_impl := gles_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(Gles_Texture_Handle, texture.handle),
    )
    if impl == nil || impl.destroyed {
        return
    }
    impl.destroyed = true
    if impl.owns_gl {
        if impl.gl_texture != 0 {
            gl.delete_texture(impl.gl_texture)
            impl.gl_texture = 0
        }
        if impl.gl_renderbuffer != 0 {
            gl.delete_renderbuffer(impl.gl_renderbuffer)
            impl.gl_renderbuffer = 0
        }
    }
}

gles_texture_get_descriptor :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Descriptor {
    impl := gles_texture_get_impl(texture, loc)
    return impl.desc
}

gles_texture_get_depth_or_array_layers :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := gles_texture_get_impl(texture, loc)
    return impl.size.depth_or_array_layers
}

gles_texture_get_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Dimension {
    impl := gles_texture_get_impl(texture, loc)
    return impl.dimension
}

gles_texture_get_format :: proc(texture: Texture, loc := #caller_location) -> Texture_Format {
    impl := gles_texture_get_impl(texture, loc)
    return impl.format
}

gles_texture_get_height :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := gles_texture_get_impl(texture, loc)
    return impl.size.height
}

gles_texture_get_mip_level_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := gles_texture_get_impl(texture, loc)
    return impl.mip_level_count
}

gles_texture_get_sample_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := gles_texture_get_impl(texture, loc)
    return impl.sample_count
}

gles_texture_get_size :: proc(texture: Texture, loc := #caller_location) -> Extent_3D {
    impl := gles_texture_get_impl(texture, loc)
    return impl.size
}

gles_texture_get_usage :: proc(texture: Texture, loc := #caller_location) -> Texture_Usages {
    impl := gles_texture_get_impl(texture, loc)
    return impl.usage
}

gles_texture_get_width :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := gles_texture_get_impl(texture, loc)
    return impl.size.width
}

gles_texture_get_texture_binding_view_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_View_Dimension {
    impl := gles_texture_get_impl(texture, loc)
    #partial switch impl.dimension {
    case .D1:
        return .D1
    case .D3:
        return .D3
    case .D2:
        if texture_descriptor_is_cube_compatible(impl.desc_impl) {
            return .Cube if impl.size.depth_or_array_layers == 6 else .Cube_Array
        }
        return .D2_Array if impl.size.depth_or_array_layers > 1 else .D2
    case:
        return .D2
    }
}

gles_texture_get_native_metal_texture :: proc(
    texture: Texture,
    loc := #caller_location,
) -> rawptr {
    return nil
}

gles_texture_get_label :: proc(texture: Texture, loc := #caller_location) -> string {
    return gles_texture_get_impl(texture, loc).desc.label
}

gles_texture_set_label :: proc(texture: Texture, label: string, loc := #caller_location) {
    impl := gles_texture_get_impl(texture, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.desc_impl.desc.label, label, device_impl.allocator)
}

gles_texture_add_ref :: proc(texture: Texture, loc := #caller_location) {
    impl := gles_texture_get_impl(texture, loc)
    add_ref(impl, loc)
}

gles_texture_release_internal :: proc(texture: Texture, loc := #caller_location) {
    if texture == {} {
        return
    }
    device_impl := gles_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(Gles_Texture_Handle, texture.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        shared_tracker_index_allocator_free(
            &device_impl.tracker_indices.textures,
            impl.tracker_index,
        )
        if impl.owns_gl {
            if impl.gl_texture != 0 {
                gl.delete_texture(impl.gl_texture)
            }
            if impl.gl_renderbuffer != 0 {
                gl.delete_renderbuffer(impl.gl_renderbuffer)
            }
        }
        if impl.desc.label != "" {
            delete(impl.desc.label, device_impl.allocator)
        }
        if impl.compressed_shadow != nil {
            delete(impl.compressed_shadow, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.textures, impl.handle)
    }
}

gles_texture_release :: proc(texture: Texture, loc := #caller_location) {
    if texture == {} {
        return
    }
    device_impl := gles_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(Gles_Texture_Handle, texture.handle),
    )
    if impl == nil {
        return
    }
    // Surface-owned textures stay alive until the surface is reconfigured or
    // released; user code holding the swapchain texture handle does not own it.
    if impl.swapchain_surface != {} {
        return
    }
    gles_texture_release_internal(texture, loc)
}

gles_texture_target_for_view :: proc(
    view_impl: ^Gles_Texture_View_Impl,
) -> (
    target: u32,
    ok: bool,
) {
    texture_impl := gles_texture_get_impl(view_impl.texture)
    if texture_impl.is_renderbuffer {
        return 0, false
    }
    return texture_impl.target, true
}
