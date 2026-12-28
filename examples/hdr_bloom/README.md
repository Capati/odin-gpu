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
pipeline for the bloom. Runs natively and on the web where the backend exposes
float render targets.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/hdr

## Running

```shell
python build.py hdr_bloom run
```

## Screenshot

![HDR Bloom](hdr_bloom.png)
