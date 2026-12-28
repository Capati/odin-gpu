package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Depth/stencil texture-to-texture copies must move values so a later pass can
// test against the copied depth and stencil contents.

DEPTH_STENCIL_COPY_WGSL :: `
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
    output.position = vec4<f32>(position, 0.5, 1.0);
    return output;
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`

cts_dsc_pipeline :: proc(
	t: ^testing.T,
	device: gpu.Device,
	format: gpu.Texture_Format,
) -> gpu.Render_Pipeline {
	module := gpu.device_create_shader_module(device, {
		source = gpu.Shader_Source_WGSL{code = DEPTH_STENCIL_COPY_WGSL},
	})
	if module == {} {
		testing.expect(t, false, "failed to create depth/stencil copy shader")
		return {}
	}
	defer gpu.shader_module_release(module)
	layout := gpu.device_create_pipeline_layout(device, {})
	if layout == {} {
		testing.expect(t, false, "failed to create depth/stencil copy pipeline layout")
		return {}
	}
	defer gpu.pipeline_layout_release(layout)
	ds := gpu.Depth_Stencil_State {
		format              = format,
		depth_compare       = .Equal,
		depth_write_enabled = false,
		stencil             = gpu.DEFAULT_STENCIL_STATE,
	}
	if format == .Depth24Plus_Stencil8 {
		face := gpu.Stencil_Face_State {
			compare       = .Equal,
			fail_op       = .Keep,
			depth_fail_op = .Keep,
			pass_op       = .Keep,
		}
		ds.stencil.front = face
		ds.stencil.back = face
	}
	targets := [1]gpu.Color_Target_State {
		{format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
	}
	fragment := gpu.Fragment_State {
		module      = module,
		entry_point = "fs_main",
		targets     = targets[:],
	}
	return gpu.device_create_render_pipeline(device, {
		layout = layout,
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
		depth_stencil = &ds,
		multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
	})
}

cts_dsc_copy_texture :: proc(
	device: gpu.Device,
	format: gpu.Texture_Format,
	usage: gpu.Texture_Usages,
) -> (gpu.Texture, gpu.Texture_View) {
	texture := gpu.device_create_texture(device, {
		usage           = usage,
		dimension       = .D2,
		format          = format,
		size            = {width = 4, height = 4, depth_or_array_layers = 1},
		mip_level_count = 1,
		sample_count    = 1,
	})
	return texture, gpu.texture_create_view(texture, {})
}

cts_dsc_clear_depth_stencil :: proc(
	encoder: gpu.Command_Encoder,
	view: gpu.Texture_View,
	format: gpu.Texture_Format,
	depth_value: f32,
	stencil_value: u32,
) {
	attachment := gpu.Render_Pass_Depth_Stencil_Attachment {
		view      = view,
		depth_ops = {load = .Clear, store = .Store, clear_value = depth_value},
	}
	if format == .Depth24Plus_Stencil8 {
		attachment.stencil_ops = {
			load        = .Clear,
			store       = .Store,
			clear_value = stencil_value,
		}
	}
	pass := gpu.command_encoder_begin_render_pass(encoder, {
		depth_stencil_attachment = &attachment,
	})
	gpu.render_pass_end(pass)
}

cts_dsc_read_pixel :: proc(
	t: ^testing.T,
	f: CTS_Fixture,
	target: gpu.Texture,
) -> [4]u8 {
	readback := gpu.device_create_buffer(f.device, {
		size  = 1024,
		usage = {.Copy_Dst, .Map_Read},
	})
	if readback == {} {
		testing.expect(t, false, "failed to create depth/stencil readback buffer")
		return {}
	}
	defer gpu.buffer_release(readback)
	encoder := gpu.device_create_command_encoder(f.device)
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
		testing.expect(t, false, "depth/stencil readback did not complete")
		return pixel
	}
	ptr := gpu.buffer_get_const_mapped_range(readback, 0, 4)
	if ptr != nil {
		copy(pixel[:], (cast([^]u8)ptr)[:4])
	}
	gpu.buffer_unmap(readback)
	return pixel
}

