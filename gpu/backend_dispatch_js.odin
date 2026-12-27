#+build js
#+vet explicit-allocators
package gpu

/*
Static registration record of the active JS backend.

The JS build keeps one active backend (WebGPU first, GLES fallback). Handle-less
instance metadata queries have no instance argument, so they read this entry
after `create_instance` selects the active backend.
*/
_js_active_entry: ^Backend_Entry
