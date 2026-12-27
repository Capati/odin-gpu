#!/usr/bin/env sh
# Builds imgui_wasm.o for js_wasm32 the same way Odin's vendor packages
# (vendor:cgltf, vendor:stb/*) ship prebuilt wasm objects: compile with clang++
# against vendor/libc-shim, then relocatable-link into a single object.
#
# Requires clang++ and wasm-ld from the same LLVM toolchain, plus the
# deps/imgui and generated sources produced by premake5.lua.
set -e

cxx=${CXX:-clang++}
wasm_ld=${WASM_LD:-wasm-ld}
ODIN_ROOT=${ODIN_ROOT:-$(odin root | tr -d '\r' | sed 's/[\\/]*$//')}

HERE=$(cd "$(dirname "$0")" && pwd)
BUILD_DIR="$HERE/build"
IMGUI_DIR="$BUILD_DIR/deps/imgui"
GENERATED_DIR="$BUILD_DIR/generated"
OBJ_DIR="$BUILD_DIR/obj_wasm"
OUT="$HERE/imgui_wasm.o"

mkdir -p "$OBJ_DIR"

compile() {
	"$cxx" -c -Os --target=wasm32 --sysroot="$ODIN_ROOT/vendor/libc-shim" \
		-fno-exceptions -fno-rtti -fno-threadsafe-statics -fno-use-cxa-atexit \
		-DIMGUI_DISABLE_OBSOLETE_FUNCTIONS -DIMGUI_DISABLE_OBSOLETE_KEYIO \
		-DIMGUI_DISABLE_FILE_FUNCTIONS -DIMGUI_DISABLE_DEFAULT_SHELL_FUNCTIONS \
		-DIMGUI_DISABLE_TIME_FUNCTIONS \
		-I"$IMGUI_DIR" -I"$GENERATED_DIR" "$1" -o "$2"
}

compile "$IMGUI_DIR/imgui.cpp"         "$OBJ_DIR/imgui_core.o"
compile "$IMGUI_DIR/imgui_draw.cpp"    "$OBJ_DIR/imgui_draw.o"
compile "$IMGUI_DIR/imgui_widgets.cpp" "$OBJ_DIR/imgui_widgets.o"
compile "$IMGUI_DIR/imgui_tables.cpp"  "$OBJ_DIR/imgui_tables.o"
compile "$IMGUI_DIR/imgui_demo.cpp"    "$OBJ_DIR/imgui_demo.o"
compile "$GENERATED_DIR/dcimgui.cpp"   "$OBJ_DIR/dcimgui.o"

"$wasm_ld" -r "$OBJ_DIR"/*.o -o "$OUT"
rm -rf "$OBJ_DIR"
echo "Built $OUT"
