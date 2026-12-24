#+build !js
package vulkan_tests

import "core:testing"
import vk "vendor:vulkan"

import gpu "../../gpu"

// The helper's temporary frame must not own storage that the caller's
// `matched` array grows into. The test drives the cache through the package's
// private temp allocator, so it validates backend internals directly.
@(test)
test_vk_framebuffer_cache_nested_temp_guard :: proc(t: ^testing.T) {
    device_impl := new(gpu.VK_Device_Impl)
    defer free(device_impl)
    buf := &device_impl.submitter.buffers[0]
    buf.framebuffer_cache.allocator = context.allocator
    defer delete(buf.framebuffer_cache)

    view := gpu.new_handle_packed(gpu.Texture_View, gpu.Device(nil), gpu.Handle_Packed(1))
    key := gpu.VK_Framebuffer_Key {
        width            = 1,
        height           = 1,
        attachment_count = 1,
    }
    key.texture_views[0].texture_view = view
    expected := vk.Framebuffer(uintptr(0x1000))
    buf.framebuffer_cache[key] = {
        key            = key,
        vk_framebuffer = expected,
    }

    ta := gpu.default_temp_allocator()
    gpu.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    matched: [dynamic]vk.Framebuffer
    matched.allocator = ta
    gpu.vk_framebuffer_cache_remove_view(device_impl, view, &matched, owns_temp_guard = false)

    testing.expect_value(t, len(matched), 1)
    testing.expect_value(t, matched[0], expected)

    // If the ignored guard freed the array's storage, this reuse overwrites it.
    scratch := make([]u8, 64, ta)
    for &byte in scratch {
        byte = 0xAA
    }
    testing.expect_value(t, matched[0], expected)
}

@(test)
test_vk_framebuffer_cache_retention_and_expiry :: proc(t: ^testing.T) {
    cache := make(gpu.VK_Framebuffer_Cache_Map, context.allocator)
    defer delete(cache)
    evicted_keys := make([dynamic]gpu.VK_Framebuffer_Key, context.allocator)
    defer delete(evicted_keys)
    evicted_framebuffers := make([dynamic]vk.Framebuffer, context.allocator)
    defer delete(evicted_framebuffers)

    for i in 0 ..< gpu.VK_FRAMEBUFFER_CACHE_RETENTION_LIMIT + 1 {
        key := gpu.VK_Framebuffer_Key {
            width = u32(i + 1),
        }
        cache[key] = {
            key            = key,
            vk_framebuffer = vk.Framebuffer(uintptr(0x1000 + i)),
        }
    }
    gpu.vk_framebuffer_cache_retain_after_reset(&cache, &evicted_keys, &evicted_framebuffers)
    testing.expect_value(t, len(cache), gpu.VK_FRAMEBUFFER_CACHE_RETENTION_LIMIT)
    testing.expect_value(t, len(evicted_keys), 1)
    testing.expect_value(t, len(evicted_framebuffers), 1)
    for _, entry in cache {
        testing.expect_value(t, entry.idle_resets, u8(1))
    }

    // A framebuffer used before every reset stays; when it then sits idle for
    // the idle limit it expires.
    clear(&cache)
    single_key := gpu.VK_Framebuffer_Key {
        width = 1000,
    }
    cache[single_key] = {
        key            = single_key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x2000)),
    }
    for _ in 0 ..< gpu.VK_FRAMEBUFFER_CACHE_MAX_IDLE_RESETS {
        entry := cache[single_key]
        entry.idle_resets = 0
        cache[single_key] = entry
        gpu.vk_framebuffer_cache_retain_after_reset(&cache, &evicted_keys, &evicted_framebuffers)
        testing.expect_value(t, len(cache), 1)
    }
    for _ in 0 ..< gpu.VK_FRAMEBUFFER_CACHE_MAX_IDLE_RESETS {
        gpu.vk_framebuffer_cache_retain_after_reset(&cache, &evicted_keys, &evicted_framebuffers)
    }
    testing.expect_value(t, len(cache), 0)
    testing.expect_value(t, len(evicted_framebuffers), 1)
    testing.expect_value(t, len(evicted_keys), 1)
}

