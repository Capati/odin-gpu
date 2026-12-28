# Specialization Constants

Builds three render pipelines from one WGSL shader module and selects their
lighting model and toon parameters through pipeline-overridable constants
(`override` declarations in WGSL, supplied through
`Pipeline_Compilation_Options.constants` at pipeline creation). The scene is
drawn three times side by side into three viewports: Phong shading on the left,
toon shading in the center and textured Phong shading with the metal plate
colormap on the right.

The model's node transforms and material base colours are baked into
world-space vertices. The ImGui overlay shows the active lighting models and
lets the toon desaturation constant be changed, recreating only the toon
pipeline from the same shader module with a new value. Runs natively and on the
web (Vulkan and WebGPU use native pipeline-overridable constants; Direct3D 11
and OpenGL/WebGL2 substitute the values into the generated shader source at
pipeline creation, matching wgpu and Dawn).

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/specializationconstants

## Running

```shell
python build.py specialization_constants run
```

## Screenshot

![Specialization Constants](specialization_constants.png)
