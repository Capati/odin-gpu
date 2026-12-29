/*
Reusable offscreen render-target helper for the example framework.

Mirrors the upstream base sample's framebuffer/attachment plumbing: a
`Render_Target` owns one or more color textures/views (up to
`gpu.MAX_COLOR_ATTACHMENTS`) and an optional depth/stencil texture, plus the
default render-pass attachments for those views.

Usage:

	target: app.Render_Target
	app.render_target_init(&target, device, {
		label = "my target",
		width = 512,
		height = 512,
		color_formats = {.RGBA8_Unorm},
		depth_format = app.DEFAULT_DEPTH_FORMAT,
	})
	defer app.render_target_uninit(&target)

	pass := app.render_target_descriptor(&target, "scene pass")
	encoder_pass := gpu.command_encoder_begin_render_pass(encoder, pass)

The target stores the configuration needed by `render_target_resize`, so
window-sized targets can be recreated after a swapchain resize without repeating
the format list. Color attachments default to clear/store with transparent
black; use `render_target_set_color_clear` to override a slot's clear color.
*/
package application

// Core
import "core:fmt"

// Local packages
import "../../gpu"

MAX_RENDER_TARGET_COLORS :: gpu.MAX_COLOR_ATTACHMENTS

/*
Describes one owned color attachment of a `Render_Target`.
*/
Render_Target_Color :: struct {
    texture: gpu.Texture,
    view:    gpu.Texture_View,
    format:  gpu.Texture_Format,
}

/*
Options for `render_target_init`.

`color_formats` lists one format per color attachment; at least one and at
most `MAX_RENDER_TARGET_COLORS` entries are required. `depth_format` is
`.Undefined` for a color-only target. `usage` defaults to
`{.Render_Attachment, .Texture_Binding}` when zero. `sample_count` defaults to
1 when zero. `label` is borrowed and must stay valid while the target lives.
*/
Render_Target_Options :: struct {
    label:         string,
    width:         u32,
    height:        u32,
    color_formats: []gpu.Texture_Format,
    depth_format:  gpu.Texture_Format,
    usage:         gpu.Texture_Usages,
    sample_count:  u32,
}

/*
An owned offscreen color (+ optional depth) render target.

Use `render_target_descriptor` to obtain a render-pass descriptor over the
current views. Keep the target in stable storage (for example a field of the
example's `State`) because the returned descriptor points to the target's
cached attachments and depth descriptor.
*/
Render_Target :: struct {
    label:             string,
    width:             u32,
    height:            u32,
    sample_count:      u32,
    usage:             gpu.Texture_Usages,
    depth_format:      gpu.Texture_Format,
    has_depth:         bool,
    color_count:       u32,
    color_formats:     [MAX_RENDER_TARGET_COLORS]gpu.Texture_Format,
    colors:            [MAX_RENDER_TARGET_COLORS]Render_Target_Color,
    depth:             Depth_Stencil_Texture,
    color_attachments: [MAX_RENDER_TARGET_COLORS]gpu.Render_Pass_Color_Attachment,
}