@(test)
test_vk_framebuffer_key_distinguishes_view_identity_and_order :: proc(t: ^testing.T) {
    device_impl := new(gpu.VK_Device_Impl)
    defer free(device_impl)
    buf := &device_impl.submitter.buffers[0]
    buf.framebuffer_cache.allocator = context.allocator
    defer delete(buf.framebuffer_cache)

    view := gpu.new_handle_packed(gpu.Texture_View, gpu.Device(nil), gpu.Handle_Packed(1))
    recycled := gpu.new_handle_packed(gpu.Texture_View, gpu.Device(nil), gpu.Handle_Packed(2))
    other := gpu.new_handle_packed(gpu.Texture_View, gpu.Device(nil), gpu.Handle_Packed(3))
    render_pass := vk.RenderPass(uintptr(0x10))

    base := gpu.VK_Framebuffer_Key {
        render_pass      = render_pass,
        width            = 32,
        height           = 32,
        attachment_count = 2,
    }
    base.texture_views[0].texture_view = view
    base.texture_views[1].texture_view = other

    recycled_key := base
    recycled_key.texture_views[0].texture_view = recycled

    swapped_key := base
    swapped_key.texture_views[0].texture_view = other
    swapped_key.texture_views[1].texture_view = view

    base_entry := gpu.VK_Framebuffer_Cache {
        key            = base,
        vk_framebuffer = vk.Framebuffer(uintptr(0x1000)),
    }
    _, inserted := gpu.vk_framebuffer_cache_insert_if_absent(device_impl, buf, &base_entry)
    testing.expect(t, inserted, "base framebuffer should insert")
    recycled_entry := gpu.VK_Framebuffer_Cache {
        key            = recycled_key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x2000)),
    }
    _, inserted = gpu.vk_framebuffer_cache_insert_if_absent(device_impl, buf, &recycled_entry)
    testing.expect(t, inserted, "a recycled view identity must miss the old entry")
    swapped_entry := gpu.VK_Framebuffer_Cache {
        key            = swapped_key,
        vk_framebuffer = vk.Framebuffer(uintptr(0x3000)),
    }
    _, inserted = gpu.vk_framebuffer_cache_insert_if_absent(device_impl, buf, &swapped_entry)
    testing.expect(t, inserted, "swapped attachment order must miss the old entry")
    testing.expect_value(t, len(buf.framebuffer_cache), 3)

    cached, found := gpu.vk_framebuffer_cache_lookup(device_impl, buf, &base)
    testing.expect(t, found)
    testing.expect_value(t, cached, vk.Framebuffer(uintptr(0x1000)))
}

@(test)
test_vk_framebuffer_cache_removes_render_pass_from_all_slots :: proc(t: ^testing.T) {
    device_impl := new(gpu.VK_Device_Impl)
    defer free(device_impl)
    device_impl.allocator = context.allocator
    first_buf := &device_impl.submitter.buffers[0]
    second_buf := &device_impl.submitter.buffers[1]
    first_buf.framebuffer_cache.allocator = context.allocator
    second_buf.framebuffer_cache.allocator = context.allocator
    defer delete(first_buf.framebuffer_cache)
    defer delete(second_buf.framebuffer_cache)

    removed_pass := vk.RenderPass(uintptr(0x10))
    retained_pass := vk.RenderPass(uintptr(0x20))

    removed_first := gpu.VK_Framebuffer_Key {
        render_pass = removed_pass,
        width       = 8,
        height      = 8,
    }
    removed_second := gpu.VK_Framebuffer_Key {
        render_pass = removed_pass,
        width       = 16,
        height      = 16,
    }
    retained := gpu.VK_Framebuffer_Key {
        render_pass = retained_pass,
        width       = 8,
        height      = 8,
    }
    first_buf.framebuffer_cache[removed_first] = {
        key            = removed_first,
        vk_framebuffer = vk.Framebuffer(uintptr(0x1000)),
    }
    first_buf.framebuffer_cache[retained] = {
        key            = retained,
        vk_framebuffer = vk.Framebuffer(uintptr(0x2000)),
    }
    second_buf.framebuffer_cache[removed_second] = {
        key            = removed_second,
        vk_framebuffer = vk.Framebuffer(uintptr(0x3000)),
    }

    matched: [dynamic]vk.Framebuffer
    matched.allocator = context.allocator
    defer delete(matched)
    gpu.vk_framebuffer_cache_remove_render_pass_collect(device_impl, removed_pass, &matched)

    testing.expect_value(t, len(matched), 2)
    testing.expect_value(t, matched[0], vk.Framebuffer(uintptr(0x1000)))
    testing.expect_value(t, matched[1], vk.Framebuffer(uintptr(0x3000)))
    testing.expect_value(t, len(first_buf.framebuffer_cache), 1)
    testing.expect_value(t, len(second_buf.framebuffer_cache), 0)
    _, retained_found := first_buf.framebuffer_cache[retained]
    testing.expect(t, retained_found, "unrelated render pass entry was removed")
}
