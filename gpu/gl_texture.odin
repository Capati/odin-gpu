#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"
import gl "lib/gl"

/*
WebGL2 textures: creation, queries and lifetime management.

Textures allocate either an immutable-storage GL texture (`texStorage2D`/
`texStorage3D`) or a renderbuffer when the format is `Stencil8` or the texture
is multisampled. Compressed formats also own a packed host shadow used by the
copy commands, and swapchain textures wrap an externally owned GL texture.
*/

/*
State for one WebGL2 texture.

Wraps the shared texture header with the GL object names, the resolved format
description, the copy extent and the optional compressed shadow.
*/
GL_Texture_Impl :: struct {
    // Shared texture fields: descriptor, device, tracker slot, selector, refs.
    using base:        _Texture_Impl,
    // Key of this texture in the device texture table.
    handle:            GL_Texture_Handle,
    // Native WebGL2 texture object; zero for renderbuffer-backed textures.
    gl_texture:        gl.Texture,
    // Native WebGL2 renderbuffer object; zero for texture-backed textures.
    gl_renderbuffer:   gl.Renderbuffer,
    // GL texture target, or zero for renderbuffer-backed textures.
    target:            u32,
    // Whether the texture is backed by a renderbuffer instead of a texture.
    is_renderbuffer:   bool,
    // Whether this impl owns the GL object and must delete it on teardown.
    owns_gl:           bool,
    // Resolved internal format description used by texture commands.
    format_desc:       GL_Texture_Format_Desc,
    // Copy extent of the full texture, used for copy-size validation.
    copy_size:         Copy_Extent,
    // Owning surface for swapchain textures; `{}` for application textures.
    swapchain_surface: Surface,
    // Packed host shadow for compressed formats; nil for uncompressed formats.
    compressed_shadow: []u8,
}

/*
Computes the tightly packed block layout of one compressed mip level.

Inputs:

- `desc`: Texture descriptor supplying size, dimension and layer count.
- `format`: Compressed texture format.
- `mip`: Mip level to describe.

Returns:

- Block counts in X and Y, the mip layer count, the row pitch in bytes and the
  total byte size of the mip level.

Note:

- Mip dimensions clamp to one texel, matching the GL mip-chain rules.
- The layout is tightly packed: each row of blocks follows the previous one.
*/
gl_texture_compressed_mip_layout :: proc(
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
    // Resolve the block geometry of the format.
    block_w, block_h := texture_format_block_dimensions(format, loc)
    block_bytes := u64(texture_format_block_copy_size(format, .All, loc))
    // Mip dimensions shrink by the mip index and clamp to one texel.
    mip_w := max(u32(1), desc.size.width >> mip)
    mip_h := max(u32(1), desc.size.height >> mip)
    blocks_x = (mip_w + block_w - 1) / block_w
    blocks_y = (mip_h + block_h - 1) / block_h
    row_pitch = u64(blocks_x) * block_bytes
    // 3D textures slice by depth; every other dimension slices by array layer.
    if desc.dimension == .D3 {
        layer_count = max(u32(1), desc.size.depth_or_array_layers >> mip)
    } else {
        layer_count = texture_descriptor_array_layer_count(desc)
    }
    mip_bytes = row_pitch * u64(blocks_y) * u64(layer_count)
    return
}

/*
Computes the total host shadow size of a compressed texture.

Inputs:

- `desc`: Texture descriptor supplying size, dimension and mip count.
- `format`: Compressed texture format.

Returns:

- Total byte size of the packed shadow covering every mip level and layer.
*/
gl_texture_compressed_shadow_size :: proc(
    desc: Texture_Descriptor,
    format: Texture_Format,
    loc := #caller_location,
) -> u64 {
    total: u64
    mips := max(u32(1), desc.mip_level_count)
    // Sum the packed size of every mip level.
    for mip in 0 ..< mips {
        _, _, _, _, mip_bytes := gl_texture_compressed_mip_layout(desc, format, mip, loc)
        total += mip_bytes
    }
    return total
}

