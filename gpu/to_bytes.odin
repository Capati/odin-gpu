#+vet explicit-allocators
package gpu

// Core
import "core:bytes"
import "core:log"
import "core:mem"
import "core:reflect"
import "core:slice"

/*
Helpers for reinterpreting typed values as raw byte slices.

`slice_to_bytes`, `dynamic_array_to_bytes`, `any_to_bytes` and their
contextless variants validate in debug builds that the element type contains no
indirections before returning a raw view.
*/

/*
Reinterprets a byte slice as a slice of `T`.

Inverse of `to_bytes`. Usage: `from_bytes([]f32, bytes)`.

Inputs:

- `T`: Destination element type.
- `bytes`: Source byte slice.

Returns:

- Slice view over the same memory interpreted as `T`.
*/
from_bytes :: slice.reinterpret

/*
Converts a slice to bytes.

In debug builds the element type is inspected with reflection; types holding
indirections (pointers, slices, strings, maps, dynamic arrays, interfaces,
procedures) panic instead of producing a slice of dangling bytes.

Inputs:

- `s`: Slice to reinterpret as bytes.

Returns:

- Byte slice viewing the slice's storage.
*/
slice_to_bytes :: #force_inline proc(s: $T/[]$E, loc := #caller_location) -> []u8 {
    when ODIN_DEBUG {
        _check_to_bytes(E, loc)
    }
    return slice.to_bytes(s)
}

/*
Converts a dynamic array to bytes.

Inputs:

- `arr`: Dynamic array to reinterpret as bytes.

Returns:

- Byte slice viewing the dynamic array's storage.
*/
dynamic_array_to_bytes :: #force_inline proc(
    arr: $T/[dynamic]$E,
    loc := #caller_location,
) -> []u8 {
    when ODIN_DEBUG {
        _check_to_bytes(E, loc)
    }
    return slice.to_bytes(arr[:])
}

/*
Converts an `any` value to bytes.

Inputs:

- `v`: Value to reinterpret as bytes.

Returns:

- Byte slice viewing the value's storage.
*/
any_to_bytes :: proc(v: any, loc := #caller_location) -> []u8 {
    when ODIN_DEBUG {
        _check_to_bytes(v.id, loc)
    }
    return mem.any_to_bytes(v)
}

/*
Converts the unread portion of a byte buffer to bytes.

Inputs:

- `b`: Buffer whose unread tail is returned.

Returns:

- Byte slice from the read offset to the buffer end.
*/
buffer_stream_to_bytes :: #force_inline proc "contextless" (b: bytes.Buffer) -> []u8 {
    return b.buf[b.off:]
}

/*
Rejects converting a map to bytes at compile time.

Maps cannot be reinterpreted as bytes; instantiating this panics as a
compile-time error.
*/
map_to_bytes :: proc "contextless" (m: $T/map[$K]$V) -> []u8 {
    #panic("Cannot fully convert [map] to bytes")
}

/*
Contextless variant of `slice_to_bytes` without debug type validation.

Inputs:

- `s`: Slice to reinterpret as bytes.

Returns:

- Byte slice viewing the slice's storage.
*/
slice_to_bytes_contextless :: slice.to_bytes

/*
Contextless variant of `dynamic_array_to_bytes` without debug validation.

Inputs:

- `arr`: Dynamic array to reinterpret as bytes.

Returns:

- Byte slice viewing the dynamic array's storage.
*/
dynamic_array_to_bytes_contextless :: #force_inline proc "contextless" (
    arr: $T/[dynamic]$E,
) -> []u8 {
    return slice.to_bytes(arr[:])
}

/*
Contextless variant of `any_to_bytes` without debug type validation.

Inputs:

- `v`: Value to reinterpret as bytes.

Returns:

- Byte slice viewing the value's storage.
*/
any_to_bytes_contextless :: mem.any_to_bytes

/*
Overloaded byte-view conversion for slices, buffers and `any` values.

Inputs:

- `value`: Slice, `bytes.Buffer`, dynamic array, map or `any` to reinterpret.

Returns:

- Byte slice viewing the input storage.
*/
to_bytes :: proc {
    slice_to_bytes,
    buffer_stream_to_bytes,
    dynamic_array_to_bytes,
    map_to_bytes,
    any_to_bytes,
}

/*
Contextless overloaded byte-view conversion without debug validation.

Inputs:

- `value`: Slice, `bytes.Buffer`, dynamic array, map or `any` to reinterpret.

Returns:

- Byte slice viewing the input storage.
*/
to_bytes_contextless :: proc {
    slice_to_bytes_contextless,
    buffer_stream_to_bytes,
    dynamic_array_to_bytes_contextless,
    map_to_bytes,
    any_to_bytes_contextless,
}

/*
Panics when a type cannot safely be viewed as bytes.

Inputs:

- `T`: Type to validate.
*/
@(private)
_check_to_bytes :: proc(T: typeid, loc := #caller_location) {
    if !_can_be_bytes(T) {
        log.panicf("Cannot fully convert %v to bytes: type holds indirections", T, location = loc)
    }
}

/*
Reports whether a type contains no indirections and can be viewed as bytes.

Inputs:

- `T`: Type to inspect.

Returns:

- `true` when the type's representation is fully inline.
*/
@(private)
_can_be_bytes :: proc(T: typeid) -> bool {
    if T == nil {
        return true
    }

    id := reflect.typeid_core(T)
    kind := reflect.type_kind(id)

    // Unwrap fixed arrays and enumerated arrays before inspecting elements.
    for kind == .Array || kind == .Enumerated_Array {
        id = reflect.typeid_core(reflect.typeid_elem(id))
        kind = reflect.type_kind(id)
    }

    #partial switch kind {
    case .Struct:
        for field in reflect.struct_field_types(id) {
            if !_can_be_bytes(field.id) {
                return false
            }
        }
        return true

    case .Union:
        if info, ok := type_info_of(id).variant.(^reflect.Type_Info_Union); ok {
            for variant in info.variants {
                if !_can_be_bytes(variant.id) {
                    return false
                }
            }
        }
        return true

    case .Slice,
         .Dynamic_Array,
         .Map,
         .Pointer,
         .Multi_Pointer,
         .String,
         .Procedure,
         .Type_Id,
         .Any,
         .Soa_Pointer:
        return false
    }

    return true
}
