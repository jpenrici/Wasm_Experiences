cmake_minimum_required(VERSION 3.20)
project(Sample_04_Exceptions LANGUAGES CXX)

# Shared lab helpers (C++ standard, warnings, Emscripten link flags).
include("${WASM_LAB_TOOLS_DIR}/cmake/WasmLab.cmake" OPTIONAL RESULT_VARIABLE WASM_LAB_LOADED)
if(NOT WASM_LAB_LOADED)
  message(FATAL_ERROR "WasmLab.cmake not found. Build through: ./run.pl build Sample_04")
endif()

# EXCEPTIONS: Emscripten turns C++ exceptions off by default (a throw aborts the
# program); this enables the native WebAssembly implementation (-fwasm-exceptions).
wasm_lab_add_experiment(Sample_04_Exceptions SOURCES src/main.cpp EXCEPTIONS)
