#+build windows
#+vet explicit-allocators
package gpu

import hm "core:container/handle_map"
import "core:strings"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

D3D11_Render_Pipeline_Handle :: distinct hm.Handle64
D3D11_DHM_Render_Pipelines   :: DHM_Resource(
    D3D11_Render_Pipeline_Impl,
    D3D11_Render_Pipeline_Handle,
)

D3D11_Render_Pipeline_Impl :: struct {
    using base:            _Render_Pipeline_Impl,
    handle:                D3D11_Render_Pipeline_Handle,
    label:                 string,
    vertex_shader:         ^d3d11.IVertexShader,
    pixel_shader:          ^d3d11.IPixelShader,
    vertex_module:         Shader_Module,
    fragment_module:       Shader_Module,
    vertex_compiled:       ^D3D11_Compiled_Shader,
    fragment_compiled:     ^D3D11_Compiled_Shader,
    input_layout:          ^d3d11.IInputLayout,
    blend_state:           ^d3d11.IBlendState,
    rasterizer_state:      ^d3d11.IRasterizerState,
    depth_stencil_state:   ^d3d11.IDepthStencilState,
    d3d_topology:          d3d11.PRIMITIVE_TOPOLOGY,
    sample_mask:           u32,
    depth_write_enabled:   bool,
    stencil_write_enabled: bool,
    layout_impl:           ^D3D11_Pipeline_Layout_Impl,
    // Per bind group bitmask of shader stages using it (1=VS, 2=PS) and
    // groups with fragment UAV bindings (part of render-target state).
    group_stage_mask:      [MAX_BIND_GROUPS]u8,
    fragment_uav_groups:   u32,
}

@(require_results)
d3d11_render_pipeline_get_impl :: #force_inline proc "contextless" (
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^D3D11_Render_Pipeline_Impl {
    device_impl := d3d11_device_get_impl(render_pipeline.device, loc)
    return get_handle_impl(&device_impl.render_pipelines, render_pipeline.handle, loc)
}

