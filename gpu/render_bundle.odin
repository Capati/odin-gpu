#+vet explicit-allocators
package gpu

/*
Render bundle encoder creation and render bundle lifetime.

A render bundle captures a reusable sequence of render commands. Core validates
the encoder's attachment formats, sample count and multiview configuration
before the backend allocates the native encoder.
*/

/*
Pre-prepared reusable bundle of GPU operations.

It only supports a handful of render commands, but it makes them reusable.
Executing a `Render_Bundle` is often more efficient than issuing the underlying
commands manually.

It can be created with a `Render_Bundle_Encoder` and executed onto a
`Command_Encoder` using `render_pass_execute_bundles`.

Corresponds to [WebGPU
`GPURenderBundle`](https://gpuweb.github.io/gpuweb/#render-bundle).
*/
Render_Bundle :: distinct Handle

/*
Describes a `Render_Bundle`.

For use with `render_bundle_encoder_finish`.

Corresponds to [WebGPU `GPURenderBundleDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpurenderbundledescriptor).
*/
Render_Bundle_Descriptor :: struct {
    // Debug label of the render bundle.
    label: string,
}

/*
Creates a render bundle encoder for recording reusable render commands.

Core validates the attachment list, sample count and multiview mask against
the device limits and format features before the backend allocates native state.

Inputs:

- `device`: Device that will own the encoder.
- `descriptor`: Label, color/depth formats, sample count and multiview mask.

Returns:

- The new `Render_Bundle_Encoder`, or `{}` when creation fails.

Note:

- Native backends keep a failed tombstone encoder when validation fails; it
  records nothing and finishes as `{}`.
- At least one color attachment or a depth/stencil attachment must be declared.
- The attachment formats must match the render pass the bundle is executed in.
*/
device_create_render_bundle_encoder :: proc(
    device: Device,
    descriptor: Render_Bundle_Encoder_Descriptor,
    loc := #caller_location,
) -> Render_Bundle_Encoder {
    api := _device_get_device_api_impl(device, loc)
    limits := _device_get_internal_impl(device, loc).limits
    valid := true

    // Check the attachment count and that at least one target exists.
    max_color_attachments := min(limits.max_color_attachments, u32(MAX_COLOR_ATTACHMENTS))
    valid &= gpu_validate(
        device,
        u32(len(descriptor.color_formats)) <= max_color_attachments,
        "bundle declares too many color attachments",
        loc,
    )
    valid &= gpu_validate(
        device,
        len(descriptor.color_formats) > 0 || descriptor.depth_stencil != nil,
        "bundle requires at least one attachment",
        loc,
    )

    // Sample count defaults to one when the descriptor leaves it zero.
    sample_count := max(u32(1), descriptor.sample_count)
    valid &= gpu_validate(
        device,
        sample_count == 1 || sample_count == 4,
        "bundle sample count must be 1 or 4",
        loc,
    )

    // Multiview masks need the feature and a sparse-mask feature when the
    // mask is not a contiguous prefix.
    multiview_mask := descriptor.multiview
    if multiview_mask != 0 {
        valid &= gpu_validate(
            device,
            device_has_feature(device, .Multiview),
            "multiview render bundles require the [Multiview] feature",
            loc,
        )
        if (multiview_mask & (multiview_mask + 1)) != 0 {
            valid &= gpu_validate(
                device,
                device_has_feature(device, .Selective_Multiview),
                "sparse multiview bundle masks require the [Selective_Multiview] feature",
                loc,
            )
        }
        // The highest set bit is the largest view index the mask references.
        highest_bit: u32
        for i in 0 ..< 32 {
            if (multiview_mask & (u32(1) << u32(i))) != 0 {
                highest_bit = u32(i)
            }
        }
        valid &= gpu_validate(
            device,
            highest_bit < limits.max_multiview_view_count,
            "multiview bundle mask exceeds max_multiview_view_count",
            loc,
        )
    }

    // Sum per-color-target byte costs after alignment to enforce the
    // bytes-per-sample budget.
    attachment_bytes: u32
    for format in descriptor.color_formats {
        features, ok := device_describe_format_features(device, format, loc)
        valid &= gpu_validate(
            device,
            ok &&
            .Render_Attachment in features.allowed_usages &&
            !texture_format_is_depth_stencil_format(format),
            "bundle color format cannot be used as a render attachment",
            loc,
        )
        alignment := texture_format_target_component_alignment(format, loc)
        cost := texture_format_target_pixel_byte_cost(format, loc)
        if alignment > 0 {
            // Round the running total up to the component alignment before
            // adding this target's per-sample cost.
            attachment_bytes = (attachment_bytes + alignment - 1) / alignment * alignment + cost
        }
    }
    valid &= gpu_validate(
        device,
        attachment_bytes <= limits.max_color_attachment_bytes_per_sample,
        "bundle color attachments exceed the bytes-per-sample budget",
        loc,
    )

    // A depth/stencil attachment must use a renderable depth/stencil format.
    if descriptor.depth_stencil != nil {
        format := descriptor.depth_stencil.depth_stencil_format
        features, ok := device_describe_format_features(device, format, loc)
        valid &= gpu_validate(
            device,
            ok &&
            texture_format_is_depth_stencil_format(format) &&
            .Render_Attachment in features.allowed_usages,
            "bundle depth/stencil format is not renderable",
            loc,
        )
    }

    // Pass the normalized sample count and validation result to the backend;
    // native backends keep the failed-encoder tombstone contract.
    resolved := _Render_Bundle_Encoder_Descriptor_Impl {
        sample_count = sample_count,
        valid        = valid,
    }
    return api.create_render_bundle_encoder(device, descriptor, resolved, loc)
}

