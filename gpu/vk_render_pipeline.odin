#+build !js
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

import ir "shader/ir"
import shader_reflect "shader/reflect"

/*
Vulkan render pipelines: creation, state translation and lifetime management.

`vk_create_render_pipeline` validates the public descriptor, resolves the shader
stages and their reflection data, builds the Vulkan pipeline state (including
conservative rasterization and polygon mode), resolves or infers the pipeline
layout, and creates the pipeline against a cached compatible render pass. A
pipeline owns its inferred layout or borrows an explicit one, and releasing the
last handle queues the Vulkan pipeline before the layout it uses so deferred
destruction preserves Vulkan's lifetime ordering.
*/

/*
Handle into a Vulkan device's render-pipeline table.

The generation-tagged handle maps a public `Render_Pipeline` to its
`VK_Render_Pipeline_Impl` entry. Stale or cross-device handles are rejected by
creation validation and by the non-panicking release path.
*/
VK_Render_Pipeline_Handle :: distinct hm.Handle64

/*
Vulkan backend state for one live render pipeline.

The embedded `base` carries the device, layout, reference count and draw-time
target/vertex metadata shared with the other backends. The remaining fields
hold the native pipeline, whether this pipeline owns its inferred layout, the
handle-table key used for labels and removal, and the multiview mask the
render pass must match.
*/
VK_Render_Pipeline_Impl :: struct {
    // Shared device, layout, reference count and draw-time metadata.
    using base:     _Render_Pipeline_Impl,
    // Native graphics pipeline created from the descriptor.
    vk_pipeline:    vk.Pipeline,
    // True when `layout` was inferred from reflection and is released with the
    // pipeline; false means an explicit layout is borrowed or the empty layout
    // is shared by the device.
    owns_layout:    bool,
    // Handle-table key used for labels and removal.
    handle:         VK_Render_Pipeline_Handle,
    // Multiview mask the pipeline was created for; must match the open pass.
    multiview_mask: u32,
}

/*
Checks a task or mesh entry point's workgroup size against the device limits.

The reflected workgroup size must be non-zero in every dimension, each
dimension must fit the matching task or mesh limit, and the total invocation
count must not exceed the per-workgroup limit. Raw SPIR-V stages have no
reflected entry point, so `entry == nil` accepts them without checks.

Inputs:

- `device`: Device used to report validation errors.
- `entry`: Reflected entry-point metadata, or `nil` for raw SPIR-V.
- `limits`: Device limits to enforce.
- `is_task`: Selects task limits when true and mesh limits otherwise.
- `loc`: Caller location attached to validation reports.

Returns:

- `true` when the workgroup size is within limits.
*/
@(private = "file")
vk_render_pipeline_workgroup_limits_ok :: proc(
    device: Device,
    entry: ^shader_reflect.Entry_Point_Info,
    limits: Limits,
    is_task: bool,
    loc := #caller_location,
) -> bool {
    // Raw SPIR-V modules carry no reflection; the driver validates their size.
    if entry == nil {
        return true
    }

    size := entry.workgroup_size
    if size[0] == 0 || size[1] == 0 || size[2] == 0 {
        gpu_report_validation_error(
            device,
            "task/mesh shader workgroup size must be non-zero",
            loc,
        )
        return false
    }

    max_invocations: u32
    max_dimension: u32
    if is_task {
        max_invocations = limits.max_task_invocations_per_workgroup
        max_dimension = limits.max_task_invocations_per_dimension
    } else {
        max_invocations = limits.max_mesh_invocations_per_workgroup
        max_dimension = limits.max_mesh_invocations_per_dimension
    }

    valid := true
    valid &= gpu_validate(
        device,
        size[0] <= max_dimension && size[1] <= max_dimension && size[2] <= max_dimension,
        "task/mesh shader workgroup size exceeds the per-dimension limit",
        loc,
    )
    // Divide instead of multiplying all three values so a huge workgroup size
    // cannot overflow the 64-bit product and slip past the total check.
    total_ok := u64(size[0]) * u64(size[1]) <= u64(max_invocations) / u64(size[2])
    valid &= gpu_validate(
        device,
        total_ok,
        "task/mesh shader workgroup invocations exceed the device limit",
        loc,
    )
    return valid
}

