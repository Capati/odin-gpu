#+build js
package application

// Core
import "core:math/rand"

// Browser captures use the deterministic host frame loop and seed the context
// random generator so examples that use core:math/rand produce reproducible
// frames across package and WGSL runs. Treat browser runs as capture mode so
// examples hide live measurement fields that would otherwise vary per capture.

CAPTURE_SEED :: u64(1)

capture_configure :: proc(width, height: ^u32) {
	rand.reset(CAPTURE_SEED)
}

capture_active :: proc() -> bool {
	return true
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
