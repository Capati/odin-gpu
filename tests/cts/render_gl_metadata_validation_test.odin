package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// GL metadata validation: structured shader metadata records the shader's
// sampler shape and storage image/block access, so pipeline creation must reject
// layouts that disagree. Runs only under `-define:CTS_USE_GL=true`, where the
// native GL backend consumes structured binding metadata.

GL_METADATA_SAMPLER_WGSL :: `
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;

@fragment
fn fs_main(@builtin(position) position: vec4<f32>) -> @location(0) vec4<f32> {
    return textureSample(tex, samp, position.xy);
}
`

GL_METADATA_STORAGE_COMPUTE_WGSL :: `
@group(0) @binding(0) var<storage, read> source: array<u32>;
@group(0) @binding(1) var image: texture_storage_2d<rgba8unorm, write>;

@compute @workgroup_size(1)
fn cs_main() {
    let value = source[0];
    textureStore(image, vec2<i32>(0, 0), vec4<f32>(f32(value)));
}
`

@(test)
cts_gl_texture_layout_validation :: proc(t: ^testing.T) {
    when CTS_USE_GL {
        f := cts_make_fixture()
        defer cts_destroy_fixture(f)
        vertex := cts_create_vertex_module(f.device)
        defer gpu.shader_module_release(vertex)
        fragment := gpu.device_create_shader_module(f.device, {
            source = gpu.Shader_Source_WGSL{code = GL_METADATA_SAMPLER_WGSL},
        })
        defer if fragment != {} {
            gpu.shader_module_release(fragment)
        }
        if vertex == {} || fragment == {} {
            testing.expect(t, false, "failed to create GL metadata validation modules")
            return
        }

        Row :: struct {
            texture:     gpu.Texture_Binding_Layout,
            sampler:     gpu.Sampler_Binding_Type,
            should_fail: bool,
            what:        string,
        }
        rows := [4]Row{
            {{sample_type = .Float, view_dimension = .D2}, .Filtering, false,
             "matching texture layout"},
            {{sample_type = .Float, view_dimension = .D3}, .Filtering, true,
             "texture view dimension mismatch"},
            {{sample_type = .Sint, view_dimension = .D2}, .Filtering, true,
             "texture sample type mismatch"},
            {{sample_type = .Float, view_dimension = .D2}, .Comparison, true,
             "sampler comparison mismatch"},
        }
        targets := cts_plain_target(.RGBA8_Unorm)
        fragment_state := gpu.Fragment_State {
            module      = fragment,
            entry_point = "fs_main",
            targets     = targets[:],
        }
        for row in rows {
            entries := [2]gpu.Bind_Group_Layout_Entry {
                {binding = 0, visibility = {.Fragment}, type = row.texture},
                {binding = 1, visibility = {.Fragment}, type = gpu.Sampler_Binding_Layout{type = row.sampler}},
            }
            layout := gpu.device_create_bind_group_layout(f.device, {entries = entries[:]})
            if layout == {} {
                testing.expectf(t, false, "%s: failed to create layout", row.what)
                continue
            }
            pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
                bind_group_layouts = {layout},
            })
            pipeline, failed := cts_try_render_pipeline(t, f.device, {
                layout = pipeline_layout,
                vertex = {module = vertex, entry_point = "vs_main"},
                fragment = &fragment_state,
                primitive = {
                    topology     = .Triangle_List,
                    cull_mode    = .None,
                    polygon_mode = .Fill,
                },
                multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
            })
            cts_expect_outcome(t, failed ? 1 : 0, row.should_fail, row.what)
            if pipeline != {} {
                gpu.render_pipeline_release(pipeline)
            }
            gpu.pipeline_layout_release(pipeline_layout)
            gpu.bind_group_layout_release(layout)
        }
    }
}

@(test)
cts_gl_storage_layout_validation :: proc(t: ^testing.T) {
    when CTS_USE_GL {
        f := cts_make_fixture()
        defer cts_destroy_fixture(f)
        module := gpu.device_create_shader_module(f.device, {
            source = gpu.Shader_Source_WGSL{code = GL_METADATA_STORAGE_COMPUTE_WGSL},
        })
        defer if module != {} {
            gpu.shader_module_release(module)
        }
        if module == {} {
            testing.expect(t, false, "failed to create storage metadata module")
            return
        }

        Row :: struct {
            access:      gpu.Storage_Texture_Access,
            should_fail: bool,
            what:        string,
        }
        rows := [2]Row{
            {.Write_Only, false, "matching storage image access"},
            {.Read_Only, true, "storage image access mismatch"},
        }
        for row in rows {
            entries := [2]gpu.Bind_Group_Layout_Entry {
                {
                    binding    = 0,
                    visibility = {.Compute},
                    type       = gpu.Buffer_Binding_Layout{type = .Read_Only_Storage},
                },
                {
                    binding    = 1,
                    visibility = {.Compute},
                    type       = gpu.Storage_Texture_Binding_Layout {
                        access         = row.access,
                        format         = .RGBA8_Unorm,
                        view_dimension = .D2,
                    },
                },
            }
            layout := gpu.device_create_bind_group_layout(f.device, {entries = entries[:]})
            if layout == {} {
                testing.expectf(t, false, "%s: failed to create layout", row.what)
                continue
            }
            pipeline_layout := gpu.device_create_pipeline_layout(f.device, {
                bind_group_layouts = {layout},
            })
            before := cts_errors()
            pipeline := gpu.device_create_compute_pipeline(f.device, {
                layout      = pipeline_layout,
                module      = module,
                entry_point = "cs_main",
            })
            failed := cts_errors() - before > 0
            cts_expect_outcome(t, failed ? 1 : 0, row.should_fail, row.what)
            if pipeline != {} {
                gpu.compute_pipeline_release(pipeline)
            }
            gpu.pipeline_layout_release(pipeline_layout)
            gpu.bind_group_layout_release(layout)
        }
    }
}
