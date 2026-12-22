# Build and verification record

This page records what was actually checked while exporting and packaging the SAM3.Pascal release tree, all on Windows x64. Anything not executed is listed under "Not covered" — a successful compile is never presented as a successful run.

## 1. Release tree inventory

- 2,640 files, about 101.4 MB (without `.git`, build outputs, model weights or executables).
- `cpp/`: 1,933 files, 19.8 MB (`third_party/ggml` is a read-only upstream copy of 1,821 files).
- `src/`: 6 Pascal units, 0.1 MB.
- `dep/`: 320 files, 64.0 MB (compile-time dependency closure, see `docs/module-map_en.md`).
- `demos/lazarus/`: 129 files, 1.1 MB (31 projects + `Common` + two READMEs).
- `demos/delphi/`: 154 files, 7.6 MB (30 projects + `Common` + two READMEs).
- `demos/screenshots/`: 59 JPGs, 5.2 MB (Lazarus 31, Delphi 28).
- `demos/runtime/`: 9 files, 3.4 MB (5 DLLs + copy scripts + two READMEs).
- `docs/`, `LICENSES/`, root documents and scripts: about 0.3 MB.
- Excluded: model weights (`.gguf`, F16 about 1.8 GB), compiled binaries such as `sam3_service.exe`, `build-*/`, `Temp/` and `binary/`.

## 2. Source and project cleanup

- **Comment and script sanitising**: machine drive letters, shared folders and mother-tree paths in comments and script text of 22 files were replaced with generic wording — several Delphi `.dproj/.dpr` files, the Lazarus and Delphi `Common` units and form sources, `demos/runtime/copy_runtime.ps1`, `dep/Z.JLS.Global.pas`, `dep/Z.MemoryRaster.Font.inc`, `src/Z.Sam3.Runtime.pas` (comments only). No behaviour change.
- **Delphi project file fixes**:
  - The original `.dproj` files of `_319` to `_339` were copies of `_310`: `<MainSource>`, `<ProjectName>`, `DCCReference` and `<Form>` still named `_310_Sam3_Text_Segment`. Each was rewritten to its own project name.
  - `_317` and `_318` carried a machine-absolute search path on line 2; removed.
  - All 30 `.dproj` files now carry `<DCC_UnitSearchPath>..\Common;..\..\..\src;..\..\..\dep</DCC_UnitSearchPath>` inside the first PropertyGroup that contains `<AppType>Application</AppType>` — repository-relative paths only.
- **Delphi demos gained spawn-on-demand**: the original Delphi forms called `Z.Sam3.Runtime.Sam3_Boot` only, and that function performs one connect plus `sam3_info` polling without spawning anything, so a freshly copied folder needed a hand-started `sam3_service.exe`; without it the `_330` smoke failed with "connected to endpoint ipc:sam3_svc but sam3_info did not return ok within 15000 ms". Before release `demos/delphi/Common/Z.Sam3.FMX.pas` gained `Sam3BootOrLaunch(Client, Endpoint, out Error)`: reuse a live service; otherwise, when the deployment files are present, call `Sam3_Launch_Service` (loader log redirected to `sam3_service_boot.log` in the temp folder), wait for the `ready: app=` banner and connect, up to 3 attempts. The boot calls of 29 forms were switched to it, and `_317` and `_318` gained the `Z.Sam3.FMX` reference. The Lazarus suite has had the same helper in `demos/lazarus/Common/Sam3Port.Kit.pas` (`Sam3BootOrLaunch`) all along.
- **Dependency closure replacement**: `dep/Z.AES.pas` (148 KB → 23.7 KB) and `dep/Z.Int128.pas` (64 KB → 43.5 KB) were replaced by the clean-room implementations from Z-H265; interfaces unchanged, both compilers re-verified.
- **C++ tree**: six Markdown documents under `cpp/` had tables rewritten as bullet lists; machine-specific candidate paths in build scripts were generalised; `zlib_static/` keeps only `include/` and `build_zlib.bat`. Upstream `third_party/ggml` is untouched.

## 3. Two gates

