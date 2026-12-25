#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"
import gl "lib/gl"

Gles_Vertex_Buffer_Desc :: struct {
    step:   Vertex_Step_Mode,
    stride: u32,
}

Gles_Attribute_Desc :: struct {
    location:     u32,
    offset:       u32,
    buffer_index: u32,
    format_desc:  Gles_Vertex_Format_Desc,
}

Gles_Render_Pipeline_Impl :: struct {
    using base:                _Render_Pipeline_Impl,
    handle:                    Gles_Render_Pipeline_Handle,
    label:                     string,
    program:                   gl.Program,
    layout_impl:               ^Gles_Pipeline_Layout_Impl,
    layout_empty:              bool,
    multiview_mask:            u32,
    vertex_buffers:            []Gles_Vertex_Buffer_Desc,
    vertex_attributes:         []Gles_Attribute_Desc,
    color_targets:             []Gles_Color_Target_Desc,
    depth:                     Maybe(Gles_Depth_State_Desc),
    stencil:                   Maybe(Gles_Stencil_State_Desc),
    depth_bias:                Depth_Bias_State,
    primitive:                 Gles_Primitive_State_Desc,
    topology_gl:               u32,
    has_depth:                 bool,
    has_stencil:               bool,
    alpha_to_coverage_enabled: bool,
    sampler_map:               [GLES_MAX_TEXTURE_SLOTS]i32,
}

@(require_results)
gles_render_pipeline_get_impl :: #force_inline proc "contextless" (
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^Gles_Render_Pipeline_Impl {
    device_impl := gles_device_get_impl(pipeline.device, loc)
    return get_handle_impl(&device_impl.render_pipelines, pipeline.handle, loc)
}

@(require_results)
gles_render_pipeline_get_internal_impl :: #force_inline proc "contextless" (
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^_Render_Pipeline_Impl {
    return &gles_render_pipeline_get_impl(pipeline, loc).base
}

@(require_results)
gles_layout_find_entry :: proc(
    layout_impl: ^Gles_Pipeline_Layout_Impl,
    group, binding: u32,
) -> (
    Gles_Layout_Entry_Info,
    bool,
) {
    if layout_impl == nil || int(group) >= len(layout_impl.group_infos) {
        return {}, false
    }
    for entry in layout_impl.group_infos[group].entries {
        if entry.binding == binding {
            return entry, true
        }
    }
    return {}, false
}

@(private = "file")
gles_layout_has_entries :: proc(layout_impl: ^Gles_Pipeline_Layout_Impl) -> bool {
    if layout_impl == nil {
        return false
    }
    for info in layout_impl.group_infos {
        if len(info.entries) > 0 {
            return true
        }
    }
    return false
}

@(private = "file")
gles_stage_in_visibility :: proc(visibility: Shader_Stages, stage: Shader_Stage) -> bool {
    return stage in visibility
}

@(private = "file")
gles_validate_module_bindings_layout :: proc(
    device: Device,
    layout_impl: ^Gles_Pipeline_Layout_Impl,
    bindings: ^Gles_Shader_Bindings,
    stage: Shader_Stage,
    layout_empty: bool,
    loc := #caller_location,
) -> bool {
    if !bindings.has_metadata {
        if !layout_empty && gles_layout_has_entries(layout_impl) {
            gpu_report_validation_error(
                device,
                "shader module uses resources but has no GLSL ES binding sidecar",
                loc,
            )
            return false
        }
        return true
    }
    valid := true
    for block in bindings.blocks {
        entry, found := gles_layout_find_entry(layout_impl, block.group, block.binding)
        if !found || entry.kind != .Uniform_Buffer {
            gpu_report_validation_error(
                device,
                "shader uniform block is not declared as a uniform buffer in the pipeline layout",
                loc,
            )
            valid = false
            continue
        }
        if !gles_stage_in_visibility(entry.visibility, stage) {
            gpu_report_validation_error(
                device,
                "shader uniform block is not visible from this shader stage in the pipeline layout",
                loc,
            )
            valid = false
        }
    }
    for sampler in bindings.samplers {
        tex_entry, found := gles_layout_find_entry(
            layout_impl,
            sampler.texture_group,
            sampler.texture_binding,
        )
        if !found || tex_entry.kind != .Texture {
            gpu_report_validation_error(
                device,
                "shader sampled texture is not declared as a texture binding in the pipeline layout",
                loc,
            )
            valid = false
            continue
        }
        if !gles_stage_in_visibility(tex_entry.visibility, stage) {
            gpu_report_validation_error(
                device,
                "shader sampled texture is not visible from this shader stage in the pipeline layout",
                loc,
            )
            valid = false
        }
        if sampler.has_sampler {
            sampler_entry, sampler_found := gles_layout_find_entry(
                layout_impl,
                sampler.sampler_group,
                sampler.sampler_binding,
            )
            if !sampler_found || sampler_entry.kind != .Sampler {
                gpu_report_validation_error(
                    device,
                    "shader sampler is not declared as a sampler binding in the pipeline layout",
                    loc,
                )
                valid = false
                continue
            }
            if !gles_stage_in_visibility(sampler_entry.visibility, stage) {
                gpu_report_validation_error(
                    device,
                    "shader sampler is not visible from this shader stage in the pipeline layout",
                    loc,
                )
                valid = false
            }
        }
    }
    return valid
}

