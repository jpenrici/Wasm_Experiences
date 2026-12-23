cmake_minimum_required(VERSION 3.20)
project(Sample_03_LinearMemory LANGUAGES CXX)

# Shared lab helpers (C++ standard, warnings, Emscripten link flags).
include("${WASM_LAB_TOOLS_DIR}/cmake/WasmLab.cmake" OPTIONAL
        RESULT_VARIABLE WASM_LAB_LOADED)
if(NOT WASM_LAB_LOADED)
  message(
    FATAL_ERROR
      "WasmLab.cmake not found. Build through: ./run.pl build Sample_03")
endif()

# MODULE: library-style module driven from JS. HEAPU8 is the one raw view of the
# linear memory that the JS facade (js/driver.mjs) is allowed to touch.
wasm_lab_add_experiment(Sample_03_LinearMemory SOURCES src/main.cpp MODULE
                        RUNTIME_METHODS HEAPU8)
