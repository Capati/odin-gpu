#+build windows, linux, js
#+vet explicit-allocators
package gpu

/*
External image uploads into textures.

WebGL2 accepts browser image sources directly in `texSubImage2D` and
`texSubImage3D`; that bridge is exposed through
`queue_copy_external_image_to_texture` on the JavaScript target.
*/

/*
Supported browser image source kinds.
*/
External_Image_Source_Kind :: enum u32 {
    // Previously decoded `ImageBitmap`.
    Image_Bitmap,
    // `HTMLImageElement` resolved by CSS selector or element id.
    HTML_Image_Element,
    // `HTMLVideoElement` current frame resolved by CSS selector or element id.
    HTML_Video_Element,
    // `HTMLCanvasElement` resolved by CSS selector or element id.
    HTML_Canvas_Element,
    // `OffscreenCanvas` resolved by a `globalThis` property name.
    Offscreen_Canvas,
}

/*
A browser image source selected by a name.

For DOM elements the name is a CSS selector or element id. For `ImageBitmap`
and `OffscreenCanvas` it is the name of a property on `globalThis` holding the
object.
*/
External_Image_Source :: struct {
    // Kind of source object to resolve.
    kind:     External_Image_Source_Kind,
    // CSS selector/element id for DOM sources, or global property name.
    selector: string,
}

/*
Source description for `queue_copy_external_image_to_texture`.

Corresponds to [WebGPU `GPUCopyExternalImageSourceInfo`](
https://gpuweb.github.io/gpuweb/#dictdef-gpuimagecopyexternalimage).
*/
Copy_External_Image_Source_Info :: struct {
    // Source image object.
    source:  External_Image_Source,
    // Base texel inside the source image.
    //
    // WebGL2 cannot crop a DOM image source, so this must be zero.
    origin:  Origin_2D,
    // Whether the source image's Y coordinate is flipped on upload.
    flip_y:  bool,
}

/*
Destination description for `queue_copy_external_image_to_texture`.

Corresponds to [WebGPU `GPUCopyExternalImageDestInfo`](
https://gpuweb.github.io/gpuweb/#dictdef-gpuimagecopytexturetagged).
*/
Copy_External_Image_Dest_Info :: struct {
    // Destination texture.
    texture:             Texture,
    // Destination mip level.
    mip_level:           u32,
    // Base texel/layer inside the destination mip.
    origin:              Origin_3D,
    // Destination aspect. Must be `.All` for color external image copies.
    aspect:              Texture_Aspect,
    // Color space of the destination texture.
    color_space:         Predefined_Color_Space,
    // Whether alpha values are premultiplied during the upload.
    premultiplied_alpha: bool,
}

/*
Copies a browser image into a texture through the WebGL2 backend.

Inputs:

- `queue`: Queue owning the destination upload.
- `source`: Source image and source-copy parameters.
- `destination`: Destination texture subresource and tagged-copy options.
- `copy_size`: Width, height and single-layer depth of the upload.
- `loc`: Caller location used for validation diagnostics.

Note:

- Only the WebGL2 backend implements this operation; native targets report a
  validation error.
- The source image is captured when the copy is issued, matching WebGPU queue
  copy semantics.
*/
queue_copy_external_image_to_texture :: proc(
    queue: Queue,
    source: Copy_External_Image_Source_Info,
    destination: Copy_External_Image_Dest_Info,
    copy_size: Extent_3D,
    loc := #caller_location,
) {
    when ODIN_OS == .JS {
        if queue == {} {
            return
        }
        backend := device_backend(queue.device, loc)
        if backend != .OpenGL && backend != .OpenGLES {
            gpu_report_validation_error(
                queue.device,
                "copy_external_image_to_texture requires the WebGL2 backend",
                loc,
            )
            return
        }
        gl_queue_copy_external_image_to_texture(queue, source, destination, copy_size, loc)
    } else {
        _ = source
        _ = destination
        _ = copy_size
        gpu_report_validation_error(
            queue.device,
            "copy_external_image_to_texture is only supported by the WebGL2 backend",
            loc,
        )
    }
}
