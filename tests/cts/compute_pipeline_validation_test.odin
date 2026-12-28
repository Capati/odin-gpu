package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Ported from upstream `api/validation/compute_pipeline.spec.ts` and
// `getBindGroupLayout.spec.ts`, limited to the rows expressible without WGSL
// reflection: basic creation, invalid/foreign shader modules, foreign pipeline
// layouts, and the bind-group-layout index range on an explicit layout. The
// override/limits/resource-compatibility rows need a WGSL frontend.

@(test)
cts_compute_pipeline_basic :: proc(t: ^testing.T) {
    // The GL backend implements the WebGL2-parity subset and does not
    // support this feature.
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    before := cts_errors()
    pipeline := cts_make_compute_pipeline(f.device)
    cts_expect_outcome(t, cts_errors() - before, false, "valid compute pipeline")
    testing.expect(t, pipeline != {}, "compute pipeline was refused")
    if pipeline != {} {
        gpu.compute_pipeline_release(pipeline)
    }
}

@(test)
cts_compute_pipeline_invalid_module :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    before := cts_errors()
    pipeline := gpu.device_create_compute_pipeline(f.device, {
        module      = {},
        entry_point = "main",
    })
    cts_expect_outcome(t, cts_errors() - before, true, "compute pipeline with no module")
    testing.expect(t, pipeline == {}, "an empty shader module was accepted")
}

@(test)
cts_compute_pipeline_module_device :: proc(t: ^testing.T) {
    // The GL backend implements the WebGL2-parity subset and does not
    // support this feature.
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    other := cts_make_device(f.adapter)
    defer gpu.device_release(other)
    for mismatched in 0 ..< 2 {
        module := cts_create_compute_module(mismatched != 0 ? other : f.device)
        before := cts_errors()
        pipeline := gpu.device_create_compute_pipeline(f.device, {
            module      = module,
            entry_point = "main",
        })
        cts_expect_outcome(
            t,
            cts_errors() - before,
            mismatched != 0,
            "compute pipeline shader module device",
        )
        if pipeline != {} {
            gpu.compute_pipeline_release(pipeline)
        }
        gpu.shader_module_release(module)
    }
}

@(test)
cts_compute_pipeline_layout_device :: proc(t: ^testing.T) {
    // The GL backend implements the WebGL2-parity subset and does not
    // support this feature.
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    other := cts_make_device(f.adapter)
    defer gpu.device_release(other)
    for mismatched in 0 ..< 2 {
        layout := gpu.device_create_pipeline_layout(mismatched != 0 ? other : f.device, {
            bind_group_layouts = nil,
        })
        module := cts_create_compute_module(f.device)
        before := cts_errors()
        pipeline := gpu.device_create_compute_pipeline(f.device, {
            layout      = layout,
            module      = module,
            entry_point = "main",
        })
        cts_expect_outcome(
            t,
            cts_errors() - before,
            mismatched != 0,
            "compute pipeline layout device",
        )
        if pipeline != {} {
            gpu.compute_pipeline_release(pipeline)
        }
        gpu.shader_module_release(module)
        gpu.pipeline_layout_release(layout)
    }
}

@(test)
cts_compute_pipeline_group_index_limit :: proc(t: ^testing.T) {
    // The GL backend implements the WebGL2-parity subset and does not
    // support this feature.
    when ODIN_OS == .JS {
        return
    }
    // Pipeline-creation group-limit validation needs shader reflection, which
    // only the Vulkan backend exposes.
    when ODIN_OS == .JS || CTS_USE_D3D11 || CTS_USE_GL {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    limits := gpu.device_get_limits(f.device)
    if limits.max_bind_groups == 0 {
        return
    }
    source := `
@group(7) @binding(0) var<storage> data: u32;

@compute @workgroup_size(1)
fn main() {
    _ = data;
}
`
    before := cts_errors()
    module := gpu.device_create_shader_module(f.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    cts_expect_outcome(
        t,
        cts_errors() - before,
        false,
        "shader module with a group index above max_bind_groups",
    )
    testing.expect(t, module != {}, "shader module with @group(7) was refused")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    before = cts_errors()
    derived := gpu.device_create_compute_pipeline(f.device, {
        module      = module,
        entry_point = "main",
    })
    cts_expect_outcome(
        t,
        cts_errors() - before,
        true,
        "pipeline with derived layout and group above max_bind_groups",
    )
    if derived != {} {
        gpu.compute_pipeline_release(derived)
    }

    layout := gpu.device_create_pipeline_layout(f.device, {})
    defer gpu.pipeline_layout_release(layout)
    before = cts_errors()
    explicit := gpu.device_create_compute_pipeline(f.device, {
        layout      = layout,
        module      = module,
        entry_point = "main",
    })
    cts_expect_outcome(
        t,
        cts_errors() - before,
        true,
        "pipeline with explicit layout and group above max_bind_groups",
    )
    if explicit != {} {
        gpu.compute_pipeline_release(explicit)
    }
}

@(test)
cts_get_bind_group_layout_index :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    layout := cts_layout_create(f.device, nil)
    defer gpu.bind_group_layout_release(layout)
    pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
        bind_group_layouts = []gpu.Bind_Group_Layout{layout},
    })
    defer gpu.pipeline_layout_release(pipeline_layout)
    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    pipeline := cts_make_render_pipeline_full(
        f.device,
        targets[:],
        nil,
        1,
        .Triangle_List,
        .Undefined,
        nil,
        pipeline_layout,
    )
    testing.expect(t, pipeline != {}, "failed to create the render pipeline")
    defer gpu.render_pipeline_release(pipeline)
    limits := gpu.device_get_limits(f.device)
    for index in 0 ..< 6 {
        before := cts_errors()
        _ = gpu.render_pipeline_get_bind_group_layout(pipeline, u32(index))
        cts_expect_outcome(
            t,
            cts_errors() - before,
            u32(index) >= limits.max_bind_groups,
            "getBindGroupLayout index row",
        )
    }
}