/*
Creates all color attachments and the optional depth target.

Each color attachment gets a single-mip 2D texture with its own default view
and a cached `Render_Pass_Color_Attachment` set to clear to transparent black
and store. Depth uses `depth_stencil_texture_init` (cleared to 1.0 / stencil 0).
*/
render_target_init :: proc(
    target: ^Render_Target,
    device: gpu.Device,
    options: Render_Target_Options,
    loc := #caller_location,
) {
    assert(target != nil, "invalid render target", loc)
    assert(target.color_count == 0, "render target already initialized", loc)
    assert(options.width > 0 && options.height > 0, "invalid render target size", loc)
    assert(
        len(options.color_formats) > 0 &&
        len(options.color_formats) <= MAX_RENDER_TARGET_COLORS,
        "render target color format count out of range",
        loc,
    )

    target^ = {}
    target.label = options.label
    target.width = options.width
    target.height = options.height
    target.sample_count = max(1, options.sample_count)
    target.usage = options.usage
    if target.usage == {} {
        target.usage = {.Render_Attachment, .Texture_Binding}
    }
    target.depth_format = options.depth_format

    for format, index in options.color_formats {
        target.color_formats[index] = format
        texture := gpu.device_create_texture(
            device,
            {
                label = fmt.tprintf("%s color %d", options.label, index),
                size = {options.width, options.height, 1},
                format = format,
                dimension = .D2,
                mip_level_count = 1,
                sample_count = target.sample_count,
                usage = target.usage,
            },
            loc,
        )
        view := gpu.texture_create_view(texture, {}, loc)
        target.colors[index] = Render_Target_Color {
            texture = texture,
            view = view,
            format = format,
        }
        attachment := gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
        attachment.view = view
        attachment.ops = {
            load = .Clear,
            store = .Store,
            clear_value = {0.0, 0.0, 0.0, 0.0},
        }
        target.color_attachments[index] = attachment
    }
    target.color_count = u32(len(options.color_formats))

    if options.depth_format != .Undefined {
        depth_stencil_texture_init(
            &target.depth,
            device,
            {
                format = options.depth_format,
                width = options.width,
                height = options.height,
                sample_count = target.sample_count,
            },
            loc,
        )
        target.has_depth = true
    }
}

/*
Releases every texture/view owned by `target` and zeroes it.
*/
render_target_uninit :: proc(target: ^Render_Target, loc := #caller_location) {
    if target == nil {
        return
    }
    for index in 0 ..< int(target.color_count) {
        if target.colors[index].view != {} {
            gpu.texture_view_release(target.colors[index].view, loc)
        }
        if target.colors[index].texture != {} {
            gpu.texture_release(target.colors[index].texture, loc)
        }
    }
    if target.has_depth {
        depth_stencil_texture_uninit(&target.depth, loc)
    }
    target^ = {}
}

/*
Recreates the target at a new size using the formats, usage, depth format,
sample count and label saved by `render_target_init`.

No-op when the target has no color attachments.
*/
render_target_resize :: proc(
    target: ^Render_Target,
    device: gpu.Device,
    #any_int width: u32,
    #any_int height: u32,
    loc := #caller_location,
) {
    if target == nil || target.color_count == 0 {
        return
    }

    // Save configuration before uninit zeroes the target struct.
    label := target.label
    color_formats := target.color_formats
    color_count := target.color_count
    depth_format := target.depth_format
    usage := target.usage
    sample_count := target.sample_count

    render_target_uninit(target, loc)
    render_target_init(
        target,
        device,
        {
            label = label,
            width = width,
            height = height,
            color_formats = color_formats[:color_count],
            depth_format = depth_format,
            usage = usage,
            sample_count = sample_count,
        },
        loc,
    )
}

// Sets a color attachment's clear color (used when its load op is `.Clear`).
render_target_set_color_clear :: proc(
    target: ^Render_Target,
    #any_int index: int,
    clear_value: gpu.Color,
) {
    assert(target != nil, "invalid render target")
    assert(index >= 0 && index < int(target.color_count), "render target slot out of range")
    target.color_attachments[index].ops.clear_value = clear_value
}

/*
Builds a render-pass descriptor over the target's cached color attachments and
optional depth attachment.

`label` is optional; when empty the target label is used. The returned
descriptor references storage inside `target`, so keep `target` alive and at a
stable address while the pass is recorded.
*/
render_target_descriptor :: proc(
    target: ^Render_Target,
    label := "",
) -> gpu.Render_Pass_Descriptor {
    assert(target != nil, "invalid render target")
    descriptor := gpu.Render_Pass_Descriptor {
        label = label if label != "" else target.label,
        color_attachments = target.color_attachments[:target.color_count],
    }
    if target.has_depth {
        descriptor.depth_stencil_attachment = &target.depth.descriptor
    }
    return descriptor
}