/*
Returns the render bundle's debug label.

The string is owned by the render bundle and stays valid until the next
`render_bundle_set_label()` or until the render bundle is released.

Inputs:

- `render_bundle`: Render bundle whose label is queried.

Returns:

- The bundle's current debug label.
*/
render_bundle_get_label :: proc(render_bundle: Render_Bundle, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(render_bundle.device, loc)
    return api.render_bundle_get_label(render_bundle, loc)
}

/*
Sets the render bundle's debug label.

The render bundle keeps its own copy of `label`, so the caller may release its
copy immediately after this call.

Inputs:

- `render_bundle`: Render bundle whose label is updated.
- `label`: New debug label.
*/
render_bundle_set_label :: proc(
    render_bundle: Render_Bundle,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(render_bundle.device, loc)
    api.render_bundle_set_label(render_bundle, label, loc)
}

/*
Increments the render bundle's reference count.

Inputs:

- `render_bundle`: Render bundle receiving an additional reference.

Note:

- Every `render_bundle_add_ref()` call must be balanced by
  `render_bundle_release()`.
*/
render_bundle_add_ref :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    api := _device_get_device_api_impl(render_bundle.device, loc)
    api.render_bundle_add_ref(render_bundle, loc)
}

/*
Decrements the render bundle's reference count, destroying it at zero.

Inputs:

- `render_bundle`: Render bundle whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
render_bundle_release :: proc(render_bundle: Render_Bundle, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if render_bundle == {} {
        return
    }
    api := _device_get_device_api_impl(render_bundle.device, loc)
    api.render_bundle_release(render_bundle, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared render-bundle state embedded at the start of every native implementation.
*/
_Render_Bundle_Impl :: struct {
    // Backend device that owns the bundle.
    device:            Device,
    ref:               Ref_Count_Type,
    immediate_data:    [dynamic]u8,
    // Attachment state recorded at finish for pass compatibility checks.
    color_formats:     [MAX_COLOR_ATTACHMENTS]Texture_Format,
    color_count:       u32,
    depth_stencil:     Render_Bundle_Depth_Stencil,
    has_depth_stencil: bool,
    sample_count:      u32,
    // Multiview mask the bundle was recorded for; must match the pass.
    multiview_mask:    u32,
    // Resources named by the recorded commands stay alive until the bundle is
    // released, even if the application drops its own handle.
    pipelines:         [dynamic]Render_Pipeline,
    bind_groups:       [dynamic]Bind_Group,
    buffers:           [dynamic]Buffer,
}

/*
Returns the concrete implementation behind a render bundle handle.

Inputs:

- `render_bundle`: Non-empty render-bundle handle.

Returns:

- The backend-specific implementation header.
*/
_render_bundle_get_internal_impl :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(render_bundle != {}, "invalid render bundle", loc)
    api := _device_get_device_api_impl(render_bundle.device, loc)
    return api.render_bundle_get_internal_impl(render_bundle, loc)
}

