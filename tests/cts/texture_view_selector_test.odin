package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Texture-view selector coverage: sampled views must apply their base mip and
// mip count, and sampled views with a non-zero array layer must fail validation
// on backends that cannot express the subresource range.

TEXTURE_VIEW_SELECTOR_WGSL :: `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;

struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32) -> Vertex_Output {
    var position = vec2<f32>(-1.0, -1.0);
    if (vertex_index == 1u) {
        position = vec2<f32>(3.0, -1.0);
    }
    if (vertex_index == 2u) {
        position = vec2<f32>(-1.0, 3.0);
    }
    var output: Vertex_Output;
    output.position = vec4<f32>(position, 0.0, 1.0);
    return output;
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return textureSampleLevel(tex, samp, vec2<f32>(0.5, 0.5), 10.0);
}
`

TEXTURE_VIEW_SELECTOR_ARRAY_WGSL :: `
@group(0) @binding(0) var tex: texture_2d_array<f32>;
@group(0) @binding(1) var samp: sampler;

struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32) -> Vertex_Output {
    var position = vec2<f32>(-1.0, -1.0);
    if (vertex_index == 1u) {
        position = vec2<f32>(3.0, -1.0);
    }
    if (vertex_index == 2u) {
        position = vec2<f32>(-1.0, 3.0);
    }
    var output: Vertex_Output;
    output.position = vec4<f32>(position, 0.0, 1.0);
    return output;
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return textureSampleLevel(tex, samp, vec2<f32>(0.5, 0.5), 0u, 0.0);
}
`

cts_tvs_upload_mip :: proc(
	queue: gpu.Queue,
	texture: gpu.Texture,
	mip: u32,
	color: [4]u8,
) {
	width := u32(8) >> mip
	height := u32(8) >> mip
	row_bytes := width * 4
	data := make([]u8, int(row_bytes * height), context.temp_allocator)
	pixel := color
	for y in 0 ..< int(height) {
		for x in 0 ..< int(width) {
			offset := (y * int(width) + x) * 4
			copy(data[offset:offset + 4], pixel[:])
		}
	}
	gpu.queue_write_texture(
		queue,
		{texture = texture, mip_level = mip, aspect = .All},
		data,
		{bytes_per_row = row_bytes, rows_per_image = height},
		{width = width, height = height, depth_or_array_layers = 1},
	)
}

cts_tvs_target :: proc(device: gpu.Device) -> (gpu.Texture, gpu.Texture_View) {
	texture := gpu.device_create_texture(device, {
		usage           = {.Render_Attachment, .Copy_Src},
		dimension       = .D2,
		format          = .RGBA8_Unorm,
		size            = {width = 4, height = 4, depth_or_array_layers = 1},
		mip_level_count = 1,
		sample_count    = 1,
	})
	return texture, gpu.texture_create_view(texture, {})
}

cts_tvs_layout :: proc(device: gpu.Device, dimension: gpu.Texture_View_Dimension) -> gpu.Bind_Group_Layout {
	entries := [2]gpu.Bind_Group_Layout_Entry {
		{
			binding    = 0,
			visibility = {.Fragment},
			type       = gpu.Texture_Binding_Layout {
				sample_type    = .Float,
				view_dimension = dimension,
			},
		},
		{
			binding    = 1,
			visibility = {.Fragment},
			type       = gpu.Sampler_Binding_Layout{type = .Non_Filtering},
		},
	}
	return gpu.device_create_bind_group_layout(device, {entries = entries[:]})
}