/*
Computes the byte offset of one compressed mip level and layer.

Inputs:

- `desc`: Texture descriptor supplying size, dimension and mip count.
- `format`: Compressed texture format.
- `mip`: Mip level to address.
- `layer`: Array layer or depth slice to address.

Returns:

- The byte offset into the shadow, the row pitch, the block counts in X and Y
  and whether the mip/layer pair exists.

Note:

- Out-of-range mips or layers leave `ok` false and the offset partially computed.
*/
gl_texture_compressed_shadow_offset :: proc(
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
    // Reject mips past the end of the chain.
    if mip >= mips {
        return
    }
    offset = 0
    // Accumulate the sizes of all preceding mip levels.
    for m in 0 ..< mip {
        _, _, _, _, mip_bytes := gl_texture_compressed_mip_layout(desc, format, m, loc)
        offset += mip_bytes
    }
    // Resolve the geometry of the requested mip level.
    layer_count: u32
    blocks_x, blocks_y, layer_count, row_pitch, _ = gl_texture_compressed_mip_layout(
        desc,
        format,
        mip,
        loc,
    )
    // Reject layers past the end of the mip level.
    if layer >= layer_count {
        return
    }
    offset += u64(layer) * row_pitch * u64(blocks_y)
    ok = true
    return
}

/*
Resolves a texture handle to its WebGL2 implementation.

Inputs:

- `texture`: Texture handle to look up.

Returns:

- Pointer to the live `GL_Texture_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_texture_get_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^GL_Texture_Impl {
    // Resolve through the owning device's texture table.
    device_impl := gl_device_get_impl(texture.device, loc)
    return get_handle_impl(&device_impl.textures, texture.handle, loc)
}

/*
Returns the shared `_Texture_Impl` portion of a texture.

Inputs:

- `texture`: Texture handle to resolve.

Returns:

- Pointer to the shared texture header.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_texture_get_internal_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_texture_get_impl(texture, loc).base
}

/*
Returns shared texture metadata when `texture` is live, or nil for a stale
handle.

Inputs:

- `texture`: Public texture handle to resolve.

Returns:

- The shared texture header, or `nil` when the handle is empty, device-less or
  stale.

Note:

- Probes the device table without panicking.
*/
@(require_results)
gl_texture_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    // Empty or device-less handles cannot name a live texture.
    if texture == {} || texture.device == nil {
        return nil
    }
    device_impl := gl_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(GL_Texture_Handle, texture.handle),
    )
    // Stale handles resolve to nil.
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Builds the tracked-texture descriptor used by usage scopes.

Inputs:

- `texture`: Public texture handle.
- `impl`: Resolved implementation of the same texture.

Returns:

- A `Tracked_Texture` carrying the tracker slot, handle and full mip/layer
  range.
*/
@(require_results)
gl_texture_tracked :: proc(texture: Texture, impl: ^GL_Texture_Impl) -> Tracked_Texture {
    // The tracked descriptor always covers the whole resource.
    return tracked_texture(
        impl.tracker_index,
        texture,
        impl.desc.mip_level_count,
        texture_descriptor_array_layer_count(impl.desc),
    )
}

