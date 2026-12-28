# Multisampling

Renders the Voyager glTF model with hardware 4x multisampling. The scene is
drawn into multisampled colour and depth attachments and resolved into the
swapchain image through `Render_Pass_Color_Attachment.resolve_target`.

The pipeline requests `Multisample_State.count = 4` and the example creates its
own 4x targets; the ImGui overlay toggles MSAA on and off so the difference is
visible (with MSAA off the scene renders directly to the swapchain with a
single-sampled depth target). Runs natively and on the web.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/multisampling

## Running

```shell
python build.py msaa run
```

## Screenshot

![Multisampling](msaa.png)
