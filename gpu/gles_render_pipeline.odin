#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:strings"
import gl "lib/gl"

/*
WebGL2 render-pipeline implementation: GL program linking, layout/shader
binding validation and pipeline lifetime management.

A render pipeline links one vertex variant and an optional fragment variant
into a single GL program, validates both stages' binding metadata against
the pipeline layout, and bakes the texture-unit to sampler-slot map and
uniform-block bindings into the program once. WebGL2 restrictions (sample
count, polygon mode, multiview masks, vertex slots) are enforced here, and
compute pipelines are rejected outright.
*/

/*
GLES vertex-buffer binding state derived from a `Vertex_Buffer_Layout`.

One entry is stored per vertex-buffer slot of a pipeline.
*/
Gles_Vertex_Buffer_Desc :: struct {
    // Vertex step mode (per-vertex or per-instance).
    step:   Vertex_Step_Mode,
    // Byte stride between consecutive elements in the buffer.
    stride: u32,
}

/*
One GLES vertex attribute: the shader input it feeds and where it reads
from.

Attributes are flattened from every vertex buffer of the pipeline
descriptor and replayed with `vertex_attrib_pointer` at draw time.
*/
Gles_Attribute_Desc :: struct {
    // Shader input location the attribute binds to.
    location:     u32,
    // Byte offset of the attribute inside its vertex buffer.
    offset:       u32,
    // Vertex-buffer slot the attribute reads from.
    buffer_index: u32,
    // Native GL type/size/normalization derived from the public format.
    format_desc:  Gles_Vertex_Format_Desc,
}

/*
State for one WebGL2 render pipeline.

Wraps the shared render-pipeline metadata with the linked GL program, the
resolved pipeline layout, the copied vertex/color/depth state used by the
draw path and the texture-unit to sampler-slot map baked into the program.
*/
Gles_Render_Pipeline_Impl :: struct {
    // Shared pipeline metadata: device, layout, refcount and draw-time state.
    using base:                _Render_Pipeline_Impl,
    // Key of this pipeline in the device render-pipeline table.
    handle:                    Gles_Render_Pipeline_Handle,
    // Owned debug label text.
    label:                     string,
    // Linked GL program object, deleted when the pipeline is freed.
    program:                   gl.Program,
    // Resolved pipeline layout, or `nil` for the empty layout.
    layout_impl:               ^Gles_Pipeline_Layout_Impl,
    // Whether the pipeline was created with an empty layout handle.
    layout_empty:              bool,
    // Multiview mask the pipeline was created for.
    multiview_mask:            u32,
    // Per-slot vertex step mode and stride from the descriptor.
    vertex_buffers:            []Gles_Vertex_Buffer_Desc,
    // Flattened attribute descriptors replayed at draw time.
    vertex_attributes:         []Gles_Attribute_Desc,
    // Per-target write mask and optional blend state.
    color_targets:             []Gles_Color_Target_Desc,
    // Depth test state, empty when the format has no depth aspect.
    depth:                     Maybe(Gles_Depth_State_Desc),
    // Stencil state, empty when the format has no stencil aspect.
    stencil:                   Maybe(Gles_Stencil_State_Desc),
    // Polygon depth-bias state copied from the descriptor.
    depth_bias:                Depth_Bias_State,
    // Cull/front-face/polygon state applied before each draw.
    primitive:                 Gles_Primitive_State_Desc,
    // Native GL primitive mode for the pipeline topology.
    topology_gl:               u32,
    // Whether the depth/stencil format has a depth aspect.
    has_depth:                 bool,
    // Whether the depth/stencil format has a stencil aspect.
    has_stencil:               bool,
    // Whether alpha-to-coverage is enabled for this pipeline.
    alpha_to_coverage_enabled: bool,
    // Sampler slot paired with each texture unit, `-1` when unpaired.
    sampler_map:               [GLES_MAX_TEXTURE_SLOTS]i32,
}

/*
Resolves a render-pipeline handle to its WebGL2 implementation.

Inputs:

- `pipeline`: Render-pipeline handle to look up.

Returns:

- Pointer to the live `Gles_Render_Pipeline_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gles_render_pipeline_get_impl :: #force_inline proc "contextless" (
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^Gles_Render_Pipeline_Impl {
    // Resolve through the owning device's render-pipeline table.
    device_impl := gles_device_get_impl(pipeline.device, loc)
    return get_handle_impl(&device_impl.render_pipelines, pipeline.handle, loc)
}

/*
Returns the shared `_Render_Pipeline_Impl` header of a pipeline.

Inputs:

- `pipeline`: Render-pipeline handle to resolve.

Returns:

- Pointer to the shared render-pipeline header.

Note:

- Panics through `gles_render_pipeline_get_impl` when invalid.
*/
@(require_results)
gles_render_pipeline_get_internal_impl :: #force_inline proc "contextless" (
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^_Render_Pipeline_Impl {
    // The shared header is embedded in the WebGL2 implementation.
    return &gles_render_pipeline_get_impl(pipeline, loc).base
}

