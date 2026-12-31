#+build js
package application

// Core
import "core:math/rand"

// Deterministic frame capture is only implemented by the native framework.
// Browser captures still seed the context random generator so examples that
// use core:math/rand produce reproducible frames across package and WGSL runs.

CAPTURE_SEED :: u64(1)

capture_configure :: proc(width, height: ^u32) {
	rand.reset(CAPTURE_SEED)
}

capture_active :: proc() -> bool {
	return false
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