/*
Validates a texture descriptor against the WebGL2 backend capabilities.

Inputs:

- `device`: Device whose capabilities validate the descriptor.
- `descriptor`: Resolved texture descriptor to check.

Returns:

- The resolved descriptor and `true`, or a zero descriptor and `false` when the
  descriptor is not representable on WebGL2.

Note:

- Rejects 1D textures on WebGL2/GLES, oversized multisample counts,
  multisampled textures without `[Render_Attachment]` usage, multisampled
  bindings, multi-planar formats, unsupported formats and unsupported
  dimensions.
*/
@(private = "file")
gl_texture_describe :: proc(
    device: Device,
    descriptor: _Texture_Descriptor_Impl,
    loc := #caller_location,
) -> (
    resolved: _Texture_Descriptor_Impl,
    ok: bool,
) {
    device_impl := gl_device_get_impl(device, loc)
    resolved = descriptor
    // WebGL2 and GLES have no 1D texture targets.
    if resolved.dimension == .D1 && device_impl.caps.version.is_embedded {
        gpu_report_validation_error(
            device,
            "1D textures are not supported by the WebGL2/GLES backend",
            loc,
        )
        return {}, false
    }
    // Cube-compatible textures with more than six layers need cube-array
    // support; six layers fit `TEXTURE_CUBE_MAP`.
    if resolved.dimension == .D2 &&
       texture_descriptor_is_cube_compatible(resolved) &&
       resolved.size.depth_or_array_layers > 6 &&
       !gl_cube_map_array_supported(&device_impl.caps) {
        gpu_report_validation_error(
            device,
            "cube array textures are not supported by this GL context",
            loc,
        )
        return {}, false
    }
    // Multisampled textures are renderbuffer-only on WebGL2/GLES 3.0.
    if resolved.sample_count > 1 {
        if resolved.sample_count > device_impl.caps.max_samples {
            gpu_report_validation_error(
                device,
                "multisampled texture sample count exceeds GL_MAX_SAMPLES",
                loc,
            )
            return {}, false
        }
        if .Render_Attachment not_in resolved.usage {
            gpu_report_validation_error(
                device,
                "multisampled textures require [Render_Attachment] usage",
                loc,
            )
            return {}, false
        }
        if .Texture_Binding in resolved.usage &&
           !gl_multisampled_texture_binding_supported(&device_impl.caps) {
            gpu_report_validation_error(
                device,
                "multisampled texture bindings are not supported by this GL context",
                loc,
            )
            return {}, false
        }
    }
    // Multi-planar (YUV) formats have no WebGL2 representation.
    if texture_format_is_multi_planar(resolved.format) {
        gpu_report_validation_error(
            device,
            "multi-planar textures are not supported by the WebGL2 backend",
            loc,
        )
        return {}, false
    }
    // The format must map onto a supported internal format.
    if _, format_ok := gl_texture_format_desc(resolved.format, &device_impl.caps, loc); !format_ok {
        gpu_report_validation_error(
            device,
            "texture format is not supported by the WebGL2 backend",
            loc,
        )
        return {}, false
    }
    // The descriptor must map onto a supported GL texture target.
    if _, target_ok := gl_texture_target_from_desc(resolved, loc); !target_ok {
        gpu_report_validation_error(
            device,
            "texture dimension is not supported by the WebGL2 backend",
            loc,
        )
        return {}, false
    }
    return resolved, true
}