/*
Finds the pipeline-layout entry for a bind group/binding pair.

Inputs:

- `layout_impl`: Resolved GLES pipeline layout, or `nil` for the empty
  layout.
- `group`: Bind-group index.
- `binding`: Binding index inside that group.

Returns:

- The matching layout entry and `true`, or a zero entry and `false` when
  the layout is empty or the binding is not declared.
*/
@(require_results)
gles_layout_find_entry :: proc(
    layout_impl: ^Gles_Pipeline_Layout_Impl,
    group, binding: u32,
) -> (
    Gles_Layout_Entry_Info,
    bool,
) {
    // Reject the empty layout and out-of-range groups up front.
    if layout_impl == nil || int(group) >= len(layout_impl.group_infos) {
        return {}, false
    }
    // Linear scan over the group's declared entries.
    for entry in layout_impl.group_infos[group].entries {
        if entry.binding == binding {
            return entry, true
        }
    }
    return {}, false
}

/*
Reports whether a pipeline layout declares any binding entry.

Inputs:

- `layout_impl`: Resolved GLES pipeline layout, or `nil`.

Returns:

- `true` when at least one bind group declares an entry.
*/
@(private = "file")
gles_layout_has_entries :: proc(layout_impl: ^Gles_Pipeline_Layout_Impl) -> bool {
    // The empty layout declares no entries to validate against.
    if layout_impl == nil {
        return false
    }
    // Any populated group means the layout expects bindings.
    for info in layout_impl.group_infos {
        if len(info.entries) > 0 {
            return true
        }
    }
    return false
}

/*
Reports whether `stage` is allowed to see a layout entry.

Inputs:

- `visibility`: Shader-stage mask of the bind-group layout entry.
- `stage`: Stage the shader uses the binding from.

Returns:

- `true` when `stage` is set in `visibility`.
*/
@(private = "file")
gles_stage_in_visibility :: proc(visibility: Shader_Stages, stage: Shader_Stage) -> bool {
    // Stage masks are plain bitsets.
    return stage in visibility
}

