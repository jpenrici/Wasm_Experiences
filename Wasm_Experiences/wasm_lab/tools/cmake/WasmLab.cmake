#[[
# Shared helpers for every lab experiment (included by each CMakeLists.txt).
# Variables normally passed in by run.pl:
#   WASM_LAB_TOOLS_DIR      absolute path of the lab's tools/ directory
#   WASM_LAB_TOOLCHAIN      gcc | clang | emscripten
#   WASM_LAB_CXX_STANDARD   C++ standard for every experiment (default 23)
#]]
include_guard(GLOBAL)

set(WASM_LAB_CXX_STANDARD
    "23"
    CACHE STRING "C++ standard used by lab experiments")
set(WASM_LAB_TOOLCHAIN
    "unknown"
    CACHE STRING "Toolchain id passed by run.pl")

#[[
# wasm_lab_add_experiment(<name> SOURCES <files...> [LIBRARIES <libs...>] [DEFINITIONS <defs...>]
#                         [MODULE | EMBIND] [RUNTIME_METHODS <names...>] [EXCEPTIONS])
#   MODULE: library-style Emscripten module. Exports a JS factory (createModule)
#           instead of running main(); a JS driver instantiates it.
#   EMBIND: MODULE plus the embind library.
#   RUNTIME_METHODS: JS runtime helpers to export (e.g. HEAPU8), for MODULE/EMBIND.
#   EXCEPTIONS: C++ exceptions under Emscripten (-fwasm-exceptions). Emscripten
#           disables them by default and a throw aborts; native toolchains are unaffected.
#]]
function(wasm_lab_add_experiment name)
  cmake_parse_arguments(PARSE_ARGV 1 ARG "EMBIND;MODULE;EXCEPTIONS" ""
                        "SOURCES;LIBRARIES;DEFINITIONS;RUNTIME_METHODS")
  if(ARG_EMBIND)
    set(ARG_MODULE ON)
  endif()
  if(NOT ARG_SOURCES)
    message(FATAL_ERROR "wasm_lab_add_experiment(${name}): SOURCES is required")
  endif()

  add_executable(${name} ${ARG_SOURCES})
  set_target_properties(
    ${name}
    PROPERTIES CXX_STANDARD ${WASM_LAB_CXX_STANDARD}
               CXX_STANDARD_REQUIRED ON
               CXX_EXTENSIONS OFF
               # run.pl looks for artifacts in <build dir>/bin
               RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")
  target_compile_options(${name} PRIVATE -Wall -Wextra -Wpedantic)
  if(ARG_LIBRARIES)
    target_link_libraries(${name} PRIVATE ${ARG_LIBRARIES})
  endif()
  if(ARG_DEFINITIONS)
    target_compile_definitions(${name} PRIVATE ${ARG_DEFINITIONS})
  endif()

  if(EMSCRIPTEN)
    # One output (.js + .wasm) that runs in the browser and in Node.
    target_link_options(${name} PRIVATE -sENVIRONMENT=web,node
                        -sALLOW_MEMORY_GROWTH=1)
    if(ARG_EXCEPTIONS)
      # Needed at compile time and at link time (the link picks matching system
      # libraries).
      target_compile_options(${name} PRIVATE -fwasm-exceptions)
      target_link_options(${name} PRIVATE -fwasm-exceptions)
    endif()
    if(ARG_MODULE)
      # The runtime must stay alive after instantiation, so no EXIT_RUNTIME.
      target_link_options(${name} PRIVATE -sMODULARIZE=1
                          -sEXPORT_NAME=createModule)
      if(ARG_EMBIND)
        target_link_libraries(${name} PRIVATE embind)
      endif()
      if(ARG_RUNTIME_METHODS)
        list(JOIN ARG_RUNTIME_METHODS "," _wasm_lab_methods)
        target_link_options(${name} PRIVATE
                            "-sEXPORTED_RUNTIME_METHODS=${_wasm_lab_methods}")
      endif()
    else()
      # Flush stdio and fire Module.onExit when main returns.
      target_link_options(${name} PRIVATE -sEXIT_RUNTIME=1)
    endif()
  elseif(ARG_MODULE)
    message(FATAL_ERROR "MODULE/EMBIND need the Emscripten toolchain")
  endif()

  message(
    STATUS
      "wasm_lab: ${name} toolchain=${WASM_LAB_TOOLCHAIN} c++${WASM_LAB_CXX_STANDARD}"
  )
endfunction()