- **Privacy check** (`check-submit-privacy.ps1`, excluding the read-only `cpp\third_party\`): `OK: 543 text file(s) checked, 0 privacy violations.`
- Without the exclusion only `cpp/third_party/ggml/src/ggml-cuda/CMakeLists.txt` remains with 3 hits: two RTX model names in upstream comments and one regex fragment `\1a\2` false positive; it is an unmodified upstream file and is disclosed here.
- **Markdown layout check** (`check-md-layout.ps1`): every Markdown file in the repository passes with 0 violations (no tables, no box-drawing characters, no ASCII-art tables, no tab indentation).
- All 59 screenshots were OCR-checked, drive letters and shared paths in log panes were masked, then converted to JPG (quality 50); re-check found 0 leftovers.

## 4. Compilation (cold build from a copy of the release tree)

The final staging tree was synchronised to a separate folder; every build used repository-relative search paths and no global library path:

- **Lazarus 4.8 / FPC 3.2.2, Release**: 31/31 `.lpi` built with `lazbuild -B`, 5 parallel jobs, 162 s; all 31 `build.log` files contain Linking/success with 0 Error/Fatal, the 31 exe timestamps fall in one continuous 20:36:39–20:38:58 window, total 418.5 MB.
- **Delphi Studio 37.0, Release / Win64**: 30/30 `.dproj` built with `msbuild` (`/t:Build /p:Config=Release /p:Platform=Win64`), 8 parallel jobs, per-project `DCC_DcuOutput`, 61 s (about 15 s per project); result `DONE OK=30 FAIL=0 elapsed=61s`, 30 exes total 595 MB.
- Note: one parallel summary script once reported `FAIL exit=` for Lazarus because PowerShell 5.1 returned a null `ExitCode` after `HasExited` without `WaitForExit()`. Success 31/31 was established from the 31 compiler logs and the timestamps and sizes of the 31 exes; the checker was fixed (`WaitForExit()` before reading `ExitCode`) and the Delphi re-run uses the fixed pattern.
- Final code state (with the Delphi boot helper and documentation revisions) was rebuilt: Delphi 30/30 passed again (60 s); no Lazarus source changed after its build.

## 5. End-to-end smoke run

Deployment: the 5 DLLs from `demos/runtime`, `sam3_service.exe` (CPU build), the F16 model triple (`sam3_model.gguf` 1,804,858,464 B, `sam3_model.gguf.tensor_map.json`, `sam3_bpe.txt.gz`) and the input photo `_330_Sam3_Api_Smoke_data.jpg` were copied beside the built exe, then `_330_Sam3_Api_Smoke.exe --auto` was run. It checks six items: `sam3_info`, `sam3_text_segment`, `sam3_segment(point)`, `sam3_segment(box)`, `sam3_rich(mask)` and `geometry`.

- **Lazarus `_330`**: `exit=0`, 171 s total, **6 / 6 PASS**.
  - Boot: log shows `launched sam3_service.exe pid 9748 | ready in 8000 ms, connected on attempt 1`; `sam3_info` 110 ms.
  - Inference: `sam3_text_segment` 30,547 ms (1 instance); `sam3_segment(point)` 32,265 ms (3 instances); `sam3_segment(box)` 60,781 ms (3 instances); `sam3_rich(mask)` 30,563 ms (mask 904x600, 2 artifacts); `geometry` 453 ms (2,651 vertices, 151 holes, 216,809 px² area).
  - When the demo exits, the `sam3_service` it spawned is stopped as well.
  - Note: without `_330_Sam3_Api_Smoke_data.jpg` the demo exits at once printing `source image missing`.
- **Delphi `_330`**: before the boot helper existed, two runs failed (exit code 0 but business failure, about 27 s): `probe: endpoint ipc:sam3_svc` then `probe failed: connected to endpoint ipc:sam3_svc but sam3_info did not return ok within 15000 ms`. After adding `Sam3BootOrLaunch` and rebuilding all 30 projects: `exit=0`, 171 s total, **6 / 6 PASS**.
  - Boot: log shows `launched sam3_service.exe pid 13228 | ready in 8400 ms, connected on attempt 1` (note text: endpoint ready in 2,531 ms); probe phase 11,125 ms.
  - Inference: `sam3_info` 101 ms; `sam3_text_segment` 30,652 ms (1 instance); `sam3_segment(point)` 31,747 ms (3 instances); `sam3_segment(box)` 62,145 ms (3 instances); `sam3_rich(mask)` 30,145 ms (mask 904x600, 2 artifacts); `geometry` 177 ms (2,651 vertices, 151 holes, 216,809 px² area); self-check total 155,012 ms.
  - A Delphi demo leaves the `sam3_service` it spawned resident after exit; the next demo reuses it.
- Both `_330` runs wrote their `_result.json` and `_run.log`; instance counts and geometry metrics match, confirming both clients exercise the same service path.
- Input photo note: the other 29 demos expect `<demo>_data.jpg`, which in the original suites was one and the same 87,574 B ordinary photo (`_313` and `_340` need none). The repository does not ship that photo; supply any JPG under the matching name.

## 6. Not covered

- Only `_330_Sam3_Api_Smoke` was run end to end; the other 30 topics (30 Lazarus, 29 Delphi) are build-verified with screenshots only.
- C++ build scripts and `sam3_service.exe` come from the already built and debugged C++ main tree; this verification machine did not re-run `build_cpu.ps1` / `build_service.ps1` end to end. Build steps follow the scripts in `cpp/` and `docs/build-cpp_en.md`.
- The Delphi suite has no `_340`, and no Delphi captures exist for `_317`, `_318`, `_340`.
- CUDA / Vulkan / Metal service backends were not exercised; the smoke run used the CPU build and F16 weights.
- Linux and macOS are untested.