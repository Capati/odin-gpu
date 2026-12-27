#+vet explicit-allocators
package gpu

// Core
import "core:fmt"
import "core:log"
import "core:sync"

// Reports an error the way the rest of this port does: through the device's
// error-scope stack first, then its uncaptured-error callback, else the log.
// The caller returns an invalid handle after reporting.
gpu_report_error :: proc(
    device: Device,
    error_type: Error_Type,
    message: string,
    loc := #caller_location,
) {
    if device != nil {
        impl := _device_get_internal_impl(device, loc)
        if _device_capture_error_scope != nil &&
           _device_capture_error_scope(device, error_type, message, loc) {
            return
        }
        callback_info: Uncaptured_Error_Callback_Info
        {
            sync.shared_guard(&impl.state_mtx)
            callback_info = impl.uncaptured_error_callback
        }
        // Invoke the device's uncaptured-error callback when registered.
        if callback_info.callback != nil {
            device_ptr := device
            callback_info.callback(
                &device_ptr,
                error_type,
                message,
                callback_info.userdata1,
                callback_info.userdata2,
            )
            return
        }
    }
    // Fall back to the logger when no device callback handles the error.
    log.errorf("%s", message, location = loc)
}

/*
Reports `message` as a `.Validation` error for `device`.

Inputs:

- `device`: Device receiving the error.
- `message`: Diagnostic text.
*/
gpu_report_validation_error :: proc(device: Device, message: string, loc := #caller_location) {
    gpu_report_error(device, .Validation, message, loc)
}

/*
Reports an error attributed to one entry of a render pass's color attachment
list, so callers can tell which attachment was rejected.

Inputs:

- `device`: Device receiving the error.
- `index`: Color attachment index.
- `message`: Attachment-specific diagnostic text.
*/
gpu_report_color_attachment_error :: proc(
    device: Device,
    index: int,
    message: string,
    loc := #caller_location,
) {
    gpu_report_validation_error(
        device,
        fmt.tprintf("Color attachment at index %d is invalid: %s", index, message),
        loc,
    )
}

/*
Reports `message` when `condition` is false and returns the condition.

Creation entry points use this to accumulate failures and hand back an invalid
handle instead of aborting.

Inputs:

- `device`: Device receiving the validation error.
- `condition`: Condition that must hold.
- `message`: Diagnostic text reported when `condition` is false.

Returns:

- The original `condition` value.
*/
gpu_validate :: proc(
    device: Device,
    condition: bool,
    message: string,
    loc := #caller_location,
) -> bool {
    if !condition {
        gpu_report_validation_error(device, message, loc)
    }
    return condition
}
