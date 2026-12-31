#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"
import gl "lib/gl"

/*
GLES/desktop-GL compute pipeline implementation.

A compute pipeline links one compute shader variant into a GL program, validates
the variant's binding metadata against the optional pipeline layout and applies
uniform-block and sampler bindings once. Compute pipelines require GL 4.3+ or
ES 3.1+ and are rejected on WebGL2/ES 3.0 contexts.
*/

/*
State for one GLES compute pipeline.
*/
GL_Compute_Pipeline_Impl :: struct {
    // Shared pipeline fields: device, layout and empty-layout flag.
    using base:       _Compute_Pipeline_Impl,
    // Key of this pipeline in the device compute-pipeline table.
    handle:           GL_Compute_Pipeline_Handle,
    // Owned debug label text.
    label:            string,
    // Linked GL program object, deleted when the pipeline is freed.
    program:          gl.Program,
    // Retained shader module owning the compiled compute variant.
    module:           Shader_Module,
    // Resolved pipeline layout, or `nil` for the empty layout.
    layout_impl:      ^GL_Pipeline_Layout_Impl,
    // Sampler slot paired with each texture unit, `-1` when unpaired.
    sampler_map:      [GL_MAX_TEXTURE_SLOTS]i32,
    // Texture binding feeding each texture unit.
    texture_sources:  [GL_MAX_TEXTURE_SLOTS]GL_Texture_Unit_Source,
    // Resolved immediate-data uniform locations of the linked program.
    immediate_descs:  []GL_Immediate_Desc,
}

