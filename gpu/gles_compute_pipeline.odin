#+build js
#+vet explicit-allocators
package gpu

/*
GLES compute pipeline implementation state.

Compute pipelines are not supported by the WebGL2/GLES backend, so only the
shared implementation header and a zero handle slot exist for type parity.
*/

/*
GLES compute pipeline implementation record.

Carries the shared compute-pipeline header with the embedded backend dispatch
table and the native GLES handle slot.
*/
Gles_Compute_Pipeline_Impl :: struct {
    using base: _Compute_Pipeline_Impl,
    // Native GLES compute-pipeline handle; unused by the WebGL2 backend.
    handle:     Gles_Compute_Pipeline_Handle,
}