@(require_results)
d3d11_render_pipeline_get_internal_impl :: proc "contextless" (
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> ^_Render_Pipeline_Impl {
    return &d3d11_render_pipeline_get_impl(render_pipeline, loc).base
}

// Undefined compare functions normalize to Always, and only a non-Always
// compare or a non-Keep operation enables stencil testing.
@(private = "file")
d3d11_stencil_face_is_active :: proc(face: Stencil_Face_State) -> bool {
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

@(private = "file")
stencil_state_is_enabled_d3d11 :: proc(stencil: Stencil_State) -> bool {
    return(
        d3d11_stencil_face_is_active(stencil.front) ||
        d3d11_stencil_face_is_active(stencil.back) \
    )
}

@(private = "file")
d3d11_pipeline_release_local_coms :: proc(
    vs: ^d3d11.IVertexShader,
    ps: ^d3d11.IPixelShader,
    il: ^d3d11.IInputLayout,
    bs: ^d3d11.IBlendState,
    rs: ^d3d11.IRasterizerState,
    dss: ^d3d11.IDepthStencilState,
) {
    if dss != nil {dss->Release()}
    if rs != nil {rs->Release()}
    if bs != nil {bs->Release()}
    if il != nil {il->Release()}
    if ps != nil {ps->Release()}
    if vs != nil {vs->Release()}
}

d3d11_create_render_pipeline :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    loc := #caller_location,
) -> Render_Pipeline {
    device_impl := d3d11_device_get_impl(device, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    if !_validate_render_pipeline_descriptor(device, descriptor, loc) {
        return {}
    }

    sample_count := descriptor.multisample.count
    if sample_count == 0 {
        sample_count = 1
    }
    switch sample_count {
    case 1, 2, 4, 8, 16:
    case:
        gpu_report_validation_error(device, "unsupported multisample count", loc)
        return {}
    }

    if descriptor.primitive.polygon_mode == .Point {
        gpu_report_validation_error(device, "polygon mode point is not supported", loc)
        return {}
    }
    if descriptor.primitive.polygon_mode == .Line &&
       !device_has_feature(device, .Polygon_Mode_Line) {
        gpu_report_validation_error(device, "polygon mode line requires Polygon_Mode_Line", loc)
        return {}
    }

    is_empty_layout := descriptor.layout == {}
    layout_impl: ^D3D11_Pipeline_Layout_Impl
    if !is_empty_layout {
        layout_impl = d3d11_pipeline_layout_get_impl(descriptor.layout, loc)
    }

    vertex_module := d3d11_shader_module_get_impl(descriptor.vertex.module, loc)
    compiled_vs, vs_msg, vs_ok := d3d11_shader_module_get_compiled_shader(
        vertex_module,
        .Vertex,
        layout_impl,
        descriptor.vertex.entry_point,
        loc,
    )
    if !vs_ok {
        gpu_report_validation_error(device, vs_msg, loc)
        return {}
    }

    compiled_ps: ^D3D11_Compiled_Shader
    if descriptor.fragment != nil {
        fragment := descriptor.fragment
        fragment_module := d3d11_shader_module_get_impl(fragment.module, loc)
        ps, ps_msg, ps_ok := d3d11_shader_module_get_compiled_shader(
            fragment_module,
            .Fragment,
            layout_impl,
            fragment.entry_point,
            loc,
        )
        if !ps_ok {
            gpu_report_validation_error(device, ps_msg, loc)
            return {}
        }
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
        compiled_ps = ps
    }

    // Build input layout from vertex shader reflection paired by shader_location.
    input_elements := make([dynamic]d3d11.INPUT_ELEMENT_DESC, 0, 16, ta)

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
    blend_state: ^d3d11.IBlendState
    if device_impl.d3d_device->CreateBlendState(&blend_desc, &blend_state) != win32.S_OK {
        input_layout->Release()
        gpu_report_validation_error(device, "failed to create blend state", loc)
        return {}
    }

    primitive := descriptor.primitive
    bias: Depth_Bias_State
    if descriptor.depth_stencil != nil {
        bias = descriptor.depth_stencil.bias
    }
    rasterizer_state: ^d3d11.IRasterizerState
    if primitive.conservative {
        if device_impl.d3d_device3 == nil {
            blend_state->Release()
            input_layout->Release()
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
            MultisampleEnable     = sample_count > 1,
            AntialiasedLineEnable = false,
            ForcedSampleCount     = 0,
            ConservativeRaster    = .ON,
        }
        state2: ^D3D11_IRasterizerState2
        hr := device_impl.d3d_device3->CreateRasterizerState2(&rasterizer_desc2, &state2)
        if hr != win32.S_OK || state2 == nil {
            blend_state->Release()
            input_layout->Release()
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
            MultisampleEnable     = sample_count > 1,
            AntialiasedLineEnable = false,
        }
        if device_impl.d3d_device->CreateRasterizerState(&rast_desc, &rasterizer_state) !=
           win32.S_OK {
            blend_state->Release()
            input_layout->Release()
            gpu_report_validation_error(device, "failed to create rasterizer state", loc)
            return {}
        }
    }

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
    depth_stencil_state: ^d3d11.IDepthStencilState
    if device_impl.d3d_device->CreateDepthStencilState(&ds_desc, &depth_stencil_state) !=
       win32.S_OK {
        rasterizer_state->Release()
        blend_state->Release()
        input_layout->Release()
        gpu_report_validation_error(device, "failed to create depth/stencil state", loc)
        return {}
    }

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

    pipeline_impl, pipeline_handle := add_impl(
        &device_impl.render_pipelines,
        D3D11_Render_Pipeline_Impl {
            base = _Render_Pipeline_Impl {
                device          = device,
                layout          = descriptor.layout,
                is_empty_layout = is_empty_layout,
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
    pipeline_impl.label = strings.clone(descriptor.label, device_impl.allocator)
    if !is_empty_layout {
        d3d11_pipeline_layout_add_ref(descriptor.layout, loc)
    }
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
    }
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

d3d11_create_render_pipeline_async :: proc(
    device: Device,
    descriptor: Render_Pipeline_Descriptor,
    callback_info: Create_Render_Pipeline_Async_Callback_Info,
    loc := #caller_location,
) -> Future {
    pipeline := d3d11_create_render_pipeline(device, descriptor, loc)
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

d3d11_render_pipeline_get_bind_group_layout :: proc(
    render_pipeline: Render_Pipeline,
    group_index: u32,
    loc := #caller_location,
) -> Bind_Group_Layout {
    impl := d3d11_render_pipeline_get_impl(render_pipeline, loc)
    limits := _device_get_internal_impl(impl.device, loc).limits
    if group_index >= limits.max_bind_groups {
        gpu_report_validation_error(impl.device, "bind group index exceeds max_bind_groups", loc)
        return {}
    }
    if impl.layout == {} {
        return {}
    }
    layout_impl := d3d11_pipeline_layout_get_impl(impl.layout, loc)
    if group_index >= layout_impl.bind_group_layout_count {
        return {}
    }
    return layout_impl.bind_group_layouts[group_index]
}

d3d11_render_pipeline_get_label :: proc(
    render_pipeline: Render_Pipeline,
    loc := #caller_location,
) -> string {
    return d3d11_render_pipeline_get_impl(render_pipeline, loc).label
}

d3d11_render_pipeline_set_label :: proc(
    render_pipeline: Render_Pipeline,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_render_pipeline_get_impl(render_pipeline, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_render_pipeline_add_ref :: proc(render_pipeline: Render_Pipeline, loc := #caller_location) {
    impl := d3d11_render_pipeline_get_impl(render_pipeline, loc)
    add_ref(impl, loc)
}

d3d11_render_pipeline_release :: proc(render_pipeline: Render_Pipeline, loc := #caller_location) {
    if render_pipeline == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(render_pipeline.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.render_pipelines,
        unpack_handle(D3D11_Render_Pipeline_Handle, render_pipeline.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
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
