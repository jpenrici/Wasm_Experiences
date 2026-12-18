cmake_minimum_required(VERSION 3.20)
project(Sample_01_PrintFormat LANGUAGES CXX)

# Shared lab helpers (C++ standard, warnings, Emscripten link flags).
include("${WASM_LAB_TOOLS_DIR}/cmake/WasmLab.cmake" OPTIONAL
        RESULT_VARIABLE WASM_LAB_LOADED)
if(NOT WASM_LAB_LOADED)
  message(
    FATAL_ERROR
      "WasmLab.cmake not found. Build through: ./run.pl build Sample_01")
endif()

wasm_lab_add_experiment(Sample_01_PrintFormat SOURCES src/main.cpp)