/*
Returns shared render-bundle metadata when `render_bundle` is live, or `nil`
for a stale or released handle.

Inputs:

- `render_bundle`: Public render-bundle handle to resolve.

Returns:

- The shared render-bundle header, or `nil` when the handle is not live.
*/
_render_bundle_lookup_internal_impl :: proc "contextless" (
    render_bundle: Render_Bundle,
    loc := #caller_location,
) -> ^_Render_Bundle_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if render_bundle == {} || render_bundle.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(render_bundle.device, loc)
    lookup := api.render_bundle_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(render_bundle, loc)
}

/*
Checks whether a finished render bundle can execute in a render pass.

The bundle must be owned by the same device and match the pass multiview mask,
sample count, color target formats, depth/stencil format and read-only aspects.

Inputs:

- `device`: Device executing the render pass.
- `pass_impl`: Shared render-pass metadata.
- `bundle_impl`: Shared render-bundle metadata.
- `pass_multiview_mask`: Multiview mask of the render pass, or `0`.
- `bundle_multiview_mask`: Multiview mask of the bundle, or `0`.

Returns:

- `true` when the bundle's attachment state matches the pass.
*/
_render_bundle_compatible_with_pass :: proc(
    device: Device,
    pass_impl: ^_Render_Pass_Impl,
    bundle_impl: ^_Render_Bundle_Impl,
    pass_multiview_mask: u32 = 0,
    bundle_multiview_mask: u32 = 0,
    loc := #caller_location,
) -> bool {
    // Both metadata headers must be live and owned by the executing device.
    if pass_impl == nil || bundle_impl == nil {
        gpu_report_validation_error(device, "render bundle is not live", loc)
        return false
    }
    if pass_impl.device != device || bundle_impl.device != device {
        gpu_report_validation_error(device, "render bundle belongs to another device", loc)
        return false
    }

    // The recorded multiview mask and sample count must match the pass.
    if pass_multiview_mask != bundle_multiview_mask {
        gpu_report_validation_error(
            device,
            "render bundle multiview mask does not match the render pass",
            loc,
        )
        return false
    }
    if bundle_impl.sample_count != pass_impl.sample_count {
        gpu_report_validation_error(
            device,
            "render bundle sample count does not match the render pass",
            loc,
        )
        return false
    }

    // Color target count and formats must line up by attachment index.
    if bundle_impl.color_count != u32(len(pass_impl.color_formats)) {
        gpu_report_validation_error(
            device,
            "render bundle color target count does not match the render pass",
            loc,
        )
        return false
    }
    for i in 0 ..< bundle_impl.color_count {
        if bundle_impl.color_formats[i] != pass_impl.color_formats[i] {
            gpu_report_validation_error(
                device,
                "render bundle color target format does not match the render pass",
                loc,
            )
            return false
        }
    }

    // Depth/stencil presence and format must match before aspect read-only
    // state is compared.
    if bundle_impl.has_depth_stencil != pass_impl.has_depth_stencil {
        gpu_report_validation_error(
            device,
            "render bundle depth/stencil state does not match the render pass",
            loc,
        )
        return false
    }
    if bundle_impl.has_depth_stencil {
        if bundle_impl.depth_stencil.depth_stencil_format !=
           pass_impl.depth_stencil.depth_stencil_format {
            gpu_report_validation_error(
                device,
                "render bundle depth/stencil format does not match the render pass",
                loc,
            )
            return false
        }
        // Only aspects present in the pass format can constrain writes.
        aspects := texture_format_aspects_from(pass_impl.depth_stencil.depth_stencil_format)
        if .Depth in aspects &&
           pass_impl.depth_stencil.depth_read_only &&
           !bundle_impl.depth_stencil.depth_read_only {
            gpu_report_validation_error(
                device,
                "render bundle writes depth while the render pass attachment is read-only",
                loc,
            )
            return false
        }
        if .Stencil in aspects &&
           pass_impl.depth_stencil.stencil_read_only &&
           !bundle_impl.depth_stencil.stencil_read_only {
            gpu_report_validation_error(
                device,
                "render bundle writes stencil while the render pass attachment is read-only",
                loc,
            )
            return false
        }
    }
    return true
}