/*
Validates a shader variant's binding metadata against a pipeline layout.

Inputs:

- `device`: Device used to report validation errors.
- `layout_impl`: Resolved pipeline layout, or `nil` for the empty layout.
- `bindings`: Binding metadata parsed from the variant's sidecar.
- `stage`: Shader stage the variant compiles for.
- `layout_empty`: Whether the pipeline was created without a layout.

Returns:

- `true` when every uniform block, sampled texture and sampler the variant
  declares is present in the layout with the right kind and visibility.

Note:

- Metadata-less modules are accepted only when the layout declares no
  entries, because those modules carry no reflection to check against.
*/
@(private = "file")
gles_validate_module_bindings_layout :: proc(
    device: Device,
    layout_impl: ^Gles_Pipeline_Layout_Impl,
    bindings: ^Gles_Shader_Bindings,
    stage: Shader_Stage,
    layout_empty: bool,
    loc := #caller_location,
) -> bool {
    // Metadata-less modules cannot be checked against a populated layout.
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
    // Uniform blocks must resolve to a visible uniform-buffer entry.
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
    // Sampled textures must resolve to visible texture entries.
    for sampler in bindings.samplers {
        tex_entry, found := gles_layout_find_entry(
            layout_impl,
            sampler.texture_group,
            sampler.texture_binding,
        )
        if !found || tex_entry.kind != .Texture {
            gpu_report_validation_error(
                device,
                "shader sampled texture is not declared as a texture binding " +
                "in the pipeline layout",
                loc,
            )
            valid = false
            continue
        }
        if !gles_stage_in_visibility(tex_entry.visibility, stage) {
            gpu_report_validation_error(
                device,
                "shader sampled texture is not visible from this shader stage " +
                "in the pipeline layout",
                loc,
            )
            valid = false
        }
        // Combined image samplers also need a visible sampler binding.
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
    // Every binding the shader declares matched the layout.
    return valid
}

/*
Links the GL program for a render-pipeline descriptor.

Inputs:

- `device`: Device used to report validation and link errors.
- `device_impl`: Device implementation that owns the shader modules.
- `descriptor`: Render-pipeline descriptor naming the shader stages.
- `layout_impl`: Resolved pipeline layout, or `nil` for the empty layout.
- `layout_empty`: Whether the pipeline was created without a layout.

Returns:

- The linked GL program (`0` on failure), the texture-unit to sampler-slot
  map, and whether linking succeeded.

Note:

- Both stage variants are validated against the layout before any GL
  object is created; a depth-only pipeline gets a dummy fragment shader so
  the program still links, and the program is deleted again when binding
  application fails.
*/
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
    // Start with every texture unit unpaired.
    for i in 0 ..< len(sampler_map) {
        sampler_map[i] = -1
    }

    // Count the views so multiview pipelines can recompile the vertex stage.
    multiview_views := gles_popcount_u32(descriptor.multiview_mask)
    // Resolve and validate the vertex module, its stage and entry point.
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
    // Pick the vertex variant matching the requested entry point.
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
    // The fragment stage is optional (depth-only pipelines).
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

    // Create the program and make sure it is deleted again on failure.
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

    // Multiview needs a vertex shader that declares `num_views`.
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
    // Attach the real stages; depth-only pipelines need a dummy fragment.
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

    // Link, detach the dummy shader and inspect the link status.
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

    // Applies one stage's uniform-block and sampler bindings to `program`.
    apply_bindings :: proc(
        bindings: ^Gles_Shader_Bindings,
        layout_impl: ^Gles_Pipeline_Layout_Impl,
        program: gl.Program,
        sampler_map: ^[GLES_MAX_TEXTURE_SLOTS]i32,
        device: Device,
        loc := #caller_location,
    ) -> bool {
        // No sidecar metadata means there is nothing to bind or check.
        if !bindings.has_metadata {
            return true
        }
        valid := true
        // Bind every uniform block to the slot the layout assigned to it.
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
        // Point each sampler uniform at the texture unit of its texture.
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
            // A unit shared by two stages must agree on the sampler slot.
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

    // Apply both stages so the program's bindings cover the whole pipeline.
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
    // Leave no program bound; the draw paths bind their own.
    gl.use_program(0)
    if !valid {
        return
    }
    ok = true
    return
}

/*
Returns `msg` when it has non-whitespace content, otherwise `fallback`.

Inputs:

- `msg`: GL info-log text, usually backed by a caller-owned buffer.
- `fallback`: Message used when the driver supplied no info log.

Returns:

- A string valid for as long as `msg` is; the text is not copied despite
  the historical name.

Note:

- Callers must keep the info-log buffer alive until the string has been
  reported.
*/
@(private = "file")
strings_clone_temp :: proc(msg, fallback: string) -> string {
    // An empty or blank driver log reports no useful text.
    if strings.trim_space(msg) == "" {
        return fallback
    }
    return msg
}

/*
Creates a WebGL2 render pipeline from a validated descriptor.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Render-pipeline descriptor.

Returns:

- A new `Render_Pipeline` handle, or `{}` when validation, GL linking or
  allocation fails.

Note:

- WebGL2 restrictions enforced here: sample count within `GL_MAX_SAMPLES`,
  `Fill` polygon mode only, contiguous multiview masks of at least two
  views within `MAX_VIEWS_OVR`, and vertex slots within
  `GLES_MAX_VERTEX_BUFFERS`.
*/
@(require_results)
gles_create_render_pipeline :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    loc := #caller_location,
) -> Render_Pipeline {
    device_impl := gles_device_get_impl(device, loc)

    // Validate the sample count against `GL_MAX_SAMPLES`.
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
    // Wireframe and point polygon modes need features WebGL2 lacks.
    if descriptor.primitive.polygon_mode != .Fill {
        gpu_report_validation_error(
            device,
            "polygon mode other than Fill is not supported by the WebGL2 backend",
            loc,
        )
        return {}
    }
    // Multiview masks must be contiguous and fit `MAX_VIEWS_OVR`.
    multiview_mask := descriptor.multiview_mask
    if multiview_mask != 0 {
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
    }

    // Resolve the optional explicit pipeline layout.
    layout_empty := descriptor.layout == {}
    var_layout_impl: ^Gles_Pipeline_Layout_Impl
    if !layout_empty {
        layout_impl, layout_ok := gles_lookup_pipeline_layout(device, descriptor.layout, loc)
        if !layout_ok {
            return {}
        }
        var_layout_impl = layout_impl
    }

    // Link the GL program and bake its binding map.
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

    // Copy the vertex layout and flatten the attribute list.
    vertex_buffers := make(
        []Gles_Vertex_Buffer_Desc,
        len(descriptor.vertex.buffers),
        device_impl.allocator,
    )
    vertex_attributes := make([dynamic]Gles_Attribute_Desc, 0, 16, device_impl.allocator)
    // Frees everything built so far when pipeline creation fails.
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

    // Reject slots outside the WebGL2 vertex-buffer limit.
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
        // Convert each attribute format before recording the attribute.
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

    // Copy the color target state and blend descriptors.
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
    // Bail out with a full cleanup when any vertex attribute failed.
    if !build_ok {
        cleanup_build(device_impl, program, vertex_buffers, &vertex_attributes, color_targets)
        return {}
    }

    // Derive depth/stencil state from the descriptor's format aspects.
    depth_state: Maybe(Gles_Depth_State_Desc)
    stencil_state: Maybe(Gles_Stencil_State_Desc)
    has_depth := false
    has_stencil := false
    depth_read_only := true
    stencil_read_only := true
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
            depth_read_only = !ds.depth_write_enabled
        }
        if has_stencil {
            stencil_state = gles_conv_to_stencil_state(ds.stencil)
            stencil_read_only = ds.stencil.write_mask == 0
        }
    }

    // Publish the pipeline and fill the shared draw-time metadata.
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
    // Record the handle and read-only flags used by bundle validation.
    impl.handle = handle
    impl.depth_read_only = depth_read_only
    impl.stencil_read_only = stencil_read_only
    // Fill shared base target/vertex metadata used by render pass validation.
    if fragment := descriptor.fragment; fragment != nil {
        // Core validation already caps the target count; clamping keeps the
        // array write in bounds regardless, matching the other backends.
        impl.color_count = min(u32(len(fragment.targets)), u32(MAX_COLOR_ATTACHMENTS))
        for target, i in fragment.targets[:impl.color_count] {
            impl.color_formats[i] = target.format
        }
    }
    // Cache per-slot stride/step and the last used byte for range checks.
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
    // Retain the explicit layout, then clone the optional label.
    if !layout_empty {
        gles_pipeline_layout_add_ref(descriptor.layout, loc)
    }
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Render_Pipeline, device, handle)
}