/*
Validates a mesh entry point's reflected output against device limits.

The entry point must name a workgroup mesh output struct with fixed-size
`vertices` and `primitives` arrays. Their element counts are checked against
`max_mesh_output_vertices` and `max_mesh_output_primitives`, and primitives
using `@builtin(point_index)` require the `[Mesh_Shader_Points]` feature.
Modules without reflection (raw SPIR-V) skip these checks.

Inputs:

- `device`: Device used for feature checks and validation reports.
- `reflection`: Reflection data owning `entry`, or `nil` for raw SPIR-V.
- `entry`: Reflected mesh entry point.
- `limits`: Device limits to enforce.
- `loc`: Caller location attached to validation reports.

Returns:

- `true` when the mesh output metadata is usable on this device.
*/
@(private = "file")
vk_render_pipeline_mesh_output_ok :: proc(
    device: Device,
    reflection: ^shader_reflect.Reflection,
    entry: ^shader_reflect.Entry_Point_Info,
    limits: Limits,
    loc := #caller_location,
) -> bool {
    if reflection == nil || entry == nil || reflection.module == nil {
        return true
    }
    // Reflection owns the IR module that `entry` points into.
    module := reflection.module
    // Resolve the `@mesh(...)` workgroup global and inspect its struct type.
    mesh_handle, has_mesh := entry.mesh_output.?
    if !has_mesh || int(mesh_handle) >= len(module.globals) {
        gpu_report_validation_error(device, "mesh shader entry point has no mesh output", loc)
        return false
    }
    global := module.globals[int(mesh_handle)]
    output, is_struct := ir.type_get(module, global.ty).inner.(ir.Struct_Type)
    if !is_struct {
        gpu_report_validation_error(device, "mesh shader output variable is not a struct", loc)
        return false
    }

    max_vertices: u32
    max_primitives: u32
    has_vertices: bool
    has_primitives: bool
    has_point_output: bool

    // Find the vertices and primitives arrays and note primitive outputs that
    // need the point-index feature.
    for member in output.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        builtin, is_builtin := binding.(ir.Io_Builtin)
        if !is_builtin {
            continue
        }
        #partial switch builtin.builtin {
        case .Vertices:
            // Vertices must be a fixed-size array of vertex output structs.
            arr, is_arr := ir.type_get(module, member.ty).inner.(ir.Array_Type)
            if !is_arr {
                gpu_report_validation_error(
                    device,
                    "mesh shader vertices output must be an array",
                    loc,
                )
                return false
            }
            size, is_const := arr.size.(ir.Array_Const)
            if !is_const {
                gpu_report_validation_error(
                    device,
                    "mesh shader vertices output must have a fixed size",
                    loc,
                )
                return false
            }
            max_vertices = size.count
            has_vertices = true
        case .Primitives:
            // Primitives form another fixed-size array; its element struct
            // carries the triangle, line or point index builtins.
            arr, is_arr := ir.type_get(module, member.ty).inner.(ir.Array_Type)
            if !is_arr {
                gpu_report_validation_error(
                    device,
                    "mesh shader primitives output must be an array",
                    loc,
                )
                return false
            }
            size, is_const := arr.size.(ir.Array_Const)
            if !is_const {
                gpu_report_validation_error(
                    device,
                    "mesh shader primitives output must have a fixed size",
                    loc,
                )
                return false
            }
            max_primitives = size.count
            has_primitives = true
            if primitive_st, primitive_ok := ir.type_get(module, arr.base).inner.(ir.Struct_Type);
               primitive_ok {
                for primitive_member in primitive_st.members {
                    p_binding, p_has := primitive_member.binding.?
                    if !p_has {
                        continue
                    }
                    p_builtin, p_is := p_binding.(ir.Io_Builtin)
                    if p_is && p_builtin.builtin == .Point_Index {
                        has_point_output = true
                    }
                }
            }
        case:
        }
    }
    if !has_vertices || !has_primitives {
        gpu_report_validation_error(
            device,
            "mesh shader output is missing vertices or primitives",
            loc,
        )
        return false
    }

    // Enforce the device output counts and the optional point feature.
    valid := true
    valid &= gpu_validate(
        device,
        max_vertices <= limits.max_mesh_output_vertices,
        "mesh shader vertex output count exceeds max_mesh_output_vertices",
        loc,
    )
    valid &= gpu_validate(
        device,
        max_primitives <= limits.max_mesh_output_primitives,
        "mesh shader primitive output count exceeds max_mesh_output_primitives",
        loc,
    )
    if has_point_output {
        valid &= gpu_validate(
            device,
            device_has_feature(device, .Mesh_Shader_Points),
            "point mesh shaders require the [Mesh_Shader_Points] feature",
            loc,
        )
    }
    return valid
}

/*
Rejects a fragment shader sample-mask output combined with alpha-to-coverage.

Directly compiled WGSL modules retain the reflected fragment entry-point
outputs here. The D3D11 and GLES shader module metadata only tracks
bindings/inputs (not output builtins), so the shared pipeline validation cannot
reject this combination on those backends without backend-specific reflection.

Inputs:

- `device`: Device used to report validation errors.
- `entry`: Reflected fragment entry point, or `nil` for raw SPIR-V.
- `alpha_to_coverage_enabled`: Whether the pipeline enables alpha-to-coverage.
- `loc`: Caller location attached to the validation report.

Returns:

- `true` when the combination is allowed.
*/
@(private = "file")
vk_render_pipeline_fragment_outputs_ok :: proc(
    device: Device,
    entry: ^shader_reflect.Entry_Point_Info,
    alpha_to_coverage_enabled: bool,
    loc := #caller_location,
) -> bool {
    if entry == nil || !alpha_to_coverage_enabled {
        return true
    }
    // A shader-written sample mask and alpha-to-coverage cannot both control
    // coverage at the same time.
    for output in entry.outputs {
        builtin, is_builtin := output.binding.(ir.Io_Builtin)
        if is_builtin && builtin.builtin == .Sample_Mask {
            gpu_report_validation_error(
                device,
                "alpha-to-coverage cannot be combined with a fragment shader sample_mask output",
                loc,
            )
            return false
        }
    }
    return true
}

/*
Maps a public `Polygon_Mode` to `vk.PolygonMode`.

`.Fill`, `.Line` and `.Point` map to their direct Vulkan counterparts. Any
unknown value traps because the backend has no meaningful fallback.

Inputs:

- `mode`: Public polygon rasterization mode.

Returns:

- The matching Vulkan polygon mode.
*/
@(private = "file")
vk_render_pipeline_polygon_mode :: proc "contextless" (mode: Polygon_Mode) -> vk.PolygonMode {
    switch mode {
    case .Fill:
        return .FILL
    case .Line:
        return .LINE
    case .Point:
        return .POINT
    }
    unreachable()
}

/*
Checks the feature requirements of the public primitive rasterization state.

Line and point polygon modes each require the matching feature, matching the
public `Primitive_State` contract. Conservative rasterization is defined only
for filled polygons, so requesting it with line or point mode is rejected
before Vulkan sees a pipeline that chains the conservative state.

Inputs:

- `device`: Device used for feature checks and validation reports.
- `primitive`: Public primitive state from the descriptor.
- `loc`: Caller location attached to validation reports.

Returns:

- `true` when the primitive rasterization state is valid on `device`.
*/
@(private = "file")
vk_render_pipeline_primitive_state_ok :: proc(
    device: Device,
    primitive: Primitive_State,
    loc := #caller_location,
) -> bool {
    #partial switch primitive.polygon_mode {
    case .Fill:
    case .Line:
        if !device_has_feature(device, .Polygon_Mode_Line) {
            gpu_report_validation_error(
                device,
                "polygon mode line requires the [Polygon_Mode_Line] feature",
                loc,
            )
            return false
        }
    case .Point:
        if !device_has_feature(device, .Polygon_Mode_Point) {
            gpu_report_validation_error(
                device,
                "polygon mode point requires the [Polygon_Mode_Point] feature",
                loc,
            )
            return false
        }
    }
    if primitive.conservative && primitive.polygon_mode != .Fill {
        gpu_report_validation_error(
            device,
            "conservative rasterization requires fill polygon mode",
            loc,
        )
        return false
    }
    return true
}

