#+build !js
#+vet explicit-allocators
package gpu

/*
Vulkan backend-wide limits.

These are sized as hard limits for the Vulkan implementation, independent from
the WebGPU-facing `MAX_*` constants in `constants.odin`. Note that no current
Vulkan backend file references these values: they are declarations kept for
the backend's own limits, while the live code reads the public constants and
runtime device properties. Changing one of these will not change behavior by
itself.
*/

/*
Largest binding size expressible by a signed 32-bit Vulkan binding offset.
*/
VK_MAX_I32_BINDING_SIZE :: (1 << 31) - 1

/*
Largest target pixel byte cost the backend accepts for a renderable format.

This is an upper bound on bytes per pixel for formats considered renderable.
*/
VK_MAX_TARGET_PIXEL_BYTE_COST :: 16

/*
Descriptor sets bound to a pipeline layout, Vulkan's own maximum.
*/
VK_MAX_BIND_GROUPS :: 8

/*
Vertex buffers a pipeline can bind.
*/
VK_MAX_VERTEX_BUFFERS :: 16

/*
Color attachments per render pass.
*/
VK_MAX_COLOR_ATTACHMENTS :: 8

/*
Color plus resolve attachments plus one depth/stencil attachment.
*/
VK_MAX_TOTAL_ATTACHMENTS :: VK_MAX_COLOR_ATTACHMENTS * 2 + 1

/*
Minimum subgroup size reported when the device exposes no subgroup properties.

This is 4 invocations.
*/
VK_SUBGROUP_MIN_DEFAULT :: 4

/*
Maximum subgroup size reported when the device exposes no subgroup properties.

This is 128 invocations.
*/
VK_SUBGROUP_MAX_DEFAULT :: 128
