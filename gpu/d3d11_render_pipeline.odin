#+build windows
#+vet explicit-allocators
package gpu

import hm "core:container/handle_map"
import "core:strings"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

/*
D3D11 render pipeline creation, shader/state caching and lifetime management.

Pipelines compile vertex/fragment shader variants against an optional layout,
build D3D11 input layouts, blend/rasterizer/depth-stencil states and topology
metadata, cache stage masks and fragment UAV groups, and expose bind-group-layout
lookup plus label and reference-count APIs.
*/

/*
Handle identifying a render pipeline in the D3D11 device table.
*/
D3D11_Render_Pipeline_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 render pipelines.
*/
D3D11_DHM_Render_Pipelines   :: DHM_Resource(
    D3D11_Render_Pipeline_Impl,
    D3D11_Render_Pipeline_Handle,
)

/*
State for one D3D11 render pipeline.

Retains shader modules and layout, caches native shader/state objects, topology
and sample metadata, per-group stage masks and fragment UAV group bits.
*/
D3D11_Render_Pipeline_Impl :: struct {
    // Shared render-pipeline metadata: device, layout, color/depth formats,
    // sample count, topology and vertex layout.
    using base:            _Render_Pipeline_Impl,
    // Key of this pipeline in the device render pipeline table.
    handle:                D3D11_Render_Pipeline_Handle,
    // Owned debug label text.
    label:                 string,
    // Native vertex shader used for draws.
    vertex_shader:         ^d3d11.IVertexShader,
    // Native pixel shader, or nil for depth-only pipelines.
    pixel_shader:          ^d3d11.IPixelShader,
    // Retained vertex shader module.
    vertex_module:         Shader_Module,
    // Retained fragment shader module, or empty when no fragment stage exists.
    fragment_module:       Shader_Module,
    // Cached compiled vertex shader metadata.
    vertex_compiled:       ^D3D11_Compiled_Shader,
    // Cached compiled fragment shader metadata, or nil.
    fragment_compiled:     ^D3D11_Compiled_Shader,
    // Native input layout, or nil when the vertex shader has no inputs.
    input_layout:          ^d3d11.IInputLayout,
    // Native blend state.
    blend_state:           ^d3d11.IBlendState,
    // Native rasterizer state.
    rasterizer_state:      ^d3d11.IRasterizerState,
    // Native depth-stencil state.
    depth_stencil_state:   ^d3d11.IDepthStencilState,
    // Native primitive topology derived from the descriptor.
    d3d_topology:          d3d11.PRIMITIVE_TOPOLOGY,
    // Multisample coverage mask.
    sample_mask:           u32,
    // Whether depth writes are enabled.
    depth_write_enabled:   bool,
    // Whether stencil writes are enabled.
    stencil_write_enabled: bool,
    // Resolved pipeline layout implementation, or nil for the empty layout.
    layout_impl:           ^D3D11_Pipeline_Layout_Impl,
    // Per bind group bitmask of shader stages using it (1=VS, 2=PS) and
    // groups with fragment UAV bindings (part of render-target state).
    group_stage_mask:      [MAX_BIND_GROUPS]u8,
    fragment_uav_groups:   u32,
}

