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
    log.errorf("%s", message, location = loc)
}

gpu_report_validation_error :: proc(device: Device, message: string, loc := #caller_location) {
    gpu_report_error(device, .Validation, message, loc)
}

// Reports an error attributed to one entry of a render pass's color
// attachment list, so callers can tell which attachment was rejected.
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

// `gpu_validate` reports `message` when `condition` is false and returns the
// condition, so creation entry points can accumulate failures and hand back an
// invalid handle instead of aborting.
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
