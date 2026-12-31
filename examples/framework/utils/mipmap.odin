/*
Standalone runtime mipmap generator shared by the example framework and
opt-in helper packages such as `ktx_app`.

A single fullscreen-triangle pipeline samples the previous mip level with a
linear sampler and renders it into a one-level view of the next mip level.
Keep a `Generator` alive to reuse its pipelines and sampler across textures,
or call `generate_mipmaps` for a one-shot generation.

Callers must create the destination texture with `.Texture_Binding` and
`.Render_Attachment` usage (plus any other usages they need) and upload level 0
before calling `generate` / `generate_mipmaps`.
*/
package utils

// Core
import "base:runtime"
import "core:log"

// Local packages
import "../../../gpu"

ODIN_SHADER_PACKAGE :: #config(ODIN_SHADER_PACKAGE, false)

MIPMAP_SHADER_SOURCE :: #load("shaders/mipmap.wgsl", string)

/*
Reusable mipmap generator resources for one device and queue.

Owns its shader module, bind group/pipeline layouts, linear sampler and one
cached render pipeline per destination texture format. Release with
`generator_uninit`.
*/
Generator :: struct {
    device:            gpu.Device,
    queue:             gpu.Queue,
    allocator:         runtime.Allocator,
    shader_module:     gpu.Shader_Module,
    bind_group_layout: gpu.Bind_Group_Layout,
    pipeline_layout:   gpu.Pipeline_Layout,
    sampler:           gpu.Sampler,
    // One render pipeline per destination texture format; the fragment target
    // format must match the destination mip view's format.
    pipelines:         map[gpu.Texture_Format]gpu.Render_Pipeline,
}

@(private = "file")
load_shader :: proc(device: gpu.Device) -> gpu.Shader_Module {
    descriptor := gpu.Shader_Module_Descriptor {
        label = "Mipmap generator",
    }
    backend := gpu.device_backend(device)

    // WebGPU package modules carry WGSL source; OpenGL ES / WebGL2 keep using
    // the WGSL loader directly, matching the example shader loader.
    when ODIN_SHADER_PACKAGE {
        if backend != .OpenGLES {
            descriptor.source = gpu.Shader_Source_Package {
                data = #load("shaders/mipmap.odsp"),
            }
            return gpu.device_create_shader_module(device, descriptor)
        }
    }

    when ODIN_OS == .JS {
        descriptor.source = gpu.Shader_Source_WGSL{code = MIPMAP_SHADER_SOURCE}
        return gpu.device_create_shader_module(device, descriptor)
    } else {
        if backend == .Vulkan {
            runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
            words, compile_error := gpu.compile_wgsl_to_spirv(
                MIPMAP_SHADER_SOURCE,
                context.temp_allocator,
            )
            if len(compile_error) > 0 {
                log.errorf("Mipmap generator shader failed to compile:\n%s", compile_error)
                return {}
            }
            descriptor.source = gpu.Shader_Source_SPIRV{code = words}
            // Create the module before the temp guard releases the SPIR-V words.
            return gpu.device_create_shader_module(device, descriptor)
        } else if backend == .D3D11 || backend == .OpenGL || backend == .OpenGLES {
            descriptor.source = gpu.Shader_Source_WGSL{code = MIPMAP_SHADER_SOURCE}
            return gpu.device_create_shader_module(device, descriptor)
        } else {
            log.errorf("Mipmap generator is not supported by the %v backend", backend)
            return {}
        }
    }
}