/*
Resolves a render pipeline handle to its D3D11 implementation.

Inputs:

- `render_pipeline`: Pipeline handle to look up.

Returns:

- Pointer to the live `D3D11_Render_Pipeline_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
d3d11_render_pipeline_get_impl :: #force_inline proc "contextless" (
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^D3D11_Render_Pipeline_Impl {
    // Resolve through the owning device's render pipeline table.
    device_impl := d3d11_device_get_impl(render_pipeline.device, loc)
    return get_handle_impl(&device_impl.render_pipelines, render_pipeline.handle, loc)
}

/*
Returns the shared `_Render_Pipeline_Impl` portion of a pipeline.

Inputs:

- `render_pipeline`: Pipeline handle to resolve.

Returns:

- Pointer to the shared render-pipeline header.

Note:

- Panics through `d3d11_render_pipeline_get_impl` when invalid.
*/
@(require_results)
d3d11_render_pipeline_get_internal_impl :: proc "contextless" (
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^_Render_Pipeline_Impl {
    // The shared pipeline header is embedded in the D3D11 implementation.
    return &d3d11_render_pipeline_get_impl(render_pipeline, loc).base
}

/*
Reports whether a stencil face requires stencil testing.

Inputs:

- `face`: Stencil face state.

Returns:

- `true` when the normalized compare is non-Always or any operation is non-Keep.

Note:

- Undefined compare functions normalize to Always.
*/
@(private = "file")
d3d11_stencil_face_is_active :: proc(face: Stencil_Face_State) -> bool {
    // Undefined compare normalizes to Always for enablement checks.
    cmp := face.compare
    if cmp == .Undefined {
        cmp = .Always
    }
    return(
        cmp != .Always ||
        face.fail_op != .Keep ||
        face.depth_fail_op != .Keep ||
        face.pass_op != .Keep \
    )
}

/*
Reports whether either stencil face enables stencil operations.

Inputs:

- `stencil`: Stencil state containing front and back faces.

Returns:

- `true` when either face requires stencil testing.
*/
@(private = "file")
stencil_state_is_enabled_d3d11 :: proc(stencil: Stencil_State) -> bool {
    // Either face requiring stencil work enables stencil state.
    return(
        d3d11_stencil_face_is_active(stencil.front) ||
        d3d11_stencil_face_is_active(stencil.back) \
    )
}

/*
Releases locally created pipeline COM objects in reverse dependency order.

Inputs:

- `vs`: Vertex shader COM object, or `nil`.
- `ps`: Pixel shader COM object, or `nil`.
- `il`: Input layout COM object, or `nil`.
- `bs`: Blend state COM object, or `nil`.
- `rs`: Rasterizer state COM object, or `nil`.
- `dss`: Depth-stencil state COM object, or `nil`.

Note:

- Every non-nil object is released; used for creation-failure cleanup.
*/
@(private = "file")
d3d11_pipeline_release_local_coms :: proc(
    vs: ^d3d11.IVertexShader,
    ps: ^d3d11.IPixelShader,
    il: ^d3d11.IInputLayout,
    bs: ^d3d11.IBlendState,
    rs: ^d3d11.IRasterizerState,
    dss: ^d3d11.IDepthStencilState,
) {
    // Release in reverse creation order, skipping nil objects.
    if dss != nil {dss->Release()}
    if rs != nil {rs->Release()}
    if bs != nil {bs->Release()}
    if il != nil {il->Release()}
    if ps != nil {ps->Release()}
    if vs != nil {vs->Release()}
}

/*
Creates a D3D11 render pipeline from a descriptor.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Render pipeline descriptor with shaders, vertex buffers,
  primitive/depth-stencil/multisample state and optional layout.

Returns:

- A new `Render_Pipeline` handle, or `{}` on validation/creation failure.

Note:

- Rejects point polygon mode, missing/invalid compiled shaders, fragment UAV
  slots overlapping color attachments and unsupported conservative rasterization.
- Builds the input layout from vertex shader reflection, creates blend/
  rasterizer/depth-stencil states, caches stage masks/UAV groups and retains the
  shader modules and optional layout.
*/
d3d11_create_render_pipeline :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    loc := #caller_location,
) -> Render_Pipeline {
    // Use scratch storage for temporary input-layout descriptors and names.
    device_impl := d3d11_device_get_impl(device, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Normalize sample count and reject unsupported polygon mode.
    sample_count := max(u32(1), descriptor.multisample.count)

    if descriptor.primitive.polygon_mode == .Point {
        gpu_report_validation_error(device, "polygon mode point is not supported", loc)
        return {}
    }

    // Resolve the optional layout and compile the vertex shader variant.
    layout_handle := descriptor.layout
    is_empty_layout := descriptor.layout == {}
    layout_impl: ^D3D11_Pipeline_Layout_Impl
    if !is_empty_layout {
        layout_impl = d3d11_pipeline_layout_get_impl(descriptor.layout, loc)
    }

    vertex_module := d3d11_shader_module_get_impl(descriptor.vertex.module, loc)
    owns_inferred_layout := false
    if is_empty_layout {
        stages: [2]Pipeline_Layout_Inferred_Stage
        stage_count := 0
        needed := false
        can_infer := !(vertex_module.is_package &&
            len(descriptor.vertex.compilation_options.constants) > 0)
        vs_inferred, vs_inferred_ok := d3d11_shader_module_inferred_stage(
            vertex_module,
            .Vertex,
            descriptor.vertex.entry_point,
            loc,
        )
        if vs_inferred_ok {
            stages[0] = vs_inferred
            stage_count = 1
            needed = len(vs_inferred.bindings) > 0 || vs_inferred.immediate_size > 0
        } else {
            can_infer = false
        }
        if fragment := descriptor.fragment; fragment != nil {
            fragment_module := d3d11_shader_module_get_impl(fragment.module, loc)
            if fragment_module.is_package &&
               len(fragment.compilation_options.constants) > 0 {
                can_infer = false
            }
            ps_inferred, ps_inferred_ok := d3d11_shader_module_inferred_stage(
                fragment_module,
                .Fragment,
                fragment.entry_point,
                loc,
            )
            if ps_inferred_ok {
                stages[1] = ps_inferred
                stage_count = 2
                needed = needed ||
                    len(ps_inferred.bindings) > 0 ||
                    ps_inferred.immediate_size > 0
            } else {
                can_infer = false
            }
        }
        if can_infer && needed {
            inferred := pipeline_layout_infer(
                device,
                stages[:stage_count],
                {
                    label           = descriptor.label,
                    keep_child_refs = false,
                },
                loc,
            )
            if inferred == {} {
                return {}
            }
            layout_handle = inferred
            is_empty_layout = false
            layout_impl = d3d11_pipeline_layout_get_impl(inferred, loc)
            owns_inferred_layout = true
        }
    }
    defer if owns_inferred_layout {
        d3d11_pipeline_layout_release(layout_handle, loc)
    }

    compiled_vs, vs_msg, vs_ok := d3d11_shader_module_get_compiled_shader_with_constants(
        vertex_module,
        .Vertex,
        layout_impl,
        descriptor.vertex.entry_point,
        descriptor.vertex.compilation_options.constants,
        loc,
    )
    if !vs_ok {
        gpu_report_validation_error(device, vs_msg, loc)
        return {}
    }

    // Compile the optional fragment shader and check UAV/color overlap.
    compiled_ps: ^D3D11_Compiled_Shader
    if descriptor.fragment != nil {
        fragment := descriptor.fragment
        fragment_module := d3d11_shader_module_get_impl(fragment.module, loc)
        ps, ps_msg, ps_ok := d3d11_shader_module_get_compiled_shader_with_constants(
            fragment_module,
            .Fragment,
            layout_impl,
            fragment.entry_point,
            fragment.compilation_options.constants,
            loc,
        )
        if !ps_ok {
            gpu_report_validation_error(device, ps_msg, loc)
            return {}
        }
        compiled_ps = ps
        if compiled_ps != nil {
            color_count := u32(len(fragment.targets))
            for binding in compiled_ps.bindings {
                if binding.class == .Uav && binding.slot < color_count {
                    gpu_report_validation_error(
                        device,
                        "DXBC fragment UAV register slots overlap color attachments",
                        loc,
                    )
                    return {}
                }
            }
        }
    }

    // Build input layout from vertex shader reflection paired by shader_location.
    input_elements := make([dynamic]d3d11.INPUT_ELEMENT_DESC, 0, 16, ta)

    // Match descriptor attributes to vertex inputs and track covered parameters.
    input_count := len(compiled_vs.inputs)
    covered := make([]bool, input_count, ta)
    for buffer, slot in descriptor.vertex.buffers {
        if slot >= MAX_VERTEX_BUFFERS {
            continue
        }
        for attr in buffer.attributes {
            location_index := int(attr.shader_location)
            param_index := -1
            for param_entry, idx in compiled_vs.inputs {
                if param_entry.has_shader_location {
                    if param_entry.shader_location == attr.shader_location {
                        param_index = idx
                        break
                    }
                } else if idx == location_index {
                    param_index = idx
                    break
                }
            }
            if param_index < 0 || param_index >= input_count || covered[param_index] {
                continue
            }
            covered[param_index] = true
            param := compiled_vs.inputs[param_index]
            element: d3d11.INPUT_ELEMENT_DESC
            element.SemanticName = strings.clone_to_cstring(param.semantic_name, ta)
            element.SemanticIndex = param.semantic_index
            element.Format = d3d11_conv_to_vertex_format(attr.format)
            element.InputSlot = u32(slot)
            element.AlignedByteOffset = u32(attr.offset)
            if buffer.step_mode == .Instance {
                element.InputSlotClass = .INSTANCE_DATA
                element.InstanceDataStepRate = 1
            } else {
                element.InputSlotClass = .VERTEX_DATA
                element.InstanceDataStepRate = 0
            }
            append(&input_elements, element)
        }
    }
    // Synthesize default R32 formats for vertex inputs without descriptor data.
    for i in 0 ..< input_count {
        if covered[i] {
            continue
        }
        param := compiled_vs.inputs[i]
        component_count := 0
        for bit in 0 ..< 4 {
            if param.mask & (1 << u8(bit)) != 0 {
                component_count += 1
            }
        }
        if component_count == 0 {
            component_count = 1
        }
        format := dxgi.FORMAT.UNKNOWN
        switch param.component_type {
        case .FLOAT32:
            switch component_count {
            case 1:
                format = .R32_FLOAT
            case 2:
                format = .R32G32_FLOAT
            case 3:
                format = .R32G32B32_FLOAT
            case 4:
                format = .R32G32B32A32_FLOAT
            }
        case .UINT32:
            switch component_count {
            case 1:
                format = .R32_UINT
            case 2:
                format = .R32G32_UINT
            case 3:
                format = .R32G32B32_UINT
            case 4:
                format = .R32G32B32A32_UINT
            }
        case .SINT32:
            switch component_count {
            case 1:
                format = .R32_SINT
            case 2:
                format = .R32G32_SINT
            case 3:
                format = .R32G32B32_SINT
            case 4:
                format = .R32G32B32A32_SINT
            }
        case .UNKNOWN:
            format = .R32G32B32A32_FLOAT
        }
        if format == .UNKNOWN {
            format = .R32G32B32A32_FLOAT
        }
        element: d3d11.INPUT_ELEMENT_DESC
        element.SemanticName = strings.clone_to_cstring(param.semantic_name, ta)
        element.SemanticIndex = param.semantic_index
        element.Format = format
        element.InputSlot = 0
        element.AlignedByteOffset = 0
        element.InputSlotClass = .VERTEX_DATA
        element.InstanceDataStepRate = 0
        append(&input_elements, element)
    }

    // Create the input layout when the vertex shader declares inputs.
    input_layout: ^d3d11.IInputLayout
    if len(input_elements) > 0 {
        il_hr := device_impl.d3d_device->CreateInputLayout(
            raw_data(input_elements),
            u32(len(input_elements)),
            raw_data(compiled_vs.bytecode),
            len(compiled_vs.bytecode),
            &input_layout,
        )
        if il_hr != win32.S_OK {
            gpu_report_validation_error(device, "failed to create input layout", loc)
            return {}
        }
    }

    // Translate per-target blend state and write masks.
    blend_desc: d3d11.BLEND_DESC
    blend_desc.AlphaToCoverageEnable = win32.BOOL(descriptor.multisample.alpha_to_coverage_enabled)
    blend_desc.IndependentBlendEnable = true
    if descriptor.fragment != nil {
        targets := descriptor.fragment.targets
        for target, i in targets {
            if i >= MAX_COLOR_ATTACHMENTS {
                break
            }
            rt := &blend_desc.RenderTarget[i]
            rt.RenderTargetWriteMask = d3d11_conv_to_color_write_mask(target.write_mask)
            if target.blend == nil {
                continue
            }
            blend := target.blend
            rt.BlendEnable = true
            rt.SrcBlend = d3d11_conv_to_blend(blend.color.src_factor)
            if d3d11_format_component_count(target.format, loc) < 4 && rt.SrcBlend == .DEST_ALPHA {
                rt.SrcBlend = .ONE
            }
            rt.DestBlend = d3d11_conv_to_blend(blend.color.dst_factor)
            rt.BlendOp = d3d11_conv_to_blend_op(blend.color.operation)
            rt.SrcBlendAlpha = d3d11_conv_to_blend_alpha(blend.alpha.src_factor)
            rt.DestBlendAlpha = d3d11_conv_to_blend_alpha(blend.alpha.dst_factor)
            rt.BlendOpAlpha = d3d11_conv_to_blend_op(blend.alpha.operation)
        }
    }
    // Create the blend state; release the possibly-nil input layout on failure.
    blend_state: ^d3d11.IBlendState
    if device_impl.d3d_device->CreateBlendState(&blend_desc, &blend_state) != win32.S_OK {
        d3d11_pipeline_release_local_coms(nil, nil, input_layout, nil, nil, nil)
        gpu_report_validation_error(device, "failed to create blend state", loc)
        return {}
    }

    // Translate primitive state, depth bias and rasterizer settings.
    primitive := descriptor.primitive
    bias: Depth_Bias_State
    if descriptor.depth_stencil != nil {
        bias = descriptor.depth_stencil.bias
    }
    // D3D11 documents MultisampleEnable as only selecting the line algorithm on
    // feature level 10.1+, but NVIDIA's D3D11 driver can make MSAA triangle
    // depth results nondeterministic when it is set. Keep it enabled only for
    // line topologies, which still need quadrilateral line antialiasing.
    is_line_topology :=
        primitive.topology == .Line_List || primitive.topology == .Line_Strip
    multisample_enable := win32.BOOL(sample_count > 1 && is_line_topology)
    rasterizer_state: ^d3d11.IRasterizerState
    if primitive.conservative {
        if device_impl.d3d_device3 == nil {
            d3d11_pipeline_release_local_coms(
                nil,
                nil,
                input_layout,
                blend_state,
                nil,
                nil,
            )
            gpu_report_validation_error(
                device,
                "conservative rasterization is not available on this D3D11 device",
                loc,
            )
            return {}
        }
        rasterizer_desc2 := D3D11_RASTERIZER_DESC2 {
            FillMode              = d3d11_conv_to_fill_mode(primitive.polygon_mode),
            CullMode              = d3d11_conv_to_cull_mode(primitive.cull_mode),
            FrontCounterClockwise = primitive.front_face == .CCW,
            DepthBias             = bias.constant,
            DepthBiasClamp        = bias.clamp,
            SlopeScaledDepthBias  = bias.slope_scale,
            DepthClipEnable       = !primitive.unclipped_depth,
            ScissorEnable         = true,
            MultisampleEnable     = multisample_enable,
            AntialiasedLineEnable = false,
            ForcedSampleCount     = 0,
            ConservativeRaster    = .ON,
        }
        state2: ^D3D11_IRasterizerState2
        hr := device_impl.d3d_device3->CreateRasterizerState2(&rasterizer_desc2, &state2)
        if hr != win32.S_OK || state2 == nil {
            d3d11_pipeline_release_local_coms(
                nil,
                nil,
                input_layout,
                blend_state,
                nil,
                nil,
            )
            gpu_report_validation_error(
                device,
                "failed to create conservative rasterizer state",
                loc,
            )
            return {}
        }
        rasterizer_state = cast(^d3d11.IRasterizerState)state2
    } else {
        rast_desc := d3d11.RASTERIZER_DESC {
            FillMode              = d3d11_conv_to_fill_mode(primitive.polygon_mode),
            CullMode              = d3d11_conv_to_cull_mode(primitive.cull_mode),
            FrontCounterClockwise = primitive.front_face == .CCW,
            DepthBias             = bias.constant,
            DepthBiasClamp        = bias.clamp,
            SlopeScaledDepthBias  = bias.slope_scale,
            DepthClipEnable       = !primitive.unclipped_depth,
            ScissorEnable         = true,
            MultisampleEnable     = multisample_enable,
            AntialiasedLineEnable = false,
        }
        if device_impl.d3d_device->CreateRasterizerState(&rast_desc, &rasterizer_state) !=
           win32.S_OK {
            d3d11_pipeline_release_local_coms(
                nil,
                nil,
                input_layout,
                blend_state,
                nil,
                nil,
            )
            gpu_report_validation_error(device, "failed to create rasterizer state", loc)
            return {}
        }
    }

    // Translate depth/stencil compare, write and stencil face state.
    ds_desc: d3d11.DEPTH_STENCIL_DESC
    if descriptor.depth_stencil != nil {
        ds := descriptor.depth_stencil
        depth_compare := ds.depth_compare
        if depth_compare == .Undefined {
            depth_compare = .Always
        }
        ds_desc.DepthEnable = win32.BOOL(depth_compare != .Always || ds.depth_write_enabled)
        ds_desc.DepthWriteMask = ds.depth_write_enabled ? .ALL : .ZERO
        ds_desc.DepthFunc = d3d11_conv_to_compare_function(depth_compare)
        if stencil_state_is_enabled_d3d11(ds.stencil) {
            ds_desc.StencilEnable = true
            ds_desc.StencilReadMask = u8(ds.stencil.read_mask)
            ds_desc.StencilWriteMask = u8(ds.stencil.write_mask)
            ds_desc.FrontFace.StencilFunc = d3d11_conv_to_compare_function(
                ds.stencil.front.compare,
            )
            ds_desc.FrontFace.StencilFailOp = d3d11_conv_to_stencil_op(ds.stencil.front.fail_op)
            ds_desc.FrontFace.StencilDepthFailOp = d3d11_conv_to_stencil_op(
                ds.stencil.front.depth_fail_op,
            )
            ds_desc.FrontFace.StencilPassOp = d3d11_conv_to_stencil_op(ds.stencil.front.pass_op)
            ds_desc.BackFace.StencilFunc = d3d11_conv_to_compare_function(ds.stencil.back.compare)
            ds_desc.BackFace.StencilFailOp = d3d11_conv_to_stencil_op(ds.stencil.back.fail_op)
            ds_desc.BackFace.StencilDepthFailOp = d3d11_conv_to_stencil_op(
                ds.stencil.back.depth_fail_op,
            )
            ds_desc.BackFace.StencilPassOp = d3d11_conv_to_stencil_op(ds.stencil.back.pass_op)
        }
    }
    // Create the depth-stencil state, cleaning up earlier states on failure.
    depth_stencil_state: ^d3d11.IDepthStencilState
    if device_impl.d3d_device->CreateDepthStencilState(&ds_desc, &depth_stencil_state) !=
       win32.S_OK {
        d3d11_pipeline_release_local_coms(
            nil,
            nil,
            input_layout,
            blend_state,
            rasterizer_state,
            nil,
        )
        gpu_report_validation_error(device, "failed to create depth/stencil state", loc)
        return {}
    }

    // Build per-group stage masks and fragment UAV group bits from bindings.
    group_stage_mask: [MAX_BIND_GROUPS]u8
    fragment_uav_groups: u32
    for binding in compiled_vs.bindings {
        if binding.group < MAX_BIND_GROUPS {
            group_stage_mask[binding.group] |= 1
        }
    }
    if compiled_ps != nil {
        for binding in compiled_ps.bindings {
            if binding.group < MAX_BIND_GROUPS {
                group_stage_mask[binding.group] |= 2
                if binding.class == .Uav {
                    fragment_uav_groups |= 1 << binding.group
                }
            }
        }
    }

    // Publish the pipeline with its native shader/state objects and metadata.
    pipeline_impl, pipeline_handle := add_impl(
        &device_impl.render_pipelines,
        D3D11_Render_Pipeline_Impl {
            base = _Render_Pipeline_Impl {
                device                  = device,
                layout                  = layout_handle,
                is_empty_layout         = is_empty_layout,
                requires_blend_constant = _render_pipeline_uses_blend_constant(descriptor),
            },
            vertex_shader = compiled_vs.vertex_shader,
            pixel_shader = compiled_ps != nil ? compiled_ps.pixel_shader : nil,
            vertex_module = descriptor.vertex.module,
            fragment_module = descriptor.fragment != nil ? descriptor.fragment.module : {},
            vertex_compiled = compiled_vs,
            fragment_compiled = compiled_ps,
            input_layout = input_layout,
            blend_state = blend_state,
            rasterizer_state = rasterizer_state,
            depth_stencil_state = depth_stencil_state,
            d3d_topology = d3d11_conv_to_primitive_topology(primitive.topology, loc),
            sample_mask = descriptor.multisample.mask,
            layout_impl = layout_impl,
            group_stage_mask = group_stage_mask,
            fragment_uav_groups = fragment_uav_groups,
        },
    )
    // Clone the label, retain shader modules/layout and populate offline metadata.
    pipeline_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    if descriptor.layout != {} {
        d3d11_pipeline_layout_add_ref(descriptor.layout, loc)
    }
    owns_inferred_layout = false
    d3d11_shader_module_add_ref(descriptor.vertex.module, loc)
    if descriptor.fragment != nil {
        d3d11_shader_module_add_ref(descriptor.fragment.module, loc)
    }
    if descriptor.fragment != nil {
        pipeline_impl.color_count = min(
            u32(len(descriptor.fragment.targets)),
            u32(MAX_COLOR_ATTACHMENTS),
        )
        for target, i in descriptor.fragment.targets[:pipeline_impl.color_count] {
            pipeline_impl.color_formats[i] = target.format
        }
    }
    if descriptor.depth_stencil != nil {
        pipeline_impl.has_depth_stencil = true
        pipeline_impl.depth_format = descriptor.depth_stencil.format
        pipeline_impl.depth_write_enabled = descriptor.depth_stencil.depth_write_enabled
        pipeline_impl.stencil_write_enabled =
            stencil_state_is_enabled_d3d11(descriptor.depth_stencil.stencil) &&
            descriptor.depth_stencil.stencil.write_mask != 0
        pipeline_impl.depth_read_only = !pipeline_impl.depth_write_enabled
        pipeline_impl.stencil_read_only = !pipeline_impl.stencil_write_enabled
    }
    // Record sample/topology and vertex-buffer stride/step metadata.
    pipeline_impl.sample_count = sample_count
    pipeline_impl.topology = descriptor.primitive.topology
    pipeline_impl.strip_index_format = descriptor.primitive.strip_index_format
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
    return new_handle(Render_Pipeline, device, pipeline_handle)
}

/*
Creates a render pipeline and reports completion through an optional callback.

Inputs:

- `device`: Device that will own the pipeline.
- `descriptor`: Render pipeline descriptor.
- `callback_info`: Optional async callback and userdata.

Returns:

- An empty `Future` (creation completes immediately).

Note:

- When a callback is supplied it receives the status and pipeline handle; when
  no callback is supplied a successful pipeline is released immediately.
*/
d3d11_create_render_pipeline_async :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    callback_info: Create_Render_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    pipeline := d3d11_create_render_pipeline(device, descriptor, loc)
    // Deliver immediate completion through the callback or release the handle.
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
        d3d11_render_pipeline_release(pipeline, loc)
    }
    return {}
}