/*
Safely validates an explicit pipeline layout before shared descriptor checks.

The shared validator resolves a non-empty layout through the backend's
`_pipeline_layout_get_internal_impl` hook, which panics on stale handles. A
layout released on another device can also share the same slot and generation
bits as a live layout here, so this precheck resolves the layout on its own
device with `dhm_get_if_valid` and rejects stale, cross-device and publicly
released layouts without panicking.

Inputs:

- `device`: Device creating the render pipeline.
- `layout`: Explicit layout handle from the descriptor, or `{}` for an inferred
  or empty layout.
- `loc`: Caller location attached to validation reports.

Returns:

- `true` when `layout` is empty or is a live, non-released layout on `device`.
*/
@(private = "file")
vk_render_pipeline_layout_handle_ok :: proc(
    device: Device,
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> bool {
    // An empty handle asks for an inferred or fallback empty layout.
    if layout == {} {
        return true
    }
    // A malformed handle with no device cannot name a live layout.
    if layout.device == nil {
        gpu_report_validation_error(device, "render pipeline layout is not live", loc)
        return false
    }

    layout_device := vk_device_get_impl(layout.device, loc)
    layout_impl := dhm_get_if_valid(
        &layout_device.pipeline_layouts,
        unpack_handle(VK_Pipeline_Layout_Handle, layout.handle),
    )
    if layout_impl == nil {
        gpu_report_validation_error(device, "render pipeline layout is not live", loc)
        return false
    }
    if layout_impl.device != device {
        gpu_report_validation_error(
            device,
            "render pipeline layout belongs to another device",
            loc,
        )
        return false
    }
    // A layout can stay live while another pipeline borrows it after its public
    // references were released; it still must not be used for a new pipeline.
    if intr.atomic_load_explicit(&layout_impl.ref, .Relaxed) == 0 {
        gpu_report_validation_error(device, "render pipeline layout has been released", loc)
        return false
    }
    return true
}

/*
Creates a Vulkan graphics pipeline from a public render-pipeline descriptor.

Descriptor validation runs first, with the explicit layout handle's liveness
checked safely so the shared validator cannot panic on a stale cross-device
handle. The shader stages are reflected and translated into specialization
info and subgroup options, optional mesh/vertex/fragment state is assembled
into Vulkan create structures, and the explicit or reflection-inferred pipeline
layout is resolved. A compatible render pass comes from the device cache, then
the pipeline is created and registered in the device's handle table. Failures
before pipeline creation release any layout ownership or borrow exactly once.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Public render-pipeline description.
- `loc`: Caller location forwarded to validation, layout and Vulkan errors.

Returns:

- The new `Render_Pipeline`, or `{}` when validation or creation fails.
*/
@(require_results)
vk_create_render_pipeline :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    loc := #caller_location,
) -> Render_Pipeline {
    impl := vk_device_get_impl(device, loc)
    adapter_impl := vk_adapter_get_impl(impl.adapter, loc)

    // The shared validator resolves layout handles through a panicking hook, so
    // reject stale, cross-device and released layouts before calling it.
    if !vk_render_pipeline_layout_handle_ok(device, descriptor.layout, loc) {
        return {}
    }
    if !_validate_render_pipeline_descriptor(device, descriptor, loc) {
        return {}
    }
    // Polygon mode and conservative rasterization have Vulkan-specific state
    // requirements that the shared validator does not cover.
    if !vk_render_pipeline_primitive_state_ok(device, descriptor.primitive, loc) {
        return {}
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Collect shader stages in creation order: task, mesh and fragment for mesh
    // pipelines, or vertex and fragment for conventional pipelines.
    vk_shader_stages: [dynamic; 5]vk.PipelineShaderStageCreateInfo
    subgroup_infos: [5]vk.PipelineShaderStageRequiredSubgroupSizeCreateInfo
    subgroup_info_count := 0
    limits := _device_get_internal_impl(device, loc).limits
    mesh_state, has_mesh := descriptor.mesh.?
    task_state, has_task := descriptor.task.?

    // Stages are also passed to layout validation and inference in this order.
    reflected_stages: [3]VK_Reflected_Stage
    reflected_count := 0

    if has_mesh {
        // Task is optional, but when present it always runs before the mesh stage.
        if has_task {
            task_module_impl := vk_shader_module_get_impl(task_state.module, loc)
            task_reflected, task_reflected_ok := vk_reflected_stage_find(
                task_state.module,
                task_state.entry_point,
                .Task,
                .Task,
                loc,
            )
            if !task_reflected_ok {
                return {}
            }
            if !vk_render_pipeline_workgroup_limits_ok(
                device,
                task_reflected.entry,
                limits,
                true,
                loc,
            ) {
                return {}
            }
            task_specialization, task_specialization_ok := vk_build_specialization_info(
                device,
                task_module_impl.compiled.reflection,
                task_state.compilation_options,
            )
            if !task_specialization_ok {
                return {}
            }
            task_subgroup, task_subgroup_ok := vk_subgroup_stage_options(
                device,
                task_state.module,
                task_state.entry_point,
                .Task,
                task_reflected,
                loc,
            )
            if !task_subgroup_ok {
                return {}
            }
            reflected_stages[reflected_count] = task_reflected
            reflected_count += 1
            task_stage := vk.PipelineShaderStageCreateInfo {
                sType               = .PIPELINE_SHADER_STAGE_CREATE_INFO,
                flags               = task_subgroup.flags,
                stage               = {.TASK_EXT},
                module              = task_module_impl.vk_shader_module,
                pName               = strings.clone_to_cstring(task_state.entry_point, ta),
                pSpecializationInfo = task_specialization,
            }
            if task_subgroup.required_size != 0 {
                // Chain the fixed subgroup size through the stage's `pNext`.
                subgroup_infos[subgroup_info_count] =
                    vk.PipelineShaderStageRequiredSubgroupSizeCreateInfo {
                        sType                =
                            .PIPELINE_SHADER_STAGE_REQUIRED_SUBGROUP_SIZE_CREATE_INFO,
                        requiredSubgroupSize = task_subgroup.required_size,
                    }
                task_stage.pNext = &subgroup_infos[subgroup_info_count]
                subgroup_info_count += 1
            }
            append(&vk_shader_stages, task_stage)
        }

        // The mesh stage is mandatory and its reflected outputs are checked
        // against the mesh output limits.
        mesh_module_impl := vk_shader_module_get_impl(mesh_state.module, loc)
        mesh_reflected, mesh_reflected_ok := vk_reflected_stage_find(
            mesh_state.module,
            mesh_state.entry_point,
            .Mesh,
            .Mesh,
            loc,
        )
        if !mesh_reflected_ok {
            return {}
        }
        if !vk_render_pipeline_workgroup_limits_ok(
            device,
            mesh_reflected.entry,
            limits,
            false,
            loc,
        ) {
            return {}
        }
        if !vk_render_pipeline_mesh_output_ok(
            device,
            mesh_module_impl.compiled.reflection,
            mesh_reflected.entry,
            limits,
            loc,
        ) {
            return {}
        }
        mesh_specialization, mesh_specialization_ok := vk_build_specialization_info(
            device,
            mesh_module_impl.compiled.reflection,
            mesh_state.compilation_options,
        )
        if !mesh_specialization_ok {
            return {}
        }
        mesh_subgroup, mesh_subgroup_ok := vk_subgroup_stage_options(
            device,
            mesh_state.module,
            mesh_state.entry_point,
            .Mesh,
            mesh_reflected,
            loc,
        )
        if !mesh_subgroup_ok {
            return {}
        }
        reflected_stages[reflected_count] = mesh_reflected
        reflected_count += 1
        mesh_stage := vk.PipelineShaderStageCreateInfo {
            sType               = .PIPELINE_SHADER_STAGE_CREATE_INFO,
            flags               = mesh_subgroup.flags,
            stage               = {.MESH_EXT},
            module              = mesh_module_impl.vk_shader_module,
            pName               = strings.clone_to_cstring(mesh_state.entry_point, ta),
            pSpecializationInfo = mesh_specialization,
        }
        if mesh_subgroup.required_size != 0 {
            subgroup_infos[subgroup_info_count] =
                vk.PipelineShaderStageRequiredSubgroupSizeCreateInfo {
                    sType                =
                        .PIPELINE_SHADER_STAGE_REQUIRED_SUBGROUP_SIZE_CREATE_INFO,
                    requiredSubgroupSize = mesh_subgroup.required_size,
                }
            mesh_stage.pNext = &subgroup_infos[subgroup_info_count]
            subgroup_info_count += 1
        }
        append(&vk_shader_stages, mesh_stage)
    } else {
        // Conventional pipelines use a vertex stage instead of task/mesh.
        vertex_module_impl := vk_shader_module_get_impl(descriptor.vertex.module, loc)
        vertex_reflected, vertex_reflected_ok := vk_reflected_stage_find(
            descriptor.vertex.module,
            descriptor.vertex.entry_point,
            .Vertex,
            .Vertex,
            loc,
        )
        if !vertex_reflected_ok {
            return {}
        }
        vertex_specialization, vertex_specialization_ok := vk_build_specialization_info(
            device,
            vertex_module_impl.compiled.reflection,
            descriptor.vertex.compilation_options,
        )
        if !vertex_specialization_ok {
            return {}
        }
        vertex_subgroup, vertex_subgroup_ok := vk_subgroup_stage_options(
            device,
            descriptor.vertex.module,
            descriptor.vertex.entry_point,
            .Vertex,
            vertex_reflected,
            loc,
        )
        if !vertex_subgroup_ok {
            return {}
        }
        reflected_stages[reflected_count] = vertex_reflected
        reflected_count += 1
        vertex_stage := vk.PipelineShaderStageCreateInfo {
            sType               = .PIPELINE_SHADER_STAGE_CREATE_INFO,
            flags               = vertex_subgroup.flags,
            stage               = {.VERTEX},
            module              = vertex_module_impl.vk_shader_module,
            pName               = strings.clone_to_cstring(descriptor.vertex.entry_point, ta),
            pSpecializationInfo = vertex_specialization,
        }
        if vertex_subgroup.required_size != 0 {
            subgroup_infos[subgroup_info_count] =
                vk.PipelineShaderStageRequiredSubgroupSizeCreateInfo {
                    sType                =
                        .PIPELINE_SHADER_STAGE_REQUIRED_SUBGROUP_SIZE_CREATE_INFO,
                    requiredSubgroupSize = vertex_subgroup.required_size,
                }
            vertex_stage.pNext = &subgroup_infos[subgroup_info_count]
            subgroup_info_count += 1
        }
        append(&vk_shader_stages, vertex_stage)
    }

    if descriptor.fragment != nil {
        // The fragment stage is optional; alpha-to-coverage additionally
        // rejects a shader-written sample mask output.
        frag := descriptor.fragment
        fragment_module_impl := vk_shader_module_get_impl(frag.module, loc)
        fragment_reflected, fragment_reflected_ok := vk_reflected_stage_find(
            frag.module,
            frag.entry_point,
            .Fragment,
            .Fragment,
            loc,
        )
        if !fragment_reflected_ok {
            return {}
        }
        if !vk_render_pipeline_fragment_outputs_ok(
            device,
            fragment_reflected.entry,
            descriptor.multisample.alpha_to_coverage_enabled,
            loc,
        ) {
            return {}
        }
        reflected_stages[reflected_count] = fragment_reflected
        reflected_count += 1

        fragment_spec, fragment_spec_ok := vk_build_specialization_info(
            device,
            fragment_module_impl.compiled.reflection,
            frag.compilation_options,
        )
        if !fragment_spec_ok {
            return {}
        }
        fragment_subgroup_options, fragment_subgroup_ok := vk_subgroup_stage_options(
            device,
            frag.module,
            frag.entry_point,
            .Fragment,
            fragment_reflected,
            loc,
        )
        if !fragment_subgroup_ok {
            return {}
        }

        fragment_stage := vk.PipelineShaderStageCreateInfo {
            sType               = .PIPELINE_SHADER_STAGE_CREATE_INFO,
            flags               = fragment_subgroup_options.flags,
            stage               = {.FRAGMENT},
            module              = fragment_module_impl.vk_shader_module,
            pName               = strings.clone_to_cstring(frag.entry_point, ta),
            pSpecializationInfo = fragment_spec,
        }
        if fragment_subgroup_options.required_size != 0 {
            subgroup_infos[subgroup_info_count] =
                vk.PipelineShaderStageRequiredSubgroupSizeCreateInfo {
                    sType                =
                        .PIPELINE_SHADER_STAGE_REQUIRED_SUBGROUP_SIZE_CREATE_INFO,
                    requiredSubgroupSize = fragment_subgroup_options.required_size,
                }
            fragment_stage.pNext = &subgroup_infos[subgroup_info_count]
            subgroup_info_count += 1
        }
        append(&vk_shader_stages, fragment_stage)
    }

    // Vertex input state (empty for mesh pipelines).
    vk_vertex_input_state := vk.PipelineVertexInputStateCreateInfo {
        sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
    }
    if !has_mesh {
        // One binding description per declared vertex buffer, in slot order.
        vertex_bindings := make(
            [dynamic]vk.VertexInputBindingDescription,
            0,
            len(descriptor.vertex.buffers),
            ta,
        )
        // Attributes from every buffer are flattened into one list.
        vertex_attributes := make([dynamic]vk.VertexInputAttributeDescription, ta)

        for &buffer, binding in descriptor.vertex.buffers {
            append(&vertex_bindings, vk.VertexInputBindingDescription {
                binding   = u32(binding),
                stride    = u32(buffer.array_stride),
                inputRate = vk_conv_to_vertex_step_mode(buffer.step_mode),
            })

            reserve(&vertex_attributes, len(vertex_attributes) + len(buffer.attributes))
            for &attr in buffer.attributes {
                // Vulkan stores attribute offsets as u32. Shared validation
                // bounds an offset by the stride when the stride is non-zero,
                // but a zero-stride buffer can carry a larger offset that would
                // silently truncate here.
                if attr.offset > u64(max(u32)) {
                    gpu_report_validation_error(
                        device,
                        "vertex attribute offset exceeds the Vulkan backend limit",
                        loc,
                    )
                    return {}
                }
                append(&vertex_attributes, vk.VertexInputAttributeDescription {
                    location = attr.shader_location,
                    binding  = u32(binding),
                    format   = vk_conv_to_vertex_format(attr.format),
                    offset   = u32(attr.offset),
                })
            }
        }

        vk_vertex_input_state.vertexBindingDescriptionCount = u32(len(vertex_bindings))
        vk_vertex_input_state.pVertexBindingDescriptions = raw_data(vertex_bindings)
        vk_vertex_input_state.vertexAttributeDescriptionCount = u32(len(vertex_attributes))
        vk_vertex_input_state.pVertexAttributeDescriptions = raw_data(vertex_attributes)
    }

    // Topology and primitive restart come from the public primitive state.
    primitive := descriptor.primitive
    vk_input_assembly := vk.PipelineInputAssemblyStateCreateInfo {
        sType                  = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        topology               = vk_conv_to_primitive_topology(primitive.topology),
        // Restart applies to strip topologies when an index format is declared.
        primitiveRestartEnable = primitive.strip_index_format != .Undefined,
    }

    // Dynamic viewport and scissor are set when a render pass begins; the
    // static state still needs a count of one to be valid.
    vk_viewport_state := vk.PipelineViewportStateCreateInfo {
        sType         = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        viewportCount = 1,
        pViewports    = nil,
        scissorCount  = 1,
        pScissors     = nil,
    }

    // Stack storage for the optional conservative state. It lives in this
    // scope so `pNext` stays valid until `vkCreateGraphicsPipelines` returns.
    vk_conservative_state: vk.PipelineRasterizationConservativeStateCreateInfoEXT
    vk_rasterization_state := vk.PipelineRasterizationStateCreateInfo {
        sType                   = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        flags                   = {},
        // Unclipped depth disables clipping and clamps to [0, 1], which is
        // Vulkan's `depthClampEnable` behavior.
        depthClampEnable        = b32(primitive.unclipped_depth),
        // Even depth-only pipelines rasterize; fragments may only be discarded
        // by shader execution or the depth/stencil tests.
        rasterizerDiscardEnable = false,
        polygonMode             = vk_render_pipeline_polygon_mode(primitive.polygon_mode),
        cullMode                = vk_conv_to_cull_mode_flags(primitive.cull_mode),
        frontFace               = vk_conv_to_front_face(primitive.front_face),
        lineWidth               = 1.0,
    }
    if primitive.conservative {
        vk_conservative_state = vk.PipelineRasterizationConservativeStateCreateInfoEXT {
            sType                            =
                .PIPELINE_RASTERIZATION_CONSERVATIVE_STATE_CREATE_INFO_EXT,
            // WebGPU conservative rasterization is overestimation only, with no
            // extra overestimation margin.
            conservativeRasterizationMode    = .OVERESTIMATE,
            extraPrimitiveOverestimationSize = 0.0,
        }
        vk_rasterization_state.pNext = &vk_conservative_state
    }

    multisample := descriptor.multisample
    // A zero sample count means the default single-sample pipeline.
    if multisample.count == 0 {
        multisample.count = 1
    }
    vk_sample_mask := vk.SampleMask(multisample.mask)
    vk_multisample_state := vk.PipelineMultisampleStateCreateInfo {
        sType                 = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        rasterizationSamples  = vk_conv_to_sample_count_flags(multisample.count, loc),
        sampleShadingEnable   = false,
        minSampleShading      = 0.0,
        // Leaving the pointer nil enables every sample; only a restricted mask
        // needs a value passed through.
        pSampleMask           = multisample.mask != max(u32) ? &vk_sample_mask : nil,
        alphaToCoverageEnable = b32(multisample.alpha_to_coverage_enabled),
        alphaToOneEnable      = false,
    }

    // Depth/stencil state is omitted when the descriptor names no attachment.
    vk_depth_stencil_state: vk.PipelineDepthStencilStateCreateInfo
    has_depth_stencil: bool

    // Render-pass cache key: format, sample count, multiview mask and the
    // read-only flags determine compatibility; load/store and layout fields are
    // placeholders ignored by render-pass compatibility.
    rp_key: VK_Render_Pass_Key
    rp_key.sample_count = multisample.count
    rp_key.multiview_mask = descriptor.multiview_mask

    if descriptor.depth_stencil != nil {
        ds := descriptor.depth_stencil
        has_depth_stencil = true

        // A depth aspect is read-only without writes; stencil is read-only
        // when writes are masked off or only culled faces are mutable.
        depth_read_only := !ds.depth_write_enabled
        stencil_read_only := stencil_state_is_read_only(ds.stencil, primitive.cull_mode)

        // Translates one face's operations and enables stencil testing when the
        // face is not the default ignore state.
        set_stencil_state_ops :: proc(
            self: ^vk.PipelineDepthStencilStateCreateInfo,
            face_mask: vk.StencilFaceFlags,
            state: Stencil_Face_State,
        ) {
            // Translate each operation once and apply the same values to the
            // selected face slot.
            fail_op := vk_conv_to_stencil_op(state.fail_op)
            pass_op := vk_conv_to_stencil_op(state.pass_op)
            depth_fail_op := vk_conv_to_stencil_op(state.depth_fail_op)
            compare_op := vk_conv_to_compare_op(state.compare)

            stencil_test_enable :=
                self.stencilTestEnable ||
                fail_op != .KEEP ||
                pass_op != .KEEP ||
                depth_fail_op != .KEEP ||
                compare_op != .ALWAYS
            self.stencilTestEnable = b32(stencil_test_enable)

            // Only fill the face selected by the caller.
            if .FRONT in face_mask {
                self.front.failOp = fail_op
                self.front.passOp = pass_op
                self.front.depthFailOp = depth_fail_op
                self.front.compareOp = compare_op
            }
            if .BACK in face_mask {
                self.back.failOp = fail_op
                self.back.passOp = pass_op
                self.back.depthFailOp = depth_fail_op
                self.back.compareOp = compare_op
            }
        }

        // Normalize an omitted depth compare to `Always` before deciding whether
        // the depth test is enabled, matching the shared validation rules.
        depth_compare := ds.depth_compare
        if depth_compare == .Undefined {
            depth_compare = .Always
        }
        depth_compare_op := vk_conv_to_compare_op(depth_compare)

        vk_depth_stencil_state = {
            sType                 = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
            depthTestEnable       = b32(depth_compare != .Always || ds.depth_write_enabled),
            depthWriteEnable      = b32(ds.depth_write_enabled),
            depthCompareOp        = depth_compare_op,
            depthBoundsTestEnable = false,
            // Enabled below when either face actually tests or writes stencil.
            stencilTestEnable     = false,
            minDepthBounds        = 0.0,
            maxDepthBounds        = 1.0,
        }

        set_stencil_state_ops(&vk_depth_stencil_state, {.FRONT}, ds.stencil.front)
        set_stencil_state_ops(&vk_depth_stencil_state, {.BACK}, ds.stencil.back)

        // Masks apply to both faces; the reference value is dynamic state and
        // starts at zero at render-pass begin.
        vk_depth_stencil_state.front.compareMask = ds.stencil.read_mask
        vk_depth_stencil_state.front.writeMask = ds.stencil.write_mask
        vk_depth_stencil_state.back.compareMask = ds.stencil.read_mask
        vk_depth_stencil_state.back.writeMask = ds.stencil.write_mask
        vk_depth_stencil_state.front.reference = 0
        vk_depth_stencil_state.back.reference = 0

        // Depth bias is only enabled when at least one bias term is non-zero.
        if ds.bias.constant != 0 || ds.bias.clamp != 0 || ds.bias.slope_scale != 0 {
            vk_rasterization_state.depthBiasEnable = true
            vk_rasterization_state.depthBiasConstantFactor = f32(ds.bias.constant)
            vk_rasterization_state.depthBiasClamp = ds.bias.clamp
            vk_rasterization_state.depthBiasSlopeFactor = ds.bias.slope_scale
        }

        vk_ds_format := vk_conv_to_format(adapter_impl.caps, ds.format)

        // Pick the maintenance2 single-aspect layouts for partially read-only
        // depth/stencil attachments; the render-pass begin path uses the same
        // mapping from the read-only flags.
        ds_layout: vk.ImageLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL
        if depth_read_only && stencil_read_only {
            ds_layout = .DEPTH_STENCIL_READ_ONLY_OPTIMAL
        } else if depth_read_only {
            ds_layout = .DEPTH_READ_ONLY_STENCIL_ATTACHMENT_OPTIMAL
        } else if stencil_read_only {
            ds_layout = .DEPTH_ATTACHMENT_STENCIL_READ_ONLY_OPTIMAL
        }

        rp_key.depth_stencil = VK_Depth_Stencil_Attachment_Key {
            format           = vk_ds_format,
            layout           = ds_layout,
            // Compatibility placeholders: pipeline/render-pass compatibility
            // ignores initial and final layouts.
            final_layout     = ds_layout,
            // Compatibility placeholders for load/store operations.
            load_op          = .Load,
            store_op         = .Store,
            stencil_load_op  = .Load,
            stencil_store_op = .Store,
        }
        rp_key.depth_read_only = depth_read_only
        rp_key.stencil_read_only = stencil_read_only
    }

    // Optional color targets become blend attachment states and render-pass
    // color attachment keys.
    blend_states: [dynamic; MAX_COLOR_ATTACHMENTS]vk.PipelineColorBlendAttachmentState
    color_count := 0

    if descriptor.fragment != nil {
        frag := descriptor.fragment
        // Validation bounds the target count; the cap keeps direct internal
        // calls from overflowing the fixed-capacity arrays below.
        target_count := min(u32(len(frag.targets)), u32(MAX_COLOR_ATTACHMENTS))
        for &target in frag.targets[:target_count] {
            // Start with blending disabled and every channel written; a blend
            // state turns blending on and fills in its factors and operations.
            attachment := vk.PipelineColorBlendAttachmentState {
                blendEnable    = false,
                colorWriteMask = {.R, .G, .B, .A},
            }

            if target.blend != nil {
                color := target.blend.color
                alpha := target.blend.alpha
                attachment.blendEnable = true
                attachment.srcColorBlendFactor = vk_conv_to_blend_factor(color.src_factor, loc)
                attachment.dstColorBlendFactor = vk_conv_to_blend_factor(color.dst_factor, loc)
                attachment.colorBlendOp = vk_conv_to_blend_op(color.operation)
                attachment.srcAlphaBlendFactor = vk_conv_to_blend_factor(alpha.src_factor, loc)
                attachment.dstAlphaBlendFactor = vk_conv_to_blend_factor(alpha.dst_factor, loc)
                attachment.alphaBlendOp = vk_conv_to_blend_op(alpha.operation)
            }

            attachment.colorWriteMask = vk_conv_to_color_component_flags(target.write_mask)
            attachment_format := vk_conv_to_format(adapter_impl.caps, target.format)

            append(&blend_states, attachment)
            rp_key.colors[color_count] = VK_Color_Attachment_Key {
                format       = attachment_format,
                layout       = .COLOR_ATTACHMENT_OPTIMAL,
                // Compatibility placeholder, as for the load/store ops above.
                final_layout = .COLOR_ATTACHMENT_OPTIMAL,
                // Compatibility placeholders for the render-pass cache key.
                load_op      = .Load,
                store_op     = .Store,
            }
            color_count += 1
        }
    }

    // Logic operations are not exposed by the public pipeline state; each
    // attachment carries its own blend state in `pAttachments`.
    vk_color_blend_state := vk.PipelineColorBlendStateCreateInfo {
        sType           = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        logicOpEnable   = false,
        logicOp         = .COPY,
        attachmentCount = u32(len(blend_states)),
        pAttachments    = raw_data(blend_states[:]),
    }

    // Resolve and validate the pipeline layout before creating any cached
    // objects, so a mismatch leaves no partial state behind.
    resolved_layout, owns_layout, use_fallback, layout_ok :=
        vk_pipeline_layout_resolve_reflected(
            device,
            descriptor.layout,
            reflected_stages[:reflected_count],
            descriptor.label,
            loc,
        )
    if !layout_ok {
        return {}
    }

    // Get-or-create the compatible render pass from the device cache.
    vk_render_pass := vk_render_pass_cache_get_or_create(impl, &rp_key, loc)

    // Only state that actually changes is dynamic. Line width and depth bounds
    // stay at the pipeline defaults, so pass begin does not emit them.
    vk_dynamic_states := []vk.DynamicState {
        .VIEWPORT,
        .SCISSOR,
        .BLEND_CONSTANTS,
        .STENCIL_REFERENCE,
    }

    vk_dynamic_state := vk.PipelineDynamicStateCreateInfo {
        sType             = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        dynamicStateCount = u32(len(vk_dynamic_states)),
        pDynamicStates    = raw_data(vk_dynamic_states),
    }

    // Raw SPIR-V pipelines without reflection share the device's empty layout;
    // inferred layouts own their creation reference, and explicit layouts are
    // borrowed so the application may release its handle before the pipeline.
    vk_pipeline_layout: vk.PipelineLayout
    if use_fallback {
        vk_pipeline_layout = impl.vk_empty_pipeline_layout
    } else {
        layout_impl := vk_pipeline_layout_get_impl(resolved_layout, loc)
        vk_pipeline_layout = layout_impl.raw
        if !owns_layout {
            vk_pipeline_layout_borrow(descriptor.layout)
        }
    }

    create_info := vk.GraphicsPipelineCreateInfo {
        sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
        // Capture pipelines are not supported, so no capture flags are set.
        flags               = {},
        stageCount          = u32(len(vk_shader_stages)),
        pStages             = raw_data(vk_shader_stages[:]),
        pVertexInputState   = &vk_vertex_input_state,
        pInputAssemblyState = &vk_input_assembly,
        // No tessellation stage is exposed by the public API.
        pTessellationState  = {},
        pViewportState      = &vk_viewport_state,
        pRasterizationState = &vk_rasterization_state,
        pMultisampleState   = &vk_multisample_state,
        pDepthStencilState  = &vk_depth_stencil_state if has_depth_stencil else nil,
        pColorBlendState    = &vk_color_blend_state,
        pDynamicState       = &vk_dynamic_state,
        layout              = vk_pipeline_layout,
        renderPass          = vk_render_pass,
        subpass             = 0,
        // Pipeline derivatives are not exposed by the public API.
        basePipelineHandle  = {},
        basePipelineIndex   = {},
    }

    // Use the device's shared cache; a null cache handle is still valid when
    // cache creation failed during device setup.
    vk_pipeline: vk.Pipeline
    if res := vk.CreateGraphicsPipelines(
        impl.vk_device,
        impl.pipeline_cache,
        1,
        &create_info,
        nil,
        &vk_pipeline,
    ); res != .SUCCESS {
        // Release the layout ownership or borrow before reporting the failure so
        // a failed creation leaves nothing stranded.
        if owns_layout {
            vk_pipeline_layout_release(resolved_layout, loc)
        } else if !use_fallback {
            vk_pipeline_layout_drop_borrow(descriptor.layout, loc)
        }
        vk_try(device, res, "vkCreateGraphicsPipelines", loc)
        return {}
    }

    pipeline_impl := VK_Render_Pipeline_Impl {
        device          = device,
        layout          = resolved_layout,
        vk_pipeline     = vk_pipeline,
        is_empty_layout = use_fallback,
        owns_layout     = owns_layout,
        multiview_mask  = descriptor.multiview_mask,
    }
    // Mirror the target formats and depth/stencil metadata used by draw-time
    // compatibility checks in the render pass and bundle encoders.
    if descriptor.fragment != nil {
        pipeline_impl.color_count = u32(color_count)
        for target, i in descriptor.fragment.targets[:pipeline_impl.color_count] {
            pipeline_impl.color_formats[i] = target.format
        }
    }
    if descriptor.depth_stencil != nil {
        ds := descriptor.depth_stencil
        pipeline_impl.has_depth_stencil = true
        pipeline_impl.depth_format = ds.format
        pipeline_impl.depth_read_only = !ds.depth_write_enabled
        pipeline_impl.stencil_read_only = stencil_state_is_read_only(
            ds.stencil,
            descriptor.primitive.cull_mode,
        )
    }
    pipeline_impl.sample_count = max(u32(1), descriptor.multisample.count)
    pipeline_impl.topology = descriptor.primitive.topology
    pipeline_impl.strip_index_format = descriptor.primitive.strip_index_format
    pipeline_impl.is_mesh = has_mesh
    pipeline_impl.has_task = has_mesh && has_task

    // Remember each declared vertex slot's layout for draw-time buffer-size
    // validation; slots without attributes impose no binding requirement.
    for buffer, slot in descriptor.vertex.buffers {
        if slot >= MAX_VERTEX_BUFFERS || len(buffer.attributes) == 0 {
            continue
        }
        pipeline_impl.vertex_mask |= 1 << u32(slot)
        pipeline_impl.vertex_stride[slot] = buffer.array_stride
        pipeline_impl.vertex_step[slot] = buffer.step_mode
        last := u64(0)
        for attr in buffer.attributes {
            attr_end := attr.offset + u64(vertex_format_size(attr.format))
            last = max(last, attr_end)
        }
        pipeline_impl.vertex_last[slot] = last
    }

    _, render_pipeline_handle := add_impl(&impl.render_pipelines, pipeline_impl)
    vk_label_set(
        &impl.labels,
        .Render_Pipeline,
        pack_handle(render_pipeline_handle),
        descriptor.label,
    )

    return new_handle(Render_Pipeline, device, render_pipeline_handle)
}

/*
Creates a render pipeline and reports the result through a callback.

Vulkan pipeline creation happens on the calling thread, so the work is done
before this returns and the returned `Future` is already empty/complete. When
`callback_info.callback` is set it runs synchronously with `.Success` and the
new pipeline, or with `.Validation_Error` and an empty handle on failure. With
no callback, a successfully created pipeline is released immediately so it
cannot leak.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Public render-pipeline description.
- `callback_info`: Callback and user data receiving the result.
- `loc`: Caller location forwarded to creation.

Returns:

- An empty, already-complete `Future`.
*/
@(require_results)
vk_create_render_pipeline_async :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    callback_info: Create_Render_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    pipeline := vk_create_render_pipeline(device, descriptor, loc)

    if callback_info.callback != nil {
        // Creation is synchronous, so report the final status immediately.
        status := pipeline == {} ? Create_Pipeline_Async_Status.Validation_Error : .Success
        callback_info.callback(
            status,
            pipeline,
            "",
            callback_info.userdata1,
            callback_info.userdata2,
        )
    } else if pipeline != {} {
        // No callback to hand the pipeline to; do not leak it.
        vk_render_pipeline_release(pipeline, loc)
    }

    // Vulkan pipeline creation is synchronous here; the work is already done.
    return {}
}