/*
Creates a WebGL2 render pipeline and reports completion synchronously.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Render-pipeline descriptor.
- `callback_info`: Callback invoked with the immediate creation result.

Returns:

- An empty `Future`; the callback (when provided) has already run.

Note:

- Without a callback the created pipeline is released instead of leaked.
*/
gles_create_render_pipeline_async :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    callback_info: Create_Render_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    // Creation is immediate on WebGL2, so the callback runs inline.
    pipeline := gles_create_render_pipeline(device, descriptor, loc)
    // Deliver the result through the callback, else release the pipeline.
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

/*
Returns the bind-group layout at `group_index` from a pipeline's layout.

Inputs:

- `render_pipeline`: Pipeline whose layout is queried.
- `group_index`: Bind-group index to retrieve.

Returns:

- The bind-group layout handle, or `{}` when the pipeline has no explicit
  layout or the index is out of device or layout bounds.

Note:

- Indices beyond the device's `max_bind_groups` report a validation error;
  indices past the layout's own group count quietly yield `{}`.
*/
gles_render_pipeline_get_bind_group_layout :: proc(
    render_pipeline: Render_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := gles_render_pipeline_get_impl(render_pipeline, loc)
    // The empty layout exposes no bind-group layouts.
    if impl.layout_empty || impl.layout_impl == nil {
        return {}
    }
    limits := _device_get_internal_impl(impl.device, loc).limits
    // Indices beyond the device limit are a validation error.
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    // Indices past the layout's group count simply yield no layout.
    if group_index >= impl.layout_impl.bind_group_layout_count {
        return {}
    }
    return impl.layout_impl.bind_group_layouts[group_index]
}

/*
Returns the render pipeline's debug label.

Inputs:

- `pipeline`: Pipeline whose label is queried.

Returns:

- The owned label string.
*/
gles_render_pipeline_get_label :: proc(
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the implementation.
    return gles_render_pipeline_get_impl(pipeline, loc).label
}