/*
Returns the bind-group layout at `group_index` from a pipeline's layout.

Inputs:

- `render_pipeline`: Pipeline whose layout is queried.
- `group_index`: Bind-group index to retrieve.

Returns:

- The bind-group layout handle, or `{}` when the index is out of device or
  layout bounds, or the pipeline has no explicit layout.

Note:

- Out-of-device-limit indices report a validation error.
*/
d3d11_render_pipeline_get_bind_group_layout :: proc(
    render_pipeline: Render_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := d3d11_render_pipeline_get_impl(render_pipeline, loc)
    // Reject indices beyond the device limit, then handle the empty layout.
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    if impl.layout == {} {
        return {}
    }
    // Resolve the explicit layout and bounds-check the group index.
    layout_impl := d3d11_pipeline_layout_get_impl(impl.layout, loc)
    if group_index >= layout_impl.bind_group_layout_count {
        return {}
    }
    return layout_impl.bind_group_layouts[group_index]
}

/*
Returns the render pipeline's debug label.

Inputs:

- `render_pipeline`: Pipeline whose label is queried.

Returns:

- The stored label string.
*/
d3d11_render_pipeline_get_label :: proc(
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the implementation.
    return d3d11_render_pipeline_get_impl(render_pipeline, loc).label
}

/*
Replaces the render pipeline's debug label.

Inputs:

- `render_pipeline`: Pipeline whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed.
*/
d3d11_render_pipeline_set_label :: proc(
    render_pipeline: Render_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_pipeline_get_impl(render_pipeline, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the render pipeline's reference count.

Inputs:

- `render_pipeline`: Pipeline to retain.

Note:

- Balance with `d3d11_render_pipeline_release`.
*/
d3d11_render_pipeline_add_ref :: proc(render_pipeline: Render_Pipeline, loc := #caller_location) {
    impl := d3d11_render_pipeline_get_impl(render_pipeline, loc)
    // Retain the render-pipeline implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 render pipeline.

Inputs:

- `render_pipeline`: Pipeline handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference releases retained shader modules and layout, defers COM
  state releases, frees the label and retires the device table entry.
*/
d3d11_render_pipeline_release :: proc(render_pipeline: Render_Pipeline, loc := #caller_location) {
    // Empty handles name no live pipeline.
    if render_pipeline == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(render_pipeline.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.render_pipelines,
        unpack_handle(D3D11_Render_Pipeline_Handle, render_pipeline.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Release modules/layout, defer COM states, free label and retire entry.
        if impl.vertex_module != {} {d3d11_shader_module_release(impl.vertex_module, loc)}
        if impl.fragment_module != {} {d3d11_shader_module_release(impl.fragment_module, loc)}
        if impl.input_layout != nil {d3d11_defer_com_release(impl.device, impl.input_layout, loc)}
        if impl.blend_state != nil {d3d11_defer_com_release(impl.device, impl.blend_state, loc)}
        if impl.rasterizer_state !=
           nil {d3d11_defer_com_release(impl.device, impl.rasterizer_state, loc)}
        if impl.depth_stencil_state !=
           nil {d3d11_defer_com_release(impl.device, impl.depth_stencil_state, loc)}
        if impl.layout != {} {
            d3d11_pipeline_layout_release(impl.layout, loc)
        }
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.render_pipelines, impl.handle)
    }
}
