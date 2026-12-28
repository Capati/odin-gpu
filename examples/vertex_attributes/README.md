# Vertex Attributes

Demonstrates two ways of supplying the same vertex data to the GPU: one
interleaved buffer containing position, normal, UV and tangent per vertex, or
four separate buffers with one attribute each. Both pipelines share the same
shader module; only the vertex buffer layouts and bound vertex buffers differ.

The scene is the Sponza glTF model rendered with its color and normal maps. The
ImGui overlay switches between the interleaved and separate vertex buffer
layouts, with the separate layout selected initially, matching the reference
sample. Runs natively and on the web where the backend supports the required
vertex buffer slots.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/vertexattributes

## Running

```shell
python build.py vertex_attributes run
```

## Screenshot

![Vertex Attributes](vertex_attributes.png)
