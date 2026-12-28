# Shadow Mapping

Renders the scene from the light's point of view into a depth-only shadow map,
then samples that depth texture in the scene pass to darken fragments behind an
occluder. The offscreen pass uses a `Depth32_Float` attachment with no colour
targets, a vertex-only pipeline and polygon depth bias; the scene shader samples
the shadow map through a comparison sampler (`textureSampleCompareLevel`) with
optional 3x3 PCF filtering.

Two glTF scenes are loaded (`vulkanscene_shadow.gltf` and `samplescene.gltf`)
and baked into world-space geometry with their material base colours. The ImGui
overlay switches between them, toggles PCF filtering and displays the shadow map
depth as a full-screen quad. Runs natively and on the web.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/shadowmapping

## Running

```shell
python build.py shadow_mapping run
```

## Screenshot

![Shadow Mapping](shadow_mapping.png)
