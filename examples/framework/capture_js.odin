#+build js
package application

// Core
import "core:math/rand"

// Browser capture mode is opt-in with `-define:ODIN_CAPTURE=true`. Normal web
// builds keep their live timings and default random seeding; capture builds
// seed the context random generator and hide live measurement fields so
// examples using core:math/rand produce reproducible frames across package and
// WGSL runs.
ODIN_CAPTURE :: #config(ODIN_CAPTURE, false)

CAPTURE_SEED :: u64(1)

capture_configure :: proc(width, height: ^u32) {
	when ODIN_CAPTURE {
		rand.reset(CAPTURE_SEED)
	}
}

capture_active :: proc() -> bool {
	return ODIN_CAPTURE
}

capture_get_time :: proc() -> f32 {
	return 0
}

capture_delta_time :: proc() -> f32 {
	return 0
}

capture_should_stop :: proc() -> bool {
	return false
}

capture_window_hidden :: proc() -> bool {
	return false
}

capture_ignore_input :: proc() -> bool {
	return false
}

capture_present :: proc(frame: Frame_Texture) {}

capture_after_present :: proc() {}
