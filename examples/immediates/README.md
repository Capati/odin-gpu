# Immediates

Renders a ring of spheres, passing each sphere's color and position to the
vertex shader as immediate data (`var<immediate>`) instead of a per-object
uniform buffer or bind group. Requires the `Immediates` feature and adapter
limits; supported natively on Vulkan, Direct3D 11 and OpenGL, and on the web
through WebGPU (browsers exposing the `immediate_address_space` WGSL extension)
and WebGL2.

Immediate data is the WebGPU term for a small per-draw block recorded in the
command stream with `render_pass_set_immediates`. Vulkan implements it with push
constants and Direct3D 12 with root constants; backends without a native
equivalent emulate it — Direct3D 11 through a reserved internal constant buffer,
OpenGL through shader uniform variables.

The ImGui overlay toggles ring rotation, adjusts its speed, and re-randomizes
the sphere colors; each control just changes what the next frame sends as
immediates.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/pushconstants

## Running

```shell
python build.py immediates run
```

## Screenshot

![Immediates](immediates.png)
