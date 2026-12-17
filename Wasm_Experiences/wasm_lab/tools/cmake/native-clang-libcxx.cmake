#[[
# Toolchain file: native build with Clang and LLVM's libc++ instead of libstdc++.
# Needs the libc++ development packages (Debian: libc++-dev libc++abi-dev).
#]]
set(CMAKE_C_COMPILER clang)
set(CMAKE_CXX_COMPILER clang++)
set(CMAKE_CXX_FLAGS_INIT "-stdlib=libc++")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-stdlib=libc++")
