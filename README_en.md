# SAM3.Pascal

> **Z-series open-source navigation**: this project is part of the Z-series open-source ecosystem. Project entry [zpascal.net/capability/sam3-pascal.html](https://zpascal.net/capability/sam3-pascal.html) · Capability and download overview [zpascal.net](https://zpascal.net/) · Desktop workbench [Z-Studio](https://zpascal.net/zstudio.html) · GitHub [@PassByYou888](https://github.com/PassByYou888) · Feedback [Issues](https://github.com/PassByYou888/SAM3.Pascal/issues)

> Chinese version: [README.md](README.md) | English version: [README_en.md](README_en.md)

> **Development philosophy: human-centred, AI-assisted.** Every project by Lao Zhang follows this rule: after the AI is gone, a human can still take over and carry the work forward. You can continue developing this repository completely without AI, relying on the source code, documentation and ordinary engineering workflow. AI is an accelerator, never a prerequisite for taking over a project.

**Pure Pascal SAM 3 segmentation client + C++ engine sources + 61 runnable demos in two suites** — Meta SAM 3's C++ inference engine (ggml-based GGUF implementation with a LingoFuse IPC service layer) and the Delphi / Free Pascal client library `Z.Sam3.*`, packaged as a standalone, reproducible, publishable repository: 31 Lazarus LCL demos, 30 Delphi FMX demos, 59 real window captures. Targets **Delphi 37** and **Free Pascal 3.2.2 / Lazarus 4.8** (Windows x64).

- Repository: <https://github.com/PassByYou888/SAM3.Pascal> (mirror: <https://gitee.com/passbyyou888/SAM3.Pascal>)
- English documentation is this page; Chinese original: [`README.md`](README.md); machine-readable summary: [`llms.txt`](llms.txt); platform and compiler compatibility: [`PLATFORM_COMPATIBILITY.md`](PLATFORM_COMPATIBILITY.md)
- License: MIT for original work; `cpp/` is an Apache-2.0 derivative tree (upstream `LICENSE` included); third-party components keep their own licenses — see [`LICENSE_OVERVIEW.md`](LICENSE_OVERVIEW.md), [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and [`LICENSES/`](LICENSES/)
- Documentation index: [`docs/README_en.md`](docs/README_en.md)

---

## What this is

SAM3.Pascal is the Pascal-side release tree of Meta SAM 3 (Segment Anything with Concepts), shipping the C++ inference engine sources as well. It splits inference from result handling into two processes:

- **C++ engine process `sam3_service.exe`** (built from `cpp/`): loads the GGUF weights once, stays resident and exposes four APIs through the LingoFuse application `sam3_api` — `sam3_info`, `sam3_text_segment`, `sam3_segment`, `sam3_rich` (text prompt, point prompt, box prompt, rich combined prompt and coarse semantic map).
- **Pascal client process**: any program using `Z.Sam3.API` / `Z.Sam3.Runtime` (either demo suite or your own application) sends binary requests through the LingoFuse bridge `lingofuse_import` (`LF_Call`) and receives JSON results, detection boxes and PNG mask artifacts; `Z.Sam3.Raster` / `Z.Sam3.Post` / `Z.Sam3.Morph` / `Z.Sam3.Geometry` then handle overlay previews, denoise, morphology, mask-to-polygon / SVG / training labels.

- **6 client units**: `Z.Sam3.API`, `Z.Sam3.Runtime`, `Z.Sam3.Raster`, `Z.Sam3.Post`, `Z.Sam3.Morph`, `Z.Sam3.Geometry` (about 3,805 physical lines).
- **C++ engine and IPC service**: `cpp/` contains ggml inference sources, the GGUF loader, the SAM3 pipeline (vision trunk / text encoder / fusion / decoder / heads), the `sam3_service_lf` service layer, Windows build scripts, Python / Rust bindings and a read-only `third_party/ggml`.
- **Complete dependency closure**: `dep/` holds 320 files (about 64 MB) — Z base library, MemoryRaster / AGG / JPEG / JPEG-LS / WebP, JSON, IPC, font assets; both compilers build without any global unit path.
- **61 demos in two suites**: 31 Lazarus LCL (`_310`–`_340`, no gaps) and 30 Delphi FMX (`_310`–`_339`, no `_340`).
- **59 real screenshots**: each captured by the demo itself in `--auto` mode, log-pane paths OCR-masked, converted to JPG at quality 50, captioned one by one and embedded in the gallery at the end of this page.

---

## Upstream origin and packaging effort

The repository was exported from the author's mother tree and packaged as a standalone release tree; original file names are kept and the process is auditable:

- **C++ core**: `cpp/` is a derivative of upstream [`ropoctl/sam3cpp`](https://github.com/ropoctl/sam3cpp) (Apache-2.0); the author added the LingoFuse service layer `sam3_service_lf/`, build scripts, Chinese engineering notes (`SAM3CPP_知识库.md`, `SAM3CPP_CAPABILITY_REPORT.md`, `MODELS.md`) and the public API. Model weights (about 6.2 GB) are not in Git.
- **Pascal library**: the six units in `src/` come from the mother library folder with machine paths in comments only sanitised; logic unchanged.
- **Dependency closure**: static recursive scan of `uses` and `{$I}` in `src/`, both demo suites and their `Common` units yielded 320 files; `dep/Z.AES.pas` and `dep/Z.Int128.pas` were replaced by the Z-H265 clean-room implementations (same interface, re-verified on both compilers).
- **Demo cleanup**: the 31 Lazarus projects come from the original Lazarus demo folder and the 30 Delphi projects from the original Delphi demo folder; old `Binary/`, `Temp/` and build outputs were dropped, every project folder and `Common` unit kept. Three historical defects of the Delphi suite were fixed before release: `_319`–`_339` `.dproj` files still carried the `_310` project name; `_317`/`_318` carried machine-absolute search paths; and the forms called `Sam3_Boot` only (connect, no spawn). They now go through `Z.Sam3.FMX.Sam3BootOrLaunch` (probe / spawn / wait for ready), matching the Lazarus suite.
- **Build and run**: both suites were cold-built in Release (Lazarus 31/31, Delphi 30/30), and `_330_Sam3_Api_Smoke --auto` was run with `sam3_service.exe` and F16 weights staged — 6/6 PASS on each suite (see `docs/verification_en.md`).
- **Numbers**: release tree (without `.git`, build outputs or weights) is about 2,640 files / 101.4 MB — `cpp/` 1,933 files 19.8 MB, `dep/` 320 files 64.0 MB, `src/` 6 files 0.1 MB, `demos/lazarus` 129 files 1.1 MB, `demos/delphi` 154 files 7.6 MB, screenshots 59 files 5.2 MB, runtime 9 files 3.4 MB.

---

## Ready to use

- **Pascal Make entry point**: `pmmake demos\pmmake.pms` generates/corrects all 31 Lazarus `.lpi` and 30 Delphi `.dproj` projects; `pmmake demos\pmmake.pms --build --mode=Release` builds them through `lazbuild` / `msbuild` with repository-relative paths.
- **Build a demo directly**: clone and open any project under `demos/lazarus/` or `demos/delphi/` (`.lpi` / `.dproj` already carry repository-relative search paths), or build in batch with `lazbuild` / `msbuild`; every dependency lives in `src/` and `dep/`.
- **Use it from your own project**: add `src/` and `dep/` to the search path (Delphi `DCC_UnitSearchPath`; FPC `-Fu` or `.lpi` `OtherUnitFiles`) and `uses Z.Sam3.API, Z.Sam3.Runtime;`. For spawn-on-demand borrow `Sam3BootOrLaunch` from `demos/lazarus/Common/Sam3Port.Kit.pas` (Delphi: `demos/delphi/Common/Z.Sam3.FMX.pas`).
- **Local service**: the model and `sam3_service.exe` are not shipped; fetch weights with `python download_models.py`, build the service with `cpp/sam3_service_lf/build_service.ps1`, then place the 5 DLLs from `demos/runtime`, the service and the model beside the demo exe.
- **31 example topics**: text segmentation, point / box prompts, rich prompts and session reuse, mask geometry, morphology, SVG export, instance crops, HTML reports, COCO / YOLO training labels, cut-outs and a full-chain smoke self-test — each written twice, in both UI frameworks, showing protocol calls, result handling and UI feedback.

---

## Repository layout

- `src/` — six `Z.Sam3.*.pas` client units (API, service lifecycle, raster, post-processing, morphology, geometry).
- `cpp/` — C++17 + CMake engine sources: `src/`, `include/`, `LF/`, `sam3_service_lf/`, `scripts/`, `tools/`, `bindings/` (Python / Rust), `assets/` (BPE vocabulary), `zlib_static/` (headers and build script only), `third_party/ggml/` (read-only upstream copy), `build_cpu.ps1` / `build_cuda.ps1` and other build scripts plus four documents.
- `dep/` — compile-time dependency closure (320 files, flat, includes normalised to `Z.Define.inc`); families and origin in [`docs/module-map_en.md`](docs/module-map_en.md) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
- `demos/lazarus/`, `demos/delphi/` — the two demo suites, each with its `Common` units and bilingual READMEs.
- `demos/screenshots/` — 59 JPG captures (`lazarus/` 31, `delphi/` 28).
- `demos/runtime/` — five runtime DLLs (`LingoFuse64.dll`, `z_ipc_64.dll`, `mimalloc64.dll`, `mimalloc-redirect.dll`, `z.dll`) plus `copy_runtime.ps1` / `copy_runtime.cmd`.
- `docs/` — `architecture`, `build-cpp`, `build-pascal`, `api`, `module-map`, `verification`, `screenshots`, each with a `*_en.md` twin.
- `download_models.py` — root download entry point (wraps `cpp/scripts/fetch_models.py`, `--deploy-dir` copies the fixed service file names).
- `LICENSES/`, `LICENSE`, `LICENSE_OVERVIEW.md`, `THIRD_PARTY_NOTICES.md` — original license, third-party full texts, unified overview and residual-risk disclosure.
- `.gitignore`, `.gitattributes` — exclude weights and build outputs, pin text / binary attributes.

---

## SAM3 C++ engine and model download

`cpp/` is a GGUF / ggml C++ implementation of SAM 3 (upstream `ropoctl/sam3cpp`, Apache-2.0) with the author's LingoFuse service layer. Weights are not in Git; they are fetched from the author's public ModelScope repository or upstream HuggingFace.

- **Three precisions**: F16 (about 1.8 GB, default), Q8_0 (about 1.0 GB), F32 (about 3.2 GB); each consists of `sam3_model.gguf`, the sidecar manifest `sam3_model.gguf.tensor_map.json` and `sam3_bpe.txt.gz` (BPE vocabulary from `cpp/assets`). Names, sizes and SHA256 are listed in `cpp/MODELS.md`.
- **Sources**: ModelScope <https://www.modelscope.cn/models/PassByYou888/sam3-gguf>; upstream HuggingFace <https://huggingface.co/rob-laz/sam3-gguf>; original model Meta SAM 3 <https://github.com/facebookresearch/sam3>. No account, password or token is stored in the repository.
- **Root downloader**: `python download_models.py` (default F16 into `cpp/gguf` via the ModelScope mirror; `--variant all` or `f16|q8_0|f32`; `--check` to verify only; `--deploy-dir DIR` copies `sam3_model.gguf`, `sam3_model.gguf.tensor_map.json`, `sam3_bpe.txt.gz` into a run folder). Equivalent to `python cpp/scripts/fetch_models.py` (standard library only, resumable, SHA256 checked).
- **Build the C++ engine**: Windows x64 + Visual Studio 2022 (Desktop development with C++) + CMake + zlib (vcpkg or `ZLIB_ROOT`, or build a static zlib with `cpp/zlib_static/build_zlib.bat`); CUDA Toolkit optional. In `cpp\` run `pwsh .\build_cpu.ps1` or `pwsh .\build_cuda.ps1`; outputs in `build-cpu\Release\` / `build-cuda\Release\`.
- **Build the IPC service**: in `cpp\sam3_service_lf` run `pwsh .\build_service.ps1` (`-Cuda` to enable CUDA, `-Deploy ..\deploy` to deploy); source is `cpp/sam3_service_lf/src/sam3_service.cpp`, notes in `cpp/sam3_service_lf/README.md`. On non-Windows hosts this target is skipped automatically.
- **Other platforms**: follow the upstream CMake path (`cmake -S . -B build && cmake --build build -j`); Linux / macOS have no verification record in this repository.

---

## Quick start

Requirements: Windows x64; Delphi Studio 37.0 or Lazarus 4.8 / FPC 3.2.2; a working `sam3_service.exe` and model triple to run.

1. Clone: `git clone https://github.com/PassByYou888/SAM3.Pascal.git`.
2. Build demos (optional — all project files are shipped):
   - Lazarus: `cd demos\lazarus\_310_Sam3_Text_Segment` then `lazbuild _310_Sam3_Text_Segment.lpi`; or run `lazbuild -B` over all 31 `.lpi` files.
   - Delphi: `call "<Studio>\bin\rsvars.bat"`, then `msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 <project>.dproj` for the 30 `.dproj` files.
3. Deploy runtime files to the build output folder (`demos\lazarus\binary` or `demos\delphi\binary`): `python download_models.py --deploy-dir <output dir>` fetches and places the model triple, and `.\demos\runtime\copy_runtime.ps1 -ServiceExe <path to sam3_service.exe>` copies the 5 DLLs and the service. Every demo except `_313` and `_340` also needs an input photo `<demo>_data.jpg` beside the exe (the original 29 demos used one and the same ordinary photo, not shipped — supply any JPG under that name).
4. Run: `.\_330_Sam3_Api_Smoke.exe --auto` (six-item deployment self-test) or any `.\_310_Sam3_Text_Segment.exe` (interactive). Without a service the demo calls `Sam3BootOrLaunch`, which spawns `sam3_service.exe` beside the exe and waits for the model to load; a live service is reused. Endpoint defaults to `ipc:sam3_svc`, overridable with `SAM3_ENDPOINT`.
- Note: `<Studio>` is the Embarcadero Studio 37.0 installation folder (by default `Program Files (x86)\Embarcadero\Studio\37.0`; substitute your local path); `lazbuild` must be on PATH or called by its full path inside the Lazarus installation folder.

---

## Unit map

- Client core (`src/`): `Z.Sam3.API` (protocol constants, request builders, `TSam3_Client`, `TSam3_Job` parsing), `Z.Sam3.Runtime` (endpoint, process probe, service launch, `Sam3_Boot` / async boot, `Sam3_Shutdown`), `Z.Sam3.Raster` (image decode, mask and overlay preview), `Z.Sam3.Post` (confidence filter, box merge, NMS-style post-processing), `Z.Sam3.Morph` (denoise / erode / dilate / open / close / smooth clean-up chain), `Z.Sam3.Geometry` (mask to polygon graph, simplification, SVG export, region and hole metrics).
- Demo Common units: Lazarus `Common` (`Sam3Port.Kit.pas` logging / capture / boot helper); Delphi `Common` (`Z.Sam3.FMX.pas` window capture and `Sam3BootOrLaunch`, `Z.Sam3.MorphUI.pas` clean-up switches).
- Dependency closure (`dep/`, 320 files): AGG 158, font assets 6, Z.Core 20, other Z units 59 (including 2 `.zFont`), Z.Cipher 23, WEBP 12, JPEG 11, PNG 9, JLS 9, ZDB 7, MD5 5, DrawEngine 3 — 320 after de-duplication. Full families in [`docs/module-map_en.md`](docs/module-map_en.md).
- C++ engine (`cpp/`): ggml backends, GGUF loader with tensor aliasing, SAM3 pipeline (vision trunk / text encoder / fusion / decoder / heads), `sam3_api` protocol, LingoFuse service layer, Python / Rust bindings; see `cpp/README.md` and [`docs/architecture_en.md`](docs/architecture_en.md).

---

## Demo list

31 topics: Lazarus has all 31, Delphi has 30 (no `_340`). Every demo accepts `--auto` (unattended run, write artifacts, close) and `--auto=<prompt>`; the first window line states the purpose, the second the click path, body text is at least 12 pt. Per-topic notes, screenshot index and known limits: [`demos/README_en.md`](demos/README_en.md).

- `_310`–`_319`: text segmentation, point / box prompts, prompt sweep, service monitor, mask geometry in nine metrics, tolerance sweep, geometry-driven ROI, rich presence, rich geometry and session reuse, clean-up chain with per-stage IoU.
- `_320`–`_330`: session reuse benchmark, full delivery pack, threshold sweep, semantic map comparison, SVG export, instance crop pack, HTML report, mask set diagram, semantic map vs mask, batch prompts, full-chain smoke self-test.
- `_331`–`_340`: simplification ladder, union mask, light SVG comparison, tint overlays, morphology with IoU, dataset labels, multi-target COCO / YOLO, cut-out pack (RGBA / green screen / white), label review audit, synthetic islands measured region by region (Lazarus only).

---

## Build verification record

- **Lazarus 4.8 / FPC 3.2.2, Release**: 31/31 cold builds pass (5 jobs, 162 s, 31 logs with 0 Error/Fatal).
- **Delphi Studio 37.0, Release / Win64**: 30/30 cold builds pass (8 jobs, 61 s; re-run after the boot helper, 60 s).
- **End-to-end smoke**: with `sam3_service.exe` (CPU) and F16 weights staged, `_330_Sam3_Api_Smoke.exe --auto` scored **6 / 6 PASS** on both the Lazarus and the Delphi build (171 s each: `sam3_info`, text, point, box, rich mask, geometry; mask 904x600, 2,651 vertices, 151 holes, 216,809 px² area).
- **Gates**: privacy check on 543 text files — 0 violations (one read-only upstream file in `cpp/third_party` with 3 disclosed hits); Markdown layout check — 0 violations; 59 screenshots OCR-masked — 0 leftovers.
- Details, commands and uncovered items: [`docs/verification_en.md`](docs/verification_en.md).

---

## Naming and migration notes

- **Numbering**: both suites keep the original `_310`–`_340` numbering; Lazarus has 31, Delphi has 30 and lacks `_340_Sam3_Geo_Islands`. `_317`, `_318` and `_340` have no Delphi capture; none is fabricated.
- **Project files**: `.lpi` uses `OtherUnitFiles="..\Common;..\..\..\src;..\..\..\dep"`; `.dproj` uses the same order in `DCC_UnitSearchPath`, `_319`–`_339` project names and main sources were restored from `_310`, and the absolute paths of `_317`/`_318` were removed. Every project opens directly in the IDE with no mother-library or global search path.
- **Unified boot**: `Z.Sam3.Runtime.Sam3_Boot` only performs one connect plus `sam3_info` polling (15 s timeout) and never spawns a process; `Sam3_Launch_Service` only spawns and returns immediately. Demos go through `Sam3BootOrLaunch` (Lazarus `Sam3Port.Kit.pas`, Delphi `Z.Sam3.FMX.pas`): probe → spawn when needed → wait for `ready: app=` → connect, up to 3 attempts. A Delphi demo leaves the service it spawned resident; a Lazarus demo stops the service it spawned on exit.
- **Drive letters and paths**: mother-tree drive letters, shared folders and machine-absolute paths in comments, scripts and documents were replaced with relative paths or generic wording; screenshot log panes are masked.
- **UI conventions**: first line purpose, second line click path, body ≥ 12 pt in both suites; artifacts named `<exe base>_<purpose>.<ext>`.

---

## License and legal risk self-assessment

- **Original work**: Pascal client `src/`, both demo suites and Common units, `sam3_service_lf/` and scripts, documentation and packaging — MIT, © 2026 Lao Zhang, see [`LICENSE`](LICENSE) and [`LICENSE_OVERVIEW.md`](LICENSE_OVERVIEW.md).
- **C++ upstream**: `cpp/` is a derivative of `ropoctl/sam3cpp`, keeping Apache-2.0 and `cpp/LICENSE`; `cpp/third_party/ggml/` is a read-only copy of ggml (MIT) keeping its `LICENSE`.
- **Model and vocabulary**: weights are not shipped; Meta SAM 3 and the CLIP BPE vocabulary follow their own upstream licenses and terms — check them before commercial use or redistribution.
- **Pascal dependency closure**: AGG 2.4, pascal_jls / CharLS reference, IJG JPEG, libwebp derivative, JsonDataObjects, mbed TLS Blowfish and other cipher code, FastMD5, the LingoFuse bridge and font assets are itemised in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md); full license texts in [`LICENSES/`](LICENSES/README.md).
- **Runtime DLLs**: the five DLLs in `demos/runtime/` come from the LingoFuse / Z runtime and are provided so demos run; attribution in section 4 of `THIRD_PARTY_NOTICES.md`.
- **Residual risk summary**: embedded font assets, some historical cipher code and derived raster code need proof or replacement before high-compliance commercial distribution; the MD5 SIMD assembly is a historical fragment; this is not legal advice.
- **Patents and trademarks**: SAM 3 / Segment Anything names and related patents belong to Meta and its rights holders; this repository is an independent engineering implementation and client adaptation and claims no trademark or patent rights.

---

## Known limits

- Verified only on Windows x64 with Delphi 37 and Lazarus 4.8 / FPC 3.2.2; Linux / macOS untested.
- Only `_330_Sam3_Api_Smoke` was run end to end; the other 30 topics are build-verified with screenshots only.
- The Delphi suite has no `_340`; `_317`, `_318`, `_340` have no Delphi capture.
- Text prompts use the CLIP BPE English vocabulary; Chinese prompts are not supported.
- The smoke run used the CPU build and F16 weights only; CUDA / Vulkan / Metal backends are untested.
- The input photo `<demo>_data.jpg` is not shipped.

---

## Related Z projects

- [LayaForPascal](https://gitee.com/passbyyou888/LayaForPascal) — decision-engine Pascal client and 250 demos in two suites; this repository follows its release layout, license organisation and bilingual documentation style.
- Z-H265 — source of the clean-room `dep/Z.AES.pas` and `dep/Z.Int128.pas`.
- Other Z open-source projects: <https://github.com/PassByYou888>.

---

## Technology stack

- **Pascal**: Delphi Studio 37.0 (FMX, Release / Win64) and Lazarus 4.8 / FPC 3.2.2 (LCL, Release), dual-compiler compatible; the client library and both demo suites share one `src/` and `dep/`.
- **C++17 / CMake / ggml**: SAM3 pipeline, GGUF weight loading, CPU / CUDA / Vulkan / Metal backends (the last three not verified here); the LingoFuse service layer wraps the engine as application `sam3_api`.
- **Python 3 / Rust**: weight downloaders `cpp/scripts/fetch_models.py` and `download_models.py` (standard library only); Python / Rust bindings and API service examples under `cpp/bindings/`.
- **PowerShell / Batch**: `cpp/` `build_cpu.ps1`, `build_cuda.ps1`, `check_env.ps1`, `clean.ps1`, `generate_vs_*.ps1`, `sam3_service_lf/build_service.ps1`, `zlib_static/build_zlib.bat` and `demos/runtime/copy_runtime.ps1/.cmd`.
- **Transport**: LingoFuse IPC (`ipc:sam3_svc` or `SAM3_ENDPOINT`, application name `sam3_api`); image and prompt are packed in the fixed binary layout of `sam3_api.hpp`, the response is JSON, and masks / overlays arrive as PNG through LingoFuse UID notifications.

---

## Code statistics

- Own packaging portion (`src/`, both demo suites, own `cpp/` sources and scripts; excluding `dep/` and `third_party/ggml`): 87,559 code lines; 115,361 physical lines; 263 code files.
- By language: Pascal 48,542 (`src/` 2,879 + demos 45,663); C/C++ 31,057; CMake 3,479; Python 2,608; PowerShell 1,528; Rust 292; TOML 30; Batch 23.
- Additional (shipped but not written here): `dep/` Pascal 233,077 code lines / 310 files; `cpp/third_party/ggml` C/C++ 227,080 code lines / 654 files.
- Counting rule: code lines are non-empty, non-comment lines; binaries, forms (`.fmx`/`.lfm`), project descriptors (`.dproj`/`.lpi`), Markdown and JSON configuration are not counted.

---

## AI regeneration cost estimate (hypothetical)

> Note: this repository is not necessarily all AI-generated — much may be hand-written, and `cpp/` derives from an upstream project. The numbers below only estimate "what if every line of the own packaging portion were regenerated from scratch by AI" and do not represent real spending. Prices use December 2026 API list prices (1 USD ≈ 7.1 CNY); daytime work assumed (no DeepSeek night discount); statistically a project fails more than 3 times, so 3 failures are assumed (1 success + 3 retries = 4 attempts), each attempt billed at 5× source tokens for input and 2× for output, without caching or batch discounts.

- Source size: about 1,168,697 tokens (3,903,449 characters at 3.34 chars/token, own packaging portion)
- Assumed token usage: input about 23,373,946 tokens, output about 9,349,578 tokens
- DeepSeek (daytime): about ¥463 ($65)
- Claude: about ¥996 ($140)
- GPT: about ¥996 ($140)

---

## Screenshot gallery (59)

Every capture was taken by the demos themselves during an `--auto` run (original PNG); log-pane paths were OCR-masked, then converted to JPG at quality 50. Each caption gives the topic, demo name and artifact type. Image paths are relative to this README. Masking notes: [`docs/screenshots_en.md`](docs/screenshots_en.md).

### Lazarus LCL suite (31)

text prompt to mask, the reference port; `_result.json`, mask PNG — _310_Sam3_Text_Segment · main window
![_310_Sam3_Text_Segment screen](demos/screenshots/lazarus/_310_Sam3_Text_Segment_screen.jpg)

point and box prompts instead of text; `_result.json` — _311_Sam3_Point_Prompt · main window
![_311_Sam3_Point_Prompt screen](demos/screenshots/lazarus/_311_Sam3_Point_Prompt_screen.jpg)

one photo, three prompts, three previews; `_sheet.png` — _312_Sam3_Prompt_Sweep · main window
![_312_Sam3_Prompt_Sweep screen](demos/screenshots/lazarus/_312_Sam3_Prompt_Sweep_screen.jpg)

polls `sam3_info` and paints the answer with Z.DrawEngine; `_run.log` — _313_Sam3_Service_Monitor · main window
![_313_Sam3_Service_Monitor screen](demos/screenshots/lazarus/_313_Sam3_Service_Monitor_screen.jpg)

mask becomes a Z polygon graph, measured nine ways; `_result.json` — _314_Sam3_Mask_Geometry · main window
![_314_Sam3_Mask_Geometry screen](demos/screenshots/lazarus/_314_Sam3_Mask_Geometry_screen.jpg)

same mask stream at three tolerances; `_result.json` — _315_Sam3_Geometry_Sweep · main window
![_315_Sam3_Geometry_Sweep screen](demos/screenshots/lazarus/_315_Sam3_Geometry_Sweep_screen.jpg)

geometry drives the next step (an ROI crop, not the mask); `_roi.png` — _316_Sam3_Geometry_Roi · main window
![_316_Sam3_Geometry_Roi screen](demos/screenshots/lazarus/_316_Sam3_Geometry_Roi_screen.jpg)

rich prompt: presence, semantic map, top-k instances; `_result.json` — _317_Sam3_Rich_Presence · main window
![_317_Sam3_Rich_Presence screen](demos/screenshots/lazarus/_317_Sam3_Rich_Presence_screen.jpg)

rich prompt with geometry combinations and session reuse; `_result.json` — _318_Sam3_Rich_Geometry · main window
![_318_Sam3_Rich_Geometry screen](demos/screenshots/lazarus/_318_Sam3_Rich_Geometry_screen.jpg)

clean-up chain, five stages side by side with IoU per stage; `_compare.png` — _319_Sam3_Morph_Compare · main window
![_319_Sam3_Morph_Compare screen](demos/screenshots/lazarus/_319_Sam3_Morph_Compare_screen.jpg)

session reuse benchmark; `_bench.csv` — _320_Sam3_Session_Bench · main window
![_320_Sam3_Session_Bench screen](demos/screenshots/lazarus/_320_Sam3_Session_Bench_screen.jpg)

one inference, a complete deliverable pack; `_321_pack\` — _321_Sam3_Export_Pack · main window
![_321_Sam3_Export_Pack screen](demos/screenshots/lazarus/_321_Sam3_Export_Pack_screen.jpg)

confidence threshold sweep, five inferences; `_sweep.csv` — _322_Sam3_Threshold_Sweep · main window
![_322_Sam3_Threshold_Sweep screen](demos/screenshots/lazarus/_322_Sam3_Threshold_Sweep_screen.jpg)

coarse semantic map next to the exact mask; `_map.png` — _323_Sam3_Semantic_Map · main window
![_323_Sam3_Semantic_Map screen](demos/screenshots/lazarus/_323_Sam3_Semantic_Map_screen.jpg)

mask to vector SVG, all regions, holes preserved; `_outline.svg` — _324_Sam3_Geometry_SVG · main window
![_324_Sam3_Geometry_SVG screen](demos/screenshots/lazarus/_324_Sam3_Geometry_SVG_screen.jpg)

one shot, one folder of instance crops; `_325_crops\` — _325_Sam3_Instance_Crops · main window
![_325_Sam3_Instance_Crops screen](demos/screenshots/lazarus/_325_Sam3_Instance_Crops_screen.jpg)

one segmentation, one self-contained HTML report; `_326_report\` — _326_Sam3_HTML_Report · main window
![_326_Sam3_HTML_Report screen](demos/screenshots/lazarus/_326_Sam3_HTML_Report_screen.jpg)

two concepts, two masks, one set diagram; `_set.png` — _327_Sam3_Mask_Intersect · main window
![_327_Sam3_Mask_Intersect screen](demos/screenshots/lazarus/_327_Sam3_Mask_Intersect_screen.jpg)

coarse semantic map against the exact mask; `_result.json` — _328_Sam3_Semantic_vs_Mask · main window
![_328_Sam3_Semantic_vs_Mask screen](demos/screenshots/lazarus/_328_Sam3_Semantic_vs_Mask_screen.jpg)

prompt list in, labelled batch out; `_329_batch\` — _329_Sam3_Batch_Prompts · main window
![_329_Sam3_Batch_Prompts screen](demos/screenshots/lazarus/_329_Sam3_Batch_Prompts_screen.jpg)

deployment self-check for the whole chain; `_result.json` — _330_Sam3_Api_Smoke · main window
![_330_Sam3_Api_Smoke screen](demos/screenshots/lazarus/_330_Sam3_Api_Smoke_screen.jpg)

polygon simplification ladder for one mask; `_ladder.png` — _331_Sam3_Geometry_Simplify · main window
![_331_Sam3_Geometry_Simplify screen](demos/screenshots/lazarus/_331_Sam3_Geometry_Simplify_screen.jpg)

every instance of one prompt merged into one union mask; `_union.png` — _332_Sam3_Mask_Union · main window
![_332_Sam3_Mask_Union screen](demos/screenshots/lazarus/_332_Sam3_Mask_Union_screen.jpg)

light SVG export measured against the mask; `_result.json` — _333_Sam3_Geo_SVG_Light · main window
![_333_Sam3_Geo_SVG_Light screen](demos/screenshots/lazarus/_333_Sam3_Geo_SVG_Light_screen.jpg)

mask tinting at four opacities; `_tint.png` — _334_Sam3_Overlay_Tint · main window
![_334_Sam3_Overlay_Tint screen](demos/screenshots/lazarus/_334_Sam3_Overlay_Tint_screen.jpg)

binary morphology erode / dilate / open / close with IoU; `_result.json` — _335_Sam3_Mask_Morph · main window
![_335_Sam3_Mask_Morph screen](demos/screenshots/lazarus/_335_Sam3_Mask_Morph_screen.jpg)

mask to training labels, then the files are read back; `_check.png` — _336_Sam3_Dataset_Labels · main window
![_336_Sam3_Dataset_Labels screen](demos/screenshots/lazarus/_336_Sam3_Dataset_Labels_screen.jpg)

point prompt, several objects, COCO / YOLO labels for each; `_coco_multi.json` — _337_Sam3_Multi_Labels · main window
![_337_Sam3_Multi_Labels screen](demos/screenshots/lazarus/_337_Sam3_Multi_Labels_screen.jpg)

matte: RGBA cutout, green plate, white plate; `_sheet.png` — _338_Sam3_Cutout_Pack · main window
![_338_Sam3_Cutout_Pack screen](demos/screenshots/lazarus/_338_Sam3_Cutout_Pack_screen.jpg)

YOLO / COCO label files read back and audited; `_review.png` — _339_Sam3_Label_Review · main window
![_339_Sam3_Label_Review screen](demos/screenshots/lazarus/_339_Sam3_Label_Review_screen.jpg)

synthetic ring plus an island in the hole plus a square, every region measured; `_render.png` (Lazarus only) — _340_Sam3_Geo_Islands · main window
![_340_Sam3_Geo_Islands screen](demos/screenshots/lazarus/_340_Sam3_Geo_Islands_screen.jpg)

### Delphi FMX suite (28)

text prompt to mask, the reference port; `_result.json`, mask PNG — _310_Sam3_Text_Segment · main window
![_310_Sam3_Text_Segment screen](demos/screenshots/delphi/_310_Sam3_Text_Segment_screen.jpg)

point and box prompts instead of text; `_result.json` — _311_Sam3_Point_Prompt · main window
![_311_Sam3_Point_Prompt screen](demos/screenshots/delphi/_311_Sam3_Point_Prompt_screen.jpg)

one photo, three prompts, three previews; `_sheet.png` — _312_Sam3_Prompt_Sweep · main window
![_312_Sam3_Prompt_Sweep screen](demos/screenshots/delphi/_312_Sam3_Prompt_Sweep_screen.jpg)

polls `sam3_info` and paints the answer with Z.DrawEngine; `_run.log` — _313_Sam3_Service_Monitor · main window
![_313_Sam3_Service_Monitor screen](demos/screenshots/delphi/_313_Sam3_Service_Monitor_screen.jpg)

mask becomes a Z polygon graph, measured nine ways; `_result.json` — _314_Sam3_Mask_Geometry · main window
![_314_Sam3_Mask_Geometry screen](demos/screenshots/delphi/_314_Sam3_Mask_Geometry_screen.jpg)

same mask stream at three tolerances; `_result.json` — _315_Sam3_Geometry_Sweep · main window
![_315_Sam3_Geometry_Sweep screen](demos/screenshots/delphi/_315_Sam3_Geometry_Sweep_screen.jpg)

geometry drives the next step (an ROI crop, not the mask); `_roi.png` — _316_Sam3_Geometry_Roi · main window
![_316_Sam3_Geometry_Roi screen](demos/screenshots/delphi/_316_Sam3_Geometry_Roi_screen.jpg)

clean-up chain, five stages side by side with IoU per stage; `_compare.png` — _319_Sam3_Morph_Compare · main window
![_319_Sam3_Morph_Compare screen](demos/screenshots/delphi/_319_Sam3_Morph_Compare_screen.jpg)

session reuse benchmark; `_bench.csv` — _320_Sam3_Session_Bench · main window
![_320_Sam3_Session_Bench screen](demos/screenshots/delphi/_320_Sam3_Session_Bench_screen.jpg)

one inference, a complete deliverable pack; `_321_pack\` — _321_Sam3_Export_Pack · main window
![_321_Sam3_Export_Pack screen](demos/screenshots/delphi/_321_Sam3_Export_Pack_screen.jpg)

confidence threshold sweep, five inferences; `_sweep.csv` — _322_Sam3_Threshold_Sweep · main window
![_322_Sam3_Threshold_Sweep screen](demos/screenshots/delphi/_322_Sam3_Threshold_Sweep_screen.jpg)

coarse semantic map next to the exact mask; `_map.png` — _323_Sam3_Semantic_Map · main window
![_323_Sam3_Semantic_Map screen](demos/screenshots/delphi/_323_Sam3_Semantic_Map_screen.jpg)

mask to vector SVG, all regions, holes preserved; `_outline.svg` — _324_Sam3_Geometry_SVG · main window
![_324_Sam3_Geometry_SVG screen](demos/screenshots/delphi/_324_Sam3_Geometry_SVG_screen.jpg)

one shot, one folder of instance crops; `_325_crops\` — _325_Sam3_Instance_Crops · main window
![_325_Sam3_Instance_Crops screen](demos/screenshots/delphi/_325_Sam3_Instance_Crops_screen.jpg)

one segmentation, one self-contained HTML report; `_326_report\` — _326_Sam3_HTML_Report · main window
![_326_Sam3_HTML_Report screen](demos/screenshots/delphi/_326_Sam3_HTML_Report_screen.jpg)

two concepts, two masks, one set diagram; `_set.png` — _327_Sam3_Mask_Intersect · main window
![_327_Sam3_Mask_Intersect screen](demos/screenshots/delphi/_327_Sam3_Mask_Intersect_screen.jpg)

coarse semantic map against the exact mask; `_result.json` — _328_Sam3_Semantic_vs_Mask · main window
![_328_Sam3_Semantic_vs_Mask screen](demos/screenshots/delphi/_328_Sam3_Semantic_vs_Mask_screen.jpg)

prompt list in, labelled batch out; `_329_batch\` — _329_Sam3_Batch_Prompts · main window
![_329_Sam3_Batch_Prompts screen](demos/screenshots/delphi/_329_Sam3_Batch_Prompts_screen.jpg)

deployment self-check for the whole chain; `_result.json` — _330_Sam3_Api_Smoke · main window
![_330_Sam3_Api_Smoke screen](demos/screenshots/delphi/_330_Sam3_Api_Smoke_screen.jpg)

polygon simplification ladder for one mask; `_ladder.png` — _331_Sam3_Geometry_Simplify · main window
![_331_Sam3_Geometry_Simplify screen](demos/screenshots/delphi/_331_Sam3_Geometry_Simplify_screen.jpg)

every instance of one prompt merged into one union mask; `_union.png` — _332_Sam3_Mask_Union · main window
![_332_Sam3_Mask_Union screen](demos/screenshots/delphi/_332_Sam3_Mask_Union_screen.jpg)

light SVG export measured against the mask; `_result.json` — _333_Sam3_Geo_SVG_Light · main window
![_333_Sam3_Geo_SVG_Light screen](demos/screenshots/delphi/_333_Sam3_Geo_SVG_Light_screen.jpg)

mask tinting at four opacities; `_tint.png` — _334_Sam3_Overlay_Tint · main window
![_334_Sam3_Overlay_Tint screen](demos/screenshots/delphi/_334_Sam3_Overlay_Tint_screen.jpg)

binary morphology erode / dilate / open / close with IoU; `_result.json` — _335_Sam3_Mask_Morph · main window
![_335_Sam3_Mask_Morph screen](demos/screenshots/delphi/_335_Sam3_Mask_Morph_screen.jpg)

mask to training labels, then the files are read back; `_check.png` — _336_Sam3_Dataset_Labels · main window
![_336_Sam3_Dataset_Labels screen](demos/screenshots/delphi/_336_Sam3_Dataset_Labels_screen.jpg)

point prompt, several objects, COCO / YOLO labels for each; `_coco_multi.json` — _337_Sam3_Multi_Labels · main window
![_337_Sam3_Multi_Labels screen](demos/screenshots/delphi/_337_Sam3_Multi_Labels_screen.jpg)

matte: RGBA cutout, green plate, white plate; `_sheet.png` — _338_Sam3_Cutout_Pack · main window
![_338_Sam3_Cutout_Pack screen](demos/screenshots/delphi/_338_Sam3_Cutout_Pack_screen.jpg)

YOLO / COCO label files read back and audited; `_review.png` — _339_Sam3_Label_Review · main window
![_339_Sam3_Label_Review screen](demos/screenshots/delphi/_339_Sam3_Label_Review_screen.jpg)

---

## Author

Lao Zhang (PassByYou888) — 2026. Repository and feedback: <https://github.com/PassByYou888/SAM3.Pascal> (mirror: <https://gitee.com/passbyyou888/SAM3.Pascal>).
