#+build js
package application

// Deterministic frame capture is only implemented by the native framework.

capture_configure :: proc(width, height: ^u32) {}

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
