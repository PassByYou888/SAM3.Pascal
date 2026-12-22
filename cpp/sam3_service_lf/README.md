# sam3_service_lf

The LingoFuse IPC host for the SAM 3 pipeline: a single `sam3_service.exe` that
loads a GGUF model once and answers `sam3_text_segment`, `sam3_segment` and
`sam3_info` calls over an `ipc://` app name. This is the process the Pascal
client (`Z.Sam3.API.pas`, `TSam3_Client`) and any other LingoFuse client talks to.

The directory is meant to live **inside a sam3cpp checkout** and be built by the
root `CMakeLists.txt`. It ships source only - no prebuilt `.lib`, no absolute
path, no separate copy of `json.hpp` / `lf_io.hpp` / `sam3_api.hpp` / `stb_image*`,
because the tree already carries all of them.

## What it uses from the tree

- **`../include`** — Why：`sam3/pipeline.h` and the vendored ggml headers
- **`../LF`** — Why：`LingoFuse.h/.hpp`, `json.hpp`, `lf_io.hpp`, `sam3_api.hpp`
- **`../third_party/ggml/examples`** — Why：`stb_image.h`, `stb_image_write.h`
- **target `sam3cpp_static`** — Why：the model pipeline
- **target `LingoFuse`** — Why：the IPC runtime (falls back to compiling `../LF/LingoFuse.c`)

## Build

From anywhere, with the script (paths are resolved relative to the script):

```powershell
cd <sam3cpp>\sam3_service_lf
.\build_service.ps1                          # Release, CPU, build-service\
.\build_service.ps1 -Cuda                    # CUDA backend on
.\build_service.ps1 -BuildDir ..\build-cpu   # reuse an existing build tree
.\build_service.ps1 -Deploy ..\deploy       # stage exe + zlib next to it
```

By hand - identical result, same two steps:

```powershell
cmake -S . -B build -A x64 -DSAM3CPP_BUILD_SERVICE=ON
cmake --build build --config Release --target sam3_service -- /m
```

Output: `build\Release\sam3_service.exe` (or `build\sam3_service.exe` with a
single-config generator).

### zlib

The root `CMakeLists.txt` requires zlib (`find_package(ZLIB REQUIRED)`), because
ggml decodes GGUF and the tokenizer gzip through it. On machines without vcpkg,
point CMake at any zlib prefix:

```powershell
.\build_service.ps1 -ZlibRoot ..\deps\zlib
# or set it once per shell
$env:ZLIB_ROOT = '..\deps\zlib'
```

`ZLIB_ROOT` must contain `include\zlib.h` and `lib\zlib.lib` (or
`lib\zlibstatic.lib`). x64 matters: a 32-bit zlib will fail at link time.

### Turning it off

`-DSAM3CPP_BUILD_SERVICE=OFF` (or the cache variable in the GUI) removes the
target entirely. It is also skipped automatically on non-Windows hosts, because
the service is winsock + `windows.h` and must not break a macOS/Linux build.

### Tree change that comes with this integration

`src/gguf_model.cpp` carries one small addition: after the backend is created,
a CPU backend is bound to the logical core count via
`ggml_backend_cpu_set_n_threads` (capped at 16).

Why: `ggml_backend_cpu_init()` leaves `n_threads` at 0, so every graph runs
single threaded. On an 8 core box that turns one forward pass into minutes,
which makes the service unusable. With the fan-out, a point-prompt segmentation
on this machine (`sam3-segment`, model load included) finishes in ~45 s.

Scope of the change: it lives in the model loader, so it applies to every tool
built from this tree (`sam3-segment`, `sam3-inspect`, the service, ...), not
only to `sam3_service`. GPU backends are untouched. To go back to stock ggml
behaviour, delete that block (and the `ggml-cpu.h` include) — nothing else
depends on it.

## Runtime layout

The service resolves every resource next to its own executable, so a deployment
folder is self-contained and drive-letter independent:

```
sam3_service.exe
sam3_model.gguf
sam3_model.gguf.tensor_map.json     <- required, the GGUF alone is not enough
sam3_bpe.txt.gz
zlib1.dll                           <- when zlib was linked dynamically; the
                                       file name must match the import library
                                       (vcpkg ships zlib1.dll, a zlib source
                                       build ships zlib.dll)
```

Command line:

```
sam3_service.exe [model.gguf] [listen] [dial] [--cpu] [--bpe path]
                 [--app name] [--verbose] [--idle-exit N] [--no-auto-exit]
```

GPU is the default (`prefer_gpu = true`, it falls back to CPU on its own), so
`--cpu` is the only backend switch. Unknown `--options` are rejected, a typo
will not silently become a file name.

Defaults: `sam3_model.gguf`, listen `ipc:sam3_svc`, dial `ipc:sam3_svc`,
`sam3_bpe.txt.gz`, app `sam3_api`. All three positional arguments are optional,
so a plain double-click on the exe comes up exactly where the demos look for it:

```
sam3_service.exe                                        # = the line below
sam3_service.exe sam3_model.gguf ipc:sam3_svc ipc:sam3_svc --cpu
```

Pass `127.0.0.1:32768` for both positional addresses (and set `SAM3_ENDPOINT`
on the client) to serve over TCP instead; nothing else changes.

### Idle shutdown

The service watches its own callers. Every inbound call carries a 32-byte P2P
UID, and `LF_Check_UID` tells whether that endpoint is still registered, so a
watchdog thread can tell "nobody is using me any more". Behaviour:

- nothing is tracked until the first call, so a service that was just started
  never exits by itself;
- while at least one caller is alive the service stays up, including during a
  minute-long inference where no new call arrives;
- after the last caller disappears it waits 5 s (grace, so a demo that
  restarts immediately reuses the same process) and then shuts down cleanly.

`--idle-exit N` changes the grace period, `--no-auto-exit` disables the
mechanism (handy while debugging with `debug on`). The `peers` console command
prints what the watchdog currently believes.

Ready look like this in the console:

```
[IPC] Queue cleanup completed
[service] ready: app=sam3_api apis=sam3_info,sam3_segment,sam3_text_segment
```

## Behaviour worth knowing

* Requests are serialised; `sam3_info` answers while a job is queued so a monitor
  stays responsive.
* Text prompts are truncated to the 16 best proposals, point/box prompts to 3.
* A box prompt whose best mask covers less than 0.5% of the frame is treated as
  degenerate and retried as a centre-point prompt (the box encoder in the
  upstream checkpoint is unreliable - see the evidence table in
  the box-prompt evidence table kept on the Pascal side).
* Masks are pushed as PNG artifacts (`det_0.mask.png`, ...) through the UID
  notification channel, one complete file per artifact.
