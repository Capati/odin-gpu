# Ray Traced Triangle

Renders three instances of a triangle with hardware ray tracing. A compute
shader traces one ray per pixel through a top-level acceleration structure
using ray queries and writes the hit barycentrics into a storage texture; a
render pass then blits that texture to the swapchain. The front triangle
rotates over time. Requires Vulkan with ray query support. Native Vulkan-only
example.

## Running

```shell
python build.py ray_traced_triangle run
```

## Screenshot

![Ray Traced Triangle](ray_traced_triangle.png)
