# HDR Bloom

Renders the scene into two `RGBA16_Float` targets: the exposed HDR colour and
the bright parts above a luminance threshold. A separable 25-tap Gaussian blur
runs over the bright target in a single `RGBA16_Float` filter target, then the
final pass copies the scene colour to the swapchain and blends the blurred bloom
back additively. The ImGui overlay selects the object (`sphere`, `teapot`,
`torusknot`, `venus`), exposure, bloom and skybox toggles.

The four glTF objects reflect an HDR environment cube map (`uffizi_cube.ktx`),
which is also drawn as the skybox. The scene pass uses two colour attachments
(MRT), a fullscreen triangle for the post passes, and an additive blend
pipeline for the bloom. Runs natively and on the web (WebGPU, and WebGL2).
The shader applies exposure and writes `[0, 1]` colours, so when a WebGL2
context cannot render to `RGBA16_Float` (no `EXT_color_buffer_float` or
`EXT_color_buffer_half_float`), the example switches the three offscreen
targets to `RGBA8_Unorm` and keeps the same shader and pipeline state; only
8-bit colour precision is lost. The overlay shows a note while that fallback
is active.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/hdr

## Running

```shell
python build.py hdr_bloom run
```

## Screenshot

![HDR Bloom](hdr_bloom.png)
