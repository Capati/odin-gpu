package application

// Core
import "base:runtime"

// Local packages
import "../../gpu"
import fw_utils "./utils"

/*
Framework cache around the shared mipmap generator in `framework/utils`.

The generator's pipeline, layouts and sampler are created lazily on first use
and stored in `Application.mipmap_generator` so every framework texture upload
shares one generator. `mipmap_generator_shutdown` releases the cached generator
after the example's quit callback and before the device is released.
*/

@(private = "file")
mipmap_generator_get :: proc(loc := #caller_location) -> ^fw_utils.Generator {
    if g_ctx.mipmap_generator != nil {
        return cast(^fw_utils.Generator)g_ctx.mipmap_generator
    }

    gen := new(fw_utils.Generator, g_ctx.allocator)
    if !fw_utils.generator_init(
        gen,
        g_ctx.device,
        g_ctx.queue,
        g_ctx.allocator,
        loc,
    ) {
        free(gen, g_ctx.allocator)
        return nil
    }
    g_ctx.mipmap_generator = rawptr(gen)
    return gen
}

/*
Generates levels 1..mip_level_count-1 of a 2D color texture from level 0 using
the framework's cached mipmap generator.

See `fw_utils.generate` for the per-level render-pass details and required
texture usages.
*/
generate_mipmaps :: proc(
    texture: gpu.Texture,
    width, height: u32,
    mip_level_count: u32,
    format: gpu.Texture_Format,
    loc := #caller_location,
) -> bool {
    if texture == {} || mip_level_count <= 1 || width == 0 || height == 0 {
        return true
    }
    gen := mipmap_generator_get(loc)
    if gen == nil {
        return false
    }
    return fw_utils.generate(gen, texture, width, height, mip_level_count, format, loc)
}

/*
Releases the cached framework mipmap generator.

Called after the example's quit callback and before the device is released, and
on startup failure if the generator was created.
*/
mipmap_generator_shutdown :: proc(loc := #caller_location) {
    if g_ctx.mipmap_generator == nil {
        return
    }
    gen := cast(^fw_utils.Generator)g_ctx.mipmap_generator
    g_ctx.mipmap_generator = nil
    allocator := gen.allocator
    fw_utils.generator_uninit(gen, loc)
    free(gen, allocator)
}