/*
Initializes a mipmap generator for `device` and `queue`.

Inputs:

- `gen`: Uninitialized generator state to fill.
- `device`, `queue`: GPU resources that will run the generation passes.
- `allocator`: Allocator for the generator's format-pipeline map.
- `loc`: Caller location for validation diagnostics.

Returns:

- `true` when the shader, layouts, sampler and pipeline map are ready.
*/
generator_init :: proc(
    gen: ^Generator,
    device: gpu.Device,
    queue: gpu.Queue,
    allocator := context.allocator,
    loc := #caller_location,
) -> bool {
    if gen == nil || device == nil || queue == {} {
        return false
    }
    gen^ = {
        device    = device,
        queue     = queue,
        allocator = allocator,
    }
    gen.pipelines = make(map[gpu.Texture_Format]gpu.Render_Pipeline, 4, allocator)

    gen.shader_module = load_shader(device)
    if gen.shader_module == {} {
        delete(gen.pipelines)
        gen^ = {}
        return false
    }

    gen.bind_group_layout = gpu.device_create_bind_group_layout(
        device,
        {
            label = "Mipmap generator - bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
                },
                {
                    binding = 1,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                },
            },
        },
        loc,
    )
    gen.pipeline_layout = gpu.device_create_pipeline_layout(
        device,
        {
            label = "Mipmap generator - pipeline layout",
            bind_group_layouts = {gen.bind_group_layout},
        },
        loc,
    )

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = "Mipmap generator - linear sampler"
    sampler_desc.address_mode_u = .Clamp_To_Edge
    sampler_desc.address_mode_v = .Clamp_To_Edge
    sampler_desc.address_mode_w = .Clamp_To_Edge
    sampler_desc.mag_filter = .Linear
    sampler_desc.min_filter = .Linear
    sampler_desc.mipmap_filter = .Linear
    sampler_desc.lod_min_clamp = 0.0
    sampler_desc.lod_max_clamp = 0.0
    gen.sampler = gpu.device_create_sampler(device, sampler_desc, loc)

    if gen.bind_group_layout == {} || gen.pipeline_layout == {} || gen.sampler == {} {
        generator_uninit(gen, loc)
        return false
    }
    return true
}

/*
Releases every GPU resource owned by `gen` and zeroes it.
*/
generator_uninit :: proc(gen: ^Generator, loc := #caller_location) {
    if gen == nil {
        return
    }
    for _, pipeline in gen.pipelines {
        gpu.render_pipeline_release(pipeline, loc)
    }
    if gen.pipelines != nil {
        delete(gen.pipelines)
    }
    if gen.sampler != {} {
        gpu.sampler_release(gen.sampler, loc)
    }
    if gen.pipeline_layout != {} {
        gpu.pipeline_layout_release(gen.pipeline_layout, loc)
    }
    if gen.bind_group_layout != {} {
        gpu.bind_group_layout_release(gen.bind_group_layout, loc)
    }
    if gen.shader_module != {} {
        gpu.shader_module_release(gen.shader_module, loc)
    }
    gen^ = {}
}

