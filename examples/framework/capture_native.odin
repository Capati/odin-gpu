#+build !js
package application

// Core
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strconv"

// Local packages
import "../../gpu"

/*
Deterministic single-frame capture for native examples.

Set `ODIN_CAPTURE_PATH` to a file path to enable capture mode. In capture mode
the framework hides the window, fixes the framebuffer size, frame step, frame
count, input stream and random seed, reads back the final presented frame as
tightly packed 4-byte texels, and exits after the final present. The other
capture settings are optional environment overrides; the defaults are chosen so
the same run is reproducible across package and WGSL paths.
*/
CAPTURE_DEFAULT_WIDTH  :: 640
CAPTURE_DEFAULT_HEIGHT :: 360
CAPTURE_DEFAULT_FRAMES :: 8
CAPTURE_DT             :: f32(1.0 / 60.0)
CAPTURE_SEED           :: u64(1)
CAPTURE_PATH_CAPACITY  :: 1024

Capture_State :: struct {
	active:    bool,
	path_buf:  [CAPTURE_PATH_CAPACITY]u8,
	path:      string,
	width:     u32,
	height:    u32,
	frames:    u32,
	time:      f32,
	presented: u32,
	saved:     bool,
	failed:    bool,
}

@(private = "file")
g_capture: Capture_State

@(private = "file")
capture_parse_u32 :: proc(buf: []u8, key: string, fallback: u32) -> u32 {
	value := os.get_env(buf, key)
	if value == "" {
		return fallback
	}
	parsed, ok := strconv.parse_u64_of_base(value, 10)
	if !ok || parsed == 0 || parsed > u64(max(u32)) {
		return fallback
	}
	return u32(parsed)
}

capture_configure :: proc(width, height: ^u32) {
	g_capture = {}

	g_capture.path = os.get_env(g_capture.path_buf[:], "ODIN_CAPTURE_PATH")
	if g_capture.path == "" {
		return
	}

	// Keep the path slice backed by the fixed buffer and decoupled from any
	// later temporary allocator use.
	path_len := len(g_capture.path)
	if path_len >= CAPTURE_PATH_CAPACITY {
		path_len = CAPTURE_PATH_CAPACITY - 1
	}
	g_capture.path_buf[path_len] = 0
	g_capture.path = string(g_capture.path_buf[:path_len])

	value_buf: [64]u8
	g_capture.width = capture_parse_u32(value_buf[:], "ODIN_CAPTURE_WIDTH", CAPTURE_DEFAULT_WIDTH)
	g_capture.height = capture_parse_u32(value_buf[:], "ODIN_CAPTURE_HEIGHT", CAPTURE_DEFAULT_HEIGHT)
	g_capture.frames = capture_parse_u32(value_buf[:], "ODIN_CAPTURE_FRAMES", CAPTURE_DEFAULT_FRAMES)
	g_capture.time = 0
	g_capture.presented = 0
	g_capture.saved = false
	g_capture.failed = false
	g_capture.active = true

	width^ = g_capture.width
	height^ = g_capture.height

	// Seed the context random generator so examples that use core:math/rand do
	// not depend on entropy.
	rand.reset(CAPTURE_SEED)
	fmt.printfln(
		"CAPTURE configured path=%s frames=%d size=%dx%d dt=%.9f seed=%d",
		g_capture.path,
		g_capture.frames,
		g_capture.width,
		g_capture.height,
		CAPTURE_DT,
		CAPTURE_SEED,
	)
}

capture_active :: proc() -> bool {
	return g_capture.active
}

capture_get_time :: proc() -> f32 {
	return g_capture.time
}

capture_delta_time :: proc() -> f32 {
	return CAPTURE_DT
}

capture_should_stop :: proc() -> bool {
	return g_capture.active && g_capture.presented >= g_capture.frames
}

capture_window_hidden :: proc() -> bool {
	return g_capture.active
}

capture_ignore_input :: proc() -> bool {
	return g_capture.active
}

@(private = "file")
capture_readback :: proc(frame: Frame_Texture) {
	width := g_capture.width
	height := g_capture.height
	row_bytes := width * 4
	row_pitch := (row_bytes + gpu.COPY_BYTES_PER_ROW_ALIGNMENT - 1) &
		~u32(gpu.COPY_BYTES_PER_ROW_ALIGNMENT - 1)
	buffer_size := u64(row_pitch) * u64(height)

	readback := gpu.device_create_buffer(
		g_ctx.device,
		{
			label = "capture readback",
			usage = {.Map_Read, .Copy_Dst},
			size = buffer_size,
		},
	)
	if readback == {} {
		g_capture.failed = true
		fmt.eprintfln("CAPTURE failed: could not create readback buffer")
		return
	}
	defer gpu.buffer_release(readback)

	encoder := gpu.device_create_command_encoder(g_ctx.device)
	if encoder == {} {
		g_capture.failed = true
		fmt.eprintfln("CAPTURE failed: could not create command encoder")
		return
	}
	defer gpu.command_encoder_release(encoder)

	gpu.command_encoder_copy_texture_to_buffer(
		encoder,
		gpu.Texel_Copy_Texture_Info{texture = frame.texture, aspect = .All},
		gpu.Texel_Copy_Buffer_Info {
			buffer = readback,
			layout = {
				offset = 0,
				bytes_per_row = row_pitch,
				rows_per_image = height,
			},
		},
		{width = width, height = height, depth_or_array_layers = 1},
	)
	cmdbuf := gpu.command_encoder_finish(encoder)
	defer gpu.command_buffer_release(cmdbuf)
	gpu.queue_submit(g_ctx.queue, {cmdbuf})

	mapped := gpu.buffer_map_sync(readback, .Read, 0, 0)
	if mapped == nil {
		g_capture.failed = true
		fmt.eprintfln("CAPTURE failed: could not map readback buffer")
		return
	}

	raw := make([]u8, int(row_bytes) * int(height), g_ctx.allocator)
	defer delete(raw, g_ctx.allocator)
	src := ([^]u8)(mapped)
	for y in 0 ..< height {
		src_offset := int(y) * int(row_pitch)
		dst_offset := int(y) * int(row_bytes)
		copy(raw[dst_offset:][:int(row_bytes)], src[src_offset:][:int(row_bytes)])
	}
	gpu.buffer_unmap(readback)

	if err := os.write_entire_file(g_capture.path, raw); err != nil {
		g_capture.failed = true
		fmt.eprintfln("CAPTURE failed: could not write %s: %v", g_capture.path, err)
		return
	}

	fmt.printfln(
		"CAPTURE saved path=%s width=%d height=%d format=%v bytes=%d",
		g_capture.path,
		width,
		height,
		g_ctx.render_format,
		len(raw),
	)
}

capture_present :: proc(frame: Frame_Texture) {
	if !g_capture.active || g_capture.saved {
		return
	}
	if g_capture.presented + 1 < g_capture.frames {
		return
	}
	g_capture.saved = true
	capture_readback(frame)
}

capture_after_present :: proc() {
	if !g_capture.active {
		return
	}
	g_capture.presented += 1
	g_capture.time += CAPTURE_DT
}