cts_tvs_pipeline :: proc(
	device: gpu.Device,
	pipeline_layout: gpu.Pipeline_Layout,
	view_dimension := gpu.Texture_View_Dimension.D2,
) -> gpu.Render_Pipeline {
	source := TEXTURE_VIEW_SELECTOR_WGSL
	if view_dimension == .D2_Array {
		source = TEXTURE_VIEW_SELECTOR_ARRAY_WGSL
	}
	module := gpu.device_create_shader_module(device, {
		source = gpu.Shader_Source_WGSL{code = source},
	})
	if module == {} {
		return {}
	}
	defer gpu.shader_module_release(module)
	targets := [1]gpu.Color_Target_State {
		{format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
	}
	fragment := gpu.Fragment_State {
		module      = module,
		entry_point = "fs_main",
		targets     = targets[:],
	}
	return gpu.device_create_render_pipeline(device, {
		layout = pipeline_layout,
		vertex = {
			module      = module,
			entry_point = "vs_main",
		},
		fragment = &fragment,
		primitive = {
			topology     = .Triangle_List,
			cull_mode    = .None,
			polygon_mode = .Fill,
		},
		multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
	})
}

cts_tvs_render_and_read :: proc(
	t: ^testing.T,
	f: CTS_Fixture,
	target: gpu.Texture,
	target_view: gpu.Texture_View,
	pipeline: gpu.Render_Pipeline,
	group: gpu.Bind_Group,
) -> [4]u8 {
	readback := gpu.device_create_buffer(f.device, {
		size  = 1024,
		usage = {.Copy_Dst, .Map_Read},
	})
	if readback == {} {
		testing.expect(t, false, "failed to create readback buffer")
		return {}
	}
	defer gpu.buffer_release(readback)

	encoder := gpu.device_create_command_encoder(f.device)
	attachments := [1]gpu.Render_Pass_Color_Attachment {
		{
			view        = target_view,
			depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
			ops         = {.Clear, .Store, gpu.COLOR_BLACK},
		},
	}
	pass := gpu.command_encoder_begin_render_pass(encoder, {
		color_attachments = attachments[:],
	})
	gpu.render_pass_set_pipeline(pass, pipeline)
	gpu.render_pass_set_bind_group(pass, 0, group)
	gpu.render_pass_draw(pass, 3, 1, 0, 0)
	gpu.render_pass_end(pass)
	gpu.command_encoder_copy_texture_to_buffer(
		encoder,
		gpu.Texel_Copy_Texture_Info{texture = target},
		gpu.Texel_Copy_Buffer_Info {
			buffer = readback,
			layout = {
				bytes_per_row  = 256,
				rows_per_image = 4,
			},
		},
		{width = 4, height = 4, depth_or_array_layers = 1},
	)
	command_buffer := gpu.command_encoder_finish(encoder)
	queue := gpu.device_get_queue(f.device)
	gpu.queue_submit(queue, {command_buffer})
	gpu.queue_release(queue)
	if command_buffer != {} {
		gpu.command_buffer_release(command_buffer)
	}
	gpu.command_encoder_release(encoder)

	future := gpu.buffer_map_async(readback, .Read, 0, 4, {})
	info := gpu.Future_Wait_Info{future = future}
	status := gpu.instance_wait_any(f.instance, []^gpu.Future_Wait_Info{&info})
	pixel: [4]u8
	if status != .Success {
		testing.expect(t, false, "texture view selector readback did not complete")
		return pixel
	}
	ptr := gpu.buffer_get_const_mapped_range(readback, 0, 4)
	if ptr != nil {
		copy(pixel[:], (cast([^]u8)ptr)[:4])
	}
	gpu.buffer_unmap(readback)
	return pixel
}

@(test)
cts_texture_view_selector_mips :: proc(t: ^testing.T) {
	f := cts_make_fixture()
	defer cts_destroy_fixture(f)
	queue := gpu.device_get_queue(f.device)
	defer gpu.queue_release(queue)

	texture := gpu.device_create_texture(f.device, {
		usage           = {.Texture_Binding, .Copy_Dst},
		dimension       = .D2,
		format          = .RGBA8_Unorm,
		size            = {width = 8, height = 8, depth_or_array_layers = 1},
		mip_level_count = 4,
		sample_count    = 1,
	})
	defer gpu.texture_release(texture)
	if texture == {} {
		testing.expect(t, false, "failed to create mipmapped texture")
		return
	}
	cts_tvs_upload_mip(queue, texture, 0, {255, 0, 0, 255})
	cts_tvs_upload_mip(queue, texture, 1, {0, 255, 0, 255})
	cts_tvs_upload_mip(queue, texture, 2, {0, 0, 255, 255})
	cts_tvs_upload_mip(queue, texture, 3, {255, 255, 0, 255})

	target, target_view := cts_tvs_target(f.device)
	defer gpu.texture_release(target)
	defer gpu.texture_view_release(target_view)
	layout := cts_tvs_layout(f.device, .D2)
	defer gpu.bind_group_layout_release(layout)
	sampler := gpu.device_create_sampler(f.device)
	defer gpu.sampler_release(sampler)
	pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
		bind_group_layouts = {layout},
	})
	defer gpu.pipeline_layout_release(pipeline_layout)
	pipeline := cts_tvs_pipeline(f.device, pipeline_layout)
	defer gpu.render_pipeline_release(pipeline)
	if target == {} || layout == {} || sampler == {} || pipeline == {} {
		testing.expect(t, false, "failed to create texture selector resources")
		return
	}

	views := [3]gpu.Texture_View {
		gpu.texture_create_view(texture, {base_mip_level = 1, mip_level_count = 1}),
		gpu.texture_create_view(texture, {base_mip_level = 1, mip_level_count = 2}),
		gpu.texture_create_view(texture, {}),
	}
	defer for view in views {
		if view != {} {
			gpu.texture_view_release(view)
		}
	}
	expected := [3][4]u8 {
		{0, 255, 0, 255},
		{0, 0, 255, 255},
		{255, 255, 0, 255},
	}
	for view, index in views {
		if view == {} {
			testing.expect(t, false, "failed to create the selector view")
			continue
		}
		before := cts_errors()
		group := gpu.device_create_bind_group(f.device, {
			layout  = layout,
			entries = {
				{binding = 0, resource = view},
				{binding = 1, resource = sampler},
			},
		})
		if group == {} {
			testing.expectf(t, false, "failed to create selector bind group %d", index)
			continue
		}
		before = cts_errors()
		pixel := cts_tvs_render_and_read(t, f, target, target_view, pipeline, group)
		testing.expect_value(t, cts_errors() - before, 0)
		testing.expect_value(t, pixel, expected[index])
		gpu.bind_group_release(group)
	}
}

