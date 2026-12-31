#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"
import gl "lib/gl"
import shader "shader"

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
GL_Vertex_Buffer_Desc :: struct {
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
GL_Attribute_Desc :: struct {
    // Shader input location the attribute binds to.
    location:     u32,
    // Byte offset of the attribute inside its vertex buffer.
    offset:       u32,
    // Vertex-buffer slot the attribute reads from.
    buffer_index: u32,
    // Native GL type/size/normalization derived from the public format.
    format_desc:  GL_Vertex_Format_Desc,
}

/*
State for one WebGL2 render pipeline.

Wraps the shared render-pipeline metadata with the linked GL program, the
resolved pipeline layout, the copied vertex/color/depth state used by the
draw path and the texture-unit to sampler-slot map baked into the program.
*/
GL_Render_Pipeline_Impl :: struct {
    // Shared pipeline metadata: device, layout, refcount and draw-time state.
    using base:                _Render_Pipeline_Impl,
    // Key of this pipeline in the device render-pipeline table.
    handle:                    GL_Render_Pipeline_Handle,
    // Owned debug label text.
    label:                     string,
    // Linked GL program object, deleted when the pipeline is freed.
    program:                   gl.Program,
    // Pipeline-owned VAO with attribute formats and divisors baked in, or zero
    // when the context lacks separate attribute binding.
    vao:                       gl.VertexArray,
    // Resolved pipeline layout, or `nil` for the empty layout.
    layout_impl:               ^GL_Pipeline_Layout_Impl,
    // Whether the pipeline was created with an empty layout handle.
    layout_empty:              bool,
    // Multiview mask the pipeline was created for.
    multiview_mask:            u32,
    // Per-slot vertex step mode and stride from the descriptor.
    vertex_buffers:            []GL_Vertex_Buffer_Desc,
    // Flattened attribute descriptors replayed at draw time.
    vertex_attributes:         []GL_Attribute_Desc,
    // Per-target write mask and optional blend state.
    color_targets:             []GL_Color_Target_Desc,
    // Depth test state, empty when the format has no depth aspect.
    depth:                     Maybe(GL_Depth_State_Desc),
    // Stencil state, empty when the format has no stencil aspect.
    stencil:                   Maybe(GL_Stencil_State_Desc),
    // Polygon depth-bias state copied from the descriptor.
    depth_bias:                Depth_Bias_State,
    // Cull/front-face/polygon state applied before each draw.
    primitive:                 GL_Primitive_State_Desc,
    // Native GL primitive mode for the pipeline topology.
    topology_gl:               u32,
    // Whether the depth/stencil format has a depth aspect.
    has_depth:                 bool,
    // Whether the depth/stencil format has a stencil aspect.
    has_stencil:               bool,
    // Whether alpha-to-coverage is enabled for this pipeline.
    alpha_to_coverage_enabled: bool,
    // Sampler slot paired with each texture unit, `-1` when unpaired.
    sampler_map:               [GL_MAX_TEXTURE_SLOTS]i32,
    // Texture binding feeding each texture unit.
    texture_sources:           [GL_MAX_TEXTURE_SLOTS]GL_Texture_Unit_Source,
    // Resolved immediate-data uniform locations of the linked program.
    immediate_descs:           []GL_Immediate_Desc,
    // Location of the internal first-instance uniform, or -1 when unused.
    first_instance_location:   i32,
}

/*
Resolves a render-pipeline handle to its WebGL2 implementation.

Inputs:

- `pipeline`: Render-pipeline handle to look up.

Returns:

- Pointer to the live `GL_Render_Pipeline_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_render_pipeline_get_impl :: #force_inline proc "contextless" (
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^GL_Render_Pipeline_Impl {
    // Resolve through the owning device's render-pipeline table.
    device_impl := gl_device_get_impl(pipeline.device, loc)
    return get_handle_impl(&device_impl.render_pipelines, pipeline.handle, loc)
}

/*
Returns the shared `_Render_Pipeline_Impl` header of a pipeline.

Inputs:

- `pipeline`: Render-pipeline handle to resolve.

Returns:

- Pointer to the shared render-pipeline header.

Note:

- Panics through `gl_render_pipeline_get_impl` when invalid.
*/
@(require_results)
gl_render_pipeline_get_internal_impl :: #force_inline proc "contextless" (
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^_Render_Pipeline_Impl {
    // The shared header is embedded in the WebGL2 implementation.
    return &gl_render_pipeline_get_impl(pipeline, loc).base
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
gl_layout_find_entry :: proc(
    layout_impl: ^GL_Pipeline_Layout_Impl,
    group, binding: u32,
) -> (
    GL_Layout_Entry_Info,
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
Texture-unit assignment state collected while linking one GL program.

The layout gives every texture binding one base unit. When the same texture is
sampled with several samplers, extra units are allocated past the layout's
texture slots so each sampler pair gets its own sampler object binding.
*/
GL_Sampler_Link_State :: struct {
    // Sampler slot bound to each texture unit, `-1` when unpaired.
    sampler_map:     [GL_MAX_TEXTURE_SLOTS]i32,
    // Texture binding feeding each texture unit.
    texture_sources: [GL_MAX_TEXTURE_SLOTS]GL_Texture_Unit_Source,
    // Next unused extra texture unit past the layout's texture slots.
    next_extra_unit: u32,
}

/*
Initializes a texture-unit assignment state for one pipeline layout.

Inputs:

- `state`: Link state to reset.
- `layout_impl`: Resolved pipeline layout, or `nil` for the empty layout.
*/
gl_sampler_link_state_init :: proc(
    state: ^GL_Sampler_Link_State,
    layout_impl: ^GL_Pipeline_Layout_Impl,
) {
    for i in 0 ..< GL_MAX_TEXTURE_SLOTS {
        state.sampler_map[i] = -1
        state.texture_sources[i] = {}
    }
    state.next_extra_unit = layout_impl != nil ? layout_impl.texture_slots : 0
}

/*
Assigns the texture unit for one combined sampler uniform.

Inputs:

- `state`: Link state being filled.
- `texture_group`: Bind group of the sampled texture.
- `texture_binding`: Binding of the sampled texture.
- `base_unit`: Layout texture slot of that binding.
- `sampler_slot`: Layout sampler slot, or `-1` for an unpaired texture.

Returns:

- The assigned unit and `true`, or `0` and `false` when no texture unit is
  available.

Note:

- A unit already paired with the same texture binding and sampler slot is
  reused across stages. Otherwise the layout's base unit is used when free, and
  an extra unit is allocated for another sampler paired with the same texture.
*/
@(require_results)
gl_sampler_link_assign_unit :: proc(
    state: ^GL_Sampler_Link_State,
    texture_group, texture_binding: u32,
    base_unit: u32,
    sampler_slot: i32,
) -> (
    unit: u32,
    ok: bool,
) {
    // Reuse an existing unit for the same texture/sampler pair.
    for i in 0 ..< GL_MAX_TEXTURE_SLOTS {
        source := state.texture_sources[i]
        if source.valid &&
           source.group == texture_group &&
           source.binding == texture_binding &&
           state.sampler_map[i] == sampler_slot {
            return u32(i), true
        }
    }
    // Prefer the layout's own texture unit when it is still free.
    if base_unit < GL_MAX_TEXTURE_SLOTS && !state.texture_sources[base_unit].valid {
        state.texture_sources[base_unit] = GL_Texture_Unit_Source {
            valid   = true,
            group   = texture_group,
            binding = texture_binding,
        }
        state.sampler_map[base_unit] = sampler_slot
        return base_unit, true
    }
    // Allocate an extra unit for another sampler on the same texture binding.
    for candidate in state.next_extra_unit ..< u32(GL_MAX_TEXTURE_SLOTS) {
        if !state.texture_sources[candidate].valid {
            state.next_extra_unit = candidate + 1
            state.texture_sources[candidate] = GL_Texture_Unit_Source {
                valid   = true,
                group   = texture_group,
                binding = texture_binding,
            }
            state.sampler_map[candidate] = sampler_slot
            return candidate, true
        }
    }
    return 0, false
}

/*
Reports whether a pipeline layout declares any binding entry.

Inputs:

- `layout_impl`: Resolved GLES pipeline layout, or `nil`.

Returns:

- `true` when at least one bind group declares an entry.
*/
@(private = "file")
gl_layout_has_entries :: proc(layout_impl: ^GL_Pipeline_Layout_Impl) -> bool {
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
gl_stage_in_visibility :: proc(visibility: Shader_Stages, stage: Shader_Stage) -> bool {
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

- `true` when every uniform block, storage block, storage image, sampled
  texture and sampler the variant declares matches the layout's kind,
  visibility, access, dimension and sample type (or, for an empty layout, when
  no binding metadata was available).

Note:

- Metadata-less modules are accepted only when the layout declares no
  entries, because those modules carry no reflection to check against.
*/
gl_validate_module_bindings_layout :: proc(
    device: Device,
    layout_impl: ^GL_Pipeline_Layout_Impl,
    bindings: ^GL_Shader_Bindings,
    stage: Shader_Stage,
    layout_empty: bool,
    loc := #caller_location,
) -> bool {
    // Metadata-less modules cannot be checked against a populated layout.
    if !bindings.has_metadata {
        if !layout_empty && gl_layout_has_entries(layout_impl) {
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
        entry, found := gl_layout_find_entry(layout_impl, block.group, block.binding)
        if !found || entry.kind != .Uniform_Buffer {
            gpu_report_validation_error(
                device,
                "shader uniform block is not declared as a uniform buffer in the pipeline layout",
                loc,
            )
            valid = false
            continue
        }
        if !gl_stage_in_visibility(entry.visibility, stage) {
            gpu_report_validation_error(
                device,
                "shader uniform block is not visible from this shader stage in the pipeline layout",
                loc,
            )
            valid = false
        }
    }
    // Storage blocks must resolve to visible storage-buffer entries.
    for ssbo in bindings.ssbos {
        entry, found := gl_layout_find_entry(layout_impl, ssbo.group, ssbo.binding)
        if !found || entry.kind != .Storage_Buffer {
            gpu_report_validation_error(
                device,
                "shader storage block is not declared as a storage buffer in the pipeline layout",
                loc,
            )
            valid = false
            continue
        }
        if !gl_stage_in_visibility(entry.visibility, stage) {
            gpu_report_validation_error(
                device,
                "shader storage block is not visible from this shader stage in the pipeline layout",
                loc,
            )
            valid = false
        }
        // A read_write shader block cannot use a read-only layout entry.
        if ssbo.storage_writable && !entry.storage_writable {
            gpu_report_validation_error(
                device,
                "shader storage block is writable but the pipeline layout declares it read-only",
                loc,
            )
            valid = false
        }
    }
    // Storage images must resolve to visible storage-texture entries with a
    // matching dimension, format and access mode.
    for image in bindings.images {
        entry, found := gl_layout_find_entry(layout_impl, image.group, image.binding)
        if !found || entry.kind != .Storage_Texture {
            gpu_report_validation_error(
                device,
                "shader storage image is not declared as a storage texture in the pipeline layout",
                loc,
            )
            valid = false
            continue
        }
        if !gl_stage_in_visibility(entry.visibility, stage) {
            gpu_report_validation_error(
                device,
                "shader storage image is not visible from this shader stage in the pipeline layout",
                loc,
            )
            valid = false
        }
        if entry.view_dimension != .Undefined && entry.view_dimension != image.view_dimension {
            gpu_report_validation_error(
                device,
                "shader storage image dimension does not match the pipeline layout",
                loc,
            )
            valid = false
        }
        layout_format := entry.storage_format
        if layout_format == .Undefined {
            layout_format = .RGBA8_Unorm
        }
        if image.format != .Undefined && image.format != layout_format {
            gpu_report_validation_error(
                device,
                "shader storage image format does not match the pipeline layout",
                loc,
            )
            valid = false
        }
        if image.access != entry.storage_access {
            gpu_report_validation_error(
                device,
                "shader storage image access does not match the pipeline layout",
                loc,
            )
            valid = false
        }
    }
    // Sampled textures must resolve to visible texture entries.
    for sampler in bindings.samplers {
        tex_entry, found := gl_layout_find_entry(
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
        if !gl_stage_in_visibility(tex_entry.visibility, stage) {
            gpu_report_validation_error(
                device,
                "shader sampled texture is not visible from this shader stage " +
                "in the pipeline layout",
                loc,
            )
            valid = false
        }
        // The layout must accept the sampler's dimension, multisampling and
        // sample element type.
        if tex_entry.multisampled != sampler.multisampled {
            gpu_report_validation_error(
                device,
                "shader sampled texture multisampling does not match the pipeline layout",
                loc,
            )
            valid = false
        }
        if tex_entry.view_dimension != .Undefined &&
           tex_entry.view_dimension != sampler.view_dimension {
            gpu_report_validation_error(
                device,
                "shader sampled texture view dimension does not match the pipeline layout",
                loc,
            )
            valid = false
        }
        sample_ok := true
        #partial switch tex_entry.sample_type {
        case .Undefined, .Binding_Not_Used:
        case .Depth:
            sample_ok = sampler.sample_type == .Depth
        case .Sint:
            sample_ok = sampler.sample_type == .Sint
        case .Uint:
            sample_ok = sampler.sample_type == .Uint
        case .Float, .Unfilterable_Float:
            sample_ok = sampler.sample_type == .Float
        case:
            sample_ok = false
        }
        if !sample_ok {
            gpu_report_validation_error(
                device,
                "shader sampled texture sample type does not match the pipeline layout",
                loc,
            )
            valid = false
        }
        // Combined image samplers also need a visible sampler binding.
        if sampler.has_sampler {
            sampler_entry, sampler_found := gl_layout_find_entry(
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
            if !gl_stage_in_visibility(sampler_entry.visibility, stage) {
                gpu_report_validation_error(
                    device,
                    "shader sampler is not visible from this shader stage in the pipeline layout",
                    loc,
                )
                valid = false
            }
            comparison_ok := true
            #partial switch sampler_entry.sampler_type {
            case .Undefined, .Non_Filtering, .Filtering:
                comparison_ok = !sampler.comparison
            case .Comparison:
                comparison_ok = sampler.comparison
            case .Binding_Not_Used:
            }
            if !comparison_ok {
                gpu_report_validation_error(
                    device,
                    "shader sampler does not match the comparison type in the pipeline layout",
                    loc,
                )
                valid = false
            }
        }
    }
    // Immediate data must fit within the layout's immediate range.
    if bindings.immediate_size > 0 {
        layout_size := u32(0)
        if layout_impl != nil {
            layout_size = layout_impl.immediate_size
        }
        if bindings.immediate_size > layout_size {
            gpu_report_validation_error(
                device,
                "shader immediate data exceeds the pipeline layout immediate size",
                loc,
            )
            valid = false
        }
    }
    // Every binding the shader declares matched the layout.
    return valid
}

/*
Collects the active immediate uniform locations of a linked GL program.

Inputs:

- `program`: Linked GL program.
- `bindings`: Parsed sidecar metadata of one stage.
- `out`: Destination list receiving resolved descriptors.

Note:

- Leaves optimized out by the driver have location `-1` and are skipped.
  Duplicate entries shared by two shader stages are kept once.
*/
gl_pipeline_collect_immediate_descs :: proc(
    program: gl.Program,
    bindings: ^GL_Shader_Bindings,
    out: ^[dynamic]GL_Immediate_Desc,
) {
    if !bindings.has_metadata {
        return
    }
    for immediate in bindings.immediates {
        location := gl.get_uniform_location(program, immediate.glsl_name)
        if location < 0 {
            continue
        }
        desc := GL_Immediate_Desc {
            location   = location,
            offset     = immediate.offset,
            size_bytes = immediate.size_bytes,
            kind       = immediate.kind,
        }
        duplicate := false
        for existing in out^ {
            if existing == desc {
                duplicate = true
                break
            }
        }
        if !duplicate {
            append(out, desc)
        }
    }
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
  map, the texture binding feeding each unit, an inferred layout when the
  descriptor omitted its layout, and whether linking succeeded.

Note:

- Both stage variants are validated against the layout before any GL
  object is created; a depth-only pipeline gets a dummy fragment shader so
  the program still links, and the program is deleted again when binding
  application fails.
- When the descriptor has no explicit layout, a layout is inferred from the
  specialized stage binding metadata. The returned inferred layout transfers
  ownership to the caller on success.
*/
@(private = "file")
gl_link_render_program :: proc(
    device: Device,
    device_impl: ^GL_Device_Impl,
    descriptor: Render_Pipeline_Descriptor,
    layout_impl: ^GL_Pipeline_Layout_Impl,
    layout_empty: bool,
    loc := #caller_location,
) -> (
    program: gl.Program,
    sampler_map: [GL_MAX_TEXTURE_SLOTS]i32,
    texture_sources: [GL_MAX_TEXTURE_SLOTS]GL_Texture_Unit_Source,
    immediate_descs: []GL_Immediate_Desc,
    inferred_layout: Pipeline_Layout,
    ok: bool,
) {
    // Count the views so multiview pipelines can recompile the vertex stage.
    multiview_views := gl_popcount_u32(descriptor.multiview_mask)
    // Resolve and validate the vertex module, its stage and entry point.
    vertex_module, vertex_ok := gl_lookup_shader_module(device, descriptor.vertex.module, loc)
    if !vertex_ok {
        return
    }
    if !gl_shader_module_has_stage(vertex_module, .Vertex) {
        gpu_report_validation_error(
            device,
            "render pipeline vertex module is not a vertex shader",
            loc,
        )
        return
    }
    // Pick the vertex variant matching the requested entry point.
    vertex_variant := gl_shader_module_find_variant(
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
    if !gl_shader_module_validate_pipeline_constants(
        device,
        vertex_module,
        vertex_variant,
        descriptor.vertex.compilation_options.constants,
        loc,
    ) {
        return
    }
    // Pipeline constants recompile the vertex stage with the requested values
    // baked in; the temporary variant's shader is released after linking.
    vertex_specialized: GL_Shader_Variant
    defer if vertex_specialized.shader != 0 {
        gl_free_shader_variant(&vertex_specialized, device_impl.allocator)
    }
    if len(descriptor.vertex.compilation_options.constants) > 0 {
        specialized, specialized_ok := gl_shader_module_compile_specialized_variant(
            device,
            device_impl,
            vertex_module,
            .Vertex,
            descriptor.vertex.entry_point,
            descriptor.vertex.compilation_options.constants,
            loc,
        )
        if !specialized_ok {
            return
        }
        vertex_specialized = specialized
        vertex_variant = &vertex_specialized
    }

    fragment_module: ^GL_Shader_Module_Impl
    fragment_variant: ^GL_Shader_Variant
    fragment_specialized: GL_Shader_Variant
    defer if fragment_specialized.shader != 0 {
        gl_free_shader_variant(&fragment_specialized, device_impl.allocator)
    }
    // The fragment stage is optional (depth-only pipelines).
    if frag := descriptor.fragment; frag != nil {
        fragment_lookup_ok: bool
        fragment_module, fragment_lookup_ok = gl_lookup_shader_module(
            device,
            frag.module,
            loc,
        )
        if !fragment_lookup_ok {
            return
        }
        if !gl_shader_module_has_stage(fragment_module, .Fragment) {
            gpu_report_validation_error(
                device,
                "render pipeline fragment module is not a fragment shader",
                loc,
            )
            return
        }
        fragment_variant = gl_shader_module_find_variant(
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
        if !gl_shader_module_validate_pipeline_constants(
            device,
            fragment_module,
            fragment_variant,
            frag.compilation_options.constants,
            loc,
        ) {
            return
        }
        if len(frag.compilation_options.constants) > 0 {
            specialized, specialized_ok := gl_shader_module_compile_specialized_variant(
                device,
                device_impl,
                fragment_module,
                .Fragment,
                frag.entry_point,
                frag.compilation_options.constants,
                loc,
            )
            if !specialized_ok {
                return
            }
            fragment_specialized = specialized
            fragment_variant = &fragment_specialized
        }
    }

    // Resolve a layout inferred from the specialized stage bindings when the
    // pipeline descriptor omitted one.
    effective_layout_impl := layout_impl
    effective_layout_empty := layout_empty
    inferred_committed := false
    defer if inferred_layout != {} && !inferred_committed {
        gl_pipeline_layout_release(inferred_layout, loc)
        inferred_layout = {}
    }
    if layout_empty {
        inferred_stages: [2]GL_Inferred_Stage_Bindings
        inferred_stage_count := 0
        inferred_stages[inferred_stage_count] = {
            bindings = &vertex_variant.bindings,
            stage    = .Vertex,
        }
        inferred_stage_count += 1
        if fragment_variant != nil {
            inferred_stages[inferred_stage_count] = {
                bindings = &fragment_variant.bindings,
                stage    = .Fragment,
            }
            inferred_stage_count += 1
        }
        inferred, needed, inferred_ok := gl_infer_pipeline_layout(
            device,
            inferred_stages[:inferred_stage_count],
            descriptor.label,
            loc,
        )
        if !inferred_ok {
            return
        }
        if needed {
            inferred_layout = inferred
            effective_layout_impl = gl_pipeline_layout_get_impl(inferred_layout, loc)
            effective_layout_empty = false
        }
    }

    if !gl_validate_module_bindings_layout(
        device,
        effective_layout_impl,
        &vertex_variant.bindings,
        .Vertex,
        effective_layout_empty,
        loc,
    ) {
        return
    }
    if fragment_variant != nil &&
       !gl_validate_module_bindings_layout(
           device,
           effective_layout_impl,
           &fragment_variant.bindings,
           .Fragment,
           effective_layout_empty,
           loc,
       ) {
        return
    }

    link_state: GL_Sampler_Link_State
    gl_sampler_link_state_init(&link_state, effective_layout_impl)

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
        temp_vertex_shader = gl_compile_multiview_vertex_shader(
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
        source_buf: [96]u8
        source_builder := strings.builder_from_bytes(source_buf[:])
        strings.write_string(
            &source_builder,
            gl_shader_header_for_version(device_impl.caps.version),
        )
        strings.write_string(&source_builder, "void main() {}\n")
        gl.shader_source(dummy_shader, strings.to_string(source_builder))
        gl.compile_shader(dummy_shader)
        if !gl.get_shader_compile_status(dummy_shader) {
            buf: [2048]u8
            msg := gl.get_shader_info_log(dummy_shader, buf[:])
            gpu_report_validation_error(device, msg, loc)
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
    // units using program-object updates so the program is not activated
    // before a draw has established its vertex state.
    // Applies one stage's uniform-block and sampler bindings to `program`.
    apply_bindings :: proc(
        bindings: ^GL_Shader_Bindings,
        layout_impl: ^GL_Pipeline_Layout_Impl,
        program: gl.Program,
        link_state: ^GL_Sampler_Link_State,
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
            entry, found := gl_layout_find_entry(layout_impl, block.group, block.binding)
            if !found || entry.kind != .Uniform_Buffer {
                continue
            }
            block_index := gl.get_uniform_block_index(program, block.glsl_name)
            if block_index != 0xFFFF_FFFF {
                gl.uniform_block_binding(program, block_index, entry.slot)
            }
        }
        // Bind storage blocks to the linearized storage-buffer slots.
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
        // Point storage image uniforms at their image units.
        for image in bindings.images {
            entry, found := gl_layout_find_entry(layout_impl, image.group, image.binding)
            if !found || entry.kind != .Storage_Texture {
                continue
            }
            location := gl.get_uniform_location(program, image.glsl_name)
            if location >= 0 {
                gl.program_uniform_1_i32(program, location, i32(entry.slot))
            }
        }
        // Point each sampler uniform at the texture unit of its texture.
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
                gl.program_uniform_1_i32(program, location, i32(unit))
            }
        }
        return valid
    }

    // Apply both stages so the program's bindings cover the whole pipeline.
    valid := apply_bindings(
        &vertex_variant.bindings,
        effective_layout_impl,
        program,
        &link_state,
        device,
        loc,
    )
    if valid && fragment_variant != nil {
        valid = apply_bindings(
            &fragment_variant.bindings,
            effective_layout_impl,
            program,
            &link_state,
            device,
            loc,
        )
    }
    if !valid {
        return
    }
    immediate_builder := make([dynamic]GL_Immediate_Desc, 0, 8, device_impl.allocator)
    gl_pipeline_collect_immediate_descs(program, &vertex_variant.bindings, &immediate_builder)
    if fragment_variant != nil {
        gl_pipeline_collect_immediate_descs(program, &fragment_variant.bindings, &immediate_builder)
    }
    immediate_descs = immediate_builder[:]
    sampler_map = link_state.sampler_map
    texture_sources = link_state.texture_sources
    inferred_committed = true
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
Creates the pipeline-owned VAO with its attribute formats and divisors baked in.

Inputs:

- `device`: Device used to report creation failures.
- `device_impl`: Device implementation providing the probed attribute limit.
- `vertex_buffers`: Per-slot step mode and stride copied from the descriptor.
- `vertex_attributes`: Flattened attributes to encode into the VAO.
- `loc`: Caller location reported on failure.

Returns:

- `vao`: The new pipeline VAO, or zero on failure.
- `ok`: Whether the VAO was created and configured.

Note:

- The new VAO is left bound so the program link/first-use path observes the
  final attribute layout. The caller restores the shared device VAO afterwards.
*/
@(private = "file")
gl_render_pipeline_create_vao :: proc(
    device: Device,
    device_impl: ^GL_Device_Impl,
    vertex_buffers: []GL_Vertex_Buffer_Desc,
    vertex_attributes: []GL_Attribute_Desc,
    loc := #caller_location,
) -> (
    vao: gl.VertexArray,
    ok: bool,
) {
    vao = gl.create_vertex_array()
    if vao == 0 {
        gpu_report_validation_error(device, "failed to create pipeline vertex array", loc)
        return
    }
    gl.bind_vertex_array(vao)

    max_attribs := device_impl.caps.max_vertex_attribs
    if max_attribs == 0 || max_attribs > GL_MAX_VERTEX_ATTRIBUTES {
        max_attribs = GL_MAX_VERTEX_ATTRIBUTES
    }
    // Bake each attribute's component format and binding index into the VAO.
    for attr in vertex_attributes {
        if attr.location >= max_attribs {
            continue
        }
        gl.enable_vertex_attrib_array(attr.location)
        format := attr.format_desc
        if format.attrib_kind == .Integer {
            gl.vertex_attrib_format_i32(
                attr.location,
                format.element_count,
                format.element_type,
                attr.offset,
            )
        } else {
            gl.vertex_attrib_format_f32(
                attr.location,
                format.element_count,
                format.element_type,
                gl_vertex_format_is_normalized(format),
                attr.offset,
            )
        }
        gl.vertex_attrib_binding(attr.location, attr.buffer_index)
    }
    // Each vertex-buffer slot advances once per vertex or once per instance.
    for vb, slot in vertex_buffers {
        divisor := u32(0)
        if vb.step == .Instance {
            divisor = 1
        }
        gl.vertex_binding_divisor(u32(slot), divisor)
    }
    ok = true
    return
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
  `GL_MAX_VERTEX_BUFFERS`.
*/
@(require_results)
gl_create_render_pipeline :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    loc := #caller_location,
) -> Render_Pipeline {
    device_impl := gl_device_get_impl(device, loc)
    inst_impl := gl_instance_get_impl(device_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)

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
        multiview_views := gl_popcount_u32(multiview_mask)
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
    layout_handle := descriptor.layout
    layout_empty := descriptor.layout == {}
    var_layout_impl: ^GL_Pipeline_Layout_Impl
    if !layout_empty {
        layout_impl, layout_ok := gl_lookup_pipeline_layout(device, descriptor.layout, loc)
        if !layout_ok {
            return {}
        }
        var_layout_impl = layout_impl
    }

    // Copy the vertex layout and flatten the attribute list before linking so
    // the pipeline VAO is bound for the program's first use.
    vertex_buffers := make(
        []GL_Vertex_Buffer_Desc,
        len(descriptor.vertex.buffers),
        device_impl.allocator,
    )
    vertex_attributes := make([dynamic]GL_Attribute_Desc, 0, 16, device_impl.allocator)
    // Frees everything built so far when pipeline creation fails.
    cleanup_build :: proc(
        device_impl: ^GL_Device_Impl,
        program: gl.Program,
        vao: gl.VertexArray,
        vertex_buffers: []GL_Vertex_Buffer_Desc,
        vertex_attributes: ^[dynamic]GL_Attribute_Desc,
        color_targets: []GL_Color_Target_Desc,
    ) {
        if vao != 0 {
            gl.delete_vertex_array(vao)
        }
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
        if slot >= GL_MAX_VERTEX_BUFFERS {
            gpu_report_validation_error(
                device,
                "vertex buffer slot exceeds the WebGL2 backend limit",
                loc,
            )
            build_ok = false
            break
        }
        vertex_buffers[slot] = GL_Vertex_Buffer_Desc {
            step   = vb.step_mode,
            stride = u32(vb.array_stride),
        }
        // Convert each attribute format before recording the attribute.
        for attribute in vb.attributes {
            fmt_desc, fmt_ok := gl_vertex_format_desc(attribute.format, loc)
            if !fmt_ok {
                gpu_report_validation_error(
                    device,
                    "vertex attribute format is not supported by the WebGL2 backend",
                    loc,
                )
                build_ok = false
                break
            }
            append(&vertex_attributes, GL_Attribute_Desc {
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
    if !build_ok {
        cleanup_build(device_impl, 0, 0, vertex_buffers, &vertex_attributes, nil)
        return {}
    }

    // Build the pipeline-owned VAO and leave it bound while the program links.
    vao: gl.VertexArray
    if device_impl.caps.has_vertex_attrib_binding {
        created_vao, created_ok := gl_render_pipeline_create_vao(
            device,
            device_impl,
            vertex_buffers,
            vertex_attributes[:],
            loc,
        )
        if !created_ok {
            cleanup_build(device_impl, 0, 0, vertex_buffers, &vertex_attributes, nil)
            return {}
        }
        vao = created_vao
    }

    // Link the GL program and bake its binding map.
    program, sampler_map, texture_sources, immediate_descs, inferred_layout, link_ok :=
        gl_link_render_program(
            device,
            device_impl,
            descriptor,
            var_layout_impl,
            layout_empty,
            loc,
        )
    // Restore the shared VAO after linking; draws bind the pipeline VAO again.
    if vao != 0 {
        gl.bind_vertex_array(device_impl.main_vao)
    }
    if !link_ok {
        cleanup_build(device_impl, program, vao, vertex_buffers, &vertex_attributes, nil)
        return {}
    }
    if inferred_layout != {} {
        layout_handle = inferred_layout
        layout_empty = false
        var_layout_impl = gl_pipeline_layout_get_impl(inferred_layout, loc)
    }

    // Copy the color target state and blend descriptors.
    color_targets := make([]GL_Color_Target_Desc, 0, device_impl.allocator)
    if fragment := descriptor.fragment; fragment != nil {
        color_targets = make(
            []GL_Color_Target_Desc,
            len(fragment.targets),
            device_impl.allocator,
        )
        for target, i in fragment.targets {
            blend: Maybe(GL_Blend_Desc)
            if target.blend != nil {
                blend = gl_conv_to_blend_desc(target.blend^)
            }
            color_targets[i] = GL_Color_Target_Desc {
                mask  = target.write_mask,
                blend = blend,
            }
        }
    }

    // Derive depth/stencil state from the descriptor's format aspects.
    depth_state: Maybe(GL_Depth_State_Desc)
    stencil_state: Maybe(GL_Stencil_State_Desc)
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
            depth_state = GL_Depth_State_Desc {
                func = gl_conv_to_compare_func(ds.depth_compare),
                mask = ds.depth_write_enabled,
            }
            depth_bias = ds.bias
            depth_read_only = !ds.depth_write_enabled
        }
        if has_stencil {
            stencil_state = gl_conv_to_stencil_state(ds.stencil)
            stencil_read_only = ds.stencil.write_mask == 0
        }
    }

    // Look up the internal first-instance uniform once; -1 when the vertex
    // shader does not read `instance_index`.
    first_instance_location := gl.get_uniform_location(
        program,
        shader.GLSL_FIRST_INSTANCE_UNIFORM,
    )

    // Publish the pipeline and fill the shared draw-time metadata.
    impl, handle := add_impl(&device_impl.render_pipelines, GL_Render_Pipeline_Impl {
        base = _Render_Pipeline_Impl {
            device                  = device,
            layout                  = layout_handle,
            is_empty_layout         = layout_empty,
            has_depth_stencil       = descriptor.depth_stencil != nil,
            depth_format            = depth_format,
            sample_count            = sample_count,
            topology                = descriptor.primitive.topology,
            strip_index_format      = descriptor.primitive.strip_index_format,
            requires_blend_constant = _render_pipeline_uses_blend_constant(descriptor),
        },
        handle = {},
        program = program,
        vao = vao,
        layout_impl = var_layout_impl,
        layout_empty = layout_empty,
        multiview_mask = multiview_mask,
        vertex_buffers = vertex_buffers,
        vertex_attributes = vertex_attributes[:],
        color_targets = color_targets,
        depth = depth_state,
        stencil = stencil_state,
        depth_bias = depth_bias,
        primitive = gl_conv_to_primitive_state(descriptor.primitive),
        topology_gl = gl_conv_to_primitive_topology(descriptor.primitive.topology),
        has_depth = has_depth,
        has_stencil = has_stencil,
        alpha_to_coverage_enabled = descriptor.multisample.alpha_to_coverage_enabled,
        sampler_map = sampler_map,
        texture_sources = texture_sources,
        immediate_descs = immediate_descs,
        first_instance_location = first_instance_location,
    })
    if impl == nil {
        cleanup_build(
            device_impl,
            program,
            vao,
            vertex_buffers,
            &vertex_attributes,
            color_targets,
        )
        if immediate_descs != nil {
            delete(immediate_descs, device_impl.allocator)
        }
        if inferred_layout != {} {
            gl_pipeline_layout_release(inferred_layout, loc)
        }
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
    if descriptor.layout != {} {
        gl_pipeline_layout_add_ref(descriptor.layout, loc)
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
gl_create_render_pipeline_async :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    callback_info: Create_Render_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    // Creation is immediate on WebGL2, so the callback runs inline.
    pipeline := gl_create_render_pipeline(device, descriptor, loc)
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
        gl_render_pipeline_release(pipeline, loc)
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
gl_render_pipeline_get_bind_group_layout :: proc(
    render_pipeline: Render_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := gl_render_pipeline_get_impl(render_pipeline, loc)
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
gl_render_pipeline_get_label :: proc(
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the implementation.
    return gl_render_pipeline_get_impl(pipeline, loc).label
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
gl_render_pipeline_set_label :: proc(
    pipeline: Render_Pipeline,
    label: string,
    loc := #caller_location,
) {
    // Resolve the implementation and the allocator that owns its label.
    impl := gl_render_pipeline_get_impl(pipeline, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Free the old label and clone the replacement.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the render pipeline's reference count.

Inputs:

- `pipeline`: Pipeline to retain.
*/
gl_render_pipeline_add_ref :: proc(pipeline: Render_Pipeline, loc := #caller_location) {
    // Retain the pipeline implementation.
    impl := gl_render_pipeline_get_impl(pipeline, loc)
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
gl_render_pipeline_release :: proc(pipeline: Render_Pipeline, loc := #caller_location) {
    if pipeline == {} {
        return
    }
    device_impl := gl_device_get_impl(pipeline.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.render_pipelines,
        unpack_handle(GL_Render_Pipeline_Handle, pipeline.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Make the context current before deleting the GL program.
        inst_impl := gl_instance_get_impl(device_impl.instance, loc)
        gl_platform_context_guard(&inst_impl.gl_context, loc)
        context.allocator = device_impl.allocator
        // Delete the pipeline-owned VAO and linked GL program first.
        if impl.vao != 0 {
            gl.delete_vertex_array(impl.vao)
        }
        if impl.program != 0 {
            gl.delete_program(impl.program)
        }
        // Drop the retained pipeline layout when one was created.
        if !impl.layout_empty {
            gl_pipeline_layout_release(impl.base.layout, loc)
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
        if impl.immediate_descs != nil {
            delete(impl.immediate_descs, device_impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.render_pipelines, impl.handle)
    }
}

