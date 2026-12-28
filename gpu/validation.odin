#+vet explicit-allocators
package gpu

// Core
import "core:fmt"
import "core:log"
import "core:strings"
import "core:sync"

/*
Core validation error reporting and shared error-scope state.

Errors go to the innermost matching error scope first, then the device's
uncaptured-error callback and finally the logger. The shared scope stack lives
on `_Device_Impl` so native backends report through one implementation.
*/

/*
Reports an error the way the rest of this port does: through the device's
error-scope stack first, then its uncaptured-error callback, else the log.

The caller returns an invalid handle after reporting.

Inputs:

- `device`: Device receiving the error, or `nil` to log directly.
- `error_type`: Error class being reported.
- `message`: Diagnostic text.
*/
gpu_report_error :: proc(
    device: Device,
    error_type: Error_Type,
    message: string,
    loc := #caller_location,
) {
    if device != nil {
        impl := _device_get_internal_impl(device, loc)
        device_api := _device_get_device_api_impl(device, loc)
        // A captured error stops here without invoking the uncaptured callback.
        if device_api != nil && device_api.capture_error_scope != nil &&
           device_api.capture_error_scope(device, error_type, message, loc) {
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

/*
Reports a resource-budget violation with the actual count and configured limit.

Inputs:

- `device`: Device receiving the validation error.
- `actual`: Resource count requested by the descriptor.
- `limit`: Corresponding device limit.
- `message`: Base diagnostic text.
- `limit_name`: Name of the device-limit field included in the diagnostic.
- `stage`: Dense stage index (0 vertex, 1 fragment, 2 compute), or a negative
  value for a pipeline-wide limit.
- `loc`: Caller location reported with the error.

Returns:

- `true` when `actual <= limit`; otherwise reports the detailed error and
  returns `false`.
*/
gpu_validate_budget :: proc(
    device: Device,
    actual, limit: u64,
    message: string,
    limit_name: string,
    stage: int = -1,
    loc := #caller_location,
) -> bool {
    if actual <= limit {
        return true
    }
    stage_name: string
    switch stage {
    case 0:
        stage_name = "vertex stage"
    case 1:
        stage_name = "fragment stage"
    case 2:
        stage_name = "compute stage"
    case:
        stage_name = "stage"
    }
    if stage >= 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "%s: %s uses %d, limit %s is %d",
                message,
                stage_name,
                actual,
                limit_name,
                limit,
            ),
            loc,
        )
    } else {
        gpu_report_validation_error(
            device,
            fmt.tprintf("%s: %d used, limit %s is %d", message, actual, limit_name, limit),
            loc,
        )
    }
    return false
}

/*
Captures `error_type` and `message` in the innermost matching error scope.

The scope stack is searched newest to oldest. The first error captured by an
otherwise empty scope wins and later errors do not overwrite it.

Inputs:

- `device`: Device whose scope stack is checked.
- `error_type`: Error class to match against scope filters.
- `message`: Diagnostic text copied into the accepting scope.

Returns:

- `true` when an active scope captured the error.
*/
_device_capture_error_scope :: proc(
    device: Device,
    error_type: Error_Type,
    message: string,
    loc := #caller_location,
) -> bool {
    filter: Error_Filter
    #partial switch error_type {
    case .Validation:
        filter = .Validation
    case .Out_Of_Memory:
        filter = .Out_Of_Memory
    case .Internal:
        filter = .Internal
    case .No_Error, .Unknown:
        return false
    }

    impl := _device_get_internal_impl(device, loc)
    sync.guard(&impl.error_scopes_mtx)
    // Search from the innermost scope outward; the first matching scope captures
    // the error and keeps only its first error message.
    for index := len(impl.error_scopes) - 1; index >= 0; index -= 1 {
        scope := &impl.error_scopes[index]
        if scope.filter != filter {
            continue
        }
        if scope.error == .No_Error {
            scope.error = error_type
            scope.message = strings.clone(message, impl.allocator)
        }
        return true
    }
    return false
}

/*
Pushes a new error scope with `filter` onto the device's shared scope stack.

Inputs:

- `device`: Device receiving the scope.
- `filter`: Error class the scope captures.
*/
_device_push_error_scope :: proc(device: Device, filter: Error_Filter, loc := #caller_location) {
    impl := _device_get_internal_impl(device, loc)
    sync.guard(&impl.error_scopes_mtx)
    // Empty scopes carry no error until a matching report arrives.
    append(&impl.error_scopes, _Error_Scope{filter = filter})
}

/*
Pops the innermost error scope and reports its result through `callback_info`.

Inputs:

- `device`: Device whose scope stack is popped.
- `callback_info`: Callback and userdata notified with the scope result.

Returns:

- An empty, already-resolved future.
*/
_device_pop_error_scope :: proc(
    device: Device,
    callback_info: Pop_Error_Scope_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := _device_get_internal_impl(device, loc)

    status := Pop_Error_Scope_Status.Success
    error_type: Error_Type
    message: string
    {
        sync.guard(&impl.error_scopes_mtx)
        // Popping an empty stack reports an error callback instead of crashing.
        if len(impl.error_scopes) == 0 {
            status = .Error
        } else {
            scope := pop(&impl.error_scopes)
            error_type = scope.error
            message = scope.message
        }
    }

    // Run the callback outside the lock so it can push or pop scopes.
    if callback_info.callback != nil {
        callback_info.callback(
            status,
            error_type,
            message,
            callback_info.userdata1,
            callback_info.userdata2,
        )
    }
    if message != "" {
        delete(message, impl.allocator)
    }
    return {}
}

/*
Frees any messages left in active error scopes before device teardown.

Inputs:

- `impl`: Device header whose scope stack is destroyed.

Note:

- Clears the scope stack after freeing all captured messages.
*/
_device_error_scopes_destroy :: proc(impl: ^_Device_Impl) {
    // Free each captured message with the device allocator.
    for scope in impl.error_scopes {
        if scope.message != "" {
            delete(scope.message, impl.allocator)
        }
    }
    delete(impl.error_scopes)
    impl.error_scopes = nil
}
