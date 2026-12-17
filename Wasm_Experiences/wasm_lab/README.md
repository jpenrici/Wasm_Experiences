# wasm_lab

A laboratory for Wasm and modern C++.
Each experiment is a directory containing an `experiment.conf` file (manifest) and a `CMakeLists.txt` file.

The `run.pl` file is used to compile, execute, and compare the experiments.

```
./run.pl check [--probe]         # Checks the environment
./run.pl list                    # List discovered experiments
./run.pl build   [exp] [-t gcc,clang,emscripten]
./run.pl run     [exp] [-t ...]  # Wasm runs via Node
./run.pl compare [exp]           # Native output vs. Wasm (lines marked "[env]" are ignored)
./run.pl serve   [--port 8080]   # Browser: http://127.0.0.1:8080/
./run.pl clean   [exp]
```

For new experiment: create `Directory_Name/Sample_Name/` containing `experiment.conf`, `CMakeLists.txt` (copied from the HelloWorld example), and the source files of new experiment. No other changes are required.

Useful variables: `EMSCRIPTEN_ROOT` (if the root is not detected), `IN_CACHE`.