@(private = "file")
pipeline_for_format :: proc(
    gen: ^Generator,
    format: gpu.Texture_Format,
    loc := #caller_location,
) -> gpu.Render_Pipeline {
    if pipeline, ok := gen.pipelines[format]; ok {
        return pipeline
    }
    pipeline := gpu.device_create_render_pipeline(
        gen.device,
        {
            label = "Mipmap generator - render pipeline",
            layout = gen.pipeline_layout,
            vertex = {
                module = gen.shader_module,
                entry_point = "vs_main",
            },
            fragment = &gpu.Fragment_State {
                module = gen.shader_module,
                entry_point = "fs_main",
                targets = {
                    {format = format, write_mask = gpu.COLOR_WRITES_ALL},
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .None,
            },
            multisample = {count = 1, mask = max(u32)},
        },
        loc,
    )
    gen.pipelines[format] = pipeline
    return pipeline
}

/*
Generates levels 1..mip_level_count-1 of a 2D color texture from level 0.

Each step renders a fullscreen triangle that samples level `i - 1` through
single-level source and destination texture views, submitting one command buffer
per level so the next level can sample the just-written previous level.

Inputs:

- `gen`: Initialized generator.
- `texture`: Destination texture created with `.Texture_Binding` and
  `.Render_Attachment` usage and `mip_level_count` levels; level 0 must already
  contain the source image.
- `width`, `height`: Base mip dimensions in texels.
- `mip_level_count`: Total number of mip levels to fill (including level 0).
- `format`: Texture format; the render pipeline is cached per format.
- `loc`: Caller location for validation diagnostics.

Returns:

- `true` when every mip level was generated (or when there is nothing to do).
*/
generate :: proc(
    gen: ^Generator,
    texture: gpu.Texture,
    width, height: u32,
    mip_level_count: u32,
    format: gpu.Texture_Format,
    loc := #caller_location,
) -> bool {
    if gen == nil || gen.device == nil || gen.queue == {} {
        return false
    }
    if texture == {} || mip_level_count <= 1 || width == 0 || height == 0 {
        return true
    }
    pipeline := pipeline_for_format(gen, format, loc)
    if pipeline == {} {
        return false
    }

    for level in 1 ..< mip_level_count {
        // Each view selects one mip level; the source is sampled, the
        // destination is the render target.
        source_view := gpu.texture_create_view(
            texture,
            {
                label = "Mipmap generator - source mip view",
                format = format,
                dimension = .D2,
                usage = {.Texture_Binding},
                base_mip_level = level - 1,
                mip_level_count = 1,
                base_array_layer = 0,
                array_layer_count = 1,
                aspect = .All,
            },
            loc,
        )
        destination_view := gpu.texture_create_view(
            texture,
            {
                label = "Mipmap generator - destination mip view",
                format = format,
                dimension = .D2,
                usage = {.Render_Attachment},
                base_mip_level = level,
                mip_level_count = 1,
                base_array_layer = 0,
                array_layer_count = 1,
                aspect = .All,
            },
            loc,
        )
        if source_view == {} || destination_view == {} {
            if source_view != {} do gpu.texture_view_release(source_view, loc)
            if destination_view != {} do gpu.texture_view_release(destination_view, loc)
            return false
        }

        bind_group := gpu.device_create_bind_group(
            gen.device,
            {
                label = "Mipmap generator - source bind group",
                layout = gen.bind_group_layout,
                entries = {
                    {binding = 0, resource = gen.sampler},
                    {binding = 1, resource = source_view},
                },
            },
            loc,
        )
        if bind_group == {} {
            gpu.texture_view_release(source_view, loc)
            gpu.texture_view_release(destination_view, loc)
            return false
        }

        encoder := gpu.device_create_command_encoder(gen.device, {}, loc)
        defer gpu.command_encoder_release(encoder, loc)

        colors: [1]gpu.Render_Pass_Color_Attachment
        colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
        colors[0].view = destination_view
        colors[0].ops = {
            load = .Clear,
            store = .Store,
            clear_value = gpu.COLOR_BLACK,
        }
        pass := gpu.command_encoder_begin_render_pass(
            encoder,
            {
                label = "Mipmap generator - render pass",
                color_attachments = colors[:],
            },
            loc,
        )
        gpu.render_pass_set_pipeline(pass, pipeline, loc)
        gpu.render_pass_set_bind_group(pass, 0, bind_group, {}, loc)
        gpu.render_pass_draw(pass, 3, 1, 0, 0, loc)
        gpu.render_pass_end(pass, loc)

        command_buffer := gpu.command_encoder_finish(encoder, {}, loc)
        if command_buffer == {} {
            gpu.render_pass_release(pass, loc)
            gpu.bind_group_release(bind_group, loc)
            gpu.texture_view_release(source_view, loc)
            gpu.texture_view_release(destination_view, loc)
            return false
        }
        gpu.queue_submit(gen.queue, {command_buffer}, loc)
        gpu.command_buffer_release(command_buffer, loc)
        gpu.render_pass_release(pass, loc)
        gpu.bind_group_release(bind_group, loc)
        gpu.texture_view_release(source_view, loc)
        gpu.texture_view_release(destination_view, loc)
    }
    return true
}

/*
One-shot helper that creates a temporary `Generator`, generates the mip chain
and releases the generator before returning.

Takes the device and queue explicitly so helper packages such as `ktx_app` can
use it without depending on the framework application package.
*/
generate_mipmaps :: proc(
    device: gpu.Device,
    queue: gpu.Queue,
    texture: gpu.Texture,
    width, height: u32,
    mip_level_count: u32,
    format: gpu.Texture_Format,
    allocator := context.allocator,
    loc := #caller_location,
) -> bool {
    if texture == {} || mip_level_count <= 1 || width == 0 || height == 0 {
        return true
    }
    gen: Generator
    if !generator_init(&gen, device, queue, allocator, loc) {
        return false
    }
    defer generator_uninit(&gen, loc)
    return generate(&gen, texture, width, height, mip_level_count, format, loc)
}