/*
Returns the shared `_Render_Pipeline_Impl` portion of a render pipeline.

This is the hook wired into the generic instance dispatch so core code can read
the device, layout and target metadata without depending on Vulkan fields.

Inputs:

- `render_pipeline`: Public render-pipeline handle to resolve.
- `loc`: Caller location reported by the lookup assertion.

Returns:

- The live `_Render_Pipeline_Impl` for `render_pipeline`.
*/
@(require_results)
vk_render_pipeline_get_internal_impl :: #force_inline proc "contextless" (
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^_Render_Pipeline_Impl {
    return &vk_render_pipeline_get_impl(render_pipeline, loc).base
}

/*
Resolves `render_pipeline` to its Vulkan implementation.

Panics for a zero handle, an invalid device or a handle that is no longer live.
Callers that may see stale handles, such as descriptor validation and release,
should probe the table with `dhm_get_if_valid` instead.

Inputs:

- `render_pipeline`: Public render-pipeline handle to resolve.
- `loc`: Caller location reported by the lookup assertion.

Returns:

- The live `VK_Render_Pipeline_Impl` for `render_pipeline`.
*/
@(require_results)
vk_render_pipeline_get_impl :: #force_inline proc "contextless" (
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^VK_Render_Pipeline_Impl {
    device_impl := vk_device_get_impl(render_pipeline.device, loc)
    return get_handle_impl(&device_impl.render_pipelines, render_pipeline.handle, loc)
}

