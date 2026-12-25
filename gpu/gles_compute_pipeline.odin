#+build js
#+vet explicit-allocators
package gpu

Gles_Compute_Pipeline_Impl :: struct {
    using base: _Compute_Pipeline_Impl,
    handle:     Gles_Compute_Pipeline_Handle,
}