cts_dsc_run_copy :: proc(t: ^testing.T, f: CTS_Fixture, format: gpu.Texture_Format) {
	source, source_view := cts_dsc_copy_texture(
		f.device,
		format,
		{.Render_Attachment, .Copy_Src},
	)
	defer gpu.texture_release(source)
	defer gpu.texture_view_release(source_view)
	destination, destination_view := cts_dsc_copy_texture(
		f.device,
		format,
		{.Render_Attachment, .Copy_Dst},
	)
	defer gpu.texture_release(destination)
	defer gpu.texture_view_release(destination_view)
	target_texture := gpu.device_create_texture(f.device, {
		usage           = {.Render_Attachment, .Copy_Src},
		dimension       = .D2,
		format          = .RGBA8_Unorm,
		size            = {width = 4, height = 4, depth_or_array_layers = 1},
		mip_level_count = 1,
		sample_count    = 1,
	})
	defer gpu.texture_release(target_texture)
	target_view := gpu.texture_create_view(target_texture, {})
	defer gpu.texture_view_release(target_view)
	pipeline := cts_dsc_pipeline(t, f.device, format)
	defer gpu.render_pipeline_release(pipeline)
	if source == {} ||
	   destination == {} ||
	   target_texture == {} ||
	   pipeline == {} ||
	   source_view == {} ||
	   destination_view == {} ||
	   target_view == {} {
		testing.expect(t, false, "failed to create depth/stencil copy resources")
		return
	}

	encoder := gpu.device_create_command_encoder(f.device)
	cts_dsc_clear_depth_stencil(encoder, source_view, format, 0.5, 7)
	cts_dsc_clear_depth_stencil(encoder, destination_view, format, 0.0, 0)
	gpu.command_encoder_copy_texture_to_texture(
		encoder,
		gpu.Texel_Copy_Texture_Info{texture = source, aspect = .All},
		gpu.Texel_Copy_Texture_Info{texture = destination, aspect = .All},
		{width = 4, height = 4, depth_or_array_layers = 1},
	)

	color_attachment := gpu.Render_Pass_Color_Attachment {
		view = target_view,
		ops  = {load = .Clear, store = .Store, clear_value = gpu.COLOR_BLACK},
	}
	depth_attachment := gpu.Render_Pass_Depth_Stencil_Attachment {
		view      = destination_view,
		depth_ops = {load = .Load, store = .Store},
	}
	if format == .Depth24Plus_Stencil8 {
		depth_attachment.stencil_ops = {load = .Load, store = .Store}
	}
	pass := gpu.command_encoder_begin_render_pass(encoder, {
		color_attachments = []gpu.Render_Pass_Color_Attachment{color_attachment},
		depth_stencil_attachment = &depth_attachment,
	})
	gpu.render_pass_set_pipeline(pass, pipeline)
	if format == .Depth24Plus_Stencil8 {
		gpu.render_pass_set_stencil_reference(pass, 7)
	}
	gpu.render_pass_draw(pass, 3, 1, 0, 0)
	gpu.render_pass_end(pass)
	command_buffer := gpu.command_encoder_finish(encoder)
	queue := gpu.device_get_queue(f.device)
	before := cts_errors()
	gpu.queue_submit(queue, {command_buffer})
	submit_errors := cts_errors() - before
	gpu.queue_release(queue)
	if command_buffer != {} {
		gpu.command_buffer_release(command_buffer)
	}
	gpu.command_encoder_release(encoder)
	testing.expect_value(t, submit_errors, 0)

	pixel := cts_dsc_read_pixel(t, f, target_texture)
	testing.expect_value(t, pixel, [4]u8{0, 255, 0, 255})
}

@(test)
cts_copy_texture_depth_only :: proc(t: ^testing.T) {
	f := cts_make_fixture()
	defer cts_destroy_fixture(f)
	cts_dsc_run_copy(t, f, .Depth32_Float)
}

@(test)
cts_copy_texture_depth_stencil :: proc(t: ^testing.T) {
	f := cts_make_fixture()
	defer cts_destroy_fixture(f)
	cts_dsc_run_copy(t, f, .Depth24Plus_Stencil8)
}
