#[[
# Toolchain file: WebAssembly through Emscripten.
# Delegates to Emscripten's own CMake platform module. run.pl exports its
# location in WASM_LAB_EMSCRIPTEN_ROOT (an environment variable, so CMake's
# try_compile sub-projects see it as well).
#]]
set(_wasm_lab_platform
    "$ENV{WASM_LAB_EMSCRIPTEN_ROOT}/cmake/Modules/Platform/Emscripten.cmake")

if(NOT EXISTS "${_wasm_lab_platform}")
  message(
    FATAL_ERROR "Emscripten platform module not found: ${_wasm_lab_platform}\n"
                "Run through ./run.pl, or export WASM_LAB_EMSCRIPTEN_ROOT.")
endif()

include("${_wasm_lab_platform}")
