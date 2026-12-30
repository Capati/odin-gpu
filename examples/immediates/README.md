# Immediates

Renders a ring of spheres, passing each sphere's color and position to the
vertex shader as immediate data (`var<immediate>`) instead of a per-object
uniform buffer or bind group. Requests the `Immediates` feature optionally
together with adapter limits; available natively on Vulkan push constants and
emulated on Direct3D 11 and OpenGL/WebGL2, and on the web through WebGPU
(browsers exposing the `immediate_address_space` WGSL extension and
`setImmediates`). On WebGPU browsers without that extension, the example
switches to a dynamic-offset uniform-buffer fallback
(`immediates_fallback.wgsl`) so it still runs.

Immediate data is the WebGPU term for a small per-draw block recorded in the
command stream with `render_pass_set_immediates`. Vulkan implements it with push
constants and Direct3D 12 with root constants; backends without a native
equivalent emulate it — Direct3D 11 through a reserved internal constant buffer,
OpenGL through shader uniform variables. The WebGPU fallback keeps one 32-byte
`Immediates` block per sphere in 256-byte-aligned slots and selects the slot
with a dynamic bind-group offset before each draw.

The ImGui overlay toggles ring rotation, adjusts its speed, and re-randomizes
the sphere colors; each control just changes what the next frame sends as
immediates (or through the fallback buffer when immediates are unavailable).

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/pushconstants

## Running

```shell
python build.py immediates run
```

## Screenshot

![Immediates](immediates.png)
