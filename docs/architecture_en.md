# System architecture

SAM3.Pascal splits "running inference" and "using the result" into two processes:

- **C++ engine process**: `sam3_service.exe` (built from `cpp/`) loads the GGUF weights once, keeps them resident, and serves four APIs under the LingoFuse application name `sam3_api`: `sam3_info`, `sam3_text_segment`, `sam3_segment` and `sam3_rich`.
- **Pascal client process**: any program using `Z.Sam3.API` / `Z.Sam3.Runtime` (the 31 Lazarus demos, the 30 Delphi demos, or your own application) sends requests through the LingoFuse import unit `lingofuse_import` (`LF_Call`) and receives a JSON result, detections and PNG mask artifacts.

## Components

```mermaid
flowchart LR
  subgraph APP["Pascal client process (demo / your app)"]
    UI["LCL / FMX form"] --> RT["Z.Sam3.Runtime<br/>start or reuse the service"]
    UI --> API["Z.Sam3.API<br/>TSam3_Client"]
    RT --> API
    API --> RASTER["Z.Sam3.Raster<br/>image decode / overlay preview"]
    API --> GEO["Z.Sam3.Geometry<br/>mask to polygon graph / SVG"]
    API --> POST["Z.Sam3.Post + Z.Sam3.Morph<br/>denoise / morphology / post rules"]
    GEO --> DEP["dep/ + src/<br/>Z base library"]
    POST --> DEP
    RASTER --> DEP
    API --> LF["lingofuse_import<br/>LF_Call"]
  end

  subgraph SVC["sam3_service.exe process"]
    SAPI["sam3_api.hpp / sam3_service.cpp<br/>protocol codec"] --> PIPE["SAM 3 pipeline<br/>vision trunk + text encoder + fusion + decoder + heads"]
    PIPE --> GGML["ggml backend<br/>CPU / CUDA / Vulkan / Metal"]
    PIPE --> W["sam3_model.gguf<br/>+ tensor_map.json"]
    PIPE --> B["sam3_bpe.txt.gz<br/>CLIP BPE vocabulary"]
  end

  LF <-->|"LingoFuse IPC: request payload / JSON response"| SAPI
  SAPI -.->|"UID notification: overlay.png, det_0.mask.png ..."| API
```

- Request path: the client packs image bytes and the prompt (text / points / boxes / rich combination) into a fixed binary layout and sends it with `LF_Call` to the service app `sam3_api`; the service returns JSON synchronously (`ok`, timings, boxes, mask bbox, presence, session fields). PNG artifacts are pushed back by the service over a LingoFuse UID notification and collected by the client per `Task_ID`.
- Default endpoints: `TSam3_Client.Create` defaults to `127.0.0.1:32768` (direct LingoFuse); `Z.Sam3.Runtime.Sam3_Endpoint`, which every demo uses, defaults to `ipc:sam3_svc` and honours the `SAM3_ENDPOINT` environment variable.
- Weights are loaded once when the service starts; all requests share the loaded model, which is what makes session reuse and threshold sweeps cheap.

## Sequence of one text-prompt call

```mermaid
sequenceDiagram
  participant D as Demo (LCL / FMX)
  participant C as TSam3_Client (Z.Sam3.API)
  participant R as Z.Sam3.Runtime
  participant S as sam3_service.exe
  D->>C: Start()
  D->>R: Sam3BootOrLaunch(Client, Endpoint) (calls Sam3_Boot inside)
  R->>S: probe process / endpoint, spawn sam3_service.exe and wait for ready when nothing answers
  S-->>R: sam3_info ready (model loaded)
  R-->>D: boot time
  D->>C: Segment_Text("person", jpegBytes, Timeout, ArtifactWait)
  C->>S: LF_Call("sam3_text_segment", payload)
  S->>S: decode image -> text encode -> fusion -> detect -> segment
  S-->>C: JSON response (detections / bbox / score)
  S--)C: notification pushes overlay.png, det_0.mask.png
  C-->>D: TSam3_Job (Detections + Artifacts)
  D->>D: Z.Sam3.Raster / Post / Morph / Geometry display and measurements
```

## Runtime directory layout

```text
<run directory>\
  <demo>.exe                 demo or your program
  LingoFuse64.dll            LingoFuse IPC runtime (from demos/runtime)
  z_ipc_64.dll               local IPC transport (from demos/runtime)
  mimalloc64.dll             allocator (from demos/runtime)
  mimalloc-redirect.dll      allocator redirect (from demos/runtime)
  z.dll                      Z helper runtime (from demos/runtime)
  sam3_service.exe           the service (built from cpp/sam3_service_lf)
  sam3_model.gguf            weights (f16 ~1.8 GB / q8_0 ~1.0 GB / f32 ~3.2 GB)
  sam3_model.gguf.tensor_map.json   tensor alias map (required)
  sam3_bpe.txt.gz            BPE vocabulary (from cpp/assets)
```

The service looks for the model and vocabulary under those fixed names **in its own directory**; the client locates `sam3_service.exe` beside its own executable. Putting everything in one directory is therefore the simplest setup.

## Three code boundaries

- `src/` (6 units, about 3,800 lines): the client library, independent of UI and of any particular app. `Z.Sam3.API` depends neither on a UI nor on the raster library and can be called from a worker thread; `Z.Sam3.Runtime` owns process and endpoint handling; the other four units process results.
- `dep/` (320 files): the transitive dependency closure of `src/` and `demos/` (Z base library, graphics, JSON, IPC, raster, fonts), stored flat, with every `include` normalised to `Z.Define.inc`.
- `cpp/`: the C++ engine and IPC service. Its only contract with the Pascal side is the binary request layout and JSON response fields defined in `sam3_api.hpp`, mirrored one-to-one in the header comment of `Z.Sam3.API.pas`.

## Why a separate service process

- **One copy of the weights, many clients**: the model is 1.8 GB; loading it once serves any number of clients and consecutive requests (`_313` and `_320` demonstrate monitoring and reuse).
- **Compiler independent**: Delphi and FPC share one service binary; the Pascal side only needs the LingoFuse runtime DLLs.
- **Language independent**: any client that speaks LingoFuse or the HTTP bridge (including the `sam3-api-service` used by the Python / Rust bindings) can reuse the same protocol.