/*
Returns the bind group layout at `group_index` for a pipeline.

Pipelines with a default layout expose the child layouts inferred from shader
reflection, while pipelines with an explicit layout expose the child layouts
declared on that layout. An index at or above `max_bind_groups` is reported as
a validation error; an index inside the device limit but past the layout's
declared groups returns an empty handle.

Inputs:

- `render_pipeline`: Public render-pipeline handle.
- `group_index`: Bind group index to query.
- `loc`: Caller location forwarded to validation and layout lookup.

Returns:

- The matching `Bind_Group_Layout`, or `{}` when the index has no layout.
*/
@(require_results)
vk_render_pipeline_get_bind_group_layout :: proc(
    render_pipeline: Render_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := vk_render_pipeline_get_impl(render_pipeline, loc)
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    // Raw SPIR-V pipelines without a layout have no child layouts to expose.
    if impl.layout == {} {
        return {}
    }

    layout_impl := vk_pipeline_layout_get_impl(impl.layout, loc)
    if group_index >= layout_impl.bind_group_layout_count {
        return {}
    }
    return layout_impl.bind_group_layouts[group_index]
}

/*
Returns the render pipeline's debug label.

The string is borrowed from the device's label store and stays valid until the
label is replaced, the pipeline is released, or the device is destroyed.

Inputs:

- `render_pipeline`: Public render-pipeline handle.
- `loc`: Caller location reported by the lookup assertion.

Returns:

- The stored debug label, or `""` when none was set.
*/
vk_render_pipeline_get_label :: proc(
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> string {
    impl := vk_render_pipeline_get_impl(render_pipeline, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Render_Pipeline, pack_handle(impl.handle))
}

/*
Replaces the render pipeline's debug label.

The label store clones the new text, and the same name is mirrored onto the
native Vulkan pipeline for debug utils when the extension is available.

Inputs:

- `render_pipeline`: Public render-pipeline handle.
- `label`: New debug label; the pipeline keeps its own copy.
- `loc`: Caller location forwarded to label storage and debug naming.
*/
vk_render_pipeline_set_label :: proc(
    render_pipeline: Render_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := vk_render_pipeline_get_impl(render_pipeline, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Update the host-side label store, then mirror it onto the Vulkan object.
    vk_label_set(&device_impl.labels, .Render_Pipeline, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(&device_impl.fp, .PIPELINE, impl.vk_pipeline, label, loc)
}

/*
Increments the render pipeline's shared reference count.

The reference keeps the handle-table entry alive so callers can share a
`Render_Pipeline` without copying its implementation.

Inputs:

- `render_pipeline`: Public render-pipeline handle.
- `loc`: Caller location reported by the lookup assertion.
*/
vk_render_pipeline_add_ref :: proc(render_pipeline: Render_Pipeline, loc := #caller_location) {
    impl := vk_render_pipeline_get_impl(render_pipeline, loc)
    add_ref(impl, loc)
}

/*
Drops one reference to a render pipeline and tears it down at zero.

Zero or already-retired handles are ignored, matching the other backends and
making cleanup paths safe. On the last reference the Vulkan pipeline is queued
for deferred destruction first, then the inferred layout is released or the
explicit layout borrow is dropped, so the pipeline is always destroyed before
the layout it was created with, including the synchronous no-submission drain.
The label and handle-table entry are removed immediately.

Inputs:

- `render_pipeline`: Public render-pipeline handle to release.
- `loc`: Caller location forwarded to lookups, layout release and deferred
  deletion.
*/
vk_render_pipeline_release :: proc(render_pipeline: Render_Pipeline, loc := #caller_location) {
    // A zero handle names no live pipeline.
    if render_pipeline == {} {
        return
    }
    device_impl := vk_device_get_impl(render_pipeline.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.render_pipelines,
        unpack_handle(VK_Render_Pipeline_Handle, render_pipeline.handle),
    )
    // A released or unknown handle has no entry left to tear down.
    if impl == nil {
        return
    }
    if release_ref(impl) {
        // Queue the pipeline before releasing its layout. When no submission has
        // been acquired the deferred queue drains synchronously, and Vulkan
        // requires pipelines to be destroyed before the layouts they use.
        resource: VK_Deferred_Resource = impl.vk_pipeline
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
        if impl.owns_layout {
            vk_pipeline_layout_release(impl.layout, loc)
        } else if !impl.is_empty_layout {
            vk_pipeline_layout_drop_borrow(impl.layout, loc)
        }
        vk_label_remove(&device_impl.labels, .Render_Pipeline, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.render_pipelines, impl.handle)
    }
}