/*
Replaces the render pipeline's debug label.

Inputs:

- `pipeline`: Pipeline whose label is replaced.
- `label`: New label text, cloned by the pipeline.

Note:

- The previous label is freed before the new one is cloned, so `label`
  must not alias the pipeline's current label.
*/
gles_render_pipeline_set_label :: proc(
    pipeline: Render_Pipeline,
    label: string,
    loc := #caller_location,
) {
    // Resolve the implementation and the allocator that owns its label.
    impl := gles_render_pipeline_get_impl(pipeline, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    // Free the old label and clone the replacement.
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the render pipeline's reference count.

Inputs:

- `pipeline`: Pipeline to retain.
*/
gles_render_pipeline_add_ref :: proc(pipeline: Render_Pipeline, loc := #caller_location) {
    // Retain the pipeline implementation.
    impl := gles_render_pipeline_get_impl(pipeline, loc)
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 render pipeline.

Inputs:

- `pipeline`: Pipeline handle whose reference is dropped.

Note:

- Empty and stale handles are ignored; the last reference deletes the GL
  program, releases the retained layout, frees the copied vertex/color
  state and label, and retires the device table entry.
*/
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
        // Delete the linked GL program first.
        if impl.program != 0 {
            gl.delete_program(impl.program)
        }
        // Drop the retained pipeline layout when one was created.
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

/*
Rejects compute pipeline creation on the WebGL2 backend.

Inputs:

- `device`: Device used to report the validation error.
- `descriptor`: Ignored compute-pipeline descriptor.

Returns:

- `{}`; WebGL2 has no compute stage.
*/
gles_create_compute_pipeline :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    loc := #caller_location,
) -> Compute_Pipeline {
    // WebGL2 has no compute stage; report and return an empty handle.
    gpu_report_validation_error(
        device,
        "compute pipelines are not supported by the WebGL2 backend",
        loc,
    )
    return {}
}

/*
Rejects asynchronous compute pipeline creation on the WebGL2 backend.

Inputs:

- `device`: Device used to report the validation error.
- `descriptor`: Ignored compute-pipeline descriptor.
- `callback_info`: Callback invoked with a validation-error result.

Returns:

- An empty `Future`; the callback (when provided) has already run.

Note:

- The callback reports `Validation_Error` with an explanatory message
  because WebGL2 lacks compute shaders.
*/
gles_create_compute_pipeline_async :: proc(
    device: Device,
    descriptor: Compute_Pipeline_Descriptor,
    callback_info: Create_Compute_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    // WebGL2 has no compute stage; report and notify the callback.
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

/*
Returns an empty bind-group layout for a compute pipeline.

Inputs:

- `compute_pipeline`: Ignored compute pipeline; none can exist on WebGL2.
- `group_index`: Ignored bind-group index.

Returns:

- `{}`; compute pipelines cannot be created on the WebGL2 backend.
*/
gles_compute_pipeline_get_bind_group_layout :: proc(
    compute_pipeline: Compute_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    return {}
}

/*
Returns an empty label for a compute pipeline.

Inputs:

- `pipeline`: Ignored compute pipeline; none can exist on WebGL2.

Returns:

- `""`; compute pipelines are unsupported.
*/
gles_compute_pipeline_get_label         :: proc(
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> string {return ""}

/*
No-op compute pipeline label update.

Inputs:

- `pipeline`: Ignored compute pipeline.
- `label`: Ignored label text.

Note:

- Compute pipelines cannot be created on the WebGL2 backend, so nothing is
  retained or updated.
*/
gles_compute_pipeline_set_label         :: proc(
    pipeline: Compute_Pipeline,
    label: string,
    loc := #caller_location,
) {}

/*
No-op compute pipeline reference-count increment.

Inputs:

- `pipeline`: Ignored compute pipeline.

Note:

- Compute pipelines cannot be created on the WebGL2 backend.
*/
gles_compute_pipeline_add_ref           :: proc(
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {}

/*
No-op compute pipeline reference-count release.

Inputs:

- `pipeline`: Ignored compute pipeline.

Note:

- Compute pipelines cannot be created on the WebGL2 backend, so there is no
  handle table entry to retire.
*/
gles_compute_pipeline_release           :: proc(
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) {}

/*
Returns no shared header for a compute pipeline.

Inputs:

- `pipeline`: Ignored compute pipeline.

Returns:

- `nil`; compute pipelines are unsupported by the WebGL2 backend.
*/
gles_compute_pipeline_get_internal_impl :: proc "contextless" (
    pipeline: Compute_Pipeline,
    loc := #caller_location,
) -> ^_Compute_Pipeline_Impl {
    return nil
}
