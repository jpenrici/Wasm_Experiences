# wasm_lab

A laboratory for Wasm and modern C++.
Each experiment is a directory containing an `experiment.conf` file (manifest) and a `CMakeLists.txt` file.

The `run.pl` file is used to compile, execute, and compare the experiments.

```
./run.pl check [--probe]         # environment; --probe re-probes for C++ resources
./run.pl list                    # experiments, applicable toolchains, and requirements
./run.pl build   [exp] [-t gcc,clang,clang-libcxx,emscripten]
./run.pl run     [exp] [-t ...]  # Wasm runs via Node
./run.pl compare [exp]           # compares output across toolchains (lines marked "[env]" are ignored)
./run.pl serve   [--port 8080]   # browser: http://127.0.0.1:8080/
./run.pl clean   [exp]
```

`[exp]` accepts a name, a unique prefix (`Sample_01`), a path (`Basic/Sample_01_PrintFormat`),
a category (`Basic`), or `all`.

## Toolchains

| id             | what it is                                           |
|----------------|------------------------------------------------------|
| `gcc`          | Native GCC (libstdc++)                               |
| `clang`        | Native Clang (libstdc++)                             |
| `clang-libcxx` | Native Clang with libc++ (`apt install libc++-dev libc++abi-dev`) |
| `emscripten`   | WebAssembly (libc++), Node, and browser              |

Comparing `clang` with `clang-libcxx` isolates the effect of the standard library; comparing `clang-libcxx` with `emscripten` isolates the effect of the target (native vs. Wasm).

## `requires` in the manifest

```
requires = format, print
```

Known features: `format`, `print`, `ranges`, `expected`, `generator` (listed in `tools/lib/WasmLab/Check.pm`).
A feature is considered "supported" if a small program using it successfully **compiles and links** with the toolchain.
The result is cached in `build/.probe/cache.json` (keyed by toolchain, C++ standard, and compiler version). Toolchains that lack a required feature are skipped, with an `[SKIP]` warning; this allows experiment code to use the feature without needing `#if` guards. Running `./run.pl check --probe` displays the matrix and updates the cache (use this, for example, after installing `libc++`). `yes*` indicates that it compiles, but the corresponding `__cpp_lib_*` macro is not defined.

## Embind experiments (`driver`)

An Embind module does not have a `main()` function; it is a library that is instantiated by JavaScript.
In CMake, use `wasm_lab_add_experiment(<name> SOURCES ... EMBIND)` (this enables Embind and generates the `createModule` factory, without `EXIT_RUNTIME`). In the manifest, `driver = js/driver.mjs` points to a JS module that exports a `run(module, log)` function. The same driver runs in Node (`tools/node/host.mjs`, via `./run.pl run`) and in the browser (`./run.pl serve`).
In C++, remember to call `.delete()` on objects created in JS, as the JavaScript garbage collector will not free them.

## New experiment

For new experiment: create `Directory_Name/Sample_Name/` containing `experiment.conf`, `CMakeLists.txt` (copied from the HelloWorld example), and the source files of new experiment. No other changes are required.

Useful variables: `EMSCRIPTEN_ROOT` (if the root is not detected).
