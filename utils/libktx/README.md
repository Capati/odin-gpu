# libktx (read-only)

Pure-Odin, CPU-side reader for KTX1 and KTX2 texture containers. The package
parses and validates headers, DFD and KVD metadata, exposes texture layout
information and image data slices, inflates zlib/zstd supercompressed KTX2
levels, and builds the `ktx info` text and JSON reports. It does not depend on
`gpu/` or any graphics backend and builds for native and `js_wasm32` targets.
File-backed streams are native-only; `create_from_file` and its typed variants
have JS assert stubs.

## Scope

- KTX1 and KTX2 creation from memory, stream, named files, and file paths.
- Level/image size and offset calculations, row pitch, element size, KVD
  metadata, orientation, DFD getters, and match checks.
- Image data loading, external load buffers, deflated loading, and level/face
  iteration.
- Supercompression schemes `None`, `Zstd` (pure-Odin decoder), and `Zlib`.
- `ktxinfo` text and JSON output builders working on `strings.Builder`.

Deferred surface (returns `.Unsupported_Feature` or is not exposed): file
writers, Basis-LZ/UASTC transcoding, `Basis_LZ` and
`Uastc_Hdr_6x6_Intermediate` level decoding, ASTC software decoding, GPU upload
paths, and the zstd encoder.

## Usage

```odin
import "core:strings"
import "utils:libktx"

texture, err := libktx.create_from_memory(bytes)
if err != .Success {
    // handle error
}
defer libktx.texture_destroy(texture)

if err = libktx.texture_load_image_data(texture, nil); err != .Success {
    // handle error
}
data := libktx.texture_get_data(texture)
```

Information reports are written into a builder:

```odin
out := strings.builder_make()
defer strings.builder_destroy(&out)
err := libktx.print_info_for_memory(bytes, &out)
```

## Tests

Run from the repository root:

```shell
odin test utils/libktx
python tests/tests.py utils/libktx
python tools/doc_coverage.py utils/libktx --check
```

The suite tracks every create/load/destroy path with
`mem.Tracking_Allocator`, covers the curated fixtures in `resources/`,
synthetic malformed headers, zstd frames, DFD/SGD/KVD rendering and
big-endian KTX1 input.

`cts/` is the KTX-Software-CTS git submodule (`git submodule update --init
utils/libktx/cts`) with the `clitests/` manifests, inputs and golden outputs.
The `ktx info` golden tests are wired for KTX1, KTX2 sample files and the
invalid-file corpus; the remaining CTS suites are available locally for future
ports.

## Attribution

The behaviour, format tables and tests are derived from
[KhronosGroup/KTX-Software](https://github.com/KhronosGroup/KTX-Software)
(Apache-2.0, see `LICENSE`) and KTX-Software-CTS fixtures (Apache-2.0, see
`resources/LICENSE`). The zstd decoder follows the zstd reference decompression
sources (BSD-3-Clause, see `LICENSE-ZSTD.txt`).