@(test)
cts_texture_view_selector_layer_validation :: proc(t: ^testing.T) {
	f := cts_make_fixture()
	defer cts_destroy_fixture(f)

	texture := gpu.device_create_texture(f.device, {
		usage           = {.Texture_Binding},
		dimension       = .D2,
		format          = .RGBA8_Unorm,
		size            = {width = 4, height = 4, depth_or_array_layers = 4},
		mip_level_count = 1,
		sample_count    = 1,
	})
	defer gpu.texture_release(texture)
	if texture == {} {
		testing.expect(t, false, "failed to create layered texture")
		return
	}
	sampler := gpu.device_create_sampler(f.device)
	defer gpu.sampler_release(sampler)
	layout := cts_tvs_layout(f.device, .D2_Array)
	defer gpu.bind_group_layout_release(layout)
	if layout == {} || sampler == {} {
		testing.expect(t, false, "failed to create layer validation resources")
		return
	}

	offset_view := gpu.texture_create_view(texture, {
		dimension         = .D2_Array,
		base_array_layer  = 1,
		array_layer_count = 2,
	})
	if offset_view == {} {
		testing.expect(t, false, "failed to create the layer-offset view")
		return
	}
	defer gpu.texture_view_release(offset_view)

	before := cts_errors()
	group := gpu.device_create_bind_group(f.device, {
		layout  = layout,
		entries = {
			{binding = 0, resource = offset_view},
			{binding = 1, resource = sampler},
		},
	})
	creation_errors := cts_errors() - before
	if group == {} {
		testing.expect(t, false, "failed to create the layer-offset bind group")
		return
	}
	defer gpu.bind_group_release(group)

	target, target_view := cts_tvs_target(f.device)
	defer gpu.texture_release(target)
	defer gpu.texture_view_release(target_view)
	pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
		bind_group_layouts = {layout},
	})
	defer gpu.pipeline_layout_release(pipeline_layout)
	pipeline := cts_tvs_pipeline(f.device, pipeline_layout, .D2_Array)
	defer gpu.render_pipeline_release(pipeline)
	if target == {} || pipeline == {} {
		testing.expect(t, false, "failed to create layer validation pipeline resources")
		return
	}

	encoder := gpu.device_create_command_encoder(f.device)
	attachments := [1]gpu.Render_Pass_Color_Attachment {
		{
			view        = target_view,
			depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
			ops         = {.Clear, .Store, gpu.COLOR_BLACK},
		},
	}
	pass := gpu.command_encoder_begin_render_pass(encoder, {
		color_attachments = attachments[:],
	})
	before = cts_errors()
	gpu.render_pass_set_pipeline(pass, pipeline)
	gpu.render_pass_set_bind_group(pass, 0, group)
	gpu.render_pass_draw(pass, 3, 1, 0, 0)
	errors := cts_errors() - before
	gpu.render_pass_end(pass)
	command_buffer := gpu.command_encoder_finish(encoder)
	if command_buffer != {} {
		if errors == 0 {
			queue := gpu.device_get_queue(f.device)
			gpu.queue_submit(queue, {command_buffer})
			gpu.queue_release(queue)
		}
		gpu.command_buffer_release(command_buffer)
	}
	gpu.command_encoder_release(encoder)

	testing.expect_value(t, creation_errors, 0)
	backend := gpu.instance_backend(f.instance)
	if backend == .OpenGL || backend == .OpenGLES {
		testing.expectf(
			t,
			errors > 0,
			"non-zero array-layer sampled view was accepted by a GL draw",
		)
	} else {
		testing.expect_value(t, errors, 0)
	}
}
