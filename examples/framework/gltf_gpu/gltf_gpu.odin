/*
Opt-in GPU baking helper for `framework/gltf_model`.

This lives in its own `gltf_gpu` package (like `framework/ktx` and
`framework/imgui`) so examples that do not need glTF baking do not compile this
code. It mirrors upstream `vkglTF::Model::loadFromFile`/`draw` while leaving the
per-example vertex layout and baking math under the caller's control:

  - `bake` walks every mesh-instance primitive of a glTF scene, lets a callback
    convert each source vertex into the example's vertex type, rebases the
    primitive indices into one combined index buffer, and returns CPU geometry.
  - `upload_model` uploads that geometry into one vertex/index buffer pair.
  - `load_model` combines bake + upload + CPU cleanup, matching the convenience
    of `vkglTF::Model::loadFromFile`.
  - `draw_indexed` binds the model's vertex/index buffers and records an
    indexed draw with an optional instance count, like `vkglTF::Model::draw`.

The CPU scene loader (`app.gltf_model_load`) remains renderer-agnostic. Examples
provide a `bake_vertex_proc` callback so port-specific choices stay explicit:

  - vertex layout (position width, whether UV/tangent/color are included),
  - whether normals use the node transform or its inverse transpose,
  - whether tangents are transformed (the Sascha reference loader transforms
    positions/normals but leaves tangents raw),
  - whether material base color is multiplied into vertex color,
  - Y-up vs. mirrored/flipped coordinate conventions.

All GPU resources created by `load_model` are owned by `Baked_Model`; release
them with `release_model`.
*/
package gltf_gpu

// Core
import "core:fmt"
import la "core:math/linalg"
import "core:mem"

// Local packages
import "../../../gpu"
import app ".."

/*
Baked geometry buffers ready for indexed drawing.

`vertex_count` is the number of entries in the combined vertex buffer;
`index_count` is the number of u32 indices in the combined index buffer.
*/
Baked_Model :: struct {
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    vertex_count:  u32,
    index_count:   u32,
}

/*
Per-node/material data passed to a `bake_vertex_proc` callback for each source
vertex.

  transform      node global matrix (positions use `transform * vec4(p, 1)`)
  normal_matrix  inverse transpose or identity for singular node transforms
                 (for examples that transform normals/tangents correctly)
  base_color     material `baseColorFactor` (default white for the synthesized
                 material)
  node_index     source node index that instanced this mesh

The source vertex also provides `position`, `normal`, `uv0`, `uv1`, `color`
and `tangent` fields from `app.Gltf_Vertex`.
*/
Bake_Info :: struct {
    transform:     la.Matrix4f32,
    normal_matrix: la.Matrix4f32,
    base_color:    [4]f32,
    node_index:    int,
}

/*
Bakes every mesh-instance primitive in `path` into CPU arrays.

`bake_vertex_proc` is called once per used primitive vertex with the source
vertex and the node/material `Bake_Info`. Returned vertices are appended in
primitive order and indices are rebased to the combined vertex buffer. The
returned slices are allocated with `allocator`; free them with
`delete(vertices, allocator)` / `delete(indices, allocator)` or use
`load_model`, which does this cleanup after uploading.
*/
bake :: proc(
    $T: typeid,
    path: string,
    allocator: mem.Allocator,
    bake_vertex_proc: proc(source_vertex: app.Gltf_Vertex, info: Bake_Info) -> T,
    loc := #caller_location,
) -> (vertices: []T, indices: []u32, ok: bool) {
    source, loaded := app.gltf_model_load(path, allocator)
    if !loaded {
        return
    }
    defer app.gltf_model_unload(&source)

    vertex_list := make([dynamic]T, 0, len(source.vertices), allocator)
    index_list := make([dynamic]u32, 0, len(source.indices), allocator)

    for &mesh in source.meshes {
        for node_index in mesh.instance_nodes {
            global := source.nodes[node_index].global
            normal_matrix := app.gltf_model_inverse_transpose_or_identity(global)
            for &primitive in mesh.primitives {
                // Primitives have no explicit vertex count; the highest local
                // index gives the extent of their vertex range.
                max_local: u32
                for i in 0 ..< primitive.index_count {
                    index := source.indices[primitive.first_index + i]
                    local := index - primitive.base_vertex
                    if local > max_local {
                        max_local = local
                    }
                }

                base_color := [4]f32{1, 1, 1, 1}
                if primitive.material >= 0 && primitive.material < len(source.materials) {
                    base_color = source.materials[primitive.material].base_color_factor
                }
                info := Bake_Info {
                    transform = global,
                    normal_matrix = normal_matrix,
                    base_color = base_color,
                    node_index = node_index,
                }

                base_vertex := u32(len(vertex_list))
                vertex_count := max_local + 1
                for local in 0 ..< vertex_count {
                    source_vertex :=
                        source.vertices[int(primitive.base_vertex) + int(local)]
                    append(&vertex_list, bake_vertex_proc(source_vertex, info))
                }

                for i in 0 ..< primitive.index_count {
                    index := source.indices[primitive.first_index + i]
                    append(&index_list, base_vertex + (index - primitive.base_vertex))
                }
            }
        }
    }

    if len(vertex_list) == 0 || len(index_list) == 0 {
        delete(vertex_list)
        delete(index_list)
        return
    }

    return vertex_list[:], index_list[:], true
}