@(private = "file")
gles_link_render_program :: proc(
    device: Device,
    device_impl: ^Gles_Device_Impl,
    descriptor: Render_Pipeline_Descriptor,
    layout_impl: ^Gles_Pipeline_Layout_Impl,
    layout_empty: bool,
    loc := #caller_location,
) -> (
    program: gl.Program,
    sampler_map: [GLES_MAX_TEXTURE_SLOTS]i32,
    ok: bool,
) {
    for i in 0 ..< len(sampler_map) {
        sampler_map[i] = -1
    }

    multiview_views := gles_popcount_u32(descriptor.multiview_mask)
    vertex_module, vertex_ok := gles_lookup_shader_module(device, descriptor.vertex.module, loc)
    if !vertex_ok {
        return
    }
    if !gles_shader_module_has_stage(vertex_module, .Vertex) {
        gpu_report_validation_error(
            device,
            "render pipeline vertex module is not a vertex shader",
            loc,
        )
        return
    }
    vertex_variant := gles_shader_module_find_variant(
        vertex_module,
        .Vertex,
        descriptor.vertex.entry_point,
    )
    if vertex_variant == nil {
        gpu_report_validation_error(
            device,
            "render pipeline vertex entry point does not match the shader metadata",
            loc,
        )
        return
    }
    if !gles_validate_module_bindings_layout(
        device,
        layout_impl,
        &vertex_variant.bindings,
        .Vertex,
        layout_empty,
        loc,
    ) {
        return
    }

    fragment_module: ^Gles_Shader_Module_Impl
    fragment_variant: ^Gles_Shader_Variant
    if frag := descriptor.fragment; frag != nil {
        fragment_module, ok = gles_lookup_shader_module(device, frag.module, loc)
        if !ok {
            return
        }
        if !gles_shader_module_has_stage(fragment_module, .Fragment) {
            gpu_report_validation_error(
                device,
                "render pipeline fragment module is not a fragment shader",
                loc,
            )
            return
        }
        fragment_variant = gles_shader_module_find_variant(
            fragment_module,
            .Fragment,
            frag.entry_point,
        )
        if fragment_variant == nil {
            gpu_report_validation_error(
                device,
                "render pipeline fragment entry point does not match the shader metadata",
                loc,
            )
            return
        }
        if !gles_validate_module_bindings_layout(
            device,
            layout_impl,
            &fragment_variant.bindings,
            .Fragment,
            layout_empty,
            loc,
        ) {
            return
        }
    }

    program = gl.create_program()
    if program == 0 {
        gpu_report_validation_error(device, "failed to create GL program", loc)
        return
    }
    ok = false
    dummy_shader: gl.Shader
    defer if !ok {
        if program != 0 {
            gl.delete_program(program)
            program = 0
        }
    }

    vertex_shader := vertex_variant.shader
    temp_vertex_shader: gl.Shader
    if multiview_views > 1 {
        temp_vertex_shader = gles_compile_multiview_vertex_shader(
            device,
            vertex_variant.source,
            multiview_views,
            loc,
        )
        if temp_vertex_shader == 0 {
            return
        }
        vertex_shader = temp_vertex_shader
    }
    defer if temp_vertex_shader != 0 {
        gl.delete_shader(temp_vertex_shader)
    }
    gl.attach_shader(program, vertex_shader)
    if fragment_variant != nil {
        gl.attach_shader(program, fragment_variant.shader)
    } else {
        dummy_shader = gl.create_shader(gl.FRAGMENT_SHADER)
        if dummy_shader == 0 {
            gpu_report_validation_error(device, "failed to create dummy fragment shader", loc)
            return
        }
        dummy_source := "#version 300 es\nprecision mediump float;\nvoid main() {}\n"
        gl.shader_source(dummy_shader, dummy_source)
        gl.compile_shader(dummy_shader)
        if !gl.get_shader_compile_status(dummy_shader) {
            buf: [2048]u8
            msg := gl.get_shader_info_log(dummy_shader, buf[:])
            gpu_report_validation_error(device, strings.clone(msg, context.temp_allocator), loc)
            gl.delete_shader(dummy_shader)
            return
        }
        gl.attach_shader(program, dummy_shader)
    }

    gl.link_program(program)
    if dummy_shader != 0 {
        gl.detach_shader(program, dummy_shader)
        gl.delete_shader(dummy_shader)
    }
    if !gl.get_program_link_status(program) {
        buf: [4096]u8
        msg := gl.get_program_info_log(program, buf[:])
        gpu_report_validation_error(
            device,
            strings_clone_temp(msg, "GLES: program link failed"),
            loc,
        )
        return
    }

    // Bind uniform blocks to their linearized slots and samplers to texture
    // units. The program must be current for uniform location updates.
    gl.use_program(program)

    apply_bindings :: proc(
        bindings: ^Gles_Shader_Bindings,
        layout_impl: ^Gles_Pipeline_Layout_Impl,
        program: gl.Program,
        sampler_map: ^[GLES_MAX_TEXTURE_SLOTS]i32,
        device: Device,
        loc := #caller_location,
    ) -> bool {
        if !bindings.has_metadata {
            return true
        }
        valid := true
        for block in bindings.blocks {
            entry, found := gles_layout_find_entry(layout_impl, block.group, block.binding)
            if !found || entry.kind != .Uniform_Buffer {
                continue
            }
            block_index := gl.get_uniform_block_index(program, block.glsl_name)
            if block_index != 0xFFFF_FFFF {
                gl.uniform_block_binding(program, block_index, entry.slot)
            }
        }
        for sampler in bindings.samplers {
            tex_entry, tex_found := gles_layout_find_entry(
                layout_impl,
                sampler.texture_group,
                sampler.texture_binding,
            )
            if !tex_found || tex_entry.kind != .Texture {
                valid = false
                continue
            }
            unit := tex_entry.slot
            if unit >= GLES_MAX_TEXTURE_SLOTS {
                valid = false
                continue
            }
            sampler_slot := i32(-1)
            if sampler.has_sampler {
                sampler_entry, s_found := gles_layout_find_entry(
                    layout_impl,
                    sampler.sampler_group,
                    sampler.sampler_binding,
                )
                if !s_found || sampler_entry.kind != .Sampler {
                    valid = false
                    continue
                }
                sampler_slot = i32(sampler_entry.slot)
            }
            if sampler_map[unit] != -1 && sampler_map[unit] != sampler_slot {
                gpu_report_validation_error(
                    device,
                    "texture unit is paired with conflicting sampler bindings in the shaders",
                    loc,
                )
                valid = false
                continue
            }
            sampler_map[unit] = sampler_slot
            location := gl.get_uniform_location(program, sampler.glsl_name)
            if location >= 0 {
                gl.uniform_1_i32(location, i32(unit))
            }
        }
        return valid
    }

    valid := apply_bindings(
        &vertex_variant.bindings,
        layout_impl,
        program,
        &sampler_map,
        device,
        loc,
    )
    if valid && fragment_variant != nil {
        valid = apply_bindings(
            &fragment_variant.bindings,
            layout_impl,
            program,
            &sampler_map,
            device,
            loc,
        )
    }
    gl.use_program(0)
    if !valid {
        return
    }
    ok = true
    return
}

