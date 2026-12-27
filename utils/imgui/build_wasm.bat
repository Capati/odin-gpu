@echo off
setlocal enabledelayedexpansion

for /f "delims=" %%i in ('odin root') do set ODIN_ROOT=%%i

set HERE=%~dp0
set BUILD_DIR=%HERE%build
set IMGUI_DIR=%BUILD_DIR%\deps\imgui
set GENERATED_DIR=%BUILD_DIR%\generated
set OBJ_DIR=%BUILD_DIR%\obj_wasm
set OUT=%HERE%imgui_wasm.o

if exist "%OBJ_DIR%" rmdir /s /q "%OBJ_DIR%"
mkdir "%OBJ_DIR%"

set FLAGS=-c -Os --target=wasm32 --sysroot="%ODIN_ROOT%\vendor\libc-shim" ^
 -fno-exceptions -fno-rtti -fno-threadsafe-statics -fno-use-cxa-atexit ^
 -DIMGUI_DISABLE_OBSOLETE_FUNCTIONS -DIMGUI_DISABLE_OBSOLETE_KEYIO ^
 -DIMGUI_DISABLE_FILE_FUNCTIONS -DIMGUI_DISABLE_DEFAULT_SHELL_FUNCTIONS ^
 -DIMGUI_DISABLE_TIME_FUNCTIONS -I"%IMGUI_DIR%" -I"%GENERATED_DIR%"

clang++ !FLAGS! "%IMGUI_DIR%\imgui.cpp" -o "%OBJ_DIR%\imgui_core.o" || exit /b 1
clang++ !FLAGS! "%IMGUI_DIR%\imgui_draw.cpp" -o "%OBJ_DIR%\imgui_draw.o" || exit /b 1
clang++ !FLAGS! "%IMGUI_DIR%\imgui_widgets.cpp" -o "%OBJ_DIR%\imgui_widgets.o" || exit /b 1
clang++ !FLAGS! "%IMGUI_DIR%\imgui_tables.cpp" -o "%OBJ_DIR%\imgui_tables.o" || exit /b 1
clang++ !FLAGS! "%IMGUI_DIR%\imgui_demo.cpp" -o "%OBJ_DIR%\imgui_demo.o" || exit /b 1
clang++ !FLAGS! "%GENERATED_DIR%\dcimgui.cpp" -o "%OBJ_DIR%\dcimgui.o" || exit /b 1

wasm-ld -r "%OBJ_DIR%\imgui_core.o" "%OBJ_DIR%\imgui_draw.o" "%OBJ_DIR%\imgui_widgets.o" ^
 "%OBJ_DIR%\imgui_tables.o" "%OBJ_DIR%\imgui_demo.o" "%OBJ_DIR%\dcimgui.o" -o "%OUT%" || exit /b 1

rmdir /s /q "%OBJ_DIR%"
echo Built %OUT%