/*
Uploads baked CPU geometry into one vertex/index buffer pair.

`vertices` may be any slice type whose elements are uploaded verbatim; the
example's pipeline must use the matching vertex layout and stride.
*/
upload_model :: proc(
    device: gpu.Device,
    label: string,
    vertices: []$T,
    indices: []u32,
) -> Baked_Model {
    model: Baked_Model
    model.vertex_buffer = gpu.device_create_buffer_with_data(
        device,
        {
            label = fmt.tprintf("%s vertex buffer", label),
            usage = {.Vertex, .Copy_Dst},
        },
        vertices,
    )
    model.index_buffer = gpu.device_create_buffer_with_data(
        device,
        {
            label = fmt.tprintf("%s index buffer", label),
            usage = {.Index, .Copy_Dst},
        },
        indices,
    )
    model.vertex_count = u32(len(vertices))
    model.index_count = u32(len(indices))
    return model
}

/*
Convenience loader: bakes `path` with `bake_vertex_proc`, uploads the result
and frees the temporary CPU arrays.

`allocator` is explicit: callers choose the temporary or persistent allocator
for the CPU bake, and the helper frees that CPU memory with the same allocator
after uploading.
*/
load_model :: proc(
    $T: typeid,
    device: gpu.Device,
    path: string,
    label: string,
    bake_vertex_proc: proc(source_vertex: app.Gltf_Vertex, info: Bake_Info) -> T,
    allocator: mem.Allocator,
    loc := #caller_location,
) -> (model: Baked_Model, ok: bool) {
    vertices, indices, baked := bake(
        T,
        path,
        allocator,
        bake_vertex_proc,
        loc,
    )
    if !baked {
        return
    }
    defer delete(vertices, allocator)
    defer delete(indices, allocator)
    return upload_model(device, label, vertices, indices), true
}

// Binds the model's vertex/index buffers to slot 0 and records an indexed draw
// with `instance_count` instances starting at `first_instance`.
draw_indexed :: proc(
    render_pass: gpu.Render_Pass,
    model: Baked_Model,
    #any_int instance_count: u32 = 1,
    #any_int first_instance: u32 = 0,
) {
    gpu.render_pass_set_vertex_buffer(
        render_pass,
        0,
        model.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        render_pass,
        model.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw_indexed(
        render_pass,
        model.index_count,
        instance_count,
        0,
        0,
        first_instance,
    )
}

// Releases the model's GPU buffers and zeroes it.
release_model :: proc(model: ^Baked_Model, loc := #caller_location) {
    if model == nil {
        return
    }
    if model.index_buffer != {} {
        gpu.buffer_release(model.index_buffer, loc)
    }
    if model.vertex_buffer != {} {
        gpu.buffer_release(model.vertex_buffer, loc)
    }
    model^ = {}
}
