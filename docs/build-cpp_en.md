# Building the C++ engine and sam3_service

`cpp/` is a derivative tree of upstream `ropoctl/sam3cpp` (Apache-2.0): C++17 + CMake, inference backends on ggml (CPU / CUDA / Vulkan / Metal). The repository ships sources only, no build outputs and no weights.

## Requirements

- Windows x64 for the bundled `*.ps1` build scripts (they need PowerShell 7 / `pwsh`).
- Visual Studio 2022 (MSVC, Desktop development with C++ workload) and CMake (the VS copy is enough).
- zlib: `find_package(ZLIB REQUIRED)`; either vcpkg (defaults to a `vcpkg` root, triplet `x64-windows`) or point `-ZlibRoot` / `ZLIB_ROOT` at any x64 zlib prefix containing `include\zlib.h` and `lib\zlib.lib` or `lib\zlibstatic.lib`. `cpp\zlib_static\build_zlib.bat <zlib-source-dir>` builds a static zlib from source.
- Optional CUDA Toolkit (`build_cuda.ps1`, `build_service.ps1 -Cuda`).
- On Linux / macOS the upstream CMake path applies (`cmake -S . -B build && cmake --build build -j`); this repository has no verification record on those platforms.

## Scripted builds (recommended)

Run from `cpp\`; every script resolves paths relative to itself.

```powershell
# CPU, Release -> build-cpu\Release\*.exe
pwsh .\build_cpu.ps1

# CUDA, Release -> build-cuda\Release\*.exe
pwsh .\build_cuda.ps1

# one target / clean rebuild / smoke after build
pwsh .\build_cpu.ps1 -Target sam3_segment
pwsh .\build_cpu.ps1 -Clean
pwsh .\build_cpu.ps1 -SmokeTest
```

- `build_cpu.ps1` / `build_cuda.ps1` options: `-ProjectRoot`, `-BuildDir` (`build-cpu` / `build-cuda`), `-Configuration` (`Release` by default), `-VcpkgRoot`, `-Triplet` (`x64-windows`), `-CudaArchitectures`, `-Target`, `-Jobs`, `-Clean`, `-SmokeTest`, `-NoAutoFix`, `-AllowDebug`.
- `check_env.ps1` pre-checks compiler, CMake, vcpkg and CUDA paths; `generate_vs_cpu.ps1` / `generate_vs_cuda.ps1` generate Release-only Visual Studio solutions; `clean.ps1` wipes build directories.
- Builds produce Release only. Multi-config generators pin `CMAKE_CONFIGURATION_TYPES` to `Release`; Debug requires `-AllowDebug` (or `-DSAM3CPP_ALLOW_DEBUG_CONFIG=ON`). A bare `cmake --build build-cpu` on a VS tree therefore fails with `MSB8013 ... Debug|x64` — that is the guard. Always pass the configuration: `cmake --build build-cpu --config Release --parallel`.

## Plain CMake

```powershell
cmake -S . -B build-cpu -A x64
cmake --build build-cpu --config Release --parallel
```

## Building the IPC service sam3_service.exe

The service lives in `cpp/sam3_service_lf/` (`src/sam3_service.cpp`, `CMakeLists.txt`, `build_service.ps1`, `README.md`) and is meant to be built together with the root `CMakeLists.txt`:

```powershell
cd cpp\sam3_service_lf
pwsh .\build_service.ps1                              # Release / CPU -> build-service\Release\sam3_service.exe
pwsh .\build_service.ps1 -Cuda                        # enable the CUDA backend
pwsh .\build_service.ps1 -BuildDir ..\build-cpu       # reuse an existing build tree
pwsh .\build_service.ps1 -Deploy ..\deploy            # stage the exe + zlib runtime into ..\deploy
pwsh .\build_service.ps1 -ZlibRoot ..\deps\zlib       # explicit zlib prefix (or set ZLIB_ROOT)
```

Manual equivalent:

```powershell
cmake -S . -B build -A x64 -DSAM3CPP_BUILD_SERVICE=ON
cmake --build build --config Release --target sam3_service -- /m
```

`-DSAM3CPP_BUILD_SERVICE=OFF` removes the target; it is skipped automatically on non-Windows hosts (the service needs winsock and `windows.h`). `cpp/sam3_service_lf/README.md` has the details, including a small CPU thread-binding patch in `src/gguf_model.cpp` and why it exists.

## Model download and deployment

Weights are not committed (`*.gguf` is ignored). From the repository root:

```powershell
python download_models.py                          # fetch F16 into cpp\gguf (ModelScope mirror)
python download_models.py --variant all            # f16 + q8_0 + f32
python download_models.py --variant all --check    # verify local files only
python download_models.py --deploy-dir demos\lazarus\binary   # fetch and stage under the service's fixed names
```

This wraps `cpp\scripts\fetch_models.py` (standard library only, resumable download, SHA256 check). File names, sizes, hashes and sidecars are listed in `cpp/MODELS.md`. Mirror: ModelScope `PassByYou888/sam3-gguf`; upstream: HuggingFace `rob-laz/sam3-gguf`; original model: Meta SAM 3.

`sam3_service.exe` looks for these fixed names in its own directory:

```text
sam3_service.exe
sam3_model.gguf                      <- sam3-image-f16.gguf (or q8_0 / f32) renamed
sam3_model.gguf.tensor_map.json      <- the matching .tensor_map.json (required)
sam3_bpe.txt.gz                      <- cpp\assets\bpe_simple_vocab_16e6.txt.gz renamed
zlib1.dll                            <- only when zlib is linked dynamically
LingoFuse64.dll / z_ipc_64.dll       <- when the service shares a directory with the demos (demos/runtime)
```

`demos\runtime\copy_runtime.ps1 -ServiceExe <sam3_service.exe> -ModelDir ..\..\cpp\gguf -Variant f16` stages the exe and the model triplet into a demo directory with the right names in one step.

## CLI tools and bindings (from upstream)

- `cpp\tools\`: C++ CLI tools such as `sam3_segment`, plus `export_*_reference.py` / `compare_*_reference.py` reference comparison scripts (the reference side needs a Python environment).
- `cpp\bindings\python\` (pybind11 + scikit-build-core) and `cpp\bindings\rust\` (C ABI); build commands are in `cpp\README.md`.
- `cpp\LF\`: the LingoFuse C runtime and the IPC side (`sam3_api.hpp`, `sam3-api-service.cpp`, ...).

## Scope notes

- `cpp\third_party\ggml\` is a read-only copy of upstream ggml (upstream LICENSE and comments kept verbatim); upstream `.md` documents under it were not shipped. `cpp\zlib_static\` ships only `include\zlib.h`, `zconf.h` and the build script, no prebuilt library.
- The exported `cpp/` tree had been compiled and debugged (CPU and CUDA builds, service and demos exercised together) in the C++ author's working copy before export. During this export only documents, scripts and path spellings were sanitised; the C++ engine was not rebuilt. All Pascal builds and one end-to-end smoke run are recorded in `docs/verification_en.md`.