/*
Resolves a compute pipeline handle to its GLES implementation.

Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_compute_pipeline_get_impl :: #force_inline proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^GL_Compute_Pipeline_Impl {
    device_impl := gl_device_get_impl(compute_pipeline.device, loc)
    return get_handle_impl(&device_impl.compute_pipelines, compute_pipeline.handle, loc)
}

/*
Returns the shared `_Compute_Pipeline_Impl` portion of a compute pipeline.
*/
@(require_results)
gl_compute_pipeline_get_internal_impl :: proc "contextless" (
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^_Compute_Pipeline_Impl {
    return &gl_compute_pipeline_get_impl(compute_pipeline, loc).base
}

/*
Looks up a compute pipeline without panicking and verifies device ownership.

Inputs:

- `device`: Device that must own the pipeline.
- `pipeline`: Public handle to probe.
- `loc`: Caller location.

Returns:

- The implementation pointer and `true`, or `nil` and `false` after reporting
  a validation error.
*/
@(require_results)
gl_lookup_compute_pipeline :: proc(
    device: Device,
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> (
    ^GL_Compute_Pipeline_Impl,
    bool,
) {
    if pipeline == {} {
        gpu_report_validation_error(device, "compute pipeline is not live", loc)
        return nil, false
    }
    owner := gl_device_get_impl(pipeline.device, loc)
    impl := dhm_get_if_valid(
        &owner.compute_pipelines,
        unpack_handle(GL_Compute_Pipeline_Handle, pipeline.handle),
    )
    if impl == nil {
        gpu_report_validation_error(device, "compute pipeline is not live", loc)
        return nil, false
    }
    if impl.device != device {
        gpu_report_validation_error(device, "compute pipeline belongs to another device", loc)
        return nil, false
    }
    return impl, true
}

/*
Applies a compute variant's binding metadata to a linked program.

Inputs:

- `device`: Device used to report validation errors.
- `bindings`: Structured binding metadata of the compute variant.
- `layout_impl`: Resolved pipeline layout, or `nil` for the empty layout.
- `program`: Linked GL program whose bindings are patched.
- `link_state`: Output texture-unit, sampler and texture-source assignments.

Returns:

- `true` when every declared sampler resolves consistently.
*/
@(private = "file")
gl_compute_apply_bindings :: proc(
    device: Device,
    bindings: ^GL_Shader_Bindings,
    layout_impl: ^GL_Pipeline_Layout_Impl,
    program: gl.Program,
    link_state: ^GL_Sampler_Link_State,
    loc := #caller_location,
) -> bool {
    if !bindings.has_metadata {
        return true
    }
    valid := true
    for block in bindings.blocks {
        entry, found := gl_layout_find_entry(layout_impl, block.group, block.binding)
        if !found || entry.kind != .Uniform_Buffer {
            continue
        }
        block_index := gl.get_uniform_block_index(program, block.glsl_name)
        if block_index != 0xFFFF_FFFF {
            gl.uniform_block_binding(program, block_index, entry.slot)
        }
    }
    for ssbo in bindings.ssbos {
        entry, found := gl_layout_find_entry(layout_impl, ssbo.group, ssbo.binding)
        if !found || entry.kind != .Storage_Buffer {
            continue
        }
        block_index := gl.get_shader_storage_block_index(program, ssbo.glsl_name)
        if block_index != 0xFFFF_FFFF {
            gl.shader_storage_block_binding(program, block_index, entry.slot)
        }
    }
    for image in bindings.images {
        entry, found := gl_layout_find_entry(layout_impl, image.group, image.binding)
        if !found || entry.kind != .Storage_Texture {
            continue
        }
        location := gl.get_uniform_location(program, image.glsl_name)
        if location >= 0 {
            gl.uniform_1_i32(location, i32(entry.slot))
        }
    }
    for sampler in bindings.samplers {
        tex_entry, tex_found := gl_layout_find_entry(
            layout_impl,
            sampler.texture_group,
            sampler.texture_binding,
        )
        if !tex_found || tex_entry.kind != .Texture {
            valid = false
            continue
        }
        sampler_slot := i32(-1)
        if sampler.has_sampler {
            sampler_entry, s_found := gl_layout_find_entry(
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
        unit, unit_ok := gl_sampler_link_assign_unit(
            link_state,
            sampler.texture_group,
            sampler.texture_binding,
            tex_entry.slot,
            sampler_slot,
        )
        if !unit_ok {
            gpu_report_validation_error(
                device,
                "shader samples a texture with too many distinct samplers",
                loc,
            )
            valid = false
            continue
        }
        location := gl.get_uniform_location(program, sampler.glsl_name)
        if location >= 0 {
            gl.uniform_1_i32(location, i32(unit))
        }
    }
    return valid
}

/*
Creates a GLES compute pipeline.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Pipeline descriptor with module, layout, entry point and label.
- `loc`: Caller location.

Returns:

- A new `Compute_Pipeline` handle, or `{}` on validation or link failure.
*/
gl_create_compute_pipeline :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    loc := #caller_location,
) -> Compute_Pipeline {
    device_impl := gl_device_get_impl(device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)

    if !gl_caps_supports_compute(&device_impl.caps) {
        gpu_report_validation_error(
            device,
            "compute shaders are not supported by this GL context",
            loc,
        )
        return {}
    }

    // Resolve the optional explicit layout first.
    layout_handle := descriptor.layout
    layout_empty := descriptor.layout == {}
    layout_impl: ^GL_Pipeline_Layout_Impl
    if !layout_empty {
        resolved, ok := gl_lookup_pipeline_layout(device, descriptor.layout, loc)
        if !ok {
            return {}
        }
        layout_impl = resolved
    }

    // Resolve the module and its compute entry point.
    module_impl, module_ok := gl_lookup_shader_module(device, descriptor.module, loc)
    if !module_ok {
        return {}
    }
    if !gl_shader_module_has_stage(module_impl, .Compute) {
        gpu_report_validation_error(device, "shader module is not a compute shader", loc)
        return {}
    }
    variant := gl_shader_module_find_variant(module_impl, .Compute, descriptor.entry_point)
    if variant == nil {
        gpu_report_validation_error(
            device,
            "compute pipeline entry point does not match the shader metadata",
            loc,
        )
        return {}
    }
    if !gl_shader_module_validate_pipeline_constants(
        device,
        module_impl,
        variant,
        descriptor.compilation_options.constants,
        loc,
    ) {
        return {}
    }
    // Pipeline constants recompile the compute stage with the requested values
    // baked in; the temporary variant's shader is released after linking.
    specialized_variant: GL_Shader_Variant
    defer if specialized_variant.shader != 0 {
        gl_free_shader_variant(&specialized_variant, device_impl.allocator)
    }
    if len(descriptor.compilation_options.constants) > 0 {
        specialized, specialized_ok := gl_shader_module_compile_specialized_variant(
            device,
            device_impl,
            module_impl,
            .Compute,
            descriptor.entry_point,
            descriptor.compilation_options.constants,
            loc,
        )
        if !specialized_ok {
            return {}
        }
        specialized_variant = specialized
        variant = &specialized_variant
    }
    // With no explicit layout, infer one from the specialized shader bindings.
    owns_inferred_layout := false
    if layout_empty {
        inferred_stages := [1]GL_Inferred_Stage_Bindings {
            {bindings = &variant.bindings, stage = .Compute},
        }
        inferred, needed, inferred_ok := gl_infer_pipeline_layout(
            device,
            inferred_stages[:],
            descriptor.label,
            loc,
        )
        if !inferred_ok {
            return {}
        }
        if needed {
            layout_handle = inferred
            layout_empty = false
            layout_impl = gl_pipeline_layout_get_impl(inferred, loc)
            owns_inferred_layout = true
        }
    }
    defer if owns_inferred_layout {
        gl_pipeline_layout_release(layout_handle, loc)
    }
    if !gl_validate_module_bindings_layout(
        device,
        layout_impl,
        &variant.bindings,
        .Compute,
        layout_empty,
        loc,
    ) {
        return {}
    }

    // Link the compute program and patch its bindings.
    program := gl.create_program()
    if program == 0 {
        gpu_report_validation_error(device, "failed to create GL program", loc)
        return {}
    }
    ok := false
    defer if !ok {
        if program != 0 {
            gl.delete_program(program)
        }
    }
    gl.attach_shader(program, variant.shader)
    gl.link_program(program)
    if !gl.get_program_link_status(program) {
        buf: [4096]u8
        msg := gl.get_program_info_log(program, buf[:])
        gpu_report_validation_error(
            device,
            strings.trim_space(msg) != "" ? msg : "GLES: compute program link failed",
            loc,
        )
        return {}
    }

    gl.use_program(program)
    link_state: GL_Sampler_Link_State
    gl_sampler_link_state_init(&link_state, layout_impl)
    bindings_ok := gl_compute_apply_bindings(
        device,
        &variant.bindings,
        layout_impl,
        program,
        &link_state,
        loc,
    )
    gl.use_program(0)
    if !bindings_ok {
        return {}
    }
    immediate_builder := make([dynamic]GL_Immediate_Desc, 0, 8, device_impl.allocator)
    gl_pipeline_collect_immediate_descs(program, &variant.bindings, &immediate_builder)
    immediate_descs := immediate_builder[:]

    impl, handle := add_impl(&device_impl.compute_pipelines, GL_Compute_Pipeline_Impl {
        base = _Compute_Pipeline_Impl {
            device = device,
            layout = layout_handle,
            is_empty_layout = layout_empty,
        },
        handle = {},
        program = program,
        module = descriptor.module,
        layout_impl = layout_impl,
        sampler_map = link_state.sampler_map,
        texture_sources = link_state.texture_sources,
        immediate_descs = immediate_descs,
    })
    if impl == nil {
        if immediate_descs != nil {
            delete(immediate_descs, device_impl.allocator)
        }
        return {}
    }
    impl.handle = handle
    if descriptor.layout != {} {
        gl_pipeline_layout_add_ref(descriptor.layout, loc)
    }
    gl_shader_module_add_ref(descriptor.module, loc)
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    owns_inferred_layout = false
    ok = true
    return new_handle(Compute_Pipeline, device, handle)
}

/*
Creates a compute pipeline and reports completion through an optional callback.
*/
gl_create_compute_pipeline_async :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    pipeline := gl_create_compute_pipeline(device, descriptor, loc)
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
        gl_compute_pipeline_release(pipeline, loc)
    }
    return {}
}

/*
Returns the bind-group layout at `group_index` from a compute pipeline's layout.
*/
gl_compute_pipeline_get_bind_group_layout :: proc(
    compute_pipeline: Compute_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := gl_compute_pipeline_get_impl(compute_pipeline, loc)
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    if impl.is_empty_layout || impl.layout_impl == nil {
        return {}
    }
    if group_index >= impl.layout_impl.bind_group_layout_count {
        return {}
    }
    return impl.layout_impl.bind_group_layouts[group_index]
}

/*
Returns the compute pipeline's debug label.
*/
gl_compute_pipeline_get_label :: proc(
    compute_pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> string {
    return gl_compute_pipeline_get_impl(compute_pipeline, loc).label
}

/*
Replaces the compute pipeline's debug label.
*/
gl_compute_pipeline_set_label :: proc(
    compute_pipeline: Compute_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := gl_compute_pipeline_get_impl(compute_pipeline, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the compute pipeline's reference count.
*/
gl_compute_pipeline_add_ref :: proc(compute_pipeline: Compute_Pipeline, loc := #caller_location) {
    impl := gl_compute_pipeline_get_impl(compute_pipeline, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to a GLES compute pipeline.
*/
gl_compute_pipeline_release :: proc(compute_pipeline: Compute_Pipeline, loc := #caller_location) {
    if compute_pipeline == {} {
        return
    }
    device_impl := gl_device_get_impl(compute_pipeline.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.compute_pipelines,
        unpack_handle(GL_Compute_Pipeline_Handle, compute_pipeline.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        if impl.program != 0 {
            inst_impl := gl_instance_get_impl(device_impl.instance, loc)
            gl_platform_context_guard(&inst_impl.gl_context, loc)
            gl.delete_program(impl.program)
            impl.program = 0
        }
        if impl.module != {} {
            gl_shader_module_release(impl.module, loc)
        }
        if !impl.is_empty_layout && impl.layout != {} {
            gl_pipeline_layout_release(impl.layout, loc)
        }
        if impl.immediate_descs != nil {
            delete(impl.immediate_descs, device_impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.compute_pipelines, impl.handle)
    }
}