@(private = "file")
strings_clone_temp :: proc(msg, fallback: string) -> string {
    if strings.trim_space(msg) == "" {
        return fallback
    }
    return msg
}

@(require_results)
gles_create_render_pipeline :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    loc := #caller_location,
) -> Render_Pipeline {
    device_impl := gles_device_get_impl(device, loc)

    if !_validate_render_pipeline_descriptor(device, descriptor, loc) {
        return {}
    }

    sample_count := descriptor.multisample.count
    if sample_count == 0 {
        sample_count = 1
    }
    if sample_count > 1 && sample_count > device_impl.caps.max_samples {
        gpu_report_validation_error(
            device,
            "render pipeline sample count exceeds GL_MAX_SAMPLES on the WebGL2 backend",
            loc,
        )
        return {}
    }
    if descriptor.primitive.polygon_mode != .Fill {
        gpu_report_validation_error(
            device,
            "polygon mode other than Fill is not supported by the WebGL2 backend",
            loc,
        )
        return {}
    }
    multiview_mask := descriptor.multiview_mask
    if multiview_mask != 0 {
        if !device_has_feature(device, .Multiview) {
            gpu_report_validation_error(
                device,
                "multiview pipelines require the [Multiview] feature",
                loc,
            )
            return {}
        }
        if (multiview_mask & (multiview_mask + 1)) != 0 {
            gpu_report_validation_error(
                device,
                "sparse multiview masks are not supported by the WebGL2 backend",
                loc,
            )
            return {}
        }
        multiview_views := gles_popcount_u32(multiview_mask)
        if multiview_views < 2 {
            gpu_report_validation_error(
                device,
                "multiview pipelines require at least two views",
                loc,
            )
            return {}
        }
        if multiview_views > device_impl.caps.max_multiview_views {
            gpu_report_validation_error(
                device,
                "multiview pipeline view count exceeds MAX_VIEWS_OVR on the WebGL2 backend",
                loc,
            )
            return {}
        }
        if multiview_views > device_impl.limits.max_multiview_view_count {
            gpu_report_validation_error(
                device,
                "multiview pipeline view count exceeds max_multiview_view_count",
                loc,
            )
            return {}
        }
    }

    layout_empty := descriptor.layout == {}
    var_layout_impl: ^Gles_Pipeline_Layout_Impl
    if !layout_empty {
        layout_impl, layout_ok := gles_lookup_pipeline_layout(device, descriptor.layout, loc)
        if !layout_ok {
            return {}
        }
        var_layout_impl = layout_impl
    }

    program, sampler_map, link_ok := gles_link_render_program(
        device,
        device_impl,
        descriptor,
        var_layout_impl,
        layout_empty,
        loc,
    )
    if !link_ok {
        return {}
    }

    vertex_buffers := make(
        []Gles_Vertex_Buffer_Desc,
        len(descriptor.vertex.buffers),
        device_impl.allocator,
    )
    vertex_attributes := make([dynamic]Gles_Attribute_Desc, 0, 16, device_impl.allocator)
    cleanup_build :: proc(
        device_impl: ^Gles_Device_Impl,
        program: gl.Program,
        vertex_buffers: []Gles_Vertex_Buffer_Desc,
        vertex_attributes: ^[dynamic]Gles_Attribute_Desc,
        color_targets: []Gles_Color_Target_Desc,
    ) {
        if program != 0 {
            gl.delete_program(program)
        }
        if vertex_buffers != nil {
            delete(vertex_buffers, device_impl.allocator)
        }
        if vertex_attributes != nil {
            delete(vertex_attributes^)
        }
        if color_targets != nil {
            delete(color_targets, device_impl.allocator)
        }
    }
    build_ok := true

    for vb, slot in descriptor.vertex.buffers {
        if slot >= GLES_MAX_VERTEX_BUFFERS {
            gpu_report_validation_error(
                device,
                "vertex buffer slot exceeds the WebGL2 backend limit",
                loc,
            )
            build_ok = false
            break
        }
        vertex_buffers[slot] = Gles_Vertex_Buffer_Desc {
            step   = vb.step_mode,
            stride = u32(vb.array_stride),
        }
        for attribute in vb.attributes {
            fmt_desc, fmt_ok := gles_vertex_format_desc(attribute.format, loc)
            if !fmt_ok {
                gpu_report_validation_error(
                    device,
                    "vertex attribute format is not supported by the WebGL2 backend",
                    loc,
                )
                build_ok = false
                break
            }
            append(&vertex_attributes, Gles_Attribute_Desc {
                location     = attribute.shader_location,
                offset       = u32(attribute.offset),
                buffer_index = u32(slot),
                format_desc  = fmt_desc,
            })
        }
        if !build_ok {
            break
        }
    }

    color_targets := make([]Gles_Color_Target_Desc, 0, device_impl.allocator)
    if fragment := descriptor.fragment; fragment != nil {
        color_targets = make(
            []Gles_Color_Target_Desc,
            len(fragment.targets),
            device_impl.allocator,
        )
        for target, i in fragment.targets {
            blend: Maybe(Gles_Blend_Desc)
            if target.blend != nil {
                blend = gles_conv_to_blend_desc(target.blend^)
            }
            color_targets[i] = Gles_Color_Target_Desc {
                mask  = target.write_mask,
                blend = blend,
            }
        }
    }
    if !build_ok {
        cleanup_build(device_impl, program, vertex_buffers, &vertex_attributes, color_targets)
        return {}
    }

    depth_state: Maybe(Gles_Depth_State_Desc)
    stencil_state: Maybe(Gles_Stencil_State_Desc)
    has_depth := false
    has_stencil := false
    depth_bias: Depth_Bias_State
    depth_format := Texture_Format.Undefined
    if ds := descriptor.depth_stencil; ds != nil {
        aspects := texture_format_aspects_from(ds.format)
        has_depth = .Depth in aspects
        has_stencil = .Stencil in aspects
        depth_format = ds.format
        if has_depth {
            depth_state = Gles_Depth_State_Desc {
                func = gles_conv_to_compare_func(ds.depth_compare),
                mask = ds.depth_write_enabled,
            }
            depth_bias = ds.bias
        }
        if has_stencil {
            stencil_state = gles_conv_to_stencil_state(ds.stencil)
        }
    }

    impl, handle := add_impl(&device_impl.render_pipelines, Gles_Render_Pipeline_Impl {
        base = _Render_Pipeline_Impl {
            device             = device,
            layout             = descriptor.layout,
            is_empty_layout    = layout_empty,
            has_depth_stencil  = descriptor.depth_stencil != nil,
            depth_format       = depth_format,
            sample_count       = sample_count,
            topology           = descriptor.primitive.topology,
            strip_index_format = descriptor.primitive.strip_index_format,
        },
        handle = {},
        program = program,
        layout_impl = var_layout_impl,
        layout_empty = layout_empty,
        multiview_mask = multiview_mask,
        vertex_buffers = vertex_buffers,
        vertex_attributes = vertex_attributes[:],
        color_targets = color_targets,
        depth = depth_state,
        stencil = stencil_state,
        depth_bias = depth_bias,
        primitive = gles_conv_to_primitive_state(descriptor.primitive),
        topology_gl = gles_conv_to_primitive_topology(descriptor.primitive.topology),
        has_depth = has_depth,
        has_stencil = has_stencil,
        alpha_to_coverage_enabled = descriptor.multisample.alpha_to_coverage_enabled,
        sampler_map = sampler_map,
    })
    if impl == nil {
        cleanup_build(device_impl, program, vertex_buffers, &vertex_attributes, color_targets)
        return {}
    }
    impl.handle = handle
    // Fill shared base target/vertex metadata used by render pass validation.
    if fragment := descriptor.fragment; fragment != nil {
        impl.color_count = u32(len(fragment.targets))
        for target, i in fragment.targets {
            impl.color_formats[i] = target.format
        }
    }
    for vb, slot in descriptor.vertex.buffers {
        if len(vb.attributes) == 0 {
            continue
        }
        impl.vertex_mask |= 1 << u32(slot)
        impl.vertex_stride[slot] = vb.array_stride
        impl.vertex_step[slot] = vb.step_mode
        last: u64
        for attr in vb.attributes {
            attr_end := attr.offset + u64(vertex_format_size(attr.format))
            last = max(last, attr_end)
        }
        impl.vertex_last[slot] = last
    }
    if !layout_empty {
        gles_pipeline_layout_add_ref(descriptor.layout, loc)
    }
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Render_Pipeline, device, handle)
}