/*
Creates a WebGL2 texture or renderbuffer and publishes its handle.

Inputs:

- `device`: Device that will own the texture.
- `descriptor`: Resolved texture descriptor with validated size, format, usage
  and optional label.

Returns:

- A new `Texture` handle, or `{}` when validation, GL object creation or the
  table insert fails.

Note:

- `Stencil8` formats and multisampled textures allocate a GL renderbuffer; every
  other texture allocates immutable storage with `texStorage2D`/`texStorage3D`.
- Compressed formats allocate a packed host shadow sized by the mip chain.
- The texture is published with `owns_gl = true` and released by
  `gl_texture_release`/`gl_texture_release_internal`.
*/
@(require_results)
gl_create_texture :: proc(
    device: Device,
    descriptor: _Texture_Descriptor_Impl,
    loc := #caller_location,
) -> Texture {
    device_impl := gl_device_get_impl(device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Validate the descriptor and resolve the format/target pair.
    resolved, ok := gl_texture_describe(device, descriptor, loc)
    if !ok {
        return {}
    }
    format_desc, fmt_ok := gl_texture_format_desc(resolved.format, &device_impl.caps, loc)
    if !fmt_ok {
        return {}
    }
    target, target_ok := gl_texture_target_from_desc(resolved, loc)
    if !target_ok {
        return {}
    }

    w := resolved.size.width
    h := resolved.size.height
    depth_or_layers := resolved.dimension == .D3 ? resolved.size.depth_or_array_layers : 1

    gl_texture := gl.Texture(0)
    gl_renderbuffer := gl.Renderbuffer(0)
    is_multisampled := resolved.sample_count > 1
    // Sampleable multisampled textures use GL texture objects; the rest stay
    // renderbuffer-backed.
    sampleable_multisample := is_multisampled &&
        .Texture_Binding in resolved.usage &&
        gl_multisampled_texture_binding_supported(&device_impl.caps)
    if sampleable_multisample {
        target = gl.TEXTURE_2D_MULTISAMPLE
    }
    // Stencil-only formats and non-sampleable multisampled textures are
    // renderbuffer-backed.
    is_renderbuffer := resolved.format == .Stencil8 || (is_multisampled && !sampleable_multisample)

    if is_renderbuffer {
        // Renderbuffer path: no texture target, no mip chain.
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
        // Texture path: create the object and allocate immutable storage.
        gl_texture = gl.create_texture()
        if gl_texture == 0 {
            gpu_report_validation_error(device, "failed to create GL texture", loc)
            return {}
        }
        gl.active_texture(gl.TEXTURE0 + GL_TEXTURE_SCRATCH_UNIT)
        gl.bind_texture(target, gl_texture)
        if !sampleable_multisample {
            gl.tex_parameter_i32(target, gl.TEXTURE_MIN_FILTER, i32(gl.NEAREST))
            gl.tex_parameter_i32(target, gl.TEXTURE_MAG_FILTER, i32(gl.NEAREST))
        }

        layers_or_depth := resolved.size.depth_or_array_layers
        if sampleable_multisample {
            gl.tex_image_2d_multisample(
                target,
                i32(resolved.sample_count),
                i32(format_desc.internal),
                i32(w),
                i32(h),
                true,
            )
        } else if target == gl.TEXTURE_1D {
            // A zero-sized mip chain cannot be allocated; drop the object.
            if resolved.mip_level_count > 1 && w < 1 {
                gl.bind_texture(target, {})
                gl.delete_texture(gl_texture)
                return {}
            }
            gl.tex_storage_1d(
                target,
                i32(resolved.mip_level_count),
                format_desc.internal,
                i32(w),
            )
        } else if target == gl.TEXTURE_2D || target == gl.TEXTURE_CUBE_MAP {
            // A zero-sized mip chain cannot be allocated; drop the object.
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
        // Leave the scratch texture unit unbound; the replay state cache tracks
        // sampled texture unit bindings explicitly.
        gl.bind_texture(target, {})
        _ = depth_or_layers
    }

    // Publish the texture and transfer ownership of the GL object.
    layer_count := texture_descriptor_array_layer_count(resolved.desc)
    tracker_index := shared_tracker_index_allocator_alloc(&device_impl.tracker_indices.textures)
    impl, handle := add_impl(&device_impl.textures, GL_Texture_Impl {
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
    // Release the GL object and tracker slot when the table insert fails.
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
    // Compressed formats need a packed host shadow for the copy commands.
    if format_desc.compressed {
        shadow_size := gl_texture_compressed_shadow_size(resolved.desc, resolved.format, loc)
        if shadow_size > 0 {
            impl.compressed_shadow = make([]u8, int(shadow_size), device_impl.allocator)
        }
    }
    return new_handle(Texture, device, handle)
}

/*
Creates a synthetic texture handle wrapping an externally owned GL texture.

Inputs:

- `device`: Device that will own the handle.
- `surface`: Surface that owns the wrapped GL texture.
- `gl_texture`: Native GL texture name owned by the surface.
- `target`: GL texture target of the wrapped texture.
- `format`: Color format of the swapchain texture.
- `size`: Extent of the swapchain texture.

Returns:

- A new `Texture` handle, or `{}` when the format is unsupported.

Note:

- Used by the WebGL swapchain; the caller keeps ownership of the GL object until
  the surface is reconfigured or released.
- The impl sets `owns_gl = false`, so teardown never deletes the surface's GL
  texture.
*/
gl_create_swapchain_texture :: proc(
    device: Device,
    surface: Surface,
    gl_texture: gl.Texture,
    target: u32,
    format: Texture_Format,
    size: Extent_3D,
    loc := #caller_location,
) -> Texture {
    device_impl := gl_device_get_impl(device, loc)
    // The format must map onto a supported internal format.
    format_desc, ok := gl_texture_format_desc(format, &device_impl.caps, loc)
    if !ok {
        return {}
    }
    // Swapchain textures are single-mip, single-layer render targets.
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
    impl, handle := add_impl(&device_impl.textures, GL_Texture_Impl {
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
    // Release the tracker slot when the table insert fails.
    if impl == nil {
        shared_tracker_index_allocator_free(&device_impl.tracker_indices.textures, tracker_index)
        return {}
    }
    impl.handle = handle
    return new_handle(Texture, device, handle)
}

/*
Releases the texture's native GL storage early while keeping the handle valid.

Inputs:

- `texture`: Texture whose native storage is destroyed.

Note:

- Empty, stale and already-destroyed handles are ignored without panicking, so
  repeated destroys are harmless.
- Swapchain textures are owned by their surface and are left untouched.
- Only the GL objects this texture owns are deleted; the label, shadow, tracker
  slot and table entry stay alive until the last release.
*/
gl_texture_destroy :: proc(texture: Texture, loc := #caller_location) {
    // Empty handles name no live texture.
    if texture == {} {
        return
    }
    device_impl := gl_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(GL_Texture_Handle, texture.handle),
    )
    // Probe without panicking; repeated destroys are harmless.
    if impl == nil || impl.destroyed {
        return
    }
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    // Surface-owned textures are released when the surface is reconfigured.
    if impl.swapchain_surface != {} {
        return
    }
    impl.destroyed = true
    // Delete only the GL objects owned by this texture.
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

/*
Returns the normalized descriptor the texture was created with.

Inputs:

- `texture`: Texture to query.

Returns:

- Copy of the stored `Texture_Descriptor`.
*/
gl_texture_get_descriptor :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Descriptor {
    // The normalized descriptor lives in the shared texture header.
    impl := gl_texture_get_impl(texture, loc)
    return impl.desc
}

/*
Returns the texture's depth or array-layer count.

Inputs:

- `texture`: Texture to query.

Returns:

- Depth for 3D textures; array layer count otherwise.
*/
gl_texture_get_depth_or_array_layers :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // Depth and array layers share one descriptor field.
    impl := gl_texture_get_impl(texture, loc)
    return impl.size.depth_or_array_layers
}

/*
Returns the texture's dimension.

Inputs:

- `texture`: Texture to query.

Returns:

- The `Texture_Dimension` from the normalized descriptor.
*/
gl_texture_get_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Dimension {
    // Read the dimension straight from the normalized descriptor.
    impl := gl_texture_get_impl(texture, loc)
    return impl.dimension
}

/*
Returns the texture's format.

Inputs:

- `texture`: Texture to query.

Returns:

- The `Texture_Format` the texture was created with.
*/
gl_texture_get_format :: proc(texture: Texture, loc := #caller_location) -> Texture_Format {
    // Read the format straight from the normalized descriptor.
    impl := gl_texture_get_impl(texture, loc)
    return impl.format
}

/*
Returns the texture's height in texels.

Inputs:

- `texture`: Texture to query.

Returns:

- Height of mip level zero.
*/
gl_texture_get_height :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // Height of mip level zero from the descriptor extent.
    impl := gl_texture_get_impl(texture, loc)
    return impl.size.height
}

/*
Returns the texture's mip level count.

Inputs:

- `texture`: Texture to query.

Returns:

- Number of mip levels in the texture.
*/
gl_texture_get_mip_level_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // The mip count is stored in the normalized descriptor.
    impl := gl_texture_get_impl(texture, loc)
    return impl.mip_level_count
}

/*
Returns the texture's sample count.

Inputs:

- `texture`: Texture to query.

Returns:

- Sample count; `1` for non-multisampled textures.
*/
gl_texture_get_sample_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // The sample count is stored in the normalized descriptor.
    impl := gl_texture_get_impl(texture, loc)
    return impl.sample_count
}

/*
Returns the texture's extent at mip level zero.

Inputs:

- `texture`: Texture to query.

Returns:

- The `Extent_3D` stored in the normalized descriptor.
*/
gl_texture_get_size :: proc(texture: Texture, loc := #caller_location) -> Extent_3D {
    // Copy the stored extent so callers cannot mutate the descriptor.
    impl := gl_texture_get_impl(texture, loc)
    return impl.size
}

/*
Returns the texture's usage set.

Inputs:

- `texture`: Texture to query.

Returns:

- The `Texture_Usages` the application requested at creation.
*/
gl_texture_get_usage :: proc(texture: Texture, loc := #caller_location) -> Texture_Usages {
    // Report the public usage set, not the internal usage bits.
    impl := gl_texture_get_impl(texture, loc)
    return impl.usage
}

/*
Returns the texture's width in texels.

Inputs:

- `texture`: Texture to query.

Returns:

- Width of mip level zero.
*/
gl_texture_get_width :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // Width of mip level zero from the descriptor extent.
    impl := gl_texture_get_impl(texture, loc)
    return impl.size.width
}

/*
Returns the view dimension a default texture binding would use.

Inputs:

- `texture`: Texture to query.

Returns:

- `.D2`, `.D2_Array`, `.D3` or `.D1`; cube-compatible 2D textures report
  `.Cube` when they have exactly six layers and `.Cube_Array` otherwise.

Note:

- 1D dimensions are still reported even though the backend rejects creating
  them, so the result matches the descriptor that would be validated.
*/
gl_texture_get_texture_binding_view_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_View_Dimension {
    impl := gl_texture_get_impl(texture, loc)
    #partial switch impl.dimension {
    case .D1:
        return .D1
    case .D3:
        return .D3
    case .D2:
        // Cube-compatible 2D textures bind as cubes, otherwise as arrays.
        if texture_descriptor_is_cube_compatible(impl.desc_impl) {
            return .Cube if impl.size.depth_or_array_layers == 6 else .Cube_Array
        }
        return .D2_Array if impl.size.depth_or_array_layers > 1 else .D2
    case:
        return .D2
    }
}