gles_create_render_pipeline_async :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    callback_info: Create_Render_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    pipeline := gles_create_render_pipeline(device, descriptor, loc)
    if callback_info.callback != nil {
        status := pipeline == {} ? Create_Pipeline_Async_Status.Validation_Error : .Success
        callback_info.callback(
            status,
            pipeline,
            "",
            callback_info.userdata1,
            callback_info.userdata2,
        )
    } else if pipeline != {} {
        gles_render_pipeline_release(pipeline, loc)
    }
    return {}
}

gles_render_pipeline_get_bind_group_layout :: proc(
    render_pipeline: Render_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := gles_render_pipeline_get_impl(render_pipeline, loc)
    if impl.layout_empty || impl.layout_impl == nil {
        return {}
    }
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    if group_index >= impl.layout_impl.bind_group_layout_count {
        return {}
    }
    return impl.layout_impl.bind_group_layouts[group_index]
}

gles_render_pipeline_get_label :: proc(
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> string {
    return gles_render_pipeline_get_impl(pipeline, loc).label
}

gles_render_pipeline_set_label :: proc(
    pipeline: Render_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := gles_render_pipeline_get_impl(pipeline, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_render_pipeline_add_ref :: proc(pipeline: Render_Pipeline, loc := #caller_location) {
    impl := gles_render_pipeline_get_impl(pipeline, loc)
    add_ref(impl, loc)
}

gles_render_pipeline_release :: proc(pipeline: Render_Pipeline, loc := #caller_location) {
    if pipeline == {} {
        return
    }
    device_impl := gles_device_get_impl(pipeline.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.render_pipelines,
        unpack_handle(Gles_Render_Pipeline_Handle, pipeline.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        if impl.program != 0 {
            gl.delete_program(impl.program)
        }
        if !impl.layout_empty {
            gles_pipeline_layout_release(impl.base.layout, loc)
        }
        if impl.vertex_buffers != nil {
            delete(impl.vertex_buffers, device_impl.allocator)
        }
        if impl.vertex_attributes != nil {
            delete(impl.vertex_attributes, device_impl.allocator)
        }
        if impl.color_targets != nil {
            delete(impl.color_targets, device_impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.render_pipelines, impl.handle)
    }
}

// -----------------------------------------------------------------------------
// Compute pipeline (unsupported by WebGL2)
// -----------------------------------------------------------------------------

gles_create_compute_pipeline :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    loc := #caller_location,
) -> Compute_Pipeline {
    gpu_report_validation_error(
        device,
        "compute pipelines are not supported by the WebGL2 backend",
        loc,
    )
    return {}
}

gles_create_compute_pipeline_async :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    gpu_report_validation_error(
        device,
        "compute pipelines are not supported by the WebGL2 backend",
        loc,
    )
    if callback_info.callback != nil {
        callback_info.callback(
            .Validation_Error,
            {},
            "compute pipelines are not supported by the WebGL2 backend",
            callback_info.userdata1,
            callback_info.userdata2,
        )
    }
    return {}
}

gles_compute_pipeline_get_bind_group_layout :: proc(
    compute_pipeline: Compute_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    return {}
}

gles_compute_pipeline_get_label         :: proc(
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> string {return ""}
gles_compute_pipeline_set_label         :: proc(
    pipeline: Compute_Pipeline,
    label: string,
    loc := #caller_location,
) {}
gles_compute_pipeline_add_ref           :: proc(
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {}
gles_compute_pipeline_release           :: proc(
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {}
gles_compute_pipeline_get_internal_impl :: proc "contextless" (
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^_Compute_Pipeline_Impl {
    return nil
}