/*
Returns the native Metal texture behind this texture.

Inputs:

- `texture`: Texture to query; unused on WebGL2.

Returns:

- Always `nil`; WebGL2 textures have no Metal object.

Note:

- Present for parity with the Metal/D3D11 backends; callers must not rely on a
  non-nil result.
*/
gl_texture_get_native_metal_texture :: proc(
    texture: Texture,
    loc := #caller_location,
) -> rawptr {
    // WebGL2 has no Metal interop.
    return nil
}

/*
Returns the texture's debug label.

Inputs:

- `texture`: Texture whose label is queried.

Returns:

- The stored label string.
*/
gl_texture_get_label :: proc(texture: Texture, loc := #caller_location) -> string {
    // Return the owned label text stored in the normalized descriptor.
    return gl_texture_get_impl(texture, loc).desc.label
}

/*
Replaces the texture's debug label.

Inputs:

- `texture`: Texture whose label is replaced.
- `label`: New label text.
*/
gl_texture_set_label :: proc(texture: Texture, label: string, loc := #caller_location) {
    impl := gl_texture_get_impl(texture, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.desc_impl.desc.label, label, device_impl.allocator)
}

/*
Increments the texture's reference count.

Inputs:

- `texture`: Texture to retain.
*/
gl_texture_add_ref :: proc(texture: Texture, loc := #caller_location) {
    impl := gl_texture_get_impl(texture, loc)
    // Retain the texture implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 texture, including surface-owned ones.

Inputs:

- `texture`: Texture handle whose reference is dropped.

Note:

- Empty and stale handles are ignored without panicking.
- Unlike `gl_texture_release`, this drops swapchain textures too; the surface
  uses it when it reconfigures or is destroyed.
- The last reference frees the tracker slot, deletes the owned GL object, frees
  the label and compressed shadow and retires the table entry.
*/
gl_texture_release_internal :: proc(texture: Texture, loc := #caller_location) {
    // Empty handles name no live texture.
    if texture == {} {
        return
    }
    device_impl := gl_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(GL_Texture_Handle, texture.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Free the tracker slot, the owned GL object, the label and the shadow.
        context.allocator = device_impl.allocator
        inst_impl := gl_instance_get_impl(device_impl.instance, loc)
        gl_platform_context_guard(&inst_impl.gl_context, loc)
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

/*
Releases one application reference to a WebGL2 texture.

Inputs:

- `texture`: Texture handle whose reference is dropped.

Note:

- Empty and stale handles are ignored without panicking.
- Surface-owned (swapchain) textures stay alive until the surface is
  reconfigured or released; user code holding the swapchain texture handle does
  not own it.
*/
gl_texture_release :: proc(texture: Texture, loc := #caller_location) {
    // Empty handles name no live texture.
    if texture == {} {
        return
    }
    device_impl := gl_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(GL_Texture_Handle, texture.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    // Surface-owned textures stay alive until the surface is reconfigured or
    // released; user code holding the swapchain texture handle does not own it.
    if impl.swapchain_surface != {} {
        return
    }
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)
    gl_texture_release_internal(texture, loc)
}
